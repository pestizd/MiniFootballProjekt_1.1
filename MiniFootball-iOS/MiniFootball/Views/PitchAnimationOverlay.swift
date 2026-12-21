import SwiftUI

/// Lightweight menu version of the live pitch effects, drawn with Canvas at
/// 30 fps on top of a static pitch preview. Freezes with Reduce Motion, when
/// the app is inactive, when the preview is off screen and while a match is
/// being played on top of the menus. Not mounted at all on the LOW tier.
struct PitchAnimationOverlay: View {
    let theme: PitchTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(GameRouter.self) private var router: GameRouter?
    @Environment(AppSettings.self) private var settings: AppSettings?
    @State private var isVisible = false

    private var isPaused: Bool {
        reduceMotion || !isVisible || scenePhase != .active || router?.match != nil
    }

    var body: some View {
        // Reading the setting makes the view follow a tier change made in Settings.
        let _ = settings?.graphics
        if theme.isAnimated && Graphics.menu.menuOverlays {
            TimelineView(.animation(minimumInterval: 1.0 / FrameRate.menuEffects, paused: isPaused)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    draw(&ctx, size: size, t: t)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
        }
    }

    /// Stable pseudo-random value in 0..<1 for particle `i`, channel `k`.
    private func rand(_ i: Int, _ k: Int) -> Double {
        let x = sin(Double(i * 127 + k * 311) * 12.9898) * 43758.5453
        return x - floor(x)
    }

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, t: Double) {
        let w = size.width, h = size.height
        switch theme {
        case .galaxy:
            for i in 0..<26 {
                let x = rand(i, 0) * w, y = rand(i, 1) * h
                let a = 0.5 + 0.5 * sin(t * (1.5 + rand(i, 2) * 2.5) + rand(i, 3) * 6.28)
                let r = 0.6 + rand(i, 4) * 1.2
                ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(.white.opacity(a)))
            }
            let cycle = t.truncatingRemainder(dividingBy: 3.2) / 0.7
            if cycle < 1 {
                let n = Int(t / 3.2)
                let sx = rand(n, 5) * w * 0.5, sy = rand(n, 6) * h * 0.4
                let len = w * 0.35
                let head = CGPoint(x: sx + cycle * w * 0.6, y: sy + cycle * h * 0.25)
                var path = Path()
                path.move(to: head)
                path.addLine(to: CGPoint(x: head.x - len * 0.9, y: head.y - len * 0.37))
                ctx.stroke(path, with: .linearGradient(Gradient(colors: [.white.opacity(0.9 * (1 - cycle)), .clear]),
                                                       startPoint: head, endPoint: CGPoint(x: head.x - len * 0.9, y: head.y - len * 0.37)),
                           lineWidth: 1.5)
            }
        case .volcano:
            for i in 0..<16 {
                let speed = 18 + rand(i, 0) * 22
                let p = ((t * speed / h) + rand(i, 1)).truncatingRemainder(dividingBy: 1)
                let y = h - p * h
                let x = rand(i, 2) * w + sin(t * 2 + Double(i)) * 4
                let r = 1 + rand(i, 3) * 1.4
                ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                         with: .color(Color(red: 1, green: 0.55, blue: 0.15).opacity((1 - p) * 0.95)))
            }
            let pulse = 0.12 + 0.1 * sin(t * 2)
            ctx.fill(Path(ellipseIn: CGRect(x: -w * 0.2, y: h * 0.1, width: w * 0.8, height: w * 0.8)),
                     with: .radialGradient(Gradient(colors: [Color.orange.opacity(pulse), .clear]),
                                           center: CGPoint(x: w * 0.2, y: h * 0.1 + w * 0.4), startRadius: 0, endRadius: w * 0.4))
        case .sakura, .ice:
            let count = theme == .ice ? 26 : 14
            for i in 0..<count {
                let speed = (theme == .ice ? 14 : 20) + rand(i, 0) * 12
                let p = ((t * speed / h) + rand(i, 1)).truncatingRemainder(dividingBy: 1)
                let y = p * (h + 20) - 10
                let x = rand(i, 2) * w + sin(t * 1.3 + Double(i)) * 6
                if theme == .ice {
                    let r = 0.8 + rand(i, 3) * 1.2
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.9)))
                } else {
                    var petal = ctx
                    petal.translateBy(x: x, y: y)
                    petal.rotate(by: .radians(t * 1.5 + Double(i)))
                    petal.fill(Path(ellipseIn: CGRect(x: -4, y: -2.5, width: 8, height: 5)),
                               with: .color(Color(red: 1, green: 0.74, blue: 0.82).opacity(0.95)))
                }
            }
        case .synthwave, .arcade:
            let isArcade = theme == .arcade
            let period = isArcade ? 2.6 : 3.6
            let p = t.truncatingRemainder(dividingBy: period) / period
            let y = isArcade ? p * h : h - p * h
            let band = isArcade ? 10.0 : 26.0
            let color = isArcade ? Color(red: 0.25, green: 1, blue: 0.2) : Color(red: 1, green: 0.3, blue: 0.85)
            ctx.fill(Path(CGRect(x: 0, y: y - band, width: w, height: band * 2)),
                     with: .linearGradient(Gradient(colors: [.clear, color.opacity(0.45), .clear]),
                                           startPoint: CGPoint(x: 0, y: y - band), endPoint: CGPoint(x: 0, y: y + band)))
        default:
            break
        }
    }
}

/// "ANIMATED" pill shown on pitches with live effects.
struct AnimatedBadge: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "livephoto")
            Text("ANIMATED")
        }
        .font(.system(size: 9, weight: .black, design: .rounded))
        .tracking(0.6)
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(LinearGradient(colors: [Color(red: 0.6, green: 0.3, blue: 1), Color(red: 1, green: 0.35, blue: 0.7)],
                                   startPoint: .leading, endPoint: .trailing), in: Capsule())
        .shadow(color: Color(red: 0.8, green: 0.3, blue: 1).opacity(0.5), radius: 4, y: 1)
        .accessibilityLabel("Animated pitch")
    }
}
