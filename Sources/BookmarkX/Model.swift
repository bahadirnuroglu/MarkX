import AppKit
import Foundation
import SwiftUI

extension ItemKind {
    var tint: Color {
        switch self {
        case .link: return Color(red: 0.45, green: 0.68, blue: 1.0)
        case .image: return Color(red: 1.0, green: 0.5, blue: 0.7)
        case .video: return Color(red: 0.75, green: 0.6, blue: 1.0)
        case .note: return Color(red: 1.0, green: 0.8, blue: 0.4)
        case .file: return Color(white: 0.7)
        }
    }
}

enum ItemKind: String, CaseIterable, Identifiable {
    case link, image, video, note, file

    var id: String { rawValue }

    var label: String {
        switch self {
        case .link: return "Linkler"
        case .image: return "Görseller"
        case .video: return "Videolar"
        case .note: return "Notlar"
        case .file: return "Dosyalar"
        }
    }

    var singular: String {
        switch self {
        case .link: return "Link"
        case .image: return "Görsel"
        case .video: return "Video"
        case .note: return "Not"
        case .file: return "Dosya"
        }
    }

    /// Icon used in the filter bar.
    var barSymbol: String {
        switch self {
        case .link: return "link"
        case .image: return "photo"
        case .video: return "play.rectangle"
        case .note: return "note.text"
        case .file: return "doc"
        }
    }

    var symbol: String {
        switch self {
        case .link: return "link"
        case .image: return "photo"
        case .video: return "play.fill"
        case .note: return "text.alignleft"
        case .file: return "doc"
        }
    }
}

struct Folder: Identifiable, Hashable {
    var id: String
    var name: String
    var count = 0
}

struct Item: Identifiable, Hashable {
    var id: String
    var kind: ItemKind
    var title: String
    var url: String?
    var fileName: String?
    var thumbName: String?
    var note: String
    var keywords: [String]
    var createdAt: Date
    var aspect: Double?
    /// Text read from the image (OCR) and what the image appears to show. Both are searchable.
    var ocrText = ""
    var labels = ""
    /// Dominant colour names, comma-separated ("kırmızı, siyah").
    var colors = ""
    /// Folders this item is filed in. Optional, and an item can sit in several.
    var folderIDs: [String] = []

    static func new(_ kind: ItemKind, title: String = "", keywords: [String] = []) -> Item {
        Item(id: UUID().uuidString, kind: kind, title: title, url: nil, fileName: nil,
             thumbName: nil, note: "", keywords: keywords, createdAt: Date(), aspect: nil)
    }

    var host: String? {
        guard let url, let host = URL(string: url)?.host else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// A title that is only a file's machine-made name ("IMG_2231", "Screenshot 2026-12-01 at 10.12",
    /// "preview.1797012203567") says nothing about what the picture is.
    static func isFileNoise(_ title: String) -> Bool {
        let text = title.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return false }
        let lower = text.lowercased()
        let hasDigit = text.contains(where: \.isNumber)
        let stock = ["screenshot", "screen shot", "ekran resmi", "ekran görüntüsü", "ekran goruntusu", "img_", "img-", "image",
                     "dsc", "pxl_", "unnamed", "untitled", "download", "preview", "cleanshot", "capsy", "photo-", "frame"]
        if stock.contains(where: lower.hasPrefix), hasDigit || !text.contains(" ") { return true }
        // An id rather than a name: mostly digits.
        let digits = text.filter(\.isNumber).count
        return text.count >= 8 && Double(digits) / Double(text.count) > 0.5
    }

    var displayTitle: String {
        let fileName = kind != .link && kind != .note && Self.isFileNoise(title)
        if !title.isEmpty, !fileName || keywords.isEmpty { return title }
        if !keywords.isEmpty { return keywords.joined(separator: ", ") }
        if let host { return host }
        if kind == .note { return String(note.prefix(60)) }
        return kind.singular
    }

    /// No picture but words: the card shows what was written (a note, a post saved from X).
    var showsText: Bool { thumbName == nil && !note.isEmpty && (kind == .note || kind == .link) }

    /// Aspect ratio (w/h) used to lay the card out before/without a thumbnail.
    var layoutAspect: Double {
        if thumbName != nil, let aspect { return max(0.45, min(aspect, 2.6)) }
        return showsText ? 1.25 : 1.6
    }
}

