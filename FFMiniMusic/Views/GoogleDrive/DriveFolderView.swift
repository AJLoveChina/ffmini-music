import SwiftUI

struct DriveFolderView: View {
    let folder: DriveFolderCrumb

    @Environment(GoogleDriveService.self) private var driveService
    @Environment(AudioPlayerService.self) private var player

    @State private var items: [DriveItem] = []
    @State private var nextPageToken: String?
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var searchResults: [DriveItem] = []
    @State private var isSearching = false
    @State private var offlineNotice: String?

    private var isShowingSearch: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var displayedItems: [DriveItem] {
        isShowingSearch ? searchResults : items
    }

    private var displayedAudioItems: [DriveItem] {
        displayedItems.filter(\.isAudio)
    }

    var body: some View {
        Group {
            if isLoading && items.isEmpty {
                ProgressView("Loading Google Drive...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, items.isEmpty {
                ContentUnavailableView {
                    Label("Couldn't Load Folder", systemImage: "exclamationmark.icloud")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Try Again") {
                        Task { await loadFolder(reset: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if displayedItems.isEmpty {
                if isShowingSearch {
                    if isSearching {
                        ProgressView("Searching Google Drive audio...")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView.search(text: searchText)
                    }
                } else {
                    ContentUnavailableView(
                        "No Audio Files or Folders",
                        systemImage: "folder",
                        description: Text("Upload MP3, M4A, FLAC, or WAV files to this Google Drive folder and pull to refresh.")
                    )
                }
            } else {
                listView
            }
        }
        .navigationTitle(folder.name)
        .navigationBarTitleDisplayMode(folder.id == DriveFolderCrumb.root.id ? .large : .inline)
        .searchable(text: $searchText, prompt: "Search audio across Drive")
        .onSubmit(of: .search) {
            Task { await performSearch() }
        }
        .onChange(of: searchText) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchResults = []
            }
        }
        .task(id: folder.id) {
            if items.isEmpty {
                await loadFolder(reset: true)
            }
        }
        .refreshable {
            if isShowingSearch {
                await performSearch()
            } else {
                await loadFolder(reset: true)
            }
        }
        .alert("Offline Download", isPresented: Binding(
            get: { offlineNotice != nil },
            set: { if !$0 { offlineNotice = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(offlineNotice ?? "")
        }
        .withMiniPlayer()
    }

    private var listView: some View {
        List {
            if isShowingSearch {
                Section("Search Results (\(searchResults.count))") {
                    ForEach(searchResults) { item in
                        audioRow(for: item)
                    }
                }
            } else {
                let folders = items.filter(\.isFolder)
                let audioFiles = items.filter(\.isAudio)

                if !folders.isEmpty {
                    Section("Folders") {
                        ForEach(folders) { item in
                            NavigationLink(value: DriveFolderCrumb(id: item.id, name: item.name)) {
                                HStack(spacing: 12) {
                                    Image(systemName: "folder.fill")
                                        .font(.title3)
                                        .foregroundStyle(.blue)
                                        .frame(width: 32)
                                    Text(item.name)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }

                if !audioFiles.isEmpty {
                    Section("Audio Files (\(audioFiles.count))") {
                        ForEach(audioFiles) { item in
                            audioRow(for: item)
                        }
                    }
                }

                if nextPageToken != nil {
                    Section {
                        Button {
                            Task { await loadFolder(reset: false) }
                        } label: {
                            HStack {
                                Spacer()
                                if isLoadingMore {
                                    ProgressView()
                                } else {
                                    Text("Load More")
                                }
                                Spacer()
                            }
                        }
                        .disabled(isLoadingMore)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    @ViewBuilder
    private func audioRow(for item: DriveItem) -> some View {
        let trackID = "gdrive-\(item.id)"
        let isCurrent = player.currentTrack?.id == trackID
        let downloadProgress = driveService.activeDownloads[item.id]
        let isOffline = driveService.isDownloadedOffline(fileId: item.id)
        let isCached = driveService.isCached(fileId: item.id)

        HStack(spacing: 12) {
            Button {
                playDriveItem(item)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [.blue, .teal],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 44, height: 44)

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

                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.displayTitle)
                            .font(.body.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            if let ext = item.inferredExtension?.uppercased() {
                                Text(ext)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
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
                    Task { await downloadOffline(item) }
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(.secondary)
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Download for offline playback")
            }
        }
        .contextMenu {
            Button {
                playDriveItem(item)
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
                    Task { await downloadOffline(item) }
                } label: {
                    Label("Download for Offline", systemImage: "arrow.down.circle")
                }
            }
        }
    }

    private func playDriveItem(_ item: DriveItem) {
        let tracks = displayedAudioItems.map { audioItem in
            audioItem.toTrack(offlineRelativePath: driveService.offlineRelativePath(forFileID: audioItem.id))
        }
        let targetTrack = item.toTrack(offlineRelativePath: driveService.offlineRelativePath(forFileID: item.id))
        player.play(track: targetTrack, in: tracks)
    }

    private func downloadOffline(_ item: DriveItem) async {
        do {
            let track = try await driveService.downloadForOffline(item: item)
            offlineNotice = "Saved \"\(track.title)\" for offline playback in your Library."
        } catch {
            offlineNotice = "Download failed: \(error.localizedDescription)"
        }
    }

    private func loadFolder(reset: Bool) async {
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
            let response = try await driveService.listItems(
                inFolder: folder.id,
                pageToken: reset ? nil : nextPageToken
            )
            if reset {
                items = response.items
            } else {
                items.append(contentsOf: response.items)
            }
            nextPageToken = response.nextPageToken
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func performSearch() async {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResults = []
            return
        }
        isSearching = true
        defer { isSearching = false }

        do {
            let response = try await driveService.searchAudioFiles(keyword: query)
            searchResults = response.items
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
