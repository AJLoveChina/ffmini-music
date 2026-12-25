import Foundation
import GoogleSignIn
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
        let trashed: Bool?

        private enum CodingKeys: String, CodingKey {
            case id, name, mimeType, size, modifiedTime, fileExtension, trashed
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.id = try container.decodeIfPresent(String.self, forKey: .id)
            self.name = try container.decodeIfPresent(String.self, forKey: .name)
            self.mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType)
            self.modifiedTime = try container.decodeIfPresent(String.self, forKey: .modifiedTime)
            self.fileExtension = try container.decodeIfPresent(String.self, forKey: .fileExtension)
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

    private func fetchFileMetadata(fileId: String) async throws -> DriveFileListResponse.RawFile {
        let encodedID = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        guard var components = URLComponents(string: "\(Self.driveFilesEndpoint)/\(encodedID)") else {
            throw DriveError.invalidRequestURL
        }
        components.queryItems = [
            URLQueryItem(name: "fields", value: "id,name,mimeType,size,modifiedTime,fileExtension,trashed"),
            URLQueryItem(name: "supportsAllDrives", value: "true")
        ]
        guard let url = components.url else {
            throw DriveError.invalidRequestURL
        }

        let data = try await performAuthorizedDataRequest(url: url)
        return try JSONDecoder().decode(DriveFileListResponse.RawFile.self, from: data)
    }

    // MARK: - Google Picker Payload & HTML Helpers

    struct PickedDocumentsResult: Sendable {
        let audioItems: [DriveItem]
        let skippedNonAudioCount: Int
        let firstParentID: String?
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

    static func buildPickerHTML(
        apiKey: String,
        appId: String,
        oauthToken: String,
        origin: String = "https://localhost"
    ) -> String {
        let configDict: [String: String] = [
            "apiKey": apiKey,
            "appId": appId,
            "oauthToken": oauthToken,
            "origin": origin
        ]
        let configJSON: String
        if let data = try? JSONSerialization.data(withJSONObject: configDict, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            configJSON = json
        } else {
            configJSON = "{}"
        }

        return """
        <!DOCTYPE html>
        <html>
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
          <style>
            html, body {
              margin: 0;
              padding: 0;
              width: 100%;
              height: 100%;
              overflow: hidden;
              background: #ffffff;
              font-family: -apple-system, BlinkMacSystemFont, sans-serif;
            }
            .picker-dialog,
            .picker.modal-dialog {
              position: fixed !important;
              top: 0 !important;
              left: 0 !important;
              width: 100% !important;
              height: 100% !important;
              max-width: 100% !important;
              max-height: 100% !important;
              margin: 0 !important;
              padding: 0 !important;
              border: none !important;
              box-shadow: none !important;
              transform: none !important;
            }
            .picker-dialog-content,
            .picker-dialog-frame {
              width: 100% !important;
              height: 100% !important;
            }
            .picker-dialog-bg {
              display: none !important;
            }
            #status {
              display: flex;
              align-items: center;
              justify-content: center;
              height: 100%;
              color: #666;
              font-size: 15px;
              text-align: center;
              padding: 24px;
              box-sizing: border-box;
            }
          </style>
        </head>
        <body>
          <div id="status">Loading Google Drive Picker…</div>
          <script>
            (function() {
              const config = \(configJSON);

              function post(payload) {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.drivePicker) {
                  window.webkit.messageHandlers.drivePicker.postMessage(payload);
                }
              }

              window.onApiLoad = function() {
                gapi.load('picker', {
                  callback: function() {
                    try {
                      const docsView = new google.picker.DocsView(google.picker.ViewId.DOCS)
                        .setIncludeFolders(true)
                        .setSelectFolderEnabled(false)
                        .setMode(google.picker.DocsViewMode.LIST);

                      const builder = new google.picker.PickerBuilder()
                        .enableFeature(google.picker.Feature.MULTISELECT_ENABLED)
                        .enableFeature(google.picker.Feature.SUPPORT_DRIVES)
                        .setOAuthToken(config.oauthToken)
                        .setDeveloperKey(config.apiKey)
                        .setOrigin(config.origin)
                        .addView(docsView)
                        .setTitle('Select Music Files')
                        .setCallback(function(data) {
                          const action = data[google.picker.Response.ACTION];
                          if (action === google.picker.Action.PICKED) {
                            const docs = (data[google.picker.Response.DOCUMENTS] || []).map(function(doc) {
                              return {
                                id: doc[google.picker.Document.ID] || '',
                                name: doc[google.picker.Document.NAME] || '',
                                mimeType: doc[google.picker.Document.MIME_TYPE] || '',
                                sizeBytes: doc[google.picker.Document.SIZE_BYTES] || 0,
                                lastEditedUtc: doc[google.picker.Document.LAST_EDITED_UTC] || 0,
                                parentId: doc[google.picker.Document.PARENT_ID] || ''
                              };
                            });
                            post({ action: 'picked', documents: docs });
                          } else if (action === google.picker.Action.CANCEL) {
                            post({ action: 'cancel' });
                          }
                        });

                      if (config.appId) {
                        builder.setAppId(config.appId);
                      }

                      const picker = builder.build();
                      document.getElementById('status').style.display = 'none';
                      picker.setVisible(true);
                      post({ action: 'loaded' });
                    } catch (err) {
                      document.getElementById('status').textContent = 'Failed to open Google Picker.';
                      post({ action: 'error', message: String(err && err.message ? err.message : err) });
                    }
                  },
                  onerror: function() {
                    document.getElementById('status').textContent = 'Failed to load Google Picker API.';
                    post({ action: 'error', message: 'Failed to load Google Picker API library.' });
                  }
                });
              };

              const script = document.createElement('script');
              script.src = 'https://apis.google.com/js/api.js?onload=onApiLoad';
              script.async = true;
              script.onerror = function() {
                document.getElementById('status').textContent = 'Unable to reach Google Picker.';
                post({ action: 'error', message: 'Unable to load Google Picker script. Check your network connection.' });
              };
              document.body.appendChild(script);
            })();
          </script>
        </body>
        </html>
        """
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

    private func performAuthorizedDataRequest(url: URL, allowRetry: Bool = true) async throws -> Data {
        let token = try await validAccessToken()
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
            return try await performAuthorizedDataRequest(url: url, allowRetry: false)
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
