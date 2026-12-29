import AppKit
import CryptoKit
import Foundation
import ImageIO
import LinkPresentation
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// The library: one folder holding the database, the saved files and their thumbnails.
/// Keeping everything under a single root is what lets a sync layer be added later.
/// Which links are having their picture made right now. Its own object, so a card can show a
/// spinner without every change to it redrawing everything that watches the library.
@MainActor
final class CoverActivity: ObservableObject {
    static let shared = CoverActivity()
    @Published var ids: Set<String> = []
}

@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var items: [Item] = []
    @Published private(set) var counts: [ItemKind: Int] = [:]
    @Published private(set) var total = 0
    /// Links still waiting for their title and preview image (after an import, mostly).
    @Published private(set) var pendingPreviews = 0
    @Published var query = "" { didSet { if query != oldValue { refilter() } } }
    @Published var filter: ItemKind? { didSet { if filter != oldValue { refilter() } } }
    @Published var focusSearch = 0
    @Published var showImport = false
    /// Set from outside the main window (menu-bar panel) to open one item in the viewer.
    @Published var openRequest: Item.ID?
    /// Set to run a search in the main window from elsewhere (the floating bar).
    @Published var searchRequest: String?
    /// Every keyword in use, most used first. Feeds the suggestions while typing.
    @Published private(set) var topKeywords: [String] = []
    /// The item removed last, kept until the "Geri al" toast goes away.
    @Published private(set) var deletedBatch: [Item] = []
    /// Changes with every delete, so the undo toast restarts its countdown.
    @Published private(set) var deleteToken = UUID()
    @Published private(set) var folders: [Folder] = []
    /// A shared folder (or backup) opened to look through; shown as a sheet over the library.
    @Published var sharedPreview: SharedPackage?
    /// The folder tab that is open; nil shows everything.
    @Published var folderFilter: Folder.ID? { didSet { if folderFilter != oldValue { refilter() } } }

    let root: URL
    let filesDir: URL
    let thumbsDir: URL
    private let db: Database

    private var reloadScheduled = false
    private var enriching = Set<String>()
    private static let maxConcurrentPreviews = 3

    private static let columns =
        "i.id,i.kind,i.title,i.url,i.file,i.thumb,i.note,i.keywords,i.created,i.aspect,i.ocr,i.labels,i.colors," +
        "(SELECT group_concat(f.folder_id) FROM item_folders f WHERE f.item_id = i.id)"

    private init() {
        let fm = FileManager.default
        if let custom = ProcessInfo.processInfo.environment["BOOKMARKX_HOME"] {
            root = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "BookmarkX/Library", directoryHint: .isDirectory)
        }
        filesDir = root.appending(path: "files", directoryHint: .isDirectory)
        thumbsDir = root.appending(path: "thumbs", directoryHint: .isDirectory)
        try? fm.createDirectory(at: filesDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: thumbsDir, withIntermediateDirectories: true)
        do {
            db = try Database(path: root.appending(path: "library.sqlite").path)
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "Kitaplık açılamadı"
            alert.informativeText = "SaveX kitaplık dosyasını okuyamadı. Dosyaların yerinde; bir yedeğin varsa ondan geri dönebilirsin.\n\nKonum: \(root.path)\nAyrıntı: \(error)"
            alert.addButton(withTitle: "Klasörü Göster ve Çık")
            alert.runModal()
            NSWorkspace.shared.activateFileViewerSelecting([root])
            exit(1)
        }
        ThumbCache.shared.dir = thumbsDir
        purgeTrash()
        reload()

        // Pick up work a previous run didn't finish: failed previews get another try.
        try? db.run("UPDATE items SET enriched = 0 WHERE enriched = 2")
        pumpPreviews()
        Task { await analyzeBacklog(); await recolorIfNeeded(); await fingerprintBacklog(); await resumeDownloads(); await coverBacklog() }
    }

    // MARK: Reading

    /// The picture an item is seen by: an image's own file, for anything else what its card shows.
    func pictureURL(_ item: Item) -> URL? {
        if item.kind == .image, let file = fileURL(item) { return file }
        guard let name = item.thumbName else { return nil }
        return thumbsDir.appending(path: name)
    }

    func fileURL(_ item: Item) -> URL? {
        item.fileName.map { filesDir.appending(path: $0) }
    }

    /// Everything, newest first, as last read from the database. Searching and filtering pick from
    /// this instead of reading ten thousand rows again at every keystroke.
    /// Long work in progress (a backup being written or read), for the window to show.
    struct Busy: Equatable {
        var title: String
        var done = 0
        var total = 0
    }
    @Published var busy: Busy?

    /// Goes up whenever `items` is set, so views can tell "the same list" without comparing ten thousand items.
    private(set) var itemsVersion = 0
    private var all: [Item] = []
    private var byID: [Item.ID: Item] = [:]
    private var foldCache: [String: String] = [:]

    /// The search text or a filter changed: choose again from what is already in memory.
    private func refilter() {
        var chosen: [Item]
        if let match = Self.ftsQuery(query) {
            let ids = (try? db.query("""
                SELECT items_fts.id FROM items_fts JOIN items i ON i.id = items_fts.id WHERE items_fts MATCH ?
                ORDER BY bm25(items_fts, 0.0, 10.0, 5.0, 1.0), i.created DESC
                """, [match]) { $0.string(0) ?? "" }) ?? []
            chosen = ids.compactMap { byID[$0] }
        } else {
            chosen = all
        }
        if let filter { chosen = chosen.filter { $0.kind == filter } }
        if let folderFilter { chosen = chosen.filter { $0.folderIDs.contains(folderFilter) } }
        itemsVersion &+= 1
        items = chosen
        ThumbCache.shared.warm(chosen.prefix(2000).compactMap(\.thumbName))
    }

    /// Something in the library changed: read it again, then choose and count.
    func reload() {
        all = (try? db.query("SELECT \(Self.columns) FROM items i ORDER BY i.created DESC", map: Self.item(from:))) ?? []
        byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        refilter()

        var fresh: [ItemKind: Int] = [:]
        let rows = (try? db.query("SELECT kind, count(*) FROM items GROUP BY kind") { ($0.string(0) ?? "", $0.int(1)) }) ?? []
        for (kind, count) in rows {
            if let k = ItemKind(rawValue: kind) { fresh[k] = count }
        }
        counts = fresh
        total = fresh.values.reduce(0, +)

        var usage: [String: (word: String, count: Int)] = [:]
        let lists = (try? db.query("SELECT keywords FROM items WHERE keywords <> ''") { $0.string(0) ?? "" }) ?? []
        for list in lists {
            for word in Keywords.parse(list) {
                let key: String
                if let known = foldCache[word] { key = known } else { key = TextFold.fold(word); foldCache[word] = key }
                usage[key] = (usage[key]?.word ?? word, (usage[key]?.count ?? 0) + 1)
            }
        }
        topKeywords = usage.values.sorted { ($0.count, $1.word) > ($1.count, $0.word) }.map(\.word)

        folders = (try? db.query("""
            SELECT f.id, f.name, (SELECT count(*) FROM item_folders x JOIN items i ON i.id = x.item_id WHERE x.folder_id = f.id)
            FROM folders f ORDER BY f.position, f.name
            """) { Folder(id: $0.string(0) ?? "", name: $0.string(1) ?? "", count: $0.int(2)) }) ?? []
        if let folderFilter, !folders.contains(where: { $0.id == folderFilter }) { self.folderFilter = nil }
    }

    // MARK: Folders

    /// Creates a folder, or returns the one that already has this name.
    @discardableResult
    func createFolder(_ rawName: String) -> Folder? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if let existing = folders.first(where: { TextFold.fold($0.name) == TextFold.fold(name) }) { return existing }
        let folder = Folder(id: UUID().uuidString, name: name)
        try? db.run("INSERT INTO folders(id, name, position) VALUES(?, ?, ?)", [folder.id, name, folders.count])
        reload()
        return folder
    }

    func renameFolder(_ id: Folder.ID, to rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        // Two folders with one name could not be told apart.
        guard !name.isEmpty, !folders.contains(where: { $0.id != id && TextFold.fold($0.name) == TextFold.fold(name) }) else { return }
        try? db.run("UPDATE folders SET name = ? WHERE id = ?", [name, id])
        reload()
    }

    /// Removes the folder only; the items in it stay in the library.
    func deleteFolder(_ id: Folder.ID) {
        try? db.run("DELETE FROM item_folders WHERE folder_id = ?", [id])
        try? db.run("DELETE FROM folders WHERE id = ?", [id])
        reload()
    }

    func setFolder(_ folderID: Folder.ID, contains: Bool, for itemIDs: [Item.ID]) {
        try? db.exec("BEGIN")
        for itemID in itemIDs {
            if contains {
                try? db.run("INSERT OR IGNORE INTO item_folders(item_id, folder_id) VALUES(?, ?)", [itemID, folderID])
            } else {
                try? db.run("DELETE FROM item_folders WHERE item_id = ? AND folder_id = ?", [itemID, folderID])
            }
        }
        try? db.exec("COMMIT")
        reload()
    }

    func addKeywords(_ words: [String], to itemIDs: [Item.ID]) {
        guard !words.isEmpty else { return }
        for id in itemIDs {
            guard var item = item(id) else { continue }
            let known = Set(item.keywords.map(TextFold.fold))
            let fresh = words.filter { !known.contains(TextFold.fold($0)) }
            guard !fresh.isEmpty else { continue }
            item.keywords += fresh
            save(item, reload: false)
        }
        reload()
    }

    /// Ids of items created by the most recent `add`, so the caller can file them into folders.
    private(set) var lastAddedIDs: [Item.ID] = []
    /// From the last collection added: pins that were already in the library (so they can still join its folder).
    private(set) var lastKnownIDs: [Item.ID] = []
    /// From the last add: things that could not be saved (a folder, an unreadable file, a full disk).
    private(set) var lastFailed = 0

    /// Keywords already in use that fit what is being typed, so the same idea keeps the same word.
    /// `text` is the whole field; only the part after the last comma is matched.
    func suggestions(for text: String, limit: Int = 5) -> [String] {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let typing = TextFold.fold(parts.last ?? "")
        let used = Set(parts.dropLast().map(TextFold.fold))
        return Array(topKeywords.lazy.filter { word in
            let folded = TextFold.fold(word)
            return !used.contains(folded) && folded != typing && (typing.isEmpty || folded.hasPrefix(typing))
        }.prefix(limit))
    }

    // MARK: Keywords, across the whole library

    private func everyItem() -> [Item] {
        (try? db.query("SELECT \(Self.columns) FROM items i", map: Self.item(from:))) ?? []
    }

    /// Every keyword in use and how many items carry it, most used first.
    func keywordCounts() -> [(word: String, count: Int)] {
        var counts: [String: (word: String, count: Int)] = [:]
        for item in everyItem() {
            for word in item.keywords {
                let key = TextFold.fold(word)
                counts[key] = (counts[key]?.word ?? word, (counts[key]?.count ?? 0) + 1)
            }
        }
        return counts.values.sorted { $0.count != $1.count ? $0.count > $1.count : $0.word.localizedCaseInsensitiveCompare($1.word) == .orderedAscending }
    }

    /// Renames a keyword everywhere. Renaming it to one that exists merges the two. Returns how many items changed.
    @discardableResult
    func renameKeyword(_ old: String, to raw: String) -> Int {
        let new = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: " ")
        guard !new.isEmpty else { return 0 }
        let from = TextFold.fold(old), to = TextFold.fold(new)
        var changed = 0
        try? db.exec("BEGIN")
        for var item in everyItem() where item.keywords.contains(where: { TextFold.fold($0) == from }) {
            var words: [String] = []
            for word in item.keywords {
                let folded = TextFold.fold(word)
                let next = folded == from ? new : word
                if !words.contains(where: { TextFold.fold($0) == TextFold.fold(next) }) { words.append(folded == to ? new : next) }
            }
            item.keywords = words
            save(item, reload: false)
            changed += 1
        }
        try? db.exec("COMMIT")
        reload()
        return changed
    }

    /// Takes a keyword off everything, except items it is the only keyword of (they would be unfindable).
    /// Returns how many lost it and how many kept it for that reason.
    @discardableResult
    func removeKeyword(_ word: String) -> (removed: Int, kept: Int) {
        let target = TextFold.fold(word)
        var removed = 0, kept = 0
        try? db.exec("BEGIN")
        for var item in everyItem() where item.keywords.contains(where: { TextFold.fold($0) == target }) {
            guard item.keywords.count > 1 else { kept += 1; continue }
            item.keywords.removeAll { TextFold.fold($0) == target }
            save(item, reload: false)
            removed += 1
        }
        try? db.exec("COMMIT")
        reload()
        return (removed, kept)
    }

    /// Saves a link, or, if it is already here, adds the new keywords to it. Returns true when merged.
    @discardableResult
    func addLink(_ url: URL, title: String? = nil, keywords: [String]) -> Bool {
        guard var existing = existingLink(url) else {
            add(.url(url, title: title), keywords: keywords)
            return false
        }
        let known = Set(existing.keywords.map(TextFold.fold))
        existing.keywords += keywords.filter { !known.contains(TextFold.fold($0)) }
        update(existing)
        return true
    }

    func existingLink(_ url: URL) -> Item? {
        if let exact = (try? db.query("SELECT \(Self.columns) FROM items i WHERE i.kind = 'link' AND i.url = ? LIMIT 1",
                                      [url.absoluteString], map: Self.item(from:)))?.first { return exact }
        // The same page with "www.", a trailing slash or tracking tags is still the same page.
        let wanted = Self.canonical(url)
        guard let host = url.host?.replacingOccurrences(of: "www.", with: "") else { return nil }
        let candidates = (try? db.query("SELECT \(Self.columns) FROM items i WHERE i.kind = 'link' AND i.url LIKE ?",
                                        ["%\(host)%"], map: Self.item(from:))) ?? []
        return candidates.first { $0.url.flatMap(URL.init(string:)).map(Self.canonical) == wanted }
    }

    /// An address reduced to what identifies the page: no scheme, no "www.", no trailing slash, no tracking tags.
    nonisolated static func canonical(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        let noise: Set<String> = ["fbclid", "gclid", "igshid", "mc_cid", "mc_eid", "ref_src", "si"]
        let kept = (parts.queryItems ?? []).filter { !$0.name.lowercased().hasPrefix("utm_") && !noise.contains($0.name.lowercased()) }
        parts.queryItems = kept.isEmpty ? nil : kept
        parts.fragment = nil
        var host = (parts.host ?? "").lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        return host + path + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
    }

    /// Background work (previews, OCR) lands in bursts; refresh the grid at most a few times a second.
    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            reloadScheduled = false
            reload()
        }
    }

    /// A one-off search that leaves the main window's query alone. Empty text returns the newest items.
    func search(_ text: String, limit: Int) -> [Item] {
        if let match = Self.ftsQuery(text) {
            return (try? db.query("""
                SELECT \(Self.columns) FROM items_fts JOIN items i ON i.id = items_fts.id WHERE items_fts MATCH ?
                ORDER BY bm25(items_fts, 0.0, 10.0, 5.0, 1.0), i.created DESC LIMIT ?
                """, [match, limit], map: Self.item(from:))) ?? []
        }
        return (try? db.query("SELECT \(Self.columns) FROM items i ORDER BY i.created DESC LIMIT ?", [limit], map: Self.item(from:))) ?? []
    }

    func item(_ id: String) -> Item? {
        (try? db.query("SELECT \(Self.columns) FROM items i WHERE i.id = ?", [id], map: Self.item(from:)))?.first
    }

    private static func item(from r: Row) -> Item {
        Item(
            id: r.string(0) ?? "",
            kind: ItemKind(rawValue: r.string(1) ?? "") ?? .file,
            title: r.string(2) ?? "",
            url: r.string(3),
            fileName: r.string(4),
            thumbName: r.string(5),
            note: r.string(6) ?? "",
            keywords: Keywords.parse(r.string(7) ?? ""),
            createdAt: Date(timeIntervalSince1970: r.double(8) ?? 0),
            aspect: r.double(9),
            ocrText: r.string(10) ?? "",
            labels: r.string(11) ?? "",
            colors: r.string(12) ?? "",
            folderIDs: (r.string(13) ?? "").split(separator: ",").map(String.init)
        )
    }

    /// Every word the user typed must match, as a prefix: "ons gla" finds "onboarding glass".
    static func ftsQuery(_ raw: String) -> String? {
        let tokens = TextFold.fold(raw)
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .map { "\"\($0)\"*" }
        return tokens.isEmpty ? nil : tokens.joined(separator: " ")
    }

    // MARK: Fingerprints

    /// A file's contents, boiled down: two files with the same one are the same file.
    nonisolated static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func itemWith(fingerprint: String) -> Item.ID? {
        try? db.exec("CREATE TABLE IF NOT EXISTS file_hashes(hash TEXT PRIMARY KEY, item_id TEXT)")
        return (try? db.query("SELECT h.item_id FROM file_hashes h JOIN items i ON i.id = h.item_id WHERE h.hash = ?", [fingerprint]) { $0.string(0) ?? "" })?.first
    }

    private func remember(fingerprint: String, for id: Item.ID) {
        try? db.exec("CREATE TABLE IF NOT EXISTS file_hashes(hash TEXT PRIMARY KEY, item_id TEXT)")
        try? db.run("INSERT OR REPLACE INTO file_hashes(hash, item_id) VALUES(?, ?)", [fingerprint, id])
    }

    /// Fingerprints for what was saved before there were any, so those are recognised too. Once.
    private func fingerprintBacklog() async {
        try? db.exec("CREATE TABLE IF NOT EXISTS file_hashes(hash TEXT PRIMARY KEY, item_id TEXT)")
        let rows = (try? db.query("SELECT id, file FROM items WHERE file IS NOT NULL AND id NOT IN (SELECT item_id FROM file_hashes)") { ($0.string(0) ?? "", $0.string(1) ?? "") }) ?? []
        for (id, name) in rows {
            let url = filesDir.appending(path: name)
            let hash = await Task.detached(priority: .utility) { (try? Data(contentsOf: url, options: .mappedIfSafe)).map(Self.fingerprint) }.value
            if let hash { try? db.run("INSERT OR IGNORE INTO file_hashes(hash, item_id) VALUES(?, ?)", [hash, id]) }
        }
    }

    // MARK: Writing

    /// `source`: where a picture or file came from (a page address), kept with it.
    func add(_ capture: Capture, keywords: [String], source: URL? = nil) {
        lastAddedIDs = []
        lastKnownIDs = []
        lastFailed = 0
        switch capture {
        case .url(let url, let title):
            var item = Item.new(.link, title: title ?? url.host ?? url.absoluteString, keywords: keywords)
            item.url = url.absoluteString
            save(item)
            lastAddedIDs.append(item.id)
            pumpPreviews()

        case .image(let data):
            // The very same picture again: add the words to the one already here instead of keeping two.
            let hash = Self.fingerprint(data)
            if let existing = itemWith(fingerprint: hash) {
                addKeywords(keywords, to: [existing])
                giveSource(source, to: existing)
                lastKnownIDs.append(existing)
                return
            }
            var item = Item.new(.image, keywords: keywords)
            item.url = source?.absoluteString
            let name = item.id + "." + Self.imageExtension(data)
            guard (try? data.write(to: filesDir.appending(path: name))) != nil else { lastFailed += 1; return }
            item.fileName = name
            save(item)
            remember(fingerprint: hash, for: item.id)
            lastAddedIDs.append(item.id)
            Task { await makeThumb(item.id) }

        case .remoteImage(let src, let page, let title):
            var item = Item.new(.image, title: title ?? "", keywords: keywords)
            item.url = (page ?? src).absoluteString
            save(item)
            lastAddedIDs.append(item.id)
            expectDownload(item.id, from: src)
            Task { await download(src, into: item.id) }

        case .files(let urls):
            for url in urls {
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { lastFailed += 1; continue }
                let hash = (try? Data(contentsOf: url, options: .mappedIfSafe)).map(Self.fingerprint)
                if let hash, let existing = itemWith(fingerprint: hash) {
                    addKeywords(keywords, to: [existing])
                    giveSource(source, to: existing)
                    lastKnownIDs.append(existing)
                    continue
                }
                var item = Item.new(Self.kind(of: url), title: url.deletingPathExtension().lastPathComponent, keywords: keywords)
                let ext = url.pathExtension.isEmpty ? "" : "." + url.pathExtension.lowercased()
                let name = item.id + ext
                guard (try? FileManager.default.copyItem(at: url, to: filesDir.appending(path: name))) != nil else { lastFailed += 1; continue }
                item.fileName = name
                item.url = source?.absoluteString
                save(item)
                if let hash { remember(fingerprint: hash, for: item.id) }
                lastAddedIDs.append(item.id)
                Task { await makeThumb(item.id) }
            }

        case .collection(let pins, _):
            // Images already saved from the same address are skipped, so a board can be
            // saved again later and only the new pins come in.
            try? db.exec("CREATE TABLE IF NOT EXISTS imported_sources(src TEXT PRIMARY KEY, item_id TEXT)")
            let rows = (try? db.query("SELECT s.src, s.item_id FROM imported_sources s JOIN items i ON i.id = s.item_id") { ($0.string(0) ?? "", $0.string(1) ?? "") }) ?? []
            var known = Dictionary(rows, uniquingKeysWith: { first, _ in first })
            var queue: [(String, URL)] = []
            try? db.exec("BEGIN")
            let now = Date()
            // The links already here, read once: asked for one by one, a long list took seconds.
            var links: [String: String] = [:]
            if pins.contains(where: { $0.image == nil }) {
                for item in all where item.kind == .link {
                    if let url = item.url.flatMap(URL.init(string:)) { links[Self.canonical(url)] = item.id }
                }
            }
            for (index, pin) in pins.enumerated() {
                guard let source = pin.image ?? pin.page else { continue }
                if let existing = known[source.absoluteString] ?? (pin.image == nil ? links[Self.canonical(source)] : nil) {
                    lastKnownIDs.append(existing)
                    continue
                }
                var item = Item.new(pin.image == nil ? .link : .image, title: pin.title ?? "", keywords: keywords)
                item.url = (pin.page ?? source).absoluteString
                item.note = pin.note
                // Posts come newest first; saved a hair apart, they stay in that order here.
                if !pin.note.isEmpty { item.createdAt = now.addingTimeInterval(-Double(index) / 1000) }
                save(item, reload: false)
                try? db.run("INSERT OR REPLACE INTO imported_sources(src, item_id) VALUES(?, ?)", [source.absoluteString, item.id])
                known[source.absoluteString] = item.id
                lastAddedIDs.append(item.id)
                if let image = pin.image {
                    expectDownload(item.id, from: image)
                    queue.append((item.id, image))
                } else {
                    // Its card shows the text. (Asked for a preview, X only answers with its sign-in page.)
                    try? db.run("UPDATE items SET enriched = 1 WHERE id = ?", [item.id])
                }
            }
            try? db.exec("COMMIT")
            reload()
            Task { await downloadAll(queue) }

        case .text(let text):
            var item = Item.new(.note, keywords: keywords)
            item.note = text
            save(item)
            lastAddedIDs.append(item.id)
        }
    }

    /// A thing saved again, this time with where it came from: it takes the link if it had none.
    private func giveSource(_ source: URL?, to id: Item.ID) {
        guard let source, var item = byID[id], item.url == nil else { return }
        item.url = source.absoluteString
        save(item)
    }

    /// Adds bookmarks from a browser or an export file, skipping links already in the library.
    /// In steps, so thousands of bookmarks don't hold the window still.
    func importBookmarks(_ bookmarks: [ImportedBookmark], foldersAsKeywords: Bool) async -> (added: Int, skipped: Int) {
        var known = Set((try? db.query("SELECT url FROM items WHERE url IS NOT NULL") { $0.string(0) ?? "" }) ?? [])
        var added = 0, skipped = 0
        lastImported = []
        busy = Busy(title: "Yer imleri ekleniyor", total: bookmarks.count)
        defer { busy = nil }
        try? db.exec("BEGIN")
        for (index, bookmark) in bookmarks.enumerated() {
            if index > 0, index % 200 == 0 {
                try? db.exec("COMMIT")
                busy?.done = index
                await Task.yield()
                try? db.exec("BEGIN")
            }
            let key = bookmark.url.absoluteString
            guard known.insert(key).inserted else { skipped += 1; continue }
            let keywords = Keywords.parse(((foldersAsKeywords ? bookmark.folders : []) + bookmark.tags).joined(separator: ","))
            var item = Item.new(.link, title: bookmark.title.isEmpty ? (bookmark.url.host ?? key) : bookmark.title, keywords: keywords)
            item.url = key
            if let date = bookmark.date { item.createdAt = date }
            save(item, reload: false)
            lastImported.append(item.id)
            added += 1
        }
        try? db.exec("COMMIT")
        reload()
        pumpPreviews()
        return (added, skipped)
    }

    /// The links the last bookmark import brought in, so it can be taken back as a whole.
    private(set) var lastImported: [Item.ID] = []

    /// Posts read from X go straight in, into a folder of their own: they were asked for with a button
    /// already. (Left waiting in the floating bar for a Return, they were lost sight of.)
    /// `onlyNew`: what was had before stays as it is, whether it was moved to another folder or deleted.
    func importPosts(_ given: [Pin], into name: String, onlyNew: Bool = false) -> (added: Int, known: Int, folder: String?) {
        var pins = given
        if onlyNew {
            try? db.exec("CREATE TABLE IF NOT EXISTS imported_sources(src TEXT PRIMARY KEY, item_id TEXT)")
            let had = Set((try? db.query("SELECT src FROM imported_sources") { $0.string(0) ?? "" }) ?? [])
            pins = given.filter { !had.contains(($0.image ?? $0.page)?.absoluteString ?? "") }
        }
        try? db.exec("CREATE TABLE IF NOT EXISTS x_seen(post TEXT PRIMARY KEY)")
        try? db.exec("BEGIN")
        for post in Set(given.compactMap { $0.page.flatMap(Self.post) }) { try? db.run("INSERT OR IGNORE INTO x_seen(post) VALUES(?)", [post]) }
        try? db.exec("COMMIT")
        // The folder it was put in last time, whatever that is called now.
        let mine = UserDefaults.standard.string(forKey: Self.xFolderKey).flatMap { id in folders.first { $0.id == id } }
        let usual = name == Self.xFolderName
        guard !pins.isEmpty else { lastImported = []; return (0, given.count, usual ? mine?.id : nil) }
        let folder = usual && mine != nil ? mine : createFolder(name)
        add(.collection(pins, source: name), keywords: [folder?.name ?? name])
        let added = lastAddedIDs, known = lastKnownIDs
        if let folder {
            setFolder(folder.id, contains: true, for: added + known)
            if usual, !AppSettings.testing { UserDefaults.standard.set(folder.id, forKey: Self.xFolderKey) }
        }
        lastImported = added
        return (added.count, known.count, folder?.id)
    }

    /// (For the self-test, which takes back an import that was not the last.)
    func pretendImported(_ ids: [Item.ID]) { lastImported = ids }

    static let xFolderName = "X yer işaretleri"
    private static let xFolderKey = "x.folder"

    /// The folder X bookmarks go to, if there is one.
    var xFolder: Folder? {
        let id = UserDefaults.standard.string(forKey: Self.xFolderKey)
        return folders.first { $0.id == id } ?? folders.first { $0.name == Self.xFolderName }
    }

    /// The number of a post, from its address.
    nonisolated static func post(_ url: URL) -> String? {
        guard let host = url.host, host.hasSuffix("x.com") || host.hasSuffix("twitter.com") else { return nil }
        let parts = url.pathComponents
        guard let at = parts.firstIndex(of: "status"), parts.count > at + 1, parts[at + 1].allSatisfy(\.isNumber) else { return nil }
        return parts[at + 1]
    }

    /// Every X post that is here or has been.
    func knownPosts() -> Set<String> {
        try? db.exec("CREATE TABLE IF NOT EXISTS x_seen(post TEXT PRIMARY KEY)")
        let seen = (try? db.query("SELECT post FROM x_seen") { $0.string(0) ?? "" }) ?? []
        return Set(seen).union(all.compactMap { $0.url.flatMap(URL.init(string:)).flatMap(Self.post) })
    }

    /// Takes the last bookmark import back. Returns how many links were removed.
    @discardableResult
    func undoImport() -> Int {
        let ids = lastImported
        lastImported = []
        guard !ids.isEmpty else { return 0 }
        try? db.exec("BEGIN")
        for id in ids {
            if let thumb = byID[id]?.thumbName { try? FileManager.default.removeItem(at: thumbsDir.appending(path: thumb)) }
            if let file = byID[id]?.fileName { try? FileManager.default.removeItem(at: filesDir.appending(path: file)) }
            forgetDownload(id)
            // Taken back is not the same as thrown away: these may be asked for again.
            try? db.run("DELETE FROM imported_sources WHERE item_id = ?", [id])
            if let post = byID[id]?.url.flatMap(URL.init(string:)).flatMap(Self.post) { try? db.run("DELETE FROM x_seen WHERE post = ?", [post]) }
            try? db.run("DELETE FROM items WHERE id = ?", [id])
            try? db.run("DELETE FROM items_fts WHERE id = ?", [id])
            try? db.run("DELETE FROM item_folders WHERE item_id = ?", [id])
        }
        try? db.exec("COMMIT")
        reload()
        return ids.count
    }

    // MARK: Backup

    /// Writes the whole library (database, originals, thumbnails) into one file. Returns the item count.
    func exportLibrary(to url: URL, quietly: Bool = false) async throws -> Int {
        if !quietly { busy = Busy(title: "Yedek hazırlanıyor") }
        defer { if !quietly { busy = nil } }
        try db.exec("PRAGMA wal_checkpoint(TRUNCATE);")
        // Written beside the target and swapped in only when complete: a backup that fails
        // half-way must not take the previous one with it.
        let fm = FileManager.default
        let partial = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).yazılıyor-\(UUID().uuidString.prefix(8))")
        do {
            try await Backup.ditto(["-c", "-k", root.path, partial.path])
            if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: partial) } else { try fm.moveItem(at: partial, to: url) }
        } catch {
            try? fm.removeItem(at: partial)
            throw error
        }
        return total
    }

    /// Writes one folder into a file a teammate can open: a small library holding only that folder.
    func exportFolder(_ id: Folder.ID, to url: URL) async throws -> Int {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appending(path: "markx-share-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging.appending(path: "files"), withIntermediateDirectories: true)
        try fm.createDirectory(at: staging.appending(path: "thumbs"), withIntermediateDirectories: true)
        try db.exec("PRAGMA wal_checkpoint(TRUNCATE);")
        try fm.copyItem(at: root.appending(path: "library.sqlite"), to: staging.appending(path: "library.sqlite"))

        var shared: [Item] = []
        do {
            let copy = try Database(path: staging.appending(path: "library.sqlite").path)
            try copy.run("DELETE FROM items WHERE id NOT IN (SELECT item_id FROM item_folders WHERE folder_id = ?)", [id])
            try copy.exec("DELETE FROM items_fts WHERE id NOT IN (SELECT id FROM items)")
            try copy.run("DELETE FROM folders WHERE id <> ?", [id])
            try copy.run("DELETE FROM item_folders WHERE folder_id <> ?", [id])
            shared = try copy.query("SELECT \(Self.columns) FROM items i", map: Self.item(from:))
            try copy.exec("PRAGMA journal_mode = DELETE;")
            try copy.exec("VACUUM;")
        }
        for item in shared {
            if let name = item.fileName { try? fm.copyItem(at: filesDir.appending(path: name), to: staging.appending(path: "files/\(name)")) }
            if let name = item.thumbName { try? fm.copyItem(at: thumbsDir.appending(path: name), to: staging.appending(path: "thumbs/\(name)")) }
        }
        try? fm.removeItem(at: url)
        try await Backup.ditto(["-c", "-k", staging.path, url.path])
        return shared.count
    }

    /// Unpacks a shared folder or a backup so it can be looked through before anything is imported.
    func openPackage(_ url: URL) async throws -> SharedPackage {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appending(path: "bookmarkx-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try await Backup.ditto(["-x", "-k", url.path, staging.path])
            let dbFile = staging.appending(path: "library.sqlite")
            guard fm.fileExists(atPath: dbFile.path) else { throw Backup.Failure(description: "library.sqlite yok") }
            let source = try Database(path: dbFile.path)
            let items = try source.query("SELECT \(Self.columns) FROM items i ORDER BY i.created DESC", map: Self.item(from:))
            let folders = (try? source.query("SELECT name FROM folders ORDER BY position") { $0.string(0) ?? "" }) ?? []
            let name = folders.count == 1 ? folders[0] : url.deletingPathExtension().lastPathComponent
            return SharedPackage(staging: staging, name: name, isFolder: folders.count == 1, items: items)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    /// True when this library already has the item (same id, or the same link).
    func has(_ item: Item) -> Bool {
        let byID = ((try? db.query("SELECT count(*) FROM items WHERE id = ?", [item.id]) { $0.int(0) })?.first ?? 0) > 0
        if byID { return true }
        guard item.kind == .link, let link = item.url else { return false }
        return ((try? db.query("SELECT count(*) FROM items WHERE kind = 'link' AND url = ?", [link]) { $0.int(0) })?.first ?? 0) > 0
    }

    /// Merges a backup into this library: nothing here is removed, items already present are skipped.
    func importLibrary(from url: URL) async throws -> (added: Int, skipped: Int) {
        let package = try await openPackage(url)
        defer { package.discard() }
        return try await importPackage(package, only: nil)
    }

    /// Takes the chosen items (or all of them) out of an unpacked package.
    func importPackage(_ package: SharedPackage, only chosen: Set<Item.ID>?) async throws -> (added: Int, skipped: Int) {
        let staging = package.staging
        busy = Busy(title: "İçe aktarılıyor")
        defer { busy = nil }
        let source = try Database(path: staging.appending(path: "library.sqlite").path)
        let incoming = try source.query("SELECT \(Self.columns),i.analyzed,i.enriched FROM items i ORDER BY i.created") {
            (Self.item(from: $0), $0.int(14), $0.int(15))
        }.filter { chosen?.contains($0.0.id) ?? true }
        var knownIDs = Set(try db.query("SELECT id FROM items") { $0.string(0) ?? "" })
        var knownLinks = Set(try db.query("SELECT url FROM items WHERE kind = 'link' AND url IS NOT NULL") { $0.string(0) ?? "" })

        var added = 0, skipped = 0
        var alias: [Item.ID: Item.ID] = [:]
        let wanted = Set(incoming.map(\.0.id))

        // The files first, away from the main thread and a batch at a time, so the window keeps
        // moving and can say how far along it is. (Thousands of copies in one go froze the app.)
        var copies: [(URL, URL)] = []
        for (item, _, _) in incoming where !knownIDs.contains(item.id) && !(item.kind == .link && item.url.map(knownLinks.contains) == true) {
            if let name = item.fileName { copies.append((staging.appending(path: "files/\(name)"), filesDir.appending(path: name))) }
            if let name = item.thumbName { copies.append((staging.appending(path: "thumbs/\(name)"), thumbsDir.appending(path: name))) }
        }
        busy?.total = copies.count
        var index = 0
        while index < copies.count {
            let batch = Array(copies[index..<min(index + 60, copies.count)])
            await Task.detached(priority: .userInitiated) {
                for (from, to) in batch { try? FileManager.default.copyItem(at: from, to: to) }
            }.value
            index += batch.count
            busy?.done = index
        }

        try db.exec("BEGIN")
        var sinceBreath = 0
        for (item, analyzed, enriched) in incoming {
            sinceBreath += 1
            if sinceBreath >= 250 {
                sinceBreath = 0
                await Task.yield()
            }
            if knownIDs.contains(item.id) || (item.kind == .link && item.url.map(knownLinks.contains) == true) {
                // Already here under another id: remember which, so it still lands in the shared folder.
                if !knownIDs.contains(item.id), let link = item.url,
                   let mine = (try? db.query("SELECT id FROM items WHERE kind = 'link' AND url = ? LIMIT 1", [link]) { $0.string(0) ?? "" })?.first {
                    alias[item.id] = mine
                }
                skipped += 1
                continue
            }
            save(item, reload: false)
            try db.run("UPDATE items SET analyzed = ?, enriched = ? WHERE id = ?", [analyzed, enriched, item.id])
            knownIDs.insert(item.id)
            if item.kind == .link, let link = item.url { knownLinks.insert(link) }
            added += 1
        }
        // Folders travel with the backup; ones with the same name are merged.
        var folderMap: [String: String] = [:]
        let sourceFolders = (try? source.query("SELECT id, name FROM folders ORDER BY position") { ($0.string(0) ?? "", $0.string(1) ?? "") }) ?? []
        let existingFolders = (try? db.query("SELECT id, name FROM folders") { ($0.string(0) ?? "", $0.string(1) ?? "") }) ?? []
        for (id, name) in sourceFolders {
            if let match = existingFolders.first(where: { TextFold.fold($0.1) == TextFold.fold(name) }) {
                folderMap[id] = match.0
            } else {
                try db.run("INSERT OR IGNORE INTO folders(id, name, position) VALUES(?, ?, ?)", [id, name, existingFolders.count + folderMap.count])
                folderMap[id] = id
            }
        }
        let links = (try? source.query("SELECT item_id, folder_id FROM item_folders") { ($0.string(0) ?? "", $0.string(1) ?? "") }) ?? []
        for (itemID, folderID) in links where wanted.contains(itemID) {
            let here = alias[itemID] ?? itemID
            if knownIDs.contains(here), let target = folderMap[folderID] {
                try db.run("INSERT OR IGNORE INTO item_folders(item_id, folder_id) VALUES(?, ?)", [here, target])
            }
        }
        // Where each board image came from travels too, so pasting the same board on the new Mac adds nothing twice.
        let origins = (try? source.query("SELECT src, item_id FROM imported_sources") { ($0.string(0) ?? "", $0.string(1) ?? "") }) ?? []
        if !origins.isEmpty {
            try db.exec("CREATE TABLE IF NOT EXISTS imported_sources(src TEXT PRIMARY KEY, item_id TEXT)")
            for (src, itemID) in origins where wanted.contains(itemID) && knownIDs.contains(itemID) {
                try db.run("INSERT OR IGNORE INTO imported_sources(src, item_id) VALUES(?, ?)", [src, itemID])
            }
        }
        try db.exec("COMMIT")
        reload()
        pumpPreviews()
        return (added, skipped)
    }

    func update(_ item: Item) { save(item) }

    private var trashDir: URL { root.appending(path: "trash", directoryHint: .isDirectory) }

    /// Removes items but keeps their files aside, so the delete can be undone for a few seconds.
    func delete(_ item: Item) { delete([item]) }

    func delete(_ items: [Item]) {
        guard !items.isEmpty else { return }
        let fm = FileManager.default
        purgeTrash()
        try? fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
        try? db.exec("BEGIN")
        for item in items {
            if let file = fileURL(item) { try? fm.moveItem(at: file, to: trashDir.appending(path: file.lastPathComponent)) }
            if let thumb = item.thumbName { try? fm.moveItem(at: thumbsDir.appending(path: thumb), to: trashDir.appending(path: thumb)) }
            try? db.run("DELETE FROM items WHERE id = ?", [item.id])
            try? db.run("DELETE FROM items_fts WHERE id = ?", [item.id])
            try? db.run("DELETE FROM item_folders WHERE item_id = ?", [item.id])
        }
        try? db.exec("COMMIT")
        deletedBatch = items
        deleteToken = UUID()
        reload()
    }

    func undoDelete() {
        guard !deletedBatch.isEmpty else { return }
        let fm = FileManager.default
        let items = deletedBatch
        deletedBatch = []
        for item in items {
            if let name = item.fileName { try? fm.moveItem(at: trashDir.appending(path: name), to: filesDir.appending(path: name)) }
            if let name = item.thumbName { try? fm.moveItem(at: trashDir.appending(path: name), to: thumbsDir.appending(path: name)) }
            save(item, reload: false)
            // It was already read and previewed once; don't queue that work again.
            try? db.run("UPDATE items SET analyzed = 1, enriched = 1 WHERE id = ?", [item.id])
            for folder in item.folderIDs {
                try? db.run("INSERT OR IGNORE INTO item_folders(item_id, folder_id) VALUES(?, ?)", [item.id, folder])
            }
        }
        reload()
    }

    /// Called when the undo window closes: the delete becomes final.
    func forgetDeleted(_ token: UUID) {
        guard deleteToken == token else { return }
        deletedBatch = []
        purgeTrash()
    }

    private func purgeTrash() {
        try? FileManager.default.removeItem(at: trashDir)
    }

    private func save(_ item: Item, reload: Bool = true) {
        let now = Date().timeIntervalSince1970
        let keywords = Keywords.join(item.keywords)
        do {
            try db.run("""
                INSERT INTO items(id,kind,title,url,file,thumb,note,keywords,created,updated,aspect,ocr,labels,colors)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET kind=excluded.kind,title=excluded.title,url=excluded.url,
                    file=excluded.file,thumb=excluded.thumb,note=excluded.note,keywords=excluded.keywords,
                    updated=excluded.updated,aspect=excluded.aspect,ocr=excluded.ocr,labels=excluded.labels,colors=excluded.colors
                """,
                [item.id, item.kind.rawValue, item.title, item.url, item.fileName, item.thumbName,
                 item.note, keywords, item.createdAt.timeIntervalSince1970, now, item.aspect,
                 item.ocrText, item.labels, item.colors])
            try db.run("DELETE FROM items_fts WHERE id = ?", [item.id])
            let body = [item.url ?? "", item.note, item.ocrText, item.labels, ColorNames.searchWords(item.colors)].joined(separator: " ")
            try db.run("INSERT INTO items_fts(id,keywords,title,body) VALUES(?,?,?,?)",
                       [item.id, TextFold.fold(keywords), TextFold.fold(item.title), TextFold.fold(body)])
        } catch {
            NSLog("BookmarkX save failed: \(error)")
        }
        if reload { self.reload() }
    }

    // MARK: Thumbnails

    private func makeThumb(_ id: String) async {
        guard let item = item(id), let src = fileURL(item) else { return }
        let dst = thumbsDir.appending(path: id + ".jpg")
        let kind = item.kind
        let aspect: Double? = await Task.detached(priority: .userInitiated) {
            if kind == .image, let source = CGImageSourceCreateWithURL(src as CFURL, nil),
               let a = Self.writeThumb(from: source, to: dst) {
                return a
            }
            let request = QLThumbnailGenerator.Request(
                fileAt: src, size: CGSize(width: 800, height: 800), scale: 2, representationTypes: .thumbnail)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                return Self.writeJPEG(rep.cgImage, to: dst)
            }
            return nil
        }.value
        guard let aspect, var fresh = self.item(id) else { return }
        fresh.thumbName = id + ".jpg"
        fresh.aspect = aspect
        save(fresh, reload: false)
        scheduleReload()
        await analyze(id)
    }

    /// Fetches an image the browser extension pointed at. If it can't be fetched, the item stays as a link.
    /// A whole board at once: a few at a time, so neither the network nor the grid is flooded.
    private func downloadAll(_ queue: [(String, URL)]) async {
        var index = 0
        while index < queue.count {
            let batch = queue[index..<min(index + 4, queue.count)]
            await withTaskGroup(of: Void.self) { group in
                for (id, src) in batch { group.addTask { await self.download(src, into: id) } }
            }
            index += 4
        }
    }

    private func download(_ src: URL, into id: String) async {
        var request = URLRequest(url: src, timeoutInterval: 30)
        request.setValue("Mozilla/5.0 (Macintosh) BookmarkX", forHTTPHeaderField: "User-Agent")
        let data = try? await URLSession.shared.data(for: request).0
        guard var fresh = item(id) else { forgetDownload(id); return }
        if let data, CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType) != nil {
            let name = id + "." + Self.imageExtension(data)
            if (try? data.write(to: filesDir.appending(path: name))) != nil {
                fresh.fileName = name
                save(fresh, reload: false)
                remember(fingerprint: Self.fingerprint(data), for: id)
                forgetDownload(id)
                await makeThumb(id)
                return
            }
        }
        // No connection, or the site said no: it stays an image and is tried again at the next launch.
        // Only after several launches is it given up as a plain link, and then the board it came
        // from may bring it in afresh.
        try? db.run("UPDATE pending_downloads SET tries = tries + 1 WHERE item_id = ?", [id])
        let tries = (try? db.query("SELECT tries FROM pending_downloads WHERE item_id = ?", [id]) { $0.int(0) })?.first ?? Self.downloadTries
        guard tries >= Self.downloadTries else { return }
        forgetDownload(id)
        try? db.run("DELETE FROM imported_sources WHERE item_id = ?", [id])
        fresh.kind = .link
        save(fresh)
        pumpPreviews()
    }

    private static let downloadTries = 5

    private func expectDownload(_ id: String, from src: URL) {
        try? db.exec("CREATE TABLE IF NOT EXISTS pending_downloads(item_id TEXT PRIMARY KEY, src TEXT, tries INTEGER DEFAULT 0)")
        try? db.run("INSERT OR IGNORE INTO pending_downloads(item_id, src) VALUES(?, ?)", [id, src.absoluteString])
    }

    private func forgetDownload(_ id: String) {
        try? db.run("DELETE FROM pending_downloads WHERE item_id = ?", [id])
    }

    /// Pictures that were still coming in (or could not) when SaveX last quit.
    private func resumeDownloads() async {
        try? db.exec("CREATE TABLE IF NOT EXISTS pending_downloads(item_id TEXT PRIMARY KEY, src TEXT, tries INTEGER DEFAULT 0)")
        let rows = (try? db.query("SELECT p.item_id, p.src FROM pending_downloads p JOIN items i ON i.id = p.item_id WHERE i.file IS NULL") { ($0.string(0) ?? "", $0.string(1) ?? "") }) ?? []
        await downloadAll(rows.compactMap { row in URL(string: row.1).map { (row.0, $0) } })
        scheduleReload()
    }

    // MARK: Link previews

    /// Keeps a few link previews loading at a time until none are left.
    private func pumpPreviews() {
        pendingPreviews = (try? db.query("SELECT count(*) FROM items WHERE kind='link' AND enriched=0") { $0.int(0) })?.first ?? 0
        guard enriching.count < Self.maxConcurrentPreviews else { return }
        let waiting = (try? db.query(
            "SELECT id, url FROM items WHERE kind='link' AND enriched=0 AND url IS NOT NULL ORDER BY created DESC LIMIT 12"
        ) { ($0.string(0) ?? "", $0.string(1) ?? "") }) ?? []

        for (id, urlString) in waiting where !enriching.contains(id) {
            guard enriching.count < Self.maxConcurrentPreviews else { break }
            enriching.insert(id)
            Task {
                var ok = false
                if let url = URL(string: urlString) { ok = await enrichLink(id, url: url) }
                try? db.run("UPDATE items SET enriched = ? WHERE id = ?", [ok ? 1 : 2, id])
                enriching.remove(id)
                pumpPreviews()
            }
        }
    }

    /// `siteImageOnly`: the user asked for the site's own picture back, so no page picture is taken instead.
    private func enrichLink(_ id: String, url: URL, siteImageOnly: Bool = false) async -> Bool {
        let provider = LPMetadataProvider()
        provider.timeout = 15
        let meta = try? await provider.startFetchingMetadata(for: url)
        if meta == nil, siteImageOnly { return false }
        let title = meta?.title
        let name = id + ".jpg"
        let dst = thumbsDir.appending(path: name)
        var aspect: Double?
        if let imageProvider = meta?.imageProvider,
           let data = await Self.loadImageData(imageProvider),
           let source = CGImageSourceCreateWithData(data as CFData, nil) {
            aspect = Self.writeThumb(from: source, to: dst)
        }
        // The user may have put a picture of their own on it while this was loading: that one stays.
        if !siteImageOnly, customCovers.contains(id) { aspect = nil }
        else if aspect != nil {
            ThumbCache.shared.forget(name)
            let shared = noteSiteCover(id, url: url, file: dst)
            if !siteImageOnly, shared.banner {
                // The same picture as another page of this site: a banner. Show the page itself.
                if !Self.isFrontPage(url) { aspect = nil }
                for other in shared.stale { Task { _ = await shootCover(for: other, automatic: true) } }
            } else if !siteImageOnly, !Self.isFrontPage(url), await frontPageShares(url, hash: shared.hash) {
                // The first link saved from a site: its picture is the one the front page has too.
                aspect = nil
            }
        }
        guard var fresh = item(id) else { return true }
        // Keep a title the user (or their browser bookmark) already gave it.
        let placeholder = fresh.title.isEmpty || fresh.title == url.host || fresh.title == url.absoluteString
        if placeholder, let title, !title.isEmpty { fresh.title = title }
        if let aspect {
            let old = fresh.thumbName
            fresh.thumbName = name
            fresh.aspect = aspect
            if let old, old != name { stashCover(old, aspect: item(id)?.aspect, of: id) }
        }
        save(fresh, reload: false)
        scheduleReload()
        if aspect != nil { await analyze(id) }
        else if !siteImageOnly, !customCovers.contains(id) { _ = await shootCover(for: id, automatic: true) }
        return meta != nil || item(id)?.thumbName != nil
    }

    // MARK: Covers

    /// Links whose picture the user chose (their own image, or a page picture they asked for).
    private var customCovers: Set<Item.ID> = []
    /// Links whose picture is being made right now.
    /// Kept apart from the store (see CoverActivity): a change here must not redraw the whole window.
    private var coverBusy: Set<Item.ID> {
        get { CoverActivity.shared.ids }
        set { CoverActivity.shared.ids = newValue }
    }
    /// The picture a link showed before its last change, kept while its viewer is open so the change can be taken back.
    private var previousCovers: [Item.ID: (name: String, aspect: Double?)] = [:]

    private func stashCover(_ name: String, aspect: Double?, of id: Item.ID) {
        forgetPreviousCover(id)
        previousCovers[id] = (name, aspect)
        ThumbCache.shared.forget(name)
    }

    func canUndoCover(_ id: Item.ID) -> Bool { previousCovers[id] != nil }

    /// Puts the picture from before the last change back.
    func undoCover(for id: Item.ID) {
        guard let previous = previousCovers.removeValue(forKey: id), var fresh = item(id) else { return }
        if let current = fresh.thumbName, current != previous.name {
            try? FileManager.default.removeItem(at: thumbsDir.appending(path: current))
            ThumbCache.shared.forget(current)
        }
        fresh.thumbName = previous.name
        fresh.aspect = previous.aspect
        save(fresh, reload: false)
        scheduleReload()
        Task { await analyze(id) }
    }

    /// The viewer closed: the old picture is no longer needed.
    func forgetPreviousCover(_ id: Item.ID) {
        guard let previous = previousCovers.removeValue(forKey: id) else { return }
        if item(id)?.thumbName != previous.name { try? FileManager.default.removeItem(at: thumbsDir.appending(path: previous.name)) }
    }

    /// Whether the site's front page comes with this very picture: then it is the site's banner, not this page's.
    /// Asked once per site and remembered.
    private func frontPageShares(_ url: URL, hash: String) async -> Bool {
        guard !hash.isEmpty, let host = url.host, let front = URL(string: "\(url.scheme ?? "https")://\(host)/") else { return false }
        let key = "front:" + host
        if let known = (try? db.query("SELECT hash FROM link_covers WHERE item_id = ?", [key]) { $0.string(0) ?? "" })?.first {
            return known == hash
        }
        var frontHash = ""
        let provider = LPMetadataProvider()
        provider.timeout = 10
        if let meta = try? await provider.startFetchingMetadata(for: front), let imageProvider = meta.imageProvider,
           let data = await Self.loadImageData(imageProvider), let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let scratch = FileManager.default.temporaryDirectory.appending(path: "markx-front-\(UUID().uuidString).jpg")
            if Self.writeThumb(from: source, to: scratch) != nil, let written = try? Data(contentsOf: scratch) {
                frontHash = Self.fingerprint(written)
            }
            try? FileManager.default.removeItem(at: scratch)
        }
        try? db.run("INSERT OR REPLACE INTO link_covers(item_id, host, hash, site) VALUES(?, ?, ?, 0)", [key, host, frontHash])
        return frontHash == hash
    }

    private static func isFrontPage(_ url: URL) -> Bool {
        url.path.isEmpty || url.path == "/"
    }

    private func coverTable() {
        try? db.exec("CREATE TABLE IF NOT EXISTS link_covers(item_id TEXT PRIMARY KEY, host TEXT, hash TEXT, site INTEGER DEFAULT 1)")
    }

    /// Remembers the picture a site gave for a link. `banner`: another link of the same site was given
    /// the very same picture. `stale`: the ones still showing it (never the site's front page: there it belongs).
    private func noteSiteCover(_ id: Item.ID, url: URL, file: URL) -> (banner: Bool, stale: [Item.ID], hash: String) {
        coverTable()
        guard let host = url.host, let data = try? Data(contentsOf: file) else { return (false, [], "") }
        let hash = Self.fingerprint(data)
        try? db.run("INSERT OR REPLACE INTO link_covers(item_id, host, hash, site) VALUES(?, ?, ?, 1)", [id, host, hash])
        let rows = (try? db.query(
            "SELECT c.item_id, c.site, i.url FROM link_covers c JOIN items i ON i.id = c.item_id WHERE c.host = ? AND c.hash = ? AND c.item_id != ?",
            [host, hash, id]) { ($0.string(0) ?? "", $0.int(1), $0.string(2) ?? "") }) ?? []
        // Any match means "banner"; only the ones still showing it need a new picture.
        guard !rows.isEmpty else { return (false, [], hash) }
        let stale = rows.filter { $0.1 == 1 && !(URL(string: $0.2).map(Self.isFrontPage) ?? true) }.map(\.0)
        return (true, stale, hash)
    }

    /// Puts `data` on the item as its picture, under a new file name so no cache shows the old one.
    @discardableResult
    private func writeCover(_ data: Data, for id: Item.ID) -> Bool {
        guard var fresh = item(id), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        let name = "\(id)-\(UUID().uuidString.prefix(6)).jpg"
        guard let aspect = Self.writeThumb(from: source, to: thumbsDir.appending(path: name)) else { return false }
        if let old = fresh.thumbName { stashCover(old, aspect: fresh.aspect, of: id) }
        fresh.thumbName = name
        fresh.aspect = aspect
        coverTable()
        try? db.run("UPDATE link_covers SET site = 0 WHERE item_id = ?", [id])
        save(fresh, reload: false)
        scheduleReload()
        Task { await analyze(id) }
        return true
    }

    /// The user's own picture for a link (or for a file that has none).
    @discardableResult
    func setCover(_ data: Data, for id: Item.ID) -> Bool {
        guard writeCover(data, for: id) else { return false }
        customCovers.insert(id)
        return true
    }

    /// A picture of the page itself. `automatic`: made because the site's picture was a banner or missing.
    @discardableResult
    func shootCover(for id: Item.ID, automatic: Bool = false) async -> Bool {
        guard !coverBusy.contains(id), let item = item(id), item.kind == .link,
              let url = item.url.flatMap(URL.init(string:)) else { return false }
        if automatic, customCovers.contains(id) { return false }
        coverBusy.insert(id)
        defer { coverBusy.remove(id) }
        guard let data = await PageShot.take(url) else { return false }
        if automatic, customCovers.contains(id) { return false }
        if !automatic { customCovers.insert(id) }
        return writeCover(data, for: id)
    }

    /// Back to the picture the site itself gives.
    @discardableResult
    func restoreSiteCover(for id: Item.ID) async -> Bool {
        guard !coverBusy.contains(id), let item = item(id), let url = item.url.flatMap(URL.init(string:)) else { return false }
        coverBusy.insert(id)
        defer { coverBusy.remove(id) }
        customCovers.insert(id)   // so nothing automatic replaces it again
        return await enrichLink(id, url: url, siteImageOnly: true)
    }

    /// Once, for links saved before page pictures existed: where several pages of one site show
    /// the very same picture, each gets a picture of its own page.
    private func coverBacklog() async {
        try? db.exec("CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT)")
        let done = (try? db.query("SELECT value FROM meta WHERE key = 'covers'") { $0.string(0) ?? "" })?.first
        guard done != "1" else { return }
        coverTable()
        let rows = (try? db.query(
            "SELECT id, url, thumb FROM items WHERE kind = 'link' AND thumb IS NOT NULL AND url IS NOT NULL AND id NOT IN (SELECT item_id FROM link_covers)"
        ) { ($0.string(0) ?? "", $0.string(1) ?? "", $0.string(2) ?? "") }) ?? []
        let dir = thumbsDir
        let hashed: [(String, String, String)] = await Task.detached(priority: .utility) {
            rows.compactMap { row in
                guard let host = URL(string: row.1)?.host, let data = try? Data(contentsOf: dir.appending(path: row.2)) else { return nil }
                return (row.0, host, Self.fingerprint(data))
            }
        }.value
        try? db.exec("BEGIN")
        for (id, host, hash) in hashed {
            try? db.run("INSERT OR IGNORE INTO link_covers(item_id, host, hash, site) VALUES(?, ?, ?, 1)", [id, host, hash])
        }
        try? db.exec("COMMIT")
        try? db.run("INSERT OR REPLACE INTO meta(key, value) VALUES('covers', '1')")
        let banners = (try? db.query("""
            SELECT c.item_id, i.url FROM link_covers c JOIN items i ON i.id = c.item_id
            WHERE c.site = 1 AND (SELECT count(*) FROM link_covers o WHERE o.host = c.host AND o.hash = c.hash) > 1
            """) { ($0.string(0) ?? "", $0.string(1) ?? "") }) ?? []
        for (id, link) in banners where !(URL(string: link).map(Self.isFrontPage) ?? true) {
            await shootCover(for: id, automatic: true)
        }
    }

    // MARK: OCR & labels

    private func analyze(_ id: String) async {
        guard let item = item(id) else { return }
        let source = item.kind == .image ? fileURL(item) : item.thumbName.map { thumbsDir.appending(path: $0) }
        guard let source else { return }
        // Colours come from the thumbnail: it is small and exists for links too.
        let colorSource = item.thumbName.map { thumbsDir.appending(path: $0) } ?? source
        let (result, colors) = await Task.detached(priority: .utility) {
            (ImageAnalyzer.analyze(source), ColorNames.dominant(in: colorSource))
        }.value
        try? db.run("UPDATE items SET analyzed = 1 WHERE id = ?", [id])
        guard var fresh = self.item(id), !(result.text.isEmpty && result.labels.isEmpty && colors.isEmpty) else { return }
        fresh.ocrText = result.text
        fresh.labels = result.labels
        fresh.colors = colors
        save(fresh, reload: false)
        scheduleReload()
    }

    /// Colour naming changed: name the colours of everything already saved again, once.
    private func recolorIfNeeded() async {
        let version = "2"
        try? db.exec("CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT)")
        let done = (try? db.query("SELECT value FROM meta WHERE key = 'colors'") { $0.string(0) ?? "" })?.first
        guard done != version else { return }
        let ids = (try? db.query("SELECT id FROM items WHERE analyzed = 1 AND thumb IS NOT NULL") { $0.string(0) ?? "" }) ?? []
        for id in ids {
            guard let item = item(id), let thumb = item.thumbName else { continue }
            let url = thumbsDir.appending(path: thumb)
            let colors = await Task.detached(priority: .utility) { ColorNames.dominant(in: url) }.value
            guard var fresh = self.item(id), fresh.colors != colors else { continue }
            fresh.colors = colors
            save(fresh, reload: false)
        }
        try? db.run("INSERT OR REPLACE INTO meta(key, value) VALUES('colors', ?)", [version])
        scheduleReload()
    }

    private func analyzeBacklog() async {
        await widenThinThumbs()
        let ids = (try? db.query("SELECT id FROM items WHERE analyzed = 0 AND thumb IS NOT NULL") { $0.string(0) ?? "" }) ?? []
        for id in ids { await analyze(id) }
    }

    // MARK: Helpers

    nonisolated static func loadImageData(_ provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    /// The size to unpack a picture at. Sizes are limited by the longer side, which leaves a long thin picture
    /// only a sliver wide, and blurred once it fills a card: those get up to four times as much.
    nonisolated static func longSide(of source: CGImageSource, for pixels: Int) -> Int {
        guard let size = pixelSize(source) else { return pixels }
        return Int(Double(pixels) * min(4, max(1, max(size.width, size.height) / min(size.width, size.height) / 2)))
    }

    nonisolated private static func pixelSize(_ source: CGImageSource) -> CGSize? {
        guard let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Double, let h = info[kCGImagePropertyPixelHeight] as? Double, w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    /// Long thin pictures saved before `longSide` have a small picture that is too thin: made again from the
    /// original, once (afterwards it is no longer exactly 1000 long).
    private func widenThinThumbs() async {
        let thin = (try? db.query("SELECT file, thumb FROM items WHERE kind = 'image' AND file IS NOT NULL AND thumb IS NOT NULL AND (aspect < 0.49 OR aspect > 2.05)") {
            ($0.string(0) ?? "", $0.string(1) ?? "")
        }) ?? []
        guard !thin.isEmpty else { return }
        let files = filesDir, thumbs = thumbsDir
        let made = await Task.detached(priority: .utility) {
            thin.compactMap { file, thumb -> String? in
                let small = thumbs.appending(path: thumb)
                guard let now = CGImageSourceCreateWithURL(small as CFURL, nil).flatMap(Self.pixelSize), max(now.width, now.height) == 1000,
                      let source = CGImageSourceCreateWithURL(files.appending(path: file) as CFURL, nil),
                      let full = Self.pixelSize(source), max(full.width, full.height) > 1000,
                      Self.writeThumb(from: source, to: small) != nil else { return nil }
                return thumb
            }
        }.value
        guard !made.isEmpty else { return }
        for name in made { ThumbCache.shared.forget(name) }
        reload()
    }

    nonisolated static func writeThumb(from source: CGImageSource, to dst: URL) -> Double? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longSide(of: source, for: 1000),
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return writeJPEG(cg, to: dst)
    }

    nonisolated static func writeJPEG(_ cg: CGImage, to dst: URL) -> Double? {
        guard cg.height > 0,
              let dest = CGImageDestinationCreateWithURL(dst as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return Double(cg.width) / Double(cg.height)
    }

    private static func imageExtension(_ data: Data) -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source),
              let ext = UTType(type as String)?.preferredFilenameExtension
        else { return "png" }
        return ext
    }

    private static func kind(of url: URL) -> ItemKind {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return .file }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        return .file
    }
}

