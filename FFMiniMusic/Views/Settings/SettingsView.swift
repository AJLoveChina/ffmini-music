import SwiftUI

struct SettingsView: View {
    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(GoogleDriveService.self) private var driveService
    @Environment(LocalMusicLibraryService.self) private var library
    @Environment(AudioPlayerService.self) private var player
    @Environment(MusicShareService.self) private var shareService

    @State private var usedCacheSize: Int64 = 0
    @State private var availableStorageBytes: Int64?
    @State private var showClearCacheConfirmation = false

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

    private var maxCacheSizeBinding: Binding<CacheSizeOption> {
        Binding(
            get: { driveService.maxCacheSizeOption },
            set: { newOption in
                let protected: Set<String> = player.currentTrack?.driveFileId.map { [$0] } ?? []
                driveService.setMaxCacheSizeOption(newOption, protectedFileIDs: protected)
                refreshStorageStats()
            }
        )
    }

    private var cacheUsedValueText: String {
        if driveService.maxCacheSizeOption.isUnlimited {
            return formatBytes(usedCacheSize)
        }
        return "\(formatBytes(usedCacheSize)) / \(driveService.maxCacheSizeOption.displayName)"
    }

    private var activeTracksCount: Int {
        LibraryTrackCatalog.combinedTracks(
            localTracks: library.tracks,
            driveAlbums: driveService.driveAlbums,
            deletedTrackIDs: library.deletedTrackIDs,
            offlinePathProvider: { driveService.offlineRelativePath(forFileID: $0) }
        ).count
    }

    private var shareStatusText: String {
        guard shareService.isSharingActive else {
            return "Off"
        }
        let count = shareService.activeSharedTrackCount
        return "\(count) \(count == 1 ? "track" : "tracks")"
    }

    private var uploadableLocalTracksCount: Int {
        library.localUploadableTracks.count
    }

