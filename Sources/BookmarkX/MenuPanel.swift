import AppKit
import ImageIO
import SwiftUI

/// The menu-bar panel: find something without opening the library. Type, move with the arrows,
/// Return opens, ⌘Return copies. Saving has its own shortcuts, so here it is one quiet row that
/// only appears when the clipboard holds something worth keeping.
struct MenuPanel: View {
    @EnvironmentObject private var store: LibraryStore
    @ObservedObject private var shortcuts = Shortcuts.shared
    @Environment(\.openWindow) private var openWindow
    @State private var query = ""
    @State private var results: [Item] = []
    /// How many more came from the same page as a row or tile (a post with four pictures is one of them).
    @State private var more: [Item.ID: Int] = [:]
    @State private var clipboard: Capture?
    /// The copied picture itself, small.
    @State private var clipboardPicture: NSImage?
    @State private var copiedID: Item.ID?
    /// The row the arrow keys are on.
    @State private var cursor = 0
    /// Things sitting in the floating bar without a keyword yet: they are saved nowhere until they get one.
    @State private var waiting = 0
    /// Something is being dragged over the panel.
    @State private var dropping = false
    @FocusState private var searching: Bool

    private var searchingNow: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            search
            if searchingNow {
                list
            } else {
                if waiting > 0 { waitingRow }
                if let clipboard, !alreadySaved(clipboard) { clipboardRow(clipboard) }
                if !results.isEmpty { recent }
            }
            footer
        }
        .padding(Self.inset)
        .frame(width: 392)
        .overlay { if dropping { dropHint } }
        .animation(Motion.hover, value: dropping)
        // Drag an image, file or link onto the panel: it opens the bar with it queued.
        .background(WindowDrop(onHover: { dropping = $0 }) { capture in
            dropping = false
            close()
            GlobalBar.shared.show(adding: capture)
        })
        // One pane of dark glass, drawn by us: macOS would put a square-ish one in the Mac's own theme behind it.
        .background(PanelGlass(radius: Self.radius).ignoresSafeArea())
        .background(BareWindow())
        .preferredColorScheme(.dark)
        .onAppear(perform: prepare)
        // The panel's view is created once and reused, so start fresh every time it is shown.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if (note.object as? NSWindow)?.className.contains("MenuBarExtraWindow") == true { prepare() }
        }
        .onChange(of: query) { _, _ in refresh() }
        .onChange(of: store.total) { _, _ in refresh() }
    }

    // MARK: Find

    private var search: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
            TextField("Kütüphanende ara", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($searching)
                .onSubmit { if results.indices.contains(cursor) { open(results[cursor]) } }
                .onKeyPress(.downArrow) { move(searchingNow ? 1 : Self.columns); return .handled }
                .onKeyPress(.upArrow) { move(searchingNow ? -1 : -Self.columns); return .handled }
                // Sideways through the pictures; while there is text, the arrows belong to the text.
                .onKeyPress(.rightArrow) { guard query.isEmpty else { return .ignored }; move(1); return .handled }
                .onKeyPress(.leftArrow) { guard query.isEmpty else { return .ignored }; move(-1); return .handled }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.command), results.indices.contains(cursor) else { return .ignored }
                    copy(results[cursor])
                    return .handled
                }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Aramayı temizle")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(Capsule().fill(Color.white.opacity(0.09)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08)))
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                heading(results.isEmpty ? "Sonuç yok" : "Sonuçlar")
                Spacer()
                if !results.isEmpty { Text("↵ aç   ⌘↵ kopyala").font(.system(size: 11)).foregroundStyle(.tertiary) }
            }
            .padding(.horizontal, 6).padding(.bottom, 4)
            ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                PanelRow(item: item, more: more[item.id] ?? 0, copied: copiedID == item.id, current: index == cursor,
                         onOpen: { open(item) }, onCopy: { copy(item) }, onHover: { cursor = index })
            }
        }
    }

    private static let columns = 3
    /// Corners sit inside one another: what stands `inset` in from the edge is rounder by that much less.
    private static let radius: CGFloat = 30
    private static let inset: CGFloat = 12
    static let inner = RoundedRectangle(cornerRadius: 18, style: .continuous)

    private var dropHint: some View {
        VStack(spacing: 8) {
            Image(systemName: "arrow.down").font(.system(size: 18, weight: .semibold))
            Text("Bırak, kaydedelim").font(.system(size: 14, weight: .semibold))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: Self.radius, style: .continuous).fill(Color.black.opacity(0.78)))
        .overlay(RoundedRectangle(cornerRadius: Self.radius - 6, style: .continuous)
            .strokeBorder(Color.white.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])).padding(6))
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    /// What was kept last, as pictures: that is how it is recognised. The name of the one under the
    /// pointer (or the arrows) stands below, once, instead of under every one.
    private var recent: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Son eklenenler").padding(.horizontal, 6)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: Self.columns), spacing: 8) {
                ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                    PanelTile(item: item, more: more[item.id] ?? 0, copied: copiedID == item.id, current: index == cursor,
                              onOpen: { open(item) }, onCopy: { copy(item) }, onHover: { cursor = index })
                }
            }
            if results.indices.contains(cursor) {
                HStack(spacing: 6) {
                    Text(results[cursor].displayTitle).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                    Text(results[cursor].host ?? results[cursor].kind.singular).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 6)
            }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
    }

    private func move(_ by: Int) {
        let next = cursor + by
        if results.indices.contains(next) { cursor = next }
    }

    // MARK: Save

    private var waitingRow: some View {
        Button {
            close()
            GlobalBar.shared.show()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "hourglass").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(red: 1, green: 0.78, blue: 0.35))
                    .frame(width: 48, height: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(waiting == 1 ? "Çubukta bir şey bekliyor" : "Çubukta \(waiting) şey bekliyor").font(.system(size: 13, weight: .semibold))
                    Text("Kelime yazıp Enter'a basana kadar kaydedilmez").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("Aç").font(.system(size: 11, weight: .semibold)).padding(.horizontal, 10).frame(height: 22)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
            }
            .padding(6)
            .padding(.trailing, 4)
            .background(MenuPanel.inner.fill(Color(red: 1, green: 0.78, blue: 0.35).opacity(0.10)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }

    /// Only there when the clipboard has something not saved yet: one click (or the shortcut) keeps it.
    private func clipboardRow(_ capture: Capture) -> some View {
        Button {
            close()
            GlobalBar.shared.show(adding: capture)
        } label: {
            HStack(spacing: 10) {
                if case .image = capture, let clipboardPicture {
                    Image(nsImage: clipboardPicture).resizable().scaledToFill()
                        .frame(width: 48, height: 40).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    Image(systemName: "doc.on.clipboard").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                        .frame(width: 48, height: 40)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Panodakini kaydet").font(.system(size: 13, weight: .semibold))
                    Text(clipboardSummary(capture)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Text(shortcuts.display(.clipboard))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
            }
            .padding(6)
            .padding(.trailing, 4)
            .background(MenuPanel.inner.fill(Color.white.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .hoverLift(scale: 1.01)
    }

    /// Says what would be saved, so nobody has to guess what is on the clipboard.
    private func clipboardSummary(_ capture: Capture) -> String {
        switch capture {
        case .url(let url, _): return url.absoluteString.replacingOccurrences(of: "https://", with: "")
        case .image, .remoteImage: return "Görsel"
        case .files(let urls): return urls.count > 1 ? "\(urls.count) dosya" : (urls.first?.lastPathComponent ?? "Dosya")
        case .text(let text): return text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Metin"
        case .collection(let pins, _): return pins.contains { !$0.note.isEmpty } ? "\(pins.count) kayıt" : "\(pins.count) görsel"
        }
    }

    private func alreadySaved(_ capture: Capture) -> Bool {
        if case .url(let url, _) = capture { return store.existingLink(url) != nil }
        return false
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                showLibrary()
            } label: {
                Text("Kütüphaneyi aç")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Capsule().fill(Color.white))
            }
            .buttonStyle(.plain)
            Text("\(store.total) kayıt").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button { close(); ShortcutsWindow.show() } label: {
                Image(systemName: "gearshape").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: 34, height: 34).background(Circle().fill(Color.white.opacity(0.08))).contentShape(Circle())
            }
            .buttonStyle(.pressable).help("Ayarlar").accessibilityLabel("Ayarlar")
            Menu {
                Button("Yeni Kayıt (\(shortcuts.display(.bar)))") { close(); GlobalBar.shared.show() }
                Button("Ekrandan Bölge Al (\(shortcuts.display(.screenshot)))") { close(); Screenshot.capture() }
                Button("X'ten Yenileri Getir") { close(); XBookmarks.shared.fetchNew() }
                Divider()
                Button("SaveX Rehberi") { close(); GuideWindow.show() }
                Button("Kelimeleri Düzenle…") { close(); KeywordsWindow.show() }
                Divider()
                Button("Paylaşılan Klasörü Aç…") { close(); Backup.openSharedWithPanel() }
                Button("Kütüphaneyi Yedekle…") { close(); Backup.exportWithPanel() }
                Button("Yedekten İçe Aktar…") { close(); Backup.importWithPanel() }
                Button("Tarayıcı Yer İmlerini İçe Aktar…") { showLibrary(); store.showImport = true }
                Divider()
                Button("SaveX'ten Çık") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                    .contentShape(Circle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    // MARK: Behaviour

    private func prepare() {
        query = UserDefaults.standard.string(forKey: "panel-search") ?? "" // -panel-search <words>, to check it
        waiting = GlobalBar.shared.model.pending.count
        clipboard = Capture.fromPasteboard()
        clipboardPicture = nil
        if case .image(let data) = clipboard, let source = CGImageSourceCreateWithData(data as CFData, nil),
           let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 160] as CFDictionary) {
            clipboardPicture = NSImage(cgImage: small, size: .zero)
        }
        refresh()
        searching = true
    }

    private func refresh() {
        // More than are shown, so that the pictures of one post don't fill the panel.
        var kept: [Item] = [], first: [String: Item.ID] = [:], extra: [Item.ID: Int] = [:]
        for item in store.search(query, limit: 60) {
            let page = Self.page(item)
            if let page, let id = first[page] { extra[id, default: 0] += 1; continue }
            guard kept.count < 6 else { continue }
            if let page { first[page] = item.id }
            kept.append(item)
        }
        (results, more) = (kept, extra)
        cursor = 0
    }

    /// The page something came from; "…/status/12/photo/3" is still the post.
    private static func page(_ item: Item) -> String? {
        item.url?.replacingOccurrences(of: #"/(photo|video)/\d+/?$"#, with: "", options: .regularExpression)
    }

    /// Links go straight to the browser; everything else opens in the library viewer.
    private func open(_ item: Item) {
        close()
        if item.kind == .link, let link = item.url.flatMap(URL.init(string:)) {
            NSWorkspace.shared.open(link)
        } else {
            showLibrary()
            store.openRequest = item.id
        }
    }

    private func copy(_ item: Item) {
        if let file = store.fileURL(item) {
            ItemActions.copy(file: file, asImage: item.kind == .image)
        } else {
            ItemActions.copy(string: item.url ?? item.note)
        }
        copiedID = item.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if copiedID == item.id { copiedID = nil } }
    }

    private func showLibrary() {
        close()
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Closes the panel the way a click on the menu-bar icon would. Closing the window
    /// directly leaves the icon thinking it is still open, and the next click does nothing.
    private func close() {
        guard let panel = NSApp.windows.first(where: { $0.className.contains("MenuBarExtraWindow") }), panel.isVisible else { return }
        if !Self.clickIcon(besides: panel) { panel.close() }
    }

    /// Presses the menu-bar icon.
    @discardableResult
    static func clickIcon(besides panel: NSWindow? = nil) -> Bool {
        func button(in view: NSView?) -> NSStatusBarButton? {
            guard let view else { return nil }
            if let found = view as? NSStatusBarButton { return found }
            for sub in view.subviews { if let found = button(in: sub) { return found } }
            return nil
        }
        for window in NSApp.windows where window !== panel {
            if let item = button(in: window.contentView) {
                item.performClick(nil)
                return true
            }
        }
        return false
    }
}

/// Dark Liquid Glass (a dark material before macOS 26), dark enough to read on over a white page.
private struct PanelGlass: View {
    let radius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(macOS 26.0, *) {
            Color.clear.glassEffect(.regular.tint(.black.opacity(0.5)), in: shape)
        } else {
            shape.fill(.ultraThinMaterial).overlay(shape.fill(Color.black.opacity(0.5))).overlay(shape.strokeBorder(Color.white.opacity(0.14)))
        }
    }
}

/// Takes away what macOS draws for a menu-bar window (its own background, in the Mac's theme and with small
/// corners), so that only ours is seen.
private struct BareWindow: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            strip()
            DispatchQueue.main.async { [weak self] in self?.strip() }
        }

        override func layout() { super.layout(); strip() }

        func strip() {
            guard let window, window.className.contains("MenuBarExtraWindow") else { return }
            window.appearance = NSAppearance(named: .darkAqua)
            window.isOpaque = false
            window.backgroundColor = .clear
            guard let content = window.contentView, let frame = content.superview else { return }
            for view in frame.subviews where view !== content && !(view is DropCatcher) { view.isHidden = true }
            // This view is the backmost of ours, so whatever stands before it is macOS's own background.
            for view in content.subviews {
                if isDescendant(of: view) { break }
                view.isHidden = true
            }
            for view in [frame, content] {
                view.layer?.cornerRadius = 0
                view.layer?.masksToBounds = false
                view.layer?.backgroundColor = nil
            }
            // Its shadow keeps the small corners of macOS's own shape; the glass has an edge of its own.
            window.hasShadow = false
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { DispatchQueue.main.async { view.strip() } }
}

/// One of the last things kept, as its picture.
private struct PanelTile: View {
    let item: Item
    let more: Int
    let copied: Bool
    let current: Bool
    let onOpen: () -> Void
    let onCopy: () -> Void
    let onHover: () -> Void
    @State private var hover = false

    var body: some View {
        let shape = MenuPanel.inner
        Color.white.opacity(0.07)
                .overlay {
                    if let image = ThumbCache.shared.image(named: item.thumbName) {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        VStack(spacing: 6) {
                            Image(systemName: item.kind.symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
                            Text(item.displayTitle).font(.system(size: 10, weight: .medium)).lineLimit(2).multilineTextAlignment(.center)
                        }
                        .padding(8)
                    }
                }
                .frame(height: 92)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.white.opacity(current ? 0.95 : 0.08), lineWidth: current ? 2 : 1))
                .contentShape(shape)
                .onTapGesture(perform: onOpen)
                // Straight into Figma, a chat, a folder.
                .onDrag { ItemActions.dragProvider(for: item) }
        .overlay(alignment: .bottomLeading) {
            if copied { badge("Kopyalandı") } else if more > 0 { badge("+\(more)") }
        }
        .overlay(alignment: .topTrailing) {
            if hover, !copied {
                Button(action: onCopy) {
                    Image(systemName: "doc.on.doc").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24).background(Circle().fill(Color.black.opacity(0.65)))
                }
                .buttonStyle(.pressable)
                .help(item.kind == .link ? "Linki kopyala" : "Kopyala")
                .padding(6)
                .transition(.opacity)
            }
        }
        .onHover { hover = $0; if $0 { onHover() } }
        .animation(Motion.hover, value: hover)
        .animation(Motion.hover, value: current)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.displayTitle)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onOpen)
    }

    private func badge(_ text: String) -> some View {
        Text(text).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 7).frame(height: 18).background(Capsule().fill(Color.black.opacity(0.65))).padding(6)
            .allowsHitTesting(false)
    }
}

