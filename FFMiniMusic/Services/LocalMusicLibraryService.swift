import Foundation
import Observation
import UIKit
import UniformTypeIdentifiers

struct ImportSummary: Sendable {
    var importedCount: Int = 0
    var importedTrackIDs: [String] = []
    var skippedDuplicateCount: Int = 0
    var skippedUnsupportedCount: Int = 0
    var failedCount: Int = 0

    var message: String {
        var parts: [String] = []
        if importedCount > 0 {
            parts.append("Added \(importedCount) \(importedCount == 1 ? "song" : "songs")")
        }
        if skippedDuplicateCount > 0 {
            parts.append("\(skippedDuplicateCount) already in library")
        }
        if skippedUnsupportedCount > 0 {
            parts.append("\(skippedUnsupportedCount) DRM-protected or cloud-only skipped")
        }
        if failedCount > 0 {
            parts.append("\(failedCount) failed")
        }
        return parts.isEmpty ? "No songs were added." : parts.joined(separator: " • ")
    }
}

@MainActor
@Observable
final class LocalMusicLibraryService {
    private(set) var tracks: [Track] = []
    private(set) var deletedTracks: [DeletedTrack] = []
    private(set) var deletedTrackIDs: Set<String> = []
    private(set) var deletedDriveFileIDs: Set<String> = []
    private(set) var catalogRevision: Int = 0
    private(set) var isImporting = false
    var lastImportMessage: String?

    private let baseDirectory: URL
    private let fileManager = FileManager.default

    static var supportedDocumentTypes: [UTType] {
        var types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]
        for ext in ["flac", "m4a", "aac", "alac", "caf"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }

    init(baseDirectory: URL = Track.documentsDirectory) {
        self.baseDirectory = baseDirectory
        ensureDirectoriesExist()
        loadTracks()
        loadDeletedTracks()
    }

    private var libraryIndexURL: URL {
        baseDirectory.appendingPathComponent("library.json")
    }

    private var deletedTracksIndexURL: URL {
        baseDirectory.appendingPathComponent("deleted_tracks.json")
    }

    private var localMusicDirectory: URL {
        baseDirectory.appendingPathComponent("LocalMusic", isDirectory: true)
    }

    private var artworkDirectory: URL {
        baseDirectory.appendingPathComponent("Artwork", isDirectory: true)
    }

    private func ensureDirectoriesExist() {
        try? fileManager.createDirectory(at: localMusicDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: artworkDirectory, withIntermediateDirectories: true)
    }

    // MARK: - Persistence

    func loadTracks() {
        guard fileManager.fileExists(atPath: libraryIndexURL.path) else {
            tracks = []
            catalogRevision &+= 1
            return
        }
        do {
            let data = try Data(contentsOf: libraryIndexURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var decoded = try decoder.decode([Track].self, from: data)
            var didRepairAny = false
            for idx in decoded.indices {
                let repaired = CJKTextDecoder.repairConsistentGroup([
                    decoded[idx].title,
                    decoded[idx].artist,
                    decoded[idx].album
                ])
                let newTitle = repaired[0] ?? decoded[idx].title
                let newArtist = repaired[1] ?? ""
                let newAlbum = repaired[2] ?? ""
                if newTitle != decoded[idx].title || newArtist != decoded[idx].artist || newAlbum != decoded[idx].album {
                    decoded[idx].title = newTitle
                    decoded[idx].artist = newArtist
                    decoded[idx].album = newAlbum
                    didRepairAny = true
                }
            }
            tracks = decoded.sorted { $0.dateAdded > $1.dateAdded }
            catalogRevision &+= 1
            if didRepairAny {
                saveTracks()
            }
        } catch {
            tracks = []
            catalogRevision &+= 1
        }
    }

    private func saveTracks() {
        catalogRevision &+= 1
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(tracks)
            try data.write(to: libraryIndexURL, options: .atomic)
        } catch {
            // Keep in-memory state consistent even if disk write fails.
        }
    }

