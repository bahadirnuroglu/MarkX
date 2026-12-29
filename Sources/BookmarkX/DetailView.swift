import AVKit
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The viewer. Layout follows what people come here to do, in order:
/// look at the thing, fix how it will be found (keywords), then act on it.
struct DetailView: View {
    @EnvironmentObject private var store: LibraryStore
    let item: Item
    let position: String
    /// 0 when the viewer was just opened; -1 / 1 when it was reached by stepping back / forward.
    var arrival = 0
    let onClose: () -> Void
    let onStep: (Int) -> Void

    @State private var title = ""
    @State private var keywords: [String] = []
    @State private var newKeyword = ""
    @State private var note = ""
    /// Where a picture or file came from, as typed. (A link's own address is not edited here.)
    @State private var source = ""
    @State private var editingSource = false
    @State private var sourceInvalid = false
    /// Colours and the text read in the picture: looked at now and then, so folded away until asked for.
    @AppStorage("detail.more") private var showMore = false
    @ObservedObject private var covers = CoverActivity.shared
    @State private var coverTarget = false
    @State private var full: (id: Item.ID, image: NSImage)?
    @FocusState private var sourceFocused: Bool
    @FocusState private var noteFocused: Bool
    @State private var copiedText = false
    @State private var showText = false
    @State private var keywordHint = false
    @State private var keyMonitor: Any?
    @State private var player: AVPlayer?
    /// Drives the arrival: the picture glides in from the side it was stepped from.
    @State private var settled = false
    @FocusState private var keywordFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(alignment: .top, spacing: 20) {
                preview
                    // Only the thing itself takes the click and the drag; the empty part around it is
                    // outside, and a click there closes the viewer.
                    .modifier(Held(item: item))
                    .modifier(PictureMenu(item: item))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(x: settled ? 0 : Double(arrival) * 56)
                    .scaleEffect(settled || arrival != 0 ? 1 : 1.04)
                    // In: a picture dropped on a link becomes what the link shows.
                    .onDrop(of: item.kind == .link ? [.fileURL, .image, .url] : [], isTargeted: $coverTarget) { providers in
                        guard let provider = providers.first else { return false }
                        Covers.load(provider) { data in if let data { store.setCover(data, for: item.id) } }
                        return true
                    }
                    .overlay {
                        if coverTarget {
                            Label("Bırak, önizleme bu olsun", systemImage: "photo.badge.plus")
                                .font(.system(size: 14, weight: .semibold))
                                .padding(.horizontal, 18).frame(height: 44)
                                .pane(in: Capsule())
                                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        }
                    }
                    .animation(Motion.spring, value: coverTarget)
                panel.frame(width: 320)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .background(Color.clear.contentShape(Rectangle()).ignoresSafeArea().onTapGesture(perform: onClose))
        .onAppear {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { settled = true }
            title = item.title
            keywords = item.keywords
            note = item.note
            source = item.kind == .link ? "" : (item.url ?? "")
            if item.kind == .video, let file = store.fileURL(item) { player = AVPlayer(url: file) }
            NSApp.keyWindow?.makeFirstResponder(nil)
            installKeys()
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            commit()
            store.forgetPreviousCover(item.id)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            // What it is and where it is from. With an address behind it, it is the way there.
            if let link = item.url.flatMap(URL.init(string:)) {
                Button { Links.open(link) } label: { kindTag(opens: true) }
                    .buttonStyle(.pressable)
                    .hoverLift(scale: 1.03)
                    .help("\(link.absoluteString)\nTarayıcıda aç (⌘↵)")
                    .accessibilityLabel("\(item.host ?? "Link"), tarayıcıda aç")
            } else {
                kindTag(opens: false)
            }

            Spacer()

            HStack(spacing: 2) {
                HeaderButton(symbol: "chevron.left", help: "Önceki (←)") { onStep(-1) }
                Text(position)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .padding(.horizontal, 4)
                HeaderButton(symbol: "chevron.right", help: "Sonraki (→)") { onStep(1) }
                Divider().frame(height: 16).padding(.horizontal, 4)
                Menu {
                    ItemActions(item: item)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 32, height: 30)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Diğer işlemler")
                HeaderButton(symbol: "xmark", help: "Kapat (esc)", action: onClose)
            }
            .padding(.horizontal, 4)
            .frame(height: 38)
            .pane(in: Capsule())
        }
        .padding(.horizontal, 24)
        .padding(.top, 6)
        .padding(.bottom, 18)
    }