private struct PanelRow: View {
    let item: Item
    var more = 0
    let copied: Bool
    var current = false
    let onOpen: () -> Void
    let onCopy: () -> Void
    var onHover: () -> Void = {}
    @State private var hover = false

    var body: some View {
        HStack(spacing: 11) {
            thumb
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(meta).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if copied {
                Text("Kopyalandı").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            } else if hover {
                Button(action: onCopy) {
                    Image(systemName: "doc.on.doc").font(.system(size: 11, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.pressable)
                .transition(.opacity.combined(with: .scale(scale: 0.7)))
                .help(item.kind == .link ? "Linki kopyala" : "Kopyala")
            }
        }
        .padding(6)
        .background(MenuPanel.inner.fill(Color.white.opacity(current ? 0.1 : 0)))
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .onDrag { ItemActions.dragProvider(for: item) }
        .onHover { hover = $0; if $0 { onHover() } }
        .animation(Motion.hover, value: hover)
        .animation(Motion.hover, value: current)
    }

    @ViewBuilder
    private var thumb: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        if let image = ThumbCache.shared.image(named: item.thumbName) {
            Color.white.overlay(Image(nsImage: image).resizable().scaledToFill())
                .frame(width: 48, height: 40).clipShape(shape)
        } else {
            shape.fill(Color.white.opacity(0.08)).frame(width: 48, height: 40)
                .overlay(Image(systemName: item.kind.symbol).font(.system(size: 13)).foregroundStyle(.secondary))
        }
    }

    private var meta: String {
        // The thumbnail already says what kind of thing it is; the line says where from and how it is found.
        var parts: [String] = []
        if let host = item.host { parts.append(host) } else { parts.append(item.kind.singular) }
        if more > 0 { parts.append("+\(more) görsel") }
        if !item.keywords.isEmpty, !item.title.isEmpty { parts.append(Keywords.join(item.keywords)) }
        return parts.joined(separator: " · ")
    }
}
