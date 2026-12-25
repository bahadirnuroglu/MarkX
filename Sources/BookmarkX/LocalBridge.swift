import Foundation
import Network

/// A tiny HTTP endpoint on localhost that the browser extension talks to.
/// It only ever opens the Quick Add panel; nothing is saved until the user presses Return.
final class LocalBridge {
    static let shared = LocalBridge()
    static let port: UInt16 = 48921

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "co.hubx.bookmarkx.bridge")

    func start() {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: Self.port)!)
        guard let listener = try? NWListener(using: parameters) else {
            NSLog("BookmarkX: could not start the browser bridge on port \(Self.port)")
            return
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.receive(connection, buffer: Data())
        }
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state { NSLog("BookmarkX: browser bridge failed: \(error)") }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, finished, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Request(buffer) {
                self.respond(connection, to: request)
            } else if finished || error != nil || buffer.count > 32_000_000 {
                connection.cancel()
            } else {
                self.receive(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, to request: Request) {
        // Web pages can't send this header without a CORS preflight, which is never granted,
        // so only the extension (or a local tool) can reach /add.
        let trusted = request.headers["x-bookmarkx"] != nil

        switch (request.method, request.path) {
        case ("GET", "/ping"):
            send(connection, 200, #"{"app":"MarkX"}"#)

        case ("POST", "/add") where trusted:
            guard let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any] else {
                return send(connection, 400, #"{"error":"invalid json"}"#)
            }
            let page = (json["url"] as? String).flatMap { TextFold.detectURL($0) }
            let image = (json["image"] as? String).flatMap { TextFold.detectURL($0) }
            let title = (json["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let capture: Capture
            if let raw = json["items"] as? [[String: Any]] {
                // "Save all images on this page": one entry in the bar for the whole lot.
                let pins = raw.compactMap { entry -> Pin? in
                    func web(_ key: String) -> URL? {
                        (entry[key] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme?.hasPrefix("http") == true ? $0 : nil }
                    }
                    let image = web("image"), link = web("url")
                    let note = (entry["note"] as? String).map { String($0.prefix(Capture.noteLimit)) } ?? ""
                    // Without a picture it has to be a post: an address and what was written there.
                    guard image != nil || (link != nil && !note.isEmpty) else { return nil }
                    return Pin(image: image, page: link, title: (entry["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }, note: note)
                }
                guard !pins.isEmpty else { return send(connection, 400, #"{"error":"no images"}"#) }
                // The title is the board or collection's name: the bar offers it as the folder.
                capture = .collection(pins, source: title ?? "")
            }
            else if let image { capture = .remoteImage(image, page: page, title: title) }
            else if let text = (json["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                // Selected text becomes a note; the page it came from goes on the first line.
                capture = .text(page.map { "\(text)\n\n\($0.absoluteString)" } ?? text)
            }
            else if let page { capture = .url(page, title: title) }
            else { return send(connection, 400, #"{"error":"url or image required"}"#) }
            Task { @MainActor in GlobalBar.shared.show(adding: capture) }
            send(connection, 200, #"{"ok":true}"#)

        case ("POST", "/add"):
            send(connection, 403, #"{"error":"forbidden"}"#)

        default:
            send(connection, 404, #"{"error":"not found"}"#)
        }
    }

    private func send(_ connection: NWConnection, _ status: Int, _ body: String) {
        let reason = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found"][status] ?? "OK"
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private struct Request {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data

        /// Nil until the whole request (headers and body) has arrived.
        init?(_ data: Data) {
            guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
            let lines = String(decoding: data[..<headerEnd.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let start = lines[0].split(separator: " ")
            guard start.count >= 2 else { return nil }
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            let length = Int(headers["content-length"] ?? "") ?? 0
            let bodyStart = headerEnd.upperBound
            guard data.count - bodyStart >= length else { return nil }
            method = String(start[0])
            path = String(start[1].split(separator: "?").first ?? "")
            self.headers = headers
            body = data.subdata(in: bodyStart..<(bodyStart + length))
        }
    }
}
