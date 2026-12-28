import AppKit
import SwiftUI

/// The guide: on the left what you might want to do, on the right how, one page each.
/// Opened from the Help menu. The shortcuts it names are the ones set right now.
@MainActor
enum GuideWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let fresh = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 780),
                                 styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
            fresh.title = "SaveX Rehberi"
            fresh.titlebarAppearsTransparent = true
            fresh.titleVisibility = .hidden
            fresh.isReleasedWhenClosed = false
            fresh.backgroundColor = NSColor(white: 0.09, alpha: 1)
            fresh.contentMinSize = NSSize(width: 720, height: 460)
            fresh.contentViewController = NSHostingController(rootView: GuideView().preferredColorScheme(.dark))
            fresh.setContentSize(NSSize(width: 860, height: 780))
            fresh.center()
            window = fresh
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// One thing you might want to do, on one page: a picture, a sentence, the steps, and what else there is to
/// know as short lines with their keys beside them.
private struct GuideTopic: Identifiable {
    struct Line: Hashable {
        let text: String
        var keys: String?
        init(_ text: String, _ keys: String? = nil) { (self.text, self.keys) = (text, keys) }
    }

    let id: String
    let symbol: String
    let title: String
    let lead: String
    var picture: GuidePicture?
    var steps: [String] = []
    var lines: [Line] = []
    var tables: [(title: String, lines: [Line])] = []
    /// Goes straight to the thing itself.
    var act: (title: String, run: @MainActor () -> Void)?

    func matches(_ words: [String]) -> Bool {
        let all = TextFold.fold(([title, lead] + steps + lines.map(\.text) + tables.flatMap { [$0.title] + $0.lines.map(\.text) }).joined(separator: " "))
        return words.allSatisfy { all.contains($0) }
    }
}

/// Which small drawing of the interface goes with a topic.
private enum GuidePicture {
    case save, find, folders, views, open, source, many, words, menu, x, backup, share, update, data
}

struct GuideView: View {
    @ObservedObject private var shortcuts = Shortcuts.shared
    @State private var chosen = CommandLine.arguments.firstIndex(of: "--guide").flatMap { CommandLine.arguments.dropFirst($0 + 1).first } ?? "save"
    @State private var search = UserDefaults.standard.string(forKey: "guide-search") ?? "" // -guide-search <words>, to check it

