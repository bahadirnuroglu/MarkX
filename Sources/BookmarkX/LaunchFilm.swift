import AVFoundation
import AppKit
import SwiftUI

/// The opening: the logo film, up to its cut to the second shot. There it stops on the mark and
/// the introduction takes the window. (A live wave used to follow from there; it never looked
/// right and was taken out.) The sound is the app's own (scripts/make-intro-sound.py).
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

    /// Where the film cuts to its second shot: the opening ends just before it.
    private static let cut = 1.465

    private var player: AVPlayer?
    private let filmLayer = AVPlayerLayer()
    private var observers: [Any] = []
    private var finished = false
    private var keys: Any?
    private var sound: AVAudioPlayer?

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
        // Held on the last frame of the first shot, so the cut never shows under the fade to the introduction.
        let stop = NSValue(time: CMTime(seconds: Self.cut - 0.04, preferredTimescale: 600))
        observers.append(player.addBoundaryTimeObserver(forTimes: [stop], queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                self?.player?.pause()
                self?.finish()
            }
        })
        // If the film never gets there (it failed to load), the introduction still comes.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.cut + 1.5) { [weak self] in self?.finish() }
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
        // The sound was made for a longer opening: it fades out under the introduction.
        if let sound, sound.isPlaying { sound.setVolume(0, fadeDuration: 0.9) }
        onDone()
    }
}
