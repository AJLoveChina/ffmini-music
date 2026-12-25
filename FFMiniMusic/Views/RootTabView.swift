import SwiftUI

enum AppTab: Hashable {
    case library
    case albums
    case settings
}

private struct MiniPlayerHostActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var isMiniPlayerHostActive: Bool {
        get { self[MiniPlayerHostActiveKey.self] }
        set { self[MiniPlayerHostActiveKey.self] = newValue }
    }
}

struct RootTabView: View {
    @Environment(AudioPlayerService.self) private var player
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: AppTab = .library

    var body: some View {
        @Bindable var bindablePlayer = player

        TabView(selection: $selectedTab) {
            LibraryView()
                .environment(\.isMiniPlayerHostActive, selectedTab == .library)
                .tabItem {
                    Image(systemName: "music.note.list")
                        .accessibilityLabel("Library")
                }
                .tag(AppTab.library)

            AlbumsTabView()
                .environment(\.isMiniPlayerHostActive, selectedTab == .albums)
                .tabItem {
                    Image(systemName: "square.stack")
                        .accessibilityLabel("Albums")
                }
                .tag(AppTab.albums)

            SettingsView()
                .environment(\.isMiniPlayerHostActive, selectedTab == .settings)
                .tabItem {
                    Image(systemName: "gearshape")
                        .accessibilityLabel("Settings")
                }
                .tag(AppTab.settings)
        }
        .onChange(of: scenePhase) { _, newPhase in
            player.setAppInForeground(newPhase == .active)
        }
        .sheet(isPresented: $bindablePlayer.isPresentingNowPlaying) {
            NowPlayingView()
                .presentationDragIndicator(.visible)
        }
    }
}

struct WithMiniPlayerModifier: ViewModifier {
    @Environment(AudioPlayerService.self) private var player
    @Environment(\.isMiniPlayerHostActive) private var isHostActive

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if isHostActive && player.currentTrack != nil {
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