    var body: some View {
        NavigationStack {
            List {
                googleAccountSection

                Section("Playback") {
                    NavigationLink {
                        SleepTimerView()
                    } label: {
                        HStack {
                            HStack(spacing: 10) {
                                Image(systemName: "moon.zzz")
                                    .foregroundStyle(.primary)
                                Text("Sleep Timer")
                                    .foregroundStyle(.primary)
                            }
                            Spacer()
                            SleepTimerStatusText(sleepTimer: player.sleepTimer)
                        }
                    }
                }

                Section("Library") {
                    NavigationLink {
                        ManageTracksView()
                    } label: {
                        HStack {
                            Text("Manage Tracks")
                            Spacer()
                            Text("\(activeTracksCount)")
                                .foregroundStyle(.secondary)
                        }
                    }

                    NavigationLink {
                        ShareMusicView()
                    } label: {
                        HStack {
                            Text("Share Music")
                            Spacer()
                            HStack(spacing: 6) {
                                if shareService.isSharingActive {
                                    Circle()
                                        .fill(Color.green)
                                        .frame(width: 8, height: 8)
                                }
                                Text(shareStatusText)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    NavigationLink {
                        UploadLocalMusicView()
                    } label: {
                        HStack {
                            Text("Upload to Google Drive")
                            Spacer()
                            if uploadableLocalTracksCount > 0 {
                                Text("\(uploadableLocalTracksCount) local")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    NavigationLink {
                        DeletedAlbumDetailView()
                    } label: {
                        HStack {
                            Text("Deleted Tracks")
                            Spacer()
                            Text("\(library.deletedTracks.count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    LabeledContent("Cache Used", value: cacheUsedValueText)

                    if let availableStorageBytes {
                        LabeledContent("Available Storage") {
                            Text(GoogleDriveService.formatDeviceStorageBytes(availableStorageBytes))
                                .foregroundStyle(availableStorageTintColor(for: availableStorageBytes))
                        }
                    }

                    Picker("Max Cache Size", selection: maxCacheSizeBinding) {
                        ForEach(CacheSizeOption.allCases) { option in
                            Text(option.menuLabel).tag(option)
                        }
                    }

                    Button(role: .destructive) {
                        showClearCacheConfirmation = true
                    } label: {
                        Text("Clear Cache")
                    }
                    .disabled(usedCacheSize == 0)
                } header: {
                    Text("Storage")
                } footer: {
                    Text(Self.storageFooterText(for: driveService.maxCacheSizeOption))
                }

                Section {
                    LabeledContent("App", value: "FFmini Music")
                    LabeledContent("Version", value: appVersionText)
                    LabeledContent("Supported Audio", value: "MP3, M4A, AAC, FLAC, WAV, AIFF")
                    if let privacyURL = URL(string: "https://music.ffmini.com/privacy") {
                        Link(destination: privacyURL) {
                            HStack {
                                Text("Privacy Policy")
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "arrow.up.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                } header: {
                    Text("About")
                } footer: {
                    Text("Google Drive is a trademark of Google LLC. Use of this trademark is subject to Google Permissions.")
                }
            }
            .navigationTitle("Settings")
            .onAppear { refreshStorageStats() }
            .onChange(of: driveService.catalogRevision) { _, _ in
                refreshStorageStats()
            }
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
                Text("This clears all cached and downloaded Google Drive tracks. Your local files and Google Drive files are not affected.")
            }
        }
    }

    @ViewBuilder
    private var googleAccountSection: some View {
        Section {
            if googleAuth.isSignedIn {
                NavigationLink {
                    GoogleAccountDetailView(initials: accountInitials)
                } label: {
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

                            HStack(spacing: 5) {
                                Image(systemName: googleAuth.hasDriveScope ? "checkmark.icloud" : "exclamationmark.icloud")
                                Text(googleAuth.hasDriveScope ? "Google Drive connected" : "Google Drive not connected")
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 6)
                }
            } else {
                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(Color(.secondarySystemBackground))
                        Image(systemName: "icloud")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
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
                                Image(systemName: "person.badge.key")
                            }
                            Text("Sign in with Google")
                                .font(.body.weight(.medium))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(googleAuth.isBusy)
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle")
                        Text("Google Drive is unavailable in this build")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    static func storageFooterText(for option: CacheSizeOption) -> String {
        if option.isUnlimited {
            return "Cached and downloaded Google Drive tracks have no fixed limit. Caching pauses automatically if device storage drops below 1 GB."
        }
        return "Cached and downloaded Google Drive tracks share this cache limit. When full, the least-recently-played tracks are cleared first."
    }

    static func isLowDeviceStorage(_ bytes: Int64) -> Bool {
        bytes < GoogleDriveService.lowStorageWarningThresholdBytes
    }

    private func availableStorageTintColor(for bytes: Int64) -> Color {
        if bytes < GoogleDriveService.minimumAvailableStorageBytes {
            return .red
        }
        if Self.isLowDeviceStorage(bytes) {
            return .orange
        }
        return .secondary
    }

    private func refreshStorageStats() {
        usedCacheSize = driveService.totalCacheSizeBytes
        availableStorageBytes = GoogleDriveService.deviceAvailableStorageBytes()
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct GoogleAccountDetailView: View {
    let initials: String

    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(\.dismiss) private var dismiss

    @State private var showSignOutConfirmation = false

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    GoogleAccountAvatarView(
                        avatarURL: googleAuth.userAvatarURL,
                        initials: initials,
                        size: 76
                    )

                    VStack(spacing: 4) {
                        Text(googleAuth.userName ?? "Google Account")
                            .font(.title3.weight(.semibold))
                            .multilineTextAlignment(.center)

                        if let email = googleAuth.userEmail {
                            Text(email)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }

                    HStack(spacing: 5) {
                        Image(systemName: googleAuth.hasDriveScope ? "checkmark.icloud" : "exclamationmark.icloud")
                        Text(googleAuth.hasDriveScope ? "Google Drive connected" : "Google Drive not connected")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            if !googleAuth.hasDriveScope {
                Section {
                    Button {
                        Task { _ = await googleAuth.requestDriveScopeIfNeeded() }
                    } label: {
                        Label("Connect Google Drive", systemImage: "icloud")
                    }
                    .disabled(googleAuth.isBusy)
                }
            }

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
                Text("Signing out won't affect your local files or files in Google Drive.")
            }
        }
        .navigationTitle("Google Account")
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            "Sign Out of Google?",
            isPresented: $showSignOutConfirmation
        ) {
            Button("Sign Out", role: .destructive) {
                googleAuth.signOut()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You'll need to sign in again to stream or add songs from Google Drive. Your local files and Google Drive files won't be affected.")
        }
    }
}

private struct GoogleAccountAvatarView: View {
    let avatarURL: URL?
    let initials: String
    var size: CGFloat = 60

    private static let googleBlue = Color(red: 66 / 255, green: 133 / 255, blue: 244 / 255)
    private static let googleRed = Color(red: 234 / 255, green: 67 / 255, blue: 53 / 255)
    private static let googleYellow = Color(red: 251 / 255, green: 188 / 255, blue: 5 / 255)
    private static let googleGreen = Color(red: 52 / 255, green: 168 / 255, blue: 83 / 255)

    var body: some View {
        let ringSize = size - 2
        let imageSize = size - 10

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
            .frame(width: ringSize, height: ringSize)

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
            .frame(width: imageSize, height: imageSize)
            .clipShape(Circle())
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var fallbackAvatar: some View {
        ZStack {
            Circle()
                .fill(Self.googleBlue.opacity(0.14))
            if !initials.isEmpty {
                Text(initials)
                    .font((size >= 70 ? Font.title2 : Font.title3).weight(.semibold))
                    .foregroundStyle(Self.googleBlue)
            } else {
                Image(systemName: "person")
                    .font(size >= 70 ? .title2 : .title3)
                    .foregroundStyle(Self.googleBlue)
            }
        }
    }
}

struct CacheLimitPickerSheet: View {
    let estimate: GoogleDriveService.CacheDownloadEstimate
    let currentLimitOption: CacheSizeOption
    let onApplyAndDownload: (CacheSizeOption) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedOption: CacheSizeOption

    private var higherOptions: [CacheSizeOption] {
        estimate.higherCacheSizeOptions()
    }

    private var minimumFittingOption: CacheSizeOption? {
        estimate.minimumFittingCacheSizeOption()
    }

    init(
        estimate: GoogleDriveService.CacheDownloadEstimate,
        currentLimitOption: CacheSizeOption,
        onApplyAndDownload: @escaping (CacheSizeOption) -> Void
    ) {
        self.estimate = estimate
        self.currentLimitOption = currentLimitOption
        self.onApplyAndDownload = onApplyAndDownload
        let initialSelection = estimate.recommendedCacheSizeOption()
            ?? estimate.higherCacheSizeOptions().first
            ?? currentLimitOption
        _selectedOption = State(initialValue: initialSelection)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Download Summary") {
                    LabeledContent("Current Limit", value: currentLimitOption.displayName)
                    LabeledContent("Cache Used", value: formatBytes(estimate.currentUsedBytes))
                    LabeledContent("This Download", value: downloadSummaryText)
                    if estimate.estimatedDownloadBytes > 0 {
                        LabeledContent("Projected Total", value: formatBytes(estimate.projectedTotalBytes))
                    }
                }

                Section {
                    ForEach(higherOptions) { option in
                        Button {
                            selectedOption = option
                        } label: {
                            HStack(spacing: 12) {
                                Text(option.menuLabel)
                                    .foregroundStyle(.primary)

                                if option == minimumFittingOption {
                                    Text("Recommended")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(Color(.tertiarySystemFill), in: Capsule())
                                }

                                Spacer()

                                if selectedOption == option {
                                    Image(systemName: "checkmark")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selectedOption == option ? .isSelected : [])
                    }
                } header: {
                    Text("New Max Cache Size")
                } footer: {
                    Text(selectionFooterText)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Increase Cache Limit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    Divider()
                    Button {
                        let chosen = selectedOption
                        dismiss()
                        onApplyAndDownload(chosen)
                    } label: {
                        Text("Set to \(selectedOption.displayName) & Download")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .controlSize(.large)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .background(.bar)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var downloadSummaryText: String {
        let songsText = estimate.trackCount == 1 ? "song" : "songs"
        guard estimate.estimatedDownloadBytes > 0 else {
            return "\(estimate.trackCount) \(songsText)"
        }
        let sizeText = formatBytes(estimate.estimatedDownloadBytes)
        let prefix = estimate.unknownSizeCount > 0 ? "≥ " : "~"
        return "\(estimate.trackCount) \(songsText) (\(prefix)\(sizeText))"
    }

    private var selectionFooterText: String {
        if selectedOption.isUnlimited {
            return "Switching to Unlimited removes the fixed cache limit. Caching still pauses automatically if device storage drops below 1 GB."
        }
        let selectedLabel = selectedOption.displayName
        if estimate.fitsWithinCacheLimit(option: selectedOption) {
            return "Increasing the limit to \(selectedLabel) gives enough room for this download without removing older cached tracks."
        }
        return "The projected cache size still exceeds \(selectedLabel), so older cached tracks may be removed automatically during download."
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