    private func kindTag(opens: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: item.kind.symbol).font(.system(size: 12, weight: .semibold))
            Text(item.kind.singular).font(.system(size: 13, weight: .semibold))
            if let host = item.host {
                Text("· \(host)").font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
            }
            if opens {
                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .pane(in: Capsule())
        .contentShape(Capsule())
    }

    // MARK: Preview

    private var frameShape: RoundedRectangle { RoundedRectangle(cornerRadius: 28, style: .continuous) }
    private var innerShape: RoundedRectangle { RoundedRectangle(cornerRadius: 18, style: .continuous) }

    @ViewBuilder
    private var preview: some View {
        switch item.kind {
        case .image:
            // The small picture is on screen at once; the full one is read off the main thread and
            // takes its place. (Read here, it held up the frame the viewer opens on.)
            Group {
                if let image = full.flatMap({ $0.id == item.id ? $0.image : nil }) ?? store.fileURL(item).flatMap(FullImageCache.cached) {
                    framed(Image(nsImage: image).resizable().scaledToFit())
                } else { thumbOrIcon }
            }
            .task(id: item.id) {
                guard let file = store.fileURL(item), let image = await FullImageCache.load(file) else { return }
                full = (item.id, image)
            }
        case .video:
            if let file = store.fileURL(item) {
                // One player for the visit: made in `body` it would start over at every keystroke in the panel.
                framed(VideoPlayer(player: player ?? AVPlayer(url: file)).aspectRatio(item.aspect ?? 16 / 9, contentMode: .fit))
            } else { thumbOrIcon }
        case .note:
            // A note is its text: it can be changed right here.
            // As tall as its text (within the window), so a two-line note is not a page of empty glass.
            TextEditor(text: $note)
                .font(.system(size: 18))
                .lineSpacing(6)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 120)
                .fixedSize(horizontal: false, vertical: true)
                .padding(28)
                .frame(maxWidth: 700)
                .pane(in: frameShape)
                .help("Notu burada düzenleyebilirsin; kapatınca kaydedilir.")
        case .link, .file:
            thumbOrIcon
        }
    }

    /// The glass frame around whatever is being looked at.
    private func framed(_ content: some View) -> some View {
        content
            .clipShape(innerShape)
            .padding(12)
            .pane(in: frameShape)
            .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
    }

    @ViewBuilder
    private var thumbOrIcon: some View {
        if let image = ThumbCache.shared.image(named: item.thumbName) {
            framed(Image(nsImage: image).resizable().scaledToFit())
        } else {
            Image(systemName: item.kind.symbol)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
                .frame(width: 260, height: 180)
                .pane(in: frameShape)
        }
    }

    // MARK: Panel

    private var panel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 1. What it is, and the one or two things people do with it.
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Başlık ekle", text: $title, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 17, weight: .semibold))   // 16 jumps a point on focus, see CommandBar
                        .lineLimit(1...3)
                        .onSubmit(commit)
                    Text(metaLine)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                actions

                Divider().opacity(0.5)

                // 2. Everything else is a labelled row: the name on the left says what the right side is.
                VStack(alignment: .leading, spacing: 16) {
                    row("Kelimeler") {
                        VStack(alignment: .leading, spacing: 8) {
                            FlowLayout(spacing: 6) {
                                ForEach(keywords, id: \.self) { word in
                                    KeywordChip(word: word) {
                                        // At least one keyword always stays: it is how the item is found.
                                        guard keywords.count > 1 else { keywordHint = true; return }
                                        keywords.removeAll { $0 == word }
                                        commit()
                                    }
                                }
                                TextField(keywords.isEmpty ? "Hangi kelimeyle ararsın?" : keywordFocused ? "ekle" : "+", text: $newKeyword)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 13, weight: .medium))
                                    // Only as wide as what is typed, so it stays on the line with the words
                                    // instead of dropping under them.
                                    .frame(width: keywords.isEmpty ? 170 : !keywordFocused && newKeyword.isEmpty ? 22
                                           : min(170, max(56, CGFloat(newKeyword.count) * 8 + 26)))
                                    .help("Kelime ekle")
                                    .frame(height: 28)
                                    .focused($keywordFocused)
                                    .onSubmit { addKeyword(); keywordFocused = true }
                                    .onChange(of: newKeyword) { _, value in
                                        if value.contains(",") { addKeyword() }
                                    }
                                    .onKeyPress(.tab) {
                                        guard !newKeyword.isEmpty, let first = keywordSuggestions.first else { return .ignored }
                                        newKeyword = first
                                        addKeyword()
                                        return .handled
                                    }
                            }
                            .animation(Motion.spring, value: keywords)
                            if keywordHint {
                                Text("En az bir kelime kalmalı; kayıt onunla bulunuyor.")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Color(red: 1, green: 0.78, blue: 0.35))
                            }
                            // Suggestions only while you are adding a word; otherwise they are noise.
                            let shown = keywordFocused ? Array(keywordSuggestions.prefix(6)) : []
                            if !shown.isEmpty {
                                FlowLayout(spacing: 4) {
                                    ForEach(shown, id: \.self) { word in
                                        Button {
                                            newKeyword = word
                                            addKeyword()
                                            keywordFocused = true
                                        } label: {
                                            HStack(spacing: 4) {
                                                Image(systemName: "plus").font(.system(size: 8, weight: .bold))
                                                Text(word).font(.system(size: 12))
                                            }
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 8)
                                            .frame(height: 22)
                                            .background(Capsule().fill(Color.white.opacity(0.06)))
                                            .contentShape(Capsule())
                                        }
                                        .buttonStyle(.pressable)
                                        .hoverLift()
                                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                                        .help("“\(word)” kelimesini ekle")
                                    }
                                }
                                .transition(.opacity)
                            }
                        }
                        .animation(Motion.spring, value: keywordFocused)
                    }

                    row("Klasör") {
                        FolderMenu(selection: Binding(
                            get: { Set(item.folderIDs) },
                            set: { chosen in
                                let before = Set(item.folderIDs)
                                for id in chosen.subtracting(before) { store.setFolder(id, contains: true, for: [item.id]) }
                                for id in before.subtracting(chosen) { store.setFolder(id, contains: false, for: [item.id]) }
                            }), emptyLabel: "Klasöre ekle")
                            .frame(height: 28)
                    }

                    if item.kind != .link, item.kind != .note {
                        row("Kaynak") { sourceRow }
                    } else if item.kind == .link {
                        row("Önizleme") { coverRow }
                    }

                    // A video or a file: the picture it is seen by. (An image has its own button above.)
                    if item.kind == .video || item.kind == .file, let picture = store.pictureURL(item) {
                        row("Önizleme") {
                            CopyPill(title: "Görseli kopyala") { ItemActions.copy(file: picture, asImage: true) }.frame(height: 28)
                        }
                    }

                    if item.kind != .note {
                        row("Not") { noteRow }
                    } else if !Links.find(in: note).isEmpty {
                        // Addresses written in the note, one click away.
                        row("Linkler") {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(Links.find(in: note), id: \.self) { LinkChip(url: $0) }
                            }
                            .padding(.top, 1)
                        }
                    }

                    if !item.colors.isEmpty || !item.ocrText.isEmpty {
                        Button { withAnimation(Motion.spring) { showMore.toggle() } } label: {
                            HStack(spacing: 5) {
                                Text(showMore ? "Daha az" : moreLabel).font(.system(size: 12))
                                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                                    .rotationEffect(.degrees(showMore ? 180 : 0))
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(.tertiary)
                            .frame(height: 22)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(showMore ? "Renkleri ve okunan yazıyı gizle" : "Renkleri ve görselde okunan yazıyı göster")
                    }

                    if showMore, !item.colors.isEmpty {
                        row("Renkler") {
                            HStack(spacing: 7) {
                                ForEach(Keywords.parse(item.colors), id: \.self) { name in
                                    Button {
                                        onClose()
                                        store.searchRequest = name
                                    } label: {
                                        Circle().fill(ColorNames.swatch(name) ?? .gray)
                                            .overlay(Circle().strokeBorder(Color.white.opacity(0.3)))
                                            .frame(width: 16, height: 16)
                                            .contentShape(Circle())
                                    }
                                    .buttonStyle(.pressable)
                                    .hoverLift(scale: 1.25)
                                    .help("\(name.prefix(1).uppercased() + name.dropFirst()): bu renkteki kayıtları ara")
                                    .accessibilityLabel("\(name) renkli kayıtları ara")
                                }
                            }
                            .frame(height: 28)
                        }
                    }

                    if showMore, !item.ocrText.isEmpty {
                        row("Yazı") {
                            HStack(alignment: .top, spacing: 8) {
                                // What was read in the image. Two lines until you ask for all of it.
                                Text(item.ocrText)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(showText ? 14 : 2)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 6)
                                    .contentShape(Rectangle())
                                    .onTapGesture { withAnimation(Motion.spring) { showText.toggle() } }
                                    .help(showText ? "Kısalt" : "Tamamını göster")
                                QuietButton(symbol: copiedText ? "checkmark" : "doc.on.doc", help: "Yazıyı kopyala") {
                                    ItemActions.copy(string: item.ocrText)
                                    copiedText = true
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedText = false }
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .scrollIndicators(.never)
        .pane(in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        // A click on the panel's own ground leaves the field being typed in; it does not close anything.
        .contentShape(Rectangle())
        .onTapGesture { NSApp.keyWindow?.makeFirstResponder(nil) }
    }

    /// What a link shows. Sites often give every page the same banner; this is where that is put right.
    @ViewBuilder
    private var coverRow: some View {
        if covers.ids.contains(item.id) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Sayfanın görüntüsü alınıyor…").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .frame(height: 28)
        } else {
            HStack(spacing: 6) {
            Menu {
                Button("Sayfanın Görüntüsünü Al") { Task { await store.shootCover(for: item.id) } }
                Button("Görsel Seç…") { Covers.choose { store.setCover($0, for: item.id) } }
                Button("Panodaki Görseli Kullan") { if let data = Covers.pasted() { store.setCover(data, for: item.id) } }
                    .disabled(Covers.pasted() == nil)
                Divider()
                if store.canUndoCover(item.id) {
                    Button("Bir Öncekine Dön") { store.undoCover(for: item.id) }
                }
                Button("Sitenin Kendi Görseline Dön") { Task { await store.restoreSiteCover(for: item.id) } }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "photo").font(.system(size: 10, weight: .semibold))
                    Text("Değiştir").font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Sayfanın gerçek görüntüsünü al ya da kendi görselini koy. Görseli önizlemenin üstüne de bırakabilirsin; ⌘V de olur.")
            if let picture = store.pictureURL(item) {
                CopyPill(title: "Görseli kopyala") { ItemActions.copy(file: picture, asImage: true) }
            }
            }
            .frame(height: 28)
        }
    }

    /// Where it was found. A link opens with a click; the pencil changes it; empty, it asks for one.
    @ViewBuilder
    private var sourceRow: some View {
        if let link = TextFold.detectURL(source), !editingSource {
            HStack(spacing: 6) {
                LinkChip(url: link)
                Spacer(minLength: 0)
                QuietButton(symbol: "pencil", help: "Kaynak linkini değiştir") {
                    editingSource = true
                    DispatchQueue.main.async { sourceFocused = true }
                }
            }
            .frame(height: 28)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                TextField("Nereden aldın? Link yapıştır", text: $source)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .frame(height: 28)
                    .focused($sourceFocused)
                    .onSubmit(commitSource)
                    .onChange(of: sourceFocused) { _, focused in if !focused { commitSource() } }
                    .onChange(of: source) { _, _ in sourceInvalid = false }
                if sourceInvalid {
                    Text("Bu bir link gibi görünmüyor.")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(red: 1, green: 0.78, blue: 0.35))
                }
            }
        }
    }

    /// The note is always a field you type in. Addresses written in it show up underneath as buttons.
    @ViewBuilder
    private var noteRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Neden kaydettin?", text: $note, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...8)
                .frame(minHeight: 28)
                .focused($noteFocused)
                .onSubmit(commit)
                .onChange(of: noteFocused) { _, focused in if !focused { commit() } }
            ForEach(Links.find(in: note), id: \.self) { LinkChip(url: $0) }
        }
    }

    private func commitSource() {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, TextFold.detectURL(text) == nil {
            sourceInvalid = true
            return
        }
        source = text
        editingSource = false
        commit()
    }

    /// What is folded away, by name, so the button says what it opens.
    private var moreLabel: String {
        switch (item.colors.isEmpty, item.ocrText.isEmpty) {
        case (false, false): return "Renkler ve görseldeki yazı"
        case (false, true): return "Renkler"
        default: return "Görseldeki yazı"
        }
    }

    /// Where it came from and when, on one line.
    private var metaLine: String {
        let date = item.createdAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: "tr_TR")))
        return [item.host, date].compactMap { $0 }.joined(separator: " · ")
    }

    /// Two buttons at most. Everything else (Finder, delete, copy variants) is in the … menu at the top.
    @ViewBuilder
    private var actions: some View {
        let link = item.url.flatMap(URL.init(string:))
        let file = store.fileURL(item)
        HStack(spacing: 8) {
            if let link {
                // With a file of its own, the link is where it came from, and the button says so.
                ActionButton(title: file == nil ? "Aç" : "Kaynağı aç", symbol: "arrow.up.right", primary: true) { Links.open(link) }
                    .help("Tarayıcıda aç (⌘↵)")
                if let file, item.kind != .link {
                    ActionButton(title: item.kind == .image ? "Görseli kopyala" : "Kopyala", symbol: "doc.on.doc", copies: true) {
                        ItemActions.copy(file: file, asImage: item.kind == .image)
                    }
                } else {
                    ActionButton(title: "Linki kopyala", symbol: "link", copies: true) { ItemActions.copy(string: link.absoluteString) }
                }
            } else if let file {
                ActionButton(title: item.kind == .image ? "Görseli kopyala" : "Kopyala", symbol: "doc.on.doc", primary: true, copies: true) {
                    ItemActions.copy(file: file, asImage: item.kind == .image)
                }
                ActionButton(title: "Aç", symbol: "arrow.up.right") { Links.open(file) }
            } else if item.kind == .note {
                ActionButton(title: "Notu kopyala", symbol: "doc.on.doc", primary: true, copies: true) { ItemActions.copy(string: item.note) }
            }
        }
    }

    /// One line of the panel: a short name on the left, the thing itself on the right.
    private func row(_ name: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(name)
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .frame(width: 62, height: 28, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func label(_ text: String, hint: String) -> some View {
        HStack(spacing: 6) {
            Text(text.uppercased()).font(.system(size: 10, weight: .bold)).kerning(0.6)
            Text(hint).font(.system(size: 10)).foregroundStyle(.tertiary)
        }
        .foregroundStyle(.secondary)
    }

    /// Known keywords this item doesn't have yet, matching what is being typed.
    private var keywordSuggestions: [String] {
        let typing = TextFold.fold(newKeyword.trimmingCharacters(in: .whitespaces))
        let used = Set(keywords.map(TextFold.fold))
        var out = Array(contentWords.filter { word in
            let folded = TextFold.fold(word)
            return !used.contains(folded) && (typing.isEmpty || folded.hasPrefix(typing))
        }.prefix(5))
        var seen = Set(out.map(TextFold.fold))
        for word in store.suggestions(for: (keywords + [newKeyword]).joined(separator: ",")) where out.count < 8 && seen.insert(TextFold.fold(word)).inserted {
            out.append(word)
        }
        return out
    }

    /// Read from the item itself: site, title, text in the image, colours.
    private var contentWords: [String] { ContentHints.words(for: item) }

    private func addKeyword() {
        let fresh = Keywords.parse(newKeyword).filter { word in
            !keywords.contains { TextFold.fold($0) == TextFold.fold(word) }
        }
        newKeyword = ""
        guard !fresh.isEmpty else { return }
        keywords.append(contentsOf: fresh)
        commit()
    }

    // MARK: Behaviour

    private func commit() {
        var updated = item
        updated.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.keywords = keywords + Keywords.parse(newKeyword)
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        // A note emptied by accident keeps its old text rather than becoming nothing.
        if item.kind != .note || !text.isEmpty { updated.note = text }
        if item.kind != .link {
            // An address that doesn't read as one leaves the saved one alone.
            let typed = source.trimmingCharacters(in: .whitespacesAndNewlines)
            if typed.isEmpty { updated.url = nil } else if let link = TextFold.detectURL(typed) { updated.url = link.absoluteString }
        }
        if updated != item { store.update(updated) }
    }

    /// ⌘↵: to the page it came from; without one, the file itself, or the first address in a note.
    private func open() -> Bool {
        let typed = item.kind == .link ? nil : TextFold.detectURL(source)
        guard let target = typed ?? item.url.flatMap(URL.init(string:)) ?? store.fileURL(item) ?? Links.find(in: note).first else { return false }
        commit()
        return Links.open(target)
    }

    /// ← → and esc act on the viewer unless the user is typing in a field.
    private func installKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let window = event.window, window.isLibrary, window.attachedSheet == nil else { return event }
            let typing = window.firstResponder is NSTextView
            switch event.keyCode {
            case 53: // esc
                if typing { window.makeFirstResponder(nil) } else { onClose() }
                return nil
            case 36 where event.modifierFlags.contains(.command), 76 where event.modifierFlags.contains(.command): // ⌘↵
                return open() ? nil : event
            case 51 where !typing && event.modifierFlags.contains(.command): // ⌘⌫
                store.delete(item)
                return nil
            case 9 where !typing && item.kind == .link && event.modifierFlags.contains(.command): // ⌘V
                guard let data = Covers.pasted() else { return event }
                store.setCover(data, for: item.id)
                return nil
            case 123 where !typing: onStep(-1); return nil
            case 124 where !typing: onStep(1); return nil
            default: return event
            }
        }
    }
}


