import Foundation
import Observation

@MainActor
@Observable
final class MusicShareService {
    static let defaultAPIBaseURL = URL(string: "https://music.ffmini.com")!
    static let defaultGroupName = "My Shared Music"
    static let shareFolderName = "FFmini Music Shares"
    static let shareManifestFileName = "share.json"
    static let importedRootFolderName = "FFmini Music"

    struct ImportProgress: Equatable, Sendable {
        let currentIndex: Int
        let totalCount: Int
        let trackTitle: String
        let phase: Phase
        let trackFraction: Double

        enum Phase: Equatable, Sendable {
            case downloading
            case uploading
        }

        var overallFraction: Double {
            guard totalCount > 0 else { return 0 }
            let completed = Double(max(0, currentIndex - 1))
            let currentContribution: Double = switch phase {
            case .downloading:
                trackFraction * 0.55
            case .uploading:
                0.55 + trackFraction * 0.45
            }
            return min(1.0, max(0.0, (completed + currentContribution) / Double(totalCount)))
        }
    }

    struct FailedTrack: Identifiable, Sendable {
        var id: String { track.id }
        let track: SharedTrackItem
        let reason: String
    }

    struct ImportResult: Sendable {
        let album: DriveAlbum
        let importedTracks: [Track]
        let failedTracks: [FailedTrack]
    }

    private struct PersistedShareState: Codable {
        let userEmail: String?
        let share: RemoteShareRecord?
        let manifest: SharedMusicManifest?
    }

    private struct ShareEnvelope: Decodable {
        let share: RemoteShareRecord?
    }

    private struct APIErrorEnvelope: Decodable {
        let error: String?
    }

    private(set) var currentShare: RemoteShareRecord?
    private(set) var currentManifest: SharedMusicManifest?
    private(set) var isLoading = false
    private(set) var isSaving = false
    private(set) var removingTrackIDs: Set<String> = []
    private(set) var statusMessage: String?
    var errorMessage: String?

    /// Drives the incoming shared-music import sheet when the user opens a share link.
    var incomingShare: IncomingShareRequest?

    var isSharingActive: Bool {
        currentShare != nil
    }

    var activeSharedTrackCount: Int {
        if let manifest = currentManifest, !manifest.tracks.isEmpty {
            return manifest.tracks.count
        }
        return currentShare?.trackCount ?? 0
    }

    private let authService: GoogleAuthService
    private let driveService: GoogleDriveService
    private let apiBaseURL: URL
    private let session: URLSession
    private let documentsDirectory: URL
    private let fileManager = FileManager.default
    private let idTokenProvider: (@MainActor () async throws -> String)?

    private var stateFileURL: URL {
        documentsDirectory.appendingPathComponent("music_share_state.json")
    }

    init(
        authService: GoogleAuthService,
        driveService: GoogleDriveService,
        apiBaseURL: URL = MusicShareService.defaultAPIBaseURL,
        session: URLSession = .shared,
        documentsDirectory: URL = Track.documentsDirectory,
        idTokenProvider: (@MainActor () async throws -> String)? = nil
    ) {
        self.authService = authService
        self.driveService = driveService
        self.apiBaseURL = apiBaseURL
        self.session = session
        self.documentsDirectory = documentsDirectory
        self.idTokenProvider = idTokenProvider
        loadPersistedState()
    }

    // MARK: - Deep Links & Universal Links

    @discardableResult
    func handleIncomingURL(_ url: URL) -> Bool {
        guard let hashId = ShareLinkParser.extractHashID(from: url) else {
            return false
        }
        incomingShare = IncomingShareRequest(hashId: hashId)
        return true
    }

    func handleUserChanged(email: String?) {
        guard let email, !email.isEmpty else {
            clearLocalState()
            return
        }
        if let persisted = readPersistedState(),
           let savedEmail = persisted.userEmail,
           savedEmail.caseInsensitiveCompare(email) != .orderedSame {
            clearLocalState()
        }
    }

    // MARK: - User A: Manage Single Sharing Group

