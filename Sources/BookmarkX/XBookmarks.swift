import AppKit
import SwiftUI
import WebKit

/// Bringing in X bookmarks. X has no export for them, so its bookmarks page is opened in a window of
/// our own: the user signs in there (on X's own page; MarkX never sees the password), presses one
/// button, and the list is read to its end and handed to the bar like any other board.
@MainActor
final class XBookmarks: NSObject, ObservableObject {
    static let shared = XBookmarks()

    enum Stage: Equatable { case browsing, collecting(Int, waiting: Bool), empty, saved(added: Int, known: Int), undone(Int) }
    @Published private(set) var stage = Stage.browsing
    /// The page showing has bookmarked posts on it. Judged by the posts, not by the address: X has
    /// moved this page before (its bookmarks now sit in a tab of "History").
    @Published private(set) var onBookmarks = false
    /// X can take half a minute to draw anything; until then the window says so.
    @Published private(set) var blank = true
    @Published private(set) var slow = false
    /// Whether there is a session in this window. (Only that the cookie is there; it is not read.)
    @Published private(set) var signedIn = false

    /// Only what is new is wanted: a small window in the corner that starts by itself, stops at the posts
    /// already had, and goes away when it is done.
    @Published private(set) var fresh = false
    private var goodbye: DispatchWorkItem?

    private(set) var web: WKWebView?
    private var window: NSWindow?
    private var folder: String?
    private var popup: NSWindow?
    private var watching: NSKeyValueObservation?
    private var pulse: Task<Void, Never>?

