import SwiftUI

struct IncomingShareSheetView: View {
    let hashId: String

    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(MusicShareService.self) private var shareService
    @Environment(AudioPlayerService.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var isLoading = true
    @State private var loadError: String?
    @State private var shareRecord: RemoteShareRecord?
    @State private var manifest: SharedMusicManifest?
    @State private var selectedTrackIDs: Set<String> = []
    @State private var isImporting = false
    @State private var importProgress: MusicShareService.ImportProgress?
    @State private var importResult: MusicShareService.ImportResult?
    @State private var importError: String?

    private var tracks: [SharedTrackItem] {
        manifest?.tracks ?? []
    }

    private var selectedTracks: [SharedTrackItem] {
        tracks.filter { selectedTrackIDs.contains($0.id) }
    }

    private var totalSelectedBytes: Int64 {
        selectedTracks.reduce(0) { $0 + max(0, $1.size ?? 0) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Loading shared music...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError {
                    ContentUnavailableView {
                        Label("Share Unavailable", systemImage: "link.badge.plus")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("Try Again") {
                            Task { await loadShare() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else if let result = importResult {
                    completedView(result: result)
                } else if let manifest {
                    trackPreviewView(manifest: manifest)
                }
            }
            .navigationTitle("Shared Music")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(importResult == nil ? "Close" : "Done") {
                        dismiss()
                    }
                    .disabled(isImporting)
                }
            }
            .task(id: hashId) {
                await loadShare()
            }
            .alert(
                "Import Failed",
                isPresented: Binding(
                    get: { importError != nil },
                    set: { if !$0 { importError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { importError = nil }
            } message: {
                Text(importError ?? "")
            }
        }
        .interactiveDismissDisabled(isImporting)
    }

    private func trackPreviewView(manifest: SharedMusicManifest) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(manifest.name)
                        .font(.title3.weight(.semibold))

                    HStack(spacing: 6) {
                        Text("\(tracks.count) \(tracks.count == 1 ? "track" : "tracks")")
                        if manifest.totalSizeBytes > 0 {
                            Text("·")
                            Text(ByteCountFormatter.string(fromByteCount: manifest.totalSizeBytes, countStyle: .file))
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            if isImporting, let progress = importProgress {
                Section("Adding to Your Google Drive") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("\(progress.phase == .downloading ? "Downloading" : "Saving to Drive") \(progress.currentIndex) of \(progress.totalCount)")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text("\(Int((progress.overallFraction * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: progress.overallFraction)
                        Text(progress.trackTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                ForEach(tracks) { track in
                    let isSelected = selectedTrackIDs.contains(track.id)
                    Button {
                        toggleTrackSelection(track.id)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.6))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.displayTitle)
                                    .font(.body)
                                    .foregroundStyle(.primary)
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
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isImporting)
                }
            } header: {
                HStack {
                    Text("Tracks")
                    Spacer()
                    if tracks.count > 1 {
                        Button(selectedTrackIDs.count == tracks.count ? "Deselect All" : "Select All") {
                            if selectedTrackIDs.count == tracks.count {
                                selectedTrackIDs.removeAll()
                            } else {
                                selectedTrackIDs = Set(tracks.map(\.id))
                            }
                        }
                        .font(.caption.weight(.medium))
                        .disabled(isImporting)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                Divider()

                if !googleAuth.isSignedIn || !googleAuth.hasDriveScope {
                    Button {
                        Task {
                            if googleAuth.isSignedIn {
                                _ = await googleAuth.requestDriveScopeIfNeeded()
                            } else {
                                await googleAuth.signIn()
                            }
                        }
                    } label: {
                        Label(
                            googleAuth.isSignedIn ? "Connect Google Drive to Add" : "Sign in with Google to Add & Play",
                            systemImage: "person.badge.key"
                        )
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .controlSize(.large)
                    .disabled(googleAuth.isBusy || !googleAuth.isConfigured)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                } else {
                    if totalSelectedBytes > 0 && !isImporting {
                        Text("Saves \(selectedTracks.count) \(selectedTracks.count == 1 ? "track" : "tracks") (\(ByteCountFormatter.string(fromByteCount: totalSelectedBytes, countStyle: .file))) to your Google Drive")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        Task { await performImport(manifest: manifest) }
                    } label: {
                        HStack(spacing: 8) {
                            if isImporting {
                                ProgressView()
                                    .tint(.white)
                                Text("Adding to Google Drive...")
                            } else {
                                Image(systemName: "icloud.and.arrow.down")
                                Text("Add to My Google Drive & Play")
                            }
                        }
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .controlSize(.large)
                    .disabled(selectedTracks.isEmpty || isImporting)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .padding(.top, totalSelectedBytes > 0 && !isImporting ? 0 : 8)
                }
            }
            .background(.bar)
        }
    }

    private func completedView(result: MusicShareService.ImportResult) -> some View {
        List {
            Section {
                VStack(spacing: 14) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(.green)
                        .padding(.top, 8)

                    VStack(spacing: 4) {
                        Text("Added to Your Google Drive")
                            .font(.title3.weight(.semibold))
                        Text("\(result.importedTracks.count) \(result.importedTracks.count == 1 ? "track" : "tracks") saved in FFmini Music/\(result.album.name)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    if let firstTrack = result.importedTracks.first {
                        Button {
                            player.play(track: firstTrack, in: result.importedTracks)
                            dismiss()
                        } label: {
                            Label("Play Now", systemImage: "play.fill")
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

            if !result.failedTracks.isEmpty {
                Section("Skipped Tracks (\(result.failedTracks.count))") {
                    ForEach(result.failedTracks) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.track.displayTitle)
                                .font(.subheadline)
                            Text(entry.reason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func loadShare() async {
        isLoading = true
        loadError = nil
        do {
            let loaded = try await shareService.loadPublicShare(hashId: hashId)
            shareRecord = loaded.record
            manifest = loaded.manifest
            selectedTrackIDs = Set(loaded.manifest.tracks.map(\.id))
            isLoading = false
        } catch {
            loadError = error.localizedDescription
            isLoading = false
        }
    }

    private func toggleTrackSelection(_ id: String) {
        if selectedTrackIDs.contains(id) {
            selectedTrackIDs.remove(id)
        } else {
            selectedTrackIDs.insert(id)
        }
    }

    private func performImport(manifest: SharedMusicManifest) async {
        isImporting = true
        importError = nil
        defer { isImporting = false }

        do {
            let result = try await shareService.importSharedTracks(
                manifest: manifest,
                tracks: selectedTracks
            ) { progress in
                importProgress = progress
            }
            importResult = result
        } catch {
            importError = error.localizedDescription
        }
    }
}
