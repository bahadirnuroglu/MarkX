import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// State of the one bar everything goes through. The main window and the floating
/// shortcut bar each own one; both show it with `CommandBarView`.
@MainActor
final class BarModel: ObservableObject {
    struct Pending: Identifiable {
        let id = UUID()
        let capture: Capture
        /// A board brought in by its link: its pins go into a folder of this name.
        var folderName: String?
    }

    /// Keywords while something is waiting to be saved, otherwise the search text.
    @Published var text = ""
    /// Links, images and files waiting for keywords. Several links can queue up and share them.
    @Published var pending: [Pending] = []
    @Published var folderIDs: Set<String> = []
    @Published var flash: String?
    @Published var warning: String?
    @Published var shake = 0
    @Published var focusTick = 0
    /// Something is being dragged over the floating bar (set from AppKit, see DropCatcher).
    @Published var dropHover = false
    /// A pasted board or profile link is being read.
    @Published private(set) var fetching = false
    /// Keyword ideas read from each queued thing (site name, title, colours…), by queue entry.
    @Published private(set) var hints: [UUID: [String]] = [:]
    var isFocused = false
    /// The folders a save goes into when none is picked: the tab that is open in the main window, none in the floating bar.
    var homeFolders: Set<String> = []
    /// False while something covers the bar (the viewer), so paste and typing don't land here.
    @Published var enabled = true

    let floating: Bool
    /// Main window: run the search. Floating bar: nothing to search in.
    var onQuery: (String) -> Void = { _ in }
    /// Return with plain text and nothing queued.
    var onPlainReturn: (String) -> Void = { _ in }
    var onSaved: () -> Void = {}
    /// Return true if the escape was used up (e.g. the owner cleared a selection).
    var onEscape: () -> Bool = { false }

    private let store = LibraryStore.shared

    init(floating: Bool) { self.floating = floating }

    var adding: Bool { !pending.isEmpty }

    /// One link queued beside pictures or files is taken as where they came from. True when the
    /// user said otherwise: then the link is saved as a record of its own.
    @Published var linkIsSeparate = false

    /// The one link waiting beside pictures or files, if that is what is queued.
    var sourceCandidate: URL? {
        var links: [URL] = []
        var carriers = false
        for entry in pending {
            switch entry.capture {
            case .url(let url, _): links.append(url)
            case .image, .files: carriers = true
            default: break
            }
        }
        return carriers && links.count == 1 ? links[0] : nil
    }

    var sourceLink: URL? { linkIsSeparate ? nil : sourceCandidate }

    // MARK: Input

