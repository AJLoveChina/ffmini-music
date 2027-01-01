import SwiftUI

enum AppTab: Hashable {
    case library
    case settings

    var showsMiniPlayer: Bool {
        self == .library
    }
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
    @Environment(MusicShareService.self) private var shareService
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: AppTab = .library

    var body: some View {
        @Bindable var bindablePlayer = player
        @Bindable var bindableShare = shareService

        TabView(selection: $selectedTab) {
            LibraryView()
                .environment(\.isMiniPlayerHostActive, selectedTab.showsMiniPlayer)
                .tabItem {
                    Image(systemName: "music.note.list")
                        .accessibilityLabel("Library")
                }
                .tag(AppTab.library)

            SettingsView()
                .environment(\.isMiniPlayerHostActive, false)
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
        .sheet(item: $bindableShare.incomingShare) { request in
            IncomingShareSheetView(hashId: request.hashId)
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

    func ambientHeaderBackground(
        tintColor: Color = AmbientHeaderBackground.defaultDarkTintColor,
        showsTopGlow: Bool = true
    ) -> some View {
        modifier(AmbientHeaderBackgroundModifier(tintColor: tintColor, showsTopGlow: showsTopGlow))
    }
}

struct AmbientHeaderBackground: View {
    static let defaultDarkTintColor = Color(white: 0.16)
    static let darkBaseColor = Color(white: 0.06)
    static let gradientTransitionStop: CGFloat = 0.32
    static let topGlowOpacity: Double = 0.06

    let tintColor: Color
    var showsTopGlow: Bool = true

    @Environment(\.colorScheme) private var colorScheme

    init(
        tintColor: Color = AmbientHeaderBackground.defaultDarkTintColor,
        showsTopGlow: Bool = true
    ) {
        self.tintColor = tintColor
        self.showsTopGlow = showsTopGlow
    }

    var body: some View {
        ZStack {
            if colorScheme == .dark {
                LinearGradient(
                    stops: [
                        .init(color: tintColor, location: 0.0),
                        .init(color: Self.darkBaseColor, location: Self.gradientTransitionStop),
                        .init(color: Self.darkBaseColor, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                if showsTopGlow {
                    GeometryReader { proxy in
                        RadialGradient(
                            colors: [
                                Color.white.opacity(Self.topGlowOpacity),
                                Color.clear
                            ],
                            center: .top,
                            startRadius: 0,
                            endRadius: max(proxy.size.width, 320) * 0.85
                        )
                    }
                    .allowsHitTesting(false)
                }
            } else {
                LinearGradient(
                    stops: [
                        .init(color: Color(.secondarySystemBackground), location: 0.0),
                        .init(color: Color(.systemBackground), location: Self.gradientTransitionStop),
                        .init(color: Color(.systemBackground), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .ignoresSafeArea()
    }
}

struct AmbientHeaderBackgroundModifier: ViewModifier {
    let tintColor: Color
    let showsTopGlow: Bool

    func body(content: Content) -> some View {
        ZStack {
            AmbientHeaderBackground(tintColor: tintColor, showsTopGlow: showsTopGlow)
            content
        }
        .toolbarBackground(.hidden, for: .navigationBar)
    }
}
