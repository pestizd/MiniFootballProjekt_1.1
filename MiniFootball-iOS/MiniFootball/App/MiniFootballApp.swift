import SwiftUI

@main
struct MiniFootballApp: App {
    @State private var settings = AppSettings()
    @State private var stats = StatsStore()
    @State private var router = GameRouter()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(stats)
                .environment(router)
                .preferredColorScheme(settings.appearance.colorScheme)
                .tint(settings.theme.palette.accent.color)
                .onAppear { applyFeedbackSettings() }
                .onChange(of: settings.soundOn) { applyFeedbackSettings() }
                .onChange(of: settings.hapticsOn) { applyFeedbackSettings() }
        }
    }

    private func applyFeedbackSettings() {
        SoundManager.shared.isEnabled = settings.soundOn
        Haptics.shared.isEnabled = settings.hapticsOn
    }
}

enum Destination: Hashable {
    case setup, customize, stats, settings
}

/// Navigation state shared by the menus and the match screen.
@MainActor
@Observable
final class GameRouter {
    var path: [Destination] = []
    var match: MatchController?

    func startMatch(settings: AppSettings, stats: StatsStore) {
        let setup = settings.setup
        guard match == nil else { return }
        let home = settings.homeTeam.withValidName(fallback: "Home")
        let away = settings.awayTeam.withValidName(fallback: "Away")
        let controller = MatchController(setup: setup, home: home, away: away,
                                         theme: settings.theme, ballStyle: settings.ballStyle, trailsOn: settings.trailsOn)
        controller.onFinished = { [weak stats] home, away, homeWon in
            stats?.log(setup: setup, homeScore: home, awayScore: away, homeWon: homeWon)
        }
        Haptics.shared.tick()
        match = controller
    }

    func endMatch(openSetup: Bool = false) {
        match = nil
        if openSetup && path.last != .setup { path = [.setup] }
    }
}

struct RootView: View {
    @Environment(GameRouter.self) private var router

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.path) {
            HomeView()
                .navigationDestination(for: Destination.self) { destination in
                    switch destination {
                    case .setup: MatchSetupView()
                    case .customize: CustomizeView()
                    case .stats: StatsView()
                    case .settings: SettingsView()
                    }
                }
        }
        .fullScreenCover(item: $router.match) { controller in
            GameView(controller: controller)
        }
        // Keep the hand-tuned layouts intact at the very largest text sizes.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}
