import SpriteKit
import UIKit

/// Keeps the textures a match scene draws in code (paddles, ball, shadows,
/// pitch), so a relayout, a tier change or a rematch does no CoreGraphics work.
/// Keys are built from every input of the drawing call.
@MainActor
enum SceneTextureCache {
    private static let cache: NSCache<NSString, SKTexture> = {
        let cache = NSCache<NSString, SKTexture>()
        cache.countLimit = 24
        // Full-screen pitch bitmaps are large: keep a few, not two dozen.
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()

    static func texture(for key: String) -> SKTexture? {
        cache.object(forKey: key as NSString)
    }

    /// `cost` is the bitmap size in bytes when it is worth counting (pitch), else 0.
    static func store(_ texture: SKTexture, for key: String, cost: Int = 0) {
        cache.setObject(texture, forKey: key as NSString, cost: cost)
    }

    /// The cached texture, or `make()` stored under `key`.
    static func texture(for key: String, make: () -> SKTexture) -> SKTexture {
        if let cached = texture(for: key) { return cached }
        let made = make()
        store(made, for: key)
        return made
    }

    // MARK: Keys

    /// Lengths are keyed in hundredths of a point: the same layout always
    /// produces the same key, and a different size never shares a bitmap.
    private static func q(_ value: CGFloat) -> Int { Int((value * 100).rounded()) }

    static func paddleKey(team: TeamStyle, diameter: CGFloat) -> String {
        "paddle|\(team.cacheKey)|\(q(diameter))"
    }

    static func ballKey(style: BallStyle, diameter: CGFloat, accent: RGBA) -> String {
        "ball|\(style.rawValue)|\(q(diameter))|\(accent.cacheKey)"
    }

    static func shadowKey(diameter: CGFloat) -> String {
        "shadow|\(q(diameter))"
    }

    static func pitchKey(kind: String, theme: PitchTheme, geometry g: TextureFactory.PitchGeometry,
                         detail: PitchDetail, scale: CGFloat?) -> String {
        let f = g.field
        return "\(kind)|\(theme.rawValue)|\(q(g.sceneSize.width))x\(q(g.sceneSize.height))"
            + "|\(q(f.minX)),\(q(f.minY)),\(q(f.width)),\(q(f.height))|\(q(g.goalWidth))"
            + "|\(detail == .classic ? "c" : "r")|\(scale.map { q($0) } ?? 0)"
    }
}
