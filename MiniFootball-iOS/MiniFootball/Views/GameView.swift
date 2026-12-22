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
        let post = Graphics.wantsPostFX && PostFX.shared.isReady
        let profile = Graphics.profile(postFXActive: post)
        _usePostFX = State(initialValue: post)
        _scene = State(initialValue: GameScene(controller: controller, profile: profile))
        _hudGlass = State(initialValue: profile.hudGlass)
        _drawnTier = State(initialValue: profile.quality)
        _insets = State(initialValue: WindowInsets.current)
    }

    /// The match is drawn through the Metal post chain (HIGH).
    @State private var usePostFX: Bool

    /// HIGH was chosen while the match is drawn without the chain: counts the requests to go back up.
    @State private var highRequest = 0

    /// Back up to HIGH in the same match. Only behind the pause menu or on the result screen, where no
    /// finger is steering (fingers stay bound to the view that goes away).
    private func enterPostFXWhenReady() async {
        guard highRequest > 0 else { return }
        PostFX.shared.prewarm()
        for _ in 0..<80 {
            if Task.isCancelled { return }
            guard !usePostFX, Graphics.wantsPostFX, PostFX.shared.state != .failed else { return }
            if PostFX.shared.isReady && !metalCover && !needsFrame { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard !Task.isCancelled, !usePostFX, !metalCover, Graphics.wantsPostFX, PostFX.shared.isReady,
              controller.isPaused || controller.isFinished else { return }
        scene.view?.presentScene(nil)
        usePostFX = true
        setProfile(Graphics.profile(postFXActive: true))
    }

    /// Copies of `scene.profile.hudGlass` / `.quality` for SwiftUI (the scene is not observable).
    /// Written only by `setProfile(_:)`.
    @State private var hudGlass: Bool
    @State private var drawnTier: GraphicsQuality

    /// The one place the scene's profile changes after the match has started.
    private func setProfile(_ newProfile: GraphicsProfile) {
        // The scene never reads the menu-only switches. With HIGH chosen but the match drawn as
        // MEDIUM they flip with heat / Low Power Mode, which would otherwise look like a new tier
        // to the scene and rebuild every node in mid-play instead of just thinning the decoration.
        var profile = newProfile
        profile.menuBackdrop = scene.profile.menuBackdrop
        profile.menuOverlays = scene.profile.menuOverlays
        profile.menuBlur = scene.profile.menuBlur
        if scene.profile != profile {
            scene.profile = profile
            requestFrame()
        }
        if hudGlass != profile.hudGlass { hudGlass = profile.hudGlass }
        if drawnTier != profile.quality { drawnTier = profile.quality }
    }

    /// Silent fallback: same scene, same match, MEDIUM look.
    private func leavePostFX() {
        guard usePostFX else { return }
        usePostFX = false
        metalCover = true
        setProfile(Graphics.profile(postFXActive: false))
        requestFrame(covering: true)
    }

    /// HIGH was just left: the Metal view (stopped or about to stop, its last frame still on its
    /// layer) stays above the new SpriteView until that one has drawn the scene, so the hand-over
    /// never shows an empty view. Only ever true for a moment after `usePostFX` went false.
    @State private var metalCover = false

    /// The SpriteView must draw although the match is paused: a SpriteKit view that is paused never
    /// runs the scene's update, so a new host (after leaving HIGH) or a new profile (Medium <-> Low in
    /// the pause menu) would leave a blank or stale pitch behind the menu. The match itself stays
    /// frozen meanwhile: the scene pauses its world and does not tick while `controller.isPaused`.
    @State private var needsFrame = false
    @State private var frameRequest = 0

    /// `covering`: the hand-over from HIGH has just begun (`metalCover`), paused or not.
    private func requestFrame(covering: Bool = false) {
        let frozen = controller.isPaused && !controller.isFinished
        guard frozen || covering || metalCover else { return }
        if frozen { needsFrame = true }
        frameRequest += 1
    }

    /// Waits until the SpriteView has drawn the scene, then lets it pause again and takes the Metal
    /// cover away. Behind the pause menu it also waits for the rebuild and the final pitch texture;
    /// in mid-play the cover only waits for the first frames (it shows a still picture meanwhile),
    /// and never longer than half a second.
    private func finishFrameRequest() async {
        guard needsFrame || metalCover else { return }
        let clock = ContinuousClock()
        let start = clock.now
        var settledAt: Int?
        while true {
            try? await Task.sleep(for: .milliseconds(metalCover ? 8 : 33))
            if Task.isCancelled { return }                  // a newer request took over
            let frozen = controller.isPaused && !controller.isFinished
            let limit: Duration = (metalCover && !frozen) ? .milliseconds(500) : .seconds(2)
            if clock.now - start >= limit { break }
            // Only frames of the SpriteView count: after HIGH the scene may still be with the Metal host.
            guard scene.view != nil, scene.hostView == nil else {
                settledAt = nil
                continue
            }
            if frozen && scene.hasPendingBuild {
                settledAt = nil
            } else if let mark = settledAt {
                if scene.updateCount &- mark >= (metalCover ? 3 : 2) { break }
            } else {
                settledAt = scene.updateCount
            }
        }
        if metalCover {
            // One more frame, so that what the SpriteView drew has reached the screen.
            try? await Task.sleep(for: .milliseconds(34))
            if Task.isCancelled { return }
            metalCover = false
        }
        needsFrame = false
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
                        ZStack {
                            if !usePostFX {
                                SpriteView(scene: scene,
                                           isPaused: controller.isPaused && !controller.isFinished && !needsFrame && !metalCover,
                                           preferredFramesPerSecond: FrameRate.game, options: [.ignoresSiblingOrder])
                                    .transition(.identity)
                            }
                            // Leaving HIGH: the Metal view keeps its place (and its last frame) on top
                            // until the SpriteView below has drawn; see `metalCover`. It takes no
                            // touches then, so fingers reach the SpriteView.
                            if usePostFX || metalCover {
                                MetalMatchSurface(scene: scene, isPaused: controller.isPaused && !controller.isFinished,
                                                  onFailure: { leavePostFX() })
                                    .allowsHitTesting(usePostFX)
                                    .transition(.identity)
                            }
                        }
                        // Never black between two renderers: the colour around the pitch.
                        .background(controller.theme.palette.surround.color)
                        .accessibilityLabel("Pitch")
                        MatchHUD(controller: controller, safeInsets: insets, fullSize: geo.size, glass: hudGlass)
                    }
                }
                .ignoresSafeArea()
                .onAppear { updateInsets(outer.safeAreaInsets) }
                .onChange(of: outer.safeAreaInsets) { _, newValue in updateInsets(newValue) }
            }

            if let lost = controller.connectionLost {
                ConnectionLostOverlay(message: lost) { router.endMatch() }
                    .transition(.opacity.combined(with: .scale(scale: 1.05)))
                    .zIndex(2)
            } else if controller.isPaused && !controller.isFinished {
                PauseOverlay(controller: controller, drawnTier: drawnTier) { router.endMatch() }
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
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: controller.connectionLost)
        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: controller.isFinished)
        // The pitch is always dark-framed: keep glass and text tuned for it.
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        // Step between 120 and 60 fps as Low Power Mode / temperature change.
        .onReceive(FrameRate.changes) { _ in
            scene.view?.preferredFramesPerSecond = FrameRate.game          // SpriteView path only; nil under Metal
            if !usePostFX { setProfile(Graphics.profile(postFXActive: false)) }
        }
        .onChange(of: settings.graphics) { _, _ in
            // Mid-match: every step applies at once (going up to HIGH as soon as the chain is ready).
            if usePostFX && !Graphics.wantsPostFX { leavePostFX() }
            else {
                setProfile(Graphics.profile(postFXActive: usePostFX))
                if !usePostFX && Graphics.wantsPostFX { highRequest += 1 }
            }
            scene.view?.preferredFramesPerSecond = FrameRate.game
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active && !controller.isFinished { controller.isPaused = true }
        }
        // Nearby: on the result screen nothing but heartbeats is sent, and no pause is announced when
        // a player leaves the app for a moment, so be as patient as during a pause. A rematch
        // (the winner is cleared) returns to the match timeout.
        .onChange(of: controller.isFinished) { _, finished in
            guard controller.isNearby else { return }
            controller.link?.realtime.stallTimeout = finished || controller.isPaused
                ? NetTuning.stallWhilePaused : NetTuning.stallWhilePlaying
        }
        .task(id: frameRequest) { await finishFrameRequest() }
        .task(id: highRequest) { await enterPostFXWhenReady() }
        #if DEBUG
        // `-qaFXLeaveAfter <seconds>`: hands a HIGH match back to SpriteView in mid-play, the way
        // stepping down in the pause menu does (there is no way to tap from the command line).
        // `-qaPauseAfter <seconds>`: opens the pause menu, to check the hand-over behind it.
        .task {
            let seconds = UserDefaults.standard.double(forKey: "qaFXLeaveAfter")
            guard seconds > 0 else { return }
            try? await Task.sleep(for: .seconds(seconds))
            leavePostFX()
        }
        .task {
            let seconds = UserDefaults.standard.double(forKey: "qaPauseAfter")
            guard seconds > 0 else { return }
            try? await Task.sleep(for: .seconds(seconds))
            if !controller.isFinished { controller.isPaused = true }
        }
        // `-qaFXRoundTrip <seconds>`: pause, step down to Medium, back up to High, resume (the pause-menu chips).
        .task {
            let seconds = UserDefaults.standard.double(forKey: "qaFXRoundTrip")
            guard seconds > 0 else { return }
            try? await Task.sleep(for: .seconds(seconds))
            controller.isPaused = true
            try? await Task.sleep(for: .seconds(1))
            settings.graphics = .medium
            try? await Task.sleep(for: .seconds(3))
            settings.graphics = .high
            try? await Task.sleep(for: .seconds(4))
            print("ROUNDTRIP usePostFX \(usePostFX) drawn \(drawnTier)")
            controller.isPaused = false
        }
        // `-qaResumeAfter <seconds>`: closes the pause menu again, to watch play carry on after a hand-over.
        .task {
            let seconds = UserDefaults.standard.double(forKey: "qaResumeAfter")
            guard seconds > 0 else { return }
            try? await Task.sleep(for: .seconds(seconds))
            if controller.connectionLost == nil { controller.isPaused = false }
        }
        #endif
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
/// The pitch fills the screen edge to edge. Only the goals need room: the
/// top goal sits just below the Dynamic Island / notch, the bottom one just
/// above the home indicator. Shared by the scene and the HUD.
enum PitchLayout {
    static let sideMargin: CGFloat = 5
    /// Depth of the goal mouth drawn behind each goal line.
    static let goalDepth: CGFloat = 16
    static func topMargin(safeTop: CGFloat) -> CGFloat {
        // The safe area includes a few points of padding under the island/notch.
        (safeTop > 30 ? safeTop - 6 : 10) + goalDepth
    }
    static func bottomMargin(safeBottom: CGFloat) -> CGFloat {
        // The home indicator is a thin bar; the goal can sit just above it.
        (safeBottom > 0 ? max(safeBottom - 14, 8) : 6) + goalDepth
    }
}

