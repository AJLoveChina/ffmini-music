import AVFoundation
import Foundation
import Observation
import UIKit

protocol DriveAudioResolving: AnyObject {
    @MainActor
    func resolvePlayableURL(
        for track: Track,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL
}

/// Separate observable container for high-frequency playback timestamps so views that only
/// care about track metadata or play/pause state never re-render on periodic time ticks.
@MainActor
@Observable
final class PlaybackTimeline {
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 0

    func update(currentTime newTime: TimeInterval?, duration newDuration: TimeInterval?) {
        if let newTime, newTime.isFinite, newTime >= 0, abs(newTime - currentTime) >= 0.1 {
            currentTime = newTime
        }
        if let newDuration, newDuration.isFinite, newDuration > 0, abs(newDuration - duration) >= 0.05 {
            duration = newDuration
        }
    }

    func reset(duration newDuration: TimeInterval = 0) {
        if currentTime != 0 {
            currentTime = 0
        }
        let safeDuration = (newDuration.isFinite && newDuration > 0) ? newDuration : 0
        if duration != safeDuration {
            duration = safeDuration
        }
    }
}

@MainActor
@Observable
final class AudioPlayerService {
    private(set) var queue = PlaybackQueue()
    private(set) var status: PlaybackStatus = .idle
    let timeline = PlaybackTimeline()
    let sleepTimer: SleepTimerManager
    var isPresentingNowPlaying: Bool = false {
        didSet {
            guard oldValue != isPresentingNowPlaying else { return }
            updateTimeObserverState()
        }
    }

    var currentTrack: Track? { queue.currentTrack }
    var isPlaying: Bool { status.isPlaying }
    var isLoading: Bool { status.isLoading }
    var currentTime: TimeInterval { timeline.currentTime }
    var duration: TimeInterval { timeline.duration }

    var loadingProgress: Double? {
        if case .loading(let progress) = status { return progress }
        return nil
    }

    var errorMessage: String? {
        if case .failed(let message) = status { return message }
        return nil
    }

    /// Exposed for unit testing to verify periodic timer wakeups are suspended in background or while paused.
    var isTimeObserverActive: Bool { timeObserverToken != nil }
    private(set) var currentTimeObserverInterval: TimeInterval?

    static let persistedPlaybackStateDefaultsKey = "ffmini.playback.lastState"
    static let periodicPersistMinInterval: TimeInterval = 15.0
    static let periodicPersistMinDelta: TimeInterval = 5.0

    private let player = AVPlayer()
    private let nowPlaying = NowPlayingManager()
    private let audioSessionQueue = DispatchQueue(label: "com.ffmini.music.audiosession", qos: .userInitiated)
    private let userDefaults: UserDefaults
    private weak var driveResolver: DriveAudioResolving?
    private var onTrackMetadataEnriched: ((Track) -> Void)?
    private var fallbackTrackProvider: (() -> [Track])?

    private var timeObserverToken: Any?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var backgroundObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?
    private var willTerminateObserver: NSObjectProtocol?
    private var loadTask: Task<Void, Never>?
    private var loadGeneration: UInt64 = 0
    private var seekGeneration: UInt64 = 0
    private var isSeekInFlight = false
    private var postSeekTarget: TimeInterval?
    private var postSeekHoldDeadline: CFAbsoluteTime = 0
    private var pendingRestorePosition: TimeInterval = 0
    private var lastPersistedState: PersistedPlaybackState?
    private var lastPersistedTimestamp: CFAbsoluteTime = 0
    private var wasPlayingBeforeInterruption = false
    private var isAppInForeground: Bool
    private(set) var isCarPlayConnected = false
    private var isAudioSessionConfigured = false
    private(set) var isAudioSessionActive = false

    init(
        driveResolver: DriveAudioResolving? = nil,
        userDefaults: UserDefaults = .standard,
        sleepTimer: SleepTimerManager? = nil,
        onTrackMetadataEnriched: ((Track) -> Void)? = nil
    ) {
        self.driveResolver = driveResolver
        self.userDefaults = userDefaults
        self.sleepTimer = sleepTimer ?? SleepTimerManager(userDefaults: userDefaults)
        self.onTrackMetadataEnriched = onTrackMetadataEnriched
        self.isAppInForeground = UIApplication.shared.applicationState != .background

        configurePlayerForAudioOnly()
        configureAudioSession()
        configureSystemNotifications()
        configureLifecycleNotifications()
        configureRemoteCommands()
        self.sleepTimer.attachPlaybackController(self)
    }

