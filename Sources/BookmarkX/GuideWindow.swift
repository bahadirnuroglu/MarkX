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
            VStack(alignment: .leading, spacing: 0) {
                Text("MarkX Rehberi")
                    .font(.system(size: 26, weight: .semibold))
                Text("Uygulamanın yaptığı her şey, sırasıyla ve kısaca.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                    .padding(.bottom, 22)
                ForEach(sections) { section in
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
                    .padding(.vertical, 14)
                    Divider().opacity(0.4).padding(.leading, 44)
                }
            }
            .padding(.horizontal, 30)
            .padding(.top, 44)
            .padding(.bottom, 30)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.automatic)
        .background(Color(white: 0.09))
    }
}
