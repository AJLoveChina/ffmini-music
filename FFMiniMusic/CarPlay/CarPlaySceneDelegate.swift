import CarPlay
import Observation
import UIKit

/// Minimal single-screen CarPlay scene delegate.
/// Presents `CPNowPlayingTemplate.shared` directly as the root template using the shared
/// `AppContainer.shared.audioPlayerService` without altering the iPhone SwiftUI flow.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    static let modeSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)

    private var interfaceController: CPInterfaceController?
    private var signInRestoreTask: Task<Void, Never>?
    private var connectionGeneration: UInt64 = 0
    private var lastRenderedShuffleState: Bool?
    private var isConnected = false

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        signInRestoreTask?.cancel()
        connectionGeneration &+= 1
        let generation = connectionGeneration

        self.interfaceController = interfaceController
        self.isConnected = true
        self.lastRenderedShuffleState = nil

        let container = AppContainer.shared
        signInRestoreTask = Task {
            await container.restoreGoogleSignInIfNeeded()
        }

        let nowPlaying = CPNowPlayingTemplate.shared
        nowPlaying.isUpNextButtonEnabled = false
        nowPlaying.isAlbumArtistButtonEnabled = false

        updatePlaybackModeButton(force: true)
        container.audioPlayerService.refreshNowPlayingInfo()

        observePlaybackModeChanges(generation: generation)

        interfaceController.setRootTemplate(nowPlaying, animated: false, completion: nil)
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        isConnected = false
        connectionGeneration &+= 1
        signInRestoreTask?.cancel()
        signInRestoreTask = nil
        self.interfaceController = nil
        self.lastRenderedShuffleState = nil
    }

    // MARK: - Playback Mode Button (List Loop / Shuffle)

    static func modeSymbolName(isShuffleEnabled: Bool) -> String {
        isShuffleEnabled ? "shuffle" : "repeat"
    }

    static func modeAccessibilityLabel(isShuffleEnabled: Bool) -> String {
        isShuffleEnabled ? "Shuffle" : "List Loop"
    }

    static func makeModeButton(
        isShuffleEnabled: Bool,
        onTap: @escaping @MainActor @Sendable () -> Void
    ) -> CPNowPlayingImageButton {
        let symbolName = modeSymbolName(isShuffleEnabled: isShuffleEnabled)
        let image = (UIImage(systemName: symbolName, withConfiguration: modeSymbolConfiguration) ?? UIImage())
            .withRenderingMode(.alwaysTemplate)

        let button = CPNowPlayingImageButton(image: image) { _ in
            Task { @MainActor in
                onTap()
            }
        }
        // Keep unselected in both List Loop and Shuffle modes so Shuffle shows no active highlight box.
        button.isSelected = false
        button.accessibilityLabel = modeAccessibilityLabel(isShuffleEnabled: isShuffleEnabled)
        return button
    }

    private func makeModeButton(for player: AudioPlayerService) -> CPNowPlayingImageButton {
        Self.makeModeButton(isShuffleEnabled: player.queue.isShuffleEnabled) { [weak self] in
            guard let self else { return }
            AppContainer.shared.audioPlayerService.toggleListLoopAndShuffle()
            self.updatePlaybackModeButton(force: true)
        }
    }

    private func updatePlaybackModeButton(force: Bool) {
        guard isConnected else { return }
        let player = AppContainer.shared.audioPlayerService
        let isShuffleEnabled = player.queue.isShuffleEnabled
        guard force || lastRenderedShuffleState != isShuffleEnabled else { return }
        lastRenderedShuffleState = isShuffleEnabled

        CPNowPlayingTemplate.shared.updateNowPlayingButtons([makeModeButton(for: player)])
    }

    private func observePlaybackModeChanges(generation: UInt64) {
        guard isConnected, connectionGeneration == generation else { return }
        let player = AppContainer.shared.audioPlayerService

        withObservationTracking {
            _ = player.queue.isShuffleEnabled
            _ = player.queue.playbackMode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isConnected, self.connectionGeneration == generation else { return }
                self.updatePlaybackModeButton(force: false)
                self.observePlaybackModeChanges(generation: generation)
            }
        }
    }
}
