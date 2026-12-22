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
                    .blur(radius: homeRevealed || !Graphics.menu.menuBlur ? 0 : 12)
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
                .onAppear {
                    // Graphics: read the crash sentinel, then start building the Metal
                    // chain in the background so the first HIGH match finds it ready.
                    Graphics.bootstrap()
                    if settings.graphics == .high { PostFX.shared.prewarm() }
                    #if DEBUG
                    if QA.flag("-qaTextureHashes") { TextureFactory.debugPrintHashes() }
                    // `-qaNetSelfTest` is a launch check; without this it would only run once the
                    // Nearby lobby creates its channel.
                    NetSelfTest.runIfRequested()
                    CentreLineFoulsSelfTest.runIfRequested()
                    #endif
                    applyFeedbackSettings()
                }
                .onChange(of: settings.graphics) {
                    if settings.graphics == .high { PostFX.shared.prewarm() }
                }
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
        guard match == nil else { return }
        var chosen = settings.setup
        #if DEBUG
        // `-qaFoulDemo` shows the centre-line foul, which only exists with two players on one phone.
        if QA.foulDemoSide != nil { chosen.opponent = .local }
        #endif
        let setup = chosen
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
                                         theme: theme, ballStyle: ball, trailsOn: settings.trailsOn,
                                         centreLineFouls: settings.centreLineFouls,
                                         goalCamping: settings.goalCamping)
        controller.onFinished = { [weak stats] home, away, homeWon in
            stats?.log(setup: setup, homeScore: home, awayScore: away, homeWon: homeWon)
        }
        Haptics.shared.tick()
        match = controller
    }

    /// Starts a match with a phone found in the Nearby lobby.
    func startNearbyMatch(_ start: NetStart, link: NearbyService, settings: AppSettings, stats: StatsStore) {
        guard match == nil else { return }
        var setup = start.setup
        setup.opponent = .local
        let host = link.isHost
        let controller = MatchController(setup: setup,
                                         home: host ? start.hostTeam : start.guestTeam,
                                         away: host ? start.guestTeam : start.hostTeam,
                                         theme: start.theme, ballStyle: start.ball, trailsOn: settings.trailsOn,
                                         goalCamping: settings.goalCamping)
        controller.attach(link: link, role: host ? .host : .guest)
        controller.onFinished = { [weak stats] home, away, homeWon in
            stats?.log(setup: setup, homeScore: home, awayScore: away, homeWon: homeWon)
        }
        Haptics.shared.tick()
        match = controller
    }

    func endMatch(openSetup: Bool = false) {
        match?.leave()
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
/// simulator): `-qaNoSplash`, `-qaScreen customize|settings|stats|setup|paywall`
/// (with `-qaTab pitch|ball` for Customize).
enum QA {
    static var skipSplash: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-qaNoSplash")
        #else
        false
        #endif
    }

    static func flag(_ name: String) -> Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains(name)
        #else
        false
        #endif
    }
    /// Opens the Nearby lobby at launch.
    static var openNearby: Bool { flag("-qaNearby") }
    /// Lobby invites the first player found and accepts invitations.
    static var nearbyAuto: Bool { flag("-qaNearbyAuto") }
    /// Both nearby players are driven by the CPU (end-to-end test). With `-qaMatch` (a CPU match),
    /// a second bot plays the player's paddle, so the match runs by itself.
    static var bots: Bool { flag("-qaBots") }
    /// `-qaFoulDemo [top]`: `-qaMatch` starts a two-player match in which this side's finger crosses
    /// the centre line by itself and stays there (bottom unless `top` follows), to show the foul.
    /// With "Centre line fouls" switched off nothing happens, as in a real match.
    static var foulDemoSide: Side? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-qaFoulDemo") else { return nil }
        return i + 1 < args.count && args[i + 1] == "top" ? .top : .bottom
        #else
        nil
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
