import AppKit
import SwiftUI

/// All the keywords in one place: see what you use, fix a typo everywhere at once, fold two into one.
@MainActor
enum KeywordsWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let fresh = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
            fresh.title = "Kelimeler"
            fresh.titlebarAppearsTransparent = true
            fresh.isReleasedWhenClosed = false
            fresh.backgroundColor = NSColor(white: 0.09, alpha: 1)
            fresh.contentViewController = NSHostingController(rootView: KeywordsView().preferredColorScheme(.dark))
            fresh.center()
            window = fresh
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct KeywordsView: View {
    @ObservedObject private var store = LibraryStore.shared
    @State private var words: [(word: String, count: Int)] = []
    @State private var filter = ""
    @State private var editing: String?
    @State private var draft = ""
    @State private var message: String?
    @FocusState private var renaming: Bool

    private var shown: [(word: String, count: Int)] {
        let typed = TextFold.fold(filter.trimmingCharacters(in: .whitespaces))
        return typed.isEmpty ? words : words.filter { TextFold.fold($0.word).contains(typed) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Kelimeler").font(.system(size: 17, weight: .bold))
                Text("Bir kelimeyi değiştirince her kayıtta değişir. Var olan bir kelimenin adını verirsen ikisi birleşir.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                TextField("Kelime ara", text: $filter).textFieldStyle(.plain).font(.system(size: 13))
                Text("\(shown.count)").font(.system(size: 11)).foregroundStyle(.tertiary).monospacedDigit()
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08)))

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shown, id: \.word) { entry in
                        row(entry.word, entry.count)
                        Divider().opacity(0.25)
                    }
                    if shown.isEmpty {
                        Text(words.isEmpty ? "Henüz kelime yok. Bir şey kaydedince burada görünür." : "“\(filter)” ile eşleşen kelime yok.")
                            .font(.system(size: 12)).foregroundStyle(.secondary).padding(.vertical, 24)
                    }
                }
            }
            .frame(height: 340)

            Text(message ?? "Bir kelimeye tıklarsan o kelimeyle kayıtlı her şey açılır.")
                .font(.system(size: 11))
                .foregroundStyle(message == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 22)
        .padding(.top, 34)
        .padding(.bottom, 18)
        .frame(width: 440)
        .onAppear(perform: refresh)
        .onChange(of: store.total) { _, _ in refresh() }
    }

    private func row(_ word: String, _ count: Int) -> some View {
        KeywordRow(word: word, count: count, editing: editing == word, draft: $draft, renaming: $renaming,
                   onOpen: {
                       AppActions.showLibrary(search: word)
                   },
                   onRename: {
                       editing = word
                       draft = word
                       renaming = true
                   },
                   onCommit: { commit(word) },
                   onCancel: { editing = nil },
                   onDelete: { delete(word, count) })
    }

    private func refresh() { words = store.keywordCounts() }

    private func commit(_ word: String) {
        let new = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        editing = nil
        guard !new.isEmpty, new != word else { return }
        let merges = words.contains { TextFold.fold($0.word) == TextFold.fold(new) && TextFold.fold($0.word) != TextFold.fold(word) }
        let changed = store.renameKeyword(word, to: new)
        message = merges ? "“\(word)”, “\(new)” ile birleşti: \(changed) kayıt güncellendi."
            : "“\(word)” artık “\(new)”: \(changed) kayıt güncellendi."
        refresh()
    }

    private func delete(_ word: String, _ count: Int) {
        let alert = NSAlert()
        alert.messageText = "“\(word)” kelimesi \(count) kayıttan kaldırılsın mı?"
        alert.informativeText = "Kayıtlar silinmez, yalnızca bu kelime kalkar. Tek kelimesi bu olan kayıtlarda kelime yerinde kalır. Bu geri alınamaz."
        alert.addButton(withTitle: "Kaldır")
        alert.addButton(withTitle: "Vazgeç")
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let outcome = store.removeKeyword(word)
        message = outcome.kept > 0
            ? "\(outcome.removed) kayıttan kaldırıldı. \(outcome.kept) kayıtta tek kelime olduğu için kaldı."
            : "\(outcome.removed) kayıttan kaldırıldı."
        refresh()
    }
}

private struct KeywordRow: View {
    let word: String
    let count: Int
    let editing: Bool
    @Binding var draft: String
    var renaming: FocusState<Bool>.Binding
    let onOpen: () -> Void
    let onRename: () -> Void
    let onCommit: () -> Void
    let onCancel: () -> Void
    let onDelete: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            if editing {
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .semibold))
                    .focused(renaming)
                    .onSubmit(onCommit)
                    .onExitCommand(perform: onCancel)
                Text("↵ kaydet · esc vazgeç").font(.system(size: 10)).foregroundStyle(.tertiary)
            } else {
                Button(action: onOpen) {
                    HStack(spacing: 8) {
                        Text(word).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text("\(count)").font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("“\(word)” ile kayıtlı \(count) kaydı göster")
                if hover {
                    Button(action: onRename) { Image(systemName: "pencil").font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 22) }
                        .buttonStyle(.pressable).help("Yeniden adlandır ya da başka bir kelimeyle birleştir")
                    Button(action: onDelete) { Image(systemName: "trash").font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 22) }
                        .buttonStyle(.pressable).help("Bu kelimeyi kayıtlardan kaldır")
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(hover || editing ? 0.07 : 0)))
        .onHover { hover = $0 }
        .animation(Motion.hover, value: hover)
    }
}
