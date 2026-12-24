import SwiftUI
import UIKit

@MainActor
private final class ArtworkImageCache {
    static let shared = ArtworkImageCache()
    private let cache = NSCache<NSURL, UIImage>()

    private init() {
        cache.countLimit = 200
    }

    func image(for url: URL) -> UIImage? {
        let key = url as NSURL
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let data = try? Data(contentsOf: url),
              let decoded = UIImage(data: data) else {
            return nil
        }
        cache.setObject(decoded, forKey: key)
        return decoded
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
               let image = ArtworkImageCache.shared.image(for: artworkURL) {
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
                .shadow(color: .black.opacity(0.08), radius: 4, y: 2)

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
                            .symbolEffect(.variableColor.iterative, isActive: isPlaying)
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
                    }

                    HStack(spacing: 4) {
                        if track.source == .googleDrive && track.hasLocalFileOnDisk {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.green)
                        } else {
                            Image(systemName: track.source.systemImage)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                if let onDelete {
                    Menu {
                        Button(role: .destructive) {
                            onDelete()
                        } label: {
                            Label("Remove from Library", systemImage: "trash")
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
