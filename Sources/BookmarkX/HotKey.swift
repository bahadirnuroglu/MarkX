import AppKit
import Carbon.HIToolbox

/// System-wide shortcuts via Carbon hot keys (no Accessibility permission needed).
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var installed = false

    /// Registers (or replaces) the hot key with this id. Returns false when the system refuses it.
    @discardableResult
    func register(id: UInt32, keyCode: Int, modifiers: Int, handler: @escaping () -> Void) -> Bool {
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), hotKeyCallback, 1, &spec, nil, nil)
        }
        unregister(id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers),
                                         EventHotKeyID(signature: 0x424B_4D58, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            NSLog("MarkX: could not register hot key \(keyCode) (\(status))")
            return false
        }
        handlers[id] = handler
        refs[id] = ref
        return true
    }

    func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        handlers[id] = nil
    }

    fileprivate func fire(_ id: UInt32) { handlers[id]?() }
}

private func hotKeyCallback(_: EventHandlerCallRef?, event: EventRef?, _: UnsafeMutableRawPointer?) -> OSStatus {
    var id = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard status == noErr else { return status }
    let fired = id.id
    DispatchQueue.main.async { HotKeyCenter.shared.fire(fired) }
    return noErr
}

enum Screenshot {
    /// Whether macOS lets MarkX see other apps' windows in a screenshot.
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows macOS's own request (once), which leads to System Settings.
    static func ask() {
        guard !allowed else { return }
        if !CGRequestScreenCaptureAccess(),
           let pane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            // Asked before and not given: macOS stays silent, so open the right page ourselves.
            NSWorkspace.shared.open(pane)
        }
    }

    /// Lets the user drag a region, then hands the image to Quick Add.
    static func capture() {
        // First time without the permission: macOS shows its own request, and this capture goes on
        // with what it is allowed to see.
        if !allowed { ask() }
        let tmp = FileManager.default.temporaryDirectory.appending(path: "bookmarkx-\(UUID().uuidString).png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-x", tmp.path]
        process.terminationHandler = { _ in
            guard let data = try? Data(contentsOf: tmp) else { return } // cancelled with esc
            try? FileManager.default.removeItem(at: tmp)
            Task { @MainActor in GlobalBar.shared.show(adding: .image(data)) }
        }
        try? process.run()
    }
}
