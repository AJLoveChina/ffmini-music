import AVKit
import SwiftUI

struct NowPlayingView: View {
    @Environment(AudioPlayerService.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var isScrubbing = false
    @State private var scrubTime: TimeInterval = 0
    @State private var isShowingQueue = false

    private var displayedTime: TimeInterval {
        isScrubbing ? scrubTime : player.currentTime
    }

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
                        HStack(spacing: 8) {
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
                            .font(.caption.weight(.semibold))
                        }
                        .padding(10)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                        .padding(.horizontal, 24)
                    }

                    scrubberSection

                    transportControlsSection

                    HStack {
                        AirPlayRoutePicker()
                            .frame(width: 36, height: 36)

                        Spacer()

                        Button {
                            isShowingQueue = true
                        } label: {
                            Label("Up Next (\(player.queue.activeTracks.count))", systemImage: "list.bullet")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.bordered)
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
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .sheet(isPresented: $isShowingQueue) {
                UpNextQueueSheet()
            }
        }
    }

    private var scrubberSection: some View {
        VStack(spacing: 6) {
            if player.isLoading {
                if let progress = player.loadingProgress {
                    ProgressView(value: progress)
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
                        set: { scrubTime = $0 }
                    ),
                    in: 0...max(player.duration, 1),
                    onEditingChanged: { editing in
                        isScrubbing = editing
                        if !editing {
                            player.seek(to: scrubTime)
                        }
                    }
                )
                .tint(.accentColor)

                HStack {
                    Text(Track.formatTime(displayedTime))
                    Spacer()
                    Text("-\(Track.formatTime(max(0, player.duration - displayedTime)))")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 28)
    }

    private var transportControlsSection: some View {
        HStack(spacing: 28) {
            Button {
                player.toggleShuffle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.title3)
                    .foregroundStyle(player.queue.isShuffleEnabled ? Color.accentColor : .secondary)
            }
            .accessibilityLabel("Shuffle")

            Button {
                player.previousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.title)
            }
            .accessibilityLabel("Previous Track")

            Button {
                player.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 68, height: 68)
                    if player.isLoading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title)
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
                    .font(.title)
            }
            .accessibilityLabel("Next Track")

            Button {
                player.cycleRepeatMode()
            } label: {
                Image(systemName: player.queue.repeatMode.systemImage)
                    .font(.title3)
                    .foregroundStyle(player.queue.repeatMode == .off ? .secondary : Color.accentColor)
            }
            .accessibilityLabel(player.queue.repeatMode.accessibilityLabel)
        }
        .buttonStyle(.plain)
    }
}

private struct UpNextQueueSheet: View {
    @Environment(AudioPlayerService.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(player.queue.activeTracks.enumerated()), id: \.element.id) { index, track in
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
