import SpriteKit
import simd

/// Switches for the HIGH-only scene content.
enum HighTuning {
    /// The Classic ball is drawn as a rolling 3D sphere on HIGH. `false` keeps the 2D sprite.
    static let rollingBallEnabled = true
    /// Largest turn of the rolling ball in one frame (radians), so a respawn does not spin it wildly.
    static let maxRollPerFrame: Float = 0.6
    /// Opacity of the additive line overlay on glowing pitches.
    static let emissiveLinesAlpha: CGFloat = 0.55
    /// Opacity of the additive core on self-lit balls.
    static let emissiveCoreAlpha: CGFloat = 0.6
}

/// Shaders used by the scene on the HIGH tier.
@MainActor
enum HighMaterials {
    /// White football with 12 dark caps (at the vertices of an icosahedron), lit
    /// from the theme's key-light direction, with an anti-aliased edge.
    ///
    /// SpriteKit rewrites `gl_FragColor = X;` into `return X;`, so the shader
    /// must assign `gl_FragColor` exactly once, as its last statement, and must
    /// not contain `return`. Otherwise it fails to compile and the ball is drawn
    /// as a plain quad.
    private static let rollingBallSource = """
    void main() {
        vec2 p = v_tex_coord * 2.0 - 1.0;
        float r2 = dot(p, p);
        float inside = 1.0 - smoothstep(0.94, 1.0, r2);
        vec3 n = vec3(p, sqrt(max(0.0, 1.0 - r2)));
        vec3 q = n + 2.0 * cross(a_rot.xyz, cross(a_rot.xyz, n) + a_rot.w * n);
        vec3 a = abs(q);
        float m = max(max(a.y + 1.618 * a.z, a.x + 1.618 * a.y), 1.618 * a.x + a.z) / 1.902;
        float cap = smoothstep(0.93, 0.95, m);
        float diffuse = 0.38 + 0.62 * max(0.0, dot(n, normalize(u_light)));
        float spec = pow(max(0.0, dot(n, normalize(u_light + vec3(0.0, 0.0, 1.0)))), 40.0) * 0.35;
        vec3 c = mix(vec3(0.96), vec3(0.07), cap) * diffuse + vec3(spec);
        gl_FragColor = vec4(c, 1.0) * inside;
    }
    """

    private static let lightUniform = SKUniform(name: "u_light", vectorFloat3: SIMD3<Float>(-0.35, 0.6, 1.1))

    /// One instance for every rolling ball; each sprite carries its own `a_rot`.
    private static let rollingBall: SKShader = {
        let shader = SKShader(source: rollingBallSource)
        shader.attributes = [SKAttribute(name: "a_rot", type: .vectorFloat4)]
        shader.uniforms = [lightUniform]
        return shader
    }()

    /// The rolling-ball shader, lit for `theme` (the light sits opposite the direction shadows fall in).
    static func rollingBallShader(for theme: PitchTheme) -> SKShader {
        let dir = FXTuning.tuning(for: theme).shadowDirection
        lightUniform.vectorFloat3Value = SIMD3<Float>(-dir.x, -dir.y, 1.1)
        return rollingBall
    }

    /// The shader attribute for an orientation: the conjugate, because the
    /// shader turns the surface normal back into the ball's own frame.
    static func rotationAttribute(_ orientation: simd_quatf) -> SIMD4<Float> {
        SIMD4<Float>(-orientation.imag.x, -orientation.imag.y, -orientation.imag.z, orientation.real)
    }
}
