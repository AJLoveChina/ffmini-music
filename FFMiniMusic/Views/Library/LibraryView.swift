import SwiftUI
import UIKit

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all = "All Music"
    case local = "Local Files"
    case googleDrive = "Google Drive"
    case driveOffline = "Drive Offline"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .all: return "music.note.list"
        case .local: return "iphone"
        case .googleDrive: return "icloud"
        case .driveOffline: return "checkmark.icloud"
        }
    }
}

private struct LibraryCatalogSnapshot {
    let allTracksCount: Int
    let filteredTracks: [Track]
    let filterCounts: [LibraryFilter: Int]
    let hasAnyDriveTracks: Bool
    let downloadableDriveTracks: [Track]

    static let empty = LibraryCatalogSnapshot(
        allTracksCount: 0,
        filteredTracks: [],
        filterCounts: [.all: 0, .local: 0, .googleDrive: 0, .driveOffline: 0],
        hasAnyDriveTracks: false,
        downloadableDriveTracks: []
    )
}

struct LibraryView: View {
    @Environment(LocalMusicLibraryService.self) private var library
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(AudioPlayerService.self) private var player
    @Environment(\.colorScheme) private var colorScheme

    private struct DrivePickerPresentation: Identifiable {
        let id = UUID()
        let searchQuery: String?
    }

    private struct LocalUploadPresentation: Identifiable {
        let id = UUID()
        let preselectedTrackIDs: Set<String>?
    }

    private struct CatalogRebuildTrigger: Equatable {
        let libraryRevision: Int
        let driveRevision: Int
        let filter: LibraryFilter
        let searchQuery: String
    }

    private struct PendingDownloadConfirmation: Identifiable {
        let id = UUID()
        let targets: [Track]
        let estimate: GoogleDriveService.CacheDownloadEstimate
        let exitsSelectionModeOnConfirm: Bool
    }

    @State private var selectedFilter: LibraryFilter = .all
    @State private var searchText = ""
    @State private var catalogSnapshot = LibraryCatalogSnapshot.empty
    @State private var isShowingFileImporter = false
    @State private var drivePickerPresentation: DrivePickerPresentation?
    @State private var localUploadPresentation: LocalUploadPresentation?
    @State private var isSelectingForDownload = false
    @State private var selectedDownloadTrackIDs: Set<String> = []
    @State private var isBatchDownloading = false
    @State private var batchDownloadCompleted = 0
    @State private var batchDownloadTotal = 0
    @State private var batchDownloadTask: Task<Void, Never>?
    @State private var pendingDownloadConfirmation: PendingDownloadConfirmation?
    @State private var pendingCacheLimitSelection: PendingDownloadConfirmation?
    @State private var toastMessage: String?
    @State private var toastDismissTask: Task<Void, Never>?
    @State private var newlyAddedTrackIDs: Set<String> = []
    @State private var isNewlyAddedHighlightLit = false
    @State private var newlyAddedHighlightTask: Task<Void, Never>?
    @State private var pendingScrollToTrackID: String?
    @State private var alertTitle = "Import Notice"
    @State private var alertMessage: String?

    private var trimmedSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearchingLibrary: Bool {
        !trimmedSearchQuery.isEmpty
    }

    private var catalogTrigger: CatalogRebuildTrigger {
        CatalogRebuildTrigger(
            libraryRevision: library.catalogRevision,
            driveRevision: driveService.catalogRevision,
            filter: selectedFilter,
            searchQuery: trimmedSearchQuery
        )
    }

    private var filteredTracks: [Track] {
        catalogSnapshot.filteredTracks
    }

    private var downloadableDriveTracks: [Track] {
        catalogSnapshot.downloadableDriveTracks
    }

    private var selectedDownloadableTracks: [Track] {
        downloadableDriveTracks.filter { selectedDownloadTrackIDs.contains($0.id) }
    }

