import AVFoundation
import AppKit
import SwiftUI

/// The opening: the logo film plays, and the ripple that forms its X doesn't stop at the logo.
/// It carries on in the film's own blues until it has crossed the whole window.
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

final class LaunchFilmView: NSView {
    var onDone: () -> Void = {}

    /// The film's ripple lets go of the logo here: its blue glints sit about a fifth of the frame's
    /// height from the centre. The big wave starts from that ring, at that moment.
    private static let waveAt = 1.92
    private static let waveSeconds = 1.7
    private static let glintRadius = 200.0 / 1080.0
    /// The X has settled and the sound is over; the last second of the file is a still.
    private static let endAt = 3.7

    private var player: AVPlayer?
    private let filmLayer = AVPlayerLayer()
    private let waveLayer = CALayer()
    private var observers: [Any] = []
    private var finished = false
    private var waved = false
    private var keys: Any?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        filmLayer.videoGravity = .resizeAspect
        filmLayer.backgroundColor = NSColor.black.cgColor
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
        filmLayer.player = player
        func at(_ seconds: Double, _ action: @escaping () -> Void) {
            let time = NSValue(time: CMTime(seconds: seconds, preferredTimescale: 600))
            observers.append(player.addBoundaryTimeObserver(forTimes: [time], queue: .main) { MainActor.assumeIsolated(action) })
        }
        at(Self.waveAt) { [weak self] in self?.wave() }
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
        // The sound has ended by now; let the picture run on under the fade to the introduction.
    }

    // MARK: Wave

    /// Rings in the film's colours that leave the logo and run out past the corners of the window.
    private func wave() {
        guard !waved, bounds.width > 1 else { return }
        waved = true
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        let fit = min(bounds.width / 1920, bounds.height / 1080)
        let from = Self.glintRadius * 1080 * fit
        let to = hypot(bounds.width, bounds.height) / 2 * 1.12

        let cyan = NSColor(srgbRed: 0.30, green: 1.0, blue: 0.99, alpha: 1).cgColor
        let azure = NSColor(srgbRed: 0.0, green: 0.75, blue: 1.0, alpha: 1).cgColor
        let blue = NSColor(srgbRed: 0.0, green: 0.27, blue: 1.0, alpha: 1).cgColor
        let white = NSColor(white: 1, alpha: 1).cgColor

        // The film's glints sit on the diagonals, where the arms of the X meet the ring.
        func arcs(_ radius: CGFloat, spread: CGFloat) -> CGPath {
            let path = CGMutablePath()
            for diagonal in [45.0, 135.0, 225.0, 315.0] {
                let mid = CGFloat(diagonal) * .pi / 180
                path.move(to: CGPoint(x: centre.x + radius * cos(mid - spread), y: centre.y + radius * sin(mid - spread)))
                path.addArc(center: centre, radius: radius, startAngle: mid - spread, endAngle: mid + spread, clockwise: false)
            }
            return path
        }
        func circle(_ radius: CGFloat) -> CGPath {
            CGPath(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2), transform: nil)
        }
        /// One stroke that grows from the logo to beyond the window and dims on the way.
        func ring(from start: CGPath, to end: CGPath, color: CGColor, glow: CGColor, width: CGFloat, glowRadius: CGFloat,
                  peak: Float, delay: Double, lasts: Double) {
            let shape = CAShapeLayer()
            shape.frame = bounds
            shape.fillColor = nil
            shape.strokeColor = color
            shape.lineWidth = width
            shape.lineCap = .round
            shape.shadowColor = glow
            shape.shadowRadius = glowRadius
            shape.shadowOpacity = 1
            shape.shadowOffset = .zero
            shape.path = end
            shape.opacity = 0
            waveLayer.addSublayer(shape)

            let grow = CABasicAnimation(keyPath: "path")
            grow.fromValue = start
            grow.toValue = end
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, peak, peak * 0.55, 0]
            fade.keyTimes = [0, 0.08, 0.6, 1]
            let thin = CABasicAnimation(keyPath: "lineWidth")
            thin.fromValue = width
            thin.toValue = width * 0.35
            let group = CAAnimationGroup()
            group.animations = [grow, fade, thin]
            group.duration = lasts
            group.beginTime = CACurrentMediaTime() + delay
            // Leaves fast, then eases out toward the edges, like the film's own ripple.
            group.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.45, 0.45, 1)
            group.fillMode = .backwards
            shape.add(group, forKey: "wave")
        }

        let t = Self.waveSeconds
        // The swell under it all: a broad, soft band of deep blue, so it reads as water and not as a line.
        ring(from: circle(from), to: circle(to), color: blue.copy(alpha: 0.22)!, glow: blue, width: 46, glowRadius: 40, peak: 0.9, delay: 0, lasts: t)
        ring(from: circle(from * 0.92), to: circle(to * 0.97), color: azure.copy(alpha: 0.16)!, glow: azure, width: 22, glowRadius: 24, peak: 0.8, delay: 0, lasts: t)
        // The crest: bright cyan glints on the diagonals, deep blue just behind them.
        ring(from: arcs(from, spread: 0.30), to: arcs(to, spread: 0.46), color: cyan, glow: azure, width: 9, glowRadius: 18, peak: 1, delay: 0, lasts: t)
        ring(from: arcs(from * 1.07, spread: 0.36), to: arcs(to * 1.05, spread: 0.54), color: blue, glow: blue, width: 14, glowRadius: 30, peak: 0.95, delay: 0, lasts: t)
        // A fine ring of light all the way round, and two more in its wake.
        ring(from: circle(from * 0.98), to: circle(to), color: white.copy(alpha: 0.6)!, glow: azure, width: 2, glowRadius: 12, peak: 0.85, delay: 0, lasts: t)
        ring(from: circle(from * 0.7), to: circle(to * 0.9), color: azure.copy(alpha: 0.5)!, glow: blue, width: 1.5, glowRadius: 16, peak: 0.6, delay: 0.2, lasts: t * 1.05)
        ring(from: circle(from * 0.45), to: circle(to * 0.8), color: blue.copy(alpha: 0.5)!, glow: blue, width: 1.2, glowRadius: 20, peak: 0.45, delay: 0.42, lasts: t * 1.1)
    }
}
