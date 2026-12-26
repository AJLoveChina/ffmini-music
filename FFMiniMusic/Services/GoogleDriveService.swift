import CryptoKit
import Foundation
import GoogleSignIn
import Observation
import Security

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
    struct Body: Decodable {
        let code: Int?
        let message: String?
    }
    let error: Body?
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

enum DriveDeletionMode: Sendable {
    /// Moves the file into Google Drive's Trash (recoverable in Google Drive for 30 days).
    case moveToTrash
    /// Permanently deletes the file from Google Drive immediately (cannot be undone).
    case permanent
}

struct DriveBatchDeleteResult: Sendable {
    var deletedFileIDs: Set<String> = []
    var failures: [(fileId: String, message: String)] = []
}

@MainActor
@Observable
final class GoogleDriveService: DriveAudioResolving {
    private static let driveFilesEndpoint = "https://www.googleapis.com/drive/v3/files"

    private(set) var activeDownloads: [String: Double] = [:]
    private(set) var offlineFileIDs: Set<String> = []
    private(set) var cachedFileIDs: Set<String> = []
    private(set) var driveAlbums: [DriveAlbum] = []
    private(set) var refreshingAlbumIDs: Set<String> = []

    private var activeDownloadTokens: [String: UUID] = [:]
    private var currentUser: GIDGoogleUser?
    private let accessTokenProvider: (@MainActor () async throws -> String)?
    private let session: URLSession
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
        accessTokenProvider: (@MainActor () async throws -> String)? = nil
    ) {
        let defaultCacheRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        self.cacheDirectory = cacheDirectory ?? defaultCacheRoot.appendingPathComponent("DriveAudioCache", isDirectory: true)
        self.documentsDirectory = documentsDirectory
        self.offlineDirectory = documentsDirectory.appendingPathComponent("DriveOffline", isDirectory: true)
        self.libraryService = libraryService
        self.session = session
        self.accessTokenProvider = accessTokenProvider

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

    private func ensureDirectoriesExist() {
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: offlineDirectory, withIntermediateDirectories: true)
    }

    func refreshStorageIndexes() {
        let offlineMap = indexedFilenamesByID(in: offlineDirectory)
        offlineFilenamesByID = offlineMap
        offlineFileIDs = Set(offlineMap.keys)
        cachedFileIDs = Set(indexedFilenamesByID(in: cacheDirectory).keys)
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

    // MARK: - Drive Albums Persistence & Management

    func loadDriveAlbums() {
        guard fileManager.fileExists(atPath: driveAlbumsIndexURL.path) else {
            driveAlbums = []
            return
        }
        do {
            let data = try Data(contentsOf: driveAlbumsIndexURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            driveAlbums = try decoder.decode([DriveAlbum].self, from: data)
        } catch {
            driveAlbums = []
        }
    }

    private func saveDriveAlbums() {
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

    /// Refreshes the user's OAuth token for passing into Google Picker (`drive.file` scope).
    func validAccessTokenForPicker() async throws -> String {
        try await validAccessToken()
    }

    /// Best-effort folder name lookup (only succeeds if the folder itself is accessible under `drive.file`).
    func tryFetchFolderName(folderID: String) async -> String? {
        guard !folderID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return try? await fetchFolderName(folderID: folderID)
    }

    /// Saves or merges audio files selected via Google Picker into a Drive album.
    /// Enriches missing metadata (exact file size, modified date, extension) using the newly granted `drive.file` access.
    @discardableResult
    func addPickedFiles(
        _ items: [DriveItem],
        albumName: String,
        existingAlbumID: String? = nil
    ) async -> DriveAlbum {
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
            for item in enriched where seen.insert(item.id).inserted {
                updated.items.append(item)
            }
            updated.lastRefreshed = now
            saveDriveAlbum(updated)
            return updated
        }

        var seen = Set<String>()
        let uniqueItems = enriched.filter { seen.insert($0.id).inserted }
        let album = DriveAlbum(
            id: "picker-\(UUID().uuidString)",
            name: resolvedName,
            items: uniqueItems,
            dateAdded: now,
            lastRefreshed: now
        )
        saveDriveAlbum(album)
        return album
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
                if let updatedItem = raw.toDriveItem() {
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
        loginHint: String? = nil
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
            return .error("Google Picker session verification failed. Please try again.")
        }

        if let error = params["error"]?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
            if error == "access_denied" {
                return .cancelled
            }
            let detail = params["error_description"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .error((detail?.isEmpty == false) ? detail! : "Google Picker returned an error (\(error)).")
        }

        guard let code = params["code"]?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty else {
            return .error("Google did not return an authorization code. Please try again.")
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

    private static func encodeBase64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Hosted Google Picker URL & Callback Helpers (Legacy Web Fallback)

    static let hostedPickerBaseURL = URL(string: "https://music.ffmini.com/picker/")!

    private static let rfc3986Unreserved = CharacterSet.alphanumerics
        .union(CharacterSet(charactersIn: "-._~"))

    struct PickedDocumentsResult: Equatable, Sendable {
        let audioItems: [DriveItem]
        let skippedNonAudioCount: Int
        let firstParentID: String?
    }

    enum HostedPickerCallbackResult: Equatable, Sendable {
        case picked(PickedDocumentsResult)
        case cancelled
        case error(String)
    }

    static func parsePickedDocuments(_ rawDocuments: [[String: Any]]) -> PickedDocumentsResult {
        var audioItems: [DriveItem] = []
        var skippedCount = 0
        var firstParentID: String?
        var seenIDs = Set<String>()

        for doc in rawDocuments {
            guard let id = doc["id"] as? String, !id.isEmpty,
                  let name = doc["name"] as? String, !name.isEmpty else {
                continue
            }
            guard seenIDs.insert(id).inserted else { continue }

            let mimeType = (doc["mimeType"] as? String) ?? "application/octet-stream"
            let size: Int64?
            if let num = doc["sizeBytes"] as? NSNumber, num.int64Value > 0 {
                size = num.int64Value
            } else if let intVal = doc["sizeBytes"] as? Int64, intVal > 0 {
                size = intVal
            } else if let strVal = doc["sizeBytes"] as? String, let parsed = Int64(strVal), parsed > 0 {
                size = parsed
            } else {
                size = nil
            }

            let modifiedTime: Date?
            if let millis = doc["lastEditedUtc"] as? NSNumber, millis.doubleValue > 0 {
                modifiedTime = Date(timeIntervalSince1970: millis.doubleValue / 1000.0)
            } else if let millis = doc["lastEditedUtc"] as? Double, millis > 0 {
                modifiedTime = Date(timeIntervalSince1970: millis / 1000.0)
            } else {
                modifiedTime = nil
            }

            if firstParentID == nil,
               let parent = doc["parentId"] as? String,
               !parent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                firstParentID = parent
            }

            let ext = (name as NSString).pathExtension
            let item = DriveItem(
                id: id,
                name: name,
                mimeType: mimeType,
                size: size,
                modifiedTime: modifiedTime,
                fileExtension: ext.isEmpty ? nil : ext.lowercased()
            )
            if item.isAudio {
                audioItems.append(item)
            } else {
                skippedCount += 1
            }
        }

        return PickedDocumentsResult(
            audioItems: audioItems,
            skippedNonAudioCount: skippedCount,
            firstParentID: firstParentID
        )
    }

    /// Builds the `https://music.ffmini.com/picker/#...` URL launched inside `ASWebAuthenticationSession`.
    /// All sensitive parameters (OAuth token, API key) are placed strictly in the URL fragment (`#`)
    /// so they are never sent over HTTP to any server.
    static func buildHostedPickerURL(
        apiKey: String,
        appId: String,
        oauthToken: String,
        callbackScheme: String,
        state: String,
        baseURL: URL = hostedPickerBaseURL
    ) -> URL? {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = oauthToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedScheme = callbackScheme.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedState = state.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty, !trimmedToken.isEmpty, !trimmedScheme.isEmpty, !trimmedState.isEmpty,
              var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }

        var pairs: [(String, String)] = [
            ("apiKey", trimmedKey),
            ("oauthToken", trimmedToken),
            ("callbackScheme", trimmedScheme),
            ("state", trimmedState)
        ]
        let trimmedAppID = appId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedAppID.isEmpty {
            pairs.append(("appId", trimmedAppID))
        }

        let encodedFragment = pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")

        components.query = nil
        components.percentEncodedFragment = encodedFragment
        return components.url
    }

    static func parseHostedPickerCallbackURL(
        _ url: URL,
        expectedState: String
    ) -> HostedPickerCallbackResult {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .error("Received an invalid callback URL from Google Picker.")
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
            return .error("Google Picker session verification failed. Please try again.")
        }

        switch params["action"] {
        case "cancel":
            return .cancelled
        case "error":
            let message = params["message"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .error((message?.isEmpty == false) ? message! : "Failed to open Google Picker.")
        case "picked":
            guard let encodedDocs = params["docs"], !encodedDocs.isEmpty,
                  let decodedData = decodeBase64URL(encodedDocs),
                  let rawDocs = (try? JSONSerialization.jsonObject(with: decodedData)) as? [[String: Any]] else {
                return .error("Could not decode the files selected in Google Picker.")
            }
            return .picked(parsePickedDocuments(rawDocs))
        default:
            return .error("Received an unexpected response from Google Picker.")
        }
    }

    private static func decodeBase64URL(_ encoded: String) -> Data? {
        var base64 = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: base64)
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

    func downloadForOffline(item: DriveItem, albumName: String = "") async throws -> Track {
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

        var track = item.toTrack(albumName: albumName, offlineRelativePath: "DriveOffline/\(filename)")
        track.title = metadata.title ?? item.displayTitle
        track.artist = metadata.artist ?? ""
        track.album = metadata.album ?? albumName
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

    // MARK: - Delete from Google Drive (Confirmed by User in Deleted Album)

    static func buildDeleteRequest(
        fileId: String,
        mode: DriveDeletionMode,
        accessToken: String
    ) throws -> URLRequest {
        guard !fileId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DriveError.missingFileID
        }
        let encodedID = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        guard var components = URLComponents(string: "\(Self.driveFilesEndpoint)/\(encodedID)") else {
            throw DriveError.invalidRequestURL
        }
        components.queryItems = [
            URLQueryItem(name: "supportsAllDrives", value: "true")
        ]
        guard let url = components.url else {
            throw DriveError.invalidRequestURL
        }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        switch mode {
        case .permanent:
            request.httpMethod = "DELETE"
        case .moveToTrash:
            request.httpMethod = "PATCH"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{\"trashed\":true}".utf8)
        }

        return request
    }

    /// Deletes or trashes a single file on Google Drive via Drive REST API v3,
    /// then cleans up its local offline/cached copy and removes it from saved Drive albums.
    /// HTTP 404 is treated as already deleted on Google Drive so stale deleted items can be cleared.
    func deleteFileFromDrive(fileId: String, mode: DriveDeletionMode) async throws {
        try await performAuthorizedDeleteRequest(fileId: fileId, mode: mode, allowRetry: true)
        cleanupLocalArtifactsForDeletedDriveFiles(Set([fileId]))
    }

    /// Deletes or trashes multiple files on Google Drive sequentially with progress reporting.
    /// Succeeding files are cleaned up immediately even if another file fails.
    func deleteFilesFromDrive(
        fileIds: [String],
        mode: DriveDeletionMode,
        onProgress: (@MainActor (_ completed: Int, _ total: Int) -> Void)? = nil
    ) async -> DriveBatchDeleteResult {
        var result = DriveBatchDeleteResult()
        let uniqueIDs = Array(NSOrderedSet(array: fileIds)) as? [String] ?? fileIds
        let total = uniqueIDs.count

        for (index, fileId) in uniqueIDs.enumerated() {
            do {
                try await performAuthorizedDeleteRequest(fileId: fileId, mode: mode, allowRetry: true)
                result.deletedFileIDs.insert(fileId)
            } catch {
                result.failures.append((fileId: fileId, message: error.localizedDescription))
            }
            onProgress?(index + 1, total)
        }

        if !result.deletedFileIDs.isEmpty {
            cleanupLocalArtifactsForDeletedDriveFiles(result.deletedFileIDs)
        }

        return result
    }

    private func cleanupLocalArtifactsForDeletedDriveFiles(_ fileIds: Set<String>) {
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

    private func performAuthorizedDeleteRequest(
        fileId: String,
        mode: DriveDeletionMode,
        allowRetry: Bool
    ) async throws {
        let token = try await validAccessToken()
        let request = try Self.buildDeleteRequest(fileId: fileId, mode: mode, accessToken: token)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DriveError.invalidResponse
        }

        if http.statusCode == 401 && allowRetry {
            try await performAuthorizedDeleteRequest(fileId: fileId, mode: mode, allowRetry: false)
            return
        }

        // 2xx = deleted/trashed; 404 = file was already deleted outside the app.
        if (200...299).contains(http.statusCode) || http.statusCode == 404 {
            return
        }

        throw Self.parseAPIError(statusCode: http.statusCode, data: data)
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
        if let envelope = try? JSONDecoder().decode(DriveAPIErrorEnvelope.self, from: data),
           let message = envelope.error?.message,
           !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .apiError(statusCode: statusCode, message: message)
        }
        if statusCode == 401 {
            return .apiError(statusCode: statusCode, message: "Your Google session expired. Please sign in again.")
        }
        if statusCode == 403 {
            return .apiError(statusCode: statusCode, message: "Google Drive access was denied (HTTP 403). Check Drive permissions and API access.")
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
        case albumNotFound
        case invalidRequestURL
        case invalidResponse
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
            case .apiError(_, let message):
                return message
            }
        }
    }
}
