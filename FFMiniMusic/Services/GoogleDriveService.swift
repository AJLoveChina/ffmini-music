import Foundation
import GoogleAPIClientForREST_Drive
import GoogleSignIn
import GTMSessionFetcherCore
import Observation

enum DriveQueryBuilder {
    private static let audioExtensionsForQuery = ["mp3", "m4a", "flac", "wav", "aac", "aiff", "alac"]

    static func escapeQueryValue(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    static var audioFilterClause: String {
        let extClauses = audioExtensionsForQuery.map { "name contains '.\($0)'" }
        return (["mimeType contains 'audio/'"] + extClauses).joined(separator: " or ")
    }

    static func folderListingQuery(folderID: String) -> String {
        let safeID = escapeQueryValue(folderID)
        return "'\(safeID)' in parents and trashed = false and (mimeType = '\(DriveItem.folderMimeType)' or \(audioFilterClause))"
    }

    static func audioSearchQuery(keyword: String) -> String {
        let safeKeyword = escapeQueryValue(keyword.trimmingCharacters(in: .whitespacesAndNewlines))
        return "trashed = false and (\(audioFilterClause)) and name contains '\(safeKeyword)'"
    }
}

@MainActor
@Observable
final class GoogleDriveService: DriveAudioResolving {
    private(set) var activeDownloads: [String: Double] = [:]
    private(set) var offlineFileIDs: Set<String> = []
    private(set) var cachedFileIDs: Set<String> = []

    private let driveService = GTLRDriveService()
    private let fileManager = FileManager.default
    private let cacheDirectory: URL
    private let offlineDirectory: URL
    private let documentsDirectory: URL
    private weak var libraryService: LocalMusicLibraryService?

    init(
        cacheDirectory: URL? = nil,
        documentsDirectory: URL = Track.documentsDirectory,
        libraryService: LocalMusicLibraryService? = nil
    ) {
        let defaultCacheRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        self.cacheDirectory = cacheDirectory ?? defaultCacheRoot.appendingPathComponent("DriveAudioCache", isDirectory: true)
        self.documentsDirectory = documentsDirectory
        self.offlineDirectory = documentsDirectory.appendingPathComponent("DriveOffline", isDirectory: true)
        self.libraryService = libraryService

        driveService.shouldFetchNextPages = false
        driveService.isRetryEnabled = true

        ensureDirectoriesExist()
        refreshStorageIndexes()
    }

    func attachLibraryService(_ library: LocalMusicLibraryService) {
        self.libraryService = library
    }

    func updateAuthorizer(from user: GIDGoogleUser?) {
        driveService.authorizer = user?.fetcherAuthorizer
    }

    private func ensureDirectoriesExist() {
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: offlineDirectory, withIntermediateDirectories: true)
    }

    func refreshStorageIndexes() {
        offlineFileIDs = indexedFileIDs(in: offlineDirectory)
        cachedFileIDs = indexedFileIDs(in: cacheDirectory)
    }

    private func indexedFileIDs(in directory: URL) -> Set<String> {
        guard let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        return Set(files.map { $0.deletingPathExtension().lastPathComponent })
    }

    func isDownloadedOffline(fileId: String) -> Bool {
        offlineFileIDs.contains(fileId)
    }

    func isCached(fileId: String) -> Bool {
        cachedFileIDs.contains(fileId)
    }

    // MARK: - Browse & Search (Google Drive SDK)

    func listItems(
        inFolder folderID: String = DriveFolderCrumb.root.id,
        pageToken: String? = nil
    ) async throws -> (items: [DriveItem], nextPageToken: String?) {
        try ensureAuthorized()

        let query = GTLRDriveQuery_FilesList.query()
        query.q = DriveQueryBuilder.folderListingQuery(folderID: folderID)
        query.fields = "nextPageToken, files(id, name, mimeType, size, modifiedTime, fileExtension)"
        query.orderBy = "folder, name_natural"
        query.pageSize = 100
        query.spaces = "drive"
        query.pageToken = pageToken

        return try await executeListQuery(query, includeFolders: true)
    }

