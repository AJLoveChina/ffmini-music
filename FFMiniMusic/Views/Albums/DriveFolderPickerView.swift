import SwiftUI

struct DriveFolderPickerSheet: View {
    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if googleAuth.isSignedIn && googleAuth.hasDriveScope {
                    DriveFolderPickerView(folder: .root) {
                        dismiss()
                    }
                } else {
                    GoogleSignInPromptView()
                        .navigationTitle("Google Drive")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
            .navigationDestination(for: DriveFolderCrumb.self) { crumb in
                DriveFolderPickerView(folder: crumb) {
                    dismiss()
                }
            }
        }
    }
}

struct DriveFolderPickerView: View {
    let folder: DriveFolderCrumb
    let onAlbumAdded: () -> Void

    @Environment(GoogleDriveService.self) private var driveService

    @State private var folders: [DriveItem] = []
    @State private var nextPageToken: String?
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var isSelectingAlbum = false
    @State private var errorMessage: String?

    private var alreadyAddedIDs: Set<String> {
        Set(driveService.driveAlbums.map(\.id))
    }

    var body: some View {
        Group {
            if isLoading && folders.isEmpty {
                ProgressView("Loading folders...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, folders.isEmpty {
                ContentUnavailableView {
                    Label("Couldn't Load Folders", systemImage: "exclamationmark.icloud")
                } description: {
                    Text(errorMessage)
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
                                    Text(isAdded ? "Update" : "Select")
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
                        Text("Tap a folder to browse inside, or tap Select to add it as an album.")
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
        .safeAreaInset(edge: .bottom) {
            if folder.id != DriveFolderCrumb.root.id {
                VStack(spacing: 0) {
                    Divider()
                    Button {
                        Task { await selectFolderAsAlbum(folder) }
                    } label: {
                        Label("Select \"\(folder.name)\" as Album", systemImage: "checkmark.circle.fill")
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
            get: { errorMessage != nil && !folders.isEmpty },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func loadFolders(reset: Bool) async {
        if reset {
            isLoading = true
            errorMessage = nil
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
            errorMessage = error.localizedDescription
        }
    }

    private func selectFolderAsAlbum(_ target: DriveFolderCrumb) async {
        isSelectingAlbum = true
        defer { isSelectingAlbum = false }

        do {
            _ = try await driveService.addDriveAlbum(folder: target)
            onAlbumAdded()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