    /// Moves finished links out of the text and into the queue.
    /// While typing, the last word is left alone unless `includingLast` (Return was pressed).
    func absorbLinks(includingLast: Bool = false, loose: Bool = false) {
        let endsOpen = !(text.last?.isWhitespace ?? true)
        var tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return }
        let held = (endsOpen && !includingLast) ? tokens.removeLast() : nil
        var kept: [String] = []
        var found = false
        for token in tokens {
            if let url = TextFold.detectURL(token, typed: !loose) {
                queue(.url(url))
                found = true
            } else {
                kept.append(token)
            }
        }
        guard found else { return }
        if let held { kept.append(held) }
        text = kept.joined(separator: " ") + ((held == nil && !kept.isEmpty) ? " " : "")
    }

    func queue(_ capture: Capture) {
        // A shared folder dropped here is opened to look through, not saved as a file.
        if case .files(let urls) = capture, let package = urls.first(where: Backup.isPackage) {
            Backup.preview(package)
            let rest = urls.filter { !Backup.isPackage($0) }
            if !rest.isEmpty { queue(.files(rest)) }
            return
        }
        // A Pinterest board or profile link brings its pins, not one bookmark.
        if case .url(let url, _) = capture, let target = PinterestImport.target(for: url) {
            fetchBoards(target, link: url)
            return
        }
        if case .url(let url, _) = capture,
           pending.contains(where: { if case .url(let other, _) = $0.capture { return other == url }; return false }) {
            return
        }
        // A whole board or collection from the browser brings its name: that becomes its folder.
        var named: String?
        if case .collection(_, let source) = capture, !source.trimmingCharacters(in: .whitespaces).isEmpty { named = source }
        let entry = Pending(capture: capture, folderName: named)
        pending.append(entry)
        warning = nil
        // A Cosmos collection can't be read from its link (they are private to the signed-in browser):
        // say so instead of quietly keeping a bookmark.
        if case .url(let url, _) = capture, let host = url.host?.lowercased(), host == "cosmos.so" || host.hasSuffix(".cosmos.so"),
           url.path.split(separator: "/").count == 2 {
            warning = "Cosmos koleksiyonu linkten okunamaz. Sayfayı açıp görselleri buraya sürükle."
        }
        Task { [weak self] in
            let words = await ContentHints.words(for: capture)
            guard let self, self.pending.contains(where: { $0.id == entry.id }) else { return }
            self.hints[entry.id] = words
        }
    }

    private func fetchBoards(_ target: PinterestImport.Target, link: URL) {
        guard !fetching else { return }
        fetching = true
        warning = nil
        Task { [weak self] in
            let boards = await PinterestImport.fetch(target)
            guard let self else { return }
            self.fetching = false
            if boards.isEmpty {
                // Secret board, wrong address or no connection: keep the link itself so nothing is lost.
                self.pending.append(Pending(capture: .url(link)))
                self.warning = "Pinterest panosu okunamadı (gizli olabilir). Link olarak eklenecek."
                return
            }
            for board in boards where !self.pending.contains(where: { $0.folderName == board.name }) {
                self.pending.append(Pending(capture: .collection(board.pins, source: board.name), folderName: board.name))
            }
            self.focusTick += 1
        }
    }

    /// True when everything waiting is a board with its own folder: then no keyword has to be typed.
    var boardsOnly: Bool { !pending.isEmpty && pending.allSatisfy { $0.folderName != nil } }

    /// Ideas for everything in the queue, without repeats.
    var contentHints: [String] {
        var seen = Set<String>()
        return pending.flatMap { hints[$0.id] ?? [] }.filter { seen.insert(TextFold.fold($0)).inserted }
    }

    func remove(_ id: UUID) {
        pending.removeAll { $0.id == id }
    }

    /// ⌘V. Images and files are queued; text that contains links has them pulled out.
    /// Returns false when the paste should happen normally.
    func paste() -> Bool {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            queue(.files(urls))
            return true
        }
        if let png = pb.data(forType: .png) { queue(.image(png)); return true }
        if let tiff = pb.data(forType: .tiff),
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            queue(.image(png))
            return true
        }
        guard let string = pb.string(forType: .string) else { return false }
        let tokens = string.split(whereSeparator: \.isWhitespace).map(String.init)
        let links = tokens.compactMap { TextFold.detectURL($0) }
        guard !links.isEmpty else { return false }
        links.forEach { queue(.url($0)) }
        let rest = tokens.filter { TextFold.detectURL($0) == nil }.joined(separator: " ")
        if !rest.isEmpty { text += (text.isEmpty || text.hasSuffix(" ") ? "" : " ") + rest }
        return true
    }

    func sync() {
        let lastIsLink = text.split(whereSeparator: \.isWhitespace).last.map { TextFold.detectURL(String($0), typed: true) != nil } ?? false
        onQuery(adding || lastIsLink ? "" : text)
    }

    // MARK: Actions

    func submit() {
        // Return on a bare address ("stripe.com") with nothing else typed and nothing found means: save this link.
        let alone = !adding && text.split(whereSeparator: \.isWhitespace).count == 1 && (floating || store.items.isEmpty)
        absorbLinks(includingLast: true, loose: alone)
        guard adding else {
            let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !query.isEmpty { onPlainReturn(query) }
            return
        }
        let keywords = Keywords.parse(text)
        // A board's name is its keyword, so boards can be saved without typing anything.
        guard !keywords.isEmpty || boardsOnly else {
            // Every saved thing needs at least one word to be found by.
            warning = "Önce en az bir anahtar kelime yaz"
            shake += 1
            return
        }
        var ids: [Item.ID] = []
        var merged = 0
        var failed = 0
        let source = sourceLink
        for item in pending {
            if case .url(let url, let title) = item.capture {
                // Kept with the pictures it came with, not as a bookmark beside them.
                if url == source { continue }
                if let existing = store.existingLink(url) {
                    store.addLink(url, keywords: keywords)
                    ids.append(existing.id)
                    merged += 1
                } else {
                    store.add(.url(url, title: title), keywords: keywords)
                    ids += store.lastAddedIDs
                }
            } else if let name = item.folderName {
                let words = keywords.contains { TextFold.fold($0) == TextFold.fold(name) } ? keywords : keywords + [name]
                store.add(item.capture, keywords: words)
                ids += store.lastAddedIDs
                // A pin saved before (from another board, say) still belongs in this board's folder.
                if let folder = store.createFolder(name) {
                    store.setFolder(folder.id, contains: true, for: store.lastAddedIDs + store.lastKnownIDs)
                }
            } else {
                store.add(item.capture, keywords: keywords, source: source)
                ids += store.lastAddedIDs
                // The same image or file was already here: its words were added to that one.
                ids += store.lastKnownIDs
                merged += store.lastKnownIDs.count
                failed += store.lastFailed
            }
        }
        for folder in folderIDs { store.setFolder(folder, contains: true, for: ids) }
        let count = ids.count
        let bulk = pending.contains { if case .collection = $0.capture { return true }; return false }
        let posts = pending.contains { if case .collection(let pins, _) = $0.capture { return pins.contains { !$0.note.isEmpty } }; return false }
        if failed > 0, count == 0 {
            // Nothing went in: say so instead of pretending it was there already, and keep what was queued.
            warning = failed == 1 ? "Kaydedilemedi. Klasörler kaydedilmez; dosyanın okunabildiğini kontrol et."
                : "\(failed) öğe kaydedilemedi. Klasörler kaydedilmez; dosyaların okunabildiğini kontrol et."
            shake += 1
            return
        }
        let message = count == 0 ? "Bunların hepsi sende zaten var"
            : posts ? "\(count) kayıt eklendi, görseller arka planda iniyor"
            : bulk ? "\(count) görsel eklendi, arka planda iniyor"
            : count == 1
            ? (merged == 1 ? "Zaten vardı, kelimeler eklendi" : "Kaydedildi")
            : merged == count ? "Hepsi zaten vardı, kelimeler eklendi"
            : "\(count - merged) kayıt eklendi" + (merged > 0 ? " · \(merged) tanesi zaten vardı" : "")
        finish(failed > 0 ? message + " · \(failed) öğe kaydedilemedi" : message)
    }

    /// ⌘Return: the typed text itself becomes a note. Its own words make it findable.
    func saveNote() {
        let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !adding, !note.isEmpty else { return }
        store.add(.text(note), keywords: [])
        for folder in folderIDs { store.setFolder(folder, contains: true, for: store.lastAddedIDs) }
        finish("Not kaydedildi")
    }

    func escape() {
        if onEscape() { return }
        if !text.isEmpty { text = "" } else if !pending.isEmpty { pending.removeAll() }
        warning = nil
    }

    func clear() {
        text = ""
        hints.removeAll()
        pending.removeAll()
        linkIsSeparate = false
        warning = nil
    }

    private func finish(_ message: String) {
        clear()
        // A folder picked for one save is not carried over to the next.
        folderIDs = homeFolders
        focusTick += 1
        flash = message
        onSaved()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.flash == message { self?.flash = nil }
        }
    }

    func acceptSuggestion(_ word: String) {
        var parts = text.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.isEmpty { parts = [""] }
        parts[parts.count - 1] = word
        text = parts.joined(separator: ", ") + ", "
        warning = nil
        focusTick += 1
    }

    func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        queue(.files(panel.urls))
        focusTick += 1
    }
}

