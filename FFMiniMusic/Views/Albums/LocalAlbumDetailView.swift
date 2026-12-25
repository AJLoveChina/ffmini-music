import SwiftUI

struct LocalAlbumDetailView: View {
    let albumID: String

    @Environment(LocalMusicLibraryService.self) private var library
    @Environment(AudioPlayerService.self) private var player

    private var album: LocalAlbum? {
        LocalAlbum.grouped(from: library.tracks).first { $0.id == albumID }
    }

    var body: some View {
        Group {
            if let album {
                List {
                    albumHeader(for: album)
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    ForEach(album.tracks) { track in
                        Button {
                            player.play(track: track, in: album.tracks)
                        } label: {
                            TrackRowView(
                                track: track,
                                isCurrentTrack: player.currentTrack?.id == track.id,
                                isPlaying: player.isPlaying,
                                isLoading: player.isLoading && player.currentTrack?.id == track.id,
                                showAlbumInSubtitle: false,
                                deleteLabel: "Delete",
                                onDelete: {
                                    moveTrackToDeleted(track)
                                }
                            )
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 1, leading: 10, bottom: 1, trailing: 10))
                        .listRowSeparatorTint(Color.primary.opacity(0.08))
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 44 }
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                moveTrackToDeleted(track)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(Color(.systemBackground))
                .navigationTitle(album.name)
                .navigationBarTitleDisplayMode(.inline)
            } else {
                ContentUnavailableView(
                    "Album Empty",
                    systemImage: "music.note",
                    description: Text("All tracks in this album have been removed.")
                )
            }
        }
        .withMiniPlayer()
    }

    private func albumHeader(for album: LocalAlbum) -> some View {
        VStack(spacing: 16) {
            ArtworkThumbnailView(
                artworkURL: album.artworkURL,
                source: album.primarySource,
                size: 184,
                cornerRadius: 18
            )
            .shadow(color: .black.opacity(0.18), radius: 16, y: 8)

            VStack(spacing: 4) {
                Text(album.name)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)

                Text(album.artist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    Label("Local Phone", systemImage: "iphone")
                    Text("·")
                    Text("\(album.tracks.count) \(album.tracks.count == 1 ? "Song" : "Songs")")
                    if album.totalDuration > 0 {
                        Text("·")
                        Text(album.formattedDuration)
                            .monospacedDigit()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            }

            HStack(spacing: 12) {
                Button {
                    player.playAll(album.tracks, shuffled: false)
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
                    player.playAll(album.tracks, shuffled: true)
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
        }
        .frame(maxWidth: .infinity)
    }

    private func moveTrackToDeleted(_ track: Track) {
        withAnimation(.snappy) {
            library.moveToDeleted(track)
        }
        player.removeTrackFromQueue(id: track.id)
    }
}
