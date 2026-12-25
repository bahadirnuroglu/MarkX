import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ImportedBookmark {
    let url: URL
    let title: String
    let folders: [String]
    var tags: [String] = []
    var date: Date?
}

struct ImportSource: Identifiable {
    let id: String
    let name: String
    var bookmarks: [ImportedBookmark]
    /// Set when the source exists but couldn't be read.
    var problem: String?
}

enum Importer {
    /// Bookmarks found in the browsers installed on this Mac.
    static func detect() -> [ImportSource] {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let chromium: [(String, String)] = [
            ("Chrome", "Google/Chrome"),
            ("Arc", "Arc/User Data"),
            ("Brave", "BraveSoftware/Brave-Browser"),
            ("Edge", "Microsoft Edge"),
            ("Vivaldi", "Vivaldi"),
            ("Opera", "com.operasoftware.Opera"),
        ]
        var sources: [ImportSource] = []

        for (name, path) in chromium {
            let base = support.appending(path: path)
            var files = [base.appending(path: "Bookmarks")]
            let profiles = (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
            files += profiles
                .filter { $0.lastPathComponent == "Default" || $0.lastPathComponent.hasPrefix("Profile ") }
                .map { $0.appending(path: "Bookmarks") }
            let bookmarks = files.filter { fm.fileExists(atPath: $0.path) }.flatMap(parseChromium)
            if !bookmarks.isEmpty { sources.append(ImportSource(id: name, name: name, bookmarks: bookmarks)) }
        }

        let safari = fm.homeDirectoryForCurrentUser.appending(path: "Library/Safari/Bookmarks.plist")
        if fm.fileExists(atPath: safari.path) || fm.fileExists(atPath: safari.deletingLastPathComponent().path) {
            if let bookmarks = parseSafari(safari) {
                if !bookmarks.isEmpty { sources.append(ImportSource(id: "Safari", name: "Safari", bookmarks: bookmarks)) }
            } else {
                sources.append(ImportSource(
                    id: "Safari", name: "Safari", bookmarks: [],
                    problem: "macOS, Safari yer imlerini doğrudan okutmuyor. Safari'de Dosya › Dışa Aktar › Yer İmleri'ni seç, çıkan dosyayı aşağıdan ver."))
            }
        }
        return sources
    }

    static func parse(file: URL) -> [ImportedBookmark] {
        let chromium = parseChromium(file)
        return chromium.isEmpty ? parseHTML(file) : chromium
    }

    // MARK: Chromium (Chrome, Arc, Brave, Edge…)

    static func parseChromium(_ file: URL) -> [ImportedBookmark] {
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = json["roots"] as? [String: Any]
        else { return [] }
        var out: [ImportedBookmark] = []

        func walk(_ node: [String: Any], _ folders: [String]) {
            if node["type"] as? String == "url" {
                guard let url = webURL(node["url"] as? String) else { return }
                var date: Date?
                if let raw = node["date_added"] as? String, let micros = Double(raw), micros > 0 {
                    date = Date(timeIntervalSince1970: micros / 1_000_000 - 11_644_473_600) // epoch 1601
                }
                out.append(ImportedBookmark(url: url, title: node["name"] as? String ?? "", folders: folders, date: date))
            } else if let children = node["children"] as? [[String: Any]] {
                let name = node["name"] as? String ?? ""
                for child in children { walk(child, name.isEmpty ? folders : folders + [name]) }
            }
        }

        // The roots themselves ("Bookmarks Bar", "Other Bookmarks") aren't meaningful keywords.
        for case let root as [String: Any] in roots.values {
            for child in root["children"] as? [[String: Any]] ?? [] { walk(child, []) }
        }
        return out
    }

    // MARK: Safari

    static func parseSafari(_ file: URL) -> [ImportedBookmark]? {
        guard let data = try? Data(contentsOf: file),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        let rootNames: Set<String> = ["BookmarksBar", "BookmarksMenu", "com.apple.ReadingList"]
        var out: [ImportedBookmark] = []

        func walk(_ node: [String: Any], _ folders: [String]) {
            if let urlString = node["URLString"] as? String {
                guard let url = webURL(urlString) else { return }
                let title = (node["URIDictionary"] as? [String: Any])?["title"] as? String ?? ""
                out.append(ImportedBookmark(url: url, title: title, folders: folders))
            } else if let children = node["Children"] as? [[String: Any]] {
                let name = node["Title"] as? String ?? ""
                let next = name.isEmpty || rootNames.contains(name) ? folders : folders + [name]
                for child in children { walk(child, next) }
            }
        }
        walk(plist, [])
        return out
    }

    // MARK: Bookmark export files (Safari, Firefox, Raindrop, Pocket…)

    static func parseHTML(_ file: URL) -> [ImportedBookmark] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let html = String(decoding: data, as: UTF8.self)
        guard let regex = try? NSRegularExpression(
            pattern: #"<H3[^>]*>(.*?)</H3>|<A\s([^>]*)>(.*?)</A>|<DL>|</DL>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators])
        else { return [] }

        let ns = html as NSString
        var out: [ImportedBookmark] = []
        var stack: [String] = []
        var pendingFolder: String?
        var depth = 0

        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: match.range).uppercased()
            if token.hasPrefix("<H3") {
                pendingFolder = decode(ns.substring(with: match.range(at: 1)))
            } else if token == "<DL>" {
                // The outermost list and each browser's top-level folder add no meaning.
                if depth > 0 { stack.append(depth > 1 ? (pendingFolder ?? "") : "") }
                pendingFolder = nil
                depth += 1
            } else if token == "</DL>" {
                depth = max(0, depth - 1)
                if !stack.isEmpty { stack.removeLast() }
            } else if match.range(at: 2).location != NSNotFound {
                let attributes = ns.substring(with: match.range(at: 2))
                guard let url = webURL(attribute("HREF", in: attributes).map(decode)) else { continue }
                var bookmark = ImportedBookmark(
                    url: url,
                    title: decode(ns.substring(with: match.range(at: 3)).replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)),
                    folders: stack.filter { !$0.isEmpty })
                if let tags = attribute("TAGS", in: attributes) { bookmark.tags = Keywords.parse(decode(tags)) }
                if let added = attribute("ADD_DATE", in: attributes).flatMap(Double.init), added > 0 {
                    bookmark.date = Date(timeIntervalSince1970: added > 100_000_000_000 ? added / 1000 : added)
                }
                out.append(bookmark)
            }
        }
        return out
    }

    private static func attribute(_ name: String, in attributes: String) -> String? {
        guard let range = attributes.range(of: #"(?i)\b"# + name + #"="([^"]*)""#, options: .regularExpression) else { return nil }
        let found = attributes[range]
        guard let open = found.firstIndex(of: "\"") else { return nil }
        return String(found[found.index(after: open)...].dropLast())
    }

    private static func decode(_ s: String) -> String {
        var out = s
        for (entity, char) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " ")] {
            out = out.replacingOccurrences(of: entity, with: char)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func webURL(_ string: String?) -> URL? {
        guard let string, let url = URL(string: string), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil
        else { return nil }
        return url
    }
}

