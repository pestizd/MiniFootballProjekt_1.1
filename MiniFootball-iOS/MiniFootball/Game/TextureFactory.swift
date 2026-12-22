import SpriteKit
import UIKit

/// Draws every game texture in code, so themes, kits and balls can be
/// recoloured freely without image assets.
enum TextureFactory {

    // MARK: - Pitch

    struct PitchGeometry: Sendable {
        var sceneSize: CGSize
        /// Playing area in UIKit (top-left origin) coordinates.
        var field: CGRect
        var goalWidth: CGFloat
        /// The width the markings are sized from: the pitch width on a phone, less on a squarer
        /// tablet pitch (same rule as `MatchEngine.sizingWidth`).
        var markWidth: CGFloat {
            CGFloat(MatchEngine.sizingWidth(fieldWidth: Double(field.width), fieldHeight: Double(field.height)))
        }
    }

    /// The pitch as one opaque bitmap.
    ///
    /// With the default `detail` and `scale` this draws exactly the classic
    /// (MEDIUM) pitch. `.reduced` (LOW) leaves out the vignette, the line glow
    /// and the fine surface speckles; `scale` overrides the bitmap's scale
    /// factor (LOW cap, and the low-resolution placeholder shown while the
    /// full pitch is drawn off the main thread). Only value types and
    /// `UIGraphicsImageRenderer` are used, so it is safe on any thread.
    static func pitchImage(_ g: PitchGeometry, palette p: PitchPalette, theme: PitchTheme,
                           detail: PitchDetail = .classic, scale: CGFloat? = nil) -> UIImage {
        // The whole canvas is painted, so an opaque bitmap is used: it is
        // cheaper to create and lets the scene draw the pitch without blending.
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = true
        if let scale { format.scale = scale }
        let renderer = UIGraphicsImageRenderer(size: g.sceneSize, format: format)
        return renderer.image { ctx in
            let c = ctx.cgContext
            let f = g.field

            // Surround.
            c.setFillColor(p.surround.uiColor.cgColor)
            c.fill(CGRect(origin: .zero, size: g.sceneSize))
            if theme != .original && detail == .classic {
                let vignette = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                          colors: [UIColor.white.withAlphaComponent(0.06).cgColor,
                                                   UIColor.black.withAlphaComponent(0.35).cgColor] as CFArray,
                                          locations: [0, 1])!
                let center = CGPoint(x: g.sceneSize.width / 2, y: g.sceneSize.height / 2)
                c.drawRadialGradient(vignette, startCenter: center, startRadius: 0, endCenter: center,
                                     endRadius: max(g.sceneSize.width, g.sceneSize.height) * 0.7, options: [])
            }

            // Goals (drawn first so the pitch edge overlaps them).
            let lineWidth = markingLineWidth(g)
            for goal in goalRects(g, lineWidth: lineWidth) {
                c.setFillColor(UIColor.black.withAlphaComponent(0.35).cgColor)
                c.fill(goal)
                drawNet(in: goal, context: c, color: p.line.uiColor.withAlphaComponent(0.35))
                c.setStrokeColor(p.line.uiColor.cgColor)
                c.setLineWidth(lineWidth)
                c.stroke(goal.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
            }

            // Turf.
            let corner = turfCornerRadius(g, theme: theme)
            let turf = UIBezierPath(roundedRect: f, cornerRadius: corner)
            c.saveGState()
            turf.addClip()
            c.setFillColor(p.stripeA.uiColor.cgColor)
            c.fill(f)
            if p.stripes > 0 {
                let band = f.height / CGFloat(p.stripes * 2)
                c.setFillColor(p.stripeB.uiColor.cgColor)
                for i in stride(from: 1, to: p.stripes * 2, by: 2) {
                    c.fill(CGRect(x: f.minX, y: f.minY + CGFloat(i) * band, width: f.width, height: band))
                }
            }
            drawSurfaceDetail(theme: theme, palette: p, field: f, context: c, detail: detail)
            c.restoreGState()

            // Markings.
            drawMarkings(g, palette: p, theme: theme, context: c, glow: p.glow && detail == .classic)
        }
    }

