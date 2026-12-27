import SwiftUI

struct SettingsView: View {
    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(LocalMusicLibraryService.self) private var library
    @Environment(AudioPlayerService.self) private var player

    @State private var usedCacheSize: Int64 = 0
    @State private var showClearCacheConfirmation = false
    @State private var showDisconnectConfirmation = false

    private var appVersionText: String {
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(shortVersion) (\(build))"
    }

    private var maxCacheSizeBinding: Binding<Int> {
        Binding(
            get: { driveService.maxCacheSizeMB },
            set: { newMB in
                let protected: Set<String> = player.currentTrack?.driveFileId.map { [$0] } ?? []
                driveService.setMaxCacheSizeMB(newMB, protectedFileIDs: protected)
                refreshStorageStats()
            }
        )
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Google Account") {
                    if googleAuth.isSignedIn {
                        HStack(spacing: 12) {
                            AsyncImage(url: googleAuth.userAvatarURL) { image in
                                image.resizable().scaledToFill()
                            } placeholder: {
                                Image(systemName: "person.fill")
                                    .font(.title2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(width: 40, height: 40)
                            .clipShape(Circle())

                            VStack(alignment: .leading, spacing: 2) {
                                Text(googleAuth.userName ?? "Google Account")
                                    .font(.headline)
                                if let email = googleAuth.userEmail {
                                    Text(email)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        if !googleAuth.hasDriveScope {
                            Button {
                                Task { _ = await googleAuth.requestDriveScopeIfNeeded() }
                            } label: {
                                Label("Connect Google Drive", systemImage: "externaldrive.fill.badge.icloud")
                            }
                            .disabled(googleAuth.isBusy)
                        }

                        Button(role: .destructive) {
                            googleAuth.signOut()
                        } label: {
                            Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                        .disabled(googleAuth.isBusy)

                        Button(role: .destructive) {
                            showDisconnectConfirmation = true
                        } label: {
                            Label("Disconnect Google Account", systemImage: "hand.raised.slash")
                        }
                        .disabled(googleAuth.isBusy)
                    } else {
                        LabeledContent("Status", value: "Not signed in")

                        if googleAuth.isConfigured {
                            Button {
                                Task { await googleAuth.signIn() }
                            } label: {
                                Label("Sign in with Google", systemImage: "person.badge.key.fill")
                            }
                            .disabled(googleAuth.isBusy)
                        } else {
                            Label("Google Drive is unavailable in this build", systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Library") {
                    NavigationLink {
                        DeletedAlbumDetailView()
                    } label: {
                        HStack {
                            Label("Deleted Tracks", systemImage: "trash")
                            Spacer()
                            Text("\(library.deletedTracks.count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    LabeledContent("Cache Used", value: "\(formatBytes(usedCacheSize)) / \(driveService.maxCacheSizeMB) MB")

                    Picker("Max Cache Size", selection: maxCacheSizeBinding) {
                        ForEach(GoogleDriveService.cacheSizeOptionsMB, id: \.self) { sizeMB in
                            Text("\(sizeMB) MB").tag(sizeMB)
                        }
                    }

                    Button(role: .destructive) {
                        showClearCacheConfirmation = true
                    } label: {
                        Label("Clear Cache", systemImage: "trash")
                    }
                    .disabled(usedCacheSize == 0)
                } header: {
                    Text("Storage")
                } footer: {
                    Text("Temporary cache and downloaded Drive tracks share this limit. When full, the oldest temporary cache is cleared first, followed by least-recently-played downloads.")
                }

                Section("About") {
                    LabeledContent("App", value: "FFMini Music")
                    LabeledContent("Version", value: appVersionText)
                    LabeledContent("Supported Audio", value: "MP3, M4A, AAC, FLAC, WAV, AIFF")
                }
            }
            .navigationTitle("Settings")
            .onAppear { refreshStorageStats() }
            .confirmationDialog(
                "Clear Cache?",
                isPresented: $showClearCacheConfirmation,
                titleVisibility: .visible
            ) {
                Button("Clear Cache", role: .destructive) {
                    driveService.clearAllCache()
                    refreshStorageStats()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This clears temporary playback cache and downloaded Google Drive tracks. Your local files and Google Drive files are not affected.")
            }
            .confirmationDialog(
                "Disconnect Google Account?",
                isPresented: $showDisconnectConfirmation,
                titleVisibility: .visible
            ) {
                Button("Disconnect", role: .destructive) {
                    Task { await googleAuth.disconnect() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This signs you out and disconnects FFMini Music from your Google account.")
            }
            .withMiniPlayer()
        }
    }

    private func refreshStorageStats() {
        usedCacheSize = driveService.totalCacheSizeBytes
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
