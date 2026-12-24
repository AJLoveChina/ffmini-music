import SwiftUI

struct DriveFolderPickerSheet: View {
    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(\.dismiss) private var dismiss

    @State private var selectedAlbumCount = 0
    @State private var lastSelectionMessage: String?

    private var closeButtonTitle: String {
        selectedAlbumCount > 0 ? "Done" : "Close"
    }

    var body: some View {
        NavigationStack {
            Group {
                if googleAuth.isSignedIn && googleAuth.hasDriveScope {
                    DriveFolderPickerView(
                        folder: .root,
                        closeButtonTitle: closeButtonTitle,
                        lastSelectionMessage: $lastSelectionMessage,
                        onAlbumSelected: handleAlbumSelected,
                        onClose: { dismiss() }
                    )
                } else {
                    GoogleSignInPromptView()
                        .navigationTitle("Google Drive")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Close") {
                                    dismiss()
                                }
                            }
                        }
                }
            }
            .navigationDestination(for: DriveFolderCrumb.self) { crumb in
                DriveFolderPickerView(
                    folder: crumb,
                    closeButtonTitle: closeButtonTitle,
                    lastSelectionMessage: $lastSelectionMessage,
                    onAlbumSelected: handleAlbumSelected,
                    onClose: { dismiss() }
                )
            }
        }
    }

    private func handleAlbumSelected(_ album: DriveAlbum, wasAlreadyAdded: Bool) {
        selectedAlbumCount += 1
        let verb = wasAlreadyAdded ? "Updated" : "Added"
        let songLabel = album.trackCount == 1 ? "song" : "songs"
        withAnimation(.snappy) {
            lastSelectionMessage = "\(verb) \"\(album.name)\" (\(album.trackCount) \(songLabel))"
        }
    }
}

struct DriveFolderPickerView: View {
    let folder: DriveFolderCrumb
    let closeButtonTitle: String
    @Binding var lastSelectionMessage: String?
    let onAlbumSelected: (DriveAlbum, Bool) -> Void
    let onClose: () -> Void

    @Environment(GoogleDriveService.self) private var driveService

    @State private var folders: [DriveItem] = []
    @State private var nextPageToken: String?
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var selectingFolderID: String?
    @State private var loadErrorMessage: String?
    @State private var selectionErrorMessage: String?

    private var isSelectingAlbum: Bool {
        selectingFolderID != nil
    }

    private var alreadyAddedIDs: Set<String> {
        Set(driveService.driveAlbums.map(\.id))
    }

    private var isCurrentFolderAdded: Bool {
        alreadyAddedIDs.contains(folder.id)
    }

