import Foundation

enum TrackSource: String, Codable, CaseIterable, Hashable, Sendable {
    case localFile
    case appleMusic
    case googleDrive

    var displayName: String {
        switch self {
        case .localFile: return "Local"
        case .appleMusic: return "Apple Music"
        case .googleDrive: return "Google Drive"
        }
    }

    var systemImage: String {
        switch self {
        case .localFile: return "iphone"
        case .appleMusic: return "music.note"
        case .googleDrive: return "icloud"
        }
    }
}

struct Track: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval
    let source: TrackSource

    /// Path relative to the app's Documents directory (for local imports and offline Drive copies).
    var localRelativePath: String?

    /// Persistent `ipod-library://` URL string for non-DRM Apple Music library items.
    var assetURLString: String?

    /// Google Drive file identifier when `source == .googleDrive`.
    var driveFileId: String?

    var mimeType: String?
    var fileExtension: String?
    var fileSize: Int64?

    /// Artwork image path relative to the app's Documents directory.
    var artworkRelativePath: String?

    var dateAdded: Date

    init(
        id: String = UUID().uuidString,
        title: String,
        artist: String = "",
        album: String = "",
        duration: TimeInterval = 0,
        source: TrackSource,
        localRelativePath: String? = nil,
        assetURLString: String? = nil,
        driveFileId: String? = nil,
        mimeType: String? = nil,
        fileExtension: String? = nil,
        fileSize: Int64? = nil,
        artworkRelativePath: String? = nil,
        dateAdded: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.source = source
        self.localRelativePath = localRelativePath
        self.assetURLString = assetURLString
        self.driveFileId = driveFileId
        self.mimeType = mimeType
        self.fileExtension = fileExtension
        self.fileSize = fileSize
        self.artworkRelativePath = artworkRelativePath
        self.dateAdded = dateAdded
    }

    private static let cachedDocumentsDirectory: URL = {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }()

    static var documentsDirectory: URL {
        cachedDocumentsDirectory
    }

    var resolvedLocalURL: URL? {
        guard let localRelativePath else { return nil }
        return Self.documentsDirectory.appendingPathComponent(localRelativePath)
    }

    var resolvedArtworkURL: URL? {
        guard let artworkRelativePath else { return nil }
        return Self.documentsDirectory.appendingPathComponent(artworkRelativePath)
    }

    var resolvedAssetURL: URL? {
        guard let assetURLString else { return nil }
        return URL(string: assetURLString)
    }

    var hasLocalFileOnDisk: Bool {
        guard let url = resolvedLocalURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// Artist trimmed of whitespace and legacy placeholder source names (such as "Google Drive").
    var cleanedArtist: String {
        let trimmed = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if source == .googleDrive && trimmed.caseInsensitiveCompare("Google Drive") == .orderedSame {
            return ""
        }
        return trimmed
    }

    var cleanedAlbum: String {
        album.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Clean subtitle for music list rows. Returns `nil` instead of source labels like "Google Drive" or "Local".
    func listSubtitle(includeAlbum: Bool = true) -> String? {
        let artistText = cleanedArtist
        let albumText = includeAlbum ? cleanedAlbum : ""
        if !artistText.isEmpty && !albumText.isEmpty {
            return "\(artistText) · \(albumText)"
        }
        if !artistText.isEmpty {
            return artistText
        }
        if !albumText.isEmpty {
            return albumText
        }
        return nil
    }

    var displayArtist: String {
        cleanedArtist.isEmpty ? "Unknown Artist" : cleanedArtist
    }

    var displayAlbum: String {
        cleanedAlbum.isEmpty ? "Unknown Album" : cleanedAlbum
    }

    var formattedDuration: String {
        Self.formatTime(duration)
    }

    var formattedFileSize: String? {
        guard let fileSize, fileSize > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    static func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}
