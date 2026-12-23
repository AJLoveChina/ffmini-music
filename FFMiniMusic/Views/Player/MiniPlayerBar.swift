import SwiftUI

struct MiniPlayerBar: View {
    @Environment(AudioPlayerService.self) private var player

    private let controlSize: CGFloat = 40

    var body: some View {
        if let track = player.currentTrack {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    ArtworkThumbnailView(
                        artworkURL: track.resolvedArtworkURL,
                        source: track.source,
                        size: 44,
                        cornerRadius: 10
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

                    HStack(spacing: 4) {
                        if player.isLoading {
                            ProgressView()
                                .frame(width: controlSize, height: controlSize)
                        } else {
                            Button {
                                player.togglePlayPause()
                            } label: {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 18, weight: .semibold))
                                    .frame(width: controlSize, height: controlSize)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                        }

                        Button {
                            player.nextTrack()
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .frame(width: controlSize, height: controlSize)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Next Track")
                    }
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
        if let loadingProgress = player.loadingProgress, loadingProgress.isFinite {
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
            if let pct = player.loadingProgress, pct.isFinite {
                return "Caching from Drive… \(Int((pct * 100).rounded()))%"
            }
            return "Loading audio…"
        }
        return track.displayArtist
    }
}
