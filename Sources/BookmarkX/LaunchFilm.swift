import AVFoundation
import AppKit
import MetalKit
import SwiftUI

/// The opening. The logo film plays as it is up to its cut to the second shot. From there the oil
/// is drawn live by the same optics the film was made with (see `OilShader`), so its ripples can do
/// what the film's don't: carry on over the mark, which stays its own size, and out across the
/// window. The sound is the app's own, made to the picture (scripts/make-intro-sound.py).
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

    /// The ripples have died away and the mark has been at rest for a beat.
    private static let endAt = OilShader.cut + OilShader.waveStart + OilShader.waveSpan + 0.25

    private var player: AVPlayer?
    private let filmLayer = AVPlayerLayer()
    private var observers: [Any] = []
    private var finished = false
    private var keys: Any?
    private var sound: AVAudioPlayer?

    private var oil: MTKView?
    private var pipeline: MTLRenderPipelineState?
    private var queue: MTLCommandQueue?
    private var mark: MTLTexture?
    /// Film time and the display's clock at the moment the live picture took over. Frames are timed
    /// from these, not by asking the player where it is: its answer moves in steps, which shows as stutter.
    private var takeover: (film: Double, clock: Double)?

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
        oil?.frame = bounds
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, player == nil else { return }
        guard let url = LaunchFilm.movie else { finish(); return }
        let player = AVPlayer(url: url)
        // The film's own soundtrack is not used.
        player.isMuted = true
        // Debug: `--mute` plays without sound.
        if !CommandLine.arguments.contains("--mute"),
           let track = Bundle.main.url(forResource: "intro", withExtension: "m4a") {
            sound = try? AVAudioPlayer(contentsOf: track)
            sound?.volume = 0.8
            sound?.prepareToPlay()
        }
        self.player = player
        filmLayer.player = player
        prepareOil(asset: AVURLAsset(url: url))
        func at(_ seconds: Double, _ action: @escaping () -> Void) {
            let time = NSValue(time: CMTime(seconds: seconds, preferredTimescale: 600))
            observers.append(player.addBoundaryTimeObserver(forTimes: [time], queue: .main) { MainActor.assumeIsolated(action) })
        }
        // On the film's own cut, so nothing shows where one picture hands over to the other.
        at(OilShader.cut) { [weak self] in
            guard let self, let oil = self.oil, !self.finished else { return }
            self.takeover = (self.player?.currentTime().seconds ?? OilShader.cut, CACurrentMediaTime())
            oil.isPaused = false
            oil.isHidden = false
            self.filmLayer.isHidden = true
        }
        // The picture runs on past the end of the film file, so the end is timed, not observed.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.endAt + 0.15) { [weak self] in self?.finish() }
        // Esc skips.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !self.finished, !(event.window is NSPanel), event.keyCode == 53 else { return event }
            self.finish()
            return nil
        }
        player.play()
        sound?.play()
    }

    func finish() {
        guard !finished else { return }
        finished = true
        observers.forEach { player?.removeTimeObserver($0) }
        observers = []
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        // Skipped early: don't let the sound play on over the next screen.
        if let sound, sound.isPlaying { sound.setVolume(0, fadeDuration: 0.25) }
        onDone()
    }

    // MARK: Oil

    /// Compiles the optics and takes the mark from the film's last, still second. If any of it
    /// fails the film simply plays to its end as it is.
    private func prepareOil(asset: AVAsset) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = try? device.makeLibrary(source: OilShader.source, options: nil) else { return }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "oil_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "oil_fragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        // The mark is drawn from its outline, large: the camera goes in close and a frame of the film would be soft.
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor),
              let image = OilShader.markImage(),
              let texture = try? MTKTextureLoader(device: device).newTexture(cgImage: image, options: [.SRGB: false, .generateMipmaps: true]) else { return }
        self.pipeline = pipeline
        queue = device.makeCommandQueue()
        mark = texture

        let view = MTKView(frame: bounds, device: device)
        view.colorPixelFormat = .bgra8Unorm
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 120
        view.isHidden = true
        view.delegate = self
        addSubview(view)
        oil = view
    }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated {
            guard let pipeline, let queue, let mark, let player,
                  let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
            let size = view.drawableSize
            let film = takeover.map { $0.film + (CACurrentMediaTime() - $0.clock) } ?? player.currentTime().seconds
            var uniforms = OilShader.uniforms(at: film, windowAspect: size.width / max(1, size.height))
            uniforms.sizeX = Float(size.width)
            uniforms.sizeY = Float(size.height)
            guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(mark, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<OilShader.Uniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            buffer.present(drawable)
            buffer.commit()
        }
    }
}
