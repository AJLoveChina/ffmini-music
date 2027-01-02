import SwiftUI
import UIKit

struct ShareSelectableTrack: Identifiable {
    let driveItem: DriveItem
    let track: Track

    var id: String { driveItem.id }
}

struct ShareMusicView: View {
    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(LocalMusicLibraryService.self) private var library
    @Environment(MusicShareService.self) private var shareService

    @State private var isPresentingTrackPicker = false
    @State private var isPresentingRenameAlert = false
    @State private var renameDraft = ""
    @State private var showStopSharingConfirmation = false
    @State private var copiedRecently = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var toastMessage: String?
    @State private var toastDismissTask: Task<Void, Never>?
    @State private var actionError: String?

    private var libraryDriveTracks: [Track] {
        LibraryTrackCatalog.combinedTracks(
            localTracks: library.tracks,
            driveAlbums: driveService.driveAlbums,
            deletedTrackIDs: library.deletedTrackIDs,
            offlinePathProvider: { driveService.offlineRelativePath(forFileID: $0) }
        )
        .filter { $0.source == .googleDrive }
    }

    private var libraryDriveTracksByFileID: [String: Track] {
        var map: [String: Track] = [:]
        map.reserveCapacity(libraryDriveTracks.count)
        for track in libraryDriveTracks {
            if let fileId = track.driveFileId, !fileId.isEmpty, map[fileId] == nil {
                map[fileId] = track
            }
        }
        return map
    }

    private var availableDriveTracks: [ShareSelectableTrack] {
        var itemsByID: [String: DriveItem] = [:]
        for album in driveService.driveAlbums {
            for item in album.items where item.isAudio {
                if itemsByID[item.id] == nil {
                    itemsByID[item.id] = item
                }
            }
        }

        var seen = Set<String>()
        var result: [ShareSelectableTrack] = []
        for track in libraryDriveTracks {
            guard let fileId = track.driveFileId,
                  seen.insert(fileId).inserted,
                  let item = itemsByID[fileId] else {
                continue
            }
            result.append(ShareSelectableTrack(driveItem: item, track: track))
        }
        return result
    }