    private static let home = URL(string: "https://x.com/i/bookmarks")!
    /// X's cookies are kept apart from everything else, so signing out here clears exactly them.
    private static let data = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "6D61726B-7800-4000-8000-78626F6F6B73")!)

    /// `page`: debug, a stand-in for X's page.
    func fetchNew(page: String? = nil) {
        if window != nil {
            if case .collecting = stage { return }
            window?.close()
        }
        fresh = true
        open(page: page)
        guard let window, let screen = (NSApp.mainWindow?.screen ?? NSScreen.main)?.visibleFrame else { return }
        window.setFrame(NSRect(x: screen.maxX - 460, y: screen.minY + 20, width: 440, height: 560), display: true)
        window.level = .floating
        window.orderFrontRegardless()
    }

    /// Something is needed from the user after all (signing in): the window comes to the middle at full size.
    private func grow() {
        guard fresh, let window else { return }
        fresh = false
        window.level = .normal
        window.setContentSize(NSSize(width: 760, height: 860))
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        later = true
    }
    /// It started as a look for new posts, so that is what it goes on with once signed in.
    private var later = false

    func show(page: String? = nil) {
        if fresh { window?.close() }
        if window == nil { open(page: page) }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func open(page: String?) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = page == nil ? Self.data : .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        // Our script lives in its own world: the page can neither see it nor call its handler.
        configuration.userContentController.add(self, contentWorld: .defaultClient, name: "markx")
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        web.uiDelegate = self
        self.web = web
        stage = .browsing
        // X moves between its pages without loading them, so the address is watched, not the loads.
        watching = web.observe(\.url, options: [.initial, .new]) { [weak self] web, _ in
            MainActor.assumeIsolated { self?.moved(to: web.url) }
        }
        if let page { web.loadHTMLString(page, baseURL: Self.home.appending(path: "123")) } else { web.load(URLRequest(url: Self.home)) }

        look(standIn: page != nil)

        let fresh = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 860),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        fresh.title = "X yer işaretleri"
        fresh.isReleasedWhenClosed = false
        fresh.contentView = NSHostingView(rootView: XBookmarksView(model: self).preferredColorScheme(.dark))
        fresh.appearance = NSAppearance(named: .darkAqua)
        fresh.delegate = self
        fresh.center()
        window = fresh
    }

    /// Once a second while the window is open: is there anything on the page, is someone signed in.
    private func look(standIn: Bool) {
        blank = true
        slow = false
        pulse?.cancel()
        pulse = Task { [weak self] in
            var empty = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, let web = self.web, !Task.isCancelled else { return }
                let cookies = await web.configuration.websiteDataStore.httpCookieStore.allCookies()
                let session = standIn || cookies.contains { $0.name == "auth_token" && $0.domain.hasSuffix("x.com") }
                if session != self.signedIn { self.signedIn = session }
                let seen = try? await web.evaluateJavaScript(Self.look) as? [String: Any]
                let nothing = seen?["drawn"] as? Bool != true
                let marked = (seen?["marked"] as? Int ?? 0) > 0
                    || (web.url?.path.hasPrefix("/i/bookmarks") == true && (seen?["posts"] as? Int ?? 0) > 0)
                if marked != self.onBookmarks { self.onBookmarks = marked }
                if self.fresh || self.later {
                    if self.ready, self.stage == .browsing { self.later = false; self.collect(onlyNew: true) }
                    else if self.fresh, !nothing, !session { self.grow() }
                }
                if CommandLine.arguments.contains("--x-probe") {
                    if self.ready, self.stage == .browsing { self.collect(); DispatchQueue.main.asyncAfter(deadline: .now() + 30) { self.stop() } }
                    print("probe", web.url?.path ?? "-", seen ?? [:], "session", session)
                    fflush(stdout)
                }
                empty = nothing ? empty + 1 : 0
                if nothing != self.blank { self.blank = nothing }
                if (empty > 40) != self.slow { self.slow = empty > 40 }
            }
        }
    }

    /// What is on the page, in numbers. A post's bookmark button is the last of its on/off buttons
    /// (after repost and like); that holds in every language, and X's own labels for it have come and gone.
    private static let look = """
    ({ drawn: (document.body?.innerText || '').trim().length > 0,
       posts: document.querySelectorAll('article').length,
       marked: [...document.querySelectorAll('article')].filter((post) => post.querySelector('[data-testid="removeBookmark"]')
         || [...post.querySelectorAll('button[aria-pressed]')].at(-1)?.getAttribute('aria-pressed') === 'true').length })
    """

    func reload() { web?.load(URLRequest(url: Self.home)) }

    var ready: Bool { onBookmarks && signedIn && !blank }

    private func moved(to url: URL?) {
        guard let url else { return }
        let onX = ["x.com", "www.x.com", "twitter.com"].contains(url.host ?? "")
        // Signing in ends on the home timeline; this window is for the bookmarks.
        if onX, url.path == "/home" { web?.load(URLRequest(url: Self.home)) }
    }

    /// The posts that were had before this reading; nil when everything is wanted.
    private var had: Set<String>?

    func collect(onlyNew: Bool = false) {
        guard ready, let web, let file = Bundle.main.url(forResource: "x-bookmarks", withExtension: "js"),
              var script = try? String(contentsOf: file, encoding: .utf8) else { return }
        had = onlyNew ? LibraryStore.shared.knownPosts() : nil
        // (Digits only, so it can be written into the script as it is.)
        if let had { script = "window.__markxKnown = [" + had.map { "\"\($0)\"" }.joined(separator: ",") + "];\n" + script }
        stage = .collecting(0, waiting: false)
        // X draws nothing in a window that is covered. While the list is read this one stays above the
        // others, so you can get on with something else beside it.
        window?.level = .floating
        web.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
            if case .failure(let error) = result {
                NSLog("MarkX X bookmarks: %@", "\(error)")
                self?.stage = .empty
                self?.window?.level = .normal
            }
        }
    }

    /// Enough: what has been read so far is handed over.
    func stop() {
        web?.evaluateJavaScript("if (window.__markxCollecting) window.__markxCollecting.stop = true", in: nil, in: .defaultClient, completionHandler: nil)
    }

    func signOut() {
        Self.data.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { [weak self] in
            self?.web?.load(URLRequest(url: Self.home))
        }
    }

    private func finished(_ body: [String: Any]) {
        window?.level = fresh ? .floating : .normal
        let pins = (body["items"] as? [[String: Any]] ?? []).compactMap(Pin.init(entry:))
        if CommandLine.arguments.contains("--x-probe") {
            // Numbers only: this runs on a real account.
            let posts = Dictionary(grouping: pins) { $0.page }.values.compactMap(\.first)
            print("read", body["count"] ?? 0, "posts", posts.count, "records", pins.count,
                  "text", posts.filter { $0.note.contains("\n\n") }.count, "pictures", pins.filter { $0.image != nil }.count,
                  "name", posts.filter { !$0.note.hasSuffix("(@)") && $0.note.contains(" (@") }.count)
            fflush(stdout)
            stage = .browsing
            return
        }
        if had != nil, pins.isEmpty, (body["count"] as? Int ?? 0) > 0 {
            stage = .saved(added: 0, known: 0)
            folder = LibraryStore.shared.xFolder?.id
            leave()
            return
        }
        guard !pins.isEmpty else { stage = .empty; return }
        let title = (body["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? LibraryStore.xFolderName
        let outcome = LibraryStore.shared.importPosts(pins, into: title, onlyNew: had != nil)
        folder = outcome.folder
        stage = .saved(added: outcome.added, known: outcome.known)
        leave()
        // Minutes may have gone by in another app: say it is done.
        if !fresh { NSApp.requestUserAttention(.informationalRequest) }
    }

    /// The small window has said its piece.
    private func leave() {
        guard fresh else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { if let self, self.fresh, case .saved = self.stage { self.window?.close() } }
        }
        goodbye = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    /// Whether it was only looking for new posts.
    var onlyNew: Bool { had != nil }

    var nothingNew: Bool { if case .saved(0, _) = stage { return true } else { return false } }

    func undo() { stage = .undone(LibraryStore.shared.undoImport()) }

    /// The library, on the folder they went into.
    func reveal() {
        window?.close()
        AppActions.showLibrary()
        LibraryStore.shared.query = ""
        LibraryStore.shared.filter = nil
        LibraryStore.shared.folderFilter = folder
    }
}

extension XBookmarks: WKScriptMessageHandler, WKUIDelegate, NSWindowDelegate {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if body["done"] != nil { return finished(body) }
        guard case .collecting = stage else { return }
        stage = .collecting(body["count"] as? Int ?? 0, waiting: body["hidden"] as? Bool ?? false)
    }

    /// Signing in with Google or Apple happens in a window the page opens.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let child = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 640), configuration: configuration)
        child.customUserAgent = webView.customUserAgent
        child.uiDelegate = self
        let fresh = NSWindow(contentRect: child.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        fresh.title = "Giriş yap"
        fresh.isReleasedWhenClosed = false
        fresh.contentView = child
        fresh.center()
        fresh.makeKeyAndOrderFront(nil)
        popup?.close()
        popup = fresh
        return child
    }

    func webViewDidClose(_ webView: WKWebView) {
        popup?.close()
        popup = nil
    }

    func windowWillClose(_ notification: Notification) {
        popup?.close()
        popup = nil
        watching = nil
        pulse?.cancel()
        pulse = nil
        web?.stopLoading()
        web?.configuration.userContentController.removeAllScriptMessageHandlers()
        web = nil
        window = nil
        onBookmarks = false
        goodbye?.cancel()
        goodbye = nil
        (fresh, later) = (false, false)
    }
}

