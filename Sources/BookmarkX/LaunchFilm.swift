import AVFoundation
import AppKit
import MetalKit
import SwiftUI

/// The opening: the logo film plays exactly as it is, the X its own size. What is added is only
/// what the film stops short of: its ripple carries on outward, over the whole window, as rings of
/// the same glass with the same blue glints (see `WaveShader`).
struct LaunchFilm: NSViewRepresentable {
    /// The film is over; the introduction can take the window.
    let onDone: () -> Void

    func makeNSView(context: Context) -> LaunchFilmView {
        let view = LaunchFilmView()
        view.onDone = onDone
        return view
    }

    func updateNSView(_ view: LaunchFilmView, context: Context) { view.onDone = onDone }

    static var movie: URL? { Bundle.main.url(forResource: "intro", withExtension: "mp4") }
}

final class LaunchFilmView: NSView, MTKViewDelegate {
    var onDone: () -> Void = {}

    /// The mark has been at rest for a beat and the sound is over.
    private static let endAt = 3.75

    private var player: AVPlayer?
    private let filmLayer = AVPlayerLayer()
    private var observers: [Any] = []
    private var finished = false
    private var keys: Any?

    private var wave: MTKView?
    private var pipeline: MTLRenderPipelineState?
    private var queue: MTLCommandQueue?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        filmLayer.videoGravity = .resizeAspect
        filmLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(filmLayer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        filmLayer.frame = bounds
        CATransaction.commit()
        wave?.frame = bounds
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, player == nil else { return }
        guard let url = LaunchFilm.movie else { finish(); return }
        let player = AVPlayer(url: url)
        // Debug: `--mute` plays the film without its sound.
        player.isMuted = CommandLine.arguments.contains("--mute")
        self.player = player
        filmLayer.player = player
        prepareWave()
        func at(_ seconds: Double, _ action: @escaping () -> Void) {
            let time = NSValue(time: CMTime(seconds: seconds, preferredTimescale: 600))
            observers.append(player.addBoundaryTimeObserver(forTimes: [time], queue: .main) { MainActor.assumeIsolated(action) })
        }
        at(WaveShader.begins) { [weak self] in self?.wave?.isPaused = false; self?.wave?.isHidden = false }
        at(WaveShader.ends + 0.05) { [weak self] in self?.wave?.isPaused = true; self?.wave?.isHidden = true }
        at(Self.endAt) { [weak self] in self?.finish() }
        // If the film can't play at all, don't leave a black window behind.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.endAt + 2) { [weak self] in self?.finish() }
        // Esc skips.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !self.finished, !(event.window is NSPanel), event.keyCode == 53 else { return event }
            self.finish()
            return nil
        }
        player.play()
    }

    func finish() {
        guard !finished else { return }
        finished = true
        observers.forEach { player?.removeTimeObserver($0) }
        observers = []
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        onDone()
    }

    // MARK: Wave

    /// A clear layer over the film that draws the wave. If it can't be set up the film just plays.
    private func prepareWave() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = try? device.makeLibrary(source: WaveShader.source, options: nil) else { return }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "wave_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "wave_fragment")
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = .bgra8Unorm
        // It adds its light to the film under it.
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return }
        self.pipeline = pipeline
        queue = device.makeCommandQueue()

        let view = MTKView(frame: bounds, device: device)
        view.colorPixelFormat = .bgra8Unorm
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.layer?.isOpaque = false
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.isHidden = true
        view.delegate = self
        addSubview(view)
        wave = view
    }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated {
            guard let pipeline, let queue, let player,
                  let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
            let size = view.drawableSize
            let fit = min(size.width / 1920, size.height / 1080)
            var uniforms = WaveShader.uniforms(at: player.currentTime().seconds, corner: hypot(size.width, size.height) / 2 / fit)
            uniforms.size = SIMD2(Float(size.width), Float(size.height))
            uniforms.fit = Float(fit)
            guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<WaveShader.Uniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            buffer.present(drawable)
            buffer.commit()
        }
    }
}
