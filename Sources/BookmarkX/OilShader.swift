import CoreGraphics
import Foundation

// The optics below are a port to Metal of the engine behind the logo film:
// "apple-music-effect" by Travis Fischer, https://github.com/transitive-bullshit/apple-music-effect
// (src/shaders.ts, src/dome.ts, src/driver.ts, src/scene.ts), MIT License, Copyright (c) 2026 Travis Fischer.
// The surface is a dome of oil over the logo with the rod's ripples on it; each pixel's view ray is
// traced through it to the logo on the floor, once per wavelength, and the studio reflects off it.
//
// Added here: the film's ripples stop when its lens does. Here they carry on: the same rings keep
// leaving the centre, pass over the mark (which stays its own size and only trembles under them),
// and run out across the open oil to the window's edges, fading as they go (`wave*` below).
enum OilShader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct OilOut { float4 pos [[position]]; };

    vertex OilOut oil_vertex(uint vid [[vertex_id]]) {
        float2 p[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
        OilOut o; o.pos = float4(p[vid], 0.0, 1.0); return o;
    }

    struct U {
        float sizeX, sizeY;
        float viewHalfHeight, aspect;
        float logoX, logoY, logoW, logoH;
        float logoTexelsX;
        float depth, iorOil, dispersion, dispersionKnee, maxSlope;
        float wavelengths, defocus, blur;
        float reflect, softbox, horizon, ringLight, ringWidth;
        float ballZ, ballR;
        float lensR, lensH, lensFlat, lensEdge;
        float ringAmp, ringW, ringWavelength, ringReach, ringPhase;
        float rippleAmp, rippleWavelength, ripplePhase, rippleReach;
        float reveal, revealSoft;
        float fade, vignette, saturation, black;
        // the wave that carries on past the dome
        float waveAmp, waveFront, waveTail, waveWavelength, wavePhase, waveGloss, waveKeep;
    };

    static float hash(float2 p) {
        float3 p3 = fract(float3(p.xyx) * 0.1031);
        p3 += dot(p3, p3.yzx + 33.33);
        return fract((p3.x + p3.y) * p3.z);
    }

    // The dome: H (1 - rho^flat)^edge inside its round footprint, and a wave train riding its edge.
    static float lensZ(float2 p, constant U &u) {
        if (u.lensR <= 0.0) return 0.0;
        float rho = length(p) / u.lensR;
        float dist = length(p) * (1.0 - 1.0 / max(rho, 1e-4));
        float e = (dist - u.ringReach) / max(u.ringW, 1e-4);
        float train = u.ringWavelength > 0.0 ? cos(6.2831853 * (dist - u.ringReach) / u.ringWavelength - u.ringPhase) : 1.0;
        float ring = u.ringAmp * exp(-e * e) * train;
        if (rho >= 1.0 || u.lensH <= 0.0) return ring;
        return ring + u.lensH * pow(1.0 - pow(rho, u.lensFlat), u.lensEdge);
    }

    // the rod's ripples on the dome: rings running outward from the centre, fading toward its rim
    static float ripples(float2 p, constant U &u) {
        if (u.rippleAmp <= 0.0 || u.lensR <= 0.0) return 0.0;
        float r = length(p);
        float fade = 1.0 - smoothstep(0.0, u.rippleReach * u.lensR, r);
        return u.rippleAmp * fade * sin(6.2831853 * r / u.rippleWavelength - u.ripplePhase);
    }

    // The same ripples, let go: a packet of them travelling out over the open oil. Its leading edge
    // is at waveFront, it trails off behind over waveTail, and it never comes nearer than waveKeep.
    static float envelope(float r, constant U &u) {
        float behind = u.waveFront - r;
        // Every edge of it is a long, gentle ramp: nothing starts or stops on a line.
        float lead = smoothstep(-0.10, 0.30, behind);
        float trail = exp(-max(0.0, behind) / max(u.waveTail, 1e-3));
        // Gentler over the mark itself, so it trembles rather than tears.
        float overMark = u.waveKeep + (1.0 - u.waveKeep) * smoothstep(0.10, 0.62, r);
        return lead * trail * overMark;
    }
    static float wave(float2 p, constant U &u) {
        if (u.waveAmp <= 0.0) return 0.0;
        float r = length(p);
        // Rings leaving the centre at a steady pace, like the film's.
        return u.waveAmp * envelope(r, u) * sin(6.2831853 * r / u.waveWavelength - u.wavePhase);
    }

    static float surface(float2 p, constant U &u) { return lensZ(p, u) + ripples(p, u) + wave(p, u); }

    static float lobe(float x, float mu, float s1, float s2) {
        float t = (x - mu) / (x < mu ? s1 : s2);
        return exp(-0.5 * t * t);
    }

    // linear sRGB response to light of one wavelength (µm): CIE 1931 fit, XYZ → sRGB
    static float3 spectrum(float lambda) {
        float l = lambda * 1000.0;
        float x = 1.056 * lobe(l, 599.8, 37.9, 31.0) + 0.362 * lobe(l, 442.0, 16.0, 26.7) - 0.065 * lobe(l, 501.1, 20.4, 26.2);
        float y = 0.821 * lobe(l, 568.8, 46.9, 40.5) + 0.286 * lobe(l, 530.9, 16.3, 31.1);
        float z = 1.217 * lobe(l, 437.0, 11.8, 36.0) + 0.681 * lobe(l, 459.0, 26.0, 13.8);
        return float3(3.2406 * x - 1.5372 * y - 0.4986 * z, -0.9689 * x + 1.8758 * y + 0.0415 * z, 0.0557 * x - 0.2040 * y + 1.0570 * z);
    }

    // a dark studio: a key softbox, a dim fill, the walls at grazing angles, a ring light round the lens
    static float3 env(float3 r, constant U &u) {
        if (r.z <= 0.0) return float3(0.0);
        float2 s = r.xy / max(r.z, 0.05);
        float key = 1.0 - smoothstep(0.0, 0.3, length(max(abs(s - float2(-1.5, 0.1)) - float2(0.25, 0.55), 0.0)));
        float fill = 1.0 - smoothstep(0.0, 0.4, length(max(abs(s - float2(1.8, -0.2)) - float2(0.2, 0.7), 0.0)));
        float horizon = u.horizon * smoothstep(1.2, 4.0, length(s));
        float ring = exp(-pow((length(s) - 0.8) / u.ringWidth, 2.0)) * smoothstep(0.15, 0.4, length(s));
        return float3(0.95, 0.97, 1.0) * (u.softbox * (key + 0.25 * fill) + u.ringLight * ring + horizon);
    }

    static float revealAt(float2 q, constant U &u) {
        if (u.reveal < 0.5 || u.lensR <= 0.0) return 1.0;
        float rho = length(q) / u.lensR;
        return 1.0 - smoothstep(1.0 - u.revealSoft, 1.0, rho);
    }

    static float logoAt(float2 q, float lod, texture2d<float> tex, sampler s, constant U &u) {
        float2 uv = (q - float2(u.logoX, u.logoY)) / float2(u.logoW, u.logoH);
        if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) return 0.0;
        return tex.sample(s, float2(uv.x, 1.0 - uv.y), level(lod)).g;
    }

    fragment float4 oil_fragment(float4 pos [[position]], texture2d<float> tex [[texture(0)]], constant U &u [[buffer(0)]]) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
        float2 vUv = float2(pos.x / u.sizeX, 1.0 - pos.y / u.sizeY);
        float2 p = (vUv * 2.0 - 1.0) * float2(u.aspect, 1.0) * u.viewHalfHeight;
        float3 V = float3(0.0, 0.0, -1.0);
        const float3 logoColor = float3(0.93, 0.95, 1.0);
        const float3 floorColor = float3(0.0012, 0.0014, 0.002);
        float3 col;
        bool done = false;

        // the rig's chrome tip, where it stands above the oil
        if (u.ballR > 0.0) {
            float r2 = u.ballR * u.ballR - dot(p, p);
            if (r2 > 0.0) {
                float zHit = u.ballZ + sqrt(r2);
                if (zHit > surface(p, u)) {
                    float3 N = normalize(float3(p, zHit - u.ballZ));
                    float3 R = reflect(V, N);
                    float2 sdir = R.xy / max(R.z, 0.05);
                    float walls = 0.12 * smoothstep(0.4, 3.0, length(sdir));
                    col = 0.5 * (env(R, u) - float3(u.horizon * smoothstep(1.2, 4.0, length(sdir)))) + walls + 0.015;
                    col *= mix(1.0, 0.35, smoothstep(0.9, 0.995, R.z));
                    done = true;
                }
            }
        }

        if (!done) {
            const float h = 0.0015;
            float z = surface(p, u);
            float zx1 = surface(p + float2(h, 0.0), u), zx0 = surface(p - float2(h, 0.0), u);
            float zy1 = surface(p + float2(0.0, h), u), zy0 = surface(p - float2(0.0, h), u);
            float2 grad = float2(zx1 - zx0, zy1 - zy0) / (2.0 * h);
            if (u.maxSlope > 0.0) grad *= min(1.0, u.maxSlope / max(length(grad), 1e-6));
            float curv = (zx1 + zx0 + zy1 + zy0 - 4.0 * z) / (h * h);
            float3 N = normalize(float3(-grad, 1.0));

            float g2 = dot(grad, grad);
            float k2 = u.dispersionKnee * u.dispersionKnee;
            float dispersionHere = u.dispersion * (k2 > 0.0 ? g2 / (g2 + k2) : 1.0);

            float texelsPerUnit = u.logoTexelsX / u.logoW;
            float spread = u.defocus * u.depth * abs(curv) * 0.02 * texelsPerUnit;
            float lod = u.blur + log2(1.0 + spread);

            // Evenly spaced wavelengths, and enough of them that the colour fringes are smooth gradients.
            // (The film dithers them and averages eight exposures per frame; a single live frame
            // dithered that way is grainy.)
            float jitter = 0.5;
            float3 acc = float3(0.0), wsum = float3(0.0);
            int count = max(int(u.wavelengths), 1);
            for (int i = 0; i < count; i++) {
                float lambda = mix(0.38, 0.72, (float(i) + jitter) / float(count));
                float3 w = spectrum(lambda);
                float B = 0.0044 * dispersionHere;
                float n = u.iorOil + B * (1.0 / (lambda * lambda) - 1.0 / (0.5893 * 0.5893));
                float3 T = refract(V, N, 1.0 / n);
                float2 q = p + T.xy * (z + u.depth) / max(-T.z, 1e-3);
                float a = logoAt(q, lod, tex, s, u);
                acc += w * mix(floorColor, logoColor, a * revealAt(q, u));
                wsum += w;
            }
            col = acc / wsum;
            float lum = dot(col, float3(0.2126, 0.7152, 0.0722));
            float lowest = min(col.r, min(col.g, col.b));
            if (lowest < 0.0) col = lum > 0.0 ? mix(float3(lum), col, lum / (lum - lowest)) : float3(0.0);

            // Fresnel reflection of the studio off the surface. The dome's gloss fades as in the
            // film; the wave that carries on keeps its own while it is passing.
            float cosI = clamp(N.z, 0.0, 1.0);
            float r0 = pow((u.iorOil - 1.0) / (u.iorOil + 1.0), 2.0);
            float F = r0 + (1.0 - r0) * pow(1.0 - cosI, 5.0);
            col = col * (1.0 - F) + u.reflect * F * env(reflect(V, N), u);
            // The travelling wave catches the light by its own slope alone. Lit through the whole
            // surface's slope it would also pick out the flattened dome's rim and echoes, which the
            // film leaves dark, as hairlines across the bands.
            if (u.waveAmp > 0.0) {
                float2 dir = length(p) > 1e-5 ? normalize(p) : float2(1.0, 0.0);
                float slope = (wave(p + dir * h, u) - wave(p - dir * h, u)) / (2.0 * h);
                float3 Nw = normalize(float3(-slope * dir, 1.0));
                float Fw = r0 + (1.0 - r0) * pow(1.0 - clamp(Nw.z, 0.0, 1.0), 5.0);
                col += u.waveGloss * envelope(length(p), u) * Fw * env(reflect(V, Nw), u);
            }
        }

        // the film's finish: white balance, vignette, fade, grade, a soft shoulder, sRGB, crushed blacks
        col *= float3(0.97, 1.0, 1.03);
        float2 v = (vUv - 0.5) * float2(u.aspect, 1.0);
        col *= 1.0 - u.vignette * dot(v, v);
        col *= u.fade;
        float lum2 = dot(col, float3(0.2126, 0.7152, 0.0722));
        col = max(float3(lum2) + (col - float3(lum2)) * u.saturation, 0.0);
        float3 over = max(col - 0.8, 0.0);
        col = min(col, 0.8) + over / (1.0 + over / 0.2);
        col = clamp(col, 0.0, 1.0);
        float3 srgb = mix(col * 12.92, 1.055 * pow(col, float3(1.0 / 2.4)) - 0.055, step(0.0031308, col));
        srgb = max(srgb - u.black, 0.0) / (1.0 - u.black);
        return float4(srgb, 1.0);
    }
    """

    struct Uniforms {
        var sizeX: Float = 0, sizeY: Float = 0
        var viewHalfHeight: Float = 1, aspect: Float = 16 / 9
        // Where the mark lies on the floor, measured off the film's last frame (1 unit = 540 film pixels).
        var logoX: Float = -0.001 - 0.352 / 2, logoY: Float = 0.011 - 0.331 / 2, logoW: Float = 0.352, logoH: Float = 0.331
        var logoTexelsX: Float = 1536
        var depth: Float = 1, iorOil: Float = 1.47, dispersion: Float = 60, dispersionKnee: Float = 0.3, maxSlope: Float = 0
        var wavelengths: Float = 28, defocus: Float = 0.05, blur: Float = 0
        var reflect: Float = 1, softbox: Float = 2, horizon: Float = 0.25, ringLight: Float = 1.3, ringWidth: Float = 0.45
        var ballZ: Float = 0, ballR: Float = 0
        var lensR: Float = 0, lensH: Float = 0, lensFlat: Float = 2, lensEdge: Float = 0.8
        var ringAmp: Float = 0, ringW: Float = 0.06, ringWavelength: Float = 0.06, ringReach: Float = 0, ringPhase: Float = 0
        var rippleAmp: Float = 0, rippleWavelength: Float = 0.08, ripplePhase: Float = 0, rippleReach: Float = 0.9
        var reveal: Float = 1, revealSoft: Float = 0.06
        var fade: Float = 1, vignette: Float = 0.25, saturation: Float = 1.5, black: Float = 0.012
        var waveAmp: Float = 0, waveFront: Float = 0, waveTail: Float = 0.5, waveWavelength: Float = 0.08
        var wavePhase: Float = 0, waveGloss: Float = 0, waveKeep: Float = 0
    }

    typealias Key = (Double, Double)

    /// Monotone cubic interpolation (Fritsch-Carlson) through the keys, held flat outside them.
    static func curve(_ keys: [Key], _ t: Double) -> Double {
        let n = keys.count
        if n == 0 { return 0 }
        if t <= keys[0].0 || n == 1 { return keys[0].1 }
        if t >= keys[n - 1].0 { return keys[n - 1].1 }
        var i = 0
        while t > keys[i + 1].0 { i += 1 }
        let d = (0..<(n - 1)).map { (keys[$0 + 1].1 - keys[$0].1) / (keys[$0 + 1].0 - keys[$0].0) }
        var m = (0..<n).map { $0 == 0 || $0 == n - 1 ? 0 : (d[$0 - 1] + d[$0]) / 2 }
        for j in 0..<(n - 1) {
            if d[j] == 0 { m[j] = 0; m[j + 1] = 0; continue }
            let a = m[j] / d[j], b = m[j + 1] / d[j]
            if a < 0 { m[j] = 0 }
            if b < 0 { m[j + 1] = 0 }
            let r = hypot(a, b)
            if r > 3 { m[j] = 3 * a * d[j] / r; m[j + 1] = 3 * b * d[j] / r }
        }
        let (t0, y0) = keys[i], (t1, y1) = keys[i + 1]
        let h = t1 - t0, s = (t - t0) / h, s2 = s * s, s3 = s2 * s
        return (2 * s3 - 3 * s2 + 1) * y0 + (s3 - 2 * s2 + s) * h * m[i] + (-2 * s3 + 3 * s2) * y1 + (s3 - s2) * h * m[i + 1]
    }

    /// Shot seconds at which the ripples take over from the film's, and how long they last.
    static let waveStart = 0.34, waveSpan = 2.75

    /// 0 → 1 between `a` and `b`, with a soft start and stop.
    private static func ease(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let x = min(1, max(0, (t - a) / (b - a)))
        return x * x * x * (x * (6 * x - 15) + 10)
    }

    /// The film's second shot begins here (film seconds); the oil is drawn live from this cut on.
    static let cut = 1.465

    // The second shot's dome, as fitted to the film (data/dome/wordmark.json).
    private static let radius: [Key] = [(0, 0.15), (0.135, 0.24), (0.295, 0.35), (0.375, 0.4), (0.6, 0.5), (0.94, 0.66), (1.2, 0.65), (1.5, 0.62), (1.8, 0.6)]
    private static let height: [Key] = [(0, 0.0136), (0.135, 0.041), (0.295, 0.0682), (0.375, 0.0864), (0.6, 0.0385), (0.94, 0.0409), (1.2, 0.012), (1.6, 0)]
    private static let settle: [Key] = [(0.375, 0), (0.58, 1)]
    private static let ring: [Key] = [(0.7, 0), (0.9, 0.003), (1.0, 0.003), (1.2, 0.0035), (1.45, 0.0025), (1.62, 0)]
    private static let lift: [Key] = [(0.25, 0), (0.4, -0.2)]
    private static let fadeIn: [Key] = [(0, 0.3), (0.035, 1)]
    private static let colour: [Key] = [(0.375, 0.2), (0.58, 1)]
    private static let gloss: [Key] = [(0.25, 1), (0.42, 0.1), (0.6, 0)]

    /// Everything the shader needs at a film time, for a window of the given aspect (width / height).
    static func uniforms(at film: Double, windowAspect: Double) -> Uniforms {
        var u = Uniforms()
        let t = max(0, film - cut)
        // The film's frame (16:9, two units tall) is fitted inside the window; the oil goes on past it.
        u.aspect = Float(windowAspect)
        let half = windowAspect >= 16.0 / 9 ? 1 : (16.0 / 9) / windowAspect
        u.viewHalfHeight = Float(half)

        let s = curve(settle, t)
        let r = curve(radius, t), h = max(0, curve(height, t))
        u.lensR = Float(r)
        u.lensH = Float(h)
        u.lensFlat = Float(2 + (11.67 - 2) * s)
        u.lensEdge = Float(0.8 + (2.84 - 0.8) * s)
        u.ringAmp = Float(curve(ring, t))
        u.ringPhase = Float(2 * .pi * 0.08 * t / 0.06)
        u.rippleAmp = Float(0.005 * exp(-t / 0.5) * (1 - s))
        u.ripplePhase = Float(2 * .pi * 0.4 * t / 0.08)
        u.ballR = 0.065
        u.ballZ = Float(h + curve(lift, t))
        u.dispersion = Float(60 * curve(colour, t))
        u.reflect = Float(curve(gloss, t))
        u.fade = Float(curve(fadeIn, t))

        // The ripples carry on. They take over as the film's lens reaches its widest and its own
        // rings die away: the leading edge leaves from that rim and runs out at one steady speed,
        // the rings behind it keep the pace of the film's (about five a second), and the whole
        // thing dies down over a couple of seconds.
        let tw = t - waveStart
        if tw > 0 {
            let wavelength = 0.19, speed = 0.95
            u.waveWavelength = Float(wavelength)
            u.waveFront = Float(0.36 + speed * tw)
            u.waveTail = 1.7
            u.wavePhase = Float(2 * .pi * speed * tw / wavelength)
            let rise = ease(tw, 0, 0.35)
            let life = exp(-tw / 1.9) * (1 - ease(tw, waveSpan - 0.9, waveSpan))
            // Steep enough to catch the ring light the way the dome does (a slope of about 0.3).
            u.waveAmp = Float(0.30 * wavelength / (2 * .pi) * rise * life)
            u.waveGloss = Float(3.2 * rise * pow(life, 0.5))
            // how much of it reaches the mark at the centre
            u.waveKeep = 0.30
        }

        return u
    }

    /// The X, drawn large from its outline (the same two shapes as the app icon), white on black.
    static func markImage(height: Int = 1444) -> CGImage? {
        let big: [(Double, Double)] = [(156.64, 150.42), (119.34, 150.42), (86, 107.82), (52.66, 150.42), (15.36, 150.42), (67.35, 84.01),
                                       (15.36, 17.58), (52.65, 17.58), (86, 60.18), (104.65, 84.01), (121.34, 105.33), (156.64, 150.42)]
        let small: [(Double, Double)] = [(123.3, 60.18), (86, 60.18), (119.35, 17.58), (156.64, 17.58), (123.3, 60.18)]
        let minX = 15.36, minY = 17.58, spanX = 141.28, spanY = 132.84
        let scale = Double(height) / spanY
        let width = Int((spanX * scale).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        for shape in [big, small] {
            context.beginPath()
            for (index, point) in shape.enumerated() {
                // the outline is drawn y-down; the bitmap is y-up
                let p = CGPoint(x: (point.0 - minX) * scale, y: Double(height) - (point.1 - minY) * scale)
                if index == 0 { context.move(to: p) } else { context.addLine(to: p) }
            }
            context.closePath()
            context.fillPath()
        }
        return context.makeImage()
    }
}
