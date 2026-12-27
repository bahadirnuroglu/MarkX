import AppKit
import ServiceManagement
import SwiftUI

/// The few things that are set once and then left alone: starting with the Mac, keeping a backup,
/// the browser extension, and knowing when there is a newer MarkX.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    /// True while running against a test library: nothing here should touch the real Mac then.
    static let testing = ProcessInfo.processInfo.environment["BOOKMARKX_HOME"] != nil

    @Published private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var autoBackup: Bool = UserDefaults.standard.object(forKey: "backup.auto") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoBackup, forKey: "backup.auto") }
    }
    @Published private(set) var backupFolder: URL = AppSettings.storedFolder
    @Published private(set) var lastBackup: Date? = UserDefaults.standard.object(forKey: "backup.last") as? Date
    @Published private(set) var newerVersion: String?
    /// What the newer version brings, a few short lines from its release note.
    @Published private(set) var updateNotes: [String] = UserDefaults.standard.stringArray(forKey: "update.notes") ?? []
    /// The version whose notice was put away with "Sonra": the strip does not come back for it.
    @Published private(set) var dismissedVersion: String? = UserDefaults.standard.string(forKey: "update.dismissed")
    /// The update is being fetched or put in place.
    @Published private(set) var updating = false
    @Published var message: String?

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    // MARK: Start with the Mac

    /// Shortcuts and the browser extension only work while MarkX is running, so it should be.
    func setLaunchAtLogin(_ on: Bool) {
        guard !Self.testing else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            message = nil
        } catch {
            message = "Mac açılışına eklenemedi. Sistem Ayarları › Genel › Giriş Öğeleri'nden MarkX'i elle ekleyebilirsin."
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Backup

    private static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "BookmarkX/Backups", directoryHint: .isDirectory)
    }

    private static var storedFolder: URL {
        UserDefaults.standard.string(forKey: "backup.folder").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultFolder
    }

    var backupFolderIsDefault: Bool { backupFolder.path == Self.defaultFolder.path }

    func chooseBackupFolder() {
        let panel = NSOpenPanel()
        panel.title = "Yedek klasörü"
        panel.message = "Başka bir diskte ya da eşitlenen bir klasörde (iCloud Drive, Dropbox) olursa bu Mac bozulsa da yedeğin kalır."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Seç"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.path, forKey: "backup.folder")
        backupFolder = url
        Task { await backUpNow() }
    }

    /// Once a week, quietly. The four newest are kept.
    func backUpIfDue() async {
        guard !Self.testing, autoBackup, LibraryStore.shared.total > 0 else { return }
        if let lastBackup, Date().timeIntervalSince(lastBackup) < 7 * 24 * 3600 { return }
        await backUpNow()
    }

    @discardableResult
    func backUpNow() async -> Bool {
        let fm = FileManager.default
        let stamp = Date().formatted(.iso8601.year().month().day())
        let file = backupFolder.appending(path: "MarkX otomatik yedek \(stamp).\(Backup.fileExtension)")
        do {
            try fm.createDirectory(at: backupFolder, withIntermediateDirectories: true)
            _ = try await LibraryStore.shared.exportLibrary(to: file, quietly: true)
            lastBackup = Date()
            UserDefaults.standard.set(lastBackup, forKey: "backup.last")
            let old = ((try? fm.contentsOfDirectory(at: backupFolder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix("MarkX otomatik yedek ") && $0.pathExtension == Backup.fileExtension }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
            for extra in old.dropFirst(4) { try? fm.removeItem(at: extra) }
            message = nil
            return true
        } catch {
            message = "Yedek yazılamadı. Klasöre erişilebildiğini kontrol et ya da başka bir klasör seç."
            return false
        }
    }

    // MARK: Updates

    /// Asks GitHub what the newest release is. Every few hours at most; says nothing about this Mac.
    /// Mostly the answer is "nothing new" (304), a few hundred bytes.
    func checkForUpdate() async {
        guard !Self.testing else { return }
        let defaults = UserDefaults.standard
        if let seen = defaults.string(forKey: "update.seen"), Self.isNewer(seen, than: Self.version) { newerVersion = seen }
        if let last = defaults.object(forKey: "update.checked") as? Date, Date().timeIntervalSince(last) < 3 * 3600 { return }
        guard let url = URL(string: "https://api.github.com/repos/bahadirnuroglu/MarkX/releases/latest") else { return }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let mark = defaults.string(forKey: "update.etag") { request.setValue(mark, forHTTPHeaderField: "If-None-Match") }
        guard let (data, answer) = try? await URLSession.shared.data(for: request), let response = answer as? HTTPURLResponse else { return }
        if response.statusCode == 304 { defaults.set(Date(), forKey: "update.checked"); return }
        guard response.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else { return }
        defaults.set(Date(), forKey: "update.checked")
        defaults.set(response.value(forHTTPHeaderField: "Etag"), forKey: "update.etag")
        let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        defaults.set(latest, forKey: "update.seen")
        updateNotes = Self.notes(from: json["body"] as? String ?? "")
        defaults.set(updateNotes, forKey: "update.notes")
        newerVersion = Self.isNewer(latest, than: Self.version) ? latest : nil
    }

    /// The first few lines of a release note, without its list marks and headings.
    static func notes(from body: String) -> [String] {
        body.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-*#•> \t")) }
            .map { $0.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "") }
            .filter { !$0.isEmpty && !$0.lowercased().hasPrefix("curl ") && !$0.hasPrefix("http") }
            .prefix(3).map { String($0) }
    }

    /// Debug: act as if this version had come out, to look at how it is announced.
    func pretendUpdate(_ version: String) {
        newerVersion = version
        updateNotes = ["Klasör sekmeleri fareyle kaydırılıyor", "Küre gerçek bir küre oldu"]
        dismissedVersion = nil
    }

    /// Whether the strip that announces the update should be up.
    var announcesUpdate: Bool { newerVersion != nil && (updating || dismissedVersion != newerVersion) }

    /// "Sonra": the strip goes away for this version; the arrow in the top bar stays.
    func dismissUpdate() {
        dismissedVersion = newerVersion
        UserDefaults.standard.set(newerVersion, forKey: "update.dismissed")
    }

    static var updateSource: URL {
        // (A test can point this at a file of its own.)
        ProcessInfo.processInfo.environment["MARKX_UPDATE_URL"].flatMap(URL.init(string:))
            ?? URL(string: "https://github.com/bahadirnuroglu/MarkX/releases/latest/download/MarkX.zip")!
    }

    /// One click: fetches the newest MarkX, checks it, puts it where this copy is, and opens it.
    /// Nothing happens without that click, and the library (which lives elsewhere) is not touched.
    /// MarkX only quits once the new copy is here and has been checked, so a failed download costs nothing.
    func installUpdate() async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        let fm = FileManager.default
        let app = Bundle.main.bundleURL
        let work = fm.temporaryDirectory.appending(path: "markx-update-\(UUID().uuidString)")
        func fail(_ why: String) {
            try? fm.removeItem(at: work)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Güncelleme yapılamadı"
            alert.informativeText = "\(why)\n\nİstersen Terminal'den de güncelleyebilirsin; komut:\n\(Self.updateCommand)"
            alert.addButton(withTitle: "Tamam")
            alert.addButton(withTitle: "Komutu kopyala")
            if alert.runModal() == .alertSecondButtonReturn { ItemActions.copy(string: Self.updateCommand) }
        }
        guard app.pathExtension == "app", fm.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            return fail("MarkX'in bulunduğu klasöre yazılamıyor (\(app.deletingLastPathComponent().path)).")
        }
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let zip = work.appending(path: "MarkX.zip")
            let (downloaded, response) = try await URLSession.shared.download(from: Self.updateSource)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 { return fail("İndirme başarısız oldu (\(http.statusCode)).") }
            try fm.moveItem(at: downloaded, to: zip)
            try await Backup.ditto(["-x", "-k", zip.path, work.appending(path: "out").path])
        } catch {
            return fail("İndirilemedi: \(error.localizedDescription)")
        }
        let fresh = work.appending(path: "out/MarkX.app")
        guard let info = NSDictionary(contentsOf: fresh.appending(path: "Contents/Info.plist")),
              let version = info["CFBundleShortVersionString"] as? String,
              fm.isExecutableFile(atPath: fresh.appending(path: "Contents/MacOS/MarkX").path) else {
            return fail("İndirilen dosyada MarkX bulunamadı.")
        }
        guard Self.isNewer(version, than: Self.version) else { return fail("İndirilen sürüm (\(version)) sendekinden yeni değil.") }
        // The swap happens after this copy has quit, so it is done by a small script that outlives it:
        // wait for MarkX to be gone, set the old copy aside, put the new one in, and only then drop the
        // old one (if the new one cannot be put in, the old one comes back).
        let script = """
        APP="$1"; PID="$2"; NEW="$3"; WORK="$4"
        for i in $(seq 1 100); do kill -0 "$PID" 2>/dev/null || break; sleep 0.1; done
        # Still running (it was kept open): leave everything as it is, to be offered again next time.
        if kill -0 "$PID" 2>/dev/null; then rm -rf "$WORK"; exit 1; fi
        rm -rf "$APP.eski"
        mv "$APP" "$APP.eski" || exit 1
        if ditto "$NEW" "$APP"; then
          xattr -dr com.apple.quarantine "$APP" 2>/dev/null
          rm -rf "$APP.eski"
          EXT="$HOME/MarkX Extension"
          if [ -d "$EXT" ] && [ -z "$MARKX_UPDATE_NO_OPEN" ]; then rm -rf "$EXT"; ditto "$APP/Contents/Resources/Extension" "$EXT"; fi
        else
          rm -rf "$APP"; mv "$APP.eski" "$APP"
        fi
        rm -rf "$WORK"
        [ -z "$MARKX_UPDATE_NO_OPEN" ] && open "$APP"
        exit 0
        """
        let file = work.appending(path: "swap.sh")
        guard (try? script.write(to: file, atomically: true, encoding: .utf8)) != nil else { return fail("Güncelleme hazırlanamadı.") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        // Started through `nohup … &` so it is nobody's child when MarkX goes.
        process.arguments = ["-c", "nohup /bin/bash \"$0\" \"$@\" >/dev/null 2>&1 &", file.path, app.path,
                             String(ProcessInfo.processInfo.processIdentifier), fresh.path, work.path]
        guard (try? process.run()) != nil else { return fail("Güncelleme başlatılamadı.") }
        UserDefaults.standard.removeObject(forKey: "update.dismissed")
        // An open sheet makes the app decline to quit, and the old version would stay up.
        for window in NSApp.windows { if let sheet = window.attachedSheet { window.endSheet(sheet) } }
        NSApp.terminate(nil)
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(x.count, y.count) {
            let p = index < x.count ? x[index] : 0, q = index < y.count ? y[index] : 0
            if p != q { return p > q }
        }
        return false
    }

    static let updateCommand = "curl -fsSL https://raw.githubusercontent.com/bahadirnuroglu/MarkX/main/scripts/get.sh | bash"

    func showUpdate() {
        guard let newerVersion else { return }
        let alert = NSAlert()
        alert.messageText = "MarkX \(newerVersion) çıktı"
        let news = updateNotes.isEmpty ? "" : "\n\n" + updateNotes.map { "• " + $0 }.joined(separator: "\n")
        alert.informativeText = "Sende \(Self.version) var. Güncelle dersen MarkX yeni sürümü indirir, yerine koyar ve yeniden açılır. Kitaplığına dokunulmaz." + news
        alert.addButton(withTitle: "Güncelle")
        alert.addButton(withTitle: "Sonra")
        if alert.runModal() == .alertFirstButtonReturn {
            Task { await installUpdate() }
        }
    }
}

