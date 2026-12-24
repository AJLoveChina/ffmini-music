import SwiftUI

struct DriveAlbumDetailView: View {
    let albumID: String

    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(AudioPlayerService.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var showRemoveConfirmation = false
    @State private var noticeTitle = ""
    @State private var noticeMessage: String?

    private var album: DriveAlbum? {
        driveService.driveAlbums.first { $0.id == albumID }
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
                                Task { await refreshAlbum() }
                            } label: {
                                if isRefreshing {
                                    ProgressView()
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                            }
                            .disabled(isRefreshing)
                            .accessibilityLabel("Refresh Album")

                            Menu {
                                Button {
                                    Task { await refreshAlbum() }
                                } label: {
                                    Label("Refresh Tracks", systemImage: "arrow.clockwise")
                                }
                                .disabled(isRefreshing)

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
        List {
            albumHeader(for: album)
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            if !googleAuth.isSignedIn || !googleAuth.hasDriveScope {
                signInNoticeBanner
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if album.items.isEmpty {
                ContentUnavailableView {
                    Label("No Audio Files Found", systemImage: "music.note")
                } description: {
                    Text("Add MP3, M4A, FLAC, or WAV files to \"\(album.name)\" in Google Drive, then tap Refresh.")
                } actions: {
                    Button("Refresh Now") {
                        Task { await refreshAlbum() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isRefreshing)
                }
                .padding(.vertical, 24)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } else {
                ForEach(album.items) { item in
                    driveTrackRow(for: item, in: album)
                        .listRowInsets(EdgeInsets(top: 2, leading: 10, bottom: 2, trailing: 10))
                        .listRowSeparatorTint(Color.primary.opacity(0.08))
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 76 }
                        .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(.systemBackground))
    }

    private func albumHeader(for album: DriveAlbum) -> some View {
        VStack(spacing: 16) {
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
                    Text("\(album.trackCount) \(album.trackCount == 1 ? "Song" : "Songs")")
                    if let sizeText = album.formattedTotalSize {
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

            if !album.items.isEmpty {
                HStack(spacing: 12) {
                    Button {
                        let tracks = album.toTracks { driveService.offlineRelativePath(forFileID: $0) }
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
                        let tracks = album.toTracks { driveService.offlineRelativePath(forFileID: $0) }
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
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color(red: 0.16, green: 0.52, blue: 0.96), Color(red: 0.12, green: 0.74, blue: 0.70)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 48, height: 48)

                        if isCurrent && player.isLoading {
                            ProgressView()
                                .tint(.white)
                        } else if isCurrent {
                            Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                        } else {
                            Image(systemName: "music.note")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.displayTitle)
                            .font(.body.weight(isCurrent ? .semibold : .medium))
                            .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            if let ext = item.inferredExtension?.uppercased() {
                                Text(ext)
                                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Color(.tertiarySystemFill), in: Capsule())
                            }
                            if let sizeText = item.formattedSize {
                                Text(sizeText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if isOffline {
                                Label("Offline", systemImage: "arrow.down.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.green)
                            } else if isCached {
                                Label("Cached", systemImage: "bolt.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.blue)
                            }
                        }
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let progress = downloadProgress {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                    .frame(width: 24, height: 24)
            } else if isOffline {
                Button {
                    driveService.removeOfflineCopy(fileId: item.id)
                } label: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove offline download")
            } else {
                Button {
                    Task { await downloadOffline(item, albumName: album.name) }
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(.secondary)
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Download for offline playback")
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isCurrent ? Color.accentColor.opacity(0.09) : Color.clear)
        )
        .contextMenu {
            Button {
                playDriveItem(item, in: album)
            } label: {
                Label("Play", systemImage: "play.fill")
            }

            if isOffline {
                Button(role: .destructive) {
                    driveService.removeOfflineCopy(fileId: item.id)
                } label: {
                    Label("Remove Offline Copy", systemImage: "trash")
                }
            } else {
                Button {
                    Task { await downloadOffline(item, albumName: album.name) }
                } label: {
                    Label("Download for Offline", systemImage: "arrow.down.circle")
                }
            }
        }
    }

    private func playDriveItem(_ item: DriveItem, in album: DriveAlbum) {
        let tracks = album.toTracks { driveService.offlineRelativePath(forFileID: $0) }
        let target = item.toTrack(
            albumName: album.name,
            offlineRelativePath: driveService.offlineRelativePath(forFileID: item.id)
        )
        player.play(track: target, in: tracks)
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
