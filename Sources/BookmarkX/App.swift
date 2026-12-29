import AppKit
import Carbon.HIToolbox
import SwiftUI

@main
struct BookmarkXApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = LibraryStore.shared

    /// The HubX X as a template image, so the menu bar tints it for light and dark.
    private static let menuBarIcon: NSImage? = {
        guard let url = Bundle.main.url(forResource: "markx-menubar", withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 15 * 141.28 / 132.84, height: 15)
        image.isTemplate = true
        return image
    }()

    var body: some Scene {
        Window("SaveX", id: "main") {
            MainView()
                .environmentObject(store)
                .frame(minWidth: 760, minHeight: 520)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Yeni Kayıt") { GlobalBar.shared.show() }
                    .keyboardShortcut("n")
                Button("Ekran Görüntüsü Al") { Screenshot.capture() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button("Silmeyi Geri Al") { store.undoDelete() }
                    .keyboardShortcut("z")
                    .disabled(store.deletedBatch.isEmpty)
                Button("Kütüphanede Ara") { store.focusSearch += 1 }
                    .keyboardShortcut("k")
                Divider()
                Button("Tarayıcı Yer İmlerini İçe Aktar…") { store.showImport = true }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("X Yer İşaretlerini Al…") { XBookmarks.shared.show() }
                Button("X'ten Yenileri Getir") { XBookmarks.shared.fetchNew() }
                    .keyboardShortcut("x", modifiers: [.command, .shift])
                Divider()
                Button("Paylaşılan Klasörü Aç…") { Backup.openSharedWithPanel() }
                    .keyboardShortcut("o")
                Button("Kütüphaneyi Yedekle…") { Backup.exportWithPanel() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Yedekten İçe Aktar…") { Backup.importWithPanel() }
                Divider()
                Button("Kelimeleri Düzenle…") { KeywordsWindow.show() }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
            }
        }

        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Ayarlar…") { ShortcutsWindow.show() }
                    .keyboardShortcut(",")
            }
            CommandGroup(replacing: .help) {
                Button("SaveX Rehberi") { GuideWindow.show() }
                    .keyboardShortcut("?")
                Button("Tanıtımı İzle") {
                    AppActions.showLibrary(search: nil)
                    NotificationCenter.default.post(name: IntroView.show, object: nil)
                }
            }
        }

        MenuBarExtra {
            MenuPanel().environmentObject(store)
        } label: {
            if let icon = Self.menuBarIcon {
                Image(nsImage: icon).accessibilityLabel("SaveX")
            } else {
                Image(systemName: "bookmark.fill")
            }
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// "SaveX'e Kaydet" in the right-click menu of Finder and other apps (declared in Info.plist).
    @objc func saveToMarkX(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        // What was clicked comes on its own pasteboard: files, a link, a picture or text. It goes to
        // the floating bar like anything else, to be given its word.
        guard let capture = Capture.fromPasteboard(pasteboard) else {
            error.pointee = "SaveX bunu kaydedemedi." as NSString
            return
        }
        // Not brought forward: the bar is a panel over whatever is in front, and the library
        // window coming up would take the keyboard from it (and close it).
        GlobalBar.shared.show(adding: capture)
    }

    func applicationWillFinishLaunching(_ notification: Notification) { Rename.moveIfNeeded() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        Shortcuts.shared.registerAll()
        // A shortcut that silently does nothing is the worst kind: say so once, with the way to fix it.
        if !AppSettings.testing, !Shortcuts.shared.unavailable.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let taken = Shortcuts.shared.unavailable.map { "\(Shortcuts.shared.display($0)) (\($0.title))" }.joined(separator: ", ")
                let alert = NSAlert()
                alert.messageText = "Bir kısayol başka bir uygulamada kullanılıyor"
                alert.informativeText = "\(taken) SaveX'te çalışmayacak. Ayarlar'dan başka bir kısayol verebilirsin."
                alert.addButton(withTitle: "Ayarları Aç")
                alert.addButton(withTitle: "Sonra")
                if alert.runModal() == .alertFirstButtonReturn { ShortcutsWindow.show() }
            }
        }
        LocalBridge.shared.start()
        Rename.settle()
        DebugHooks.run()
        Rest.watch()
        // Quietly, once the window is up: a weekly backup, and a look for a newer release, which goes on
        // every few minutes for as long as SaveX runs.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            await AppSettings.shared.backUpIfDue()
            AppSettings.shared.watchForUpdates()
        }
        Rest.keepHouse()
    }

    /// A .markx file double-clicked in Finder (or dropped on the Dock icon): look inside before importing.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { Backup.isPackage($0) }) else { return }
        Backup.preview(url)
    }

    /// The Dock icon was clicked: that always means the library. Left to the system, a library in the Dock (or
    /// closed) stayed there whenever another window of ours, the settings or the guide, was open.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard let library = NSApp.windows.first(where: \.isLibrary), library.isVisible else {
            AppActions.showLibrary()
            return false
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Something was dropped or captured into the floating bar and never given a keyword: it exists
    /// only in memory, so quitting would lose it.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let waiting = GlobalBar.shared.model.pending.count
        guard waiting > 0, !AppSettings.testing else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = waiting == 1 ? "Çubukta kaydedilmemiş bir şey var" : "Çubukta kaydedilmemiş \(waiting) şey var"
        alert.informativeText = "Kelime yazıp Enter'a basmadığın için henüz kaydedilmedi. Çıkarsan kaybolur."
        alert.addButton(withTitle: "Çubuğu Aç")
        alert.addButton(withTitle: "Yine de Çık")
        if alert.runModal() == .alertFirstButtonReturn {
            GlobalBar.shared.show()
            return .terminateCancel
        }
        return .terminateNow
    }
}