    func attachDriveResolver(_ resolver: DriveAudioResolving) {
        self.driveResolver = resolver
    }

    func setMetadataEnrichmentHandler(_ handler: @escaping (Track) -> Void) {
        self.onTrackMetadataEnriched = handler
    }

    func setFallbackTrackProvider(_ provider: @escaping () -> [Track]) {
        self.fallbackTrackProvider = provider
    }

    func setCarPlayConnected(_ connected: Bool) {
        guard isCarPlayConnected != connected else { return }
        isCarPlayConnected = connected
        if !connected && !isAppInForeground && !isPlaying && !isLoading {
            deactivateAudioSessionIfIdle()
        }
    }

    /// Starts or resumes playback when CarPlay's `CPNowPlayingTemplate` becomes active on a cold launch
    /// (or after the audio session was deactivated) so MediaRemote registers FFmini Music as the active
    /// Now Playing client without requiring the user to open the iPhone app first.
    /// Does not unpause if the user deliberately paused during an active CarPlay session.
    @discardableResult
    func startCarPlayPlaybackIfNeeded() -> Bool {
        if isPlaying || isLoading {
            syncNowPlaying()
            return false
        }

        // If playback was already started in this active session and deliberately paused,
        // keep it paused and simply refresh Now Playing metadata.
        if status == .paused && player.currentItem != nil && isAudioSessionActive {
            syncNowPlaying()
            return false
        }

        if currentTrack != nil {
            if case .failed = status {
                togglePlayPause()
            } else {
                resume()
            }
            return true
        }

        guard let tracks = fallbackTrackProvider?(), !tracks.isEmpty else {
            syncNowPlaying()
            return false
        }
        playAll(tracks, shuffled: queue.isShuffleEnabled)
        return true
    }

    func refreshNowPlayingInfo() {
        syncNowPlaying()
    }

    /// Restores the last played track and position without loading audio, activating `AVAudioSession`,
    /// or making network requests until the user explicitly presses Play.
    @discardableResult
    func restoreLastPlaybackState(from availableTracks: [Track]) -> Bool {
        guard !availableTracks.isEmpty,
              let data = userDefaults.data(forKey: Self.persistedPlaybackStateDefaultsKey),
              let saved = try? JSONDecoder().decode(PersistedPlaybackState.self, from: data),
              let restoredTrack = availableTracks.first(where: { $0.id == saved.trackID }) else {
            return false
        }

        queue.repeatMode = saved.repeatMode
        queue.isShuffleEnabled = saved.isShuffleEnabled
        queue.setQueue(availableTracks, startingAt: saved.trackID)

        let savedDuration = (saved.duration.isFinite && saved.duration > 0) ? saved.duration : 0
        let resolvedDuration = max(restoredTrack.duration, savedDuration)
        let clampedPosition: TimeInterval
        if saved.position.isFinite && saved.position > 0 {
            clampedPosition = resolvedDuration > 0
                ? min(saved.position, max(0, resolvedDuration - 1.0))
                : saved.position
        } else {
            clampedPosition = 0
        }

        pendingRestorePosition = clampedPosition
        status = .paused
        timeline.currentTime = clampedPosition
        timeline.duration = resolvedDuration
        lastPersistedState = PersistedPlaybackState(
            trackID: saved.trackID,
            position: clampedPosition,
            duration: resolvedDuration,
            isShuffleEnabled: saved.isShuffleEnabled,
            repeatMode: saved.repeatMode
        )
        syncNowPlaying()
        return true
    }

    // MARK: - Playback API

    func play(track: Track, in tracks: [Track]) {
        let list = tracks.isEmpty ? [track] : tracks
        queue.setQueue(list, startingAt: track.id)
        startCurrentTrack()
    }

