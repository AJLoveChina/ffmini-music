import SwiftUI

struct DriveAlbumDetailView: View {
    let albumID: String

    @Environment(LocalMusicLibraryService.self) private var library
    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(AudioPlayerService.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var showRemoveConfirmation = false
    @State private var isShowingAddSongsPicker = false
    @State private var noticeTitle = ""
    @State private var noticeMessage: String?

    private var album: DriveAlbum? {
        driveService.driveAlbums.first { $0.id == albumID }
    }

    private func activeItems(for album: DriveAlbum) -> [DriveItem] {
        album.activeItems(excludingDriveFileIDs: library.deletedDriveFileIDs)
    }

    private var isRefreshing: Bool {
        driveService.isRefreshingAlbum(id: albumID)
    }

    var body: some View {
        Group {
            if let album {
                albumList(for: album)
                    .navigationTitle(album.name)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            Button {
                                isShowingAddSongsPicker = true
                            } label: {
                                Image(systemName: "plus")
                            }
                            .accessibilityLabel("Add Songs from Google Drive")

                            Menu {
                                Button {
                                    isShowingAddSongsPicker = true
                                } label: {
                                    Label("Add Songs from Drive", systemImage: "plus.circle")
                                }

                                Button {
                                    Task { await refreshAlbum() }
                                } label: {
                                    Label("Refresh Tracks", systemImage: "arrow.clockwise")
                                }
                                .disabled(isRefreshing)

                                Divider()

                                Button(role: .destructive) {
                                    showRemoveConfirmation = true
                                } label: {
                                    Label("Remove Album", systemImage: "trash")
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .accessibilityLabel("Album Actions")
                        }
                    }
                    .sheet(isPresented: $isShowingAddSongsPicker) {
                        DriveFolderPickerSheet(targetAlbumID: album.id)
                    }
                    .refreshable {
                        await refreshAlbum()
                    }
                    .confirmationDialog(
                        "Remove Google Drive Album?",
                        isPresented: $showRemoveConfirmation,
                        titleVisibility: .visible
                    ) {
                        Button("Remove \"\(album.name)\"", role: .destructive) {
                            driveService.removeDriveAlbum(id: album.id)
                            dismiss()
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This removes the album from FFMini Music. Your folder and audio files in Google Drive are not modified or deleted.")
                    }
            } else {
                ContentUnavailableView(
                    "Album Removed",
                    systemImage: "folder",
                    description: Text("This Google Drive album is no longer in your list.")
                )
            }
        }
        .alert(noticeTitle, isPresented: Binding(
            get: { noticeMessage != nil },
            set: { if !$0 { noticeMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(noticeMessage ?? "")
        }
        .withMiniPlayer()
    }

    private func albumList(for album: DriveAlbum) -> some View {
        let visibleItems = activeItems(for: album)

        return List {
            albumHeader(for: album, visibleItems: visibleItems)
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            if !googleAuth.isSignedIn || !googleAuth.hasDriveScope {
                signInNoticeBanner
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if visibleItems.isEmpty {
                ContentUnavailableView {
                    Label("No Audio Files Found", systemImage: "music.note")
                } description: {
                    if album.items.isEmpty {
                        Text("Pick MP3, M4A, FLAC, or WAV files from Google Drive to add them to \"\(album.name)\".")
                    } else {
                        Text("All songs from this album have been moved to the Deleted album.")
                    }
                } actions: {
                    Button("Add Songs from Drive") {
                        isShowingAddSongsPicker = true
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.vertical, 24)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } else {
                ForEach(visibleItems) { item in
                    driveTrackRow(for: item, in: album)
                        .listRowInsets(EdgeInsets(top: 1, leading: 10, bottom: 1, trailing: 10))
                        .listRowSeparatorTint(Color.primary.opacity(0.08))
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 44 }
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                moveDriveItemToDeleted(item, in: album)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(.systemBackground))
    }

    private func albumHeader(for album: DriveAlbum, visibleItems: [DriveItem]) -> some View {
        let trackCount = visibleItems.count
        let formattedSize = album.formattedActiveTotalSize(excludingDriveFileIDs: library.deletedDriveFileIDs)

        return VStack(spacing: 16) {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.16, green: 0.52, blue: 0.96), Color(red: 0.12, green: 0.74, blue: 0.70)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                VStack(spacing: 8) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 56, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94))
                    Image(systemName: "music.note.list")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .frame(width: 184, height: 184)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.18), radius: 16, y: 8)

            VStack(spacing: 5) {
                Text(album.name)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)

                HStack(spacing: 6) {
                    Label("Google Drive", systemImage: "icloud")
                    Text("·")
                    Text("\(trackCount) \(trackCount == 1 ? "Song" : "Songs")")
                    if let sizeText = formattedSize {
                        Text("·")
                        Text(sizeText)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                Text("Refreshed \(album.lastRefreshed.formatted(.relative(presentation: .named)))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if !visibleItems.isEmpty {
                HStack(spacing: 12) {
                    Button {
                        let tracks = album.toTracks(
                            excludingDriveFileIDs: library.deletedDriveFileIDs,
                            offlinePathProvider: { driveService.offlineRelativePath(forFileID: $0) }
                        )
                        player.playAll(tracks, shuffled: false)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)

                    Button {
                        let tracks = album.toTracks(
                            excludingDriveFileIDs: library.deletedDriveFileIDs,
                            offlinePathProvider: { driveService.offlineRelativePath(forFileID: $0) }
                        )
                        player.playAll(tracks, shuffled: true)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var signInNoticeBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .foregroundStyle(.orange)
            Text("Sign in to Google Drive in Settings to stream or refresh this album. Offline tracks still play.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private func driveTrackRow(for item: DriveItem, in album: DriveAlbum) -> some View {
        let trackID = "gdrive-\(item.id)"
        let isCurrent = player.currentTrack?.id == trackID
        let downloadProgress = driveService.activeDownloads[item.id]
        let isOffline = driveService.isDownloadedOffline(fileId: item.id)
        let isCached = driveService.isCached(fileId: item.id)

        HStack(spacing: 12) {
            Button {
                playDriveItem(item, in: album)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        if isCurrent && player.isLoading {
                            ProgressView()
                                .controlSize(.small)
                                .tint(Color.accentColor)
                        } else if isCurrent {
                            Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                                .contentTransition(.symbolEffect(.replace))
                        } else {
                            TrackSourceIndicatorView(
                                source: .googleDrive,
                                isOfflineDownloaded: isOffline,
                                isCached: isCached
                            )
                        }
                    }
                    .frame(width: 24, height: 24)

                    Text(item.displayTitle)
                        .font(.body.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    if let sizeText = item.formattedSize {
                        Text(sizeText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let progress = downloadProgress {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                    .frame(width: 24, height: 24)
            } else {
                Menu {
                    if isOffline {
                        Button {
                            driveService.removeOfflineCopy(fileId: item.id)
                        } label: {
                            Label("Remove Offline Copy", systemImage: "icloud.and.arrow.down")
                        }
                    } else {
                        Button {
                            Task { await downloadOffline(item, albumName: album.name) }
                        } label: {
                            Label("Download for Offline", systemImage: "arrow.down.circle")
                        }
                    }

                    Divider()

                    Button(role: .destructive) {
                        moveDriveItemToDeleted(item, in: album)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Track Options for \(item.displayTitle)")
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isCurrent ? Color.accentColor.opacity(0.09) : Color.clear)
        )
        .contextMenu {
            Button {
                playDriveItem(item, in: album)
            } label: {
                Label("Play", systemImage: "play.fill")
            }

            if isOffline {
                Button {
                    driveService.removeOfflineCopy(fileId: item.id)
                } label: {
                    Label("Remove Offline Copy", systemImage: "icloud.and.arrow.down")
                }
            } else {
                Button {
                    Task { await downloadOffline(item, albumName: album.name) }
                } label: {
                    Label("Download for Offline", systemImage: "arrow.down.circle")
                }
            }

            Button(role: .destructive) {
                moveDriveItemToDeleted(item, in: album)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func playDriveItem(_ item: DriveItem, in album: DriveAlbum) {
        let tracks = album.toTracks(
            excludingDriveFileIDs: library.deletedDriveFileIDs,
            offlinePathProvider: { driveService.offlineRelativePath(forFileID: $0) }
        )
        let target = item.toTrack(
            albumName: album.name,
            offlineRelativePath: driveService.offlineRelativePath(forFileID: item.id)
        )
        player.play(track: target, in: tracks)
    }

    private func moveDriveItemToDeleted(_ item: DriveItem, in album: DriveAlbum) {
        let track = item.toTrack(
            albumName: album.name,
            offlineRelativePath: driveService.offlineRelativePath(forFileID: item.id),
            dateAdded: item.modifiedTime ?? album.dateAdded
        )
        withAnimation(.snappy) {
            library.moveToDeleted(track, driveItem: item, sourceDriveAlbumID: album.id)
        }
        player.removeTrackFromQueue(id: track.id)
    }

    private func downloadOffline(_ item: DriveItem, albumName: String) async {
        do {
            let track = try await driveService.downloadForOffline(item: item, albumName: albumName)
            noticeTitle = "Saved Offline"
            noticeMessage = "Saved \"\(track.title)\" for offline playback in your Library."
        } catch {
            noticeTitle = "Download Failed"
            noticeMessage = error.localizedDescription
        }
    }

    private func refreshAlbum() async {
        do {
            _ = try await driveService.refreshDriveAlbum(id: albumID)
        } catch {
            noticeTitle = "Refresh Failed"
            noticeMessage = error.localizedDescription
        }
    }
}
