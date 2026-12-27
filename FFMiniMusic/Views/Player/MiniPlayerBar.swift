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
    @State private var scrubDuration: TimeInterval = 0
    @State private var cardDragStartTime: TimeInterval?
    @State private var cardDragStartTranslationX: CGFloat = 0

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

                        if isScrubbing {
                            HStack(spacing: 4) {
                                Text(Track.formatTime(scrubTime))
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Color.accentColor)
                                Text("/")
                                    .foregroundStyle(.tertiary)
                                Text(Track.formatTime(scrubDuration))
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
                            // Read timeline lazily inside gesture callbacks so MiniPlayerBar.body
                            // never subscribes to periodic currentTime updates.
                            let duration = player.timeline.duration
                            guard !player.isLoading, duration > 0 else { return }

                            if cardDragStartTime == nil {
                                guard abs(value.translation.width) > abs(value.translation.height) else {
                                    return
                                }
                                let startTime = player.timeline.currentTime
                                cardDragStartTime = startTime
                                cardDragStartTranslationX = value.translation.width
                                scrubDuration = duration
                                scrubTime = startTime
                                isScrubbing = true
                                triggerLightHaptic()
                            }

                            let start = cardDragStartTime ?? player.timeline.currentTime
                            let effectiveWidth = max(UIScreen.main.bounds.width - 48, 1)
                            let deltaX = value.translation.width - cardDragStartTranslationX
                            scrubTime = MiniPlayerScrubMath.relativeSeekTime(
                                startTime: start,
                                translationX: deltaX,
                                width: effectiveWidth,
                                duration: duration
                            )
                        }
                        .onEnded { _ in
                            guard cardDragStartTime != nil else { return }
                            let target = scrubTime
                            cardDragStartTime = nil
                            cardDragStartTranslationX = 0
                            // Commit seek BEFORE clearing isScrubbing so timeline.currentTime already
                            // matches target on the very first non-scrubbing frame (no flash).
                            player.seek(to: target)
                            isScrubbing = false
                        }
                )

                MiniPlayerProgressScrubber(
                    timeline: player.timeline,
                    isLoading: player.isLoading,
                    loadingProgress: player.loadingProgress,
                    isScrubbing: $isScrubbing,
                    scrubTime: $scrubTime,
                    scrubDuration: $scrubDuration,
                    onSeek: { target in
                        player.seek(to: target)
                    },
                    onScrubStart: triggerLightHaptic
                )
            }
            .frame(height: 76)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
            .onChange(of: track.id) { _, _ in
                cardDragStartTime = nil
                cardDragStartTranslationX = 0
                isScrubbing = false
            }
        }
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
        if let subtitle = track.listSubtitle(includeAlbum: false) {
            return subtitle
        }
        return track.displayArtist
    }

    private func triggerLightHaptic() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }
}

/// Isolated subview so ONLY this 22pt progress strip re-renders on periodic playback time ticks.
private struct MiniPlayerProgressScrubber: View {
    let timeline: PlaybackTimeline
    let isLoading: Bool
    let loadingProgress: Double?
    @Binding var isScrubbing: Bool
    @Binding var scrubTime: TimeInterval
    @Binding var scrubDuration: TimeInterval
    let onSeek: (TimeInterval) -> Void
    let onScrubStart: () -> Void

    private var canScrub: Bool {
        !isLoading && timeline.duration > 0
    }

    private var displayedTime: TimeInterval {
        isScrubbing ? scrubTime : timeline.currentTime
    }

    private var progressFraction: CGFloat {
        if let loadingProgress, loadingProgress.isFinite {
            return CGFloat(min(1, max(0, loadingProgress)))
        }
        guard timeline.duration > 0 else { return 0 }
        return CGFloat(min(1, max(0, displayedTime / timeline.duration)))
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let fraction = progressFraction
            let maxBarHeight: CGFloat = 6
            let barScaleY: CGFloat = isScrubbing ? 1.0 : (3.5 / maxBarHeight)
            let knobContainerSize: CGFloat = 12
            let knobScale: CGFloat = isScrubbing ? 1.0 : (7.0 / knobContainerSize)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                    .frame(height: maxBarHeight)
                    .scaleEffect(y: barScaleY, anchor: .center)
                    .animation(.easeOut(duration: 0.14), value: isScrubbing)

                Capsule()
                    .fill(Color.accentColor)
                    .frame(height: maxBarHeight)
                    .scaleEffect(y: barScaleY, anchor: .center)
                    .animation(.easeOut(duration: 0.14), value: isScrubbing)
                    .frame(width: max(0, width * fraction), alignment: .leading)

                if canScrub {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: knobContainerSize, height: knobContainerSize)
                        .scaleEffect(knobScale)
                        .animation(.easeOut(duration: 0.14), value: isScrubbing)
                        .offset(x: max(0, min(width - knobContainerSize, width * fraction - knobContainerSize / 2)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard canScrub else { return }
                        let target = MiniPlayerScrubMath.directSeekTime(
                            locationX: value.location.x,
                            width: width,
                            duration: timeline.duration
                        )
                        scrubTime = target
                        if !isScrubbing {
                            scrubDuration = timeline.duration
                            isScrubbing = true
                            onScrubStart()
                        }
                    }
                    .onEnded { value in
                        guard canScrub else { return }
                        let target = MiniPlayerScrubMath.directSeekTime(
                            locationX: value.location.x,
                            width: width,
                            duration: timeline.duration
                        )
                        scrubTime = target
                        // Commit seek BEFORE clearing isScrubbing so timeline.currentTime matches target immediately.
                        onSeek(target)
                        isScrubbing = false
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playback progress")
            .accessibilityValue("\(Track.formatTime(displayedTime)) of \(Track.formatTime(timeline.duration))")
            .accessibilityAdjustableAction { direction in
                guard canScrub else { return }
                let step: TimeInterval = 10
                switch direction {
                case .increment:
                    onSeek(min(timeline.duration, timeline.currentTime + step))
                case .decrement:
                    onSeek(max(0, timeline.currentTime - step))
                @unknown default:
                    break
                }
            }
        }
        .frame(height: 22)
        .padding(.horizontal, 12)
        .padding(.bottom, 2)
    }
}
