import ImageIO
import SwiftUI
import UIKit

@MainActor
private final class ArtworkImageCache {
    static let shared = ArtworkImageCache()
    private let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 120
        cache.totalCostLimit = 24 * 1024 * 1024 // 24 MB cap
        return cache
    }()

    private init() {}

    func image(for url: URL, pointSize: CGFloat) -> UIImage? {
        // Quantize pixel size into two buckets (thumbnail vs large cover) to avoid duplicate decodes
        // while never loading full 3000x3000 embedded artwork for 52pt rows.
        let maxPixelSize = pointSize <= 80 ? 160 : 600
        let key = "\(url.path)#\(maxPixelSize)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let decoded = Self.downsampledImage(at: url, maxPixelSize: maxPixelSize) else {
            return nil
        }
        let cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
        cache.setObject(decoded, forKey: key, cost: cost)
        return decoded
    }

    private static func downsampledImage(at url: URL, maxPixelSize: Int) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

struct ArtworkThumbnailView: View {
    let artworkURL: URL?
    let source: TrackSource
    var size: CGFloat = 52
    var cornerRadius: CGFloat = 10

    var body: some View {
        Group {
            if let artworkURL,
               let image = ArtworkImageCache.shared.image(for: artworkURL, pointSize: size) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: gradientColors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: source.systemImage)
                        .font(.system(size: size * 0.38, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    private var gradientColors: [Color] {
        switch source {
        case .localFile:
            return [Color(red: 0.96, green: 0.34, blue: 0.45), Color(red: 0.98, green: 0.58, blue: 0.25)]
        case .appleMusic:
            return [Color(red: 0.94, green: 0.22, blue: 0.38), Color(red: 0.60, green: 0.24, blue: 0.88)]
        case .googleDrive:
            return [Color(red: 0.16, green: 0.52, blue: 0.96), Color(red: 0.12, green: 0.74, blue: 0.70)]
        }
    }
}

struct TrackRowView: View {
    let track: Track
    let isCurrentTrack: Bool
    let isPlaying: Bool
    let isLoading: Bool
    var isCached: Bool = false
    var downloadProgress: Double? = nil
    var onDownloadOffline: (() -> Void)? = nil
    var deleteLabel: String = "Remove from Library"
    var onDelete: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                ArtworkThumbnailView(
                    artworkURL: track.resolvedArtworkURL,
                    source: track.source,
                    size: 52,
                    cornerRadius: 10
                )

                if isCurrentTrack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.black.opacity(0.45))
                        .frame(width: 52, height: 52)

                    if isLoading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: isPlaying ? "waveform" : "pause.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(track.title)
                    .font(.body.weight(isCurrentTrack ? .semibold : .medium))
                    .foregroundStyle(isCurrentTrack ? Color.accentColor : .primary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if let ext = track.fileExtension?.uppercased(), !ext.isEmpty {
                        Text(ext)
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                    }
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                VStack(alignment: .trailing, spacing: 4) {
                    if track.duration > 0 {
                        Text(track.formattedDuration)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(isCurrentTrack ? Color.accentColor : .secondary)
                    } else if track.source == .googleDrive, let sizeText = track.formattedFileSize {
                        Text(sizeText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 4) {
                        if track.source == .googleDrive {
                            if track.localRelativePath != nil {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.green)
                            } else if isCached {
                                Image(systemName: "bolt.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.blue)
                            } else {
                                Image(systemName: "icloud")
                                    .font(.caption2)
                                    .foregroundStyle(.blue.opacity(0.85))
                            }
                        } else {
                            Image(systemName: track.source.systemImage)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                if let progress = downloadProgress, progress.isFinite {
                    ProgressView(value: min(1.0, max(0.0, progress)))
                        .progressViewStyle(.circular)
                        .frame(width: 24, height: 24)
                } else if onDownloadOffline != nil || onDelete != nil {
                    Menu {
                        if let onDownloadOffline {
                            Button {
                                onDownloadOffline()
                            } label: {
                                Label("Download for Offline", systemImage: "arrow.down.circle")
                            }
                        }
                        if let onDelete {
                            Button(role: .destructive) {
                                onDelete()
                            } label: {
                                Label(deleteLabel, systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isCurrentTrack ? Color.accentColor.opacity(0.09) : Color.clear)
        )
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        if !artist.isEmpty && !album.isEmpty {
            return "\(artist) · \(album)"
        }
        if !artist.isEmpty {
            return artist
        }
        if !album.isEmpty {
            return album
        }
        return track.source.displayName
    }
}
