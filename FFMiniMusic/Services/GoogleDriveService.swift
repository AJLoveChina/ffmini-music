import CryptoKit
import Foundation
import GoogleSignIn
import Observation
import Security
import UIKit

enum DriveBatchHTTP {
    static let endpointURL = URL(string: "https://www.googleapis.com/batch/drive/v3")!
    static let maxBatchSize = 50

    struct SubRequest: Equatable, Sendable {
        let contentID: String
        let method: String
        let pathAndQuery: String
        let body: Data?
        let contentType: String?

        init(
            contentID: String,
            method: String,
            pathAndQuery: String,
            body: Data? = nil,
            contentType: String? = nil
        ) {
            self.contentID = contentID
            self.method = method
            self.pathAndQuery = pathAndQuery
            self.body = body
            self.contentType = contentType
        }
    }

    struct SubResponse: Equatable, Sendable {
        let contentID: String
        let statusCode: Int
        let body: Data
    }

    static func buildMultipartBody(
        requests: [SubRequest],
        boundary: String
    ) -> Data {
        var data = Data()
        for req in requests {
            data.append(Data("--\(boundary)\r\n".utf8))
            data.append(Data("Content-Type: application/http\r\n".utf8))
            data.append(Data("Content-ID: <\(req.contentID)>\r\n\r\n".utf8))
            data.append(Data("\(req.method) \(req.pathAndQuery) HTTP/1.1\r\n".utf8))
            if let contentType = req.contentType {
                data.append(Data("Content-Type: \(contentType)\r\n".utf8))
            }
            if let body = req.body, !body.isEmpty {
                data.append(Data("Content-Length: \(body.count)\r\n\r\n".utf8))
                data.append(body)
                data.append(Data("\r\n".utf8))
            } else {
                data.append(Data("\r\n".utf8))
            }
        }
        data.append(Data("--\(boundary)--\r\n".utf8))
        return data
    }

    static func extractBoundary(fromContentType contentType: String?) -> String? {
        guard let contentType else { return nil }
        for segment in contentType.split(separator: ";") {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("boundary=") {
                var value = String(trimmed.dropFirst("boundary=".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
                    value = String(value.dropFirst().dropLast())
                }
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    static func normalizeResponseContentID(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("<") && value.hasSuffix(">") && value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        }
        if value.lowercased().hasPrefix("response-") {
            value = String(value.dropFirst("response-".count))
        }
        if value.hasPrefix("<") && value.hasSuffix(">") && value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        }
        return value
    }

    static func parseMultipartResponse(
        data: Data,
        boundary: String
    ) -> [SubResponse] {
        guard !boundary.isEmpty,
              let rawString = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return []
        }

        let delimiter = "--\(boundary)"
        let parts = rawString.components(separatedBy: delimiter)
        var responses: [SubResponse] = []

        for rawPart in parts {
            let trimmedPart = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedPart.isEmpty || trimmedPart == "--" {
                continue
            }

            guard let outerSplit = splitHeadersAndBody(trimmedPart) else { continue }
            var contentID = ""
            for line in outerSplit.headers.components(separatedBy: .newlines) {
                let cleanedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if let colonIdx = cleanedLine.firstIndex(of: ":") {
                    let headerName = cleanedLine[..<colonIdx]
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    if headerName == "content-id" {
                        let rawValue = String(cleanedLine[cleanedLine.index(after: colonIdx)...])
                        contentID = normalizeResponseContentID(rawValue)
                    }
                }
            }

            let innerHTTP = outerSplit.body.trimmingCharacters(in: .newlines)
            guard !innerHTTP.isEmpty else { continue }

            let innerSplit = splitHeadersAndBody(innerHTTP)
            let innerHeaderSection = innerSplit?.headers ?? innerHTTP
            let innerBodyText = (innerSplit?.body ?? "").trimmingCharacters(in: .newlines)

            let headerLines = innerHeaderSection.components(separatedBy: .newlines)
            guard let statusLine = headerLines.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let statusCode = parseHTTPStatusCode(statusLine) else {
                continue
            }

            responses.append(
                SubResponse(
                    contentID: contentID,
                    statusCode: statusCode,
                    body: Data(innerBodyText.utf8)
                )
            )
        }

        return responses
    }

    private static func splitHeadersAndBody(_ text: String) -> (headers: String, body: String)? {
        let crlfRange = text.range(of: "\r\n\r\n")
        let lfRange = text.range(of: "\n\n")
        let chosen: Range<String.Index>?
        switch (crlfRange, lfRange) {
        case let (a?, b?):
            chosen = a.lowerBound <= b.lowerBound ? a : b
        case let (a?, nil):
            chosen = a
        case let (nil, b?):
            chosen = b
        case (nil, nil):
            chosen = nil
        }
        guard let range = chosen else { return nil }
        return (String(text[..<range.lowerBound]), String(text[range.upperBound...]))
    }

    private static func parseHTTPStatusCode(_ statusLine: String) -> Int? {
        let tokens = statusLine.split(separator: " ")
        guard tokens.count >= 2, tokens[0].uppercased().hasPrefix("HTTP/") else {
            return nil
        }
        return Int(tokens[1])
    }
}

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

    static func foldersOnlyQuery(folderID: String) -> String {
        let safeID = escapeQueryValue(folderID)
        return "'\(safeID)' in parents and trashed = false and mimeType = '\(DriveItem.folderMimeType)'"
    }

    static func audioFilesOnlyQuery(folderID: String) -> String {
        let safeID = escapeQueryValue(folderID)
        return "'\(safeID)' in parents and trashed = false and (\(audioFilterClause))"
    }

    static func audioSearchQuery(keyword: String) -> String {
        let safeKeyword = escapeQueryValue(keyword.trimmingCharacters(in: .whitespacesAndNewlines))
        return "trashed = false and (\(audioFilterClause)) and name contains '\(safeKeyword)'"
    }
}

struct DriveFileListResponse: Decodable, Sendable {
    struct RawFile: Decodable, Sendable {
        let id: String?
        let name: String?
        let mimeType: String?
        let size: Int64?
        let modifiedTime: String?
        let fileExtension: String?
        let parents: [String]?
        let trashed: Bool?

        private enum CodingKeys: String, CodingKey {
            case id, name, mimeType, size, modifiedTime, fileExtension, parents, trashed
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.id = try container.decodeIfPresent(String.self, forKey: .id)
            self.name = try container.decodeIfPresent(String.self, forKey: .name)
            self.mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType)
            self.modifiedTime = try container.decodeIfPresent(String.self, forKey: .modifiedTime)
            self.fileExtension = try container.decodeIfPresent(String.self, forKey: .fileExtension)
            self.parents = try container.decodeIfPresent([String].self, forKey: .parents)
            self.trashed = try container.decodeIfPresent(Bool.self, forKey: .trashed)

            if let intVal = try? container.decodeIfPresent(Int64.self, forKey: .size) {
                self.size = intVal
            } else if let strVal = try? container.decodeIfPresent(String.self, forKey: .size) {
                self.size = Int64(strVal)
            } else {
                self.size = nil
            }
        }

        func toDriveItem() -> DriveItem? {
            guard let id, let name, let mimeType else { return nil }
            let fractionalFormatter = ISO8601DateFormatter()
            fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let standardFormatter = ISO8601DateFormatter()
            standardFormatter.formatOptions = [.withInternetDateTime]
            let parsedDate: Date? = modifiedTime.flatMap {
                fractionalFormatter.date(from: $0) ?? standardFormatter.date(from: $0)
            }
            return DriveItem(
                id: id,
                name: name,
                mimeType: mimeType,
                size: size,
                modifiedTime: parsedDate,
                fileExtension: fileExtension
            )
        }
    }

    let nextPageToken: String?
    let files: [RawFile]?

    func toDriveItems(includeFolders: Bool) -> [DriveItem] {
        return (files ?? []).compactMap { file in
            guard let item = file.toDriveItem() else { return nil }
            if item.isFolder {
                return includeFolders ? item : nil
            }
            return item.isAudio ? item : nil
        }
    }
}

private struct DriveAPIErrorEnvelope: Decodable {
    struct Item: Decodable {
        let reason: String?
        let message: String?
    }
    struct Body: Decodable {
        let code: Int?
        let message: String?
        let errors: [Item]?
    }
    let error: Body?
}

@MainActor
private final class UploadBackgroundTaskGuard {
    private var taskID: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        taskID = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            Task { @MainActor in
                self?.end()
            }
        }
    }

    func end() {
        guard taskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(taskID)
        taskID = .invalid
    }
}

/// Thread-safe `URLSessionTaskDelegate` that reports upload byte progress for `URLSession.upload(for:fromFile:delegate:)`,
/// throttled to avoid excessive main-thread UI updates.
private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var isInvalidated = false
    private var lastReportedTime: CFAbsoluteTime = 0
    private var lastReportedFraction: Double = -1
    private let expectedSize: Int64
    private let minIntervalSeconds: CFAbsoluteTime
    private let onProgress: @Sendable (Double) -> Void

    init(
        expectedSize: Int64,
        minIntervalSeconds: CFAbsoluteTime = 0.12,
        onProgress: @escaping @Sendable (Double) -> Void
    ) {
        self.expectedSize = expectedSize
        self.minIntervalSeconds = minIntervalSeconds
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        let denominator = totalBytesExpectedToSend > 0 ? totalBytesExpectedToSend : expectedSize
        guard denominator > 0 else { return }
        let fraction = min(1.0, max(0.0, Double(totalBytesSent) / Double(denominator)))

        let now = CFAbsoluteTimeGetCurrent()
        let shouldEmit: Bool
        lock.lock()
        if isInvalidated {
            shouldEmit = false
        } else {
            let elapsed = now - lastReportedTime
            let delta = abs(fraction - lastReportedFraction)
            if fraction >= 1.0 || lastReportedFraction < 0 || (elapsed >= minIntervalSeconds && delta >= 0.01) {
                lastReportedTime = now
                lastReportedFraction = fraction
                shouldEmit = true
            } else {
                shouldEmit = false
            }
        }
        lock.unlock()

        if shouldEmit {
            onProgress(fraction)
        }
    }

    func invalidate() {
        lock.lock()
        isInvalidated = true
        lock.unlock()
    }
}

/// Thread-safe `URLSessionTaskDelegate` that observes download progress via KVO for `URLSession.download(for:delegate:)`,
/// throttled to avoid main-thread storms during high-bandwidth streams.
private final class DownloadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var observation: NSKeyValueObservation?
    private var isInvalidated = false
    private var lastReportedTime: CFAbsoluteTime = 0
    private var lastReportedFraction: Double = -1
    private let expectedSize: Int64?
    private let minIntervalSeconds: CFAbsoluteTime
    private let onProgress: @Sendable (Double) -> Void

    init(
        expectedSize: Int64?,
        minIntervalSeconds: CFAbsoluteTime = 0.15,
        onProgress: @escaping @Sendable (Double) -> Void
    ) {
        self.expectedSize = expectedSize
        self.minIntervalSeconds = minIntervalSeconds
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let expected = expectedSize
        let callback = onProgress
        let minInterval = minIntervalSeconds
        let obs = task.observe(\.countOfBytesReceived, options: [.new]) { [weak self] task, _ in
            guard let self else { return }
            let received = task.countOfBytesReceived
            let denominator = task.countOfBytesExpectedToReceive > 0
                ? task.countOfBytesExpectedToReceive
                : (expected ?? 0)
            guard denominator > 0 else { return }
            let fraction = min(1.0, max(0.0, Double(received) / Double(denominator)))

            let now = CFAbsoluteTimeGetCurrent()
            let shouldEmit: Bool
            self.lock.lock()
            if self.isInvalidated {
                shouldEmit = false
            } else {
                let elapsed = now - self.lastReportedTime
                let delta = abs(fraction - self.lastReportedFraction)
                if fraction >= 1.0 || self.lastReportedFraction < 0 || (elapsed >= minInterval && delta >= 0.01) {
                    self.lastReportedTime = now
                    self.lastReportedFraction = fraction
                    shouldEmit = true
                } else {
                    shouldEmit = false
                }
            }
            self.lock.unlock()

            if shouldEmit {
                callback(fraction)
            }
        }
        lock.lock()
        if isInvalidated {
            lock.unlock()
            obs.invalidate()
            return
        }
        observation = obs
        lock.unlock()
    }

    func invalidate() {
        lock.lock()
        isInvalidated = true
        let obs = observation
        observation = nil
        lock.unlock()
        obs?.invalidate()
    }

    deinit {
        observation?.invalidate()
    }
}

enum CacheSizeOption: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case mb200 = "200"
    case mb500 = "500"
    case mb1000 = "1000"
    case mb2000 = "2000"
    case unlimited = "unlimited"

    static let `default`: CacheSizeOption = .mb1000
    static let finiteCases: [CacheSizeOption] = [.mb200, .mb500, .mb1000, .mb2000]

    var id: String { rawValue }

    var megabytes: Int? {
        switch self {
        case .mb200: return 200
        case .mb500: return 500
        case .mb1000: return 1000
        case .mb2000: return 2000
        case .unlimited: return nil
        }
    }

    var byteLimit: Int64? {
        megabytes.map { Int64($0) * 1_000_000 }
    }

    var isUnlimited: Bool {
        self == .unlimited
    }

    var isDefault: Bool {
        self == Self.default
    }

    /// Clean display label for rows, alerts, and summary text (e.g., "1000 MB", "Unlimited").
    var displayName: String {
        switch self {
        case .mb200: return "200 MB"
        case .mb500: return "500 MB"
        case .mb1000: return "1000 MB"
        case .mb2000: return "2000 MB"
        case .unlimited: return "Unlimited"
        }
    }

    /// Picker menu label showing "(Default)" on the 1000 MB default option.
    var menuLabel: String {
        isDefault ? "\(displayName) (Default)" : displayName
    }

    /// Migrates a legacy saved MB cap (e.g., 100, 250, 5000) to the nearest valid preset.
    static func migrated(fromLegacyMB legacyMB: Int) -> CacheSizeOption {
        guard legacyMB > 0 else { return .default }
        if let exact = finiteCases.first(where: { $0.megabytes == legacyMB }) {
            return exact
        }
        // Values above the highest finite preset (e.g., 5 GB, 10 GB, 20 GB) migrate to Unlimited
        // so returning users do not lose already-downloaded tracks on upgrade.
        if legacyMB > 2000 {
            return .unlimited
        }

        var best: CacheSizeOption = .default
        var bestDistance = Int.max
        for option in finiteCases {
            guard let mb = option.megabytes else { continue }
            let distance = abs(mb - legacyMB)
            if distance < bestDistance || (distance == bestDistance && mb > (best.megabytes ?? 0)) {
                best = option
                bestDistance = distance
            }
        }
        return best
    }
}

@MainActor
@Observable
final class GoogleDriveService: DriveAudioResolving {
    private static let driveFilesEndpoint = "https://www.googleapis.com/drive/v3/files"
    static let maxCacheSizeOptionDefaultsKey = "maxCacheSizeOption"
    static let legacyMaxCacheSizeMBDefaultsKey = "ffmini.drive.maxCacheSizeMB"
    static let minimumAvailableStorageBytes: Int64 = 1_000_000_000
    static let lowStorageWarningThresholdBytes: Int64 = 2_000_000_000
    static let localUploadsRootFolderName = "FFmini Music"
    static let localUploadsSubfolderName = "Local Uploads"
    static let localUploadsAlbumName = "Local Uploads"
    static let localUploadsDisplayPath = "FFmini Music / Local Uploads"

