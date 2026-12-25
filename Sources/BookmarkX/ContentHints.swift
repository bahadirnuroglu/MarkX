import AppKit
import Foundation

/// Keyword ideas taken from the thing itself, so saving needs less typing:
/// the site's name, words from the page title or file name, the dominant colours, text in the image.
enum ContentHints {
    private static let stopwords: Set<String> = [
        "and", "the", "for", "with", "your", "from", "that", "this", "you", "are", "our", "all", "how", "what",
        "www", "com", "http", "https", "html", "home", "page", "official", "welcome", "new", "best", "free", "more",
        "ile", "icin", "veya", "ama", "gibi", "daha", "her", "bir", "bu", "ve", "da", "de", "en", "cok", "olan",
        "screenshot", "ekran", "resmi", "goruntusu", "image", "img", "photo", "untitled", "adsiz", "copy", "kopya",
        "png", "jpg", "jpeg", "pdf", "mov", "mp4",
    ]
    private static let domainSuffixes: Set<String> = [
        "com", "co", "net", "org", "io", "dev", "app", "ai", "me", "so", "design", "studio", "xyz", "tr", "uk", "us",
        "de", "fr", "gov", "edu", "www", "m", "en",
    ]

    /// The words worth offering out of a piece of text, in the order they appear.
    static func words(in text: String, limit: Int) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in text.lowercased(with: Locale(identifier: "tr_TR")).split(whereSeparator: { !$0.isLetter }) {
            let folded = TextFold.fold(String(raw))
            guard raw.count >= 4, raw.count <= 20, !stopwords.contains(folded), seen.insert(folded).inserted else { continue }
            out.append(String(raw))
            if out.count == limit { break }
        }
        return out
    }

    /// "https://www.stripe.com/pricing" → "stripe".
    static func siteName(_ url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        return host.split(separator: ".").map(String.init).last { !domainSuffixes.contains($0) && $0.count > 1 }
    }

    // MARK: While saving

    static func words(for capture: Capture) async -> [String] {
        switch capture {
        case .url(let url, let title):
            var out = siteName(url).map { [$0] } ?? []
            let pageTitle: String? = if let title { title } else { await fetchTitle(url) }
            out += words(in: pageTitle ?? "", limit: 3)
            return unique(out)
        case .remoteImage(let src, let page, let title):
            return unique((siteName(page ?? src).map { [$0] } ?? []) + words(in: title ?? "", limit: 3))
        case .image(let data):
            let tmp = FileManager.default.temporaryDirectory.appending(path: "markx-hint-\(UUID().uuidString)")
            guard (try? data.write(to: tmp)) != nil else { return [] }
            defer { try? FileManager.default.removeItem(at: tmp) }
            return await imageWords(tmp)
        case .files(let urls):
            var out: [String] = []
            for url in urls.prefix(3) {
                out += words(in: url.deletingPathExtension().lastPathComponent, limit: 2)
                if NSImage.imageTypes.contains(where: { UTTypeConforms(url, $0) }) { out += await imageWords(url) }
            }
            return unique(out)
        case .collection(let pins, let source):
            // The board or collection name is the best clue; the site comes with it.
            let site = pins.first.flatMap { ($0.page ?? $0.image).flatMap(siteName) }
            return unique(words(in: source, limit: 3) + (site.map { [$0] } ?? []))
        case .text:
            return []
        }
    }

    private static func UTTypeConforms(_ url: URL, _ identifier: String) -> Bool {
        (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.identifier == identifier
    }

    /// Colours first (they are quick and always there), then a couple of words read off the image.
    private static func imageWords(_ url: URL) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            let colors = Keywords.parse(ColorNames.dominant(in: url)).prefix(2)
            let read = words(in: ImageAnalyzer.analyze(url).text, limit: 2)
            return unique(read + colors)
        }.value
    }

    /// Only the start of the page is read: the title sits in the head.
    private static func fetchTitle(_ url: URL) async -> String? {
        guard url.scheme == "https" || url.scheme == "http" else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        request.setValue("Mozilla/5.0 (Macintosh) AppleWebKit/605.1.15 (KHTML, like Gecko) Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        let html = String(decoding: data.prefix(65536), as: UTF8.self)
        guard let open = html.range(of: "<title", options: .caseInsensitive),
              let start = html.range(of: ">", range: open.upperBound..<html.endIndex),
              let end = html.range(of: "</title", options: .caseInsensitive, range: start.upperBound..<html.endIndex)
        else { return nil }
        return String(html[start.upperBound..<end.lowerBound])
            .replacingOccurrences(of: "&amp;", with: " ")
            .replacingOccurrences(of: "&#[0-9]+;|&[a-z]+;", with: " ", options: .regularExpression)
    }

    // MARK: Already saved

    /// For the viewer: everything known about the item by now, including what was read from the image.
    static func words(for item: Item) -> [String] {
        var out: [String] = []
        if let link = item.url.flatMap(URL.init(string:)), let site = siteName(link) { out.append(site) }
        out += words(in: item.title, limit: 3)
        out += words(in: item.ocrText, limit: 3)
        out += Keywords.parse(item.colors).prefix(2)
        return unique(out)
    }

    private static func unique(_ words: [String]) -> [String] {
        var seen = Set<String>()
        return words.filter { seen.insert(TextFold.fold($0)).inserted }
    }
}
