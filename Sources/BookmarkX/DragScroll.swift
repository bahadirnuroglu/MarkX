import AppKit
import SwiftUI

/// Lets a scrolling row be pulled sideways with the mouse, the way it can be swiped on a trackpad.
/// Put it behind the row's content: `.background(DragScroll())`.
/// A press that turns into a pull does not count as a click on the tab it started on.
struct DragScroll: NSViewRepresentable {
    func makeNSView(context: Context) -> Tracker { Tracker() }
    func updateNSView(_ view: Tracker, context: Context) {}

    final class Tracker: NSView {
        private var monitor: Any?
        private var start: NSPoint?
        private var startOffset: CGFloat = 0
        private var pulling = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
            if ProcessInfo.processInfo.environment["MARKX_DEBUG"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    FileHandle.standardError.write("dragscroll scroll view: \(self?.scroll != nil) overflow: \(self?.overflow ?? -1)\n".data(using: .utf8)!)
                }
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

        private var scroll: NSScrollView? {
            if let found = enclosingScrollView { return found }
            var view = superview
            while let current = view {
                if let found = current as? NSScrollView { return found }
                view = current.superview
            }
            return nil
        }

        /// How far the row can be moved: 0 when all of it is in view.
        private var overflow: CGFloat {
            guard let scroll else { return 0 }
            return max(0, (scroll.documentView?.frame.width ?? 0) - scroll.contentView.bounds.width)
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let scroll, event.window === window else { return event }
            switch event.type {
            case .leftMouseDown:
                let point = scroll.convert(event.locationInWindow, from: nil)
                start = scroll.bounds.contains(point) && overflow > 0 ? event.locationInWindow : nil
                startOffset = scroll.contentView.bounds.origin.x
                pulling = false
            case .leftMouseDragged:
                guard let start else { return event }
                let moved = event.locationInWindow.x - start.x
                if !pulling, abs(moved) > 5 { pulling = true }
                if pulling {
                    let x = min(overflow, max(0, startOffset - moved))
                    scroll.contentView.scroll(to: NSPoint(x: x, y: scroll.contentView.bounds.origin.y))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            case .leftMouseUp:
                defer { start = nil; pulling = false }
                // Let go far from where the press began, so the tab under it is not chosen.
                if pulling {
                    return NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000),
                                              modifierFlags: event.modifierFlags, timestamp: event.timestamp,
                                              windowNumber: event.windowNumber, context: nil,
                                              eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: 0) ?? event
                }
            default: break
            }
            return event
        }
    }
}
