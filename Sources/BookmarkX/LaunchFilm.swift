import AVFoundation
import AppKit
import SwiftUI

/// The opening: the logo film, played whole. The wordmark comes up, then its last letter alone,
/// the mark, and on that the introduction takes the window. (A live wave used to be drawn over the
/// second half; it never looked right and was taken out.) The sound is the app's own
/// (scripts/make-intro-sound.py).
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

    private var player: AVPlayer?
    private let filmLayer = AVPlayerLayer()
    private var observers: [Any] = []
    private var observers2: [NSObjectProtocol] = []
    private var finished = false
    private var keys: Any?
    private var sound: AVAudioPlayer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // The film is light on black. Screened over the stage, its black is simply not there: the
        // mark glows over the dimmed desktop.
        filmLayer.videoGravity = .resizeAspect
        filmLayer.compositingFilter = "screenBlendMode"
        layer?.addSublayer(filmLayer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        filmLayer.frame = bounds
        CATransaction.commit()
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
        // The whole film: the wordmark, then its last letter alone, the mark. It ends on the mark at rest.
        observers2.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                                 object: player.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        })
        // If the film never gets there (it failed to load), the introduction still comes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.finish() }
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
        observers2.forEach(NotificationCenter.default.removeObserver)
        observers2 = []
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        // Skipped early, or the sound runs a little past the picture: it fades out under the introduction.
        if let sound, sound.isPlaying { sound.setVolume(0, fadeDuration: 0.9) }
        onDone()
    }
}
