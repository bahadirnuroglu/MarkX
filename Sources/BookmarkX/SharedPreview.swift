import AppKit
import SwiftUI

/// A shared folder (or a backup) unpacked into a temporary place, so it can be looked
/// through without touching the library.
final class SharedPackage: Identifiable {
    let id = UUID()
    let staging: URL
    let name: String
    /// False for a whole-library backup, which can hold several folders or none.
    let isFolder: Bool
    let items: [Item]
    private var images: [String: NSImage] = [:]

    init(staging: URL, name: String, isFolder: Bool, items: [Item]) {
        self.staging = staging
        self.name = name
        self.isFolder = isFolder
        self.items = items
    }

    func thumb(_ item: Item) -> NSImage? {
        guard let name = item.thumbName else { return nil }
        if let cached = images[name] { return cached }
        let image = NSImage(contentsOf: staging.appending(path: "thumbs/\(name)"))
        images[name] = image
        return image
    }

    /// The original for images, otherwise the preview picture.
    func fullImage(_ item: Item) -> NSImage? {
        if item.kind == .image, let name = item.fileName,
           let image = NSImage(contentsOf: staging.appending(path: "files/\(name)")) { return image }
        return thumb(item)
    }

    func discard() { try? FileManager.default.removeItem(at: staging) }
}

/// Look first, then take all of it, some of it, or nothing.
struct SharedPreview: View {
    let package: SharedPackage
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<Item.ID> = []
    @State private var known: Set<Item.ID> = []
    @State private var failure: String?
    /// The item opened to look at closely; nil shows the list.
    @State private var openID: Item.ID?

