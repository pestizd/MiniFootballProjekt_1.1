import SwiftUI

/// Gold used for everything Premium.
enum PremiumColors {
    static let gold = Color(red: 1.0, green: 0.80, blue: 0.25)
    static let amber = Color(red: 0.98, green: 0.55, blue: 0.12)
    static var gradient: LinearGradient {
        LinearGradient(colors: [gold, amber], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Small crown badge on locked items.
struct LockBadge: View {
    var body: some View {
        Image(systemName: "crown.fill")
            .font(.system(size: 10, weight: .black))
            .foregroundStyle(.black.opacity(0.8))
            .frame(width: 22, height: 22)
            .background(PremiumColors.gradient, in: Circle())
            .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 1))
            .shadow(color: PremiumColors.amber.opacity(0.6), radius: 4, y: 1)
            .accessibilityHidden(true)
    }
}

/// Dark veil with a crown over a locked preview image.
struct LockedVeil: View {
    var cornerRadius: CGFloat = 16

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.5)], startPoint: .top, endPoint: .bottom))
            VStack(spacing: 4) {
                LockBadge().scaleEffect(1.4)
                Text("PREMIUM")
                    .font(.system(size: 10, weight: .black, design: .rounded))
                    .tracking(1.5)
                    .foregroundStyle(.white)
                    .padding(.top, 4)
            }
        }
    }
}

/// Upsell card shown to free players on the Customize screen.
struct PremiumBanner: View {
    let accent: Color
    let action: () -> Void
    @State private var shine = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: "crown.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.black.opacity(0.8))
                    .frame(width: 48, height: 48)
                    .background(PremiumColors.gradient, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .shadow(color: PremiumColors.amber.opacity(0.55), radius: 10, y: 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Unlock everything")
                        .font(.headline)
                    Text("\(PitchTheme.allCases.filter(\.isAnimated).count) animated pitches · \(BallStyle.allCases.count) balls · \(TeamStyle.presets.count) kits · custom colours")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay {
                // A slow sheen sweeping across the card.
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, .white.opacity(0.18), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.4)
                        .offset(x: shine ? geo.size.width * 1.2 : -geo.size.width * 0.6)
                }
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous), tint: PremiumColors.gold.opacity(0.25), interactive: true)
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(PremiumColors.gradient.opacity(0.7), lineWidth: 1.2))
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.4).delay(0.6).repeatForever(autoreverses: false)) { shine = true }
        }
        .accessibilityLabel("Unlock Premium")
    }
}

// MARK: - Paywall

struct PaywallView: View {
    @Environment(PremiumStore.self) private var premium
    @Environment(AppSettings.self) private var settings
    @Environment(GameRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var heroIndex = 0
    @State private var legal: LegalDocument?

    private let heroThemes: [PitchTheme] = [.galaxy, .volcano, .synthwave, .sakura, .arcade, .ice]
    private let heroBalls: [BallStyle] = [.galaxy, .fire, .glow, .gold, .pixel, .ice]

    private var heroTheme: PitchTheme { heroThemes[heroIndex % heroThemes.count] }

    var body: some View {
        ZStack {
            AmbientBackground(colors: heroTheme.palette.ambient.map(\.color))
                .animation(.easeInOut(duration: 1.2), value: heroIndex)

            ScrollView {
                VStack(spacing: 22) {
                    hero
                    VStack(spacing: 6) {
                        Text("AIR FOOTBALL")
                            .font(.system(size: 14, weight: .heavy, design: .rounded))
                            .tracking(2.5)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Image(systemName: "crown.fill").foregroundStyle(PremiumColors.gradient)
                            Text("Premium")
                                .foregroundStyle(PremiumColors.gradient)
                        }
                        .font(.system(size: 40, weight: .black, design: .rounded))
                        Text("Make every match look legendary.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)

                    features
                    buyButtons
                    legalLinks
                }
                .padding(.horizontal, 22)
                .padding(.top, 30)
                .padding(.bottom, 24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: { Image(systemName: "xmark") }
                .buttonStyle(.glassIcon(size: 38))
                .padding(16)
                .accessibilityLabel("Close")
        }
        .environment(\.colorScheme, .dark)
        .task {
            await premium.loadProduct()
        }
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.2))
                withAnimation(.spring(response: 0.6, dampingFraction: 0.8)) { heroIndex += 1 }
            }
        }
        .onChange(of: premium.isUnlocked) { _, unlocked in
            if unlocked { dismiss() }
        }
        .alert("Premium", isPresented: Binding(get: { premium.message != nil }, set: { if !$0 { premium.message = nil } })) {
            Button("OK") { premium.message = nil }
        } message: {
            Text(premium.message ?? "")
        }
        .sheet(item: $legal) { doc in
            NavigationStack { LegalView(document: doc) }
        }
    }