final class ThumbCache: @unchecked Sendable {
    static let shared = ThumbCache()
    var dir: URL?
    private let cache = NSCache<NSString, NSImage>()

    // Cards: pictures already unpacked, at the size a card needs, made off the main thread.
    // (An NSImage from a file is only unpacked when first drawn, on the main thread, in the middle of a scroll.)
    private let ready: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        // Debug: --no-cache keeps nothing, as when the Mac is short of memory.
        cache.totalCostLimit = CommandLine.arguments.contains("--no-cache") ? 1 : 64 * 1024 * 1024
        return cache
    }()
    static let cardPixels = 640

    /// A tiny version of a card's picture, a few kilobytes: kept for far more cards than the real ones, and
    /// shown until the real one is unpacked. A card is soft for a moment, never empty.
    static let glimpsePixels = 96
    private let glimpses: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    /// The unpacking to be done. The newest request goes first (it is what is on screen now), and one
    /// nobody waits for any more is dropped: in a fast scroll most cards are gone before their turn.
    private final class Job {
        let key: String, name: String, pixels: Int
        var waiting: [UUID: CheckedContinuation<CGImage?, Never>] = [:]
        init(key: String, name: String, pixels: Int) { (self.key, self.name, self.pixels) = (key, name, pixels) }
    }
    private let lock = NSLock()
    private var stack: [Job] = []
    private var jobs: [String: Job] = [:]
    /// Glimpses to make when nothing else is asked for.
    private var idle: [String] = []
    private var running = 0
    private static let workers = max(3, min(6, ProcessInfo.processInfo.activeProcessorCount - 2))

    func ready(named name: String, pixels: Int = ThumbCache.cardPixels) -> CGImage? { ready.object(forKey: "\(name)@\(pixels)" as NSString) }
    func glimpse(named name: String) -> CGImage? { glimpses.object(forKey: name as NSString) }

    func prepare(named name: String, pixels: Int = ThumbCache.cardPixels) async -> CGImage? {
        if let hit = ready(named: name, pixels: pixels) { return hit }
        let me = UUID(), key = "\(name)@\(pixels)"
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                lock.lock()
                if Task.isCancelled { lock.unlock(); done.resume(returning: nil); return }
                if let job = jobs[key] {
                    job.waiting[me] = done
                    // Asked for again: back to the front.
                    if let at = stack.lastIndex(where: { $0 === job }) { stack.append(stack.remove(at: at)) }
                } else {
                    let job = Job(key: key, name: name, pixels: pixels)
                    job.waiting[me] = done
                    jobs[key] = job
                    stack.append(job)
                }
                lock.unlock()
                feed()
            }
        } onCancel: {
            lock.lock()
            let mine = jobs[key]?.waiting.removeValue(forKey: me)
            if let job = jobs[key], job.waiting.isEmpty, let at = stack.lastIndex(where: { $0 === job }) {
                stack.remove(at: at)
                jobs[key] = nil
            }
            lock.unlock()
            mine?.resume(returning: nil)
        }
    }

    /// Makes glimpses for these when there is nothing better to do, the first ones first.
    func warm(_ names: [String]) {
        lock.lock()
        idle = names.reversed()
        lock.unlock()
        for _ in 0..<Self.workers { feed() }
    }

    private func feed() {
        lock.lock()
        // Glimpses never take the last workers: what is on screen always finds one free.
        let glimpse = stack.isEmpty
        guard running < (glimpse ? 2 : Self.workers), !(glimpse && idle.isEmpty) else { lock.unlock(); return }
        running += 1
        let job = glimpse ? nil : stack.removeLast()
        let name = glimpse ? idle.removeLast() : nil
        lock.unlock()
        DispatchQueue.global(qos: glimpse ? .utility : .userInitiated).async { [self] in
            var made: CGImage?
            if let job {
                made = unpack(job.name, pixels: job.pixels)
                if let made { ready.setObject(made, forKey: job.key as NSString, cost: made.bytesPerRow * made.height) }
            } else if let name, self.glimpse(named: name) == nil, let small = unpack(name, pixels: Self.glimpsePixels) {
                glimpses.setObject(small, forKey: name as NSString, cost: small.bytesPerRow * small.height)
            }
            lock.lock()
            running -= 1
            let waiting = job.map { Array($0.waiting.values) } ?? []
            if let job { job.waiting = [:]; jobs[job.key] = nil }
            lock.unlock()
            waiting.forEach { $0.resume(returning: made) }
            feed()
        }
    }

    private func unpack(_ name: String, pixels: Int) -> CGImage? {
        guard let dir, let source = CGImageSourceCreateWithURL(dir.appending(path: name) as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: LibraryStore.longSide(of: source, for: pixels),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Everything that can be read again, except the tiny stand-ins.
    func trim() {
        ready.removeAllObjects()
        cache.removeAllObjects()
    }

    /// A thumbnail was made again (new picture for the same item).
    func forget(_ name: String) {
        for pixels in [128, 320, 640, 1000] { ready.removeObject(forKey: "\(name)@\(pixels)" as NSString) }
        cache.removeObject(forKey: name as NSString)
        glimpses.removeObject(forKey: name as NSString)
    }

    func image(named name: String?) -> NSImage? {
        guard let name, let dir else { return nil }
        if let cached = cache.object(forKey: name as NSString) { return cached }
        guard let image = NSImage(contentsOf: dir.appending(path: name)) else { return nil }
        cache.setObject(image, forKey: name as NSString)
        return image
    }
}
