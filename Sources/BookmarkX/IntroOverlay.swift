import AppKit
import SwiftUI

/// The opening and the introduction are not shown inside the library window: they take the whole
/// screen. The desktop goes out of focus and dim behind them, the film plays over it at full size,
/// and the introduction follows on the same stage. When it is done the stage fades and the library
/// is there underneath.
@MainActor
enum IntroOverlay {
    private static var window: NSWindow?

    static var isUp: Bool { window != nil }

    static func present(onFinish: @escaping () -> Void) {
        guard window == nil else { return }
        guard let screen = NSApp.mainWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first else { onFinish(); return }
        let stage = StageWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        stage.isOpaque = false
        stage.backgroundColor = .clear
        stage.hasShadow = false
        stage.isReleasedWhenClosed = false
        // Over every ordinary window, under the Dock, the menu bar and MarkX's own floating bar
        // (the introduction asks you to try the shortcut, and the bar has to come up over it).
        stage.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        stage.collectionBehavior = [.fullScreenAuxiliary, .stationary, .ignoresCycle]
        stage.contentView = NSHostingView(rootView: IntroStage(finish: { dismiss(then: onFinish) })
            .environmentObject(LibraryStore.shared))
        stage.setFrame(screen.frame, display: true)
        stage.alphaValue = 0
        window = stage
        NSApp.activate(ignoringOtherApps: true)
        stage.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.7
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            stage.animator().alphaValue = 1
        }
    }

    private static func dismiss(then onFinish: @escaping () -> Void) {
        guard let stage = window else { return }
        window = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.6
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            stage.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                stage.orderOut(nil)
                stage.contentView = nil
                onFinish()
            }
        })
    }
}

/// A borderless window does not take the keyboard unless it says it can; the introduction is
/// stepped through with Return and the arrows.
private final class StageWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// What is on the stage: the desktop blurred and dimmed, then the film, then the introduction.
private struct IntroStage: View {
    let finish: () -> Void
    @State private var filmDone = LaunchFilm.movie == nil
        || CommandLine.arguments.contains("--intro-at") || CommandLine.arguments.contains("--intro-step")

    var body: some View {
        ZStack {
            DesktopBlur().ignoresSafeArea()
            Color.black.opacity(0.66).ignoresSafeArea()
            if filmDone {
                IntroView(onFinish: finish).transition(.opacity)
            } else {
                LaunchFilm(onDone: { withAnimation(.easeInOut(duration: 0.9)) { filmDone = true } })
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
        }
    }
}

/// Whatever is behind the window (the desktop, other apps), out of focus.
private struct DesktopBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .fullScreenUI
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
