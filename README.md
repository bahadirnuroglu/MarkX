# MarkX

Tasarım ekibi için Mac'te çalışan yer imi ve ilham kitaplığı. Link, görsel, dosya ve not kaydedersin; anahtar kelimeyle ya da renkle anında bulursun. Her şey bu Mac'te durur: bulut yok, hesap yok.

## Kurulum

macOS 14 ya da üstü gerekir. Terminal'i aç, şu satırı yapıştır:

```bash
curl -fsSL https://raw.githubusercontent.com/bahadirnuroglu/MarkX/main/scripts/get.sh | bash
```

Hazır uygulamayı indirir, `/Applications/MarkX.app` olarak kurar ve açar. Xcode ya da başka bir şey kurmak gerekmez. `/Applications` klasörüne yazamayan bir hesapta `~/Applications` altına kurar.

Güncelleme: yeni sürüm çıkınca MarkX açılışta haber verir; “Güncelle” yeni sürümü indirir, yerine koyar ve uygulamayı yeniden açar (1.3 ve sonrası). Aynı satırı yeniden çalıştırmak da günceller.

Uygulamanın yaptığı her şey, kısa bölümler halinde: menüden **Yardım › MarkX Rehberi** (⌘?).

Kitaplığın `~/Library/Application Support/BookmarkX/` altında durur; kurulum ve güncelleme ona dokunmaz.

## Tarayıcı eklentisi

Chrome, Dia, Arc, Brave ve Edge'de çalışır. En kolayı uygulamanın içinden: **Dosya › Tarayıcı Eklentisini Kur…** (Ayarlar'da ve tanıtımın son ekranında da var). Klasörü Finder'da açar, adresi panoya kopyalar ve üç adımı gösterir:

1. Adres çubuğuna `chrome://extensions` yapıştır.
2. **Developer mode**'u aç.
3. **Load unpacked** ile ev klasöründeki `MarkX Extension` klasörünü seç.

Sonra herhangi bir sayfada, linkte ya da görselde sağ tık › **MarkX'e Kaydet**. Bir Pinterest panosunun ya da Cosmos koleksiyonunun tamamı için MarkX ikonuna sağ tık › **Bu sayfadaki tüm görselleri kaydet** (⌥⇧A).

**X yer işaretleri:** [x.com/i/bookmarks](https://x.com/i/bookmarks) sayfasını aç ve MarkX ikonuna bas (**Dosya › Tarayıcı Yer İmlerini İçe Aktar…** içinde de var). Eklenti listeyi sonuna kadar kaydırıp gönderileri toplar; o sırada sekme açık kalmalı. Görselli gönderiler görselleriyle, yalnızca yazı olanlar metniyle gelir. Bir yer işareti klasörünü açıp aynısını yaparsan klasör adıyla gelir. Yeniden yaparsan yalnızca yeniler eklenir. Eklentiyi önceden kurduysan güncellemeden sonra `chrome://extensions` sayfasında yenile düğmesine bir kez bas.

Herkese açık bir Pinterest panosu ya da profili için eklenti de gerekmez: linkini çubuğa yapıştır, Enter.

## Ayarlar (⌘,)

- **Kısayollar:** üçü de değiştirilebilir.
- **Mac açılınca başlat:** kısayollar ve eklenti yalnızca MarkX açıkken çalışır.
- **Haftalık otomatik yedek:** son dört yedek saklanır. Varsayılan klasör bu Mac'tedir; başka bir disk ya da eşitlenen bir klasör seçersen Mac bozulsa da yedeğin kalır.
- **Sürüm:** yeni sürüm çıkınca burada ve ana pencerenin sağ üstünde görünür.

Kelimeleri topluca düzeltmek için **Dosya › Kelimeleri Düzenle…** (⌘⇧K): yeniden adlandır, iki kelimeyi birleştir, kaldır.

## Yeni Mac'e geçiş

1. Eski Mac'te: **Dosya › Kütüphaneyi Yedekle…** (⌘⇧E). Tek bir `.markx` dosyası çıkar; kayıtlar, görseller, klasörler ve anahtar kelimeler içindedir.
2. Dosyayı yeni Mac'e taşı (AirDrop, USB, Drive).
3. Yeni Mac'te yukarıdaki kurulum satırını çalıştır.
4. `.markx` dosyasına çift tıkla (ya da **Dosya › Yedekten İçe Aktar…**).

## Kısayollar

| Kısayol | Ne yapar |
|---|---|
| ⌃⌥D | Çubuğu her yerde açar: yapıştır, yaz, bırak |
| ⌃⌥V | Panodakini kaydeder |
| ⌃⌥S | Ekrandan bölge alır |
| ⌘K | Kitaplıkta ara |
| ⌘ + kaydırma | Kürede yakınlaş, ızgarada kart boyutu |
| ⇧ + kaydırma | Kürede sağa sola git |
| ↑ ↓ ← → | Kartlar arasında gez, ↵ açar |

İlk üçü uygulamadan değiştirilebilir: **MarkX › Ayarlar…** (⌘,).

## Geliştirme

```bash
./scripts/build-app.sh   # build/MarkX.app üretir
./scripts/install.sh     # kaynaktan derleyip /Applications'a kurar
./scripts/package.sh     # yayın için build/MarkX.zip (Apple Silicon + Intel)
```

Kitaplık kurallarının otomatik testi (boş bir test kitaplığında): `BOOKMARKX_HOME=/tmp/markx-test build/MarkX.app/Contents/MacOS/MarkX --selftest`

Yeni sürüm yayımlamak: `./scripts/package.sh`, sonra `gh release create vX.Y build/MarkX.zip`. Kurulum satırı her zaman en son yayını indirir.

Kaynak `Sources/BookmarkX` altında (Swift hedefinin adı hâlâ BookmarkX; kullanıcının gördüğü ad MarkX). Veritabanı SQLite; ek bağımlılık yok.