/// The thing being looked at: a click leaves the text fields, a drag takes it to another app (the file itself, or
/// the link). A note is left alone, since both belong to its text.
private struct Held: ViewModifier {
    let item: Item
    func body(content: Content) -> some View {
        if item.kind == .note { content } else {
            content
                .contentShape(Rectangle())
                .onTapGesture { NSApp.keyWindow?.makeFirstResponder(nil) }
                .onDrag { ItemActions.dragProvider(for: item) }
        }
    }
}

/// Right-click on the thing itself: what its card offers. A note keeps the menu of its text.
private struct PictureMenu: ViewModifier {
    let item: Item
    func body(content: Content) -> some View {
        if item.kind == .note { content } else { content.contextMenu { ItemActions(item: item) } }
    }
}

private struct HeaderButton: View {
    let symbol: String
    var help = ""
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 32, height: 30)
                .background(Capsule().fill(Color.white.opacity(hover ? 0.12 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
        .onHover { hover = $0 }
        .animation(Motion.hover, value: hover)
        .help(help)
    }
}

private struct KeywordChip: View {
    let word: String
    let onRemove: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 5) {
            Text(word).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            if hover {
                Button(action: onRemove) {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .heavy))
                }
                .buttonStyle(.plain)
                .help("Kelimeyi kaldır")
                .transition(.opacity.combined(with: .scale(scale: 0.4)))
            }
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 11)
        .frame(height: 28)
        .background(Capsule().fill(Color.white))
        .onHover { hover = $0 }
        .animation(Motion.spring, value: hover)
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }
}

