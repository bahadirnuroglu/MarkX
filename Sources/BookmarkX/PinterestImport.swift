import Foundation

/// Paste a Pinterest profile or board link and its public pins come in, one folder per board.
/// Reads the same public data Pinterest's own embed widgets use: no sign-in, so secret boards stay out.
enum PinterestImport {
    enum Target: Equatable {
        case profile(user: String)
        case board(user: String, board: String)
    }

    struct Board {
        var name: String
        var pins: [Pin]
    }

    /// Paths that are Pinterest's own pages, not a person.
    private static let reserved: Set<String> = [
        "pin", "search", "ideas", "today", "settings", "business", "explore", "topics", "discover", "login",
        "oauth", "resource", "videos", "shopping", "about", "password", "homefeed", "news_hub", "_",
    ]
    /// The tabs of a profile ("/name/_saved/") are still the profile.
    private static let profileTabs: Set<String> = ["_saved", "_created", "_profile", "pins", "boards"]

    static func target(for url: URL) -> Target? {
        guard let host = url.host?.lowercased(), host == "pinterest.com" || host.hasSuffix(".pinterest.com")
                || host.contains(".pinterest.") || host.hasPrefix("pinterest.") else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard let user = parts.first, !reserved.contains(user.lowercased()) else { return nil }
        if parts.count == 1 || profileTabs.contains(parts[1].lowercased()) { return .profile(user: user) }
        return .board(user: user, board: parts[1])
    }

    static func fetch(_ target: Target) async -> [Board] {
        let path: String
        switch target {
        case .profile(let user): path = "users/\(user)/pins/"
        case .board(let user, let board): path = "boards/\(user)/\(board)/pins/"
        }
        guard let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://widgets.pinterest.com/v3/pidgets/" + encoded) else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Mozilla/5.0 (Macintosh) MarkX", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let body = root["data"] as? [String: Any],
              let rows = body["pins"] as? [[String: Any]] else { return [] }

        let fallback = (body["board"] as? [String: Any])?["name"] as? String
        var order: [String] = []
        var boards: [String: [Pin]] = [:]
        for row in rows {
            guard let images = row["images"] as? [String: Any],
                  let small = ((images["564x"] ?? images["237x"] ?? images["236x"]) as? [String: Any])?["url"] as? String,
                  // The widget lists small sizes only; the same picture exists one size up.
                  let image = URL(string: small.replacingOccurrences(of: "/564x/", with: "/736x/")) else { continue }
            let name = ((row["board"] as? [String: Any])?["name"] as? String) ?? fallback ?? "Pinterest"
            let id = row["id"] as? String
            let title = (row["description"] as? String).map(plain).flatMap { $0.isEmpty ? nil : String($0.prefix(120)) }
            if boards[name] == nil { order.append(name) }
            boards[name, default: []].append(Pin(image: image, page: id.flatMap { URL(string: "https://www.pinterest.com/pin/\($0)/") }, title: title))
        }
        return order.map { Board(name: $0, pins: boards[$0] ?? []) }
    }

    /// "&#127482; Hello&amp;bye" → "Hello&bye": descriptions arrive HTML-escaped.
    private static func plain(_ text: String) -> String {
        var out = text
        for (entity, value) in ["&amp;": "&", "&quot;": "\"", "&#39;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " "] {
            out = out.replacingOccurrences(of: entity, with: value)
        }
        out = out.replacingOccurrences(of: "&#x?[0-9a-fA-F]+;", with: "", options: .regularExpression)
        return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
