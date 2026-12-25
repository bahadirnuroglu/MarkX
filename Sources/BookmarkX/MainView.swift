import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum Theme {
    static let bg = Color(red: 0.035, green: 0.035, blue: 0.04)
    static let card = Color(white: 0.125)
    static let cardFace = Color(white: 0.17)
    static let bar = Color(white: 0.105)
    static let field = Color.white.opacity(0.07)
    static let hairline = Color.white.opacity(0.09)
    static let radius: CGFloat = 24
}

struct MainView: View {
    @EnvironmentObject private var store: LibraryStore
    @ObservedObject private var shortcuts = Shortcuts.shared
    @Environment(\.openWindow) private var openWindow
    @StateObject private var bar = BarModel(floating: false)
    @State private var selectedID: Item.ID?
    /// The opening film: once on a new install, and again from the menu.
    /// Folder tabs run on past the bar's left / right end (then they fade out there).
    @State private var tabsRow = CGRect.zero
    @State private var tabsWidth: CGFloat = 0
    @State private var showIntro = !UserDefaults.standard.bool(forKey: IntroView.seenKey)
        || CommandLine.arguments.contains("--intro") || CommandLine.arguments.contains("--intro-at") || CommandLine.arguments.contains("--intro-step")
    /// Which way the viewer last stepped (-1 back, 1 forward, 0 just opened), so the next item comes in from that side.
    @State private var stepDirection = 0
    /// Items picked with ⌘-click / ⇧-click for an action on all of them.
    @State private var selection: Set<Item.ID> = []
    @State private var selectionAnchor: Item.ID?
    /// The card the arrow keys are on. Return opens it.
    @State private var focusID: Item.ID?
    /// Where in the list the viewer last was, to know what comes next when its item is deleted.
    @State private var lastOpenIndex = 0
    @ObservedObject private var settings = AppSettings.shared
    @State private var keyMonitor: Any?
    @Namespace private var segmentSpace
    @Namespace private var modeSpace
    @Namespace private var kindSpace
    /// Wide enough for the kind chips to carry their names.
    @State private var wideWindow = false
    @AppStorage("globeMode") private var globeMode = false
    /// How many cards across the grid is. 0 means it follows the window's width.
    @AppStorage("grid.columns") private var gridColumns = 0
    /// ⌘ + scroll adds up here until it is worth one column.
    @State private var gridZoomCarry = 0.0
    /// What "follows the window" came to last, so the stepper has a number to start from.
    @State private var autoColumns = 3
    private static let columnRange = 2...10

    private var selectedIndex: Int? {
        selectedID.flatMap { id in store.items.firstIndex { $0.id == id } }
    }

    private var selectedItems: [Item] { store.items.filter { selection.contains($0.id) } }