/// The bar itself, with the queue of things waiting to be saved and the hint line above it.
struct CommandBarView: View {
    @ObservedObject var model: BarModel
    @ObservedObject private var store = LibraryStore.shared
    var onClose: (() -> Void)?
    @FocusState private var focused: Bool
    @State private var pasteMonitor: Any?
    @State private var hadFocus = false

    /// Words read from the queued things come first, then keywords already in use.
    private var suggestions: [String] {
        guard model.adding else { return [] }
        let parts = model.text.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let typing = TextFold.fold(parts.last ?? "")
        let used = Set(parts.dropLast().map(TextFold.fold))
        var out = model.contentHints.filter { word in
            let folded = TextFold.fold(word)
            return !used.contains(folded) && folded != typing && (typing.isEmpty || folded.hasPrefix(typing))
        }
        out = Array(out.prefix(3))
        var seen = Set(out.map(TextFold.fold))
        for word in store.suggestions(for: model.text, limit: 4) where out.count < 5 && seen.insert(TextFold.fold(word)).inserted {
            out.append(word)
        }
        return out
    }

    private func fromContent(_ word: String) -> Bool {
        model.contentHints.contains { TextFold.fold($0) == TextFold.fold(word) }
    }

    var body: some View {
        VStack(spacing: 10) {
            if !model.pending.isEmpty { queue }
            context
            bar
        }
        .frame(maxWidth: 620)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.pending.count)
        .animation(.easeOut(duration: 0.15), value: model.flash)
        .animation(.easeOut(duration: 0.15), value: model.warning)
        .animation(.easeOut(duration: 0.15), value: model.fetching)
        .onChange(of: model.text) { _, _ in
            model.absorbLinks()
            if !model.text.isEmpty { model.warning = nil }
            model.sync()
        }
        .onChange(of: model.pending.count) { _, _ in model.sync() }
        .onChange(of: model.focusTick) { _, _ in focused = true }
        .onChange(of: focused) { _, value in model.isFocused = value }
        // Behind an open card the bar lets go of the keyboard: holding on to it, it took the first Esc (and the
        // arrows, and anything typed) for itself. It has it back when the card is closed.
        .onChange(of: model.enabled) { _, enabled in
            if enabled {
                if hadFocus { focused = true }
            } else {
                hadFocus = focused
                focused = false
            }
        }
        .onAppear {
            focused = true
            installPaste()
        }
        .onDisappear {
            if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
            pasteMonitor = nil
        }
    }

    // MARK: Queue

    private var queue: some View {
        VStack(spacing: 2) {
            ForEach(model.pending) { item in
                PendingRow(capture: item.capture, known: isKnown(item.capture), sourceRole: sourceRole(item.capture),
                           onRole: { withAnimation(Motion.spring) { model.linkIsSeparate.toggle() } }) { model.remove(item.id) }
            }
        }
        .padding(6)
        .calmGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous), unless: model.floating)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private func isKnown(_ capture: Capture) -> Bool {
        if case .url(let url, _) = capture { return url != model.sourceLink && store.existingLink(url) != nil }
        return false
    }

    /// For the link that waits beside pictures: true = it is their source, false = a record of its own.
    private func sourceRole(_ capture: Capture) -> Bool? {
        guard case .url(let url, _) = capture, url == model.sourceCandidate else { return nil }
        return !model.linkIsSeparate
    }

    // MARK: Hint line

    @ViewBuilder
    private var context: some View {
        if let flash = model.flash {
            pill { Label(flash, systemImage: "checkmark.circle.fill").font(.system(size: 12, weight: .semibold)) }
        } else if model.fetching {
            pill {
                ProgressView().controlSize(.small)
                Text("Pinterest panosu okunuyor…").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            }
        } else if let warning = model.warning {
            pill {
                Label(warning, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 1, green: 0.78, blue: 0.35))
            }
        } else if model.adding {
            pill {
                Text(addHint)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                // Where it goes: folders are tags with a folder on them, squarer than the word badges.
                if model.boardsOnly {
                    let names = model.pending.compactMap(\.folderName)
                    FolderTag(name: names.count == 1 ? names[0] : "\(names.count) klasör", filled: true)
                        .help(names.joined(separator: ", "))
                } else {
                    FolderMenu(selection: $model.folderIDs)
                }
                if !suggestions.isEmpty {
                    Rectangle().fill(.primary.opacity(0.2)).frame(width: 1, height: 14)
                    Text("Öneri").font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary).fixedSize()
                }
                // Word ideas: round badges with a plus; one click adds the word.
                ForEach(suggestions, id: \.self) { word in
                    Button { model.acceptSuggestion(word) } label: {
                        HStack(spacing: 4) {
                            // The sparkle marks a word read from the thing itself, not one of your own.
                            Image(systemName: fromContent(word) ? "sparkle" : "plus").font(.system(size: 8, weight: .heavy)).opacity(0.7)
                            Text(word).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        }
                            .fixedSize()
                            .padding(.horizontal, 9)
                            .frame(height: 22)
                            // The bar's own text colour, so the badge shows on light glass as well as dark.
                            .background(.primary.opacity(0.07), in: Capsule())
                            .overlay(Capsule().strokeBorder(.primary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 2.5])))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.pressable)
                    .hoverLift()
                    .help("“\(word)” kelimesini ekle")
                }
            }
        } else if !model.text.isEmpty {
            pill {
                Text(searchHint).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            }
        }
    }

    /// Short when there are chips to show beside it.
    private var addHint: String {
        let many = model.pending.count > 1
        if model.boardsOnly { return many ? "↵ her biri kendi klasörüne" : "↵ kaydet" }
        // The link beside a picture is kept with it: said here, where the eye is, not only on the small tag.
        if model.sourceLink != nil { return "Link, görselin kaynağı olarak saklanır · ↵ kaydet" }
        if !suggestions.isEmpty { return many ? "↵ hepsini kaydet" : "↵ kaydet" }
        return many ? "Kelimeler \(model.pending.count) kaydın hepsine yazılır · ↵ kaydet" : "Kelime yaz · ↵ kaydet"
    }

    private var searchHint: String {
        if model.floating { return "↵ kütüphanede ara · ⌘↵ not olarak kaydet" }
        return store.items.isEmpty ? "Sonuç yok · ⌘↵ not olarak kaydet" : "↵ ilk sonucu aç · ⌘↵ not olarak kaydet"
    }

    private func pill(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8, content: content)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .calmGlass(in: Capsule(), unless: model.floating)
            .transition(.opacity)
    }

    // MARK: Bar

    private var bar: some View {
        let dropping = model.dropHover
        return HStack(spacing: 12) {
            Image(systemName: model.adding ? "tag" : "magnifyingglass")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(model.adding ? .primary : .secondary)
                .frame(width: 22)
            TextField("", text: $model.text)
                // Drawn here: the field's own hint is a fixed faint grey, too faint over pictures.
                .background(alignment: .leading) {
                    if model.text.isEmpty {
                        Text(placeholder).font(.system(size: 17)).lineLimit(1)
                            .foregroundStyle(model.floating ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.white.opacity(0.66)))
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(placeholder)
                .textFieldStyle(.plain)
                // Not 16: at that size macOS draws the text a point higher once the field has the keyboard.
                .font(.system(size: 17))
                .focused($focused)
                .onExitCommand { if let onClose { onClose() } else { model.escape() } }
                .onSubmit { model.submit() }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.command) else { return .ignored }
                    model.saveNote()
                    return .handled
                }
                .onKeyPress(.tab) {
                    let typing = model.text.split(separator: ",", omittingEmptySubsequences: false).last?
                        .trimmingCharacters(in: .whitespaces) ?? ""
                    guard model.adding, !typing.isEmpty, let first = suggestions.first else { return .ignored }
                    model.acceptSuggestion(first)
                    return .handled
                }
            if model.text.isEmpty && !model.adding {
                if !model.floating {
                    Text("⌘K")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.field))
                }
            } else {
                if !model.adding && !model.floating {
                    Text("\(store.items.count)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                // The floating bar has one X for both jobs (below), not two side by side.
                if onClose == nil {
                    Button { model.clear() } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Temizle")
                }
            }
            // Choosing a file opens a file window, which belongs to SaveX itself: in the floating bar
            // nothing takes you out of the app you are in, so files come in there by dropping or pasting.
            if !model.floating {
                Button { model.pickFiles() } label: {
                    Image(systemName: "paperclip").font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dosya seç")
                .accessibilityLabel("Dosya seç")
            }
            if let onClose {
                // One X: it empties the bar if there is something in it, and closes the bar if not.
                let filled = !model.text.isEmpty || model.adding
                Button { if filled { model.clear() } else { onClose() } } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.1)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(filled ? "Temizle (kapatmak için esc)" : "Kapat (esc)")
                .accessibilityLabel(filled ? "Temizle" : "Kapat")
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .frame(height: 56)
        // The field stays in place (it keeps the keyboard); it just steps aside while something is dragged over.
        .opacity(dropping ? 0 : 1)
        .frame(height: dropping ? 164 : 56, alignment: .bottom)
        .overlay { if dropping { DropZone().transition(.opacity.combined(with: .scale(scale: 0.96))) } }
        .calmGlass(in: RoundedRectangle(cornerRadius: dropping ? 30 : 18, style: .continuous), unless: model.floating)
        .shadow(color: .black.opacity(dropping ? 0.6 : 0.45), radius: dropping ? 40 : 24, y: dropping ? 18 : 10)
        .scaleEffect(dropping ? 1.02 : 1, anchor: .bottom)
        .animation(.spring(response: 0.34, dampingFraction: 0.72), value: dropping)
        .modifier(Shake(animatableData: CGFloat(model.shake)))
        .animation(.linear(duration: 0.35), value: model.shake)
    }

    private var placeholder: String {
        if model.boardsOnly { return "↵ ile kaydet ya da ek kelime yaz" }
        if model.adding { return "Bunu hangi kelimelerle ararsın? Virgülle ayır" }
        return model.floating
            ? "Link yapıştır, görsel bırak ya da not yaz"
            : "Ara ya da ekle: kelime yaz, link yapıştır, görsel bırak"
    }

    /// ⌘V with links, images or files on the clipboard queues them instead of pasting raw text.
    private func installPaste() {
        guard pasteMonitor == nil else { return }
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 9, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  let window = event.window, (window is NSPanel) == model.floating, window.attachedSheet == nil,
                  model.enabled, model.isFocused else { return event }
            return model.paste() ? nil : event
        }
    }
}