/// Scoreboard, clock, countdown and goal banners drawn over the pitch.
/// Positions mirror `GameScene`'s pitch layout so the HUD sits on the halfway line.
struct MatchHUD: View {
    let controller: MatchController
    let safeInsets: EdgeInsets
    let fullSize: CGSize
    /// Liquid Glass surfaces (MEDIUM / HIGH). false = flat fills, the LOW tier.
    var glass = true

    private var fieldTop: CGFloat { PitchLayout.topMargin(safeTop: safeInsets.top) }
    private var fieldBottom: CGFloat { fullSize.height - PitchLayout.bottomMargin(safeBottom: safeInsets.bottom) }
    private var midY: CGFloat { (fieldTop + fieldBottom) / 2 }
    private var isTwoPlayer: Bool { controller.isSharedScreen }

    /// How the finger on the pause button moved (not observed: nothing redraws for it).
    @State private var pauseTouch = PauseTouch()

    var body: some View {
        ZStack {
            // Pause button on the halfway line, reachable by both players.
            Button {
                // A deliberate tap only: a finger that slid across the button (a paddle drag that
                // strayed onto it) or rested on it does not stop the match.
                guard pauseTouch.travel < 8, pauseTouch.duration < 0.6 else { return }
                controller.isPaused = true
                Haptics.shared.tick()
            } label: {
                Image(systemName: "pause.fill")
            }
            .buttonStyle(HUDIconButtonStyle(size: 44, glass: glass))
            .simultaneousGesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if !pauseTouch.active {
                        pauseTouch.active = true
                        pauseTouch.travel = 0
                        pauseTouch.began = value.time
                    }
                    pauseTouch.travel = max(pauseTouch.travel, hypot(value.translation.width, value.translation.height))
                    pauseTouch.duration = value.time.timeIntervalSince(pauseTouch.began)
                }
                .onEnded { _ in
                    pauseTouch.active = false
                    // After the button's own action has run: VoiceOver activates without a touch.
                    DispatchQueue.main.async {
                        pauseTouch.travel = 0
                        pauseTouch.duration = 0
                    }
                })
            .accessibilityLabel("Pause")
            .position(x: PitchLayout.sideMargin + 26, y: midY)
            .opacity(controller.isFinished ? 0 : 1)
            .disabled(controller.isFinished)