// MARK: Import sheet

struct ImportView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var sources: [ImportSource] = []
    @State private var selected = Set<String>()
    @State private var foldersAsKeywords = true
    @State private var result: String?
    @State private var undone = false
    @State private var importing = false
    @State private var loaded = false

    private var chosen: [ImportedBookmark] {
        sources.filter { selected.contains($0.id) }.flatMap(\.bookmarks)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Yer imlerini içe aktar").font(.system(size: 17, weight: .semibold))
                Text("Tarayıcılarındaki yer imlerini buraya al. Sende olan linkler atlanır.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                if loaded && sources.isEmpty {
                    Text("Bu Mac'teki tarayıcılarda yer imi bulunamadı.").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                ForEach(sources) { source in
                    if let problem = source.problem {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.name).font(.system(size: 13, weight: .medium))
                            Text(problem).font(.system(size: 11)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Toggle(isOn: Binding(
                            get: { selected.contains(source.id) },
                            set: { if $0 { selected.insert(source.id) } else { selected.remove(source.id) } }
                        )) {
                            HStack {
                                Text(source.name).font(.system(size: 13, weight: .medium))
                                Spacer()
                                Text("\(source.bookmarks.count)").foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                }
                Button("Yer imi dosyası seç…", action: chooseFile)
                    .help("Safari, Firefox, Raindrop ya da Pocket'tan dışa aktardığın .html dosyası")
                Divider().opacity(0.5)
                // X has no export for bookmarks: the extension reads them in the browser, where you are signed in.
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("X yer işaretleri").font(.system(size: 13, weight: .medium))
                        Text("Sayfa açılınca tarayıcıdaki MarkX ikonuna bas; gönderiler tek tek toplanır. Eklenti gerekir.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button("Eklentiyi Kur…") { ExtensionHelp.install() }
                    Button("X'te Aç") { NSWorkspace.shared.open(URL(string: "https://x.com/i/bookmarks")!) }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))

            Toggle("Tarayıcıdaki klasör adlarını anahtar kelime yap", isOn: $foldersAsKeywords)
                .font(.system(size: 13))

            HStack {
                if importing, let busy = store.busy {
                    ProgressView().controlSize(.small)
                    Text("\(busy.done) / \(busy.total) ekleniyor…").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                }
                if let result { Text(result).font(.system(size: 12)).foregroundStyle(.secondary) }
                Spacer()
                if result != nil, !store.lastImported.isEmpty, !undone {
                    Button("Geri Al") {
                        let count = store.undoImport()
                        undone = true
                        result = "\(count) link geri alındı."
                    }
                }
                Button(result == nil ? "Vazgeç" : "Tamam") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if result == nil {
                    Button("\(chosen.count) yer imini içe aktar") {
                        importing = true
                        let picked = chosen, asKeywords = foldersAsKeywords
                        Task {
                            let outcome = await store.importBookmarks(picked, foldersAsKeywords: asKeywords)
                            importing = false
                            result = "\(outcome.added) link eklendi, \(outcome.skipped) tanesi sende zaten vardı. Önizlemeler arka planda geliyor."
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty || importing)
                }
            }
        }
        .padding(22)
        .frame(width: 460)
        .task {
            sources = Importer.detect()
            selected = Set(sources.filter { $0.problem == nil }.map(\.id))
            loaded = true
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html, .json, .data]
        panel.allowsMultipleSelection = false
        panel.message = "Tarayıcıdan dışa aktardığın yer imi dosyasını seç"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let bookmarks = Importer.parse(file: url)
        let id = "file:" + url.path
        sources.removeAll { $0.id == id }
        if bookmarks.isEmpty {
            sources.append(ImportSource(id: id, name: url.lastPathComponent, bookmarks: [],
                                        problem: "Bu dosyada yer imi yok."))
        } else {
            sources.append(ImportSource(id: id, name: url.lastPathComponent, bookmarks: bookmarks))
            selected.insert(id)
        }
    }
}
