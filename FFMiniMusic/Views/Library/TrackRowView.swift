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

/// Compact icon indicating whether a track comes from Google Drive (cloud/cached/offline) or local storage.
struct TrackSourceIndicatorView: View {
    let source: TrackSource
    var isOfflineDownloaded: Bool = false
    var isCached: Bool = false

    var body: some View {
        Image(systemName: symbolName)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(symbolColor)
            .accessibilityLabel(accessibilityText)
    }

    private var symbolName: String {
        switch source {
        case .googleDrive:
            if isOfflineDownloaded {
                return "icloud.and.arrow.down.fill"
            } else if isCached {
                return "icloud.fill"
            } else {
                return "icloud"
            }
        case .localFile:
            return "iphone"
        case .appleMusic:
            return "music.note"
        }
    }

    private var symbolColor: Color {
        switch source {
        case .googleDrive:
            return isOfflineDownloaded ? .green : .blue
        case .localFile:
            return .secondary
        case .appleMusic:
            return .pink
        }
    }

    private var accessibilityText: String {
        switch source {
        case .googleDrive:
            if isOfflineDownloaded { return "Google Drive Offline" }
            if isCached { return "Google Drive Cached" }
            return "Google Drive"
        case .localFile:
            return "Local"
        case .appleMusic:
            return "Apple Music"
        }
    }
}

struct TrackRowView: View {
    let track: Track
    let isCurrentTrack: Bool
    let isPlaying: Bool
    let isLoading: Bool
    var showAlbumInSubtitle: Bool = true
    var isCached: Bool = false
    var downloadProgress: Double? = nil
    var onGoToAlbum: (() -> Void)? = nil
    var onDownloadOffline: (() -> Void)? = nil
    var onRemoveOffline: (() -> Void)? = nil
    var deleteLabel: String = "Delete"
    var onDelete: (() -> Void)? = nil

    private var hasMoreMenu: Bool {
        onGoToAlbum != nil || onDownloadOffline != nil || onRemoveOffline != nil || onDelete != nil
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                if isCurrentTrack {
                    if isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Color.accentColor)
                    } else {
                        Image(systemName: isPlaying ? "waveform" : "pause.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                            .contentTransition(.symbolEffect(.replace))
                    }
                } else {
                    TrackSourceIndicatorView(
                        source: track.source,
                        isOfflineDownloaded: track.localRelativePath != nil,
                        isCached: isCached
                    )
                }
            }
            .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.body.weight(isCurrentTrack ? .semibold : .regular))
                    .foregroundStyle(isCurrentTrack ? Color.accentColor : .primary)
                    .lineLimit(1)

                if let subtitle = track.listSubtitle(includeAlbum: showAlbumInSubtitle) {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                if track.duration > 0 {
                    Text(track.formattedDuration)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(isCurrentTrack ? Color.accentColor : .secondary)
                } else if track.source == .googleDrive, let sizeText = track.formattedFileSize {
                    Text(sizeText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let progress = downloadProgress, progress.isFinite {
                    ProgressView(value: min(1.0, max(0.0, progress)))
                        .progressViewStyle(.circular)
                        .frame(width: 24, height: 24)
                } else if hasMoreMenu {
                    Menu {
                        if let onGoToAlbum {
                            Button {
                                onGoToAlbum()
                            } label: {
                                Label("Go to Album", systemImage: "square.stack")
                            }
                        }
                        if let onDownloadOffline {
                            Button {
                                onDownloadOffline()
                            } label: {
                                Label("Download for Offline", systemImage: "arrow.down.circle")
                            }
                        }
                        if let onRemoveOffline {
                            Button {
                                onRemoveOffline()
                            } label: {
                                Label("Remove Offline Copy", systemImage: "icloud.and.arrow.down")
                            }
                        }
                        if let onDelete {
                            if onGoToAlbum != nil || onDownloadOffline != nil || onRemoveOffline != nil {
                                Divider()
                            }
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
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isCurrentTrack ? Color.accentColor.opacity(0.09) : Color.clear)
        )
        .contentShape(Rectangle())
    }
}