    struct LocalUploadProgress: Equatable, Sendable {
        let currentIndex: Int
        let totalCount: Int
        let trackID: String
        let trackTitle: String
        let trackFraction: Double

        var overallFraction: Double {
            guard totalCount > 0 else { return 0 }
            let completed = Double(max(0, currentIndex - 1))
            let clampedTrack = min(1.0, max(0.0, trackFraction))
            return min(1.0, max(0.0, (completed + clampedTrack) / Double(totalCount)))
        }
    }

    struct FailedLocalUpload: Identifiable, Sendable {
        var id: String { track.id }
        let track: Track
        let reason: String
    }

    struct ConvertedLocalUpload: Sendable {
        let originalLocalTrackID: String
        let convertedTrack: Track
        let uploadedItem: DriveItem
    }

    struct LocalUploadBatchResult: Sendable {
        let folderID: String
        let folderDisplayPath: String
        let converted: [ConvertedLocalUpload]
        let failed: [FailedLocalUpload]
        let wasCancelled: Bool
    }

    struct StagedDirectUploadFile: Identifiable, Sendable {
        let id: String
        let stagedURL: URL
        let originalFileName: String
        let title: String
        let artist: String
        let album: String
        let duration: TimeInterval
        let mimeType: String
        let fileExtension: String
        let fileSize: Int64?
        let artworkData: Data?
    }

    struct FailedDirectUpload: Identifiable, Sendable {
        var id: String { file.id }
        let file: StagedDirectUploadFile
        let reason: String
    }

    struct DirectUploadBatchResult: Sendable {
        let folderID: String
        let folderDisplayPath: String
        let uploadedTracks: [Track]
        let failed: [FailedDirectUpload]
        let wasCancelled: Bool
    }

    nonisolated static func deviceAvailableStorageBytes() -> Int64? {
        let homeURL = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? homeURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    nonisolated static func formatDeviceStorageBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useMB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }

    static func loadOrMigrateMaxCacheSizeOption(from userDefaults: UserDefaults) -> CacheSizeOption {
        if let savedRaw = userDefaults.string(forKey: maxCacheSizeOptionDefaultsKey) {
            if let option = CacheSizeOption(rawValue: savedRaw) {
                return option
            }
            if let parsedMB = Int(savedRaw) {
                let migrated = CacheSizeOption.migrated(fromLegacyMB: parsedMB)
                userDefaults.set(migrated.rawValue, forKey: maxCacheSizeOptionDefaultsKey)
                return migrated
            }
            userDefaults.set(CacheSizeOption.default.rawValue, forKey: maxCacheSizeOptionDefaultsKey)
            return .default
        }

        if userDefaults.object(forKey: legacyMaxCacheSizeMBDefaultsKey) != nil {
            let legacyMB = userDefaults.integer(forKey: legacyMaxCacheSizeMBDefaultsKey)
            let migrated = CacheSizeOption.migrated(fromLegacyMB: legacyMB)
            userDefaults.set(migrated.rawValue, forKey: maxCacheSizeOptionDefaultsKey)
            return migrated
        }

        return .default
    }

    private(set) var activeDownloads: [String: Double] = [:]
    private(set) var offlineFileIDs: Set<String> = []
    private(set) var cachedFileIDs: Set<String> = []
    private(set) var driveAlbums: [DriveAlbum] = []
    private(set) var refreshingAlbumIDs: Set<String> = []
    private(set) var maxCacheSizeOption: CacheSizeOption
    private(set) var isCachingPausedForLowStorage: Bool = false
    private(set) var catalogRevision: Int = 0

    /// Optional byte-level override for unit tests so eviction can be tested with tiny files.
    var maxCacheBytesOverrideForTesting: Int64?

    /// Effective byte cap, or `nil` when `Unlimited` is active (and no test override is set).
    var maxCacheSizeBytes: Int64? {
        if let override = maxCacheBytesOverrideForTesting {
            return override
        }
        return maxCacheSizeOption.byteLimit
    }

    var totalCacheSizeBytes: Int64 {
        cacheSizeBytes() + offlineSizeBytes()
    }

    private var activeDownloadTokens: [String: UUID] = [:]
    private var currentUser: GIDGoogleUser?
    private let accessTokenProvider: (@MainActor () async throws -> String)?
    private var ensureSignedInHandler: (@MainActor () async -> Void)?
    private let availableStorageBytesProvider: () -> Int64?
    private let session: URLSession
    private let userDefaults: UserDefaults
    private let fileManager = FileManager.default
    private let cacheDirectory: URL
    private let offlineDirectory: URL
    private let documentsDirectory: URL
    private weak var libraryService: LocalMusicLibraryService?
    private var offlineFilenamesByID: [String: String] = [:]

    private var driveAlbumsIndexURL: URL {
        documentsDirectory.appendingPathComponent("drive_albums.json")
    }

    init(
        cacheDirectory: URL? = nil,
        documentsDirectory: URL = Track.documentsDirectory,
        libraryService: LocalMusicLibraryService? = nil,
        session: URLSession = .shared,
        userDefaults: UserDefaults = .standard,
        accessTokenProvider: (@MainActor () async throws -> String)? = nil,
        availableStorageBytesProvider: @escaping () -> Int64? = { GoogleDriveService.deviceAvailableStorageBytes() }
    ) {
        let defaultCacheRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        self.cacheDirectory = cacheDirectory ?? defaultCacheRoot.appendingPathComponent("DriveAudioCache", isDirectory: true)
        self.documentsDirectory = documentsDirectory
        self.offlineDirectory = documentsDirectory.appendingPathComponent("DriveOffline", isDirectory: true)
        self.libraryService = libraryService
        self.session = session
        self.userDefaults = userDefaults
        self.accessTokenProvider = accessTokenProvider
        self.availableStorageBytesProvider = availableStorageBytesProvider
        self.maxCacheSizeOption = Self.loadOrMigrateMaxCacheSizeOption(from: userDefaults)

        ensureDirectoriesExist()
        refreshStorageIndexes()
        loadDriveAlbums()
    }

    func attachLibraryService(_ library: LocalMusicLibraryService) {
        self.libraryService = library
    }

    func updateAuthorizer(from user: GIDGoogleUser?) {
        self.currentUser = user
    }

    func setEnsureSignedInHandler(_ handler: @escaping @MainActor () async -> Void) {
        self.ensureSignedInHandler = handler
    }

