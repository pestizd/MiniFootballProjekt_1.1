import SpriteKit
import SwiftUI

struct GameView: View {
    let controller: MatchController
    @State private var scene: GameScene
    @Environment(GameRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.scenePhase) private var scenePhase

    init(controller: MatchController) {
        self.controller = controller
        // Note: SwiftUI may call this init more than once; only the first
        // scene is kept by @State, so don't touch the scene here.
        _scene = State(initialValue: GameScene(controller: controller))
        _insets = State(initialValue: WindowInsets.current)
    }

    /// Safe-area insets shared by the HUD and the scene so their pitch layouts match.
    @State private var insets: EdgeInsets

    var body: some View {
        ZStack {
            // The outer reader respects the safe area so it can report the live
            // insets (rotation, iPad window resizing, status bar changes); the
            // inner one covers the whole screen.
            GeometryReader { outer in
                GeometryReader { geo in
                    ZStack {
                        // Stop rendering behind the pause menu; keep running once the
                        // match is finished so the final-whistle confetti plays out.
                        SpriteView(scene: scene, isPaused: controller.isPaused && !controller.isFinished,
                                   preferredFramesPerSecond: 120, options: [.ignoresSiblingOrder])
                            .accessibilityLabel("Pitch")
                        MatchHUD(controller: controller, safeInsets: insets, fullSize: geo.size)
                    }
                }
                .ignoresSafeArea()
                .onAppear { updateInsets(outer.safeAreaInsets) }
                .onChange(of: outer.safeAreaInsets) { _, newValue in updateInsets(newValue) }
            }

            if controller.isPaused && !controller.isFinished {
                PauseOverlay(controller: controller) { router.endMatch() }
                    .transition(.opacity.combined(with: .scale(scale: 1.05)))
            }
            if controller.isFinished {
                ResultOverlay(controller: controller,
                              onMenu: { router.endMatch() },
                              onSetup: { router.endMatch(openSetup: true) })
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: controller.isPaused)
        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: controller.isFinished)
        // The pitch is always dark-framed: keep glass and text tuned for it.
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active && !controller.isFinished { controller.isPaused = true }
        }
    }

    private func updateInsets(_ reported: EdgeInsets) {
        // SwiftUI can report all-zero insets on the very first pass; the
        // window's own insets are the better guess until real values arrive.
        let resolved = reported == EdgeInsets() ? WindowInsets.current : reported
        if resolved != insets { insets = resolved }
        let ui = UIEdgeInsets(resolved)
        if scene.safeInsets != ui { scene.safeInsets = ui }
    }
}

/// Safe-area insets of the key window. Read directly from UIKit so the pitch
/// layout matches between SwiftUI (HUD) and SpriteKit (scene).
@MainActor
enum WindowInsets {
    static var current: EdgeInsets {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        let i = (windows.first(where: \.isKeyWindow) ?? windows.first)?.safeAreaInsets ?? .zero
        return EdgeInsets(top: i.top, leading: i.left, bottom: i.bottom, trailing: i.right)
    }
}

extension UIEdgeInsets {
    init(_ insets: EdgeInsets) {
        self.init(top: insets.top, left: insets.leading, bottom: insets.bottom, right: insets.trailing)
    }
}

// MARK: - HUD

/// Mirror of `GameScene.layoutIfNeeded()`'s pitch margins (Game/GameScene.swift).
/// Keep these in sync with the scene: the HUD centres itself on the halfway line.
enum PitchLayout {
    static let sideMargin: CGFloat = 14
    static func topMargin(safeTop: CGFloat) -> CGFloat { max(safeTop, 10) + 30 }
    static func bottomMargin(safeBottom: CGFloat) -> CGFloat { max(safeBottom, 10) + 30 }
}

/// Scoreboard, clock, countdown and goal banners drawn over the pitch.
/// Positions mirror `GameScene`'s pitch layout so the HUD sits on the halfway line.
struct MatchHUD: View {
    let controller: MatchController
    let safeInsets: EdgeInsets
    let fullSize: CGSize