            scoreboard
                .position(x: fullSize.width - PitchLayout.sideMargin - 30, y: midY)
                .allowsHitTesting(false)

            // Nearby: a quiet warning under the scoreboard while the link is weak.
            if let quality = controller.linkQuality, quality != .good {
                WeakLinkBadge(quality: quality, glass: glass)
                    .position(x: fullSize.width - PitchLayout.sideMargin - 30, y: midY + 92)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if let seconds = controller.clockSeconds {
                clock(seconds)
                    .position(x: fullSize.width / 2, y: midY)
                    .allowsHitTesting(false)
            }

            if let winner = controller.coinToss {
                CoinToss(winner: winner, controller: controller, mirrored: isTwoPlayer, glass: glass)
                    .position(x: fullSize.width / 2, y: midY)
                    .allowsHitTesting(false)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }

            if let countdown = controller.countdown {
                countdownView(countdown)
                    .position(x: fullSize.width / 2, y: midY)
                    .allowsHitTesting(false)
            }

            bannerLayer
                .allowsHitTesting(false)

            foulLayer
                .allowsHitTesting(false)

            campLayer
                .allowsHitTesting(false)
        }
        .frame(width: fullSize.width, height: fullSize.height)
        // Model changes come from the game loop, outside `withAnimation`, so
        // the countdown and banner transitions need explicit animations.
        .animation(.spring(response: 0.35, dampingFraction: 0.6), value: controller.countdown)
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: controller.coinToss)
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: controller.banner)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: controller.foulNotice)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: controller.campNotice)
        .animation(.easeInOut(duration: 0.3), value: controller.linkQuality)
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
        .hudSurface(in: Capsule(), glass: glass)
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
                .contentTransition(glass ? .numericText(value: Double(value)) : .identity)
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
                    .contentTransition(glass ? .numericText(countsDown: true) : .identity)
            }
        }
        .font(.system(size: 17, weight: .heavy, design: .rounded))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .hudSurface(in: Capsule(), tint: urgent ? Color.red.opacity(0.6) : (controller.isGoldenGoal ? Color.yellow.opacity(0.5) : nil),
                    glass: glass)
        .scaleEffect(urgent ? 1.1 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: seconds)
        .opacity(controller.countdown == nil && controller.coinToss == nil ? 1 : 0)
    }

    private func countdownView(_ value: Int) -> some View {
        Text(value == 0 ? "GO!" : "\(value)")
            .font(.system(size: value == 0 ? 54 : 72, weight: .black, design: .rounded))
            .frame(width: 140, height: 140)
            .hudSurface(in: Circle(), tint: controller.home.primary.color.opacity(0.35), glass: glass)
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
                GoalBanner(title: title, subtitle: controller.displayName(scorer), team: team, glass: glass)
                    .position(x: fullSize.width / 2, y: (midY + fieldBottom) / 2)
                if isTwoPlayer {
                    GoalBanner(title: title, subtitle: controller.displayName(scorer), team: team, glass: glass)
                        .rotationEffect(.degrees(180))
                        .position(x: fullSize.width / 2, y: (midY + fieldTop) / 2)
                }
            }
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        case .goldenGoal:
            ZStack {
                GoalBanner(title: "Golden Goal", subtitle: "Next goal wins", team: nil, glass: glass)
                    .position(x: fullSize.width / 2, y: (midY + fieldBottom) / 2)
                if isTwoPlayer {
                    GoalBanner(title: "Golden Goal", subtitle: "Next goal wins", team: nil, glass: glass)
                        .rotationEffect(.degrees(180))
                        .position(x: fullSize.width / 2, y: (midY + fieldTop) / 2)
                }
            }
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }

    /// The whistle for a centre-line foul (two players on one phone), once for each end.
    ///
    /// Unlike a goal, a foul is called while the ball is live, so neither copy sits in the middle of
    /// a half: the offender, whose player is frozen anyway, gets the banner a little inside their
    /// own half (clear of a player standing on the line and of the goal banner's place); the other
    /// player only gets a small, see-through pill tucked against the centre line.
    @ViewBuilder
    private var foulLayer: some View {
        if let notice = controller.foulNotice {
            let offender = notice.side
            let team = controller.team(offender)
            let name = controller.displayName(offender)
            // Towards the offender's end of the screen (the bottom player's half is the lower one).
            let toOffender: CGFloat = offender == .bottom ? 1 : -1
            let half = (fieldBottom - fieldTop) / 2
            // Between the pause button and the scoreboard.
            let width = max(fullSize.width - 2 * (PitchLayout.sideMargin + 68), 180)
            ZStack {
                FoulBanner(name: name, team: team, seconds: notice.seconds, glass: glass)
                    .frame(maxWidth: width)
                    .rotationEffect(.degrees(offender == .top ? 180 : 0))
                    .position(x: fullSize.width / 2, y: midY + toOffender * half * 0.3)
                FoulBanner(name: name, team: team, seconds: notice.seconds, compact: true, glass: glass)
                    .frame(maxWidth: width)
                    .rotationEffect(.degrees(offender == .top ? 0 : 180))
                    .position(x: fullSize.width / 2, y: midY - toOffender * 42)
            }
            .id(notice.serial)
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }

    /// The goal-area rule shrank a player: one small pill in that player's half, between the centre
    /// line and the lit penalty area, facing whoever plays that end on this phone.
    @ViewBuilder
    private var campLayer: some View {
        if let notice = controller.campNotice {
            let side = notice.side
            let toSide: CGFloat = side == .bottom ? 1 : -1
            let half = (fieldBottom - fieldTop) / 2
            let width = max(fullSize.width - 2 * (PitchLayout.sideMargin + 68), 180)
            CampBanner(name: controller.displayName(side), team: controller.team(side), glass: glass)
                .frame(maxWidth: width)
                .rotationEffect(.degrees(side == .top && isTwoPlayer ? 180 : 0))
                .position(x: fullSize.width / 2, y: midY + toSide * half * 0.5)
                .id(notice.serial)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }
}

/// The goal-area rule shrank a player: a small pill in the foul banner's style.
struct CampBanner: View {
    let name: String
    let team: TeamStyle
    /// false = flat fill and no glow (LOW tier).
    var glass = true

    private static let red = Color(red: 1, green: 0.23, blue: 0.19)

    var body: some View {
        Group {
            if glass {
                content
                    .liquidGlass(tint: Self.red.opacity(0.7))
            } else {
                content
                    .background(Self.red.opacity(0.85), in: Capsule())
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) stayed in the penalty area too long and shrank. Step out to grow back.")
    }

    private var content: some View {
        HStack(spacing: 9) {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
                .font(.system(size: 12, weight: .heavy))
                .frame(width: 24, height: 24)
                .background(team.primary.color, in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.8), lineWidth: 1.2))
            VStack(alignment: .leading, spacing: 0) {
                Text("SHRUNK")
                    .font(.system(size: 17, weight: .black, design: .rounded))
                    .fixedSize()
                Text("\(name): too long in the box")
                    .font(.caption.weight(.semibold))
                    .opacity(0.9)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }
}

struct GoalBanner: View {
    let title: String
    let subtitle: String
    let team: TeamStyle?
    /// false = flat fill and no glow shadow (LOW tier).
    var glass = true

    var body: some View {
        if glass {
            // MEDIUM / HIGH: exactly the classic banner.
            content
                .liquidGlass(tint: (team?.primary.color ?? .yellow).opacity(0.55))
                .shadow(color: (team?.primary.color ?? .yellow).opacity(0.5), radius: 20)
        } else {
            content
                .hudSurface(in: Capsule(), tint: (team?.primary.color ?? .yellow).opacity(0.55), glass: false)
        }
    }

    private var content: some View {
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
    }
}

/// The whistle for a centre-line foul (two players on one phone), in the goal banner's style.
///
/// The offender's copy says who was whistled, for how long their player is frozen, and what to do
/// about it. `compact` is the other player's copy: one small line, more see-through and without the
/// glow, because it lies next to the centre line while the ball is in play.
struct FoulBanner: View {
    let name: String
    let team: TeamStyle
    let seconds: Int
    var compact = false
    /// false = flat fill and no glow shadow (LOW tier).
    var glass = true

    private static let red = Color(red: 1, green: 0.23, blue: 0.19)

    var body: some View {
        Group {
            if glass {
                if compact {
                    compactContent
                        .liquidGlass(tint: Self.red.opacity(0.55))
                } else {
                    content
                        .liquidGlass(tint: Self.red.opacity(0.85))
                        .shadow(color: Self.red.opacity(0.45), radius: 14)
                }
            } else if compact {
                compactContent
                    .background(Self.red.opacity(0.55), in: Capsule())
            } else {
                // LOW: one flat fill, red enough to read as a whistle on any pitch.
                content
                    .background(Self.red.opacity(0.88), in: Capsule())
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(compact
            ? "Foul by \(name)."
            : "Foul. \(name) crossed the centre line and is frozen for \(seconds) seconds. Move your finger back.")
    }

    private var freeze: some View {
        Label("\(seconds) s", systemImage: "snowflake")
            .font(.system(size: compact ? 12 : 14, weight: .heavy, design: .rounded))
            .monospacedDigit()
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, compact ? 7 : 9)
            .padding(.vertical, compact ? 2 : 3)
            .background(.black.opacity(0.28), in: Capsule())
            .fixedSize()
    }

    private var content: some View {
        HStack(spacing: 12) {
            PaddleView(team: team, size: 38)
                .saturation(0.35)
                .brightness(-0.12)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "hand.raised.slash.fill")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 21, height: 21)
                        .background(Self.red, in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.85), lineWidth: 1.5))
                        .offset(x: 6, y: 5)
                }
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text("FOUL")
                        .font(.system(size: 27, weight: .black, design: .rounded))
                        .fixedSize()
                    freeze
                }
                Text("\(name): move your finger back")
                    .font(.footnote.weight(.semibold))
                    .opacity(0.9)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private var compactContent: some View {
        HStack(spacing: 7) {
            Circle().fill(team.primary.color).frame(width: 9, height: 9)
                .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 1))
            Text("FOUL")
                .font(.system(size: 15, weight: .black, design: .rounded))
                .fixedSize()
            Text(name)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .opacity(0.9)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            freeze
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

