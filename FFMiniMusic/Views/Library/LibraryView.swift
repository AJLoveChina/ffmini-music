import MediaPlayer
import SwiftUI

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all = "All Music"
    case local = "Local Files"
    case appleMusic = "Apple Music"
    case driveOffline = "Drive Offline"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .all: return "music.note.list"
        case .local: return "folder.fill"
        case .appleMusic: return "music.note"
        case .driveOffline: return "externaldrive.fill.badge.icloud"
        }
    }
}

struct LibraryView: View {
    @Environment(LocalMusicLibraryService.self) private var library
    @Environment(AudioPlayerService.self) private var player

    @State private var selectedFilter: LibraryFilter = .all
    @State private var searchText = ""
    @State private var isShowingFileImporter = false
    @State private var isShowingAppleMusicPicker = false
    @State private var alertMessage: String?

    private var filteredTracks: [Track] {
        tracks(for: selectedFilter).filter { track in
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return true }
            return track.title.localizedCaseInsensitiveContains(query)
                || track.artist.localizedCaseInsensitiveContains(query)
                || track.album.localizedCaseInsensitiveContains(query)
        }
    }

    private var totalFilteredDuration: TimeInterval {
        filteredTracks.reduce(0) { $0 + max(0, $1.duration) }
    }

    private func tracks(for filter: LibraryFilter) -> [Track] {
        switch filter {
        case .all:
            return library.tracks
        case .local:
            return library.tracks.filter { $0.source == .localFile }
        case .appleMusic:
            return library.tracks.filter { $0.source == .appleMusic }
        case .driveOffline:
            return library.tracks.filter { $0.source == .googleDrive }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if library.tracks.isEmpty {
                    emptyStateView
                } else {
                    trackListView
                }
            }
            .navigationTitle("Library")
            .searchable(text: $searchText, prompt: "Search songs, artists, albums")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    filterDropdownMenu
                }

                ToolbarItem(placement: .topBarTrailing) {
                    importMenu
                }
            }
            .fileImporter(
                isPresented: $isShowingFileImporter,
                allowedContentTypes: LocalMusicLibraryService.supportedDocumentTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    Task {
                        _ = await library.importFiles(from: urls)
                    }
                case .failure(let error):
                    alertMessage = error.localizedDescription
                }
            }
            .sheet(isPresented: $isShowingAppleMusicPicker) {
                AppleMusicPickerView { items in
                    Task {
                        _ = await library.importAppleMusicItems(items)
                    }
                }
            }
            .alert("Import Notice", isPresented: Binding(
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

    private var filterDropdownMenu: some View {
        Menu {
            ForEach(LibraryFilter.allCases) { filter in
                let count = tracks(for: filter).count
                Button {
                    withAnimation(.snappy) {
                        selectedFilter = filter
                    }
                } label: {
                    HStack {
                        Label("\(filter.rawValue) (\(count))", systemImage: filter.systemImage)
                        if selectedFilter == filter {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Image(
                systemName: selectedFilter == .all
                    ? "line.3.horizontal.decrease.circle"
                    : "line.3.horizontal.decrease.circle.fill"
            )
            .font(.system(size: 22, weight: .semibold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(selectedFilter == .all ? Color.primary : Color.accentColor)
            .frame(width: 36, height: 36)
            .contentShape(Circle())
        }
        .accessibilityLabel("Filter Library")
        .accessibilityValue(selectedFilter.rawValue)
    }

    private var importMenu: some View {
        Menu {
            Button {
                isShowingFileImporter = true
            } label: {
                Label("Import from Files App", systemImage: "folder.badge.plus")
            }

            Button {
                Task { await openAppleMusicPicker() }
            } label: {
                Label("Pick from Apple Music", systemImage: "music.note.list")
            }

            Button {
                Task { await scanAppleMusicLibrary() }
            } label: {
                Label("Scan Apple Music Library", systemImage: "arrow.triangle.2.circlepath")
            }
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.system(size: 22, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .accessibilityLabel("Import Music")
    }

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("No Music Yet", systemImage: "music.note")
        } description: {
            Text("Import audio files (MP3, M4A, FLAC, WAV) from the Files app, add songs from your Apple Music library, or download tracks offline from your Google Drive albums.")
        } actions: {
            VStack(spacing: 12) {
                Button {
                    isShowingFileImporter = true
                } label: {
                    Label("Import from Files App", systemImage: "folder.badge.plus")
                        .font(.body.weight(.semibold))
                        .frame(width: 240, height: 28)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .controlSize(.large)

                Button {
                    Task { await openAppleMusicPicker() }
                } label: {
                    Label("Pick from Apple Music", systemImage: "music.note.list")
                        .font(.body.weight(.semibold))
                        .frame(width: 240, height: 28)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .controlSize(.large)
            }
            .padding(.top, 4)
        }
    }

    private var trackListView: some View {
        List {
            if let importMessage = library.lastImportMessage {
                importBanner(message: importMessage)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if selectedFilter != .all {
                activeFilterBanner
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if !filteredTracks.isEmpty {
                quickActionsHeader
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 10, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if filteredTracks.isEmpty {
                Group {
                    if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView.search(text: searchText)
                    } else {
                        ContentUnavailableView {
                            Label("No \(selectedFilter.rawValue)", systemImage: selectedFilter.systemImage)
                        } description: {
                            Text("There are no tracks matching this filter yet.")
                        } actions: {
                            Button("Show All Music") {
                                withAnimation(.snappy) {
                                    selectedFilter = .all
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .padding(.vertical, 32)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } else {
                ForEach(filteredTracks) { track in
                    Button {
                        player.play(track: track, in: filteredTracks)
                    } label: {
                        TrackRowView(
                            track: track,
                            isCurrentTrack: player.currentTrack?.id == track.id,
                            isPlaying: player.isPlaying,
                            isLoading: player.isLoading && player.currentTrack?.id == track.id,
                            onDelete: {
                                library.removeTrack(track)
                            }
                        )
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 2, leading: 10, bottom: 2, trailing: 10))
                    .listRowSeparatorTint(Color.primary.opacity(0.08))
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 76 }
                    .listRowBackground(Color.clear)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            library.removeTrack(track)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(.systemBackground))
        .overlay {
            if library.isImporting {
                ProgressView("Importing music...")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
            }
        }
    }

    private var activeFilterBanner: some View {
        HStack(spacing: 8) {
            Label(selectedFilter.rawValue, systemImage: selectedFilter.systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)

            Spacer()

            Button {
                withAnimation(.snappy) {
                    selectedFilter = .all
                }
            } label: {
                HStack(spacing: 4) {
                    Text("Clear")
                        .font(.caption.weight(.medium))
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var quickActionsHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    player.playAll(filteredTracks, shuffled: false)
                } label: {
                    Label("Play", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button {
                    player.playAll(filteredTracks, shuffled: true)
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }

            HStack {
                Text("\(filteredTracks.count) \(filteredTracks.count == 1 ? "Song" : "Songs")")
                if totalFilteredDuration > 0 {
                    Text("·")
                    Text(Track.formatTime(totalFilteredDuration))
                        .monospacedDigit()
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 2)
        }
    }

    private func importBanner(message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.primary)
            Spacer()
            Button {
                withAnimation {
                    library.lastImportMessage = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func openAppleMusicPicker() async {
        let status = await library.requestAppleMusicAuthorization()
        if status == .authorized {
            isShowingAppleMusicPicker = true
        } else {
            alertMessage = LocalMusicLibraryService.LibraryError.appleMusicPermissionDenied.localizedDescription
        }
    }

    private func scanAppleMusicLibrary() async {
        do {
            _ = try await library.scanAppleMusicLibrary()
        } catch {
            alertMessage = error.localizedDescription
        }
    }
}
