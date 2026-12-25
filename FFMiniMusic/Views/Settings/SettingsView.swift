import SwiftUI

struct SettingsView: View {
    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(LocalMusicLibraryService.self) private var library

    @State private var cacheSize: Int64 = 0
    @State private var offlineSize: Int64 = 0
    @State private var showClearCacheConfirmation = false
    @State private var showRevokeConfirmation = false

    private var appVersionText: String {
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(shortVersion) (\(build))"
    }

    private var totalLibraryTrackCount: Int {
        LibraryTrackCatalog.combinedTracks(
            localTracks: library.tracks,
            driveAlbums: driveService.driveAlbums,
            deletedTrackIDs: library.deletedTrackIDs,
            offlinePathProvider: { driveService.offlineRelativePath(forFileID: $0) }
        ).count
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
                                Image(systemName: "person.circle.fill")
                                    .font(.largeTitle)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(width: 44, height: 44)
                            .clipShape(Circle())

                            VStack(alignment: .leading, spacing: 2) {
                                Text(googleAuth.userName ?? "Google User")
                                    .font(.headline)
                                if let email = googleAuth.userEmail {
                                    Text(email)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        LabeledContent("Drive Access") {
                            Text(googleAuth.hasDriveScope ? "Per-file (drive.file)" : "Missing")
                                .foregroundStyle(googleAuth.hasDriveScope ? .green : .orange)
                        }

                        if !googleAuth.hasDriveScope {
                            Button {
                                Task { _ = await googleAuth.requestDriveScopeIfNeeded() }
                            } label: {
                                Label("Grant Google Drive Access", systemImage: "lock.open.fill")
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
                            showRevokeConfirmation = true
                        } label: {
                            Label("Disconnect & Revoke Drive Access", systemImage: "hand.raised.slash")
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
                            Label("Configure Secrets.xcconfig first", systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Section("Storage & Offline Cache") {
                    LabeledContent("Library Tracks", value: "\(totalLibraryTrackCount)")
                    LabeledContent("Google Drive Albums", value: "\(driveService.driveAlbums.count)")
                    LabeledContent("Deleted Album Tracks", value: "\(library.deletedTracks.count)")
                    LabeledContent("Offline Drive Downloads", value: formatBytes(offlineSize))
                    LabeledContent("Drive Playback Cache", value: formatBytes(cacheSize))

                    Button(role: .destructive) {
                        showClearCacheConfirmation = true
                    } label: {
                        Label("Clear Drive Playback Cache", systemImage: "trash")
                    }
                    .disabled(cacheSize == 0)
                }

                Section("OAuth & Privacy") {
                    LabeledContent("Auth Mode", value: "Client-side PKCE (No backend)")
                    LabeledContent("Drive Scope", value: "Per-file only (drive.file)")
                    LabeledContent("Google Client ID") {
                        Text(googleAuth.isConfigured ? "Configured" : "Placeholder")
                            .foregroundStyle(googleAuth.isConfigured ? .green : .orange)
                    }
                    LabeledContent("Google Picker API Key") {
                        Text(googleAuth.config.isGooglePickerConfigured ? "Configured" : "Placeholder")
                            .foregroundStyle(googleAuth.config.isGooglePickerConfigured ? .green : .orange)
                    }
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
                "Clear Google Drive Playback Cache?",
                isPresented: $showClearCacheConfirmation,
                titleVisibility: .visible
            ) {
                Button("Clear Cache", role: .destructive) {
                    driveService.clearAudioCache()
                    refreshStorageStats()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes temporary cached audio files from Google Drive. Your local files and explicitly downloaded offline tracks are kept.")
            }
            .confirmationDialog(
                "Disconnect & Revoke Google Access?",
                isPresented: $showRevokeConfirmation,
                titleVisibility: .visible
            ) {
                Button("Disconnect & Revoke", role: .destructive) {
                    Task { await googleAuth.disconnect() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This signs you out and revokes FFMini Music's Google Drive permission token on Google's servers.")
            }
            .withMiniPlayer()
        }
    }

    private func refreshStorageStats() {
        cacheSize = driveService.cacheSizeBytes()
        offlineSize = driveService.offlineSizeBytes()
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
