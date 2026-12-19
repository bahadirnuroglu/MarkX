import AppKit
import SwiftUI

/// ⌘ + scroll wheel (and a trackpad pinch) zooms whatever this is attached to.
/// `onZoom` gets a factor (above 1 means closer) and where the pointer is in the window.
private struct ZoomScroll: ViewModifier {
    let enabled: Bool
    let onZoom: (Double, CGPoint?) -> Void
    @State private var monitor: Any?
    /// The monitor outlives this value of the view, so it reads the current settings from here.
    @State private var live = Live()

    private final class Live {
        var enabled = true
        var onZoom: (Double, CGPoint?) -> Void = { _, _ in }
    }

    func body(content: Content) -> some View {
        let live = live
        let _ = (live.enabled = enabled, live.onZoom = onZoom)
        content
            .onAppear {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { event in
                    let onZoom = live.onZoom
                    guard live.enabled, !(event.window is NSPanel), event.window?.attachedSheet == nil else { return event }
                    // Where the pointer is, measured from the window's top-left like SwiftUI does.
                    let point = event.window.map {
                        CGPoint(x: event.locationInWindow.x, y: ($0.contentView?.bounds.height ?? 0) - event.locationInWindow.y)
                    }
                    if event.type == .magnify {
                        onZoom(1 + event.magnification, point)
                        return nil
                    }
                    guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return event }
                    // With ⌘ held some mice report the wheel on the other axis.
                    let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
                    let step = delta * (event.hasPreciseScrollingDeltas ? 0.006 : 0.07)
                    if step != 0 { onZoom(exp(min(0.3, max(-0.3, step))), point) }
                    return nil
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}

extension View {
    func zoomScroll(enabled: Bool = true, onZoom: @escaping (Double, CGPoint?) -> Void) -> some View {
        modifier(ZoomScroll(enabled: enabled, onZoom: onZoom))
    }
}
