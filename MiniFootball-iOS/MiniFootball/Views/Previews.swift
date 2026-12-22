import SwiftUI
import UIKit

/// Caches the procedurally drawn images used in the menus.
/// Bounded: the colour pickers can ask for a new kit image on every drag step.
@MainActor
enum PreviewImages {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 64
        return cache
    }()

    private static func cached(_ key: String, make: () -> UIImage) -> UIImage {
        let nsKey = key as NSString
        if let image = cache.object(forKey: nsKey) { return image }
        let image = make()
        cache.setObject(image, forKey: nsKey)
        return image
    }

    static func paddle(_ team: TeamStyle, diameter: CGFloat) -> UIImage {
        cached("p-\(team.cacheKey)-\(Int(diameter))") {
            TextureFactory.paddleImage(team: team, diameter: diameter)
        }
    }

    static func ball(_ style: BallStyle, accent: RGBA, diameter: CGFloat) -> UIImage {
        cached("b-\(style.rawValue)-\(accent.cacheKey)-\(Int(diameter))") {
            TextureFactory.ballImage(style: style, diameter: diameter, accent: accent.uiColor)
        }
    }

    static func pitch(_ theme: PitchTheme, size: CGSize) -> UIImage {
        cached("t-\(theme.rawValue)-\(Int(size.width))x\(Int(size.height))") {
            let margin = size.height * 0.05
            let field = CGRect(x: size.width * 0.05, y: margin, width: size.width * 0.9, height: size.height - margin * 2)
            let geometry = TextureFactory.PitchGeometry(sceneSize: size, field: field, goalWidth: field.width * 0.36)
            return TextureFactory.pitchImage(geometry, palette: theme.palette, theme: theme)
        }
    }
}

struct PaddleView: View {
    let team: TeamStyle
    var size: CGFloat = 56
    var rotated = false

    var body: some View {
        Image(uiImage: PreviewImages.paddle(team, diameter: size))
            .resizable()
            .frame(width: size, height: size)
            .rotationEffect(.degrees(rotated ? 180 : 0))
            .shadow(color: .black.opacity(0.35), radius: size * 0.08, y: size * 0.06)
    }
}

struct BallView: View {
    let style: BallStyle
    var accent: RGBA = RGBA(hex: 0x22D3EE)
    var size: CGFloat = 30
    var spinning = false
    @State private var angle: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Optional: a missing object must never trap (the splash and previews have their own hosts).
    @Environment(AppSettings.self) private var settings: AppSettings?

    // Explicit init: the private `@State` would otherwise make the memberwise
    // initializer file-private.
    init(style: BallStyle, accent: RGBA = RGBA(hex: 0x22D3EE), size: CGFloat = 30, spinning: Bool = false) {
        self.style = style
        self.accent = accent
        self.size = size
        self.spinning = spinning
    }

    var body: some View {
        // Reading the setting makes the view follow a tier change made in Settings.
        let _ = settings?.graphics
        // LOW keeps its menus still: no spinning preview ball.
        let animated = Graphics.menu.menuOverlays
        Image(uiImage: PreviewImages.ball(style, accent: accent, diameter: size))
            .resizable()
            .interpolation(style == .pixel ? .none : .high)
            .frame(width: size, height: size)
            .rotationEffect(.degrees(angle))
            .shadow(color: (style == .glow || style == .fire) ? style.trailColor.color.opacity(0.8) : .black.opacity(0.3),
                    radius: size * 0.2)
            .onAppear {
                guard spinning, !reduceMotion, animated else { return }
                withAnimation(.linear(duration: 6).repeatForever(autoreverses: false)) { angle = 360 }
            }
            .onChange(of: animated) { _, now in
                guard spinning, !reduceMotion else { return }
                // Back to rest without animation first: that also ends a spin that is running.
                var still = Transaction(animation: nil)
                still.disablesAnimations = true
                withTransaction(still) { angle = 0 }
                guard now else { return }
                // Next run-loop pass, so the reset above is committed before the spin starts again.
                DispatchQueue.main.async {
                    withAnimation(.linear(duration: 6).repeatForever(autoreverses: false)) { angle = 360 }
                }
            }
    }
}

/// A miniature of the pitch with both kits and the ball, used as a live preview.
struct MatchPreview: View {
    let theme: PitchTheme
    let home: TeamStyle
    let away: TeamStyle
    let ball: BallStyle

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                Image(uiImage: PreviewImages.pitch(theme, size: CGSize(width: 180, height: 300)))
                    .resizable()
                PitchAnimationOverlay(theme: theme)
                PaddleView(team: away, size: w * 0.2, rotated: true)
                    .position(x: w * 0.5, y: h * 0.2)
                // Still: a ball turning on its own in the preview looked like a glitch.
                BallView(style: ball, accent: theme.palette.accent, size: w * 0.1)
                    .position(x: w * 0.58, y: h * 0.46)
                PaddleView(team: home, size: w * 0.2)
                    .position(x: w * 0.44, y: h * 0.78)
            }
        }
        .aspectRatio(0.6, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview: \(home.name) versus \(away.name) on \(theme.title) with the \(ball.title) ball")
    }
}