private struct PendingRow: View {
    let capture: Capture
    let known: Bool
    /// Only on a link queued beside pictures: whether it is kept as their source.
    var sourceRole: Bool? = nil
    var onRole: () -> Void = {}
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            preview
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            if let sourceRole {
                Button(action: onRole) {
                    HStack(spacing: 4) {
                        Image(systemName: sourceRole ? "link" : "bookmark").font(.system(size: 8, weight: .heavy))
                        Text(sourceRole ? "kaynak" : "ayrı kayıt").font(.system(size: 10, weight: .semibold))
                    }
                    .padding(.horizontal, 8).frame(height: 20)
                    .background(Capsule().fill(Color.white.opacity(sourceRole ? 0.2 : 0.1)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.pressable)
                .hoverLift()
                .help(sourceRole ? "Görselin kaynağı olarak saklanacak. Ayrı bir kayıt olsun istersen tıkla."
                      : "Ayrı bir link olarak kaydedilecek. Görselin kaynağı olsun istersen tıkla.")
            }
            if known {
                Text("sende var").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 7).frame(height: 18)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
            }
            Button(action: onRemove) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .heavy))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.white.opacity(0.14)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Listeden çıkar")
            .accessibilityLabel("Listeden çıkar")
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
    }

    @ViewBuilder
    private var preview: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        switch capture {
        case .image(let data):
            if let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFill().frame(width: 44, height: 32).clipShape(shape)
            }
        case .remoteImage(let src, _, _):
            AsyncImage(url: src) { $0.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.08) }
                .frame(width: 44, height: 32).clipShape(shape)
        case .collection(let pins, _):
            AsyncImage(url: pins.lazy.compactMap(\.image).first) { $0.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.08) }
                .frame(width: 44, height: 32).clipShape(shape)
        default:
            shape.fill(Color.white.opacity(0.1)).frame(width: 44, height: 32)
                .overlay(Image(systemName: symbol).font(.system(size: 13, weight: .medium)))
        }
    }

    private var symbol: String {
        switch capture {
        case .url: return "link"
        case .files(let urls): return urls.count > 1 ? "doc.on.doc" : "doc"
        case .text: return "text.alignleft"
        default: return "photo"
        }
    }

    private var title: String {
        switch capture {
        case .url(let url, let title): return title ?? url.host ?? url.absoluteString
        case .image: return "Görsel"
        case .remoteImage(_, _, let title): return title ?? "Görsel"
        case .files(let urls): return urls.count > 1 ? "\(urls.count) dosya" : urls[0].lastPathComponent
        case .text: return "Not"
        case .collection(let pins, _): return pins.contains { !$0.note.isEmpty } ? "\(pins.count) kayıt" : "\(pins.count) görsel"
        }
    }

    private var detail: String {
        switch capture {
        case .url(let url, _): return url.absoluteString
        case .image(let data): return NSImage(data: data).map { "\(Int($0.size.width)) × \(Int($0.size.height))" } ?? ""
        case .remoteImage(let src, let page, _): return (page ?? src).absoluteString
        case .files(let urls): return urls.count > 1 ? urls.map(\.lastPathComponent).joined(separator: ", ") : ""
        case .text(let text): return text
        case .collection(_, let source): return source
        }
    }
}