    private var trimmedRenameDraft: String {
        renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isAuthorizedForDrive: Bool {
        googleAuth.isSignedIn && googleAuth.hasDriveScope
    }

    var body: some View {
        Group {
            if !isAuthorizedForDrive {
                signInRequiredView
            } else if shareService.isLoading && shareService.currentShare == nil {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Loading sharing status...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let share = shareService.currentShare {
                activeShareView(share: share)
            } else {
                emptyShareView
            }
        }
        .navigationTitle("Share Music")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isAuthorizedForDrive,
               let share = shareService.currentShare,
               let url = share.url {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: url, subject: Text(share.name)) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share Link")
                }
            }
        }
        .task {
            if isAuthorizedForDrive {
                await shareService.refreshMyShare()
            }
        }
        .onChange(of: googleAuth.hasDriveScope) { _, hasScope in
            if hasScope && googleAuth.isSignedIn {
                Task {
                    await shareService.refreshMyShare()
                }
            }
        }
        .sheet(isPresented: $isPresentingTrackPicker) {
            ShareTrackPickerView(
                availableTracks: availableDriveTracks,
                initialName: shareService.currentShare?.name ?? MusicShareService.defaultGroupName,
                initialSelectedIDs: Set((shareService.currentManifest?.tracks ?? []).map(\.id)),
                isEditingExisting: shareService.currentShare != nil
            ) { record in
                UIPasteboard.general.string = record.shareUrl
                showToast("Share link ready & copied")
            }
        }
        .alert("Rename Share", isPresented: $isPresentingRenameAlert) {
            TextField("Share Name", text: $renameDraft)
                .textInputAutocapitalization(.words)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                Task { await performRename() }
            }
            .disabled(trimmedRenameDraft.isEmpty || shareService.isSaving)
        } message: {
            Text("Your share link stays the same when you rename this group.")
        }
        .alert("Stop Sharing?", isPresented: $showStopSharingConfirmation) {
            Button("Stop Sharing", role: .destructive) {
                Task { await performStopSharing() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your share link will stop working immediately, and tracks shared by FFmini Music will be set back to private in Google Drive.")
        }
        .alert(
            "Unable to Update Share",
            isPresented: Binding(
                get: { actionError != nil },
                set: { if !$0 { actionError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .overlay(alignment: .top) {
            if let toastMessage {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.green)
                    Text(toastMessage)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.black.opacity(0.84), in: Capsule())
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: toastMessage)
    }

    private var signInRequiredView: some View {
        ContentUnavailableView {
            Label("Google Drive Required", systemImage: "icloud.slash")
        } description: {
            Text("Sign in with Google Drive to share tracks via a public link.")
        } actions: {
            if googleAuth.isSignedIn {
                Button("Connect Google Drive") {
                    Task { _ = await googleAuth.requestDriveScopeIfNeeded() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(googleAuth.isBusy)
            } else {
                Button("Sign in with Google") {
                    Task { await googleAuth.signIn() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(googleAuth.isBusy || !googleAuth.isConfigured)
            }
        }
    }

    private var emptyShareView: some View {
        List {
            Section {
                VStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.accentColor.opacity(0.12))
                        Image(systemName: "person.2.fill")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .frame(width: 64, height: 64)
                    .padding(.top, 6)

                    VStack(spacing: 6) {
                        Text("Share Your Music with Friends")
                            .font(.title3.weight(.semibold))
                            .multilineTextAlignment(.center)
                        Text("Choose music from your Google Drive to create a link friends can open, save, and play.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    Button {
                        isPresentingTrackPicker = true
                    } label: {
                        Text("Select Music to Share")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .disabled(availableDriveTracks.isEmpty || shareService.isSaving)

                    if availableDriveTracks.isEmpty {
                        Text("Add songs from Google Drive in the Library tab first. Only Google Drive tracks can be shared.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.vertical, 12)
            }

            if let error = shareService.errorMessage, !error.isEmpty {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Shared music is public — anyone with your link can view and download the shared files.")
                            .font(.footnote)
                            .foregroundStyle(.primary.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)

                        Text("DO NOT share sensitive audio files.")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.orange.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await shareService.refreshMyShare()
        }
    }

    private func activeShareView(share: RemoteShareRecord) -> some View {
        let tracks = shareService.currentManifest?.tracks ?? []
        let trackCount = tracks.isEmpty ? share.trackCount : tracks.count
        let totalBytes = shareService.currentManifest?.totalSizeBytes ?? 0
        let totalSizeText: String? = totalBytes > 0
            ? ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            : nil
        let shortURL = displayShareURL(share.shareUrl)
        let libraryTrackLookup = libraryDriveTracksByFileID

        return List {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    // Title + Inline Rename Trigger
                    HStack(spacing: 10) {
                        Text(share.name)
                            .font(.title3.weight(.bold))
                            .lineLimit(1)

                        Spacer(minLength: 0)

                        Button {
                            renameDraft = share.name
                            isPresentingRenameAlert = true
                        } label: {
                            Image(systemName: "pencil")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                                .background(Color(.tertiarySystemFill), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(shareService.isSaving)
                        .accessibilityLabel("Rename Share")
                    }

                    // Clean Link Pill with 1-tap Copy
                    HStack(spacing: 8) {
                        Image(systemName: "link")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)

                        Text(shortURL)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .textSelection(.enabled)

                        Spacer(minLength: 4)

                        Button {
                            copyShareLink(share.shareUrl)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: copiedRecently ? "checkmark" : "doc.on.doc")
                                    .font(.caption.weight(.semibold))
                                Text(copiedRecently ? "Copied" : "Copy")
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(copiedRecently ? Color.green : Color.primary)
                            .frame(minHeight: 16)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Color(.secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 6)
                    .padding(.vertical, 6)
                    .background(
                        Color(.tertiarySystemFill),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )

                    // Full-width Stop Sharing Button
                    Button {
                        showStopSharingConfirmation = true
                    } label: {
                        HStack(spacing: 6) {
                            if shareService.isSaving {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.red)
                                    .frame(width: 20, height: 20)
                                Text(shareService.statusMessage ?? "Updating...")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            } else {
                                Text("Stop Sharing")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                            }
                        }
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, minHeight: 20)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            Color.red.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(shareService.isSaving)
                }
                .padding(.vertical, 4)
            } footer: {
                Text("Anyone with your link can view and download the shared files. Stopping sharing sets them back to private.")
            }

            Section {
                if tracks.isEmpty {
                    Text("\(trackCount) \(trackCount == 1 ? "track" : "tracks") shared")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, sharedTrack in
                        let displayTrack = resolvedTrack(for: sharedTrack, lookup: libraryTrackLookup)
                        SharedTrackRowCell(
                            trackNumber: index + 1,
                            sharedTrack: sharedTrack,
                            displayTrack: displayTrack,
                            onDelete: {
                                if tracks.count <= 1 {
                                    showStopSharingConfirmation = true
                                } else {
                                    Task { await performRemoveTrack(sharedTrack) }
                                }
                            }
                        )
                    }
                }
            } header: {
                HStack {
                    Text(sharedTracksHeaderTitle(count: trackCount, totalSizeText: totalSizeText))
                    Spacer()
                    Button("Edit") {
                        isPresentingTrackPicker = true
                    }
                    .textCase(nil)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .disabled(availableDriveTracks.isEmpty || shareService.isSaving)
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await shareService.refreshMyShare()
        }
    }

    private func resolvedTrack(for sharedTrack: SharedTrackItem, lookup: [String: Track]) -> Track {
        if let existing = lookup[sharedTrack.id] {
            return existing
        }
        return Track(
            id: "gdrive-\(sharedTrack.id)",
            title: sharedTrack.displayTitle,
            artist: "",
            album: "",
            duration: 0,
            source: .googleDrive,
            localRelativePath: driveService.offlineRelativePath(forFileID: sharedTrack.id),
            driveFileId: sharedTrack.id,
            mimeType: sharedTrack.mimeType,
            fileExtension: sharedTrack.inferredExtension,
            fileSize: sharedTrack.size
        )
    }

    private func sharedTracksHeaderTitle(count: Int, totalSizeText: String?) -> String {
        let base = "\(count) Shared \(count == 1 ? "Track" : "Tracks")"
        if let totalSizeText {
            return "\(base) · \(totalSizeText)"
        }
        return base
    }

    private func displayShareURL(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
    }

    private func copyShareLink(_ urlString: String) {
        UIPasteboard.general.string = urlString
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        copiedRecently = true
        showToast("Link copied")
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            copiedRecently = false
        }
    }

    private func performRename() async {
        let cleaned = trimmedRenameDraft
        guard !cleaned.isEmpty, cleaned != shareService.currentShare?.name else { return }
        do {
            _ = try await shareService.renameShare(to: cleaned)
            showToast("Name updated")
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func performRemoveTrack(_ track: SharedTrackItem) async {
        do {
            _ = try await shareService.removeSharedTrack(id: track.id)
            showToast("Track removed from share")
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func performStopSharing() async {
        do {
            try await shareService.stopSharing()
            showToast("Sharing stopped")
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func showToast(_ message: String) {
        toastDismissTask?.cancel()
        toastMessage = message
        toastDismissTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            toastMessage = nil
        }
    }
}

private struct SharedTrackRowCell: View {
    let trackNumber: Int
    let sharedTrack: SharedTrackItem
    let displayTrack: Track
    let onDelete: () -> Void

    @Environment(MusicShareService.self) private var shareService

    var body: some View {
        let isRemoving = shareService.removingTrackIDs.contains(sharedTrack.id)

        HStack(spacing: 12) {
            Text("\(trackNumber)")
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 24, alignment: .trailing)
                .opacity(isRemoving ? 0.5 : 1.0)

            VStack(alignment: .leading, spacing: 2) {
                Text(displayTrack.title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let subtitle = displayTrack.listSubtitle(includeAlbum: false) {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .opacity(isRemoving ? 0.5 : 1.0)

            Spacer(minLength: 8)

            if isRemoving {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.red)
                    Text("Removing...")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                }
                .accessibilityLabel("Removing track")
            } else if displayTrack.duration > 0 {
                Text(displayTrack.formattedDuration)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else if let sizeText = displayTrack.formattedFileSize {
                Text(sizeText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .animation(.easeInOut(duration: 0.2), value: isRemoving)
        .swipeActions(edge: .trailing, allowsFullSwipe: !shareService.isSaving) {
            Button {
                onDelete()
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(.red)
            .disabled(shareService.isSaving)
        }
    }
}

struct ShareTrackPickerView: View {
    let availableTracks: [ShareSelectableTrack]
    let initialName: String
    let initialSelectedIDs: Set<String>
    let isEditingExisting: Bool
    let onSaved: (RemoteShareRecord) -> Void

    @Environment(MusicShareService.self) private var shareService
    @Environment(\.dismiss) private var dismiss

    @State private var groupName: String
    @State private var selectedIDs: Set<String>
    @State private var searchText = ""
    @State private var progressText: String?
    @State private var errorMessage: String?

    init(
        availableTracks: [ShareSelectableTrack],
        initialName: String,
        initialSelectedIDs: Set<String>,
        isEditingExisting: Bool,
        onSaved: @escaping (RemoteShareRecord) -> Void
    ) {
        self.availableTracks = availableTracks
        self.initialName = initialName
        self.initialSelectedIDs = initialSelectedIDs
        self.isEditingExisting = isEditingExisting
        self.onSaved = onSaved
        _groupName = State(initialValue: initialName)
        _selectedIDs = State(initialValue: initialSelectedIDs)
    }

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredTracks: [ShareSelectableTrack] {
        guard !trimmedQuery.isEmpty else { return availableTracks }
        return availableTracks.filter { entry in
            entry.track.title.localizedCaseInsensitiveContains(trimmedQuery)
                || entry.track.artist.localizedCaseInsensitiveContains(trimmedQuery)
                || entry.track.album.localizedCaseInsensitiveContains(trimmedQuery)
                || entry.driveItem.name.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var selectedItems: [DriveItem] {
        availableTracks
            .filter { selectedIDs.contains($0.id) }
            .map(\.driveItem)
    }

    private var allVisibleSelected: Bool {
        !filteredTracks.isEmpty && filteredTracks.allSatisfy { selectedIDs.contains($0.id) }
    }

    private var selectedSummaryText: String {
        let count = selectedItems.count
        guard count > 0 else { return "Choose at least 1 track" }
        let base = "\(count) \(count == 1 ? "track" : "tracks")"
        let totalBytes = selectedItems.reduce(Int64(0)) { $0 + max(0, $1.size ?? 0) }
        guard totalBytes > 0 else { return base }
        let sizeText = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        return "\(base) · \(sizeText)"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Text("Name")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        TextField("My Shared Music", text: $groupName)
                            .font(.subheadline.weight(.medium))
                            .textInputAutocapitalization(.words)
                            .disabled(shareService.isSaving)
                    }
                }

                Section {
                    if availableTracks.isEmpty {
                        ContentUnavailableView {
                            Label("No Google Drive Tracks", systemImage: "icloud")
                        } description: {
                            Text("Add audio files from Google Drive in the Library tab first.")
                        }
                    } else if filteredTracks.isEmpty {
                        ContentUnavailableView.search(text: trimmedQuery)
                    } else {
                        ForEach(Array(filteredTracks.enumerated()), id: \.element.id) { index, entry in
                            let isSelected = selectedIDs.contains(entry.id)

                            Button {
                                toggleSelection(entry.id)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 20, weight: .medium))
                                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                        .frame(width: 24, height: 24)

                                    Text("\(index + 1)")
                                        .font(.caption.weight(.medium).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(minWidth: 24, alignment: .trailing)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.track.title)
                                            .font(.body)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)

                                        if let subtitle = entry.track.listSubtitle(includeAlbum: false) {
                                            Text(subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer(minLength: 8)

                                    if entry.track.duration > 0 {
                                        Text(entry.track.formattedDuration)
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    } else if let sizeText = entry.track.formattedFileSize {
                                        Text(sizeText)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(shareService.isSaving)
                        }
                    }
                } header: {
                    HStack {
                        Text("Google Drive Tracks")
                        Spacer()
                        Text("\(selectedItems.count) of \(availableTracks.count) selected")
                            .textCase(nil)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(isEditingExisting ? "Edit Shared Music" : "Select Tracks")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Google Drive tracks")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .disabled(shareService.isSaving)
                }
                if !filteredTracks.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(allVisibleSelected ? "Clear" : "Select All") {
                            toggleSelectAllVisible()
                        }
                        .disabled(shareService.isSaving)
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    Divider()

                    HStack(spacing: 8) {
                        if let progressText {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 20, height: 20)
                            Text(progressText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        } else {
                            Text(selectedSummaryText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 20)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                    Button {
                        Task { await saveSelectedShare() }
                    } label: {
                        Text(primaryButtonTitle)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .controlSize(.large)
                    .disabled(selectedItems.isEmpty || shareService.isSaving)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
                .background(.bar)
            }
            .alert(
                "Couldn't Create Share Link",
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .presentationDragIndicator(.visible)
    }

    private var primaryButtonTitle: String {
        if shareService.isSaving {
            return isEditingExisting ? "Saving..." : "Creating Share Link..."
        }
        let count = selectedItems.count
        if isEditingExisting {
            return count == 0 ? "Select Tracks" : "Save Changes (\(count))"
        }
        return count == 0 ? "Select Tracks" : "Create Share Link (\(count))"
    }

    private func toggleSelection(_ id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func toggleSelectAllVisible() {
        let visibleIDs = Set(filteredTracks.map(\.id))
        if allVisibleSelected {
            selectedIDs.subtract(visibleIDs)
        } else {
            selectedIDs.formUnion(visibleIDs)
        }
    }

    private func saveSelectedShare() async {
        do {
            let record = try await shareService.saveShare(
                name: groupName,
                selectedItems: selectedItems
            ) { status in
                progressText = status
            }
            onSaved(record)
            dismiss()
        } catch {
            progressText = nil
            errorMessage = error.localizedDescription
        }
    }
}
