import SwiftUI
import UIKit

/// Caches the procedurally drawn images used in the menus.
@MainActor
enum PreviewImages {
    private static var cache: [String: UIImage] = [:]

    static func paddle(_ team: TeamStyle, diameter: CGFloat) -> UIImage {
        let key = "p-\(team.cacheKey)-\(Int(diameter))"
        if let image = cache[key] { return image }
        let image = TextureFactory.paddleImage(team: team, diameter: diameter)
        cache[key] = image
        return image
    }

    static func ball(_ style: BallStyle, accent: RGBA, diameter: CGFloat) -> UIImage {
        let key = "b-\(style.rawValue)-\(accent.cacheKey)-\(Int(diameter))"
        if let image = cache[key] { return image }
        let image = TextureFactory.ballImage(style: style, diameter: diameter, accent: accent.uiColor)
        cache[key] = image
        return image
    }

    static func pitch(_ theme: PitchTheme, size: CGSize) -> UIImage {
        let key = "t-\(theme.rawValue)-\(Int(size.width))x\(Int(size.height))"
        if let image = cache[key] { return image }
        let margin = size.height * 0.05
        let field = CGRect(x: size.width * 0.05, y: margin, width: size.width * 0.9, height: size.height - margin * 2)
        let geometry = TextureFactory.PitchGeometry(sceneSize: size, field: field, goalWidth: field.width * 0.36)
        let image = TextureFactory.pitchImage(geometry, palette: theme.palette, theme: theme)
        cache[key] = image
        return image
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

    // Explicit init: the private `@State` would otherwise make the memberwise
    // initializer file-private.
    init(style: BallStyle, accent: RGBA = RGBA(hex: 0x22D3EE), size: CGFloat = 30, spinning: Bool = false) {
        self.style = style
        self.accent = accent
        self.size = size
        self.spinning = spinning
    }

    var body: some View {
        Image(uiImage: PreviewImages.ball(style, accent: accent, diameter: size))
            .resizable()
            .interpolation(style == .pixel ? .none : .high)
            .frame(width: size, height: size)
            .rotationEffect(.degrees(angle))
            .shadow(color: (style == .glow || style == .fire) ? style.trailColor.color.opacity(0.8) : .black.opacity(0.3),
                    radius: size * 0.2)
            .onAppear {
                guard spinning, !reduceMotion else { return }
                withAnimation(.linear(duration: 6).repeatForever(autoreverses: false)) { angle = 360 }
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
                BallView(style: ball, accent: theme.palette.accent, size: w * 0.1, spinning: true)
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
