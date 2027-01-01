import Foundation

struct LocalAlbum: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let artist: String
    let tracks: [Track]

    var artworkURL: URL? {
        tracks.compactMap(\.resolvedArtworkURL).first
    }

    var primarySource: TrackSource {
        tracks.first?.source ?? .localFile
    }

    var totalDuration: TimeInterval {
        tracks.reduce(0) { $0 + max(0, $1.duration) }
    }

    var formattedDuration: String {
        Track.formatTime(totalDuration)
    }

    static func albumID(for track: Track) -> String? {
        guard track.source == .localFile || track.source == .appleMusic else { return nil }
        let trimmed = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let albumName = trimmed.isEmpty ? "Local Phone Music" : trimmed
        return "local-album-\(albumName.lowercased())"
    }

    static func grouped(from tracks: [Track]) -> [LocalAlbum] {
        let localTracks = tracks.filter { $0.source == .localFile || $0.source == .appleMusic }
        guard !localTracks.isEmpty else { return [] }

        var buckets: [String: [Track]] = [:]
        var displayNames: [String: String] = [:]

        for track in localTracks {
            let trimmed = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
            let albumName = trimmed.isEmpty ? "Local Phone Music" : trimmed
            let key = albumName.lowercased()
            buckets[key, default: []].append(track)
            if displayNames[key] == nil {
                displayNames[key] = albumName
            }
        }

        return buckets.compactMap { key, albumTracks in
            guard let name = displayNames[key] else { return nil }
            let uniqueArtists = Set(
                albumTracks
                    .map { $0.artist.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            )
            let artistLabel: String
            if uniqueArtists.isEmpty {
                artistLabel = "On This Phone"
            } else if uniqueArtists.count == 1, let single = uniqueArtists.first {
                artistLabel = single
            } else {
                artistLabel = "Various Artists"
            }

            let sortedTracks = albumTracks.sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }

            return LocalAlbum(
                id: "local-album-\(key)",
                name: name,
                artist: artistLabel,
                tracks: sortedTracks
            )
        }
        .sorted { lhs, rhs in
            if lhs.name == "Local Phone Music" && rhs.name != "Local Phone Music" {
                return false
            }
            if rhs.name == "Local Phone Music" && lhs.name != "Local Phone Music" {
                return true
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}

struct DriveAlbum: Identifiable, Codable, Hashable, Sendable {
    /// The Google Drive folder ID.
    let id: String
    /// The Google Drive folder name, used as the album name.
    var name: String
    /// All audio items discovered inside this folder.
    var items: [DriveItem]
    var dateAdded: Date
    var lastRefreshed: Date

    var trackCount: Int {
        items.count
    }

    var totalSizeBytes: Int64 {
        items.reduce(0) { $0 + ($1.size ?? 0) }
    }

    var formattedTotalSize: String? {
        guard totalSizeBytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: totalSizeBytes, countStyle: .file)
    }

    func activeItems(excludingDriveFileIDs deletedFileIDs: Set<String>) -> [DriveItem] {
        guard !deletedFileIDs.isEmpty else { return items }
        return items.filter { !deletedFileIDs.contains($0.id) }
    }

    func activeTrackCount(excludingDriveFileIDs deletedFileIDs: Set<String>) -> Int {
        activeItems(excludingDriveFileIDs: deletedFileIDs).count
    }

    func activeTotalSizeBytes(excludingDriveFileIDs deletedFileIDs: Set<String>) -> Int64 {
        activeItems(excludingDriveFileIDs: deletedFileIDs).reduce(0) { $0 + ($1.size ?? 0) }
    }

    func formattedActiveTotalSize(excludingDriveFileIDs deletedFileIDs: Set<String>) -> String? {
        let total = activeTotalSizeBytes(excludingDriveFileIDs: deletedFileIDs)
        guard total > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    func toTracks(
        excludingDriveFileIDs deletedFileIDs: Set<String> = [],
        offlinePathProvider: (String) -> String?
    ) -> [Track] {
        activeItems(excludingDriveFileIDs: deletedFileIDs).map { item in
            item.toTrack(
                albumName: name,
                offlineRelativePath: offlinePathProvider(item.id),
                dateAdded: item.dateAdded ?? item.modifiedTime ?? dateAdded
            )
        }
    }
}

struct DeletedTrack: Identifiable, Codable, Hashable, Sendable {
    var id: String { track.id }
    var track: Track
    let deletedAt: Date
    /// Preserved Google Drive item metadata when the track originated from Google Drive.
    let driveItem: DriveItem?
    /// Original Google Drive album folder ID if known.
    let sourceDriveAlbumID: String?
    /// Whether this track lived in `LocalMusicLibraryService.tracks` (local import, Apple Music, or offline Drive).
    let wasInLocalLibrary: Bool

    var isGoogleDrive: Bool {
        track.source == .googleDrive && !(track.driveFileId ?? "").isEmpty
    }

    var driveFileId: String? {
        guard let id = track.driveFileId, !id.isEmpty else { return nil }
        return id
    }
}

enum LibraryAlbumDestination: Hashable, Sendable {
    case localAlbum(id: String)
    case driveAlbum(id: String)

    static func resolve(for track: Track, driveAlbums: [DriveAlbum]) -> LibraryAlbumDestination? {
        switch track.source {
        case .localFile, .appleMusic:
            guard let id = LocalAlbum.albumID(for: track) else { return nil }
            return .localAlbum(id: id)

        case .googleDrive:
            if let fileId = track.driveFileId, !fileId.isEmpty,
               let album = driveAlbums.first(where: { album in album.items.contains(where: { $0.id == fileId }) }) {
                return .driveAlbum(id: album.id)
            }
            let albumName = track.cleanedAlbum
            if !albumName.isEmpty,
               let album = driveAlbums.first(where: { $0.name.caseInsensitiveCompare(albumName) == .orderedSame }) {
                return .driveAlbum(id: album.id)
            }
            return nil
        }
    }
}

enum LibraryTrackCatalog {
    /// Combines persisted local/offline library tracks with all tracks from added Google Drive albums,
    /// including cloud-only tracks that have not been downloaded yet, sorted newest-added first.
    ///
    /// Order stability guarantee:
    /// A Google Drive track's `dateAdded` and relative tie-breaking position always come from its
    /// canonical `driveAlbums` entry (never from when or whether it was downloaded/cached into
    /// `localTracks`). When an offline/cached entry exists in `localTracks`, its richer metadata
    /// (extracted title, artist, duration, artwork, and `localRelativePath`) is merged in place
    /// without changing the track's list position.
    ///
    /// Tracks whose IDs appear in `deletedTrackIDs` are excluded (they live in the Deleted album).
    static func combinedTracks(
        localTracks: [Track],
        driveAlbums: [DriveAlbum],
        deletedTrackIDs: Set<String> = [],
        offlinePathProvider: (String) -> String?
    ) -> [Track] {
        var offlineDriveTracksByID: [String: Track] = [:]
        var nonDriveLocalTracks: [Track] = []
        nonDriveLocalTracks.reserveCapacity(localTracks.count)

        for track in localTracks {
            guard !deletedTrackIDs.contains(track.id) else { continue }
            if track.source == .googleDrive {
                if offlineDriveTracksByID[track.id] == nil {
                    offlineDriveTracksByID[track.id] = track
                }
            } else {
                nonDriveLocalTracks.append(track)
            }
        }

        var result: [Track] = []
        result.reserveCapacity(localTracks.count + driveAlbums.reduce(0) { $0 + $1.items.count })
        var seenIDs = Set<String>()

        // 1. Add non-Drive local tracks (in their persisted order).
        for track in nonDriveLocalTracks {
            if seenIDs.insert(track.id).inserted {
                result.append(track)
            }
        }

        // 2. Add Google Drive tracks in canonical `driveAlbums` order, merging richer offline
        //    metadata in place so downloading/caching/evicting never alters list position.
        for album in driveAlbums {
            for item in album.items {
                let trackID = "gdrive-\(item.id)"
                guard !deletedTrackIDs.contains(trackID),
                      seenIDs.insert(trackID).inserted else {
                    continue
                }

                let canonicalDateAdded = item.dateAdded ?? item.modifiedTime ?? album.dateAdded
                if var offlineTrack = offlineDriveTracksByID[trackID] {
                    if offlineTrack.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        offlineTrack.album = album.name
                    }
                    offlineTrack.dateAdded = canonicalDateAdded
                    result.append(offlineTrack)
                } else {
                    result.append(
                        item.toTrack(
                            albumName: album.name,
                            offlineRelativePath: offlinePathProvider(item.id),
                            dateAdded: canonicalDateAdded
                        )
                    )
                }
            }
        }

        // 3. Preserve any orphaned offline Google Drive tracks not currently referenced by an album.
        for track in localTracks where track.source == .googleDrive {
            guard !deletedTrackIDs.contains(track.id),
                  seenIDs.insert(track.id).inserted else {
                continue
            }
            result.append(track)
        }

        return result.sorted { $0.dateAdded > $1.dateAdded }
    }

    /// Returns true if a Google Drive track is available for offline playback —
    /// either manually downloaded offline or present in the temporary playback cache.
    /// Uses O(1) in-memory index lookups (no disk I/O) so filtering scales smoothly to very large lists.
    static func isDriveTrackOffline(
        _ track: Track,
        isCached: (String) -> Bool,
        isDownloadedOffline: (String) -> Bool = { _ in false }
    ) -> Bool {
        guard track.source == .googleDrive else { return false }
        if track.localRelativePath != nil {
            return true
        }
        guard let fileId = track.driveFileId else { return false }
        return isDownloadedOffline(fileId) || isCached(fileId)
    }

    /// Returns Google Drive tracks that are not yet cached or downloaded locally.
    /// Uses O(1) in-memory index checks (no disk I/O) for smooth large-list performance.
    static func downloadableDriveTracks(
        from tracks: [Track],
        isCached: (String) -> Bool = { _ in false },
        isDownloadedOffline: (String) -> Bool = { _ in false }
    ) -> [Track] {
        tracks.filter { track in
            guard track.source == .googleDrive else { return false }
            return !isDriveTrackOffline(
                track,
                isCached: isCached,
                isDownloadedOffline: isDownloadedOffline
            )
        }
    }
}