    func searchAudioFiles(
        keyword: String,
        pageToken: String? = nil
    ) async throws -> (items: [DriveItem], nextPageToken: String?) {
        try ensureAuthorized()

        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ([], nil)
        }

        let query = GTLRDriveQuery_FilesList.query()
        query.q = DriveQueryBuilder.audioSearchQuery(keyword: trimmed)
        query.fields = "nextPageToken, files(id, name, mimeType, size, modifiedTime, fileExtension)"
        query.orderBy = "modifiedTime desc"
        query.pageSize = 50
        query.spaces = "drive"
        query.pageToken = pageToken

        return try await executeListQuery(query, includeFolders: false)
    }

    private func executeListQuery(
        _ query: GTLRDriveQuery_FilesList,
        includeFolders: Bool
    ) async throws -> (items: [DriveItem], nextPageToken: String?) {
        try await withCheckedThrowingContinuation { continuation in
            driveService.executeQuery(query) { _, object, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let fileList = object as? GTLRDrive_FileList else {
                    continuation.resume(returning: ([], nil))
                    return
                }

                let mapped: [DriveItem] = (fileList.files ?? []).compactMap { file in
                    guard let id = file.identifier, let name = file.name, let mimeType = file.mimeType else {
                        return nil
                    }
                    let item = DriveItem(
                        id: id,
                        name: name,
                        mimeType: mimeType,
                        size: file.size?.int64Value,
                        modifiedTime: file.modifiedTime?.date,
                        fileExtension: file.fileExtension
                    )
                    if item.isFolder {
                        return includeFolders ? item : nil
                    }
                    return item.isAudio ? item : nil
                }

                continuation.resume(returning: (mapped, fileList.nextPageToken))
            }
        }
    }

    // MARK: - Cache on Play & Offline Downloads

    func resolvePlayableURL(
        for track: Track,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        guard let fileId = track.driveFileId else {
            throw DriveError.missingFileID
        }

        if let offlineURL = existingFileURL(forFileID: fileId, in: offlineDirectory) {
            return offlineURL
        }

        if let cachedURL = existingFileURL(forFileID: fileId, in: cacheDirectory) {
            return cachedURL
        }

        let ext = track.fileExtension ?? "mp3"
        let destination = cacheDirectory.appendingPathComponent("\(fileId).\(ext)")
        try await downloadMedia(fileId: fileId, expectedSize: track.fileSize, to: destination, progress: progress)
        refreshStorageIndexes()
        return destination
    }

    func downloadForOffline(item: DriveItem) async throws -> Track {
        guard item.isAudio else {
            throw DriveError.notAnAudioFile
        }

        let ext = item.inferredExtension ?? "mp3"
        let filename = "\(item.id).\(ext)"
        let offlineURL = offlineDirectory.appendingPathComponent(filename)

        if !fileManager.fileExists(atPath: offlineURL.path) {
            if let cachedURL = existingFileURL(forFileID: item.id, in: cacheDirectory) {
                try fileManager.copyItem(at: cachedURL, to: offlineURL)
            } else {
                try await downloadMedia(fileId: item.id, expectedSize: item.size, to: offlineURL) { _ in }
            }
        }

        refreshStorageIndexes()

        let metadata = await AudioMetadataExtractor.extract(from: offlineURL)
        let artworkPath = saveArtworkIfPresent(metadata.artworkData, trackID: "gdrive-\(item.id)")

        var track = item.toTrack(offlineRelativePath: "DriveOffline/\(filename)")
        track.title = metadata.title ?? item.displayTitle
        track.artist = metadata.artist ?? "Google Drive"
        track.album = metadata.album ?? ""
        track.duration = metadata.duration
        track.artworkRelativePath = artworkPath

        libraryService?.registerOfflineDriveTrack(track)
        return track
    }

    func removeOfflineCopy(fileId: String) {
        if let url = existingFileURL(forFileID: fileId, in: offlineDirectory) {
            try? fileManager.removeItem(at: url)
        }
        libraryService?.removeOfflineDriveTrack(driveFileId: fileId)
        refreshStorageIndexes()
    }

    func clearAudioCache() {
        if let files = try? fileManager.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for file in files {
                try? fileManager.removeItem(at: file)
            }
        }
        refreshStorageIndexes()
    }

    func cacheSizeBytes() -> Int64 {
        directorySize(at: cacheDirectory)
    }

    func offlineSizeBytes() -> Int64 {
        directorySize(at: offlineDirectory)
    }

    func offlineRelativePath(forFileID fileId: String) -> String? {
        guard let url = existingFileURL(forFileID: fileId, in: offlineDirectory) else { return nil }
        return "DriveOffline/\(url.lastPathComponent)"
    }

    // MARK: - Media Download via GTLRDriveService + GTMSessionFetcher

    private func downloadMedia(
        fileId: String,
        expectedSize: Int64?,
        to destinationURL: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try ensureAuthorized()
        ensureDirectoriesExist()

        let query = GTLRDriveQuery_FilesGet.queryForMedia(withFileId: fileId)
        let request = await driveService.request(for: query) as URLRequest
        let fetcher = driveService.fetcherService.fetcher(with: request)

        let tempURL = fileManager.temporaryDirectory
            .appendingPathComponent("ffmini-\(UUID().uuidString)-\(destinationURL.lastPathComponent)")
        fetcher.destinationFileURL = tempURL

        activeDownloads[fileId] = 0.0
        defer {
            activeDownloads.removeValue(forKey: fileId)
        }

        fetcher.downloadProgressBlock = { [weak self] _, totalBytesWritten, totalBytesExpectedToWrite in
            let denominator = totalBytesExpectedToWrite > 0
                ? totalBytesExpectedToWrite
                : (expectedSize ?? 0)
            guard denominator > 0 else { return }
            let fraction = min(1.0, max(0.0, Double(totalBytesWritten) / Double(denominator)))
            progress(fraction)
            Task { @MainActor [weak self] in
                self?.activeDownloads[fileId] = fraction
            }
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                fetcher.beginFetch { _, error in
                    if let error {
                        try? FileManager.default.removeItem(at: tempURL)
                        continuation.resume(throwing: error)
                        return
                    }
                    continuation.resume(returning: ())
                }
            }
        } onCancel: {
            fetcher.stopFetching()
            try? FileManager.default.removeItem(at: tempURL)
        }

        if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }
        try fileManager.moveItem(at: tempURL, to: destinationURL)
        progress(1.0)
    }

    // MARK: - Helpers

    private func ensureAuthorized() throws {
        guard driveService.authorizer != nil else {
            throw DriveError.notSignedIn
        }
    }

    private func existingFileURL(forFileID fileId: String, in directory: URL) -> URL? {
        guard let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return nil
        }
        return files.first { $0.deletingPathExtension().lastPathComponent == fileId }
    }

    private func directorySize(at url: URL) -> Int64 {
        guard let files = try? fileManager.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else {
            return 0
        }
        return files.reduce(0) { sum, fileURL in
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sum + Int64(size)
        }
    }

    private func saveArtworkIfPresent(_ data: Data?, trackID: String) -> String? {
        guard let data, !data.isEmpty else { return nil }
        let artworkDir = documentsDirectory.appendingPathComponent("Artwork", isDirectory: true)
        try? fileManager.createDirectory(at: artworkDir, withIntermediateDirectories: true)
        let safeID = trackID.replacingOccurrences(of: "/", with: "_")
        let filename = "\(safeID).jpg"
        let destination = artworkDir.appendingPathComponent(filename)
        do {
            try data.write(to: destination, options: .atomic)
            return "Artwork/\(filename)"
        } catch {
            return nil
        }
    }

    enum DriveError: LocalizedError {
        case notSignedIn
        case missingFileID
        case notAnAudioFile

        var errorDescription: String? {
            switch self {
            case .notSignedIn:
                return "Please sign in with your Google account to access Google Drive."
            case .missingFileID:
                return "Invalid Google Drive file identifier."
            case .notAnAudioFile:
                return "The selected Google Drive item is not an audio file."
            }
        }
    }
}