/// Something the user is about to save.
extension Capture {
    /// The longest text taken as a note: a long article. (It was 2,000 characters, and longer text
    /// was cut without a word when dropped, and ignored when copied.)
    static let noteLimit = 60_000
}

enum Capture {
    case url(URL, title: String? = nil)
    case image(Data)
    /// An image on the web (from the browser extension); `page` is where it was found.
    case remoteImage(URL, page: URL?, title: String?)
    case files([URL])
    case text(String)
    /// Every image on a page at once (a Pinterest board, a Cosmos collection), from the browser extension.
    case collection([Pin], source: String)
}

/// One image in a collection, with the page it links to.
struct Pin {
    /// None for a post that is only words (an X bookmark): it is kept as a link with its text.
    var image: URL?
    var page: URL?
    var title: String?
    /// What was written with it.
    var note = ""

    init(image: URL?, page: URL?, title: String?, note: String = "") {
        (self.image, self.page, self.title, self.note) = (image, page, title, note)
    }

    /// From a page script (the extension, the X window). Without a picture it has to be a post:
    /// an address and what was written there.
    init?(entry: [String: Any]) {
        func web(_ key: String) -> URL? {
            (entry[key] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme?.hasPrefix("http") == true ? $0 : nil }
        }
        let note = (entry["note"] as? String).map { String($0.prefix(Capture.noteLimit)) } ?? ""
        guard web("image") != nil || (web("url") != nil && !note.isEmpty) else { return nil }
        self.init(image: web("image"), page: web("url"), title: (entry["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }, note: note)
    }
}

enum Keywords {
    static func parse(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static func join(_ keywords: [String]) -> String { keywords.joined(separator: ", ") }
}

enum TextFold {
    /// Lowercases and strips diacritics so "Işık", "isik" and "IŞIK" all match.
    static func fold(_ s: String) -> String {
        s.replacingOccurrences(of: "ı", with: "i")
            .replacingOccurrences(of: "İ", with: "i")
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
    }

    /// `typed`: the text is being typed rather than pasted. Then a bare "three.js" or "figma.com" is
    /// far more likely a keyword or a search than a link, so only an unmistakable address counts
    /// (one with http, "www." or a path).
    static func detectURL(_ raw: String, typed: Bool = false) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        if s.hasPrefix("http://") || s.hasPrefix("https://") {
            return URL(string: s).flatMap { $0.host != nil ? $0 : nil }
        }
        if typed, !s.lowercased().hasPrefix("www."), !s.contains("/") { return nil }
        if s.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}([/?#].*)?$"#, options: .regularExpression) != nil {
            return URL(string: "https://" + s)
        }
        return nil
    }
}

/// Web addresses written inside free text (a note): found so they can be opened with a click.
enum Links {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private static func matches(in text: String) -> [(NSRange, URL)] {
        guard let detector, !text.isEmpty else { return [] }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let url = match.url, url.scheme == "http" || url.scheme == "https" else { return nil }
            return (match.range, url)
        }
    }

    /// To the browser. The viewer's test only says where it would have gone.
    @discardableResult
    static func open(_ url: URL) -> Bool {
        if CommandLine.arguments.contains("--probe-viewer") { print("opens", url.absoluteString); return true }
        return NSWorkspace.shared.open(url)
    }

    static func find(in text: String) -> [URL] {
        var seen = Set<URL>()
        return matches(in: text).map(\.1).filter { seen.insert($0).inserted }
    }

    /// The text with its addresses turned into links.
    static func attributed(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        for (range, url) in matches(in: text) {
            guard let stringRange = Range(range, in: text),
                  let lower = AttributedString.Index(stringRange.lowerBound, within: out),
                  let upper = AttributedString.Index(stringRange.upperBound, within: out) else { continue }
            out[lower..<upper].link = url
            out[lower..<upper].underlineStyle = .single
        }
        return out
    }

    /// "dribbble.com/shots/123": enough to recognise the place, without the scheme.
    static func short(_ url: URL) -> String {
        var host = url.host ?? url.absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let path = url.path
        return path.isEmpty || path == "/" ? host : host + path
    }
}

/// "3 dk. önce" in Turkish; anything in the last minute is just "şimdi".
enum RelativeTime {
    private static let formatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.unitsStyle = .short
        return formatter
    }()

    static func text(_ date: Date) -> String {
        let now = Date()
        return now.timeIntervalSince(date) < 60 ? "şimdi" : formatter.localizedString(for: date, relativeTo: now)
    }
}
