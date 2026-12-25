import SwiftUI

struct AlbumsTabView: View {
    @Environment(LocalMusicLibraryService.self) private var library
    @Environment(GoogleAuthService.self) private var googleAuth
    @Environment(GoogleDriveService.self) private var driveService

    @State private var searchText = ""
    @State private var isShowingFolderPicker = false
    @State private var albumToRemove: DriveAlbum?
    @State private var alertMessage: String?

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    private var localAlbums: [LocalAlbum] {
        let all = LocalAlbum.grouped(from: library.tracks)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.artist.localizedCaseInsensitiveContains(query)
        }
    }

    private var filteredDriveAlbums: [DriveAlbum] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return driveService.driveAlbums }
        let deletedIDs = library.deletedDriveFileIDs
        return driveService.driveAlbums.filter { album in
            album.name.localizedCaseInsensitiveContains(query)
                || album.activeItems(excludingDriveFileIDs: deletedIDs).contains {
                    $0.displayTitle.localizedCaseInsensitiveContains(query)
                }
        }
    }

    private var shouldShowDeletedSection: Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        if "deleted".localizedCaseInsensitiveContains(query) {
            return true
        }
        return library.deletedTracks.contains { entry in
            entry.track.title.localizedCaseInsensitiveContains(query)
                || entry.track.artist.localizedCaseInsensitiveContains(query)
                || entry.track.album.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    localPhoneSection
                    googleDriveSection
                    if shouldShowDeletedSection {
                        deletedSection
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Color(.systemBackground))
            .navigationTitle("Albums")
            .searchable(text: $searchText, prompt: "Search albums")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isShowingFolderPicker = true
                    } label: {
                        Label("Add Drive Album", systemImage: "folder.badge.plus")
                    }
                    .accessibilityLabel("Add Google Drive Album")
                }
            }
            .refreshable {
                await refreshAllDriveAlbums()
            }
            .sheet(isPresented: $isShowingFolderPicker) {
                DriveFolderPickerSheet()
            }
            .navigationDestination(for: LocalAlbum.self) { album in
                LocalAlbumDetailView(albumID: album.id)
            }
            .navigationDestination(for: String.self) { driveAlbumID in
                DriveAlbumDetailView(albumID: driveAlbumID)
            }
            .navigationDestination(for: DeletedAlbumRoute.self) { _ in
                DeletedAlbumDetailView()
            }
            .navigationDestination(for: LibraryAlbumDestination.self) { destination in
                switch destination {
                case .localAlbum(let albumID):
                    LocalAlbumDetailView(albumID: albumID)
                case .driveAlbum(let albumID):
                    DriveAlbumDetailView(albumID: albumID)
                }
            }
            .confirmationDialog(
                "Remove Google Drive Album?",
                isPresented: Binding(
                    get: { albumToRemove != nil },
                    set: { if !$0 { albumToRemove = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let album = albumToRemove {
                    Button("Remove \"\(album.name)\"", role: .destructive) {
                        withAnimation(.snappy) {
                            driveService.removeDriveAlbum(id: album.id)
                        }
                        albumToRemove = nil
                    }
                }
                Button("Cancel", role: .cancel) {
                    albumToRemove = nil
                }
            } message: {
                Text("This removes the album from FFMini Music. Your folder and files in Google Drive are never deleted.")
            }
            .alert("Album Error", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .withMiniPlayer()
        }
    }

    // MARK: - Local Phone Albums Section

    private var localPhoneSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Label("Local Phone", systemImage: "iphone")
                    .font(.title3.bold())
                Spacer()
                if !localAlbums.isEmpty {
                    Text("\(localAlbums.count) \(localAlbums.count == 1 ? "album" : "albums")")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            if localAlbums.isEmpty {
                if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    emptyCard(
                        icon: "music.note.house.fill",
                        tint: .pink,
                        title: "No Local Phone Albums",
                        subtitle: "Import local audio files or synced Apple Music songs in the Library tab to see your phone albums here."
                    )
                } else {
                    Text("No matching local albums")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                }
            } else {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(localAlbums) { album in
                        NavigationLink(value: album) {
                            LocalAlbumCard(album: album)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Google Drive Music Albums Section

    private var googleDriveSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                Label("Google Drive Albums", systemImage: "externaldrive.fill.badge.icloud")
                    .font(.title3.bold())

                Spacer()

                if !driveService.driveAlbums.isEmpty && googleAuth.isSignedIn && googleAuth.hasDriveScope {
                    Button {
                        Task { await refreshAllDriveAlbums() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .background(Color(.secondarySystemFill), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Refresh All Drive Albums")
                }

                Button {
                    isShowingFolderPicker = true
                } label: {
                    Label("Add", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }

            if filteredDriveAlbums.isEmpty {
                if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    driveEmptyCTA
                } else {
                    Text("No matching Google Drive albums")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                }
            } else {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(filteredDriveAlbums) { album in
                        NavigationLink(value: album.id) {
                            DriveAlbumCard(
                                album: album,
                                activeTrackCount: album.activeTrackCount(excludingDriveFileIDs: library.deletedDriveFileIDs),
                                isRefreshing: driveService.isRefreshingAlbum(id: album.id),
                                onRefresh: {
                                    Task { await refreshAlbum(album) }
                                },
                                onRemove: {
                                    albumToRemove = album
                                }
                            )
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                Task { await refreshAlbum(album) }
                            } label: {
                                Label("Refresh Album", systemImage: "arrow.clockwise")
                            }

                            Button(role: .destructive) {
                                albumToRemove = album
                            } label: {
                                Label("Remove Album", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Deleted Album Section

    private var deletedSection: some View {
        let totalDeleted = library.deletedTracks.count
        let driveDeleted = library.deletedTracks.filter(\.isGoogleDrive).count

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Label("Deleted", systemImage: "trash")
                    .font(.title3.bold())
                Spacer()
                if totalDeleted > 0 {
                    Text("\(totalDeleted) \(totalDeleted == 1 ? "song" : "songs")")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            NavigationLink(value: DeletedAlbumRoute()) {
                DeletedAlbumCard(
                    totalCount: totalDeleted,
                    driveCount: driveDeleted
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var driveEmptyCTA: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.16, green: 0.52, blue: 0.96), Color(red: 0.12, green: 0.74, blue: 0.70)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 48, height: 48)

                    Image(systemName: "folder.fill.badge.plus")
                        .font(.title3)
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Add Google Drive Music")
                        .font(.headline)
                    Text("Pick songs via Google Picker with minimal per-file access — FFMini Music never asks to view your entire Drive.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                isShowingFolderPicker = true
            } label: {
                Label(
                    googleAuth.isSignedIn && googleAuth.hasDriveScope
                        ? "Select Music from Google Drive"
                        : "Connect Google Drive & Select Music",
                    systemImage: "folder.badge.plus"
                )
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func emptyCard(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tint.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func refreshAlbum(_ album: DriveAlbum) async {
        guard googleAuth.isSignedIn && googleAuth.hasDriveScope else {
            isShowingFolderPicker = true
            return
        }
        do {
            _ = try await driveService.refreshDriveAlbum(id: album.id)
        } catch {
            alertMessage = "Couldn't refresh \"\(album.name)\": \(error.localizedDescription)"
        }
    }

    private func refreshAllDriveAlbums() async {
        guard googleAuth.isSignedIn && googleAuth.hasDriveScope else { return }
        for album in driveService.driveAlbums {
            do {
                _ = try await driveService.refreshDriveAlbum(id: album.id)
            } catch {
                alertMessage = "Couldn't refresh \"\(album.name)\": \(error.localizedDescription)"
            }
        }
    }
}

private struct LocalAlbumCard: View {
    let album: LocalAlbum

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                ArtworkThumbnailView(
                    artworkURL: album.artworkURL,
                    source: album.primarySource,
                    size: proxy.size.width,
                    cornerRadius: 14
                )
                .shadow(color: .black.opacity(0.1), radius: 8, y: 4)
            }
            .aspectRatio(1, contentMode: .fit)

            VStack(alignment: .leading, spacing: 2) {
                Text(album.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("\(album.artist) · \(album.tracks.count) \(album.tracks.count == 1 ? "song" : "songs")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private struct DriveAlbumCard: View {
    let album: DriveAlbum
    let activeTrackCount: Int
    let isRefreshing: Bool
    let onRefresh: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                ZStack(alignment: .topTrailing) {
                    ZStack {
                        LinearGradient(
                            colors: gradientForAlbum(album.name),
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )

                        VStack(spacing: 6) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: proxy.size.width * 0.28, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                            Image(systemName: "music.note")
                                .font(.system(size: proxy.size.width * 0.12, weight: .bold))
                                .foregroundStyle(.white.opacity(0.85))
                        }

                        if isRefreshing {
                            Color.black.opacity(0.35)
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(1.1)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.width)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.1), radius: 8, y: 4)

                    Menu {
                        Button {
                            onRefresh()
                        } label: {
                            Label("Refresh Album", systemImage: "arrow.clockwise")
                        }
                        .disabled(isRefreshing)

                        Button(role: .destructive) {
                            onRemove()
                        } label: {
                            Label("Remove Album", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(.black.opacity(0.32), in: Circle())
                    }
                    .padding(8)
                    .accessibilityLabel("Album Options for \(album.name)")
                }
            }
            .aspectRatio(1, contentMode: .fit)

            VStack(alignment: .leading, spacing: 2) {
                Text(album.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    Image(systemName: "icloud")
                        .font(.caption2)
                    Text("\(activeTrackCount) \(activeTrackCount == 1 ? "song" : "songs")")
                        .lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func gradientForAlbum(_ name: String) -> [Color] {
        let palettes: [[Color]] = [
            [Color(red: 0.16, green: 0.52, blue: 0.96), Color(red: 0.12, green: 0.74, blue: 0.70)],
            [Color(red: 0.36, green: 0.34, blue: 0.92), Color(red: 0.18, green: 0.64, blue: 0.96)],
            [Color(red: 0.08, green: 0.64, blue: 0.66), Color(red: 0.24, green: 0.80, blue: 0.56)],
            [Color(red: 0.56, green: 0.28, blue: 0.88), Color(red: 0.92, green: 0.34, blue: 0.56)],
            [Color(red: 0.20, green: 0.42, blue: 0.84), Color(red: 0.48, green: 0.32, blue: 0.86)]
        ]
        let hash = abs(name.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) })
        return palettes[hash % palettes.count]
    }
}

private struct DeletedAlbumCard: View {
    let totalCount: Int
    let driveCount: Int

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.92, green: 0.26, blue: 0.32), Color(red: 0.96, green: 0.48, blue: 0.24)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: "trash.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )

            VStack(alignment: .leading, spacing: 3) {
                Text("Deleted")
                    .font(.headline)
                    .foregroundStyle(.primary)

                Text(subtitleText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
    }

    private var subtitleText: String {
        if totalCount == 0 {
            return "No deleted songs · Deleted tracks go here before being removed from Google Drive"
        }
        var parts = ["\(totalCount) \(totalCount == 1 ? "song" : "songs")"]
        if driveCount > 0 {
            parts.append("\(driveCount) on Google Drive")
        }
        return parts.joined(separator: " · ")
    }
}
