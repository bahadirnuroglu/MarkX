import Foundation

/// The lens from the logo film, as a shader: a disc of rippling glass that shows the X magnified
/// until its arms touch the rim, with blue fringes where they meet it. Everything inside is
/// measured against the rim, so the lens looks the same whether it is small or fills the window.
enum LensShader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct VOut { float4 pos [[position]]; };

    vertex VOut lens_vertex(uint vid [[vertex_id]]) {
        float2 p[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
        VOut o; o.pos = float4(p[vid], 0.0, 1.0); return o;
    }

    struct Uniforms {
        float2 size;      // drawable, pixels
        float fit;        // pixels per film pixel
        float radius;     // rim, in film pixels
        float reach;      // film pixels of the mark that reach the rim (how magnified it is)
        float ripple;     // how hard the glass bends, in rim units
        float phase;      // the ripples travel outward as this grows
        float tint;       // the grey of the glass, 0 to 1
        float rim;        // the bright line at the edge, 0 to 1
        float fringe;     // blue split at the rim, 0 to 1
        float settle;     // 0 while the lens is up, 1 once only the plain mark is left
        float thin;       // the arms drawing in at the end, 0 to 1
        float spare;
        float eye;        // the rings at the centre, 0 to 1
    };

    static float mark(texture2d<float> tex, sampler s, float2 film) {
        float2 uv = float2(0.5, 0.5) + film / float2(1920.0, 1080.0);
        if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) { return 0.0; }
        return tex.sample(s, uv).g;
    }

    fragment float4 lens_fragment(float4 pos [[position]], texture2d<float> tex [[texture(0)]], constant Uniforms &u [[buffer(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float2 film = (pos.xy - u.size * 0.5) / u.fit;      // film pixels from the centre
        float r = length(film);
        float2 n = r > 0.0001 ? film / r : float2(0.0);
        float q = r / u.radius;                                  // 0 centre, 1 rim

        // Concentric ripples travelling outward.
        float rings = sin(6.2831853 * 3.1 * q - u.phase);
        float bend = u.ripple * rings * (0.7 + 1.6 * exp(-q * 5.0));
        float2 lensPoint = n * max(0.0, q + bend);               // where this pixel looks, in rim units

        // Through the glass the mark is a plain cross whose arms run out to the rim, widening as they go.
        float off = abs(abs(lensPoint.x) - abs(lensPoint.y)) * 0.70710678;
        // In the film the arms keep one width (46 film pixels a side) as the lens grows; past the
        // film's own size they grow with the lens, so they still look like arms across a whole window.
        float halfWidth = max(46.0, 0.215 * u.radius) / u.radius * (0.74 + 0.28 * q) * (1.0 - 0.94 * u.thin);
        float soft = 0.012 + 1.5 / u.radius;
        // Blue bends more than red out at the edge: the fringe where the arms meet the rim.
        // As the arms draw in at the end, the colours split along their whole length.
        float edge = max(smoothstep(0.62, 1.0, q) * u.fringe, u.thin * 1.6);
        float red   = 1.0 - smoothstep(halfWidth * (1.0 - 0.16 * edge) - soft, halfWidth * (1.0 - 0.16 * edge) + soft, off);
        float green = 1.0 - smoothstep(halfWidth * (1.0 + 0.10 * edge) - soft, halfWidth * (1.0 + 0.10 * edge) + soft, off);
        float blue  = 1.0 - smoothstep(halfWidth * (1.0 + 0.30 * edge) - soft, halfWidth * (1.0 + 0.30 * edge) + soft, off);
        float3 seen = float3(red * 0.91, green * 0.94, blue * 0.97);

        // The eye of the ripple: a few soft rings over the middle of the cross, there only while the lens is young.
        float eyeSize = 40.0 / u.radius;
        float eye = (1.0 - smoothstep(eyeSize * 0.85, eyeSize * 1.1, q)) * u.eye;
        float eyeRings = 0.5 + 0.5 * cos(6.2831853 * q / (eyeSize * 0.42) + u.phase * 0.6);
        float3 pupil = mix(float3(0.13, 0.14, 0.17), float3(0.74, 0.76, 0.80), smoothstep(0.25, 0.75, eyeRings));
        pupil = mix(pupil, float3(0.12, 0.13, 0.16), smoothstep(eyeSize * 0.72, eyeSize * 0.9, q));
        seen = mix(seen, pupil, eye);

        // The glass itself: dark blue-grey, the rings catching a little light.
        float glass = u.tint * (0.175 + 0.030 * rings * smoothstep(0.1, 0.6, q) - 0.035 * q);
        float3 lens = max(seen, float3(glass, glass * 1.04, glass * 1.20));
        // A fine double line where the glass ends, a soft halo just outside it, and nothing beyond.
        float line = smoothstep(0.966, 0.980, q) - smoothstep(0.986, 0.996, q);
        lens += float3(0.55, 0.64, 0.85) * line * u.rim * 0.8;
        float inside = 1.0 - smoothstep(0.994, 1.004, q);
        float halo = exp(-max(0.0, r - u.radius) / (10.0 + 0.05 * u.radius)) * (1.0 - inside);
        lens = lens * inside + float3(0.10, 0.13, 0.24) * halo * u.rim;

        // What is left when the lens lets go: the mark at its own size, wobbling to rest.
        float calm = u.ripple * sin(6.2831853 * r / 38.0 - u.phase) * 0.9;
        float3 rest = float3(mark(tex, s, film * (1.0 + calm)));
        float3 color = max(lens * (1.0 - smoothstep(0.45, 1.0, u.thin)), rest * u.settle);
        return float4(color, 1.0);
    }
    """

    struct Uniforms {
        var size: SIMD2<Float> = .zero
        var fit: Float = 1
        var radius: Float = 100
        var reach: Float = 88
        var ripple: Float = 0
        var phase: Float = 0
        var tint: Float = 1
        var rim: Float = 1
        var fringe: Float = 0
        var settle: Float = 0
        var thin: Float = 0
        var spare: Float = 0
        var eye: Float = 0
    }

    /// Film seconds: the lens appears, grows past the corners, lets go, and the mark comes to rest.
    static let begins = 1.483, letsGo = 2.45, rests = 3.0

    /// The whole motion as numbers, for a film time and the distance (film pixels) to the far corner.
    static func uniforms(at t: Double, corner: Double) -> Uniforms {
        var u = Uniforms()
        let grow = max(0, t - begins)
        // In the film the rim runs out at a steady 390 a second (89 → 213). It keeps that start,
        // then picks up speed so it is past the far corner when the lens lets go.
        let span = letsGo - begins
        let tau = min(grow, span)
        let extra = (corner * 1.06 - 89 - 390 * span) / pow(span, 3)
        let radius = 89 + 390 * tau + max(0, extra) * pow(tau, 3)
        u.radius = Float(radius)
        u.phase = Float(grow * 15)
        u.reach = 92
        u.ripple = 0.075
        u.eye = Float(1 - min(1, max(0, (t - 1.72) / 0.16)))
        u.tint = 1
        u.rim = Float(max(0, 1 - max(0, t - (letsGo - 0.12)) / 0.12))
        u.fringe = Float(min(1, grow / 0.30))
        if t > letsGo {
            // The release: the glass clears, the arms draw in to nothing with their colours split,
            // and the mark itself comes up underneath, still trembling.
            let x = min(1, (t - letsGo) / (rests - letsGo))
            u.thin = Float(1 - pow(1 - min(1, x / 0.62), 2.4))
            u.tint = Float(1 - min(1, x / 0.22))
            u.settle = Float(min(1, max(0, (x - 0.12) / 0.4)))
            u.ripple = Float(0.075 * pow(1 - x, 2))
            u.phase = Float((letsGo - begins) * 15 + (t - letsGo) * 24)
        }
        return u
    }
}