    private var fieldTop: CGFloat { PitchLayout.topMargin(safeTop: safeInsets.top) }
    private var fieldBottom: CGFloat { fullSize.height - PitchLayout.bottomMargin(safeBottom: safeInsets.bottom) }
    private var midY: CGFloat { (fieldTop + fieldBottom) / 2 }
    private var isTwoPlayer: Bool { !controller.isVersusCPU }

    var body: some View {
        ZStack {
            // Pause button on the halfway line, reachable by both players.
            Button {
                controller.isPaused = true
                Haptics.shared.tick()
            } label: {
                Image(systemName: "pause.fill")
            }
            .buttonStyle(.glassIcon(size: 44))
            .accessibilityLabel("Pause")
            .position(x: PitchLayout.sideMargin + 26, y: midY)
            .opacity(controller.isFinished ? 0 : 1)
            .disabled(controller.isFinished)

            scoreboard
                .position(x: fullSize.width - PitchLayout.sideMargin - 30, y: midY)
                .allowsHitTesting(false)

            if let seconds = controller.clockSeconds {
                clock(seconds)
                    .position(x: fullSize.width / 2, y: midY)
                    .allowsHitTesting(false)
            }

            if let countdown = controller.countdown {
                countdownView(countdown)
                    .position(x: fullSize.width / 2, y: midY)
                    .allowsHitTesting(false)
            }

            bannerLayer
                .allowsHitTesting(false)
        }
        .frame(width: fullSize.width, height: fullSize.height)
        // Model changes come from the game loop, outside `withAnimation`, so
        // the countdown and banner transitions need explicit animations.
        .animation(.spring(response: 0.35, dampingFraction: 0.6), value: controller.countdown)
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: controller.banner)
        .foregroundStyle(.white)
    }

    private var scoreboard: some View {
        VStack(spacing: 6) {
            scoreText(controller.awayScore, team: controller.away)
                .rotationEffect(.degrees(isTwoPlayer ? 180 : 0))
            Capsule().fill(.white.opacity(0.35)).frame(width: 22, height: 2)
            scoreText(controller.homeScore, team: controller.home)
        }
        .padding(.vertical, 12)
        .frame(width: 58)
        .liquidGlass(in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Score")
        .accessibilityValue("\(controller.displayName(.bottom)) \(controller.homeScore), \(controller.displayName(.top)) \(controller.awayScore)")
    }

    private func scoreText(_ value: Int, team: TeamStyle) -> some View {
        VStack(spacing: 2) {
            Circle().fill(team.primary.color).frame(width: 8, height: 8)
                .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 1))
            Text("\(value)")
                .font(.system(size: 28, weight: .black, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(value)))
                .animation(.spring(response: 0.4, dampingFraction: 0.6), value: value)
        }
    }

    private func clock(_ seconds: Int) -> some View {
        let urgent = seconds <= 10 && !controller.isGoldenGoal
        return Group {
            if controller.isGoldenGoal {
                Label("Golden goal", systemImage: "crown.fill")
            } else {
                Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                    .monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
            }
        }
        .font(.system(size: 17, weight: .heavy, design: .rounded))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .liquidGlass(tint: urgent ? Color.red.opacity(0.6) : (controller.isGoldenGoal ? Color.yellow.opacity(0.5) : nil))
        .scaleEffect(urgent ? 1.1 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: seconds)
        .opacity(controller.countdown == nil ? 1 : 0)
    }

    private func countdownView(_ value: Int) -> some View {
        Text(value == 0 ? "GO!" : "\(value)")
            .font(.system(size: value == 0 ? 54 : 72, weight: .black, design: .rounded))
            .frame(width: 140, height: 140)
            .liquidGlass(in: Circle(), tint: controller.home.primary.color.opacity(0.35))
            .id(value)
            .transition(.scale(scale: 1.6).combined(with: .opacity))
            .animation(.spring(response: 0.35, dampingFraction: 0.6), value: value)
    }

    @ViewBuilder
    private var bannerLayer: some View {
        switch controller.banner {
        case .none:
            EmptyView()
        case .goal(let scorer):
            let team = controller.team(scorer)
            let title = controller.isVersusCPU ? (scorer == .bottom ? "GOAL!" : "CPU scores") : "GOAL!"
            ZStack {
                GoalBanner(title: title, subtitle: controller.displayName(scorer), team: team)
                    .position(x: fullSize.width / 2, y: (midY + fieldBottom) / 2)
                if isTwoPlayer {
                    GoalBanner(title: title, subtitle: controller.displayName(scorer), team: team)
                        .rotationEffect(.degrees(180))
                        .position(x: fullSize.width / 2, y: (midY + fieldTop) / 2)
                }
            }
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        case .goldenGoal:
            ZStack {
                GoalBanner(title: "Golden Goal", subtitle: "Next goal wins", team: nil)
                    .position(x: fullSize.width / 2, y: (midY + fieldBottom) / 2)
                if isTwoPlayer {
                    GoalBanner(title: "Golden Goal", subtitle: "Next goal wins", team: nil)
                        .rotationEffect(.degrees(180))
                        .position(x: fullSize.width / 2, y: (midY + fieldTop) / 2)
                }
            }
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }
}

