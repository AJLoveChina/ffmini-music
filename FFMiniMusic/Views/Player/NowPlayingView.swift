import AVKit
import SwiftUI

struct NowPlayingView: View {
    @Environment(AudioPlayerService.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var isShowingQueue = false
    @State private var isShowingSleepTimer = false

    private let secondaryControlSize: CGFloat = 44
    private let skipControlSize: CGFloat = 48
    private let playControlSize: CGFloat = 68

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                if let track = player.currentTrack {
                    Spacer(minLength: 4)

                    ArtworkThumbnailView(
                        artworkURL: track.resolvedArtworkURL,
                        source: track.source,
                        size: 280,
                        cornerRadius: 20
                    )
                    .shadow(color: .black.opacity(0.22), radius: 22, y: 12)

                    VStack(spacing: 6) {
                        Text(track.title)
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                            .lineLimit(2)

                        Text(track.displayArtist)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Label(track.source.displayName, systemImage: track.source.systemImage)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                    .padding(.horizontal, 24)

                    if let error = player.errorMessage {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Spacer()
                            Button("Retry") {
                                player.togglePlayPause()
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                        }
                        .padding(12)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal, 24)
                    }

                    NowPlayingScrubberView(
                        timeline: player.timeline,
                        isLoading: player.isLoading,
                        loadingProgress: player.loadingProgress,
                        onSeek: { player.seek(to: $0) }
                    )

                    transportControlsSection

                    HStack(spacing: 12) {
                        AirPlayRoutePicker()
                            .frame(width: secondaryControlSize, height: secondaryControlSize)

                        Spacer()

                        Text(player.queue.playbackMode.displayName)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                        Spacer()

                        NowPlayingSleepTimerButton(
                            sleepTimer: player.sleepTimer,
                            controlSize: secondaryControlSize
                        ) {
                            isShowingSleepTimer = true
                        }
                    }
                    .padding(.horizontal, 28)

                    Spacer(minLength: 8)
                } else {
                    ContentUnavailableView("Nothing Playing", systemImage: "music.note")
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Dismiss Now Playing")
                }
            }
            .sheet(isPresented: $isShowingQueue) {
                UpNextQueueSheet()
            }
            .sheet(isPresented: $isShowingSleepTimer) {
                SleepTimerSheet()
            }
        }
    }

    private var transportControlsSection: some View {
        let mode = player.queue.playbackMode
        return HStack(spacing: 16) {
            Button {
                player.cyclePlaybackMode()
            } label: {
                Image(systemName: mode.systemImage)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: secondaryControlSize, height: secondaryControlSize)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(mode.accessibilityLabel)

            Button {
                player.previousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .frame(width: skipControlSize, height: skipControlSize)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Previous Track")

            Button {
                player.togglePlayPause()
            } label: {
                Group {
                    if player.isLoading {
                        ProgressView()
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 36, weight: .bold))
                            .foregroundStyle(.primary)
                            .offset(x: player.isPlaying ? 0 : 2)
                    }
                }
                .frame(width: playControlSize, height: playControlSize)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            Button {
                player.nextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .frame(width: skipControlSize, height: skipControlSize)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Next Track")

            Button {
                isShowingQueue = true
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: secondaryControlSize, height: secondaryControlSize)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Up Next (\(player.queue.activeTracks.count))")
        }
        .buttonStyle(.plain)
    }
}

private struct NowPlayingScrubberView: View {
    let timeline: PlaybackTimeline
    let isLoading: Bool
    let loadingProgress: Double?
    let onSeek: (TimeInterval) -> Void

    @State private var isScrubbing = false
    @State private var scrubTime: TimeInterval = 0

    private var displayedTime: TimeInterval {
        isScrubbing ? scrubTime : timeline.currentTime
    }

    var body: some View {
        VStack(spacing: 6) {
            if isLoading {
                if let progress = loadingProgress, progress.isFinite {
                    ProgressView(value: min(1.0, max(0.0, progress)))
                        .tint(.accentColor)
                    Text("Caching from Google Drive… \(Int((progress * 100).rounded()))%")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                    Text("Preparing audio…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Slider(
                    value: Binding(
                        get: { displayedTime },
                        set: { newValue in
                            scrubTime = newValue
                            if !isScrubbing {
                                isScrubbing = true
                            }
                        }
                    ),
                    in: 0...max(timeline.duration, 1),
                    onEditingChanged: { editing in
                        if editing {
                            if !isScrubbing {
                                scrubTime = timeline.currentTime
                                isScrubbing = true
                            }
                        } else {
                            let target = scrubTime
                            onSeek(target)
                            isScrubbing = false
                        }
                    }
                )
                .tint(.accentColor)

                HStack {
                    Text(Track.formatTime(displayedTime))
                    Spacer()
                    Text("-\(Track.formatTime(max(0, timeline.duration - displayedTime)))")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 28)
    }
}

private struct UpNextQueueSheet: View {
    @Environment(AudioPlayerService.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(player.queue.activeTracks.enumerated()), id: \.offset) { index, track in
                    Button {
                        player.playFromQueue(at: index)
                    } label: {
                        TrackRowView(
                            track: track,
                            isCurrentTrack: player.queue.currentIndex == index,
                            isPlaying: player.isPlaying,
                            isLoading: player.isLoading && player.queue.currentIndex == index,
                            showAlbumInSubtitle: false
                        )
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 1, leading: 10, bottom: 1, trailing: 10))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .ambientHeaderBackground()
            .navigationTitle("Up Next")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct AirPlayRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// Isolated subview so only the sleep timer button re-renders on 1-second countdown ticks.
private struct NowPlayingSleepTimerButton: View {
    let sleepTimer: SleepTimerManager
    let controlSize: CGFloat
    let action: () -> Void

    private var activeBadgeText: String? {
        if sleepTimer.pendingStopAfterCurrentTrack {
            return "Track end"
        }
        if sleepTimer.isFadingOut {
            return "Fading"
        }
        if sleepTimer.endDate != nil {
            return sleepTimer.formattedRemainingTime
        }
        return nil
    }

    private var accessibilityLabelText: String {
        if sleepTimer.pendingStopAfterCurrentTrack {
            return "Sleep Timer, stopping after current track"
        }
        if sleepTimer.isFadingOut {
            return "Sleep Timer, fading out"
        }
        if sleepTimer.endDate != nil {
            return "Sleep Timer, \(sleepTimer.formattedRemainingTime) remaining"
        }
        return "Sleep Timer"
    }

    var body: some View {
        Button(action: action) {
            if let badgeText = activeBadgeText {
                HStack(spacing: 5) {
                    Image(systemName: "moon.zzz.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Text(badgeText)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
                .frame(minHeight: controlSize)
                .contentShape(Rectangle())
            } else {
                Image(systemName: "moon.zzz")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: controlSize, height: controlSize)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabelText)
    }
}