/// A small icon-only button for the things at the foot of the panel.
/// Getting a picture for a link's preview: from a drop, the clipboard or a file.
enum Covers {
    static func pasted() -> Data? {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let file = urls.first, NSImage(contentsOf: file) != nil {
            return try? Data(contentsOf: file)
        }
        return pb.data(forType: .png) ?? pb.data(forType: .tiff)
    }

    static func choose(_ done: @escaping (Data) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.prompt = "Önizleme Yap"
        guard panel.runModal() == .OK, let file = panel.url, let data = try? Data(contentsOf: file) else { return }
        done(data)
    }

    static func load(_ provider: NSItemProvider, _ done: @escaping @MainActor (Data?) -> Void) {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                let data = url.flatMap { try? Data(contentsOf: $0) }
                Task { @MainActor in done(data) }
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                Task { @MainActor in done(data) }
            }
        } else {
            // A picture dragged out of a browser often comes as its address only: fetch it.
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                Task {
                    var data: Data?
                    if let url, url.scheme?.hasPrefix("http") == true {
                        data = try? await URLSession.shared.data(from: url).0
                        if let fetched = data, NSImage(data: fetched) == nil { data = nil }
                    }
                    await done(data)
                }
            }
        }
    }
}

/// A web address as a small button: the place's name, and a click opens it.
private struct LinkChip: View {
    let url: URL

