import Foundation

struct SharedTrackItem: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let title: String
    let mimeType: String
    let size: Int64?
    let fileExtension: String?
    /// Tracks whether FFmini Music added the public `anyoneWithLink` permission so
    /// stopping or editing a share does not revoke files the user already shared manually.
    var madePublicByApp: Bool?

    init(
        id: String,
        name: String,
        title: String,
        mimeType: String,
        size: Int64?,
        fileExtension: String?,
        madePublicByApp: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.title = title
        self.mimeType = mimeType
        self.size = size
        self.fileExtension = fileExtension
        self.madePublicByApp = madePublicByApp
    }

    init(from item: DriveItem, madePublicByApp: Bool? = nil) {
        self.id = item.id
        self.name = item.name
        self.title = item.displayTitle
        self.mimeType = item.mimeType
        self.size = item.size
        self.fileExtension = item.inferredExtension
        self.madePublicByApp = madePublicByApp
    }

    var displayTitle: String {
        let trimmed = CJKTextDecoder.repairMojibakeIfNeeded(title).trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        let repairedName = CJKTextDecoder.repairMojibakeIfNeeded(name)
        let stripped = (repairedName as NSString).deletingPathExtension
        return stripped.isEmpty ? repairedName : stripped
    }

    var inferredExtension: String {
        if let ext = fileExtension?.trimmingCharacters(in: .whitespacesAndNewlines), !ext.isEmpty {
            return ext.lowercased()
        }
        let pathExt = (name as NSString).pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        return pathExt.isEmpty ? "mp3" : pathExt.lowercased()
    }

    var formattedSize: String? {
        guard let size, size > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var formatBadge: String {
        inferredExtension.uppercased()
    }
}

struct SharedMusicManifest: Codable, Equatable, Sendable {
    static let currentVersion = 1

    let version: Int
    var name: String
    let createdAt: Date
    var updatedAt: Date
    var tracks: [SharedTrackItem]

    init(
        version: Int = Self.currentVersion,
        name: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        tracks: [SharedTrackItem]
    ) {
        self.version = version
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.tracks = tracks
    }

    var totalSizeBytes: Int64 {
        tracks.reduce(0) { sum, track in
            sum + max(0, track.size ?? 0)
        }
    }
}

struct RemoteShareRecord: Codable, Equatable, Sendable {
    let hashId: String
    let shareUrl: String
    let name: String
    let manifestFileId: String
    let trackCount: Int
    let createdAt: String?
    let updatedAt: String?

    var url: URL? {
        URL(string: shareUrl)
    }
}

struct IncomingShareRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    let hashId: String
}

enum ShareLinkParser {
    static let shareHost = "music.ffmini.com"
    static let customScheme = "ffminimusic"
    static let appStoreURL = URL(string: "https://apps.apple.com/us/app/ffmini-music/id6850870336")!

    /// Extracts a share `<hashId>` from Universal Links (`https://music.ffmini.com/s/<hashId>`)
    /// or custom URL scheme deep links (`ffminimusic://share/<hashId>` or `ffminimusic://s/<hashId>`).
    static func extractHashID(from url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased() else { return nil }

        if scheme == "https" || scheme == "http" {
            guard let host = url.host?.lowercased(), host == shareHost else {
                return nil
            }
            let components = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            guard components.count == 2, components[0].lowercased() == "s" else {
                return nil
            }
            return validatedHashID(components[1])
        }

        if scheme == customScheme {
            let host = url.host?.lowercased() ?? ""
            let components = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            if (host == "share" || host == "s"), components.count == 1 {
                return validatedHashID(components[0])
            }
            if host.isEmpty, components.count == 2, (components[0].lowercased() == "share" || components[0].lowercased() == "s") {
                return validatedHashID(components[1])
            }
        }

        return nil
    }

    static func isValidHashID(_ raw: String) -> Bool {
        validatedHashID(raw) != nil
    }

    private static func validatedHashID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 && trimmed.count <= 128 else { return nil }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return nil
        }
        return trimmed
    }
}

enum PublicDriveDownloadHelper {
    /// Builds the direct unauthenticated download URL for a publicly shared Google Drive file.
    static func directDownloadURL(fileId: String) -> URL? {
        let trimmed = fileId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var components = URLComponents(string: "https://drive.usercontent.google.com/download")
        components?.queryItems = [
            URLQueryItem(name: "id", value: trimmed),
            URLQueryItem(name: "export", value: "download"),
            URLQueryItem(name: "confirm", value: "t")
        ]
        return components?.url
    }

    static func isLikelyHTMLResponse(contentType: String?, prefixBytes: Data) -> Bool {
        if let contentType, contentType.lowercased().contains("text/html") {
            return true
        }
        guard let prefix = String(data: prefixBytes.prefix(256), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() else {
            return false
        }
        return prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html")
    }

    /// Parses Google Drive's large-file (>100 MB) virus-scan HTML confirmation form when present.
    static func extractVirusScanConfirmationURL(from html: String) -> URL? {
        let formPattern = #"<form[^>]*action="([^"]+)"[^>]*>(.*?)</form>"#
        guard let formRegex = try? NSRegularExpression(pattern: formPattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return nil
        }
        let fullRange = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = formRegex.firstMatch(in: html, options: [], range: fullRange),
              let actionRange = Range(match.range(at: 1), in: html),
              let bodyRange = Range(match.range(at: 2), in: html) else {
            return nil
        }

        let rawAction = String(html[actionRange]).replacingOccurrences(of: "&amp;", with: "&")
        guard var components = URLComponents(string: rawAction) else {
            return nil
        }

        let formBody = String(html[bodyRange])
        let inputPattern = #"<input[^>]*type="hidden"[^>]*name="([^"]+)"[^>]*value="([^"]*)"[^>]*/?>"#
        let inputRegex = try? NSRegularExpression(pattern: inputPattern, options: [.caseInsensitive])
        var queryItems = components.queryItems ?? []

        if let inputRegex {
            let bodyNSRange = NSRange(formBody.startIndex..<formBody.endIndex, in: formBody)
            for inputMatch in inputRegex.matches(in: formBody, options: [], range: bodyNSRange) {
                guard let nameRange = Range(inputMatch.range(at: 1), in: formBody),
                      let valueRange = Range(inputMatch.range(at: 2), in: formBody) else {
                    continue
                }
                let name = String(formBody[nameRange])
                let value = String(formBody[valueRange])
                if !queryItems.contains(where: { $0.name == name }) {
                    queryItems.append(URLQueryItem(name: name, value: value))
                }
            }
        }

        guard !queryItems.isEmpty else { return nil }
        components.queryItems = queryItems
        return components.url
    }
}
