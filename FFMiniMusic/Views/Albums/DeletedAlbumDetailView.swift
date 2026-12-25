import SwiftUI

struct DeletedAlbumRoute: Hashable {}

struct DeletedAlbumDetailView: View {
    @Environment(LocalMusicLibraryService.self) private var library
    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(AudioPlayerService.self) private var player

    @State private var showDeleteAllConfirmation = false
    @State private var trackPendingPermanentDelete: DeletedTrack?
    @State private var isDeleting = false
    @State private var deleteProgressText: String?
    @State private var noticeTitle = ""
    @State private var noticeMessage: String?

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
            albumHeader
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            if !driveEntries.isEmpty {
                drivePermissionBanner
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if deletedEntries.isEmpty {
                ContentUnavailableView {
                    Label("No Deleted Songs", systemImage: "trash")
                } description: {
                    Text("Songs you delete from your Library or Albums will appear here first. They stay safe in Google Drive until you confirm deletion here.")
                }
                .padding(.vertical, 28)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } else {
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
                                    entry.isGoogleDrive ? "Delete from Drive" : "Delete",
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
        .navigationTitle("Deleted")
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
                            showDeleteAllConfirmation = true
                        } label: {
                            Label(
                                driveEntries.isEmpty ? "Delete All Permanently" : "Delete All from Google Drive",
                                systemImage: "trash"
                            )
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .disabled(isDeleting)
                    .accessibilityLabel("Deleted Album Actions")
                }
            }
        }
        .overlay {
            if isDeleting {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(deleteProgressText ?? "Deleting…")
                        .font(.footnote.weight(.medium))
                        .multilineTextAlignment(.center)
                }
                .padding(20)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
            }
        }
        .confirmationDialog(
            deleteAllDialogTitle,
            isPresented: $showDeleteAllConfirmation,
            titleVisibility: .visible
        ) {
            if !driveEntries.isEmpty {
                Button(
                    localEntries.isEmpty
                        ? "Move All to Google Drive Trash"
                        : "Move Drive to Trash & Delete Local",
                    role: .destructive
                ) {
                    Task { await executeDeleteAll(driveMode: .moveToTrash) }
                }

                Button(
                    localEntries.isEmpty
                        ? "Permanently Delete All from Google Drive"
                        : "Permanently Delete All (incl. Drive)",
                    role: .destructive
                ) {
                    Task { await executeDeleteAll(driveMode: .permanent) }
                }
            } else {
                Button("Permanently Delete All", role: .destructive) {
                    Task { await executeDeleteAll(driveMode: .permanent) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteAllDialogMessage)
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
                if entry.isGoogleDrive {
                    Button("Move to Google Drive Trash", role: .destructive) {
                        trackPendingPermanentDelete = nil
                        Task { await executeSingleDelete(entry, driveMode: .moveToTrash) }
                    }
                    Button("Permanently Delete from Google Drive", role: .destructive) {
                        trackPendingPermanentDelete = nil
                        Task { await executeSingleDelete(entry, driveMode: .permanent) }
                    }
                } else {
                    Button("Delete Permanently", role: .destructive) {
                        trackPendingPermanentDelete = nil
                        Task { await executeSingleDelete(entry, driveMode: .permanent) }
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                trackPendingPermanentDelete = nil
            }
        } message: {
            Text(singleDeleteDialogMessage)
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

    // MARK: - Header & Banners

    private var albumHeader: some View {
        VStack(spacing: 16) {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.92, green: 0.26, blue: 0.32), Color(red: 0.96, green: 0.48, blue: 0.24)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                VStack(spacing: 8) {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 54, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94))
                    Image(systemName: "music.note")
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
                Text("Deleted")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)

                Text(headerStatsText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                if !deletedEntries.isEmpty {
                    Text("Not yet deleted from Google Drive. Restore anytime or confirm permanent deletion below.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }
            }

            if !deletedEntries.isEmpty {
                VStack(spacing: 10) {
                    Button {
                        showDeleteAllConfirmation = true
                    } label: {
                        Label(
                            deleteAllButtonLabel,
                            systemImage: "trash.fill"
                        )
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.red, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(isDeleting)

                    Button {
                        restoreAllTracks()
                    } label: {
                        Label("Restore All", systemImage: "arrow.uturn.backward")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .disabled(isDeleting)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var drivePermissionBanner: some View {
        if !googleAuth.isSignedIn {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .foregroundStyle(.orange)
                Text("Sign in with Google to delete Google Drive tracks from your Drive.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if googleAuth.isConfigured {
                    Button("Sign In") {
                        Task { await googleAuth.signIn() }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(googleAuth.isBusy)
                }
            }
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else if !googleAuth.hasDriveScope {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(.orange)
                Text("Grant per-file Google Drive access (drive.file) to delete picked tracks from Drive.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("Grant") {
                    Task { _ = await googleAuth.requestDriveScopeIfNeeded() }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(googleAuth.isBusy)
            }
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    // MARK: - Track Row

    @ViewBuilder
    private func deletedTrackRow(for entry: DeletedTrack) -> some View {
        let track = entry.track
        let isCurrent = player.currentTrack?.id == track.id
        let isLoading = player.isLoading && isCurrent
        let isCached = track.driveFileId.map { driveService.isCached(fileId: $0) } ?? false
        let albumDestination = resolveAlbumDestination(for: entry)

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

                        if let subtitle = track.listSubtitle(includeAlbum: true) {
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
                if let albumDestination {
                    NavigationLink(value: albumDestination) {
                        Label("Go to Album", systemImage: "square.stack")
                    }
                }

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
                        entry.isGoogleDrive ? "Delete from Google Drive" : "Delete Permanently",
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
            .disabled(isDeleting)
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

            if let albumDestination {
                NavigationLink(value: albumDestination) {
                    Label("Go to Album", systemImage: "square.stack")
                }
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
                    entry.isGoogleDrive ? "Delete from Google Drive" : "Delete Permanently",
                    systemImage: "trash"
                )
            }
        }
    }

    private func resolveAlbumDestination(for entry: DeletedTrack) -> LibraryAlbumDestination? {
        if let sourceAlbumID = entry.sourceDriveAlbumID,
           driveService.driveAlbums.contains(where: { $0.id == sourceAlbumID }) {
            return .driveAlbum(id: sourceAlbumID)
        }
        if let resolved = LibraryAlbumDestination.resolve(for: entry.track, driveAlbums: driveService.driveAlbums) {
            if case .localAlbum(let localID) = resolved {
                let exists = LocalAlbum.grouped(from: library.tracks).contains(where: { $0.id == localID })
                return exists ? resolved : nil
            }
            return resolved
        }
        return nil
    }

    // MARK: - Copy Helpers

    private var headerStatsText: String {
        let total = deletedEntries.count
        if total == 0 {
            return "0 Songs"
        }
        var parts = ["\(total) \(total == 1 ? "Song" : "Songs")"]
        if !driveEntries.isEmpty {
            parts.append("\(driveEntries.count) on Google Drive")
        }
        if !localEntries.isEmpty {
            parts.append("\(localEntries.count) Local")
        }
        return parts.joined(separator: " · ")
    }

    private var deleteAllButtonLabel: String {
        if driveEntries.isEmpty {
            return "Delete All Permanently"
        }
        if localEntries.isEmpty {
            return "Delete All from Google Drive"
        }
        return "Delete All (incl. Google Drive)"
    }

    private var deleteAllDialogTitle: String {
        let total = deletedEntries.count
        if driveEntries.isEmpty {
            return "Permanently Delete \(total) \(total == 1 ? "Song" : "Songs")?"
        }
        if localEntries.isEmpty {
            return "Delete \(driveEntries.count) \(driveEntries.count == 1 ? "Song" : "Songs") from Google Drive?"
        }
        return "Delete All \(total) Songs?"
    }

    private var deleteAllDialogMessage: String {
        if driveEntries.isEmpty {
            return "All \(localEntries.count) local \(localEntries.count == 1 ? "track" : "tracks") in Deleted will be permanently removed from this device. This cannot be undone."
        }
        if localEntries.isEmpty {
            return "\(driveEntries.count) \(driveEntries.count == 1 ? "track" : "tracks") will be deleted from your Google Drive. Move to Trash lets you recover files in Google Drive for 30 days; Permanent Delete erases them immediately."
        }
        return "\(driveEntries.count) Google Drive \(driveEntries.count == 1 ? "track" : "tracks") will be deleted from Google Drive, and \(localEntries.count) local \(localEntries.count == 1 ? "track" : "tracks") will be permanently removed from this device."
    }

    private var singleDeleteDialogTitle: String {
        guard let entry = trackPendingPermanentDelete else { return "Delete Track?" }
        if entry.isGoogleDrive {
            return "Delete \"\(entry.track.title)\" from Google Drive?"
        }
        return "Permanently Delete \"\(entry.track.title)\"?"
    }

    private var singleDeleteDialogMessage: String {
        guard let entry = trackPendingPermanentDelete else { return "" }
        if entry.isGoogleDrive {
            return "Move to Google Drive Trash (recoverable in Google Drive for 30 days) or permanently delete it from Google Drive immediately."
        }
        return "This track will be permanently removed from this device. This cannot be undone."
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

    private func ensureDriveDeletePermission() async -> Bool {
        guard googleAuth.isSignedIn else {
            noticeTitle = "Google Sign-In Required"
            noticeMessage = "Please sign in with your Google account before deleting music from Google Drive."
            return false
        }
        if googleAuth.hasDriveScope {
            return true
        }
        let granted = await googleAuth.requestDriveScopeIfNeeded()
        if !granted {
            noticeTitle = "Permission Needed"
            noticeMessage = googleAuth.errorMessage
                ?? "Google Drive per-file access (drive.file) was not granted. Your Google Drive files were not deleted."
            return false
        }
        return true
    }

    private func executeSingleDelete(_ entry: DeletedTrack, driveMode: DriveDeletionMode) async {
        guard !isDeleting else { return }

        if entry.isGoogleDrive, let fileId = entry.driveFileId {
            guard await ensureDriveDeletePermission() else { return }

            isDeleting = true
            deleteProgressText = driveMode == .permanent
                ? "Deleting \"\(entry.track.title)\" from Google Drive…"
                : "Moving \"\(entry.track.title)\" to Google Drive Trash…"
            defer {
                isDeleting = false
                deleteProgressText = nil
            }

            do {
                try await driveService.deleteFileFromDrive(fileId: fileId, mode: driveMode)
                withAnimation(.snappy) {
                    library.permanentlyRemoveDeletedTrack(id: entry.id)
                }
                player.removeTrackFromQueue(id: entry.id)
            } catch {
                noticeTitle = "Google Drive Delete Failed"
                noticeMessage = "Couldn't delete \"\(entry.track.title)\" from Google Drive: \(error.localizedDescription)"
            }
        } else {
            withAnimation(.snappy) {
                library.permanentlyRemoveDeletedTrack(id: entry.id)
            }
            player.removeTrackFromQueue(id: entry.id)
        }
    }

    private func executeDeleteAll(driveMode: DriveDeletionMode) async {
        guard !isDeleting else { return }

        let driveSnapshot = driveEntries
        let localSnapshot = localEntries
        guard !driveSnapshot.isEmpty || !localSnapshot.isEmpty else { return }

        if !driveSnapshot.isEmpty {
            guard await ensureDriveDeletePermission() else { return }
        }

        isDeleting = true
        defer {
            isDeleting = false
            deleteProgressText = nil
        }

        var removedTrackIDs = Set<String>()
        var driveFailures: [(title: String, message: String)] = []

        if !driveSnapshot.isEmpty {
            let fileIds = driveSnapshot.compactMap(\.driveFileId)
            let totalDrive = fileIds.count
            let actionVerb = driveMode == .permanent ? "Deleting from Google Drive" : "Moving to Google Drive Trash"
            deleteProgressText = "\(actionVerb) (0/\(totalDrive))…"

            let result = await driveService.deleteFilesFromDrive(
                fileIds: fileIds,
                mode: driveMode
            ) { completed, total in
                deleteProgressText = "\(actionVerb) (\(completed)/\(total))…"
            }

            for entry in driveSnapshot {
                if let fileId = entry.driveFileId, result.deletedFileIDs.contains(fileId) {
                    removedTrackIDs.insert(entry.id)
                }
            }

            let titleByFileID = Dictionary(
                uniqueKeysWithValues: driveSnapshot.compactMap { entry -> (String, String)? in
                    guard let fileId = entry.driveFileId else { return nil }
                    return (fileId, entry.track.title)
                }
            )
            driveFailures = result.failures.map { failure in
                (title: titleByFileID[failure.fileId] ?? failure.fileId, message: failure.message)
            }
        }

        for entry in localSnapshot {
            removedTrackIDs.insert(entry.id)
        }

        if !removedTrackIDs.isEmpty {
            withAnimation(.snappy) {
                library.permanentlyRemoveDeletedTracks(ids: removedTrackIDs)
            }
            player.removeTracksFromQueue(ids: removedTrackIDs)
        }

        if !driveFailures.isEmpty {
            let deletedCount = removedTrackIDs.count
            let firstError = driveFailures.first.map { "\($0.title): \($0.message)" } ?? ""
            noticeTitle = "Some Deletions Failed"
            noticeMessage = "Deleted \(deletedCount) \(deletedCount == 1 ? "song" : "songs"). \(driveFailures.count) \(driveFailures.count == 1 ? "song" : "songs") could not be deleted from Google Drive (\(firstError))."
        } else if !driveSnapshot.isEmpty {
            let count = driveSnapshot.count
            noticeTitle = driveMode == .permanent ? "Deleted from Google Drive" : "Moved to Google Drive Trash"
            noticeMessage = driveMode == .permanent
                ? "Permanently deleted \(count) \(count == 1 ? "song" : "songs") from Google Drive."
                : "Moved \(count) \(count == 1 ? "song" : "songs") to Google Drive Trash."
        }
    }
}