    func playAll(_ tracks: [Track], shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }
        if shuffled {
            if !queue.isShuffleEnabled {
                queue.isShuffleEnabled = true
            }
            queue.setQueue(tracks, startingAt: nil)
        } else {
            queue.isShuffleEnabled = false
            queue.setQueue(tracks, startingAt: tracks.first?.id)
        }
        startCurrentTrack()
    }

    func playFromQueue(at index: Int) {
        guard queue.selectTrack(at: index) != nil else { return }
        startCurrentTrack()
    }

    func togglePlayPause() {
        switch status {
        case .playing:
            pause()
        case .paused:
            resume()
        case .idle, .failed:
            if currentTrack != nil {
                let resumePosition = pendingRestorePosition
                pendingRestorePosition = 0
                startCurrentTrack(initialSeekTime: resumePosition)
            } else {
                startFallbackPlaybackIfAvailable()
            }
        case .loading:
            break
        }
    }

    func pause() {
        sleepTimer.handleExternalPlaybackInterruption()
        if isLoading {
            loadTask?.cancel()
            loadTask = nil
            loadGeneration &+= 1
            if player.currentItem == nil && timeline.currentTime > 0 {
                pendingRestorePosition = timeline.currentTime
            }
        }
        player.pause()
        if currentTrack != nil {
            status = .paused
        }
        refreshTimelineSnapshot()
        updateTimeObserverState()
        syncNowPlaying()
        persistPlaybackState(force: true)
        if !isAppInForeground && !isCarPlayConnected {
            deactivateAudioSessionIfIdle()
        }
    }

    func resume() {
        guard currentTrack != nil else {
            startFallbackPlaybackIfAvailable()
            return
        }
        if player.currentItem == nil {
            let resumePosition = pendingRestorePosition
            pendingRestorePosition = 0
            startCurrentTrack(initialSeekTime: resumePosition)
            return
        }
        status = .playing
        updateTimeObserverState()
        if isAudioSessionActive {
            player.play()
            syncNowPlaying()
        } else {
            syncNowPlaying()
            let generation = loadGeneration
            Task { [weak self] in
                guard let self else { return }
                _ = await self.activateAudioSessionAsync()
                guard self.isPlaying, self.loadGeneration == generation, self.player.currentItem != nil else { return }
                self.player.play()
                self.syncNowPlaying()
            }
        }
    }

    func nextTrack() {
        if currentTrack == nil {
            startFallbackPlaybackIfAvailable()
            return
        }
        if queue.advance(manual: true) != nil {
            startCurrentTrack()
        } else {
            pause()
        }
    }

    func previousTrack() {
        if currentTrack == nil {
            startFallbackPlaybackIfAvailable()
            return
        }
        refreshTimelineSnapshot()
        if timeline.currentTime > 3.0 {
            seek(to: 0)
            return
        }
        if queue.retreat() != nil {
            startCurrentTrack()
        }
    }

    private func startFallbackPlaybackIfAvailable() {
        guard let tracks = fallbackTrackProvider?(), !tracks.isEmpty else { return }
        playAll(tracks, shuffled: queue.isShuffleEnabled)
    }

