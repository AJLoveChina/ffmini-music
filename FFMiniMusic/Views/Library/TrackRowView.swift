import SwiftUI
import UIKit

struct ArtworkThumbnailView: View {
    let artworkURL: URL?
    let source: TrackSource
    var size: CGFloat = 48
    var cornerRadius: CGFloat = 8

    var body: some View {
        Group {
            if let artworkURL,
               let data = try? Data(contentsOf: artworkURL),
               let image = UIImage(data: data) {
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
                        .font(.system(size: size * 0.4, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var gradientColors: [Color] {
        switch source {
        case .localFile:
            return [.pink, .orange]
        case .appleMusic:
            return [.red, .purple]
        case .googleDrive:
            return [.blue, .teal]
        }
    }
}

struct TrackRowView: View {
    let track: Track
    let isCurrentTrack: Bool
    let isPlaying: Bool
    let isLoading: Bool

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                ArtworkThumbnailView(
                    artworkURL: track.resolvedArtworkURL,
                    source: track.source,
                    size: 48,
                    cornerRadius: 8
                )

                if isCurrentTrack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.black.opacity(0.45))
                        .frame(width: 48, height: 48)

                    if isLoading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: isPlaying ? "waveform" : "pause.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.body.weight(isCurrentTrack ? .semibold : .regular))
                    .foregroundStyle(isCurrentTrack ? Color.accentColor : .primary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Image(systemName: track.source.systemImage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 3) {
                if track.duration > 0 {
                    Text(track.formattedDuration)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if track.source == .googleDrive && track.hasLocalFileOnDisk {
                    Label("Offline", systemImage: "arrow.down.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                        .labelStyle(.iconOnly)
                }
            }
        }
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        if !track.album.isEmpty && !track.artist.isEmpty {
            return "\(track.artist) — \(track.album)"
        }
        if !track.artist.isEmpty {
            return track.artist
        }
        return track.source.displayName
    }
}
