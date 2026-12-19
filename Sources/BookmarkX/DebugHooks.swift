import AppKit
import SwiftUI

/// Launch arguments used to smoke-test the app without touching the real library:
///   --seed-demo            add a handful of sample items (run with BOOKMARKX_HOME set)
///   --import-file <path>   import a Chromium "Bookmarks" file or an exported .html
///   --query <text>         start with this search
///   --snapshot <png path>  render the main window to a PNG after a few seconds, then quit
@MainActor
enum DebugHooks {
    private static var panelPreview: NSWindow?

    static func run() {
        let args = CommandLine.arguments
        func value(after flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        }

        if args.contains("--seed-demo"), LibraryStore.shared.total == 0 { seed() }
        if let path = value(after: "--import-file") {
            let parsed = Importer.parse(file: URL(fileURLWithPath: path))
            let outcome = LibraryStore.shared.importBookmarks(parsed, foldersAsKeywords: true)
            print("import: parsed \(parsed.count), added \(outcome.added), skipped \(outcome.skipped)")
        }
        // --export <path> / --restore <path>: run a backup round trip without the panels, then quit.
        if let path = value(after: "--export") {
            Task { @MainActor in
                do { print("export: \(try await LibraryStore.shared.exportLibrary(to: URL(fileURLWithPath: path))) items") }
                catch { print("export failed: \(error)") }
                exit(0)
            }
        }
        if let path = value(after: "--restore") {
            Task { @MainActor in
                do {
                    let outcome = try await LibraryStore.shared.importLibrary(from: URL(fileURLWithPath: path))
                    print("restore: added \(outcome.added), skipped \(outcome.skipped)")
                } catch { print("restore failed: \(error)") }
                exit(0)
            }
        }
        // --panel: show the menu-bar panel in a plain window, so it can be captured.
        if args.contains("--panel") {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            window.title = "panel-preview"
            window.contentViewController = NSHostingController(rootView: MenuPanel().environmentObject(LibraryStore.shared))
            window.isReleasedWhenClosed = false
            window.backgroundColor = NSColor(white: 0.11, alpha: 1)
            window.center()
            window.makeKeyAndOrderFront(nil)
            panelPreview = window
        }
        if let path = value(after: "--drop"), let provider = NSItemProvider(contentsOf: URL(fileURLWithPath: path)) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { _ = DropHandler.load([provider]) { GlobalBar.shared.show(adding: $0) } }
        }
        if let path = value(after: "--open-shared") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Backup.preview(URL(fileURLWithPath: path)) }
        }
        if let pair = value(after: "--share-folder")?.split(separator: "=", maxSplits: 1).map(String.init), pair.count == 2,
           let folder = LibraryStore.shared.folders.first(where: { $0.name == pair[0] }) {
            Task { @MainActor in
                let count = try? await LibraryStore.shared.exportFolder(folder.id, to: URL(fileURLWithPath: pair[1]))
                print("shared \(count ?? -1)")
            }
        }
        if let query = value(after: "--query") { LibraryStore.shared.query = query }
        if let path = value(after: "--snapshot") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                MainActor.assumeIsolated {
                    snapshot(to: path)
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private static func seed() {
        let store = LibraryStore.shared
        let samples: [(NSColor, NSColor, CGSize, String)] = [
            (.systemIndigo, .systemPink, CGSize(width: 900, height: 1300), "onboarding, glass, mor gradient"),
            (.systemOrange, .systemYellow, CGSize(width: 1400, height: 900), "paywall, sıcak renkler, yıllık plan"),
            (.systemTeal, .systemBlue, CGSize(width: 1000, height: 1000), "ikon seti, 3d, yumuşak ışık"),
            (.black, .darkGray, CGSize(width: 1200, height: 800), "dark mode dashboard, grafik"),
            (.systemGreen, .systemMint, CGSize(width: 800, height: 1100), "empty state illüstrasyon"),
        ]
        for (a, b, size, keywords) in samples {
            if let data = gradient(a, b, size) { store.add(.image(data), keywords: Keywords.parse(keywords)) }
        }
        if let data = textImage(["Start your free trial", "7 gün ücretsiz dene", "Restore purchases"]) {
            store.add(.image(data), keywords: [])
        }
        store.add(.text("Paywall'da yıllık planı varsayılan seçili göster, haftalık fiyatı küçük yaz."),
                  keywords: ["paywall", "fikir"])
        if let url = URL(string: "https://developer.apple.com/design/human-interface-guidelines") {
            store.add(.url(url), keywords: ["hig", "apple", "guideline"])
        }
    }

    private static func gradient(_ a: NSColor, _ b: NSColor, _ size: CGSize) -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGradient(starting: a, ending: b)?.draw(in: NSRect(origin: .zero, size: size), angle: 60)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    private static func textImage(_ lines: [String]) -> Data? {
        let size = CGSize(width: 1000, height: 700)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        for (i, line) in lines.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 80, y: 500 - CGFloat(i) * 150), withAttributes: [
                .font: NSFont.systemFont(ofSize: 64, weight: .semibold), .foregroundColor: NSColor.black,
            ])
        }
        image.unlockFocus()
        return image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
    }

    private static func snapshot(to path: String) {
        guard let view = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true })?.contentView
                ?? NSApp.windows.first(where: { !($0 is NSPanel) && $0.contentView != nil && $0.frame.width > 400 })?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else {
            NSLog("BookmarkX: no window to snapshot")
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
