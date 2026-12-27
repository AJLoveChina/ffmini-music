import CarPlay
import Observation
import UIKit

/// Isolated CarPlay scene delegate.
/// Uses the shared `AppContainer` without altering the existing iPhone SwiftUI flow.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var rootTemplate: CPListTemplate?
    private var controller: CarPlayPlaybackController?
    private var lastRenderedState: CarPlayPlaybackControlState?
    private var lastRenderedShuffleState: Bool?
    private var isConnected = false

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        self.isConnected = true

        let container = AppContainer.shared
        Task {
            await container.restoreGoogleSignInIfNeeded()
        }

        let playbackController = CarPlayPlaybackController(
            player: container.audioPlayerService,
            trackProvider: { container.combinedTracks() }
        )
        self.controller = playbackController

        let listTemplate = CPListTemplate(title: "FFMini Music", sections: [])
        listTemplate.emptyViewTitleVariants = ["No Music Yet"]
        listTemplate.emptyViewSubtitleVariants = [
            "Add local songs or Google Drive albums in FFMini Music on iPhone."
        ]
        self.rootTemplate = listTemplate

        configureNowPlayingTemplate(player: container.audioPlayerService)
        updateUI(force: true)

        interfaceController.setRootTemplate(listTemplate, animated: false, completion: nil)
        observeStateChanges()
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        isConnected = false
        self.interfaceController = nil
        self.rootTemplate = nil
        self.controller = nil
        self.lastRenderedState = nil
        self.lastRenderedShuffleState = nil
    }

    private func configureNowPlayingTemplate(player: AudioPlayerService) {
        let nowPlaying = CPNowPlayingTemplate.shared
        nowPlaying.isUpNextButtonEnabled = false
        nowPlaying.isAlbumArtistButtonEnabled = false
        updateNowPlayingButtons(player: player, force: true)
    }

    private func updateNowPlayingButtons(player: AudioPlayerService, force: Bool = false) {
        let isShuffleEnabled = player.queue.isShuffleEnabled
        guard force || lastRenderedShuffleState != isShuffleEnabled else { return }
        lastRenderedShuffleState = isShuffleEnabled

        let shuffleButton = CPNowPlayingShuffleButton { [weak self] _ in
            guard let self else { return }
            AppContainer.shared.audioPlayerService.toggleShuffle()
            self.updateUI(force: false)
        }
        shuffleButton.isSelected = isShuffleEnabled
        CPNowPlayingTemplate.shared.updateNowPlayingButtons([shuffleButton])
    }

    private func updateUI(force: Bool = false) {
        guard isConnected,
              let rootTemplate,
              let controller else {
            return
        }

        let container = AppContainer.shared
        updateNowPlayingButtons(player: container.audioPlayerService, force: force)

        let state = controller.controlState()
        guard force || state != lastRenderedState else { return }
        lastRenderedState = state

        guard state.hasTracks else {
            rootTemplate.updateSections([])
            return
        }

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 28, weight: .semibold)
        let icon = UIImage(systemName: state.systemImageName, withConfiguration: symbolConfig)?
            .withRenderingMode(.alwaysTemplate)

        let item = CPListItem(
            text: state.title,
            detailText: state.detailText,
            image: icon
        )
        item.isPlaying = state.isPlaying
        item.handler = { [weak self] _, completion in
            guard let self else {
                completion()
                return
            }
            self.controller?.handlePlayPauseTap()
            self.updateUI(force: false)
            completion()
        }

        rootTemplate.updateSections([CPListSection(items: [item])])
    }

    private func observeStateChanges() {
        guard isConnected else { return }
        let container = AppContainer.shared

        withObservationTracking {
            _ = container.audioPlayerService.status
            _ = container.audioPlayerService.currentTrack
            _ = container.audioPlayerService.queue.isShuffleEnabled
            _ = container.libraryService.catalogRevision
            _ = container.googleDriveService.driveAlbums
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isConnected else { return }
                self.updateUI(force: false)
                self.observeStateChanges()
            }
        }
    }
}
