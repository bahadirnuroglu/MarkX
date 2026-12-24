import AppKit
import MetalKit
import SwiftUI

/// The introduction's backdrop: black, with soft light coming up from one edge. Each screen has its
/// own light (where it comes from, its colours, whether beams cross it); going from one screen to the
/// next the light moves over rather than cutting. Nothing in it has an edge: it is all slow, wide glow.
struct GlowBackground: NSViewRepresentable {
    let step: Int

    func makeNSView(context: Context) -> GlowView {
        let view = GlowView()
        view.show(step, animated: false)
        return view
    }

    func updateNSView(_ view: GlowView, context: Context) { view.show(step, animated: true) }
}

/// One screen's light. Positions and sizes are in window heights from the middle of the window (y down).
private struct Light {
    /// Three pools of light: x, y, width, height.
    var pools: [SIMD4<Float>]
    /// Their colours (already as dim as they should be).
    var colours: [SIMD4<Float>]
    /// How strongly the slanted beams show (0: none).
    var beams: Float

    static let all: [Light] = [
        // Rising from below: blue, with rose at the very edge.
        Light(pools: [SIMD4(0.0, 0.92, 1.30, 0.56), SIMD4(0.08, 1.06, 1.00, 0.30), SIMD4(-0.66, 0.86, 0.60, 0.42)],
              colours: [SIMD4(0.07, 0.24, 1.00, 0), SIMD4(1.00, 0.24, 0.52, 0), SIMD4(0.24, 0.12, 0.85, 0)],
              beams: 0),
        // Beams falling across from the upper right, a cool pool behind them.
        Light(pools: [SIMD4(0.78, -0.72, 0.85, 0.55), SIMD4(-0.85, 0.80, 0.70, 0.45), SIMD4(0.10, 1.20, 0.90, 0.22)],
              colours: [SIMD4(0.03, 0.26, 0.50, 0), SIMD4(0.08, 0.12, 0.55, 0), SIMD4(0.05, 0.30, 0.55, 0)],
              beams: 0.55),
        // Coming down from above: violet into cyan.
        Light(pools: [SIMD4(-0.10, -0.93, 1.25, 0.52), SIMD4(0.50, -1.06, 0.90, 0.30), SIMD4(-0.70, 0.95, 0.60, 0.30)],
              colours: [SIMD4(0.36, 0.16, 0.95, 0), SIMD4(0.05, 0.62, 0.95, 0), SIMD4(0.10, 0.14, 0.60, 0)],
              beams: 0.25),
    ]

    func mixed(with other: Light, _ t: Float) -> Light {
        Light(pools: zip(pools, other.pools).map { $0 + ($1 - $0) * t },
              colours: zip(colours, other.colours).map { $0 + ($1 - $0) * t },
              beams: beams + (other.beams - beams) * t)
    }
}

final class GlowView: NSView, MTKViewDelegate {
    private struct Uniforms {
        /// Width, height, time, beam strength.
        var frame = SIMD4<Float>(repeating: 0)
        var pools = (SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 0))
        var colours = (SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 0))
    }

    private var metal: MTKView?
    private var pipeline: MTLRenderPipelineState?
    private var queue: MTLCommandQueue?
    private let began = CACurrentMediaTime()
    private var from = Light.all[0]
    private var to = Light.all[0]
    private var changed = CACurrentMediaTime() - 10
    private var shown = -1

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let library: MTLLibrary
        do { library = try device.makeLibrary(source: Self.source, options: nil) } catch {
            // Said out loud: a backdrop that quietly fails to compile is just a black window.
            NSLog("MarkX backdrop: %@", "\(error)")
            return
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "glow_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "glow_fragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return }
        self.pipeline = pipeline
        queue = device.makeCommandQueue()
        let view = MTKView(frame: bounds, device: device)
        view.colorPixelFormat = .bgra8Unorm
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        // Light only: where there is none the view is clear, and what is behind (the dimmed desktop) shows.
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.layer?.isOpaque = false
        view.preferredFramesPerSecond = 60
        view.delegate = self
        addSubview(view)
        metal = view
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        metal?.frame = bounds
    }

    /// The backdrop is looked at, never clicked.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ step: Int, animated: Bool) {
        guard step != shown else { return }
        shown = step
        let next = Light.all[max(0, step) % Light.all.count]
        from = animated ? current() : next
        to = next
        changed = animated ? CACurrentMediaTime() : CACurrentMediaTime() - 10
    }

    /// The light right now, on its way from one screen's to the next.
    private func current() -> Light {
        let t = Float(min(1, max(0, (CACurrentMediaTime() - changed) / 1.6)))
        return from.mixed(with: to, t * t * (3 - 2 * t))
    }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated {
            guard let pipeline, let queue, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
            let light = current()
            var uniforms = Uniforms()
            uniforms.frame = SIMD4(Float(view.drawableSize.width), Float(view.drawableSize.height),
                                   Float(CACurrentMediaTime() - began), light.beams)
            uniforms.pools = (light.pools[0], light.pools[1], light.pools[2])
            uniforms.colours = (light.colours[0], light.colours[1], light.colours[2])
            guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            buffer.present(drawable)
            buffer.commit()
        }
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct GlowOut { float4 pos [[position]]; };

    vertex GlowOut glow_vertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        GlowOut o;
        o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
        return o;
    }

    struct U {
        float4 frame;
        float4 pools[3];
        float4 colours[3];
    };

    static float grain(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

    fragment float4 glow_fragment(GlowOut in [[stage_in]], constant U &u [[buffer(0)]]) {
        float2 size = u.frame.xy;
        float t = u.frame.z;
        float2 p = (in.pos.xy - 0.5 * size) / size.y;
        float3 col = float3(0.0);

        // The pools of light: wide and soft, each breathing and drifting a little on its own time.
        for (int i = 0; i < 3; i++) {
            float fi = float(i);
            float2 centre = u.pools[i].xy + 0.045 * float2(sin(t * 0.19 + fi * 2.1), cos(t * 0.15 + fi * 1.3));
            float2 d = (p - centre) / (u.pools[i].zw * (1.0 + 0.05 * sin(t * 0.23 + fi * 1.9)));
            col += u.colours[i].rgb * exp(-dot(d, d));
        }

        // Beams: soft slanted bands, brighter where they enter and gone by the far side.
        float beams = u.frame.w;
        if (beams > 0.001) {
            float angle = 0.52;
            float across = p.x * cos(angle) + p.y * sin(angle);
            float along = -p.x * sin(angle) + p.y * cos(angle);
            float fall = smoothstep(0.85, -0.55, along);
            for (int j = 0; j < 4; j++) {
                float fj = float(j);
                float offset = -0.52 + 0.36 * fj + 0.05 * sin(t * 0.11 + fj * 1.7);
                float width = 0.075 + 0.03 * fj;
                float band = exp(-pow((across - offset) / width, 2.0));
                float pulse = 0.55 + 0.45 * sin(t * 0.17 + fj * 2.4);
                col += beams * float3(0.13, 0.22, 0.38) * band * pulse * fall;
            }
        }

        // Grain, so the wide gradients don't show steps.
        col += (grain(in.pos.xy + fract(t) * 61.0) - 0.5) * 0.022;
        col = max(col, 0.0);
        float alpha = clamp(max(col.r, max(col.g, col.b)) * 1.6, 0.0, 1.0);
        return float4(min(col, float3(alpha)), alpha);
    }
    """
}
