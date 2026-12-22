import SwiftUI

struct SettingsView: View {
    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(LocalMusicLibraryService.self) private var library

    @State private var cacheSize: Int64 = 0
    @State private var offlineSize: Int64 = 0
    @State private var showClearCacheConfirmation = false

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

                        LabeledContent("Drive Read Access") {
                            Text(googleAuth.hasDriveScope ? "Granted" : "Missing")
                                .foregroundStyle(googleAuth.hasDriveScope ? .green : .orange)
                        }

                        if !googleAuth.hasDriveScope {
                            Button("Grant Google Drive Access") {
                                Task { await googleAuth.requestDriveScopeIfNeeded() }
                            }
                        }

                        Button("Sign Out", role: .destructive) {
                            googleAuth.signOut()
                        }
                    } else {
                        LabeledContent("Status", value: "Not signed in")

                        if googleAuth.isConfigured {
                            Button("Sign in with Google") {
                                Task { await googleAuth.signIn() }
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
                    LabeledContent("Library Tracks", value: "\(library.tracks.count)")
                    LabeledContent("Offline Drive Downloads", value: formatBytes(offlineSize))
                    LabeledContent("Drive Playback Cache", value: formatBytes(cacheSize))

                    Button("Clear Drive Playback Cache", role: .destructive) {
                        showClearCacheConfirmation = true
                    }
                    .disabled(cacheSize == 0)
                }

                Section("OAuth Configuration") {
                    LabeledContent("Auth Mode", value: "Client-side PKCE (No backend)")
                    LabeledContent("Google Client ID") {
                        Text(googleAuth.isConfigured ? "Configured" : "Placeholder")
                            .foregroundStyle(googleAuth.isConfigured ? .green : .orange)
                    }
                }

                Section("About") {
                    LabeledContent("App", value: "FFMini Music")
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