    private var groups: [(title: String, topics: [GuideTopic])] {
        [
            ("Başla", [
                GuideTopic(id: "save", symbol: "plus", title: "Kaydet",
                           lead: "Bir link ya da görsel, yanına bir kelime. Hepsi bu.", picture: .save,
                           steps: ["Çubuğa link yapıştır ya da görsel, dosya bırak.", "Onu sonra hangi kelimeyle arayacaksan yaz.", "↵ ile kaydet."],
                           lines: [.init("Yazdığın metni not olarak kaydet", "⌘↵"),
                                   .init("Birden çok şey ekleyebilirsin; kelime hepsine yazılır."),
                                   .init("Aynı şeyi ikinci kez eklersen kopya oluşmaz.")]),
                GuideTopic(id: "find", symbol: "magnifyingglass", title: "Bul",
                           lead: "Aynı çubuğa yaz, sonuçlar yazdıkça gelir.", picture: .find,
                           lines: [.init("Aramaya geç", "⌘K"), .init("İlk sonucu aç", "↵"),
                                   .init("Renk adı da olur: mavi, kırmızı, siyah."),
                                   .init("Görselin içindeki yazı da aranır."),
                                   .init("Üstteki Linkler, Görseller ve Notlar tek tıkla süzer.")]),
                GuideTopic(id: "anywhere", symbol: "keyboard", title: "Her yerden kaydet",
                           lead: "SaveX'in penceresi kapalıyken de, hangi uygulamada olursan ol.", picture: .menu,
                           lines: [.init("Çubuğu aç", shortcuts.display(.bar)), .init("Kopyaladığını kaydet", shortcuts.display(.clipboard)),
                                   .init("Ekrandan bir bölge al", shortcuts.display(.screenshot)),
                                   .init("Finder'da ve çoğu uygulamada: sağ tık › SaveX'e Kaydet.")],
                           act: ("Kısayolları değiştir", { ShortcutsWindow.show() })),
            ]),
            ("Düzenle", [
                GuideTopic(id: "folders", symbol: "folder", title: "Klasörler",
                           lead: "İsteğe bağlı. Klasörsüz kayıtlar da kelimeyle bulunur.", picture: .folders,
                           lines: [.init("Yeni klasör: sekmelerin sonundaki +."),
                                   .init("Adını değiştirmek, paylaşmak, silmek: sekmeye sağ tık."),
                                   .init("Bir kayıt birden çok klasörde durabilir."),
                                   .init("Klasörü silmek içindeki kayıtları silmez.")]),
                GuideTopic(id: "open", symbol: "rectangle.portrait", title: "Kaydı aç ve düzenle",
                           lead: "Karta tıkla. Yaptığın değişiklik kendiliğinden kaydedilir.", picture: .open,
                           lines: [.init("Önceki, sonraki", "←→"), .init("Linki aç", "⌘↵"), .init("Kapat", "esc"), .init("Sil", "⌘⌫"),
                                   .init("Görseli ya da linki başka bir uygulamaya sürükleyebilirsin.")]),
                GuideTopic(id: "source", symbol: "link", title: "Kaynak ve önizleme",
                           lead: "Görselin nereden geldiğini ve linkin nasıl göründüğünü sen belirlersin.", picture: .source,
                           lines: [.init("Kaydederken: görselle birlikte linkini de yapıştır."),
                                   .init("Sonradan: kaydı aç, Kaynak satırına linki yapıştır."),
                                   .init("Linkin görselini değiştirmek: Önizleme › Değiştir, ya da üstüne bir görsel bırak.")]),
                GuideTopic(id: "many", symbol: "checkmark.circle", title: "Birden çok kayıt",
                           lead: "Seç; altta klasör, kelime ve sil çıkar.", picture: .many,
                           lines: [.init("Seçime ekle ya da çıkar", "⌘tık"), .init("Aradakileri seç", "⇧tık"), .init("Hepsini seç", "⌘A"),
                                   .init("Silmeyi geri al (birkaç saniye içinde)", "⌘Z")]),
                GuideTopic(id: "words", symbol: "tag", title: "Kelimeleri toparla",
                           lead: "Bütün kelimelerin tek yerde. Birini değiştirince her kayıtta değişir.", picture: .words,
                           lines: [.init("Kelimeleri aç", "⌘⇧K"), .init("Var olan bir kelimenin adını verirsen ikisi birleşir.")],
                           act: ("Kelimeleri aç", { KeywordsWindow.show() })),
                GuideTopic(id: "views", symbol: "square.grid.2x2", title: "Izgara ve küre",
                           lead: "Sağ üstteki iki düğme görünümü değiştirir.", picture: .views,
                           lines: [.init("Yaklaş, uzaklaş", "⌘kaydır"), .init("Kürede yana git", "⇧kaydır"),
                                   .init("Kürede en yeni kayıt ortadadır, eskiler çevresine yayılır.")]),
            ]),
            ("Başka yerden al", [
                GuideTopic(id: "x", symbol: "bookmark", title: "X yer işaretleri",
                           lead: "Telefonda işaretle, Mac'te tek tuşla al.", picture: .x,
                           steps: ["İlk seferde Dosya › X Yer İşaretlerini Al'ı aç ve X'e giriş yap.", "Yer İşaretlerini Al'a bas; hepsi bir klasöre gelir.", "Sonra her defasında ⌘⇧X yeter: yalnızca yenileri alır."],
                           lines: [.init("Yenileri getirirken, SaveX'ten sildiklerin geri gelmez.")],
                           act: ("X yer işaretlerini al", { XBookmarks.shared.show() })),
                GuideTopic(id: "import", symbol: "tray.and.arrow.down", title: "Tarayıcı ve Pinterest",
                           lead: "Var olan yer imlerini ve panolarını bir kerede taşı.",
                           lines: [.init("Tarayıcı yer imlerini al", "⌘⇧I"), .init("Pinterest: herkese açık panonun linkini çubuğa yapıştır; kendi klasörüyle gelir."),
                                   .init("Beğenmezsen içe aktarma toptan geri alınır.")],
                           act: ("Yer imlerini içe aktar", { AppActions.showLibrary(); LibraryStore.shared.showImport = true })),
            ]),
            ("Sakla ve paylaş", [
                GuideTopic(id: "backup", symbol: "externaldrive", title: "Yedek ve yeni Mac",
                           lead: "Bütün kitaplık tek bir dosyaya sığar.", picture: .backup,
                           steps: ["Eski Mac'te Dosya › Kütüphaneyi Yedekle.", "Çıkan .savex dosyasını yeni Mac'e taşı (AirDrop, disk).", "Yeni Mac'te SaveX'i kur, dosyayı penceresine bırak."],
                           lines: [.init("Yedekle", "⌘⇧E"), .init("Görseller, klasörler, kelimeler, notlar ve tarihler birebir gelir."),
                                   .init("Kısayol gibi kişisel ayarlar taşınmaz."), .init("Ayarlar'da haftalık yedeği açık tut.")],
                           act: ("Ayarları aç", { ShortcutsWindow.show() })),
                GuideTopic(id: "share", symbol: "square.and.arrow.up", title: "Klasörü paylaş",
                           lead: "Klasör tek dosya olur; alan kişi istediklerini seçip ekler.", picture: .share,
                           steps: ["Klasör sekmesine sağ tık › Klasörü Paylaş.", "Dosyayı gönder.", "Alan kişi onu SaveX penceresine bırakır."],
                           lines: [.init("Gelen dosyayı aç", "⌘O")]),
                GuideTopic(id: "data", symbol: "lock", title: "Verilerin ve güncelleme",
                           lead: "Her şey bu Mac'te durur. Bulut yok, hesap yok.", picture: .data,
                           lines: [.init("Yeni sürüm çıkınca çubuğun üstünde haber verilir. Ayarlar'dan da denetleyebilirsin."), .init("Güncelle'ye basman yeter; kayıtlarına dokunulmaz.")]),
            ]),
            ("Başvuru", [
                GuideTopic(id: "keys", symbol: "command", title: "Bütün kısayollar", lead: "Tek sayfada.",
                           tables: [
                            ("Her uygulamada", [.init("Çubuğu aç", shortcuts.display(.bar)), .init("Kopyaladığını kaydet", shortcuts.display(.clipboard)), .init("Ekrandan bölge al", shortcuts.display(.screenshot))]),
                            ("SaveX'te", [.init("Aramaya geç", "⌘K"), .init("Kaydet ya da ilk sonucu aç", "↵"), .init("Not olarak kaydet", "⌘↵"), .init("Kartlar arasında gez", "←→"), .init("Yaklaş, uzaklaş", "⌘kaydır"), .init("X'ten yenileri getir", "⌘⇧X"), .init("Kelimeleri aç", "⌘⇧K"), .init("Ayarlar", "⌘,"), .init("Bu rehber", "⌘?")]),
                            ("Seçim", [.init("Ekle ya da çıkar", "⌘tık"), .init("Aradakileri seç", "⇧tık"), .init("Hepsini seç", "⌘A"), .init("Silmeyi geri al", "⌘Z")]),
                            ("Açık kayıtta", [.init("Önceki, sonraki", "←→"), .init("Linki aç", "⌘↵"), .init("Sil", "⌘⌫"), .init("Kapat", "esc")]),
                            ("Dosya", [.init("Yedekle", "⌘⇧E"), .init("Paylaşılan dosyayı aç", "⌘O"), .init("Yer imlerini içe aktar", "⌘⇧I")]),
                           ]),
            ]),
        ]
    }

