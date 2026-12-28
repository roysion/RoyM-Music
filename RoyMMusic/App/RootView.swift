import SwiftUI
import Foundation

private struct TabActiveKey: EnvironmentKey {
    static var defaultValue: Bool { true }
}

extension EnvironmentValues {
    /// True for the tab RootView currently shows and false for the other
    /// mounted tabs. Visited tabs stay mounted to preserve their scroll and
    /// navigation state; components that animate or schedule work can read
    /// this to pause while off-screen.
    var isTabActive: Bool {
        get { self[TabActiveKey.self] }
        set { self[TabActiveKey.self] = newValue }
    }
}

struct RootView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var updates: UpdateManager
    @EnvironmentObject private var sourceHealth: SourceHealthCenter
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    /// Tabs are mounted on first visit and kept mounted afterwards so their
    /// scroll/navigation state survives switching. This avoids building three
    /// more full-screen feature trees (and their tasks) at launch.
    @State private var visitedTabs: Set<AppTab> = [.home]

    private var animationsDisabled: Bool {
        systemReduceMotion
            || ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations")
    }

    var body: some View {
        ZStack {
            AuroraBackground()

            ZStack {
                if visitedTabs.contains(.home) || app.selectedTab == .home {
                    HomeView()
                        .opacity(app.selectedTab == .home ? 1 : 0)
                        .allowsHitTesting(app.selectedTab == .home)
                        .accessibilityHidden(app.selectedTab != .home)
                        .zIndex(app.selectedTab == .home ? 1 : 0)
                        .environment(\.isTabActive, app.selectedTab == .home)
                }

                if visitedTabs.contains(.search) || app.selectedTab == .search {
                    SearchView()
                        .opacity(app.selectedTab == .search ? 1 : 0)
                        .allowsHitTesting(app.selectedTab == .search)
                        .accessibilityHidden(app.selectedTab != .search)
                        .zIndex(app.selectedTab == .search ? 1 : 0)
                        .environment(\.isTabActive, app.selectedTab == .search)
                }

                if visitedTabs.contains(.library) || app.selectedTab == .library {
                    LibraryView()
                        .opacity(app.selectedTab == .library ? 1 : 0)
                        .allowsHitTesting(app.selectedTab == .library)
                        .accessibilityHidden(app.selectedTab != .library)
                        .zIndex(app.selectedTab == .library ? 1 : 0)
                        .environment(\.isTabActive, app.selectedTab == .library)
                }

                if visitedTabs.contains(.sources) || app.selectedTab == .sources {
                    SourcesView()
                        .opacity(app.selectedTab == .sources ? 1 : 0)
                        .allowsHitTesting(app.selectedTab == .sources)
                        .accessibilityHidden(app.selectedTab != .sources)
                        .zIndex(app.selectedTab == .sources ? 1 : 0)
                        .environment(\.isTabActive, app.selectedTab == .sources)
                }
            }
            .onChange(of: app.selectedTab) { _, tab in
                if !visitedTabs.contains(tab) {
                    visitedTabs.insert(tab)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomDock
        }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if let update = updates.prompt {
                    UpdateCard(update: update)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let toast = app.toast {
                    ToastView(toast: toast)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(.top, 6)
            .animation(
                animationsDisabled ? nil : .spring(response: 0.4, dampingFraction: 0.86),
                value: app.toast
            )
            .animation(
                animationsDisabled ? nil : .spring(response: 0.45, dampingFraction: 0.85),
                value: updates.prompt?.id
            )
        }
        .sheet(isPresented: $app.isSettingsPresented) {
            SettingsView()
                .environmentObject(app)
                .environmentObject(app.settings)
                .environmentObject(app.registry)
                .environmentObject(app.library)
                .environmentObject(app.downloads)
                .environmentObject(app.player)
                .environmentObject(app.player.clock)
                .environmentObject(app.search)
                .environmentObject(app.lyrics)
                .environmentObject(app.updates)
                .environmentObject(app.sourceHealth)
        }
        .sheet(item: $app.playlistPickerTrack) { track in
            AddToPlaylistSheet(track: track)
                .environmentObject(app)
                .environmentObject(app.settings)
                .environmentObject(app.registry)
                .environmentObject(app.library)
                .environmentObject(app.downloads)
                .environmentObject(app.player)
                .environmentObject(app.player.clock)
                .environmentObject(app.search)
                .environmentObject(app.lyrics)
                .environmentObject(app.sourceHealth)
        }
        .fullScreenCover(isPresented: $app.isPlayerPresented) {
            NowPlayingView()
                .environmentObject(app)
                .environmentObject(app.settings)
                .environmentObject(app.registry)
                .environmentObject(app.library)
                .environmentObject(app.downloads)
                .environmentObject(app.player)
                .environmentObject(app.player.clock)
                .environmentObject(app.search)
                .environmentObject(app.lyrics)
                .environmentObject(app.sourceHealth)
                .preferredColorScheme(.dark)
        }
        .fullScreenCover(isPresented: onboardingBinding) {
            OnboardingView {
                settings.settings.onboardingCompleted = true
            }
            .environmentObject(settings)
        }
        .tint(settings.settings.accent.primary)
        .preferredColorScheme(settings.settings.appearance.colorScheme)
        .task {
            await registry.refreshHealth()
        }
        .task {
            await app.updates.checkForUpdate(force: true)
        }
        .task {
            await app.lxSources.start()
        }
        .task {
            await app.musicFreeSources.start()
        }
        .task {
            await app.downloads.backfillCoversIfNeeded()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                // Never auto-disable sources because a check was interrupted
                // by backgrounding the app.
                sourceHealth.cancel()
            }
            guard newPhase == .active else { return }
            Task {
                await updates.checkForUpdate()
                await registry.refreshHealth()
            }
        }
        .environmentObject(app.musicFreeSources)
    }

    /// First-run onboarding is driven directly by the persisted flag so that
    /// resetting all data (which sets `onboardingCompleted` back to false) shows
    /// it again. Dismissing the cover also marks it complete.
    ///
    /// UI tests pass `-uiTestsSkipOnboarding` so each smoke test starts on the
    /// home screen. The hook only overrides presentation; normal dismissal
    /// still marks the setting complete.
    private var onboardingBinding: Binding<Bool> {
        let skipForUITests = ProcessInfo.processInfo.arguments.contains("-uiTestsSkipOnboarding")
        return Binding(
            get: { !skipForUITests && !settings.settings.onboardingCompleted },
            set: { isPresented in
                guard !isPresented else { return }
                settings.settings.onboardingCompleted = true
            }
        )
    }

    private var bottomDock: some View {
        VStack(spacing: 8) {
            if player.currentTrack != nil {
                MiniPlayerView()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            GlassTabBar()
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .background {
            LinearGradient(
                colors: [
                    LXPalette.background.opacity(0),
                    LXPalette.background.opacity(0.78),
                    LXPalette.background
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        }
        .animation(
            animationsDisabled ? nil : .spring(response: 0.45, dampingFraction: 0.85),
            value: player.currentTrack?.id
        )
    }
}

struct GlassTabBar: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @ObservedObject private var lowPower = LowPowerModeMonitor.shared
    @Namespace private var namespace

    private var reduceMotion: Bool {
        MotionPolicy.reducesDecorativeMotion(
            systemReduceMotion: systemReduceMotion,
            lowPowerMode: lowPower.isEnabled
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases) { tab in
                let selected = app.selectedTab == tab
                Button {
                    guard !selected else { return }
                    Haptic.selection()
                    // Switch the content without a transaction animation: the
                    // tab bar below animates its own capsule instead of
                    // crossfading four full-screen views.
                    app.selectedTab = tab
                } label: {
                    VStack(spacing: 4) {
                        ZStack {
                            if selected {
                                Capsule()
                                    .fill(settings.settings.accent.gradient)
                                    .opacity(0.18)
                                    .frame(width: 44, height: 28)
                                    .matchedGeometryEffect(id: "tab-capsule", in: namespace)
                            }
                            Image(systemName: tab.iconName)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(selected ? settings.settings.accent.primary : LXPalette.textSecondary)
                                .frame(height: 28)
                        }
                        .frame(height: 28)

                        Text(tab.title)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(selected ? LXPalette.textPrimary : LXPalette.textTertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityIdentifier("bottom-tab-\(tab.rawValue)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 6)
        .background {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(LXPalette.card.opacity(0.28))
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
        }
        .shadow(color: Color.black.opacity(0.16), radius: 22, x: 0, y: 10)
        .animation(
            reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.82),
            value: app.selectedTab
        )
    }
}
