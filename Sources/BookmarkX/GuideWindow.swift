import AppKit
import SwiftUI

/// The guide: everything MarkX does, one short section each, in the order you would meet it.
/// Opened from the Help menu. The shortcuts it names are the ones set right now.
@MainActor
enum GuideWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let fresh = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 720),
                                 styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
            fresh.title = "MarkX Rehberi"
            fresh.titlebarAppearsTransparent = true
            fresh.isReleasedWhenClosed = false
            fresh.backgroundColor = NSColor(white: 0.09, alpha: 1)
            fresh.contentMinSize = NSSize(width: 480, height: 420)
            fresh.contentViewController = NSHostingController(rootView: GuideView().preferredColorScheme(.dark))
            fresh.setContentSize(NSSize(width: 620, height: 720))
            fresh.center()
            window = fresh
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct GuideSection: Identifiable {
    let symbol: String
    let title: String
    let lines: [String]
    var id: String { title }
}

/// Which small drawing of the interface goes with a section.
private enum GuidePicture: Int {
    case save, anywhere, find, folders, views, open, source, many, words, browser, backup, share, update, data
}

struct GuideView: View {
    @ObservedObject private var shortcuts = Shortcuts.shared

    private var sections: [GuideSection] {
        [
            GuideSection(symbol: "plus.circle", title: "Kaydetmek", lines: [
                "Alttaki çubuğa link yapıştır, görsel ya da dosya bırak, ya da ⌘V ile yapıştır.",
                "En az bir anahtar kelime yaz ve ↵ ile kaydet. Kayıt o kelimeyle bulunur.",
                "Birden çok şeyi art arda ekleyebilirsin; yazdığın kelimeler hepsine yazılır.",
                "⌘↵ yazdığın metni not olarak kaydeder.",
                "Aynı link ya da aynı görsel ikinci kez eklenirse kopya oluşmaz; yeni kelimeler var olan kayda eklenir.",
            ]),
            GuideSection(symbol: "keyboard", title: "Her yerden, uygulamaya girmeden", lines: [
                "\(shortcuts.display(.bar)) hangi uygulamada olursan ol çubuğu açar.",
                "\(shortcuts.display(.clipboard)) çubuğu, kopyaladığın şeyle birlikte açar.",
                "\(shortcuts.display(.screenshot)) ekrandan bir bölge seçtirir; seçtiğin bölge çubuğa düşer.",
                "Çubukta klasör seçebilir, yeni klasör açabilirsin; soru bulunduğun ekranda çıkar.",
                "Menü çubuğundaki MarkX simgesi son eklenenleri ve hızlı aramayı gösterir.",
                "Kısayolları Ayarlar'dan (⌘,) değiştirebilirsin.",
            ]),
            GuideSection(symbol: "magnifyingglass", title: "Bulmak", lines: [
                "Çubuğa yaz: anahtar kelime, başlık, site adı, not ve görselin içindeki yazı aranır.",
                "Renk adıyla da bulursun: “mavi”, “kırmızı”, “siyah”.",
                "⌘K imleci aramaya getirir; ↵ ilk sonucu açar.",
                "Üstteki tür sayaçları (bağlantılar, görseller, notlar…) tek tıkla süzer; aynı tık süzmeyi kaldırır.",
            ]),
            GuideSection(symbol: "folder", title: "Klasörler", lines: [
                "Klasör isteğe bağlıdır; kayıtlar klasörsüz de bulunur.",
                "Bir kayıt birden fazla klasörde durabilir.",
                "Klasörler üstte sekme olarak durur; sığmayınca sekmeleri fareyle yana çekebilirsin.",
                "Sekmeye sağ tık: yeniden adlandır, paylaş ya da sil. Klasörü silmek içindeki kayıtları silmez.",
            ]),
            GuideSection(symbol: "square.grid.2x2", title: "Izgara ve küre", lines: [
                "Sağ üstteki iki düğme görünümü değiştirir.",
                "Izgarada kart boyutunu sürgüyle ya da ⌘ + kaydırmayla ayarlarsın.",
                "Kürede sürükleyerek ya da kaydırarak döndürür, ⌘ + kaydırmayla yaklaşıp uzaklaşırsın. ⇧ + kaydırma yana döndürür.",
                "Küre kayıt ekledikçe dolar: en yeni kayıt ortada, öncekiler çevresine yayılır.",
            ]),
            GuideSection(symbol: "rectangle.portrait.on.rectangle.portrait", title: "Bir kaydı açmak", lines: [
                "Karta tıkla. ← → önceki ve sonraki kayda geçer, esc kapatır, ⌘⌫ siler.",
                "Başlığı, kelimeleri, klasörü ve notu orada düzenlersin; kapatınca kaydedilir.",
                "Nota yazdığın adresler tıklanır link olur.",
                "Görseli ya da linki başka bir uygulamaya sürükleyip bırakabilirsin (ızgaradan ve bu ekrandan).",
            ]),
            GuideSection(symbol: "link", title: "Kaynak linki ve önizleme", lines: [
                "Bir görseli nereden aldığını saklamak için çubuğa görselle birlikte linkini de yapıştır: link ayrı kayıt olmaz, görselin kaynağı olur.",
                "Sonradan eklemek için kaydı aç, “Kaynak” satırına linki yapıştır.",
                "Bir site her sayfasına aynı tanıtım görselini veriyorsa MarkX onun yerine sayfanın kendi görüntüsünü alır.",
                "Linkin önizlemesini kendin de değiştirebilirsin: “Önizleme → Değiştir”, üstüne görsel bırakmak ya da ⌘V.",
            ]),
            GuideSection(symbol: "checkmark.circle", title: "Birden çok kayıtla çalışmak", lines: [
                "⌘-tık kayıt ekler ya da çıkarır, ⇧-tık aradakileri seçer, ⌘A hepsini seçer.",
                "Seçilenleri topluca klasöre koyabilir, kelime ekleyebilir ya da silebilirsin.",
                "Silme birkaç saniye içinde ⌘Z ile geri alınır; sonra kalıcı olur.",
            ]),
            GuideSection(symbol: "tag", title: "Anahtar kelimeler", lines: [
                "⌘⇧K bütün kelimelerini tek yerde gösterir.",
                "Bir kelimeyi değiştirirsen her kayıtta değişir; var olan bir kelimenin adını verirsen ikisi birleşir.",
            ]),
            GuideSection(symbol: "globe", title: "Tarayıcıdan ve başka yerlerden", lines: [
                "Tarayıcı eklentisi (Ayarlar'dan kurulur): bir sayfada, linkte ya da görselde sağ tık › MarkX'e Kaydet.",
                "Eklentide ⌥⇧B açık sayfayı, ⌥⇧A sayfadaki bütün görselleri kaydeder (bir Pinterest panosu, bir Cosmos koleksiyonu).",
                "Dosya › X Yer İşaretlerini Al: X'e bir kez giriş yap, “Yer İşaretlerini Al”a bas. Sonrası için ⌘⇧X: telefonda ya da Mac'te yer işaretine eklediğin yenileri getirir.",
                "Pinterest pano linkini çubuğa yapıştırırsan pinleri kendi klasörüyle gelir.",
                "⌘⇧I tarayıcı yer imlerini içe aktarır; içe aktarma “Geri Al” ile toptan geri alınabilir.",
            ]),
            GuideSection(symbol: "externaldrive", title: "Yedek ve yeni Mac'e geçiş", lines: [
                "⌘⇧E bütün kitaplığı tek bir .markx dosyasına yazar.",
                "Dosyanın içinde her şey birebir vardır: kayıtlar, görsel ve dosyaların kendisi, önizlemeler, anahtar kelimeler, klasörler ve hangi kaydın hangi klasörde olduğu, notlar, kaynak linkleri, eklenme tarihleri.",
                "Yeni Mac'te MarkX'i kur, sonra .markx dosyasını pencereye bırak ya da menüden “Yedekten İçe Aktar”ı seç. Zaten sende olan kayıtlar atlanır.",
                "Taşınmayanlar yalnızca kişisel ayarlardır: kısayollar, “Mac açılınca başlat”, yedek klasörü. Tarayıcı eklentisi de yeni Mac'te yeniden kurulur.",
                "Ayarlar'daki haftalık otomatik yedek açıksa elinde her zaman güncel bir .markx durur; onu başka bir diske ya da eşitlenen bir klasöre yönlendirebilirsin.",
            ]),
            GuideSection(symbol: "square.and.arrow.up", title: "Bir klasörü paylaşmak", lines: [
                "Klasör sekmesine sağ tık › Klasörü Paylaş: klasör tek bir dosya olur.",
                "Alan kişi dosyayı MarkX penceresine bırakır (ya da ⌘O), içindekilere bakar ve istediklerini kendi kitaplığına ekler.",
            ]),
            GuideSection(symbol: "arrow.down.circle", title: "Güncellemeler", lines: [
                "Yeni bir sürüm çıktığında MarkX açılışta haber verir; sağ üstte de bir ok belirir.",
                "“Güncelle” yeni sürümü indirir, yerine koyar ve MarkX'i yeniden açar. Kitaplığına dokunulmaz.",
                "“Sonra” dersen o sürüm için bir daha sorulmaz; oktan ya da Ayarlar'dan her zaman güncelleyebilirsin.",
            ]),
            GuideSection(symbol: "lock", title: "Verilerin", lines: [
                "Her şey bu Mac'te durur. Bulut yok, hesap yok, eşitleme yok.",
                "Başka bir cihaza geçmenin yolu yukarıdaki tek dosyadır.",
            ]),
        ]
    }