struct GoalBanner: View {
    let title: String
    let subtitle: String
    let team: TeamStyle?

    var body: some View {
        HStack(spacing: 14) {
            if let team {
                PaddleView(team: team, size: 44)
            } else {
                Image(systemName: "crown.fill").font(.title).foregroundStyle(.yellow)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: 32, weight: .black, design: .rounded))
                Text(subtitle)
                    .font(.subheadline.weight(.semibold))
                    .opacity(0.85)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .liquidGlass(tint: (team?.primary.color ?? .yellow).opacity(0.55))
        .shadow(color: (team?.primary.color ?? .yellow).opacity(0.5), radius: 20)
    }
}

// MARK: - Pause

struct PauseOverlay: View {
    let controller: MatchController
    let onQuit: () -> Void
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        ZStack {
            Rectangle().fill(.black.opacity(0.35)).ignoresSafeArea()
                .onTapGesture { resume() }

            GlassGroup(spacing: 14) {
                VStack(spacing: 18) {
                    VStack(spacing: 4) {
                        Text("Paused")
                            .font(.system(size: 36, weight: .black, design: .rounded))
                        Text(controller.setup.summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 18) {
                        teamScore(controller.home, controller.homeScore, name: controller.displayName(.bottom))
                        Text("–").font(.title.weight(.heavy)).foregroundStyle(.secondary)
                        teamScore(controller.away, controller.awayScore, name: controller.displayName(.top))
                    }

                    HStack(spacing: 12) {
                        Toggle(isOn: $settings.soundOn) { Image(systemName: settings.soundOn ? "speaker.wave.2.fill" : "speaker.slash.fill") }
                            .toggleStyle(.button)
                            .buttonStyle(.liquid(compact: true))
                            .accessibilityLabel("Sound effects")
                        Toggle(isOn: $settings.hapticsOn) {
                            Image(systemName: "iphone.radiowaves.left.and.right")
                                .opacity(settings.hapticsOn ? 1 : 0.4)
                        }
                        .toggleStyle(.button)
                        .buttonStyle(.liquid(compact: true))
                        .accessibilityLabel("Haptics")
                    }

                    VStack(spacing: 10) {
                        Button { resume() } label: { Label("Resume", systemImage: "play.fill") }
                            .buttonStyle(.liquid(tint: controller.home.primary.color, prominent: true))
                        Button { controller.rematch() } label: { Label("Restart", systemImage: "arrow.clockwise") }
                            .buttonStyle(.liquid)
                        Button(role: .destructive) { onQuit() } label: { Label("Quit to Menu", systemImage: "house.fill") }
                            .buttonStyle(.liquid)
                    }
                }
                .padding(24)
                .frame(maxWidth: 340)
                .liquidGlass(in: RoundedRectangle(cornerRadius: 36, style: .continuous))
            }
            .padding(24)
        }
    }

    private func resume() {
        controller.isPaused = false
        Haptics.shared.tick()
    }

    private func teamScore(_ team: TeamStyle, _ score: Int, name: String) -> some View {
        VStack(spacing: 6) {
            PaddleView(team: team, size: 44)
            Text("\(score)").font(.system(size: 34, weight: .heavy, design: .rounded)).monospacedDigit()
            Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 100)
        }
    }
}

