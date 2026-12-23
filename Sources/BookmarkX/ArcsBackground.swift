import AppKit
import MetalKit
import SwiftUI

/// The introduction's backdrop: glossy black rings sweeping across the dark, one of them catching a
/// thin streak of light that runs amber, white and blue. Each screen has its own arrangement
/// (where the rings turn about, where the light falls); going from one to the next the rings swing over.
struct ArcsBackground: NSViewRepresentable {
    let step: Int

    func makeNSView(context: Context) -> ArcsView {
        let view = ArcsView()
        view.show(step, animated: false)
        return view
    }

    func updateNSView(_ view: ArcsView, context: Context) { view.show(step, animated: true) }
}

/// One arrangement. Lengths are in window heights, measured from the middle of the window (y down).
private struct Arrangement {
    /// The point the rings turn about, well outside the window.
    var cx: Float, cy: Float
    /// Direction from that point in which the light falls (radians), and how far out.
    var angle: Float, reach: Float
    /// Ring width.
    var spacing: Float
    /// 0: amber to blue. 1: the warm end turned violet.
    var tint: Float

    static let all: [Arrangement] = [
        // The light is kept to a corner each time, away from the words and the bar in the middle.
        Arrangement(cx: 1.55, cy: 1.25, angle: -2.345, reach: 1.33, spacing: 0.17, tint: 0),
        Arrangement(cx: -1.50, cy: 1.30, angle: -0.84, reach: 1.32, spacing: 0.15, tint: 0.55),
        Arrangement(cx: 0.25, cy: -1.75, angle: 2.106, reach: 1.57, spacing: 0.19, tint: 0.2),
    ]

    func mixed(with other: Arrangement, _ t: Float) -> Arrangement {
        func m(_ a: Float, _ b: Float) -> Float { a + (b - a) * t }
        return Arrangement(cx: m(cx, other.cx), cy: m(cy, other.cy), angle: m(angle, other.angle),
                           reach: m(reach, other.reach), spacing: m(spacing, other.spacing), tint: m(tint, other.tint))
    }
}

final class ArcsView: NSView, MTKViewDelegate {
    private struct Uniforms {
        var sizeX: Float = 0, sizeY: Float = 0, time: Float = 0, cx: Float = 0
        var cy: Float = 0, angle: Float = 0, reach: Float = 0, spacing: Float = 0
        var tint: Float = 0, pad0: Float = 0, pad1: Float = 0, pad2: Float = 0
    }

    private var metal: MTKView?
    private var pipeline: MTLRenderPipelineState?
    private var queue: MTLCommandQueue?
    private let began = CACurrentMediaTime()
    private var from = Arrangement.all[0]
    private var to = Arrangement.all[0]
    private var changed = CACurrentMediaTime() - 10
    private var shown = -1

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = try? device.makeLibrary(source: Self.source, options: nil) else { return }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "arcs_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "arcs_fragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return }
        self.pipeline = pipeline
        queue = device.makeCommandQueue()
        let view = MTKView(frame: bounds, device: device)
        view.colorPixelFormat = .bgra8Unorm
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.preferredFramesPerSecond = 60
        view.autoresizingMask = [.width, .height]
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
        let next = Arrangement.all[max(0, step) % Arrangement.all.count]
        from = animated ? current() : next
        to = next
        changed = animated ? CACurrentMediaTime() : CACurrentMediaTime() - 10
    }

    /// Where the rings are right now, on the way from one arrangement to the next.
    private func current() -> Arrangement {
        let t = Float(min(1, max(0, (CACurrentMediaTime() - changed) / 1.4)))
        let eased = t * t * (3 - 2 * t)
        return from.mixed(with: to, eased)
    }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated {
            guard let pipeline, let queue, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
            let now = current()
            var uniforms = Uniforms()
            uniforms.sizeX = Float(view.drawableSize.width)
            uniforms.sizeY = Float(view.drawableSize.height)
            uniforms.time = Float(CACurrentMediaTime() - began)
            uniforms.cx = now.cx
            uniforms.cy = now.cy
            uniforms.angle = now.angle
            uniforms.reach = now.reach
            uniforms.spacing = now.spacing
            uniforms.tint = now.tint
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

    struct ArcsOut { float4 pos [[position]]; };

    vertex ArcsOut arcs_vertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        ArcsOut o;
        o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
        return o;
    }

    struct U {
        float sizeX, sizeY, time, cx;
        float cy, angle, reach, spacing;
        float tint, pad0, pad1, pad2;
    };

    static float grain(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

    fragment float4 arcs_fragment(ArcsOut in [[stage_in]], constant U &u [[buffer(0)]]) {
        float2 size = float2(u.sizeX, u.sizeY);
        float2 p = (in.pos.xy - 0.5 * size) / size.y;
        float2 d = p - float2(u.cx, u.cy);
        float r = length(d);
        // The light wanders a little along the rings, and the rings creep outwards.
        float angle = u.angle + 0.10 * sin(u.time * 0.23) + 0.05 * sin(u.time * 0.11 + 1.7);
        float da = atan2(d.y, d.x) - angle;
        da -= 6.2831853 * round(da / 6.2831853);

        float x = r / u.spacing - u.time * 0.028;
        float f = x - floor(x);                       // across one ring: 0 inner edge, 1 outer edge

        float lit = exp(-da * da / (0.50 * 0.50));    // how much of the light reaches this part of the arc
        float nearRing = exp(-pow((r - u.reach) / (2.6 * u.spacing), 2.0));

        // Each ring: black at its inner edge, a soft grey sheen towards the outer one, then a hairline of light.
        float sheen = pow(f, 2.4) * (0.018 + 0.26 * lit * (0.35 + 0.65 * nearRing));
        float edge = smoothstep(0.970, 0.990, f) * (1.0 - smoothstep(0.994, 1.0, f)) * (0.022 + 0.70 * lit * (0.3 + 0.7 * nearRing));
        float3 col = float3(sheen + edge);

        // The streak on the ring the light falls on: a crescent that slides across the ring along its length.
        float onRing = exp(-pow((r - u.reach) / (0.85 * u.spacing), 2.0));
        float along = exp(-da * da / (0.34 * 0.34));
        float crescent = exp(-pow((f - (0.56 + 1.15 * da)) / 0.27, 2.0));
        float k = clamp(f * 0.9 + da * 1.6 + 0.12, 0.0, 1.0);
        float3 warm = mix(float3(1.00, 0.68, 0.38), float3(0.78, 0.52, 1.00), u.tint);
        float3 white = float3(1.00, 0.97, 0.93);
        float3 blue = float3(0.26, 0.50, 1.00);
        float3 film = k < 0.5 ? mix(blue, white, k * 2.0) : mix(white, warm, (k - 0.5) * 2.0);
        col += film * onRing * along * crescent * 1.15;

        // Quieter in the middle, where the words and the bar are.
        col *= mix(0.30, 1.0, smoothstep(0.18, 0.62, length(p * float2(0.62, 1.0))));

        // A little grain, so the dark gradients don't band.
        col += (grain(in.pos.xy + fract(u.time) * 61.0) - 0.5) * 0.016;
        return float4(max(col, 0.0), 1.0);
    }
    """
}
