# MarkX

Tasarım ekibi için Mac'te çalışan yer imi ve ilham kitaplığı. Link, görsel, dosya ve not kaydedersin; anahtar kelimeyle ya da renkle anında bulursun. Her şey bu Mac'te durur: bulut yok, hesap yok.

## Kurulum

macOS 14 ya da üstü gerekir. Terminal'i aç, şu satırı yapıştır:

```bash
curl -fsSL https://raw.githubusercontent.com/bahadirnuroglu/MarkX/main/scripts/get.sh | bash
```

Hazır uygulamayı indirir, `/Applications/MarkX.app` olarak kurar ve açar. Xcode ya da başka bir şey kurmak gerekmez. Güncellemek için aynı satırı yeniden çalıştır.

Kitaplığın `~/Library/Application Support/BookmarkX/` altında durur; kurulum ve güncelleme ona dokunmaz.

## Tarayıcı eklentisi

Chrome, Dia, Arc, Brave ve Edge'de çalışır.

1. `chrome://extensions` aç.
2. **Developer mode**'u aç.
3. **Load unpacked** ile ev klasöründeki `MarkX Extension` klasörünü seç (kurulum oraya koyar).

Sonra herhangi bir sayfada, linkte ya da görselde sağ tık › **Save to MarkX**. Bir Pinterest panosunun ya da Cosmos koleksiyonunun tamamı için MarkX ikonuna sağ tık › **Save all images on this page** (⌥⇧A).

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

Üçü de uygulamadan değiştirilebilir: **MarkX › Kısayollar…** (⌘,).

## Geliştirme

```bash
./scripts/build-app.sh   # build/MarkX.app üretir
./scripts/install.sh     # kaynaktan derleyip /Applications'a kurar
./scripts/package.sh     # yayın için build/MarkX.zip (Apple Silicon + Intel)
```

Yeni sürüm yayımlamak: `./scripts/package.sh`, sonra `gh release create vX.Y build/MarkX.zip`. Kurulum satırı her zaman en son yayını indirir.

Kaynak `Sources/BookmarkX` altında (Swift hedefinin adı hâlâ BookmarkX; kullanıcının gördüğü ad MarkX). Veritabanı SQLite; ek bağımlılık yok.