    private var hero: some View {
        ZStack {
            ForEach(Array(heroThemes.enumerated()), id: \.offset) { i, theme in
                let offset = Double(i - heroIndex % heroThemes.count)
                // Only the centre card and its two neighbours exist; the rest would
                // each keep a hidden animated preview running.
                if abs(offset) <= 1 {
                    MatchPreview(theme: theme, home: TeamStyle.presets[(i * 3 + 2) % TeamStyle.presets.count],
                                 away: TeamStyle.presets[(i * 5 + 8) % TeamStyle.presets.count], ball: heroBalls[i])
                        .frame(width: 150, height: 230)
                        .shadow(color: theme.palette.accent.color.opacity(offset == 0 ? 0.6 : 0), radius: 24)
                        .scaleEffect(offset == 0 ? 1 : 0.78)
                        .rotation3DEffect(.degrees(offset * -28), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                        .offset(x: offset * 120)
                        .opacity(offset == 0 ? 1 : 0.55)
                        .zIndex(offset == 0 ? 1 : 0)
                        .transition(.opacity)
                }
            }
        }
        .frame(height: 250)
        .overlay(alignment: .bottom) {
            if heroTheme.isAnimated {
                AnimatedBadge()
                    .offset(y: 14)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .accessibilityHidden(true)
    }

    private var features: some View {
        VStack(spacing: 12) {
            FeatureRow(symbol: "sportscourt.fill", colors: [.green, .teal],
                       title: "All \(PitchTheme.allCases.count) pitches", text: "Galaxy, Volcano, Synthwave, Arcade and more")
            FeatureRow(symbol: "livephoto", colors: [Color(red: 0.6, green: 0.3, blue: 1), Color(red: 1, green: 0.35, blue: 0.7)],
                       title: "\(PitchTheme.allCases.filter(\.isAnimated).count) animated pitches",
                       text: "Shooting stars, lava embers, falling petals, snow")
            FeatureRow(symbol: "antenna.radiowaves.left.and.right", colors: [Color(red: 0.35, green: 0.45, blue: 1), .indigo],
                       title: "Host Nearby matches", text: "Two devices, no internet. Friends join free.")
            FeatureRow(symbol: "soccerball", colors: [.orange, .red],
                       title: "All \(BallStyle.allCases.count) balls", text: "Golden, Fireball, Ice Crystal, Galaxy…")
            FeatureRow(symbol: "tshirt.fill", colors: [.pink, .purple],
                       title: "\(TeamStyle.presets.count) pro kits", text: "Plus \(KitPattern.allCases.count) patterns to mix")
            FeatureRow(symbol: "paintpalette.fill", colors: [.cyan, .blue],
                       title: "Custom colours", text: "Any colour for both teams")
            FeatureRow(symbol: "heart.fill", colors: [PremiumColors.gold, PremiumColors.amber],
                       title: "One-time purchase", text: "Yours forever, on all your devices. No ads, ever.")
        }
        .padding(16)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    private var buyButtons: some View {
        VStack(spacing: 12) {
            Button {
                Task { await premium.purchase() }
            } label: {
                HStack(spacing: 10) {
                    if premium.isWorking {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: "crown.fill")
                    }
                    Text(premium.priceText.map { "Unlock for \($0)" } ?? "Unlock Premium")
                }
                .font(.title3.weight(.heavy))
                .foregroundStyle(.black.opacity(0.85))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .background(PremiumColors.gradient, in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.6), lineWidth: 1))
                .shadow(color: PremiumColors.amber.opacity(0.55), radius: 18, y: 8)
            }
            .buttonStyle(PressableStyle())
            .disabled(premium.isWorking)

            Button("Restore Purchase") { Task { await premium.restore() } }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .disabled(premium.isWorking)
        }
    }

    private var legalLinks: some View {
        HStack(spacing: 16) {
            Button("Terms of Service") { legal = .terms }
            Text("·").foregroundStyle(.tertiary)
            Button("Privacy Policy") { legal = .privacy }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
    }
}

private struct FeatureRow: View {
    let symbol: String
    let colors: [Color]
    let title: String
    let text: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: (colors.first ?? .clear).opacity(0.45), radius: 6, y: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.bold))
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "checkmark")
                .font(.caption.weight(.black))
                .foregroundStyle(PremiumColors.gold)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Scales down while pressed.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: configuration.isPressed)
    }
}
