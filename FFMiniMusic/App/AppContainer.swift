import Foundation

/// Shared dependency container so both the phone SwiftUI scene (`FFMiniMusicApp`)
/// and the CarPlay scene (`CarPlaySceneDelegate`) operate on the exact same live
/// library, Google Drive, and audio playback services—including on cold CarPlay launch.
@MainActor
final class AppContainer {
    static let shared = AppContainer()

    let libraryService: LocalMusicLibraryService
    let googleAuthService: GoogleAuthService
    let googleDriveService: GoogleDriveService
    let audioPlayerService: AudioPlayerService

    private var hasRestoredGoogleSignIn = false

    private init() {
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

        self.libraryService = library
        self.googleAuthService = auth
        self.googleDriveService = drive
        self.audioPlayerService = player

        player.setFallbackTrackProvider { [weak self] in
            self?.combinedTracks() ?? []
        }
    }

    func combinedTracks() -> [Track] {
        LibraryTrackCatalog.combinedTracks(
            localTracks: libraryService.tracks,
            driveAlbums: googleDriveService.driveAlbums,
            deletedTrackIDs: libraryService.deletedTrackIDs,
            offlinePathProvider: { googleDriveService.offlineRelativePath(forFileID: $0) }
        )
    }

    func restoreGoogleSignInIfNeeded() async {
        guard !hasRestoredGoogleSignIn, !googleAuthService.isSignedIn else { return }
        hasRestoredGoogleSignIn = true
        await googleAuthService.restorePreviousSignIn()
    }
}
