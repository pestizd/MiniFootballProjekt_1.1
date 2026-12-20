import SwiftUI

// MARK: - Stats

struct StatsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(StatsStore.self) private var stats
    @State private var confirmReset = false

    var body: some View {
        ZStack {
            AmbientBackground(colors: settings.theme.palette.ambient.map(\.color))
            ScrollView {
                VStack(spacing: 18) {
                    summaryCard
                    numbersGrid
                    GlassCard {
                        VStack(alignment: .leading, spacing: 14) {
                            SectionLabel(title: "By mode · vs CPU", symbol: "square.grid.2x2.fill")
                            ForEach(GameMode.allCases) { mode in
                                RecordBar(title: mode.title, symbol: mode.symbol, record: stats.record(for: mode), color: mode.gradient[0])
                            }
                        }
                    }
                    GlassCard {
                        VStack(alignment: .leading, spacing: 14) {
                            SectionLabel(title: "By difficulty", symbol: "dial.medium.fill")
                            ForEach(Difficulty.allCases) { level in
                                RecordBar(title: level.title, symbol: level.symbol, record: stats.record(for: level),
                                          color: settings.theme.palette.accent.color)
                            }
                        }
                    }
                    Button(role: .destructive) { confirmReset = true } label: {
                        Label("Reset stats", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.liquid(tint: .red))
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        .navigationTitle("Stats")
        .confirmationDialog("Reset all stats?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { stats.reset() }
        }
    }

    private var summaryCard: some View {
        let total = stats.total
        return GlassCard {
            HStack(spacing: 22) {
                ZStack {
                    Circle().stroke(.white.opacity(0.15), lineWidth: 14)
                    Circle()
                        .trim(from: 0, to: total.winRate)
                        .stroke(AngularGradient(colors: [settings.theme.palette.accent.color, .white, settings.theme.palette.accent.color],
                                                center: .center),
                                style: StrokeStyle(lineWidth: 14, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.spring(response: 1, dampingFraction: 0.8), value: total.winRate)
                    VStack(spacing: 0) {
                        Text("\(Int((total.winRate * 100).rounded()))%")
                            .font(.system(size: 30, weight: .black, design: .rounded))
                            .contentTransition(.numericText())
                        Text("win rate").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 120, height: 120)

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(title: "Career vs CPU", symbol: "trophy.fill")
                    Text("\(total.wins) – \(total.losses)")
                        .font(.system(size: 36, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                    Text(total.played == 0 ? "Play a match against the CPU to start your record." : "\(total.played) matches played")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var numbersGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
            StatTile(value: "\(stats.goalsFor)", label: "Goals scored", symbol: "soccerball")
            StatTile(value: "\(stats.goalsAgainst)", label: "Goals conceded", symbol: "hand.raised.fill")
            StatTile(value: "\(stats.bestStreak)", label: "Best win streak", symbol: "flame.fill")
            StatTile(value: "\(stats.currentStreak)", label: "Current streak", symbol: "chart.line.uptrend.xyaxis")
            StatTile(value: "+\(stats.biggestWinMargin)", label: "Biggest win", symbol: "star.fill")
            StatTile(value: "\(stats.localMatches)", label: "2-player matches", symbol: "person.2.fill")
        }
    }
}

struct StatTile: View {
    let value: String
    let label: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(.tint)
            Text(value)
                .font(.system(size: 28, weight: .heavy, design: .rounded))
                .monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

struct RecordBar: View {
    let title: String
    let symbol: String
    let record: StatsStore.Record
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(title, systemImage: symbol).font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(record.wins)W  \(record.losses)L")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.12))
                    Capsule()
                        .fill(LinearGradient(colors: [color, color.opacity(0.6)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(record.played == 0 ? 0 : 8, geo.size.width * record.winRate))
                }
            }
            .frame(height: 8)
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @State private var confirmReset = false

    var body: some View {
        @Bindable var settings = settings
        ZStack {
            AmbientBackground(colors: settings.theme.palette.ambient.map(\.color))
            ScrollView {
                VStack(spacing: 18) {
                    GlassCard {
                        VStack(alignment: .leading, spacing: 14) {
                            SectionLabel(title: "Game feel", symbol: "slider.horizontal.3")
                            SettingToggle(title: "Sound effects", symbol: "speaker.wave.2.fill", isOn: $settings.soundOn)
                            Divider().opacity(0.4)
                            SettingToggle(title: "Haptics", symbol: "iphone.radiowaves.left.and.right", isOn: $settings.hapticsOn)
                            Divider().opacity(0.4)
                            SettingToggle(title: "Ball trails", symbol: "wind", isOn: $settings.trailsOn)
                        }
                    }

                    GlassCard {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionLabel(title: "Appearance", symbol: "circle.lefthalf.filled")
                            GlassChipPicker(items: AppAppearance.allCases, selection: $settings.appearance,
                                            tint: settings.theme.palette.accent.color) { mode in
                                Text(mode.title)
                            }
                            Text("The menus take their colours from your pitch theme.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button { confirmReset = true } label: {
                        Label("Reset kits, pitch & ball", systemImage: "paintbrush.pointed.fill")
                    }
                    .buttonStyle(.liquid)

                    GlassCard {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionLabel(title: "About", symbol: "info.circle.fill")
                            Text("Mini Football")
                                .font(.headline)
                            Text("Reimagined for iOS from the original Unity game (2020). Two players, one phone, one ball — or three, in Chaos mode.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("Sound effects: Dustyroom Casual Game Sounds (CC0).")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        .navigationTitle("Settings")
        .confirmationDialog("Reset customization?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { settings.resetCustomization() }
        }
    }
}

struct SettingToggle: View {
    let title: String
    let symbol: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Label(title, systemImage: symbol)
                .font(.body.weight(.medium))
        }
    }
}
