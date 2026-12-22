import SwiftUI

struct CustomizeView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case teams, pitch, ball
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var symbol: String {
            switch self {
            case .teams: "tshirt.fill"
            case .pitch: "sportscourt.fill"
            case .ball: "soccerball"
            }
        }
    }

    @Environment(AppSettings.self) private var settings
    @Environment(PremiumStore.self) private var premium
    @Environment(GameRouter.self) private var router
    /// `-qaTab pitch|ball` (debug builds): opens on that tab, for store screenshots.
    @State private var tab: Tab = {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-qaTab"), i + 1 < args.count, let t = Tab(rawValue: args[i + 1]) { return t }
        #endif
        return .teams
    }()

    var body: some View {
        @Bindable var settings = settings
        ZStack {
            AmbientBackground(colors: settings.theme.palette.ambient.map(\.color))
                .animation(.easeInOut(duration: 0.8), value: settings.theme)

            ScrollView {
                VStack(spacing: 18) {
                    preview
                    if !premium.isUnlocked {
                        PremiumBanner(accent: settings.theme.palette.accent.color) { router.showPaywall = true }
                    }
                    GlassChipPicker(items: Tab.allCases, selection: $tab, tint: settings.theme.palette.accent.color) { tab in
                        Label(tab.title, systemImage: tab.symbol)
                    }
                    switch tab {
                    case .teams:
                        TeamEditor(title: "Player 1 · Bottom", team: $settings.homeTeam,
                                   accent: settings.theme.palette.accent.color, fallbackName: TeamStyle.defaultHome.name)
                        TeamEditor(title: settings.setup.opponent == .cpu ? "CPU · Top" : "Player 2 · Top",
                                   team: $settings.awayTeam, accent: settings.theme.palette.accent.color,
                                   fallbackName: TeamStyle.defaultAway.name)
                    case .pitch:
                        ThemeGrid(selection: $settings.theme)
                    case .ball:
                        BallGrid(selection: $settings.ballStyle, theme: settings.theme)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .animation(.snappy, value: tab)
            }
            .scrollIndicators(.hidden)
        }
        .navigationTitle("Customize")
    }

    private var preview: some View {
        HStack(spacing: 18) {
            MatchPreview(theme: settings.theme, home: settings.homeTeam, away: settings.awayTeam, ball: settings.ballStyle)
                .frame(height: 190)
                .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(title: "Preview", symbol: "eye.fill")
                Label(settings.theme.title, systemImage: settings.theme.symbol)
                Label(settings.ballStyle.title, systemImage: "circle.fill")
                Label(settings.homeTeam.name, systemImage: "1.circle.fill")
                Label(settings.awayTeam.name, systemImage: "2.circle.fill")
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(16)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 30, style: .continuous))
    }
}

// MARK: - Team editor

struct TeamEditor: View {
    @Environment(PremiumStore.self) private var premium
    @Environment(GameRouter.self) private var router
    let title: String
    @Binding var team: TeamStyle
    let accent: Color
    var fallbackName = "My Team"

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    PaddleView(team: team, size: 64)
                        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: team)
                    VStack(alignment: .leading, spacing: 6) {
                        SectionLabel(title: title)
                        TextField("Team name", text: $team.name)
                            .font(.title3.weight(.bold))
                            .textInputAutocapitalization(.words)
                            .submitLabel(.done)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .autocorrectionDisabled()
                            .liquidGlass(in: Capsule())
                            .onChange(of: team.name) { _, newValue in
                                if newValue.count > TeamStyle.maxNameLength {
                                    team.name = String(newValue.prefix(TeamStyle.maxNameLength))
                                }
                            }
                            .onSubmit(restoreNameIfEmpty)
                            .accessibilityLabel("\(title) team name")
                    }
                }

                SectionLabel(title: "Presets", symbol: "tshirt.fill")
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        ForEach(TeamStyle.presets, id: \.name) { preset in
                            let locked = !premium.isUnlocked && !preset.isFree
                            Button {
                                guard !locked else { router.showPaywall = true; return }
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { team = preset }
                                Haptics.shared.tick()
                            } label: {
                                VStack(spacing: 6) {
                                    PaddleView(team: preset, size: 46)
                                        .opacity(locked ? 0.55 : 1)
                                        .overlay(alignment: .topTrailing) { if locked { LockBadge().offset(x: 6, y: -4) } }
                                    Text(preset.name)
                                        .font(.caption2.weight(.semibold))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                        .frame(width: 84)
                                }
                                .padding(8)
                                .background {
                                    if preset == team {
                                        RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(accent, lineWidth: 2)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(locked ? "\(preset.name), Premium" : preset.name)
                            .accessibilityAddTraits(preset == team ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)

                if premium.isUnlocked {
                    customKit
                } else {
                    Button { router.showPaywall = true } label: {
                        HStack(spacing: 12) {
                            HStack(spacing: -10) {
                                ForEach(Array(TeamStyle.swatches.prefix(5).enumerated()), id: \.offset) { _, swatch in
                                    Circle().fill(swatch.color).frame(width: 26, height: 26)
                                        .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 1.5))
                                }
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Custom colours & patterns").font(.subheadline.weight(.bold))
                                Text("Design your own kit with Premium").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            LockBadge()
                        }
                        .padding(12)
                        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .liquidGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous), interactive: true)
                }
            }
        }
        .onDisappear(perform: restoreNameIfEmpty)
    }

    @ViewBuilder
    private var customKit: some View {
                ColorRow(title: "Main colour", color: $team.primary)
                ColorRow(title: "Second colour", color: $team.secondary)

                SectionLabel(title: "Pattern", symbol: "square.split.diagonal.2x2.fill")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                    ForEach(KitPattern.allCases) { pattern in
                        let selected = team.pattern == pattern
                        Button {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { team.pattern = pattern }
                            Haptics.shared.tick()
                        } label: {
                            HStack(spacing: 6) {
                                PaddleView(team: TeamStyle(name: "", primary: team.primary, secondary: team.secondary, pattern: pattern), size: 24)
                                Text(pattern.title).font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .liquidGlass(tint: selected ? accent : nil, interactive: true)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
    }

    /// A blank name would leave the scoreboard and menus empty.
    private func restoreNameIfEmpty() {
        let valid = team.withValidName(fallback: fallbackName)
        if valid.name != team.name { team.name = valid.name }
    }
}

struct ColorRow: View {
    let title: String
    @Binding var color: RGBA

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: title, symbol: "paintbrush.fill")
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    ForEach(TeamStyle.swatches, id: \.self) { swatch in
                        Button {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { color = swatch }
                            Haptics.shared.tick()
                        } label: {
                            Circle()
                                .fill(swatch.color)
                                .frame(width: 32, height: 32)
                                .overlay(Circle().stroke(.white.opacity(0.6), lineWidth: 1))
                                .overlay {
                                    if isClose(swatch, color) {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.black))
                                            .foregroundStyle(swatch.isLight ? Color.black : Color.white)
                                    }
                                }
                                .shadow(color: swatch.color.opacity(0.5), radius: 4, y: 2)
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Swatch \((TeamStyle.swatches.firstIndex(of: swatch) ?? 0) + 1)")
                        .accessibilityAddTraits(isClose(swatch, color) ? .isSelected : [])
                    }
                    ColorPicker("Custom", selection: Binding(get: { color.color }, set: { color = RGBA($0) }),
                                supportsOpacity: false)
                        .labelsHidden()
                        .frame(width: 44, height: 44)
                        .accessibilityLabel("Custom \(title.lowercased())")
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 2)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func isClose(_ a: RGBA, _ b: RGBA) -> Bool {
        abs(a.r - b.r) + abs(a.g - b.g) + abs(a.b - b.b) < 0.02
    }
}