    func loadDeletedTracks() {
        guard fileManager.fileExists(atPath: deletedTracksIndexURL.path) else {
            deletedTracks = []
            rebuildDeletedIndexes()
            return
        }
        do {
            let data = try Data(contentsOf: deletedTracksIndexURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode([DeletedTrack].self, from: data)
            deletedTracks = decoded.sorted { $0.deletedAt > $1.deletedAt }
            rebuildDeletedIndexes()
        } catch {
            deletedTracks = []
            rebuildDeletedIndexes()
        }
    }

    private func saveDeletedTracks() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(deletedTracks)
            try data.write(to: deletedTracksIndexURL, options: .atomic)
        } catch {
            // Keep in-memory state consistent even if disk write fails.
        }
    }

    private func rebuildDeletedIndexes() {
        deletedTrackIDs = Set(deletedTracks.map(\.id))
        deletedDriveFileIDs = Set(deletedTracks.compactMap(\.driveFileId))
        catalogRevision &+= 1
    }

    func isTrackDeleted(id: String) -> Bool {
        deletedTrackIDs.contains(id)
    }

    func isDriveFileDeleted(_ fileId: String) -> Bool {
        deletedDriveFileIDs.contains(fileId)
    }

    /// Local audio tracks imported by the user whose audio files exist on disk and are not deleted.
    var localUploadableTracks: [Track] {
        tracks.filter { track in
            guard track.source == .localFile,
                  !deletedTrackIDs.contains(track.id),
                  let relPath = track.localRelativePath,
                  !relPath.isEmpty else {
                return false
            }
            let url = baseDirectory.appendingPathComponent(relPath)
            return fileManager.fileExists(atPath: url.path)
        }
    }

    // MARK: - Files App Import

    func importFiles(from urls: [URL]) async -> ImportSummary {
        isImporting = true
        defer { isImporting = false }

        var summary = ImportSummary()

        for url in urls {
            let didAccess = url.startAccessingSecurityScopedResource()
            defer {
                if didAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            do {
                let trackID = UUID().uuidString
                let ext = url.pathExtension.isEmpty ? "mp3" : url.pathExtension.lowercased()
                let destinationFilename = "\(trackID).\(ext)"
                let destinationURL = localMusicDirectory.appendingPathComponent(destinationFilename)

                if fileManager.fileExists(atPath: destinationURL.path) {
                    try fileManager.removeItem(at: destinationURL)
                }
                try fileManager.copyItem(at: url, to: destinationURL)

                let attributes = try? fileManager.attributesOfItem(atPath: destinationURL.path)
                let fileSize = (attributes?[.size] as? NSNumber)?.int64Value

                let metadata = await AudioMetadataExtractor.extract(from: destinationURL)
                let fallbackTitle = CJKTextDecoder.repairMojibakeIfNeeded(
                    url.deletingPathExtension().lastPathComponent
                )
                let artworkRelativePath = saveArtworkIfPresent(metadata.artworkData, trackID: trackID)

                let track = Track(
                    id: trackID,
                    title: metadata.title ?? fallbackTitle,
                    artist: metadata.artist ?? "",
                    album: metadata.album ?? "",
                    duration: metadata.duration,
                    source: .localFile,
                    localRelativePath: "LocalMusic/\(destinationFilename)",
                    mimeType: UTType(filenameExtension: ext)?.preferredMIMEType,
                    fileExtension: ext,
                    fileSize: fileSize,
                    artworkRelativePath: artworkRelativePath
                )

                tracks.insert(track, at: 0)
                summary.importedTrackIDs.insert(track.id, at: 0)
                summary.importedCount += 1
            } catch {
                summary.failedCount += 1
            }
        }

        saveTracks()
        return summary
    }

    // MARK: - Offline Google Drive & Updates

    func registerOfflineDriveTrack(_ track: Track) {
        if deletedTrackIDs.contains(track.id) {
            deletedTracks.removeAll { $0.id == track.id }
            rebuildDeletedIndexes()
            saveDeletedTracks()
        }
        if let index = tracks.firstIndex(where: { $0.id == track.id }) {
            tracks[index] = track
        } else {
            tracks.insert(track, at: 0)
        }
        saveTracks()
    }

    func updateTrackMetadata(_ updated: Track) {
        if let index = tracks.firstIndex(where: { $0.id == updated.id }) {
            tracks[index] = updated
            saveTracks()
        }
        if let deletedIndex = deletedTracks.firstIndex(where: { $0.id == updated.id }) {
            deletedTracks[deletedIndex].track = updated
            saveDeletedTracks()
        }
    }

    // MARK: - Soft Delete (Deleted Album) & Permanent Deletion

    /// Moves a track into the Deleted album without deleting its underlying file from disk or Google Drive.
    func moveToDeleted(
        _ track: Track,
        driveItem: DriveItem? = nil,
        sourceDriveAlbumID: String? = nil
    ) {
        moveToDeleted([(track: track, driveItem: driveItem, sourceDriveAlbumID: sourceDriveAlbumID)])
    }

    /// Moves multiple tracks into the Deleted album in a single persistence pass without
    /// deleting underlying files from disk or Google Drive.
    func moveToDeleted(
        _ entries: [(track: Track, driveItem: DriveItem?, sourceDriveAlbumID: String?)]
    ) {
        guard !entries.isEmpty else { return }

        var localTracksByID: [String: Track] = [:]
        localTracksByID.reserveCapacity(tracks.count)
        for track in tracks {
            localTracksByID[track.id] = track
        }

        var removedLocalIDs = Set<String>()
        var newlyAddedDeletedIDs = Set<String>()
        var newDeletedEntries: [DeletedTrack] = []
        newDeletedEntries.reserveCapacity(entries.count)
        let now = Date()

        for item in entries {
            let trackID = item.track.id
            guard !deletedTrackIDs.contains(trackID),
                  newlyAddedDeletedIDs.insert(trackID).inserted else {
                continue
            }

            let existingLocal = localTracksByID[trackID]
            let storedTrack = existingLocal ?? item.track
            let wasInLocalLibrary = existingLocal != nil
            if wasInLocalLibrary {
                removedLocalIDs.insert(trackID)
            }

            newDeletedEntries.append(
                DeletedTrack(
                    track: storedTrack,
                    deletedAt: now,
                    driveItem: item.driveItem,
                    sourceDriveAlbumID: item.sourceDriveAlbumID,
                    wasInLocalLibrary: wasInLocalLibrary
                )
            )
        }

        guard !newDeletedEntries.isEmpty else { return }

        if !removedLocalIDs.isEmpty {
            tracks.removeAll { removedLocalIDs.contains($0.id) }
            saveTracks()
        }

        deletedTracks.insert(contentsOf: newDeletedEntries, at: 0)
        rebuildDeletedIndexes()
        saveDeletedTracks()
    }

    /// Restores a single track from the Deleted album back to the active Library / Drive album.
    func restoreDeletedTrack(id: String) {
        guard let index = deletedTracks.firstIndex(where: { $0.id == id }) else { return }
        let entry = deletedTracks.remove(at: index)
        rebuildDeletedIndexes()
        saveDeletedTracks()

        if entry.wasInLocalLibrary || entry.track.source != .googleDrive {
            if !tracks.contains(where: { $0.id == entry.track.id }) {
                tracks.insert(entry.track, at: 0)
                tracks.sort { $0.dateAdded > $1.dateAdded }
                saveTracks()
            }
        }
    }

    /// Restores all tracks from the Deleted album back to the active Library / Drive albums.
    func restoreAllDeletedTracks() {
        guard !deletedTracks.isEmpty else { return }
        let entries = deletedTracks
        deletedTracks = []
        rebuildDeletedIndexes()
        saveDeletedTracks()

        var didRestoreLocal = false
        for entry in entries {
            if (entry.wasInLocalLibrary || entry.track.source != .googleDrive),
               !tracks.contains(where: { $0.id == entry.track.id }) {
                tracks.insert(entry.track, at: 0)
                didRestoreLocal = true
            }
        }
        if didRestoreLocal {
            tracks.sort { $0.dateAdded > $1.dateAdded }
            saveTracks()
        }
    }

    /// Permanently removes a deleted track record and cleans up any local audio or artwork files on disk.
    /// For Google Drive tracks, call `GoogleDriveService.removeDriveFilesLocally(_:)` alongside this;
    /// remote files in Google Drive are never modified or deleted.
    func permanentlyRemoveDeletedTrack(id: String) {
        guard let index = deletedTracks.firstIndex(where: { $0.id == id }) else { return }
        let entry = deletedTracks.remove(at: index)
        rebuildDeletedIndexes()
        saveDeletedTracks()

        removeLocalFilesOnDisk(for: entry.track)
    }

    /// Permanently removes multiple deleted track records and cleans up any local files on disk.
    func permanentlyRemoveDeletedTracks(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        let toRemove = deletedTracks.filter { ids.contains($0.id) }
        guard !toRemove.isEmpty else { return }

        deletedTracks.removeAll { ids.contains($0.id) }
        rebuildDeletedIndexes()
        saveDeletedTracks()

        for entry in toRemove {
            removeLocalFilesOnDisk(for: entry.track)
        }
    }

    func removeTrack(_ track: Track) {
        tracks.removeAll { $0.id == track.id }
        removeLocalFilesOnDisk(for: track)
        saveTracks()
    }

    private func removeLocalFilesOnDisk(for track: Track) {
        if let relPath = track.localRelativePath {
            let url = baseDirectory.appendingPathComponent(relPath)
            try? fileManager.removeItem(at: url)
        }
        if let artworkPath = track.artworkRelativePath {
            let url = baseDirectory.appendingPathComponent(artworkPath)
            try? fileManager.removeItem(at: url)
        }
    }

    func removeOfflineDriveTrack(driveFileId: String) {
        let trackID = "gdrive-\(driveFileId)"
        if let track = tracks.first(where: { $0.id == trackID }) {
            removeTrack(track)
        }
    }

    private func saveArtworkIfPresent(_ data: Data?, trackID: String) -> String? {
        guard let data, !data.isEmpty else { return nil }
        let safeID = trackID.replacingOccurrences(of: "/", with: "_")
        let filename = "\(safeID).jpg"
        let destination = artworkDirectory.appendingPathComponent(filename)
        do {
            try data.write(to: destination, options: .atomic)
            return "Artwork/\(filename)"
        } catch {
            return nil
        }
    }
}
