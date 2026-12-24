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
        let localTrack = Track(
            id: "local-1",
            title: "Phone Song",
            artist: "Local Artist",
            album: "Phone Album",
            duration: 210,
            source: .localFile,
            localRelativePath: "LocalMusic/local-1.mp3"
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
            fileExtension: "mp3"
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
