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

    private struct FailedDisplayItem: Identifiable {
        let id: String
        let title: String
        let reason: String
    }

    private enum UploadResultState {
        case localLibrary(GoogleDriveService.LocalUploadBatchResult)
        case directFiles(GoogleDriveService.DirectUploadBatchResult)

        var uploadedCount: Int {
            switch self {
            case .localLibrary(let result): return result.converted.count
            case .directFiles(let result): return result.uploadedTracks.count
            }
        }

        var failedCount: Int {
            switch self {
            case .localLibrary(let result): return result.failed.count
            case .directFiles(let result): return result.failed.count
            }
        }

        var wasCancelled: Bool {
            switch self {
            case .localLibrary(let result): return result.wasCancelled
            case .directFiles(let result): return result.wasCancelled
            }
        }

        var folderDisplayPath: String {
            switch self {
            case .localLibrary(let result): return result.folderDisplayPath
            case .directFiles(let result): return result.folderDisplayPath
            }
        }

        var failedItems: [FailedDisplayItem] {
            switch self {
            case .localLibrary(let result):
                return result.failed.map { FailedDisplayItem(id: $0.id, title: $0.track.title, reason: $0.reason) }
            case .directFiles(let result):
                return result.failed.map { FailedDisplayItem(id: $0.id, title: $0.file.title, reason: $0.reason) }
            }
        }
    }

    @State private var selectedTrackIDs: Set<String> = []
    @State private var hasAppliedInitialSelection = false
    @State private var searchText = ""
    @State private var isShowingFileImporter = false
    @State private var isPreparingFiles = false
    @State private var isUploading = false
    @State private var uploadProgress: GoogleDriveService.LocalUploadProgress?
    @State private var resultState: UploadResultState?
    @State private var stagedFilesForCleanup: [GoogleDriveService.StagedDirectUploadFile] = []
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

    private var isBusyUploading: Bool {
        isPreparingFiles || isUploading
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
            } else if isBusyUploading {
                uploadingView
            } else if let result = resultState {
                resultView(result: result)
            } else if localTracks.isEmpty {
                directUploadEmptyStateView
            } else {
                selectionListView
            }
        }
        .navigationTitle("Upload to Google Drive")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isBusyUploading)
        .interactiveDismissDisabled(isBusyUploading)
        .toolbar {
            if isPresentedModally {
                ToolbarItem(placement: .cancellationAction) {
                    Button(resultState != nil ? "Done" : "Close") {
                        dismiss()
                    }
                    .disabled(isBusyUploading)
                }
            }

            if isAuthorizedForDrive && !isBusyUploading && resultState == nil && !filteredTracks.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(allVisibleSelected ? "Clear" : "Select All") {
                        toggleSelectAllVisible()
                    }
                }
            }
        }
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: LocalMusicLibraryService.supportedDocumentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                guard !urls.isEmpty else { return }
                startDirectUploadFromPickedURLs(urls)
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
        .onAppear {
            applyInitialSelectionIfNeeded()
        }
        .onDisappear {
            if !isBusyUploading && !stagedFilesForCleanup.isEmpty {
                GoogleDriveService.cleanupStagedDirectUploadFiles(stagedFilesForCleanup)
                stagedFilesForCleanup = []
            }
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
            Text("Sign in with Google Drive to upload your iPhone music to \(GoogleDriveService.localUploadsDisplayPath).")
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

    private var directUploadEmptyStateView: some View {
        ContentUnavailableView {
            Label("Upload Music from iPhone", systemImage: "icloud.and.arrow.up")
        } description: {
            Text("Select audio files (MP3, M4A, FLAC, WAV) from your iPhone to upload directly to \(GoogleDriveService.localUploadsDisplayPath) and list them in your Library.")
        } actions: {
            Button {
                isShowingFileImporter = true
            } label: {
                Label("Select Files from iPhone", systemImage: "folder.badge.plus")
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 12))
            .controlSize(.large)
            .padding(.top, 4)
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

                Button {
                    isShowingFileImporter = true
                } label: {
                    Label("Select Files from iPhone…", systemImage: "folder.badge.plus")
                }
            } footer: {
                Text("Uploaded songs are saved to Google Drive and listed in your Library as offline Drive tracks with no duplicates.")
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
                    startLocalLibraryUpload(tracks: selectedTracks)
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
                            if isPreparingFiles {
                                Text("Preparing selected files…")
                                    .font(.headline)
                            } else if let progress = uploadProgress {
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

                        if !isPreparingFiles, let progress = uploadProgress {
                            Text("\(Int((progress.overallFraction * 100).rounded()))%")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !isPreparingFiles, let progress = uploadProgress {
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
                Text("Keep FFmini Music open while uploading. Each finished song is saved to Google Drive and added to your Library immediately.")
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

    private func resultView(result: UploadResultState) -> some View {
        let uploadedCount = result.uploadedCount
        let failedCount = result.failedCount
        let isFullSuccess = failedCount == 0 && !result.wasCancelled && uploadedCount > 0
        let failedItems = result.failedItems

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

                    if failedCount > 0 {
                        Button {
                            retryFailed(from: result)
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

                    Button {
                        isShowingFileImporter = true
                    } label: {
                        Label("Select More Files from iPhone", systemImage: "folder.badge.plus")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: 12))

                    if !localTracks.isEmpty {
                        Button {
                            clearResultAndCleanupStagedFiles()
                            selectedTrackIDs = []
                        } label: {
                            Text("Upload More Local Library Music")
                                .font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: 12))
                    }

                    if isPresentedModally && failedCount == 0 {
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

            if !failedItems.isEmpty {
                Section("Failed Tracks (\(failedCount))") {
                    ForEach(failedItems) { failure in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(failure.title)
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

    private func resultTitle(for result: UploadResultState) -> String {
        if result.wasCancelled {
            return "Upload Cancelled"
        }
        if result.failedCount > 0 {
            return result.uploadedCount > 0 ? "Upload Finished with Errors" : "Upload Failed"
        }
        return "Uploaded to Google Drive"
    }

    private func resultSubtitle(for result: UploadResultState) -> String {
        let count = result.uploadedCount
        let songWord = count == 1 ? "song" : "songs"
        if result.wasCancelled {
            if count > 0 {
                return "\(count) \(songWord) finished uploading to \(result.folderDisplayPath) and was added to your Library before cancelling."
            }
            return "No songs were uploaded."
        }
        if result.failedCount > 0 {
            let failedWord = result.failedCount == 1 ? "song" : "songs"
            if count > 0 {
                return "Uploaded \(count) \(songWord) to \(result.folderDisplayPath). \(result.failedCount) \(failedWord) failed."
            }
            return "\(result.failedCount) \(failedWord) could not be uploaded."
        }
        return "\(count) \(songWord) saved to \(result.folderDisplayPath) and added to your Library. Available offline and ready to share."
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

    private func clearResultAndCleanupStagedFiles() {
        if !stagedFilesForCleanup.isEmpty {
            GoogleDriveService.cleanupStagedDirectUploadFiles(stagedFilesForCleanup)
            stagedFilesForCleanup = []
        }
        resultState = nil
    }

    private func startLocalLibraryUpload(tracks targets: [Track]) {
        guard !targets.isEmpty, !isBusyUploading else { return }
        uploadTask?.cancel()
        clearResultAndCleanupStagedFiles()
        isUploading = true
        uploadProgress = nil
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
                resultState = .localLibrary(result)

                if !result.converted.isEmpty {
                    let feedback = UINotificationFeedbackGenerator()
                    feedback.notificationOccurred(result.failed.isEmpty ? .success : .warning)
                    onCompleted?(result.converted.count)
                }
            } catch is CancellationError {
                resultState = .localLibrary(
                    GoogleDriveService.LocalUploadBatchResult(
                        folderID: "",
                        folderDisplayPath: GoogleDriveService.localUploadsDisplayPath,
                        converted: [],
                        failed: [],
                        wasCancelled: true
                    )
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func startDirectUploadFromPickedURLs(_ urls: [URL]) {
        guard !urls.isEmpty, !isBusyUploading else { return }
        uploadTask?.cancel()
        clearResultAndCleanupStagedFiles()
        isPreparingFiles = true
        uploadProgress = nil
        errorMessage = nil

        uploadTask = Task {
            let stagingResult = await GoogleDriveService.stageFilesForDirectUpload(from: urls)
            isPreparingFiles = false

            guard !Task.isCancelled else {
                GoogleDriveService.cleanupStagedDirectUploadFiles(stagingResult.staged)
                uploadTask = nil
                return
            }

            guard !stagingResult.staged.isEmpty else {
                errorMessage = "Could not read the selected audio files from your iPhone."
                uploadTask = nil
                return
            }

            await runDirectUpload(stagedFiles: stagingResult.staged)
        }
    }

    private func startDirectUpload(stagedFiles: [GoogleDriveService.StagedDirectUploadFile]) {
        guard !stagedFiles.isEmpty, !isBusyUploading else { return }
        uploadTask?.cancel()
        uploadProgress = nil
        errorMessage = nil

        uploadTask = Task {
            await runDirectUpload(stagedFiles: stagedFiles)
        }
    }

    private func runDirectUpload(stagedFiles: [GoogleDriveService.StagedDirectUploadFile]) async {
        stagedFilesForCleanup = stagedFiles
        isUploading = true
        resultState = nil
        defer {
            isUploading = false
            uploadProgress = nil
            uploadTask = nil
        }

        do {
            let result = try await driveService.uploadStagedFilesDirectly(
                stagedFiles,
                onProgress: { progress in
                    uploadProgress = progress
                }
            )

            // Keep staged files only for failed items so Retry Failed can reuse them;
            // clean up any remaining un-uploaded staged files (e.g., after cancellation).
            let failedIDs = Set(result.failed.map(\.file.id))
            let toCleanup = stagedFiles.filter { !failedIDs.contains($0.id) }
            GoogleDriveService.cleanupStagedDirectUploadFiles(toCleanup)
            stagedFilesForCleanup = result.failed.map(\.file)

            resultState = .directFiles(result)

            if !result.uploadedTracks.isEmpty {
                let feedback = UINotificationFeedbackGenerator()
                feedback.notificationOccurred(result.failed.isEmpty ? .success : .warning)
                onCompleted?(result.uploadedTracks.count)
            }
        } catch is CancellationError {
            GoogleDriveService.cleanupStagedDirectUploadFiles(stagedFiles)
            stagedFilesForCleanup = []
            resultState = .directFiles(
                GoogleDriveService.DirectUploadBatchResult(
                    folderID: "",
                    folderDisplayPath: GoogleDriveService.localUploadsDisplayPath,
                    uploadedTracks: [],
                    failed: [],
                    wasCancelled: true
                )
            )
        } catch {
            // Retain staged files if an error happened before iterating so user isn't left broken,
            // or clean up cleanly if they leave the screen.
            errorMessage = error.localizedDescription
        }
    }

    private func retryFailed(from result: UploadResultState) {
        switch result {
        case .localLibrary(let localResult):
            let remainingByID = Dictionary(uniqueKeysWithValues: localTracks.map { ($0.id, $0) })
            let retryTargets = localResult.failed.compactMap { remainingByID[$0.track.id] }
            guard !retryTargets.isEmpty else {
                resultState = nil
                return
            }
            startLocalLibraryUpload(tracks: retryTargets)

        case .directFiles(let directResult):
            let retryFiles = directResult.failed.map(\.file)
            guard !retryFiles.isEmpty else {
                clearResultAndCleanupStagedFiles()
                return
            }
            startDirectUpload(stagedFiles: retryFiles)
        }
    }

    private func cancelUpload() {
        uploadTask?.cancel()
    }
}
