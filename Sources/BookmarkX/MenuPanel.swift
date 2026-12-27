import AppKit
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
    @State private var clipboard: Capture?
    @State private var copiedID: Item.ID?
    /// The row the arrow keys are on.
    @State private var cursor = 0
    /// Things sitting in the floating bar without a keyword yet: they are saved nowhere until they get one.
    @State private var waiting = 0
    @FocusState private var searching: Bool

    private var searchingNow: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            search
            if searchingNow {
                list(title: results.isEmpty ? "Sonuç yok" : "\(results.count) sonuç", items: results)
            } else {
                if waiting > 0 { waitingRow }
                if let clipboard, !alreadySaved(clipboard) { clipboardRow(clipboard) }
                list(title: "Son eklenenler", items: results)
            }
            footer
        }
        .padding(14)
        .frame(width: 380)
        // Drag an image, file or link onto the panel: it opens the bar with it queued.
        .background(WindowDrop { capture in
            close()
            GlobalBar.shared.show(adding: capture)
        })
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
                .font(.system(size: 15))
                .focused($searching)
                .onSubmit { if results.indices.contains(cursor) { open(results[cursor]) } }
                .onKeyPress(.downArrow) { cursor = min(results.count - 1, cursor + 1); return .handled }
                .onKeyPress(.upArrow) { cursor = max(0, cursor - 1); return .handled }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.command), results.indices.contains(cursor) else { return .ignored }
                    copy(results[cursor])
                    return .handled
                }
            if !results.isEmpty {
                Text("↵ aç  ⌘↵ kopyala").font(.system(size: 10, weight: .medium)).foregroundStyle(.tertiary).fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
    }

    private func list(title: String, items: [Item]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .bold))
                .kerning(0.6)
                .foregroundStyle(.tertiary)
                .padding(.leading, 4)
                .padding(.bottom, 2)
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                PanelRow(item: item, copied: copiedID == item.id, current: index == cursor,
                         onOpen: { open(item) }, onCopy: { copy(item) }, onHover: { cursor = index })
            }
        }
    }

    // MARK: Save

    private var waitingRow: some View {
        Button {
            close()
            GlobalBar.shared.show()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "hourglass").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(red: 1, green: 0.78, blue: 0.35))
                    .frame(width: 44)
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
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(red: 1, green: 0.78, blue: 0.35).opacity(0.10)))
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
                Image(systemName: "doc.on.clipboard").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: 44)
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
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.07)))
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
                    .frame(height: 30)
                    .background(Capsule().fill(Color.white))
            }
            .buttonStyle(.plain)
            Text("\(store.total) kayıt").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Menu {
                Button("Yeni Kayıt (\(shortcuts.display(.bar)))") { close(); GlobalBar.shared.show() }
                Button("Ekrandan Bölge Al (\(shortcuts.display(.screenshot)))") { close(); Screenshot.capture() }
                Button("X'ten Yenileri Getir") { close(); XBookmarks.shared.fetchNew() }
                Divider()
                Button("Ayarlar…") { close(); ShortcutsWindow.show() }
                Button("Tarayıcı Eklentisini Kur…") { close(); ExtensionHelp.install() }
                Button("Kelimeleri Düzenle…") { close(); KeywordsWindow.show() }
                Divider()
                Button("Paylaşılan Klasörü Aç…") { close(); Backup.openSharedWithPanel() }
                Button("Kütüphaneyi Yedekle…") { close(); Backup.exportWithPanel() }
                Button("Yedekten İçe Aktar…") { close(); Backup.importWithPanel() }
                Button("Tarayıcı Yer İmlerini İçe Aktar…") { showLibrary(); store.showImport = true }
                Divider()
                Button("MarkX'ten Çık") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    // MARK: Behaviour

    private func prepare() {
        query = ""
        waiting = GlobalBar.shared.model.pending.count
        clipboard = Capture.fromPasteboard()
        refresh()
        searching = true
    }

    private func refresh() {
        results = store.search(query, limit: 7)
        cursor = 0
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
        func button(in view: NSView?) -> NSStatusBarButton? {
            guard let view else { return nil }
            if let found = view as? NSStatusBarButton { return found }
            for sub in view.subviews { if let found = button(in: sub) { return found } }
            return nil
        }
        for window in NSApp.windows where window !== panel {
            if let item = button(in: window.contentView) {
                item.performClick(nil)
                return
            }
        }
        panel.close()
    }
}

private struct PanelRow: View {
    let item: Item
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
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(current ? 0.1 : 0)))
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .onHover { hover = $0; if $0 { onHover() } }
        .animation(Motion.hover, value: hover)
        .animation(Motion.hover, value: current)
    }

    @ViewBuilder
    private var thumb: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        if let image = ThumbCache.shared.image(named: item.thumbName) {
            Color.white.overlay(Image(nsImage: image).resizable().scaledToFill())
                .frame(width: 44, height: 36).clipShape(shape)
        } else {
            shape.fill(Color.white.opacity(0.08)).frame(width: 44, height: 36)
                .overlay(Image(systemName: item.kind.symbol).font(.system(size: 13)).foregroundStyle(.secondary))
        }
    }

    private var meta: String {
        // The thumbnail already says what kind of thing it is; the line says where from and how it is found.
        var parts: [String] = []
        if let host = item.host { parts.append(host) } else { parts.append(item.kind.singular) }
        if !item.keywords.isEmpty, !item.title.isEmpty { parts.append(Keywords.join(item.keywords)) }
        return parts.joined(separator: " · ")
    }
}
