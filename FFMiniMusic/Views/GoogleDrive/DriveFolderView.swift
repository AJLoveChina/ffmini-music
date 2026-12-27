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
    private struct PendingCacheWarning: Identifiable {
        let id = UUID()
        let item: DriveItem
        let estimate: GoogleDriveService.CacheDownloadEstimate
    }

    @State private var offlineNotice: String?
    @State private var pendingCacheWarning: PendingCacheWarning?
    @State private var pendingCacheLimitSelection: PendingCacheWarning?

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
                    Button {
                        Task { await loadFolder(reset: true) }
                    } label: {
                        Text("Try Again")
                            .font(.body.weight(.semibold))
                            .frame(width: 180, height: 28)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .controlSize(.large)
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
        .ambientHeaderBackground()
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
        .alert(
            "Cache Limit Will Be Reached",
            isPresented: Binding(
                get: { pendingCacheWarning != nil },
                set: { if !$0 { pendingCacheWarning = nil } }
            ),
            presenting: pendingCacheWarning
        ) { pending in
            if let recommendedOption = pending.estimate.recommendedCacheSizeOption() {
                Button(
                    recommendedOption.isUnlimited
                        ? "Set to Unlimited & Download"
                        : "Increase to \(recommendedOption.displayName) & Download"
                ) {
                    pendingCacheWarning = nil
                    applyCacheLimitAndDownload(recommendedOption, item: pending.item)
                }
            }
            if pending.estimate.hasMultipleHigherCacheOptions {
                Button("Choose Cache Limit…") {
                    pendingCacheWarning = nil
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(150))
                        pendingCacheLimitSelection = pending
                    }
                }
            }
            Button("Download Anyway") {
                pendingCacheWarning = nil
                Task { await downloadOffline(pending.item) }
            }
            Button("Cancel", role: .cancel) {
                pendingCacheWarning = nil
            }
        } message: { pending in
            Text(pending.estimate.warningMessage)
        }
        .sheet(item: $pendingCacheLimitSelection) { pending in
            CacheLimitPickerSheet(
                estimate: pending.estimate,
                currentLimitOption: driveService.maxCacheSizeOption
            ) { newOption in
                applyCacheLimitAndDownload(newOption, item: pending.item)
            }
        }
        .withMiniPlayer()
    }

    private var listView: some View {
        List {
            if isShowingSearch {
                Section("Search Results (\(searchResults.count))") {
                    ForEach(searchResults) { item in
                        audioRow(for: item)
                            .listRowSeparator(.hidden)
                    }
                }
            } else {
                let folders = items.filter(\.isFolder)
                let audioFiles = items.filter(\.isAudio)

                if !folders.isEmpty {
                    Section("Folders") {
                        ForEach(folders) { item in
                            NavigationLink(value: DriveFolderCrumb(id: item.id, name: item.displayTitle)) {
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(Color.blue.opacity(0.14))
                                            .frame(width: 48, height: 48)
                                        Image(systemName: "folder.fill")
                                            .font(.system(size: 20, weight: .semibold))
                                            .foregroundStyle(.blue)
                                    }
                                    Text(item.displayTitle)
                                        .font(.body)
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
                                .listRowSeparator(.hidden)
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
                                        .font(.subheadline.weight(.semibold))
                                }
                                Spacer()
                            }
                            .frame(minHeight: 36)
                        }
                        .disabled(isLoadingMore)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder
    private func audioRow(for item: DriveItem) -> some View {
        let trackID = "gdrive-\(item.id)"
        let isCurrent = player.currentTrack?.id == trackID
        let downloadProgress = driveService.activeDownloads[item.id]
        let isOffline = driveService.isAvailableOffline(fileId: item.id)
        let isCached = driveService.isCached(fileId: item.id)

        HStack(spacing: 12) {
            Button {
                playDriveItem(item)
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

            Group {
                if let progress = downloadProgress, progress.isFinite {
                    ProgressView(value: min(1.0, max(0.0, progress)))
                        .progressViewStyle(.circular)
                        .frame(width: 24, height: 24)
                } else if isOffline {
                    Button {
                        driveService.removeOfflineCopy(fileId: item.id)
                    } label: {
                        Image(systemName: "checkmark.icloud")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove offline download")
                } else {
                    Button {
                        requestDownloadOffline(item)
                    } label: {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Download for offline playback")
                }
            }
            .frame(width: 36, height: 36)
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
                    requestDownloadOffline(item)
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

    private func requestDownloadOffline(_ item: DriveItem) {
        let estimate = driveService.estimateCacheImpact(for: [item])
        if estimate.exceedsCacheLimit {
            pendingCacheWarning = PendingCacheWarning(item: item, estimate: estimate)
            return
        }
        Task { await downloadOffline(item) }
    }

    private func applyCacheLimitAndDownload(_ newOption: CacheSizeOption, item: DriveItem) {
        let protected: Set<String> = player.currentTrack?.driveFileId.map { [$0] } ?? []
        driveService.setMaxCacheSizeOption(newOption, protectedFileIDs: protected)
        Task { await downloadOffline(item) }
    }

    private func downloadOffline(_ item: DriveItem) async {
        do {
            let track = try await driveService.downloadForOffline(item: item)
            offlineNotice = "Saved \"\(track.title)\" for offline playback in your Library."
        } catch is CancellationError {
            return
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
                items = deduplicated(response.items)
            } else {
                items = deduplicated(items + response.items)
            }
            nextPageToken = response.nextPageToken
        } catch is CancellationError {
            return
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
            searchResults = deduplicated(response.items)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deduplicated(_ source: [DriveItem]) -> [DriveItem] {
        var seen = Set<String>()
        return source.filter { seen.insert($0.id).inserted }
    }
}
