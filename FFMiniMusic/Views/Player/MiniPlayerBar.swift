import SwiftUI
import UIKit

enum MiniPlayerScrubMath {
    static func directSeekTime(locationX: CGFloat, width: CGFloat, duration: TimeInterval) -> TimeInterval {
        guard width > 0, duration.isFinite, duration > 0 else { return 0 }
        let fraction = min(1, max(0, Double(locationX / width)))
        return fraction * duration
    }

    static func relativeSeekTime(
        startTime: TimeInterval,
        translationX: CGFloat,
        width: CGFloat,
        duration: TimeInterval
    ) -> TimeInterval {
        guard width > 0, duration.isFinite, duration > 0 else { return 0 }
        let delta = (Double(translationX) / Double(width)) * duration
        return min(duration, max(0, startTime + delta))
    }
}

struct MiniPlayerBar: View {
    @Environment(AudioPlayerService.self) private var player

    private let controlSize: CGFloat = 40

    @State private var isScrubbing = false
    @State private var scrubTime: TimeInterval = 0
    @State private var cardDragStartTime: TimeInterval?

    private var canScrub: Bool {
        !player.isLoading && player.duration > 0
    }

    private var displayedTime: TimeInterval {
        isScrubbing ? scrubTime : player.currentTime
    }

    var body: some View {
        if let track = player.currentTrack {
            GeometryReader { cardProxy in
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

                            if isScrubbing {
                                HStack(spacing: 4) {
                                    Text(Track.formatTime(scrubTime))
                                        .fontWeight(.semibold)
                                        .foregroundStyle(Color.accentColor)
                                    Text("/")
                                        .foregroundStyle(.tertiary)
                                    Text(Track.formatTime(player.duration))
                                        .foregroundStyle(.secondary)
                                }
                                .font(.caption.monospacedDigit())
                            } else {
                                Text(statusSubtitle(for: track))
                                    .font(.caption)
                                    .foregroundStyle(player.errorMessage != nil ? .red : .secondary)
                                    .lineLimit(1)
                            }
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
                    .padding(.top, 9)
                    .padding(.bottom, 4)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard !isScrubbing else { return }
                        player.isPresentingNowPlaying = true
                    }
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 14)
                            .onChanged { value in
                                guard canScrub,
                                      abs(value.translation.width) > abs(value.translation.height) else {
                                    return
                                }
                                if cardDragStartTime == nil {
                                    cardDragStartTime = player.currentTime
                                    isScrubbing = true
                                    triggerLightHaptic()
                                }
                                let start = cardDragStartTime ?? player.currentTime
                                scrubTime = MiniPlayerScrubMath.relativeSeekTime(
                                    startTime: start,
                                    translationX: value.translation.width,
                                    width: max(cardProxy.size.width - 24, 1),
                                    duration: player.duration
                                )
                            }
                            .onEnded { _ in
                                guard cardDragStartTime != nil else { return }
                                let target = scrubTime
                                cardDragStartTime = nil
                                isScrubbing = false
                                player.seek(to: target)
                            }
                    )

                    progressScrubber
                }
            }
            .frame(height: 76)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.14), radius: 12, y: 5)
        }
    }

    private var progressScrubber: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let fraction = progressFraction
            let barHeight: CGFloat = isScrubbing ? 6 : 3.5
            let knobSize: CGFloat = isScrubbing ? 12 : 7

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                    .frame(height: barHeight)

                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: max(0, width * fraction), height: barHeight)

                if canScrub {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: knobSize, height: knobSize)
                        .shadow(color: Color.accentColor.opacity(0.35), radius: isScrubbing ? 4 : 1)
                        .offset(x: max(0, min(width - knobSize, width * fraction - knobSize / 2)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.14), value: isScrubbing)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard canScrub else { return }
                        if !isScrubbing {
                            isScrubbing = true
                            triggerLightHaptic()
                        }
                        scrubTime = MiniPlayerScrubMath.directSeekTime(
                            locationX: value.location.x,
                            width: width,
                            duration: player.duration
                        )
                    }
                    .onEnded { value in
                        guard canScrub else { return }
                        let target = MiniPlayerScrubMath.directSeekTime(
                            locationX: value.location.x,
                            width: width,
                            duration: player.duration
                        )
                        scrubTime = target
                        isScrubbing = false
                        player.seek(to: target)
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playback progress")
            .accessibilityValue("\(Track.formatTime(displayedTime)) of \(Track.formatTime(player.duration))")
            .accessibilityAdjustableAction { direction in
                guard canScrub else { return }
                let step: TimeInterval = 10
                switch direction {
                case .increment:
                    player.seek(to: min(player.duration, player.currentTime + step))
                case .decrement:
                    player.seek(to: max(0, player.currentTime - step))
                @unknown default:
                    break
                }
            }
        }
        .frame(height: 22)
        .padding(.horizontal, 12)
        .padding(.bottom, 2)
    }

    private var progressFraction: CGFloat {
        if let loadingProgress = player.loadingProgress, loadingProgress.isFinite {
            return CGFloat(min(1, max(0, loadingProgress)))
        }
        guard player.duration > 0 else { return 0 }
        return CGFloat(min(1, max(0, displayedTime / player.duration)))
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
        if !track.album.isEmpty {
            return "\(track.displayArtist) · \(track.album)"
        }
        return track.displayArtist
    }

    private func triggerLightHaptic() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }
}