/// Pick the folders something goes into. Optional; nothing selected is fine.
struct FolderMenu: View {
    @Binding var selection: Set<String>
    /// What the tag says while nothing is chosen.
    var emptyLabel = "Klasör"
    @ObservedObject private var store = LibraryStore.shared

    var body: some View {
        Menu {
            ForEach(store.folders) { folder in
                Button {
                    if selection.contains(folder.id) { selection.remove(folder.id) } else { selection.insert(folder.id) }
                } label: {
                    Label(folder.name, systemImage: selection.contains(folder.id) ? "checkmark" : "folder")
                }
            }
            if !store.folders.isEmpty { Divider() }
            Button("Yeni Klasör…") {
                if let folder = FolderPrompt.create() { selection.insert(folder.id) }
            }
        } label: {
            FolderTag(name: label, filled: !selection.isEmpty)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Klasör (isteğe bağlı)")
    }

    private var label: String {
        let names = store.folders.filter { selection.contains($0.id) }.map(\.name)
        if names.isEmpty { return emptyLabel }
        return names.count == 1 ? names[0] : "\(names.count) klasör"
    }
}

/// How a folder looks wherever it is named: a folder icon on a squared-off tag, never a round badge.
struct FolderTag: View {
    let name: String
    var filled = false
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 7, style: .continuous) }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: filled ? "folder.fill" : "folder").font(.system(size: 11, weight: .semibold))
            Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
        }
        .padding(.horizontal, 9)
        .frame(height: 22)
        // Unfilled, it takes the bar's own text colour, so it stays readable when the glass turns light.
        .background(filled ? AnyShapeStyle(Color.white.opacity(0.92)) : AnyShapeStyle(.primary.opacity(0.1)), in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(filled ? 0 : 0.28)))
        .foregroundStyle(filled ? AnyShapeStyle(Color.black) : AnyShapeStyle(.primary))
        .contentShape(shape)
        .fixedSize()
    }
}