    func refreshMyShare() async {
        guard authService.isSignedIn else {
            clearLocalState()
            return
        }
        guard !isLoading else { return }

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let idToken = try await validIDToken()
            let url = apiBaseURL.appendingPathComponent("api/share")
            let data = try await performBackendRequest(url: url, method: "GET", bearerToken: idToken)
            let envelope = try JSONDecoder().decode(ShareEnvelope.self, from: data)

            guard let remote = envelope.share else {
                currentShare = nil
                currentManifest = nil
                persistState()
                return
            }

            currentShare = remote

            if let manifestData = await fetchManifestDataForOwner(fileId: remote.manifestFileId),
               let decoded = Self.decodeManifest(from: manifestData) {
                currentManifest = decoded
            }
            persistState()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func saveShare(
        name rawName: String,
        selectedItems: [DriveItem],
        onStatus: (@MainActor (String) -> Void)? = nil
    ) async throws -> RemoteShareRecord {
        let trimmedName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? Self.defaultGroupName : String(trimmedName.prefix(120))
        let uniqueItems = Self.deduplicatedAudioItems(selectedItems)
        guard !uniqueItems.isEmpty else {
            throw ShareError.noTracksSelected
        }

        isSaving = true
        errorMessage = nil
        defer {
            isSaving = false
            statusMessage = nil
        }

        let previousTracksByID: [String: SharedTrackItem] = Dictionary(
            uniqueKeysWithValues: (currentManifest?.tracks ?? []).map { ($0.id, $0) }
        )
        let selectedIDs = Set(uniqueItems.map(\.id))

        // 1. Set public link permission (`allowFileDiscovery: false`) in batch on selected Drive tracks.
        let initialShareText = uniqueItems.count == 1
            ? "Sharing 1 track..."
            : "Sharing \(uniqueItems.count) tracks..."
        statusMessage = initialShareText
        onStatus?(initialShareText)

        let permissionResults = try await driveService.ensurePublicReadPermissions(
            fileIds: uniqueItems.map(\.id)
        ) { completed, total in
            let progressText = total > DriveBatchHTTP.maxBatchSize
                ? "Sharing tracks (\(completed) of \(total))..."
                : "Sharing \(total) \(total == 1 ? "track" : "tracks")..."
            self.statusMessage = progressText
            onStatus?(progressText)
        }

        var manifestTracks: [SharedTrackItem] = []
        manifestTracks.reserveCapacity(uniqueItems.count)

        for item in uniqueItems {
            let madePublicByApp: Bool
            if let existing = previousTracksByID[item.id] {
                madePublicByApp = existing.madePublicByApp ?? true
            } else {
                madePublicByApp = permissionResults[item.id] ?? true
            }
            manifestTracks.append(SharedTrackItem(from: item, madePublicByApp: madePublicByApp))
        }

        // 2. Revert tracks removed from the sharing group back to private in batch if FFmini Music made them public.
        let removedAppSharedIDs = previousTracksByID.values
            .filter { !selectedIDs.contains($0.id) && ($0.madePublicByApp ?? true) }
            .map(\.id)

        if !removedAppSharedIDs.isEmpty {
            let revertText = "Updating permissions for removed tracks..."
            statusMessage = revertText
            onStatus?(revertText)
            await driveService.removePublicReadPermissions(fileIds: removedAppSharedIDs)
        }

        // 3. Upload / update `share.json` inside `FFmini Music Shares` in User A's Drive.
        let manifestStep = "Saving track list to Google Drive..."
        statusMessage = manifestStep
        onStatus?(manifestStep)

        let now = Date()
        let manifest = SharedMusicManifest(
            name: resolvedName,
            createdAt: currentManifest?.createdAt ?? now,
            updatedAt: now,
            tracks: manifestTracks
        )
        let manifestData = try Self.encodeManifest(manifest)
        let shareFolderID = try await driveService.findOrCreateAppFolder(named: Self.shareFolderName)
        let manifestFileID = try await driveService.uploadJSONFile(
            data: manifestData,
            fileName: Self.shareManifestFileName,
            folderId: shareFolderID,
            existingFileId: currentShare?.manifestFileId
        )
        _ = try await driveService.ensurePublicReadPermission(fileId: manifestFileID)

        // 4. Register / update User A's single sharing group on `music.ffmini.com`.
        let linkStep = "Generating share link..."
        statusMessage = linkStep
        onStatus?(linkStep)

        let idToken = try await validIDToken()
        let payload: [String: Any] = [
            "name": resolvedName,
            "manifestFileId": manifestFileID,
            "trackCount": manifestTracks.count
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let url = apiBaseURL.appendingPathComponent("api/share")
        let responseData = try await performBackendRequest(
            url: url,
            method: "PUT",
            bearerToken: idToken,
            body: body
        )
        let envelope = try JSONDecoder().decode(ShareEnvelope.self, from: responseData)
        guard let record = envelope.share else {
            throw ShareError.invalidServerResponse
        }

        currentShare = record
        currentManifest = manifest
        persistState()
        return record
    }

    @discardableResult
    func renameShare(to rawName: String) async throws -> RemoteShareRecord {
        guard let existingShare = currentShare else {
            throw ShareError.shareNotFound
        }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ShareError.invalidName
        }
        let resolvedName = String(trimmed.prefix(120))

        isSaving = true
        errorMessage = nil
        statusMessage = "Updating share name..."
        defer {
            isSaving = false
            statusMessage = nil
        }

        var manifestFileID = existingShare.manifestFileId
        var updatedManifest = currentManifest

        if var manifest = currentManifest {
            manifest.name = resolvedName
            manifest.updatedAt = Date()
            let data = try Self.encodeManifest(manifest)
            let shareFolderID = try await driveService.findOrCreateAppFolder(named: Self.shareFolderName)
            manifestFileID = try await driveService.uploadJSONFile(
                data: data,
                fileName: Self.shareManifestFileName,
                folderId: shareFolderID,
                existingFileId: existingShare.manifestFileId
            )
            _ = try await driveService.ensurePublicReadPermission(fileId: manifestFileID)
            updatedManifest = manifest
        }

        let idToken = try await validIDToken()
        let payload: [String: Any] = [
            "name": resolvedName,
            "manifestFileId": manifestFileID,
            "trackCount": max(1, updatedManifest?.tracks.count ?? existingShare.trackCount)
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let url = apiBaseURL.appendingPathComponent("api/share")
        let responseData = try await performBackendRequest(
            url: url,
            method: "PUT",
            bearerToken: idToken,
            body: body
        )
        let envelope = try JSONDecoder().decode(ShareEnvelope.self, from: responseData)
        guard let record = envelope.share else {
            throw ShareError.invalidServerResponse
        }

        currentShare = record
        currentManifest = updatedManifest
        persistState()
        return record
    }

    @discardableResult
    func removeSharedTrack(id trackID: String) async throws -> RemoteShareRecord {
        guard let existingShare = currentShare, var manifest = currentManifest else {
            throw ShareError.shareNotFound
        }
        guard let removedTrack = manifest.tracks.first(where: { $0.id == trackID }) else {
            return existingShare
        }
        let remainingTracks = manifest.tracks.filter { $0.id != trackID }
        guard !remainingTracks.isEmpty else {
            throw ShareError.noTracksSelected
        }

        isSaving = true
        removingTrackIDs.insert(trackID)
        errorMessage = nil
        statusMessage = "Removing track..."
        defer {
            removingTrackIDs.remove(trackID)
            isSaving = false
            statusMessage = nil
        }

        manifest.tracks = remainingTracks
        manifest.updatedAt = Date()
        let data = try Self.encodeManifest(manifest)
        let shareFolderID = try await driveService.findOrCreateAppFolder(named: Self.shareFolderName)
        let manifestFileID = try await driveService.uploadJSONFile(
            data: data,
            fileName: Self.shareManifestFileName,
            folderId: shareFolderID,
            existingFileId: existingShare.manifestFileId
        )
        _ = try await driveService.ensurePublicReadPermission(fileId: manifestFileID)

        let idToken = try await validIDToken()
        let payload: [String: Any] = [
            "name": existingShare.name,
            "manifestFileId": manifestFileID,
            "trackCount": remainingTracks.count
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let url = apiBaseURL.appendingPathComponent("api/share")
        let responseData = try await performBackendRequest(
            url: url,
            method: "PUT",
            bearerToken: idToken,
            body: body
        )
        let envelope = try JSONDecoder().decode(ShareEnvelope.self, from: responseData)
        guard let record = envelope.share else {
            throw ShareError.invalidServerResponse
        }

        if removedTrack.madePublicByApp ?? true {
            try? await driveService.removePublicReadPermission(fileId: trackID)
        }

        currentShare = record
        currentManifest = manifest
        persistState()
        return record
    }

    /// Stops sharing immediately: deletes the backend link, removes `share.json`, and reverts
    /// tracks that FFmini Music made public back to private in Google Drive.
    func stopSharing() async throws {
        isSaving = true
        errorMessage = nil
        statusMessage = "Stopping share..."
        defer {
            isSaving = false
            statusMessage = nil
        }

        let shareToStop = currentShare
        let manifestToStop = currentManifest

        // 1. Delete backend link first so `music.ffmini.com/s/<hashId>` stops working immediately.
        let idToken = try await validIDToken()
        let url = apiBaseURL.appendingPathComponent("api/share")
        _ = try await performBackendRequest(url: url, method: "DELETE", bearerToken: idToken)

        // 2. Delete `share.json` from User A's Drive (best-effort).
        if let manifestFileId = shareToStop?.manifestFileId, !manifestFileId.isEmpty {
            statusMessage = "Removing share list from Google Drive..."
            try? await driveService.deleteDriveFile(fileId: manifestFileId)
        }

        // 3. Revert audio tracks made public by FFmini Music back to private in batch (best-effort).
        if let tracks = manifestToStop?.tracks {
            let tracksToPrivatize = tracks.filter { $0.madePublicByApp ?? true }
            if !tracksToPrivatize.isEmpty {
                statusMessage = tracksToPrivatize.count == 1
                    ? "Setting track back to private..."
                    : "Setting \(tracksToPrivatize.count) tracks back to private..."
                await driveService.removePublicReadPermissions(
                    fileIds: tracksToPrivatize.map(\.id)
                ) { completed, total in
                    if total > DriveBatchHTTP.maxBatchSize {
                        self.statusMessage = "Setting tracks back to private (\(completed) of \(total))..."
                    }
                }
            }
        }

        currentShare = nil
        currentManifest = nil
        persistState()
    }

    // MARK: - User B: Load & Import Shared Music

    func loadPublicShare(hashId: String) async throws -> (record: RemoteShareRecord, manifest: SharedMusicManifest) {
        guard ShareLinkParser.isValidHashID(hashId) else {
            throw ShareError.shareNotFound
        }
        let encodedHash = hashId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? hashId
        let url = apiBaseURL.appendingPathComponent("api/shares/\(encodedHash)")
        let data = try await performBackendRequest(url: url, method: "GET", bearerToken: nil)
        let envelope = try JSONDecoder().decode(ShareEnvelope.self, from: data)
        guard let record = envelope.share else {
            throw ShareError.shareNotFound
        }

        let manifestData = try await driveService.downloadPublicDriveData(fileId: record.manifestFileId)
        guard var manifest = Self.decodeManifest(from: manifestData) else {
            throw ShareError.invalidManifest
        }
        if manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            manifest.name = record.name
        }
        return (record, manifest)
    }

    /// Downloads publicly shared tracks, uploads copies into User B's own Google Drive under
    /// `drive.file`, caches them locally, and registers them as a playable `DriveAlbum`.
    func importSharedTracks(
        manifest: SharedMusicManifest,
        tracks: [SharedTrackItem],
        onProgress: @escaping @MainActor @Sendable (ImportProgress) -> Void
    ) async throws -> ImportResult {
        guard !tracks.isEmpty else {
            throw ShareError.noTracksSelected
        }

        let cleanAlbumName = CJKTextDecoder.repairMojibakeIfNeeded(
            manifest.name.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let resolvedAlbumName = cleanAlbumName.isEmpty ? Self.defaultGroupName : cleanAlbumName

        let rootFolderID = try await driveService.findOrCreateAppFolder(named: Self.importedRootFolderName)
        let targetFolderID = try await driveService.findOrCreateAppFolder(
            named: resolvedAlbumName,
            parentFolderId: rootFolderID
        )

        var uploadedItems: [DriveItem] = []
        var importedTracks: [Track] = []
        var failedTracks: [FailedTrack] = []

        for (index, sharedTrack) in tracks.enumerated() {
            let trackNumber = index + 1
            let title = sharedTrack.displayTitle

            onProgress(
                ImportProgress(
                    currentIndex: trackNumber,
                    totalCount: tracks.count,
                    trackTitle: title,
                    phase: .downloading,
                    trackFraction: 0
                )
            )

            do {
                let downloadedURL = try await driveService.downloadPublicDriveFile(
                    fileId: sharedTrack.id,
                    expectedSize: sharedTrack.size
                ) { fraction in
                    Task { @MainActor in
                        onProgress(
                            ImportProgress(
                                currentIndex: trackNumber,
                                totalCount: tracks.count,
                                trackTitle: title,
                                phase: .downloading,
                                trackFraction: fraction
                            )
                        )
                    }
                }

                defer {
                    try? fileManager.removeItem(at: downloadedURL)
                }

                onProgress(
                    ImportProgress(
                        currentIndex: trackNumber,
                        totalCount: tracks.count,
                        trackTitle: title,
                        phase: .uploading,
                        trackFraction: 0.25
                    )
                )

                let uploadFileName = Self.resolvedUploadFilename(for: sharedTrack)
                let uploadedItem = try await driveService.uploadAudioFile(
                    localFileURL: downloadedURL,
                    fileName: uploadFileName,
                    mimeType: sharedTrack.mimeType,
                    folderId: targetFolderID
                )

                onProgress(
                    ImportProgress(
                        currentIndex: trackNumber,
                        totalCount: tracks.count,
                        trackTitle: title,
                        phase: .uploading,
                        trackFraction: 0.9
                    )
                )

                let registeredTrack = try await driveService.registerImportedSharedTrack(
                    localTempURL: downloadedURL,
                    uploadedItem: uploadedItem,
                    albumName: resolvedAlbumName
                )

                uploadedItems.append(uploadedItem)
                importedTracks.append(registeredTrack)

                onProgress(
                    ImportProgress(
                        currentIndex: trackNumber,
                        totalCount: tracks.count,
                        trackTitle: title,
                        phase: .uploading,
                        trackFraction: 1.0
                    )
                )
            } catch {
                failedTracks.append(FailedTrack(track: sharedTrack, reason: error.localizedDescription))
            }
        }

        guard !uploadedItems.isEmpty else {
            let reason = failedTracks.first?.reason ?? "Could not import any tracks from this share link."
            throw ShareError.serverError(reason)
        }

        let album = await driveService.addPickedFiles(uploadedItems, albumName: resolvedAlbumName)
        return ImportResult(album: album, importedTracks: importedTracks, failedTracks: failedTracks)
    }

    // MARK: - Static Helpers (Testable)

    static func encodeManifest(_ manifest: SharedMusicManifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(manifest)
    }

    static func decodeManifest(from data: Data) -> SharedMusicManifest? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SharedMusicManifest.self, from: data)
    }

    static func deduplicatedAudioItems(_ items: [DriveItem]) -> [DriveItem] {
        var seen = Set<String>()
        var result: [DriveItem] = []
        for item in items where item.isAudio {
            if seen.insert(item.id).inserted {
                result.append(item)
            }
        }
        return result
    }

    static func resolvedUploadFilename(for track: SharedTrackItem) -> String {
        let cleaned = CJKTextDecoder.repairMojibakeIfNeeded(track.name)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        if !cleaned.isEmpty {
            let ext = (cleaned as NSString).pathExtension
            if !ext.isEmpty {
                return cleaned
            }
            return "\(cleaned).\(track.inferredExtension)"
        }
        return "\(track.displayTitle).\(track.inferredExtension)"
    }

    // MARK: - Private Networking & Persistence

    private func validIDToken() async throws -> String {
        if let idTokenProvider {
            return try await idTokenProvider()
        }
        return try await authService.validIDToken()
    }

    private func fetchManifestDataForOwner(fileId: String) async -> Data? {
        if let authorized = try? await driveService.downloadAuthorizedFileData(fileId: fileId) {
            return authorized
        }
        return try? await driveService.downloadPublicDriveData(fileId: fileId)
    }

    private func performBackendRequest(
        url: URL,
        method: String,
        bearerToken: String?,
        body: Data? = nil
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearerToken, !bearerToken.isEmpty {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ShareError.invalidServerResponse
        }

        if http.statusCode == 404 {
            throw ShareError.shareNotFound
        }

        guard (200...299).contains(http.statusCode) else {
            if let envelope = try? JSONDecoder().decode(APIErrorEnvelope.self, from: data),
               let message = envelope.error,
               !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ShareError.serverError(message)
            }
            throw ShareError.serverError("Server returned HTTP \(http.statusCode).")
        }

        return data
    }

