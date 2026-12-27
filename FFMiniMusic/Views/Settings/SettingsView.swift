import SwiftUI

struct SettingsView: View {
    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(LocalMusicLibraryService.self) private var library
    @Environment(AudioPlayerService.self) private var player

    @State private var usedCacheSize: Int64 = 0
    @State private var showClearCacheConfirmation = false
    @State private var showSignOutConfirmation = false

    private var appVersionText: String {
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(shortVersion) (\(build))"
    }

    private var accountInitials: String {
        if let name = googleAuth.userName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            let parts = name.split(whereSeparator: \.isWhitespace)
            let letters = parts.prefix(2).compactMap { $0.first.map { String($0).uppercased() } }
            if !letters.isEmpty {
                return letters.joined()
            }
        }
        if let email = googleAuth.userEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
           let first = email.first {
            return String(first).uppercased()
        }
        return ""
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
                googleAccountSection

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

                if googleAuth.isSignedIn {
                    Section {
                        Button(role: .destructive) {
                            showSignOutConfirmation = true
                        } label: {
                            Text("Sign Out")
                                .font(.body.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(googleAuth.isBusy)
                    } footer: {
                        if let email = googleAuth.userEmail {
                            Text("Signed in as \(email)")
                        }
                    }
                }
            }
            .navigationTitle("Settings")
            .onAppear { refreshStorageStats() }
            .alert(
                "Clear Cache?",
                isPresented: $showClearCacheConfirmation
            ) {
                Button("Clear Cache", role: .destructive) {
                    driveService.clearAllCache()
                    refreshStorageStats()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This clears temporary playback cache and downloaded Google Drive tracks. Your local files and Google Drive files are not affected.")
            }
            .alert(
                "Sign Out of Google?",
                isPresented: $showSignOutConfirmation
            ) {
                Button("Sign Out", role: .destructive) {
                    googleAuth.signOut()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You'll need to sign in again to stream or add songs from Google Drive. Your local files and Google Drive files won't be affected.")
            }
            .withMiniPlayer()
        }
    }

    @ViewBuilder
    private var googleAccountSection: some View {
        Section {
            if googleAuth.isSignedIn {
                HStack(spacing: 14) {
                    GoogleAccountAvatarView(
                        avatarURL: googleAuth.userAvatarURL,
                        initials: accountInitials
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        Text(googleAuth.userName ?? "Google Account")
                            .font(.headline)
                            .lineLimit(1)

                        if let email = googleAuth.userEmail {
                            Text(email)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        if googleAuth.hasDriveScope {
                            Label("Google Drive connected", systemImage: "checkmark.circle.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.green)
                                .padding(.top, 2)
                        } else {
                            Label("Google Drive not connected", systemImage: "exclamationmark.circle")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.orange)
                                .padding(.top, 2)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 6)

                if !googleAuth.hasDriveScope {
                    Button {
                        Task { _ = await googleAuth.requestDriveScopeIfNeeded() }
                    } label: {
                        Label("Connect Google Drive", systemImage: "externaldrive.fill.badge.icloud")
                    }
                    .disabled(googleAuth.isBusy)
                }
            } else {
                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.12))
                        Image(systemName: "externaldrive.fill.badge.icloud")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .frame(width: 52, height: 52)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Google Drive")
                            .font(.headline)
                        Text("Sign in to stream and download audio from your Google Drive.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)

                if googleAuth.isConfigured {
                    Button {
                        Task { await googleAuth.signIn() }
                    } label: {
                        HStack(spacing: 8) {
                            if googleAuth.isBusy {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "person.badge.key.fill")
                            }
                            Text("Sign in with Google")
                                .font(.body.weight(.medium))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(googleAuth.isBusy)
                } else {
                    Label("Google Drive is unavailable in this build", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func refreshStorageStats() {
        usedCacheSize = driveService.totalCacheSizeBytes
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct GoogleAccountAvatarView: View {
    let avatarURL: URL?
    let initials: String

    private static let googleBlue = Color(red: 66 / 255, green: 133 / 255, blue: 244 / 255)
    private static let googleRed = Color(red: 234 / 255, green: 67 / 255, blue: 53 / 255)
    private static let googleYellow = Color(red: 251 / 255, green: 188 / 255, blue: 5 / 255)
    private static let googleGreen = Color(red: 52 / 255, green: 168 / 255, blue: 83 / 255)

    var body: some View {
        ZStack {
            ZStack {
                Circle()
                    .trim(from: 0.00, to: 0.25)
                    .stroke(Self.googleBlue, style: StrokeStyle(lineWidth: 2.5, lineCap: .butt))
                Circle()
                    .trim(from: 0.25, to: 0.50)
                    .stroke(Self.googleGreen, style: StrokeStyle(lineWidth: 2.5, lineCap: .butt))
                Circle()
                    .trim(from: 0.50, to: 0.75)
                    .stroke(Self.googleYellow, style: StrokeStyle(lineWidth: 2.5, lineCap: .butt))
                Circle()
                    .trim(from: 0.75, to: 1.00)
                    .stroke(Self.googleRed, style: StrokeStyle(lineWidth: 2.5, lineCap: .butt))
            }
            .rotationEffect(.degrees(-45))
            .frame(width: 58, height: 58)

            AsyncImage(url: avatarURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                default:
                    fallbackAvatar
                }
            }
            .frame(width: 50, height: 50)
            .clipShape(Circle())
        }
        .frame(width: 60, height: 60)
        .accessibilityHidden(true)
    }

    private var fallbackAvatar: some View {
        ZStack {
            Circle()
                .fill(Self.googleBlue.opacity(0.14))
            if !initials.isEmpty {
                Text(initials)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Self.googleBlue)
            } else {
                Image(systemName: "person.fill")
                    .font(.title3)
                    .foregroundStyle(Self.googleBlue)
            }
        }
    }
}