enum FolderPrompt {
    /// Asks for a name and creates the folder. Returns nil when cancelled.
    @MainActor
    static func create(suggested: String = "") -> Folder? {
        guard let name = ask(title: "Yeni klasör", message: "Bir kayıt birden fazla klasörde durabilir.",
                             value: suggested, confirm: "Oluştur") else { return nil }
        return LibraryStore.shared.createFolder(name)
    }

    /// True while the small prompt is up over another app (the floating bar must not close under it).
    @MainActor static var floatingIsUp = false

    @MainActor
    static func ask(title: String, message: String, value: String, confirm: String) -> String? {
        // From the floating bar, over whatever app you are in: the question comes up right there,
        // like a system alert, instead of pulling SaveX's window forward.
        if !NSApp.isActive || NSApp.keyWindow is NSPanel {
            return askHere(title: title, message: message, value: value, confirm: confirm)
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = value
        field.placeholderString = "Klasör adı"
        alert.accessoryView = field
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "Vazgeç")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}

private final class PromptPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Buttons of the small prompt end its modal run.
private final class PromptTarget: NSObject {
    @objc func confirm(_ sender: Any?) { NSApp.stopModal(withCode: .OK) }
    @objc func cancel(_ sender: Any?) { NSApp.stopModal(withCode: .cancel) }
}

extension FolderPrompt {
    /// The same question in a small panel that takes the keyboard without making SaveX the front app.
    /// It comes up on the screen the pointer is on.
    @MainActor
    fileprivate static func askHere(title: String, message: String, value: String, confirm: String) -> String? {
        let before = NSApp.keyWindow
        let panel = PromptPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 10),
                                styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .modalPanel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(kind)?.isHidden = true }

