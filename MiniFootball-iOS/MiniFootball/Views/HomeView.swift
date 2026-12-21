import SwiftUI

struct HomeView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(StatsStore.self) private var stats
    @Environment(GameRouter.self) private var router
    @Environment(PremiumStore.self) private var premium
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showHowTo = false
    @State private var appeared = false
    @State private var kickOffOpen = false
    @State private var nearby: NearbyService?
    @State private var pendingNearbyStart: NetStart?
    @State private var lastNearby: NearbyService?

    var body: some View {
        ZStack {
            AmbientBackground(colors: settings.theme.palette.ambient.map(\.color))

            // Dims the backdrop while the kick-off choices are open; tap to close.
            Color.black
                .opacity(kickOffOpen ? 0.28 : 0)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .allowsHitTesting(kickOffOpen)
                .onTapGesture { closeKickOff() }

            ScrollView {
                VStack(spacing: 22) {
                    header.recedes(kickOffOpen) { closeKickOff() }
                    nextMatchCard.recedes(kickOffOpen) { closeKickOff() }
                    playButtons
                        .zIndex(1)
                    menuGrid.recedes(kickOffOpen) { closeKickOff() }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
                .frame(maxWidth: 600)
                .frame(maxWidth: .infinity)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared || reduceMotion ? 0 : 24)
            }
            .scrollIndicators(.hidden)
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showHowTo) { HowToPlayView() }
        .sheet(item: $nearby, onDismiss: {
            // Start only after the lobby is gone, so the match screen can appear.
            if let start = pendingNearbyStart, let link = lastNearby {
                pendingNearbyStart = nil
                router.startNearbyMatch(start, link: link, settings: settings, stats: stats)
            }
        }) { service in
            NearbyLobbyView(service: service) { start in
                lastNearby = service
                pendingNearbyStart = start
                nearby = nil
            }
        }
        .onAppear {
            if !appeared {
                withAnimation(reduceMotion ? Animation.easeOut(duration: 0.2) : .spring(response: 0.7, dampingFraction: 0.8)) {
                    appeared = true
                }
            }
            if QA.openNearby && nearby == nil && router.match == nil { openNearby() }
            if QA.flag("-qaMatch") && router.match == nil {
                #if DEBUG
                // A HIGH test match waits (at most 6 s) for the Metal chain, which is still
                // compiling this early after launch; otherwise it would always start as MEDIUM.
                Task { @MainActor in
                    Graphics.bootstrap()
                    if Graphics.wantsPostFX {
                        PostFX.shared.prewarm()
                        var waited = 0
                        while !PostFX.shared.isReady && PostFX.shared.state != .failed && waited < 60 {
                            try? await Task.sleep(for: .milliseconds(100))
                            waited += 1
                        }
                    }
                    if router.match == nil { router.startMatch(settings: settings, stats: stats) }
                }
                #endif
            }
            if !settings.hasSeenOnboarding && !QA.openNearby {
                settings.hasSeenOnboarding = true
                // Wait for the splash screen to finish first.
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2.6))
                    showHowTo = true
                }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: -4) {
                Text("AIR")
                    .font(.system(size: 18, weight: .heavy, design: .rounded))
                    .tracking(8)
                    .foregroundStyle(Color.primary.opacity(0.75))
                Text("Football")
                    .font(.system(size: 46, weight: .black, design: .rounded))
                    .foregroundStyle(
                        LinearGradient(colors: [.primary, .primary.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                    )
                    .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Air Football")
            .accessibilityAddTraits(.isHeader)
            Spacer()
            GlassGroup(spacing: 10) {
                HStack(spacing: 10) {
                    if !premium.isUnlocked {
                        Button { router.showPaywall = true } label: {
                            Image(systemName: "crown.fill").foregroundStyle(PremiumColors.gradient)
                        }
                        .buttonStyle(.glassIcon(tint: PremiumColors.gold.opacity(0.25)))
                        .accessibilityLabel("Premium")
                    }
                    Button { router.path.append(.settings) } label: { Image(systemName: "gearshape.fill") }
                        .buttonStyle(.glassIcon)
                        .accessibilityLabel("Settings")
                }
            }
        }
        .padding(.top, 12)
    }

    // MARK: Next match

    private var nextMatchCard: some View {
        GlassCard(padding: 16) {
            HStack(spacing: 16) {
                MatchPreview(theme: settings.theme, home: settings.homeTeam, away: settings.awayTeam, ball: settings.ballStyle)
                    .frame(width: 120)
                    .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 12) {
                    SectionLabel(title: "Next match", symbol: "soccerball")
                    teamRow(settings.homeTeam, label: "You")
                    Text("VS")
                        .font(.caption2.weight(.black))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 12)
                    teamRow(settings.awayTeam, label: settings.setup.opponent == .cpu ? "CPU · \(settings.setup.difficulty.title)" : "Player 2")

                    HStack(spacing: 6) {
                        Image(systemName: settings.setup.mode.symbol)
                        Text(settings.setup.summary)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func teamRow(_ team: TeamStyle, label: String) -> some View {
        HStack(spacing: 10) {
            PaddleView(team: team, size: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text(team.name)
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Play

    private func openNearby() {
        // Free players join with a free kit; Premium players bring their own.
        let team = settings.homeTeam.withValidName(fallback: "Player")
        let myTeam = premium.isUnlocked ? team : team.asFree(fallback: TeamStyle.freePresets[0])
        nearby = NearbyService(team: myTeam, premium: premium.isUnlocked)
        Haptics.shared.tick()
    }

    private func closeKickOff() {
        withAnimation(KickOffButton.motion(reduceMotion)) { kickOffOpen = false }
    }

    private var playButtons: some View {
        KickOffButton(isOpen: $kickOffOpen, accent: settings.theme.palette.accent.color,
                      teamColors: [settings.homeTeam.primary.color, settings.awayTeam.primary.color],
                      cpuSubtitle: "\(settings.setup.difficulty.title) · \(settings.setup.mode.title)",
                      localSubtitle: settings.setup.mode.title,
                      nearbyLocked: !premium.isUnlocked,
                      onStart: { opponent in
                          settings.setup.opponent = opponent
                          router.startMatch(settings: settings, stats: stats)
                      },
                      onNearby: { openNearby() })
    }

    // MARK: Menu

    private var menuGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
            MenuTile(title: "Game Modes", subtitle: "\(GameMode.allCases.count) ways to play", symbol: "square.grid.2x2.fill",
                     colors: settings.setup.mode.gradient) { router.path.append(.setup) }
            MenuTile(title: "Customize", subtitle: "Kits, pitches, balls", symbol: "paintpalette.fill",
                     colors: [settings.homeTeam.primary.color, settings.awayTeam.primary.color]) { router.path.append(.customize) }
            MenuTile(title: "Stats", subtitle: statsSubtitle, symbol: "trophy.fill",
                     colors: [Color(red: 1, green: 0.8, blue: 0.2), Color(red: 0.95, green: 0.5, blue: 0.1)]) { router.path.append(.stats) }
            MenuTile(title: "How to Play", subtitle: "Rules & controls", symbol: "hand.draw.fill",
                     colors: [Color(red: 0.4, green: 0.7, blue: 1), Color(red: 0.3, green: 0.3, blue: 0.9)]) { showHowTo = true }
        }
    }

    private var statsSubtitle: String {
        let total = stats.total
        return total.played == 0 ? "No matches yet" : "\(total.wins)W · \(total.losses)L"
    }
}

struct MenuTile: View {
    let title: String
    let subtitle: String
    let symbol: String
    let colors: [Color]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: (colors.first ?? .clear).opacity(0.5), radius: 8, y: 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .buttonStyle(TileButtonStyle())
    }
}

private struct TileButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 26

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .liquidGlass(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), interactive: true)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.65), value: configuration.isPressed)
    }
}

