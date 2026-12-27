import SwiftUI
import UIKit

struct ManageTracksView: View {
    @Environment(LocalMusicLibraryService.self) private var library
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(AudioPlayerService.self) private var player

    private struct CatalogRebuildTrigger: Equatable {
        let libraryRevision: Int
        let driveRevision: Int
        let searchQuery: String
    }

    @State private var searchText = ""
    @State private var allTracks: [Track] = []
    @State private var filteredTracks: [Track] = []
    @State private var selectedTrackIDs: Set<String> = []
    @State private var showDeleteConfirmation = false
    @State private var showClearCacheConfirmation = false
    @State private var toastMessage: String?
    @State private var toastDismissTask: Task<Void, Never>?

    private var trimmedSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool {
        !trimmedSearchQuery.isEmpty
    }

    private var catalogTrigger: CatalogRebuildTrigger {
        CatalogRebuildTrigger(
            libraryRevision: library.catalogRevision,
            driveRevision: driveService.catalogRevision,
            searchQuery: trimmedSearchQuery
        )
    }

    private var selectedTracks: [Track] {
        allTracks.filter { selectedTrackIDs.contains($0.id) }
    }

    private var selectedCachedDriveFileIDs: Set<String> {
        var ids = Set<String>()
        for track in selectedTracks where isTrackCachedInDrive(track) {
            if let fileId = track.driveFileId, !fileId.isEmpty {
                ids.insert(fileId)
            }
        }
        return ids
    }

    private var allVisibleSelected: Bool {
        !filteredTracks.isEmpty && filteredTracks.allSatisfy { selectedTrackIDs.contains($0.id) }
    }

