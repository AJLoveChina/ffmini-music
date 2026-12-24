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

    func toTracks(offlinePathProvider: (String) -> String?) -> [Track] {
        items.map { item in
            item.toTrack(
                albumName: name,
                offlineRelativePath: offlinePathProvider(item.id),
                dateAdded: item.modifiedTime ?? dateAdded
            )
        }
    }
}

enum LibraryTrackCatalog {
    /// Combines persisted local/offline library tracks with all tracks from added Google Drive albums,
    /// including cloud-only tracks that have not been downloaded yet.
    /// When a Google Drive track has already been downloaded offline into `localTracks`, the richer
    /// offline entry (with extracted metadata, duration, and artwork) is kept and deduplicated by ID.
    static func combinedTracks(
        localTracks: [Track],
        driveAlbums: [DriveAlbum],
        offlinePathProvider: (String) -> String?
    ) -> [Track] {
        var albumNameByTrackID: [String: String] = [:]
        for album in driveAlbums {
            for item in album.items {
                let trackID = "gdrive-\(item.id)"
                if albumNameByTrackID[trackID] == nil {
                    albumNameByTrackID[trackID] = album.name
                }
            }
        }

        var result: [Track] = []
        result.reserveCapacity(localTracks.count + driveAlbums.reduce(0) { $0 + $1.items.count })
        var seenIDs = Set<String>()

        for var track in localTracks {
            if track.source == .googleDrive,
               track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let fallbackAlbum = albumNameByTrackID[track.id] {
                track.album = fallbackAlbum
            }
            if seenIDs.insert(track.id).inserted {
                result.append(track)
            }
        }

        for album in driveAlbums {
            for track in album.toTracks(offlinePathProvider: offlinePathProvider) {
                if seenIDs.insert(track.id).inserted {
                    result.append(track)
                }
            }
        }

        return result
    }
}