/// Getting the browser extension in: it can't install itself, so this does everything up to the last click.
@MainActor
enum ExtensionHelp {
    static var folder: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "MarkX Extension", directoryHint: .isDirectory) }

    static func install() {
        let fm = FileManager.default
        // Chrome loads it from a normal folder, so the copy inside the app is put in the home folder.
        if let bundled = Bundle.main.resourceURL?.appending(path: "Extension", directoryHint: .isDirectory),
           fm.fileExists(atPath: bundled.path) {
            try? fm.removeItem(at: folder)
            try? fm.copyItem(at: bundled, to: folder)
        }
        guard fm.fileExists(atPath: folder.path) else {
            let alert = NSAlert()
            alert.messageText = "Eklenti dosyaları bulunamadı"
            alert.informativeText = "MarkX'i kurulum satırıyla yeniden kur; eklenti onunla birlikte gelir."
            alert.runModal()
            return
        }
        ItemActions.copy(string: "chrome://extensions")
        NSWorkspace.shared.activateFileViewerSelecting([folder])
        let alert = NSAlert()
        alert.messageText = "Tarayıcı eklentisini kur"
        alert.informativeText = """
        Chrome, Dia, Arc, Brave ve Edge'de çalışır. Klasör Finder'da açıldı, adres de panoya kopyalandı:

        1. Tarayıcının adres çubuğuna yapıştır (chrome://extensions) ve Enter'a bas.
        2. Sağ üstteki “Developer mode” anahtarını aç.
        3. “Load unpacked”e bas ve Finder'da seçili duran “MarkX Extension” klasörünü seç.

        Sonra herhangi bir sayfada, linkte ya da görselde sağ tık › MarkX'e Kaydet.
        """
        alert.addButton(withTitle: "Tamam")
        alert.runModal()
    }
}