    var body: some View {
        ScrollView {
            page.frame(maxWidth: .infinity)
        }
        .scrollIndicators(.automatic)
        .background(Color(white: 0.09))
    }

    /// The whole guide as one tall page (also drawn to a picture by `--guide-shot`, to check it).
    var page: some View {
            VStack(alignment: .leading, spacing: 0) {
                Text("MarkX Rehberi")
                    .font(.system(size: 26, weight: .semibold))
                Text("Uygulamanın yaptığı her şey, sırasıyla ve kısaca.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                    .padding(.bottom, 22)
                ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                    VStack(alignment: .leading, spacing: 14) {
                        // What it looks like, before the words about it.
                        if let picture = GuidePicture(rawValue: index) {
                            GuideArt(picture: picture, shortcuts: shortcuts)
                                .frame(maxWidth: .infinity)
                                .frame(height: 132)
                                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.045)))
                                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.07)))
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .accessibilityHidden(true)
                        }
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: section.symbol)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 30, height: 30)
                                .background(Circle().fill(Color.white.opacity(0.07)))
                            VStack(alignment: .leading, spacing: 7) {
                                Text(section.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .frame(height: 30)
                                ForEach(section.lines, id: \.self) { line in
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Circle().fill(Color.white.opacity(0.3)).frame(width: 3, height: 3).offset(y: -3)
                                        Text(line)
                                            .font(.system(size: 13))
                                            .foregroundStyle(.white.opacity(0.78))
                                            .lineSpacing(3)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 18)
                }
            }
            .padding(.horizontal, 30)
            .padding(.top, 44)
            .padding(.bottom, 30)
            .frame(maxWidth: 680, alignment: .leading)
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
        case .anywhere:
            HStack(spacing: 22) {
                keys(shortcuts.display(.bar), "Çubuk")
                keys(shortcuts.display(.clipboard), "Pano")
                keys(shortcuts.display(.screenshot), "Ekran")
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
        case .browser:
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06))
                    .frame(width: 230, height: 100)
                    .overlay(alignment: .topLeading) {
                        HStack(spacing: 4) { ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.white.opacity(0.25)).frame(width: 6, height: 6) } }.padding(8)
                    }
                tile(.indigo, .pink, width: 86, height: 58).offset(x: 14, y: 30)
                VStack(alignment: .leading, spacing: 0) {
                    menuRow("Görseli Kopyala", false); menuRow("MarkX'e Kaydet", true); menuRow("Yeni Sekmede Aç", false)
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
                    Text("kitaplık.markx").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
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
                    Text("paywall.markx").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                }
                arrow
                device("person.2", "Ekip")
            }
        case .update:
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 14)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("MarkX 1.4 çıktı").font(.system(size: 12, weight: .semibold))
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

    private func keys(_ combination: String, _ name: String) -> some View {
        VStack(spacing: 9) {
            HStack(spacing: 4) { ForEach(Array(combination.map(String.init).enumerated()), id: \.offset) { _, glyph in key(glyph) } }
            caption(name)
        }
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
