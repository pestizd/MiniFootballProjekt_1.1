import SwiftUI

/// Wraps an Int so it can be used with `GlassChipPicker`.
struct IntOption: Identifiable, Hashable {
    let value: Int
    var id: Int { value }
}

struct MatchSetupView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(StatsStore.self) private var stats
    @Environment(GameRouter.self) private var router

    var body: some View {
        @Bindable var settings = settings
        ZStack {
            AmbientBackground(colors: settings.setup.mode.gradient + [settings.theme.palette.ambient.last?.color ?? .black])
                .animation(.easeInOut(duration: 0.6), value: settings.setup.mode)

            ScrollView {
                VStack(spacing: 18) {
                    modeSection
                    opponentSection(setup: $settings.setup)
                    lengthSection(setup: $settings.setup)
                    GlassCard {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionLabel(title: "Ball speed", symbol: "speedometer")
                            GlassChipPicker(items: BallSpeed.allCases, selection: $settings.setup.ballSpeed,
                                            tint: settings.setup.mode.gradient[0]) { speed in
                                Text(speed.title)
                            }
                        }
                    }
                    kitsShortcut
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        .navigationTitle("Game Modes")
        .navigationBarTitleDisplayMode(.large)
        .safeAreaInset(edge: .bottom) {
            Button {
                router.startMatch(settings: settings, stats: stats)
            } label: {
                Label("Kick Off · \(settings.setup.mode.title)", systemImage: "play.fill")
                    .font(.title3.weight(.heavy))
            }
            .buttonStyle(.liquid(tint: settings.setup.mode.gradient[1], prominent: true))
            .accessibilityHint(settings.setup.summary)
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            .frame(maxWidth: 640)
        }
    }

    // MARK: Modes

    private var modeSection: some View {
        VStack(spacing: 12) {
            ForEach(GameMode.allCases) { mode in
                ModeCard(mode: mode, isSelected: settings.setup.mode == mode) {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { settings.setup.mode = mode }
                    Haptics.shared.tick()
                }
            }
        }
    }

    // MARK: Opponent

    private func opponentSection(setup: Binding<MatchSetup>) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionLabel(title: "Opponent", symbol: "person.fill.questionmark")
                GlassChipPicker(items: Opponent.allCases, selection: setup.opponent, tint: settings.setup.mode.gradient[0]) { opponent in
                    Label(opponent.title, systemImage: opponent.symbol)
                }
                if setup.wrappedValue.opponent == .cpu {
                    SectionLabel(title: "Difficulty", symbol: "dial.medium.fill")
                        .padding(.top, 4)
                    GlassChipPicker(items: Difficulty.allCases, selection: setup.difficulty, tint: settings.setup.mode.gradient[0]) { level in
                        VStack(spacing: 3) {
                            Image(systemName: level.symbol)
                            Text(level.title).font(.caption.weight(.semibold))
                        }
                    }
                    let record = stats.record(for: setup.wrappedValue.difficulty)
                    if record.played > 0 {
                        Text("Your record on \(setup.wrappedValue.difficulty.title): \(record.wins)W – \(record.losses)L")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Hand the phone to a friend: you play from the bottom, they play from the top.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .animation(.snappy, value: setup.wrappedValue.opponent)
        }
    }

    // MARK: Length

    @ViewBuilder
    private func lengthSection(setup: Binding<MatchSetup>) -> some View {
        let mode = setup.wrappedValue.mode
        if mode.usesGoalTarget {
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    SectionLabel(title: "First to", symbol: "flag.checkered")
                    GlassChipPicker(items: MatchSetup.goalOptions.map(IntOption.init),
                                    selection: Binding(get: { IntOption(value: setup.wrappedValue.goalsToWin) },
                                                       set: { setup.wrappedValue.goalsToWin = $0.value }),
                                    tint: mode.gradient[0]) { option in
                        Text("\(option.value)").monospacedDigit()
                    }
                }
            }
        } else if mode.usesClock {
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    SectionLabel(title: "Match length", symbol: "timer")
                    GlassChipPicker(items: MatchSetup.minuteOptions.map(IntOption.init),
                                    selection: Binding(get: { IntOption(value: setup.wrappedValue.blitzMinutes) },
                                                       set: { setup.wrappedValue.blitzMinutes = $0.value }),
                                    tint: mode.gradient[0]) { option in
                        Text("\(option.value) min")
                    }
                }
            }
        }
    }

    // MARK: Kits

    private var kitsShortcut: some View {
        Button { router.path.append(.customize) } label: {
            HStack(spacing: 14) {
                HStack(spacing: -10) {
                    PaddleView(team: settings.homeTeam, size: 40)
                    PaddleView(team: settings.awayTeam, size: 40)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Kits & pitch").font(.headline)
                    Text("\(settings.homeTeam.name) vs \(settings.awayTeam.name) · \(settings.theme.title)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .padding(16)
            .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
        .buttonStyle(.plain)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 28, style: .continuous), interactive: true)
    }
}

struct ModeCard: View {
    let mode: GameMode
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: mode.symbol)
                    .accessibilityHidden(true)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)
                    .background(LinearGradient(colors: mode.gradient, startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                    .shadow(color: mode.gradient[0].opacity(0.55), radius: isSelected ? 12 : 4, y: 4)

                VStack(alignment: .leading, spacing: 3) {
                    Text(mode.title)
                        .font(.title3.weight(.bold))
                    Text(mode.tagline)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isSelected ? AnyShapeStyle(mode.gradient[0]) : AnyShapeStyle(.tertiary))
                    .symbolEffect(.bounce, value: isSelected)
            }
            .padding(16)
            .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
        .buttonStyle(.plain)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 28, style: .continuous),
                     tint: isSelected ? mode.gradient[0].opacity(0.35) : nil, interactive: true)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .scaleEffect(isSelected ? 1.0 : 0.98)
    }
}
