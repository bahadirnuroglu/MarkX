import AppKit
import ServiceManagement
import SwiftUI

/// The few things that are set once and then left alone: starting with the Mac, keeping a backup,
/// the browser extension, and knowing when there is a newer SaveX.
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
    /// Asking right now whether there is a newer version, and whether the last time brought no answer.
    @Published private(set) var checking = false
    @Published private(set) var checkFailed = false
    @Published var message: String?

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    // MARK: Start with the Mac

    /// Shortcuts and the browser extension only work while SaveX is running, so it should be.
    func setLaunchAtLogin(_ on: Bool) {
        guard !Self.testing else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            message = nil
        } catch {
            message = "Mac açılışına eklenemedi. Sistem Ayarları › Genel › Giriş Öğeleri'nden SaveX'i elle ekleyebilirsin."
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
        let file = backupFolder.appending(path: "SaveX otomatik yedek \(stamp).\(Backup.fileExtension)")
        do {
            try fm.createDirectory(at: backupFolder, withIntermediateDirectories: true)
            _ = try await LibraryStore.shared.exportLibrary(to: file, quietly: true)
            lastBackup = Date()
            UserDefaults.standard.set(lastBackup, forKey: "backup.last")
            let old = ((try? fm.contentsOfDirectory(at: backupFolder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.contains(" otomatik yedek ") && Backup.isPackage($0) }
                // By the date in the name: the older ones carry the app's earlier name.
                .sorted { $0.deletingPathExtension().lastPathComponent.suffix(10) > $1.deletingPathExtension().lastPathComponent.suffix(10) }
            for extra in old.dropFirst(4) { try? fm.removeItem(at: extra) }
            message = nil
            return true
        } catch {
            message = "Yedek yazılamadı. Klasöre erişilebildiğini kontrol et ya da başka bir klasör seç."
            return false
        }
    }

    // MARK: Updates

    /// Asks GitHub what the newest release is, unless it was asked less than `patience` seconds ago; says
    /// nothing about this Mac. Only the release page's address is asked for (it ends in the version), which is
    /// small and, unlike the API, not limited to 60 an hour for a whole office. The API is asked once per
    /// new version, for its notes.
    func checkForUpdate(patience: TimeInterval = 3600) async {
        guard !Self.testing || ProcessInfo.processInfo.environment["MARKX_UPDATE_CHECK"] != nil, !checking else { return }
        let defaults = UserDefaults.standard
        let seen = defaults.string(forKey: "update.seen")
        if let seen, Self.isNewer(seen, than: Self.version) { newerVersion = seen }
        if let last = defaults.object(forKey: "update.checked") as? Date, (0..<patience).contains(Date().timeIntervalSince(last)) { return }
        checking = true
        checkFailed = true
        defer { checking = false }
        var request = URLRequest(url: Self.latestPage, timeoutInterval: 15)
        request.httpMethod = "HEAD"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let answer = try? await URLSession.shared.data(for: request).1 as? HTTPURLResponse, answer.statusCode == 200,
              let tag = answer.url?.lastPathComponent, tag.hasPrefix("v"), tag.dropFirst().first?.isNumber == true else { return }
        checkFailed = false
        defaults.set(Date(), forKey: "update.checked")
        let latest = String(tag.dropFirst())
        if latest != seen {
            updateNotes = await Self.fetchNotes(tag)
            defaults.set(updateNotes, forKey: "update.notes")
            defaults.set(latest, forKey: "update.seen")
        }
        newerVersion = Self.isNewer(latest, than: Self.version) ? latest : nil
    }

    private static var latestPage: URL {
        // (A test can point this at a page of its own.)
        ProcessInfo.processInfo.environment["MARKX_UPDATE_PAGE"].flatMap(URL.init(string:))
            ?? URL(string: "https://github.com/bahadirnuroglu/MarkX/releases/latest")!
    }

    /// What the version brings. Without an answer it is announced all the same, just without a line about it.
    private static func fetchNotes(_ tag: String) async -> [String] {
        guard let url = URL(string: "https://api.github.com/repos/bahadirnuroglu/MarkX/releases/tags/\(tag)") else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, answer) = try? await URLSession.shared.data(for: request), (answer as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return notes(from: json["body"] as? String ?? "")
    }

    private var lookout: Timer?

    /// While SaveX runs, a new version is noticed within minutes of coming out.
    func watchForUpdates() {
        let every = ProcessInfo.processInfo.environment["MARKX_UPDATE_EVERY"].flatMap(Double.init) ?? 300
        let timer = Timer(timeInterval: every, repeats: true) { _ in
            Task { @MainActor in await AppSettings.shared.checkForUpdate(patience: every / 2) }
        }
        // Loosely timed, so the Mac can do it together with something else.
        timer.tolerance = every / 5
        RunLoop.main.add(timer, forMode: .common)
        lookout = timer
        Task { await checkForUpdate(patience: 0) }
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

    /// One click: fetches the newest SaveX, checks it, puts it where this copy is, and opens it.
    /// Nothing happens without that click, and the library (which lives elsewhere) is not touched.
    /// SaveX only quits once the new copy is here and has been checked, so a failed download costs nothing.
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
            return fail("SaveX'in bulunduğu klasöre yazılamıyor (\(app.deletingLastPathComponent().path)).")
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
        // The download keeps the app's earlier name inside: copies from before the rename look for exactly that.
        let fresh = work.appending(path: "out/MarkX.app")
        guard let info = NSDictionary(contentsOf: fresh.appending(path: "Contents/Info.plist")),
              let version = info["CFBundleShortVersionString"] as? String,
              fm.isExecutableFile(atPath: fresh.appending(path: "Contents/MacOS/MarkX").path) else {
            return fail("İndirilen dosyada SaveX bulunamadı.")
        }
        guard Self.isNewer(version, than: Self.version) else { return fail("İndirilen sürüm (\(version)) sendekinden yeni değil.") }
        // The swap happens after this copy has quit, so it is done by a small script that outlives it:
        // wait for SaveX to be gone, set the old copy aside, put the new one in, and only then drop the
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
        // Started through `nohup … &` so it is nobody's child when SaveX goes.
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
        alert.messageText = "SaveX \(newerVersion) çıktı"
        let news = updateNotes.isEmpty ? "" : "\n\n" + updateNotes.map { "• " + $0 }.joined(separator: "\n")
        alert.informativeText = "Sende \(Self.version) var. Güncelle dersen SaveX yeni sürümü indirir, yerine koyar ve yeniden açılır. Kitaplığına dokunulmaz." + news
        alert.addButton(withTitle: "Güncelle")
        alert.addButton(withTitle: "Sonra")
        if alert.runModal() == .alertFirstButtonReturn {
            Task { await installUpdate() }
        }
    }
}

/// ⌘, — three small groups: the shortcuts, how SaveX runs, the backup. Each row is its name and its control;
/// what more there is to say is in the tooltip.
struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ShortcutsView()
            SettingsGroup("Genel") {
                SettingsRow("Mac açılınca başlat") {
                    Toggle("", isOn: Binding(get: { settings.launchAtLogin }, set: { settings.setLaunchAtLogin($0) }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                .help("Kısayollar yalnızca SaveX açıkken çalışır.")
            }
            SettingsGroup("Yedek", note: settings.message ?? (settings.backupFolderIsDefault ? "Mac bozulursa bu yedek de gider. Başka bir disk ya da eşitlenen bir klasör daha güvenli." : nil),
                          warns: settings.message != nil) {
                SettingsRow("Her hafta yedekle") {
                    Toggle("", isOn: $settings.autoBackup).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                SettingsLine()
                SettingsRow("Son yedek", value: lastBackup) {
                    SettingsButton("Şimdi yedekle") { Task { await settings.backUpNow() } }
                }
                SettingsLine()
                SettingsRow("Klasör", value: folder) {
                    SettingsButton("Göster") {
                        try? FileManager.default.createDirectory(at: settings.backupFolder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(settings.backupFolder)
                    }
                    SettingsButton("Değiştir…") { settings.chooseBackupFolder() }
                }
            }
            HStack(spacing: 10) {
                Text(version).font(.system(size: 11)).foregroundStyle(.tertiary)
                if settings.newerVersion == nil {
                    SettingsButton("Güncelleme denetle") { Task { await settings.checkForUpdate(patience: 0) } }
                        .disabled(settings.checking)
                } else if !settings.updating {
                    SettingsButton("Güncelle…") { settings.showUpdate() }
                }
            }
            // What it says below the settings should be true when they are opened.
            .task { await settings.checkForUpdate(patience: 30) }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 22)
        .padding(.top, 16)
        .padding(.bottom, 18)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var version: String {
        guard let newer = settings.newerVersion else {
            return "SaveX \(AppSettings.version) · " + (settings.checking ? "Bakılıyor…" : settings.checkFailed ? "Şu an bakılamadı" : "Güncel")
        }
        return settings.updating ? "SaveX \(newer) indiriliyor…" : "SaveX \(AppSettings.version) · \(newer) çıktı"
    }

    private var lastBackup: String {
        guard let last = settings.lastBackup else { return "Henüz yok" }
        return last.formatted(Date.FormatStyle(date: .omitted, time: .omitted, locale: Locale(identifier: "tr_TR")).day().month(.wide))
    }

    private var folder: String { settings.backupFolderIsDefault ? "Bu Mac" : settings.backupFolder.lastPathComponent }
}

/// A titled card of rows. `note` stands under it, for what has to be known or has gone wrong.
struct SettingsGroup<Rows: View>: View {
    let title: String
    var action: (title: String, run: () -> Void)?
    var note: String?
    var warns = false
    @ViewBuilder let rows: Rows

    init(_ title: String, action: (String, () -> Void)? = nil, note: String? = nil, warns: Bool = false, @ViewBuilder rows: () -> Rows) {
        self.title = title
        self.action = action.map { (title: $0.0, run: $0.1) }
        (self.note, self.warns, self.rows) = (note, warns, rows())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if let action {
                    Button(action.title, action: action.run).buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            VStack(spacing: 0) { rows }
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.06)))
            if let note {
                Text(note).font(.system(size: 11))
                    .foregroundStyle(warns ? AnyShapeStyle(Color(red: 1, green: 0.78, blue: 0.35)) : AnyShapeStyle(.tertiary))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
            }
        }
    }
}

struct SettingsRow<Control: View>: View {
    let title: String
    var value: String?
    @ViewBuilder let control: Control

    init(_ title: String, value: String? = nil, @ViewBuilder control: () -> Control) {
        (self.title, self.value, self.control) = (title, value, control())
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 13, weight: .medium))
            Spacer(minLength: 8)
            if let value { Text(value).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).padding(.trailing, 2) }
            control
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .contentShape(Rectangle())
    }
}

struct SettingsLine: View {
    var body: some View { Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1).padding(.leading, 14) }
}

struct SettingsButton: View {
    let title: String
    var warns = false
    let action: () -> Void

    init(_ title: String, warns: Bool = false, action: @escaping () -> Void) { (self.title, self.warns, self.action) = (title, warns, action) }

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(warns ? Color(red: 1, green: 0.78, blue: 0.35) : .white)
                .padding(.horizontal, 12).frame(height: 26)
                .background(Capsule().fill(Color.white.opacity(0.12)))
                .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
    }
}
