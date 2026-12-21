import AppKit
import QuartzCore

/// `--bench grid|globe`: moves the content by itself for a few seconds and reports how evenly the frames came.
/// The only honest way to answer "is it smooth?" without a hand on the mouse.
@MainActor
final class Bench: NSObject {
    static let shared = Bench()
    private var link: CADisplayLink?
    private var last = 0.0
    private var gaps: [Double] = []
    private var step: (() -> Void)?

    static func runIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--bench"), args.indices.contains(i + 1) else { return }
        let mode = args[i + 1]
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { shared.run(mode) }
    }

    private func run(_ mode: String) {
        guard let window = NSApp.windows.first(where: { $0.frame.width > 700 && !($0 is NSPanel) }) else { print("bench: no window"); exit(1) }
        window.orderFrontRegardless()
        let store = LibraryStore.shared

        // What a keystroke in the search field costs.
        var t = CACurrentMediaTime()
        for q in ["p", "pa", "pay", "payw", "paywa", "paywal", "paywall"] { store.query = q }
        let typing = (CACurrentMediaTime() - t) / 7 * 1000
        store.query = ""
        t = CACurrentMediaTime()
        store.reload()
        print(String(format: "bench: items %d · keystroke %.1f ms · full reload %.1f ms", store.total, typing, (CACurrentMediaTime() - t) * 1000))

        if mode == "grid" {
            guard let scroll = Self.find(NSScrollView.self, in: window.contentView, where: { $0.frame.height > 300 }) else { print("bench: no scroll view"); exit(1) }
            var y = 0.0
            step = {
                y += 28
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        } else {
            var n = 0
            step = {
                n += 1
                guard let motion = GlobeMotion.current else { return }
                if n < 240 { motion.nudge(CGSize(width: 0.012, height: 0.006)) }
                else if n < 360 { motion.zoom(by: 0.985, toward: nil) }
                else { motion.zoom(by: 1.018, toward: nil) }
            }
        }
        gaps = []
        last = 0
        link = window.screen?.displayLink(target: self, selector: #selector(tick(_:)))
        link?.add(to: .main, forMode: .common)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { self.finish(mode) }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if last > 0 { gaps.append(now - last) }
        last = now
        step?()
    }

    private func finish(_ mode: String) {
        link?.invalidate()
        let sorted = gaps.sorted()
        guard !sorted.isEmpty else { print("bench: no frames"); exit(1) }
        let ideal = sorted[sorted.count / 10]
        let total = gaps.reduce(0, +)
        let slow = gaps.filter { $0 > ideal * 1.6 }
        print(String(format: "bench %@: %d frames in %.1f s · ideal %.1f ms · median %.1f · p95 %.1f · worst %.0f ms · %d slow frames (%.0f%% of the time)",
                     mode, gaps.count, total, ideal * 1000, sorted[sorted.count / 2] * 1000, sorted[sorted.count * 95 / 100] * 1000,
                     (sorted.last ?? 0) * 1000, slow.count, slow.reduce(0, +) / total * 100))
        exit(0)
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView?, where ok: (T) -> Bool) -> T? {
        guard let view else { return nil }
        if let hit = view as? T, ok(hit) { return hit }
        for sub in view.subviews { if let hit = find(type, in: sub, where: ok) { return hit } }
        return nil
    }
}