// MARK: - HUD surfaces

extension View {
    /// The surface behind a HUD element drawn over the live pitch.
    /// MEDIUM / HIGH (`glass`): Liquid Glass, exactly as `liquidGlass(in:tint:interactive:)`.
    /// LOW: one flat translucent fill, so nothing has to sample and refract the moving pitch.
    @ViewBuilder
    func hudSurface<S: Shape>(in shape: S, tint: Color? = nil, interactive: Bool = false, glass: Bool) -> some View {
        if glass {
            liquidGlass(in: shape, tint: tint, interactive: interactive)
        } else {
            background {
                shape.fill(Color.black.opacity(0.45))
                if let tint { shape.fill(tint.opacity(0.55)) }
            }
        }
    }
}

/// The pause button's style: `GlassIconButtonStyle` on glass, a flat disc on LOW.
private struct HUDIconButtonStyle: ButtonStyle {
    var size: CGFloat = 46
    var glass = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: size, height: size)
            .contentShape(Circle())
            .hudSurface(in: Circle(), interactive: true, glass: glass)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// Shown under the scoreboard in a Nearby match while the link is fair or poor.
private struct WeakLinkBadge: View {
    let quality: LinkQuality
    let glass: Bool

    var body: some View {
        Image(systemName: "wifi.exclamationmark")
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(quality == .poor ? Color.red : Color.yellow)
            .frame(width: 34, height: 34)
            .hudSurface(in: Circle(), glass: glass)
            .accessibilityLabel(quality == .poor ? "Poor connection" : "Weak connection")
    }
}