    private func ensureDirectoriesExist() {
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: offlineDirectory, withIntermediateDirectories: true)
        excludeFromBackup(offlineDirectory)
    }

    private func excludeFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    func refreshStorageIndexes() {
        let offlineMap = indexedFilenamesByID(in: offlineDirectory)
        let newOfflineIDs = Set(offlineMap.keys)
        let newCachedIDs = Set(indexedFilenamesByID(in: cacheDirectory).keys)
        let didChange = offlineFilenamesByID != offlineMap
            || offlineFileIDs != newOfflineIDs
            || cachedFileIDs != newCachedIDs
        offlineFilenamesByID = offlineMap
        offlineFileIDs = newOfflineIDs
        cachedFileIDs = newCachedIDs
        if didChange {
            catalogRevision &+= 1
        }
    }

    private func indexedFilenamesByID(in directory: URL) -> [String: String] {
        guard let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return [:]
        }
        var map: [String: String] = [:]
        map.reserveCapacity(files.count)
        for file in files {
            let key = file.deletingPathExtension().lastPathComponent
            map[key] = file.lastPathComponent
        }
        return map
    }

    func isDownloadedOffline(fileId: String) -> Bool {
        offlineFileIDs.contains(fileId)
    }

    func isCached(fileId: String) -> Bool {
        cachedFileIDs.contains(fileId)
    }

    func isAvailableOffline(fileId: String) -> Bool {
        offlineFileIDs.contains(fileId) || cachedFileIDs.contains(fileId)
    }

    // MARK: - Drive Albums Persistence & Management

    func loadDriveAlbums() {
        guard fileManager.fileExists(atPath: driveAlbumsIndexURL.path) else {
            driveAlbums = []
            catalogRevision &+= 1
            return
        }
        do {
            let data = try Data(contentsOf: driveAlbumsIndexURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            driveAlbums = try decoder.decode([DriveAlbum].self, from: data)
            catalogRevision &+= 1
        } catch {
            driveAlbums = []
            catalogRevision &+= 1
        }
    }

    private func saveDriveAlbums() {
        catalogRevision &+= 1
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(driveAlbums)
            try data.write(to: driveAlbumsIndexURL, options: .atomic)
        } catch {
            // Keep in-memory state consistent even if disk write fails.
        }
    }

    func saveDriveAlbum(_ album: DriveAlbum) {
        if let index = driveAlbums.firstIndex(where: { $0.id == album.id }) {
            driveAlbums[index] = album
        } else {
            driveAlbums.insert(album, at: 0)
        }
        saveDriveAlbums()
    }

    func removeDriveAlbum(id: String) {
        driveAlbums.removeAll { $0.id == id }
        saveDriveAlbums()
    }

    func isRefreshingAlbum(id: String) -> Bool {
        refreshingAlbumIDs.contains(id)
    }

    func driveItem(forFileID fileId: String) -> (item: DriveItem, albumName: String)? {
        for album in driveAlbums {
            if let item = album.items.first(where: { $0.id == fileId }) {
                return (item, album.name)
            }
        }
        return nil
    }

    func driveItemDetails(forFileID fileId: String) -> (item: DriveItem, albumID: String, albumName: String)? {
        for album in driveAlbums {
            if let item = album.items.first(where: { $0.id == fileId }) {
                return (item, album.id, album.name)
            }
        }
        return nil
    }

    /// Best-effort folder name lookup (only succeeds if the folder itself is accessible under `drive.file`).
    func tryFetchFolderName(folderID: String) async -> String? {
        guard !folderID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return try? await fetchFolderName(folderID: folderID)
    }

    struct PickedFilesAdditionResult: Sendable {
        let album: DriveAlbum
        let addedTrackIDs: [String]
        let skippedDuplicateCount: Int
    }

    /// Saves or merges audio files selected via Google Picker into a Drive album,
    /// placing newly added tracks at the top with a current `dateAdded` timestamp.
    /// Enriches missing metadata (exact file size, modified date, extension) using the newly granted `drive.file` access.
    @discardableResult
    func addPickedFiles(
        _ items: [DriveItem],
        albumName: String,
        existingAlbumID: String? = nil
    ) async -> DriveAlbum {
        await addPickedFilesWithSummary(
            items,
            albumName: albumName,
            existingAlbumID: existingAlbumID
        ).album
    }

    func addPickedFilesWithSummary(
        _ items: [DriveItem],
        albumName: String,
        existingAlbumID: String? = nil
    ) async -> PickedFilesAdditionResult {
        let audioItems = items.filter(\.isAudio)
        var enriched: [DriveItem] = []
        enriched.reserveCapacity(audioItems.count)

        for item in audioItems {
            if item.size == nil || item.size == 0 || item.modifiedTime == nil {
                if let fetched = try? await fetchFileMetadata(fileId: item.id),
                   fetched.trashed != true,
                   let fresh = fetched.toDriveItem() {
                    enriched.append(fresh)
                    continue
                }
            }
            enriched.append(item)
        }

        let now = Date()
        let cleanedName = CJKTextDecoder.repairMojibakeIfNeeded(
            albumName.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let resolvedName = cleanedName.isEmpty ? "Google Drive Music" : cleanedName

        if let existingAlbumID,
           let idx = driveAlbums.firstIndex(where: { $0.id == existingAlbumID }) {
            var updated = driveAlbums[idx]
            var seen = Set(updated.items.map(\.id))
            var newlyAdded: [DriveItem] = []
            var skippedDuplicateCount = 0

            for item in enriched {
                let trackID = "gdrive-\(item.id)"
                if let library = libraryService, library.isTrackDeleted(id: trackID) {
                    library.restoreDeletedTrack(id: trackID)
                    updated.items.removeAll { $0.id == item.id }
                    seen.remove(item.id)
                }
                if seen.insert(item.id).inserted {
                    newlyAdded.append(item)
                } else {
                    skippedDuplicateCount += 1
                }
            }

            let stampedNew: [DriveItem] = newlyAdded.enumerated().map { offset, item in
                var copy = item
                copy.dateAdded = now.addingTimeInterval(Double(newlyAdded.count - offset) * 0.001)
                return copy
            }
            updated.items.insert(contentsOf: stampedNew, at: 0)
            updated.lastRefreshed = now
            saveDriveAlbum(updated)
            return PickedFilesAdditionResult(
                album: updated,
                addedTrackIDs: stampedNew.map { "gdrive-\($0.id)" },
                skippedDuplicateCount: skippedDuplicateCount
            )
        }

        var seen = Set<String>()
        var uniqueItems: [DriveItem] = []
        var skippedDuplicateCount = 0
        for item in enriched {
            if seen.insert(item.id).inserted {
                uniqueItems.append(item)
            } else {
                skippedDuplicateCount += 1
            }
        }
        let stampedUnique: [DriveItem] = uniqueItems.enumerated().map { offset, item in
            var copy = item
            copy.dateAdded = now.addingTimeInterval(Double(uniqueItems.count - offset) * 0.001)
            return copy
        }
        let album = DriveAlbum(
            id: "picker-\(UUID().uuidString)",
            name: resolvedName,
            items: stampedUnique,
            dateAdded: now,
            lastRefreshed: now
        )
        saveDriveAlbum(album)
        return PickedFilesAdditionResult(
            album: album,
            addedTrackIDs: stampedUnique.map { "gdrive-\($0.id)" },
            skippedDuplicateCount: skippedDuplicateCount
        )
    }

    @discardableResult
    func addDriveAlbum(folder: DriveFolderCrumb) async throws -> DriveAlbum {
        refreshingAlbumIDs.insert(folder.id)
        defer { refreshingAlbumIDs.remove(folder.id) }

        let audioItems = try await listAllAudioFiles(inFolder: folder.id)
        let now = Date()
        let existingDateAdded = driveAlbums.first(where: { $0.id == folder.id })?.dateAdded ?? now
        let album = DriveAlbum(
            id: folder.id,
            name: CJKTextDecoder.repairMojibakeIfNeeded(folder.name),
            items: audioItems,
            dateAdded: existingDateAdded,
            lastRefreshed: now
        )
        saveDriveAlbum(album)
        return album
    }

    /// Refreshes a Drive album safely under minimal `drive.file` permissions by checking each
    /// tracked audio file directly (updating renamed/resized files and pruning files that were
    /// trashed or deleted on Google Drive, without wiping picked tracks).
    @discardableResult
    func refreshDriveAlbum(id: String) async throws -> DriveAlbum {
        guard let existing = driveAlbums.first(where: { $0.id == id }) else {
            throw DriveError.albumNotFound
        }

        refreshingAlbumIDs.insert(id)
        defer { refreshingAlbumIDs.remove(id) }

        var refreshedItems: [DriveItem] = []
        refreshedItems.reserveCapacity(existing.items.count)
        var succeededCount = 0
        var lastError: Error?

        for item in existing.items {
            do {
                let raw = try await fetchFileMetadata(fileId: item.id)
                succeededCount += 1
                if raw.trashed == true {
                    continue
                }
                if var updatedItem = raw.toDriveItem() {
                    updatedItem.dateAdded = item.dateAdded
                    refreshedItems.append(updatedItem)
                } else {
                    refreshedItems.append(item)
                }
            } catch let DriveError.apiError(statusCode, _) where statusCode == 404 {
                // File was permanently deleted or unshared in Google Drive.
                succeededCount += 1
                continue
            } catch {
                lastError = error
                refreshedItems.append(item)
            }
        }

        if !existing.items.isEmpty && succeededCount == 0, let lastError {
            throw lastError
        }

        var updated = existing
        updated.items = refreshedItems
        updated.lastRefreshed = Date()
        saveDriveAlbum(updated)
        return updated
    }

    private func fetchFileMetadata(
        fileId: String,
        overrideAccessToken: String? = nil
    ) async throws -> DriveFileListResponse.RawFile {
        let encodedID = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        guard var components = URLComponents(string: "\(Self.driveFilesEndpoint)/\(encodedID)") else {
            throw DriveError.invalidRequestURL
        }
        components.queryItems = [
            URLQueryItem(name: "fields", value: "id,name,mimeType,size,modifiedTime,fileExtension,parents,trashed"),
            URLQueryItem(name: "supportsAllDrives", value: "true")
        ]
        guard let url = components.url else {
            throw DriveError.invalidRequestURL
        }

        let data = try await performAuthorizedDataRequest(url: url, overrideAccessToken: overrideAccessToken)
        return try JSONDecoder().decode(DriveFileListResponse.RawFile.self, from: data)
    }

    // MARK: - First-Party Mobile OAuth Google Picker (trigger_onepick)

    static let googleOAuthAuthorizationEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    static let googleOAuthTokenEndpoint = "https://oauth2.googleapis.com/token"
    static let pickerAllowedMimeTypes: [String] = [
        DriveItem.folderMimeType,
        "audio/mpeg",
        "audio/mp3",
        "audio/mp4",
        "audio/m4a",
        "audio/x-m4a",
        "audio/aac",
        "audio/x-aac",
        "audio/flac",
        "audio/x-flac",
        "audio/wav",
        "audio/x-wav",
        "audio/wave",
        "audio/aiff",
        "audio/x-aiff",
        "audio/alac",
        "audio/ogg",
        "audio/x-caf"
    ]

    struct PKCEPair: Equatable, Sendable {
        let verifier: String
        let challenge: String
    }

    enum MobileOAuthPickerCallbackResult: Equatable, Sendable {
        case picked(code: String, fileIDs: [String])
        case cancelled
        case error(String)
    }

    private struct OAuthTokenExchangeResponse: Decodable {
        let accessToken: String?
        let error: String?
        let errorDescription: String?

        private enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case error
            case errorDescription = "error_description"
        }
    }

    static func generatePKCEPair() -> PKCEPair {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let rawData: Data
        if status == errSecSuccess {
            rawData = Data(bytes)
        } else {
            rawData = Data((UUID().uuidString + UUID().uuidString).utf8)
        }
        let verifier = encodeBase64URL(rawData)
        return PKCEPair(verifier: verifier, challenge: pkceChallenge(for: verifier))
    }

    static func pkceChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return encodeBase64URL(Data(digest))
    }

    static func mobileOAuthPickerRedirectURI(forReversedClientID reversedClientID: String) -> String {
        let trimmed = reversedClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return "\(trimmed):/oauth2redirect/picker"
    }

    /// Builds Google's official first-party mobile/desktop OAuth Picker URL (`trigger_onepick=true`)
    /// so `ASWebAuthenticationSession` navigates directly to `accounts.google.com` without any
    /// cross-origin iframe (avoiding Safari ITP third-party cookie blocks on iOS).
    static func buildMobileOAuthPickerURL(
        clientID: String,
        reversedClientID: String,
        state: String,
        codeChallenge: String,
        loginHint: String? = nil,
        mimeTypes: [String] = pickerAllowedMimeTypes
    ) -> URL? {
        let trimmedClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let redirectURI = mobileOAuthPickerRedirectURI(forReversedClientID: reversedClientID)
        let trimmedState = state.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedChallenge = codeChallenge.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty,
              !redirectURI.isEmpty,
              !trimmedState.isEmpty,
              !trimmedChallenge.isEmpty,
              var components = URLComponents(string: googleOAuthAuthorizationEndpoint) else {
            return nil
        }

        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "client_id", value: trimmedClientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: GoogleAuthService.driveFileScope),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "trigger_onepick", value: "true"),
            URLQueryItem(name: "allow_multiple", value: "true"),
            URLQueryItem(name: "code_challenge", value: trimmedChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: trimmedState)
        ]

        let cleanedMimeTypes = mimeTypes
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanedMimeTypes.isEmpty {
            queryItems.append(URLQueryItem(name: "mimetypes", value: cleanedMimeTypes.joined(separator: ",")))
        }

        if let hint = loginHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            queryItems.append(URLQueryItem(name: "login_hint", value: hint))
        }

        components.queryItems = queryItems
        return components.url
    }

    static func parseMobileOAuthPickerCallbackURL(
        _ url: URL,
        expectedState: String
    ) -> MobileOAuthPickerCallbackResult {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .error("Received an invalid callback URL from Google Drive.")
        }

        let queryItems = components.queryItems ?? []
        let params = Dictionary(
            queryItems.compactMap { item -> (String, String)? in
                guard let value = item.value else { return nil }
                return (item.name, value)
            },
            uniquingKeysWith: { _, latest in latest }
        )

        let returnedState = params["state"] ?? ""
        guard !expectedState.isEmpty, returnedState == expectedState else {
            return .error("Could not verify your Google Drive session. Please try again.")
        }

        if let error = params["error"]?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
            if error == "access_denied" {
                return .cancelled
            }
            let detail = params["error_description"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .error((detail?.isEmpty == false) ? detail! : "Google Drive couldn't complete your request. Please try again.")
        }

        guard let code = params["code"]?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty else {
            return .error("Google Drive didn't finish connecting. Please try again.")
        }

        var fileIDs: [String] = []
        var seen = Set<String>()
        for item in queryItems where item.name == "picked_file_ids" {
            guard let rawValue = item.value else { continue }
            for part in rawValue.split(separator: ",") {
                let id = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if !id.isEmpty, seen.insert(id).inserted {
                    fileIDs.append(id)
                }
            }
        }

        return .picked(code: code, fileIDs: fileIDs)
    }

    /// Exchanges the PKCE authorization code returned by `trigger_onepick=true` at Google's token endpoint
    /// so the newly selected `drive.file` grants are finalized and returns a fresh access token.
    func exchangePickerAuthorizationCode(
        code: String,
        clientID: String,
        redirectURI: String,
        codeVerifier: String
    ) async throws -> String {
        guard let tokenURL = URL(string: Self.googleOAuthTokenEndpoint) else {
            throw DriveError.invalidRequestURL
        }

        let formPairs: [(String, String)] = [
            ("client_id", clientID),
            ("code", code),
            ("code_verifier", codeVerifier),
            ("grant_type", "authorization_code"),
            ("redirect_uri", redirectURI)
        ]
        let formBody = formPairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: Self.rfc3986Unreserved) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: Self.rfc3986Unreserved) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")

        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(formBody.utf8)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DriveError.invalidResponse
        }

        let decoded = try? JSONDecoder().decode(OAuthTokenExchangeResponse.self, from: data)
        guard (200...299).contains(http.statusCode),
              let token = decoded?.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            let detail = decoded?.errorDescription ?? decoded?.error ?? "Token exchange failed (HTTP \(http.statusCode))."
            throw DriveError.apiError(statusCode: http.statusCode, message: detail)
        }

        return token
    }

    /// Fetches Drive v3 metadata for each file ID returned by Google's mobile OAuth Picker (`picked_file_ids`).
    func resolvePickedFileIDs(
        _ fileIDs: [String],
        accessToken: String? = nil
    ) async throws -> PickedDocumentsResult {
        var audioItems: [DriveItem] = []
        var skippedCount = 0
        var firstParentID: String?
        var seenIDs = Set<String>()
        var succeededCount = 0
        var lastError: Error?

        for rawID in fileIDs {
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seenIDs.insert(id).inserted else { continue }

            do {
                let raw = try await fetchFileMetadata(fileId: id, overrideAccessToken: accessToken)
                succeededCount += 1
                guard raw.trashed != true, let item = raw.toDriveItem() else { continue }
                if item.isAudio {
                    audioItems.append(item)
                    if firstParentID == nil,
                       let parent = raw.parents?.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !parent.isEmpty {
                        firstParentID = parent
                    }
                } else {
                    skippedCount += 1
                }
            } catch {
                lastError = error
            }
        }

        if !seenIDs.isEmpty && succeededCount == 0, let lastError {
            throw lastError
        }

        return PickedDocumentsResult(
            audioItems: audioItems,
            skippedNonAudioCount: skippedCount,
            firstParentID: firstParentID
        )
    }

    private static let rfc3986Unreserved = CharacterSet.alphanumerics
        .union(CharacterSet(charactersIn: "-._~"))

    struct PickedDocumentsResult: Equatable, Sendable {
        let audioItems: [DriveItem]
        let skippedNonAudioCount: Int
        let firstParentID: String?
    }

    private static func encodeBase64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Browse & Search (Google Drive REST API v3 via URLSession)

    func listFolders(
        inFolder folderID: String = DriveFolderCrumb.root.id,
        pageToken: String? = nil
    ) async throws -> (items: [DriveItem], nextPageToken: String?) {
        let queryItems = Self.buildListQueryItems(
            q: DriveQueryBuilder.foldersOnlyQuery(folderID: folderID),
            orderBy: "name_natural",
            pageSize: 100,
            pageToken: pageToken
        )
        return try await executeListRequest(queryItems: queryItems, includeFolders: true)
    }

    func listAllAudioFiles(inFolder folderID: String) async throws -> [DriveItem] {
        var allAudio: [DriveItem] = []
        var nextToken: String?
        let maxPages = 20

        for _ in 0..<maxPages {
            let queryItems = Self.buildListQueryItems(
                q: DriveQueryBuilder.audioFilesOnlyQuery(folderID: folderID),
                orderBy: "name_natural",
                pageSize: 100,
                pageToken: nextToken
            )
            let page = try await executeListRequest(queryItems: queryItems, includeFolders: false)
            allAudio.append(contentsOf: page.items)
            guard let token = page.nextPageToken, !token.isEmpty else { break }
            nextToken = token
        }

        return allAudio
    }

    private func fetchFolderName(folderID: String) async throws -> String? {
        let encodedID = folderID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? folderID
        guard var components = URLComponents(string: "\(Self.driveFilesEndpoint)/\(encodedID)") else {
            throw DriveError.invalidRequestURL
        }
        components.queryItems = [
            URLQueryItem(name: "fields", value: "id,name"),
            URLQueryItem(name: "supportsAllDrives", value: "true")
        ]
        guard let url = components.url else {
            throw DriveError.invalidRequestURL
        }

        let data = try await performAuthorizedDataRequest(url: url)
        let decoded = try JSONDecoder().decode(DriveFileListResponse.RawFile.self, from: data)
        return decoded.name
    }

    func listItems(
        inFolder folderID: String = DriveFolderCrumb.root.id,
        pageToken: String? = nil
    ) async throws -> (items: [DriveItem], nextPageToken: String?) {
        let queryItems = Self.buildListQueryItems(
            q: DriveQueryBuilder.folderListingQuery(folderID: folderID),
            orderBy: "folder,name_natural",
            pageSize: 100,
            pageToken: pageToken
        )
        return try await executeListRequest(queryItems: queryItems, includeFolders: true)
    }

    func searchAudioFiles(
        keyword: String,
        pageToken: String? = nil
    ) async throws -> (items: [DriveItem], nextPageToken: String?) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ([], nil)
        }

        let queryItems = Self.buildListQueryItems(
            q: DriveQueryBuilder.audioSearchQuery(keyword: trimmed),
            orderBy: "modifiedTime desc",
            pageSize: 50,
            pageToken: pageToken
        )
        return try await executeListRequest(queryItems: queryItems, includeFolders: false)
    }

    static func buildListQueryItems(
        q: String,
        orderBy: String,
        pageSize: Int,
        pageToken: String?
    ) -> [URLQueryItem] {
        var items: [URLQueryItem] = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,size,modifiedTime,fileExtension)"),
            URLQueryItem(name: "orderBy", value: orderBy),
            URLQueryItem(name: "pageSize", value: String(pageSize)),
            URLQueryItem(name: "spaces", value: "drive"),
            URLQueryItem(name: "supportsAllDrives", value: "true"),
            URLQueryItem(name: "includeItemsFromAllDrives", value: "true")
        ]
        if let pageToken, !pageToken.isEmpty {
            items.append(URLQueryItem(name: "pageToken", value: pageToken))
        }
        return items
    }

    private func executeListRequest(
        queryItems: [URLQueryItem],
        includeFolders: Bool
    ) async throws -> (items: [DriveItem], nextPageToken: String?) {
        guard var components = URLComponents(string: Self.driveFilesEndpoint) else {
            throw DriveError.invalidRequestURL
        }
        components.queryItems = queryItems
        guard let url = components.url else {
            throw DriveError.invalidRequestURL
        }

        let data = try await performAuthorizedDataRequest(url: url)
        let decoded = try JSONDecoder().decode(DriveFileListResponse.self, from: data)
        let mapped = decoded.toDriveItems(includeFolders: includeFolders)
        return (mapped, decoded.nextPageToken)
    }

    // MARK: - Cache on Play & Offline Downloads

    func resolvePlayableURL(
        for track: Track,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        guard let fileId = track.driveFileId, !fileId.isEmpty else {
            throw DriveError.missingFileID
        }

        if let offlineURL = existingFileURL(forFileID: fileId, in: offlineDirectory) {
            touchFile(offlineURL)
            excludeFromBackup(offlineURL)
            return offlineURL
        }

        if let cachedURL = existingFileURL(forFileID: fileId, in: cacheDirectory) {
            touchFile(cachedURL)
            return cachedURL
        }

        try enforceDiskSpaceSafetyGuard(protectedFileIDs: [fileId])

        let ext = track.fileExtension ?? "mp3"
        let filename = "\(fileId).\(ext)"
        let destination = offlineDirectory.appendingPathComponent(filename)
        try await downloadMedia(fileId: fileId, expectedSize: track.fileSize, to: destination, progress: progress)
        excludeFromBackup(destination)
        touchFile(destination)

        var cachedTrack = track
        cachedTrack.localRelativePath = "DriveOffline/\(filename)"
        libraryService?.registerOfflineDriveTrack(cachedTrack)
        enforceCacheLimit(protectedFileIDs: [fileId])
        return destination
    }

    func downloadForOffline(item: DriveItem, albumName: String = "") async throws -> Track {
        guard item.isAudio else {
            throw DriveError.notAnAudioFile
        }

        let ext = item.inferredExtension ?? "mp3"
        let filename = "\(item.id).\(ext)"
        let offlineURL = offlineDirectory.appendingPathComponent(filename)

        if !fileManager.fileExists(atPath: offlineURL.path) {
            if let cachedURL = existingFileURL(forFileID: item.id, in: cacheDirectory) {
                do {
                    try fileManager.moveItem(at: cachedURL, to: offlineURL)
                } catch {
                    try fileManager.copyItem(at: cachedURL, to: offlineURL)
                    try? fileManager.removeItem(at: cachedURL)
                }
            } else {
                try enforceDiskSpaceSafetyGuard(protectedFileIDs: [item.id])
                try await downloadMedia(fileId: item.id, expectedSize: item.size, to: offlineURL) { _ in }
            }
        } else if let duplicateCachedURL = existingFileURL(forFileID: item.id, in: cacheDirectory) {
            try? fileManager.removeItem(at: duplicateCachedURL)
        }

        excludeFromBackup(offlineURL)
        touchFile(offlineURL)

        let metadata = await AudioMetadataExtractor.extract(from: offlineURL)
        let artworkPath = saveArtworkIfPresent(metadata.artworkData, trackID: "gdrive-\(item.id)")

        let matchedDriveAlbum = driveItemDetails(forFileID: item.id)
        let matchedAlbumDateAdded = matchedDriveAlbum.flatMap { details in
            driveAlbums.first(where: { $0.id == details.albumID })?.dateAdded
        }
        let preservedDateAdded = item.dateAdded
            ?? matchedDriveAlbum?.item.dateAdded
            ?? item.modifiedTime
            ?? matchedDriveAlbum?.item.modifiedTime
            ?? matchedAlbumDateAdded
            ?? Date()
        var track = item.toTrack(
            albumName: albumName,
            offlineRelativePath: "DriveOffline/\(filename)",
            dateAdded: preservedDateAdded
        )
        track.title = metadata.title ?? item.displayTitle
        track.artist = metadata.artist ?? ""
        track.album = metadata.album ?? albumName
        track.duration = metadata.duration
        track.artworkRelativePath = artworkPath

        libraryService?.registerOfflineDriveTrack(track)
        enforceCacheLimit(protectedFileIDs: [item.id])
        return track
    }

    func removeOfflineCopy(fileId: String) {
        if let url = existingFileURL(forFileID: fileId, in: offlineDirectory) {
            try? fileManager.removeItem(at: url)
        }
        if let cachedURL = existingFileURL(forFileID: fileId, in: cacheDirectory) {
            try? fileManager.removeItem(at: cachedURL)
        }
        libraryService?.removeOfflineDriveTrack(driveFileId: fileId)
        refreshStorageIndexes()
    }

    func setMaxCacheSizeOption(_ newOption: CacheSizeOption, protectedFileIDs: Set<String> = []) {
        maxCacheSizeOption = newOption
        userDefaults.set(newOption.rawValue, forKey: Self.maxCacheSizeOptionDefaultsKey)
        enforceCacheLimit(protectedFileIDs: protectedFileIDs)
    }

    /// Guards against filling the device's storage before caching or downloading a new track.
    /// If remaining device capacity is below 1 GB, triggers LRU eviction of least-recently-played
    /// cached tracks until at least 1 GB is free. If space remains below 1 GB, pauses automatic
    /// caching and throws `DriveError.insufficientStorage`.
    func enforceDiskSpaceSafetyGuard(protectedFileIDs: Set<String> = []) throws {
        guard let initialAvailable = availableStorageBytesProvider() else {
            isCachingPausedForLowStorage = false
            return
        }

        let threshold = Self.minimumAvailableStorageBytes
        if initialAvailable >= threshold {
            isCachingPausedForLowStorage = false
            return
        }

        var allEntries = deduplicatedCacheEntries()
        let reclaimed = evictLRUEntries(
            from: &allEntries,
            reclaimTargetBytes: threshold - initialAvailable,
            protectedFileIDs: protectedFileIDs
        )
        refreshStorageIndexes()

        let effectiveAvailable = max(
            initialAvailable + reclaimed,
            availableStorageBytesProvider() ?? (initialAvailable + reclaimed)
        )
        if effectiveAvailable < threshold {
            isCachingPausedForLowStorage = true
            throw DriveError.insufficientStorage
        }

        isCachingPausedForLowStorage = false
    }

    /// Enforces a single unified max cache budget across all cached and manually downloaded
    /// Google Drive tracks (`DriveOffline` and any legacy `DriveAudioCache` files).
    ///
    /// Eviction order:
    /// 1. Deduplicate any legacy `DriveAudioCache` copy that already exists in `DriveOffline`.
    /// 2. When a finite byte cap is active, evict least-recently-used tracks across the unified
    ///    pool equally, keeping them in the user's Library as cloud Drive tracks. (Skipped when
    ///    `Unlimited` is selected.)
    /// 3. Enforce the 1 GB device-storage safety guard so caching never fills the device.
    /// Files in `protectedFileIDs` (e.g., the currently playing or just-downloaded track) are spared.
    func enforceCacheLimit(protectedFileIDs: Set<String> = []) {
        var allEntries = deduplicatedCacheEntries()

        if let limit = maxCacheSizeBytes, limit > 0 {
            let totalBytes = allEntries.reduce(0) { $0 + $1.size }
            if totalBytes > limit {
                _ = evictLRUEntries(
                    from: &allEntries,
                    reclaimTargetBytes: totalBytes - limit,
                    protectedFileIDs: protectedFileIDs
                )
            }
        }

        if let available = availableStorageBytesProvider() {
            let threshold = Self.minimumAvailableStorageBytes
            if available < threshold {
                let reclaimed = evictLRUEntries(
                    from: &allEntries,
                    reclaimTargetBytes: threshold - available,
                    protectedFileIDs: protectedFileIDs
                )
                let effectiveAvailable = max(
                    available + reclaimed,
                    availableStorageBytesProvider() ?? (available + reclaimed)
                )
                isCachingPausedForLowStorage = effectiveAvailable < threshold
            } else {
                isCachingPausedForLowStorage = false
            }
        }

        refreshStorageIndexes()
    }

    private func deduplicatedCacheEntries() -> [CachedFileEntry] {
        let offlineEntries = cachedEntries(in: offlineDirectory, isOfflineDirectory: true)
        let offlineIDs = Set(offlineEntries.map(\.fileId))

        var allEntries: [CachedFileEntry] = offlineEntries
        for entry in cachedEntries(in: cacheDirectory, isOfflineDirectory: false) {
            if offlineIDs.contains(entry.fileId) {
                try? fileManager.removeItem(at: entry.url)
            } else {
                allEntries.append(entry)
            }
        }
        return allEntries
    }

    @discardableResult
    private func evictLRUEntries(
        from entries: inout [CachedFileEntry],
        reclaimTargetBytes: Int64,
        protectedFileIDs: Set<String>
    ) -> Int64 {
        guard reclaimTargetBytes > 0 else { return 0 }
        entries.sort { $0.lastUsed < $1.lastUsed }

        var reclaimed: Int64 = 0
        var surviving: [CachedFileEntry] = []
        surviving.reserveCapacity(entries.count)

        for entry in entries {
            if reclaimed < reclaimTargetBytes && !protectedFileIDs.contains(entry.fileId) {
                if (try? fileManager.removeItem(at: entry.url)) != nil {
                    reclaimed += entry.size
                    if entry.isOfflineDirectory {
                        libraryService?.removeOfflineDriveTrack(driveFileId: entry.fileId)
                    }
                    continue
                }
            }
            surviving.append(entry)
        }

        entries = surviving
        return reclaimed
    }

    struct CacheDownloadEstimate: Equatable, Sendable {
        let trackCount: Int
        let currentUsedBytes: Int64
        let estimatedDownloadBytes: Int64
        let maxCacheBytes: Int64?
        let unknownSizeCount: Int

        var isUnlimited: Bool {
            maxCacheBytes == nil
        }

        var projectedTotalBytes: Int64 {
            currentUsedBytes + estimatedDownloadBytes
        }

        var exceedsCacheLimit: Bool {
            guard trackCount > 0, let maxCacheBytes, maxCacheBytes > 0 else { return false }
            if projectedTotalBytes > maxCacheBytes {
                return true
            }
            if currentUsedBytes >= maxCacheBytes {
                return true
            }
            if unknownSizeCount > 0 && projectedTotalBytes >= maxCacheBytes {
                return true
            }
            return false
        }

        var batchAloneExceedsCacheLimit: Bool {
            guard let maxCacheBytes, maxCacheBytes > 0 else { return false }
            return estimatedDownloadBytes > maxCacheBytes
        }

        func higherCacheSizeOptions(
            from options: [CacheSizeOption] = CacheSizeOption.allCases
        ) -> [CacheSizeOption] {
            guard let maxCacheBytes, maxCacheBytes > 0 else { return [] }
            return options.filter { option in
                guard let byteLimit = option.byteLimit else {
                    return true
                }
                return byteLimit > maxCacheBytes
            }
        }

        func fitsWithinCacheLimit(option: CacheSizeOption) -> Bool {
            guard let candidateBytes = option.byteLimit else {
                return true
            }
            if currentUsedBytes >= candidateBytes {
                return false
            }
            if unknownSizeCount > 0 {
                return candidateBytes > projectedTotalBytes
            }
            return candidateBytes >= projectedTotalBytes
        }

        func minimumFittingCacheSizeOption(
            from options: [CacheSizeOption] = CacheSizeOption.allCases
        ) -> CacheSizeOption? {
            higherCacheSizeOptions(from: options).first { fitsWithinCacheLimit(option: $0) }
        }

        func recommendedCacheSizeOption(
            from options: [CacheSizeOption] = CacheSizeOption.allCases
        ) -> CacheSizeOption? {
            minimumFittingCacheSizeOption(from: options) ?? higherCacheSizeOptions(from: options).last
        }

        var hasMultipleHigherCacheOptions: Bool {
            higherCacheSizeOptions().count > 1
        }

        var warningMessage: String {
            let songsText = trackCount == 1 ? "song" : "songs"
            let limitText = maxCacheBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Unlimited"
            let usedText = ByteCountFormatter.string(fromByteCount: currentUsedBytes, countStyle: .file)

            guard estimatedDownloadBytes > 0 else {
                return "Your cache is already using \(usedText) of your \(limitText) max cache limit. Downloading \(trackCount) \(songsText) will exceed the limit and automatically remove older cached tracks."
            }

            let downloadText = ByteCountFormatter.string(fromByteCount: estimatedDownloadBytes, countStyle: .file)
            let projectedText = ByteCountFormatter.string(fromByteCount: projectedTotalBytes, countStyle: .file)
            let sizeQualifier = unknownSizeCount > 0 ? "at least \(downloadText)" : "about \(downloadText)"

            if batchAloneExceedsCacheLimit {
                return "Downloading \(trackCount) \(songsText) (\(sizeQualifier)) exceeds your \(limitText) max cache limit (currently using \(usedText)). Older cached tracks will be removed automatically during download, so not all of these songs can stay cached at once. You can raise the limit now or in Settings."
            }

            return "Downloading \(trackCount) \(songsText) (\(sizeQualifier)) will bring your cache to \(projectedText), exceeding your \(limitText) max cache limit. Older cached tracks will be removed automatically to stay within the limit."
        }
    }

    /// Estimates the cache impact of manually downloading the given Drive tracks so the UI can warn
    /// the user before starting if the download will hit or exceed the configured max cache limit.
    func estimateCacheImpact(for tracks: [Track]) -> CacheDownloadEstimate {
        var seenFileIDs = Set<String>()
        var pendingCount = 0
        var downloadBytes: Int64 = 0
        var unknownSizeCount = 0

        for track in tracks {
            guard track.source == .googleDrive,
                  let fileId = track.driveFileId,
                  !fileId.isEmpty,
                  seenFileIDs.insert(fileId).inserted else {
                continue
            }
            if track.localRelativePath != nil || isAvailableOffline(fileId: fileId) {
                continue
            }

            pendingCount += 1
            let resolvedSize = (track.fileSize ?? 0) > 0
                ? track.fileSize
                : driveItem(forFileID: fileId)?.item.size
            if let size = resolvedSize, size > 0 {
                downloadBytes += size
            } else {
                unknownSizeCount += 1
            }
        }

        return CacheDownloadEstimate(
            trackCount: pendingCount,
            currentUsedBytes: totalCacheSizeBytes,
            estimatedDownloadBytes: downloadBytes,
            maxCacheBytes: maxCacheSizeBytes,
            unknownSizeCount: unknownSizeCount
        )
    }

    func estimateCacheImpact(for items: [DriveItem]) -> CacheDownloadEstimate {
        estimateCacheImpact(for: items.map { $0.toTrack() })
    }

    private struct CachedFileEntry {
        let fileId: String
        let url: URL
        let size: Int64
        let lastUsed: Date
        let isOfflineDirectory: Bool
    }

    private func cachedEntries(in directory: URL, isOfflineDirectory: Bool) -> [CachedFileEntry] {
        guard let files = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) else {
            return []
        }

        return files.map { url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let lastUsed = values?.contentModificationDate ?? .distantPast
            let fileId = url.deletingPathExtension().lastPathComponent
            return CachedFileEntry(
                fileId: fileId,
                url: url,
                size: size,
                lastUsed: lastUsed,
                isOfflineDirectory: isOfflineDirectory
            )
        }
    }

    private func touchFile(_ url: URL, date: Date = Date()) {
        try? fileManager.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    // MARK: - Local-Only Removal of Drive Tracks (Never Modifies Google Drive)

    /// Removes local cached/offline copies and saved Drive album references for the given Drive file IDs.
    /// Never modifies, trashes, or deletes any files on Google Drive.
    func removeDriveFilesLocally(_ fileIds: Set<String>) {
        guard !fileIds.isEmpty else { return }

        for fileId in fileIds {
            if let offlineURL = existingFileURL(forFileID: fileId, in: offlineDirectory) {
                try? fileManager.removeItem(at: offlineURL)
            }
            if let cachedURL = existingFileURL(forFileID: fileId, in: cacheDirectory) {
                try? fileManager.removeItem(at: cachedURL)
            }
        }

        var didModifyAlbums = false
        for idx in driveAlbums.indices {
            let beforeCount = driveAlbums[idx].items.count
            driveAlbums[idx].items.removeAll { fileIds.contains($0.id) }
            if driveAlbums[idx].items.count != beforeCount {
                didModifyAlbums = true
            }
        }
        if didModifyAlbums {
            saveDriveAlbums()
        }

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

    /// Clears cached and downloaded offline local copies for the specified Google Drive file IDs.
    /// Keeps all Drive tracks in the Library (they can still be streamed) and never touches Google Drive.
    /// Returns the number of Drive files that had cached or offline data removed.
    @discardableResult
    func clearCache(forFileIDs fileIds: Set<String>) -> Int {
        guard !fileIds.isEmpty else { return 0 }
        var clearedCount = 0

        for fileId in fileIds {
            var didClear = false
            if let cachedURL = existingFileURL(forFileID: fileId, in: cacheDirectory) {
                try? fileManager.removeItem(at: cachedURL)
                didClear = true
            }
            if let offlineURL = existingFileURL(forFileID: fileId, in: offlineDirectory) {
                try? fileManager.removeItem(at: offlineURL)
                libraryService?.removeOfflineDriveTrack(driveFileId: fileId)
                didClear = true
            }
            if didClear {
                clearedCount += 1
            }
        }

        if let available = availableStorageBytesProvider() {
            isCachingPausedForLowStorage = available < Self.minimumAvailableStorageBytes
        } else {
            isCachingPausedForLowStorage = false
        }
        refreshStorageIndexes()
        return clearedCount
    }

    /// Clears both temporary playback cache and downloaded offline Drive tracks.
    /// Keeps all Drive tracks in the Library (they can still be streamed) and never touches Google Drive.
    func clearAllCache() {
        if let files = try? fileManager.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for file in files {
                try? fileManager.removeItem(at: file)
            }
        }
        if let files = try? fileManager.contentsOfDirectory(at: offlineDirectory, includingPropertiesForKeys: nil) {
            for file in files {
                let fileId = file.deletingPathExtension().lastPathComponent
                try? fileManager.removeItem(at: file)
                libraryService?.removeOfflineDriveTrack(driveFileId: fileId)
            }
        }
        if let available = availableStorageBytesProvider() {
            isCachingPausedForLowStorage = available < Self.minimumAvailableStorageBytes
        } else {
            isCachingPausedForLowStorage = false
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
        guard let filename = offlineFilenamesByID[fileId] else { return nil }
        return "DriveOffline/\(filename)"
    }

    // MARK: - Media Download via Native URLSession

    private func downloadMedia(
        fileId: String,
        expectedSize: Int64?,
        to destinationURL: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        ensureDirectoriesExist()

        let encodedID = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        guard var components = URLComponents(string: "\(Self.driveFilesEndpoint)/\(encodedID)") else {
            throw DriveError.invalidRequestURL
        }
        components.queryItems = [
            URLQueryItem(name: "alt", value: "media"),
            URLQueryItem(name: "supportsAllDrives", value: "true")
        ]
        guard let mediaURL = components.url else {
            throw DriveError.invalidRequestURL
        }

        let downloadToken = UUID()
        activeDownloadTokens[fileId] = downloadToken
        activeDownloads[fileId] = 0.0
        defer {
            if activeDownloadTokens[fileId] == downloadToken {
                activeDownloadTokens.removeValue(forKey: fileId)
                activeDownloads.removeValue(forKey: fileId)
            }
        }

        let reportProgress: @Sendable (Double) -> Void = { [weak self] fraction in
            progress(fraction)
            Task { @MainActor [weak self] in
                guard let self, self.activeDownloadTokens[fileId] == downloadToken else { return }
                self.activeDownloads[fileId] = fraction
            }
        }

        let tempFileURL = try await performAuthorizedDownload(
            url: mediaURL,
            expectedSize: expectedSize,
            onProgress: reportProgress
        )

        defer {
            if fileManager.fileExists(atPath: tempFileURL.path) {
                try? fileManager.removeItem(at: tempFileURL)
            }
        }

        try Task.checkCancellation()

        if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }
        try fileManager.moveItem(at: tempFileURL, to: destinationURL)
        excludeFromBackup(destinationURL)
    }

    // MARK: - Music Sharing, Upload & Public Download (drive.file)

    private static let driveUploadFilesEndpoint = "https://www.googleapis.com/upload/drive/v3/files"

    private struct DrivePermissionListResponse: Decodable {
        struct Entry: Decodable {
            let id: String?
            let type: String?
            let role: String?
        }
        let permissions: [Entry]?
    }

    private func listPermissions(fileId: String) async throws -> [DrivePermissionListResponse.Entry] {
        let encodedID = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        guard var components = URLComponents(string: "\(Self.driveFilesEndpoint)/\(encodedID)/permissions") else {
            throw DriveError.invalidRequestURL
        }
        components.queryItems = [
            URLQueryItem(name: "fields", value: "permissions(id,type,role)"),
            URLQueryItem(name: "supportsAllDrives", value: "true")
        ]
        guard let url = components.url else {
            throw DriveError.invalidRequestURL
        }

        let data = try await performAuthorizedDataRequest(url: url)
        let response = try JSONDecoder().decode(DrivePermissionListResponse.self, from: data)
        return response.permissions ?? []
    }

    private func deletePermission(fileId: String, permissionId: String) async throws {
        let encodedFileID = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        let encodedPermissionID = permissionId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? permissionId
        guard var components = URLComponents(string: "\(Self.driveFilesEndpoint)/\(encodedFileID)/permissions/\(encodedPermissionID)") else {
            throw DriveError.invalidRequestURL
        }
        components.queryItems = [
            URLQueryItem(name: "supportsAllDrives", value: "true")
        ]
        guard let url = components.url else {
            throw DriveError.invalidRequestURL
        }

        do {
            _ = try await performAuthorizedMutation(url: url, method: "DELETE")
        } catch let DriveError.apiError(statusCode, _) where statusCode == 404 {
            return
        }
    }

    /// Returns `true` if the Drive file already has an `"anyone"` (public link) permission.
    func isFilePubliclyShared(fileId: String) async throws -> Bool {
        let permissions = try await listPermissions(fileId: fileId)
        return permissions.contains { $0.type?.lowercased() == "anyone" }
    }

    /// Ensures the file is readable by anyone with the unlisted link (`allowFileDiscovery: false`).
    func ensurePublicReadPermission(fileId: String) async throws {
        if (try? await isFilePubliclyShared(fileId: fileId)) == true {
            return
        }

        let encodedID = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        guard var components = URLComponents(string: "\(Self.driveFilesEndpoint)/\(encodedID)/permissions") else {
            throw DriveError.invalidRequestURL
        }
        components.queryItems = [
            URLQueryItem(name: "supportsAllDrives", value: "true")
        ]
        guard let url = components.url else {
            throw DriveError.invalidRequestURL
        }

        let payload: [String: Any] = [
            "type": "anyone",
            "role": "reader",
            "allowFileDiscovery": false
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await performAuthorizedMutation(url: url, method: "POST", body: body, contentType: "application/json")
    }

    /// Removes all public `"anyone"` permissions (e.g., `"anyoneWithLink"` or `"anyone"`) from a Drive file
    /// so the file becomes private. Treats `404` as already private.
    func removePublicReadPermission(fileId: String) async throws {
        if let permissions = try? await listPermissions(fileId: fileId) {
            var seenPermissionIDs = Set<String>()
            let publicPermissionIDs = permissions.compactMap { entry -> String? in
                guard entry.type?.lowercased() == "anyone",
                      let id = entry.id?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !id.isEmpty,
                      seenPermissionIDs.insert(id).inserted else {
                    return nil
                }
                return id
            }
            for permissionID in publicPermissionIDs {
                try await deletePermission(fileId: fileId, permissionId: permissionID)
            }
            return
        }

        // Fallback if permission listing fails: attempt deleting common public permission IDs.
        try await deletePermission(fileId: fileId, permissionId: "anyoneWithLink")
        try await deletePermission(fileId: fileId, permissionId: "anyone")
    }

    /// Ensures public unlisted read permission (`allowFileDiscovery: false`) on multiple Drive files
    /// using Google Drive API v3 `multipart/mixed` batch requests (chunked up to `DriveBatchHTTP.maxBatchSize`).
    func ensurePublicReadPermissions(
        fileIds: [String],
        onProgress: (@MainActor (Int, Int) -> Void)? = nil
    ) async throws {
        var seen = Set<String>()
        let uniqueIDs = fileIds.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !uniqueIDs.isEmpty else { return }

        if uniqueIDs.count == 1 {
            try await ensurePublicReadPermission(fileId: uniqueIDs[0])
            onProgress?(1, 1)
            return
        }

        let permissionPayload: [String: Any] = [
            "type": "anyone",
            "role": "reader",
            "allowFileDiscovery": false
        ]
        let permissionBody = try JSONSerialization.data(withJSONObject: permissionPayload)

        let batchSize = DriveBatchHTTP.maxBatchSize
        var completedCount = 0

        for start in stride(from: 0, to: uniqueIDs.count, by: batchSize) {
            let end = min(start + batchSize, uniqueIDs.count)
            let chunk = Array(uniqueIDs[start..<end])

            // Step 1: Check existing permissions in one batch GET call.
            let getRequests: [DriveBatchHTTP.SubRequest] = chunk.enumerated().map { idx, fileId in
                let encodedID = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
                return DriveBatchHTTP.SubRequest(
                    contentID: "get-\(idx)",
                    method: "GET",
                    pathAndQuery: "/drive/v3/files/\(encodedID)/permissions?fields=permissions(id,type,role)&supportsAllDrives=true"
                )
            }

            let getResponses = try await executeBatchRequests(getRequests)
            var needsPublicPermission: [String] = []
            needsPublicPermission.reserveCapacity(chunk.count)

            for (idx, fileId) in chunk.enumerated() {
                if let res = getResponses["get-\(idx)"],
                   (200...299).contains(res.statusCode),
                   let decoded = try? JSONDecoder().decode(DrivePermissionListResponse.self, from: res.body),
                   (decoded.permissions ?? []).contains(where: { $0.type?.lowercased() == "anyone" }) {
                    continue
                }
                needsPublicPermission.append(fileId)
            }

            // Step 2: Create public read permission for files that aren't already public in one batch POST call.
            if !needsPublicPermission.isEmpty {
                let postRequests: [DriveBatchHTTP.SubRequest] = needsPublicPermission.enumerated().map { idx, fileId in
                    let encodedID = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
                    return DriveBatchHTTP.SubRequest(
                        contentID: "post-\(idx)",
                        method: "POST",
                        pathAndQuery: "/drive/v3/files/\(encodedID)/permissions?supportsAllDrives=true",
                        body: permissionBody,
                        contentType: "application/json; charset=UTF-8"
                    )
                }

                let postResponses = try await executeBatchRequests(postRequests)
                var retryFileIDs: [String] = []

                for (idx, fileId) in needsPublicPermission.enumerated() {
                    guard let res = postResponses["post-\(idx)"] else {
                        retryFileIDs.append(fileId)
                        continue
                    }
                    if (200...299).contains(res.statusCode) {
                        continue
                    } else if res.statusCode == 429 || res.statusCode >= 500 {
                        retryFileIDs.append(fileId)
                    } else {
                        throw Self.parseAPIError(statusCode: res.statusCode, data: res.body)
                    }
                }

                for retryID in retryFileIDs {
                    try? await Task.sleep(for: .milliseconds(250))
                    try await ensurePublicReadPermission(fileId: retryID)
                }
            }

            completedCount += chunk.count
            onProgress?(completedCount, uniqueIDs.count)
        }
    }

    /// Best-effort removal of all public `"anyone"` permissions across multiple Drive files
    /// using Google Drive API v3 `multipart/mixed` batch requests so every file becomes private.
    func removePublicReadPermissions(
        fileIds: [String],
        onProgress: (@MainActor (Int, Int) -> Void)? = nil
    ) async {
        var seen = Set<String>()
        let uniqueIDs = fileIds.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !uniqueIDs.isEmpty else { return }

        if uniqueIDs.count == 1 {
            try? await removePublicReadPermission(fileId: uniqueIDs[0])
            onProgress?(1, 1)
            return
        }

        let batchSize = DriveBatchHTTP.maxBatchSize
        var completedCount = 0

        for start in stride(from: 0, to: uniqueIDs.count, by: batchSize) {
            let end = min(start + batchSize, uniqueIDs.count)
            let chunk = Array(uniqueIDs[start..<end])

            // Step 1: Discover all `"anyone"` permission IDs on each file in one batch GET call
            // so both `"anyoneWithLink"` and `"anyone"` (or any other public ID) are removed.
            let getRequests: [DriveBatchHTTP.SubRequest] = chunk.enumerated().map { idx, fileId in
                let encodedID = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
                return DriveBatchHTTP.SubRequest(
                    contentID: "get-\(idx)",
                    method: "GET",
                    pathAndQuery: "/drive/v3/files/\(encodedID)/permissions?fields=permissions(id,type)&supportsAllDrives=true"
                )
            }

            if let getResponses = try? await executeBatchRequests(getRequests) {
                var targetsToDelete: [(fileId: String, permissionId: String)] = []
                var fallbackFileIDs: [String] = []
                var seenFallback = Set<String>()

                for (idx, fileId) in chunk.enumerated() {
                    guard let res = getResponses["get-\(idx)"],
                          (200...299).contains(res.statusCode),
                          let decoded = try? JSONDecoder().decode(DrivePermissionListResponse.self, from: res.body) else {
                        if seenFallback.insert(fileId).inserted {
                            fallbackFileIDs.append(fileId)
                        }
                        continue
                    }

                    var seenPermissionIDs = Set<String>()
                    for entry in decoded.permissions ?? [] {
                        guard entry.type?.lowercased() == "anyone",
                              let permissionId = entry.id?.trimmingCharacters(in: .whitespacesAndNewlines),
                              !permissionId.isEmpty,
                              seenPermissionIDs.insert(permissionId).inserted else {
                            continue
                        }
                        targetsToDelete.append((fileId: fileId, permissionId: permissionId))
                    }
                }

                // Step 2: Delete all discovered public permissions in batch.
                for delStart in stride(from: 0, to: targetsToDelete.count, by: batchSize) {
                    let delEnd = min(delStart + batchSize, targetsToDelete.count)
                    let delChunk = Array(targetsToDelete[delStart..<delEnd])
                    let deleteRequests: [DriveBatchHTTP.SubRequest] = delChunk.enumerated().map { idx, target in
                        let encodedFileID = target.fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? target.fileId
                        let encodedPermissionID = target.permissionId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? target.permissionId
                        return DriveBatchHTTP.SubRequest(
                            contentID: "del-\(idx)",
                            method: "DELETE",
                            pathAndQuery: "/drive/v3/files/\(encodedFileID)/permissions/\(encodedPermissionID)?supportsAllDrives=true"
                        )
                    }

                    if let responses = try? await executeBatchRequests(deleteRequests) {
                        for (idx, target) in delChunk.enumerated() {
                            let status = responses["del-\(idx)"]?.statusCode
                            if status == nil || status == 429 || (status ?? 0) >= 500 {
                                if seenFallback.insert(target.fileId).inserted {
                                    fallbackFileIDs.append(target.fileId)
                                }
                            }
                        }
                    } else {
                        for target in delChunk {
                            if seenFallback.insert(target.fileId).inserted {
                                fallbackFileIDs.append(target.fileId)
                            }
                        }
                    }
                }

                for fileId in fallbackFileIDs {
                    try? await Task.sleep(for: .milliseconds(250))
                    try? await removePublicReadPermission(fileId: fileId)
                }
            } else {
                for fileId in chunk {
                    try? await removePublicReadPermission(fileId: fileId)
                }
            }

            completedCount += chunk.count
            onProgress?(completedCount, uniqueIDs.count)
        }
    }

    private func executeBatchRequests(
        _ subRequests: [DriveBatchHTTP.SubRequest],
        allowRetry: Bool = true
    ) async throws -> [String: DriveBatchHTTP.SubResponse] {
        guard !subRequests.isEmpty else { return [:] }

        let token = try await validAccessToken()
        let boundary = "ffmini-batch-\(UUID().uuidString)"
        let multipartBody = DriveBatchHTTP.buildMultipartBody(requests: subRequests, boundary: boundary)

        var request = URLRequest(url: DriveBatchHTTP.endpointURL)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 90
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/mixed; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = multipartBody

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DriveError.invalidResponse
        }

        if http.statusCode == 401 && allowRetry {
            return try await executeBatchRequests(subRequests, allowRetry: false)
        }

        guard (200...299).contains(http.statusCode) else {
            throw Self.parseAPIError(statusCode: http.statusCode, data: data)
        }

        guard let responseBoundary = DriveBatchHTTP.extractBoundary(
            fromContentType: http.value(forHTTPHeaderField: "Content-Type")
        ) else {
            throw DriveError.invalidResponse
        }

        let parsed = DriveBatchHTTP.parseMultipartResponse(data: data, boundary: responseBoundary)
        var byContentID: [String: DriveBatchHTTP.SubResponse] = [:]
        byContentID.reserveCapacity(parsed.count)
        for item in parsed where !item.contentID.isEmpty {
            byContentID[item.contentID] = item
        }
        return byContentID
    }

    /// Finds an app-created folder by exact name under `parentFolderId` (default `"root"`), or creates it.
    func findOrCreateAppFolder(named folderName: String, parentFolderId: String = "root") async throws -> String {
        let trimmed = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? "FFmini Music" : trimmed

        guard var queryComponents = URLComponents(string: Self.driveFilesEndpoint) else {
            throw DriveError.invalidRequestURL
        }
        let safeName = DriveQueryBuilder.escapeQueryValue(resolvedName)
        let safeParent = DriveQueryBuilder.escapeQueryValue(parentFolderId)
        queryComponents.queryItems = [
            URLQueryItem(
                name: "q",
                value: "mimeType = '\(DriveItem.folderMimeType)' and name = '\(safeName)' and '\(safeParent)' in parents and trashed = false"
            ),
            URLQueryItem(name: "fields", value: "files(id,name)"),
            URLQueryItem(name: "pageSize", value: "1"),
            URLQueryItem(name: "spaces", value: "drive")
        ]

        if let queryURL = queryComponents.url,
           let listData = try? await performAuthorizedDataRequest(url: queryURL),
           let list = try? JSONDecoder().decode(DriveFileListResponse.self, from: listData),
           let existingID = list.files?.first?.id,
           !existingID.isEmpty {
            return existingID
        }

        guard var createComponents = URLComponents(string: Self.driveFilesEndpoint) else {
            throw DriveError.invalidRequestURL
        }
        createComponents.queryItems = [URLQueryItem(name: "fields", value: "id")]
        guard let createURL = createComponents.url else {
            throw DriveError.invalidRequestURL
        }

        var metadata: [String: Any] = [
            "name": resolvedName,
            "mimeType": DriveItem.folderMimeType
        ]
        if parentFolderId != "root" {
            metadata["parents"] = [parentFolderId]
        }
        let body = try JSONSerialization.data(withJSONObject: metadata)
        let createdData = try await performAuthorizedMutation(
            url: createURL,
            method: "POST",
            body: body,
            contentType: "application/json"
        )
        let created = try JSONDecoder().decode(DriveFileListResponse.RawFile.self, from: createdData)
        guard let folderID = created.id, !folderID.isEmpty else {
            throw DriveError.invalidResponse
        }
        return folderID
    }

    /// Creates or updates a small JSON file (such as `share.json`) in the user's Google Drive.
    func uploadJSONFile(
        data jsonData: Data,
        fileName: String,
        folderId: String,
        existingFileId: String? = nil
    ) async throws -> String {
        if let existingFileId, !existingFileId.isEmpty {
            let encodedID = existingFileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? existingFileId
            if var patchComponents = URLComponents(string: "\(Self.driveUploadFilesEndpoint)/\(encodedID)") {
                patchComponents.queryItems = [
                    URLQueryItem(name: "uploadType", value: "media"),
                    URLQueryItem(name: "fields", value: "id")
                ]
                if let patchURL = patchComponents.url {
                    do {
                        let responseData = try await performAuthorizedMutation(
                            url: patchURL,
                            method: "PATCH",
                            body: jsonData,
                            contentType: "application/json; charset=utf-8"
                        )
                        let updated = try JSONDecoder().decode(DriveFileListResponse.RawFile.self, from: responseData)
                        if let updatedID = updated.id, !updatedID.isEmpty {
                            return updatedID
                        }
                        return existingFileId
                    } catch let DriveError.apiError(statusCode, _) where statusCode == 404 {
                        // File was deleted manually in Drive; fall through to recreate it.
                    }
                }
            }
        }

        guard var createComponents = URLComponents(string: Self.driveUploadFilesEndpoint) else {
            throw DriveError.invalidRequestURL
        }
        createComponents.queryItems = [
            URLQueryItem(name: "uploadType", value: "multipart"),
            URLQueryItem(name: "fields", value: "id")
        ]
        guard let createURL = createComponents.url else {
            throw DriveError.invalidRequestURL
        }

        let boundary = "ffmini-\(UUID().uuidString)"
        let metadata: [String: Any] = [
            "name": fileName,
            "mimeType": "application/json",
            "parents": [folderId]
        ]
        let metadataData = try JSONSerialization.data(withJSONObject: metadata)

        var multipart = Data()
        multipart.append(Data("--\(boundary)\r\n".utf8))
        multipart.append(Data("Content-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        multipart.append(metadataData)
        multipart.append(Data("\r\n--\(boundary)\r\n".utf8))
        multipart.append(Data("Content-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        multipart.append(jsonData)
        multipart.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let responseData = try await performAuthorizedMutation(
            url: createURL,
            method: "POST",
            body: multipart,
            contentType: "multipart/related; boundary=\(boundary)"
        )
        let created = try JSONDecoder().decode(DriveFileListResponse.RawFile.self, from: responseData)
        guard let fileID = created.id, !fileID.isEmpty else {
            throw DriveError.invalidResponse
        }
        return fileID
    }

    /// Reads an authorized file's raw content (such as the user's own `share.json`) via Drive API.
    func downloadAuthorizedFileData(fileId: String) async throws -> Data {
        let encodedID = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        guard var components = URLComponents(string: "\(Self.driveFilesEndpoint)/\(encodedID)") else {
            throw DriveError.invalidRequestURL
        }
        components.queryItems = [
            URLQueryItem(name: "alt", value: "media"),
            URLQueryItem(name: "supportsAllDrives", value: "true")
        ]
        guard let url = components.url else {
            throw DriveError.invalidRequestURL
        }
        return try await performAuthorizedDataRequest(url: url)
    }

    /// Permanently deletes an app-created file (such as `share.json`) from Google Drive. Treats `404` as success.
    func deleteDriveFile(fileId: String) async throws {
        let encodedID = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        guard let url = URL(string: "\(Self.driveFilesEndpoint)/\(encodedID)") else {
            throw DriveError.invalidRequestURL
        }
        do {
            _ = try await performAuthorizedMutation(url: url, method: "DELETE")
        } catch let DriveError.apiError(statusCode, _) where statusCode == 404 {
            return
        }
    }

    /// Uploads a local audio file into the signed-in user's Google Drive using resumable upload
    /// so the app owns permanent `drive.file` access to the uploaded copy.
    func uploadAudioFile(
        localFileURL: URL,
        fileName: String,
        mimeType: String,
        folderId: String,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> DriveItem {
        try await performUploadAudioFile(
            localFileURL: localFileURL,
            fileName: fileName,
            mimeType: mimeType,
            folderId: folderId,
            onProgress: onProgress,
            allowRetry: true
        )
    }

    private func performUploadAudioFile(
        localFileURL: URL,
        fileName: String,
        mimeType: String,
        folderId: String,
        onProgress: (@Sendable (Double) -> Void)?,
        allowRetry: Bool
    ) async throws -> DriveItem {
        let fileSize = (try? fileManager.attributesOfItem(atPath: localFileURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let resolvedMimeType = mimeType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "audio/mpeg"
            : mimeType

        guard var initComponents = URLComponents(string: Self.driveUploadFilesEndpoint) else {
            throw DriveError.invalidRequestURL
        }
        initComponents.queryItems = [
            URLQueryItem(name: "uploadType", value: "resumable"),
            URLQueryItem(name: "fields", value: "id,name,mimeType,size,modifiedTime,fileExtension")
        ]
        guard let initURL = initComponents.url else {
            throw DriveError.invalidRequestURL
        }

        let token = try await validAccessToken()
        let metadata: [String: Any] = [
            "name": fileName,
            "mimeType": resolvedMimeType,
            "parents": [folderId]
        ]
        let metadataData = try JSONSerialization.data(withJSONObject: metadata)

        var initRequest = URLRequest(url: initURL)
        initRequest.httpMethod = "POST"
        initRequest.timeoutInterval = 60
        initRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        initRequest.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        initRequest.setValue(resolvedMimeType, forHTTPHeaderField: "X-Upload-Content-Type")
        if fileSize > 0 {
            initRequest.setValue("\(fileSize)", forHTTPHeaderField: "X-Upload-Content-Length")
        }
        initRequest.httpBody = metadataData

        let (initData, initResponse) = try await session.data(for: initRequest)
        guard let initHTTP = initResponse as? HTTPURLResponse else {
            throw DriveError.invalidResponse
        }
        if initHTTP.statusCode == 401 && allowRetry {
            return try await performUploadAudioFile(
                localFileURL: localFileURL,
                fileName: fileName,
                mimeType: mimeType,
                folderId: folderId,
                onProgress: onProgress,
                allowRetry: false
            )
        }
        guard (200...299).contains(initHTTP.statusCode),
              let location = initHTTP.value(forHTTPHeaderField: "Location"),
              let uploadURL = URL(string: location) else {
            throw Self.parseAPIError(statusCode: initHTTP.statusCode, data: initData)
        }

        var uploadRequest = URLRequest(url: uploadURL)
        uploadRequest.httpMethod = "PUT"
        uploadRequest.timeoutInterval = 300
        uploadRequest.setValue(resolvedMimeType, forHTTPHeaderField: "Content-Type")
        if fileSize > 0 {
            uploadRequest.setValue("\(fileSize)", forHTTPHeaderField: "Content-Length")
        }

        let uploadDelegate = onProgress.map { UploadProgressDelegate(expectedSize: fileSize, onProgress: $0) }
        defer { uploadDelegate?.invalidate() }

        let (uploadData, uploadResponse) = try await session.upload(
            for: uploadRequest,
            fromFile: localFileURL,
            delegate: uploadDelegate
        )
        guard let uploadHTTP = uploadResponse as? HTTPURLResponse else {
            throw DriveError.invalidResponse
        }
        if uploadHTTP.statusCode == 401 && allowRetry {
            return try await performUploadAudioFile(
                localFileURL: localFileURL,
                fileName: fileName,
                mimeType: mimeType,
                folderId: folderId,
                onProgress: onProgress,
                allowRetry: false
            )
        }
        guard (200...299).contains(uploadHTTP.statusCode) else {
            throw Self.parseAPIError(statusCode: uploadHTTP.statusCode, data: uploadData)
        }

        let rawFile = try JSONDecoder().decode(DriveFileListResponse.RawFile.self, from: uploadData)
        guard let driveItem = rawFile.toDriveItem() else {
            throw DriveError.invalidResponse
        }
        onProgress?(1.0)
        return driveItem
    }

    // MARK: - Local Music Upload & Promotion to Google Drive

    /// Constructs a clean, human-readable Google Drive filename from local track metadata
    /// instead of uploading the internal `<UUID>.<ext>` filename.
    nonisolated static func uploadFileName(for track: Track) -> String {
        let rawExt = (track.fileExtension?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        let pathExt = track.localRelativePath.map { ($0 as NSString).pathExtension.lowercased() } ?? ""
        let resolvedExt: String
        if !rawExt.isEmpty {
            resolvedExt = rawExt
        } else if !pathExt.isEmpty {
            resolvedExt = pathExt
        } else {
            resolvedExt = "mp3"
        }

        return uploadFileName(
            title: track.title,
            artist: track.cleanedArtist,
            fileExtension: resolvedExt
        )
    }

    nonisolated static func uploadFileName(
        title: String,
        artist: String,
        fileExtension: String
    ) -> String {
        let cleanedExt = fileExtension
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))
            .lowercased()
        let resolvedExt = cleanedExt.isEmpty ? "mp3" : cleanedExt

        let cleanTitle = CJKTextDecoder.repairMojibakeIfNeeded(title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = CJKTextDecoder.repairMojibakeIfNeeded(artist)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let combinedBase: String
        if !cleanArtist.isEmpty && !cleanTitle.isEmpty && !cleanTitle.localizedCaseInsensitiveContains(cleanArtist) {
            combinedBase = "\(cleanArtist) - \(cleanTitle)"
        } else if !cleanTitle.isEmpty {
            combinedBase = cleanTitle
        } else if !cleanArtist.isEmpty {
            combinedBase = cleanArtist
        } else {
            combinedBase = "Untitled Track"
        }

        let sanitized = sanitizeDriveFilenameBase(combinedBase)
        let lowerSuffix = ".\(resolvedExt)"
        if sanitized.lowercased().hasSuffix(lowerSuffix) {
            return sanitized
        }
        return "\(sanitized).\(resolvedExt)"
    }

    nonisolated private static func sanitizeDriveFilenameBase(_ raw: String) -> String {
        let replaced = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\0", with: "")
        let collapsed = replaced
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let limited = String(collapsed.prefix(180)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return limited.isEmpty ? "Untitled Track" : limited
    }

    nonisolated static func uploadMimeType(for track: Track) -> String {
        if let existing = track.mimeType?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            return existing
        }
        let ext = (track.fileExtension ?? track.localRelativePath.map { ($0 as NSString).pathExtension } ?? "")
        return uploadMimeType(forExtension: ext)
    }

    nonisolated static func uploadMimeType(forExtension rawExtension: String) -> String {
        let ext = rawExtension
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))
            .lowercased()
        switch ext {
        case "mp3": return "audio/mpeg"
        case "m4a", "aac", "alac", "mp4": return "audio/mp4"
        case "flac": return "audio/flac"
        case "wav": return "audio/wav"
        case "aiff", "aif": return "audio/aiff"
        case "ogg": return "audio/ogg"
        case "caf": return "audio/x-caf"
        default: return "audio/mpeg"
        }
    }

    /// Copies user-picked Files app audio URLs (security-scoped resources) into a temporary staging
    /// directory and extracts metadata so they can be uploaded directly to Google Drive without
    /// first importing them into `LocalMusic/`.
    static func stageFilesForDirectUpload(
        from urls: [URL],
        stagingRootDirectory: URL? = nil
    ) async -> (staged: [StagedDirectUploadFile], failedCount: Int) {
        let fm = FileManager.default
        let rootDir = stagingRootDirectory
            ?? fm.temporaryDirectory.appendingPathComponent("ffmini-direct-uploads", isDirectory: true)
        let batchDir = rootDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? fm.createDirectory(at: batchDir, withIntermediateDirectories: true)

        var staged: [StagedDirectUploadFile] = []
        var failedCount = 0

        for url in urls {
            let didAccess = url.startAccessingSecurityScopedResource()
            defer {
                if didAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            let fileID = UUID().uuidString
            let rawExt = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let ext = rawExt.isEmpty ? "mp3" : rawExt
            let stagedURL = batchDir.appendingPathComponent("\(fileID).\(ext)")

            do {
                try copyFileContentsWithoutMetadata(from: url, to: stagedURL)

                let attributes = try? fm.attributesOfItem(atPath: stagedURL.path)
                let fileSize = (attributes?[.size] as? NSNumber)?.int64Value
                let metadata = await AudioMetadataExtractor.extract(from: stagedURL)

                let originalFileName = CJKTextDecoder.repairMojibakeIfNeeded(url.lastPathComponent)
                let fallbackTitle = CJKTextDecoder.repairMojibakeIfNeeded(
                    url.deletingPathExtension().lastPathComponent
                )
                let resolvedTitle = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    ? (metadata.title ?? fallbackTitle)
                    : (fallbackTitle.isEmpty ? "Untitled Track" : fallbackTitle)

                staged.append(
                    StagedDirectUploadFile(
                        id: fileID,
                        stagedURL: stagedURL,
                        originalFileName: originalFileName,
                        title: resolvedTitle,
                        artist: metadata.artist ?? "",
                        album: metadata.album ?? "",
                        duration: metadata.duration,
                        mimeType: uploadMimeType(forExtension: ext),
                        fileExtension: ext,
                        fileSize: fileSize,
                        artworkData: metadata.artworkData
                    )
                )
            } catch {
                try? fm.removeItem(at: stagedURL)
                failedCount += 1
            }
        }

        if staged.isEmpty {
            try? fm.removeItem(at: batchDir)
        }
        return (staged, failedCount)
    }

    /// Streams raw file bytes into a brand-new file so no filesystem extended attributes
    /// (such as Spotlight `kMDItemLastUsedDate`, `Always Open With`, or Finder tags)
    /// are carried over from the user-picked source file.
    nonisolated static func copyFileContentsWithoutMetadata(from sourceURL: URL, to destinationURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        guard fm.createFile(atPath: destinationURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }

        let reader = try FileHandle(forReadingFrom: sourceURL)
        defer { try? reader.close() }

        do {
            let writer = try FileHandle(forWritingTo: destinationURL)
            defer { try? writer.close() }

            let chunkSize = 256 * 1024
            while true {
                let chunk: Data? = try autoreleasepool {
                    try reader.read(upToCount: chunkSize)
                }
                guard let chunk, !chunk.isEmpty else { break }
                try writer.write(contentsOf: chunk)
            }
        } catch {
            try? fm.removeItem(at: destinationURL)
            throw error
        }
    }

    static func cleanupStagedDirectUploadFiles(_ files: [StagedDirectUploadFile]) {
        let fm = FileManager.default
        var parentDirs = Set<URL>()
        for file in files {
            parentDirs.insert(file.stagedURL.deletingLastPathComponent())
            try? fm.removeItem(at: file.stagedURL)
        }
        for dir in parentDirs {
            if let contents = try? fm.contentsOfDirectory(atPath: dir.path), contents.isEmpty {
                try? fm.removeItem(at: dir)
            }
        }
    }

    /// Uploads user-picked iPhone audio files directly into `FFmini Music/Local Uploads` on Google Drive
    /// without adding them to `LocalMusic/`, then lists them in the Library as offline Google Drive tracks.
    func uploadStagedFilesDirectly(
        _ files: [StagedDirectUploadFile],
        onProgress: @escaping @MainActor @Sendable (LocalUploadProgress) -> Void
    ) async throws -> DirectUploadBatchResult {
        guard !files.isEmpty else {
            return DirectUploadBatchResult(
                folderID: "",
                folderDisplayPath: Self.localUploadsDisplayPath,
                uploadedTracks: [],
                failed: [],
                wasCancelled: false
            )
        }

        let backgroundTask = UploadBackgroundTaskGuard(name: "FFminiDirectMusicUpload")
        defer { backgroundTask.end() }

        let rootFolderID = try await findOrCreateAppFolder(named: Self.localUploadsRootFolderName)
        let uploadsFolderID = try await findOrCreateAppFolder(
            named: Self.localUploadsSubfolderName,
            parentFolderId: rootFolderID
        )

        var uploadedTracks: [Track] = []
        var failed: [FailedDirectUpload] = []
        var protectedUploadedFileIDs = Set<String>()
        var wasCancelled = false
        let batchBaseDate = Date()

        for (index, stagedFile) in files.enumerated() {
            if Task.isCancelled {
                wasCancelled = true
                break
            }

            let trackNumber = index + 1
            onProgress(
                LocalUploadProgress(
                    currentIndex: trackNumber,
                    totalCount: files.count,
                    trackID: stagedFile.id,
                    trackTitle: stagedFile.title,
                    trackFraction: 0
                )
            )

            guard fileManager.fileExists(atPath: stagedFile.stagedURL.path) else {
                failed.append(
                    FailedDirectUpload(
                        file: stagedFile,
                        reason: "Selected audio file is no longer available. Please select it again."
                    )
                )
                continue
            }

            let fileName = Self.uploadFileName(
                title: stagedFile.title,
                artist: stagedFile.artist,
                fileExtension: stagedFile.fileExtension
            )

            do {
                let uploadedItem = try await uploadAudioFile(
                    localFileURL: stagedFile.stagedURL,
                    fileName: fileName,
                    mimeType: stagedFile.mimeType,
                    folderId: uploadsFolderID
                ) { fraction in
                    Task { @MainActor in
                        onProgress(
                            LocalUploadProgress(
                                currentIndex: trackNumber,
                                totalCount: files.count,
                                trackID: stagedFile.id,
                                trackTitle: stagedFile.title,
                                trackFraction: fraction * 0.95
                            )
                        )
                    }
                }

                protectedUploadedFileIDs.insert(uploadedItem.id)
                let trackDateAdded = batchBaseDate.addingTimeInterval(Double(files.count - index) * 0.001)
                let track = registerDirectUploadedTrack(
                    stagedFile: stagedFile,
                    uploadedItem: uploadedItem,
                    uploadsFolderID: uploadsFolderID,
                    protectedFileIDs: protectedUploadedFileIDs,
                    dateAdded: trackDateAdded
                )
                uploadedTracks.append(track)

                // Clean up staged temp file now that upload & offline registration succeeded.
                Self.cleanupStagedDirectUploadFiles([stagedFile])

                onProgress(
                    LocalUploadProgress(
                        currentIndex: trackNumber,
                        totalCount: files.count,
                        trackID: stagedFile.id,
                        trackTitle: stagedFile.title,
                        trackFraction: 1.0
                    )
                )
            } catch is CancellationError {
                wasCancelled = true
                break
            } catch let urlError as URLError where urlError.code == .cancelled {
                wasCancelled = true
                break
            } catch {
                failed.append(
                    FailedDirectUpload(
                        file: stagedFile,
                        reason: error.localizedDescription
                    )
                )
            }
        }

        return DirectUploadBatchResult(
            folderID: uploadsFolderID,
            folderDisplayPath: Self.localUploadsDisplayPath,
            uploadedTracks: uploadedTracks,
            failed: failed,
            wasCancelled: wasCancelled
        )
    }

    private func registerDirectUploadedTrack(
        stagedFile: StagedDirectUploadFile,
        uploadedItem: DriveItem,
        uploadsFolderID: String,
        protectedFileIDs: Set<String>,
        dateAdded: Date
    ) -> Track {
        ensureDirectoriesExist()

        let ext = uploadedItem.inferredExtension
            ?? (stagedFile.fileExtension.isEmpty ? "mp3" : stagedFile.fileExtension)
        let offlineFilename = "\(uploadedItem.id).\(ext)"
        let offlineDestination = offlineDirectory.appendingPathComponent(offlineFilename)

        var offlineRelativePath: String?
        if fileManager.fileExists(atPath: offlineDestination.path) {
            try? fileManager.removeItem(at: offlineDestination)
        }
        do {
            try fileManager.moveItem(at: stagedFile.stagedURL, to: offlineDestination)
            excludeFromBackup(offlineDestination)
            touchFile(offlineDestination)
            offlineRelativePath = "DriveOffline/\(offlineFilename)"
        } catch {
            do {
                try fileManager.copyItem(at: stagedFile.stagedURL, to: offlineDestination)
                excludeFromBackup(offlineDestination)
                touchFile(offlineDestination)
                offlineRelativePath = "DriveOffline/\(offlineFilename)"
            } catch {
                offlineRelativePath = nil
            }
        }

        let newTrackID = "gdrive-\(uploadedItem.id)"
        let artworkPath = saveArtworkIfPresent(stagedFile.artworkData, trackID: newTrackID)
        let cleanedAlbum = stagedFile.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAlbumName = cleanedAlbum.isEmpty ? Self.localUploadsAlbumName : cleanedAlbum
        let resolvedFileSize = uploadedItem.size ?? stagedFile.fileSize

        var stampedItem = uploadedItem
        stampedItem.dateAdded = dateAdded

        let now = Date()
        if let existingIdx = driveAlbums.firstIndex(where: { $0.id == uploadsFolderID }) {
            var updatedAlbum = driveAlbums[existingIdx]
            updatedAlbum.items.removeAll { $0.id == stampedItem.id }
            updatedAlbum.items.insert(stampedItem, at: 0)
            updatedAlbum.lastRefreshed = now
            saveDriveAlbum(updatedAlbum)
        } else {
            let newAlbum = DriveAlbum(
                id: uploadsFolderID,
                name: Self.localUploadsAlbumName,
                items: [stampedItem],
                dateAdded: now,
                lastRefreshed: now
            )
            saveDriveAlbum(newAlbum)
        }

        let driveTrack = Track(
            id: newTrackID,
            title: stagedFile.title,
            artist: stagedFile.artist,
            album: resolvedAlbumName,
            duration: stagedFile.duration,
            source: .googleDrive,
            localRelativePath: offlineRelativePath,
            driveFileId: uploadedItem.id,
            mimeType: uploadedItem.mimeType,
            fileExtension: ext,
            fileSize: resolvedFileSize,
            artworkRelativePath: artworkPath,
            dateAdded: dateAdded
        )

        if offlineRelativePath != nil {
            libraryService?.registerOfflineDriveTrack(driveTrack)
        }
        refreshStorageIndexes()
        if offlineRelativePath != nil {
            enforceCacheLimit(protectedFileIDs: protectedFileIDs)
        }

        return driveTrack
    }

    /// Uploads user-selected local iPhone tracks into `FFmini Music/Local Uploads` in Google Drive
    /// and promotes each uploaded track into an offline Google Drive track (no duplicate rows,
    /// preserving metadata, artwork, and library order, and immediately shareable via Share Music).
    func uploadLocalTracks(
        _ tracks: [Track],
        onTrackConverted: (@MainActor (ConvertedLocalUpload) -> Void)? = nil,
        onProgress: @escaping @MainActor @Sendable (LocalUploadProgress) -> Void
    ) async throws -> LocalUploadBatchResult {
        let localTargets = tracks.filter { $0.source == .localFile }
        guard !localTargets.isEmpty else {
            return LocalUploadBatchResult(
                folderID: "",
                folderDisplayPath: Self.localUploadsDisplayPath,
                converted: [],
                failed: [],
                wasCancelled: false
            )
        }

        let backgroundTask = UploadBackgroundTaskGuard(name: "FFminiLocalMusicUpload")
        defer { backgroundTask.end() }

        let rootFolderID = try await findOrCreateAppFolder(named: Self.localUploadsRootFolderName)
        let uploadsFolderID = try await findOrCreateAppFolder(
            named: Self.localUploadsSubfolderName,
            parentFolderId: rootFolderID
        )

        var converted: [ConvertedLocalUpload] = []
        var failed: [FailedLocalUpload] = []
        var protectedUploadedFileIDs = Set<String>()
        var wasCancelled = false

        for (index, localTrack) in localTargets.enumerated() {
            if Task.isCancelled {
                wasCancelled = true
                break
            }

            let trackNumber = index + 1
            onProgress(
                LocalUploadProgress(
                    currentIndex: trackNumber,
                    totalCount: localTargets.count,
                    trackID: localTrack.id,
                    trackTitle: localTrack.title,
                    trackFraction: 0
                )
            )

            guard let localFileURL = resolvedDocumentFileURL(forRelativePath: localTrack.localRelativePath),
                  fileManager.fileExists(atPath: localFileURL.path) else {
                failed.append(
                    FailedLocalUpload(
                        track: localTrack,
                        reason: "Local audio file could not be found on this device."
                    )
                )
                continue
            }

            let fileName = Self.uploadFileName(for: localTrack)
            let mimeType = Self.uploadMimeType(for: localTrack)

            do {
                let uploadedItem = try await uploadAudioFile(
                    localFileURL: localFileURL,
                    fileName: fileName,
                    mimeType: mimeType,
                    folderId: uploadsFolderID
                ) { fraction in
                    Task { @MainActor in
                        onProgress(
                            LocalUploadProgress(
                                currentIndex: trackNumber,
                                totalCount: localTargets.count,
                                trackID: localTrack.id,
                                trackTitle: localTrack.title,
                                trackFraction: fraction * 0.95
                            )
                        )
                    }
                }

                protectedUploadedFileIDs.insert(uploadedItem.id)
                let conversion = convertLocalTrackToOfflineDriveTrack(
                    localTrack: localTrack,
                    localFileURL: localFileURL,
                    uploadedItem: uploadedItem,
                    uploadsFolderID: uploadsFolderID,
                    protectedFileIDs: protectedUploadedFileIDs
                )
                converted.append(conversion)
                onTrackConverted?(conversion)

                onProgress(
                    LocalUploadProgress(
                        currentIndex: trackNumber,
                        totalCount: localTargets.count,
                        trackID: localTrack.id,
                        trackTitle: localTrack.title,
                        trackFraction: 1.0
                    )
                )
            } catch is CancellationError {
                wasCancelled = true
                break
            } catch let urlError as URLError where urlError.code == .cancelled {
                wasCancelled = true
                break
            } catch {
                failed.append(
                    FailedLocalUpload(
                        track: localTrack,
                        reason: error.localizedDescription
                    )
                )
            }
        }

        return LocalUploadBatchResult(
            folderID: uploadsFolderID,
            folderDisplayPath: Self.localUploadsDisplayPath,
            converted: converted,
            failed: failed,
            wasCancelled: wasCancelled
        )
    }

    private func convertLocalTrackToOfflineDriveTrack(
        localTrack: Track,
        localFileURL: URL,
        uploadedItem: DriveItem,
        uploadsFolderID: String,
        protectedFileIDs: Set<String>
    ) -> ConvertedLocalUpload {
        ensureDirectoriesExist()

        let urlExt = localFileURL.pathExtension.lowercased()
        let ext = uploadedItem.inferredExtension
            ?? localTrack.fileExtension
            ?? (urlExt.isEmpty ? "mp3" : urlExt)
        let offlineFilename = "\(uploadedItem.id).\(ext)"
        let offlineDestination = offlineDirectory.appendingPathComponent(offlineFilename)

        var offlineRelativePath: String?
        if fileManager.fileExists(atPath: offlineDestination.path) {
            try? fileManager.removeItem(at: offlineDestination)
        }
        do {
            try fileManager.copyItem(at: localFileURL, to: offlineDestination)
            excludeFromBackup(offlineDestination)
            touchFile(offlineDestination)
            offlineRelativePath = "DriveOffline/\(offlineFilename)"
        } catch {
            // If copying failed (e.g., tight free disk space), fall back to moving the file so
            // no extra storage is required and the track remains available offline.
            do {
                try fileManager.moveItem(at: localFileURL, to: offlineDestination)
                excludeFromBackup(offlineDestination)
                touchFile(offlineDestination)
                offlineRelativePath = "DriveOffline/\(offlineFilename)"
            } catch {
                offlineRelativePath = nil
            }
        }

        let newTrackID = "gdrive-\(uploadedItem.id)"
        var promotedArtworkPath: String?
        if let oldArtworkURL = resolvedDocumentFileURL(forRelativePath: localTrack.artworkRelativePath),
           fileManager.fileExists(atPath: oldArtworkURL.path) {
            let artworkDir = documentsDirectory.appendingPathComponent("Artwork", isDirectory: true)
            try? fileManager.createDirectory(at: artworkDir, withIntermediateDirectories: true)
            excludeFromBackup(artworkDir)
            let safeID = newTrackID.replacingOccurrences(of: "/", with: "_")
            let artworkExt = oldArtworkURL.pathExtension.isEmpty ? "jpg" : oldArtworkURL.pathExtension
            let newArtworkFilename = "\(safeID).\(artworkExt)"
            let newArtworkURL = artworkDir.appendingPathComponent(newArtworkFilename)
            if fileManager.fileExists(atPath: newArtworkURL.path) {
                try? fileManager.removeItem(at: newArtworkURL)
            }
            if (try? fileManager.copyItem(at: oldArtworkURL, to: newArtworkURL)) != nil {
                excludeFromBackup(newArtworkURL)
                promotedArtworkPath = "Artwork/\(newArtworkFilename)"
            }
        }

        let resolvedAlbumName = localTrack.cleanedAlbum.isEmpty
            ? Self.localUploadsAlbumName
            : localTrack.cleanedAlbum
        let resolvedFileSize = uploadedItem.size ?? localTrack.fileSize

        var stampedItem = uploadedItem
        stampedItem.dateAdded = localTrack.dateAdded

        let now = Date()
        if let existingIdx = driveAlbums.firstIndex(where: { $0.id == uploadsFolderID }) {
            var updatedAlbum = driveAlbums[existingIdx]
            updatedAlbum.items.removeAll { $0.id == stampedItem.id }
            updatedAlbum.items.insert(stampedItem, at: 0)
            updatedAlbum.lastRefreshed = now
            saveDriveAlbum(updatedAlbum)
        } else {
            let newAlbum = DriveAlbum(
                id: uploadsFolderID,
                name: Self.localUploadsAlbumName,
                items: [stampedItem],
                dateAdded: now,
                lastRefreshed: now
            )
            saveDriveAlbum(newAlbum)
        }

        let convertedTrack = Track(
            id: newTrackID,
            title: localTrack.title,
            artist: localTrack.artist,
            album: resolvedAlbumName,
            duration: localTrack.duration,
            source: .googleDrive,
            localRelativePath: offlineRelativePath,
            driveFileId: uploadedItem.id,
            mimeType: uploadedItem.mimeType,
            fileExtension: ext,
            fileSize: resolvedFileSize,
            artworkRelativePath: promotedArtworkPath,
            dateAdded: localTrack.dateAdded
        )

        if offlineRelativePath != nil {
            libraryService?.registerOfflineDriveTrack(convertedTrack)
        }
        libraryService?.removeTrack(localTrack)
        refreshStorageIndexes()
        if offlineRelativePath != nil {
            enforceCacheLimit(protectedFileIDs: protectedFileIDs)
        }

        return ConvertedLocalUpload(
            originalLocalTrackID: localTrack.id,
            convertedTrack: convertedTrack,
            uploadedItem: stampedItem
        )
    }

    private func resolvedDocumentFileURL(forRelativePath relativePath: String?) -> URL? {
        guard let relativePath, !relativePath.isEmpty else { return nil }
        return documentsDirectory.appendingPathComponent(relativePath)
    }

    /// Downloads small publicly shared data (such as `share.json`) directly from Google Drive without an API key.
    func downloadPublicDriveData(fileId: String) async throws -> Data {
        guard let url = PublicDriveDownloadHelper.directDownloadURL(fileId: fileId) else {
            throw DriveError.missingFileID
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DriveError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw DriveError.apiError(
                statusCode: http.statusCode,
                message: "Shared track list is no longer accessible on Google Drive."
            )
        }
        if PublicDriveDownloadHelper.isLikelyHTMLResponse(contentType: http.value(forHTTPHeaderField: "Content-Type"), prefixBytes: data) {
            throw DriveError.apiError(
                statusCode: 403,
                message: "Shared track list is private or temporarily unavailable on Google Drive."
            )
        }
        return data
    }

    /// Downloads a publicly shared Google Drive audio file without an API key into a temporary local URL.
    /// Automatically follows Google Drive's large-file (>100 MB) confirmation form if encountered.
    func downloadPublicDriveFile(
        fileId: String,
        expectedSize: Int64?,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        guard let initialURL = PublicDriveDownloadHelper.directDownloadURL(fileId: fileId) else {
            throw DriveError.missingFileID
        }
        return try await performPublicDriveFileDownload(
            url: initialURL,
            expectedSize: expectedSize,
            onProgress: onProgress,
            allowConfirmationRetry: true
        )
    }

    private func performPublicDriveFileDownload(
        url: URL,
        expectedSize: Int64?,
        onProgress: @escaping @Sendable (Double) -> Void,
        allowConfirmationRetry: Bool
    ) async throws -> URL {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 180

        let delegate = DownloadProgressDelegate(expectedSize: expectedSize, onProgress: onProgress)
        defer { delegate.invalidate() }

        let (downloadedTempURL, response) = try await session.download(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse else {
            try? fileManager.removeItem(at: downloadedTempURL)
            throw DriveError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            try? fileManager.removeItem(at: downloadedTempURL)
            throw DriveError.apiError(
                statusCode: http.statusCode,
                message: "Could not download shared track from Google Drive (HTTP \(http.statusCode))."
            )
        }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")
        let prefixData: Data
        if let handle = try? FileHandle(forReadingFrom: downloadedTempURL) {
            prefixData = (try? handle.read(upToCount: 512)) ?? Data()
            try? handle.close()
        } else {
            prefixData = Data()
        }

        if PublicDriveDownloadHelper.isLikelyHTMLResponse(contentType: contentType, prefixBytes: prefixData) {
            let htmlData = (try? Data(contentsOf: downloadedTempURL)) ?? Data()
            try? fileManager.removeItem(at: downloadedTempURL)
            if allowConfirmationRetry,
               let html = String(data: htmlData, encoding: .utf8),
               let confirmURL = PublicDriveDownloadHelper.extractVirusScanConfirmationURL(from: html) {
                return try await performPublicDriveFileDownload(
                    url: confirmURL,
                    expectedSize: expectedSize,
                    onProgress: onProgress,
                    allowConfirmationRetry: false
                )
            }
            throw DriveError.apiError(
                statusCode: 403,
                message: "This shared track is private or temporarily rate-limited by Google Drive."
            )
        }

        let safeTempURL = fileManager.temporaryDirectory
            .appendingPathComponent("ffmini-public-download-\(UUID().uuidString)")
        try fileManager.moveItem(at: downloadedTempURL, to: safeTempURL)
        return safeTempURL
    }

    /// Moves an already-downloaded shared audio file into `DriveOffline`, extracts metadata/artwork,
    /// and registers it in the local library so playback starts immediately without re-downloading.
    func registerImportedSharedTrack(
        localTempURL: URL,
        uploadedItem: DriveItem,
        albumName: String
    ) async throws -> Track {
        ensureDirectoriesExist()

        let ext = uploadedItem.inferredExtension ?? "mp3"
        let filename = "\(uploadedItem.id).\(ext)"
        let destinationURL = offlineDirectory.appendingPathComponent(filename)

        var canCacheLocally = true
        do {
            try enforceDiskSpaceSafetyGuard(protectedFileIDs: [uploadedItem.id])
        } catch {
            canCacheLocally = false
        }

        var offlineRelativePath: String?
        var metadata: ExtractedAudioMetadata?
        var artworkPath: String?

        if canCacheLocally {
            if fileManager.fileExists(atPath: destinationURL.path) {
                try? fileManager.removeItem(at: destinationURL)
            }
            try fileManager.copyItem(at: localTempURL, to: destinationURL)
            excludeFromBackup(destinationURL)
            touchFile(destinationURL)
            offlineRelativePath = "DriveOffline/\(filename)"
            let extracted = await AudioMetadataExtractor.extract(from: destinationURL)
            metadata = extracted
            artworkPath = saveArtworkIfPresent(extracted.artworkData, trackID: "gdrive-\(uploadedItem.id)")
        }

        var track = uploadedItem.toTrack(
            albumName: albumName,
            offlineRelativePath: offlineRelativePath,
            dateAdded: uploadedItem.dateAdded ?? Date()
        )
        track.title = metadata?.title ?? uploadedItem.displayTitle
        track.artist = metadata?.artist ?? ""
        track.album = metadata?.album ?? albumName
        track.duration = metadata?.duration ?? 0
        track.artworkRelativePath = artworkPath

        if offlineRelativePath != nil {
            libraryService?.registerOfflineDriveTrack(track)
            enforceCacheLimit(protectedFileIDs: [uploadedItem.id])
        }
        return track
    }

    // MARK: - Authorized HTTP Helpers

    private func validAccessToken() async throws -> String {
        if let accessTokenProvider {
            let token = try await accessTokenProvider()
            guard !token.isEmpty else {
                throw DriveError.notSignedIn
            }
            return token
        }
        if currentUser == nil && GIDSignIn.sharedInstance.currentUser == nil {
            await ensureSignedInHandler?()
        }
        guard let user = currentUser ?? GIDSignIn.sharedInstance.currentUser else {
            throw DriveError.notSignedIn
        }
        let refreshedUser = try await user.refreshTokensIfNeeded()
        currentUser = refreshedUser
        let token = refreshedUser.accessToken.tokenString
        guard !token.isEmpty else {
            throw DriveError.notSignedIn
        }
        return token
    }

    private func performAuthorizedMutation(
        url: URL,
        method: String,
        body: Data? = nil,
        contentType: String? = nil,
        allowRetry: Bool = true
    ) async throws -> Data {
        let token = try await validAccessToken()
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 60
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DriveError.invalidResponse
        }

        if http.statusCode == 401 && allowRetry {
            return try await performAuthorizedMutation(
                url: url,
                method: method,
                body: body,
                contentType: contentType,
                allowRetry: false
            )
        }

        guard (200...299).contains(http.statusCode) else {
            throw Self.parseAPIError(statusCode: http.statusCode, data: data)
        }

        return data
    }

    private func performAuthorizedDataRequest(
        url: URL,
        allowRetry: Bool = true,
        overrideAccessToken: String? = nil
    ) async throws -> Data {
        let token: String
        if let overrideAccessToken, !overrideAccessToken.isEmpty {
            token = overrideAccessToken
        } else {
            token = try await validAccessToken()
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DriveError.invalidResponse
        }

        if http.statusCode == 401 && allowRetry {
            return try await performAuthorizedDataRequest(url: url, allowRetry: false, overrideAccessToken: nil)
        }

        guard (200...299).contains(http.statusCode) else {
            throw Self.parseAPIError(statusCode: http.statusCode, data: data)
        }

        return data
    }

    private func performAuthorizedDownload(
        url: URL,
        expectedSize: Int64?,
        onProgress: @escaping @Sendable (Double) -> Void,
        allowRetry: Bool = true
    ) async throws -> URL {
        let token = try await validAccessToken()
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 120
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let delegate = DownloadProgressDelegate(expectedSize: expectedSize, onProgress: onProgress)
        defer { delegate.invalidate() }

        let (downloadedTempURL, response) = try await session.download(for: request, delegate: delegate)

        guard let http = response as? HTTPURLResponse else {
            try? fileManager.removeItem(at: downloadedTempURL)
            throw DriveError.invalidResponse
        }

        if http.statusCode == 401 && allowRetry {
            try? fileManager.removeItem(at: downloadedTempURL)
            return try await performAuthorizedDownload(
                url: url,
                expectedSize: expectedSize,
                onProgress: onProgress,
                allowRetry: false
            )
        }

        guard (200...299).contains(http.statusCode) else {
            let errorData = (try? Data(contentsOf: downloadedTempURL)) ?? Data()
            try? fileManager.removeItem(at: downloadedTempURL)
            throw Self.parseAPIError(statusCode: http.statusCode, data: errorData)
        }

        // Copy out of URLSession's ephemeral location into our own temp path so it survives across awaits.
        let safeTempURL = fileManager.temporaryDirectory
            .appendingPathComponent("ffmini-download-\(UUID().uuidString)")
        try fileManager.moveItem(at: downloadedTempURL, to: safeTempURL)
        return safeTempURL
    }

    private static func parseAPIError(statusCode: Int, data: Data) -> DriveError {
        if let envelope = try? JSONDecoder().decode(DriveAPIErrorEnvelope.self, from: data) {
            if let errors = envelope.error?.errors,
               errors.contains(where: { $0.reason == "storageQuotaExceeded" }) {
                return .apiError(
                    statusCode: statusCode,
                    message: "Your Google Drive storage is full. Free up space in Google Drive and try again."
                )
            }
            if let message = envelope.error?.message,
               !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .apiError(statusCode: statusCode, message: message)
            }
        }
        if statusCode == 401 {
            return .apiError(statusCode: statusCode, message: "Your Google session expired. Please sign in again.")
        }
        if statusCode == 403 {
            return .apiError(statusCode: statusCode, message: "Couldn't access this file in Google Drive. Please try again.")
        }
        return .apiError(statusCode: statusCode, message: "Google Drive returned HTTP \(statusCode).")
    }

    // MARK: - Helpers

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
        excludeFromBackup(artworkDir)
        let safeID = trackID.replacingOccurrences(of: "/", with: "_")
        let filename = "\(safeID).jpg"
        let destination = artworkDir.appendingPathComponent(filename)
        do {
            try data.write(to: destination, options: .atomic)
            excludeFromBackup(destination)
            return "Artwork/\(filename)"
        } catch {
            return nil
        }
    }

    enum DriveError: LocalizedError {
        case notSignedIn
        case missingFileID
        case notAnAudioFile
        case albumNotFound
        case invalidRequestURL
        case invalidResponse
        case insufficientStorage
        case apiError(statusCode: Int, message: String)

        var errorDescription: String? {
            switch self {
            case .notSignedIn:
                return "Please sign in with your Google account to access Google Drive."
            case .missingFileID:
                return "Invalid Google Drive file identifier."
            case .notAnAudioFile:
                return "The selected Google Drive item is not an audio file."
            case .albumNotFound:
                return "This Google Drive album could not be found."
            case .invalidRequestURL:
                return "Could not construct a valid Google Drive request URL."
            case .invalidResponse:
                return "Received an unexpected response from Google Drive."
            case .insufficientStorage:
                return "Caching is paused because device storage is below 1 GB. Free up space on your device to continue."
            case .apiError(_, let message):
                return message
            }
        }
    }
}
