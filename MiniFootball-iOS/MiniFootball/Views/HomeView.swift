import SwiftUI

struct HomeView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(StatsStore.self) private var stats
    @Environment(GameRouter.self) private var router
    @Environment(PremiumStore.self) private var premium
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showHowTo = false
    @State private var appeared = false

    var body: some View {
        ZStack {
            AmbientBackground(colors: settings.theme.palette.ambient.map(\.color))

            ScrollView {
                VStack(spacing: 22) {
                    header
                    nextMatchCard
                    playButtons
                    menuGrid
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
        .onAppear {
            if !appeared {
                withAnimation(reduceMotion ? Animation.easeOut(duration: 0.2) : .spring(response: 0.7, dampingFraction: 0.8)) {
                    appeared = true
                }
            }
            if !settings.hasSeenOnboarding {
                showHowTo = true
                settings.hasSeenOnboarding = true
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: -4) {
                Text("MINI")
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
            .accessibilityLabel("Mini Football")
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
                    Button { router.path.append(.stats) } label: { Image(systemName: "chart.bar.fill") }
                        .buttonStyle(.glassIcon)
                        .accessibilityLabel("Stats")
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
                    SectionLabel(title: "Next match", symbol: "sparkles")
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

    private var playButtons: some View {
        GlassGroup(spacing: 12) {
            VStack(spacing: 12) {
                Button {
                    router.startMatch(settings: settings, stats: stats)
                } label: {
                    Label("Kick Off", systemImage: "play.fill")
                        .font(.title3.weight(.heavy))
                        .accessibilityHint(settings.setup.summary)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.liquid(tint: settings.theme.palette.accent.color, prominent: true))

                HStack(spacing: 12) {
                    quickOpponentButton(.cpu)
                    quickOpponentButton(.local)
                }
            }
        }
    }

    private func quickOpponentButton(_ opponent: Opponent) -> some View {
        Button {
            settings.setup.opponent = opponent
            router.startMatch(settings: settings, stats: stats)
        } label: {
            Label(opponent == .cpu ? "Quick vs CPU" : "Pass & Play", systemImage: opponent.symbol)
        }
        .buttonStyle(.liquid(compact: false))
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
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .liquidGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous), interactive: true)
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
