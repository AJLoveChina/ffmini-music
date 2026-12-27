import SwiftUI

@main
struct FFMiniMusicApp: App {
    @State private var libraryService: LocalMusicLibraryService
    @State private var googleAuthService: GoogleAuthService
    @State private var googleDriveService: GoogleDriveService
    @State private var audioPlayerService: AudioPlayerService

    init() {
        let library = LocalMusicLibraryService()
        let auth = GoogleAuthService()
        let drive = GoogleDriveService(libraryService: library)
        let player = AudioPlayerService(driveResolver: drive) { updatedTrack in
            library.updateTrackMetadata(updatedTrack)
        }

        auth.onUserChanged = { user in
            drive.updateAuthorizer(from: user)
        }

        let initialTracks = LibraryTrackCatalog.combinedTracks(
            localTracks: library.tracks,
            driveAlbums: drive.driveAlbums,
            deletedTrackIDs: library.deletedTrackIDs,
            offlinePathProvider: { drive.offlineRelativePath(forFileID: $0) }
        )
        player.restoreLastPlaybackState(from: initialTracks)

        _libraryService = State(initialValue: library)
        _googleAuthService = State(initialValue: auth)
        _googleDriveService = State(initialValue: drive)
        _audioPlayerService = State(initialValue: player)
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
                    await googleAuthService.restorePreviousSignIn()
                }
        }
    }
}
