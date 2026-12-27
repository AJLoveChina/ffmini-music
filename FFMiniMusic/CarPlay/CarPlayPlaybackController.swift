import Foundation

struct CarPlayPlaybackControlState: Equatable, Sendable {
    let title: String
    let detailText: String?
    let systemImageName: String
    let isPlaying: Bool
    let isLoading: Bool
    let hasTracks: Bool
}

/// Pure playback controller for the minimal CarPlay UI:
/// a single Play/Pause control that defaults to Shuffle mode when starting playback.
@MainActor
final class CarPlayPlaybackController {
    private let player: AudioPlayerService
    private let trackProvider: () -> [Track]

    /// Becomes true once playback has started in the current session (either from CarPlay
    /// or already active on iPhone when CarPlay connects), so Play -> Pause -> Play resumes
    /// the current track instead of restarting a fresh shuffle.
    private(set) var hasActiveSession = false

    init(
        player: AudioPlayerService,
        trackProvider: @escaping () -> [Track]
    ) {
        self.player = player
        self.trackProvider = trackProvider
        syncSessionState()
    }

    func syncSessionState() {
        if player.isPlaying || player.isLoading {
            hasActiveSession = true
        }
    }

    func controlState() -> CarPlayPlaybackControlState {
        syncSessionState()
        let tracks = trackProvider()

        if tracks.isEmpty && player.currentTrack == nil {
            return CarPlayPlaybackControlState(
                title: "Play",
                detailText: "No songs available",
                systemImageName: "play.fill",
                isPlaying: false,
                isLoading: false,
                hasTracks: false
            )
        }

        if player.isPlaying {
            return CarPlayPlaybackControlState(
                title: "Pause",
                detailText: trackSubtitle(for: player.currentTrack),
                systemImageName: "pause.fill",
                isPlaying: true,
                isLoading: false,
                hasTracks: true
            )
        }

        if player.isLoading {
            return CarPlayPlaybackControlState(
                title: "Loading…",
                detailText: trackSubtitle(for: player.currentTrack),
                systemImageName: "pause.fill",
                isPlaying: false,
                isLoading: true,
                hasTracks: true
            )
        }

        let detail: String?
        if hasActiveSession, let current = player.currentTrack {
            detail = trackSubtitle(for: current)
        } else {
            let count = tracks.count
            detail = "Shuffle · \(count) \(count == 1 ? "song" : "songs")"
        }

        return CarPlayPlaybackControlState(
            title: "Play",
            detailText: detail,
            systemImageName: "play.fill",
            isPlaying: false,
            isLoading: false,
            hasTracks: true
        )
    }

    func handlePlayPauseTap() {
        syncSessionState()

        if player.isPlaying || player.isLoading {
            player.pause()
            return
        }

        if hasActiveSession, player.currentTrack != nil {
            if case .failed = player.status {
                player.togglePlayPause()
            } else {
                player.resume()
            }
            return
        }

        let tracks = trackProvider()
        if !tracks.isEmpty {
            hasActiveSession = true
            player.playAll(tracks, shuffled: true)
        } else if player.currentTrack != nil {
            hasActiveSession = true
            if !player.queue.isShuffleEnabled {
                player.toggleShuffle()
            }
            player.resume()
        }
    }

    private func trackSubtitle(for track: Track?) -> String? {
        guard let track else { return nil }
        let artist = track.cleanedArtist
        if artist.isEmpty {
            return track.title
        }
        return "\(track.title) · \(artist)"
    }
}
