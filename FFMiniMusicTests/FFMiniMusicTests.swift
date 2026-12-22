import XCTest
@testable import FFMiniMusic

final class FFMiniMusicTests: XCTestCase {

    // MARK: - AppConfig Tests

    func testPlaceholderGoogleClientIDIsRejected() {
        XCTAssertFalse(
            AppConfig.isValidGoogleConfiguration(
                clientID: "YOUR_IOS_CLIENT_ID.apps.googleusercontent.com",
                reversedClientID: "com.googleusercontent.apps.YOUR_IOS_CLIENT_ID"
            )
        )
        XCTAssertFalse(
            AppConfig.isValidGoogleConfiguration(
                clientID: "",
                reversedClientID: nil
            )
        )
    }

    func testValidGoogleClientIDAndMatchingReversedScheme() {
        let clientID = "1234567890-abc123def456.apps.googleusercontent.com"
        let reversed = "com.googleusercontent.apps.1234567890-abc123def456"

        XCTAssertEqual(AppConfig.reversedClientID(for: clientID), reversed)
        XCTAssertTrue(
            AppConfig.isValidGoogleConfiguration(
                clientID: clientID,
                reversedClientID: reversed
            )
        )
    }

    func testMismatchedReversedSchemeIsRejected() {
        let clientID = "1234567890-abc123def456.apps.googleusercontent.com"
        let wrongReversed = "com.googleusercontent.apps.999999999-wrong"

        XCTAssertFalse(
            AppConfig.isValidGoogleConfiguration(
                clientID: clientID,
                reversedClientID: wrongReversed
            )
        )
    }

    // MARK: - PlaybackQueue Tests

    func testPlaybackQueueAdvanceAndRepeatModes() {
        let tracks = [
            Track(id: "t1", title: "One", source: .localFile),
            Track(id: "t2", title: "Two", source: .localFile),
            Track(id: "t3", title: "Three", source: .localFile)
        ]

        var queue = PlaybackQueue()
        queue.setQueue(tracks, startingAt: "t1")
        XCTAssertEqual(queue.currentTrack?.id, "t1")

        XCTAssertEqual(queue.advance(manual: false)?.id, "t2")
        XCTAssertEqual(queue.advance(manual: false)?.id, "t3")
        XCTAssertNil(queue.advance(manual: false))

        queue.repeatMode = .all
        XCTAssertEqual(queue.advance(manual: false)?.id, "t1")

        queue.repeatMode = .one
        XCTAssertEqual(queue.advance(manual: false)?.id, "t1")
        XCTAssertEqual(queue.advance(manual: true)?.id, "t2")
    }

    func testPlaybackQueueShufflePreservesCurrentTrack() {
        let tracks = (1...10).map { Track(id: "t\($0)", title: "Track \($0)", source: .localFile) }
        var queue = PlaybackQueue()
        queue.setQueue(tracks, startingAt: "t5")

        queue.toggleShuffle()
        XCTAssertTrue(queue.isShuffleEnabled)
        XCTAssertEqual(queue.currentTrack?.id, "t5")
        XCTAssertEqual(queue.activeTracks.count, 10)

        queue.toggleShuffle()
        XCTAssertFalse(queue.isShuffleEnabled)
        XCTAssertEqual(queue.currentTrack?.id, "t5")
        XCTAssertEqual(queue.currentIndex, 4)
    }

    // MARK: - DriveQueryBuilder & DriveItem Tests

    func testDriveQueryEscaping() {
        let query = DriveQueryBuilder.audioSearchQuery(keyword: "Bob's \\ Mix")
        XCTAssertTrue(query.contains("name contains 'Bob\\'s \\\\ Mix'"))
        XCTAssertTrue(query.contains("trashed = false"))
    }

    func testDriveFolderQueryIncludesFoldersAndAudio() {
        let query = DriveQueryBuilder.folderListingQuery(folderID: "root")
        XCTAssertTrue(query.contains("'root' in parents"))
        XCTAssertTrue(query.contains(DriveItem.folderMimeType))
        XCTAssertTrue(query.contains("mimeType contains 'audio/'"))
    }

    func testDriveItemAudioInferenceAndTrackMapping() {
        let flacItem = DriveItem(
            id: "drive123",
            name: "01 - Sunrise.flac",
            mimeType: "application/octet-stream",
            size: 12_345_678,
            modifiedTime: nil,
            fileExtension: "flac"
        )
        XCTAssertFalse(flacItem.isFolder)
        XCTAssertTrue(flacItem.isAudio)
        XCTAssertEqual(flacItem.displayTitle, "01 - Sunrise")

        let track = flacItem.toTrack()
        XCTAssertEqual(track.id, "gdrive-drive123")
        XCTAssertEqual(track.source, .googleDrive)
        XCTAssertEqual(track.driveFileId, "drive123")
        XCTAssertEqual(track.fileExtension, "flac")
    }

    // MARK: - Track Formatting & Library Persistence Tests

    func testTrackFormatTime() {
        XCTAssertEqual(Track.formatTime(0), "0:00")
        XCTAssertEqual(Track.formatTime(65), "1:05")
        XCTAssertEqual(Track.formatTime(3661), "1:01:01")
    }

    @MainActor
    func testLocalMusicLibraryImportAndRemovePersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sampleAudio = tempDir.appendingPathComponent("Test Song.mp3")
        try Data([0x49, 0x44, 0x33, 0x03, 0x00]).write(to: sampleAudio)

        let library = LocalMusicLibraryService(baseDirectory: tempDir)
        let summary = await library.importFiles(from: [sampleAudio])

        XCTAssertEqual(summary.importedCount, 1)
        XCTAssertEqual(library.tracks.count, 1)
        let imported = try XCTUnwrap(library.tracks.first)
        XCTAssertEqual(imported.title, "Test Song")
        XCTAssertEqual(imported.source, .localFile)

        // Reload in a fresh service instance to verify JSON persistence.
        let reloadedLibrary = LocalMusicLibraryService(baseDirectory: tempDir)
        XCTAssertEqual(reloadedLibrary.tracks.count, 1)
        XCTAssertEqual(reloadedLibrary.tracks.first?.id, imported.id)

        reloadedLibrary.removeTrack(imported)
        XCTAssertTrue(reloadedLibrary.tracks.isEmpty)
    }
}
