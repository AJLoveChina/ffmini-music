import MediaPlayer
import SwiftUI

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case local = "Local Files"
    case appleMusic = "Apple Music"
    case driveOffline = "Drive Offline"

    var id: String { rawValue }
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
        library.tracks.filter { track in
            let matchesFilter: Bool = switch selectedFilter {
            case .all: true
            case .local: track.source == .localFile
            case .appleMusic: track.source == .appleMusic
            case .driveOffline: track.source == .googleDrive
            }

            guard matchesFilter else { return false }

            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return true }
            return track.title.localizedCaseInsensitiveContains(query)
                || track.artist.localizedCaseInsensitiveContains(query)
                || track.album.localizedCaseInsensitiveContains(query)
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
                ToolbarItem(placement: .topBarTrailing) {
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
                            .frame(width: 36, height: 36)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("Import Music")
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

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("No Music Yet", systemImage: "music.note")
        } description: {
            Text("Import audio files (MP3, M4A, FLAC, WAV) from the Files app, add songs from your Apple Music library, or download tracks offline from Google Drive.")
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
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(LibraryFilter.allCases) { filter in
                            Button {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    selectedFilter = filter
                                }
                            } label: {
                                Text(filter.rawValue)
                                    .font(.subheadline.weight(.medium))
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 34)
                                    .background(
                                        selectedFilter == filter
                                            ? Color.accentColor
                                            : Color(.secondarySystemFill)
                                    )
                                    .foregroundStyle(selectedFilter == filter ? .white : .primary)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            if let importMessage = library.lastImportMessage {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(importMessage)
                            .font(.footnote)
                        Spacer()
                        Button {
                            library.lastImportMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss")
                    }
                }
            }

            if filteredTracks.isEmpty {
                Section {
                    ContentUnavailableView.search(text: searchText)
                        .listRowBackground(Color.clear)
                }
            } else {
                Section("\(filteredTracks.count) \(filteredTracks.count == 1 ? "Track" : "Tracks")") {
                    ForEach(filteredTracks) { track in
                        Button {
                            player.play(track: track, in: filteredTracks)
                        } label: {
                            TrackRowView(
                                track: track,
                                isCurrentTrack: player.currentTrack?.id == track.id,
                                isPlaying: player.isPlaying,
                                isLoading: player.isLoading && player.currentTrack?.id == track.id
                            )
                        }
                        .buttonStyle(.plain)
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
        }
        .listStyle(.insetGrouped)
        .overlay {
            if library.isImporting {
                ProgressView("Importing music...")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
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
