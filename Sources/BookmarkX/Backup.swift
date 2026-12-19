import AppKit
import UniformTypeIdentifiers

/// Moving to another Mac: export the whole library as one file, import it there.
/// The file is a plain zip of the library folder (database + originals + thumbnails).
enum Backup {
    static let fileExtension = "markx"
    /// Backups made before the rename still open.
    static let legacyExtension = "bookmarkx"

    struct Failure: Error, CustomStringConvertible { let description: String }

    static var defaultName: String {
        let stamp = Date().formatted(.iso8601.year().month().day())
        return "MarkX \(stamp).\(fileExtension)"
    }

    /// Runs `ditto` off the main thread; it handles large libraries without loading them into memory.
    static func ditto(_ arguments: [String]) async throws {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = arguments
            let errors = Pipe()
            process.standardError = errors
            try process.run()
            let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                throw Failure(description: message.isEmpty ? "ditto \(process.terminationStatus)" : message)
            }
        }.value
    }

    // MARK: UI

    @MainActor
    static func exportWithPanel() {
        let panel = NSSavePanel()
        panel.title = "Kütüphaneyi Yedekle"
        panel.nameFieldStringValue = defaultName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            do {
                let count = try await LibraryStore.shared.exportLibrary(to: url)
                NSWorkspace.shared.activateFileViewerSelecting([url])
                alert("Yedek hazır", "\(count) kayıt tek dosyada. Yeni Mac'te MarkX'i kur, Dosya › Yedekten İçe Aktar ile bu dosyayı seç.")
            } catch {
                alert("Yedek alınamadı", "Dosya yazılamadı. Başka bir konum seçip yeniden dene.\n\nAyrıntı: \(error)")
            }
        }
    }

    @MainActor
    static func importWithPanel() {
        let panel = NSOpenPanel()
        panel.title = "Yedekten İçe Aktar"
        panel.allowedContentTypes = [UTType(filenameExtension: fileExtension), UTType(filenameExtension: legacyExtension), .zip].compactMap { $0 }
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            do {
                let outcome = try await LibraryStore.shared.importLibrary(from: url)
                alert("İçe aktarıldı", outcome.skipped == 0
                      ? "\(outcome.added) kayıt eklendi."
                      : "\(outcome.added) kayıt eklendi. \(outcome.skipped) kayıt sende zaten vardı, onlara dokunulmadı.")
            } catch {
                alert("İçe aktarılamadı", "Bu dosya bir MarkX yedeği değil ya da bozuk.\n\nAyrıntı: \(error)")
            }
        }
    }

    // MARK: Sharing a folder

    static func isPackage(_ url: URL) -> Bool {
        [fileExtension, legacyExtension].contains(url.pathExtension.lowercased())
    }

    @MainActor
    static func shareFolder(_ folder: Folder) {
        let panel = NSSavePanel()
        panel.title = "Klasörü Paylaş"
        panel.message = "Klasör tek dosya olur. Gönderdiğin kişi MarkX'te açıp bakar, isterse içe aktarır."
        panel.nameFieldStringValue = "\(folder.name).\(fileExtension)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            do {
                _ = try await LibraryStore.shared.exportFolder(folder.id, to: url)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                alert("Klasör paylaşılamadı", "Dosya yazılamadı. Başka bir konum seçip yeniden dene.\n\nAyrıntı: \(error)")
            }
        }
    }

    @MainActor
    static func openSharedWithPanel() {
        let panel = NSOpenPanel()
        panel.title = "Paylaşılan Klasörü Aç"
        panel.allowedContentTypes = [UTType(filenameExtension: fileExtension), UTType(filenameExtension: legacyExtension)].compactMap { $0 }
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        preview(url)
    }

    /// Opens the file over the library to look through; nothing is imported until the user says so.
    @MainActor
    static func preview(_ url: URL) {
        Task { @MainActor in
            do {
                let package = try await LibraryStore.shared.openPackage(url)
                LibraryStore.shared.sharedPreview?.discard()
                AppActions.showLibrary()
                LibraryStore.shared.sharedPreview = package
            } catch {
                alert("Dosya açılamadı", "Bu bir MarkX dosyası değil ya da bozuk.\n\nAyrıntı: \(error)")
            }
        }
    }

    @MainActor
    private static func alert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}
