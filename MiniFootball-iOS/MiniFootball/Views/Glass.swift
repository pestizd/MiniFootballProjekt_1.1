import SwiftUI

// MARK: - Liquid Glass helpers
//
// On iOS 26+ these use the system Liquid Glass APIs (`glassEffect`,
// `GlassEffectContainer`). On older systems they fall back to a frosted
// material with a soft specular edge, so the app still looks the part.

extension View {
    /// Liquid Glass in a capsule.
    func liquidGlass(tint: Color? = nil, interactive: Bool = false) -> some View {
        liquidGlass(in: Capsule(), tint: tint, interactive: interactive)
    }

    /// Liquid Glass in any shape.
    @ViewBuilder
    func liquidGlass<S: Shape>(in shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(Self.makeGlass(tint: tint, interactive: interactive), in: shape)
        } else {
            self
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        if let tint { shape.fill(tint.opacity(0.35)) }
                        shape.fill(
                            LinearGradient(colors: [.white.opacity(0.22), .clear, .white.opacity(0.05)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                    }
                }
                .overlay {
                    shape.stroke(
                        LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.08), .white.opacity(0.25)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1
                    )
                }
                .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
        }
    }

    @available(iOS 26.0, *)
    fileprivate static func makeGlass(tint: Color?, interactive: Bool) -> Glass {
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint) }
        if interactive { glass = glass.interactive() }
        return glass
    }

    /// Lets a group of glass views blend and morph into each other on iOS 26.
    @ViewBuilder
    func glassUnion<ID: Hashable & Sendable>(id: ID, namespace: Namespace.ID) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffectID(id, in: namespace)
        } else {
            self
        }
    }
}

/// Wraps `GlassEffectContainer` when available.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

// MARK: - Buttons

/// Big capsule button rendered in Liquid Glass. `prominent` tints it with the accent.
struct LiquidButtonStyle: ButtonStyle {
    var tint: Color? = nil
    var prominent = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? .subheadline.weight(.semibold) : .headline.weight(.bold))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, compact ? 14 : 22)
            .padding(.vertical, compact ? 9 : 15)
            .frame(maxWidth: compact ? nil : .infinity)
            .contentShape(Capsule())
            .liquidGlass(tint: prominent ? (tint ?? .accentColor) : tint?.opacity(0.4), interactive: true)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// Circular glass icon button (pause, close, settings…).
struct GlassIconButtonStyle: ButtonStyle {
    var size: CGFloat = 46
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: size, height: size)
            .contentShape(Circle())
            .liquidGlass(in: Circle(), tint: tint, interactive: true)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == LiquidButtonStyle {
    static var liquid: LiquidButtonStyle { LiquidButtonStyle() }
    static func liquid(tint: Color? = nil, prominent: Bool = false, compact: Bool = false) -> LiquidButtonStyle {
        LiquidButtonStyle(tint: tint, prominent: prominent, compact: compact)
    }
}

extension ButtonStyle where Self == GlassIconButtonStyle {
    static var glassIcon: GlassIconButtonStyle { GlassIconButtonStyle() }
    static func glassIcon(size: CGFloat = 46, tint: Color? = nil) -> GlassIconButtonStyle {
        GlassIconButtonStyle(size: size, tint: tint)
    }
}

// MARK: - Cards and pickers

/// A rounded glass panel used for sections.
struct GlassCard<Content: View>: View {
    var padding: CGFloat = 18
    var tint: Color? = nil
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(in: RoundedRectangle(cornerRadius: 28, style: .continuous), tint: tint)
    }
}

/// Section header used inside glass cards.
struct SectionLabel: View {
    let title: String
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol) }
            Text(title.uppercased())
        }
        .font(.caption.weight(.bold))
        .tracking(1.2)
        .foregroundStyle(.secondary)
    }
}

/// A row of glass "chips" acting like a segmented picker, with a morphing
/// selection highlight.
struct GlassChipPicker<Item: Hashable & Identifiable, ItemLabel: View>: View where Item.ID: Sendable {
    let items: [Item]
    @Binding var selection: Item
    var tint: Color
    let label: (Item) -> ItemLabel
    @Namespace private var ns

