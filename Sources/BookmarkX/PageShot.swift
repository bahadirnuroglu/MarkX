import AppKit
import WebKit

/// A picture of a web page as it really looks, for links whose own preview image says nothing
/// (a site-wide banner, or none at all). One page at a time, in a web view nobody sees.
@MainActor
final class PageShot: NSObject, WKNavigationDelegate {
    private static var last: Task<Data?, Never>?

    static func take(_ url: URL) async -> Data? {
        let previous = last
        let task = Task { @MainActor () -> Data? in
            _ = await previous?.value
            return await PageShot().run(url)
        }
        last = task
        return await task.value
    }

    private var loaded: CheckedContinuation<Bool, Never>?

    private func settle(_ ok: Bool) {
        loaded?.resume(returning: ok)
        loaded = nil
    }

    private func run(_ url: URL) async -> Data? {
        let size = NSSize(width: 1280, height: 800)
        let config = WKWebViewConfiguration()
        // Nothing is kept between pages: no cookies, no history.
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .all
        let web = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        web.navigationDelegate = self
        // Pages draw fully only inside a window; this one sits far off every screen.
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -30_000, y: -30_000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        window.contentView = web
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        let ok = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            loaded = continuation
            web.load(URLRequest(url: url, timeoutInterval: 20))
            // A page that never says it is done is taken as it stands.
            DispatchQueue.main.asyncAfter(deadline: .now() + 14) { [weak self] in self?.settle(true) }
        }
        guard ok else { return nil }
        // Scripts, fonts and pictures arrive after the page says it has loaded.
        try? await Task.sleep(for: .seconds(2.2))
        let shot = WKSnapshotConfiguration()
        shot.rect = NSRect(origin: .zero, size: size)
        shot.snapshotWidth = NSNumber(value: Double(size.width))
        guard let image = try? await web.takeSnapshot(configuration: shot),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { settle(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { settle(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { settle(false) }
}