// MARK: - How to play

struct HowToPlayView: View {
    @Environment(\.dismiss) private var dismiss

    private struct Step: Identifiable {
        let symbol: String
        let title: String
        let text: String
        var id: String { title }
    }

    private let steps: [Step] = [
        Step(symbol: "hand.point.up.left.fill", title: "Drag your player", text: "Touch anywhere in your half and slide: your player moves with your finger. Tapping doesn't move it. You can't cross the halfway line."),
        Step(symbol: "soccerball", title: "Hit the ball", text: "Swing through the ball for power. Bank shots off the walls to beat the keeper."),
        Step(symbol: "person.2.fill", title: "Pass & Play", text: "Two players share one phone — one at each end. Both can play at the same time with multi-touch."),
        Step(symbol: "cpu", title: "Beat the CPU", text: "Four difficulty levels, from a sleepy Easy to a ruthless Pro."),
        Step(symbol: "square.grid.2x2.fill", title: "Pick a mode", text: "Classic, Blitz, Chaos and Sudden Death each change how a match is won."),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(steps) { step in
                        GlassCard {
                            HStack(alignment: .top, spacing: 14) {
                                Image(systemName: step.symbol)
                                    .font(.title2.weight(.semibold))
                                    .foregroundStyle(.tint)
                                    .frame(width: 36)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(step.title).font(.headline)
                                    Text(step.text).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: 600)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("How to Play")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Let's go") { dismiss() }.fontWeight(.bold)
                }
            }
        }
        .presentationDetents([.large])
        .presentationBackground(.thinMaterial)
    }
}

