import SwiftUI
import UIKit

struct UploadLocalMusicView: View {
    let preselectedTrackIDs: Set<String>?
    let isPresentedModally: Bool
    let onCompleted: ((_ uploadedCount: Int) -> Void)?

    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(LocalMusicLibraryService.self) private var library
    @Environment(AudioPlayerService.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTrackIDs: Set<String> = []
    @State private var hasAppliedInitialSelection = false
    @State private var searchText = ""
    @State private var isUploading = false
    @State private var uploadProgress: GoogleDriveService.LocalUploadProgress?
    @State private var batchResult: GoogleDriveService.LocalUploadBatchResult?
    @State private var uploadTask: Task<Void, Never>?
    @State private var errorMessage: String?

    init(
        preselectedTrackIDs: Set<String>? = nil,
        isPresentedModally: Bool = false,
        onCompleted: ((_ uploadedCount: Int) -> Void)? = nil
    ) {
        self.preselectedTrackIDs = preselectedTrackIDs
        self.isPresentedModally = isPresentedModally
        self.onCompleted = onCompleted
    }

    private var isAuthorizedForDrive: Bool {
        googleAuth.isSignedIn && googleAuth.hasDriveScope
    }

    private var localTracks: [Track] {
        library.localUploadableTracks
    }

    private var trimmedSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredTracks: [Track] {
        guard !trimmedSearchQuery.isEmpty else { return localTracks }
        return localTracks.filter { track in
            track.title.localizedCaseInsensitiveContains(trimmedSearchQuery)
                || track.artist.localizedCaseInsensitiveContains(trimmedSearchQuery)
                || track.album.localizedCaseInsensitiveContains(trimmedSearchQuery)
        }
    }

    private var selectedTracks: [Track] {
        localTracks.filter { selectedTrackIDs.contains($0.id) }
    }

    private var totalSelectedBytes: Int64 {
        selectedTracks.reduce(0) { $0 + max(0, $1.fileSize ?? 0) }
    }

    private var allVisibleSelected: Bool {
        !filteredTracks.isEmpty && filteredTracks.allSatisfy { selectedTrackIDs.contains($0.id) }
    }

    private var selectedSummaryText: String {
        let count = selectedTracks.count
        guard count > 0 else { return "Select local songs to upload" }
        let songWord = count == 1 ? "song" : "songs"
        if totalSelectedBytes > 0 {
            let sizeText = ByteCountFormatter.string(fromByteCount: totalSelectedBytes, countStyle: .file)
            return "\(count) \(songWord) · \(sizeText)"
        }
        return "\(count) \(songWord) selected"
    }

    var body: some View {
        Group {
            if !isAuthorizedForDrive {
                signInRequiredView
            } else if isUploading {
                uploadingView
            } else if let result = batchResult {
                resultView(result: result)
            } else if localTracks.isEmpty {
                emptyLocalTracksView
            } else {
                selectionListView
            }
        }
        .navigationTitle("Upload to Google Drive")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isUploading)
        .interactiveDismissDisabled(isUploading)
        .toolbar {
            if isPresentedModally {
                ToolbarItem(placement: .cancellationAction) {
                    Button(batchResult != nil ? "Done" : "Close") {
                        dismiss()
                    }
                    .disabled(isUploading)
                }
            }

            if isAuthorizedForDrive && !isUploading && batchResult == nil && !filteredTracks.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(allVisibleSelected ? "Clear" : "Select All") {
                        toggleSelectAllVisible()
                    }
                }
            }
        }
        .onAppear {
            applyInitialSelectionIfNeeded()
        }
        .onChange(of: library.catalogRevision) { _, _ in
            pruneStaleSelection()
        }
        .alert(
            "Upload Failed",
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

    // MARK: - Subviews

    private var signInRequiredView: some View {
        ContentUnavailableView {
            Label("Google Drive Required", systemImage: "icloud.and.arrow.up")
        } description: {
            Text("Sign in with Google Drive to upload your local iPhone music to \(GoogleDriveService.localUploadsDisplayPath).")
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

    private var emptyLocalTracksView: some View {
        ContentUnavailableView {
            Label("No Local Music", systemImage: "iphone")
        } description: {
            Text("Only music you've already imported from your iPhone appears here. Add local files in the Library tab first.")
        }
    }

    private var selectionListView: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "folder.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Destination Folder")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(GoogleDriveService.localUploadsDisplayPath)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
            } footer: {
                Text("Uploaded songs are converted into offline Google Drive tracks so there are no duplicates. They remain playable offline and can be shared with friends.")
            }

            Section {
                if filteredTracks.isEmpty {
                    ContentUnavailableView.search(text: trimmedSearchQuery)
                        .padding(.vertical, 12)
                } else {
                    ForEach(filteredTracks) { track in
                        let isSelected = selectedTrackIDs.contains(track.id)
                        Button {
                            toggleSelection(track.id)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                    .frame(width: 24, height: 24)

                                TrackSourceIndicatorView(source: .localFile)
                                    .frame(width: 22, height: 24)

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

                                VStack(alignment: .trailing, spacing: 2) {
                                    if track.duration > 0 {
                                        Text(track.formattedDuration)
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    if let sizeText = track.formattedFileSize {
                                        Text(sizeText)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            } header: {
                HStack {
                    Text("Local Phone Music")
                    Spacer()
                    Text("\(selectedTracks.count) of \(localTracks.count) selected")
                        .textCase(nil)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: "Search local songs"
        )
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                Divider()

                Text(selectedSummaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)

                Button {
                    startUpload(tracks: selectedTracks)
                } label: {
                    Label(uploadButtonTitle, systemImage: "icloud.and.arrow.up")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .controlSize(.large)
                .disabled(selectedTracks.isEmpty)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .background(.bar)
        }
    }

    private var uploadButtonTitle: String {
        let count = selectedTracks.count
        guard count > 0 else { return "Upload to Google Drive" }
        return "Upload \(count) \(count == 1 ? "Song" : "Songs")"
    }

    private var uploadingView: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.regular)

                        VStack(alignment: .leading, spacing: 2) {
                            if let progress = uploadProgress {
                                Text("Uploading \(progress.currentIndex) of \(progress.totalCount)")
                                    .font(.headline)
                            } else {
                                Text("Preparing Google Drive folder…")
                                    .font(.headline)
                            }
                            Text(GoogleDriveService.localUploadsDisplayPath)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 0)

                        if let progress = uploadProgress {
                            Text("\(Int((progress.overallFraction * 100).rounded()))%")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let progress = uploadProgress {
                        ProgressView(value: progress.overallFraction)
                        Text(progress.trackTitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.vertical, 8)
            } footer: {
                Text("Keep FFmini Music open while uploading. Each finished song is saved to Google Drive immediately.")
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                Button(role: .destructive) {
                    cancelUpload()
                } label: {
                    Text("Cancel Upload")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .controlSize(.large)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(.bar)
        }
    }

    private func resultView(result: GoogleDriveService.LocalUploadBatchResult) -> some View {
        let uploadedCount = result.converted.count
        let failedCount = result.failed.count
        let isFullSuccess = failedCount == 0 && !result.wasCancelled && uploadedCount > 0

        return List {
            Section {
                VStack(spacing: 14) {
                    Image(systemName: isFullSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(isFullSuccess ? .green : .orange)
                        .padding(.top, 8)

                    VStack(spacing: 6) {
                        Text(resultTitle(for: result))
                            .font(.title3.weight(.semibold))
                            .multilineTextAlignment(.center)

                        Text(resultSubtitle(for: result))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    if !result.failed.isEmpty {
                        Button {
                            retryFailed(result.failed)
                        } label: {
                            Label(
                                "Retry Failed (\(failedCount))",
                                systemImage: "arrow.clockwise"
                            )
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.roundedRectangle(radius: 12))
                    }

                    if !localTracks.isEmpty {
                        Button {
                            batchResult = nil
                            selectedTrackIDs = []
                        } label: {
                            Text("Upload More Local Music")
                                .font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: 12))
                    }

                    if isPresentedModally && result.failed.isEmpty {
                        Button {
                            dismiss()
                        } label: {
                            Text("Done")
                                .font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.roundedRectangle(radius: 12))
                    }
                }
                .padding(.vertical, 12)
            }

            if !result.failed.isEmpty {
                Section("Failed Tracks (\(failedCount))") {
                    ForEach(result.failed) { failure in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(failure.track.title)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(failure.reason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - Helpers & Actions

    private func resultTitle(for result: GoogleDriveService.LocalUploadBatchResult) -> String {
        let count = result.converted.count
        if result.wasCancelled {
            return "Upload Cancelled"
        }
        if !result.failed.isEmpty {
            return count > 0 ? "Upload Finished with Errors" : "Upload Failed"
        }
        return "Uploaded to Google Drive"
    }

    private func resultSubtitle(for result: GoogleDriveService.LocalUploadBatchResult) -> String {
        let count = result.converted.count
        let songWord = count == 1 ? "song" : "songs"
        if result.wasCancelled {
            if count > 0 {
                return "\(count) \(songWord) finished uploading to \(result.folderDisplayPath) before cancelling."
            }
            return "No songs were uploaded."
        }
        if !result.failed.isEmpty {
            let failedWord = result.failed.count == 1 ? "song" : "songs"
            if count > 0 {
                return "Uploaded \(count) \(songWord) to \(result.folderDisplayPath). \(result.failed.count) \(failedWord) failed."
            }
            return "\(result.failed.count) \(failedWord) could not be uploaded."
        }
        return "\(count) \(songWord) saved to \(result.folderDisplayPath). Available offline and ready to share."
    }

    private func applyInitialSelectionIfNeeded() {
        guard !hasAppliedInitialSelection else { return }
        hasAppliedInitialSelection = true
        let validIDs = Set(localTracks.map(\.id))
        if let preselected = preselectedTrackIDs {
            selectedTrackIDs = preselected.intersection(validIDs)
        }
    }

    private func pruneStaleSelection() {
        let validIDs = Set(localTracks.map(\.id))
        selectedTrackIDs = selectedTrackIDs.intersection(validIDs)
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

    private func startUpload(tracks targets: [Track]) {
        guard !targets.isEmpty, !isUploading else { return }
        uploadTask?.cancel()
        isUploading = true
        uploadProgress = nil
        batchResult = nil
        errorMessage = nil

        uploadTask = Task {
            defer {
                isUploading = false
                uploadProgress = nil
                uploadTask = nil
            }

            do {
                let result = try await driveService.uploadLocalTracks(
                    targets,
                    onTrackConverted: { conversion in
                        player.replaceTrackInQueue(
                            oldID: conversion.originalLocalTrackID,
                            with: conversion.convertedTrack
                        )
                    },
                    onProgress: { progress in
                        uploadProgress = progress
                    }
                )

                selectedTrackIDs.subtract(Set(result.converted.map(\.originalLocalTrackID)))
                batchResult = result

                if !result.converted.isEmpty {
                    let feedback = UINotificationFeedbackGenerator()
                    feedback.notificationOccurred(result.failed.isEmpty ? .success : .warning)
                    onCompleted?(result.converted.count)
                }
            } catch is CancellationError {
                batchResult = GoogleDriveService.LocalUploadBatchResult(
                    folderID: "",
                    folderDisplayPath: GoogleDriveService.localUploadsDisplayPath,
                    converted: [],
                    failed: [],
                    wasCancelled: true
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func retryFailed(_ failures: [GoogleDriveService.FailedLocalUpload]) {
        let remainingByID = Dictionary(uniqueKeysWithValues: localTracks.map { ($0.id, $0) })
        let retryTargets = failures.compactMap { remainingByID[$0.track.id] }
        guard !retryTargets.isEmpty else {
            batchResult = nil
            return
        }
        startUpload(tracks: retryTargets)
    }

    private func cancelUpload() {
        uploadTask?.cancel()
    }
}
