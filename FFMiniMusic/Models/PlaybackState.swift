import Foundation

enum PlaybackMode: String, CaseIterable, Codable, Sendable {
    case list
    case shuffle
    case single

    func next() -> PlaybackMode {
        switch self {
        case .list: return .shuffle
        case .shuffle: return .single
        case .single: return .list
        }
    }

    var displayName: String {
        switch self {
        case .list: return "List Order"
        case .shuffle: return "Shuffle"
        case .single: return "Single Song"
        }
    }

    var systemImage: String {
        switch self {
        case .list: return "repeat"
        case .shuffle: return "shuffle"
        case .single: return "repeat.1"
        }
    }

    var accessibilityLabel: String {
        "Playback Mode: \(displayName)"
    }
}

enum RepeatMode: String, CaseIterable, Codable, Sendable {
    case off
    case all
    case one

    func next() -> RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }

    var systemImage: String {
        switch self {
        case .off: return "repeat"
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .off: return "Repeat Off"
        case .all: return "Repeat All"
        case .one: return "Repeat One"
        }
    }
}

enum PlaybackStatus: Equatable, Sendable {
    case idle
    case loading(progress: Double?)
    case playing
    case paused
    case failed(String)

    var isPlaying: Bool {
        if case .playing = self { return true }
        return false
    }

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
}

/// Lightweight (~100-byte) snapshot persisted in `UserDefaults` so relaunching the app
/// restores the last track and playback position without serializing large queues or waking audio.
struct PersistedPlaybackState: Codable, Equatable, Sendable {
    let trackID: String
    let position: TimeInterval
    let duration: TimeInterval
    let isShuffleEnabled: Bool
    let repeatMode: RepeatMode
}

struct PlaybackQueue: Sendable {
    private(set) var originalTracks: [Track] = []
    private(set) var activeTracks: [Track] = []
    private(set) var currentIndex: Int?
    var isShuffleEnabled: Bool = false
    var repeatMode: RepeatMode = .all

    var playbackMode: PlaybackMode {
        get {
            if isShuffleEnabled {
                return .shuffle
            }
            if repeatMode == .one {
                return .single
            }
            return .list
        }
        set {
            switch newValue {
            case .list:
                repeatMode = .all
                if isShuffleEnabled {
                    toggleShuffle()
                }
            case .shuffle:
                repeatMode = .all
                if !isShuffleEnabled {
                    toggleShuffle()
                }
            case .single:
                repeatMode = .one
                if isShuffleEnabled {
                    toggleShuffle()
                }
            }
        }
    }

    mutating func cyclePlaybackMode() {
        playbackMode = playbackMode.next()
    }

    var currentTrack: Track? {
        guard let currentIndex, activeTracks.indices.contains(currentIndex) else { return nil }
        return activeTracks[currentIndex]
    }

    mutating func setQueue(_ tracks: [Track], startingAt trackID: String?) {
        originalTracks = tracks
        if isShuffleEnabled {
            rebuildShuffledOrder(keepingTrackID: trackID)
        } else {
            activeTracks = tracks
            if let trackID, let idx = activeTracks.firstIndex(where: { $0.id == trackID }) {
                currentIndex = idx
            } else {
                currentIndex = activeTracks.isEmpty ? nil : 0
            }
        }
    }

    mutating func toggleShuffle() {
        let currentID = currentTrack?.id
        isShuffleEnabled.toggle()
        if isShuffleEnabled {
            rebuildShuffledOrder(keepingTrackID: currentID)
        } else {
            activeTracks = originalTracks
            if let currentID, let idx = activeTracks.firstIndex(where: { $0.id == currentID }) {
                currentIndex = idx
            } else {
                currentIndex = activeTracks.isEmpty ? nil : 0
            }
        }
    }

    mutating func updateTrack(_ updated: Track) {
        if let idx = originalTracks.firstIndex(where: { $0.id == updated.id }) {
            originalTracks[idx] = updated
        }
        if let idx = activeTracks.firstIndex(where: { $0.id == updated.id }) {
            activeTracks[idx] = updated
        }
    }

