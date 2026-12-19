import AppKit
import Carbon.HIToolbox
import SwiftUI

/// One key combination, as Carbon wants it, plus how to show it ("⌃⌥D").
struct Shortcut: Codable, Equatable {
    var keyCode: Int
    var modifiers: Int
    var display: String

    static func symbols(carbon modifiers: Int) -> String {
        var text = ""
        if modifiers & controlKey != 0 { text += "⌃" }
        if modifiers & optionKey != 0 { text += "⌥" }
        if modifiers & shiftKey != 0 { text += "⇧" }
        if modifiers & cmdKey != 0 { text += "⌘" }
        return text
    }
}

/// The three things MarkX does from anywhere on the Mac.
enum ShortcutAction: String, CaseIterable, Identifiable {
    case bar, clipboard, screenshot

    var id: String { rawValue }
    var hotKeyID: UInt32 { UInt32(Self.allCases.firstIndex(of: self)! + 1) }

    var title: String {
        switch self {
        case .bar: "Çubuğu aç"
        case .clipboard: "Panodakini kaydet"
        case .screenshot: "Ekrandan bölge al"
        }
    }

    var detail: String {
        switch self {
        case .bar: "Link yapıştır, not yaz, görsel bırak"
        case .clipboard: "Çubuk, kopyaladığın şeyle birlikte açılır"
        case .screenshot: "Seçtiğin bölge çubuğa düşer"
        }
    }

    /// All three sit under the left hand: ⌃⌥ with D, V, S.
    var standard: Shortcut {
        let mods = controlKey | optionKey
        switch self {
        case .bar: return Shortcut(keyCode: kVK_ANSI_D, modifiers: mods, display: "⌃⌥D")
        case .clipboard: return Shortcut(keyCode: kVK_ANSI_V, modifiers: mods, display: "⌃⌥V")
        case .screenshot: return Shortcut(keyCode: kVK_ANSI_S, modifiers: mods, display: "⌃⌥S")
        }
    }

    @MainActor
    func run() {
        switch self {
        case .bar: GlobalBar.shared.show()
        case .clipboard: GlobalBar.shared.show(adding: Capture.fromPasteboard())
        case .screenshot: Screenshot.capture()
        }
    }
}

/// The global shortcuts and where they are remembered. Views read `display(_:)` so every
/// hint in the app shows whatever the user chose.
@MainActor
final class Shortcuts: ObservableObject {
    static let shared = Shortcuts()

    @Published private(set) var current: [ShortcutAction: Shortcut] = [:]
    private let defaults = UserDefaults.standard

    private init() {
        for action in ShortcutAction.allCases {
            if let data = defaults.data(forKey: key(action)),
               let saved = try? JSONDecoder().decode(Shortcut.self, from: data) {
                current[action] = saved
            } else {
                current[action] = action.standard
            }
        }
    }

    private func key(_ action: ShortcutAction) -> String { "shortcut.\(action.rawValue)" }

    func shortcut(_ action: ShortcutAction) -> Shortcut { current[action] ?? action.standard }
    func display(_ action: ShortcutAction) -> String { shortcut(action).display }

    func registerAll() {
        for action in ShortcutAction.allCases { register(action) }
    }

    /// While a new combination is being recorded, the old ones must not fire.
    func pause() {
        for action in ShortcutAction.allCases { HotKeyCenter.shared.unregister(id: action.hotKeyID) }
    }

    @discardableResult
    private func register(_ action: ShortcutAction) -> Bool {
        let shortcut = shortcut(action)
        return HotKeyCenter.shared.register(id: action.hotKeyID, keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) {
            Task { @MainActor in action.run() }
        }
    }

    /// Returns a message when the combination can't be used, nil when it was set.
    func set(_ shortcut: Shortcut, for action: ShortcutAction) -> String? {
        if let clash = ShortcutAction.allCases.first(where: { $0 != action && self.shortcut($0).keyCode == shortcut.keyCode && self.shortcut($0).modifiers == shortcut.modifiers }) {
            return "\(shortcut.display) zaten “\(clash.title)” için kullanılıyor."
        }
        let previous = self.shortcut(action)
        current[action] = shortcut
        guard register(action) else {
            current[action] = previous
            register(action)
            return "\(shortcut.display) kullanılamıyor. Başka bir uygulama almış olabilir, farklı bir kısayol dene."
        }
        defaults.set(try? JSONEncoder().encode(shortcut), forKey: key(action))
        return nil
    }

