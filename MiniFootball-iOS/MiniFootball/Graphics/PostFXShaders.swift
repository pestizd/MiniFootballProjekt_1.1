import simd

/// Uniforms of the composite pass. Mirrors `struct FXUniforms` in `PostFXShaders.source` field for field:
/// only `SIMD4<Float>` members (16 bytes, 16-byte aligned), so the Swift and the MSL layout are identical.
/// Positions are SCENE POINTS (y up) with the camera shake already subtracted; colours are gamma-encoded.
struct FXUniforms {
    /// Scene width, height in points; drawable width, height in pixels.
    var sizes: SIMD4<Float> = .zero
    /// Playing area: x, y, width, height.
    var field: SIMD4<Float> = .zero
    /// Time (s), goal pulse 0...1, reduce motion (0 / 1), passthrough (0 / 1).
    var timing: SIMD4<Float> = .zero
    /// Ball count, number of mowing bands (0 = flat), field corner radius, motion streak (0 / 1).
    var counts: SIMD4<Float> = .zero
    /// Bloom intensity, pulse gain, film grain amplitude, piece shading (0 / 1).
    var bloom: SIMD4<Float> = .zero
    /// Ambient, key strength, shadow direction x, y (normalised).
    var light: SIMD4<Float> = .zero
    /// Vignette, turf grain, ball light, paddle light.
    var finish: SIMD4<Float> = .zero
    /// Goal tint (rgb, already scaled by the pulse), additive light-pool gain.
    var goal: SIMD4<Float> = .zero
    /// Per paddle: centre x, y, drawn radius, press.
    var paddleA: (SIMD4<Float>, SIMD4<Float>) = (.zero, .zero)
    /// Per paddle: colour rgb, shadow height.
    var paddleC: (SIMD4<Float>, SIMD4<Float>) = (.zero, .zero)
    /// Per ball: centre x, y, radius, emissive.
    var ballA: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero)
    /// Per ball: velocity x, y (points / s), shaded in scene (0 / 1), speed as a fraction of 1500 pt/s.
    var ballB: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero)
    /// Per ball: light colour rgb, unused.
    var ballC: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero)
    /// Per shockwave: centre x, y, age (s, negative = off), strength.
    var waveA: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
    /// Per shockwave: colour rgb, unused.
    var waveC: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)

    /// 29 x float4. Checked against `MemoryLayout<FXUniforms>.stride` in DEBUG.
    static let expectedStride = 29 * 16
}

/// Uniforms of the bloom passes (`fx_prefilter`, `fx_down`, `fx_up`). Mirrors `struct BlurUniforms`.
struct BlurUniforms {
    /// 1 / source width, 1 / source height, unused, unused.
    var texel: SIMD4<Float> = .zero
    /// Threshold, knee, unused, unused (prefilter only).
    var params: SIMD4<Float> = .zero

    static let expectedStride = 2 * 16
}

/// Metal Shading Language source of the HIGH tier's post chain, compiled at runtime
/// (`MTLDevice.makeLibrary(source:)`): the Metal Toolchain is not part of this project's build.
enum PostFXShaders {
    static let vertexName = "fx_vertex"
    static let prefilterName = "fx_prefilter"
    static let downName = "fx_down"
    static let upName = "fx_up"
    static let compositeName = "fx_composite"