    private var found: [(title: String, topics: [GuideTopic])] {
        let words = TextFold.fold(search).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return groups }
        return groups.map { ($0.title, $0.topics.filter { $0.matches(words) }) }.filter { !$0.1.isEmpty }
    }

    var body: some View {
        let all = groups.flatMap(\.topics), shown = found.flatMap(\.topics)
        // While searching, the page is the first match unless one of the matches was picked.
        let topic = shown.first { $0.id == chosen } ?? shown.first ?? all[0]
        HStack(spacing: 0) {
            sidebar(current: topic.id)
            Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1)
            ScrollViewReader { reader in
                ScrollView {
                    page(topic, next: search.isEmpty ? all.firstIndex { $0.id == topic.id }.flatMap { $0 + 1 < all.count ? all[$0 + 1] : nil } : nil)
                        .id("page")
                }
                .onChange(of: topic.id) { _, _ in reader.scrollTo("page", anchor: .top) }
            }
        }
        .background(Color(white: 0.09))
        .ignoresSafeArea()
    }

    // MARK: The list

    private func sidebar(current: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                TextField("Ne yapmak istiyorsun?", text: $search).textFieldStyle(.plain).font(.system(size: 13))
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel("Aramayı temizle")
                }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.07)))
            .padding(.horizontal, 12).padding(.top, 44).padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if found.isEmpty {
                        Text("Sonuç yok. Daha kısa bir kelime dene.").font(.system(size: 12)).foregroundStyle(.tertiary).padding(.horizontal, 10).padding(.top, 12)
                    }
                    ForEach(found, id: \.title) { group in
                        Text(group.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
                        ForEach(group.topics) { topic in
                            GuideTab(symbol: topic.symbol, title: topic.title, active: topic.id == current) { chosen = topic.id }
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 16)
            }
            .scrollIndicators(.never)
        }
        .frame(width: 224)
        .background(Color.white.opacity(0.02))
    }

    // MARK: A page

    private func page(_ topic: GuideTopic, next: GuideTopic?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(topic.title).font(.system(size: 26, weight: .semibold))
            Text(topic.lead).font(.system(size: 15)).foregroundStyle(.secondary).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            if let picture = topic.picture {
                GuideArt(picture: picture, shortcuts: shortcuts)
                    .scaleEffect(1.12)
                    .frame(maxWidth: .infinity).frame(height: 168)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.045)))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.07)))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .accessibilityHidden(true)
                    .padding(.top, 20)
            }
            if !topic.steps.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(topic.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("\(index + 1)").font(.system(size: 12, weight: .bold)).foregroundStyle(.black)
                                .frame(width: 22, height: 22).background(Circle().fill(Color.white))
                            Text(step).font(.system(size: 14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                }
                .padding(.top, 22)
            }
            if !topic.lines.isEmpty { list(topic.lines).padding(.top, 22) }
            ForEach(topic.tables, id: \.title) { table in
                Text(table.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 14).padding(.top, 22).padding(.bottom, 8)
                list(table.lines)
            }
            HStack {
                if let act = topic.act {
                    Button(action: act.run) {
                        Text(act.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.black)
                            .padding(.horizontal, 16).frame(height: 34).background(Capsule().fill(Color.white)).contentShape(Capsule())
                    }
                    .buttonStyle(.pressable)
                }
                Spacer()
                if let next {
                    Button { chosen = next.id } label: {
                        HStack(spacing: 6) { Text("Sonraki: \(next.title)"); Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold)) }
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary).frame(height: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 24)
        }
        .padding(.horizontal, 36).padding(.top, 48).padding(.bottom, 32)
        .frame(maxWidth: 620, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    /// Short lines in a card; where there is a key for it, the key stands at the right.
    private func list(_ lines: [GuideTopic.Line]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(spacing: 12) {
                    Text(line.text).font(.system(size: 13)).foregroundStyle(.white.opacity(0.88)).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    Spacer(minLength: 8)
                    if let keys = line.keys { GuideKeys(keys: keys) }
                }
                .padding(.horizontal, 14).padding(.vertical, 9).frame(minHeight: 42)
                if index < lines.count - 1 { SettingsLine() }
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.06)))
    }
}

