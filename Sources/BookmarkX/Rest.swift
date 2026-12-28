import AppKit

/// Being out of the way when nobody is looking. A minute after SaveX is left for another app it lets go of
/// the pictures it can read again, and if its window is covered or closed, of the cards as well. The tiny
/// stand-ins stay, so coming back is soft for a moment instead of slow.
@MainActor
enum Rest {
    static let begin = Notification.Name("markx.rest"), end = Notification.Name("markx.wake")
    static let after = AppSettings.testing ? 5.0 : 60.0
    private static var waiting: DispatchWorkItem?
    private(set) static var resting = false
    private static var pressure: DispatchSourceMemoryPressure?
    private static var chores: NSBackgroundActivityScheduler?

    static func watch() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { later() } }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                wake()
                // Coming back to the app is when news of a new version is seen, so it should be fresh then.
                Task { await AppSettings.shared.checkForUpdate(patience: 3600) }
            }
        }
        // Uncovered without being clicked (another window moved away): the cards have to be there.
        center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                guard let window = note.object as? NSWindow, !(window is NSPanel), window.occlusionState.contains(.visible) else { return }
                wake()
                if !NSApp.isActive { later() }
            }
        }
        // The Mac itself is short of memory: at once, whoever is in front.
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { trim() } }
        source.resume()
        pressure = source
        if !NSApp.isActive { later() }
    }

    private static func later() {
        waiting?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { rest() } }
        waiting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: work)
    }

    private static func rest() {
        guard !NSApp.isActive else { return }
        trim()
        let seen = NSApp.windows.contains { !($0 is NSPanel) && $0.frame.width > 400 && $0.isVisible && $0.occlusionState.contains(.visible) }
        guard !seen else { return }
        resting = true
        NotificationCenter.default.post(name: begin, object: nil)
        // What was freed goes back to the system now rather than some day.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { malloc_zone_pressure_relief(nil, 0) }
    }

    private static func trim() {
        ThumbCache.shared.trim()
        GlobeLayerView.trim()
        FullImageCache.trim()
        malloc_zone_pressure_relief(nil, 0)
    }

    private static func wake() {
        waiting?.cancel()
        waiting = nil
        guard resting else { return }
        resting = false
        NotificationCenter.default.post(name: end, object: nil)
    }

    /// The weekly backup and the look for a newer release. The system picks the moment: when the Mac is up
    /// anyway, not on battery at its last breath, together with other apps' chores.
    static func keepHouse() {
        let work = NSBackgroundActivityScheduler(identifier: "co.hubx.bookmarkx.chores")
        work.repeats = true
        work.interval = 4 * 3600
        work.tolerance = 3600
        work.qualityOfService = .background
        work.schedule { done in
            Task { @MainActor in
                await AppSettings.shared.backUpIfDue()
                await AppSettings.shared.checkForUpdate()
                done(.finished)
            }
        }
        chores = work
    }
}