// MARK: - Pitch themes

struct ThemeGrid: View {
    @Environment(PremiumStore.self) private var premium
    @Environment(GameRouter.self) private var router
    @Binding var selection: PitchTheme

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
            ForEach(PitchTheme.allCases) { theme in
                let selected = selection == theme
                let locked = !premium.isUnlocked && !theme.isFree
                Button {
                    guard !locked else { router.showPaywall = true; return }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { selection = theme }
                    Haptics.shared.tick()
                } label: {
                    VStack(spacing: 10) {
                        Image(uiImage: PreviewImages.pitch(theme, size: CGSize(width: 150, height: 220)))
                            .resizable()
                            .aspectRatio(150 / 220, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(selected ? theme.palette.accent.color : .clear, lineWidth: 3)
                            }
                            .overlay {
                                // Only the chosen pitch plays its live effect (none on LOW:
                                // the overlay does not mount there).
                                if selected {
                                    PitchAnimationOverlay(theme: theme)
                                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                            }
                            .overlay { if locked { LockedVeil(cornerRadius: 16) } }
                            .overlay(alignment: .topLeading) {
                                if theme.isAnimated { AnimatedBadge().padding(8) }
                            }
                            .shadow(color: selected ? theme.palette.accent.color.opacity(0.6) : .black.opacity(0.2), radius: 10)
                        HStack(spacing: 6) {
                            Image(systemName: theme.symbol)
                            Text(theme.title).lineLimit(1)
                            if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.palette.accent.color) }
                        }
                        .font(.subheadline.weight(.bold))
                    }
                    .padding(12)
                    .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                }
                .buttonStyle(.plain)
                .liquidGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous),
                             tint: selected ? theme.palette.accent.color.opacity(0.3) : nil, interactive: true)
                .accessibilityLabel(locked ? "\(theme.title), Premium" : theme.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

// MARK: - Balls

struct BallGrid: View {
    @Environment(PremiumStore.self) private var premium
    @Environment(GameRouter.self) private var router
    @Binding var selection: BallStyle
    let theme: PitchTheme

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 14) {
            ForEach(BallStyle.allCases) { style in
                let selected = selection == style
                let locked = !premium.isUnlocked && !style.isFree
                Button {
                    guard !locked else { router.showPaywall = true; return }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { selection = style }
                    Haptics.shared.tick()
                } label: {
                    VStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(theme.palette.stripeA.color)
                                .frame(width: 74, height: 74)
                                .overlay(Circle().stroke(theme.palette.line.color.opacity(0.6), lineWidth: 2))
                            BallView(style: style, accent: theme.palette.accent, size: 40, spinning: selected)
                                .id(selected)
                                .opacity(locked ? 0.6 : 1)
                        }
                        .overlay(alignment: .topTrailing) { if locked { LockBadge() } }
                        Text(style.title)
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                }
                .buttonStyle(.plain)
                .liquidGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous),
                             tint: selected ? theme.palette.accent.color.opacity(0.35) : nil, interactive: true)
                .accessibilityLabel(locked ? "\(style.title), Premium" : style.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}
