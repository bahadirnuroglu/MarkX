import AppKit
import QuartzCore

/// `--bench grid|globe`: moves the content by itself for a few seconds and reports how evenly the frames came.
/// The only honest way to answer "is it smooth?" without a hand on the mouse.
@MainActor
final class Bench: NSObject {
    static let shared = Bench()
    nonisolated(unsafe) static var startedAt = 0.0
    nonisolated(unsafe) static var windowAt = 0.0
    private var link: CADisplayLink?
    private var last = 0.0
    private var gaps: [Double] = []
    private var step: (() -> Void)?
    private var ticks = 0
    private var late: [String] = []
    /// How long a card stood empty before its picture came (ms), cards that left without one, and how much
    /// of the globe was empty from frame to frame. Frames can be even while the screen is full of blanks.
    nonisolated static let on = CommandLine.arguments.contains("--bench")
    static var waits: [Double] = []
    static var gone = 0
    static var empties: [Double] = []

    /// When the process began, by the system's own account.
    static func processStart() -> Double {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &info, &size, nil, 0)
        let t = info.kp_proc.p_starttime
        return Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000
    }

    /// Seconds of processor time used so far.
    private static func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e9 }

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

        if mode == "import", let path = CommandLine.arguments.last {
            // Reading a backup while the frames are timed: does the window keep moving?
            let began = CACurrentMediaTime()
            Task { @MainActor in
                let outcome = try? await store.importLibrary(from: URL(fileURLWithPath: path))
                print(String(format: "bench import: %d added in %.1f s", outcome?.added ?? -1, CACurrentMediaTime() - began))
            }
            step = {}
        } else if mode == "type" {
            // Typing a search, a letter every 90 ms, as the frames come.
            let letters = Array("paywall kart mavi")
            var n = 0, typed = ""
            step = {
                n += 1
                guard n % 11 == 0, n / 11 <= letters.count else { return }
                typed.append(letters[n / 11 - 1])
                store.query = typed
            }
        } else if mode == "detail" {
            // Opening and closing the viewer, stepping through items.
            var n = 0
            step = {
                n += 1
                if n % 120 == 20 { store.openRequest = store.items[min(store.items.count - 1, n / 12)].id }
                if n % 120 == 80 { store.openRequest = "" }
            }
        } else if mode == "grid" {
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
                // Out and back, so cards leave and return; then away from it all and close again.
                if n < 240 { motion.nudge(CGSize(width: n < 120 ? 18 : -18, height: n < 120 ? 9 : -9)) }
                else if n < 360 { motion.zoom(by: 0.985, toward: nil) }
                else if GlobeMotion.current?.zoom ?? 1 < 0.6 { motion.zoom(by: 1.018, toward: nil) }
            }
        }
        gaps = []
        last = 0
        Self.waits = []; Self.gone = 0; Self.empties = []
        link = window.screen?.displayLink(target: self, selector: #selector(tick(_:)))
        link?.add(to: .main, forMode: .common)
        DispatchQueue.main.asyncAfter(deadline: .now() + (mode == "import" ? 25 : 8)) {
            self.link?.invalidate()
            let spent = Self.cpu()
            // Everything has stopped: a moment later every card has to be finished, not a stand-in.
            DispatchQueue.main.asyncAfter(deadline: .now() + (mode == "globe" ? 2 : 0)) {
                if mode == "globe", let left = GlobeLayerView.current?.unfinished { 
                    print("bench globe at rest: \(left.stuck) of \(left.of) cards never finished")
                    print(String(format: "bench globe at rest: %.0f%% cpu", (Self.cpu() - spent) / 2 * 100))
                }
                self.finish(mode)
            }
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if last > 0 { gaps.append(now - last); ticks += 1; if now - last > 0.02 { late.append("\(ticks % 120):\(Int((now - last) * 1000))") } }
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
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) } }
        print(String(format: "bench: memory %.0f MB · launch to window %.2f s", Double(info.resident_size) / 1_048_576, Bench.windowAt - Bench.processStart()))
        print(String(format: "bench %@: %d frames in %.1f s · ideal %.1f ms · median %.1f · p95 %.1f · worst %.0f ms · %d slow frames (%.0f%% of the time)",
                     mode, gaps.count, total, ideal * 1000, sorted[sorted.count / 2] * 1000, sorted[sorted.count * 95 / 100] * 1000,
                     (sorted.last ?? 0) * 1000, slow.count, slow.reduce(0, +) / total * 100))
        let waits = Self.waits.sorted()
        if !waits.isEmpty {
            print(String(format: "bench pictures: %d · at once %.0f%% · median %.0f ms · p95 %.0f · worst %.0f · left empty %d", waits.count,
                         Double(waits.filter { $0 < 1 }.count) / Double(waits.count) * 100, waits[waits.count / 2], waits[waits.count * 95 / 100], waits.last ?? 0, Self.gone))
        }
        if !Self.empties.isEmpty { print(String(format: "bench globe empty: %.1f%% of the cards on average · worst %.0f%%", Self.empties.reduce(0, +) / Double(Self.empties.count) * 100, (Self.empties.max() ?? 0) * 100)) }
        if mode == "detail" { print("bench late frames (tick in the cycle:ms; opens at 20, closes at 80):", late.joined(separator: " ")) }
        exit(0)
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView?, where ok: (T) -> Bool) -> T? {
        guard let view else { return nil }
        if let hit = view as? T, ok(hit) { return hit }
        for sub in view.subviews { if let hit = find(type, in: sub, where: ok) { return hit } }
        return nil
    }
}