// MARK: - Results

struct ResultOverlay: View {
    let controller: MatchController
    let onMenu: () -> Void
    let onSetup: () -> Void
    @State private var pop = false

    private var winner: Side { controller.winner ?? .bottom }
    private var winnerTeam: TeamStyle { controller.team(winner) }

    private var headline: String {
        if controller.isVersusCPU { return winner == .bottom ? "You Win!" : "CPU Wins" }
        return "\(controller.displayName(winner)) Wins!"
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(LinearGradient(colors: [winnerTeam.primary.color.opacity(0.45), .black.opacity(0.55)],
                                     startPoint: winner == .top ? .top : .bottom, endPoint: winner == .top ? .bottom : .top))
                .ignoresSafeArea()

            VStack {
                if !controller.isVersusCPU {
                    // The player at the top end gets their own, upside-down verdict.
                    Text(winner == .top ? "You win!" : "Unlucky!")
                        .font(.system(size: 30, weight: .black, design: .rounded))
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                        .liquidGlass(tint: winner == .top ? winnerTeam.primary.color.opacity(0.5) : nil)
                        .rotationEffect(.degrees(180))
                        .padding(.top, 40)
                }
                Spacer()
                card
                Spacer()
            }
            .padding(24)
        }
        .foregroundStyle(.white)
        .onAppear { withAnimation(.spring(response: 0.6, dampingFraction: 0.55).delay(0.1)) { pop = true } }
    }

    private var card: some View {
        GlassGroup(spacing: 14) {
            VStack(spacing: 20) {
                VStack(spacing: 6) {
                    Image(systemName: winner == .bottom || !controller.isVersusCPU ? "trophy.fill" : "xmark.shield.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(winner == .bottom || !controller.isVersusCPU ? Color.yellow : Color.white.opacity(0.8))
                        .symbolEffect(.bounce, value: pop)
                        .scaleEffect(pop ? 1 : 0.3)
                    Text(headline)
                        .font(.system(size: 40, weight: .black, design: .rounded))
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.6)
                        .lineLimit(2)
                }

                HStack(spacing: 22) {
                    finalScore(.bottom, controller.homeScore)
                    Text("–").font(.largeTitle.weight(.heavy)).opacity(0.6)
                    finalScore(.top, controller.awayScore)
                }

                if controller.seriesHome + controller.seriesAway > 1 {
                    Label("Series \(controller.seriesHome) – \(controller.seriesAway)", systemImage: "rectangle.stack.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .liquidGlass()
                }

                VStack(spacing: 10) {
                    Button { controller.rematch() } label: { Label("Rematch", systemImage: "arrow.clockwise") }
                        .buttonStyle(.liquid(tint: winnerTeam.primary.color, prominent: true))
                    HStack(spacing: 10) {
                        Button { onSetup() } label: { Label("Modes", systemImage: "square.grid.2x2.fill") }
                            .buttonStyle(.liquid)
                        Button { onMenu() } label: { Label("Menu", systemImage: "house.fill") }
                            .buttonStyle(.liquid)
                    }
                }
            }
            .padding(26)
            .frame(maxWidth: 360)
            .liquidGlass(in: RoundedRectangle(cornerRadius: 38, style: .continuous))
            .scaleEffect(pop ? 1 : 0.85)
            .opacity(pop ? 1 : 0)
        }
    }

    private func finalScore(_ side: Side, _ score: Int) -> some View {
        VStack(spacing: 6) {
            PaddleView(team: controller.team(side), size: 50)
                .overlay(alignment: .topTrailing) {
                    if side == winner {
                        Image(systemName: "crown.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                            .offset(x: 6, y: -6)
                    }
                }
            Text("\(score)")
                .font(.system(size: 44, weight: .black, design: .rounded))
                .monospacedDigit()
            Text(controller.displayName(side))
                .font(.caption.weight(.semibold))
                .opacity(0.8)
                .lineLimit(1)
                .frame(maxWidth: 110)
        }
    }
}
