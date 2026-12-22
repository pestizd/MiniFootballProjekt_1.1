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
    @Environment(PremiumStore.self) private var premium
    @Environment(GameRouter.self) private var router
    @State private var confirmReset = false

    var body: some View {
        @Bindable var settings = settings
        ZStack {
            AmbientBackground(colors: settings.theme.palette.ambient.map(\.color))
            ScrollView {
                VStack(spacing: 18) {
                    premiumCard
                    #if DEBUG || TESTER_SWITCH
                    debugCard
                    #endif

                    GlassCard {
                        VStack(alignment: .leading, spacing: 14) {
                            SectionLabel(title: "Game feel", symbol: "slider.horizontal.3")
                            SettingToggle(title: "Sound effects", symbol: "speaker.wave.2.fill", isOn: $settings.soundOn)
                            Divider().opacity(0.4)
                            SettingToggle(title: "Haptics", symbol: "iphone.radiowaves.left.and.right", isOn: $settings.hapticsOn)
                            Divider().opacity(0.4)
                            SettingToggle(title: "Ball trails", symbol: "wind", isOn: $settings.trailsOn)
                            Divider().opacity(0.4)
                            VStack(alignment: .leading, spacing: 6) {
                                SettingToggle(title: "Centre line fouls", symbol: "hand.raised.slash.fill",
                                              isOn: $settings.centreLineFouls)
                                Text("Two players on one phone: keep your finger out of the other half, or your player is frozen for a moment.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Divider().opacity(0.4)
                            VStack(alignment: .leading, spacing: 6) {
                                SettingToggle(title: "No goal camping", symbol: "arrow.down.right.and.arrow.up.left",
                                              isOn: $settings.goalCamping)
                                Text("Stay in your own penalty area for 3 seconds and your player shrinks by 40%. Step out to grow back. In Nearby matches the host's setting counts.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    GlassCard {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionLabel(title: "Graphics", symbol: "dial.high.fill")
                            GlassChipPicker(items: GraphicsQuality.allCases, selection: $settings.graphics,
                                            tint: settings.theme.palette.accent.color) { quality in
                                Text(quality.title)
                            }
                            Text(settings.graphics.caption)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if settings.graphics == .high && Graphics.postFXDisabledForSession {
                                Text("High is resting until you reopen the app. Playing in Medium for now.")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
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

                    syncCard

                    Button { confirmReset = true } label: {
                        Label("Reset kits, pitch & ball", systemImage: "paintbrush.pointed.fill")
                    }
                    .buttonStyle(.liquid)

                    GlassCard {
                        VStack(alignment: .leading, spacing: 4) {
                            SectionLabel(title: "Legal", symbol: "doc.text.fill")
                                .padding(.bottom, 6)
                            LinkRow(title: "Terms of Service", symbol: "doc.plaintext.fill") { router.path.append(.terms) }
                            Divider().opacity(0.4)
                            LinkRow(title: "Privacy Policy", symbol: "hand.raised.fill") { router.path.append(.privacy) }
                        }
                    }

                    GlassCard {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionLabel(title: "About", symbol: "info.circle.fill")
                            Text("Air Football")
                                .font(.headline)
                            Text("The original game was made by Pesti in 2020. This is its iOS remake: two players, one phone, one ball — or three, in Chaos mode.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("Sound effects: Dustyroom Casual Game Sounds (CC0).")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"))")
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
        .alert("Premium", isPresented: Binding(get: { premium.message != nil && !router.showPaywall },
                                               set: { if !$0 { premium.message = nil } })) {
            Button("OK") { premium.message = nil }
        } message: {
            Text(premium.message ?? "")
        }
    }

    private var premiumCard: some View {
        GlassCard(tint: PremiumColors.gold.opacity(premium.isUnlocked ? 0.2 : 0.12)) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    Image(systemName: "crown.fill")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.black.opacity(0.8))
                        .frame(width: 50, height: 50)
                        .background(PremiumColors.gradient, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .shadow(color: PremiumColors.amber.opacity(0.5), radius: 8, y: 3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(premium.isUnlocked ? "Premium unlocked" : "Air Football Premium")
                            .font(.headline)
                        Text(premium.isUnlocked
                             ? (premium.purchased ? "Thanks for your support!" : "Unlocked for testing (debug)")
                             : "Every pitch, ball, kit and colour")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if premium.isUnlocked {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.title2)
                            .foregroundStyle(PremiumColors.gradient)
                    }
                }
                if !premium.isUnlocked {
                    Button { router.showPaywall = true } label: {
                        Text(premium.priceText.map { "Unlock for \($0)" } ?? "See Premium")
                            .font(.headline.weight(.heavy))
                            .foregroundStyle(.black.opacity(0.85))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(PremiumColors.gradient, in: Capsule())
                    }
                    .buttonStyle(PressableStyle())
                }
                if !premium.purchased {
                    Button {
                        Task { await premium.restore() }
                    } label: {
                        HStack(spacing: 6) {
                            if premium.isWorking { ProgressView().controlSize(.small) }
                            Text("Restore Purchase")
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .disabled(premium.isWorking)
                }
            }
        }
    }

    #if DEBUG || TESTER_SWITCH
    private var debugCard: some View {
        @Bindable var premium = premium
        return GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(title: "Developer · test builds only", symbol: "hammer.fill")
                Toggle(isOn: Binding(get: { premium.debugUnlocked }, set: { newValue in
                    premium.debugUnlocked = newValue
                    if !premium.isUnlocked { settings.enforceFree() }
                    Haptics.shared.tick()
                })) {
                    Label("Free Premium (testing)", systemImage: "crown")
                        .font(.body.weight(.medium))
                }
                .tint(PremiumColors.amber)
                Text("Turn off to see the app as a free player. Locked picks switch back to the free kits, ball and pitch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
    #endif

    private var syncCard: some View {
        let available = CloudSync.shared.isAvailable
        return GlassCard {
            HStack(spacing: 14) {
                Image(systemName: available ? "checkmark.icloud.fill" : "icloud.slash.fill")
                    .font(.title2)
                    .foregroundStyle(available ? Color.accentColor : Color.secondary)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(available ? "iCloud sync is on" : "iCloud sync is off")
                        .font(.subheadline.weight(.bold))
                    Text(available
                         ? "Your kits, settings and stats follow you to your other devices. The game always works offline."
                         : "Sign in to iCloud in the Settings app to keep your progress when you switch devices.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct LinkRow: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: symbol)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
