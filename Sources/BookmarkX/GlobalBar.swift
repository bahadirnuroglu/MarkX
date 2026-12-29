import AppKit
import SwiftUI

private final class GlobalBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The bar, floating at the bottom of the screen without the app window: the global
/// shortcut, screenshots and the browser extension all land here. Clicking elsewhere
/// closes it, and whatever was in it is still there the next time it opens.
@MainActor
final class GlobalBar: NSObject, NSWindowDelegate {
    static let shared = GlobalBar()

    let model = BarModel(floating: true)
    private var panel: GlobalBarPanel?
    private var closing = false

    /// Clear space around the bar inside its window, so its shadow fades out instead of being cut at the edge.
    private static let shadowRoom = 90.0
    private static let size = CGSize(width: 720 + shadowRoom * 2, height: 520 + shadowRoom)

    override init() {
        super.init()
        model.onSaved = { [weak self] in
            // Leave the confirmation on screen for a moment, then get out of the way.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { self?.hide() }
        }
        model.onPlainReturn = { [weak self] query in
            self?.hide()
            self?.model.clear()
            AppActions.showLibrary(search: query)
        }
    }

    /// Pass something already captured (screenshot, page from the extension) or nothing to start empty.
    func show(adding capture: Capture? = nil) {
        if let capture { model.queue(capture) }
        let panel = self.panel ?? makePanel()
        self.panel = panel

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        let target = NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 24 - Self.shadowRoom)

        if !panel.isVisible {
            // Rise into place from just below.
            panel.alphaValue = 0
            panel.setFrameOrigin(NSPoint(x: target.x, y: target.y - 28))
        }
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.24
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().alphaValue = 1
            panel.animator().setFrameOrigin(target)
        }
        model.focusTick += 1
        // The very first time, the field doesn't exist yet when the tick above fires: ask again once it does.
        for delay in [0.08, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.panel?.isVisible == true else { return }
                self.model.focusTick += 1
            }
        }
    }

    func hide() {
        guard let panel, panel.isVisible, !closing else { return }
        closing = true
        let origin = panel.frame.origin
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            panel.animator().alphaValue = 0
            panel.animator().setFrameOrigin(NSPoint(x: origin.x, y: origin.y - 18))
        }, completionHandler: {
            MainActor.assumeIsolated {
                panel.orderOut(nil)
                self.closing = false
            }
        })
    }

    private func makePanel() -> GlobalBarPanel {
        // Tall and transparent: the queue of links grows upward inside it, the bar stays at the bottom.
        let panel = GlobalBarPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.size.width, height: Self.size.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        let root = VStack(spacing: 0) {
            Spacer(minLength: 0)
            CommandBarView(model: model, onClose: { [weak self] in self?.hide() })
                .padding(.horizontal, 50 + Self.shadowRoom)
                .padding(.bottom, 44 + Self.shadowRoom)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .preferredColorScheme(.dark)
        // AppKit takes the drops (see DropCatcher). It lies on top of the SwiftUI bar so the text
        // field underneath can't swallow them, and lets every click through.
        let container = NSView(frame: NSRect(x: 0, y: 0, width: Self.size.width, height: Self.size.height))
        let host = NSHostingView(rootView: root)
        let catcher = DropCatcher(frame: container.bounds)
        for view in [host, catcher] as [NSView] {
            view.frame = container.bounds
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
        }
        catcher.onHover = { [weak self] over in self?.model.dropHover = over }
        catcher.onCapture = { [weak self] capture in
            guard let self else { return }
            self.model.queue(capture)
            // Dragging started in another app, so take the keyboard back for the keywords.
            self.panel?.makeKeyAndOrderFront(nil)
            self.model.focusTick += 1
        }
        panel.contentView = container
        panel.setContentSize(NSSize(width: Self.size.width, height: Self.size.height))
        return panel
    }

    /// Click anywhere else and it closes. The draft stays in the model for next time.
    /// Unless the click is the start of a drag: then it stays until the button is released,
    /// and stays for good if the thing was dropped on it.
    nonisolated func windowDidResignKey(_ notification: Notification) {
        Task { @MainActor in self.hideUnlessDragging() }
    }

    private func hideUnlessDragging() {
        guard let panel, panel.isVisible, !panel.isKeyWindow else { return }
        // A question asked from the bar (a new folder's name) is up: the bar waits behind it.
        if FolderPrompt.floatingIsUp { return }
        if NSEvent.pressedMouseButtons != 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.hideUnlessDragging() }
            return
        }
        // Released over the bar: that was a drop (or about to be one), keep it.
        if panel.frame.contains(NSEvent.mouseLocation) { return }
        hide()
    }
}

/// Things that need the app's scene (opening the library window) from places that don't have it.
@MainActor
enum AppActions {
    static var openMain: () -> Void = {}

    static func showLibrary(search: String? = nil) {
        if let library = NSApp.windows.first(where: \.isLibrary), library.isMiniaturized { library.deminiaturize(nil) } else { openMain() }
        NSApp.activate(ignoringOtherApps: true)
        if let search { LibraryStore.shared.searchRequest = search }
    }
}