    var body: some View {
        ZStack {
            // The bars are siblings of the content, not overlays on it: the content swaps between
            // grid, globe and empty state, and anything attached to it would lose keyboard focus.
            ZStack {
                content
                    // Something is being dragged in: the library steps back so the drop area stands out.
                    .opacity(bar.dropHover ? 0.4 : 1)
                    .animation(.easeOut(duration: 0.2), value: bar.dropHover)
                    // Changing what is shown (kind, folder, globe or grid) fades across instead of cutting.
                    .animation(.easeInOut(duration: 0.22), value: store.filter)
                    .animation(.easeInOut(duration: 0.22), value: store.folderFilter)
                    .animation(.easeInOut(duration: 0.25), value: globeMode)
                // Cards pass under the bars at the top and bottom: there they go out of focus, more the
                // nearer the edge, with a little dark over it, so the tabs and the bar are read against
                // something calm, not against pictures.
                VStack(spacing: 0) {
                    EdgeBlur(edge: .top).frame(height: 38)
                    Spacer(minLength: 0)
                    EdgeBlur(edge: .bottom).frame(height: 50)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                VStack(spacing: 10) {
                    topBar
                    Spacer(minLength: 0)
                    busyPill
                    updateStrip
                    undoToast
                    if !selection.isEmpty { selectionBar }
                    CommandBarView(model: bar)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 26)
                }
            }
                // Opening an item: the library falls back behind the viewer. It is frosted by one pane
                // laid over it (below) rather than by blurring the library itself, which had every card
                // blurred again at a new strength on each frame of the way in and out.
                .scaleEffect(selectedIndex == nil ? 1 : 0.94)
                .allowsHitTesting(selectedIndex == nil)
                .accessibilityHidden(selectedIndex != nil)

            if let index = selectedIndex {
                // One dim layer for the whole visit, so stepping between items doesn't make it flicker.
                Rectangle().fill(.ultraThinMaterial).overlay(Color.black.opacity(0.5)).ignoresSafeArea().transition(.opacity)
                DetailView(
                    item: store.items[index],
                    position: "\(index + 1) / \(store.items.count)",
                    arrival: stepDirection,
                    onClose: { selectedID = nil },
                    onStep: { step in
                        let next = index + step
                        if store.items.indices.contains(next) {
                            stepDirection = step
                            selectedID = store.items[next].id
                        }
                    }
                )
                .id(store.items[index].id)
                .transition(.opacity)
            }
        }
        .background(
            LinearGradient(colors: [Color(white: 0.13), Color(white: 0.03)], startPoint: .top, endPoint: .bottom)
        )
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { wideWindow = geo.size.width >= 1480 }
                .onChange(of: geo.size.width) { _, width in wideWindow = width >= 1480 }
        })
        // The opening and the introduction take the whole screen (see IntroOverlay), not this window.
        .onAppear { if showIntro { presentIntro() } }
        .onReceive(NotificationCenter.default.publisher(for: IntroView.show)) { _ in
            selectedID = nil
            presentIntro()
        }
        // Dropped anywhere on the window, things queue up in the bar and wait for keywords.
        .background(WindowDrop(onHover: { bar.dropHover = $0 }) { capture in
            bar.queue(capture)
            NSApp.activate(ignoringOtherApps: true)
            bar.focusTick += 1
        })
        .onChange(of: store.openRequest) { _, _ in takeRequests() }
        .onChange(of: store.searchRequest) { _, _ in takeRequests() }
        // Asked for while the window was closed: the request was made before this view existed.
        .onAppear { DispatchQueue.main.async { takeRequests() } }
        .onChange(of: store.items.isEmpty) { _, _ in
            // Belt and braces: keep typing possible when the results appear or run out.
            if selectedID == nil, !bar.text.isEmpty { bar.focusTick += 1 }
        }
        .onChange(of: store.focusSearch) { _, _ in
            selectedID = nil
            bar.focusTick += 1
        }
        .onChange(of: selectedID) { _, id in
            bar.enabled = id == nil
            if id == nil { stepDirection = 0 }
            if let index = selectedIndex { lastOpenIndex = index }
        }
        // The open item was deleted: move on to the one that took its place, or close the viewer.
        // (Left as it was, the viewer vanished but the window behind stayed switched off.)
        .onChange(of: store.deleteToken) { _, _ in
            guard selectedID != nil, selectedIndex == nil else { return }
            let index = min(lastOpenIndex, store.items.count - 1)
            selectedID = store.items.indices.contains(index) ? store.items[index].id : nil
        }
        .onChange(of: store.folderFilter) { _, folder in
            // Saving while a folder tab is open files the new thing into that folder.
            bar.homeFolders = folder.map { [$0] } ?? []
            bar.folderIDs = bar.homeFolders
            selection = []
        }
        .onChange(of: store.itemsVersion) { _, _ in
            if !selection.isEmpty { selection.formIntersection(store.items.map(\.id)) }
        }
        .onAppear {
            AppActions.openMain = { openWindow(id: "main") }
            bar.onQuery = { store.query = $0 }
            bar.onPlainReturn = { _ in
                if let focusID, store.items.contains(where: { $0.id == focusID }) { selectedID = focusID }
                else if let first = store.items.first { selectedID = first.id }
            }
            bar.onEscape = {
                guard !selection.isEmpty else { return false }
                selection = []
                return true
            }
            installKeys()
            if CommandLine.arguments.contains("--globe") { globeMode = true }
            if CommandLine.arguments.contains("--grid") { globeMode = false }
            // Debug: `--paste-link <url>` queues a link as if it was pasted, then presses Return a few seconds later.
            if let i = CommandLine.arguments.firstIndex(of: "--paste-link"),
               let link = CommandLine.arguments.dropFirst(i + 1).first.flatMap(URL.init(string:)) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { bar.queue(.url(link)) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { bar.queue(.url(link)) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 7) { bar.submit() }
            }
            // Debug: `--drop-hover` shows the bar as it looks while something is dragged over the window.
            if CommandLine.arguments.contains("--drop-hover") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { bar.dropHover = true }
            }
            // Debug: `--open <n>` starts with the n-th item open in the viewer.
            if let i = CommandLine.arguments.firstIndex(of: "--open"),
               let n = CommandLine.arguments.dropFirst(i + 1).first.flatMap({ Int($0) }),
               store.items.indices.contains(n) {
                selectedID = store.items[n].id
            }
        }
        .sheet(item: $store.sharedPreview, onDismiss: nil) { package in
            SharedPreview(package: package).environmentObject(store)
        }
        .sheet(isPresented: $store.showImport) {
            ImportView().environmentObject(store).preferredColorScheme(.dark)
        }
        .animation(.spring(response: 0.36, dampingFraction: 0.86), value: selectedID)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: store.deleteToken)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: selection.isEmpty)
        .preferredColorScheme(.dark)
    }

    // MARK: Selection

    /// A click on a card. ⌘ adds or removes it from the selection, ⇧ selects the run
    /// from the last picked card, and a plain click opens it (or ends a selection).
    private func tap(_ item: Item) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
            selectionAnchor = item.id
        } else if flags.contains(.shift) {
            let ids = store.items.map(\.id)
            if let anchor = selectionAnchor ?? selection.first,
               let from = ids.firstIndex(of: anchor), let to = ids.firstIndex(of: item.id) {
                selection.formUnion(ids[min(from, to)...max(from, to)])
            } else {
                selection.insert(item.id)
                selectionAnchor = item.id
            }
        } else if !selection.isEmpty {
            selection = []
        } else {
            selectedID = item.id
        }
    }

    private var selectionBar: some View {
        let items = selectedItems
        let links = items.compactMap { $0.kind == .link ? $0.url.flatMap(URL.init(string:)) : nil }
        return HStack(spacing: 8) {
            Text("\(items.count) seçili")
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .padding(.trailing, 4)
            if !links.isEmpty {
                StripButton(title: links.count == 1 ? "Tarayıcıda aç" : "\(links.count) linki sekmelerde aç", symbol: "arrow.up.right", primary: true) {
                    links.forEach { NSWorkspace.shared.open($0) }
                }
            }
            Menu {
                ForEach(store.folders) { folder in
                    let all = items.allSatisfy { $0.folderIDs.contains(folder.id) }
                    Button {
                        store.setFolder(folder.id, contains: !all, for: items.map(\.id))
                    } label: {
                        Label(folder.name, systemImage: all ? "checkmark" : "folder")
                    }
                }
                if !store.folders.isEmpty { Divider() }
                Button("Yeni Klasör…") {
                    if let folder = FolderPrompt.create() { store.setFolder(folder.id, contains: true, for: items.map(\.id)) }
                }
            } label: {
                StripLabel(title: "Klasöre ekle", symbol: "folder")
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            StripButton(title: "Kelime ekle", symbol: "tag") {
                if let words = FolderPrompt.ask(title: "Seçilenlere anahtar kelime ekle", message: "Virgülle ayır. Seçili kayıtların hepsine eklenir.",
                                                value: "", confirm: "Ekle") {
                    store.addKeywords(Keywords.parse(words), to: items.map(\.id))
                }
            }
            StripButton(title: "Sil", symbol: "trash") {
                // A handful can be undone in passing; a whole shelf deserves a question first.
                if items.count > 10 {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "\(items.count) kayıt silinsin mi?"
                    alert.informativeText = "Sildikten sonra birkaç saniye içinde ⌘Z ile geri alabilirsin; sonra kalıcı olur."
                    alert.addButton(withTitle: "Sil")
                    alert.addButton(withTitle: "Vazgeç")
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
                }
                store.delete(items)
                selection = []
            }
            Button { selection = [] } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .heavy))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.12)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Seçimi kaldır (esc)")
            .accessibilityLabel("Seçimi kaldır")
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .frame(height: 44)
        .glass(in: Capsule())
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// ⌘A selects everything on screen while the bar is empty; otherwise it selects the text as usual.
    private func installKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let window = event.window, !(window is NSPanel), window.attachedSheet == nil, selectedID == nil else { return event }
            let command = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
            if command, event.keyCode == 0, bar.text.isEmpty, !store.items.isEmpty {
                selection = Set(store.items.map(\.id))
                return nil
            }
            if event.keyCode == 53, !selection.isEmpty, bar.text.isEmpty, bar.pending.isEmpty {
                selection = []
                return nil
            }
            // Arrow keys walk the cards. Up and down always; left and right only while nothing is
            // typed, since there they move the caret. Return opens the card they are on.
            let plain = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
            if plain, bar.pending.isEmpty, !store.items.isEmpty {
                switch event.keyCode {
                case 125: moveFocus(dx: 0, dy: 1); return nil
                case 126: moveFocus(dx: 0, dy: -1); return nil
                case 124 where bar.text.isEmpty: moveFocus(dx: 1, dy: 0); return nil
                case 123 where bar.text.isEmpty: moveFocus(dx: -1, dy: 0); return nil
                case 36, 76:
                    if let focusID, store.items.contains(where: { $0.id == focusID }) { selectedID = focusID; return nil }
                case 53 where focusID != nil && bar.text.isEmpty:
                    focusID = nil
                    return nil
                default: break
                }
            }
            return event
        }
    }

    /// "Open this item" / "search for this" from the menu bar, the floating bar or the keyword window.
    private func takeRequests() {
        if Bench.windowAt == 0 { Bench.windowAt = Date().timeIntervalSince1970 }
        if store.openRequest == "" {   // the bench closing the viewer
            store.openRequest = nil
            selectedID = nil
        }
        if let id = store.openRequest {
            store.openRequest = nil
            // The item has to be in the list to be shown, so drop any search or filter first.
            bar.clear()
            store.filter = nil
            store.folderFilter = nil
            selectedID = id
        }
        if let query = store.searchRequest {
            store.searchRequest = nil
            selectedID = nil
            bar.pending.removeAll()
            bar.text = query
            bar.focusTick += 1
        }
    }

    /// Where each card is, in columns: the grid's own masonry, or the globe's rows.
    private var cardColumns: [[Item.ID]] {
        if globeMode {
            let count = max(1, Int((Double(store.items.count) * 1.6).squareRoot().rounded(.up)))
            var columns = Array(repeating: [Item.ID](), count: count)
            for (index, item) in store.items.enumerated() { columns[index % count].append(item.id) }
            return columns
        }
        return MasonryGrid.split(store.items, columns: shownColumns).map { $0.map(\.id) }
    }

    private func moveFocus(dx: Int, dy: Int) {
        let columns = cardColumns
        guard let current = focusID,
              let column = columns.firstIndex(where: { $0.contains(current) }),
              let row = columns[column].firstIndex(of: current) else {
            focusID = store.items.first?.id
            return
        }
        if dy != 0 {
            let next = row + dy
            if columns[column].indices.contains(next) { focusID = columns[column][next] }
        } else {
            let next = column + dx
            guard columns.indices.contains(next), !columns[next].isEmpty else { return }
            // the card at about the same height in the neighbouring column
            let share = columns[column].count > 1 ? Double(row) / Double(columns[column].count - 1) : 0
            let target = globeMode ? min(row, columns[next].count - 1) : Int((share * Double(columns[next].count - 1)).rounded())
            focusID = columns[next][target]
        }
    }

    private func presentIntro() {
        IntroOverlay.present {
            UserDefaults.standard.set(true, forKey: IntroView.seenKey)
            showIntro = false
            NSApp.mainWindow?.makeKeyAndOrderFront(nil)
            bar.focusTick += 1
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Wordmark().frame(height: 12)
                Text("\(store.total) kayıt")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if store.pendingPreviews > 0 {
                    ProgressView().controlSize(.mini)
                        .help("\(store.pendingPreviews) link önizlemesi geliyor")
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 38)
            .barBackground()
            .fixedSize()

            Spacer(minLength: 4)
            folderTabs
            typeFilter
            Spacer(minLength: 4)

            HStack(spacing: 2) {
                Segment(symbol: "globe", label: nil, help: "Küre görünümü", active: globeMode, space: modeSpace) { globeMode = true }
                Segment(symbol: "square.grid.2x2", label: nil, help: "Izgara görünümü", active: !globeMode, space: modeSpace) { globeMode = false }
                // The grid's own setting opens out of its button: slide for smaller or bigger cards.
                if !globeMode, store.total > 0 {
                    ColumnSlider(columns: shownColumns, range: Self.columnRange) { next in
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { gridColumns = next }
                    }
                    .padding(.leading, 6)
                    .padding(.trailing, 10)
                    .transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .leading)))
                }
            }
            .padding(4)
            .frame(height: 38)
            .barBackground()
            .fixedSize()
            .animation(.spring(response: 0.32, dampingFraction: 0.78), value: globeMode)

            GlassGroup(spacing: 8) {
                BarButton(symbol: "tray.and.arrow.down", help: "Yer imlerini içe aktar (⌘⇧I)") { store.showImport = true }
                if let newer = settings.newerVersion {
                    BarButton(symbol: "arrow.down.circle.fill", help: "MarkX \(newer) çıktı. Güncelle…") { settings.showUpdate() }
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 24)
        .padding(.top, 6)
        .padding(.bottom, 18)
        .animation(.spring(response: 0.32, dampingFraction: 0.8), value: globeMode)
    }

    private var shownColumns: Int { gridColumns == 0 ? autoColumns : gridColumns }

    private func stepColumns(_ by: Int) {
        let next = min(Self.columnRange.upperBound, max(Self.columnRange.lowerBound, shownColumns + by))
        guard next != shownColumns || gridColumns == 0 else { return }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { gridColumns = next }
    }

    /// Tabs are the folders: "Tümü", then yours, then a button to make one.
    private struct TabsOverflow: PreferenceKey {
        static let defaultValue = CGRect.zero
        static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
            let next = nextValue()
            if next != .zero { value = next }
        }
    }

    private var folderTabs: some View {
        ScrollViewReader { reader in
        ScrollView(.horizontal) {
            HStack(spacing: 2) {
                Segment(symbol: "square.grid.2x2", label: "Tümü", help: "Tümü", active: store.folderFilter == nil, space: segmentSpace) {
                    store.folderFilter = nil
                }
                .id("tab-all")
                ForEach(store.folders) { folder in
                    Segment(symbol: "folder", label: folder.name, help: "\(folder.name) · \(folder.count) kayıt",
                            active: store.folderFilter == folder.id, space: segmentSpace) {
                        store.folderFilter = folder.id
                    }
                    .id(folder.id)
                    .contextMenu {
                        Button("Yeniden Adlandır…") {
                            if let name = FolderPrompt.ask(title: "Klasörü yeniden adlandır", message: "Başka bir klasörün adını veremezsin.", value: folder.name, confirm: "Kaydet") {
                                store.renameFolder(folder.id, to: name)
                            }
                        }
                        Button("Klasörü Paylaş…") { Backup.shareFolder(folder) }
                        Divider()
                        Button("Klasörü Sil", role: .destructive) {
                            let alert = NSAlert()
                            alert.alertStyle = .warning
                            alert.messageText = "“\(folder.name)” klasörü silinsin mi?"
                            alert.informativeText = "İçindeki \(folder.count) kayıt silinmez, kitaplıkta kalır; yalnızca klasör kalkar. Bu geri alınamaz."
                            alert.addButton(withTitle: "Klasörü Sil")
                            alert.addButton(withTitle: "Vazgeç")
                            if alert.runModal() == .alertFirstButtonReturn { store.deleteFolder(folder.id) }
                        }
                    }
                }
                Button {
                    if let folder = FolderPrompt.create() { store.folderFilter = folder.id }
                } label: {
                    Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Yeni klasör")
                .accessibilityLabel("Yeni klasör")
            }
            .padding(4)
            // Pulled sideways with the mouse, like a swipe on the trackpad.
            .background(DragScroll())
            // Where the row of tabs is inside the bar: how much of it is off to each side.
            .background(GeometryReader { row in
                Color.clear.preference(key: TabsOverflow.self, value: row.frame(in: .named("tabs")))
            })
        }
        .coordinateSpace(name: "tabs")
        .scrollIndicators(.never)
        .frame(height: 38)
        .frame(maxWidth: 560)
        .fixedSize(horizontal: true, vertical: false)
        .background(GeometryReader { bar in
            Color.clear
                .onAppear { tabsWidth = bar.size.width }
                .onChange(of: bar.size.width) { _, width in tabsWidth = width }
        })
        .onPreferenceChange(TabsOverflow.self) { row in if !Self.scrollIsWatched { tabsRow = row } }
        // Where the row has been scrolled to, straight from the scroll view (the measurement above
        // does not follow a scroll on every system).
        .modifier(TabsScrollWatch(row: $tabsRow))
        // The chosen tab is brought into view if it was off to a side.
        .onChange(of: store.folderFilter) { _, chosen in
            withAnimation(.easeInOut(duration: 0.25)) { reader.scrollTo(chosen ?? "tab-all", anchor: .center) }
        }
        // More tabs than fit: they fade out at that end instead of being cut off by the bar's edge.
        .mask(HStack(spacing: 0) {
            let tabsHiddenLeft = tabsRow.minX < -1, tabsHiddenRight = tabsWidth > 0 && tabsRow.maxX > tabsWidth + 1
            LinearGradient(colors: [.black.opacity(tabsHiddenLeft ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: 34)
            Rectangle()
            LinearGradient(colors: [.black, .black.opacity(tabsHiddenRight ? 0 : 1)], startPoint: .leading, endPoint: .trailing)
                .frame(width: 34)
        })
        .animation(.easeOut(duration: 0.18), value: tabsRow.minX < -1)
        .animation(.easeOut(duration: 0.18), value: tabsRow.maxX > tabsWidth + 1)
        .barBackground()
        .animation(.spring(response: 0.32, dampingFraction: 0.78), value: store.folderFilter)
        }
    }

    private static var scrollIsWatched: Bool { if #available(macOS 15, *) { return true } else { return false } }

    /// Reports the tab row's place inside the bar as it is scrolled.
    private struct TabsScrollWatch: ViewModifier {
        @Binding var row: CGRect

        func body(content: Content) -> some View {
            if #available(macOS 15, *) {
                content.onScrollGeometryChange(for: CGRect.self) { geometry in
                    CGRect(x: -geometry.contentOffset.x, y: 0, width: geometry.contentSize.width, height: geometry.containerSize.height)
                } action: { _, now in
                    row = now
                }
            } else {
                content
            }
        }
    }

    /// Kinds (link, image, note…): one chip for each kind you actually have. One click filters, the same click again clears.
    @ViewBuilder
    private var typeFilter: some View {
        let kinds = ItemKind.allCases.filter { (store.counts[$0] ?? 0) > 0 || store.filter == $0 }
        if kinds.count > 1 || store.filter != nil {
            HStack(spacing: 2) {
                ForEach(kinds) { kind in
                    KindChip(kind: kind, count: store.counts[kind] ?? 0, active: store.filter == kind,
                             labelled: wideWindow, space: kindSpace) {
                        store.filter = store.filter == kind ? nil : kind
                    }
                }
            }
            .padding(4)
            .frame(height: 38)
            .barBackground()
            .fixedSize()
            .animation(.spring(response: 0.32, dampingFraction: 0.78), value: store.filter)
        }
    }

    // MARK: Undo

    /// A backup being written or read: what, and how far along.
    @ViewBuilder
    private var busyPill: some View {
        if let busy = store.busy {
            HStack(spacing: 12) {
                if busy.total > 0 {
                    ProgressView(value: Double(busy.done), total: Double(max(1, busy.total)))
                        .progressViewStyle(.linear)
                        .tint(.white)
                        .frame(width: 120)
                    Text("\(busy.title) · %\(Int(Double(busy.done) / Double(max(1, busy.total)) * 100))")
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                } else {
                    ProgressView().controlSize(.small)
                    Text(busy.title + "…").font(.system(size: 13, weight: .medium))
                }
            }
            .padding(.horizontal, 18)
            .frame(height: 42)
            .glass(in: Capsule())
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var updateStrip: some View {
        if settings.announcesUpdate, let version = settings.newerVersion {
            HStack(spacing: 12) {
                if settings.updating {
                    ProgressView().controlSize(.small)
                    Text("MarkX \(version) indiriliyor…")
                        .font(.system(size: 13, weight: .medium))
                } else {
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 15)).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("MarkX \(version) çıktı").font(.system(size: 13, weight: .semibold))
                        if let first = settings.updateNotes.first {
                            Text(first).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Button { Task { await settings.installUpdate() } } label: {
                        Text("Güncelle")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .frame(height: 26)
                            .background(Capsule().fill(Color.white))
                    }
                    .buttonStyle(.plain)
                    .help("Yeni sürümü indirir, yerine koyar ve MarkX'i yeniden açar. Kitaplığına dokunulmaz.")
                    Button { withAnimation(Motion.spring) { settings.dismissUpdate() } } label: {
                        Text("Sonra").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).frame(height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Bu sürüm için bir daha sorma. Sağ üstteki oktan her zaman güncelleyebilirsin.")
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .frame(height: 46)
            .frame(maxWidth: 520)
            .fixedSize()
            .glass(in: Capsule())
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var undoToast: some View {
        if !store.deletedBatch.isEmpty {
            let token = store.deleteToken
            HStack(spacing: 12) {
                Text(store.deletedBatch.count == 1 ? "“\(store.deletedBatch[0].displayTitle)” silindi" : "\(store.deletedBatch.count) kayıt silindi")
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Button { store.undoDelete() } label: {
                    Text("Geri al  ⌘Z")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .background(Capsule().fill(Color.white))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Geri al")
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .frame(height: 42)
            .frame(maxWidth: 420)
            .fixedSize()
            .glass(in: Capsule())
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: token) {
                try? await Task.sleep(for: .seconds(8))
                store.forgetDeleted(token)
            }
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if store.total == 0 {
            EmptyState(
                symbol: "tray.and.arrow.down",
                title: "İlk kaydını ekle",
                message: "Link, görsel, dosya ya da not: pencereye bırak ya da alttaki çubuğa yapıştır.\n\(shortcuts.display(.bar)) çubuğu her yerde açar, \(shortcuts.display(.clipboard)) panodakini kaydeder, \(shortcuts.display(.screenshot)) ekrandan bölge alır.",
                actionTitle: "Tarayıcı yer imlerini içe aktar",
                action: { store.showImport = true },
                backupHint: true
            )
        } else if store.items.isEmpty {
            if store.filter != nil || store.folderFilter != nil {
                // Most "nothing found" moments are a forgotten folder or filter: say so and offer the way out.
                let scope = store.folders.first { $0.id == store.folderFilter }?.name ?? store.filter?.label ?? ""
                EmptyState(
                    symbol: store.query.isEmpty ? "folder" : "magnifyingglass",
                    title: store.query.isEmpty ? "\(scope) boş" : "\(scope) içinde sonuç yok",
                    message: store.query.isEmpty
                        ? "Kaydederken bu klasörü seç ya da kayıtları seçip “Klasöre ekle”ye bas."
                        : "“\(store.query)” başka bir yerde olabilir.",
                    actionTitle: "Tümünde ara",
                    action: { store.filter = nil; store.folderFilter = nil }
                )
            } else {
                EmptyState(
                    symbol: "magnifyingglass",
                    title: "Sonuç yok",
                    message: store.query.isEmpty
                        ? "Bu türde kayıt yok."
                        : "“\(store.query)” ile eşleşen kayıt yok. Daha az ya da başka bir kelime dene."
                )
            }
        } else if globeMode {
            GlobeView(items: store.items, enabled: selectedID == nil, selection: selection, focus: focusID) { tap($0) }
                .padding(.top, 30)
                .padding(.bottom, 70)
        } else {
            GeometryReader { geo in
                ScrollViewReader { proxy in
                ScrollView {
                    let fitting = min(Self.columnRange.upperBound, max(Self.columnRange.lowerBound, Int(geo.size.width / 360)))
                    MasonryGrid(items: store.items, version: store.itemsVersion, columns: gridColumns == 0 ? fitting : gridColumns, selection: selection, focus: focusID) { item in
                        tap(item)
                    }
                    // Opening the viewer, hovering a bar, typing: none of that changes the grid, and
                    // with this it is not worked out again for them.
                    .equatable()
                    .padding(.horizontal, 24)
                    .padding(.top, 64)
                    .padding(.bottom, 120)
                }
                // Keep the card the arrows are on in view.
                .onChange(of: focusID) { _, id in
                    guard let id else { return }
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
                }
                }
                .onAppear { autoColumns = min(Self.columnRange.upperBound, max(Self.columnRange.lowerBound, Int(geo.size.width / 360))) }
                .onChange(of: geo.size.width) { _, width in
                    autoColumns = min(Self.columnRange.upperBound, max(Self.columnRange.lowerBound, Int(width / 360)))
                }
                .zoomScroll(enabled: selectedID == nil) { factor, _ in
                    // Closer means bigger cards, so one column fewer.
                    gridZoomCarry += log(factor)
                    if abs(gridZoomCarry) >= 0.2 {
                        stepColumns(gridZoomCarry > 0 ? -1 : 1)
                        gridZoomCarry = 0
                    }
                }
            }
        }
    }
}

extension View {
    /// Liquid Glass on macOS 26+, a dark translucent fill on older systems.
    @ViewBuilder
    func glass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(shape.fill(.ultraThinMaterial))
                .overlay(shape.strokeBorder(Theme.hairline))
        }
    }

    func barBackground() -> some View { glass(in: Capsule()) }
}

/// Lets neighbouring glass shapes blend into each other on macOS 26+.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { HStack(spacing: spacing) { content } }
        } else {
            HStack(spacing: spacing) { content }
        }
    }
}

/// The MARKX logotype, drawn from the bundled artwork so the letterforms stay exact.
struct Wordmark: View {
    private static let image: NSImage? = {
        guard let url = Bundle.main.url(forResource: "markx-wordmark-white", withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        return image
    }()

    var body: some View {
        if let image = Self.image {
            Image(nsImage: image).resizable().scaledToFit().foregroundStyle(.white)
        } else {
            Text("MARKX").font(.system(size: 14, weight: .heavy)).fixedSize()
        }
    }
}

private struct Segment: View {
    let symbol: String
    let label: String?
    let help: String
    let active: Bool
    let space: Namespace.ID
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                if let label { Text(label).font(.system(size: 13, weight: .semibold)) }
            }
            .foregroundStyle(active ? Color.black : Color.white.opacity(hover ? 0.95 : 0.6))
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background {
                if active {
                    Capsule().fill(Color.white)
                        .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                        .matchedGeometryEffect(id: "active", in: space)
                } else if hover {
                    Capsule().fill(Color.white.opacity(0.08))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
        .onHover { hover = $0 }
        .animation(Motion.hover, value: hover)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A kind in the filter: its icon and how many you have; the name appears while it is the filter.
private struct KindChip: View {
    let kind: ItemKind
    let count: Int
    let active: Bool
    /// Room for the kind's name beside its count. Without it the chips are icons and numbers only.
    var labelled = false
    let space: Namespace.ID
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: kind.barSymbol).font(.system(size: 12, weight: .semibold))
                if active || labelled { Text(kind.label).font(.system(size: 13, weight: .semibold)).fixedSize() }
                Text("\(count)")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .opacity(active ? 0.55 : 0.7)
            }
            .foregroundStyle(active ? Color.black : Color.white.opacity(hover ? 0.95 : 0.6))
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background {
                if active {
                    Capsule().fill(Color.white)
                        .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                        .matchedGeometryEffect(id: "active", in: space)
                } else if hover {
                    Capsule().fill(Color.white.opacity(0.08))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
        .onHover { hover = $0 }
        .animation(Motion.hover, value: hover)
        .help(active ? "Tüm türleri göster" : "Yalnızca \(kind.label.lowercased(with: Locale(identifier: "tr_TR"))): \(count) kayıt")
        .accessibilityLabel("\(kind.label), \(count) kayıt")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Card size in the grid: left is many small cards, right is a few big ones. Snaps to whole columns.
private struct ColumnSlider: View {
    let columns: Int
    let range: ClosedRange<Int>
    let onChange: (Int) -> Void
    @State private var hover = false
    @State private var dragging = false

    private let width = 78.0
    private let thumb = 12.0
    private var steps: Int { range.upperBound - range.lowerBound }
    private var fraction: Double { Double(range.upperBound - columns) / Double(max(1, steps)) }

    var body: some View {
        let active = hover || dragging
        let x = fraction * (width - thumb)
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.16)).frame(height: 3)
            Capsule().fill(Color.white.opacity(active ? 0.9 : 0.55)).frame(width: x + thumb / 2, height: 3)
            Circle().fill(Color.white)
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                .frame(width: thumb, height: thumb)
                .scaleEffect(dragging ? 1.35 : hover ? 1.15 : 1)
                .offset(x: x)
        }
        .frame(width: width, height: 30)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    dragging = true
                    let f = min(1, max(0, (value.location.x - thumb / 2) / (width - thumb)))
                    let next = range.upperBound - Int((f * Double(steps)).rounded())
                    if next != columns { onChange(next) }
                }
                .onEnded { _ in dragging = false }
        )
        .onHover { hover = $0 }
        .animation(.spring(response: 0.28, dampingFraction: 0.75), value: columns)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: active)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: dragging)
        .help("Kart boyutu: yan yana \(columns). ⌘ + kaydırma da değiştirir.")
        .accessibilityElement()
        .accessibilityLabel("Kart boyutu")
        .accessibilityValue("Yan yana \(columns) kart")
        .accessibilityAdjustableAction { direction in
            let next = columns + (direction == .increment ? -1 : 1)
            if range.contains(next) { onChange(next) }
        }
    }
}

private struct BarButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hover ? .primary : .secondary)
                .frame(width: 38, height: 38)
                .contentShape(Circle())
                .glass(in: Circle(), interactive: true)
        }
        .buttonStyle(.pressable)
        .onHover { hover = $0 }
        .animation(Motion.hover, value: hover)
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?
    var backupHint = false

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 4)
            Text(title).font(.system(size: 20, weight: .semibold))
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 18)
                        .frame(height: 38)
                        .contentShape(Capsule())
                        .glass(in: Capsule(), interactive: true)
                }
                .buttonStyle(.plain)
                .padding(.top, 10)
                if backupHint {
                    Button("Başka Mac'ten geliyorsan yedeğini içe aktar") { Backup.importWithPanel() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                }
            }
        }
        .padding(40)
        .padding(.bottom, 80)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Grid