private struct GuideTab: View {
    let symbol: String, title: String
    let active: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 16)
                Text(title).font(.system(size: 13, weight: active ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(active ? Color.black : Color.white.opacity(hover ? 0.95 : 0.75))
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(active ? Color.white : Color.white.opacity(hover ? 0.06 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// "⌘⇧K" as three keys; "⌘tık" as a key and a word.
private struct GuideKeys: View {
    let keys: String

    private var parts: [String] {
        var out: [String] = []
        for c in keys {
            if c.isLetter, c.isLowercase, let last = out.last, last.last?.isLowercase == true { out[out.count - 1].append(c) } else { out.append(String(c)) }
        }
        return out
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                Text(part).font(.system(size: 12, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 7).frame(minWidth: 26, minHeight: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.13)))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.white.opacity(0.18)))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(keys)
    }
}

// MARK: Pictures

/// Small drawings of the interface, made of the same shapes as the real thing (so they are sharp
/// at any size and never go out of date the way screenshots do).
private struct GuideArt: View {
    let picture: GuidePicture
    @ObservedObject var shortcuts: Shortcuts

    var body: some View {
        switch picture {
        case .save:
            VStack(spacing: 10) {
                HStack(spacing: 6) { tile(.orange, .pink); tile(.blue, .cyan); linkRow("stripe.com/pricing") }
                bar(symbol: "tag", text: "landing, ilham", trailing: "↵")
            }
        case .find:
            VStack(spacing: 10) {
                HStack(spacing: 6) {
                    tile(.blue, .indigo); tile(.gray, .gray).opacity(0.25); tile(.cyan, .blue)
                    tile(.gray, .gray).opacity(0.25); tile(.indigo, .blue)
                }
                bar(symbol: "magnifyingglass", text: "mavi", trailing: "3 sonuç", plainTrailing: true)
            }
        case .folders:
            HStack(spacing: 4) {
                tab("Tümü", symbol: "square.grid.2x2", active: true)
                tab("landing", symbol: "folder")
                tab("paywall", symbol: "folder")
                tab("ikonlar", symbol: "folder")
                Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary).frame(width: 24)
            }
            .padding(4)
            .background(Capsule().fill(Color.white.opacity(0.06)))
        case .views:
            HStack(spacing: 34) {
                VStack(spacing: 8) {
                    VStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { row in
                            HStack(spacing: 4) { ForEach(0..<4, id: \.self) { column in tile(hue(row * 4 + column), hue(row * 4 + column + 2), width: 26, height: 20) } }
                        }
                    }
                    caption("Izgara")
                }
                VStack(spacing: 8) {
                    VStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { row in
                            HStack(spacing: 4) {
                                ForEach(0..<5, id: \.self) { column in
                                    let off = Double(column - 2)
                                    tile(hue(row * 5 + column + 3), hue(row * 5 + column + 5), width: 26, height: 20)
                                        .rotation3DEffect(.degrees(off * 24), axis: (0, 1, 0), perspective: 0.5)
                                        .scaleEffect(1 - abs(off) * 0.09)
                                        .offset(y: (row == 1 ? 0 : (row == 0 ? 1 : -1)) * abs(off) * 2.5)
                                        .opacity(1 - abs(off) * 0.18)
                                }
                            }
                        }
                    }
                    caption("Küre")
                }
            }
        case .open:
            HStack(spacing: 12) {
                tile(.purple, .blue, width: 120, height: 84)
                VStack(alignment: .leading, spacing: 7) {
                    line(96, 0.8); line(60, 0.3)
                    HStack(spacing: 4) { chip("landing"); chip("hero") }
                    HStack(spacing: 4) { key("←"); key("→"); key("esc") }
                }
            }
        case .source:
            HStack(spacing: 14) {
                tile(.pink, .orange, width: 96, height: 72)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) { caption("Kaynak"); linkChip("dribbble.com/shots") }
                    HStack(spacing: 6) { caption("Önizleme"); pill("Değiştir", symbol: "photo") }
                }
            }
        case .many:
            VStack(spacing: 10) {
                HStack(spacing: 6) {
                    tile(.teal, .green).overlay(alignment: .topTrailing) { check }
                    tile(.orange, .red)
                    tile(.blue, .purple).overlay(alignment: .topTrailing) { check }
                    tile(.yellow, .orange).overlay(alignment: .topTrailing) { check }
                }
                HStack(spacing: 10) {
                    Text("3 seçili").font(.system(size: 11, weight: .semibold))
                    pill("Klasör", symbol: "folder"); pill("Kelime", symbol: "tag"); pill("Sil", symbol: "trash")
                }
                .padding(.horizontal, 12).frame(height: 30)
                .background(Capsule().fill(Color.white.opacity(0.08)))
            }
        case .words:
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 6) { count("landing", 13); count("landing page", 4) }
                Image(systemName: "arrow.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                count("landing", 17)
            }
        case .x:
            HStack(spacing: 18) {
                device("iphone", "X'te işaretle")
                arrow
                VStack(spacing: 9) { HStack(spacing: 4) { key("⌘"); key("⇧"); key("X") }; caption("Mac'te bas") }
                arrow
                VStack(spacing: 8) { HStack(spacing: 4) { tile(.blue, .indigo, width: 40, height: 30); tile(.orange, .pink, width: 40, height: 30) }; caption("SaveX'te") }
            }
        case .menu:
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06))
                    .frame(width: 230, height: 100)
                    .overlay(alignment: .topLeading) {
                        HStack(spacing: 4) { ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.white.opacity(0.25)).frame(width: 6, height: 6) } }.padding(8)
                    }
                tile(.indigo, .pink, width: 86, height: 58).offset(x: 14, y: 30)
                VStack(alignment: .leading, spacing: 0) {
                    menuRow("Görseli Kopyala", false); menuRow("SaveX'e Kaydet", true); menuRow("Yeni Sekmede Aç", false)
                }
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(white: 0.2)))
                .shadow(color: .black.opacity(0.5), radius: 10, y: 6)
                .offset(x: 84, y: 34)
            }
            .frame(width: 230, height: 100)
        case .backup:
            HStack(spacing: 16) {
                device("laptopcomputer", "Eski Mac")
                arrow
                VStack(spacing: 6) {
                    Image(systemName: "doc.zipper").font(.system(size: 26, weight: .light))
                    Text("kitaplık.savex").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                }
                arrow
                device("laptopcomputer", "Yeni Mac")
            }
        case .share:
            HStack(spacing: 16) {
                tab("paywall", symbol: "folder", active: true)
                arrow
                VStack(spacing: 6) {
                    Image(systemName: "doc").font(.system(size: 24, weight: .light))
                    Text("paywall.savex").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                }
                arrow
                device("person.2", "Ekip")
            }
        case .update:
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 14)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("SaveX 1.4 çıktı").font(.system(size: 12, weight: .semibold))
                    Text("Neler değişti, tek satırda").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Text("Güncelle").font(.system(size: 11, weight: .semibold)).foregroundStyle(.black)
                    .padding(.horizontal, 10).frame(height: 24).background(Capsule().fill(Color.white))
                Text("Sonra").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).frame(height: 44)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.1)))
        case .data:
            HStack(spacing: 26) {
                device("laptopcomputer", "Bu Mac'te")
                device("icloud.slash", "Bulut yok")
                device("person.crop.circle.badge.xmark", "Hesap yok")
            }
        }
    }

    // MARK: Pieces

    private func hue(_ index: Int) -> Color { Color(hue: Double((index * 37) % 100) / 100, saturation: 0.55, brightness: 0.85) }

    private func tile(_ a: Color, _ b: Color, width: CGFloat = 58, height: CGFloat = 42) -> some View {
        RoundedRectangle(cornerRadius: min(9, height * 0.22), style: .continuous)
            .fill(LinearGradient(colors: [a.opacity(0.9), b.opacity(0.75)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: width, height: height)
            .overlay(RoundedRectangle(cornerRadius: min(9, height * 0.22), style: .continuous).strokeBorder(Color.white.opacity(0.14)))
    }

    private func linkRow(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "link").font(.system(size: 10, weight: .semibold))
            Text(text).font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 10).frame(height: 42)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.09)))
    }

    private func bar(symbol: String, text: String, trailing: String, plainTrailing: Bool = false) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Text(text).font(.system(size: 13))
            Rectangle().fill(Color.white.opacity(0.8)).frame(width: 1.2, height: 15).offset(x: -6)
            Spacer(minLength: 0)
            if plainTrailing {
                Text(trailing).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            } else {
                key(trailing)
            }
        }
        .padding(.horizontal, 14)
        .frame(width: 300, height: 40)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.16)))
    }

    private func key(_ glyph: String) -> some View {
        Text(glyph)
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .padding(.horizontal, 7)
            .frame(minWidth: 26, minHeight: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.13)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.white.opacity(0.18)))
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
    }

    private func tab(_ name: String, symbol: String, active: Bool = false) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
            Text(name).font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(active ? Color.black : Color.white.opacity(0.65))
        .padding(.horizontal, 10).frame(height: 26)
        .background(Capsule().fill(active ? Color.white : Color.clear))
    }

    private func chip(_ word: String) -> some View {
        Text(word).font(.system(size: 11, weight: .semibold)).foregroundStyle(.black)
            .padding(.horizontal, 9).frame(height: 22).background(Capsule().fill(Color.white))
    }

    private func count(_ word: String, _ number: Int) -> some View {
        HStack(spacing: 6) {
            Text(word).font(.system(size: 12, weight: .semibold))
            Text("\(number)").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 11).frame(height: 28)
        .background(Capsule().fill(Color.white.opacity(0.1)))
    }

    private func pill(_ text: String, symbol: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
            Text(text).font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 9).frame(height: 22)
        .background(Capsule().fill(Color.white.opacity(0.1)))
    }

    private func linkChip(_ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.up.right").font(.system(size: 8, weight: .bold))
            Text(text).font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 9).frame(height: 22)
        .background(Capsule().fill(Color.white.opacity(0.1)))
    }

    private func line(_ width: CGFloat, _ opacity: Double) -> some View {
        Capsule().fill(Color.white.opacity(opacity)).frame(width: width, height: 7)
    }

    private var check: some View {
        Image(systemName: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(.white, .black)
            .shadow(radius: 2).offset(x: 4, y: -4)
    }

    private func menuRow(_ text: String, _ chosen: Bool) -> some View {
        Text(text).font(.system(size: 10.5, weight: chosen ? .semibold : .regular))
            .foregroundStyle(chosen ? Color.black : Color.white.opacity(0.8))
            .padding(.horizontal, 8).frame(width: 124, height: 20, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(chosen ? Color.white : Color.clear))
    }

    private func device(_ symbol: String, _ name: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 26, weight: .light)).frame(height: 32)
            caption(name)
        }
    }

    private var arrow: some View {
        Image(systemName: "arrow.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.tertiary)
    }
}