    mutating func replaceTrack(id oldID: String, with updated: Track) {
        for idx in originalTracks.indices where originalTracks[idx].id == oldID {
            originalTracks[idx] = updated
        }
        for idx in activeTracks.indices where activeTracks[idx].id == oldID {
            activeTracks[idx] = updated
        }
    }

    mutating func removeTracks(ids: Set<String>) -> (wasCurrentRemoved: Bool, nextTrack: Track?) {
        guard !ids.isEmpty else { return (false, currentTrack) }
        originalTracks.removeAll { ids.contains($0.id) }

        guard let oldIndex = currentIndex, activeTracks.indices.contains(oldIndex) else {
            activeTracks.removeAll { ids.contains($0.id) }
            currentIndex = nil
            return (false, nil)
        }

        let currentID = activeTracks[oldIndex].id
        let wasCurrentRemoved = ids.contains(currentID)
        let removedBeforeCurrent = activeTracks.prefix(oldIndex).reduce(0) { count, track in
            count + (ids.contains(track.id) ? 1 : 0)
        }

        activeTracks.removeAll { ids.contains($0.id) }

        if activeTracks.isEmpty {
            currentIndex = nil
            return (wasCurrentRemoved, nil)
        }

        let adjustedIndex = max(0, min(oldIndex - removedBeforeCurrent, activeTracks.count - 1))
        currentIndex = adjustedIndex
        return (wasCurrentRemoved, activeTracks[adjustedIndex])
    }

    mutating func selectTrack(at index: Int) -> Track? {
        guard activeTracks.indices.contains(index) else { return nil }
        currentIndex = index
        return activeTracks[index]
    }

    mutating func advance(manual: Bool) -> Track? {
        guard !activeTracks.isEmpty, let current = currentIndex else { return nil }

        if !manual, repeatMode == .one {
            return activeTracks[current]
        }

        let next = current + 1
        if next < activeTracks.count {
            currentIndex = next
            return activeTracks[next]
        }

        if manual || repeatMode == .all {
            if isShuffleEnabled, activeTracks.count > 1 {
                let lastPlayedID = activeTracks[current].id
                reshuffleAvoidingLeadingTrackID(lastPlayedID)
            } else {
                currentIndex = 0
            }
            return activeTracks[0]
        }

        return nil
    }

    mutating func retreat() -> Track? {
        guard !activeTracks.isEmpty, let current = currentIndex else { return nil }

        let prev = current - 1
        if prev >= 0 {
            currentIndex = prev
            return activeTracks[prev]
        }

        if repeatMode == .all {
            let last = activeTracks.count - 1
            currentIndex = last
            return activeTracks[last]
        }

        return activeTracks[0]
    }

    private mutating func rebuildShuffledOrder(keepingTrackID: String?) {
        guard !originalTracks.isEmpty else {
            activeTracks = []
            currentIndex = nil
            return
        }

        if let keepingTrackID, let kept = originalTracks.first(where: { $0.id == keepingTrackID }) {
            var remaining = originalTracks.filter { $0.id != keepingTrackID }
            remaining.shuffle()
            activeTracks = [kept] + remaining
            currentIndex = 0
        } else {
            activeTracks = originalTracks.shuffled()
            currentIndex = 0
        }
    }

    private mutating func reshuffleAvoidingLeadingTrackID(_ avoidTrackID: String) {
        guard originalTracks.count > 1 else {
            activeTracks = originalTracks
            currentIndex = activeTracks.isEmpty ? nil : 0
            return
        }
        var shuffled = originalTracks.shuffled()
        if shuffled.first?.id == avoidTrackID,
           let swapIndex = shuffled.indices.dropFirst().first(where: { shuffled[$0].id != avoidTrackID }) {
            shuffled.swapAt(0, swapIndex)
        }
        activeTracks = shuffled
        currentIndex = 0
    }
}