    /// Only the line markings and the goal frames on a transparent bitmap, with
    /// no glow. HIGH draws it additively over the pitch on glowing themes, so
    /// the lines go above 1.0 and feed the bloom.
    static func pitchLinesImage(_ g: PitchGeometry, palette p: PitchPalette, theme: PitchTheme) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: g.sceneSize)
        return renderer.image { ctx in
            let c = ctx.cgContext
            let lineWidth = markingLineWidth(g)
            c.setStrokeColor(p.line.uiColor.cgColor)
            c.setLineWidth(lineWidth)
            for goal in goalRects(g, lineWidth: lineWidth) {
                c.stroke(goal.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
            }
            drawMarkings(g, palette: p, theme: theme, context: c, glow: false)
        }
    }

    // Geometry shared by `pitchImage` and `pitchLinesImage`, so the two can never drift apart.

    private static func markingLineWidth(_ g: PitchGeometry) -> CGFloat {
        max(2, g.markWidth * 0.011)
    }

    private static func turfCornerRadius(_ g: PitchGeometry, theme: PitchTheme) -> CGFloat {
        theme == .original ? 0 : g.markWidth * 0.05
    }

    /// Top and bottom goal mouths (UIKit coordinates).
    private static func goalRects(_ g: PitchGeometry, lineWidth: CGFloat) -> [CGRect] {
        let f = g.field
        let depth = min(f.minY - 2, PitchLayout.goalDepth + 2)
        let goalX = f.midX - g.goalWidth / 2
        let topGoal = CGRect(x: goalX, y: f.minY - depth, width: g.goalWidth, height: depth + lineWidth)
        let bottomGoal = CGRect(x: goalX, y: f.maxY - lineWidth, width: g.goalWidth, height: depth + lineWidth)
        return [topGoal, bottomGoal]
    }

    /// Touchline, halfway line, centre circle, penalty areas and corner arcs.
    private static func drawMarkings(_ g: PitchGeometry, palette p: PitchPalette, theme: PitchTheme,
                                     context c: CGContext, glow: Bool) {
        let f = g.field
        let lineWidth = markingLineWidth(g)
        let corner = turfCornerRadius(g, theme: theme)
        do {
            c.saveGState()
            if glow {
                c.setShadow(offset: .zero, blur: lineWidth * 4, color: p.line.uiColor.cgColor)
            }
            c.setStrokeColor(p.line.uiColor.cgColor)
            c.setFillColor(p.line.uiColor.cgColor)
            c.setLineWidth(lineWidth)
            c.setLineCap(.round)

            let inset = f.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
            c.addPath(UIBezierPath(roundedRect: inset, cornerRadius: max(0, corner - lineWidth / 2)).cgPath)
            c.strokePath()

            // Halfway line, centre circle and spot.
            c.move(to: CGPoint(x: f.minX, y: f.midY))
            c.addLine(to: CGPoint(x: f.maxX, y: f.midY))
            c.strokePath()
            let circleR = g.markWidth * 0.17
            c.strokeEllipse(in: CGRect(x: f.midX - circleR, y: f.midY - circleR, width: circleR * 2, height: circleR * 2))
            let spot = lineWidth * 1.6
            c.fillEllipse(in: CGRect(x: f.midX - spot, y: f.midY - spot, width: spot * 2, height: spot * 2))

            // Penalty areas at both ends (the goal-area rule judges this same box: `MatchEngine.penaltyArea`).
            let boxW = min(f.width * CGFloat(MatchEngine.penaltyAreaMaxWidth),
                           g.goalWidth * CGFloat(MatchEngine.penaltyAreaGoalWidths))
            let boxH = f.height * CGFloat(MatchEngine.penaltyAreaDepth)
            let sixW = g.goalWidth * 1.35
            let sixH = f.height * 0.05
            for top in [true, false] {
                let y = top ? f.minY : f.maxY - boxH
                c.stroke(CGRect(x: f.midX - boxW / 2, y: y, width: boxW, height: boxH))
                let sy = top ? f.minY : f.maxY - sixH
                c.stroke(CGRect(x: f.midX - sixW / 2, y: sy, width: sixW, height: sixH))
                // Penalty spot.
                let py = top ? f.minY + boxH * 0.72 : f.maxY - boxH * 0.72
                c.fillEllipse(in: CGRect(x: f.midX - spot * 0.8, y: py - spot * 0.8, width: spot * 1.6, height: spot * 1.6))
                // "D" arc.
                let arcR = g.markWidth * 0.12
                let arcY = top ? f.minY + boxH : f.maxY - boxH
                c.addArc(center: CGPoint(x: f.midX, y: py), radius: max(arcR, abs(arcY - py) + 1),
                         startAngle: 0, endAngle: .pi * 2, clockwise: false)
                c.saveGState()
                c.clip(to: top ? CGRect(x: f.minX, y: arcY, width: f.width, height: f.height)
                               : CGRect(x: f.minX, y: f.minY, width: f.width, height: arcY - f.minY))
                c.strokePath()
                c.restoreGState()
            }

            // Corner arcs.
            if theme == .original || corner < g.markWidth * 0.06 {
                let cr = g.markWidth * 0.035
                let corners: [(CGPoint, Double)] = [(CGPoint(x: f.minX, y: f.minY), 0), (CGPoint(x: f.maxX, y: f.minY), Double.pi / 2),
                                                    (CGPoint(x: f.maxX, y: f.maxY), Double.pi), (CGPoint(x: f.minX, y: f.maxY), Double.pi * 1.5)]
                for (pt, start) in corners {
                    c.addArc(center: pt, radius: cr + corner * 0.5, startAngle: CGFloat(start),
                             endAngle: CGFloat(start + .pi / 2), clockwise: false)
                    c.strokePath()
                }
            }
            c.restoreGState()
        }
    }

    private static func drawNet(in rect: CGRect, context c: CGContext, color: UIColor) {
        c.saveGState()
        c.clip(to: rect)
        c.setStrokeColor(color.cgColor)
        c.setLineWidth(1)
        let step: CGFloat = 6
        var x = rect.minX - rect.height
        while x < rect.maxX + rect.height {
            c.move(to: CGPoint(x: x, y: rect.minY))
            c.addLine(to: CGPoint(x: x + rect.height, y: rect.maxY))
            c.move(to: CGPoint(x: x + rect.height, y: rect.minY))
            c.addLine(to: CGPoint(x: x, y: rect.maxY))
            x += step
        }
        c.strokePath()
        c.restoreGState()
    }

    private static func drawSurfaceDetail(theme: PitchTheme, palette p: PitchPalette, field f: CGRect, context c: CGContext,
                                          detail: PitchDetail = .classic) {
        let fine = detail == .classic
        switch theme {
        case .synthwave:
            c.setStrokeColor(p.line.uiColor.withAlphaComponent(0.12).cgColor)
            c.setLineWidth(1)
            let step = f.width / 10
            var x = f.minX
            while x <= f.maxX { c.move(to: CGPoint(x: x, y: f.minY)); c.addLine(to: CGPoint(x: x, y: f.maxY)); x += step }
            var y = f.minY
            while y <= f.maxY { c.move(to: CGPoint(x: f.minX, y: y)); c.addLine(to: CGPoint(x: f.maxX, y: y)); y += step }
            c.strokePath()
        case .ice:
            c.setStrokeColor(UIColor.white.withAlphaComponent(0.6).cgColor)
            c.setLineWidth(0.7)
            var gen = SeededGenerator(seed: 7)
            for _ in 0..<70 {
                let x = f.minX + CGFloat.random(in: 0...f.width, using: &gen)
                let y = f.minY + CGFloat.random(in: 0...f.height, using: &gen)
                let len = CGFloat.random(in: 8...40, using: &gen)
                let a = CGFloat.random(in: -0.6...0.6, using: &gen)
                c.move(to: CGPoint(x: x, y: y))
                c.addLine(to: CGPoint(x: x + cos(a) * len, y: y + sin(a) * len))
            }
            c.strokePath()
            // Blue lines like a hockey rink.
            c.setFillColor(UIColor(red: 0.15, green: 0.35, blue: 0.85, alpha: 0.55).cgColor)
            for fy in [0.33, 0.67] {
                c.fill(CGRect(x: f.minX, y: f.minY + f.height * fy - 3, width: f.width, height: 6))
            }
        case .beach:
            guard fine else { break }
            var gen = SeededGenerator(seed: 11)
            for _ in 0..<900 {
                let x = f.minX + CGFloat.random(in: 0...f.width, using: &gen)
                let y = f.minY + CGFloat.random(in: 0...f.height, using: &gen)
                let dark = Bool.random(using: &gen)
                c.setFillColor((dark ? UIColor.brown.withAlphaComponent(0.18) : UIColor.white.withAlphaComponent(0.35)).cgColor)
                c.fillEllipse(in: CGRect(x: x, y: y, width: 1.6, height: 1.6))
            }
        case .night, .stadium:
            // Soft floodlight pools.
            let light = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [UIColor.white.withAlphaComponent(theme == .night ? 0.10 : 0.07).cgColor,
                                            UIColor.white.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
            for pt in [CGPoint(x: f.minX, y: f.minY), CGPoint(x: f.maxX, y: f.minY),
                       CGPoint(x: f.minX, y: f.maxY), CGPoint(x: f.maxX, y: f.maxY)] {
                c.drawRadialGradient(light, startCenter: pt, startRadius: 0, endCenter: pt,
                                     endRadius: f.width * 0.8, options: [])
            }
        case .original:
            break
        case .galaxy:
            var gen = SeededGenerator(seed: 5)
            let nebula = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                    colors: [UIColor(red: 0.55, green: 0.25, blue: 0.95, alpha: 0.35).cgColor,
                                             UIColor(red: 0.55, green: 0.25, blue: 0.95, alpha: 0).cgColor] as CFArray, locations: [0, 1])!
            for pt in [CGPoint(x: f.minX + f.width * 0.25, y: f.minY + f.height * 0.3),
                       CGPoint(x: f.maxX - f.width * 0.2, y: f.maxY - f.height * 0.25)] {
                c.drawRadialGradient(nebula, startCenter: pt, startRadius: 0, endCenter: pt, endRadius: f.width * 0.7, options: [])
            }
            for _ in 0..<(fine ? 160 : 0) {
                let x = f.minX + CGFloat.random(in: 0...f.width, using: &gen)
                let y = f.minY + CGFloat.random(in: 0...f.height, using: &gen)
                let r = CGFloat.random(in: 0.4...1.6, using: &gen)
                c.setFillColor(UIColor.white.withAlphaComponent(CGFloat.random(in: 0.3...0.95, using: &gen)).cgColor)
                c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            }
        case .volcano:
            var gen = SeededGenerator(seed: 13)
            c.setLineCap(.round)
            for _ in 0..<16 {
                var pt = CGPoint(x: f.minX + CGFloat.random(in: 0...f.width, using: &gen),
                                 y: f.minY + CGFloat.random(in: 0...f.height, using: &gen))
                let path = CGMutablePath()
                path.move(to: pt)
                for _ in 0..<5 {
                    pt.x += CGFloat.random(in: -30...30, using: &gen)
                    pt.y += CGFloat.random(in: -30...30, using: &gen)
                    path.addLine(to: pt)
                }
                c.addPath(path)
                c.setStrokeColor(UIColor(red: 1, green: 0.35, blue: 0.05, alpha: 0.18).cgColor)
                c.setLineWidth(7)
                c.strokePath()
                c.addPath(path)
                c.setStrokeColor(UIColor(red: 1, green: 0.6, blue: 0.15, alpha: 0.55).cgColor)
                c.setLineWidth(1.6)
                c.strokePath()
            }
        case .sakura:
            guard fine else { break }
            var gen = SeededGenerator(seed: 17)
            for _ in 0..<70 {
                let x = f.minX + CGFloat.random(in: 0...f.width, using: &gen)
                let y = f.minY + CGFloat.random(in: 0...f.height, using: &gen)
                let r = CGFloat.random(in: 2...4.5, using: &gen)
                let a = CGFloat.random(in: 0...(.pi), using: &gen)
                c.saveGState()
                c.translateBy(x: x, y: y)
                c.rotate(by: a)
                c.setFillColor(UIColor(red: 1, green: 0.75, blue: 0.82, alpha: CGFloat.random(in: 0.55...0.9, using: &gen)).cgColor)
                c.fillEllipse(in: CGRect(x: -r, y: -r * 0.55, width: r * 2, height: r * 1.1))
                c.restoreGState()
            }
        case .arcade:
            c.setStrokeColor(p.line.uiColor.withAlphaComponent(0.10).cgColor)
            c.setLineWidth(1)
            let step = f.width / 16
            var x = f.minX
            while x <= f.maxX { c.move(to: CGPoint(x: x, y: f.minY)); c.addLine(to: CGPoint(x: x, y: f.maxY)); x += step }
            var y = f.minY
            while y <= f.maxY { c.move(to: CGPoint(x: f.minX, y: y)); c.addLine(to: CGPoint(x: f.maxX, y: y)); y += step }
            c.strokePath()
            // Scanlines.
            c.setFillColor(UIColor.black.withAlphaComponent(0.18).cgColor)
            var sy = fine ? f.minY : f.maxY
            while sy < f.maxY { c.fill(CGRect(x: f.minX, y: sy, width: f.width, height: 1)); sy += 3 }
        }
    }

    // MARK: - Paddles

    static func paddleImage(team: TeamStyle, diameter d: CGFloat) -> UIImage {
        let size = CGSize(width: d, height: d)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let c = ctx.cgContext
            let rect = CGRect(origin: .zero, size: size)
            let primary = team.primary.uiColor
            let secondary = team.secondary.uiColor

            c.addEllipse(in: rect)
            c.clip()
            c.setFillColor(primary.cgColor)
            c.fill(rect)

            c.setFillColor(secondary.cgColor)
            switch team.pattern {
            case .solid:
                break
            case .stripes:
                let w = d / 7
                for i in stride(from: 1, to: 7, by: 2) { c.fill(CGRect(x: CGFloat(i) * w, y: 0, width: w, height: d)) }
            case .hoops:
                let h = d / 7
                for i in stride(from: 1, to: 7, by: 2) { c.fill(CGRect(x: 0, y: CGFloat(i) * h, width: d, height: h)) }
            case .halves:
                c.fill(CGRect(x: d / 2, y: 0, width: d / 2, height: d))
            case .ring:
                c.setStrokeColor(secondary.cgColor)
                c.setLineWidth(d * 0.09)
                c.strokeEllipse(in: rect.insetBy(dx: d * 0.2, dy: d * 0.2))
            case .star:
                c.addPath(starPath(center: CGPoint(x: d / 2, y: d / 2), outer: d * 0.3, inner: d * 0.13))
                c.fillPath()
            case .sash:
                c.saveGState()
                c.translateBy(x: d / 2, y: d / 2)
                c.rotate(by: -.pi / 4)
                c.fill(CGRect(x: -d, y: -d * 0.13, width: d * 2, height: d * 0.26))
                c.restoreGState()
            case .chevron:
                let path = CGMutablePath()
                path.move(to: CGPoint(x: 0, y: d * 0.28))
                path.addLine(to: CGPoint(x: d / 2, y: d * 0.62))
                path.addLine(to: CGPoint(x: d, y: d * 0.28))
                path.addLine(to: CGPoint(x: d, y: d * 0.5))
                path.addLine(to: CGPoint(x: d / 2, y: d * 0.84))
                path.addLine(to: CGPoint(x: 0, y: d * 0.5))
                path.closeSubpath()
                c.addPath(path)
                c.fillPath()
            case .checker:
                let n = 6
                let cell = d / CGFloat(n)
                for row in 0..<n {
                    for col in 0..<n where (row + col) % 2 == 0 {
                        c.fill(CGRect(x: CGFloat(col) * cell, y: CGFloat(row) * cell, width: cell, height: cell))
                    }
                }
            case .bolt:
                let path = CGMutablePath()
                path.move(to: CGPoint(x: d * 0.58, y: d * 0.08))
                path.addLine(to: CGPoint(x: d * 0.26, y: d * 0.56))
                path.addLine(to: CGPoint(x: d * 0.48, y: d * 0.56))
                path.addLine(to: CGPoint(x: d * 0.40, y: d * 0.92))
                path.addLine(to: CGPoint(x: d * 0.76, y: d * 0.42))
                path.addLine(to: CGPoint(x: d * 0.54, y: d * 0.42))
                path.closeSubpath()
                c.addPath(path)
                c.fillPath()
            }

            // Rim.
            c.setStrokeColor(UIColor.black.withAlphaComponent(0.28).cgColor)
            c.setLineWidth(d * 0.08)
            c.strokeEllipse(in: rect.insetBy(dx: d * 0.04, dy: d * 0.04))
            c.setStrokeColor(UIColor.white.withAlphaComponent(0.35).cgColor)
            c.setLineWidth(d * 0.02)
            c.strokeEllipse(in: rect.insetBy(dx: d * 0.085, dy: d * 0.085))

            // Raised handle in the middle (air-hockey mallet look).
            let knob = rect.insetBy(dx: d * 0.33, dy: d * 0.33)
            c.setFillColor(primary.cgColor)
            c.fillEllipse(in: knob)
            let knobShine = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                       colors: [UIColor.white.withAlphaComponent(0.65).cgColor,
                                                UIColor.white.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
            c.saveGState()
            c.addEllipse(in: knob)
            c.clip()
            c.drawRadialGradient(knobShine, startCenter: CGPoint(x: knob.midX - knob.width * 0.2, y: knob.midY - knob.height * 0.25),
                                 startRadius: 0, endCenter: CGPoint(x: knob.midX, y: knob.midY), endRadius: knob.width * 0.7, options: [])
            c.restoreGState()
            c.setStrokeColor(UIColor.black.withAlphaComponent(0.25).cgColor)
            c.setLineWidth(d * 0.025)
            c.strokeEllipse(in: knob)

            // Glassy highlight.
            let gloss = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [UIColor.white.withAlphaComponent(0.45).cgColor,
                                            UIColor.white.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
            c.drawLinearGradient(gloss, start: CGPoint(x: d / 2, y: 0), end: CGPoint(x: d / 2, y: d * 0.55), options: [])
        }
    }

    // MARK: - Balls

    static func ballImage(style: BallStyle, diameter d: CGFloat, accent: UIColor) -> UIImage {
        let size = CGSize(width: d, height: d)
        let format = UIGraphicsImageRendererFormat.preferred()
        if style == .pixel { format.scale = 1 }
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let c = ctx.cgContext
            let rect = CGRect(origin: .zero, size: size)
            let center = CGPoint(x: d / 2, y: d / 2)
            c.addEllipse(in: rect)
            c.clip()

            switch style {
            case .classic:
                c.setFillColor(UIColor.white.cgColor)
                c.fill(rect)
                c.setFillColor(UIColor(white: 0.08, alpha: 1).cgColor)
                c.addPath(polygonPath(center: center, radius: d * 0.2, sides: 5, rotation: -.pi / 2))
                c.fillPath()
                for i in 0..<5 {
                    let a = -CGFloat.pi / 2 + CGFloat(i) * 2 * .pi / 5 + .pi / 5
                    let pc = CGPoint(x: center.x + cos(a) * d * 0.5, y: center.y + sin(a) * d * 0.5)
                    c.addPath(polygonPath(center: pc, radius: d * 0.17, sides: 5, rotation: a + .pi / 2))
                    c.fillPath()
                }
                c.setStrokeColor(UIColor(white: 0.25, alpha: 1).cgColor)
                c.setLineWidth(max(0.8, d * 0.02))
                for i in 0..<5 {
                    let a = -CGFloat.pi / 2 + CGFloat(i) * 2 * .pi / 5
                    let inner = CGPoint(x: center.x + cos(a) * d * 0.2, y: center.y + sin(a) * d * 0.2)
                    c.move(to: inner)
                    c.addLine(to: CGPoint(x: center.x + cos(a) * d * 0.4, y: center.y + sin(a) * d * 0.4))
                }
                c.strokePath()
                shade(c, rect: rect)

            case .glow:
                let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [UIColor.white.cgColor, accent.cgColor, accent.withAlphaComponent(0.6).cgColor] as CFArray,
                                   locations: [0, 0.45, 1])!
                c.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: d / 2, options: [])

            case .tennis:
                c.setFillColor(UIColor(red: 0.84, green: 0.96, blue: 0.26, alpha: 1).cgColor)
                c.fill(rect)
                c.setStrokeColor(UIColor.white.cgColor)
                c.setLineWidth(d * 0.07)
                c.addArc(center: CGPoint(x: -d * 0.25, y: d / 2), radius: d * 0.55, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
                c.strokePath()
                c.addArc(center: CGPoint(x: d * 1.25, y: d / 2), radius: d * 0.55, startAngle: .pi / 2, endAngle: .pi * 1.5, clockwise: false)
                c.strokePath()
                shade(c, rect: rect)

            case .beach:
                let colors: [UIColor] = [.systemRed, .white, .systemYellow, .white, .systemBlue, .white]
                for (i, color) in colors.enumerated() {
                    let a0 = CGFloat(i) / 6 * .pi * 2
                    let a1 = CGFloat(i + 1) / 6 * .pi * 2
                    c.move(to: center)
                    c.addArc(center: center, radius: d, startAngle: a0, endAngle: a1, clockwise: false)
                    c.closePath()
                    c.setFillColor(color.cgColor)
                    c.fillPath()
                }
                c.setFillColor(UIColor.white.cgColor)
                c.fillEllipse(in: CGRect(x: center.x - d * 0.12, y: center.y - d * 0.12, width: d * 0.24, height: d * 0.24))
                shade(c, rect: rect)

            case .pixel:
                let n = 8
                let cell = d / CGFloat(n)
                for row in 0..<n {
                    for col in 0..<n {
                        let isDark = (row + col) % 2 == 0 && (row == 3 || row == 4 || col == 3 || col == 4)
                        c.setFillColor((isDark ? UIColor(white: 0.1, alpha: 1) : UIColor.white).cgColor)
                        c.fill(CGRect(x: CGFloat(col) * cell, y: CGFloat(row) * cell, width: cell + 0.5, height: cell + 0.5))
                    }
                }

            case .fire:
                let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [UIColor(red: 1, green: 0.98, blue: 0.75, alpha: 1).cgColor,
                                            UIColor(red: 1, green: 0.7, blue: 0.1, alpha: 1).cgColor,
                                            UIColor(red: 0.9, green: 0.2, blue: 0.05, alpha: 1).cgColor] as CFArray,
                                   locations: [0, 0.5, 1])!
                c.drawRadialGradient(g, startCenter: CGPoint(x: d * 0.45, y: d * 0.4), startRadius: 0,
                                     endCenter: center, endRadius: d / 2, options: [.drawsAfterEndLocation])

            case .gold:
                let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [UIColor(red: 1, green: 0.96, blue: 0.7, alpha: 1).cgColor,
                                            UIColor(red: 0.98, green: 0.78, blue: 0.2, alpha: 1).cgColor,
                                            UIColor(red: 0.62, green: 0.42, blue: 0.05, alpha: 1).cgColor] as CFArray,
                                   locations: [0, 0.55, 1])!
                c.drawRadialGradient(g, startCenter: CGPoint(x: d * 0.38, y: d * 0.32), startRadius: 0,
                                     endCenter: center, endRadius: d * 0.55, options: [.drawsAfterEndLocation])
                c.setStrokeColor(UIColor(red: 0.55, green: 0.36, blue: 0.02, alpha: 0.55).cgColor)
                c.setLineWidth(max(0.8, d * 0.03))
                c.addPath(polygonPath(center: center, radius: d * 0.2, sides: 5, rotation: -.pi / 2))
                c.strokePath()
                for i in 0..<5 {
                    let a = -CGFloat.pi / 2 + CGFloat(i) * 2 * .pi / 5
                    c.move(to: CGPoint(x: center.x + cos(a) * d * 0.2, y: center.y + sin(a) * d * 0.2))
                    c.addLine(to: CGPoint(x: center.x + cos(a) * d * 0.5, y: center.y + sin(a) * d * 0.5))
                }
                c.strokePath()

            case .ice:
                let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [UIColor.white.cgColor,
                                            UIColor(red: 0.73, green: 0.9, blue: 1, alpha: 1).cgColor,
                                            UIColor(red: 0.2, green: 0.55, blue: 0.9, alpha: 1).cgColor] as CFArray,
                                   locations: [0, 0.5, 1])!
                c.drawRadialGradient(g, startCenter: CGPoint(x: d * 0.4, y: d * 0.35), startRadius: 0,
                                     endCenter: center, endRadius: d * 0.55, options: [.drawsAfterEndLocation])
                c.setStrokeColor(UIColor.white.withAlphaComponent(0.85).cgColor)
                c.setLineWidth(max(0.7, d * 0.025))
                for i in 0..<6 {
                    let a = CGFloat(i) * .pi / 3
                    c.move(to: center)
                    c.addLine(to: CGPoint(x: center.x + cos(a) * d * 0.42, y: center.y + sin(a) * d * 0.42))
                }
                c.strokePath()

            case .galaxy:
                let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [UIColor(red: 0.95, green: 0.6, blue: 1, alpha: 1).cgColor,
                                            UIColor(red: 0.45, green: 0.2, blue: 0.85, alpha: 1).cgColor,
                                            UIColor(red: 0.06, green: 0.04, blue: 0.25, alpha: 1).cgColor] as CFArray,
                                   locations: [0, 0.45, 1])!
                c.drawRadialGradient(g, startCenter: CGPoint(x: d * 0.6, y: d * 0.4), startRadius: 0,
                                     endCenter: center, endRadius: d * 0.6, options: [.drawsAfterEndLocation])
                var gen = SeededGenerator(seed: 21)
                c.setFillColor(UIColor.white.cgColor)
                for _ in 0..<14 {
                    let x = CGFloat.random(in: 0...d, using: &gen)
                    let y = CGFloat.random(in: 0...d, using: &gen)
                    let r = CGFloat.random(in: 0.4...1.2, using: &gen) * max(0.6, d * 0.03)
                    c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                }

            case .eightBall:
                c.setFillColor(UIColor(white: 0.06, alpha: 1).cgColor)
                c.fill(rect)
                let disc = rect.insetBy(dx: d * 0.26, dy: d * 0.26)
                c.setFillColor(UIColor.white.cgColor)
                c.fillEllipse(in: disc)
                let font = UIFont.systemFont(ofSize: d * 0.32, weight: .black)
                let text = NSAttributedString(string: "8", attributes: [.font: font, .foregroundColor: UIColor.black])
                let ts = text.size()
                text.draw(at: CGPoint(x: center.x - ts.width / 2, y: center.y - ts.height / 2))
                shade(c, rect: rect)
            }
        }
    }

    private static func shade(_ c: CGContext, rect: CGRect) {
        let d = rect.width
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                           colors: [UIColor.white.withAlphaComponent(0.35).cgColor,
                                    UIColor.black.withAlphaComponent(0).cgColor,
                                    UIColor.black.withAlphaComponent(0.35).cgColor] as CFArray,
                           locations: [0, 0.5, 1])!
        c.drawRadialGradient(g, startCenter: CGPoint(x: d * 0.35, y: d * 0.3), startRadius: 0,
                             endCenter: CGPoint(x: d / 2, y: d / 2), endRadius: d * 0.55, options: [.drawsAfterEndLocation])
    }

    // MARK: - Small helpers

    static func softDot(diameter: CGFloat = 24) -> UIImage {
        let size = CGSize(width: diameter, height: diameter)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [UIColor.white.cgColor, UIColor.white.withAlphaComponent(0).cgColor] as CFArray,
                               locations: [0, 1])!
            let center = CGPoint(x: diameter / 2, y: diameter / 2)
            ctx.cgContext.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center,
                                             endRadius: diameter / 2, options: [])
        }
    }

    /// A white strip that fades out from its top edge: the centre-line warning band (tinted at runtime).
    static func fadeStrip(height: CGFloat = 46) -> UIImage {
        let size = CGSize(width: 4, height: height)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                     colors: [UIColor.white.withAlphaComponent(0.7).cgColor,
                                              UIColor.white.withAlphaComponent(0).cgColor] as CFArray,
                                     locations: [0, 1]) else { return }
            ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: height), options: [])
        }
    }

    /// A white ring used for the pooled hit-ripple sprites (tinted at runtime).
    static func ringImage(diameter d: CGFloat = 64, lineWidth: CGFloat = 4) -> UIImage {
        let size = CGSize(width: d, height: d)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let c = ctx.cgContext
            c.setStrokeColor(UIColor.white.cgColor)
            c.setLineWidth(lineWidth)
            c.strokeEllipse(in: CGRect(origin: .zero, size: size).insetBy(dx: lineWidth, dy: lineWidth))
        }
    }

    static func confettiPiece() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 10, height: 5)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 10, height: 5))
        }
    }

    static func shadowImage(diameter d: CGFloat) -> UIImage {
        let size = CGSize(width: d, height: d)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [UIColor.black.withAlphaComponent(0.45).cgColor,
                                        UIColor.black.withAlphaComponent(0).cgColor] as CFArray, locations: [0.55, 1])!
            let center = CGPoint(x: d / 2, y: d / 2)
            ctx.cgContext.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center,
                                             endRadius: d / 2, options: [])
        }
    }

    static func polygonPath(center: CGPoint, radius: CGFloat, sides: Int, rotation: CGFloat) -> CGPath {
        let path = CGMutablePath()
        for i in 0..<sides {
            let a = rotation + CGFloat(i) * 2 * .pi / CGFloat(sides)
            let p = CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius)
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        return path
    }

    static func starPath(center: CGPoint, outer: CGFloat, inner: CGFloat) -> CGPath {
        let path = CGMutablePath()
        for i in 0..<10 {
            let r = i % 2 == 0 ? outer : inner
            let a = -CGFloat.pi / 2 + CGFloat(i) * .pi / 5
            let p = CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r)
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        return path
    }
}

/// Deterministic RNG so procedural textures look the same every launch.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}
