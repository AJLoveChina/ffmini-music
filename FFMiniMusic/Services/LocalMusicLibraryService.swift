import Foundation
import MediaPlayer
import Observation
import UIKit
import UniformTypeIdentifiers

struct ImportSummary: Sendable {
    var importedCount: Int = 0
    var skippedDuplicateCount: Int = 0
    var skippedUnsupportedCount: Int = 0
    var failedCount: Int = 0

    var message: String {
        var parts: [String] = []
        if importedCount > 0 {
            parts.append("Imported \(importedCount) \(importedCount == 1 ? "track" : "tracks")")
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
        return parts.isEmpty ? "No tracks were imported." : parts.joined(separator: " • ")
    }
}

@MainActor
@Observable
final class LocalMusicLibraryService {
    private(set) var tracks: [Track] = []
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
    }

    private var libraryIndexURL: URL {
        baseDirectory.appendingPathComponent("library.json")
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
            if didRepairAny {
                saveTracks()
            }
        } catch {
            tracks = []
        }
    }

    private func saveTracks() {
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
                summary.importedCount += 1
            } catch {
                summary.failedCount += 1
            }
        }

        saveTracks()
        lastImportMessage = summary.message
        return summary
    }

    // MARK: - Apple Music / Media Library Import

    func requestAppleMusicAuthorization() async -> MPMediaLibraryAuthorizationStatus {
        let current = MPMediaLibrary.authorizationStatus()
        if current != .notDetermined {
            return current
        }
        return await withCheckedContinuation { continuation in
            MPMediaLibrary.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    func scanAppleMusicLibrary() async throws -> ImportSummary {
        let authStatus = await requestAppleMusicAuthorization()
        guard authStatus == .authorized else {
            throw LibraryError.appleMusicPermissionDenied
        }

        let query = MPMediaQuery.songs()
        let items = query.items ?? []
        return await importAppleMusicItems(items)
    }

    func importAppleMusicItems(_ items: [MPMediaItem]) async -> ImportSummary {
        isImporting = true
        defer { isImporting = false }

        var summary = ImportSummary()
        let existingIDs = Set(tracks.map(\.id))

        for item in items {
            let trackID = "apple-music-\(item.persistentID)"
            if existingIDs.contains(trackID) {
                summary.skippedDuplicateCount += 1
                continue
            }

            guard !item.hasProtectedAsset, let assetURL = item.assetURL else {
                summary.skippedUnsupportedCount += 1
                continue
            }

            let artworkData = item.artwork?
                .image(at: CGSize(width: 600, height: 600))?
                .jpegData(compressionQuality: 0.85)
            let artworkPath = saveArtworkIfPresent(artworkData, trackID: trackID)

            let repairedFields = CJKTextDecoder.repairConsistentGroup([
                item.title,
                item.artist,
                item.albumTitle
            ])
            let track = Track(
                id: trackID,
                title: repairedFields[0] ?? "Untitled Song",
                artist: repairedFields[1] ?? "",
                album: repairedFields[2] ?? "",
                duration: item.playbackDuration,
                source: .appleMusic,
                assetURLString: assetURL.absoluteString,
                artworkRelativePath: artworkPath
            )

            tracks.insert(track, at: 0)
            summary.importedCount += 1
        }

        saveTracks()
        lastImportMessage = summary.message
        return summary
    }

    // MARK: - Offline Google Drive & Updates

    func registerOfflineDriveTrack(_ track: Track) {
        if let index = tracks.firstIndex(where: { $0.id == track.id }) {
            tracks[index] = track
        } else {
            tracks.insert(track, at: 0)
        }
        saveTracks()
    }

    func updateTrackMetadata(_ updated: Track) {
        guard let index = tracks.firstIndex(where: { $0.id == updated.id }) else { return }
        tracks[index] = updated
        saveTracks()
    }

    func removeTrack(_ track: Track) {
        tracks.removeAll { $0.id == track.id }

        if let relPath = track.localRelativePath {
            let url = baseDirectory.appendingPathComponent(relPath)
            try? fileManager.removeItem(at: url)
        }
        if let artworkPath = track.artworkRelativePath {
            let url = baseDirectory.appendingPathComponent(artworkPath)
            try? fileManager.removeItem(at: url)
        }

        saveTracks()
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

    enum LibraryError: LocalizedError {
        case appleMusicPermissionDenied

        var errorDescription: String? {
            switch self {
            case .appleMusicPermissionDenied:
                return "Apple Music library access is denied. Enable Media & Apple Music access in Settings to import songs."
            }
        }
    }
}
