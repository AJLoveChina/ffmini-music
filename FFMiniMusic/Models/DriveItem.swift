import Foundation

struct DriveFolderCrumb: Identifiable, Hashable, Sendable {
    let id: String
    let name: String

    static let root = DriveFolderCrumb(id: "root", name: "My Drive")
}

struct DriveItem: Identifiable, Codable, Hashable, Sendable {
    static let folderMimeType = "application/vnd.google-apps.folder"
    static let supportedAudioExtensions: Set<String> = [
        "mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "alac", "caf", "mp4", "ogg"
    ]

    let id: String
    let name: String
    let mimeType: String
    let size: Int64?
    let modifiedTime: Date?
    let fileExtension: String?
    var dateAdded: Date?

    init(
        id: String,
        name: String,
        mimeType: String,
        size: Int64?,
        modifiedTime: Date?,
        fileExtension: String?,
        dateAdded: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.size = size
        self.modifiedTime = modifiedTime
        self.fileExtension = fileExtension
        self.dateAdded = dateAdded
    }

    var isFolder: Bool {
        mimeType == Self.folderMimeType
    }

    var isAudio: Bool {
        if mimeType.lowercased().hasPrefix("audio/") {
            return true
        }
        if let ext = inferredExtension?.lowercased(), Self.supportedAudioExtensions.contains(ext) {
            return true
        }
        return false
    }

    var inferredExtension: String? {
        if let ext = fileExtension, !ext.isEmpty {
            return ext.lowercased()
        }
        let pathExt = (name as NSString).pathExtension
        return pathExt.isEmpty ? nil : pathExt.lowercased()
    }

    var displayTitle: String {
        let normalizedName = CJKTextDecoder.repairMojibakeIfNeeded(name)
        guard !isFolder else { return normalizedName }
        let stripped = (normalizedName as NSString).deletingPathExtension
        return stripped.isEmpty ? normalizedName : stripped
    }

    var formattedSize: String? {
        guard let size, size > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    func toTrack(
        albumName: String = "",
        offlineRelativePath: String? = nil,
        dateAdded: Date = Date()
    ) -> Track {
        Track(
            id: "gdrive-\(id)",
            title: displayTitle,
            artist: "",
            album: albumName,
            duration: 0,
            source: .googleDrive,
            localRelativePath: offlineRelativePath,
            driveFileId: id,
            mimeType: mimeType,
            fileExtension: inferredExtension,
            fileSize: size,
            dateAdded: dateAdded
        )
    }
}