extension MasonryGrid: Equatable {
    nonisolated static func == (a: MasonryGrid, b: MasonryGrid) -> Bool {
        a.version == b.version && a.columns == b.columns && a.selection == b.selection && a.focus == b.focus
    }
}

struct MasonryGrid: View {
    let items: [Item]
    var version = 0
    let columns: Int
    var selection: Set<Item.ID> = []
    var focus: Item.ID?
    let onOpen: (Item) -> Void
    private let spacing: CGFloat = 16

    /// Always drops the next item into the currently shortest column.
    static func split(_ items: [Item], columns: Int) -> [[Item]] {
        let columns = max(1, columns)
        var result = Array(repeating: [Item](), count: columns)
        var heights = Array(repeating: 0.0, count: columns)
        for item in items {
            let target = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            result[target].append(item)
            heights[target] += 1 / item.layoutAspect + 0.2
        }
        return result
    }

    var body: some View {
        let split = Self.split(items, columns: columns)
        HStack(alignment: .top, spacing: spacing) {
            ForEach(0..<columns, id: \.self) { column in
                LazyVStack(spacing: spacing) {
                    ForEach(split[column]) { item in
                        CardView(item: item, selected: selection.contains(item.id), focused: focus == item.id)
                            .id(item.id)
                            .onTapGesture { onOpen(item) }
                            // Out to another app: the file itself, or the link.
                            .onDrag { ItemActions.dragProvider(for: item) }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(item.displayTitle)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { onOpen(item) }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

/// A card's picture: there at once if it was seen before, otherwise unpacked in the background and faded in.
struct ThumbImage: View {
    let name: String
    @State private var image: CGImage?

    var body: some View {
        let shown = image ?? ThumbCache.shared.ready(named: name)
        ZStack {
            if let shown {
                Image(decorative: shown, scale: 1).resizable().scaledToFill().transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.18), value: image == nil)
        .task(id: name) {
            guard ThumbCache.shared.ready(named: name) == nil else { return }
            image = nil
            image = await ThumbCache.shared.prepare(named: name)
        }
    }
}

struct CardView: View {
    let item: Item
    var selected = false
    var focused = false
    @State private var hover = false

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.unitsStyle = .short
        return formatter
    }()

    var body: some View {
        VStack(spacing: 0) {
            face.padding([.top, .horizontal], 6)
            footer
        }
        // A plain fill, not live glass: there are hundreds of these, and each pane of real glass is
        // recomputed by the system on every frame of a scroll. Glass stays on the bars, where there are few.
        .background(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).fill(Color.white.opacity(0.075)))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .strokeBorder(Color.white.opacity(selected ? 1 : focused ? 0.85 : hover ? 0.35 : 0.09), lineWidth: selected ? 3 : focused ? 2 : 1)
        )
        .overlay(alignment: .topTrailing) { if selected { SelectedBadge().padding(14) } }
        .overlay(alignment: .topLeading) { CardCorner(item: item, hover: hover).padding(14) }
        .contentShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .contextMenu { ItemActions(item: item) }
    }

    @ViewBuilder
    private var face: some View {
        if let thumb = item.thumbName {
            Color.white.opacity(0.06)
                .aspectRatio(item.layoutAspect, contentMode: .fit)
                .overlay(ThumbImage(name: thumb))
                .clipShape(RoundedRectangle(cornerRadius: Theme.radius - 6, style: .continuous))
        } else if item.kind == .note {
            Text(item.note)
                .font(.system(size: 15))
                .lineLimit(10)
                .lineSpacing(3)
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: Theme.radius - 6, style: .continuous))
        } else {
            // No picture (yet): the site's name stands in for it, so the card is not a blank.
            VStack(spacing: 8) {
                Image(systemName: item.kind.symbol)
                    .font(.system(size: item.host == nil ? 30 : 18, weight: .light))
                    .foregroundStyle(.tertiary)
                if let host = item.host {
                    Text(host)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 12)
                }
            }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .aspectRatio(2.2, contentMode: .fit)
                .background(Color.white.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: Theme.radius - 6, style: .continuous))
        }
    }

    private var footer: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: item.kind.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.displayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(meta)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 14)
    }

    private var meta: String {
        // Where it is from comes first: on a narrow card that is what is left when the line is cut.
        var parts: [String] = []
        if let host = item.host { parts.append(host) }
        parts.append(RelativeTime.text(item.createdAt))
        if !item.keywords.isEmpty, item.displayTitle == item.title { parts.append(Keywords.join(item.keywords)) }
        return parts.joined(separator: " · ")
    }
}

