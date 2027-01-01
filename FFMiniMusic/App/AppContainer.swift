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
    let musicShareService: MusicShareService

    private var restoreSignInTask: Task<Void, Never>?

    private init() {
        let library = LocalMusicLibraryService()
        let auth = GoogleAuthService()
        let drive = GoogleDriveService(libraryService: library)
        let share = MusicShareService(authService: auth, driveService: drive)
        let player = AudioPlayerService(driveResolver: drive) { updatedTrack in
            library.updateTrackMetadata(updatedTrack)
        }

        auth.onUserChanged = { user in
            drive.updateAuthorizer(from: user)
            share.handleUserChanged(email: user?.profile?.email)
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
        self.musicShareService = share

        drive.setEnsureSignedInHandler { [weak self] in
            await self?.restoreGoogleSignInIfNeeded()
        }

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
        guard !googleAuthService.isSignedIn else { return }
        if let existingTask = restoreSignInTask {
            await existingTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.googleAuthService.restorePreviousSignIn()
        }
        restoreSignInTask = task
        defer { restoreSignInTask = nil }
        await task.value
    }
}
