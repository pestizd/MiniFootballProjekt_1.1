import simd

/// Per-theme look of the Metal post chain (HIGH tier). Starting values: WP2 tunes them by screenshot.
struct FXTuning {
    /// How much of the blurred highlights is added back.
    var bloomIntensity: Float
    /// Brightness (0...1, gamma-encoded) above which a pixel starts to bloom.
    var bloomThreshold: Float
    /// Light every pitch pixel receives.
    var ambient: Float
    /// Extra light at the centre of the pitch, falling off to the corners.
    var key: Float
    /// Direction shadows fall in: scene points, y up, not normalised.
    var shadowDirection: SIMD2<Float>
    /// Darkening of the screen corners (0 = none).
    var vignette: Float
    /// Strength of the fine turf / surface grain (0 = none).
    var turfGrain: Float
    /// How strongly a ball lights the pitch around it.
    var ballLight: Float

    static func tuning(for theme: PitchTheme) -> FXTuning {
        switch theme {
        case .stadium:
            // Daylight pitches: most of the pitch lies outside the key light, so `ambient` sets how bright
            // the white lines stay. Lower values turn them grey towards the goals.
            return FXTuning(bloomIntensity: 0.35, bloomThreshold: 0.92, ambient: 0.94, key: 0.14,
                            shadowDirection: SIMD2(0.35, -0.60), vignette: 0.10, turfGrain: 0.07, ballLight: 0.10)
        case .night:
            return FXTuning(bloomIntensity: 0.80, bloomThreshold: 0.80, ambient: 0.78, key: 0.28,
                            shadowDirection: SIMD2(0.30, -0.60), vignette: 0.28, turfGrain: 0.06, ballLight: 0.35)
        case .synthwave:
            return FXTuning(bloomIntensity: 0.95, bloomThreshold: 0.70, ambient: 0.80, key: 0.20,
                            shadowDirection: SIMD2(0.25, -0.50), vignette: 0.30, turfGrain: 0, ballLight: 0.55)
        case .ice:
            // A white surface shows every bit of darkening as grey: almost flat light, no grain.
            return FXTuning(bloomIntensity: 0.30, bloomThreshold: 0.95, ambient: 0.98, key: 0.05,
                            shadowDirection: SIMD2(0.30, -0.55), vignette: 0.06, turfGrain: 0, ballLight: 0.10)
        case .beach:
            return FXTuning(bloomIntensity: 0.25, bloomThreshold: 0.95, ambient: 0.96, key: 0.08,
                            shadowDirection: SIMD2(0.45, -0.60), vignette: 0.08, turfGrain: 0.06, ballLight: 0.05)
        case .original:
            return FXTuning(bloomIntensity: 0.30, bloomThreshold: 0.92, ambient: 0.94, key: 0.12,
                            shadowDirection: SIMD2(0.35, -0.60), vignette: 0.10, turfGrain: 0.07, ballLight: 0.10)
        case .galaxy:
            return FXTuning(bloomIntensity: 0.95, bloomThreshold: 0.70, ambient: 0.78, key: 0.22,
                            shadowDirection: SIMD2(0.30, -0.50), vignette: 0.32, turfGrain: 0, ballLight: 0.60)
        case .volcano:
            return FXTuning(bloomIntensity: 0.90, bloomThreshold: 0.72, ambient: 0.78, key: 0.24,
                            shadowDirection: SIMD2(0.30, -0.50), vignette: 0.34, turfGrain: 0.04, ballLight: 0.55)
        case .sakura:
            return FXTuning(bloomIntensity: 0.30, bloomThreshold: 0.94, ambient: 0.95, key: 0.10,
                            shadowDirection: SIMD2(0.35, -0.60), vignette: 0.08, turfGrain: 0.05, ballLight: 0.08)
        case .arcade:
            return FXTuning(bloomIntensity: 0.90, bloomThreshold: 0.72, ambient: 0.80, key: 0.20,
                            shadowDirection: SIMD2(0.25, -0.50), vignette: 0.30, turfGrain: 0, ballLight: 0.55)
        }
    }
}