    var body: some View {
        List {
            if allTracks.isEmpty && !isSearching {
                ContentUnavailableView {
                    Label("No Tracks", systemImage: "music.note")
                } description: {
                    Text("Add songs from your device or Google Drive in the Library tab to manage them here.")
                }
                .padding(.vertical, 36)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } else {
                summaryHeader
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                if filteredTracks.isEmpty {
                    ContentUnavailableView.search(text: trimmedSearchQuery)
                        .padding(.vertical, 24)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(filteredTracks) { track in
                        selectableTrackRow(for: track)
                            .listRowInsets(EdgeInsets(top: 1, leading: 10, bottom: 1, trailing: 10))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .ambientHeaderBackground()
        .navigationTitle("Manage Tracks")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search songs, artists")
        .toolbar {
            if !allTracks.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(allVisibleSelected ? "Deselect All" : "Select All") {
                        toggleSelectAllVisible()
                    }
                    .foregroundStyle(.primary)
                    .disabled(filteredTracks.isEmpty)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !allTracks.isEmpty {
                bottomActionBar
            }
        }
        .overlay(alignment: .top) {
            if let toastMessage {
                toastBanner(message: toastMessage)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: toastMessage)
        .onAppear {
            rebuildTracks()
        }
        .onChange(of: catalogTrigger) { _, _ in
            rebuildTracks()
        }
        .alert(
            deleteAlertTitle,
            isPresented: $showDeleteConfirmation
        ) {
            Button("Delete", role: .destructive) {
                executeDeleteSelected()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteAlertMessage)
        }
        .alert(
            clearCacheAlertTitle,
            isPresented: $showClearCacheConfirmation
        ) {
            Button("Clear Cache", role: .destructive) {
                executeClearCacheSelected()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(clearCacheAlertMessage)
        }
    }

    // MARK: - Subviews

    private var summaryHeader: some View {
        HStack {
            Text(summaryText)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    @ViewBuilder
    private func selectableTrackRow(for track: Track) -> some View {
        let isSelected = selectedTrackIDs.contains(track.id)
        let isCached = track.driveFileId.map { driveService.isCached(fileId: $0) } ?? false
        let isOfflineDownloaded = track.localRelativePath != nil
            || (track.driveFileId.map { driveService.isDownloadedOffline(fileId: $0) } ?? false)

        Button {
            toggleSelection(track.id)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .frame(width: 24, height: 24)

                TrackSourceIndicatorView(
                    source: track.source,
                    isOfflineDownloaded: isOfflineDownloaded,
                    isCached: isCached
                )
                .frame(width: 20, height: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.body)
                        .foregroundStyle(.primary)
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
                        .foregroundStyle(.secondary)
                } else if track.source == .googleDrive, let sizeText = track.formattedFileSize {
                    Text(sizeText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? Color.primary.opacity(0.08) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var bottomActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Button {
                    showClearCacheConfirmation = true
                } label: {
                    Text(clearCacheButtonTitle)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .tint(.primary)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .controlSize(.large)
                .disabled(selectedCachedDriveFileIDs.isEmpty)

                Button(role: .destructive) {
                    showDeleteConfirmation = true
                } label: {
                    Text(deleteButtonTitle)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .controlSize(.large)
                .disabled(selectedTracks.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(.bar)
    }

    private func toastBanner(message: String) -> some View {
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

    // MARK: - Copy Helpers

    private var summaryText: String {
        let total = allTracks.count
        let trackWord = total == 1 ? "Track" : "Tracks"
        if selectedTracks.isEmpty {
            return "\(total) \(trackWord) · Tap tracks to select"
        }
        let cachedCount = selectedCachedDriveFileIDs.count
        if cachedCount > 0 {
            return "\(selectedTracks.count) of \(total) selected · \(cachedCount) cached"
        }
        return "\(selectedTracks.count) of \(total) selected"
    }

    private var clearCacheButtonTitle: String {
        let count = selectedCachedDriveFileIDs.count
        return count > 0 ? "Clear Cache (\(count))" : "Clear Cache"
    }

    private var deleteButtonTitle: String {
        let count = selectedTracks.count
        return count > 0 ? "Delete (\(count))" : "Delete"
    }

    private var deleteAlertTitle: String {
        let count = selectedTracks.count
        return "Delete \(count) \(count == 1 ? "Track" : "Tracks")?"
    }

    private var deleteAlertMessage: String {
        let count = selectedTracks.count
        let trackWord = count == 1 ? "track" : "tracks"
        return "Selected \(trackWord) will be moved to Deleted Tracks. You can restore them anytime, and files in Google Drive are never modified."
    }

    private var clearCacheAlertTitle: String {
        let count = selectedCachedDriveFileIDs.count
        return "Clear Cache for \(count) \(count == 1 ? "Track" : "Tracks")?"
    }

    private var clearCacheAlertMessage: String {
        let count = selectedCachedDriveFileIDs.count
        let trackWord = count == 1 ? "track" : "tracks"
        return "This clears cached and downloaded offline copies for \(count) selected Google Drive \(trackWord). Your local files and Google Drive files are not affected."
    }

    // MARK: - Data & Actions

    private func isTrackCachedInDrive(_ track: Track) -> Bool {
        LibraryTrackCatalog.isDriveTrackOffline(
            track,
            isCached: { driveService.isCached(fileId: $0) },
            isDownloadedOffline: { driveService.isDownloadedOffline(fileId: $0) }
        )
    }

    private func rebuildTracks() {
        let combined = LibraryTrackCatalog.combinedTracks(
            localTracks: library.tracks,
            driveAlbums: driveService.driveAlbums,
            deletedTrackIDs: library.deletedTrackIDs,
            offlinePathProvider: { driveService.offlineRelativePath(forFileID: $0) }
        )
        allTracks = combined

        let validIDs = Set(combined.map(\.id))
        selectedTrackIDs = selectedTrackIDs.intersection(validIDs)

        let query = trimmedSearchQuery
        if query.isEmpty {
            filteredTracks = combined
        } else {
            filteredTracks = combined.filter { track in
                track.title.localizedCaseInsensitiveContains(query)
                    || track.artist.localizedCaseInsensitiveContains(query)
                    || track.album.localizedCaseInsensitiveContains(query)
            }
        }
    }

    private func toggleSelection(_ trackID: String) {
        if selectedTrackIDs.contains(trackID) {
            selectedTrackIDs.remove(trackID)
        } else {
            selectedTrackIDs.insert(trackID)
        }
    }

    private func toggleSelectAllVisible() {
        let visibleIDs = Set(filteredTracks.map(\.id))
        if allVisibleSelected {
            selectedTrackIDs.subtract(visibleIDs)
        } else {
            selectedTrackIDs.formUnion(visibleIDs)
        }
    }

    private func executeDeleteSelected() {
        let targets = selectedTracks
        guard !targets.isEmpty else { return }

        let entries: [(track: Track, driveItem: DriveItem?, sourceDriveAlbumID: String?)] = targets.map { track in
            let driveDetails = track.driveFileId.flatMap { driveService.driveItemDetails(forFileID: $0) }
            return (track: track, driveItem: driveDetails?.item, sourceDriveAlbumID: driveDetails?.albumID)
        }
        let targetIDs = Set(targets.map(\.id))

        withAnimation(.snappy) {
            library.moveToDeleted(entries)
            selectedTrackIDs.subtract(targetIDs)
        }
        player.removeTracksFromQueue(ids: targetIDs)
        rebuildTracks()

        let count = targets.count
        showToast("Moved \(count) \(count == 1 ? "track" : "tracks") to Deleted Tracks")
    }

    private func executeClearCacheSelected() {
        let fileIDs = selectedCachedDriveFileIDs
        guard !fileIDs.isEmpty else { return }

        let clearedCount = driveService.clearCache(forFileIDs: fileIDs)
        withAnimation(.snappy) {
            selectedTrackIDs.removeAll()
        }
        rebuildTracks()

        let count = max(clearedCount, fileIDs.count)
        showToast("Cleared cache for \(count) \(count == 1 ? "track" : "tracks")")
    }

    private func showToast(_ message: String) {
        toastDismissTask?.cancel()
        toastMessage = message
        let feedback = UINotificationFeedbackGenerator()
        feedback.notificationOccurred(.success)
        toastDismissTask = Task {
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled else { return }
            dismissToast()
        }
    }

    private func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        toastMessage = nil
    }
}
