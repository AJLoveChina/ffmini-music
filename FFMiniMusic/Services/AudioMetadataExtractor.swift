import AVFoundation
import Foundation

struct ExtractedAudioMetadata: Sendable {
    let title: String?
    let artist: String?
    let album: String?
    let duration: TimeInterval
    let artworkData: Data?
}

enum AudioMetadataExtractor {
    static func extract(from url: URL) async -> ExtractedAudioMetadata {
        let asset = AVURLAsset(url: url)

        var duration: TimeInterval = 0
        if let loadedDuration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(loadedDuration)
            if seconds.isFinite && seconds > 0 {
                duration = seconds
            }
        }

        var title: String?
        var artist: String?
        var album: String?
        var artworkData: Data?

        if let commonMetadata = try? await asset.load(.commonMetadata) {
            for item in commonMetadata {
                guard let key = item.commonKey else { continue }
                switch key {
                case .commonKeyTitle:
                    if title == nil {
                        title = try? await item.load(.stringValue)
                    }
                case .commonKeyArtist:
                    if artist == nil {
                        artist = try? await item.load(.stringValue)
                    }
                case .commonKeyAlbumName:
                    if album == nil {
                        album = try? await item.load(.stringValue)
                    }
                case .commonKeyArtwork:
                    if artworkData == nil {
                        artworkData = try? await item.load(.dataValue)
                    }
                default:
                    break
                }
            }
        }

        return ExtractedAudioMetadata(
            title: title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            artist: artist?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            album: album?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            duration: duration,
            artworkData: artworkData
        )
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
