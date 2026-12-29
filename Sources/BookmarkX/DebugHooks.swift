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
        Bench.runIfAsked()
        let args = CommandLine.arguments
        func value(after flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        }

        if args.contains("--seed-demo"), LibraryStore.shared.total == 0 { seed() }
        if let path = value(after: "--import-file") {
            let parsed = Importer.parse(file: URL(fileURLWithPath: path))
            Task { @MainActor in
                let outcome = await LibraryStore.shared.importBookmarks(parsed, foldersAsKeywords: true)
                print("import: parsed \(parsed.count), added \(outcome.added), skipped \(outcome.skipped)")
            }
        }
        // --settings / --keywords: open that window, so it can be captured.
        if args.contains("--settings") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { ShortcutsWindow.show() } }
        // --pretend-update <version>: show the update strip. --self-update: run the one-click update now
        // (with MARKX_UPDATE_URL pointing at a zip, and MARKX_UPDATE_NO_OPEN so the new copy is not opened).
        if let version = value(after: "--pretend-update") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { AppSettings.shared.pretendUpdate(version) } }
        }
        if args.contains("--self-update") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Task { @MainActor in await AppSettings.shared.installUpdate() } }
        }
        // --close-after <s>: closes the viewer (opened with --open), to look at how it leaves.
        if let after = value(after: "--close-after").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { MainActor.assumeIsolated { print("closing"); fflush(stdout); LibraryStore.shared.openRequest = "" } }
        }
        // --guide [topic]: the guide, on that page.
        if args.contains("--guide") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { GuideWindow.show() } }
        // --x-probe: the X window, printing what kind of page it is on (counts only).
        if args.contains("--x-probe") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { XBookmarks.shared.show() } }
        // --x-take: open the X window and press its button as soon as it can be pressed.
        if args.contains("--x-take") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                XBookmarks.shared.show()
                for _ in 0..<120 where !XBookmarks.shared.ready { try? await Task.sleep(for: .seconds(1)) }
                XBookmarks.shared.collect()
            }
        }
        // --x-new [html]: look for new posts, as the button does.
        if args.contains("--x-new") {
            let page = value(after: "--x-new").flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { XBookmarks.shared.fetchNew(page: page) }
        }
        // --x-page <html>: the X window on a stand-in page, collecting by itself.
        if let path = value(after: "--x-page"), let html = try? String(contentsOfFile: path, encoding: .utf8) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                XBookmarks.shared.show(page: html)
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { XBookmarks.shared.collect() }
            }
        }
        if args.contains("--import-sheet") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { LibraryStore.shared.showImport = true } }
        if args.contains("--keywords") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { KeywordsWindow.show() } }
        // --selftest: exercise the library's rules that have no screen of their own, print the results, quit.
        if args.contains("--selftest") {
            Task { @MainActor in
                let store = LibraryStore.shared
                var failures = 0
                func check(_ name: String, _ ok: Bool) { print((ok ? "PASS " : "FAIL ") + name); if !ok { failures += 1 } }
                func png(_ gray: CGFloat) -> Data {
                    let image = NSImage(size: NSSize(width: 40, height: 30), flipped: false) { rect in
                        NSColor(white: gray, alpha: 1).setFill(); rect.fill(); return true
                    }
                    return NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
                }
                let before = store.total
                let a = png(0.2)
                store.add(.image(a), keywords: ["bir"])
                let first = store.lastAddedIDs.first
                check("image is saved", store.lastAddedIDs.count == 1 && store.total == before + 1)
                store.add(.image(a), keywords: ["iki"])
                check("same image again makes no new item", store.lastAddedIDs.isEmpty && store.total == before + 1)
                check("same image again is reported as known", store.lastKnownIDs == [first].compactMap { $0 })
                check("its words are added to the first", first.flatMap { store.item($0) }?.keywords == ["bir", "iki"])
                store.add(.image(png(0.7)), keywords: ["bir"])
                check("a different image is saved", store.lastAddedIDs.count == 1 && store.total == before + 2)
                let file = FileManager.default.temporaryDirectory.appending(path: "markx-selftest-\(UUID().uuidString).png")
                try? png(0.45).write(to: file)
                store.add(.files([file]), keywords: ["dosya"])
                check("file is saved", store.lastAddedIDs.count == 1)
                store.add(.files([file]), keywords: ["tekrar"])
                check("same file again makes no new item", store.lastAddedIDs.isEmpty && store.lastKnownIDs.count == 1)
                try? FileManager.default.removeItem(at: file)

                store.add(.url(URL(string: "https://example.org/selftest-1")!, title: nil), keywords: ["avatar"])
                let one = store.lastAddedIDs.first
                store.add(.url(URL(string: "https://example.org/selftest-2")!, title: nil), keywords: ["avatars", "ikon"])
                let two = store.lastAddedIDs.first
                check("counts see both words", store.keywordCounts().contains { $0.word == "avatars" && $0.count == 1 })
                let changed = store.renameKeyword("avatars", to: "avatar")
                check("rename changes one item", changed == 1)
                check("renamed item has the new word once", two.flatMap { store.item($0) }?.keywords == ["avatar", "ikon"])
                check("the two words are now one", store.keywordCounts().first { $0.word == "avatar" }?.count == 2
                      && !store.keywordCounts().contains { $0.word == "avatars" })
                let outcome = store.removeKeyword("avatar")
                check("remove takes it off the item that has another word", outcome.removed == 1 && two.flatMap { store.item($0) }?.keywords == ["ikon"])
                check("remove leaves it where it is the only word", outcome.kept == 1 && one.flatMap { store.item($0) }?.keywords == ["avatar"])

                // the same page under a slightly different address
                store.add(.url(URL(string: "https://www.example.org/selftest-page/?utm_source=x")!, title: nil), keywords: ["sayfa"])
                check("same page with www, slash and utm is recognised", store.existingLink(URL(string: "https://example.org/selftest-page")!) != nil)
                check("a different page is not", store.existingLink(URL(string: "https://example.org/selftest-other")!) == nil)
                check("a query that matters is kept apart", LibraryStore.canonical(URL(string: "https://a.co/p?id=1")!) != LibraryStore.canonical(URL(string: "https://a.co/p?id=2")!))

                // typed words that look like addresses
                check("three.js typed is a word", TextFold.detectURL("three.js", typed: true) == nil)
                check("figma.com typed is a word", TextFold.detectURL("figma.com", typed: true) == nil)
                check("figma.com/file typed is a link", TextFold.detectURL("figma.com/file", typed: true) != nil)
                check("https typed is a link", TextFold.detectURL("https://figma.com", typed: true) != nil)
                check("figma.com pasted is a link", TextFold.detectURL("figma.com") != nil)

                // what cannot be saved is counted, not passed off as known
                store.add(.files([FileManager.default.temporaryDirectory]), keywords: ["klasor"])
                check("a folder is counted as failed", store.lastFailed == 1 && store.lastAddedIDs.isEmpty && store.lastKnownIDs.isEmpty)

                // folders
                if let x = store.createFolder("Selftest A"), let y = store.createFolder("Selftest B") {
                    store.renameFolder(y.id, to: "selftest a")
                    check("a folder cannot take another's name", store.folders.first { $0.id == y.id }?.name == "Selftest B")
                    store.deleteFolder(x.id); store.deleteFolder(y.id)
                }

                // a picture that cannot be fetched stays a picture and waits to be tried again
                store.add(.remoteImage(URL(string: "http://127.0.0.1:9/markx-selftest.png")!, page: nil, title: "inmeyen"), keywords: ["inmeyen"])
                let stuck = store.lastAddedIDs.first
                try? await Task.sleep(for: .seconds(3))
                check("a failed download is still an image", stuck.flatMap { store.item($0) }?.kind == .image)

                // a backup written over an older one
                let backup = FileManager.default.temporaryDirectory.appending(path: "markx-selftest-\(UUID().uuidString).markx")
                let wroteOnce = (try? await store.exportLibrary(to: backup)) ?? -1
                let wroteTwice = (try? await store.exportLibrary(to: backup)) ?? -1
                let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: backup.deletingLastPathComponent().path)) ?? [])
                    .filter { $0.contains(backup.lastPathComponent) && $0 != backup.lastPathComponent }
                check("backup can be written twice to one place", wroteOnce == store.total && wroteTwice == store.total && FileManager.default.fileExists(atPath: backup.path))
                check("no half-written file is left behind", leftovers.isEmpty)
                try? FileManager.default.removeItem(at: backup)

                // searching and filtering pick from memory: the answers must match what is stored
                store.add(.text("selftest zebra notu"), keywords: ["zebra"])
                store.query = "zebra"
                check("search finds the note", store.items.count == 1 && store.items.first?.kind == .note)
                store.filter = .image
                check("a kind filter on top of a search", store.items.isEmpty)
                store.filter = nil
                store.query = ""
                check("clearing the search brings everything back", store.items.count == store.total)
                if let folder = store.createFolder("Selftest Klasör"), let note = store.items.first(where: { $0.kind == .note }) {
                    store.setFolder(folder.id, contains: true, for: [note.id])
                    store.folderFilter = folder.id
                    check("a folder shows what is in it", store.items.map(\.id) == [note.id])
                    store.folderFilter = nil
                    store.deleteFolder(folder.id)
                }

                // "Görseli Kopyala", on a clipboard of its own so the user's is left alone
                let withPicture = store.items.first { $0.kind == .image && store.fileURL($0).map { FileManager.default.fileExists(atPath: $0.path) } == true }
                check("there is a picture to copy", withPicture != nil)
                if let image = withPicture, let picture = store.pictureURL(image) {
                    let board = NSPasteboard.withUniqueName()
                    ItemActions.copy(file: picture, asImage: true, to: board)
                    let copied = NSImage(pasteboard: board)?.representations.first?.pixelsWide
                    check("a picture is copied at its full size", copied != nil && copied == NSImage(contentsOf: picture)?.representations.first?.pixelsWide)
                    if let name = image.thumbName {
                        ItemActions.copy(file: store.thumbsDir.appending(path: name), asImage: true, to: board)
                        check("what a card shows is copied as a picture", NSImage(pasteboard: board) != nil)
                    }
                    board.releaseGlobally()
                }

                // a bookmark import can be taken back whole
                let countBefore = store.total
                let marks = (1...5).map { ImportedBookmark(url: URL(string: "https://selftest.example/\($0)")!, title: "yer imi \($0)", folders: []) }
                let brought = await store.importBookmarks(marks, foldersAsKeywords: false)
                check("bookmarks come in", brought.added == 5 && store.total == countBefore + 5)
                check("and can be taken back", store.undoImport() == 5 && store.total == countBefore)

                check("a long article is still a note", Capture.noteLimit >= 20_000)

                check("⌘C is refused as a global shortcut", Shortcuts.isReserved(keyCode: 8, modifiers: 256))
                check("⌃⌥D is allowed", !Shortcuts.isReserved(keyCode: 2, modifiers: 4096 | 2048))

                check("1.2 is newer than 1.1", AppSettings.isNewer("1.2", than: "1.1"))
                check("1.10 is newer than 1.9", AppSettings.isNewer("1.10", than: "1.9"))
                check("1.1 is not newer than 1.1", !AppSettings.isNewer("1.1", than: "1.1"))
                check("1.1 is not newer than 1.2", !AppSettings.isNewer("1.1", than: "1.2"))
                // a link queued beside a picture is where the picture came from, not a second record
                func picture(_ shade: CGFloat) -> Data {
                    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                    rep.setColor(NSColor(deviceRed: shade, green: 0.3, blue: 0.7, alpha: 1), atX: 3, y: 3)
                    return rep.representation(using: .png, properties: [:])!
                }
                let bar = BarModel(floating: true)
                let origin = URL(string: "https://example.org/selftest-origin")!
                bar.queue(.image(picture(0.1)))
                bar.queue(.url(origin))
                bar.text = "kaynakli"
                let recordsBefore = store.items.count
                bar.submit()
                let sourced = store.items.first { $0.keywords == ["kaynakli"] }
                check("picture + link saves one record", store.items.count == recordsBefore + 1)
                check("the picture keeps the link as its source", sourced?.kind == .image && sourced?.url == origin.absoluteString)
                bar.queue(.image(picture(0.9)))
                bar.queue(.url(URL(string: "https://example.org/selftest-apart")!))
                bar.linkIsSeparate = true
                bar.text = "ayrik"
                bar.submit()
                let apart = store.items.filter { $0.keywords == ["ayrik"] }
                check("told apart, link and picture are two records",
                      apart.count == 2 && apart.contains { $0.kind == .link } && apart.contains { $0.kind == .image && $0.url == nil })
                store.add(.image(picture(0.9)), keywords: ["ayrik"], source: origin)
                check("the same picture again takes the source it lacked", store.items.first { $0.kind == .image && $0.keywords == ["ayrik"] }?.url == origin.absoluteString)
                let found = Links.find(in: "bak: https://dribbble.com/shots/1 ve www.figma.com, bir de a@b.co")
                check("links in a note are found, mail is not", found.map(\.host) == ["dribbble.com", "www.figma.com"])
                check("short link text", Links.short(URL(string: "https://www.dribbble.com/shots/1")!) == "dribbble.com/shots/1")
                // bookmarks from X: a post with a picture is a picture, one with only words is a link that shows them
                let post = URL(string: "https://x.com/selftest/status/1")!, words = URL(string: "https://x.com/selftest/status/2")!
                let posts = [Pin(image: URL(string: "http://127.0.0.1:9/x-selftest.jpg")!, page: post, title: "gorselli", note: "gorselli gonderi metni"),
                             Pin(image: nil, page: words, title: "yazili", note: "yalnizca kelimeler")]
                store.add(.collection(posts, source: "X"), keywords: ["xdeneme"])
                let fromX = store.items.filter { $0.keywords == ["xdeneme"] }
                check("posts come in, in their order", fromX.map(\.title) == ["gorselli", "yazili"])
                check("the picture post keeps link and text", fromX.first?.kind == .image && fromX.first?.url == post.absoluteString && fromX.first?.note == "gorselli gonderi metni")
                check("the words post is a link that shows its text", fromX.last?.kind == .link && fromX.last?.showsText == true)
                store.add(.collection(posts, source: "X"), keywords: ["xdeneme"])
                check("the same posts again add nothing", store.lastAddedIDs.isEmpty && store.lastKnownIDs.count == 2)
                // read from X in one go: straight into a folder, quickly, and back out again
                let many = (1...1500).map { Pin(image: nil, page: URL(string: "https://x.com/cok/status/\($0)")!, title: "cok \($0)", note: "metin \($0)") }
                let had = store.total, clock = Date()
                let brought3 = store.importPosts(many, into: "X deneme")
                let took = Date().timeIntervalSince(clock)
                check("1500 posts go into their folder (\(String(format: "%.1f", took)) s)",
                      brought3.added == 1500 && store.folders.first { $0.name == "X deneme" }?.count == 1500 && took < 4)
                // only what is new: neither what is here nor what was thrown away comes back
                let later = [Pin(image: nil, page: URL(string: "https://x.com/cok/status/9001")!, title: "yepyeni", note: "yepyeni metin")] + many.prefix(3)
                if let gone = store.items.first(where: { $0.url == "https://x.com/cok/status/2" }) { store.delete(gone) }
                check("posts had before are known, deleted ones too", store.knownPosts().isSuperset(of: ["1", "2", "3"]) && !store.knownPosts().contains("9001"))
                let big = store.lastImported
                check("only the new post is added", store.importPosts(later, into: "X deneme", onlyNew: true).added == 1)
                check("and taking it back forgets it", store.undoImport() == 1 && !store.knownPosts().contains("9001"))
                store.undoDelete()
                store.pretendImported(big)
                check("and can be taken back at once", store.undoImport() == 1500 && store.total == had)
                print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
                exit(failures == 0 ? 0 : 1)
            }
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
        // --panel-open: the real one, from the menu bar. It never takes the keyboard, so whoever is typing keeps typing.
        if args.contains("--panel-open") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                // Its class only exists once it has been shown: show and hide it in one go, then show it for good.
                MenuPanel.clickIcon()
                guard let panel = NSApp.windows.first(where: { $0.className.contains("MenuBarExtraWindow") }), let kind = object_getClass(panel),
                      let method = class_getInstanceMethod(kind, #selector(getter: NSWindow.canBecomeKey)) else {
                    FileHandle.standardError.write(Data("no panel: \(NSApp.windows.map(\.className))\n".utf8)); return
                }
                MenuPanel.clickIcon(besides: panel)
                let never: @convention(block) (AnyObject) -> Bool = { _ in false }
                class_replaceMethod(kind, #selector(getter: NSWindow.canBecomeKey), imp_implementationWithBlock(never), method_getTypeEncoding(method))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { if !panel.isVisible { MenuPanel.clickIcon(besides: panel) } }
            }
        }
        if args.contains("--panel-tree") { DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            guard let w = NSApp.windows.first(where: { $0.className.contains("MenuBarExtraWindow") }) else { return }
            func walk(_ v: NSView, _ d: Int) { print(String(repeating: " ", count: d), v.className, v.frame, v.layer?.cornerRadius ?? -1); if d < 5 { v.subviews.forEach { walk($0, d + 1) } } }
            setbuf(stdout, nil)
            print(w.isOpaque, w.backgroundColor as Any, w.hasShadow, w.styleMask); if let r = w.contentView?.superview { walk(r, 0) }; fflush(stdout)
        } }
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
        // --open-folder <name>: choose that folder's tab a moment after the window is up.
        if let name = value(after: "--open-folder") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated {
                    LibraryStore.shared.folderFilter = LibraryStore.shared.folders.first { $0.name == name }?.id
                }
            }
        }
        // Saves a note and asks for it to be opened before the window exists.
        if let text = value(after: "--open-note") {
            LibraryStore.shared.add(.text(text), keywords: ["deneme"])
            LibraryStore.shared.openRequest = LibraryStore.shared.lastAddedIDs.first
        }
        // Opens a saved thing in the viewer before the window exists.
        if let id = value(after: "--open-id") { LibraryStore.shared.openRequest = id }
        // --add-links "a b": save links the way the bar would, to watch their previews come in.
        if let links = value(after: "--add-links") {
            for link in links.split(separator: " ") {
                if let url = URL(string: String(link)) { LibraryStore.shared.add(.url(url), keywords: ["deneme"]) }
            }
        }
        // --probe-focus <dir>: put the keyboard in each text field in turn, with a picture before and after,
        // to see that nothing moves. --probe-esc [full]: open the first card, press esc three times, and say
        // what became of the window after each. --probe-viewer: ⌘↵ and clicks in and around an open card.
        if let dir = value(after: "--probe-focus") {
            Task { @MainActor in try? await Task.sleep(for: .seconds(3)); await probeFocus(into: dir); exit(0) }
        }
        if args.contains("--probe-viewer") {
            Task { @MainActor in try? await Task.sleep(for: .seconds(3)); await probeViewer(); exit(0) }
        }
        if args.contains("--probe-esc") {
            Task { @MainActor in try? await Task.sleep(for: .seconds(3)); await probeEsc(full: args.contains("full")); exit(0) }
        }
        // --probe-window: into the Dock and back the way a click there asks for it, then double-clicks on the
        // window's edges and in the gaps of the top bar, saying what became of the window after each.
        if args.contains("--probe-window") {
            Task { @MainActor in try? await Task.sleep(for: .seconds(3)); await probeWindow(); exit(0) }
        }
        // --ask-folder: put up the new-folder question the way the floating bar does, to look at it.
        if args.contains("--ask-folder") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { print("asked: \(FolderPrompt.create()?.name ?? "-")") }
            }
        }
        // --shoot <url> <png>: take a page picture and write it, to see what the web view gives.
        if let link = value(after: "--shoot"), let url = URL(string: link), let out = args.last {
            Task { @MainActor in
                let data = await PageShot.take(url)
                try? data?.write(to: URL(fileURLWithPath: out))
                print("shot \(data?.count ?? -1)")
                exit(0)
            }
        }
        if let path = value(after: "--snapshot") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                MainActor.assumeIsolated {
                    snapshot(to: path)
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private static var library: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.contains("main") == true }
    }

    private static func probeFocus(into dir: String) async {
        guard let window = library, let content = window.contentView else { return print("no window") }
        func fields(_ view: NSView) -> [NSView] {
            let own = (view as? NSTextField)?.isEditable == true || (view as? NSTextView)?.isEditable == true
            return own ? [view] : view.subviews.flatMap(fields)
        }
        func picture(_ name: String) async {
            try? await Task.sleep(for: .seconds(0.9))
            let shot = Process()
            shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            shot.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", "\(dir)/\(name).png"]
            try? shot.run()
            shot.waitUntilExit()
        }
        for (i, field) in fields(content).enumerated() {
            window.makeFirstResponder(nil)
            await picture("\(i)-off")
            let frame = field.convert(field.bounds, to: nil)
            print(i, (field as? NSTextField)?.placeholderString ?? "-", Int(frame.minX), Int(window.frame.height - frame.maxY), Int(frame.width), frame.height)
            window.makeFirstResponder(field)
            await picture("\(i)-on")
        }
    }

    /// Whether a card is open: the viewer has the title field in it.
    private static var viewerIsOpen: Bool {
        func has(_ view: NSView) -> Bool { (view as? NSTextField)?.placeholderString == "Başlık ekle" || view.subviews.contains(where: has) }
        return library?.contentView.map(has) ?? false
    }

    private static func probeViewer() async {
        guard let window = library else { return print("no window") }
        let size = window.frame.size
        if CommandLine.arguments.contains("front") {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(0.6))
        }
        print("key:", window.isKeyWindow, "active:", NSApp.isActive, "size:", size)
        func open(_ item: Item?) async { LibraryStore.shared.openRequest = item?.id; try? await Task.sleep(for: .seconds(1)) }
        func click(_ name: String, _ x: Double, _ y: Double) async {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let press = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: size.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(press, atStart: false) }
                try? await Task.sleep(for: .seconds(0.08))
            }
            try? await Task.sleep(for: .seconds(0.9))
            print(name, "-> open:", viewerIsOpen)
        }
        let picture = LibraryStore.shared.items.first { $0.kind == .image }, link = LibraryStore.shared.items.first { $0.kind == .link }
        // Right-click on the thing itself: which menu comes up. (Printed and put away again.)
        let menus = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            guard let menu = note.object as? NSMenu else { return }
            MainActor.assumeIsolated { print("menu:", menu.items.map { $0.isSeparatorItem ? "-" : $0.title }) }
            // (A menu that is only just opening does not let itself be closed.)
            RunLoop.main.add(Timer(timeInterval: 0.3, repeats: false) { _ in menu.cancelTracking() }, forMode: .common)
        }
        for item in [link, picture] {
            await open(item)
            if let press = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: (size.width - 340) / 2, y: size.height / 2), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(press, atStart: false) }
            try? await Task.sleep(for: .seconds(1.2))
        }
        NotificationCenter.default.removeObserver(menus)
        await open(link)
        print("link open:", viewerIsOpen)
        if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                      isARepeat: false, keyCode: 36) { NSApp.postEvent(key, atStart: false) }
        try? await Task.sleep(for: .seconds(0.5))
        await click("tag, top left", 90, 47)
        await click("panel ground", size.width - 180, size.height - 80)
        await click("empty, left of the picture", 60, size.height / 2)
        await open(picture)
        await click("the picture", (size.width - 340) / 2, size.height / 2)
        await click("header, between", size.width / 2, 47)
        await open(picture)
        await click("empty, bottom edge", size.width / 2, size.height - 8)
        await open(picture)
        if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                      isARepeat: false, keyCode: 53) { NSApp.postEvent(key, atStart: false) }
        try? await Task.sleep(for: .seconds(0.9))
        print("esc -> open:", viewerIsOpen)
    }

    private static func probeEsc(full: Bool) async {
        guard let window = library else { return print("no window") }
        func say(_ what: String) { print(what, "viewer:", viewerIsOpen, "full:", window.styleMask.contains(.fullScreen), "frame:", window.frame, "focus:", type(of: window.firstResponder as Any), window.firstResponder.map { "\(type(of: $0))" } ?? "-") }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if full { window.toggleFullScreen(nil); try? await Task.sleep(for: .seconds(2.5)) }
        say("start")
        LibraryStore.shared.openRequest = LibraryStore.shared.items.first?.id
        try? await Task.sleep(for: .seconds(1.2))
        say("open")
        for n in 1...3 {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let key = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                              isARepeat: false, keyCode: 53) { NSApp.postEvent(key, atStart: false) }
            }
            try? await Task.sleep(for: .seconds(1.5))
            say("esc \(n)")
        }
    }

    private static func probeWindow() async {
        guard let window = library else { return print("no window") }
        func dock() async {
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
                                               targetDescriptor: .currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            _ = try? event.sendEvent(options: .noReply, timeout: 2)
            try? await Task.sleep(for: .seconds(1.5))
        }
        func say(_ what: String) { print(what, "| in the Dock:", window.isMiniaturized, "visible:", window.isVisible, "library windows:", NSApp.windows.filter(\.isLibrary).count) }
        for other in ["alone", "with settings open"] {
            if other != "alone" { ShortcutsWindow.show(); try? await Task.sleep(for: .seconds(0.5)) }
            window.miniaturize(nil)
            try? await Task.sleep(for: .seconds(1.5))
            say("minimized, \(other)")
            await dock()
            say("Dock clicked, \(other)")
            if window.isMiniaturized { window.deminiaturize(nil); try? await Task.sleep(for: .seconds(1)) }
        }
        window.close()
        try? await Task.sleep(for: .seconds(0.5))
        say("closed")
        await dock()
        print("Dock clicked, closed | visible:", library?.isVisible ?? false)

        guard let window = library else { return }
        window.setFrame(NSRect(x: 300, y: 200, width: 1180, height: 780), display: true)
        try? await Task.sleep(for: .seconds(0.5))
        func twice(_ name: String, _ x: Double, _ y: Double) async {
            let before = window.frame
            for clicks in 1...2 {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let press = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: window.frame.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1) { NSApp.postEvent(press, atStart: false) }
                    try? await Task.sleep(for: .seconds(0.04))
                }
            }
            try? await Task.sleep(for: .seconds(1))
            print(name, before.size, "->", window.frame, "viewer:", viewerIsOpen)
        }
        for (name, x, y) in [("left edge", 3.0, 400.0), ("right edge", -3, 400), ("bottom edge", 500, -3), ("corner", 3, -3), ("title strip", 600, 12), ("top bar, gap", 215, 52)] {
            for _ in 1...2 { await twice(name, x < 0 ? window.frame.width + x : x, y < 0 ? window.frame.height + y : y) }
        }
        await twice("a button (settings)", window.frame.width - 24 - 20, 52)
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