/// The corner of a card: a spinner while its picture is being made, and under the pointer a
/// button that goes straight to the link (the page itself, or where a picture came from).
private struct CardCorner: View {
    let item: Item
    let hover: Bool
    @ObservedObject private var covers = CoverActivity.shared

    var body: some View {
        if covers.ids.contains(item.id) {
            ProgressView()
                .controlSize(.small)
                .frame(width: 28, height: 28)
                .background(Circle().fill(.black.opacity(0.55)))
                .help("Sayfanın görüntüsü alınıyor…")
                .transition(.opacity)
        } else if hover, let link = item.url.flatMap(URL.init(string:)) {
            Button { NSWorkspace.shared.open(link) } label: {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(.black.opacity(0.55)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.25)))
                    .contentShape(Circle())
            }
            .buttonStyle(.pressable)
            .help(item.kind == .link ? "Linki aç: \(Links.short(link))" : "Kaynağı aç: \(Links.short(link))")
            .accessibilityLabel(item.kind == .link ? "Linki aç" : "Kaynağı aç")
            .transition(.opacity)
        }
    }
}

/// A strip of frosted glass that is full at the window's edge and thins out to nothing towards the middle.
private struct EdgeBlur: View {
    let edge: VerticalEdge

    var body: some View {
        let outer: UnitPoint = edge == .top ? .top : .bottom
        let inner: UnitPoint = edge == .top ? .bottom : .top
        Rectangle()
            .fill(.ultraThinMaterial)
            // Dark enough at the very edge that a card passing under it is gone, not a blurred slab of itself.
            .overlay(LinearGradient(stops: [.init(color: Color(white: 0.035).opacity(0.96), location: 0),
                                            .init(color: Color(white: 0.035).opacity(0.7), location: 0.4),
                                            .init(color: .clear, location: 1)], startPoint: outer, endPoint: inner))
            // Full only at the very edge and thinning from there on: no band with a top to it.
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.7), location: 0.3),
                                         .init(color: .black.opacity(0.28), location: 0.65), .init(color: .clear, location: 1)],
                                 startPoint: outer, endPoint: inner))
    }
}

