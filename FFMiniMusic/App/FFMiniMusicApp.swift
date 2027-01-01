import Foundation
import SwiftUI

@main
struct FFMiniMusicApp: App {
    @State private var libraryService: LocalMusicLibraryService
    @State private var googleAuthService: GoogleAuthService
    @State private var googleDriveService: GoogleDriveService
    @State private var audioPlayerService: AudioPlayerService
    @State private var musicShareService: MusicShareService

    init() {
        let container = AppContainer.shared
        _libraryService = State(initialValue: container.libraryService)
        _googleAuthService = State(initialValue: container.googleAuthService)
        _googleDriveService = State(initialValue: container.googleDriveService)
        _audioPlayerService = State(initialValue: container.audioPlayerService)
        _musicShareService = State(initialValue: container.musicShareService)
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environment(libraryService)
                .environment(googleAuthService)
                .environment(googleDriveService)
                .environment(audioPlayerService)
                .environment(audioPlayerService.sleepTimer)
                .environment(musicShareService)
                .onOpenURL { url in
                    if googleAuthService.handleOpenURL(url) {
                        return
                    }
                    _ = musicShareService.handleIncomingURL(url)
                }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL {
                        _ = musicShareService.handleIncomingURL(url)
                    }
                }
                .task {
                    await AppContainer.shared.restoreGoogleSignInIfNeeded()
                }
        }
    }
}
