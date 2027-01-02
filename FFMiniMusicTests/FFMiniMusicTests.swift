import CarPlay
import MediaPlayer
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
        queue.repeatMode = .off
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

    func testPlaybackModeCyclesThroughListShuffleAndSingleWithDistinctIcons() {
        let tracks = [
            Track(id: "t1", title: "One", source: .localFile),
            Track(id: "t2", title: "Two", source: .localFile),
            Track(id: "t3", title: "Three", source: .localFile)
        ]

        var queue = PlaybackQueue()
        queue.setQueue(tracks, startingAt: "t1")

        // Default is list order with repeat icon.
        XCTAssertEqual(queue.playbackMode, .list)
        XCTAssertEqual(PlaybackMode.list.systemImage, "repeat")
        XCTAssertFalse(queue.isShuffleEnabled)
        XCTAssertEqual(queue.repeatMode, .all)

        // Tap 1 -> Shuffle mode with shuffle icon.
        queue.cyclePlaybackMode()
        XCTAssertEqual(queue.playbackMode, .shuffle)
        XCTAssertEqual(PlaybackMode.shuffle.systemImage, "shuffle")
        XCTAssertTrue(queue.isShuffleEnabled)
        XCTAssertEqual(queue.currentTrack?.id, "t1")

        // Tap 2 -> Single Song mode with repeat.1 icon (auto-repeats current track, manual Next still advances).
        queue.cyclePlaybackMode()
        XCTAssertEqual(queue.playbackMode, .single)
        XCTAssertEqual(PlaybackMode.single.systemImage, "repeat.1")
        XCTAssertFalse(queue.isShuffleEnabled)
        XCTAssertEqual(queue.repeatMode, .one)
        XCTAssertEqual(queue.advance(manual: false)?.id, "t1")
        XCTAssertEqual(queue.advance(manual: true)?.id, "t2")

        // Tap 3 -> Back to List mode.
        queue.cyclePlaybackMode()
        XCTAssertEqual(queue.playbackMode, .list)
        XCTAssertFalse(queue.isShuffleEnabled)
        XCTAssertEqual(queue.repeatMode, .all)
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

    func testManualNextAlwaysAvailableInListAndShuffleModes() {
        let tracks = [
            Track(id: "t1", title: "One", source: .localFile),
            Track(id: "t2", title: "Two", source: .localFile),
            Track(id: "t3", title: "Three", source: .localFile)
        ]

        // List mode with repeat off: manual Next wraps cleanly from last track back to first.
        var listQueue = PlaybackQueue()
        listQueue.repeatMode = .off
        listQueue.setQueue(tracks, startingAt: "t3")
        XCTAssertEqual(listQueue.advance(manual: true)?.id, "t1")

        // Shuffle mode with repeat off: manual Next at end reshuffles and never returns nil or repeats the last song.
        var shuffleQueue = PlaybackQueue()
        shuffleQueue.repeatMode = .off
        shuffleQueue.isShuffleEnabled = true
        shuffleQueue.setQueue(tracks, startingAt: "t1")
        _ = shuffleQueue.selectTrack(at: tracks.count - 1)
        let lastIDBeforeWrap = shuffleQueue.currentTrack?.id
        let nextTrack = shuffleQueue.advance(manual: true)
        XCTAssertNotNil(nextTrack)
        XCTAssertNotEqual(nextTrack?.id, lastIDBeforeWrap)
        XCTAssertEqual(Set(shuffleQueue.activeTracks.map(\.id)), Set(tracks.map(\.id)))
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

    // MARK: - CJK Encoding & ID3 Tag Tests

    func testCJKMojibakeRepairForUTF8AndGBK() throws {
        // UTF-8 bytes misread as ISO-8859-1
        let utf8Bytes = Data("中文歌曲".utf8)
        let utf8Mojibake = try XCTUnwrap(String(data: utf8Bytes, encoding: .isoLatin1))
        XCTAssertEqual(CJKTextDecoder.repairMojibakeIfNeeded(utf8Mojibake), "中文歌曲")

        // GBK / GB18030 bytes for "周杰伦" (D6 DC BD DC C2 D7) and "晴天" (C7 E7 CC EC) misread as ISO-8859-1
        let gbkArtist = Data([0xD6, 0xDC, 0xBD, 0xDC, 0xC2, 0xD7])
        let gbkTitle = Data([0xC7, 0xE7, 0xCC, 0xEC])
        let artistMojibake = try XCTUnwrap(String(data: gbkArtist, encoding: .isoLatin1))
        let titleMojibake = try XCTUnwrap(String(data: gbkTitle, encoding: .isoLatin1))

        let repaired = CJKTextDecoder.repairConsistentGroup(
            [titleMojibake, artistMojibake, nil],
            preferredLanguages: ["en-US"]
        )
        XCTAssertEqual(repaired[0], "晴天")
        XCTAssertEqual(repaired[1], "周杰伦")
    }

    func testCJKMojibakeRepairForJapaneseShiftJIS() throws {
        // Shift-JIS bytes for "さくら" (82 B3 82 AD 82 E7)
        let sjisBytes = Data([0x82, 0xB3, 0x82, 0xAD, 0x82, 0xE7])
        let mojibake = try XCTUnwrap(String(data: sjisBytes, encoding: .isoLatin1))
        XCTAssertEqual(
            CJKTextDecoder.repairMojibakeIfNeeded(mojibake, preferredLanguages: ["en-US"]),
            "さくら"
        )
    }

    func testWesternEuropeanLatin1TitlesArePreserved() {
        XCTAssertEqual(CJKTextDecoder.repairMojibakeIfNeeded("Café"), "Café")
        XCTAssertEqual(CJKTextDecoder.repairMojibakeIfNeeded("Björk"), "Björk")
        XCTAssertEqual(CJKTextDecoder.repairMojibakeIfNeeded("Champs-Élysées"), "Champs-Élysées")
        XCTAssertEqual(CJKTextDecoder.repairMojibakeIfNeeded("Über"), "Über")
        XCTAssertEqual(CJKTextDecoder.repairMojibakeIfNeeded("Already 中文"), "Already 中文")
    }

    func testRawID3v23GBKExtraction() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-id3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Build a minimal ID3v2.3 file with GBK bytes stored inside ISO-8859-1 (0x00) TIT2 and TPE1 frames.
        let titleBytes: [UInt8] = [0x00, 0xC7, 0xE7, 0xCC, 0xEC] // 0x00 + "晴天" in GBK
        let artistBytes: [UInt8] = [0x00, 0xD6, 0xDC, 0xBD, 0xDC, 0xC2, 0xD7] // 0x00 + "周杰伦" in GBK

        func makeV23Frame(id: String, payload: [UInt8]) -> [UInt8] {
            let size = payload.count
            return Array(id.utf8)
                + [UInt8((size >> 24) & 0xFF), UInt8((size >> 16) & 0xFF), UInt8((size >> 8) & 0xFF), UInt8(size & 0xFF)]
                + [0x00, 0x00]
                + payload
        }

        let frames = makeV23Frame(id: "TIT2", payload: titleBytes)
            + makeV23Frame(id: "TPE1", payload: artistBytes)
        let tagSize = frames.count
        let header: [UInt8] = [
            0x49, 0x44, 0x33, // "ID3"
            0x03, 0x00,       // v2.3.0
            0x00,             // flags
            UInt8((tagSize >> 21) & 0x7F),
            UInt8((tagSize >> 14) & 0x7F),
            UInt8((tagSize >> 7) & 0x7F),
            UInt8(tagSize & 0x7F)
        ]

        let mp3URL = tempDir.appendingPathComponent("gbk-sample.mp3")
        try Data(header + frames).write(to: mp3URL)

        let extracted = await AudioMetadataExtractor.extract(from: mp3URL)
        XCTAssertEqual(extracted.title, "晴天")
        XCTAssertEqual(extracted.artist, "周杰伦")
    }

    // MARK: - Drive REST Response Decoding Tests

    func testDriveFileListResponseDecodingWithStringSizeAndCJK() throws {
        let json = """
        {
          "nextPageToken": "page-2",
          "files": [
            {
              "id": "folder1",
              "name": "华语经典",
              "mimeType": "application/vnd.google-apps.folder"
            },
            {
              "id": "audio1",
              "name": "01 - 晴天.flac",
              "mimeType": "audio/flac",
              "size": "34567890",
              "modifiedTime": "2026-10-15T08:30:00.123Z",
              "fileExtension": "flac"
            },
            {
              "id": "doc1",
              "name": "notes.txt",
              "mimeType": "text/plain",
              "size": "120"
            }
          ]
        }
        """

        let response = try JSONDecoder().decode(DriveFileListResponse.self, from: Data(json.utf8))
        XCTAssertEqual(response.nextPageToken, "page-2")

        let items = response.toDriveItems(includeFolders: true)
        XCTAssertEqual(items.count, 2)
        XCTAssertTrue(items[0].isFolder)
        XCTAssertEqual(items[0].displayTitle, "华语经典")
        XCTAssertTrue(items[1].isAudio)
        XCTAssertEqual(items[1].displayTitle, "01 - 晴天")
        XCTAssertEqual(items[1].size, 34_567_890)
        XCTAssertNotNil(items[1].modifiedTime)
    }

    func testAppConfigCaseInsensitiveSchemeMatching() {
        let config = AppConfig(
            googleClientID: "123456-AbC.apps.googleusercontent.com",
            googleReversedClientID: "com.googleusercontent.apps.123456-abc",
            registeredURLSchemes: ["com.googleusercontent.apps.123456-abc"]
        )
        XCTAssertTrue(config.isGoogleSignInConfigured)
        XCTAssertTrue(config.hasRegisteredCallbackURLScheme)
    }

    // MARK: - MiniPlayerScrubMath Tests

    func testMiniPlayerDirectScrubbingClampsToBounds() {
        XCTAssertEqual(MiniPlayerScrubMath.directSeekTime(locationX: -20, width: 200, duration: 100), 0, accuracy: 0.001)
        XCTAssertEqual(MiniPlayerScrubMath.directSeekTime(locationX: 100, width: 200, duration: 100), 50, accuracy: 0.001)
        XCTAssertEqual(MiniPlayerScrubMath.directSeekTime(locationX: 250, width: 200, duration: 100), 100, accuracy: 0.001)
        XCTAssertEqual(MiniPlayerScrubMath.directSeekTime(locationX: 50, width: 0, duration: 100), 0, accuracy: 0.001)
    }

    func testMiniPlayerRelativeScrubbingLeftAndRight() {
        XCTAssertEqual(
            MiniPlayerScrubMath.relativeSeekTime(startTime: 60, translationX: 50, width: 200, duration: 200),
            110,
            accuracy: 0.001
        )
        XCTAssertEqual(
            MiniPlayerScrubMath.relativeSeekTime(startTime: 60, translationX: -50, width: 200, duration: 200),
            10,
            accuracy: 0.001
        )
        XCTAssertEqual(
            MiniPlayerScrubMath.relativeSeekTime(startTime: 10, translationX: -100, width: 200, duration: 200),
            0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            MiniPlayerScrubMath.relativeSeekTime(startTime: 180, translationX: 100, width: 200, duration: 200),
            200,
            accuracy: 0.001
        )
    }

    // MARK: - Albums & Scoped Drive Queries Tests

    func testLocalAlbumGroupingSeparatesLocalAndExcludesDrive() {
        let tracks = [
            Track(id: "1", title: "B Song", artist: "Alice", album: "Sunset", duration: 120, source: .localFile),
            Track(id: "2", title: "A Song", artist: "Alice", album: "Sunset", duration: 180, source: .appleMusic),
            Track(id: "3", title: "Loose Track", artist: "", album: "", duration: 90, source: .localFile),
            Track(id: "4", title: "Drive Offline", artist: "Drive", album: "Cloud Mix", duration: 200, source: .googleDrive)
        ]

        let albums = LocalAlbum.grouped(from: tracks)
        XCTAssertEqual(albums.count, 2)
        XCTAssertEqual(albums[0].name, "Sunset")
        XCTAssertEqual(albums[0].artist, "Alice")
        XCTAssertEqual(albums[0].tracks.map(\.title), ["A Song", "B Song"])
        XCTAssertEqual(albums[0].totalDuration, 300, accuracy: 0.001)

        XCTAssertEqual(albums[1].name, "Local Phone Music")
        XCTAssertEqual(albums[1].tracks.count, 1)
    }

    func testScopedDriveQueriesFilterFoldersAndAudioSeparately() {
        let foldersQuery = DriveQueryBuilder.foldersOnlyQuery(folderID: "folder-1")
        XCTAssertTrue(foldersQuery.contains("'folder-1' in parents"))
        XCTAssertTrue(foldersQuery.contains("mimeType = '\(DriveItem.folderMimeType)'"))
        XCTAssertFalse(foldersQuery.contains("audio/"))

        let audioQuery = DriveQueryBuilder.audioFilesOnlyQuery(folderID: "folder-1")
        XCTAssertTrue(audioQuery.contains("'folder-1' in parents"))
        XCTAssertTrue(audioQuery.contains("mimeType contains 'audio/'"))
        XCTAssertFalse(audioQuery.contains(DriveItem.folderMimeType))
    }

    @MainActor
    func testDriveAlbumPersistenceUpdateAndRemove() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-drive-albums-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = GoogleDriveService(cacheDirectory: tempDir.appendingPathComponent("cache"), documentsDirectory: tempDir)
        let song = DriveItem(
            id: "file-1",
            name: "01 Track.mp3",
            mimeType: "audio/mpeg",
            size: 4_000_000,
            modifiedTime: nil,
            fileExtension: "mp3"
        )
        let album = DriveAlbum(
            id: "folder-abc",
            name: "Road Trip",
            items: [song],
            dateAdded: Date(),
            lastRefreshed: Date()
        )

        service.saveDriveAlbum(album)
        XCTAssertEqual(service.driveAlbums.count, 1)
        XCTAssertEqual(service.driveAlbums.first?.name, "Road Trip")

        let tracks = album.toTracks { _ in nil }
        XCTAssertEqual(tracks.first?.album, "Road Trip")

        // Reload in a fresh service instance to verify JSON persistence.
        let reloaded = GoogleDriveService(cacheDirectory: tempDir.appendingPathComponent("cache"), documentsDirectory: tempDir)
        XCTAssertEqual(reloaded.driveAlbums.count, 1)
        XCTAssertEqual(reloaded.driveAlbums.first?.id, "folder-abc")
        XCTAssertEqual(reloaded.driveAlbums.first?.items.count, 1)

        reloaded.removeDriveAlbum(id: "folder-abc")
        XCTAssertTrue(reloaded.driveAlbums.isEmpty)

        let afterRemove = GoogleDriveService(cacheDirectory: tempDir.appendingPathComponent("cache"), documentsDirectory: tempDir)
        XCTAssertTrue(afterRemove.driveAlbums.isEmpty)
    }

    // MARK: - AudioPlayerService Google Drive Loading State Tests

    @MainActor
    func testGoogleDrivePlaybackDoesNotStayLoadingAfterTrailingProgressCallback() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-drive-play-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let audioURL = tempDir.appendingPathComponent("cloud-song.mp3")
        try Data([0x49, 0x44, 0x33, 0x03, 0x00]).write(to: audioURL)

        let resolver = MockDriveAudioResolver { _, progress in
            progress(0.5)
            // Simulate a trailing 100% progress callback fired immediately before returning
            // as well as a late background KVO callback arriving after playback begins.
            progress(1.0)
            Task.detached {
                try? await Task.sleep(nanoseconds: 20_000_000)
                progress(0.95)
            }
            return audioURL
        }

        let player = AudioPlayerService(driveResolver: resolver)
        defer { player.pause() }

        let track = Track(
            id: "gdrive-file-1",
            title: "Cloud Song",
            source: .googleDrive,
            driveFileId: "file-1",
            fileExtension: "mp3"
        )

        player.play(track: track, in: [track])

        // Allow loadTask and any queued progress tasks (including the delayed one) to drain.
        for _ in 0..<40 where !player.isPlaying {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await Task.sleep(nanoseconds: 60_000_000)
        await Task.yield()

        XCTAssertEqual(player.status, .playing)
        XCTAssertTrue(player.isPlaying)
        XCTAssertFalse(player.isLoading)
        XCTAssertNil(player.loadingProgress)

        // Confirm play/pause button works instead of being stuck in .loading.
        player.togglePlayPause()
        XCTAssertEqual(player.status, .paused)
        XCTAssertFalse(player.isLoading)
    }

    @MainActor
    func testSwitchingDriveTracksIgnoresStaleProgressAndCancellationError() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-drive-switch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let audioURL2 = tempDir.appendingPathComponent("cloud-song-2.mp3")
        try Data([0x49, 0x44, 0x33, 0x03, 0x00]).write(to: audioURL2)

        let resolver = MockDriveAudioResolver { track, progress in
            if track.driveFileId == "file-1" {
                progress(0.3)
                try? await Task.sleep(nanoseconds: 40_000_000)
                progress(0.6)
                throw URLError(.cancelled)
            }
            progress(1.0)
            return audioURL2
        }

        let player = AudioPlayerService(driveResolver: resolver)
        defer { player.pause() }

        let track1 = Track(
            id: "gdrive-file-1",
            title: "Cloud Song 1",
            source: .googleDrive,
            driveFileId: "file-1",
            fileExtension: "mp3"
        )
        let track2 = Track(
            id: "gdrive-file-2",
            title: "Cloud Song 2",
            source: .googleDrive,
            driveFileId: "file-2",
            fileExtension: "mp3"
        )

        player.play(track: track1, in: [track1, track2])
        await Task.yield()
        player.play(track: track2, in: [track1, track2])

        for _ in 0..<40 where !player.isPlaying {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await Task.sleep(nanoseconds: 80_000_000)
        await Task.yield()

        XCTAssertEqual(player.currentTrack?.id, track2.id)
        XCTAssertEqual(player.status, .playing)
        XCTAssertFalse(player.isLoading)
        XCTAssertNil(player.errorMessage)
    }

    // MARK: - Unified Library Track Catalog Tests

    func testLibraryTrackCatalogCombinesLocalAndUndownloadedDriveTracksWithoutDuplicates() {
        let newerDate = Date(timeIntervalSince1970: 1_750_000_200)
        let middleDate = Date(timeIntervalSince1970: 1_750_000_100)
        let localTrack = Track(
            id: "local-1",
            title: "Phone Song",
            artist: "Local Artist",
            album: "Phone Album",
            duration: 210,
            source: .localFile,
            localRelativePath: "LocalMusic/local-1.mp3",
            dateAdded: newerDate
        )
        let offlineDriveTrack = Track(
            id: "gdrive-file-1",
            title: "Downloaded Cloud Song",
            artist: "Tagged Artist",
            album: "",
            duration: 185,
            source: .googleDrive,
            localRelativePath: "DriveOffline/file-1.mp3",
            driveFileId: "file-1",
            fileExtension: "mp3",
            dateAdded: middleDate
        )

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let driveItemDownloaded = DriveItem(
            id: "file-1",
            name: "01 Downloaded Cloud Song.mp3",
            mimeType: "audio/mpeg",
            size: 5_000_000,
            modifiedTime: fixedDate,
            fileExtension: "mp3"
        )
        let driveItemCloudOnly = DriveItem(
            id: "file-2",
            name: "02 Stream Only Song.flac",
            mimeType: "audio/flac",
            size: 28_000_000,
            modifiedTime: fixedDate,
            fileExtension: "flac"
        )

        let album1 = DriveAlbum(
            id: "folder-1",
            name: "Cloud Favorites",
            items: [driveItemDownloaded, driveItemCloudOnly],
            dateAdded: fixedDate,
            lastRefreshed: fixedDate
        )
        let album2 = DriveAlbum(
            id: "folder-2",
            name: "Duplicate Folder",
            items: [driveItemCloudOnly],
            dateAdded: fixedDate,
            lastRefreshed: fixedDate
        )

        let combined = LibraryTrackCatalog.combinedTracks(
            localTracks: [localTrack, offlineDriveTrack],
            driveAlbums: [album1, album2],
            offlinePathProvider: { $0 == "file-1" ? "DriveOffline/file-1.mp3" : nil }
        )

        XCTAssertEqual(combined.count, 3)
        XCTAssertEqual(combined.map(\.id), ["local-1", "gdrive-file-1", "gdrive-file-2"])

        // Offline Drive track preserves extracted metadata and inherits album name when empty.
        XCTAssertEqual(combined[1].artist, "Tagged Artist")
        XCTAssertEqual(combined[1].duration, 185)
        XCTAssertEqual(combined[1].album, "Cloud Favorites")
        XCTAssertEqual(combined[1].localRelativePath, "DriveOffline/file-1.mp3")

        // Undownloaded cloud Drive track is listed with its Drive album name and nil local path.
        XCTAssertEqual(combined[2].title, "02 Stream Only Song")
        XCTAssertEqual(combined[2].album, "Cloud Favorites")
        XCTAssertEqual(combined[2].source, .googleDrive)
        XCTAssertEqual(combined[2].driveFileId, "file-2")
        XCTAssertNil(combined[2].localRelativePath)
        XCTAssertEqual(combined[2].dateAdded, fixedDate)
    }

    // MARK: - Playback Energy & Timeline Optimization Tests

    @MainActor
    func testDesiredTimeObserverIntervalSuspendsInBackgroundAndWhenPaused() {
        XCTAssertNil(
            AudioPlayerService.desiredObserverInterval(
                isAppInForeground: false,
                isPlaying: true,
                isPresentingNowPlaying: false
            )
        )
        XCTAssertNil(
            AudioPlayerService.desiredObserverInterval(
                isAppInForeground: false,
                isPlaying: true,
                isPresentingNowPlaying: true
            )
        )
        XCTAssertNil(
            AudioPlayerService.desiredObserverInterval(
                isAppInForeground: true,
                isPlaying: false,
                isPresentingNowPlaying: true
            )
        )
        XCTAssertEqual(
            AudioPlayerService.desiredObserverInterval(
                isAppInForeground: true,
                isPlaying: true,
                isPresentingNowPlaying: false
            ),
            1.0
        )
        XCTAssertEqual(
            AudioPlayerService.desiredObserverInterval(
                isAppInForeground: true,
                isPlaying: true,
                isPresentingNowPlaying: true
            ),
            0.5
        )
    }

    @MainActor
    func testPlaybackTimelineIgnoresNoOpTinyDeltas() {
        let timeline = PlaybackTimeline()
        timeline.update(currentTime: 10.0, duration: 240.0)
        XCTAssertEqual(timeline.currentTime, 10.0, accuracy: 0.001)
        XCTAssertEqual(timeline.duration, 240.0, accuracy: 0.001)

        timeline.update(currentTime: 10.04, duration: 240.01)
        XCTAssertEqual(timeline.currentTime, 10.0, accuracy: 0.001)
        XCTAssertEqual(timeline.duration, 240.0, accuracy: 0.001)

        timeline.update(currentTime: 11.0, duration: 245.0)
        XCTAssertEqual(timeline.currentTime, 11.0, accuracy: 0.001)
        XCTAssertEqual(timeline.duration, 245.0, accuracy: 0.001)
    }

    // MARK: - Deleted Album & Google Drive Delete Tests

    @MainActor
    func testLocalTrackSoftDeleteRestoreAndPermanentDeletePersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-deleted-local-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sampleAudio = tempDir.appendingPathComponent("Soft Delete Song.mp3")
        try Data([0x49, 0x44, 0x33, 0x03, 0x00]).write(to: sampleAudio)

        let library = LocalMusicLibraryService(baseDirectory: tempDir)
        let summary = await library.importFiles(from: [sampleAudio])
        XCTAssertEqual(summary.importedCount, 1)
        let imported = try XCTUnwrap(library.tracks.first)
        let localFileURL = try XCTUnwrap(imported.localRelativePath.map { tempDir.appendingPathComponent($0) })
        XCTAssertTrue(FileManager.default.fileExists(atPath: localFileURL.path))

        // Soft delete moves track to Deleted album while keeping local audio file on disk.
        library.moveToDeleted(imported)
        XCTAssertTrue(library.tracks.isEmpty)
        XCTAssertEqual(library.deletedTracks.count, 1)
        XCTAssertTrue(library.isTrackDeleted(id: imported.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: localFileURL.path))

        // Persistence across reload.
        let reloaded = LocalMusicLibraryService(baseDirectory: tempDir)
        XCTAssertTrue(reloaded.tracks.isEmpty)
        XCTAssertEqual(reloaded.deletedTracks.count, 1)
        XCTAssertEqual(reloaded.deletedTracks.first?.id, imported.id)

        // Restore returns track to active library.
        reloaded.restoreDeletedTrack(id: imported.id)
        XCTAssertEqual(reloaded.tracks.count, 1)
        XCTAssertTrue(reloaded.deletedTracks.isEmpty)
        XCTAssertFalse(reloaded.isTrackDeleted(id: imported.id))

        // Permanent delete removes both the record and the local file on disk.
        reloaded.moveToDeleted(imported)
        reloaded.permanentlyRemoveDeletedTrack(id: imported.id)
        XCTAssertTrue(reloaded.deletedTracks.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: localFileURL.path))
    }

    @MainActor
    func testGoogleDriveSoftDeleteHidesFromLibraryAndAlbumWithoutRemovingDriveItem() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-deleted-drive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let library = LocalMusicLibraryService(baseDirectory: tempDir)
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

        let item1 = DriveItem(
            id: "file-1",
            name: "01 Keep Me.mp3",
            mimeType: "audio/mpeg",
            size: 3_000_000,
            modifiedTime: fixedDate,
            fileExtension: "mp3"
        )
        let item2 = DriveItem(
            id: "file-2",
            name: "02 Delete Me.mp3",
            mimeType: "audio/mpeg",
            size: 4_000_000,
            modifiedTime: fixedDate,
            fileExtension: "mp3"
        )
        let album = DriveAlbum(
            id: "folder-1",
            name: "Cloud Album",
            items: [item1, item2],
            dateAdded: fixedDate,
            lastRefreshed: fixedDate
        )

        let track2 = item2.toTrack(albumName: album.name, dateAdded: fixedDate)
        library.moveToDeleted(track2, driveItem: item2, sourceDriveAlbumID: album.id)

        XCTAssertTrue(library.isDriveFileDeleted("file-2"))
        XCTAssertEqual(album.activeTrackCount(excludingDriveFileIDs: library.deletedDriveFileIDs), 1)
        XCTAssertEqual(album.activeItems(excludingDriveFileIDs: library.deletedDriveFileIDs).map(\.id), ["file-1"])

        let combined = LibraryTrackCatalog.combinedTracks(
            localTracks: library.tracks,
            driveAlbums: [album],
            deletedTrackIDs: library.deletedTrackIDs,
            offlinePathProvider: { _ in nil }
        )
        XCTAssertEqual(combined.map(\.id), ["gdrive-file-1"])

        // Restoring a cloud-only Drive track un-hides it without adding a bogus local track entry.
        library.restoreDeletedTrack(id: track2.id)
        XCTAssertFalse(library.isDriveFileDeleted("file-2"))
        XCTAssertTrue(library.tracks.isEmpty)
        let combinedAfterRestore = LibraryTrackCatalog.combinedTracks(
            localTracks: library.tracks,
            driveAlbums: [album],
            deletedTrackIDs: library.deletedTrackIDs,
            offlinePathProvider: { _ in nil }
        )
        XCTAssertEqual(combinedAfterRestore.map(\.id), ["gdrive-file-1", "gdrive-file-2"])
    }

    @MainActor
    func testRemoveDriveFilesLocallyCleansUpCacheOfflineAndAlbumWithoutNetworkCalls() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-drive-local-remove-\(UUID().uuidString)", isDirectory: true)
        let cacheDir = tempDir.appendingPathComponent("cache", isDirectory: true)
        let offlineDir = tempDir.appendingPathComponent("DriveOffline", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: offlineDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDriveURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        var networkRequestsMade = 0
        MockDriveURLProtocol.handler = { request in
            networkRequestsMade += 1
            XCTFail("Local Drive removal must never send network requests to Google Drive: \(request.url?.absoluteString ?? "")")
            let url = try XCTUnwrap(request.url)
            return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { MockDriveURLProtocol.handler = nil }

        let service = GoogleDriveService(
            cacheDirectory: cacheDir,
            documentsDirectory: tempDir,
            session: mockSession,
            accessTokenProvider: { "mock-access-token" }
        )

        let items = [
            DriveItem(id: "file-remove", name: "remove.mp3", mimeType: "audio/mpeg", size: 100, modifiedTime: nil, fileExtension: "mp3"),
            DriveItem(id: "file-keep", name: "keep.mp3", mimeType: "audio/mpeg", size: 100, modifiedTime: nil, fileExtension: "mp3")
        ]
        service.saveDriveAlbum(DriveAlbum(
            id: "folder-1",
            name: "Mix",
            items: items,
            dateAdded: Date(),
            lastRefreshed: Date()
        ))

        let removeCache = cacheDir.appendingPathComponent("file-remove.mp3")
        let removeOffline = offlineDir.appendingPathComponent("file-remove.mp3")
        let keepCache = cacheDir.appendingPathComponent("file-keep.mp3")
        try Data([0x01]).write(to: removeCache)
        try Data([0x02]).write(to: removeOffline)
        try Data([0x03]).write(to: keepCache)
        service.refreshStorageIndexes()
        XCTAssertTrue(service.isCached(fileId: "file-remove"))
        XCTAssertTrue(service.isDownloadedOffline(fileId: "file-remove"))

        service.removeDriveFilesLocally(Set(["file-remove"]))

        XCTAssertEqual(networkRequestsMade, 0)
        XCTAssertEqual(service.driveAlbums.first?.items.map(\.id), ["file-keep"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: removeCache.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: removeOffline.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: keepCache.path))
        XCTAssertFalse(service.isCached(fileId: "file-remove"))
        XCTAssertFalse(service.isDownloadedOffline(fileId: "file-remove"))
        XCTAssertTrue(service.isCached(fileId: "file-keep"))
    }

    func testPlaybackQueueRemoveTracksAdjustsIndexAndAdvancesWhenCurrentRemoved() {
        let tracks = [
            Track(id: "t1", title: "One", source: .localFile),
            Track(id: "t2", title: "Two", source: .localFile),
            Track(id: "t3", title: "Three", source: .localFile),
            Track(id: "t4", title: "Four", source: .localFile)
        ]

        var queue = PlaybackQueue()
        queue.setQueue(tracks, startingAt: "t3")
        XCTAssertEqual(queue.currentIndex, 2)

        // Removing a track before current preserves currentTrack.
        let r1 = queue.removeTracks(ids: ["t1"])
        XCTAssertFalse(r1.wasCurrentRemoved)
        XCTAssertEqual(queue.currentTrack?.id, "t3")
        XCTAssertEqual(queue.currentIndex, 1)

        // Removing the current track advances to next track.
        let r2 = queue.removeTracks(ids: ["t3"])
        XCTAssertTrue(r2.wasCurrentRemoved)
        XCTAssertEqual(r2.nextTrack?.id, "t4")
        XCTAssertEqual(queue.currentTrack?.id, "t4")

        // Removing all remaining tracks empties the queue cleanly.
        let r3 = queue.removeTracks(ids: ["t2", "t4"])
        XCTAssertTrue(r3.wasCurrentRemoved)
        XCTAssertNil(r3.nextTrack)
        XCTAssertNil(queue.currentTrack)
        XCTAssertTrue(queue.activeTracks.isEmpty)
    }

    @MainActor
    func testSeekHoldRejectsStalePeriodicTimestampsToPreventProgressBarFlash() {
        // While seek is in flight, every periodic tick is ignored so the bar never snaps back.
        XCTAssertFalse(
            AudioPlayerService.shouldAcceptObservedTime(
                10.0,
                isSeekInFlight: true,
                postSeekTarget: 120.0,
                postSeekHoldRemaining: true
            )
        )
        XCTAssertFalse(
            AudioPlayerService.shouldAcceptObservedTime(
                120.0,
                isSeekInFlight: true,
                postSeekTarget: 120.0,
                postSeekHoldRemaining: true
            )
        )

        // Immediately after seek finishes, stale pre-seek ticks (forward or backward) are rejected.
        XCTAssertFalse(
            AudioPlayerService.shouldAcceptObservedTime(
                30.2,
                isSeekInFlight: false,
                postSeekTarget: 31.0,
                postSeekHoldRemaining: true
            )
        )
        XCTAssertFalse(
            AudioPlayerService.shouldAcceptObservedTime(
                60.2,
                isSeekInFlight: false,
                postSeekTarget: 59.0,
                postSeekHoldRemaining: true
            )
        )

        // Ticks near the new seek target are accepted smoothly right away.
        XCTAssertTrue(
            AudioPlayerService.shouldAcceptObservedTime(
                120.15,
                isSeekInFlight: false,
                postSeekTarget: 120.0,
                postSeekHoldRemaining: true
            )
        )

        // Once the brief hold window expires, any valid observed time is accepted again.
        XCTAssertTrue(
            AudioPlayerService.shouldAcceptObservedTime(
                118.0,
                isSeekInFlight: false,
                postSeekTarget: 120.0,
                postSeekHoldRemaining: false
            )
        )
    }

    // MARK: - Clean Track List & Go to Album Tests

    func testTrackListSubtitleStripsGoogleDrivePlaceholderAndAvoidsSourceFallback() {
        let legacyDriveTrack = Track(
            id: "gdrive-1",
            title: "Night Drive",
            artist: "Google Drive",
            album: "Road Trip",
            source: .googleDrive,
            driveFileId: "1"
        )
        XCTAssertEqual(legacyDriveTrack.cleanedArtist, "")
        XCTAssertEqual(legacyDriveTrack.listSubtitle(includeAlbum: true), "Road Trip")
        XCTAssertNil(legacyDriveTrack.listSubtitle(includeAlbum: false))

        let bareDriveTrack = Track(
            id: "gdrive-2",
            title: "Loose Cloud Track",
            artist: "Google Drive",
            album: "",
            source: .googleDrive,
            driveFileId: "2"
        )
        XCTAssertNil(bareDriveTrack.listSubtitle(includeAlbum: true))

        let taggedDriveTrack = Track(
            id: "gdrive-3",
            title: "Sunny Day",
            artist: "Jay Chou",
            album: "Yeh Hui-Mei",
            source: .googleDrive,
            driveFileId: "3"
        )
        XCTAssertEqual(taggedDriveTrack.listSubtitle(includeAlbum: true), "Jay Chou · Yeh Hui-Mei")
        XCTAssertEqual(taggedDriveTrack.listSubtitle(includeAlbum: false), "Jay Chou")

        let bareLocalTrack = Track(
            id: "local-1",
            title: "Voice Memo",
            artist: "",
            album: "",
            source: .localFile
        )
        XCTAssertNil(bareLocalTrack.listSubtitle(includeAlbum: true))
    }

    func testLibraryAlbumDestinationResolutionForLocalAndDriveTracks() {
        let driveItem = DriveItem(
            id: "file-99",
            name: "Track.mp3",
            mimeType: "audio/mpeg",
            size: 1024,
            modifiedTime: nil,
            fileExtension: "mp3"
        )
        let driveAlbum = DriveAlbum(
            id: "folder-99",
            name: "Chill Mix",
            items: [driveItem],
            dateAdded: Date(),
            lastRefreshed: Date()
        )

        let driveTrack = driveItem.toTrack(albumName: "Chill Mix")
        XCTAssertEqual(driveTrack.artist, "")
        XCTAssertEqual(
            LibraryAlbumDestination.resolve(for: driveTrack, driveAlbums: [driveAlbum]),
            .driveAlbum(id: "folder-99")
        )

        let localNamed = Track(id: "l1", title: "Song", album: "Favorites", source: .localFile)
        XCTAssertEqual(
            LibraryAlbumDestination.resolve(for: localNamed, driveAlbums: [driveAlbum]),
            .localAlbum(id: "local-album-favorites")
        )

        let localUnnamed = Track(id: "l2", title: "Loose", album: "", source: .localFile)
        XCTAssertEqual(
            LibraryAlbumDestination.resolve(for: localUnnamed, driveAlbums: [driveAlbum]),
            .localAlbum(id: "local-album-local phone music")
        )
    }

    // MARK: - Minimal Scope (drive.file) & Google Picker Tests

    @MainActor
    func testGoogleAuthUsesOnlyMinimalDriveFileScope() {
        XCTAssertEqual(
            GoogleAuthService.requiredDriveScopes,
            ["https://www.googleapis.com/auth/drive.file"]
        )
    }

    @MainActor
    func testDriveFileAlbumAddMergeAndPerFileRefreshPrunesTrashedAnd404() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-picker-album-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDriveURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        MockDriveURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/f1") {
                let json = Data("""
                {"id":"f1","name":"01 Renamed.mp3","mimeType":"audio/mpeg","size":"5000000","trashed":false}
                """.utf8)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, json)
            } else if url.path.hasSuffix("/f2") {
                let json = Data("""
                {"id":"f2","name":"02 Trashed.mp3","mimeType":"audio/mpeg","size":"4000000","trashed":true}
                """.utf8)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, json)
            } else {
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
            }
        }
        defer { MockDriveURLProtocol.handler = nil }

        let service = GoogleDriveService(
            cacheDirectory: tempDir.appendingPathComponent("cache"),
            documentsDirectory: tempDir,
            session: mockSession,
            accessTokenProvider: { "mock-token" }
        )

        let item1 = DriveItem(id: "f1", name: "01 Old.mp3", mimeType: "audio/mpeg", size: 5_000_000, modifiedTime: Date(), fileExtension: "mp3")
        let item2 = DriveItem(id: "f2", name: "02 Trashed.mp3", mimeType: "audio/mpeg", size: 4_000_000, modifiedTime: Date(), fileExtension: "mp3")
        let item3 = DriveItem(id: "f3", name: "03 Deleted.mp3", mimeType: "audio/mpeg", size: 3_000_000, modifiedTime: Date(), fileExtension: "mp3")

        let created = await service.addPickedFiles([item1, item2], albumName: "Picked Mix")
        XCTAssertEqual(created.name, "Picked Mix")
        XCTAssertEqual(created.items.map(\.id), ["f1", "f2"])
        let originalF1DateAdded = try XCTUnwrap(created.items.first?.dateAdded)

        // Merging into existing album deduplicates f1 and prepends newly added f3 to the top.
        let mergeResult = await service.addPickedFilesWithSummary([item1, item3], albumName: "Picked Mix", existingAlbumID: created.id)
        XCTAssertEqual(mergeResult.album.id, created.id)
        XCTAssertEqual(mergeResult.album.items.map(\.id), ["f3", "f1", "f2"])
        XCTAssertEqual(mergeResult.addedTrackIDs, ["gdrive-f3"])
        XCTAssertEqual(mergeResult.skippedDuplicateCount, 1)

        // Refresh under drive.file updates f1's name, preserves its dateAdded, and prunes trashed f2 and 404 f3.
        let refreshed = try await service.refreshDriveAlbum(id: created.id)
        XCTAssertEqual(refreshed.items.map(\.id), ["f1"])
        XCTAssertEqual(refreshed.items.first?.displayTitle, "01 Renamed")
        XCTAssertEqual(refreshed.items.first?.dateAdded, originalF1DateAdded)
    }

    @MainActor
    func testMobileOAuthPickerURLPKCEAndCallbackParsing() throws {
        // RFC 7636 Appendix B test vector for PKCE S256 challenge.
        let rfcVerifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        XCTAssertEqual(
            GoogleDriveService.pkceChallenge(for: rfcVerifier),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        )

        let pkce = GoogleDriveService.generatePKCEPair()
        XCTAssertGreaterThanOrEqual(pkce.verifier.count, 43)
        XCTAssertEqual(pkce.challenge, GoogleDriveService.pkceChallenge(for: pkce.verifier))

        let clientID = "123456789012-abc.apps.googleusercontent.com"
        let reversed = "com.googleusercontent.apps.123456789012-abc"
        let authURL = try XCTUnwrap(GoogleDriveService.buildMobileOAuthPickerURL(
            clientID: clientID,
            reversedClientID: reversed,
            state: "state-99",
            codeChallenge: pkce.challenge,
            loginHint: "listener@example.com"
        ))
        XCTAssertEqual(authURL.scheme, "https")
        XCTAssertEqual(authURL.host, "accounts.google.com")
        XCTAssertEqual(authURL.path, "/o/oauth2/v2/auth")

        let queryMap = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: authURL, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .compactMap { item -> (String, String)? in
                    guard let value = item.value else { return nil }
                    return (item.name, value)
                }
        )
        XCTAssertEqual(queryMap["client_id"], clientID)
        XCTAssertEqual(queryMap["redirect_uri"], "\(reversed):/oauth2redirect/picker")
        XCTAssertEqual(queryMap["response_type"], "code")
        XCTAssertEqual(queryMap["scope"], "https://www.googleapis.com/auth/drive.file")
        XCTAssertEqual(queryMap["prompt"], "consent")
        XCTAssertEqual(queryMap["trigger_onepick"], "true")
        XCTAssertEqual(queryMap["allow_multiple"], "true")
        XCTAssertEqual(queryMap["mimetypes"], GoogleDriveService.pickerAllowedMimeTypes.joined(separator: ","))
        XCTAssertTrue(GoogleDriveService.pickerAllowedMimeTypes.contains(DriveItem.folderMimeType))
        XCTAssertTrue(GoogleDriveService.pickerAllowedMimeTypes.contains("audio/mpeg"))
        XCTAssertTrue(GoogleDriveService.pickerAllowedMimeTypes.contains("audio/flac"))
        XCTAssertEqual(queryMap["code_challenge"], pkce.challenge)
        XCTAssertEqual(queryMap["code_challenge_method"], "S256")
        XCTAssertEqual(queryMap["state"], "state-99")
        XCTAssertEqual(queryMap["login_hint"], "listener@example.com")

        // Callback parsing: comma-separated & deduplicated picked_file_ids.
        let pickedURL = try XCTUnwrap(URL(
            string: "\(reversed):/oauth2redirect/picker?state=state-99&code=4%2Fauth-code&picked_file_ids=id1,id2,id1,%20id3%20&scope=https%3A%2F%2Fwww.googleapis.com%2Fauth%2Fdrive.file"
        ))
        XCTAssertEqual(
            GoogleDriveService.parseMobileOAuthPickerCallbackURL(pickedURL, expectedState: "state-99"),
            .picked(code: "4/auth-code", fileIDs: ["id1", "id2", "id3"])
        )

        // State mismatch rejected.
        if case .error = GoogleDriveService.parseMobileOAuthPickerCallbackURL(pickedURL, expectedState: "other-state") {
            // expected
        } else {
            XCTFail("Expected state mismatch to fail")
        }

        // Access denied maps to .cancelled.
        let deniedURL = try XCTUnwrap(URL(
            string: "\(reversed):/oauth2redirect/picker?state=state-99&error=access_denied"
        ))
        XCTAssertEqual(
            GoogleDriveService.parseMobileOAuthPickerCallbackURL(deniedURL, expectedState: "state-99"),
            .cancelled
        )

        // Other OAuth errors surface cleanly.
        let errURL = try XCTUnwrap(URL(
            string: "\(reversed):/oauth2redirect/picker?state=state-99&error=invalid_request&error_description=Missing%20scope"
        ))
        XCTAssertEqual(
            GoogleDriveService.parseMobileOAuthPickerCallbackURL(errURL, expectedState: "state-99"),
            .error("Missing scope")
        )
    }

    @MainActor
    func testMobileOAuthPickerTokenExchangeAndFileResolution() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-onepick-resolve-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDriveURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        var capturedTokenRequestBody: String?
        var capturedDriveAuthHeaders: [String] = []

        MockDriveURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            if url.host == "oauth2.googleapis.com" && url.path == "/token" {
                XCTAssertEqual(request.httpMethod, "POST")
                if let body = request.httpBody {
                    capturedTokenRequestBody = String(data: body, encoding: .utf8)
                } else if let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    var data = Data()
                    while stream.hasBytesAvailable {
                        let read = stream.read(&buffer, maxLength: buffer.count)
                        if read > 0 { data.append(buffer, count: read) } else { break }
                    }
                    capturedTokenRequestBody = String(data: data, encoding: .utf8)
                }
                let json = Data("{\"access_token\":\"fresh-picker-token\",\"token_type\":\"Bearer\"}".utf8)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, json)
            }

            if let auth = request.value(forHTTPHeaderField: "Authorization") {
                capturedDriveAuthHeaders.append(auth)
            }

            if url.path.hasSuffix("/track-1") {
                let json = Data("""
                {"id":"track-1","name":"01 Dawn.flac","mimeType":"audio/flac","size":"18000000","parents":["folder-77"],"trashed":false}
                """.utf8)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, json)
            } else if url.path.hasSuffix("/notes-1") {
                let json = Data("""
                {"id":"notes-1","name":"Cover.pdf","mimeType":"application/pdf","size":"12000","trashed":false}
                """.utf8)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, json)
            } else {
                let json = Data("""
                {"id":"trashed-1","name":"Old.mp3","mimeType":"audio/mpeg","size":"4000000","trashed":true}
                """.utf8)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, json)
            }
        }
        defer { MockDriveURLProtocol.handler = nil }

        let service = GoogleDriveService(
            cacheDirectory: tempDir.appendingPathComponent("cache"),
            documentsDirectory: tempDir,
            session: mockSession,
            accessTokenProvider: { "fallback-token" }
        )

        let token = try await service.exchangePickerAuthorizationCode(
            code: "4/test-code",
            clientID: "123-abc.apps.googleusercontent.com",
            redirectURI: "com.googleusercontent.apps.123-abc:/oauth2redirect/picker",
            codeVerifier: "verifier-xyz"
        )
        XCTAssertEqual(token, "fresh-picker-token")
        let body = try XCTUnwrap(capturedTokenRequestBody)
        XCTAssertTrue(body.contains("grant_type=authorization_code"))
        XCTAssertTrue(body.contains("code_verifier=verifier-xyz"))
        XCTAssertTrue(body.contains("client_id=123-abc.apps.googleusercontent.com"))

        let resolved = try await service.resolvePickedFileIDs(
            ["track-1", "notes-1", "trashed-1", "track-1"],
            accessToken: token
        )
        XCTAssertEqual(resolved.audioItems.map(\.id), ["track-1"])
        XCTAssertEqual(resolved.audioItems.first?.size, 18_000_000)
        XCTAssertEqual(resolved.skippedNonAudioCount, 1)
        XCTAssertEqual(resolved.firstParentID, "folder-77")
        XCTAssertEqual(capturedDriveAuthHeaders, [
            "Bearer fresh-picker-token",
            "Bearer fresh-picker-token",
            "Bearer fresh-picker-token"
        ])
    }

    @MainActor
    func testSharedCacheLimitEvictsUnifiedLRUAcrossCacheAndOfflineAndProtectsActiveTrack() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-cache-evict-\(UUID().uuidString)", isDirectory: true)
        let cacheDir = tempDir.appendingPathComponent("cache", isDirectory: true)
        let offlineDir = tempDir.appendingPathComponent("DriveOffline", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: offlineDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "ffmini.test.cache.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let library = LocalMusicLibraryService(baseDirectory: tempDir)
        let service = GoogleDriveService(
            cacheDirectory: cacheDir,
            documentsDirectory: tempDir,
            libraryService: library,
            userDefaults: defaults
        )

        // Default max cache size is 1000 MB and persists updates under maxCacheSizeOption.
        XCTAssertEqual(service.maxCacheSizeOption, .mb1000)
        service.setMaxCacheSizeOption(.mb200)
        XCTAssertEqual(service.maxCacheSizeOption, .mb200)
        XCTAssertEqual(defaults.string(forKey: GoogleDriveService.maxCacheSizeOptionDefaultsKey), CacheSizeOption.mb200.rawValue)

        let now = Date()
        func seedFile(_ dir: URL, id: String, bytes: Int, secondsAgo: TimeInterval) throws -> URL {
            let url = dir.appendingPathComponent("\(id).mp3")
            try Data(repeating: 0xAA, count: bytes).write(to: url)
            try FileManager.default.setAttributes(
                [.modificationDate: now.addingTimeInterval(-secondsAgo)],
                ofItemAtPath: url.path
            )
            return url
        }

        // Seed 2 legacy cache files (100 B each) and 2 offline files (100 B each) = 400 B total.
        // Also seed a duplicate legacy copy of offline-new to verify deduplication.
        let tempOld = try seedFile(cacheDir, id: "temp-old", bytes: 100, secondsAgo: 400)
        let tempNew = try seedFile(cacheDir, id: "temp-new", bytes: 100, secondsAgo: 100)
        let tempDup = try seedFile(cacheDir, id: "offline-new", bytes: 100, secondsAgo: 50)
        let offlineOld = try seedFile(offlineDir, id: "offline-old", bytes: 100, secondsAgo: 300)
        let offlineNew = try seedFile(offlineDir, id: "offline-new", bytes: 100, secondsAgo: 200)

        library.registerOfflineDriveTrack(Track(id: "gdrive-offline-old", title: "Old Offline", source: .googleDrive, localRelativePath: "DriveOffline/offline-old.mp3", driveFileId: "offline-old"))
        library.registerOfflineDriveTrack(Track(id: "gdrive-offline-new", title: "New Offline", source: .googleDrive, localRelativePath: "DriveOffline/offline-new.mp3", driveFileId: "offline-new"))

        // Limit = 250 B: deduplicates tempDup (500 -> 400 B), then runs unified LRU eviction
        // across both directories: evicts tempOld (400s ago) and offlineOld (300s ago),
        // keeping the two most recently used files (offlineNew at 200s and tempNew at 100s).
        service.maxCacheBytesOverrideForTesting = 250
        service.enforceCacheLimit()
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDup.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempOld.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: offlineOld.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: offlineNew.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempNew.path))
        XCTAssertEqual(service.totalCacheSizeBytes, 200)
        XCTAssertFalse(library.tracks.contains(where: { $0.id == "gdrive-offline-old" }))
        XCTAssertTrue(library.tracks.contains(where: { $0.id == "gdrive-offline-new" }))

        // Lower limit to 100 B while protecting offline-new (simulating currently playing track):
        // temp-new should be evicted instead even though it is more recently modified.
        service.maxCacheBytesOverrideForTesting = 100
        service.enforceCacheLimit(protectedFileIDs: ["offline-new"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: offlineNew.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempNew.path))
        XCTAssertEqual(service.totalCacheSizeBytes, 100)
        XCTAssertTrue(library.tracks.contains(where: { $0.id == "gdrive-offline-new" }))

        // Clear all cache empties both cache and offline directories.
        service.clearAllCache()
        XCTAssertEqual(service.totalCacheSizeBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: offlineNew.path))
        XCTAssertFalse(library.tracks.contains(where: { $0.id == "gdrive-offline-new" }))
    }

    @MainActor
    func testEstimateCacheImpactWarnsWhenManualDownloadExceedsCacheLimit() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-cache-estimate-\(UUID().uuidString)", isDirectory: true)
        let cacheDir = tempDir.appendingPathComponent("cache", isDirectory: true)
        let offlineDir = tempDir.appendingPathComponent("DriveOffline", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: offlineDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "ffmini.test.cache.estimate.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = GoogleDriveService(
            cacheDirectory: cacheDir,
            documentsDirectory: tempDir,
            userDefaults: defaults
        )

        // Seed 150 B already in offline cache with a 250 B max cache limit.
        try Data(repeating: 0x11, count: 150).write(to: offlineDir.appendingPathComponent("existing-1.mp3"))
        service.maxCacheBytesOverrideForTesting = 250
        service.enforceCacheLimit()

        let existingTrack = Track(id: "gdrive-existing-1", title: "Existing", source: .googleDrive, driveFileId: "existing-1", fileSize: 150)
        let localTrack = Track(id: "local-1", title: "Local", source: .localFile, localRelativePath: "Local/a.mp3", fileSize: 500)
        let smallTrack = Track(id: "gdrive-small", title: "Small", source: .googleDrive, driveFileId: "small", fileSize: 80)
        let mediumTrack = Track(id: "gdrive-medium", title: "Medium", source: .googleDrive, driveFileId: "medium", fileSize: 50)
        let hugeTrack = Track(id: "gdrive-huge", title: "Huge", source: .googleDrive, driveFileId: "huge", fileSize: 300)
        let unknownSizeTrack = Track(id: "gdrive-unknown", title: "Unknown", source: .googleDrive, driveFileId: "unknown", fileSize: nil)

        // Under limit: skips already-cached Drive track and local track (150 + 80 = 230 <= 250).
        let underLimit = service.estimateCacheImpact(for: [existingTrack, localTrack, smallTrack])
        XCTAssertEqual(underLimit.trackCount, 1)
        XCTAssertEqual(underLimit.currentUsedBytes, 150)
        XCTAssertEqual(underLimit.estimatedDownloadBytes, 80)
        XCTAssertEqual(underLimit.projectedTotalBytes, 230)
        XCTAssertFalse(underLimit.exceedsCacheLimit)
        XCTAssertFalse(underLimit.batchAloneExceedsCacheLimit)

        // Projected total exceeds limit: 150 + 80 + 50 = 280 > 250.
        let projectedOver = service.estimateCacheImpact(for: [smallTrack, mediumTrack])
        XCTAssertEqual(projectedOver.trackCount, 2)
        XCTAssertEqual(projectedOver.projectedTotalBytes, 280)
        XCTAssertTrue(projectedOver.exceedsCacheLimit)
        XCTAssertFalse(projectedOver.batchAloneExceedsCacheLimit)
        XCTAssertTrue(projectedOver.warningMessage.contains("Older cached tracks will be removed automatically"))

        // Batch alone exceeds limit: 300 > 250.
        let batchOver = service.estimateCacheImpact(for: [hugeTrack])
        XCTAssertTrue(batchOver.exceedsCacheLimit)
        XCTAssertTrue(batchOver.batchAloneExceedsCacheLimit)
        XCTAssertTrue(batchOver.warningMessage.contains("Settings"))

        // Already at full limit (250 / 250 B) with unknown file size still warns.
        try Data(repeating: 0x22, count: 100).write(to: offlineDir.appendingPathComponent("existing-2.mp3"))
        service.enforceCacheLimit()
        let fullWithUnknown = service.estimateCacheImpact(for: [unknownSizeTrack])
        XCTAssertEqual(fullWithUnknown.trackCount, 1)
        XCTAssertEqual(fullWithUnknown.unknownSizeCount, 1)
        XCTAssertTrue(fullWithUnknown.exceedsCacheLimit)
    }

    @MainActor
    func testCacheDownloadEstimateHigherLimitRecommendationsAndFormatting() {
        XCTAssertEqual(CacheSizeOption.allCases, [.mb200, .mb500, .mb1000, .mb2000, .unlimited])
        XCTAssertEqual(CacheSizeOption.default, .mb1000)
        XCTAssertEqual(CacheSizeOption.mb200.displayName, "200 MB")
        XCTAssertEqual(CacheSizeOption.mb500.displayName, "500 MB")
        XCTAssertEqual(CacheSizeOption.mb1000.displayName, "1000 MB")
        XCTAssertEqual(CacheSizeOption.mb1000.menuLabel, "1000 MB (Default)")
        XCTAssertEqual(CacheSizeOption.mb2000.displayName, "2000 MB")
        XCTAssertEqual(CacheSizeOption.unlimited.displayName, "Unlimited")
        XCTAssertNil(CacheSizeOption.unlimited.byteLimit)

        // Typical case: 200 MB limit, 150 MB used, downloading 120 MB (projected 270 MB) -> recommends 500 MB.
        let standardOver = GoogleDriveService.CacheDownloadEstimate(
            trackCount: 24,
            currentUsedBytes: 150_000_000,
            estimatedDownloadBytes: 120_000_000,
            maxCacheBytes: 200_000_000,
            unknownSizeCount: 0
        )
        XCTAssertEqual(
            standardOver.higherCacheSizeOptions(),
            [.mb500, .mb1000, .mb2000, .unlimited]
        )
        XCTAssertEqual(standardOver.minimumFittingCacheSizeOption(), .mb500)
        XCTAssertEqual(standardOver.recommendedCacheSizeOption(), .mb500)
        XCTAssertTrue(standardOver.hasMultipleHigherCacheOptions)
        XCTAssertFalse(standardOver.fitsWithinCacheLimit(option: .mb200))
        XCTAssertTrue(standardOver.fitsWithinCacheLimit(option: .mb500))
        XCTAssertTrue(standardOver.fitsWithinCacheLimit(option: .unlimited))

        // Very large batch exceeding 2000 MB recommends Unlimited.
        let massiveOver = GoogleDriveService.CacheDownloadEstimate(
            trackCount: 500,
            currentUsedBytes: 200_000_000,
            estimatedDownloadBytes: 3_000_000_000,
            maxCacheBytes: 500_000_000,
            unknownSizeCount: 0
        )
        XCTAssertEqual(massiveOver.minimumFittingCacheSizeOption(), .unlimited)
        XCTAssertEqual(massiveOver.recommendedCacheSizeOption(), .unlimited)
        XCTAssertFalse(massiveOver.fitsWithinCacheLimit(option: .mb2000))
        XCTAssertTrue(massiveOver.fitsWithinCacheLimit(option: .unlimited))

        // At 2000 MB limit, only Unlimited is higher (single higher option).
        let nearMax = GoogleDriveService.CacheDownloadEstimate(
            trackCount: 20,
            currentUsedBytes: 1_800_000_000,
            estimatedDownloadBytes: 500_000_000,
            maxCacheBytes: 2_000_000_000,
            unknownSizeCount: 0
        )
        XCTAssertEqual(nearMax.higherCacheSizeOptions(), [.unlimited])
        XCTAssertFalse(nearMax.hasMultipleHigherCacheOptions)
        XCTAssertEqual(nearMax.recommendedCacheSizeOption(), .unlimited)

        // Already Unlimited: never exceeds cache limit and has no higher preset options.
        let unlimitedEstimate = GoogleDriveService.CacheDownloadEstimate(
            trackCount: 10,
            currentUsedBytes: 5_000_000_000,
            estimatedDownloadBytes: 2_000_000_000,
            maxCacheBytes: nil,
            unknownSizeCount: 0
        )
        XCTAssertTrue(unlimitedEstimate.isUnlimited)
        XCTAssertFalse(unlimitedEstimate.exceedsCacheLimit)
        XCTAssertTrue(unlimitedEstimate.higherCacheSizeOptions().isEmpty)
        XCTAssertNil(unlimitedEstimate.recommendedCacheSizeOption())
        XCTAssertFalse(unlimitedEstimate.hasMultipleHigherCacheOptions)

        // Unknown file sizes at exact boundary require strictly more than projected bytes.
        let unknownAtBoundary = GoogleDriveService.CacheDownloadEstimate(
            trackCount: 1,
            currentUsedBytes: 200_000_000,
            estimatedDownloadBytes: 0,
            maxCacheBytes: 200_000_000,
            unknownSizeCount: 1
        )
        XCTAssertFalse(unknownAtBoundary.fitsWithinCacheLimit(option: .mb200))
        XCTAssertTrue(unknownAtBoundary.fitsWithinCacheLimit(option: .mb500))
        XCTAssertEqual(unknownAtBoundary.recommendedCacheSizeOption(), .mb500)

        // AmbientHeaderBackground visual stop defaults match spec.
        XCTAssertEqual(AmbientHeaderBackground.gradientTransitionStop, 0.32, accuracy: 0.001)
        XCTAssertEqual(AmbientHeaderBackground.topGlowOpacity, 0.06, accuracy: 0.001)
    }

    @MainActor
    func testDrivePickerSheetNormalizesInitialSearchQuery() {
        XCTAssertNil(DriveFolderPickerSheet.normalizedSearchQuery(nil))
        XCTAssertNil(DriveFolderPickerSheet.normalizedSearchQuery(""))
        XCTAssertNil(DriveFolderPickerSheet.normalizedSearchQuery("   \n\t  "))
        XCTAssertEqual(
            DriveFolderPickerSheet.normalizedSearchQuery("  Jay Chou  "),
            "Jay Chou"
        )
        XCTAssertNil(DriveFolderPickerSheet().initialSearchQuery)
        XCTAssertNil(DriveFolderPickerSheet(initialSearchQuery: "   ").initialSearchQuery)
        XCTAssertEqual(
            DriveFolderPickerSheet(initialSearchQuery: "  Nocturne ").initialSearchQuery,
            "Nocturne"
        )
    }

    func testDriveOfflineIncludesCachedAndDownloadedTracksAndFilterIconsMatch() {
        let localTrack = Track(
            id: "local-1",
            title: "Local Song",
            source: .localFile,
            localRelativePath: "Music/local.mp3"
        )
        let cloudOnlyTrack = Track(
            id: "gdrive-cloud-1",
            title: "Cloud Only",
            source: .googleDrive,
            driveFileId: "cloud-1"
        )
        let cachedOnlyTrack = Track(
            id: "gdrive-cached-1",
            title: "Cached Drive",
            source: .googleDrive,
            driveFileId: "cached-1"
        )
        let downloadedTrack = Track(
            id: "gdrive-offline-1",
            title: "Downloaded Drive",
            source: .googleDrive,
            driveFileId: "offline-1"
        )

        let cachedIDs: Set<String> = ["cached-1"]
        let offlineIDs: Set<String> = ["offline-1"]
        let all = [localTrack, cloudOnlyTrack, cachedOnlyTrack, downloadedTrack]

        let offlineFiltered = all.filter { track in
            LibraryTrackCatalog.isDriveTrackOffline(
                track,
                isCached: { cachedIDs.contains($0) },
                isDownloadedOffline: { offlineIDs.contains($0) }
            )
        }
        XCTAssertEqual(offlineFiltered.map(\.id), ["gdrive-cached-1", "gdrive-offline-1"])

        let downloadable = LibraryTrackCatalog.downloadableDriveTracks(
            from: all,
            isCached: { cachedIDs.contains($0) },
            isDownloadedOffline: { offlineIDs.contains($0) }
        )
        XCTAssertEqual(downloadable.map(\.id), ["gdrive-cloud-1"])

        XCTAssertEqual(LibraryFilter.local.systemImage, "iphone")
        XCTAssertEqual(LibraryFilter.googleDrive.systemImage, "icloud")
        XCTAssertEqual(LibraryFilter.driveOffline.systemImage, "checkmark.icloud")
        XCTAssertEqual(TrackSource.localFile.systemImage, "iphone")
        XCTAssertEqual(TrackSource.googleDrive.systemImage, "icloud")
    }

    func testNewlyAddedDriveAndLocalTracksAppearAtTopOfAllMusic() {
        let oldModifiedTime = Date(timeIntervalSince1970: 1_577_836_800) // 2020-01-01
        let t1 = Date(timeIntervalSince1970: 1_750_000_000)
        let t2 = Date(timeIntervalSince1970: 1_750_000_100)
        let t3 = Date(timeIntervalSince1970: 1_750_000_200)

        let olderLocal = Track(
            id: "local-old",
            title: "Older Local",
            source: .localFile,
            localRelativePath: "LocalMusic/old.mp3",
            dateAdded: t1
        )
        let newestLocal = Track(
            id: "local-new",
            title: "Newest Local",
            source: .localFile,
            localRelativePath: "LocalMusic/new.mp3",
            dateAdded: t3
        )
        let newlyPickedDrive = DriveItem(
            id: "drive-new",
            name: "Classic 2020 File.mp3",
            mimeType: "audio/mpeg",
            size: 4_000_000,
            modifiedTime: oldModifiedTime,
            fileExtension: "mp3",
            dateAdded: t2
        )
        let driveAlbum = DriveAlbum(
            id: "picker-1",
            name: "Google Drive Music",
            items: [newlyPickedDrive],
            dateAdded: t1,
            lastRefreshed: t2
        )

        let combined = LibraryTrackCatalog.combinedTracks(
            localTracks: [newestLocal, olderLocal],
            driveAlbums: [driveAlbum],
            offlinePathProvider: { _ in nil }
        )

        // Newest local (t3) -> newly picked Drive track (t2, despite old 2020 modifiedTime) -> older local (t1).
        XCTAssertEqual(combined.map(\.id), ["local-new", "gdrive-drive-new", "local-old"])
    }

    func testLibraryTrackOrderDoesNotChangeWhenDriveTrackIsDownloadedOrEvicted() {
        let topDate = Date(timeIntervalSince1970: 1_750_001_000)
        // Simulate whole-second ISO8601 reload where all Drive items share the exact same dateAdded.
        let batchDate = Date(timeIntervalSince1970: 1_750_000_500)
        let bottomDate = Date(timeIntervalSince1970: 1_750_000_100)
        let laterDownloadTime = Date(timeIntervalSince1970: 1_760_000_000)

        let topLocal = Track(id: "local-top", title: "Top Local", source: .localFile, dateAdded: topDate)
        let bottomLocal = Track(id: "local-bottom", title: "Bottom Local", source: .localFile, dateAdded: bottomDate)

        let driveItems = (1...5).map { idx in
            DriveItem(
                id: "d\(idx)",
                name: "0\(idx) Song.mp3",
                mimeType: "audio/mpeg",
                size: 4_000_000,
                modifiedTime: batchDate,
                fileExtension: "mp3",
                dateAdded: batchDate
            )
        }
        let driveAlbum = DriveAlbum(
            id: "picker-1",
            name: "Google Drive Music",
            items: driveItems,
            dateAdded: batchDate,
            lastRefreshed: batchDate
        )

        let expectedOrder = ["local-top", "gdrive-d1", "gdrive-d2", "gdrive-d3", "gdrive-d4", "gdrive-d5", "local-bottom"]

        // 1. Before downloading any Drive tracks.
        let initial = LibraryTrackCatalog.combinedTracks(
            localTracks: [topLocal, bottomLocal],
            driveAlbums: [driveAlbum],
            offlinePathProvider: { _ in nil }
        )
        XCTAssertEqual(initial.map(\.id), expectedOrder)

        // 2. Download track d4 (inserted at index 0 of localTracks with a much newer download timestamp & rich metadata).
        let downloadedD4 = Track(
            id: "gdrive-d4",
            title: "Song Four (ID3)",
            artist: "Artist Four",
            album: "",
            duration: 214,
            source: .googleDrive,
            localRelativePath: "DriveOffline/d4.mp3",
            driveFileId: "d4",
            fileExtension: "mp3",
            dateAdded: laterDownloadTime
        )
        let afterD4Download = LibraryTrackCatalog.combinedTracks(
            localTracks: [downloadedD4, topLocal, bottomLocal],
            driveAlbums: [driveAlbum],
            offlinePathProvider: { $0 == "d4" ? "DriveOffline/d4.mp3" : nil }
        )
        XCTAssertEqual(afterD4Download.map(\.id), expectedOrder)
        XCTAssertEqual(afterD4Download[4].title, "Song Four (ID3)")
        XCTAssertEqual(afterD4Download[4].artist, "Artist Four")
        XCTAssertEqual(afterD4Download[4].duration, 214)
        XCTAssertEqual(afterD4Download[4].album, "Google Drive Music")
        XCTAssertEqual(afterD4Download[4].localRelativePath, "DriveOffline/d4.mp3")

        // 3. Download track d2 as well -> order stays completely unchanged.
        let downloadedD2 = Track(
            id: "gdrive-d2",
            title: "Song Two (ID3)",
            artist: "Artist Two",
            duration: 188,
            source: .googleDrive,
            localRelativePath: "DriveOffline/d2.mp3",
            driveFileId: "d2",
            fileExtension: "mp3",
            dateAdded: laterDownloadTime.addingTimeInterval(60)
        )
        let afterD2Download = LibraryTrackCatalog.combinedTracks(
            localTracks: [downloadedD2, downloadedD4, topLocal, bottomLocal],
            driveAlbums: [driveAlbum],
            offlinePathProvider: { ($0 == "d2" || $0 == "d4") ? "DriveOffline/\($0).mp3" : nil }
        )
        XCTAssertEqual(afterD2Download.map(\.id), expectedOrder)

        // 4. Evict d4 from cache -> order still stays completely unchanged.
        let afterD4Eviction = LibraryTrackCatalog.combinedTracks(
            localTracks: [downloadedD2, topLocal, bottomLocal],
            driveAlbums: [driveAlbum],
            offlinePathProvider: { $0 == "d2" ? "DriveOffline/d2.mp3" : nil }
        )
        XCTAssertEqual(afterD4Eviction.map(\.id), expectedOrder)
        XCTAssertNil(afterD4Eviction[4].localRelativePath)
    }

    @MainActor
    func testPlaybackStatePersistsAndRestoresLazilyWithoutWakingAudio() {
        let suiteName = "ffmini.test.playback.restore.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let track1 = Track(id: "t1", title: "Track One", duration: 200, source: .localFile)
        let track2 = Track(id: "t2", title: "Track Two", duration: 180, source: .localFile)
        let catalog = [track1, track2]

        // Pre-seed a saved playback state (e.g., from previous app session).
        let savedState = PersistedPlaybackState(
            trackID: "t2",
            position: 74.5,
            duration: 180,
            isShuffleEnabled: true,
            repeatMode: .all
        )
        let encoded = try! JSONEncoder().encode(savedState)
        defaults.set(encoded, forKey: AudioPlayerService.persistedPlaybackStateDefaultsKey)

        // Fresh player restores track, position, shuffle, and repeat mode lazily (paused, no active time observer).
        let player = AudioPlayerService(userDefaults: defaults)
        XCTAssertTrue(player.restoreLastPlaybackState(from: catalog))
        XCTAssertEqual(player.currentTrack?.id, "t2")
        XCTAssertEqual(player.currentTime, 74.5, accuracy: 0.01)
        XCTAssertEqual(player.duration, 180, accuracy: 0.01)
        XCTAssertEqual(player.status, .paused)
        XCTAssertTrue(player.queue.isShuffleEnabled)
        XCTAssertEqual(player.queue.repeatMode, .all)
        XCTAssertFalse(player.isTimeObserverActive)

        // Scrubbing while lazily restored updates position and persists cleanly without starting audio.
        player.seek(to: 120.0)
        XCTAssertEqual(player.currentTime, 120.0, accuracy: 0.01)
        XCTAssertEqual(player.status, .paused)

        // A second cold launch restores the updated seek position (120.0s).
        let secondPlayer = AudioPlayerService(userDefaults: defaults)
        XCTAssertTrue(secondPlayer.restoreLastPlaybackState(from: catalog))
        XCTAssertEqual(secondPlayer.currentTrack?.id, "t2")
        XCTAssertEqual(secondPlayer.currentTime, 120.0, accuracy: 0.01)

        // If the saved track was deleted from the library, restore safely returns false.
        let thirdPlayer = AudioPlayerService(userDefaults: defaults)
        XCTAssertFalse(thirdPlayer.restoreLastPlaybackState(from: [track1]))
        XCTAssertNil(thirdPlayer.currentTrack)
    }

    @MainActor
    func testDriveAdditionToastMessageFormatting() {
        XCTAssertEqual(
            LibraryView.driveAdditionToastMessage(addedCount: 1, skippedDuplicateCount: 0),
            "Added 1 song from Google Drive"
        )
        XCTAssertEqual(
            LibraryView.driveAdditionToastMessage(addedCount: 3, skippedDuplicateCount: 1),
            "Added 3 songs from Google Drive • 1 already in library"
        )
        XCTAssertEqual(
            LibraryView.driveAdditionToastMessage(addedCount: 0, skippedDuplicateCount: 2),
            "2 already in library"
        )
    }

    // MARK: - Sleep Timer Tests

    @MainActor
    func testSleepTimerOptionsAndFormatting() {
        XCTAssertEqual(
            SleepTimerOption.allCases,
            [.off, .tenMinutes, .twentyMinutes, .thirtyMinutes, .sixtyMinutes, .ninetyMinutes]
        )
        XCTAssertEqual(SleepTimerOption.allCases.map(\.title), [
            "Off",
            "10 minutes",
            "20 minutes",
            "30 minutes",
            "60 minutes",
            "90 minutes"
        ])
        XCTAssertEqual(SleepTimerManager.formatRemainingTime(0), "00:00")
        XCTAssertEqual(SleepTimerManager.formatRemainingTime(0.4), "00:01")
        XCTAssertEqual(SleepTimerManager.formatRemainingTime(65), "01:05")
        XCTAssertEqual(SleepTimerManager.formatRemainingTime(600), "10:00")
        XCTAssertEqual(SleepTimerManager.formatRemainingTime(5400), "90:00")
    }

    @MainActor
    func testSleepTimerTimestampCountdownFadeOutAndVolumeRestoration() throws {
        let suiteName = "ffmini.test.sleeptimer.fade.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var currentDate = Date(timeIntervalSince1970: 1_800_000_000)
        let controller = MockSleepTimerPlaybackController(isPlaying: true, volume: 1.0)
        let manager = SleepTimerManager(
            userDefaults: defaults,
            now: { currentDate },
            fadeOutDuration: 3.0
        )
        manager.attachPlaybackController(controller)
        defer { manager.cancel() }

        XCTAssertFalse(manager.isActive)
        XCTAssertFalse(manager.isCountdownTimerRunning)
        XCTAssertEqual(manager.selectedOption, .off)

        manager.select(.tenMinutes)
        XCTAssertTrue(manager.isActive)
        XCTAssertTrue(manager.isCountdownTimerRunning)
        XCTAssertEqual(manager.selectedOption, .tenMinutes)
        XCTAssertEqual(manager.endDate, currentDate.addingTimeInterval(600))
        XCTAssertEqual(manager.remainingTime, 600, accuracy: 0.001)

        // Advance clock by 4m 15s (simulating background passage of time without drift).
        currentDate = currentDate.addingTimeInterval(255)
        manager.evaluateTimer()
        XCTAssertEqual(manager.remainingTime, 345, accuracy: 0.001)
        XCTAssertEqual(manager.formattedRemainingTime, "05:45")
        XCTAssertFalse(manager.isFadingOut)

        // Reach endDate -> starts 3-second volume fade-out.
        currentDate = currentDate.addingTimeInterval(345)
        manager.evaluateTimer()
        XCTAssertFalse(manager.isCountdownTimerRunning)
        XCTAssertNil(manager.endDate)
        XCTAssertTrue(manager.isFadingOut)
        XCTAssertEqual(controller.pauseCount, 0)

        // Halfway through 3-second fade -> volume drops to ~0.5.
        currentDate = currentDate.addingTimeInterval(1.5)
        manager.stepFadeOut()
        XCTAssertEqual(controller.playerVolumeForSleepTimer, 0.5, accuracy: 0.01)
        XCTAssertEqual(controller.pauseCount, 0)

        // Finish 3-second fade -> hits 0.0, pauses playback, immediately restores volume to 1.0, resets to Off.
        currentDate = currentDate.addingTimeInterval(1.5)
        manager.stepFadeOut()
        XCTAssertEqual(controller.pauseCount, 1)
        XCTAssertFalse(controller.isPlayingForSleepTimer)
        XCTAssertEqual(controller.volumeAtLastPause ?? -1, 0.0, accuracy: 0.001)
        XCTAssertEqual(controller.playerVolumeForSleepTimer, 1.0, accuracy: 0.001)
        XCTAssertEqual(manager.selectedOption, .off)
        XCTAssertFalse(manager.isActive)
        XCTAssertFalse(manager.isFadingOut)
    }

    @MainActor
    func testSleepTimerStopAfterCurrentTrackPausesAtTrackEndWithoutAdvancing() async throws {
        let suiteName = "ffmini.test.sleeptimer.trackend.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-sleeptimer-audio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let song1URL = tempDir.appendingPathComponent("song1.mp3")
        let song2URL = tempDir.appendingPathComponent("song2.mp3")
        try Data([0x49, 0x44, 0x33, 0x03, 0x00]).write(to: song1URL)
        try Data([0x49, 0x44, 0x33, 0x03, 0x00]).write(to: song2URL)

        let resolver = MockDriveAudioResolver { track, _ in
            track.driveFileId == "file-1" ? song1URL : song2URL
        }

        var currentDate = Date(timeIntervalSince1970: 1_800_000_000)
        let sleepTimer = SleepTimerManager(userDefaults: defaults, now: { currentDate })
        sleepTimer.stopAfterCurrentTrack = true
        XCTAssertTrue(defaults.bool(forKey: SleepTimerManager.stopAfterTrackDefaultsKey))

        let player = AudioPlayerService(
            driveResolver: resolver,
            userDefaults: defaults,
            sleepTimer: sleepTimer
        )
        defer {
            sleepTimer.cancel()
            player.pause()
        }

        let track1 = Track(id: "gdrive-file-1", title: "Song 1", source: .googleDrive, driveFileId: "file-1", fileExtension: "mp3")
        let track2 = Track(id: "gdrive-file-2", title: "Song 2", source: .googleDrive, driveFileId: "file-2", fileExtension: "mp3")

        player.play(track: track1, in: [track1, track2])
        for _ in 0..<40 where !player.isPlaying {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.currentTrack?.id, track1.id)

        sleepTimer.select(.tenMinutes)
        currentDate = currentDate.addingTimeInterval(600)
        sleepTimer.evaluateTimer()

        // Does not interrupt the currently playing track; arms pendingStopAfterCurrentTrack.
        XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(sleepTimer.pendingStopAfterCurrentTrack)
        XCTAssertFalse(sleepTimer.isFadingOut)
        XCTAssertEqual(player.playerVolumeForSleepTimer, 1.0, accuracy: 0.001)

        // When track completes, pauses instead of advancing to track2 and resets sleep timer to Off.
        player.handleCurrentItemDidPlayToEnd()
        XCTAssertEqual(player.status, .paused)
        XCTAssertEqual(player.currentTrack?.id, track1.id)
        XCTAssertFalse(sleepTimer.pendingStopAfterCurrentTrack)
        XCTAssertEqual(sleepTimer.selectedOption, .off)
        XCTAssertFalse(sleepTimer.isActive)
    }

    @MainActor
    func testSleepTimerEdgeCasesCancelSwitchPresetAndPausedExpiration() throws {
        let suiteName = "ffmini.test.sleeptimer.edge.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var currentDate = Date(timeIntervalSince1970: 1_800_000_000)
        let controller = MockSleepTimerPlaybackController(isPlaying: true, volume: 0.85)
        let manager = SleepTimerManager(userDefaults: defaults, now: { currentDate }, fadeOutDuration: 3.0)
        manager.attachPlaybackController(controller)
        defer { manager.cancel() }

        // 1. Selecting Off mid-fade cancels fade-out and restores pre-fade volume.
        manager.select(.tenMinutes)
        currentDate = currentDate.addingTimeInterval(600)
        manager.evaluateTimer()
        currentDate = currentDate.addingTimeInterval(1.5)
        manager.stepFadeOut()
        XCTAssertTrue(manager.isFadingOut)
        XCTAssertEqual(controller.playerVolumeForSleepTimer, 0.425, accuracy: 0.01)

        manager.select(.off)
        XCTAssertFalse(manager.isFadingOut)
        XCTAssertFalse(manager.isActive)
        XCTAssertEqual(manager.selectedOption, .off)
        XCTAssertNil(manager.endDate)
        XCTAssertEqual(controller.playerVolumeForSleepTimer, 0.85, accuracy: 0.001)
        XCTAssertEqual(controller.pauseCount, 0)

        // 2. Switching presets clears pendingStopAfterCurrentTrack and recalculates endDate.
        manager.stopAfterCurrentTrack = true
        manager.select(.tenMinutes)
        currentDate = currentDate.addingTimeInterval(600)
        manager.evaluateTimer()
        XCTAssertTrue(manager.pendingStopAfterCurrentTrack)

        manager.select(.thirtyMinutes)
        XCTAssertFalse(manager.pendingStopAfterCurrentTrack)
        XCTAssertEqual(manager.selectedOption, .thirtyMinutes)
        XCTAssertEqual(manager.endDate, currentDate.addingTimeInterval(30 * 60))

        // 3. Expiration while already paused clears timer state without altering volume or pausing.
        controller.isPlayingForSleepTimer = false
        controller.playerVolumeForSleepTimer = 0.75
        controller.volumeWriteCount = 0
        manager.stopAfterCurrentTrack = false
        currentDate = currentDate.addingTimeInterval(30 * 60)
        manager.evaluateTimer()

        XCTAssertEqual(manager.selectedOption, .off)
        XCTAssertNil(manager.endDate)
        XCTAssertFalse(manager.isFadingOut)
        XCTAssertFalse(manager.pendingStopAfterCurrentTrack)
        XCTAssertEqual(controller.pauseCount, 0)
        XCTAssertEqual(controller.volumeWriteCount, 0)
        XCTAssertEqual(controller.playerVolumeForSleepTimer, 0.75, accuracy: 0.001)
    }

    // MARK: - Cache Size Presets, Migration, Unlimited Mode & Disk Safety Guard Tests

    @MainActor
    func testCacheSizeOptionMigrationAndDefaults() throws {
        // Legacy MB values map to nearest preset or Unlimited for > 2000 MB.
        XCTAssertEqual(CacheSizeOption.migrated(fromLegacyMB: 100), .mb200)
        XCTAssertEqual(CacheSizeOption.migrated(fromLegacyMB: 250), .mb200)
        XCTAssertEqual(CacheSizeOption.migrated(fromLegacyMB: 500), .mb500)
        XCTAssertEqual(CacheSizeOption.migrated(fromLegacyMB: 750), .mb1000)
        XCTAssertEqual(CacheSizeOption.migrated(fromLegacyMB: 1000), .mb1000)
        XCTAssertEqual(CacheSizeOption.migrated(fromLegacyMB: 2000), .mb2000)
        XCTAssertEqual(CacheSizeOption.migrated(fromLegacyMB: 5000), .unlimited)
        XCTAssertEqual(CacheSizeOption.migrated(fromLegacyMB: 20000), .unlimited)
        XCTAssertEqual(CacheSizeOption.migrated(fromLegacyMB: 0), .mb1000)

        let suiteName = "ffmini.test.cache.migration.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Fresh install defaults to 1000 MB.
        XCTAssertEqual(GoogleDriveService.loadOrMigrateMaxCacheSizeOption(from: defaults), .mb1000)

        // Returning user with legacy 250 MB migrates to 200 MB.
        defaults.set(250, forKey: GoogleDriveService.legacyMaxCacheSizeMBDefaultsKey)
        XCTAssertEqual(GoogleDriveService.loadOrMigrateMaxCacheSizeOption(from: defaults), .mb200)
        XCTAssertEqual(defaults.string(forKey: GoogleDriveService.maxCacheSizeOptionDefaultsKey), CacheSizeOption.mb200.rawValue)

        // Invalid saved string falls back to 1000 MB default.
        defaults.set("invalid_value", forKey: GoogleDriveService.maxCacheSizeOptionDefaultsKey)
        XCTAssertEqual(GoogleDriveService.loadOrMigrateMaxCacheSizeOption(from: defaults), .mb1000)

        // Returning user with legacy 5 GB (5000 MB) migrates to Unlimited.
        defaults.removeObject(forKey: GoogleDriveService.maxCacheSizeOptionDefaultsKey)
        defaults.set(5000, forKey: GoogleDriveService.legacyMaxCacheSizeMBDefaultsKey)
        XCTAssertEqual(GoogleDriveService.loadOrMigrateMaxCacheSizeOption(from: defaults), .unlimited)
    }

    @MainActor
    func testUnlimitedModeDiskSpaceSafetyGuardAndBackupExclusion() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-unlimited-guard-\(UUID().uuidString)", isDirectory: true)
        let cacheDir = tempDir.appendingPathComponent("cache", isDirectory: true)
        let offlineDir = tempDir.appendingPathComponent("DriveOffline", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: offlineDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "ffmini.test.unlimited.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var simulatedAvailableBytes: Int64 = 5_000_000_000 // 5 GB
        let service = GoogleDriveService(
            cacheDirectory: cacheDir,
            documentsDirectory: tempDir,
            userDefaults: defaults,
            availableStorageBytesProvider: { simulatedAvailableBytes }
        )

        // DriveOffline directory under Documents must be excluded from iCloud backup.
        let backupValues = try offlineDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(backupValues.isExcludedFromBackup, true)

        // Seed two offline files (oldest 400 B, newest 400 B).
        let now = Date()
        let oldFile = offlineDir.appendingPathComponent("old-song.mp3")
        let newFile = offlineDir.appendingPathComponent("new-song.mp3")
        try Data(repeating: 0x11, count: 400).write(to: oldFile)
        try Data(repeating: 0x22, count: 400).write(to: newFile)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-300)], ofItemAtPath: oldFile.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-60)], ofItemAtPath: newFile.path)

        // Unlimited skips standard byte-cap eviction when device has plenty of space.
        service.setMaxCacheSizeOption(.unlimited)
        XCTAssertNil(service.maxCacheSizeBytes)
        XCTAssertEqual(service.totalCacheSizeBytes, 800)
        XCTAssertFalse(service.isCachingPausedForLowStorage)

        // Storage drops 300 B below 1 GB -> safety guard evicts oldest track (400 B) and succeeds.
        simulatedAvailableBytes = GoogleDriveService.minimumAvailableStorageBytes - 300
        try service.enforceDiskSpaceSafetyGuard(protectedFileIDs: ["new-song"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newFile.path))
        XCTAssertFalse(service.isCachingPausedForLowStorage)

        // Storage drops well below 1 GB with only protected track left -> pauses caching & throws.
        simulatedAvailableBytes = 500_000_000 // 500 MB
        XCTAssertThrowsError(try service.enforceDiskSpaceSafetyGuard(protectedFileIDs: ["new-song"])) { error in
            guard case GoogleDriveService.DriveError.insufficientStorage = error else {
                XCTFail("Expected DriveError.insufficientStorage, got \(error)")
                return
            }
        }
        XCTAssertTrue(service.isCachingPausedForLowStorage)

        // Footer copy and low-storage (< 2 GB) threshold helper checks.
        XCTAssertEqual(
            SettingsView.storageFooterText(for: .mb1000),
            "Cached and downloaded Google Drive tracks share this cache limit. When full, the least-recently-played tracks are cleared first."
        )
        XCTAssertEqual(
            SettingsView.storageFooterText(for: .unlimited),
            "Cached and downloaded Google Drive tracks have no fixed limit. Caching pauses automatically if device storage drops below 1 GB."
        )
        XCTAssertTrue(SettingsView.isLowDeviceStorage(1_500_000_000))
        XCTAssertFalse(SettingsView.isLowDeviceStorage(2_000_000_000))
    }

    // MARK: - CarPlay Now Playing & Remote Commands Tests

    @MainActor
    func testCarPlayModeButtonUsesSingleUnselectedImageButtonForListLoopAndShuffle() {
        let listLoopButton = CarPlaySceneDelegate.makeModeButton(isShuffleEnabled: false) {}
        XCTAssertTrue(type(of: listLoopButton) == CPNowPlayingImageButton.self)
        XCTAssertFalse(listLoopButton is CPNowPlayingShuffleButton)
        XCTAssertFalse(listLoopButton is CPNowPlayingRepeatButton)
        XCTAssertFalse(listLoopButton.isSelected)
        XCTAssertEqual(listLoopButton.accessibilityLabel, "List Loop")
        XCTAssertEqual(CarPlaySceneDelegate.modeSymbolName(isShuffleEnabled: false), "repeat")
        XCTAssertEqual(listLoopButton.image?.renderingMode, .alwaysTemplate)

        let shuffleButton = CarPlaySceneDelegate.makeModeButton(isShuffleEnabled: true) {}
        XCTAssertTrue(type(of: shuffleButton) == CPNowPlayingImageButton.self)
        XCTAssertFalse(shuffleButton is CPNowPlayingShuffleButton)
        XCTAssertFalse(shuffleButton is CPNowPlayingRepeatButton)
        XCTAssertFalse(shuffleButton.isSelected)
        XCTAssertEqual(shuffleButton.accessibilityLabel, "Shuffle")
        XCTAssertEqual(CarPlaySceneDelegate.modeSymbolName(isShuffleEnabled: true), "shuffle")
        XCTAssertEqual(shuffleButton.image?.renderingMode, .alwaysTemplate)
    }

    @MainActor
    func testAudioPlayerToggleListLoopAndShuffleStaysInSyncWithPlaybackMode() {
        let suiteName = "ffmini.carplay.mode.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tracks = [
            Track(id: "c1", title: "Alpha", artist: "Artist A", source: .localFile),
            Track(id: "c2", title: "Beta", artist: "Artist B", source: .localFile),
            Track(id: "c3", title: "Gamma", artist: "Artist C", source: .localFile)
        ]

        let player = AudioPlayerService(userDefaults: defaults)
        player.play(track: tracks[1], in: tracks)
        player.pause()

        // Default is List Loop (.list).
        XCTAssertEqual(player.queue.playbackMode, .list)
        XCTAssertFalse(player.queue.isShuffleEnabled)
        XCTAssertEqual(player.queue.repeatMode, .all)

        // Toggle -> Shuffle (.shuffle), preserving current track.
        player.toggleListLoopAndShuffle()
        XCTAssertEqual(player.queue.playbackMode, .shuffle)
        XCTAssertTrue(player.queue.isShuffleEnabled)
        XCTAssertEqual(player.queue.repeatMode, .all)
        XCTAssertEqual(player.currentTrack?.id, "c2")

        // Toggle -> List Loop (.list), preserving current track.
        player.toggleListLoopAndShuffle()
        XCTAssertEqual(player.queue.playbackMode, .list)
        XCTAssertFalse(player.queue.isShuffleEnabled)
        XCTAssertEqual(player.queue.repeatMode, .all)
        XCTAssertEqual(player.currentTrack?.id, "c2")

        // If iPhone was in Single Song mode (.single), CarPlay 2-state toggle switches cleanly to Shuffle, then List Loop.
        player.setPlaybackMode(.single)
        XCTAssertEqual(player.queue.playbackMode, .single)
        player.toggleListLoopAndShuffle()
        XCTAssertEqual(player.queue.playbackMode, .shuffle)
        XCTAssertTrue(player.queue.isShuffleEnabled)
        player.toggleListLoopAndShuffle()
        XCTAssertEqual(player.queue.playbackMode, .list)
        XCTAssertFalse(player.queue.isShuffleEnabled)
        XCTAssertEqual(player.queue.repeatMode, .all)
    }

    @MainActor
    func testRemoteCommandCenterEnablesTransportAndDisablesUnusedCommands() {
        let suiteName = "ffmini.carplay.commands.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        _ = AudioPlayerService(userDefaults: defaults)
        let commandCenter = MPRemoteCommandCenter.shared()

        // Enabled transport controls.
        XCTAssertTrue(commandCenter.playCommand.isEnabled)
        XCTAssertTrue(commandCenter.pauseCommand.isEnabled)
        XCTAssertTrue(commandCenter.togglePlayPauseCommand.isEnabled)
        XCTAssertTrue(commandCenter.nextTrackCommand.isEnabled)
        XCTAssertTrue(commandCenter.previousTrackCommand.isEnabled)

        // Explicitly disabled unused commands.
        XCTAssertFalse(commandCenter.skipForwardCommand.isEnabled)
        XCTAssertFalse(commandCenter.skipBackwardCommand.isEnabled)
        XCTAssertFalse(commandCenter.seekForwardCommand.isEnabled)
        XCTAssertFalse(commandCenter.seekBackwardCommand.isEnabled)
        XCTAssertFalse(commandCenter.changePlaybackRateCommand.isEnabled)
        XCTAssertFalse(commandCenter.ratingCommand.isEnabled)
        XCTAssertFalse(commandCenter.likeCommand.isEnabled)
        XCTAssertFalse(commandCenter.dislikeCommand.isEnabled)
        XCTAssertFalse(commandCenter.bookmarkCommand.isEnabled)
    }

    @MainActor
    func testRestoreLastPlaybackStatePublishesNowPlayingInfoAndFallbackStartsFromIdle() throws {
        let suiteName = "ffmini.carplay.nowplaying.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tracks = [
            Track(id: "r1", title: "Midnight Drive", artist: "Synthwave", duration: 215, source: .localFile),
            Track(id: "r2", title: "Highway Lights", artist: "Nightliner", duration: 190, source: .localFile)
        ]

        let persisted = PersistedPlaybackState(
            trackID: "r1",
            position: 42,
            duration: 215,
            isShuffleEnabled: false,
            repeatMode: .all
        )
        defaults.set(try JSONEncoder().encode(persisted), forKey: AudioPlayerService.persistedPlaybackStateDefaultsKey)

        let player = AudioPlayerService(userDefaults: defaults)
        XCTAssertTrue(player.restoreLastPlaybackState(from: tracks))

        let info = try XCTUnwrap(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Midnight Drive")
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, "Synthwave")
        XCTAssertNil(info[MPMediaItemPropertyAlbumTitle])
        XCTAssertNotNil(info[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork)
        XCTAssertEqual(info[MPMediaItemPropertyPlaybackDuration] as? TimeInterval ?? 0, 215, accuracy: 0.01)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? TimeInterval ?? 0, 42, accuracy: 0.01)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0.0)

        // Fresh player with no restored track starts from fallbackTrackProvider when Play is triggered.
        let freshSuite = "ffmini.carplay.fallback.\(UUID().uuidString)"
        let freshDefaults = UserDefaults(suiteName: freshSuite)!
        defer { freshDefaults.removePersistentDomain(forName: freshSuite) }

        let freshPlayer = AudioPlayerService(userDefaults: freshDefaults)
        freshPlayer.setFallbackTrackProvider { tracks }
        XCTAssertNil(freshPlayer.currentTrack)

        freshPlayer.resume()
        XCTAssertEqual(freshPlayer.currentTrack?.id, "r1")
        freshPlayer.pause()
    }

    @MainActor
    func testCarPlayColdLaunchAutoStartsRestoredTrackAndPreservesActivePausedSession() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-carplay-cold-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let audioURL = tempDir.appendingPathComponent("carplay-song.mp3")
        try Data([0x49, 0x44, 0x33, 0x03, 0x00]).write(to: audioURL)

        let suiteName = "ffmini.carplay.coldstart.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let track = Track(
            id: "gdrive-cp-1",
            title: "Night Cruise",
            artist: "FM-84",
            duration: 210,
            source: .googleDrive,
            driveFileId: "cp-1",
            fileExtension: "mp3"
        )
        let persisted = PersistedPlaybackState(
            trackID: track.id,
            position: 15,
            duration: 210,
            isShuffleEnabled: false,
            repeatMode: .all
        )
        defaults.set(try JSONEncoder().encode(persisted), forKey: AudioPlayerService.persistedPlaybackStateDefaultsKey)

        let resolver = MockDriveAudioResolver { _, _ in audioURL }
        let player = AudioPlayerService(driveResolver: resolver, userDefaults: defaults)
        defer {
            player.setCarPlayConnected(false)
            player.pause()
        }

        XCTAssertTrue(player.restoreLastPlaybackState(from: [track]))
        XCTAssertEqual(player.status, .paused)
        XCTAssertFalse(player.isAudioSessionActive)

        // Simulate locked iPhone cold-launching from CarPlay.
        player.setAppInForeground(false)
        player.setCarPlayConnected(true)
        XCTAssertTrue(player.startCarPlayPlaybackIfNeeded())

        for _ in 0..<40 where !player.isPlaying {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(player.status, .playing)
        XCTAssertTrue(player.isAudioSessionActive)
        XCTAssertFalse(player.startCarPlayPlaybackIfNeeded())

        // Pausing in CarPlay while phone is locked keeps AVAudioSession active and does not auto-unpause.
        player.pause()
        XCTAssertEqual(player.status, .paused)
        XCTAssertTrue(player.isAudioSessionActive)
        XCTAssertFalse(player.startCarPlayPlaybackIfNeeded())
        XCTAssertEqual(player.status, .paused)

        // Disconnecting CarPlay while paused in background deactivates AVAudioSession.
        player.setCarPlayConnected(false)
        XCTAssertFalse(player.isAudioSessionActive)

        // Reconnecting CarPlay later resumes cleanly when CarPlay becomes active again.
        player.setCarPlayConnected(true)
        XCTAssertTrue(player.startCarPlayPlaybackIfNeeded())
        XCTAssertEqual(player.status, .playing)
    }

    @MainActor
    func testCarPlayColdLaunchStartsFallbackLibraryWhenNoPersistedStateExists() {
        let suiteName = "ffmini.carplay.coldfallback.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let emptyPlayer = AudioPlayerService(userDefaults: defaults)
        emptyPlayer.setFallbackTrackProvider { [] }
        emptyPlayer.setCarPlayConnected(true)
        XCTAssertFalse(emptyPlayer.startCarPlayPlaybackIfNeeded())
        XCTAssertEqual(emptyPlayer.status, .idle)

        let tracks = [
            Track(id: "cf-1", title: "First Song", artist: "Artist 1", source: .localFile),
            Track(id: "cf-2", title: "Second Song", artist: "Artist 2", source: .localFile)
        ]
        let player = AudioPlayerService(userDefaults: defaults)
        defer {
            player.setCarPlayConnected(false)
            player.pause()
        }
        player.setFallbackTrackProvider { tracks }
        player.setCarPlayConnected(true)

        XCTAssertTrue(player.startCarPlayPlaybackIfNeeded())
        XCTAssertEqual(player.currentTrack?.id, "cf-1")
    }

    @MainActor
    func testGoogleDriveServiceAwaitsEnsureSignedInHandlerBeforeFailingNotSignedIn() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-drive-auth-hook-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = GoogleDriveService(
            cacheDirectory: tempDir.appendingPathComponent("cache"),
            documentsDirectory: tempDir
        )
        var restoreAttempts = 0
        service.setEnsureSignedInHandler {
            restoreAttempts += 1
        }

        let uncachedTrack = Track(
            id: "gdrive-uncached-auth",
            title: "Uncached Track",
            source: .googleDrive,
            driveFileId: "uncached-auth-file",
            fileExtension: "mp3"
        )

        do {
            _ = try await service.resolvePlayableURL(for: uncachedTrack) { _ in }
            XCTFail("Expected DriveError.notSignedIn when no Google user is restored")
        } catch let error as GoogleDriveService.DriveError {
            if case .notSignedIn = error {
                XCTAssertEqual(restoreAttempts, 1)
            } else {
                XCTFail("Unexpected DriveError: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testMiniPlayerShowsOnlyWhenLibraryTabIsActive() {
        XCTAssertTrue(AppTab.library.showsMiniPlayer)
        XCTAssertFalse(AppTab.settings.showsMiniPlayer)
    }

    @MainActor
    func testClearCacheForSpecificDriveFileIDsKeepsOtherFilesAndAlbumEntries() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-selective-cache-\(UUID().uuidString)", isDirectory: true)
        let cacheDir = tempRoot.appendingPathComponent("Cache", isDirectory: true)
        let docsDir = tempRoot.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let suiteName = "ffmini.selective.cache.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let library = LocalMusicLibraryService(baseDirectory: docsDir)
        let driveService = GoogleDriveService(
            cacheDirectory: cacheDir,
            documentsDirectory: docsDir,
            libraryService: library,
            userDefaults: defaults
        )

        let offlineDir = docsDir.appendingPathComponent("DriveOffline", isDirectory: true)
        try FileManager.default.createDirectory(at: offlineDir, withIntermediateDirectories: true)

        // Create cached file-1, offline file-2, and cached file-3.
        let file1CacheURL = cacheDir.appendingPathComponent("file-1.mp3")
        let file2OfflineURL = offlineDir.appendingPathComponent("file-2.mp3")
        let file3CacheURL = cacheDir.appendingPathComponent("file-3.mp3")
        try Data(repeating: 0xAA, count: 1024).write(to: file1CacheURL)
        try Data(repeating: 0xBB, count: 2048).write(to: file2OfflineURL)
        try Data(repeating: 0xCC, count: 512).write(to: file3CacheURL)

        let album = DriveAlbum(
            id: "album-1",
            name: "Drive Mix",
            items: [
                DriveItem(id: "file-1", name: "Song One.mp3", mimeType: "audio/mpeg", size: 1024, modifiedTime: nil, fileExtension: "mp3"),
                DriveItem(id: "file-2", name: "Song Two.mp3", mimeType: "audio/mpeg", size: 2048, modifiedTime: nil, fileExtension: "mp3"),
                DriveItem(id: "file-3", name: "Song Three.mp3", mimeType: "audio/mpeg", size: 512, modifiedTime: nil, fileExtension: "mp3")
            ],
            dateAdded: Date(),
            lastRefreshed: Date()
        )
        driveService.saveDriveAlbum(album)

        let offlineTrack2 = Track(
            id: "gdrive-file-2",
            title: "Song Two",
            source: .googleDrive,
            localRelativePath: "DriveOffline/file-2.mp3",
            driveFileId: "file-2"
        )
        let localTrack = Track(
            id: "local-1",
            title: "Local Song",
            source: .localFile
        )
        library.registerOfflineDriveTrack(offlineTrack2)
        library.registerOfflineDriveTrack(localTrack)
        driveService.refreshStorageIndexes()

        XCTAssertTrue(driveService.isCached(fileId: "file-1"))
        XCTAssertTrue(driveService.isDownloadedOffline(fileId: "file-2"))
        XCTAssertTrue(driveService.isCached(fileId: "file-3"))

        let clearedCount = driveService.clearCache(forFileIDs: ["file-1", "file-2", "nonexistent"])
        XCTAssertEqual(clearedCount, 2)

        XCTAssertFalse(driveService.isCached(fileId: "file-1"))
        XCTAssertFalse(driveService.isDownloadedOffline(fileId: "file-2"))
        XCTAssertTrue(driveService.isCached(fileId: "file-3"))

        XCTAssertFalse(FileManager.default.fileExists(atPath: file1CacheURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file2OfflineURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file3CacheURL.path))

        // Album tracks are preserved so tracks remain streamable in Library; local tracks untouched.
        XCTAssertEqual(driveService.driveAlbums.first?.items.count, 3)
        XCTAssertFalse(library.tracks.contains(where: { $0.id == "gdrive-file-2" }))
        XCTAssertTrue(library.tracks.contains(where: { $0.id == "local-1" }))
    }

    @MainActor
    func testBatchMoveToDeletedMovesMultipleTracksAndDeduplicates() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-batch-delete-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let library = LocalMusicLibraryService(baseDirectory: tempRoot)

        let local1 = Track(id: "local-a", title: "Local A", source: .localFile)
        let local2 = Track(id: "local-b", title: "Local B", source: .localFile)
        library.registerOfflineDriveTrack(local1)
        library.registerOfflineDriveTrack(local2)

        let driveItem = DriveItem(id: "d-1", name: "Cloud Track.mp3", mimeType: "audio/mpeg", size: 4096, modifiedTime: nil, fileExtension: "mp3")
        let driveTrack = driveItem.toTrack(albumName: "Cloud")

        library.moveToDeleted([
            (track: local1, driveItem: nil, sourceDriveAlbumID: nil),
            (track: driveTrack, driveItem: driveItem, sourceDriveAlbumID: "album-cloud"),
            (track: local1, driveItem: nil, sourceDriveAlbumID: nil) // duplicate should be ignored
        ])

        XCTAssertEqual(library.tracks.map(\.id), ["local-b"])
        XCTAssertEqual(library.deletedTracks.count, 2)
        XCTAssertTrue(library.isTrackDeleted(id: "local-a"))
        XCTAssertTrue(library.isTrackDeleted(id: "gdrive-d-1"))
        XCTAssertTrue(library.isDriveFileDeleted("d-1"))

        library.restoreAllDeletedTracks()
        XCTAssertTrue(library.deletedTracks.isEmpty)
        XCTAssertEqual(Set(library.tracks.map(\.id)), Set(["local-a", "local-b"]))
    }

    // MARK: - Music Sharing Tests

    func testShareLinkParserExtractsHashFromUniversalLinksAndCustomScheme() {
        let validHash = "k9xP2mV8qR4tL7wN3zB6cF"

        XCTAssertEqual(
            ShareLinkParser.extractHashID(from: URL(string: "https://music.ffmini.com/s/\(validHash)")!),
            validHash
        )
        XCTAssertEqual(
            ShareLinkParser.extractHashID(from: URL(string: "https://music.ffmini.com/s/\(validHash)/?utm=test")!),
            validHash
        )
        XCTAssertEqual(
            ShareLinkParser.extractHashID(from: URL(string: "ffminimusic://share/\(validHash)")!),
            validHash
        )
        XCTAssertEqual(
            ShareLinkParser.extractHashID(from: URL(string: "ffminimusic://s/\(validHash)")!),
            validHash
        )

        // Reject invalid hosts, paths, and short/unsafe hash IDs
        XCTAssertNil(ShareLinkParser.extractHashID(from: URL(string: "https://evil.example.com/s/\(validHash)")!))
        XCTAssertNil(ShareLinkParser.extractHashID(from: URL(string: "https://music.ffmini.com/privacy")!))
        XCTAssertNil(ShareLinkParser.extractHashID(from: URL(string: "https://music.ffmini.com/s/short")!))
        XCTAssertNil(ShareLinkParser.extractHashID(from: URL(string: "ffminimusic://other/\(validHash)")!))
    }

    func testPublicDriveDownloadHelperBuildsDirectURLAndParsesVirusScanForm() {
        let url = PublicDriveDownloadHelper.directDownloadURL(fileId: "1AbCdEfGhIjKlMnOp")
        XCTAssertEqual(
            url?.absoluteString,
            "https://drive.usercontent.google.com/download?id=1AbCdEfGhIjKlMnOp&export=download&confirm=t"
        )

        XCTAssertTrue(
            PublicDriveDownloadHelper.isLikelyHTMLResponse(
                contentType: "text/html; charset=utf-8",
                prefixBytes: Data()
            )
        )
        XCTAssertTrue(
            PublicDriveDownloadHelper.isLikelyHTMLResponse(
                contentType: "application/octet-stream",
                prefixBytes: Data("<!DOCTYPE html><html></html>".utf8)
            )
        )
        XCTAssertFalse(
            PublicDriveDownloadHelper.isLikelyHTMLResponse(
                contentType: "audio/mpeg",
                prefixBytes: Data([0x49, 0x44, 0x33, 0x04])
            )
        )

        let html = """
        <html><body>
        <form id="download-form" action="https://drive.usercontent.google.com/download" method="get">
          <input type="hidden" name="id" value="1LargeFlacFileID">
          <input type="hidden" name="export" value="download">
          <input type="hidden" name="confirm" value="t">
          <input type="hidden" name="uuid" value="abc-123-uuid">
        </form>
        </body></html>
        """
        let confirmURL = PublicDriveDownloadHelper.extractVirusScanConfirmationURL(from: html)
        XCTAssertNotNil(confirmURL)
        let components = URLComponents(url: confirmURL!, resolvingAgainstBaseURL: false)
        let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["id"], "1LargeFlacFileID")
        XCTAssertEqual(query["confirm"], "t")
        XCTAssertEqual(query["uuid"], "abc-123-uuid")
    }

    func testSharedMusicManifestRoundTripAndUploadFilenameResolution() throws {
        let item = DriveItem(
            id: "drive-file-123",
            name: "01 Sunset.flac",
            mimeType: "audio/flac",
            size: 18_500_000,
            modifiedTime: nil,
            fileExtension: "flac"
        )
        let sharedTrack = SharedTrackItem(from: item)
        let manifest = SharedMusicManifest(name: "Weekend Mix", tracks: [sharedTrack])

        let encoded = try MusicShareService.encodeManifest(manifest)
        let decoded = MusicShareService.decodeManifest(from: encoded)

        XCTAssertEqual(decoded?.name, "Weekend Mix")
        XCTAssertEqual(decoded?.tracks.count, 1)
        XCTAssertEqual(decoded?.tracks.first?.id, "drive-file-123")
        XCTAssertEqual(decoded?.totalSizeBytes, 18_500_000)

        // Legacy manifests that still include `madePublicByApp` decode cleanly.
        let legacyJSON = """
        {
          "version": 1,
          "name": "Legacy Mix",
          "createdAt": "2027-01-01T00:00:00Z",
          "updatedAt": "2027-01-01T00:00:00Z",
          "tracks": [
            {
              "id": "legacy-track-1",
              "name": "Legacy.mp3",
              "title": "Legacy",
              "mimeType": "audio/mpeg",
              "size": 1024,
              "fileExtension": "mp3",
              "madePublicByApp": false
            }
          ]
        }
        """
        let decodedLegacy = MusicShareService.decodeManifest(from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy?.name, "Legacy Mix")
        XCTAssertEqual(decodedLegacy?.tracks.map(\.id), ["legacy-track-1"])

        let noExtTrack = SharedTrackItem(
            id: "f2",
            name: "Demo Track",
            title: "Demo Track",
            mimeType: "audio/mpeg",
            size: 1024,
            fileExtension: "mp3"
        )
        XCTAssertEqual(MusicShareService.resolvedUploadFilename(for: noExtTrack), "Demo Track.mp3")
    }

    func testDriveBatchHTTPBuildAndParseMultipartResponses() throws {
        let postBody = Data(#"{"allowFileDiscovery":false,"role":"reader","type":"anyone"}"#.utf8)
        let requests = [
            DriveBatchHTTP.SubRequest(
                contentID: "get-0",
                method: "GET",
                pathAndQuery: "/drive/v3/files/file-1/permissions?fields=permissions(id,type,role)&supportsAllDrives=true"
            ),
            DriveBatchHTTP.SubRequest(
                contentID: "post-1",
                method: "POST",
                pathAndQuery: "/drive/v3/files/file-2/permissions?supportsAllDrives=true",
                body: postBody,
                contentType: "application/json; charset=UTF-8"
            )
        ]

        let multipart = DriveBatchHTTP.buildMultipartBody(requests: requests, boundary: "test-boundary")
        let multipartString = try XCTUnwrap(String(data: multipart, encoding: .utf8))
        XCTAssertTrue(multipartString.contains("--test-boundary\r\n"))
        XCTAssertTrue(multipartString.contains("Content-ID: <get-0>\r\n"))
        XCTAssertTrue(multipartString.contains("GET /drive/v3/files/file-1/permissions"))
        XCTAssertTrue(multipartString.contains("Content-ID: <post-1>\r\n"))
        XCTAssertTrue(multipartString.contains("POST /drive/v3/files/file-2/permissions"))
        XCTAssertTrue(multipartString.contains("--test-boundary--\r\n"))

        XCTAssertEqual(
            DriveBatchHTTP.extractBoundary(fromContentType: #"multipart/mixed; boundary="batch_abc123""#),
            "batch_abc123"
        )
        XCTAssertEqual(
            DriveBatchHTTP.extractBoundary(fromContentType: "multipart/mixed; boundary=batch_plain_999"),
            "batch_plain_999"
        )
        XCTAssertEqual(DriveBatchHTTP.normalizeResponseContentID("<response-get-0>"), "get-0")
        XCTAssertEqual(DriveBatchHTTP.normalizeResponseContentID("response-post-1"), "post-1")
        XCTAssertEqual(DriveBatchHTTP.normalizeResponseContentID("del-2"), "del-2")

        let responsePayload = """
        --batch_resp_1\r
        Content-Type: application/http\r
        Content-ID: <response-get-0>\r
        \r
        HTTP/1.1 200 OK\r
        Content-Type: application/json; charset=UTF-8\r
        \r
        {"permissions":[{"id":"anyoneWithLink","type":"anyone","role":"reader"}]}\r
        --batch_resp_1\r
        Content-Type: application/http\r
        Content-ID: response-del-1\r
        \r
        HTTP/1.1 204 No Content\r
        \r
        --batch_resp_1\r
        Content-Type: application/http\r
        Content-ID: <response-del-2>\r
        \r
        HTTP/1.1 404 Not Found\r
        Content-Type: application/json\r
        \r
        {"error":{"code":404,"message":"Permission not found"}}\r
        --batch_resp_1--\r
        """

        let parsed = DriveBatchHTTP.parseMultipartResponse(
            data: Data(responsePayload.utf8),
            boundary: "batch_resp_1"
        )
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0].contentID, "get-0")
        XCTAssertEqual(parsed[0].statusCode, 200)
        XCTAssertTrue(String(data: parsed[0].body, encoding: .utf8)?.contains("anyoneWithLink") == true)
        XCTAssertEqual(parsed[1].contentID, "del-1")
        XCTAssertEqual(parsed[1].statusCode, 204)
        XCTAssertEqual(parsed[2].contentID, "del-2")
        XCTAssertEqual(parsed[2].statusCode, 404)
    }

    @MainActor
    func testDriveBatchPermissionsChunksLargeTrackLists() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-batch-chunk-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDriveURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        var batchCallCount = 0
        var publicPermissionByFileID: [String: String] = [
            "file-0": "anyoneWithLink",
            "file-52": "anyone"
        ]
        var createdIDs = Set<String>()
        var deletedPermissions: [String: String] = [:]

        MockDriveURLProtocol.handler = { request in
            let url = request.url!
            guard request.httpMethod == "POST", url.path == "/batch/drive/v3" else {
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
            }
            batchCallCount += 1
            return Self.handleMockDriveBatchRequest(
                request: request,
                publicPermissionIDProvider: { publicPermissionByFileID[$0] },
                onCreatedPermission: { fileID in
                    createdIDs.insert(fileID)
                    publicPermissionByFileID[fileID] = "anyoneWithLink"
                },
                onDeletedPermission: { fileID, permissionID in
                    deletedPermissions[fileID] = permissionID
                    publicPermissionByFileID.removeValue(forKey: fileID)
                }
            )
        }
        defer { MockDriveURLProtocol.handler = nil }

        let drive = GoogleDriveService(
            cacheDirectory: tempRoot.appendingPathComponent("Cache", isDirectory: true),
            documentsDirectory: tempRoot,
            session: mockSession,
            accessTokenProvider: { "mock-access-token" }
        )

        // 55 files (> maxBatchSize of 50) -> 2 GET batches + 2 POST batches = 4 batch calls total (vs 110 single calls).
        let fileIDs = (0..<55).map { "file-\($0)" }
        try await drive.ensurePublicReadPermissions(fileIds: fileIDs)
        XCTAssertEqual(batchCallCount, 4)
        XCTAssertEqual(createdIDs.count, 53)
        XCTAssertFalse(createdIDs.contains("file-0"))
        XCTAssertFalse(createdIDs.contains("file-52"))

        // Batch removal of 55 files -> 2 GET batches + 2 DELETE batches = 4 batch calls,
        // removing both `"anyoneWithLink"` and `"anyone"` permission IDs.
        batchCallCount = 0
        await drive.removePublicReadPermissions(fileIds: fileIDs)
        XCTAssertEqual(batchCallCount, 4)
        XCTAssertEqual(deletedPermissions.count, 55)
        XCTAssertEqual(deletedPermissions["file-0"], "anyoneWithLink")
        XCTAssertEqual(deletedPermissions["file-52"], "anyone")
        XCTAssertTrue(publicPermissionByFileID.isEmpty)
    }

    @MainActor
    func testMusicShareServiceSaveAndStopSharingMakesAllTracksPrivate() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-share-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDriveURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        var publicPermissionByFileID: [String: String] = [
            "track-already-public": "anyone"
        ]
        var deletedPermissionFileIDs: [String] = []
        var deletedPermissionIDsByFile: [String: String] = [:]
        var createdPermissionFileIDs: [String] = []
        var batchEndpointCallCount = 0
        var deletedBackendShare = false
        var deletedManifestFileID: String?

        MockDriveURLProtocol.handler = { request in
            let url = request.url!
            let path = url.path
            let method = request.httpMethod ?? "GET"

            if method == "POST", path == "/batch/drive/v3" {
                batchEndpointCallCount += 1
                return Self.handleMockDriveBatchRequest(
                    request: request,
                    publicPermissionIDProvider: { publicPermissionByFileID[$0] },
                    onCreatedPermission: { fileID in
                        createdPermissionFileIDs.append(fileID)
                        publicPermissionByFileID[fileID] = "anyoneWithLink"
                    },
                    onDeletedPermission: { fileID, permissionID in
                        deletedPermissionFileIDs.append(fileID)
                        deletedPermissionIDsByFile[fileID] = permissionID
                        publicPermissionByFileID.removeValue(forKey: fileID)
                    }
                )
            }

            // Single-file permission calls (e.g. manifest-file-999 or single-track privatization).
            if method == "GET", path.hasSuffix("/permissions") {
                let parts = path.split(separator: "/").map(String.init)
                let fileID = parts.count >= 2 ? parts[parts.count - 2] : ""
                let body: String
                if let permID = publicPermissionByFileID[fileID] {
                    body = #"{"permissions":[{"id":"\#(permID)","type":"anyone","role":"reader"}]}"#
                } else {
                    body = #"{"permissions":[{"id":"owner","type":"user","role":"owner"}]}"#
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }

            if method == "POST", path.hasSuffix("/permissions") {
                let parts = path.split(separator: "/").map(String.init)
                if parts.count >= 2 {
                    let fileID = parts[parts.count - 2]
                    createdPermissionFileIDs.append(fileID)
                    publicPermissionByFileID[fileID] = "anyoneWithLink"
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"id":"anyoneWithLink"}"#.utf8))
            }

            if method == "DELETE" {
                let parts = path.split(separator: "/").map(String.init)
                if parts.count >= 3, parts[parts.count - 2] == "permissions" {
                    let fileID = parts[parts.count - 3]
                    let permissionID = parts[parts.count - 1]
                    deletedPermissionFileIDs.append(fileID)
                    deletedPermissionIDsByFile[fileID] = permissionID
                    publicPermissionByFileID.removeValue(forKey: fileID)
                    return (HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!, Data())
                }
            }

            // Folder lookup / creation
            if method == "GET", path == "/drive/v3/files" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"files":[{"id":"share-folder-1","name":"FFmini Music Shares"}]}"#.utf8))
            }

            // Multipart manifest upload
            if method == "POST", path == "/upload/drive/v3/files" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"id":"manifest-file-999"}"#.utf8))
            }

            // Delete manifest file
            if method == "DELETE", path == "/drive/v3/files/manifest-file-999" {
                deletedManifestFileID = "manifest-file-999"
                return (HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!, Data())
            }

            // Backend PUT /api/share
            if method == "PUT", path == "/api/share" {
                let response = """
                {"share":{"hashId":"hash1234567890ab","shareUrl":"https://music.ffmini.com/s/hash1234567890ab","name":"Morning Commute","manifestFileId":"manifest-file-999","trackCount":2,"createdAt":"2027-01-01T00:00:00Z","updatedAt":"2027-01-01T00:00:00Z"}}
                """
                return (HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: nil)!, Data(response.utf8))
            }

            // Backend DELETE /api/share
            if method == "DELETE", path == "/api/share" {
                deletedBackendShare = true
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"deleted":true}"#.utf8))
            }

            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { MockDriveURLProtocol.handler = nil }

        let auth = GoogleAuthService(config: AppConfig(googleClientID: "", googleReversedClientID: nil))
        let drive = GoogleDriveService(
            cacheDirectory: tempRoot.appendingPathComponent("Cache", isDirectory: true),
            documentsDirectory: tempRoot,
            session: mockSession,
            accessTokenProvider: { "mock-access-token" }
        )
        let shareService = MusicShareService(
            authService: auth,
            driveService: drive,
            session: mockSession,
            documentsDirectory: tempRoot,
            idTokenProvider: { "mock-id-token" }
        )

        let tracks = [
            DriveItem(id: "track-private", name: "Private.mp3", mimeType: "audio/mpeg", size: 3000, modifiedTime: nil, fileExtension: "mp3"),
            DriveItem(id: "track-already-public", name: "Public.mp3", mimeType: "audio/mpeg", size: 4000, modifiedTime: nil, fileExtension: "mp3")
        ]

        let record = try await shareService.saveShare(name: "Morning Commute", selectedItems: tracks)
        XCTAssertEqual(record.hashId, "hash1234567890ab")
        XCTAssertTrue(shareService.isSharingActive)
        XCTAssertEqual(shareService.activeSharedTrackCount, 2)
        XCTAssertGreaterThanOrEqual(batchEndpointCallCount, 2)
        XCTAssertTrue(createdPermissionFileIDs.contains("track-private"))
        XCTAssertFalse(createdPermissionFileIDs.contains("track-already-public"))
        XCTAssertTrue(createdPermissionFileIDs.contains("manifest-file-999"))

        // Stopping sharing always makes ALL shared tracks private, even tracks that were originally public.
        try await shareService.stopSharing()
        XCTAssertTrue(deletedBackendShare)
        XCTAssertEqual(deletedManifestFileID, "manifest-file-999")
        XCTAssertEqual(Set(deletedPermissionFileIDs), Set(["track-private", "track-already-public"]))
        XCTAssertEqual(deletedPermissionIDsByFile["track-private"], "anyoneWithLink")
        XCTAssertEqual(deletedPermissionIDsByFile["track-already-public"], "anyone")
        XCTAssertFalse(shareService.isSharingActive)
    }

    @MainActor
    func testMusicShareServiceRemoveSharedTrackUpdatesManifestAndMakesTrackPrivate() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-share-remove-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDriveURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        var publicPermissionByFileID: [String: String] = [
            "track-already-public": "anyone"
        ]
        var deletedPermissionFileIDs: [String] = []
        var putCallCount = 0

        MockDriveURLProtocol.handler = { request in
            let url = request.url!
            let path = url.path
            let method = request.httpMethod ?? "GET"

            if method == "POST", path == "/batch/drive/v3" {
                return Self.handleMockDriveBatchRequest(
                    request: request,
                    publicPermissionIDProvider: { publicPermissionByFileID[$0] },
                    onCreatedPermission: { fileID in
                        publicPermissionByFileID[fileID] = "anyoneWithLink"
                    },
                    onDeletedPermission: { fileID, _ in
                        deletedPermissionFileIDs.append(fileID)
                        publicPermissionByFileID.removeValue(forKey: fileID)
                    }
                )
            }

            if method == "GET", path.hasSuffix("/permissions") {
                let parts = path.split(separator: "/").map(String.init)
                let fileID = parts.count >= 2 ? parts[parts.count - 2] : ""
                let body: String
                if let permID = publicPermissionByFileID[fileID] {
                    body = #"{"permissions":[{"id":"\#(permID)","type":"anyone","role":"reader"}]}"#
                } else {
                    body = #"{"permissions":[{"id":"owner","type":"user","role":"owner"}]}"#
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }

            if method == "POST", path.hasSuffix("/permissions") {
                let parts = path.split(separator: "/").map(String.init)
                if parts.count >= 2 {
                    publicPermissionByFileID[parts[parts.count - 2]] = "anyoneWithLink"
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"id":"anyoneWithLink"}"#.utf8))
            }

            if method == "DELETE" {
                let parts = path.split(separator: "/").map(String.init)
                if parts.count >= 3, parts[parts.count - 2] == "permissions" {
                    let fileID = parts[parts.count - 3]
                    deletedPermissionFileIDs.append(fileID)
                    publicPermissionByFileID.removeValue(forKey: fileID)
                    return (HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!, Data())
                }
            }

            if method == "GET", path == "/drive/v3/files" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"files":[{"id":"share-folder-1","name":"FFmini Music Shares"}]}"#.utf8))
            }

            if (method == "POST" || method == "PATCH"), path.hasPrefix("/upload/drive/v3/files") {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"id":"manifest-file-999"}"#.utf8))
            }

            if method == "PUT", path == "/api/share" {
                putCallCount += 1
                let count = putCallCount == 1 ? 2 : 1
                let response = """
                {"share":{"hashId":"hash1234567890ab","shareUrl":"https://music.ffmini.com/s/hash1234567890ab","name":"Morning Commute","manifestFileId":"manifest-file-999","trackCount":\(count),"createdAt":"2027-01-01T00:00:00Z","updatedAt":"2027-01-01T00:00:00Z"}}
                """
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(response.utf8))
            }

            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { MockDriveURLProtocol.handler = nil }

        let auth = GoogleAuthService(config: AppConfig(googleClientID: "", googleReversedClientID: nil))
        let drive = GoogleDriveService(
            cacheDirectory: tempRoot.appendingPathComponent("Cache", isDirectory: true),
            documentsDirectory: tempRoot,
            session: mockSession,
            accessTokenProvider: { "mock-access-token" }
        )
        let shareService = MusicShareService(
            authService: auth,
            driveService: drive,
            session: mockSession,
            documentsDirectory: tempRoot,
            idTokenProvider: { "mock-id-token" }
        )

        let tracks = [
            DriveItem(id: "track-private", name: "Private.mp3", mimeType: "audio/mpeg", size: 3000, modifiedTime: nil, fileExtension: "mp3"),
            DriveItem(id: "track-already-public", name: "Public.mp3", mimeType: "audio/mpeg", size: 4000, modifiedTime: nil, fileExtension: "mp3")
        ]

        _ = try await shareService.saveShare(name: "Morning Commute", selectedItems: tracks)
        XCTAssertEqual(shareService.activeSharedTrackCount, 2)
        XCTAssertTrue(shareService.removingTrackIDs.isEmpty)

        // Removing a track always makes it private even if it was originally public before sharing.
        let updated = try await shareService.removeSharedTrack(id: "track-already-public")
        XCTAssertEqual(updated.trackCount, 1)
        XCTAssertEqual(shareService.activeSharedTrackCount, 1)
        XCTAssertTrue(shareService.removingTrackIDs.isEmpty)
        XCTAssertEqual(shareService.currentManifest?.tracks.map(\.id), ["track-private"])
        XCTAssertEqual(deletedPermissionFileIDs, ["track-already-public"])
    }

    // MARK: - Local Music Upload to Google Drive Tests

    func testUploadFileNameAndMimeTypeGeneration() {
        let withArtist = Track(
            title: "晴天",
            artist: "周杰伦",
            source: .localFile,
            localRelativePath: "LocalMusic/abc-123.mp3",
            fileExtension: "mp3"
        )
        XCTAssertEqual(GoogleDriveService.uploadFileName(for: withArtist), "周杰伦 - 晴天.mp3")
        XCTAssertEqual(GoogleDriveService.uploadMimeType(for: withArtist), "audio/mpeg")

        let titleAlreadyHasArtist = Track(
            title: "Coldplay - Yellow",
            artist: "Coldplay",
            source: .localFile,
            localRelativePath: "LocalMusic/def-456.flac",
            fileExtension: "flac"
        )
        XCTAssertEqual(GoogleDriveService.uploadFileName(for: titleAlreadyHasArtist), "Coldplay - Yellow.flac")
        XCTAssertEqual(GoogleDriveService.uploadMimeType(for: titleAlreadyHasArtist), "audio/flac")

        let unsafeChars = Track(
            title: "Track 1/2: Live\nMix",
            artist: "",
            source: .localFile,
            localRelativePath: "LocalMusic/xyz.m4a",
            fileExtension: "m4a"
        )
        XCTAssertEqual(GoogleDriveService.uploadFileName(for: unsafeChars), "Track 1-2- Live Mix.m4a")
        XCTAssertEqual(GoogleDriveService.uploadMimeType(for: unsafeChars), "audio/mp4")

        let alreadyHasExtension = Track(
            title: "Demo.mp3",
            artist: "",
            source: .localFile,
            localRelativePath: "LocalMusic/demo.mp3",
            fileExtension: "mp3"
        )
        XCTAssertEqual(GoogleDriveService.uploadFileName(for: alreadyHasExtension), "Demo.mp3")
    }

    @MainActor
    func testUploadLocalTracksConvertsToOfflineDriveTrackWithoutDuplicates() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-local-upload-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sampleAudio = tempRoot.appendingPathComponent("Morning Breeze.mp3")
        let audioPayload = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x01, 0x02, 0x03])
        try audioPayload.write(to: sampleAudio)

        let library = LocalMusicLibraryService(baseDirectory: tempRoot)
        let importSummary = await library.importFiles(from: [sampleAudio])
        XCTAssertEqual(importSummary.importedCount, 1)
        var localTrack = try XCTUnwrap(library.tracks.first)

        // Attach artwork and rich metadata to confirm both survive promotion.
        let artworkDir = tempRoot.appendingPathComponent("Artwork", isDirectory: true)
        try FileManager.default.createDirectory(at: artworkDir, withIntermediateDirectories: true)
        let localArtworkRelPath = "Artwork/\(localTrack.id).jpg"
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: tempRoot.appendingPathComponent(localArtworkRelPath))
        let originalDate = Date(timeIntervalSince1970: 1_750_000_000)
        localTrack.artist = "Alice"
        localTrack.album = "Roadtrip"
        localTrack.duration = 215
        localTrack.artworkRelativePath = localArtworkRelPath
        localTrack.dateAdded = originalDate
        library.updateTrackMetadata(localTrack)

        XCTAssertEqual(library.localUploadableTracks.count, 1)

        var queue = PlaybackQueue()
        queue.setQueue([localTrack], startingAt: localTrack.id)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDriveURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        var capturedUploadMetadataName: String?
        var capturedUploadParentID: String?
        var didPUTAudioBytes = false

        MockDriveURLProtocol.handler = { request in
            let url = request.url!
            let path = url.path
            let method = request.httpMethod ?? "GET"
            let query = url.query ?? ""

            if method == "GET", path == "/drive/v3/files" {
                if query.contains("Local%20Uploads") || query.contains("Local+Uploads") || query.contains("Local Uploads") {
                    return (
                        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                        Data(#"{"files":[{"id":"local-uploads-folder-1","name":"Local Uploads"}]}"#.utf8)
                    )
                }
                return (
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"files":[{"id":"ffmini-root-folder-1","name":"FFmini Music"}]}"#.utf8)
                )
            }

            if method == "POST", path == "/upload/drive/v3/files" {
                let body = Self.readRequestBody(request)
                if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    capturedUploadMetadataName = json["name"] as? String
                    capturedUploadParentID = (json["parents"] as? [String])?.first
                }
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Location": "https://www.googleapis.com/upload/drive/v3/files?upload_id=session-1"]
                )!
                return (response, Data())
            }

            if method == "PUT", path == "/upload/drive/v3/files" {
                didPUTAudioBytes = true
                let uploadedJSON = """
                {"id":"drive-uploaded-1","name":"Alice - Morning Breeze.mp3","mimeType":"audio/mpeg","size":"\(audioPayload.count)","modifiedTime":"2027-01-01T12:00:00Z","fileExtension":"mp3"}
                """
                return (
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(uploadedJSON.utf8)
                )
            }

            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { MockDriveURLProtocol.handler = nil }

        let drive = GoogleDriveService(
            cacheDirectory: tempRoot.appendingPathComponent("Cache", isDirectory: true),
            documentsDirectory: tempRoot,
            libraryService: library,
            session: mockSession,
            accessTokenProvider: { "mock-access-token" }
        )

        var progressUpdates: [GoogleDriveService.LocalUploadProgress] = []
        let result = try await drive.uploadLocalTracks(
            [localTrack],
            onTrackConverted: { conversion in
                queue.replaceTrack(id: conversion.originalLocalTrackID, with: conversion.convertedTrack)
            },
            onProgress: { progress in
                progressUpdates.append(progress)
            }
        )

        XCTAssertFalse(result.wasCancelled)
        XCTAssertTrue(result.failed.isEmpty)
        XCTAssertEqual(result.converted.count, 1)
        XCTAssertEqual(result.folderID, "local-uploads-folder-1")
        XCTAssertEqual(capturedUploadMetadataName, "Alice - Morning Breeze.mp3")
        XCTAssertEqual(capturedUploadParentID, "local-uploads-folder-1")
        XCTAssertTrue(didPUTAudioBytes)
        XCTAssertFalse(progressUpdates.isEmpty)

        // Old local file & entry should be cleaned up; no uploadable local tracks left.
        XCTAssertTrue(library.localUploadableTracks.isEmpty)
        if let oldRel = localTrack.localRelativePath {
            XCTAssertFalse(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent(oldRel).path))
        }

        // Combined catalog should have exactly 1 track (no duplicates) with preserved metadata and offline Drive file.
        let combined = LibraryTrackCatalog.combinedTracks(
            localTracks: library.tracks,
            driveAlbums: drive.driveAlbums,
            deletedTrackIDs: library.deletedTrackIDs,
            offlinePathProvider: { drive.offlineRelativePath(forFileID: $0) }
        )
        XCTAssertEqual(combined.count, 1)
        let promoted = try XCTUnwrap(combined.first)
        XCTAssertEqual(promoted.id, "gdrive-drive-uploaded-1")
        XCTAssertEqual(promoted.source, .googleDrive)
        XCTAssertEqual(promoted.driveFileId, "drive-uploaded-1")
        XCTAssertEqual(promoted.title, "Morning Breeze")
        XCTAssertEqual(promoted.artist, "Alice")
        XCTAssertEqual(promoted.album, "Roadtrip")
        XCTAssertEqual(promoted.duration, 215)
        XCTAssertEqual(promoted.dateAdded, originalDate)
        XCTAssertEqual(promoted.localRelativePath, "DriveOffline/drive-uploaded-1.mp3")
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("DriveOffline/drive-uploaded-1.mp3").path))
        XCTAssertNotNil(promoted.artworkRelativePath)
        if let artPath = promoted.artworkRelativePath {
            XCTAssertTrue(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent(artPath).path))
        }

        // Drive album is created under the real folder ID so refresh & Share Music work immediately.
        XCTAssertEqual(drive.driveAlbums.count, 1)
        XCTAssertEqual(drive.driveAlbums.first?.id, "local-uploads-folder-1")
        XCTAssertEqual(drive.driveAlbums.first?.name, "Local Uploads")
        XCTAssertEqual(drive.driveAlbums.first?.items.map(\.id), ["drive-uploaded-1"])

        // Playback queue replacement preserved the active track seamlessly.
        XCTAssertEqual(queue.currentTrack?.id, "gdrive-drive-uploaded-1")
        XCTAssertEqual(queue.currentTrack?.source, .googleDrive)
    }

    @MainActor
    func testUploadLocalTracksReportsQuotaExceededWithoutRemovingLocalFile() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-local-upload-quota-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sampleAudio = tempRoot.appendingPathComponent("Heavy.flac")
        try Data([0x66, 0x4C, 0x61, 0x43, 0x00, 0x01]).write(to: sampleAudio)

        let library = LocalMusicLibraryService(baseDirectory: tempRoot)
        _ = await library.importFiles(from: [sampleAudio])
        let localTrack = try XCTUnwrap(library.tracks.first)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDriveURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        MockDriveURLProtocol.handler = { request in
            let url = request.url!
            let path = url.path
            let method = request.httpMethod ?? "GET"

            if method == "GET", path == "/drive/v3/files" {
                return (
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"files":[{"id":"folder-1","name":"FFmini Music"}]}"#.utf8)
                )
            }

            if method == "POST", path == "/upload/drive/v3/files" {
                let quotaBody = """
                {"error":{"code":403,"message":"The user's Drive storage quota has been exceeded.","errors":[{"reason":"storageQuotaExceeded","message":"The user's Drive storage quota has been exceeded."}]}}
                """
                return (
                    HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!,
                    Data(quotaBody.utf8)
                )
            }

            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { MockDriveURLProtocol.handler = nil }

        let drive = GoogleDriveService(
            cacheDirectory: tempRoot.appendingPathComponent("Cache", isDirectory: true),
            documentsDirectory: tempRoot,
            libraryService: library,
            session: mockSession,
            accessTokenProvider: { "mock-access-token" }
        )

        let result = try await drive.uploadLocalTracks([localTrack], onProgress: { _ in })
        XCTAssertTrue(result.converted.isEmpty)
        XCTAssertEqual(result.failed.count, 1)
        XCTAssertTrue(result.failed[0].reason.localizedCaseInsensitiveContains("storage is full"))
        // Original local track must remain untouched after failure.
        XCTAssertEqual(library.localUploadableTracks.count, 1)
        XCTAssertEqual(library.tracks.first?.id, localTrack.id)
    }

    @MainActor
    func testDirectUploadStagedFilesAddsDriveTrackToLibraryWithoutCreatingLocalTrack() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-direct-upload-test-\(UUID().uuidString)", isDirectory: true)
        let externalSourceDir = tempRoot.appendingPathComponent("ExternalFiles", isDirectory: true)
        let stagingDir = tempRoot.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: externalSourceDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let pickedFile = externalSourceDir.appendingPathComponent("Midnight Drive.mp3")
        let audioPayload = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x09, 0x08, 0x07])
        try audioPayload.write(to: pickedFile)
        // Attach a custom extended attribute to simulate Files app metadata (e.g., kMDItemLastUsedDate)
        // and verify direct staging strips it when writing clean bytes.
        let xattrName = "com.ffmini.test.lastUsed"
        let xattrValue = Data("recent".utf8)
        _ = xattrValue.withUnsafeBytes { ptr in
            setxattr(pickedFile.path, xattrName, ptr.baseAddress, xattrValue.count, 0, 0)
        }

        // Library starts completely empty (no local music imported).
        let library = LocalMusicLibraryService(baseDirectory: tempRoot)
        XCTAssertTrue(library.tracks.isEmpty)
        XCTAssertTrue(library.localUploadableTracks.isEmpty)

        let stagedResult = await GoogleDriveService.stageFilesForDirectUpload(
            from: [pickedFile],
            stagingRootDirectory: stagingDir
        )
        XCTAssertEqual(stagedResult.failedCount, 0)
        XCTAssertEqual(stagedResult.staged.count, 1)
        let stagedFile = try XCTUnwrap(stagedResult.staged.first)
        XCTAssertEqual(stagedFile.title, "Midnight Drive")
        XCTAssertEqual(stagedFile.fileExtension, "mp3")
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagedFile.stagedURL.path))
        XCTAssertEqual(try Data(contentsOf: stagedFile.stagedURL), audioPayload)
        XCTAssertEqual(getxattr(stagedFile.stagedURL.path, xattrName, nil, 0, 0, 0), -1)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDriveURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        var uploadedFilename: String?
        var uploadedParentID: String?

        MockDriveURLProtocol.handler = { request in
            let url = request.url!
            let path = url.path
            let method = request.httpMethod ?? "GET"
            let query = url.query ?? ""

            if method == "GET", path == "/drive/v3/files" {
                if query.contains("Local%20Uploads") || query.contains("Local+Uploads") || query.contains("Local Uploads") {
                    return (
                        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                        Data(#"{"files":[{"id":"local-uploads-folder-direct","name":"Local Uploads"}]}"#.utf8)
                    )
                }
                return (
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"files":[{"id":"ffmini-root-folder-direct","name":"FFmini Music"}]}"#.utf8)
                )
            }

            if method == "POST", path == "/upload/drive/v3/files" {
                let body = Self.readRequestBody(request)
                if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    uploadedFilename = json["name"] as? String
                    uploadedParentID = (json["parents"] as? [String])?.first
                }
                return (
                    HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: ["Location": "https://www.googleapis.com/upload/drive/v3/files?upload_id=direct-1"]
                    )!,
                    Data()
                )
            }

            if method == "PUT", path == "/upload/drive/v3/files" {
                let uploadedJSON = """
                {"id":"direct-drive-1","name":"Midnight Drive.mp3","mimeType":"audio/mpeg","size":"\(audioPayload.count)","modifiedTime":"2027-01-01T12:00:00Z","fileExtension":"mp3"}
                """
                return (
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(uploadedJSON.utf8)
                )
            }

            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { MockDriveURLProtocol.handler = nil }

        let drive = GoogleDriveService(
            cacheDirectory: tempRoot.appendingPathComponent("Cache", isDirectory: true),
            documentsDirectory: tempRoot,
            libraryService: library,
            session: mockSession,
            accessTokenProvider: { "mock-access-token" }
        )

        let result = try await drive.uploadStagedFilesDirectly(stagedResult.staged, onProgress: { _ in })
        XCTAssertFalse(result.wasCancelled)
        XCTAssertTrue(result.failed.isEmpty)
        XCTAssertEqual(result.uploadedTracks.count, 1)
        XCTAssertEqual(uploadedFilename, "Midnight Drive.mp3")
        XCTAssertEqual(uploadedParentID, "local-uploads-folder-direct")

        // Staged temp file should be cleaned up; LocalMusic remains untouched with no localFile tracks.
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedFile.stagedURL.path))
        XCTAssertTrue(library.localUploadableTracks.isEmpty)

        // The uploaded track is immediately listed in Library as an offline Google Drive track.
        let combined = LibraryTrackCatalog.combinedTracks(
            localTracks: library.tracks,
            driveAlbums: drive.driveAlbums,
            deletedTrackIDs: library.deletedTrackIDs,
            offlinePathProvider: { drive.offlineRelativePath(forFileID: $0) }
        )
        XCTAssertEqual(combined.count, 1)
        let listed = try XCTUnwrap(combined.first)
        XCTAssertEqual(listed.id, "gdrive-direct-drive-1")
        XCTAssertEqual(listed.source, .googleDrive)
        XCTAssertEqual(listed.driveFileId, "direct-drive-1")
        XCTAssertEqual(listed.title, "Midnight Drive")
        XCTAssertEqual(listed.localRelativePath, "DriveOffline/direct-drive-1.mp3")
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("DriveOffline/direct-drive-1.mp3").path))
        XCTAssertEqual(drive.driveAlbums.first?.id, "local-uploads-folder-direct")
        XCTAssertEqual(drive.driveAlbums.first?.items.map(\.id), ["direct-drive-1"])
    }

    // MARK: - Mock Drive Batch Helper

    private static func readRequestBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 {
                result.append(buffer, count: count)
            } else {
                break
            }
        }
        return result
    }

    private static func handleMockDriveBatchRequest(
        request: URLRequest,
        publicPermissionIDProvider: (String) -> String?,
        onCreatedPermission: (String) -> Void,
        onDeletedPermission: (String, String) -> Void
    ) -> (HTTPURLResponse, Data) {
        let url = request.url!
        let contentType = request.value(forHTTPHeaderField: "Content-Type")
        guard let reqBoundary = DriveBatchHTTP.extractBoundary(fromContentType: contentType) else {
            return (HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!, Data())
        }

        let bodyData = readRequestBody(request)
        let bodyString = String(data: bodyData, encoding: .utf8) ?? ""
        let parts = bodyString.components(separatedBy: "--\(reqBoundary)")
        let responseBoundary = "mock_batch_resp_\(UUID().uuidString)"
        var responseData = Data()

        for rawPart in parts {
            let trimmed = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "--" { continue }

            let sections = trimmed.components(separatedBy: "\r\n\r\n")
            guard sections.count >= 2 else { continue }

            var contentID = ""
            for line in sections[0].components(separatedBy: .newlines) {
                let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if clean.lowercased().hasPrefix("content-id:") {
                    contentID = DriveBatchHTTP.normalizeResponseContentID(
                        String(clean.dropFirst("content-id:".count))
                    )
                }
            }

            let innerLines = sections[1].components(separatedBy: .newlines)
            guard let reqLine = innerLines.first?.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
            let tokens = reqLine.split(separator: " ")
            guard tokens.count >= 2 else { continue }
            let subMethod = String(tokens[0])
            let subPathWithQuery = String(tokens[1])
            let subPath = subPathWithQuery.split(separator: "?").first.map(String.init) ?? subPathWithQuery
            let pathSegments = subPath.split(separator: "/").map(String.init)

            var statusLine = "HTTP/1.1 404 Not Found"
            var innerJSON = ""

            if subMethod == "GET", subPath.hasSuffix("/permissions"), pathSegments.count >= 2 {
                let fileID = pathSegments[pathSegments.count - 2]
                statusLine = "HTTP/1.1 200 OK"
                if let permID = publicPermissionIDProvider(fileID) {
                    innerJSON = #"{"permissions":[{"id":"\#(permID)","type":"anyone","role":"reader"}]}"#
                } else {
                    innerJSON = #"{"permissions":[{"id":"owner","type":"user","role":"owner"}]}"#
                }
            } else if subMethod == "POST", subPath.hasSuffix("/permissions"), pathSegments.count >= 2 {
                let fileID = pathSegments[pathSegments.count - 2]
                onCreatedPermission(fileID)
                statusLine = "HTTP/1.1 200 OK"
                innerJSON = #"{"id":"anyoneWithLink"}"#
            } else if subMethod == "DELETE", pathSegments.count >= 3, pathSegments[pathSegments.count - 2] == "permissions" {
                let fileID = pathSegments[pathSegments.count - 3]
                let permissionID = pathSegments[pathSegments.count - 1]
                onDeletedPermission(fileID, permissionID)
                statusLine = "HTTP/1.1 204 No Content"
                innerJSON = ""
            }

            responseData.append(Data("--\(responseBoundary)\r\n".utf8))
            responseData.append(Data("Content-Type: application/http\r\n".utf8))
            responseData.append(Data("Content-ID: <response-\(contentID)>\r\n\r\n".utf8))
            responseData.append(Data("\(statusLine)\r\n".utf8))
            if !innerJSON.isEmpty {
                responseData.append(Data("Content-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
                responseData.append(Data("\(innerJSON)\r\n".utf8))
            } else {
                responseData.append(Data("\r\n".utf8))
            }
        }
        responseData.append(Data("--\(responseBoundary)--\r\n".utf8))

        let httpResponse = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "multipart/mixed; boundary=\(responseBoundary)"]
        )!
        return (httpResponse, responseData)
    }
}

@MainActor
private final class MockSleepTimerPlaybackController: SleepTimerPlaybackControlling {
    var isPlayingForSleepTimer: Bool
    var volumeWriteCount = 0
    private(set) var pauseCount = 0
    private(set) var volumeAtLastPause: Float?

    private var storedVolume: Float
    var playerVolumeForSleepTimer: Float {
        get { storedVolume }
        set {
            volumeWriteCount += 1
            storedVolume = newValue
        }
    }

    init(isPlaying: Bool, volume: Float = 1.0) {
        self.isPlayingForSleepTimer = isPlaying
        self.storedVolume = volume
    }

    func pauseForSleepTimer() {
        pauseCount += 1
        volumeAtLastPause = storedVolume
        isPlayingForSleepTimer = false
    }
}

private final class MockDriveURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class MockDriveAudioResolver: DriveAudioResolving {
    private let handler: @MainActor (Track, @escaping @Sendable (Double) -> Void) async throws -> URL

    init(handler: @escaping @MainActor (Track, @escaping @Sendable (Double) -> Void) async throws -> URL) {
        self.handler = handler
    }

    @MainActor
    func resolvePlayableURL(
        for track: Track,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        try await handler(track, progress)
    }
}