private struct XBookmarksView: View {
    @ObservedObject var model: XBookmarks

    var body: some View {
        VStack(spacing: 0) {
            if let web = model.web { WebPane(web: web) }
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if case .collecting = model.stage {
                    ProgressView().controlSize(.small)
                    Button("Durdur ve al") { model.stop() }
                } else if case .saved(let added, _) = model.stage {
                    if added > 0 { Button("Geri Al") { model.undo() } }
                    Button("Kitaplıkta Göster") { model.reveal() }.keyboardShortcut(.defaultAction)
                } else {
                    if model.blank { ProgressView().controlSize(.small) }
                    if model.slow { Button("Yenile") { model.reload() } }
                    if model.signedIn, !model.fresh {
                        Button("X'ten Çık") { model.signOut() }
                            .help("Bu penceredeki X oturumunu kapatır. Tarayıcındaki oturuma dokunmaz.")
                    }
                    if !model.fresh {
                        Button("Yer İşaretlerini Al") { model.collect() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(!model.ready)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(minWidth: model.fresh ? 420 : 620, minHeight: 480)
    }

    private var headline: String {
        switch model.stage {
        case .collecting(let count, _): "\(count) gönderi okundu"
        case .empty: "Burada yer işareti bulunamadı"
        case .saved(let added, _): added == 0 ? (model.onlyNew ? "Yeni gönderi yok" : "Hepsi sende zaten var") : "\(added) kayıt kitaplığına eklendi"
        case .undone(let count): "\(count) kayıt geri alındı"
        case .browsing: model.blank ? "X yükleniyor…" : model.ready ? "Hazır" : model.signedIn ? "Yer İşaretleri sayfasını aç" : "X hesabınla giriş yap"
        }
    }

    private var detail: String {
        switch model.stage {
        case .collecting(_, let waiting): waiting ? "Devam etmesi için bu pencere görünür olmalı." : model.onlyNew ? "Yenilere bakılıyor; bitince kendiliğinden kapanır." : "Liste sonuna kadar okunuyor. Başka işine bakabilirsin; pencereyi kapatma."
        case .empty: "Sayfa yüklendiyse yeniden dene."
        case .saved(_, let known): model.onlyNew && known == 0 && model.nothingNew ? "Son aldığından beri eklediğin bir şey yok." : (known > 0 && !model.onlyNew ? "\(known) tanesi zaten vardı. " : "") + "Görseller arka planda iniyor."
        case .undone: "Kitaplığın önceki halinde."
        case .browsing where model.blank: model.slow ? "Beklenenden uzun sürdü; bağlantını kontrol edip yenileyebilirsin." : "İlk açılış yarım dakikayı bulabilir."
        case .browsing: model.ready ? "Yalnızca bir klasörü almak istersen önce onu aç."
            : model.signedIn ? "Yer işaretli gönderiler görününce düğme açılır."
            : "Giriş X'in kendi sayfasında yapılır; MarkX şifreni görmez. Oturum yalnızca bu Mac'te kalır."
        }
    }
}

private struct WebPane: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
