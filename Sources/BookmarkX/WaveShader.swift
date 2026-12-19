import Foundation

/// The ripple from the logo film, carried on past the logo. The film keeps playing as it is and the
/// X stays its own size; this draws only what the film stops short of: the rim of its lens running
/// on outward as a wave: a soft sheet of the same dark glass, rippling, with the same blue glints
/// on the diagonals, until it has left the window. No outlines anywhere.
enum WaveShader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct WaveOut { float4 pos [[position]]; };

    vertex WaveOut wave_vertex(uint vid [[vertex_id]]) {
        float2 p[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
        WaveOut o; o.pos = float4(p[vid], 0.0, 1.0); return o;
    }

    struct WaveUniforms {
        float2 size;    // drawable, pixels
        float fit;      // pixels per film pixel
        float front;    // where the wave's leading edge is, film pixels from the centre
        float strength; // the whole wave, 0 to 1
        float glint;    // the blue on the diagonals, 0 to 1
        float keep;     // nothing is drawn nearer the centre than this: the film's own picture is there
        float phase;
    };

    fragment float4 wave_fragment(float4 pos [[position]], constant WaveUniforms &u [[buffer(0)]]) {
        float2 film = (pos.xy - u.size * 0.5) / u.fit;
        float r = length(film);
        float2 n = r > 0.0001 ? film / r : float2(0.0);
        float behind = u.front - r;                      // > 0 inside the wave, < 0 ahead of it

        // No outline. The wave is the lens's glass itself, still spreading: a filled, dark blue-grey
        // sheet with a soft leading edge, swelling and sinking in broad slow ripples like the inside
        // of the film's lens. Nothing in it is thin enough to read as a line.
        float softness = 34.0 + 0.05 * u.front;
        float sheet = smoothstep(-softness * 0.5, softness, behind);
        float spacing = 105.0 + 0.13 * u.front;
        float ripple = 0.5 + 0.5 * sin(6.2831853 * behind / spacing - u.phase);
        float body = sheet * (0.40 + 0.60 * ripple * ripple);
        // Fullest just behind the edge, thinning toward the middle where it has already passed.
        float reach = 240.0 + 0.55 * u.front;
        body *= 0.35 + 0.65 * exp(-max(0.0, behind) / reach);
        float3 color = float3(0.165, 0.176, 0.216) * body;
        // The edge catches a little light, broad and soft, and glows faintly ahead of itself.
        float crest = exp(-pow((behind - softness * 0.6) / (softness * 0.9), 2.0));
        color += float3(0.10, 0.13, 0.20) * crest;
        color += float3(0.05, 0.07, 0.14) * exp(-max(0.0, -behind) / (26.0 + 0.06 * u.front)) * (1.0 - sheet);

        // The glints: soft blots of cyan at the edge and deep blue just outside it, only where the
        // arms of the X point, the way the film leaves them.
        float diagonal = 1.0 - smoothstep(0.08, 0.50, abs(abs(n.x) - abs(n.y)));
        float cyan = exp(-pow((behind - 10.0) / (16.0 + 0.022 * u.front), 2.0));
        float blue = exp(-pow((behind + 16.0) / (26.0 + 0.03 * u.front), 2.0));
        color += (float3(0.28, 0.98, 1.0) * cyan * 0.9 + float3(0.02, 0.22, 1.0) * blue) * diagonal * u.glint;

        // Leave the film's own picture alone, and fade the whole thing as it travels.
        float clear = smoothstep(u.keep, u.keep + 26.0, r);
        color *= u.strength * clear;
        float alpha = clamp(max(color.r, max(color.g, color.b)), 0.0, 1.0);
        return float4(color, alpha);                      // premultiplied: it adds to what is under it
    }
    """

    struct Uniforms {
        var size: SIMD2<Float> = .zero
        var fit: Float = 1
        var front: Float = 0
        var strength: Float = 0
        var glint: Float = 0
        var keep: Float = 0
        var phase: Float = 0
    }

    /// Film seconds: the wave takes over from the film's lens at its widest, and is gone by `ends`.
    static let begins = 1.78, ends = 3.15

    static func uniforms(at t: Double, corner: Double) -> Uniforms {
        var u = Uniforms()
        let span = ends - begins
        let x = min(1, max(0, (t - begins) / span))
        // The film's rim is 205 out and moving at 390 a second when this starts; it keeps that
        // speed at first, then gathers pace so it clears the corners before it fades.
        let start = 205.0, speed = 390.0
        let extra = (corner * 1.25 - start - speed * span) / pow(span, 2.2)
        let tau = x * span
        u.front = Float(start + speed * tau + max(0, extra) * pow(tau, 2.2))
        // Comes up with the film's own rim, holds, then thins out on the way to the edges.
        u.strength = Float(min(1, x / 0.05) * pow(1 - x, 1.15))
        u.glint = Float(min(1, x / 0.04) * pow(1 - min(1, x / 0.7), 1.3))
        // The film's lens fills the middle until about two seconds in; after that only the X is there.
        u.keep = Float(t < 1.98 ? 205 : 205 - 95 * min(1, (t - 1.98) / 0.25))
        u.phase = Float(tau * 7)
        return u
    }
}