    var body: some View {
        Button { Links.open(url) } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
                Text(Links.short(url)).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
        .hoverLift()
        .help(url.absoluteString)
        .accessibilityLabel("\(Links.short(url)) adresini aç")
    }
}

private struct QuietButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hover ? .primary : .secondary)
                .frame(width: 28, height: 26)
                .background(Capsule().fill(Color.white.opacity(hover ? 0.12 : 0.06)))
                .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
        .onHover { hover = $0 }
        .animation(Motion.hover, value: hover)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A small copy button in a row of the panel; it ticks when it has copied.
private struct CopyPill: View {
    let title: String
    let action: () -> Void
    @State private var done = false

    var body: some View {
        Button {
            action()
            done = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { done = false }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: done ? "checkmark" : "doc.on.doc").font(.system(size: 10, weight: .semibold)).frame(width: 12)
                Text(title).font(.system(size: 12, weight: .medium)).fixedSize()
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
        .hoverLift(scale: 1.03)
    }
}

private struct ActionButton: View {
    let title: String
    let symbol: String
    var primary = false
    /// Copying shows nothing by itself, so the button ticks for a moment.
    var copies = false
    let action: () -> Void
    @State private var done = false

    var body: some View {
        Button {
            action()
            guard copies else { return }
            done = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { done = false }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: done ? "checkmark" : symbol).font(.system(size: 11, weight: .bold)).frame(width: 14)
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(primary ? Color.black : Color.white)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .contentShape(Capsule())
            .background { if primary { Capsule().fill(Color.white) } }
            .modifier(GlassIf(active: !primary))
        }
        .buttonStyle(.pressable)
        .hoverLift(scale: 1.03)
    }
}

