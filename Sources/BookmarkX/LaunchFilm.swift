import AVFoundation
import AppKit
import MetalKit
import SwiftUI

/// The opening: the logo film plays, and when its rippling lens appears over the logo, the lens
/// doesn't stop where the film stops it. It keeps growing, the X with it, until it fills the window,
/// then lets go and leaves the mark at rest. (The lens is drawn live; see `LensShader`.)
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

    private var lens: MTKView?
    private var pipeline: MTLRenderPipelineState?
    private var queue: MTLCommandQueue?
    private var mark: MTLTexture?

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
        lens?.frame = bounds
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
        prepareLens(asset: AVURLAsset(url: url))
        func at(_ seconds: Double, _ action: @escaping () -> Void) {
            let time = NSValue(time: CMTime(seconds: seconds, preferredTimescale: 600))
            observers.append(player.addBoundaryTimeObserver(forTimes: [time], queue: .main) { MainActor.assumeIsolated(action) })
        }
        // A frame early, so the live lens is already up when the film's own would appear.
        at(LensShader.begins - 0.03) { [weak self] in self?.showLens() }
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

    // MARK: Lens

    /// Compiles the lens and takes the resting mark from the film's last second. If any of it
    /// fails the film simply plays as it is.
    private func prepareLens(asset: AVAsset) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = try? device.makeLibrary(source: LensShader.source, options: nil) else { return }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "lens_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "lens_fragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor),
              let frame = try? generator.copyCGImage(at: CMTime(seconds: 3.5, preferredTimescale: 600), actualTime: nil),
              let texture = try? MTKTextureLoader(device: device).newTexture(cgImage: frame, options: [.SRGB: false]) else { return }
        self.pipeline = pipeline
        queue = device.makeCommandQueue()
        mark = texture

        let view = MTKView(frame: bounds, device: device)
        view.colorPixelFormat = .bgra8Unorm
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.isHidden = true
        view.delegate = self
        addSubview(view)
        lens = view
    }

    private func showLens() {
        guard let lens, !finished else { return }
        lens.frame = bounds
        lens.isPaused = false
        lens.isHidden = false
        // The film keeps running underneath for its sound; the picture is the lens from here on.
        filmLayer.isHidden = true
    }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated {
            guard let pipeline, let queue, let mark, let player,
                  let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
            let size = view.drawableSize
            let fit = min(size.width / 1920, size.height / 1080)
            var uniforms = LensShader.uniforms(at: player.currentTime().seconds, corner: hypot(size.width, size.height) / 2 / fit)
            uniforms.size = SIMD2(Float(size.width), Float(size.height))
            uniforms.fit = Float(fit)
            guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(mark, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<LensShader.Uniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            buffer.present(drawable)
            buffer.commit()
        }
    }
}
