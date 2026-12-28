import Foundation
import Observation

enum SleepTimerOption: Int, CaseIterable, Identifiable, Sendable {
    case off = 0
    case tenMinutes = 10
    case twentyMinutes = 20
    case thirtyMinutes = 30
    case sixtyMinutes = 60
    case ninetyMinutes = 90

    var id: Int { rawValue }

    var minutes: Int? {
        self == .off ? nil : rawValue
    }

    var duration: TimeInterval? {
        minutes.map { TimeInterval($0) * 60 }
    }

    var title: String {
        switch self {
        case .off:
            return "Off"
        case .tenMinutes:
            return "10 minutes"
        case .twentyMinutes:
            return "20 minutes"
        case .thirtyMinutes:
            return "30 minutes"
        case .sixtyMinutes:
            return "60 minutes"
        case .ninetyMinutes:
            return "90 minutes"
        }
    }
}

@MainActor
protocol SleepTimerPlaybackControlling: AnyObject {
    var isPlayingForSleepTimer: Bool { get }
    var playerVolumeForSleepTimer: Float { get set }
    func pauseForSleepTimer()
}

/// Lightweight wrapper around `DispatchSourceTimer` on `.main` that fires reliably during
/// both foreground UI interactions and background audio playback, and cancels safely on deinit.
private final class RepeatingMainTimer {
    private var source: DispatchSourceTimer?

    init(
        interval: TimeInterval,
        leeway: DispatchTimeInterval = .milliseconds(100),
        handler: @escaping @MainActor @Sendable () -> Void
    ) {
        let safeInterval = max(0.01, interval)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + safeInterval,
            repeating: safeInterval,
            leeway: leeway
        )
        timer.setEventHandler {
            MainActor.assumeIsolated {
                handler()
            }
        }
        self.source = timer
        timer.resume()
    }

    func cancel() {
        guard let timer = source else { return }
        source = nil
        timer.setEventHandler(handler: nil)
        timer.cancel()
    }

    deinit {
        cancel()
    }
}

@MainActor
@Observable
final class SleepTimerManager {
    static let stopAfterTrackDefaultsKey = "sleepTimerStopAfterTrack"
    static let defaultFadeOutDuration: TimeInterval = 3.0
    static let defaultCountdownTickInterval: TimeInterval = 1.0
    static let defaultFadeStepInterval: TimeInterval = 0.05

    private(set) var selectedOption: SleepTimerOption = .off
    private(set) var endDate: Date?
    private(set) var remainingTime: TimeInterval = 0
    private(set) var pendingStopAfterCurrentTrack: Bool = false
    private(set) var isFadingOut: Bool = false

    var stopAfterCurrentTrack: Bool {
        didSet {
            guard oldValue != stopAfterCurrentTrack else { return }
            userDefaults.set(stopAfterCurrentTrack, forKey: Self.stopAfterTrackDefaultsKey)
        }
    }

    var isActive: Bool {
        endDate != nil || pendingStopAfterCurrentTrack || isFadingOut
    }

    var formattedRemainingTime: String {
        Self.formatRemainingTime(remainingTime)
    }

    /// Exposed for unit tests to confirm the lightweight 1-second timer only runs while `endDate != nil`.
    var isCountdownTimerRunning: Bool {
        countdownTimer != nil
    }

    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let fadeOutDuration: TimeInterval
    @ObservationIgnored private let countdownTickInterval: TimeInterval
    @ObservationIgnored private let fadeStepInterval: TimeInterval
    @ObservationIgnored private weak var playbackController: SleepTimerPlaybackControlling?
    @ObservationIgnored private var countdownTimer: RepeatingMainTimer?
    @ObservationIgnored private var fadeTimer: RepeatingMainTimer?
    @ObservationIgnored private var fadeStartDate: Date?
    @ObservationIgnored private var preFadeVolume: Float?

    init(
        userDefaults: UserDefaults = .standard,
        now: @escaping () -> Date = { Date() },
        fadeOutDuration: TimeInterval = SleepTimerManager.defaultFadeOutDuration,
        countdownTickInterval: TimeInterval = SleepTimerManager.defaultCountdownTickInterval,
        fadeStepInterval: TimeInterval = SleepTimerManager.defaultFadeStepInterval
    ) {
        self.userDefaults = userDefaults
        self.now = now
        self.fadeOutDuration = max(0, fadeOutDuration)
        self.countdownTickInterval = max(0.05, countdownTickInterval)
        self.fadeStepInterval = max(0.01, fadeStepInterval)
        self.stopAfterCurrentTrack = userDefaults.bool(forKey: Self.stopAfterTrackDefaultsKey)
    }

    func attachPlaybackController(_ controller: SleepTimerPlaybackControlling) {
        self.playbackController = controller
    }

    func select(_ option: SleepTimerOption) {
        guard let duration = option.duration else {
            cancel()
            return
        }

        cancelFadeOut(restoreVolume: true)
        pendingStopAfterCurrentTrack = false
        selectedOption = option
        endDate = now().addingTimeInterval(duration)
        remainingTime = duration
        startCountdownTimer()
    }