// MARK: Shared actions

/// Menu entries shared by the card context menu and the detail sidebar.
struct ItemActions: View {
    @EnvironmentObject private var store: LibraryStore
    let item: Item

    var body: some View {
        if let link = item.url.flatMap(URL.init(string:)) {
            Button("Tarayıcıda Aç") { NSWorkspace.shared.open(link) }
            Button("Linki Kopyala") { ItemActions.copy(string: link.absoluteString) }
            if item.kind == .link {
                Button("Önizlemeye Sayfanın Görüntüsünü Koy") { Task { await store.shootCover(for: item.id) } }
            }
        }
        if let file = store.fileURL(item) {
            Button("Aç") { NSWorkspace.shared.open(file) }
            Button(item.kind == .image ? "Görseli Kopyala" : "Dosyayı Kopyala") { ItemActions.copy(file: file, asImage: item.kind == .image) }
            Button("Finder'da Göster") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
        if item.kind == .note {
            Button("Notu Kopyala") { ItemActions.copy(string: item.note) }
        }
        Divider()
        Button("Sil", role: .destructive) { ItemActions.confirmDelete(item, in: store) }
    }

    /// What leaves the app when a card is dragged out: the file itself if there is one, otherwise the link or the note.
    static func dragProvider(for item: Item) -> NSItemProvider {
        if let file = LibraryStore.shared.fileURL(item), let provider = NSItemProvider(contentsOf: file) {
            provider.suggestedName = item.displayTitle
            return provider
        }
        if let link = item.url.flatMap(URL.init(string:)) { return NSItemProvider(object: link as NSURL) }
        return NSItemProvider(object: item.note as NSString)
    }

    static func copy(string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    static func copy(file: URL, asImage: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        if asImage, let image = NSImage(contentsOf: file) {
            pb.writeObjects([image])
        } else {
            pb.writeObjects([file as NSURL])
        }
    }

    @MainActor
    /// Deleting is instant; the toast offers "Geri al" for a few seconds instead of asking first.
    static func confirmDelete(_ item: Item, in store: LibraryStore) {
        store.delete(item)
    }
}

// MARK: Drop

enum DropHandler {
    /// Reads what was dropped (files first, then an image, then a web link) and hands it over.
    static func load(_ providers: [NSItemProvider], into deliver: @escaping @MainActor (Capture) -> Void) -> Bool {
        let group = DispatchGroup()
        let lock = NSLock()
        var files: [URL] = []
        var web: URL?
        var image: Data?

        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    lock.lock()
                    if let url {
                        if url.isFileURL { files.append(url) } else if web == nil { web = url }
                    }
                    lock.unlock()
                    group.leave()
                }
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                group.enter()
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    lock.lock()
                    if image == nil { image = data }
                    lock.unlock()
                    group.leave()
                }
            }
        }

        group.notify(queue: .main) {
            let capture: Capture?
            if !files.isEmpty { capture = .files(files) }
            else if let image { capture = .image(image) }
            else if let web { capture = .url(web) }
            else { capture = nil }
            guard let capture else { return }
            Task { @MainActor in deliver(capture) }
        }
        return true
    }
}

/// The tick on a selected card.
struct SelectedBadge: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 11, weight: .heavy))
            .foregroundStyle(.black)
            .frame(width: 24, height: 24)
            .background(Circle().fill(Color.white))
            .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
    }
}

private struct StripLabel: View {
    let title: String
    let symbol: String
    var primary = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold))
            Text(title).font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(primary ? Color.black : Color.white)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(Capsule().fill(Color.white.opacity(primary ? 1 : 0.12)))
        .contentShape(Capsule())
    }
}

private struct StripButton: View {
    let title: String
    let symbol: String
    var primary = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { StripLabel(title: title, symbol: symbol, primary: primary) }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
    }
}
