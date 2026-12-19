# MarkX

Tasarım ekibi için Mac'te çalışan yer imi ve ilham kitaplığı. Link, görsel, dosya ve not kaydedersin; anahtar kelimeyle ya da renkle anında bulursun. Her şey bu Mac'te durur: bulut yok, hesap yok.

## Kurulum

macOS 14 ya da üstü gerekir. Terminal'de:

```bash
git clone https://github.com/bahadirnuroglu/MarkX.git MarkX
cd MarkX
./scripts/install.sh
```

Depo gizli; klonlamak için o GitHub hesabına erişimin olmalı (`gh auth login` ya da tarayıcıdan giriş).

Betik uygulamayı bu Mac'te derler, `/Applications/MarkX.app` olarak kurar ve açar. "Swift bulunamadı" derse önce `xcode-select --install` çalıştır.

Güncellemek için:

```bash
git pull
./scripts/install.sh
```

Kitaplığın `~/Library/Application Support/BookmarkX/` altında durur; kurulum ve güncelleme ona dokunmaz.

## Tarayıcı eklentisi

Chrome, Dia, Arc, Brave ve Edge'de çalışır.

1. `chrome://extensions` aç.
2. **Developer mode**'u aç.
3. **Load unpacked** ile bu klasördeki `Extension` klasörünü seç.

Sonra herhangi bir sayfada, linkte ya da görselde sağ tık › **Save to MarkX**. Bir Pinterest panosunun ya da Cosmos koleksiyonunun tamamı için MarkX ikonuna sağ tık › **Save all images on this page** (⌥⇧A).

## Yeni Mac'e geçiş

1. Eski Mac'te: **Dosya › Kütüphaneyi Yedekle…** (⌘⇧E). Tek bir `.markx` dosyası çıkar; kayıtlar, görseller, klasörler ve anahtar kelimeler içindedir.
2. Dosyayı yeni Mac'e taşı (AirDrop, USB, Drive).
3. Yeni Mac'te yukarıdaki kurulumu yap.
4. **Dosya › Yedekten İçe Aktar…** ile `.markx` dosyasını seç.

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
```

Kaynak `Sources/BookmarkX` altında (Swift hedefinin adı hâlâ BookmarkX; kullanıcının gördüğü ad MarkX). Veritabanı SQLite; ek bağımlılık yok.