    func reset() {
        for action in ShortcutAction.allCases {
            defaults.removeObject(forKey: key(action))
            current[action] = action.standard
        }
        registerAll()
    }
}

/// The small window where the shortcuts are changed (⌘, or the menu-bar panel's menu).
@MainActor
enum ShortcutsWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let fresh = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
            fresh.title = "Kısayollar"
            fresh.titlebarAppearsTransparent = true
            fresh.isReleasedWhenClosed = false
            fresh.backgroundColor = NSColor(white: 0.09, alpha: 1)
            fresh.contentViewController = NSHostingController(rootView: ShortcutsView().preferredColorScheme(.dark))
            fresh.center()
            window = fresh
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct ShortcutsView: View {
    @ObservedObject private var shortcuts = Shortcuts.shared
    @State private var recording: ShortcutAction?
    @State private var message: String?
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Kısayollar").font(.system(size: 17, weight: .bold))
                Text("Pencere kapalıyken de, hangi uygulamada olursan ol çalışır.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(ShortcutAction.allCases) { action in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(action.title).font(.system(size: 13, weight: .semibold))
                            Text(action.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { toggle(action) } label: {
                            Text(recording == action ? "Tuşlara bas…" : shortcuts.display(action))
                                .font(.system(size: 13, weight: .semibold, design: recording == action ? .default : .rounded))
                                .foregroundStyle(recording == action ? Color.black : Color.white)
                                .frame(minWidth: 96)
                                .frame(height: 30)
                                .background(Capsule().fill(recording == action ? Color.white : Color.white.opacity(0.12)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Değiştirmek için tıkla, yeni tuşlara bas")
                        .accessibilityLabel("\(action.title) kısayolu: \(shortcuts.display(action))")
                    }
                    .padding(.vertical, 10)
                    if action != ShortcutAction.allCases.last { Divider().opacity(0.4) }
                }
            }
            HStack {
                Text(message ?? "Değiştirmek için kısayola tıkla, yeni tuşlara bas. Esc ile vazgeç.")
                    .font(.system(size: 11))
                    .foregroundStyle(message == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color(red: 1, green: 0.78, blue: 0.35)))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Varsayılana dön") { stop(); shortcuts.reset(); message = nil }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 34)
        .padding(.bottom, 18)
        .frame(width: 420)
        .onDisappear { stop() }
    }

    private func toggle(_ action: ShortcutAction) {
        if recording == action { stop(); return }
        stop()
        message = nil
        recording = action
        shortcuts.pause()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            capture(event, for: action)
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording != nil { shortcuts.registerAll() }
        recording = nil
    }

    private func capture(_ event: NSEvent, for action: ShortcutAction) {
        if event.keyCode == UInt16(kVK_Escape) { stop(); return }
        var mods = 0
        if event.modifierFlags.contains(.control) { mods |= controlKey }
        if event.modifierFlags.contains(.option) { mods |= optionKey }
        if event.modifierFlags.contains(.shift) { mods |= shiftKey }
        if event.modifierFlags.contains(.command) { mods |= cmdKey }
        // A global shortcut without ⌃, ⌥ or ⌘ would swallow ordinary typing everywhere.
        guard mods & (controlKey | optionKey | cmdKey) != 0 else {
            message = "Kısayolda ⌃, ⌥ ya da ⌘ olmalı. Biriyle birlikte bir tuşa bas."
            return
        }
        let shortcut = Shortcut(keyCode: Int(event.keyCode), modifiers: mods,
                                display: Shortcut.symbols(carbon: mods) + Self.keyName(event))
        stop()
        message = shortcuts.set(shortcut, for: action)
    }

    private static func keyName(_ event: NSEvent) -> String {
        switch Int(event.keyCode) {
        case kVK_Space: return "Boşluk"
        case kVK_Return: return "↵"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        default:
            // With ⌥ held the character itself changes (⌥D is "∂"), so ask for the plain key.
            let plain = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? ""
            return plain.isEmpty ? "#\(event.keyCode)" : plain.uppercased()
        }
    }
}
