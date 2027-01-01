import SwiftUI
import UIKit

struct ShareMusicView: View {
    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(LocalMusicLibraryService.self) private var library
    @Environment(MusicShareService.self) private var shareService

    @State private var isPresentingTrackPicker = false
    @State private var editableName = ""
    @State private var showStopSharingConfirmation = false
    @State private var toastMessage: String?
    @State private var toastDismissTask: Task<Void, Never>?
    @State private var actionError: String?

    private var availableDriveItems: [DriveItem] {
        var seen = Set<String>()
        var result: [DriveItem] = []
        for album in driveService.driveAlbums {
            for item in album.items where item.isAudio {
                let trackID = "gdrive-\(item.id)"
                guard !library.isTrackDeleted(id: trackID) else { continue }
                if seen.insert(item.id).inserted {
                    result.append(item)
                }
            }
        }
        return result
    }

    private var trimmedEditableName: String {
        editableName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasUnsavedNameChange: Bool {
        guard let currentName = shareService.currentShare?.name else { return false }
        return !trimmedEditableName.isEmpty && trimmedEditableName != currentName
    }

    var body: some View {
        Group {
            if !googleAuth.isSignedIn || !googleAuth.hasDriveScope {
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
        .task {
            if googleAuth.isSignedIn && googleAuth.hasDriveScope {
                await shareService.refreshMyShare()
                syncEditableName()
            }
        }
        .onChange(of: shareService.currentShare?.name) { _, _ in
            syncEditableName()
        }
        .onChange(of: googleAuth.hasDriveScope) { _, hasScope in
            if hasScope && googleAuth.isSignedIn {
                Task {
                    await shareService.refreshMyShare()
                    syncEditableName()
                }
            }
        }
        .sheet(isPresented: $isPresentingTrackPicker) {
            ShareTrackPickerView(
                availableItems: availableDriveItems,
                initialName: shareService.currentShare?.name ?? MusicShareService.defaultGroupName,
                initialSelectedIDs: Set((shareService.currentManifest?.tracks ?? []).map(\.id)),
                isEditingExisting: shareService.currentShare != nil
            ) { record in
                syncEditableName()
                showToast("Share link ready")
                UIPasteboard.general.string = record.shareUrl
            }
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
                Text(toastMessage)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.82), in: Capsule())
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
                    Image(systemName: "link.badge.plus")
                        .font(.system(size: 40, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.top, 8)

                    VStack(spacing: 6) {
                        Text("No Music Is Shared")
                            .font(.title3.weight(.semibold))
                        Text("Pick Google Drive tracks to create a public share link. Friends can open the link, view all tracks, add copies to their own Google Drive, and play them in FFmini Music.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    Button {
                        isPresentingTrackPicker = true
                    } label: {
                        Label("Select Tracks to Share", systemImage: "music.note.list")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .disabled(availableDriveItems.isEmpty || shareService.isSaving)

                    if availableDriveItems.isEmpty {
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
                SharePermissionNoticeRow()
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

        return List {
            Section {
                HStack(spacing: 10) {
                    TextField("Share Group Name", text: $editableName)
                        .textInputAutocapitalization(.words)
                        .disabled(shareService.isSaving)
                        .submitLabel(.done)
                        .onSubmit {
                            if hasUnsavedNameChange {
                                Task { await performRename() }
                            }
                        }

                    if hasUnsavedNameChange {
                        Button("Save") {
                            Task { await performRename() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(shareService.isSaving)
                    }
                }
            } header: {
                Text("Share Group Name")
            } footer: {
                Text("You can share one active group at a time. Editing the name or tracks keeps the same share link.")
            }

            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text(share.shareUrl)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    HStack(spacing: 10) {
                        Button {
                            UIPasteboard.general.string = share.shareUrl
                            showToast("Link copied")
                        } label: {
                            Label("Copy Link", systemImage: "doc.on.doc")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        if let url = share.url {
                            ShareLink(item: url, subject: Text(share.name)) {
                                Label("Share", systemImage: "square.and.arrow.up")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
                .padding(.vertical, 4)

                SharePermissionNoticeRow()
            } header: {
                Text("Share Link")
            }

            Section {
                if tracks.isEmpty {
                    Text("\(trackCount) \(trackCount == 1 ? "track" : "tracks") shared")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(tracks) { track in
                        HStack(spacing: 10) {
                            Image(systemName: "music.note")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(width: 20)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.displayTitle)
                                    .font(.body)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text(track.formatBadge)
                                    if let size = track.formattedSize {
                                        Text("·")
                                        Text(size)
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 0)
                        }
                    }
                }

                Button {
                    isPresentingTrackPicker = true
                } label: {
                    Label("Edit Shared Tracks", systemImage: "pencil")
                }
                .disabled(availableDriveItems.isEmpty || shareService.isSaving)
            } header: {
                HStack {
                    Text("Shared Tracks")
                    Spacer()
                    Text("\(trackCount)")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button(role: .destructive) {
                    showStopSharingConfirmation = true
                } label: {
                    HStack {
                        Spacer()
                        if shareService.isSaving {
                            ProgressView()
                                .controlSize(.small)
                                .padding(.trailing, 6)
                            Text(shareService.statusMessage ?? "Updating...")
                        } else {
                            Text("Stop Sharing")
                                .font(.body.weight(.medium))
                        }
                        Spacer()
                    }
                }
                .disabled(shareService.isSaving)
            } footer: {
                Text("Stopping deletes this share link and sets tracks shared by FFmini Music back to private in Google Drive.")
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await shareService.refreshMyShare()
            syncEditableName()
        }
    }

    private func syncEditableName() {
        editableName = shareService.currentShare?.name ?? MusicShareService.defaultGroupName
    }

    private func performRename() async {
        do {
            _ = try await shareService.renameShare(to: trimmedEditableName)
            showToast("Name updated")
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

struct SharePermissionNoticeRow: View {
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "globe")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.blue)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text("Anyone with the link")
                    .font(.subheadline.weight(.semibold))
                Text("Anyone on the internet with this link can view these tracks and save a copy to their Google Drive. Files remain unlisted and won't appear in search.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }
}

struct ShareTrackPickerView: View {
    let availableItems: [DriveItem]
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
        availableItems: [DriveItem],
        initialName: String,
        initialSelectedIDs: Set<String>,
        isEditingExisting: Bool,
        onSaved: @escaping (RemoteShareRecord) -> Void
    ) {
        self.availableItems = availableItems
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

    private var filteredItems: [DriveItem] {
        guard !trimmedQuery.isEmpty else { return availableItems }
        return availableItems.filter { item in
            item.displayTitle.localizedCaseInsensitiveContains(trimmedQuery)
                || item.name.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var selectedItems: [DriveItem] {
        availableItems.filter { selectedIDs.contains($0.id) }
    }

    private var allVisibleSelected: Bool {
        !filteredItems.isEmpty && filteredItems.allSatisfy { selectedIDs.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Share Group Name") {
                    TextField("My Shared Music", text: $groupName)
                        .textInputAutocapitalization(.words)
                        .disabled(shareService.isSaving)
                }

                Section {
                    SharePermissionNoticeRow()
                }

                Section {
                    if availableItems.isEmpty {
                        ContentUnavailableView {
                            Label("No Google Drive Tracks", systemImage: "icloud")
                        } description: {
                            Text("Add audio files from Google Drive in the Library tab first.")
                        }
                    } else if filteredItems.isEmpty {
                        ContentUnavailableView.search(text: trimmedQuery)
                    } else {
                        ForEach(filteredItems) { item in
                            let isSelected = selectedIDs.contains(item.id)
                            Button {
                                toggleSelection(item.id)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.6))

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.displayTitle)
                                            .font(.body)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)

                                        HStack(spacing: 6) {
                                            if let ext = item.inferredExtension?.uppercased() {
                                                Text(ext)
                                            }
                                            if let size = item.formattedSize {
                                                Text("·")
                                                Text(size)
                                            }
                                        }
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }

                                    Spacer(minLength: 0)
                                }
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
                        Text("\(selectedItems.count) selected")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(isEditingExisting ? "Edit Shared Music" : "Share Music")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Google Drive tracks")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .disabled(shareService.isSaving)
                }
                if !filteredItems.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(allVisibleSelected ? "Deselect All" : "Select All") {
                            toggleSelectAllVisible()
                        }
                        .disabled(shareService.isSaving)
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    Divider()
                    if let progressText {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(progressText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 16)
                    }

                    Button {
                        Task { await saveSelectedShare() }
                    } label: {
                        Text(primaryButtonTitle)
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .controlSize(.large)
                    .disabled(selectedItems.isEmpty || shareService.isSaving)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .padding(.top, progressText == nil ? 8 : 0)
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
    }

    private var primaryButtonTitle: String {
        if shareService.isSaving {
            return "Saving..."
        }
        let count = selectedItems.count
        if isEditingExisting {
            return count == 0 ? "Select Tracks" : "Update Share Link (\(count))"
        }
        return count == 0 ? "Select Tracks" : "Get Share Link (\(count))"
    }

    private func toggleSelection(_ id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func toggleSelectAllVisible() {
        let visibleIDs = Set(filteredItems.map(\.id))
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
