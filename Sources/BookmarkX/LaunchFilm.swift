import AVFoundation
import AppKit
import CoreImage
import SwiftUI

/// The opening: the logo film plays, then the ripple at its end keeps going past the logo and
/// across the whole window, and what it leaves behind is the first screen of the introduction.
struct LaunchFilm: NSViewRepresentable {
    /// What the wave uncovers, drawn at the given size (points) and scale.
    let reveal: (CGSize, CGFloat) -> CGImage?
    /// The wave has crossed the window; the real view can take over.
    let onDone: () -> Void

    func makeNSView(context: Context) -> LaunchFilmView {
        let view = LaunchFilmView()
        view.reveal = reveal
        view.onDone = onDone
        return view
    }

    func updateNSView(_ view: LaunchFilmView, context: Context) {
        view.reveal = reveal
        view.onDone = onDone
    }

    static var movie: URL? { Bundle.main.url(forResource: "intro", withExtension: "mp4") }
}

final class LaunchFilmView: NSView {
    var reveal: (CGSize, CGFloat) -> CGImage? = { _, _ in nil }
    var onDone: () -> Void = {}

    /// The film's own ripple has settled and its sound has ended by here; the big wave starts.
    private static let waveAt = 3.0
    private static let waveSeconds = 2.0

    private var player: AVPlayer?
    private let filmLayer = AVPlayerLayer()
    private let waveLayer = CALayer()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var link: CADisplayLink?
    private var boundary: Any?
    private var from: CIImage?
    private var to: CIImage?
    private var began = 0.0
    private var finished = false
    private var keys: Any?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        filmLayer.videoGravity = .resizeAspect
        filmLayer.backgroundColor = NSColor.black.cgColor
        waveLayer.contentsGravity = .resize
        waveLayer.isHidden = true
        layer?.addSublayer(filmLayer)
        layer?.addSublayer(waveLayer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        filmLayer.frame = bounds
        waveLayer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, player == nil else { return }
        guard let url = LaunchFilm.movie else { finish(); return }
        let player = AVPlayer(url: url)
        // Debug: `--mute` plays the film without its sound.
        player.isMuted = CommandLine.arguments.contains("--mute")
        self.player = player
        // Esc skips the film and its wave.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !self.finished, !(event.window is NSPanel), event.keyCode == 53 else { return event }
            self.finish()
            return nil
        }
        filmLayer.player = player
        let at = CMTime(seconds: Self.waveAt, preferredTimescale: 600)
        boundary = player.addBoundaryTimeObserver(forTimes: [NSValue(time: at)], queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.startWave() }
        }
        // If the film can't play at all, don't leave a black window behind.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.waveAt + 2.5) { [weak self] in
            guard let self, self.link == nil, !self.finished else { return }
            self.startWave()
        }
        player.play()
    }

    /// Skips straight to the end (Esc, or the film is being closed).
    func finish() {
        guard !finished else { return }
        finished = true
        link?.invalidate()
        link = nil
        if let boundary { player?.removeTimeObserver(boundary) }
        boundary = nil
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        player?.pause()
        onDone()
    }

    // MARK: Wave

    private func startWave() {
        guard link == nil, !finished, let window, bounds.width > 1 else { return }
        let scale = window.backingScaleFactor
        let pixels = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        let canvas = CGRect(origin: .zero, size: pixels)

        // The frame the film is on, laid into the window the way the player shows it.
        var still = CIImage(color: .black).cropped(to: canvas)
        if let item = player?.currentItem {
            let generator = AVAssetImageGenerator(asset: item.asset)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            if let frame = try? generator.copyCGImage(at: item.currentTime(), actualTime: nil) {
                let image = CIImage(cgImage: frame)
                let fit = min(pixels.width / image.extent.width, pixels.height / image.extent.height)
                let placed = image
                    .transformed(by: CGAffineTransform(scaleX: fit, y: fit))
                    .transformed(by: CGAffineTransform(translationX: (pixels.width - image.extent.width * fit) / 2,
                                                       y: (pixels.height - image.extent.height * fit) / 2))
                still = placed.composited(over: still)
            }
        }
        var next = CIImage(color: .black).cropped(to: canvas)
        if let image = reveal(bounds.size, scale) {
            let shot = CIImage(cgImage: image)
            next = shot.transformed(by: CGAffineTransform(scaleX: pixels.width / shot.extent.width, y: pixels.height / shot.extent.height))
        }
        // Clamped, so the wave has something to bend at the window's edges instead of pulling in black.
        from = still.clampedToExtent()
        to = next.clampedToExtent()
        began = CACurrentMediaTime()
        draw(progress: 0)
        waveLayer.isHidden = false
        filmLayer.isHidden = true
        player?.pause()

        let link = (window.screen ?? NSScreen.main)?.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
        self.link = link
        if link == nil { finish() }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let elapsed = (CACurrentMediaTime() - began) / Self.waveSeconds
        if elapsed >= 1 {
            draw(progress: 1)
            finish()
        } else {
            // Leaves quickly, arrives gently.
            draw(progress: 1 - pow(1 - elapsed, 1.8))
        }
    }

    private func draw(progress: Double) {
        guard let from, let to, let window, let filter = CIFilter(name: "CIRippleTransition") else { return }
        let scale = window.backingScaleFactor
        let canvas = CGRect(x: 0, y: 0, width: bounds.width * scale, height: bounds.height * scale)
        filter.setValue(from, forKey: kCIInputImageKey)
        filter.setValue(to, forKey: kCIInputTargetImageKey)
        filter.setValue(CIImage.empty(), forKey: kCIInputShadingImageKey)
        filter.setValue(CIVector(x: canvas.midX, y: canvas.midY), forKey: kCIInputCenterKey)
        filter.setValue(CIVector(x: 0, y: 0, z: canvas.width, w: canvas.height), forKey: kCIInputExtentKey)
        filter.setValue(progress, forKey: kCIInputTimeKey)
        filter.setValue(90 * scale, forKey: kCIInputWidthKey)
        filter.setValue(46.0, forKey: kCIInputScaleKey)
        guard let output = filter.outputImage?.cropped(to: canvas),
              let image = context.createCGImage(output, from: canvas) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        waveLayer.contents = image
        CATransaction.commit()
    }
}
