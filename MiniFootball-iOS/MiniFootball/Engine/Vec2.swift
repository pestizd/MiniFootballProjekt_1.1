import Foundation

/// Small 2D vector type used by the simulation. Kept free of CoreGraphics so the
/// engine stays platform independent and easy to test.
struct Vec2: Equatable, Sendable {
    var x: Double
    var y: Double

    static let zero = Vec2(x: 0, y: 0)

    init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    var length: Double { (x * x + y * y).squareRoot() }
    var lengthSquared: Double { x * x + y * y }

    var normalized: Vec2 {
        let len = length
        return len > 1e-9 ? Vec2(x / len, y / len) : .zero
    }

    func dot(_ other: Vec2) -> Double { x * other.x + y * other.y }

    func clampedLength(_ maxLength: Double) -> Vec2 {
        let len = length
        guard len > maxLength, len > 0 else { return self }
        return self * (maxLength / len)
    }

    func distance(to other: Vec2) -> Double { (self - other).length }

    static func + (l: Vec2, r: Vec2) -> Vec2 { Vec2(l.x + r.x, l.y + r.y) }
    static func - (l: Vec2, r: Vec2) -> Vec2 { Vec2(l.x - r.x, l.y - r.y) }
    static func * (l: Vec2, r: Double) -> Vec2 { Vec2(l.x * r, l.y * r) }
    static func * (l: Double, r: Vec2) -> Vec2 { Vec2(l * r.x, l * r.y) }
    static func / (l: Vec2, r: Double) -> Vec2 { Vec2(l.x / r, l.y / r) }
    static prefix func - (v: Vec2) -> Vec2 { Vec2(-v.x, -v.y) }
    static func += (l: inout Vec2, r: Vec2) { l = l + r }
    static func -= (l: inout Vec2, r: Vec2) { l = l - r }
    static func *= (l: inout Vec2, r: Double) { l = l * r }
}

extension Double {
    func clamped(_ lower: Double, _ upper: Double) -> Double {
        Swift.min(Swift.max(self, lower), upper)
    }
}

/// Axis aligned rectangle used to keep paddles inside their own half
/// (the old Unity `Boundary` struct).
struct Bounds: Equatable, Sendable {
    var minX: Double
    var maxX: Double
    var minY: Double
    var maxY: Double

    func clamp(_ p: Vec2) -> Vec2 {
        Vec2(p.x.clamped(minX, maxX), p.y.clamped(minY, maxY))
    }
}