    private var allDownloadableSelected: Bool {
        !downloadableDriveTracks.isEmpty
            && downloadableDriveTracks.allSatisfy { selectedDownloadTrackIDs.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if catalogSnapshot.allTracksCount == 0 && !isSearchingLibrary {
                    emptyStateView
                } else {
                    trackListView
                }
            }
            .ambientHeaderBackground()
            .navigationTitle("Library")
            .searchable(text: $searchText, prompt: "Search songs, artists")
            .toolbar {
                if isSelectingForDownload {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") {
                            exitDownloadSelectionMode()
                        }
                    }

                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button(allDownloadableSelected ? "Deselect All" : "Select All") {
                            toggleSelectAllForDownload()
                        }
                        .disabled(downloadableDriveTracks.isEmpty)

                        Button {
                            startDownloadSelected()
                        } label: {
                            Text(selectedDownloadableTracks.isEmpty ? "Download" : "Download (\(selectedDownloadableTracks.count))")
                                .fontWeight(.semibold)
                        }
                        .disabled(selectedDownloadableTracks.isEmpty)
                    }
                } else {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        filterDropdownMenu
                        if catalogSnapshot.allTracksCount > 0 {
                            playbackModeButton
                        }
                    }

                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if catalogSnapshot.hasAnyDriveTracks {
                            downloadToolbarMenu
                        }
                        importMenu
                    }
                }
            }
            .onAppear {
                rebuildCatalogSnapshot()
            }
            .onChange(of: catalogTrigger) { _, _ in
                rebuildCatalogSnapshot()
            }
            .fileImporter(
                isPresented: $isShowingFileImporter,
                allowedContentTypes: LocalMusicLibraryService.supportedDocumentTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    Task {
                        let summary = await library.importFiles(from: urls)
                        rebuildCatalogSnapshot()
                        handleNewlyAddedTracks(
                            ids: summary.importedTrackIDs,
                            toastText: summary.message
                        )
                    }
                case .failure(let error):
                    alertTitle = "Import Notice"
                    alertMessage = error.localizedDescription
                }
            }
            .sheet(item: $drivePickerPresentation) { presentation in
                DriveFolderPickerSheet(initialSearchQuery: presentation.searchQuery) { addedIDs, skippedDuplicates in
                    rebuildCatalogSnapshot()
                    let message = Self.driveAdditionToastMessage(
                        addedCount: addedIDs.count,
                        skippedDuplicateCount: skippedDuplicates
                    )
                    handleNewlyAddedTracks(ids: addedIDs, toastText: message)
                }
            }
            .sheet(item: $localUploadPresentation) { presentation in
                NavigationStack {
                    UploadLocalMusicView(
                        preselectedTrackIDs: presentation.preselectedTrackIDs,
                        isPresentedModally: true
                    ) { uploadedCount in
                        rebuildCatalogSnapshot()
                        let songWord = uploadedCount == 1 ? "song" : "songs"
                        showToast("Uploaded \(uploadedCount) \(songWord) to Google Drive")
                    }
                }
            }
            .alert(alertTitle, isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .alert(
                "Cache Limit Will Be Reached",
                isPresented: Binding(
                    get: { pendingDownloadConfirmation != nil },
                    set: { if !$0 { pendingDownloadConfirmation = nil } }
                ),
                presenting: pendingDownloadConfirmation
            ) { pending in
                if let recommendedOption = pending.estimate.recommendedCacheSizeOption() {
                    Button(
                        recommendedOption.isUnlimited
                            ? "Set to Unlimited & Download"
                            : "Increase to \(recommendedOption.displayName) & Download"
                    ) {
                        pendingDownloadConfirmation = nil
                        applyCacheLimitAndDownload(recommendedOption, pending: pending)
                    }
                }
                if pending.estimate.hasMultipleHigherCacheOptions {
                    Button("Choose Cache Limit…") {
                        pendingDownloadConfirmation = nil
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(150))
                            pendingCacheLimitSelection = pending
                        }
                    }
                }
                Button("Download Anyway") {
                    pendingDownloadConfirmation = nil
                    if pending.exitsSelectionModeOnConfirm {
                        exitDownloadSelectionMode()
                    }
                    startBatchDownload(pending.targets)
                }
                Button("Cancel", role: .cancel) {
                    pendingDownloadConfirmation = nil
                }
            } message: { pending in
                Text(pending.estimate.warningMessage)
            }
            .overlay(alignment: .top) {
                if let toastMessage {
                    successToastBanner(message: toastMessage)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.28), value: toastMessage)
            .withMiniPlayer()
        }
        .sheet(item: $pendingCacheLimitSelection) { pending in
            CacheLimitPickerSheet(
                estimate: pending.estimate,
                currentLimitOption: driveService.maxCacheSizeOption
            ) { newOption in
                applyCacheLimitAndDownload(newOption, pending: pending)
            }
        }
    }

    private func rebuildCatalogSnapshot() {
        let all = LibraryTrackCatalog.combinedTracks(
            localTracks: library.tracks,
            driveAlbums: driveService.driveAlbums,
            deletedTrackIDs: library.deletedTrackIDs,
            offlinePathProvider: { driveService.offlineRelativePath(forFileID: $0) }
        )

        var localCount = 0
        var driveCount = 0
        var driveOfflineCount = 0
        var filtered: [Track] = []
        filtered.reserveCapacity(all.count)
        var downloadable: [Track] = []

        let query = trimmedSearchQuery
        let hasQuery = !query.isEmpty
        let cachedIDs = driveService.cachedFileIDs
        let offlineIDs = driveService.offlineFileIDs

        for track in all {
            let isLocal = track.source == .localFile
            let isDrive = track.source == .googleDrive
            let isDriveOffline: Bool

            if isDrive {
                driveCount += 1
                let fileId = track.driveFileId
                isDriveOffline = track.localRelativePath != nil
                    || (fileId.map { offlineIDs.contains($0) || cachedIDs.contains($0) } ?? false)
                if isDriveOffline {
                    driveOfflineCount += 1
                }
            } else {
                if isLocal {
                    localCount += 1
                }
                isDriveOffline = false
            }

            let matchesFilter: Bool
            switch selectedFilter {
            case .all:
                matchesFilter = true
            case .local:
                matchesFilter = isLocal
            case .googleDrive:
                matchesFilter = isDrive
            case .driveOffline:
                matchesFilter = isDriveOffline
            }
            guard matchesFilter else { continue }

            if hasQuery {
                let matchesQuery = track.title.localizedCaseInsensitiveContains(query)
                    || track.artist.localizedCaseInsensitiveContains(query)
                    || track.album.localizedCaseInsensitiveContains(query)
                guard matchesQuery else { continue }
            }

            filtered.append(track)
            if isDrive && !isDriveOffline {
                downloadable.append(track)
            }
        }

        catalogSnapshot = LibraryCatalogSnapshot(
            allTracksCount: all.count,
            filteredTracks: filtered,
            filterCounts: [
                .all: all.count,
                .local: localCount,
                .googleDrive: driveCount,
                .driveOffline: driveOfflineCount
            ],
            hasAnyDriveTracks: driveCount > 0,
            downloadableDriveTracks: downloadable
        )
    }

    private var filterDropdownMenu: some View {
        Menu {
            ForEach(LibraryFilter.allCases) { filter in
                let count = catalogSnapshot.filterCounts[filter] ?? 0
                Button {
                    withAnimation(.snappy) {
                        selectedFilter = filter
                    }
                } label: {
                    HStack {
                        Label("\(filter.rawValue) (\(count))", systemImage: filter.systemImage)
                        if selectedFilter == filter {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Image(systemName: selectedFilter == .all ? "line.3.horizontal.decrease" : selectedFilter.systemImage)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Color.primary)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Filter Library")
        .accessibilityValue(selectedFilter.rawValue)
    }

    private var playbackModeButton: some View {
        let mode = player.queue.playbackMode
        return Button {
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred()
            withAnimation(.snappy) {
                player.cyclePlaybackMode()
            }
        } label: {
            Image(systemName: mode.systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(mode.accessibilityLabel)
        .accessibilityHint("Tap to switch between List Order, Shuffle, and Single Song.")
    }

    private var downloadToolbarMenu: some View {
        Menu {
            if isBatchDownloading {
                Text("Downloading \(min(batchDownloadCompleted + 1, max(1, batchDownloadTotal))) of \(batchDownloadTotal)…")

                Button(role: .destructive) {
                    cancelBatchDownload()
                } label: {
                    Label("Cancel Download", systemImage: "xmark.circle")
                }
            } else if downloadableDriveTracks.isEmpty {
                Text("All Google Drive songs here are already downloaded")
            } else {
                Button {
                    requestBatchDownload(downloadableDriveTracks, exitsSelectionModeOnConfirm: false)
                } label: {
                    Label("Download All (\(downloadableDriveTracks.count))", systemImage: "arrow.down.circle")
                }

                Button {
                    enterDownloadSelectionMode()
                } label: {
                    Label("Download Selected…", systemImage: "checkmark.circle")
                }
            }
        } label: {
            Group {
                if isBatchDownloading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(downloadableDriveTracks.isEmpty ? Color.secondary : Color.primary)
                }
            }
            .frame(width: 34, height: 34)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Download Google Drive Music")
    }

    private var importMenu: some View {
        Menu {
            Button {
                isShowingFileImporter = true
            } label: {
                Label("From Local Files", systemImage: TrackSource.localFile.systemImage)
            }

            Button {
                openDrivePicker()
            } label: {
                Label("From Google Drive", systemImage: TrackSource.googleDrive.systemImage)
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Add Music")
    }

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("No Music Yet", systemImage: "music.note")
        } description: {
            Text("Add audio files (MP3, M4A, FLAC, WAV) from your device or Google Drive.")
        } actions: {
            VStack(spacing: 12) {
                Button {
                    isShowingFileImporter = true
                } label: {
                    Label("From Local Files", systemImage: TrackSource.localFile.systemImage)
                        .font(.body.weight(.semibold))
                        .frame(width: 240, height: 28)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .controlSize(.large)

                Button {
                    openDrivePicker()
                } label: {
                    Label("From Google Drive", systemImage: TrackSource.googleDrive.systemImage)
                        .font(.body.weight(.semibold))
                        .frame(width: 240, height: 28)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .controlSize(.large)
            }
            .padding(.top, 4)
        }
    }

    private var trackListView: some View {
        ScrollViewReader { scrollProxy in
            List {
                if isBatchDownloading {
                    batchDownloadBanner
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }

                if isSelectingForDownload {
                    downloadSelectionBanner
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 6, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }

                if selectedFilter != .all && !isSelectingForDownload {
                    activeFilterBanner
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }

                if filteredTracks.isEmpty {
                    Group {
                        if isSearchingLibrary {
                            ContentUnavailableView.search(text: trimmedSearchQuery)
                        } else {
                            ContentUnavailableView {
                                Label("No \(selectedFilter.rawValue)", systemImage: selectedFilter.systemImage)
                            } description: {
                                Text("There are no tracks matching this filter yet.")
                            } actions: {
                                Button("Show All Music") {
                                    withAnimation(.snappy) {
                                        selectedFilter = .all
                                    }
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                    .padding(.vertical, isSearchingLibrary ? 20 : 32)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(filteredTracks) { track in
                        LibraryTrackRowCell(
                            track: track,
                            isSelectingForDownload: isSelectingForDownload,
                            isSelectedForDownload: selectedDownloadTrackIDs.contains(track.id),
                            isNewlyAddedHighlighted: isNewlyAddedHighlightLit && newlyAddedTrackIDs.contains(track.id),
                            onPlay: {
                                player.play(track: track, in: filteredTracks)
                            },
                            onToggleDownloadSelection: {
                                toggleTrackSelection(track.id)
                            },
                            onUploadToDrive: {
                                openLocalUploadSheet(preselectedTrackIDs: [track.id])
                            },
                            onDelete: {
                                moveTrackToDeleted(track)
                            }
                        )
                        .id(track.id)
                    }
                }

                if isSearchingLibrary && !isSelectingForDownload {
                    searchInGoogleDriveButton
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .refreshable {
                await refreshDriveAlbums()
            }
            .onChange(of: pendingScrollToTrackID) { _, targetID in
                guard let targetID, filteredTracks.contains(where: { $0.id == targetID }) else { return }
                withAnimation(.snappy) {
                    scrollProxy.scrollTo(targetID, anchor: .top)
                }
                pendingScrollToTrackID = nil
            }
            .overlay {
                if library.isImporting {
                    ProgressView("Importing music...")
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
                }
            }
        }
    }

    private var bannerSurfaceColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color(.secondarySystemBackground)
    }

    private var activeFilterBanner: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: selectedFilter.systemImage)
                Text(selectedFilter.rawValue)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)

            Spacer()

            if selectedFilter == .local, (catalogSnapshot.filterCounts[.local] ?? 0) > 0 {
                Button {
                    let visibleLocalIDs = Set(
                        filteredTracks
                            .filter { $0.source == .localFile && $0.hasLocalFileOnDisk }
                            .map(\.id)
                    )
                    openLocalUploadSheet(preselectedTrackIDs: visibleLocalIDs.isEmpty ? nil : visibleLocalIDs)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "icloud.and.arrow.up")
                            .font(.caption.weight(.semibold))
                        Text("Upload")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Upload Local Files to Google Drive")
            }

            Button {
                withAnimation(.snappy) {
                    selectedFilter = .all
                }
            } label: {
                HStack(spacing: 4) {
                    Text("Clear")
                        .font(.caption.weight(.medium))
                    Image(systemName: "xmark")
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(bannerSurfaceColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func successToastBanner(message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle")
                .foregroundStyle(.primary)
            Text(message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                dismissToast()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }

    private var searchInGoogleDriveButton: some View {
        Button {
            openDrivePicker(searchQuery: trimmedSearchQuery)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "icloud")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Search \"\(trimmedSearchQuery)\" in Google Drive")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("Auto-copies search keyword to paste")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(bannerSurfaceColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Search \(trimmedSearchQuery) in Google Drive")
        .accessibilityHint("Copies the search keyword to your clipboard and opens Google Drive Picker.")
    }

    private var batchDownloadBanner: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("Downloading \(min(batchDownloadCompleted + 1, max(1, batchDownloadTotal))) of \(batchDownloadTotal)…")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
            Spacer()
            Button("Cancel", role: .destructive) {
                cancelBatchDownload()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(.red)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(bannerSurfaceColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var downloadSelectionBanner: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle")
                Text(
                    selectedDownloadableTracks.isEmpty
                        ? "Select Google Drive songs to download"
                        : "\(selectedDownloadableTracks.count) \(selectedDownloadableTracks.count == 1 ? "song" : "songs") selected"
                )
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(bannerSurfaceColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Actions & Notifications

    static func driveAdditionToastMessage(addedCount: Int, skippedDuplicateCount: Int) -> String {
        var parts: [String] = []
        if addedCount > 0 {
            parts.append("Added \(addedCount) \(addedCount == 1 ? "song" : "songs") from Google Drive")
        }
        if skippedDuplicateCount > 0 {
            parts.append("\(skippedDuplicateCount) already in library")
        }
        return parts.isEmpty ? "No songs were added." : parts.joined(separator: " • ")
    }

    private func handleNewlyAddedTracks(ids: [String], toastText: String) {
        showToast(toastText)

        guard !ids.isEmpty else { return }

        let feedback = UINotificationFeedbackGenerator()
        feedback.notificationOccurred(.success)

        if let firstID = ids.first {
            pendingScrollToTrackID = firstID
        }
        triggerNewlyAddedHighlight(for: ids)
    }

    private func showToast(_ message: String) {
        toastDismissTask?.cancel()
        toastMessage = message
        toastDismissTask = Task {
            try? await Task.sleep(for: .seconds(3.2))
            guard !Task.isCancelled else { return }
            dismissToast()
        }
    }

    private func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        toastMessage = nil
    }

    private func triggerNewlyAddedHighlight(for ids: [String]) {
        newlyAddedHighlightTask?.cancel()
        newlyAddedTrackIDs = Set(ids)
        isNewlyAddedHighlightLit = false

        newlyAddedHighlightTask = Task {
            // Brief subtle 2-pulse highlight so newly added tracks stand out cleanly at the top.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            isNewlyAddedHighlightLit = true

            try? await Task.sleep(for: .milliseconds(480))
            guard !Task.isCancelled else { return }
            isNewlyAddedHighlightLit = false

            try? await Task.sleep(for: .milliseconds(340))
            guard !Task.isCancelled else { return }
            isNewlyAddedHighlightLit = true

            try? await Task.sleep(for: .milliseconds(480))
            guard !Task.isCancelled else { return }
            isNewlyAddedHighlightLit = false

            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled else { return }
            newlyAddedTrackIDs = []
            newlyAddedHighlightTask = nil
        }
    }

    private func openDrivePicker(searchQuery: String? = nil) {
        drivePickerPresentation = DrivePickerPresentation(
            searchQuery: DriveFolderPickerSheet.normalizedSearchQuery(searchQuery)
        )
    }

    private func openLocalUploadSheet(preselectedTrackIDs: Set<String>?) {
        localUploadPresentation = LocalUploadPresentation(preselectedTrackIDs: preselectedTrackIDs)
    }

    private func enterDownloadSelectionMode() {
        selectedDownloadTrackIDs = []
        withAnimation(.snappy) {
            isSelectingForDownload = true
        }
    }

    private func exitDownloadSelectionMode() {
        selectedDownloadTrackIDs = []
        withAnimation(.snappy) {
            isSelectingForDownload = false
        }
    }

    private func toggleTrackSelection(_ trackID: String) {
        if selectedDownloadTrackIDs.contains(trackID) {
            selectedDownloadTrackIDs.remove(trackID)
        } else {
            selectedDownloadTrackIDs.insert(trackID)
        }
    }

    private func toggleSelectAllForDownload() {
        if allDownloadableSelected {
            selectedDownloadTrackIDs.removeAll()
        } else {
            selectedDownloadTrackIDs = Set(downloadableDriveTracks.map(\.id))
        }
    }

    private func startDownloadSelected() {
        let targets = selectedDownloadableTracks
        requestBatchDownload(targets, exitsSelectionModeOnConfirm: true)
    }

    private func requestBatchDownload(_ targets: [Track], exitsSelectionModeOnConfirm: Bool) {
        guard !targets.isEmpty, !isBatchDownloading else { return }
        let estimate = driveService.estimateCacheImpact(for: targets)
        if estimate.exceedsCacheLimit {
            pendingDownloadConfirmation = PendingDownloadConfirmation(
                targets: targets,
                estimate: estimate,
                exitsSelectionModeOnConfirm: exitsSelectionModeOnConfirm
            )
            return
        }
        if exitsSelectionModeOnConfirm {
            exitDownloadSelectionMode()
        }
        startBatchDownload(targets)
    }

    private func applyCacheLimitAndDownload(_ newOption: CacheSizeOption, pending: PendingDownloadConfirmation) {
        let protected: Set<String> = player.currentTrack?.driveFileId.map { [$0] } ?? []
        driveService.setMaxCacheSizeOption(newOption, protectedFileIDs: protected)
        showToast("Max cache limit set to \(newOption.displayName)")
        if pending.exitsSelectionModeOnConfirm {
            exitDownloadSelectionMode()
        }
        startBatchDownload(pending.targets)
    }

    private func startBatchDownload(_ targets: [Track]) {
        guard !targets.isEmpty, !isBatchDownloading else { return }
        batchDownloadTask?.cancel()
        isBatchDownloading = true
        batchDownloadTotal = targets.count
        batchDownloadCompleted = 0

        batchDownloadTask = Task {
            await downloadTracksOffline(targets)
        }
    }

    private func cancelBatchDownload() {
        batchDownloadTask?.cancel()
        batchDownloadTask = nil
        isBatchDownloading = false
        batchDownloadCompleted = 0
        batchDownloadTotal = 0
    }

    private func moveTrackToDeleted(_ track: Track) {
        let driveDetails = track.driveFileId.flatMap { driveService.driveItemDetails(forFileID: $0) }
        withAnimation(.snappy) {
            library.moveToDeleted(
                track,
                driveItem: driveDetails?.item,
                sourceDriveAlbumID: driveDetails?.albumID
            )
        }
        player.removeTrackFromQueue(id: track.id)
    }

    private func downloadTracksOffline(_ targets: [Track]) async {
        defer {
            isBatchDownloading = false
            batchDownloadCompleted = 0
            batchDownloadTotal = 0
            batchDownloadTask = nil
        }

        var succeededCount = 0
        var lastSavedTitle = ""
        var failedCount = 0
        var lastErrorMessage: String?

        for track in targets {
            if Task.isCancelled {
                return
            }
            guard let fileId = track.driveFileId else {
                batchDownloadCompleted += 1
                continue
            }
            let matched = driveService.driveItem(forFileID: fileId)
            let item = matched?.item ?? DriveItem(
                id: fileId,
                name: track.fileExtension.map { "\(track.title).\($0)" } ?? track.title,
                mimeType: track.mimeType ?? "audio/mpeg",
                size: track.fileSize,
                modifiedTime: track.dateAdded,
                fileExtension: track.fileExtension
            )
            let albumName = matched?.albumName ?? track.album

            do {
                let saved = try await driveService.downloadForOffline(item: item, albumName: albumName)
                succeededCount += 1
                lastSavedTitle = saved.title
            } catch is CancellationError {
                return
            } catch {
                failedCount += 1
                lastErrorMessage = error.localizedDescription
            }
            batchDownloadCompleted += 1
        }

        guard !Task.isCancelled else { return }

        if failedCount == 0 && succeededCount > 0 {
            alertTitle = "Saved Offline"
            alertMessage = succeededCount == 1
                ? "Saved \"\(lastSavedTitle)\" for offline playback."
                : "Saved \(succeededCount) songs for offline playback."
        } else if failedCount > 0 {
            let detail = lastErrorMessage ?? "Unknown error."
            alertTitle = succeededCount > 0 ? "Download Finished with Errors" : "Download Failed"
            alertMessage = succeededCount > 0
                ? "Saved \(succeededCount) of \(targets.count) songs. \(failedCount) failed: \(detail)"
                : detail
        }
    }

    private func refreshDriveAlbums() async {
        guard googleAuth.isSignedIn && googleAuth.hasDriveScope else { return }
        for album in driveService.driveAlbums {
            do {
                _ = try await driveService.refreshDriveAlbum(id: album.id)
            } catch is CancellationError {
                return
            } catch {
                alertTitle = "Refresh Failed"
                alertMessage = "Couldn't refresh \"\(album.name)\": \(error.localizedDescription)"
            }
        }
    }
}

/// Dedicated row view so each visible `List` cell directly observes `AudioPlayerService`
/// and `GoogleDriveService` via `@Observable` without forcing the entire Library list to re-diff.
private struct LibraryTrackRowCell: View {
    let track: Track
    let isSelectingForDownload: Bool
    let isSelectedForDownload: Bool
    let isNewlyAddedHighlighted: Bool
    let onPlay: () -> Void
    let onToggleDownloadSelection: () -> Void
    let onUploadToDrive: () -> Void
    let onDelete: () -> Void

    @Environment(AudioPlayerService.self) private var player
    @Environment(GoogleDriveService.self) private var driveService

    var body: some View {
        let isCurrentTrack = player.currentTrack?.id == track.id
        let isPlaying = isCurrentTrack ? player.isPlaying : false
        let isLoading = isCurrentTrack ? player.isLoading : false
        let driveFileId = track.driveFileId
        let isOfflineDownloaded = track.localRelativePath != nil
            || (driveFileId.map { driveService.isDownloadedOffline(fileId: $0) } ?? false)
        let isCached = driveFileId.map { driveService.isCached(fileId: $0) } ?? false
        let isOfflineAvailable = isOfflineDownloaded || isCached
        let isDownloadableDrive = track.source == .googleDrive && !isOfflineAvailable
        let downloadProgress = driveFileId.flatMap { driveService.activeDownloads[$0] }
        let canUploadToDrive = !isSelectingForDownload && track.source == .localFile && track.hasLocalFileOnDisk

        Button {
            if isSelectingForDownload {
                if isDownloadableDrive {
                    onToggleDownloadSelection()
                }
            } else {
                onPlay()
            }
        } label: {
            TrackRowView(
                track: track,
                isCurrentTrack: isCurrentTrack,
                isPlaying: isPlaying,
                isLoading: isLoading,
                showAlbumInSubtitle: false,
                isOfflineDownloaded: isOfflineDownloaded,
                isCached: isCached,
                downloadProgress: downloadProgress,
                isSelectionMode: isSelectingForDownload,
                isSelectable: isDownloadableDrive,
                isSelected: isSelectedForDownload,
                isNewlyAddedHighlighted: isNewlyAddedHighlighted
            )
            .equatable()
        }
        .buttonStyle(.plain)
        .disabled(isSelectingForDownload && !isDownloadableDrive)
        .listRowInsets(EdgeInsets(top: 1, leading: 10, bottom: 1, trailing: 10))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .contextMenu {
            if canUploadToDrive {
                Button {
                    onUploadToDrive()
                } label: {
                    Label("Upload to Google Drive", systemImage: "icloud.and.arrow.up")
                }

                Divider()

                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: !isSelectingForDownload) {
            if !isSelectingForDownload {
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }
}
