import AppKit
import ServiceManagement

/// The app used to be called MarkX. A copy updated from then is new inside but still sits in MarkX.app; the
/// first time it runs it steps out, its file is renamed, and it comes back as SaveX.app.
@MainActor
enum Rename {
    private static let loginKey = "rename.login"

    static func moveIfNeeded() {
        let environment = ProcessInfo.processInfo.environment
        guard !AppSettings.testing || environment["MARKX_RENAME"] != nil, !CommandLine.arguments.contains("--keep-name") else { return }
        let fm = FileManager.default
        let app = Bundle.main.bundleURL, folder = app.deletingLastPathComponent()
        let target = folder.appending(path: "SaveX.app")
        // Something called SaveX is there already: whatever it is, it is not ours to push aside.
        guard app.lastPathComponent == "MarkX.app", !app.path.contains("/AppTranslocation/"),
              fm.isWritableFile(atPath: folder.path), !fm.fileExists(atPath: target.path) else { return }
        // If the file will not move, the app opens where it was and leaves its name alone.
        let script = """
        for i in $(seq 1 100); do kill -0 "$1" 2>/dev/null || break; sleep 0.1; done
        if [ ! -e "$3" ] && mv "$2" "$3"; then [ -n "$MARKX_UPDATE_NO_OPEN" ] || open "$3"
        else [ -n "$MARKX_UPDATE_NO_OPEN" ] || open "$2" --args --keep-name; fi
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", "nohup /bin/bash -c \"$0\" bash \"$@\" >/dev/null 2>&1 &", script,
                             String(ProcessInfo.processInfo.processIdentifier), app.path, target.path]
        if !AppSettings.testing { UserDefaults.standard.set(SMAppService.mainApp.status == .enabled, forKey: loginKey) }
        guard (try? process.run()) != nil else { return }
        process.waitUntilExit()
        UserDefaults.standard.synchronize()
        exit(0)
    }

    /// Back under the new name: if it started with the Mac before, it still does.
    static func settle() {
        guard !AppSettings.testing, UserDefaults.standard.bool(forKey: loginKey) else { return }
        UserDefaults.standard.removeObject(forKey: loginKey)
        if SMAppService.mainApp.status != .enabled { AppSettings.shared.setLaunchAtLogin(true) }
    }
}
