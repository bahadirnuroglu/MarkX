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
        Window("MarkX", id: "main") {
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
                Divider()
                Button("Paylaşılan Klasörü Aç…") { Backup.openSharedWithPanel() }
                    .keyboardShortcut("o")
                Button("Kütüphaneyi Yedekle…") { Backup.exportWithPanel() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Yedekten İçe Aktar…") { Backup.importWithPanel() }
                Divider()
                Button("Tarayıcı Eklentisini Kur…") { ExtensionHelp.install() }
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
                Image(nsImage: icon).accessibilityLabel("MarkX")
            } else {
                Image(systemName: "bookmark.fill")
            }
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Shortcuts.shared.registerAll()
        LocalBridge.shared.start()
        DebugHooks.run()
        // Quietly, in the background: a weekly backup, and a look for a newer release. Again every six hours
        // for a Mac that is never restarted.
        Task { @MainActor in
            while true {
                await AppSettings.shared.backUpIfDue()
                await AppSettings.shared.checkForUpdate()
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    /// A .markx file double-clicked in Finder (or dropped on the Dock icon): look inside before importing.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { Backup.isPackage($0) }) else { return }
        Backup.preview(url)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
