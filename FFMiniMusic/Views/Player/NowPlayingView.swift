import AVKit
import SwiftUI

struct NowPlayingView: View {
    @Environment(AudioPlayerService.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var isShowingQueue = false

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
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color(.secondarySystemFill), in: Capsule())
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
                            .background(
                                Color(.secondarySystemFill),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )

                        Spacer()

                        Button {
                            isShowingQueue = true
                        } label: {
                            Label("Up Next (\(player.queue.activeTracks.count))", systemImage: "list.bullet")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .frame(minHeight: secondaryControlSize)
                                .background(
                                    Color(.secondarySystemFill),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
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
                        Image(systemName: "chevron.down.circle.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("Dismiss Now Playing")
                }
            }
            .sheet(isPresented: $isShowingQueue) {
                UpNextQueueSheet()
            }
        }
    }

    private var transportControlsSection: some View {
        HStack(spacing: 16) {
            Button {
                player.toggleShuffle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(player.queue.isShuffleEnabled ? Color.accentColor : .secondary)
                    .frame(width: secondaryControlSize, height: secondaryControlSize)
                    .background(
                        player.queue.isShuffleEnabled
                            ? Color.accentColor.opacity(0.14)
                            : Color.clear,
                        in: Circle()
                    )
                    .contentShape(Circle())
            }
            .accessibilityLabel("Shuffle")

            Button {
                player.previousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .frame(width: skipControlSize, height: skipControlSize)
                    .contentShape(Circle())
            }
            .accessibilityLabel("Previous Track")

            Button {
                player.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: playControlSize, height: playControlSize)
                        .shadow(color: Color.accentColor.opacity(0.28), radius: 12, y: 6)
                    if player.isLoading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: player.isPlaying ? 0 : 2)
                    }
                }
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            Button {
                player.nextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .frame(width: skipControlSize, height: skipControlSize)
                    .contentShape(Circle())
            }
            .accessibilityLabel("Next Track")

            Button {
                player.cycleRepeatMode()
            } label: {
                Image(systemName: player.queue.repeatMode.systemImage)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(player.queue.repeatMode == .off ? .secondary : Color.accentColor)
                    .frame(width: secondaryControlSize, height: secondaryControlSize)
                    .background(
                        player.queue.repeatMode != .off
                            ? Color.accentColor.opacity(0.14)
                            : Color.clear,
                        in: Circle()
                    )
                    .contentShape(Circle())
            }
            .accessibilityLabel(player.queue.repeatMode.accessibilityLabel)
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
                            isLoading: player.isLoading && player.queue.currentIndex == index
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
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
