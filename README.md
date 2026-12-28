# SaveX

Tasarım ekibi için Mac'te çalışan yer imi ve ilham kitaplığı. Link, görsel, dosya ve not kaydedersin; anahtar kelimeyle ya da renkle anında bulursun. Her şey bu Mac'te durur: bulut yok, hesap yok.

## Kurulum

macOS 14 ya da üstü gerekir. Terminal'i aç, şu satırı yapıştır:

```bash
curl -fsSL https://raw.githubusercontent.com/bahadirnuroglu/MarkX/main/scripts/get.sh | bash
```

Hazır uygulamayı indirir, `/Applications/SaveX.app` olarak kurar ve açar; sonra Spotlight'ta “SaveX” yazınca çıkar. Xcode ya da başka bir şey kurmak gerekmez. `/Applications` klasörüne yazamayan bir hesapta `~/Applications` altına kurar.

Güncelleme: yeni sürüm çıkınca SaveX açılışta haber verir; “Güncelle” yeni sürümü indirir, yerine koyar ve uygulamayı yeniden açar (1.3 ve sonrası). Aynı satırı yeniden çalıştırmak da günceller.

Uygulamanın yaptığı her şey, kısa bölümler halinde: menüden **Yardım › SaveX Rehberi** (⌘?).

Kitaplığın `~/Library/Application Support/BookmarkX/` altında durur; kurulum ve güncelleme ona dokunmaz.

## X ve Pinterest'ten almak

**X yer işaretleri:** **Dosya › X Yer İşaretlerini Al…**, açılan pencerede X'e bir kez giriş yap ve **Yer İşaretlerini Al**'a bas. Liste sonuna kadar okunur; görselli gönderiler görselleriyle, yalnızca yazı olanlar metniyle gelir. Sonrasında **X'ten Yenileri Getir** (⌘⇧X) yeter: telefonda yer işaretine eklediklerini birkaç saniyede alır, bildiklerine gelince durur.

**Pinterest:** herkese açık bir pano ya da profilin linkini çubuğa yapıştır, Enter.

## Ayarlar (⌘,)

- **Kısayollar:** üçü de değiştirilebilir.
- **Mac açılınca başlat:** kısayollar yalnızca SaveX açıkken çalışır.
- **Haftalık otomatik yedek:** son dört yedek saklanır. Varsayılan klasör bu Mac'tedir; başka bir disk ya da eşitlenen bir klasör seçersen Mac bozulsa da yedeğin kalır.
- **Sürüm:** yeni sürüm çıkınca burada ve ana pencerenin sağ üstünde görünür.

Kelimeleri topluca düzeltmek için **Dosya › Kelimeleri Düzenle…** (⌘⇧K): yeniden adlandır, iki kelimeyi birleştir, kaldır.

## Yeni Mac'e geçiş

1. Eski Mac'te: **Dosya › Kütüphaneyi Yedekle…** (⌘⇧E). Tek bir `.savex` dosyası çıkar; kayıtlar, görseller, klasörler ve anahtar kelimeler içindedir.
2. Dosyayı yeni Mac'e taşı (AirDrop, USB, Drive).
3. Yeni Mac'te yukarıdaki kurulum satırını çalıştır.
4. `.savex` dosyasına çift tıkla (ya da **Dosya › Yedekten İçe Aktar…**). Eski `.markx` yedekleri de açılır.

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

İlk üçü uygulamadan değiştirilebilir: **SaveX › Ayarlar…** (⌘,).

## Geliştirme

```bash
./scripts/build-app.sh   # build/SaveX.app üretir
./scripts/install.sh     # kaynaktan derleyip /Applications'a kurar
./scripts/package.sh     # yayın için build/MarkX.zip (Apple Silicon + Intel)
```

Kitaplık kurallarının otomatik testi (boş bir test kitaplığında): `BOOKMARKX_HOME=/tmp/markx-test build/SaveX.app/Contents/MacOS/MarkX --selftest`

Yeni sürüm yayımlamak: `./scripts/package.sh`, sonra `gh release create vX.Y build/MarkX.zip`. Kurulum satırı her zaman en son yayını indirir.

Kaynak `Sources/BookmarkX` altında (Swift hedefinin adı hâlâ BookmarkX; kullanıcının gördüğü ad SaveX). Uygulamanın önceki adı MarkX'ti; eski kopyalar güncellemeyi bu adla aradığı için yayın dosyası `MarkX.zip` olarak kalır, uygulama ilk açılışta `SaveX.app` olur. Veritabanı SQLite; ek bağımlılık yok.