// MARK: - Pause

struct PauseOverlay: View {
    let controller: MatchController
    /// The tier the match is drawn with right now (HIGH only while the Metal chain runs).
    var drawnTier: GraphicsQuality = .medium
    let onQuit: () -> Void
    @Environment(AppSettings.self) private var settings

    /// Why the match is not drawn in HIGH although HIGH is chosen.
    private var graphicsNote: String? {
        guard settings.graphics == .high, drawnTier != .high else { return nil }
        if Graphics.postFXDisabledForSession { return "High is resting until you reopen the app." }
        if FrameRate.isConstrained { return "High is paused while your device saves power or cools down." }
        if PostFX.shared.state == .failed { return "High is not available on this device right now." }
        if PostFX.shared.state != .ready { return "Loading High…" }
        return "High starts when you pause again or with your next match."
    }

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.35)).ignoresSafeArea()
                .onTapGesture { resume() }

            GlassGroup(spacing: 14) {
                // Short screens with large text: the card scrolls, so Resume and Quit stay reachable.
                ViewThatFits(in: .vertical) {
                    card
                    ScrollView {
                        card
                    }
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                }
            }
            .padding(24)
        }
    }

    private var card: some View {
        @Bindable var settings = settings
        return VStack(spacing: 18) {
            VStack(spacing: 4) {
                Text("Paused")
                    .font(.system(size: 36, weight: .black, design: .rounded))
                Text(controller.isNearby ? "Nearby · \(controller.setup.mode.title)" : controller.setup.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if controller.isNearby, let link = controller.linkSummary {
                    Text(link)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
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

            // Every step applies at once.
            VStack(spacing: 6) {
                GlassChipPicker(items: GraphicsQuality.allCases, selection: $settings.graphics,
                                tint: controller.home.primary.color) { quality in
                    // Large text: the title alone, as in Settings, instead of a clipped "Me…".
                    ViewThatFits(in: .horizontal) {
                        Label(quality.title, systemImage: quality.symbol)
                            .labelStyle(.titleAndIcon)
                        Text(quality.title)
                    }
                    .font(.caption.weight(.semibold))
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Graphics")
                if let graphicsNote {
                    Text(graphicsNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // Three chips share one narrow row: stop growing at the largest standard text size.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)

            VStack(spacing: 10) {
                Button { resume() } label: { Label("Resume", systemImage: "play.fill") }
                    .buttonStyle(.liquid(tint: controller.home.primary.color, prominent: true))
                if controller.nearbyRole != .guest {
                    Button { controller.rematch() } label: { Label("Restart", systemImage: "arrow.clockwise") }
                        .buttonStyle(.liquid)
                }
                Button(role: .destructive) { onQuit() } label: { Label("Quit to Menu", systemImage: "house.fill") }
                    .buttonStyle(.liquid)
            }
        }
        .padding(24)
        .frame(maxWidth: 340)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 36, style: .continuous))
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
        if controller.isNearby { return winner == .bottom ? "You Win!" : "\(controller.displayName(winner)) Wins" }
        return "\(controller.displayName(winner)) Wins!"
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(LinearGradient(colors: [winnerTeam.primary.color.opacity(0.45), .black.opacity(0.55)],
                                     startPoint: winner == .top ? .top : .bottom, endPoint: winner == .top ? .bottom : .top))
                .ignoresSafeArea()

            VStack {
                if controller.isSharedScreen {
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
                    Image(systemName: winner == .bottom || controller.isSharedScreen ? "trophy.fill" : "xmark.shield.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(winner == .bottom || controller.isSharedScreen ? Color.yellow : Color.white.opacity(0.8))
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
                    Button { controller.rematch() } label: {
                        if controller.rematchRequested {
                            Label("Waiting for \(controller.away.name)…", systemImage: "hourglass")
                        } else {
                            Label("Rematch", systemImage: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.liquid(tint: winnerTeam.primary.color, prominent: true))
                    .disabled(controller.rematchRequested)
                    HStack(spacing: 10) {
                        if !controller.isNearby {
                            Button { onSetup() } label: { Label("Modes", systemImage: "square.grid.2x2.fill") }
                                .buttonStyle(.liquid)
                        }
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

/// Shown when the other phone leaves a Nearby match or the link drops.
struct ConnectionLostOverlay: View {
    let message: String
    let onMenu: () -> Void

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.5)).ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "antenna.radiowaves.left.and.right.slash")
                    .font(.system(size: 42, weight: .semibold))
                    .symbolEffect(.pulse)
                VStack(spacing: 6) {
                    Text("Match ended")
                        .font(.system(size: 30, weight: .black, design: .rounded))
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Button { onMenu() } label: { Label("Back to Menu", systemImage: "house.fill") }
                    .buttonStyle(.liquid(prominent: true))
            }
            .padding(26)
            .frame(maxWidth: 340)
            .liquidGlass(in: RoundedRectangle(cornerRadius: 36, style: .continuous))
            .padding(24)
        }
        .foregroundStyle(.white)
    }
}


/// The opening coin toss: a coin in both teams' colours spins up, lands on
/// the winner's face, then names who kicks off.
private struct CoinToss: View {
    let winner: Side
    let controller: MatchController
    /// Shared screen: repeat the caption upside down for the top player.
    let mirrored: Bool
    var glass = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var angle: Double = 0
    @State private var lift: CGFloat = 0
    @State private var landed = false

    private let size: CGFloat = 104

    /// Bottom team on the front face, top team on the back.
    private var finalAngle: Double { winner == .bottom ? 360 * 5 : 360 * 5 + 180 }

    private var caption: String {
        if controller.isVersusCPU || controller.isNearby {
            return winner == .bottom ? "You kick off" : "\(controller.displayName(winner)) kicks off"
        }
        return "\(controller.displayName(winner)) kicks off"
    }

    var body: some View {
        VStack(spacing: 14) {
            if mirrored { label.rotationEffect(.degrees(180)) }
            coin
            label
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Coin toss. \(caption)")
        .task {
            if reduceMotion {
                angle = finalAngle
                landed = true
                return
            }
            withAnimation(.easeOut(duration: 1.05)) { angle = finalAngle }
            withAnimation(.easeOut(duration: 0.5)) { lift = -46 }
            try? await Task.sleep(for: .milliseconds(500))
            withAnimation(.easeIn(duration: 0.45)) { lift = 0 }
            try? await Task.sleep(for: .milliseconds(560))
            withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) { landed = true }
            Haptics.shared.hit(strength: 0.6)
            SoundManager.shared.play(.tap)
        }
    }

    private var coin: some View {
        CoinFace(angle: angle, size: size,
                 front: controller.team(.bottom), back: controller.team(.top))
            .offset(y: lift)
            .scaleEffect(landed ? 1.08 : 1)
            .shadow(color: .black.opacity(0.35), radius: 10, y: 8 - lift * 0.15)
    }

    private var label: some View {
        Text(landed ? caption : "Coin toss")
            .font(.system(size: 17, weight: .heavy, design: .rounded))
            .contentTransition(.opacity)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .hudSurface(in: Capsule(), tint: landed ? controller.team(winner).primary.color.opacity(0.45) : nil, glass: glass)
            .animation(.easeOut(duration: 0.25), value: landed)
    }
}

/// Renders whichever side of the coin faces the camera at `angle`.
private struct CoinFace: View, Animatable {
    var angle: Double
    let size: CGFloat
    let front: TeamStyle
    let back: TeamStyle

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        let showsFront = cos(angle * .pi / 180) >= 0
        let team = showsFront ? front : back
        ZStack {
            Circle().fill(
                LinearGradient(colors: [Color(red: 1, green: 0.88, blue: 0.45), Color(red: 0.78, green: 0.56, blue: 0.12)],
                               startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().fill(team.primary.color).padding(size * 0.11)
            Circle().stroke(team.secondary.color, lineWidth: size * 0.05).padding(size * 0.2)
            Circle().stroke(.white.opacity(0.45), lineWidth: 1.5).padding(size * 0.11)
        }
        .frame(width: size, height: size)
        // Flip around the horizontal axis; the face is drawn upright on both sides.
        .scaleEffect(x: 1, y: max(0.04, abs(cos(angle * .pi / 180))))
    }
}

/// The current touch on the pause button: how far it travelled and how long it lasted.
private final class PauseTouch {
    var active = false
    var travel: CGFloat = 0
    var duration: TimeInterval = 0
    var began = Date()
}
