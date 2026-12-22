import SwiftUI

struct RootTabView: View {
    @Environment(AudioPlayerService.self) private var player

    var body: some View {
        @Bindable var bindablePlayer = player

        TabView {
            LibraryView()
                .tabItem {
                    Label("Library", systemImage: "music.note.list")
                }

            GoogleDriveTabView()
                .tabItem {
                    Label("Google Drive", systemImage: "externaldrive.fill.badge.icloud")
                }

            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gearshape")
                }
        }
        .sheet(isPresented: $bindablePlayer.isPresentingNowPlaying) {
            NowPlayingView()
                .presentationDragIndicator(.visible)
        }
    }
}

struct WithMiniPlayerModifier: ViewModifier {
    @Environment(AudioPlayerService.self) private var player

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if player.currentTrack != nil {
                MiniPlayerBar()
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
        }
    }
}

extension View {
    func withMiniPlayer() -> some View {
        modifier(WithMiniPlayerModifier())
    }
}