// MARK: - Kick off

/// One big Liquid Glass "Kick Off" button. Tapping it morphs the glass apart
/// into two choices: play the CPU or a friend on the same phone. Once a match
/// starts it quietly closes again.
struct KickOffButton: View {
    let accent: Color
    let teamColors: [Color]
    let cpuSubtitle: String
    let localSubtitle: String
    var nearbyLocked = false
    let onStart: (Opponent) -> Void
    var onNearby: () -> Void = {}

    @Binding var isOpen: Bool
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(isOpen: Binding<Bool>, accent: Color, teamColors: [Color], cpuSubtitle: String, localSubtitle: String,
         nearbyLocked: Bool = false, onStart: @escaping (Opponent) -> Void, onNearby: @escaping () -> Void = {}) {
        _isOpen = isOpen
        self.accent = accent
        self.teamColors = teamColors
        self.cpuSubtitle = cpuSubtitle
        self.localSubtitle = localSubtitle
        self.nearbyLocked = nearbyLocked
        self.onStart = onStart
        self.onNearby = onNearby
    }

    /// One shared, critically damped spring: smooth, no wobble.
    static func motion(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.25) : .spring(response: 0.5, dampingFraction: 0.86)
    }

    private var morph: Animation { Self.motion(reduceMotion) }
    static let rowHeight: CGFloat = 82
    static let rowGap: CGFloat = 16

    private var secondColor: Color { teamColors.first ?? accent }

    var body: some View {
        // Blend distance well below the row gap, so the open rows stay apart.
        GlassGroup(spacing: 4) {
            VStack(spacing: Self.rowGap) {
                if isOpen {
                    choice(symbol: Opponent.cpu.symbol, title: "vs CPU", subtitle: cpuSubtitle, tint: accent,
                           label: "Play against the CPU") { start(.cpu) }
                        .glassUnion(id: "cpu", namespace: glass)
                    choice(symbol: Opponent.local.symbol, title: "2 Players", subtitle: localSubtitle, tint: secondColor,
                           label: "Two players on this device") { start(.local) }
                        .glassUnion(id: "local", namespace: glass)
                    choice(symbol: "antenna.radiowaves.left.and.right", title: "Nearby",
                           subtitle: nearbyLocked ? "Two devices · join a friend free" : "Two devices · no internet",
                           tint: Color(red: 0.35, green: 0.45, blue: 1), crown: nearbyLocked,
                           label: "Play with a nearby device") {
                        onNearby()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { close(animated: false) }
                    }
                    .glassUnion(id: "nearby", namespace: glass)
                } else {
                    Button {
                        Haptics.shared.tick()
                        withAnimation(morph) { isOpen = true }
                    } label: {
                        Label("Kick Off", systemImage: "play.fill")
                            .font(.title2.weight(.heavy))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                            .frame(maxWidth: .infinity)
                            .frame(height: 72)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(GlassPressStyle())
                    .liquidGlass(in: Capsule(), tint: accent, interactive: true)
                    .glassUnion(id: "cpu", namespace: glass)
                    .accessibilityLabel("Kick off")
                    .accessibilityHint("Choose to play the CPU or a friend")
                }
            }
        }
        .frame(height: isOpen ? Self.rowHeight * 3 + Self.rowGap * 2 : 72, alignment: .top)
        // The choices lift towards the player while the rest of the screen recedes.
        .scaleEffect(isOpen ? 1.04 : 1)
        .shadow(color: .black.opacity(isOpen ? 0.35 : 0), radius: isOpen ? 24 : 0, y: isOpen ? 14 : 0)
        .overlay(alignment: .topTrailing) {
            if isOpen {
                Button {
                    Haptics.shared.tick()
                    withAnimation(morph) { isOpen = false }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .black))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .liquidGlass(in: Circle(), interactive: true)
                .offset(x: 8, y: -12)
                .transition(.scale(scale: 0.4).combined(with: .opacity))
                .accessibilityLabel("Close")
            }
        }
        .onDisappear { close(animated: false) }
    }

    private func start(_ opponent: Opponent) {
        onStart(opponent)
        // Snap back to one button while the match screen covers the menu.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { close(animated: false) }
    }

    private func choice(symbol: String, title: String, subtitle: String, tint: Color, crown: Bool = false,
                        label: String, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        return Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: symbol)
                    .font(.system(size: 24, weight: .bold))
                    .frame(width: 48, height: 48)
                    .background(.white.opacity(0.18), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.title3.weight(.heavy))
                            .lineLimit(1)
                        if crown { LockBadge().scaleEffect(0.85) }
                    }
                    Text(subtitle)
                        .font(.caption.weight(.semibold))
                        .opacity(0.85)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                Image(systemName: "play.fill")
                    .font(.system(size: 16, weight: .bold))
                    .opacity(0.9)
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
            .padding(.horizontal, 18)
            .transition(.opacity.combined(with: .scale(scale: 0.9)).animation(.smooth(duration: 0.35).delay(0.12)))
            .frame(maxWidth: .infinity)
            .frame(height: Self.rowHeight)
            .contentShape(shape)
        }
        .buttonStyle(GlassPressStyle())
        .liquidGlass(in: shape, tint: tint, interactive: true)
        .accessibilityLabel(label)
    }

    private func close(animated: Bool) {
        guard isOpen else { return }
        if animated {
            withAnimation(morph) { isOpen = false }
        } else {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { isOpen = false }
        }
    }
}

/// Gentle press feedback that works with interactive glass.
private struct GlassPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.smooth(duration: 0.2), value: configuration.isPressed)
    }
}

extension View {
    /// Blurs, dims and shrinks a section while the kick-off choices are open.
    /// Tapping it then closes the choices instead of acting on the section.
    /// On the LOW graphics tier the live blur is skipped (dim and shrink only).
    func recedes(_ active: Bool, onTap: @escaping () -> Void) -> some View {
        self
            .blur(radius: active && Graphics.menu.menuBlur ? 14 : 0)
            .opacity(active ? 0.45 : 1)
            .scaleEffect(active ? 0.96 : 1)
            .allowsHitTesting(!active)
            .overlay {
                if active {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onTap)
                }
            }
            .accessibilityHidden(active)
    }
}
