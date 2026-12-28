import AppKit
import SwiftUI

/// The opening and the introduction are not shown inside the library window: they have a stage of
/// their own, a rounded pane over the middle of the screen that takes six tenths of it each way.
/// What is behind shows through out of focus and dim, the film plays on the pane, and the
/// introduction follows on the same stage. When it is done the stage fades and the library
/// is there underneath.
@MainActor
enum IntroOverlay {
    private static var window: NSWindow?
    /// How much of the free screen the stage takes, each way.
    private static let share = 0.6

    static var isUp: Bool { window != nil }

    static func present(onFinish: @escaping () -> Void) {
        guard window == nil else { return }
        guard let screen = NSApp.mainWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first else { onFinish(); return }
        // Six tenths of the screen each way, in the middle of what the menu bar and the Dock leave free.
        // (Debug: `--intro-screen 1440x900` lays it out as on a screen of that size.)
        var free = screen.visibleFrame
        if let i = CommandLine.arguments.firstIndex(of: "--intro-screen"),
           let size = CommandLine.arguments.dropFirst(i + 1).first?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            free = NSRect(x: free.minX, y: free.minY, width: size[0], height: size[1] - 100)
        }
        let size = NSSize(width: (free.width * Self.share).rounded(), height: (free.height * Self.share).rounded())
        let frame = NSRect(x: (free.midX - size.width / 2).rounded(), y: (free.midY - size.height / 2).rounded(),
                           width: size.width, height: size.height)
        // The very first time, the library opens at the same place and size, so it is what is found
        // there when the stage fades.
        if !UserDefaults.standard.bool(forKey: IntroView.seenKey) {
            let library = NSApp.mainWindow ?? NSApp.windows.first { !($0 is NSPanel) && $0.isVisible && $0.styleMask.contains(.titled) }
            library?.setFrame(frame, display: true)
        }
        let stage = StageWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        stage.isOpaque = false
        stage.backgroundColor = .clear
        stage.hasShadow = true
        stage.isReleasedWhenClosed = false
        // Over every ordinary window, under the Dock, the menu bar and SaveX's own floating bar
        // (the introduction asks you to try the shortcut, and the bar has to come up over it).
        stage.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        stage.collectionBehavior = [.fullScreenAuxiliary, .stationary, .ignoresCycle]
        let content = NSHostingView(rootView: IntroStage(finish: { dismiss(then: onFinish) })
            .environmentObject(LibraryStore.shared))
        content.wantsLayer = true
        content.layer?.cornerRadius = 18
        content.layer?.cornerCurve = .continuous
        content.layer?.masksToBounds = true
        stage.contentView = content
        stage.setFrame(frame, display: true)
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