    private func readPersistedState() -> PersistedShareState? {
        guard fileManager.fileExists(atPath: stateFileURL.path),
              let data = try? Data(contentsOf: stateFileURL) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PersistedShareState.self, from: data)
    }

    private func loadPersistedState() {
        guard let persisted = readPersistedState() else { return }
        currentShare = persisted.share
        currentManifest = persisted.manifest
    }

    private func persistState() {
        let state = PersistedShareState(
            userEmail: authService.userEmail,
            share: currentShare,
            manifest: currentManifest
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(state) {
            try? data.write(to: stateFileURL, options: .atomic)
        }
    }

    private func clearLocalState() {
        currentShare = nil
        currentManifest = nil
        try? fileManager.removeItem(at: stateFileURL)
    }

    enum ShareError: LocalizedError {
        case noTracksSelected
        case invalidName
        case shareNotFound
        case invalidManifest
        case invalidServerResponse
        case serverError(String)

        var errorDescription: String? {
            switch self {
            case .noTracksSelected:
                return "Please select at least one Google Drive track."
            case .invalidName:
                return "Please enter a name for your shared music."
            case .shareNotFound:
                return "This share link is no longer available."
            case .invalidManifest:
                return "Could not read the shared track list."
            case .invalidServerResponse:
                return "Received an unexpected response from the sharing service."
            case .serverError(let message):
                return message
            }
        }
    }
}
