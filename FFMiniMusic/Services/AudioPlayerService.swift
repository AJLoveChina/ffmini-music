import AVFoundation
import Foundation
import Observation

protocol DriveAudioResolving: AnyObject {
    @MainActor
    func resolvePlayableURL(
        for track: Track,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL
}

@MainActor
@Observable
final class AudioPlayerService {
    private(set) var queue = PlaybackQueue()
    private(set) var status: PlaybackStatus = .idle
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    var isPresentingNowPlaying: Bool = false

    var currentTrack: Track? { queue.currentTrack }
    var isPlaying: Bool { status.isPlaying }
    var isLoading: Bool { status.isLoading }

    var loadingProgress: Double? {
        if case .loading(let progress) = status { return progress }
        return nil
    }

    var errorMessage: String? {
        if case .failed(let message) = status { return message }
        return nil
    }

    private let player = AVPlayer()
    private let nowPlaying = NowPlayingManager()
    private weak var driveResolver: DriveAudioResolving?
    private var onTrackMetadataEnriched: ((Track) -> Void)?

    private var timeObserverToken: Any?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var loadTask: Task<Void, Never>?
    private var loadGeneration: UInt64 = 0
    private var wasPlayingBeforeInterruption = false

    init(
        driveResolver: DriveAudioResolving? = nil,
        onTrackMetadataEnriched: ((Track) -> Void)? = nil
    ) {
        self.driveResolver = driveResolver
        self.onTrackMetadataEnriched = onTrackMetadataEnriched

        configureAudioSession()
        configureTimeObserver()
        configureSystemNotifications()
        configureRemoteCommands()
    }

    func attachDriveResolver(_ resolver: DriveAudioResolving) {
        self.driveResolver = resolver
    }

    func setMetadataEnrichmentHandler(_ handler: @escaping (Track) -> Void) {
        self.onTrackMetadataEnriched = handler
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
                startCurrentTrack()
            }
        case .loading:
            break
        }
    }

    func pause() {
        player.pause()
        if currentTrack != nil {
            status = .paused
        }
        syncNowPlaying()
    }

    func resume() {
        guard currentTrack != nil else { return }
        activateAudioSession()
        player.play()
        status = .playing
        syncNowPlaying()
    }

    func nextTrack() {
        if queue.advance(manual: true) != nil {
            startCurrentTrack()
        } else {
            pause()
        }
    }

    func previousTrack() {
        if currentTime > 3.0 {
            seek(to: 0)
            return
        }
        if queue.retreat() != nil {
            startCurrentTrack()
        }
    }

    func seek(to time: TimeInterval) {
        let clamped = max(0, min(time, max(duration, 0)))
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.currentTime = clamped
                self.syncNowPlaying()
            }
        }
    }

    func toggleShuffle() {
        queue.toggleShuffle()
    }

    func cycleRepeatMode() {
        queue.repeatMode = queue.repeatMode.next()
    }

    // MARK: - Track Loading

    private func startCurrentTrack() {
        loadTask?.cancel()
        loadGeneration &+= 1
        let generation = loadGeneration
        player.pause()
        currentTime = 0

        guard let track = currentTrack else {
            status = .idle
            duration = 0
            syncNowPlaying()
            return
        }

        duration = track.duration
        status = .loading(progress: nil)
        syncNowPlaying()

        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let playableURL = try await self.resolveURL(for: track, generation: generation)
                try Task.checkCancellation()
                guard self.loadGeneration == generation, self.currentTrack?.id == track.id else { return }

                self.activateAudioSession()
                let item = AVPlayerItem(url: playableURL)
                self.observeItemEnd(item)
                self.player.replaceCurrentItem(with: item)
                self.player.play()
                self.status = .playing
                self.syncNowPlaying()

                await self.enrichMetadataIfNeeded(track: track, fileURL: playableURL)
                guard !Task.isCancelled, self.loadGeneration == generation else { return }
                self.syncNowPlaying()
            } catch is CancellationError {
                // Superseded by a newer track selection.
            } catch {
                guard !Task.isCancelled, self.loadGeneration == generation else { return }
                self.status = .failed(error.localizedDescription)
                self.syncNowPlaying()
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
        status = .loading(progress: clamped)
    }

    private func enrichMetadataIfNeeded(track: Track, fileURL: URL) async {
        guard track.source == .googleDrive || track.duration <= 0 else { return }
        let metadata = await AudioMetadataExtractor.extract(from: fileURL)

        var updated = track
        if metadata.duration > 0 {
            updated.duration = metadata.duration
            if currentTrack?.id == track.id {
                self.duration = metadata.duration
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
            if let relPath = try? Self.saveArtwork(artworkData, forTrackID: track.id) {
                updated.artworkRelativePath = relPath
            }
        }

        queue.updateTrack(updated)
        onTrackMetadataEnriched?(updated)
    }

    private static func saveArtwork(_ data: Data, forTrackID id: String) throws -> String {
        let dir = Track.documentsDirectory.appendingPathComponent("Artwork", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeID = id.replacingOccurrences(of: "/", with: "_")
        let filename = "\(safeID).jpg"
        let fileURL = dir.appendingPathComponent(filename)
        try data.write(to: fileURL, options: .atomic)
        return "Artwork/\(filename)"
    }

    // MARK: - AVAudioSession & Notifications

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
        } catch {
            // Audio session activation will be retried when playback begins.
        }
    }

    private func activateAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            // Ignore simulator-only activation failures if any.
        }
    }

    private func configureTimeObserver() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let seconds = CMTimeGetSeconds(time)
                if seconds.isFinite && seconds >= 0 {
                    self.currentTime = seconds
                }
                if let itemDuration = self.player.currentItem?.duration {
                    let dur = CMTimeGetSeconds(itemDuration)
                    if dur.isFinite && dur > 0 {
                        self.duration = dur
                    }
                }
            }
        }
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
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.queue.advance(manual: false) != nil {
                    self.startCurrentTrack()
                } else {
                    self.status = .paused
                    self.currentTime = 0
                    self.player.seek(to: .zero)
                    self.syncNowPlaying()
                }
            }
        }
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

            Task { @MainActor [weak self] in
                guard let self else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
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
            Task { @MainActor [weak self] in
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
        nowPlaying.update(
            track: currentTrack,
            elapsedTime: currentTime,
            duration: duration,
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