    private var fresh: [Item] { package.items.filter { !known.contains($0.id) } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.4)
            if package.items.isEmpty {
                Text("Bu dosyada kayıt yok.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let item = package.items.first(where: { $0.id == openID }) {
                SharedItemView(item: item, image: package.fullImage(item), known: known.contains(item.id),
                               selected: chosen.contains(item.id),
                               position: "\((package.items.firstIndex(of: item) ?? 0) + 1) / \(package.items.count)",
                               back: { openID = nil }, step: step, toggle: { toggle(item) })
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 240), spacing: 12)], spacing: 12) {
                        ForEach(package.items) { item in
                            SharedCard(item: item, image: package.thumb(item), known: known.contains(item.id),
                                       selected: chosen.contains(item.id), open: { openID = item.id }, toggle: { toggle(item) })
                        }
                    }
                    .padding(18)
                }
            }
            Divider().opacity(0.4)
            footer
        }
        .frame(width: 920, height: 660)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .onAppear {
            known = Set(package.items.filter(store.has).map(\.id))
            chosen = Set(fresh.map(\.id))
        }
        .onDisappear { package.discard() }
    }

    private func toggle(_ item: Item) {
        guard !known.contains(item.id) else { return }
        if chosen.contains(item.id) { chosen.remove(item.id) } else { chosen.insert(item.id) }
    }

    private func step(_ delta: Int) {
        guard let index = package.items.firstIndex(where: { $0.id == openID }) else { return }
        let next = index + delta
        if package.items.indices.contains(next) { openID = package.items[next].id }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: package.isFolder ? "folder" : "shippingbox")
                .font(.system(size: 18, weight: .medium))
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.white.opacity(0.1)))
            VStack(alignment: .leading, spacing: 2) {
                Text(package.name).font(.system(size: 17, weight: .bold)).lineLimit(1)
                Text(summary).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            if fresh.count > 1 {
                Button(chosen.count == fresh.count ? "Seçimi kaldır" : "Hepsini seç") {
                    chosen = chosen.count == fresh.count ? [] : Set(fresh.map(\.id))
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    private var summary: String {
        let kind = package.isFolder ? "Paylaşılan klasör" : "Yedek"
        let have = known.isEmpty ? "" : ", \(known.count) tanesi sende zaten var"
        return "\(kind) · \(package.items.count) kayıt\(have). Bakman hiçbir şeyi kütüphanene eklemez."
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let failure {
                Text(failure).font(.system(size: 12)).foregroundStyle(Color(red: 1, green: 0.78, blue: 0.35))
            } else if package.isFolder {
                Text("İçe aktardıkların “\(package.name)” klasörüne girer.")
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
            }
            Spacer()
            Button("Kapat") { dismiss() }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .keyboardShortcut(openID == nil ? KeyboardShortcut.cancelAction : nil)
            Button(action: importChosen) {
                Text(chosen.isEmpty ? "İçe aktar" : "\(chosen.count) kaydı içe aktar")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .frame(height: 34)
                    .background(Capsule().fill(Color.white.opacity(chosen.isEmpty ? 0.35 : 1)))
            }
            .buttonStyle(.plain)
            .disabled(chosen.isEmpty)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func importChosen() {
        guard store.busy == nil else { return }
        Task { @MainActor in
            do {
                _ = try await store.importPackage(package, only: chosen)
                if package.isFolder, let folder = store.folders.first(where: { TextFold.fold($0.name) == TextFold.fold(package.name) }) {
                    store.folderFilter = folder.id
                }
                dismiss()
            } catch {
                failure = "İçe aktarılamadı. Dosyayı yeniden açıp dene."
            }
        }
    }
}

private struct SharedCard: View {
    let item: Item
    let image: NSImage?
    let known: Bool
    let selected: Bool
    let open: () -> Void
    let toggle: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                Group {
                    if let image {
                        Color.white.overlay(Image(nsImage: image).resizable().scaledToFill())
                    } else if item.kind == .note {
                        Text(item.note).font(.system(size: 11)).lineLimit(5).padding(10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(Color.white.opacity(0.07))
                    } else {
                        Image(systemName: item.kind.symbol).font(.system(size: 22, weight: .light)).foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.white.opacity(0.07))
                    }
                }
                .frame(height: 116)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(item.displayTitle).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(known ? "Sende zaten var" : (item.keywords.isEmpty ? (item.host ?? item.kind.singular) : item.keywords.joined(separator: ", ")))
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(selected ? 0.85 : 0.08), lineWidth: selected ? 2 : 1))
            .opacity(known ? 0.5 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Aç ve incele")
        .accessibilityLabel("\(item.displayTitle), aç")
        .overlay(alignment: .topTrailing) {
            SelectionMark(known: known, selected: selected, action: toggle).padding(13)
        }
    }
}

/// The round tick: picks the item for import without opening it.
private struct SelectionMark: View {
    let known: Bool
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: known ? "checkmark.circle" : (selected ? "checkmark.circle.fill" : "circle"))
                .font(.system(size: 20, weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.white, Color.black.opacity(0.75))
                .background(Circle().fill(Color.black.opacity(selected || known ? 0 : 0.35)).padding(1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(known)
        .help(known ? "Sende zaten var" : (selected ? "İçe aktarılacaklardan çıkar" : "İçe aktarılacaklara ekle"))
        .accessibilityLabel(known ? "Sende zaten var" : (selected ? "Seçili, çıkar" : "Seç"))
    }
}

/// One shared item, opened: everything about it can be read and used without importing it.
private struct SharedItemView: View {
    let item: Item
    let image: NSImage?
    let known: Bool
    let selected: Bool
    let position: String
    let back: () -> Void
    let step: (Int) -> Void
    let toggle: () -> Void

    private var link: URL? { item.url.flatMap(URL.init(string:)) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Button(action: back) {
                        Label("Listeye dön", systemImage: "chevron.left").font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12).frame(height: 30)
                            .background(Capsule().fill(Color.white.opacity(0.1)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button { step(-1) } label: { Image(systemName: "chevron.left").frame(width: 30, height: 30).contentShape(Rectangle()) }
                        .buttonStyle(.plain).keyboardShortcut(.leftArrow, modifiers: []).help("Önceki (←)").accessibilityLabel("Önceki")
                    Text(position).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
                    Button { step(1) } label: { Image(systemName: "chevron.right").frame(width: 30, height: 30).contentShape(Rectangle()) }
                        .buttonStyle(.plain).keyboardShortcut(.rightArrow, modifiers: []).help("Sonraki (→)").accessibilityLabel("Sonraki")
                }
                Group {
                    if let image {
                        Image(nsImage: image).resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    } else if item.kind == .note {
                        ScrollView { Text(item.note).font(.system(size: 15)).lineSpacing(4).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(20) }
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
                    } else {
                        Image(systemName: item.kind.symbol).font(.system(size: 44, weight: .light)).foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(18)

            Divider().opacity(0.4)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.kind.singular.uppercased()).font(.system(size: 10, weight: .bold)).kerning(0.6).foregroundStyle(.secondary)
                        Text(item.displayTitle).font(.system(size: 17, weight: .bold)).textSelection(.enabled)
                        if let host = item.host { Text(host).font(.system(size: 12)).foregroundStyle(.secondary) }
                    }
                    if !item.keywords.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("ANAHTAR KELİMELER").font(.system(size: 10, weight: .bold)).kerning(0.6).foregroundStyle(.secondary)
                            FlowLayout(spacing: 6) {
                                ForEach(item.keywords, id: \.self) { word in
                                    Text(word).font(.system(size: 12, weight: .semibold))
                                        .padding(.horizontal, 10).frame(height: 26)
                                        .background(Capsule().fill(Color.white.opacity(0.12)))
                                }
                            }
                        }
                    }
                    if item.kind != .note, !item.note.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("NOT").font(.system(size: 10, weight: .bold)).kerning(0.6).foregroundStyle(.secondary)
                            Text(item.note).font(.system(size: 13)).textSelection(.enabled)
                        }
                    }
                    if let link {
                        HStack(spacing: 8) {
                            GlassTextButton(title: "Aç", symbol: "arrow.up.right") { NSWorkspace.shared.open(link) }
                            GlassTextButton(title: "Linki kopyala", symbol: "link") { ItemActions.copy(string: link.absoluteString) }
                        }
                    }
                    Divider().opacity(0.4)
                    if known {
                        Label("Bu kayıt sende zaten var", systemImage: "checkmark.circle").font(.system(size: 12)).foregroundStyle(.secondary)
                    } else {
                        Button(action: toggle) {
                            Label(selected ? "İçe aktarılacak" : "İçe aktarılmayacak", systemImage: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 13, weight: .semibold))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(selected ? "İçe aktarılacaklardan çıkar" : "İçe aktarılacaklara ekle")
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 290)
        }
    }
}