    func cancel() {
        stopCountdownTimer()
        cancelFadeOut(restoreVolume: true)
        resetTimerState()
    }

    /// Refreshes remaining time and evaluates expiration immediately (for example, on foreground return).
    func refreshRemainingTime() {
        if endDate != nil {
            evaluateTimer()
        } else if isFadingOut {
            stepFadeOut()
        }
    }

    /// Evaluates `now() >= endDate` and updates `remainingTime` using the target timestamp.
    func evaluateTimer() {
        guard let targetEndDate = endDate else {
            stopCountdownTimer()
            return
        }

        let remaining = targetEndDate.timeIntervalSince(now())
        if remaining > 0 {
            remainingTime = remaining
        } else {
            handleExpiration()
        }
    }

    /// Called by `AudioPlayerService` when `AVPlayerItemDidPlayToEndTime` fires, before advancing the queue.
    /// Returns `true` if playback should pause instead of advancing to the next track.
    func consumeStopOnTrackEnd() -> Bool {
        if pendingStopAfterCurrentTrack {
            resetTimerState()
            return true
        }
        if isFadingOut {
            cancelFadeOut(restoreVolume: true)
            resetTimerState()
            return true
        }
        return false
    }

    /// Called when playback is paused or interrupted externally so an in-progress fade-out
    /// never leaves `AVPlayer.volume` attenuated.
    func handleExternalPlaybackInterruption() {
        guard isFadingOut else { return }
        cancelFadeOut(restoreVolume: true)
        resetTimerState()
    }

    /// Steps the active 3-second volume fade-out based on elapsed wall-clock time.
    func stepFadeOut() {
        guard isFadingOut, let fadeStartDate else {
            stopFadeTimer()
            return
        }

        guard let controller = playbackController, controller.isPlayingForSleepTimer else {
            cancelFadeOut(restoreVolume: true)
            resetTimerState()
            return
        }

        let elapsed = now().timeIntervalSince(fadeStartDate)
        let progress = fadeOutDuration > 0 ? min(1.0, max(0.0, elapsed / fadeOutDuration)) : 1.0
        let baseVolume = preFadeVolume ?? 1.0
        controller.playerVolumeForSleepTimer = baseVolume * Float(1.0 - progress)

        if progress >= 1.0 {
            completeFadeOut()
        }
    }

    static func formatRemainingTime(_ interval: TimeInterval) -> String {
        guard interval.isFinite, interval > 0 else { return "00:00" }
        let totalSeconds = Int(ceil(interval))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    // MARK: - Private

    private func handleExpiration() {
        stopCountdownTimer()
        endDate = nil
        remainingTime = 0

        guard let controller = playbackController, controller.isPlayingForSleepTimer else {
            // Playback is already paused or inactive: clear timer state without altering volume.
            resetTimerState()
            return
        }

        if stopAfterCurrentTrack {
            pendingStopAfterCurrentTrack = true
            return
        }

        startFadeOut(controller: controller)
    }

    private func startFadeOut(controller: SleepTimerPlaybackControlling) {
        stopFadeTimer()
        let currentVolume = controller.playerVolumeForSleepTimer
        preFadeVolume = currentVolume > 0 ? currentVolume : 1.0
        fadeStartDate = now()
        isFadingOut = true

        if fadeOutDuration <= 0 {
            completeFadeOut()
            return
        }

        fadeTimer = RepeatingMainTimer(
            interval: fadeStepInterval,
            leeway: .milliseconds(10)
        ) { [weak self] in
            self?.stepFadeOut()
        }
    }

    private func completeFadeOut() {
        stopFadeTimer()
        let restoreVolume = preFadeVolume ?? 1.0
        isFadingOut = false
        preFadeVolume = nil
        fadeStartDate = nil
        resetTimerState()

        if let controller = playbackController {
            controller.playerVolumeForSleepTimer = 0.0
            controller.pauseForSleepTimer()
            controller.playerVolumeForSleepTimer = restoreVolume
        }
    }

    private func cancelFadeOut(restoreVolume: Bool) {
        let wasFading = isFadingOut
        let volumeToRestore = preFadeVolume
        stopFadeTimer()
        isFadingOut = false
        fadeStartDate = nil
        preFadeVolume = nil

        if restoreVolume, wasFading, let volumeToRestore {
            playbackController?.playerVolumeForSleepTimer = volumeToRestore
        }
    }

    private func resetTimerState() {
        selectedOption = .off
        endDate = nil
        remainingTime = 0
        pendingStopAfterCurrentTrack = false
    }

    private func startCountdownTimer() {
        stopCountdownTimer()
        countdownTimer = RepeatingMainTimer(
            interval: countdownTickInterval,
            leeway: .milliseconds(100)
        ) { [weak self] in
            self?.evaluateTimer()
        }
    }

    private func stopCountdownTimer() {
        countdownTimer?.cancel()
        countdownTimer = nil
    }

    private func stopFadeTimer() {
        fadeTimer?.cancel()
        fadeTimer = nil
    }
}
