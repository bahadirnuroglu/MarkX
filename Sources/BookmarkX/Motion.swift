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
}
