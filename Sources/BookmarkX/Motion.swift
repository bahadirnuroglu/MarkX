import AppKit
import SwiftUI

/// One feel for everything you can point at or press: nothing snaps, it eases.
enum Motion {
    /// Hover states: colour, fill, things appearing.
    static let hover = Animation.easeOut(duration: 0.18)
    /// Anything that changes size or place.
    static let spring = Animation.spring(response: 0.3, dampingFraction: 0.8)
}

/// Gives way a little under the pointer's press and springs back.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableStyle {
    static var pressable: PressableStyle { PressableStyle() }
}

/// Rises and brightens a touch under the pointer.
private struct HoverLift: ViewModifier {
    var scale = 1.04
    @State private var hover = false

    func body(content: Content) -> some View {
        content
            .brightness(hover ? 0.08 : 0)
            .scaleEffect(hover ? scale : 1)
            .onHover { hover = $0 }
            .animation(.spring(response: 0.28, dampingFraction: 0.7), value: hover)
    }
}

extension View {
    func hoverLift(scale: Double = 1.04) -> some View { modifier(HoverLift(scale: scale)) }
}

extension NSWindow {
    /// The library itself, not the guide, the settings or the X page, whose keys are their own.
    var isLibrary: Bool { identifier?.rawValue.hasPrefix("main") == true }

    /// Whether a click fell on the outermost few points of the window.
    func onEdge(_ event: NSEvent) -> Bool {
        !NSRect(origin: .zero, size: frame.size).insetBy(dx: 10, dy: 10).contains(event.locationInWindow)
    }

    private static var before: NSRect?

    /// As large as the screen allows, or back to the size it had. (Not `zoom`, which forgets that size.)
    func fillScreen() {
        guard !styleMask.contains(.fullScreen), let room = (screen ?? .main)?.visibleFrame else { return }
        let full = abs(frame.width - room.width) < 4 && abs(frame.height - room.height) < 4
        if !full { Self.before = frame }
        let size = NSSize(width: min(1180, room.width * 0.8), height: min(780, room.height * 0.8))
        let smaller = Self.before ?? NSRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height)
        setFrame(full ? smaller : room, display: true, animate: true)
    }
}

/// The empty part of the top bar behaves as a title bar does: twice there fills the screen, a pull moves the window.
struct TitleStrip: NSViewRepresentable {
    func makeNSView(context: Context) -> Strip { Strip() }
    func updateNSView(_ view: Strip, context: Context) {}

    final class Strip: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.fillScreen() } else { window?.performDrag(with: event) }
        }
    }
}
