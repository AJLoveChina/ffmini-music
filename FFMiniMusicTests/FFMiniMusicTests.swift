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
    func testDriveDeleteRequestBuilderForTrashAndPermanentModes() throws {
        let permanentReq = try GoogleDriveService.buildDeleteRequest(
            fileId: "file-abc",
            mode: .permanent,
            accessToken: "test-token"
        )
        XCTAssertEqual(permanentReq.httpMethod, "DELETE")
        XCTAssertEqual(permanentReq.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        XCTAssertTrue(permanentReq.url?.absoluteString.contains("/drive/v3/files/file-abc") == true)
        XCTAssertTrue(permanentReq.url?.absoluteString.contains("supportsAllDrives=true") == true)
        XCTAssertNil(permanentReq.httpBody)

        let trashReq = try GoogleDriveService.buildDeleteRequest(
            fileId: "file-abc",
            mode: .moveToTrash,
            accessToken: "test-token"
        )
        XCTAssertEqual(trashReq.httpMethod, "PATCH")
        XCTAssertEqual(trashReq.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let bodyString = trashReq.httpBody.flatMap { String(data: $0, encoding: .utf8) }
        XCTAssertEqual(bodyString, "{\"trashed\":true}")
    }

    @MainActor
    func testDriveBatchDeleteCleansUpSucceededAnd404AndRetainsFailures() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ffmini-drive-batch-del-\(UUID().uuidString)", isDirectory: true)
        let cacheDir = tempDir.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDriveURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        MockDriveURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/file-ok") {
                return (HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!, Data())
            } else if url.path.hasSuffix("/file-gone") {
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
            } else {
                let errJSON = Data("{\"error\":{\"code\":403,\"message\":\"Insufficient Permission\"}}".utf8)
                return (HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!, errJSON)
            }
        }
        defer { MockDriveURLProtocol.handler = nil }

        let service = GoogleDriveService(
            cacheDirectory: cacheDir,
            documentsDirectory: tempDir,
            session: mockSession,
            accessTokenProvider: { "mock-access-token" }
        )

        let items = [
            DriveItem(id: "file-ok", name: "ok.mp3", mimeType: "audio/mpeg", size: 100, modifiedTime: nil, fileExtension: "mp3"),
            DriveItem(id: "file-gone", name: "gone.mp3", mimeType: "audio/mpeg", size: 100, modifiedTime: nil, fileExtension: "mp3"),
            DriveItem(id: "file-denied", name: "denied.mp3", mimeType: "audio/mpeg", size: 100, modifiedTime: nil, fileExtension: "mp3")
        ]
        service.saveDriveAlbum(DriveAlbum(
            id: "folder-1",
            name: "Mix",
            items: items,
            dateAdded: Date(),
            lastRefreshed: Date()
        ))

        // Seed cached files for all three to verify cleanup.
        let okCache = cacheDir.appendingPathComponent("file-ok.mp3")
        let deniedCache = cacheDir.appendingPathComponent("file-denied.mp3")
        try Data([0x01]).write(to: okCache)
        try Data([0x02]).write(to: deniedCache)
        service.refreshStorageIndexes()
        XCTAssertTrue(service.isCached(fileId: "file-ok"))
        XCTAssertTrue(service.isCached(fileId: "file-denied"))

        let result = await service.deleteFilesFromDrive(
            fileIds: ["file-ok", "file-gone", "file-denied"],
            mode: .permanent
        )

        XCTAssertEqual(result.deletedFileIDs, Set(["file-ok", "file-gone"]))
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(result.failures.first?.fileId, "file-denied")
        XCTAssertTrue(result.failures.first?.message.contains("Insufficient Permission") == true)

        // Succeeded & 404 items removed from album and cache; failed item preserved.
        XCTAssertEqual(service.driveAlbums.first?.items.map(\.id), ["file-denied"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: okCache.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: deniedCache.path))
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

    func testAppConfigExtractsGoogleAppIDAndValidatesPickerAPIKey() {
        XCTAssertEqual(
            AppConfig.appID(for: "123456789012-abc123.apps.googleusercontent.com"),
            "123456789012"
        )
        XCTAssertEqual(AppConfig.appID(for: "YOUR_IOS_CLIENT_ID.apps.googleusercontent.com"), "")

        XCTAssertFalse(AppConfig.isValidPickerAPIKey(""))
        XCTAssertFalse(AppConfig.isValidPickerAPIKey("YOUR_GOOGLE_PICKER_API_KEY"))
        XCTAssertFalse(AppConfig.isValidPickerAPIKey("$(GOOGLE_PICKER_API_KEY)"))
        XCTAssertTrue(AppConfig.isValidPickerAPIKey("AIzaSyValidPickerKey123456"))

        let config = AppConfig(
            googleClientID: "123456789012-abc.apps.googleusercontent.com",
            googleReversedClientID: "com.googleusercontent.apps.123456789012-abc",
            googlePickerAPIKey: "AIzaSyValidPickerKey123456"
        )
        XCTAssertEqual(config.googleAppID, "123456789012")
        XCTAssertTrue(config.isGooglePickerConfigured)
    }

    @MainActor
    func testParsePickedDocumentsAndHostedPickerURLRoundTrip() throws {
        let raw: [[String: Any]] = [
            [
                "id": "audio-1",
                "name": "01 Sunrise.flac",
                "mimeType": "audio/flac",
                "sizeBytes": NSNumber(value: 24_500_000),
                "lastEditedUtc": NSNumber(value: 1_700_000_000_000.0),
                "parentId": "folder-xyz"
            ],
            [
                "id": "audio-1", // Duplicate ID should be ignored
                "name": "01 Sunrise.flac",
                "mimeType": "audio/flac"
            ],
            [
                "id": "doc-1",
                "name": "Lyrics.pdf",
                "mimeType": "application/pdf",
                "sizeBytes": NSNumber(value: 1024)
            ],
            [
                "id": "audio-2",
                "name": "02 月光.m4a",
                "mimeType": "application/octet-stream",
                "sizeBytes": NSNumber(value: 8_100_000)
            ]
        ]

        let parsed = GoogleDriveService.parsePickedDocuments(raw)
        XCTAssertEqual(parsed.audioItems.map(\.id), ["audio-1", "audio-2"])
        XCTAssertEqual(parsed.audioItems[0].size, 24_500_000)
        XCTAssertEqual(parsed.audioItems[1].inferredExtension, "m4a")
        XCTAssertEqual(parsed.skippedNonAudioCount, 1)
        XCTAssertEqual(parsed.firstParentID, "folder-xyz")

        // Verify hosted picker URL places OAuth token and API key strictly in the #fragment (never query).
        let pickerURL = try XCTUnwrap(GoogleDriveService.buildHostedPickerURL(
            apiKey: "AIzaKey+Test/1=",
            appId: "123456789012",
            oauthToken: "ya29.tok+1/2=3",
            callbackScheme: "com.googleusercontent.apps.123456789012-abc",
            state: "nonce-42"
        ))
        XCTAssertEqual(pickerURL.scheme, "https")
        XCTAssertEqual(pickerURL.host, "music.ffmini.com")
        XCTAssertTrue(pickerURL.absoluteString.hasPrefix("https://music.ffmini.com/picker/#"))
        XCTAssertNil(pickerURL.query)
        let fragment = try XCTUnwrap(pickerURL.fragment)
        XCTAssertTrue(fragment.contains("apiKey=AIzaKey%2BTest%2F1%3D"))
        XCTAssertTrue(fragment.contains("oauthToken=ya29.tok%2B1%2F2%3D3"))
        XCTAssertTrue(fragment.contains("appId=123456789012"))
        XCTAssertTrue(fragment.contains("state=nonce-42"))

        // Verify base64url UTF-8 callback parsing (including CJK titles), state verification, cancel, and error.
        let jsonData = try JSONSerialization.data(withJSONObject: raw)
        let base64URL = jsonData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        let pickedCallback = try XCTUnwrap(URL(
            string: "com.googleusercontent.apps.123456789012-abc://picker?action=picked&state=nonce-42&docs=\(base64URL)"
        ))
        XCTAssertEqual(
            GoogleDriveService.parseHostedPickerCallbackURL(pickedCallback, expectedState: "nonce-42"),
            .picked(parsed)
        )

        // Mismatched state is rejected.
        if case .error = GoogleDriveService.parseHostedPickerCallbackURL(pickedCallback, expectedState: "wrong-state") {
            // expected
        } else {
            XCTFail("Expected state mismatch to fail")
        }

        let cancelCallback = try XCTUnwrap(URL(
            string: "com.googleusercontent.apps.123456789012-abc://picker?action=cancel&state=nonce-42"
        ))
        XCTAssertEqual(
            GoogleDriveService.parseHostedPickerCallbackURL(cancelCallback, expectedState: "nonce-42"),
            .cancelled
        )

        let errorCallback = try XCTUnwrap(URL(
            string: "com.googleusercontent.apps.123456789012-abc://picker?action=error&state=nonce-42&message=Picker%20failed"
        ))
        XCTAssertEqual(
            GoogleDriveService.parseHostedPickerCallbackURL(errorCallback, expectedState: "nonce-42"),
            .error("Picker failed")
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

        // Merging into existing album deduplicates f1 and appends f3.
        let merged = await service.addPickedFiles([item1, item3], albumName: "Picked Mix", existingAlbumID: created.id)
        XCTAssertEqual(merged.id, created.id)
        XCTAssertEqual(merged.items.map(\.id), ["f1", "f2", "f3"])

        // Refresh under drive.file updates f1's name and prunes trashed f2 and 404 f3.
        let refreshed = try await service.refreshDriveAlbum(id: created.id)
        XCTAssertEqual(refreshed.items.map(\.id), ["f1"])
        XCTAssertEqual(refreshed.items.first?.displayTitle, "01 Renamed")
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