    func seek(to time: TimeInterval) {
        let clamped = max(0, min(time, max(timeline.duration, 0)))
        if player.currentItem == nil {
            pendingRestorePosition = clamped
            timeline.currentTime = clamped
            syncNowPlaying()
            persistPlaybackState(force: true)
            return
        }
        seekGeneration &+= 1
        let generation = seekGeneration
        isSeekInFlight = true
        postSeekTarget = clamped
        postSeekHoldDeadline = CFAbsoluteTimeGetCurrent() + 0.5
        timeline.currentTime = clamped
        syncNowPlaying()

        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.seekGeneration == generation else { return }
                self.isSeekInFlight = false
                if finished {
                    self.postSeekTarget = clamped
                    self.postSeekHoldDeadline = CFAbsoluteTimeGetCurrent() + 0.45
                    self.timeline.currentTime = clamped
                } else {
                    self.postSeekTarget = nil
                    self.postSeekHoldDeadline = 0
                    self.refreshTimelineSnapshot()
                }
                self.syncNowPlaying()
                self.persistPlaybackState(force: true)
            }
        }
    }

    /// Rejects stale pre-seek AVPlayer periodic timestamps while a seek is in flight or immediately
    /// after completion so the progress bar never flashes back to the old position on finger release.
    static func shouldAcceptObservedTime(
        _ observedSeconds: TimeInterval,
        isSeekInFlight: Bool,
        postSeekTarget: TimeInterval?,
        postSeekHoldRemaining: Bool
    ) -> Bool {
        guard observedSeconds.isFinite, observedSeconds >= 0 else { return false }
        if isSeekInFlight {
            return false
        }
        if let target = postSeekTarget, postSeekHoldRemaining {
            return observedSeconds >= (target - 0.2) && observedSeconds <= (target + 0.8)
        }
        return true
    }

    private func resetSeekTracking() {
        seekGeneration &+= 1
        isSeekInFlight = false
        postSeekTarget = nil
        postSeekHoldDeadline = 0
    }

    func cyclePlaybackMode() {
        queue.cyclePlaybackMode()
        persistPlaybackState(force: true)
    }

    func setPlaybackMode(_ mode: PlaybackMode) {
        queue.playbackMode = mode
        persistPlaybackState(force: true)
    }

    /// Toggles strictly between List Loop (`.list`) and Shuffle (`.shuffle`) for 2-state controls such as CarPlay.
    func toggleListLoopAndShuffle() {
        setPlaybackMode(queue.isShuffleEnabled ? .list : .shuffle)
    }

    func toggleShuffle() {
        queue.toggleShuffle()
        persistPlaybackState(force: true)
    }

    func cycleRepeatMode() {
        queue.repeatMode = queue.repeatMode.next()
        persistPlaybackState(force: true)
    }

    func removeTrackFromQueue(id: String) {
        removeTracksFromQueue(ids: [id])
    }

    func replaceTrackInQueue(oldID: String, with updated: Track) {
        let wasCurrent = queue.currentTrack?.id == oldID
        queue.replaceTrack(id: oldID, with: updated)
        if wasCurrent {
            syncNowPlaying()
            persistPlaybackState(force: true)
        }
    }

    func removeTracksFromQueue(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        let wasPlayingOrLoading = isPlaying || isLoading
        let result = queue.removeTracks(ids: ids)
        guard result.wasCurrentRemoved else { return }

        pendingRestorePosition = 0
        if let nextTrack = result.nextTrack {
            if wasPlayingOrLoading {
                startCurrentTrack()
            } else {
                loadTask?.cancel()
                loadGeneration &+= 1
                resetSeekTracking()
                player.pause()
                player.replaceCurrentItem(with: nil)
                removeTimeObserver()
                status = .idle
                timeline.reset(duration: nextTrack.duration)
                syncNowPlaying()
                persistPlaybackState(force: true)
                deactivateAudioSessionIfIdle()
            }
        } else {
            loadTask?.cancel()
            loadGeneration &+= 1
            resetSeekTracking()
            player.pause()
            player.replaceCurrentItem(with: nil)
            removeTimeObserver()
            status = .idle
            timeline.reset(duration: 0)
            syncNowPlaying()
            persistPlaybackState(force: true)
            deactivateAudioSessionIfIdle()
        }
    }

    /// Exposed so scene lifecycle changes or tests can drive foreground/background energy mode.
    func setAppInForeground(_ inForeground: Bool) {
        guard isAppInForeground != inForeground else { return }
        isAppInForeground = inForeground
        if inForeground {
            refreshTimelineSnapshot()
            updateTimeObserverState()
            sleepTimer.refreshRemainingTime()
        } else {
            refreshTimelineSnapshot()
            persistPlaybackState(force: true)
            removeTimeObserver()
            if !isPlaying {
                deactivateAudioSessionIfIdle()
            }
        }
    }

    // MARK: - Track Loading

    private func startCurrentTrack(initialSeekTime: TimeInterval = 0) {
        sleepTimer.handleExternalPlaybackInterruption()
        loadTask?.cancel()
        loadGeneration &+= 1
        resetSeekTracking()
        pendingRestorePosition = 0
        let generation = loadGeneration
        let targetSeek = (initialSeekTime.isFinite && initialSeekTime > 0) ? initialSeekTime : 0
        player.pause()
        removeTimeObserver()

        guard let track = currentTrack else {
            status = .idle
            timeline.reset(duration: 0)
            syncNowPlaying()
            persistPlaybackState(force: true)
            deactivateAudioSessionIfIdle()
            return
        }

        let preservedDuration = max(track.duration, targetSeek > 0 ? timeline.duration : 0)
        timeline.reset(duration: preservedDuration)
        if targetSeek > 0 {
            timeline.currentTime = targetSeek
        }
        status = .loading(progress: nil)
        syncNowPlaying()

        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                _ = await self.activateAudioSessionAsync()
                try Task.checkCancellation()
                guard self.loadGeneration == generation, self.currentTrack?.id == track.id else { return }
                self.syncNowPlaying()

                let playableURL = try await self.resolveURL(for: track, generation: generation)
                try Task.checkCancellation()
                guard self.loadGeneration == generation, self.currentTrack?.id == track.id else { return }

                if !self.isAudioSessionActive {
                    _ = await self.activateAudioSessionAsync()
                    try Task.checkCancellation()
                    guard self.loadGeneration == generation, self.currentTrack?.id == track.id else { return }
                }

                let item = AVPlayerItem(url: playableURL)
                self.observeItemEnd(item)
                self.player.replaceCurrentItem(with: item)
                if targetSeek > 0 {
                    await self.seekPlayerBeforePlay(to: targetSeek)
                    try Task.checkCancellation()
                    guard self.loadGeneration == generation, self.currentTrack?.id == track.id else { return }
                    self.timeline.currentTime = targetSeek
                }
                self.player.play()
                self.status = .playing
                self.updateTimeObserverState()
                self.syncNowPlaying()
                self.persistPlaybackState(force: true)

                await self.enrichMetadataIfNeeded(track: track, fileURL: playableURL)
                guard !Task.isCancelled, self.loadGeneration == generation else { return }
                self.syncNowPlaying()
                self.persistPlaybackState(force: true)
            } catch is CancellationError {
                // Superseded by a newer track selection.
            } catch {
                guard !Task.isCancelled, self.loadGeneration == generation else { return }
                if targetSeek > 0 {
                    self.pendingRestorePosition = targetSeek
                }
                self.status = .failed(error.localizedDescription)
                self.updateTimeObserverState()
                self.syncNowPlaying()
            }
        }
    }

    private func seekPlayerBeforePlay(to seconds: TimeInterval) async {
        let cmTime = CMTime(seconds: seconds, preferredTimescale: 600)
        await withCheckedContinuation { continuation in
            player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                continuation.resume()
            }
        }
    }

    private func resolveURL(for track: Track, generation: UInt64) async throws -> URL {
        switch track.source {
        case .localFile:
            guard let url = track.resolvedLocalURL,
                  FileManager.default.fileExists(atPath: url.path) else {
                throw PlayerError.fileMissing("The local audio file could not be found on this device.")
            }
            return url

        case .appleMusic:
            guard let url = track.resolvedAssetURL else {
                throw PlayerError.unsupportedSource("This Apple Music item is protected by DRM or not downloaded to this device.")
            }
            return url

        case .googleDrive:
            if let offlineURL = track.resolvedLocalURL,
               FileManager.default.fileExists(atPath: offlineURL.path) {
                return offlineURL
            }
            guard let driveResolver else {
                throw PlayerError.driveUnavailable("Google Drive service is unavailable.")
            }
            return try await driveResolver.resolvePlayableURL(for: track) { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.updateLoadingProgress(progress, forTrackID: track.id, generation: generation)
                }
            }
        }
    }

    private func updateLoadingProgress(_ progress: Double, forTrackID trackID: String, generation: UInt64) {
        guard loadGeneration == generation,
              currentTrack?.id == trackID,
              status.isLoading else {
            return
        }
        let clamped = progress.isFinite ? min(1.0, max(0.0, progress)) : nil
        if case .loading(let existing) = status,
           let existing, let clamped,
           abs(existing - clamped) < 0.01, clamped < 1.0 {
            return
        }
        status = .loading(progress: clamped)
    }

    private func enrichMetadataIfNeeded(track: Track, fileURL: URL) async {
        let needsDriveEnrichment = track.source == .googleDrive
            && (track.duration <= 0 || track.artist.isEmpty || track.artist == "Google Drive")
        guard needsDriveEnrichment || track.duration <= 0 else { return }

        let metadata = await Task.detached(priority: .utility) {
            await AudioMetadataExtractor.extract(from: fileURL)
        }.value
        guard !Task.isCancelled else { return }

        var updated = track
        if metadata.duration > 0 {
            updated.duration = metadata.duration
            if currentTrack?.id == track.id {
                timeline.update(currentTime: nil, duration: metadata.duration)
            }
        }
        if let title = metadata.title, !title.isEmpty {
            updated.title = title
        }
        if let artist = metadata.artist, !artist.isEmpty {
            updated.artist = artist
        }
        if let album = metadata.album, !album.isEmpty {
            updated.album = album
        }
        if let artworkData = metadata.artworkData, updated.artworkRelativePath == nil {
            let trackID = track.id
            let relPath = await Task.detached(priority: .utility) {
                try? Self.saveArtwork(artworkData, forTrackID: trackID)
            }.value
            if let relPath {
                updated.artworkRelativePath = relPath
            }
        }

        queue.updateTrack(updated)
        onTrackMetadataEnriched?(updated)
    }

    private nonisolated static func saveArtwork(_ data: Data, forTrackID id: String) throws -> String {
        let dir = Track.documentsDirectory.appendingPathComponent("Artwork", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeID = id.replacingOccurrences(of: "/", with: "_")
        let filename = "\(safeID).jpg"
        let fileURL = dir.appendingPathComponent(filename)
        try data.write(to: fileURL, options: .atomic)
        return "Artwork/\(filename)"
    }

    // MARK: - AVPlayer, AVAudioSession & Lifecycle Energy Optimization

    private func configurePlayerForAudioOnly() {
        player.allowsExternalPlayback = false
        player.automaticallyWaitsToMinimizeStalling = false
    }

    private func configureAudioSession() {
        guard !isAudioSessionConfigured else { return }
        audioSessionQueue.async { [weak self] in
            let configured: Bool
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
                configured = true
            } catch {
                // Audio session activation will be retried when playback begins.
                configured = false
            }
            guard configured else { return }
            Task { @MainActor [weak self] in
                self?.isAudioSessionConfigured = true
            }
        }
    }

    @discardableResult
    private func activateAudioSessionAsync() async -> Bool {
        let needsConfig = !isAudioSessionConfigured
        if !needsConfig && isAudioSessionActive {
            return true
        }
        let result: (configured: Bool, active: Bool) = await withCheckedContinuation { continuation in
            audioSessionQueue.async {
                let session = AVAudioSession.sharedInstance()
                var configured = !needsConfig
                if needsConfig {
                    do {
                        try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
                        configured = true
                    } catch {
                        configured = false
                    }
                }
                let active: Bool
                do {
                    try session.setActive(true)
                    active = true
                } catch {
                    active = false
                }
                continuation.resume(returning: (configured, active))
            }
        }
        if result.configured {
            isAudioSessionConfigured = true
        }
        isAudioSessionActive = result.active
        return result.active
    }

    private func deactivateAudioSessionIfIdle() {
        guard isAudioSessionActive, !isPlaying, !isLoading, !isCarPlayConnected else { return }
        isAudioSessionActive = false
        audioSessionQueue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// Computes the desired periodic time observer interval:
    /// - `nil` when app is in background or playback is not active (zero background CPU wakeups!)
    /// - `0.5s` when full-screen Now Playing scrubber is visible
    /// - `1.0s` when only the compact Mini Player progress bar is visible
    static func desiredObserverInterval(
        isAppInForeground: Bool,
        isPlaying: Bool,
        isPresentingNowPlaying: Bool
    ) -> TimeInterval? {
        guard isAppInForeground, isPlaying else { return nil }
        return isPresentingNowPlaying ? 0.5 : 1.0
    }

    private func updateTimeObserverState() {
        let desired = Self.desiredObserverInterval(
            isAppInForeground: isAppInForeground,
            isPlaying: isPlaying,
            isPresentingNowPlaying: isPresentingNowPlaying
        )

        guard desired != currentTimeObserverInterval else { return }

        removeTimeObserver()

        guard let intervalSeconds = desired else { return }

        let interval = CMTime(seconds: intervalSeconds, preferredTimescale: 600)
        currentTimeObserverInterval = intervalSeconds
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                let seconds = CMTimeGetSeconds(time)
                let dur = self.player.currentItem.map { CMTimeGetSeconds($0.duration) }
                self.applyObservedTimeline(seconds: seconds, duration: dur)
            }
        }
    }

    private func applyObservedTimeline(seconds: TimeInterval, duration dur: TimeInterval?) {
        let previousDuration = timeline.duration
        let holdRemaining = postSeekTarget != nil && CFAbsoluteTimeGetCurrent() < postSeekHoldDeadline
        if Self.shouldAcceptObservedTime(
            seconds,
            isSeekInFlight: isSeekInFlight,
            postSeekTarget: postSeekTarget,
            postSeekHoldRemaining: holdRemaining
        ) {
            if postSeekTarget != nil {
                postSeekTarget = nil
                postSeekHoldDeadline = 0
            }
            timeline.update(currentTime: seconds, duration: dur)
            if isPlaying {
                persistPlaybackState(force: false)
            }
        } else {
            timeline.update(currentTime: nil, duration: dur)
        }
        if abs(timeline.duration - previousDuration) >= 0.05 {
            syncNowPlaying()
        }
    }

    private func removeTimeObserver() {
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        currentTimeObserverInterval = nil
    }

    private func refreshTimelineSnapshot() {
        guard player.currentItem != nil else { return }
        let seconds = CMTimeGetSeconds(player.currentTime())
        let dur = player.currentItem.map { CMTimeGetSeconds($0.duration) }
        applyObservedTimeline(seconds: seconds, duration: dur)
    }

    private func observeItemEnd(_ item: AVPlayerItem) {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleCurrentItemDidPlayToEnd()
            }
        }
    }

    func handleCurrentItemDidPlayToEnd() {
        if sleepTimer.consumeStopOnTrackEnd() {
            pauseAtTrackEnd()
            return
        }
        if queue.advance(manual: false) != nil {
            startCurrentTrack()
        } else {
            pauseAtTrackEnd()
        }
    }

    private func pauseAtTrackEnd() {
        player.pause()
        status = .paused
        timeline.currentTime = 0
        player.seek(to: .zero)
        updateTimeObserverState()
        syncNowPlaying()
        persistPlaybackState(force: true)
        if !isAppInForeground {
            deactivateAudioSessionIfIdle()
        }
    }

    private func configureLifecycleNotifications() {
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.setAppInForeground(false)
            }
        }

        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.setAppInForeground(true)
            }
        }

        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshTimelineSnapshot()
                self.persistPlaybackState(force: true)
            }
        }

        willTerminateObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshTimelineSnapshot()
                self.persistPlaybackState(force: true)
            }
        }
    }

    /// Saves a tiny (~100-byte) playback snapshot to `UserDefaults`.
    /// When `force == false`, writes are throttled to at most once every 15s (and >= 5s delta)
    /// during active foreground playback so battery and I/O overhead remain negligible.
    func persistPlaybackState(force: Bool) {
        guard let track = currentTrack else {
            if lastPersistedState != nil {
                userDefaults.removeObject(forKey: Self.persistedPlaybackStateDefaultsKey)
                lastPersistedState = nil
            }
            return
        }

        let position = currentPlaybackPositionForPersistence()
        let duration = max(track.duration, timeline.duration.isFinite && timeline.duration > 0 ? timeline.duration : 0)
        let candidate = PersistedPlaybackState(
            trackID: track.id,
            position: position,
            duration: duration,
            isShuffleEnabled: queue.isShuffleEnabled,
            repeatMode: queue.repeatMode
        )

        let now = CFAbsoluteTimeGetCurrent()
        if let previous = lastPersistedState {
            let sameMetadata = previous.trackID == candidate.trackID
                && previous.isShuffleEnabled == candidate.isShuffleEnabled
                && previous.repeatMode == candidate.repeatMode
                && abs(previous.duration - candidate.duration) < 0.5
            let positionDelta = abs(previous.position - candidate.position)

            if force {
                if sameMetadata && positionDelta < 0.5 {
                    return
                }
            } else {
                let elapsedSinceLastSave = now - lastPersistedTimestamp
                if sameMetadata && (elapsedSinceLastSave < Self.periodicPersistMinInterval || positionDelta < Self.periodicPersistMinDelta) {
                    return
                }
            }
        }

        if let encoded = try? JSONEncoder().encode(candidate) {
            userDefaults.set(encoded, forKey: Self.persistedPlaybackStateDefaultsKey)
            lastPersistedState = candidate
            lastPersistedTimestamp = now
        }
    }

    private func currentPlaybackPositionForPersistence() -> TimeInterval {
        let isHoldingSeek = isSeekInFlight || (postSeekTarget != nil && CFAbsoluteTimeGetCurrent() < postSeekHoldDeadline)
        let rawPosition: TimeInterval
        if isHoldingSeek || player.currentItem == nil {
            rawPosition = timeline.currentTime
        } else {
            let elapsed = CMTimeGetSeconds(player.currentTime())
            rawPosition = (elapsed.isFinite && elapsed >= 0) ? elapsed : timeline.currentTime
        }
        return (rawPosition.isFinite && rawPosition > 0) ? rawPosition : 0
    }

    private func configureSystemNotifications() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
                return
            }
            let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)

            MainActor.assumeIsolated {
                guard let self else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    self.isAudioSessionActive = false
                    if self.isPlaying {
                        self.pause()
                    }
                case .ended:
                    if options.contains(.shouldResume) && self.wasPlayingBeforeInterruption {
                        self.resume()
                    }
                    self.wasPlayingBeforeInterruption = false
                @unknown default:
                    break
                }
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue),
                  reason == .oldDeviceUnavailable else {
                return
            }
            MainActor.assumeIsolated {
                self?.pause()
            }
        }
    }

    private func configureRemoteCommands() {
        nowPlaying.configureRemoteCommands(
            NowPlayingManager.Handlers(
                onPlay: { [weak self] in self?.resume() },
                onPause: { [weak self] in self?.pause() },
                onTogglePlayPause: { [weak self] in self?.togglePlayPause() },
                onNextTrack: { [weak self] in self?.nextTrack() },
                onPreviousTrack: { [weak self] in self?.previousTrack() },
                onSeek: { [weak self] time in self?.seek(to: time) }
            )
        )
    }

    private func syncNowPlaying() {
        let isHoldingSeek = isSeekInFlight || (postSeekTarget != nil && CFAbsoluteTimeGetCurrent() < postSeekHoldDeadline)
        let safeElapsed: TimeInterval
        if isHoldingSeek || player.currentItem == nil {
            safeElapsed = timeline.currentTime
        } else {
            let elapsed = CMTimeGetSeconds(player.currentTime())
            safeElapsed = (elapsed.isFinite && elapsed >= 0) ? elapsed : timeline.currentTime
        }
        nowPlaying.update(
            track: currentTrack,
            elapsedTime: safeElapsed,
            duration: timeline.duration,
            isPlaying: isPlaying
        )
    }

    enum PlayerError: LocalizedError {
        case fileMissing(String)
        case unsupportedSource(String)
        case driveUnavailable(String)

        var errorDescription: String? {
            switch self {
            case .fileMissing(let msg),
                 .unsupportedSource(let msg),
                 .driveUnavailable(let msg):
                return msg
            }
        }
    }
}

extension AudioPlayerService: SleepTimerPlaybackControlling {
    var isPlayingForSleepTimer: Bool {
        isPlaying
    }

    var playerVolumeForSleepTimer: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    func pauseForSleepTimer() {
        pause()
    }
}