private struct GlassIf: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if active { content.pane(in: Capsule()) } else { content }
    }
}

/// Wraps children onto as many rows as they need.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews, width: bounds.width)
        for (index, origin) in rows.origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                                  proposal: ProposedViewSize(rows.sizes[index]))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], sizes: [CGSize], width: CGFloat, height: CGFloat) {
        var origins: [CGPoint] = [], sizes: [CGSize] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            sizes.append(size)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return (origins, sizes, maxX, y + rowHeight)
    }
}

struct GlassIconButton: View {
    let symbol: String
    var help = ""
    var size: CGFloat = 32
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.38, weight: .semibold))
                .frame(width: size, height: size)
                .contentShape(Circle())
                .pane(in: Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct GlassTextButton: View {
    let title: String
    var symbol: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title)
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .bold)) }
            }
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 18)
            .frame(height: 38)
            .contentShape(Capsule())
            .pane(in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// The viewer redraws while it animates; this keeps it from reading the file from disk each time.
enum FullImageCache {
    private static let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        // The one on screen and its neighbours. Full pictures are tens of megabytes each.
        cache.countLimit = 4
        return cache
    }()

    static func trim() { cache.removeAllObjects() }

    static func cached(_ url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }

    /// Decoded away from the main thread, no larger than a big screen needs.
    static func load(_ url: URL) async -> NSImage? {
        if let hit = cached(url) { return hit }
        let decoded = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 3200,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
        guard let decoded else { return nil }
        let image = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}

private extension View {
    /// The viewer's surfaces. Behind them is plain dark, so glass would have nothing to show, and putting up
    /// half a dozen panes of it at once is what held up the viewer's first frame.
    func pane<S: InsettableShape>(in shape: S) -> some View {
        background(shape.fill(Color(white: 0.135))).overlay(shape.strokeBorder(Color.white.opacity(0.08)).allowsHitTesting(false))
    }
}
