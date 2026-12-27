import SwiftUI

struct DeletedAlbumRoute: Hashable {}

struct DeletedAlbumDetailView: View {
    @Environment(LocalMusicLibraryService.self) private var library
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(AudioPlayerService.self) private var player

    @State private var showClearAllConfirmation = false
    @State private var trackPendingPermanentDelete: DeletedTrack?

    private var deletedEntries: [DeletedTrack] {
        library.deletedTracks
    }

    private var driveEntries: [DeletedTrack] {
        deletedEntries.filter(\.isGoogleDrive)
    }

    private var localEntries: [DeletedTrack] {
        deletedEntries.filter { !$0.isGoogleDrive }
    }

    private var previewTracks: [Track] {
        deletedEntries.map(\.track)
    }

    var body: some View {
        List {
            if deletedEntries.isEmpty {
                ContentUnavailableView {
                    Label("No Deleted Tracks", systemImage: "trash")
                } description: {
                    Text("Songs you remove from your Library appear here so you can restore or clear them. Google Drive files are never removed from your Drive.")
                }
                .padding(.vertical, 36)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } else {
                headerActionsSection
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 12, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                ForEach(deletedEntries) { entry in
                    deletedTrackRow(for: entry)
                        .listRowInsets(EdgeInsets(top: 1, leading: 10, bottom: 1, trailing: 10))
                        .listRowSeparatorTint(Color.primary.opacity(0.08))
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 44 }
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button {
                                restoreTrack(entry)
                            } label: {
                                Label("Restore", systemImage: "arrow.uturn.backward")
                            }
                            .tint(.blue)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                trackPendingPermanentDelete = entry
                            } label: {
                                Label(
                                    entry.isGoogleDrive ? "Clear" : "Delete",
                                    systemImage: "trash"
                                )
                            }
                        }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(.systemBackground))
        .navigationTitle("Deleted Tracks")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !deletedEntries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            restoreAllTracks()
                        } label: {
                            Label("Restore All", systemImage: "arrow.uturn.backward")
                        }

                        Button(role: .destructive) {
                            showClearAllConfirmation = true
                        } label: {
                            Label(clearAllButtonLabel, systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 18, weight: .semibold))
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Deleted Tracks Actions")
                }
            }
        }
        .confirmationDialog(
            clearAllDialogTitle,
            isPresented: $showClearAllConfirmation,
            titleVisibility: .visible
        ) {
            Button(clearAllConfirmActionTitle, role: .destructive) {
                executeClearAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(clearAllDialogMessage)
        }
        .confirmationDialog(
            singleDeleteDialogTitle,
            isPresented: Binding(
                get: { trackPendingPermanentDelete != nil },
                set: { if !$0 { trackPendingPermanentDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let entry = trackPendingPermanentDelete {
                Button(
                    entry.isGoogleDrive ? "Clear from App" : "Delete Permanently",
                    role: .destructive
                ) {
                    trackPendingPermanentDelete = nil
                    executeSingleDelete(entry)
                }
            }
            Button("Cancel", role: .cancel) {
                trackPendingPermanentDelete = nil
            }
        } message: {
            Text(singleDeleteDialogMessage)
        }
        .withMiniPlayer()
    }

    // MARK: - Header

    private var headerActionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                driveEntries.isEmpty
                    ? "Restore tracks back to your Library anytime, or permanently delete them from this device."
                    : "Restore tracks back to your Library anytime, or clear them from FFMini Music. Clearing Google Drive tracks will never remove them from your Google Drive."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button {
                    restoreAllTracks()
                } label: {
                    Label("Restore All", systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)

                Button {
                    showClearAllConfirmation = true
                } label: {
                    Label(clearAllButtonLabel, systemImage: "trash")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.red, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }

            Text(headerStatsText)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
        }
    }

    // MARK: - Track Row

    @ViewBuilder
    private func deletedTrackRow(for entry: DeletedTrack) -> some View {
        let track = entry.track
        let isCurrent = player.currentTrack?.id == track.id
        let isLoading = player.isLoading && isCurrent
        let isCached = track.driveFileId.map { driveService.isCached(fileId: $0) } ?? false

        HStack(spacing: 12) {
            Button {
                player.play(track: track, in: previewTracks)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        if isCurrent {
                            if isLoading {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(Color.accentColor)
                            } else {
                                Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(Color.accentColor)
                                    .contentTransition(.symbolEffect(.replace))
                            }
                        } else {
                            TrackSourceIndicatorView(
                                source: track.source,
                                isOfflineDownloaded: track.localRelativePath != nil,
                                isCached: isCached
                            )
                        }
                    }
                    .frame(width: 24, height: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.body.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                            .lineLimit(1)

                        if let subtitle = track.listSubtitle(includeAlbum: false) {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)

                    if track.duration > 0 {
                        Text(track.formattedDuration)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                    } else if let sizeText = track.formattedFileSize {
                        Text(sizeText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    restoreTrack(entry)
                } label: {
                    Label("Restore to Library", systemImage: "arrow.uturn.backward")
                }

                Divider()

                Button(role: .destructive) {
                    trackPendingPermanentDelete = entry
                } label: {
                    Label(
                        entry.isGoogleDrive ? "Clear from App" : "Delete Permanently",
                        systemImage: "trash"
                    )
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Deleted Track Options for \(track.title)")
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isCurrent ? Color.accentColor.opacity(0.09) : Color.clear)
        )
        .contextMenu {
            Button {
                player.play(track: track, in: previewTracks)
            } label: {
                Label("Play", systemImage: "play.fill")
            }

            Button {
                restoreTrack(entry)
            } label: {
                Label("Restore to Library", systemImage: "arrow.uturn.backward")
            }

            Button(role: .destructive) {
                trackPendingPermanentDelete = entry
            } label: {
                Label(
                    entry.isGoogleDrive ? "Clear from App" : "Delete Permanently",
                    systemImage: "trash"
                )
            }
        }
    }

    // MARK: - Copy Helpers

    private var headerStatsText: String {
        let total = deletedEntries.count
        if total == 0 {
            return "0 Tracks"
        }
        var parts = ["\(total) \(total == 1 ? "Track" : "Tracks")"]
        if !driveEntries.isEmpty {
            parts.append("\(driveEntries.count) Google Drive")
        }
        if !localEntries.isEmpty {
            parts.append("\(localEntries.count) Local")
        }
        return parts.joined(separator: " · ")
    }

    private var clearAllButtonLabel: String {
        driveEntries.isEmpty ? "Delete All" : "Clear All"
    }

    private var clearAllConfirmActionTitle: String {
        if driveEntries.isEmpty {
            return "Delete All Permanently"
        }
        if localEntries.isEmpty {
            return "Clear All from App"
        }
        return "Clear Drive & Delete Local"
    }

    private var clearAllDialogTitle: String {
        let total = deletedEntries.count
        if driveEntries.isEmpty {
            return "Permanently Delete \(total) \(total == 1 ? "Track" : "Tracks")?"
        }
        if localEntries.isEmpty {
            return "Clear \(driveEntries.count) \(driveEntries.count == 1 ? "Track" : "Tracks") from FFMini Music?"
        }
        return "Clear All \(total) Deleted Tracks?"
    }

    private var clearAllDialogMessage: String {
        if driveEntries.isEmpty {
            return "All \(localEntries.count) local \(localEntries.count == 1 ? "track" : "tracks") will be permanently deleted from this device. This cannot be undone."
        }
        if localEntries.isEmpty {
            return "\(driveEntries.count) Google Drive \(driveEntries.count == 1 ? "track" : "tracks") and any local cached or offline copies will be cleared from FFMini Music. We do not remove files from your Google Drive."
        }
        return "\(driveEntries.count) Google Drive \(driveEntries.count == 1 ? "track" : "tracks") will be cleared from FFMini Music (we do not remove files from your Google Drive), and \(localEntries.count) local \(localEntries.count == 1 ? "track" : "tracks") will be permanently deleted from this device."
    }

    private var singleDeleteDialogTitle: String {
        guard let entry = trackPendingPermanentDelete else { return "Clear Track?" }
        if entry.isGoogleDrive {
            return "Clear \"\(entry.track.title)\" from FFMini Music?"
        }
        return "Permanently Delete \"\(entry.track.title)\"?"
    }

    private var singleDeleteDialogMessage: String {
        guard let entry = trackPendingPermanentDelete else { return "" }
        if entry.isGoogleDrive {
            return "This clears the track and any local cached or offline copy from FFMini Music. We do not remove this file from your Google Drive."
        }
        return "This track will be permanently deleted from this device. This cannot be undone."
    }

    // MARK: - Actions

    private func restoreTrack(_ entry: DeletedTrack) {
        withAnimation(.snappy) {
            library.restoreDeletedTrack(id: entry.id)
        }
    }

    private func restoreAllTracks() {
        withAnimation(.snappy) {
            library.restoreAllDeletedTracks()
        }
    }

    private func executeSingleDelete(_ entry: DeletedTrack) {
        if entry.isGoogleDrive, let fileId = entry.driveFileId {
            driveService.removeDriveFilesLocally(Set([fileId]))
        }
        withAnimation(.snappy) {
            library.permanentlyRemoveDeletedTrack(id: entry.id)
        }
        player.removeTrackFromQueue(id: entry.id)
    }

    private func executeClearAll() {
        let allEntries = deletedEntries
        guard !allEntries.isEmpty else { return }

        let driveFileIDs = Set(driveEntries.compactMap(\.driveFileId))
        if !driveFileIDs.isEmpty {
            driveService.removeDriveFilesLocally(driveFileIDs)
        }

        let allTrackIDs = Set(allEntries.map(\.id))
        withAnimation(.snappy) {
            library.permanentlyRemoveDeletedTracks(ids: allTrackIDs)
        }
        player.removeTracksFromQueue(ids: allTrackIDs)
    }
}