    var body: some View {
        Group {
            if isLoading && folders.isEmpty {
                ProgressView("Loading folders...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadErrorMessage, folders.isEmpty {
                ContentUnavailableView {
                    Label("Couldn't Load Folders", systemImage: "exclamationmark.icloud")
                } description: {
                    Text(loadErrorMessage)
                } actions: {
                    Button("Try Again") {
                        Task { await loadFolders(reset: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if folders.isEmpty {
                ContentUnavailableView {
                    Label("No Subfolders Here", systemImage: "folder")
                } description: {
                    if folder.id == DriveFolderCrumb.root.id {
                        Text("Create a music folder in Google Drive, upload your songs into it, then refresh to select it as an album.")
                    } else {
                        Text("Tap the button below to add \"\(folder.name)\" as a music album.")
                    }
                }
            } else {
                List {
                    Section {
                        ForEach(folders) { item in
                            let isAdded = alreadyAddedIDs.contains(item.id)
                            let isSelectingThisRow = selectingFolderID == item.id

                            HStack(spacing: 12) {
                                NavigationLink(value: DriveFolderCrumb(id: item.id, name: item.displayTitle)) {
                                    HStack(spacing: 12) {
                                        Image(systemName: "folder.fill")
                                            .font(.title3)
                                            .foregroundStyle(.blue)
                                            .frame(width: 30)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.displayTitle)
                                                .font(.body.weight(.medium))
                                                .lineLimit(1)
                                            if isAdded {
                                                Text("Already added")
                                                    .font(.caption2)
                                                    .foregroundStyle(.green)
                                            }
                                        }
                                    }
                                }

                                Button {
                                    Task {
                                        await selectFolderAsAlbum(
                                            DriveFolderCrumb(id: item.id, name: item.displayTitle)
                                        )
                                    }
                                } label: {
                                    Group {
                                        if isSelectingThisRow {
                                            ProgressView()
                                                .controlSize(.small)
                                                .frame(minWidth: 44)
                                        } else {
                                            Text(isAdded ? "Update" : "Select")
                                        }
                                    }
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        isAdded
                                            ? Color.green.opacity(0.14)
                                            : Color.accentColor.opacity(0.14),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(isAdded ? .green : Color.accentColor)
                                }
                                .buttonStyle(.plain)
                                .disabled(isSelectingAlbum)
                            }
                        }
                    } header: {
                        Text("Tap a folder to browse inside, or tap Select to add one or more folders as albums.")
                            .textCase(nil)
                    }

                    if nextPageToken != nil {
                        Section {
                            Button {
                                Task { await loadFolders(reset: false) }
                            } label: {
                                HStack {
                                    Spacer()
                                    if isLoadingMore {
                                        ProgressView()
                                    } else {
                                        Text("Load More Folders")
                                    }
                                    Spacer()
                                }
                            }
                            .disabled(isLoadingMore)
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle(folder.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(closeButtonTitle) {
                    onClose()
                }
                .fontWeight(closeButtonTitle == "Done" ? .semibold : .regular)
            }
        }
        .safeAreaInset(edge: .top) {
            if let message = lastSelectionMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(message)
                        .font(.footnote.weight(.medium))
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button {
                        withAnimation(.snappy) {
                            lastSelectionMessage = nil
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss confirmation")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .safeAreaInset(edge: .bottom) {
            if folder.id != DriveFolderCrumb.root.id {
                VStack(spacing: 0) {
                    Divider()
                    Button {
                        Task { await selectFolderAsAlbum(folder) }
                    } label: {
                        Label(
                            isCurrentFolderAdded
                                ? "Update \"\(folder.name)\" Album"
                                : "Select \"\(folder.name)\" as Album",
                            systemImage: "checkmark.circle.fill"
                        )
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSelectingAlbum)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .background(.bar)
            }
        }
        .overlay {
            if isSelectingAlbum {
                ProgressView("Loading album music...")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
            }
        }
        .task(id: folder.id) {
            if folders.isEmpty {
                await loadFolders(reset: true)
            }
        }
        .refreshable {
            await loadFolders(reset: true)
        }
        .alert("Couldn't Add Album", isPresented: Binding(
            get: { selectionErrorMessage != nil },
            set: { if !$0 { selectionErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(selectionErrorMessage ?? "")
        }
    }

    private func loadFolders(reset: Bool) async {
        if reset {
            isLoading = true
            loadErrorMessage = nil
        } else {
            isLoadingMore = true
        }
        defer {
            isLoading = false
            isLoadingMore = false
        }

        do {
            let response = try await driveService.listFolders(
                inFolder: folder.id,
                pageToken: reset ? nil : nextPageToken
            )
            if reset {
                folders = response.items
            } else {
                folders.append(contentsOf: response.items)
            }
            nextPageToken = response.nextPageToken
        } catch {
            loadErrorMessage = error.localizedDescription
        }
    }

    private func selectFolderAsAlbum(_ target: DriveFolderCrumb) async {
        let wasAlreadyAdded = alreadyAddedIDs.contains(target.id)
        selectingFolderID = target.id
        defer { selectingFolderID = nil }

        do {
            let album = try await driveService.addDriveAlbum(folder: target)
            onAlbumSelected(album, wasAlreadyAdded)
        } catch {
            selectionErrorMessage = error.localizedDescription
        }
    }
}
