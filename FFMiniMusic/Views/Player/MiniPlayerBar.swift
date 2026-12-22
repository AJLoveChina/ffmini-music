import SwiftUI

struct MiniPlayerBar: View {
    @Environment(AudioPlayerService.self) private var player

    var body: some View {
        if let track = player.currentTrack {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    ArtworkThumbnailView(
                        artworkURL: track.resolvedArtworkURL,
                        source: track.source,
                        size: 42,
                        cornerRadius: 8
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)

                        Text(statusSubtitle(for: track))
                            .font(.caption)
                            .foregroundStyle(player.errorMessage != nil ? .red : .secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if player.isLoading {
                        ProgressView()
                            .frame(width: 32, height: 32)
                    } else {
                        Button {
                            player.togglePlayPause()
                        } label: {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.title3)
                                .frame(width: 34, height: 34)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                    }

                    Button {
                        player.nextTrack()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.body)
                            .frame(width: 30, height: 34)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Next Track")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
                .onTapGesture {
                    player.isPresentingNowPlaying = true
                }

                GeometryReader { proxy in
                    let fraction = progressFraction
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                        Rectangle()
                            .fill(Color.accentColor)
                            .frame(width: proxy.size.width * fraction)
                    }
                }
                .frame(height: 2.5)
            }
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        }
    }

    private var progressFraction: CGFloat {
        if let loadingProgress = player.loadingProgress {
            return CGFloat(min(1, max(0, loadingProgress)))
        }
        guard player.duration > 0 else { return 0 }
        return CGFloat(min(1, max(0, player.currentTime / player.duration)))
    }

    private func statusSubtitle(for track: Track) -> String {
        if let error = player.errorMessage {
            return error
        }
        if player.isLoading {
            if let pct = player.loadingProgress {
                return "Caching from Drive… \(Int((pct * 100).rounded()))%"
            }
            return "Loading audio…"
        }
        return track.displayArtist
    }
}
