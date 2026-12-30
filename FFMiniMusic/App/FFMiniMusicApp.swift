import SwiftUI

@main
struct FFMiniMusicApp: App {
    @State private var libraryService: LocalMusicLibraryService
    @State private var googleAuthService: GoogleAuthService
    @State private var googleDriveService: GoogleDriveService
    @State private var audioPlayerService: AudioPlayerService

    init() {
        let container = AppContainer.shared
        _libraryService = State(initialValue: container.libraryService)
        _googleAuthService = State(initialValue: container.googleAuthService)
        _googleDriveService = State(initialValue: container.googleDriveService)
        _audioPlayerService = State(initialValue: container.audioPlayerService)
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environment(libraryService)
                .environment(googleAuthService)
                .environment(googleDriveService)
                .environment(audioPlayerService)
                .environment(audioPlayerService.sleepTimer)
                .onOpenURL { url in
                    _ = googleAuthService.handleOpenURL(url)
                }
                .task {
                    await AppContainer.shared.restoreGoogleSignInIfNeeded()
                }
        }
    }
}