    static let source: String = """
    #include <metal_stdlib>
    using namespace metal;

    // ---- Mirrors of the Swift structs in PostFXShaders.swift (float4 members only) ----

    struct FXUniforms {
        float4 sizes;       // scene W, H (points); drawable W, H (pixels)
        float4 field;       // x, y, w, h
        float4 timing;      // time, goal pulse, reduce motion, passthrough
        float4 counts;      // ball count, mowing bands, field corner radius, streak
        float4 bloom;       // intensity, pulse gain, grain amplitude, piece shading
        float4 light;       // ambient, key, shadow dir x, y
        float4 finish;      // vignette, turf grain, ball light, paddle light
        float4 goal;        // goal tint rgb, light-pool gain
        float4 paddleA[2];  // centre, drawn radius, press
        float4 paddleC[2];  // colour, shadow height
        float4 ballA[3];    // centre, radius, emissive
        float4 ballB[3];    // velocity, shaded in scene, speed fraction
        float4 ballC[3];    // colour, unused
        float4 waveA[4];    // centre, age, strength
        float4 waveC[4];    // colour, unused
    };

    struct BlurUniforms {
        float4 texel;       // 1 / source size
        float4 params;      // threshold, knee
    };

    struct FSVertex {
        float4 position [[position]];
        float2 uv;
    };

    // One triangle that covers the target. uv (0, 0) is the top-left texel.
    vertex FSVertex fx_vertex(uint vid [[vertex_id]]) {
        float2 p = float2(float((vid << 1) & 2), float(vid & 2));
        FSVertex o;
        o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        o.uv = float2(p.x, 1.0 - p.y);
        return o;
    }

    static inline float fx_luma(float3 c) {
        return dot(c, float3(0.2126, 0.7152, 0.0722));
    }

    // ---- Bloom ----

    // Scene (gamma-encoded, unclamped) -> first bloom level: threshold with a soft knee, squared to
    // approximately linear light, 4 bilinear taps weighted against fireflies (Karis).
    fragment float4 fx_prefilter(FSVertex in [[stage_in]],
                                 texture2d<float> src [[texture(0)]],
                                 sampler smp [[sampler(0)]],
                                 constant BlurUniforms &u [[buffer(0)]]) {
        float2 t = u.texel.xy;
        float threshold = u.params.x;
        float knee = max(u.params.y, 1e-4);
        float3 acc = float3(0.0);
        float wsum = 0.0;
        for (int i = 0; i < 4; ++i) {
            float2 o = float2((i & 1) ? 1.0 : -1.0, (i & 2) ? 1.0 : -1.0) * t;
            float3 c = clamp(src.sample(smp, in.uv + o).rgb, 0.0, 8.0);
            float br = max(c.r, max(c.g, c.b));
            float soft = clamp(br - threshold + knee, 0.0, 2.0 * knee);
            soft = soft * soft / (4.0 * knee);
            float contribution = max(soft, br - threshold) / max(br, 1e-4);
            float3 lin = c * c * contribution;
            float w = 1.0 / (1.0 + fx_luma(lin));
            acc += lin * w;
            wsum += w;
        }
        return float4(acc / max(wsum, 1e-4), 1.0);
    }

    // Dual-Kawase downsample (5 taps).
    fragment float4 fx_down(FSVertex in [[stage_in]],
                            texture2d<float> src [[texture(0)]],
                            sampler smp [[sampler(0)]],
                            constant BlurUniforms &u [[buffer(0)]]) {
        float2 t = u.texel.xy;
        float3 c = src.sample(smp, in.uv).rgb * 4.0;
        c += src.sample(smp, in.uv + float2(-t.x, -t.y)).rgb;
        c += src.sample(smp, in.uv + float2( t.x, -t.y)).rgb;
        c += src.sample(smp, in.uv + float2(-t.x,  t.y)).rgb;
        c += src.sample(smp, in.uv + float2( t.x,  t.y)).rgb;
        return float4(c * 0.125, 1.0);
    }

    // Dual-Kawase upsample (8 taps). Blended additively onto the level above.
    fragment float4 fx_up(FSVertex in [[stage_in]],
                          texture2d<float> src [[texture(0)]],
                          sampler smp [[sampler(0)]],
                          constant BlurUniforms &u [[buffer(0)]]) {
        float2 h = u.texel.xy * 0.5;
        float3 c = src.sample(smp, in.uv + float2(-2.0 * h.x, 0.0)).rgb;
        c += src.sample(smp, in.uv + float2( 2.0 * h.x, 0.0)).rgb;
        c += src.sample(smp, in.uv + float2(0.0, -2.0 * h.y)).rgb;
        c += src.sample(smp, in.uv + float2(0.0,  2.0 * h.y)).rgb;
        c += src.sample(smp, in.uv + float2(-h.x,  h.y)).rgb * 2.0;
        c += src.sample(smp, in.uv + float2( h.x,  h.y)).rgb * 2.0;
        c += src.sample(smp, in.uv + float2(-h.x, -h.y)).rgb * 2.0;
        c += src.sample(smp, in.uv + float2( h.x, -h.y)).rgb * 2.0;
        return float4(c / 12.0, 1.0);
    }

    // ---- Composite ----

    static inline float fx_ign(float2 p) {
        return fract(52.9829189 * fract(dot(p, float2(0.06711056, 0.00583715))));
    }

    static inline float fx_hash(float2 p) {
        float3 q = fract(float3(p.xyx) * 0.1031);
        q += dot(q, q.yzx + 33.33);
        return fract((q.x + q.y) * q.z);
    }

    // Soft disc: 1 inside `radius`, 0 outside, `penumbra` wide.
    static inline float fx_soft(float d, float radius, float penumbra) {
        return 1.0 - smoothstep(radius - penumbra * 0.5, radius + penumbra * 0.5, d);
    }

    fragment float4 fx_composite(FSVertex in [[stage_in]],
                                 texture2d<float> scene [[texture(0)]],
                                 texture2d<float> bloomTex [[texture(1)]],
                                 texture2d<float> noiseTex [[texture(2)]],
                                 sampler clampSmp [[sampler(0)]],
                                 sampler repeatSmp [[sampler(1)]],
                                 constant FXUniforms &u [[buffer(0)]]) {
        float2 uv = in.uv;
        if (u.timing.w > 0.5) {
            // -qaFXPassthrough: the scene exactly as SpriteKit drew it.
            return float4(saturate(scene.sample(clampSmp, uv).rgb), 1.0);
        }

        float2 size = max(u.sizes.xy, float2(1.0));
        float2 toUV = float2(1.0 / size.x, -1.0 / size.y);      // points (y up) -> uv delta
        float2 S = float2(uv.x, 1.0 - uv.y) * size;             // this pixel, in points
        float2 dir = u.light.zw;
        int ballCount = min(int(u.counts.x + 0.5), 3);

        // 1. Shockwaves: a ring that travels outwards and pushes the image along its radius.
        float2 offset = float2(0.0);
        float3 waveTint = float3(0.0);
        if (u.timing.z < 0.5) {
            for (int i = 0; i < 4; ++i) {
                float age = u.waveA[i].z;
                if (age < 0.0 || age > 0.9) { continue; }
                float2 d = S - u.waveA[i].xy;
                float len = length(d);
                float x = (len - 1100.0 * age) / 46.0;
                float fade = u.waveA[i].w * exp(-3.5 * age) * exp(-x * x);
                offset += d / max(len, 1e-3) * (7.0 * fade);
                waveTint += u.waveC[i].rgb * (0.05 * fade);
            }
            float ol = length(offset);
            if (ol > 8.0) { offset *= 8.0 / ol; }
        }

        // 2. Scene sample at the displaced position (chromatic split on the wave front only).
        float2 P = S - offset;
        float2 uvP = uv - offset * toUV;
        float3 c;
        if (dot(offset, offset) > 1e-4) {
            c.r = scene.sample(clampSmp, uv - offset * 1.25 * toUV).r;
            c.g = scene.sample(clampSmp, uvP).g;
            c.b = scene.sample(clampSmp, uv - offset * 0.75 * toUV).b;
        } else {
            c = scene.sample(clampSmp, uv).rgb;
        }
        c = max(c, 0.0);

        // 3. Motion streak behind fast balls.
        if (u.counts.w > 0.5) {
            for (int i = 0; i < ballCount; ++i) {
                if (u.ballB[i].w <= 0.35) { continue; }
                float2 v = u.ballB[i].xy;
                float speed = length(v);
                float2 vh = v / max(speed, 1e-3);
                float tail = speed * 0.014;
                float r = u.ballA[i].z * 0.95;
                float2 rel = P - u.ballA[i].xy;
                float along = dot(rel, -vh);
                float2 nearest = -vh * clamp(along, 0.0, tail);
                float dist = length(rel - nearest);
                if (dist < r) {
                    float3 acc = float3(0.0);
                    for (int k = 1; k <= 6; ++k) {
                        float2 stp = vh * (tail * 0.5 * float(k) / 6.0);
                        acc += scene.sample(clampSmp, uvP + stp * toUV).rgb;
                    }
                    acc = max(acc / 6.0, 0.0);
                    float w = smoothstep(0.15 * r, 1.05 * r, along) * (1.0 - smoothstep(0.55 * r, r, dist));
                    c = mix(c, acc, 0.5 * w);
                }
            }
        }

        // 4-8. Discs: mask, lights and shadows they throw on the ground, shading on the pieces themselves.
        float2 fieldCentre = u.field.xy + u.field.zw * 0.5;
        float halfDiagonal = max(length(u.field.zw) * 0.5, 1.0);
        float falloff = 1.0 - smoothstep(0.2, 1.0, length(P - fieldCentre) / halfDiagonal);
        float3 lightSum = float3(u.light.x + u.light.y * falloff);
        float3 pool = float3(0.0);
        float disc = 0.0;
        float paddleCov = 0.0;
        float shadow = 0.0;
        float pieceMul = 1.0;
        float3 pieceAdd = float3(0.0);
        bool shadePieces = u.bloom.w > 0.5;

        for (int i = 0; i < 2; ++i) {
            float R = u.paddleA[i].z;
            if (R <= 0.0) { continue; }
            float2 rel = P - u.paddleA[i].xy;
            float d = length(rel);
            float cov = saturate(R - d + 0.5);
            disc = max(disc, cov);
            paddleCov = max(paddleCov, cov);
            float3 pl = u.paddleC[i].rgb * (u.finish.w / (1.0 + d * d / (4.84 * R * R)));
            lightSum += pl;
            pool += pl;
            shadow += 0.38 * fx_soft(length(rel - dir * u.paddleC[i].w), R * 1.02, R * 0.35);
            shadow += 0.25 * (1.0 - smoothstep(R, R * 1.25, d));
            if (shadePieces && cov > 0.0) {
                float2 n = rel / max(d, 1e-3);
                float bevel = smoothstep(0.80, 0.98, d / R);
                float3 add = float3(bevel * 0.14 * dot(n, -dir));
                for (int j = 0; j < ballCount; ++j) {
                    float e = u.ballA[j].w;
                    if (e <= 0.0) { continue; }
                    float2 tb = u.ballA[j].xy - u.paddleA[i].xy;
                    float db = length(tb);
                    float facing = max(0.0, dot(n, tb / max(db, 1e-3)));
                    add += u.ballC[j].rgb * (0.20 * e * bevel * facing / (1.0 + db * db / (36.0 * R * R)));
                }
                pieceAdd += add * cov;
            }
        }

        for (int i = 0; i < ballCount; ++i) {
            float r = u.ballA[i].z;
            if (r <= 0.0) { continue; }
            float e = u.ballA[i].w;
            float2 rel = P - u.ballA[i].xy;
            float d = length(rel);
            float cov = saturate(r - d + 0.5);
            disc = max(disc, cov);
            float sf = min(u.ballB[i].w, 1.0);
            float3 bl = u.ballC[i].rgb * (u.finish.z * (0.4 + 0.6 * e + 0.5 * sf) / (1.0 + d * d / (30.25 * r * r)));
            lightSum += bl;
            pool += bl * e;
            shadow += 0.38 * fx_soft(length(rel - dir * (0.5 * r)), r * 1.02, r * 0.35);
            shadow += 0.25 * (1.0 - smoothstep(r, r * 1.25, d));
            if (shadePieces && cov > 0.0 && u.ballB[i].z < 0.5) {
                float t = min(d / r, 1.0);
                float z = sqrt(max(1.0 - t * t, 0.0));
                pieceMul *= mix(1.0, 0.72 + 0.28 * z, cov);
                if (e < 0.5) {
                    float3 n3 = normalize(float3(rel / r, z + 1e-3));
                    float3 l3 = normalize(float3(-dir * 0.6, 0.8));
                    pieceAdd += float3(cov * 0.25 * pow(max(0.0, dot(n3, l3)), 24.0));
                }
            }
        }

        // 5. Ground light, in approximately linear space.
        float3 ground = c * c;
        ground = ground * lightSum + pool * u.goal.w;
        ground = sqrt(max(ground, 0.0));

        // 6. Turf grain, inside the (rounded) playing area only.
        if (u.finish.y > 0.0) {
            float2 q = abs(P - fieldCentre) - (u.field.zw * 0.5 - u.counts.z);
            float sd = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - u.counts.z;
            float inside = saturate(0.5 - sd);
            // Painted lines and pale surfaces stay clean: grain on near-white reads as dirt.
            float paint = smoothstep(0.60, 0.85, min(c.r, min(c.g, c.b)));
            float weight = inside * (1.0 - paint);
            if (weight > 0.0) {
                float2 g = P - u.field.xy;
                // Short upright blades (about 1 x 4 pt) over a faint, larger mottle.
                float2 nuv = g * float2(1.0, 0.25);
                if (u.counts.y > 0.5) {
                    float band = floor(g.y * u.counts.y / max(u.field.w, 1.0));
                    if (fmod(band, 2.0) > 0.5) { nuv = float2(97.0 - nuv.x, nuv.y + 41.0); }
                }
                float n = noiseTex.sample(repeatSmp, nuv / 256.0).r * 0.7
                        + noiseTex.sample(repeatSmp, (g * float2(1.0 / 7.0, 1.0 / 23.0) + 13.0) / 256.0).r * 0.3;
                ground *= 1.0 + u.finish.y * (n - 0.5) * 2.0 * weight;
            }
        }

        // 7. Shadows and contact occlusion.
        ground *= 1.0 - min(shadow, 0.6);

        // 8. Pieces keep their own colours, plus bevel / sphere shading.
        float3 piece = c * pieceMul + pieceAdd;
        c = mix(ground, piece, disc);

        // 9. Bloom.
        float3 b = max(bloomTex.sample(clampSmp, uvP).rgb, 0.0);
        float pulse = u.timing.y;
        // Over-bright colours (emissive lines and cores) are pulled half-way back along their own hue
        // before clipping; a plain clip turns every neon line white.
        float peak = max(c.r, max(c.g, c.b));
        float3 sc = saturate(mix(c, c / max(peak, 1.0), 0.5));
        // Paddles are not light sources: most of the glow is kept off their faces so the kit stays readable.
        float bloomGain = u.bloom.x * (1.0 + u.bloom.y * pulse) * (1.0 - 0.8 * paddleCov);
        c = sc + sqrt(b) * bloomGain * (1.0 - 0.75 * sc);
        c += u.goal.rgb + waveTint;

        // 10. Vignette.
        // Normalised to the screen, not to its width: on a tall phone the goals must stay bright,
        // only the corners take the full darkening.
        float2 vq = (uv - 0.5) * 2.0;
        c *= 1.0 - u.finish.x * smoothstep(0.70, 1.42, length(vq));

        // 11. Dither (always) and film grain (full level only).
        float2 px = in.position.xy;
        c += (fx_ign(px) - 0.5) / 255.0;
        if (u.bloom.z > 0.0) {
            c += (fx_hash(px + fract(u.timing.x * 7.31) * 311.0) - 0.5) * 2.0 * u.bloom.z;
        }

        return float4(saturate(c), 1.0);
    }
    """
}