    // Explicit init: the private `@Namespace` would otherwise make the
    // memberwise initializer file-private.
    init(items: [Item], selection: Binding<Item>, tint: Color = .accentColor,
         @ViewBuilder label: @escaping (Item) -> ItemLabel) {
        self.items = items
        self._selection = selection
        self.tint = tint
        self.label = label
    }

    var body: some View {
        GlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(items) { item in
                    let isSelected = item == selection
                    Button {
                        guard item != selection else { return }
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { selection = item }
                        Haptics.shared.tick()
                    } label: {
                        label(item)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .padding(.vertical, 10)
                            .padding(.horizontal, 4)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .liquidGlass(tint: isSelected ? tint : nil, interactive: true)
                    .glassUnion(id: item.id, namespace: ns)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }
}

// MARK: - Animated backdrop

/// Slowly drifting colour blobs behind the menus, coloured by the pitch theme.
///
/// The blobs are soft radial gradients (no blur filter) rendered through
/// Metal with `drawingGroup()`, so the backdrop stays cheap. It freezes when
/// Reduce Motion is on, when the app is inactive, when the view is off screen
/// and while a match is being played on top of the menus.
struct AmbientBackground: View {
    let colors: [Color]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(GameRouter.self) private var router: GameRouter?
    @State private var isVisible = false

    private var isPaused: Bool {
        reduceMotion || !isVisible || scenePhase != .active || router?.match != nil
    }

    var body: some View {
        let scrim = scrimColor
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: isPaused)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            canvas(time: t, scrim: scrim)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }

    private func canvas(time t: Double, scrim: Color) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let d = max(w, h * 0.6) * 1.25
            ZStack {
                colors.last ?? .black
                ForEach(Array(colors.enumerated()), id: \.offset) { i, color in
                    let phase = t * (0.12 + Double(i) * 0.05) + Double(i) * 2.1
                    Circle()
                        .fill(RadialGradient(stops: [.init(color: color, location: 0),
                                                     .init(color: color.opacity(0.55), location: 0.45),
                                                     .init(color: color.opacity(0), location: 1)],
                                             center: .center, startRadius: 0, endRadius: d / 2))
                        .frame(width: d, height: d)
                        .position(x: w * (0.5 + 0.35 * cos(phase)),
                                  y: h * (0.5 + 0.32 * sin(phase * 1.3)))
                }
                // Keeps text drawn straight on the backdrop (titles, header)
                // readable in both light and dark appearance.
                scrim
                // Faint pitch markings for texture.
                PitchLines()
                    .stroke((colorScheme == .dark ? Color.white : Color.black).opacity(0.07), lineWidth: 2)
                    .padding(28)
            }
            .frame(width: w, height: h)
            .clipped()
            .drawingGroup()
        }
    }

    private var averageLuminance: Double {
        guard !colors.isEmpty else { return 0 }
        return colors.reduce(0.0) { $0 + RGBA($1).luminance } / Double(colors.count)
    }

    private var scrimColor: Color {
        let lum = averageLuminance
        return colorScheme == .dark
            ? Color.black.opacity(min(0.6, 0.12 + 0.5 * lum))
            : Color.white.opacity(min(0.6, 0.2 + 0.4 * (1 - lum)))
    }
}

/// Simple vector pitch markings, used in backgrounds and previews.
struct PitchLines: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.addRoundedRect(in: rect, cornerSize: CGSize(width: 18, height: 18))
        p.move(to: CGPoint(x: rect.minX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        let r = rect.width * 0.17
        p.addEllipse(in: CGRect(x: rect.midX - r, y: rect.midY - r, width: r * 2, height: r * 2))
        let boxW = rect.width * 0.55, boxH = rect.height * 0.12
        p.addRect(CGRect(x: rect.midX - boxW / 2, y: rect.minY, width: boxW, height: boxH))
        p.addRect(CGRect(x: rect.midX - boxW / 2, y: rect.maxY - boxH, width: boxW, height: boxH))
        return p
    }
}