        let target = PromptTarget()
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        let heading = NSTextField(labelWithString: title)
        heading.font = .boldSystemFont(ofSize: 13)
        heading.alignment = .center
        let detail = NSTextField(wrappingLabelWithString: message)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center
        let field = NSTextField(string: value)
        field.placeholderString = "Klasör adı"
        field.target = target
        field.action = #selector(PromptTarget.confirm(_:))
        let ok = NSButton(title: confirm, target: target, action: #selector(PromptTarget.confirm(_:)))
        ok.keyEquivalent = "\r"
        ok.bezelStyle = .rounded
        ok.controlSize = .large
        let cancel = NSButton(title: "Vazgeç", target: target, action: #selector(PromptTarget.cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        cancel.bezelStyle = .rounded
        cancel.controlSize = .large
        let buttons = NSStackView(views: [cancel, ok])
        buttons.distribution = .fillEqually
        buttons.spacing = 8
        let stack = NSStackView(views: [icon, heading, detail, field, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(12, after: icon)
        stack.setCustomSpacing(14, after: detail)
        stack.setCustomSpacing(16, after: field)
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 18, bottom: 18, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let backdrop = NSVisualEffectView()
        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: backdrop.topAnchor),
            stack.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            backdrop.widthAnchor.constraint(equalToConstant: 280),
            icon.widthAnchor.constraint(equalToConstant: 56),
            icon.heightAnchor.constraint(equalToConstant: 56),
            field.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36),
            detail.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -36),
        ])
        panel.contentView = backdrop
        panel.layoutIfNeeded()
        panel.setContentSize(backdrop.fittingSize)

        // Where an alert would be: a little above the middle of the screen the pointer is on.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: (area.midX - panel.frame.width / 2).rounded(),
                                         y: (area.minY + area.height * 0.58 - panel.frame.height / 2).rounded()))
        }
        floatingIsUp = true
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        let answer = NSApp.runModal(for: panel)
        panel.orderOut(nil)
        floatingIsUp = false
        // Back to the bar it was asked from.
        before?.makeKeyAndOrderFront(nil)
        guard answer == .OK else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}

/// A quick side-to-side shake: "that didn't go through".
struct Shake: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 7 * sin(animatableData * .pi * 4), y: 0))
    }
}

/// What the bar turns into while something is dragged over the window: a place to let go.
private struct DropZone: View {
    @State private var phase = 0.0
    @State private var bob = false
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 22, style: .continuous) }

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.white).shadow(color: .white.opacity(0.35), radius: 14))
                .offset(y: bob ? 3 : -4)
            VStack(spacing: 3) {
                Text("Bırak, kaydedeyim").font(.system(size: 16, weight: .semibold))
                Text("Görsel, link, dosya ya da metin").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            shape.fill(RadialGradient(colors: [.white.opacity(0.12), .clear], center: .center, startRadius: 0, endRadius: 260))
        )
        // The dashes walk around the edge, so it reads as waiting for you.
        .overlay(shape.strokeBorder(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [7, 7], dashPhase: phase)))
        .padding(8)
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { phase = -14 }
            withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) { bob = true }
        }
        .accessibilityElement(children: .combine)
    }
}