/// ⌘, — shortcuts on top, then the things above.
struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var canCapture = Screenshot.allowed

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShortcutsView()
            Divider().opacity(0.4).padding(.horizontal, 22)
            VStack(alignment: .leading, spacing: 16) {
                row("Mac açılınca başlat", "Kısayollar ve tarayıcı eklentisi yalnızca MarkX açıkken çalışır.") {
                    Toggle("", isOn: Binding(get: { settings.launchAtLogin }, set: { settings.setLaunchAtLogin($0) }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                row("Haftalık otomatik yedek", backupLine) {
                    Toggle("", isOn: $settings.autoBackup).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                HStack(spacing: 8) {
                    small("Klasörü değiştir…") { settings.chooseBackupFolder() }
                    small("Şimdi yedekle") { Task { await settings.backUpNow() } }
                    small("Klasörü göster") {
                        try? FileManager.default.createDirectory(at: settings.backupFolder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(settings.backupFolder)
                    }
                }
                .padding(.top, -6)
                row("Ekran görüntüsü izni", canCapture
                    ? "Verildi. \(Shortcuts.shared.display(.screenshot)) ile ekrandan seçtiğin bölge kaydedilir."
                    : "Verilmedi. İzin olmadan ekran görüntüsünde yalnızca masaüstü resmi çıkar.") {
                    if canCapture {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary)
                    } else {
                        small("İzin ver…") { Screenshot.ask(); canCapture = Screenshot.allowed }
                    }
                }
                row("Tarayıcı eklentisi", "Sağ tıkla kaydet; bir panonun ya da koleksiyonun tamamını tek seferde al.") {
                    small("Kur…") { ExtensionHelp.install() }
                }
                row("Sürüm \(AppSettings.version)", settings.newerVersion.map { version in
                    settings.updating ? "\(version) indiriliyor…" : (["\(version) çıktı."] + settings.updateNotes).joined(separator: " ")
                } ?? "Güncelsin.") {
                    if settings.newerVersion != nil { small("Güncelle…") { settings.showUpdate() } }
                }
                if let message = settings.message {
                    Text(message).font(.system(size: 11)).foregroundStyle(Color(red: 1, green: 0.78, blue: 0.35))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
        }
        .frame(width: 460)
        // Given in System Settings, outside this window: look again on the way back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            canCapture = Screenshot.allowed
        }
    }

    private var backupLine: String {
        let place = settings.backupFolderIsDefault ? "Bu Mac'te saklanıyor; başka bir disk ya da eşitlenen bir klasör seçersen Mac bozulsa da kalır."
            : settings.backupFolder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        guard let last = settings.lastBackup else { return "Henüz alınmadı. " + place }
        let when = last.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: "tr_TR")))
        return "Son yedek: \(when). " + place
    }

    private func row(_ title: String, _ detail: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            trailing()
        }
    }

    private func small(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12).frame(height: 26)
                .background(Capsule().fill(Color.white.opacity(0.12)))
                .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
    }
}
