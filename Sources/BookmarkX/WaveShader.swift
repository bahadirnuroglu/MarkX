import Foundation

/// The ripple from the logo film, carried on past the logo. The film keeps playing as it is and the
/// X stays its own size; this draws only what the film stops short of: the rim of its lens running
/// on outward as a wave, with rings of the same dark glass in its wake and the same blue glints
/// on the diagonals, until it has left the window.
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

        // The leading edge: the lens's fine bright line, and its soft halo just ahead.
        float lineWidth = 2.2 + 0.004 * u.front;
        float line = exp(-(behind * behind) / (2.0 * lineWidth * lineWidth));
        float halo = behind < 0.0 ? exp(behind / (12.0 + 0.05 * u.front)) : exp(-behind / 5.0);
        float3 color = float3(0.60, 0.69, 0.86) * line * 0.75 + float3(0.10, 0.14, 0.26) * halo * 0.9;

        // In its wake: rings of the lens's dark glass, each fainter than the last.
        if (behind > 0.0) {
            float spacing = 58.0 + 0.085 * u.front;
            float reach = 150.0 + 0.42 * u.front;
            float ring = 0.5 + 0.5 * cos(6.2831853 * behind / spacing);
            float swell = pow(ring, 1.6) * exp(-behind / reach);
            color += float3(0.150, 0.158, 0.190) * swell;
            // A glassy catch of light on the inner side of each ring.
            float catchLight = pow(max(0.0, cos(6.2831853 * behind / spacing - 0.9)), 14.0) * exp(-behind / (reach * 0.7));
            color += float3(0.30, 0.36, 0.48) * catchLight * 0.35;
        }

        // The glints: cyan at the edge, deep blue just outside it, only where the arms of the X point.
        float diagonal = 1.0 - smoothstep(0.10, 0.46, abs(abs(n.x) - abs(n.y)));
        float cyan = exp(-pow((behind - 4.0) / (9.0 + 0.012 * u.front), 2.0));
        float blue = exp(-pow((behind + 14.0) / (17.0 + 0.02 * u.front), 2.0));
        color += (float3(0.28, 0.98, 1.0) * cyan + float3(0.02, 0.22, 1.0) * blue) * diagonal * u.glint;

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
        u.phase = Float(tau * 9)
        return u
    }
}
