import SwiftUI

@main
struct MiniFootballApp: App {
    @State private var settings = AppSettings()
    @State private var stats = StatsStore()
    @State private var router = GameRouter()
    @State private var premium = PremiumStore()
    @State private var showSplash = !QA.skipSplash
    @State private var homeRevealed = QA.skipSplash

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView()
                    // The home screen settles into place as the splash opens.
                    .scaleEffect(homeRevealed ? 1 : 1.12)
                    .blur(radius: homeRevealed ? 0 : 12)
                    .opacity(homeRevealed ? 1 : 0.4)
                if showSplash {
                    SplashView(onReveal: {
                        withAnimation(.spring(response: 0.8, dampingFraction: 0.85)) { homeRevealed = true }
                    }, onFinished: {
                        showSplash = false
                    })
                    .zIndex(1)
                }
            }
                .environment(settings)
                .environment(stats)
                .environment(router)
                .environment(premium)
                .preferredColorScheme(settings.appearance.colorScheme)
                .tint(settings.theme.palette.accent.color)
                .onAppear { applyFeedbackSettings() }
                .onChange(of: settings.soundOn) { applyFeedbackSettings() }
                .onChange(of: settings.hapticsOn) { applyFeedbackSettings() }
                .onAppear {
                    router.premium = premium
                    QA.apply(router: router)
                }
        }
    }

    private func applyFeedbackSettings() {
        SoundManager.shared.isEnabled = settings.soundOn
        Haptics.shared.isEnabled = settings.hapticsOn
    }
}

enum Destination: Hashable {
    case setup, customize, stats, settings, terms, privacy
}

/// Navigation state shared by the menus and the match screen.
@MainActor
@Observable
final class GameRouter {
    var path: [Destination] = []
    var match: MatchController?
    var showPaywall = false
    @ObservationIgnored weak var premium: PremiumStore?

    func startMatch(settings: AppSettings, stats: StatsStore) {
        let setup = settings.setup
        guard match == nil else { return }
        var home = settings.homeTeam.withValidName(fallback: "Home")
        var away = settings.awayTeam.withValidName(fallback: "Away")
        var theme = settings.theme
        var ball = settings.ballStyle
        // Premium-only picks (e.g. synced from another device) fall back to free ones.
        if premium?.isUnlocked != true {
            home = home.asFree(fallback: TeamStyle.freePresets[0])
            away = away.asFree(fallback: TeamStyle.freePresets[1])
            if !theme.isFree { theme = .stadium }
            if !ball.isFree { ball = .classic }
        }
        let controller = MatchController(setup: setup, home: home, away: away,
                                         theme: theme, ballStyle: ball, trailsOn: settings.trailsOn)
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
                    case .terms: LegalView(document: .terms)
                    case .privacy: LegalView(document: .privacy)
                    }
                }
        }
        .sheet(isPresented: $router.showPaywall) { PaywallView() }
        .fullScreenCover(item: $router.match) { controller in
            GameView(controller: controller)
        }
        // Keep the hand-tuned layouts intact at the very largest text sizes.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// Debug-only launch arguments for checking screens quickly (e.g. in the
/// simulator): `-qaNoSplash`, `-qaScreen customize|settings|stats|setup|paywall`.
enum QA {
    static var skipSplash: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-qaNoSplash")
        #else
        false
        #endif
    }

    @MainActor
    static func apply(router: GameRouter) {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-qaScreen"), i + 1 < args.count else { return }
        switch args[i + 1] {
        case "customize": router.path = [.customize]
        case "settings": router.path = [.settings]
        case "stats": router.path = [.stats]
        case "setup": router.path = [.setup]
        case "paywall": router.showPaywall = true
        default: break
        }
        #endif
    }
}
