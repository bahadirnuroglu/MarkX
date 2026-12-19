import AppKit
import SwiftUI

/// The menu-bar panel. One job per row, in the order people need them:
/// find something (type, Return), save something (three ways), reopen what was just saved.
struct MenuPanel: View {
    @EnvironmentObject private var store: LibraryStore
    @ObservedObject private var shortcuts = Shortcuts.shared
    @Environment(\.openWindow) private var openWindow
    @State private var query = ""
    @State private var results: [Item] = []
    @State private var clipboard: Capture?
    @State private var copiedID: Item.ID?
    @FocusState private var searching: Bool

    private var searchingNow: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            search
            if searchingNow {
                list(title: results.isEmpty ? "Sonuç yok" : "\(results.count) sonuç", items: results)
            } else {
                capture
                list(title: "Son eklenenler", items: results)
            }
            footer
        }
        .padding(14)
        .frame(width: 380)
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
                .onSubmit { if let first = results.first, searchingNow { open(first) } }
            if searchingNow {
                Text("↵ aç").font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary)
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
            ForEach(items) { item in
                PanelRow(item: item, copied: copiedID == item.id, onOpen: { open(item) }, onCopy: { copy(item) })
            }
        }
    }

    // MARK: Save

    private var capture: some View {
        HStack(spacing: 8) {
            CaptureTile(symbol: "square.and.pencil", title: "Yaz ya da bırak", shortcut: "\(shortcuts.display(.bar)) · link, not, görsel") {
                close()
                GlobalBar.shared.show()
            }
            // Drag an image, file or link onto the panel: it opens the bar with it queued.
            .background(WindowDrop { capture in
                close()
                GlobalBar.shared.show(adding: capture)
            })
            CaptureTile(symbol: "doc.on.clipboard", title: "Panodakini kaydet", shortcut: clipboardTitle, dimmed: clipboard == nil) {
                close()
                GlobalBar.shared.show(adding: Capture.fromPasteboard())
            }
            CaptureTile(symbol: "camera.viewfinder", title: "Ekrandan bölge al", shortcut: shortcuts.display(.screenshot)) {
                close()
                Screenshot.capture()
            }
        }
    }

    /// Says what would be saved, so nobody has to guess what is on the clipboard.
    private var clipboardTitle: String {
        switch clipboard {
        case .url(let url, _): return (url.host ?? "link") + " · \(shortcuts.display(.clipboard))"
        case .image, .remoteImage: return "görsel · \(shortcuts.display(.clipboard))"
        case .files(let urls): return urls.count > 1 ? "\(urls.count) dosya · \(shortcuts.display(.clipboard))" : "dosya · \(shortcuts.display(.clipboard))"
        case .text: return "yazı · \(shortcuts.display(.clipboard))"
        case .collection(let pins, _): return "\(pins.count) görsel · \(shortcuts.display(.clipboard))"
        case nil: return "pano boş · \(shortcuts.display(.clipboard))"
        }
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
                Button("Kısayollar…") { close(); ShortcutsWindow.show() }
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
        clipboard = Capture.fromPasteboard()
        refresh()
        searching = true
    }

    private func refresh() {
        results = store.search(query, limit: searchingNow ? 7 : 5)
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
    let onOpen: () -> Void
    let onCopy: () -> Void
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
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(hover ? 0.09 : 0)))
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .onHover { hover = $0 }
        .animation(Motion.hover, value: hover)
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
        var parts = [item.kind.singular]
        if let host = item.host { parts.append(host) }
        if !item.keywords.isEmpty, !item.title.isEmpty { parts.append(Keywords.join(item.keywords)) }
        return parts.joined(separator: " · ")
    }
}

private struct CaptureTile: View {
    let symbol: String
    let title: String
    let shortcut: String
    var dimmed = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(shortcut).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(hover ? 0.13 : 0.07)))
            .contentShape(Rectangle())
            .opacity(dimmed ? 0.45 : 1)
        }
        .buttonStyle(.pressable)
        .disabled(dimmed)
        .onHover { hover = $0 }
        .animation(Motion.hover, value: hover)
    }
}
