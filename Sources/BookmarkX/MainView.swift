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
    @State private var edgeMonitor: Any?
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
                    EdgeBlur(edge: .top).frame(height: 54)
                    Spacer(minLength: 0)
                    EdgeBlur(edge: .bottom).frame(height: 50)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                VStack(spacing: 10) {
                    // The gaps between the bars are the window's title bar: twice there fills the screen.
                    topBar.background(TitleStrip().ignoresSafeArea())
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
                .allowsHitTesting(selectedIndex == nil)
                .accessibilityHidden(selectedIndex != nil)

            if let index = selectedIndex {
                // One dim layer for the whole visit, so stepping between items doesn't make it flicker. Plain, not
                // glass: a window-sized blur is worked out again on every frame of the way in and out.
                Color(white: 0.035).opacity(0.94).ignoresSafeArea().transition(.opacity).zIndex(1)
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
                // Said outright: a view on its way out otherwise drops behind the rest, and the picture
                // lingered in the gaps between the cards.
                .zIndex(2)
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
            installEdges()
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
        // Out is shorter than in, and without a spring's long tail.
        .animation(selectedID == nil ? .easeOut(duration: 0.16) : .spring(response: 0.36, dampingFraction: 0.86), value: selectedID)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: store.deleteToken)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: selection.isEmpty)
        .preferredColorScheme(.dark)
    }

    // MARK: Selection

    /// A click on a card. ⌘ adds or removes it from the selection, ⇧ selects the run
    /// from the last picked card, and a plain click opens it (or ends a selection).
    private func tap(_ item: Item) {
        // The very edge is the window's, also where a card of the globe runs under it.
        if let event = NSApp.currentEvent, let window = event.window, window.isLibrary, window.onEdge(event) { return }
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
        .calmGlass(in: Capsule())
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// ⌘A selects everything on screen while the bar is empty; otherwise it selects the text as usual.
    private func installKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let window = event.window, window.isLibrary, window.attachedSheet == nil, selectedID == nil else { return event }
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
            // Esc ends here. Let through with nothing left to undo, macOS takes it as "leave full screen", and
            // one press too many after closing a card shrank the whole window.
            if event.keyCode == 53 {
                if (window.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
                bar.escape()
                return nil
            }
            return event
        }
    }

    /// Twice on any edge of the window fills the screen, and twice again puts it back. (macOS itself only
    /// pulls the one side out.) Not when the first click closed the viewer.
    private func installEdges() {
        guard edgeMonitor == nil else { return }
        var free = false
        edgeMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard let window = event.window, window.isLibrary, window.attachedSheet == nil else { return event }
            if event.clickCount == 1 { free = selectedID == nil }
            guard event.clickCount == 2, free, selectedID == nil, window.onEdge(event) else { return event }
            window.fillScreen()
            return nil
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

    /// Where each card is, in columns: the grid's own masonry.
    private var cardColumns: [[Item.ID]] {
        return CardWall.split(store.items, columns: shownColumns).map { $0.map(\.id) }
    }

    private func moveFocus(dx: Int, dy: Int) {
        if globeMode {
            // To the neighbour in that direction, as the cards lie.
            let index = focusID.flatMap { id in store.items.firstIndex { $0.id == id } }
            let next = index.map { GlobeView.neighbour(of: $0, dx: dx, dy: dy, count: store.items.count) ?? $0 } ?? 0
            focusID = store.items.indices.contains(next) ? store.items[next].id : nil
            return
        }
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
            let target = Int((share * Double(columns[next].count - 1)).rounded())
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
        TopBarLayout {
            HStack(spacing: 10) {
                Wordmark().frame(height: 12)
                Text("\(store.total) kayıt")
                    .font(.system(size: BarSize.text, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if store.pendingPreviews > 0 {
                    ProgressView().controlSize(.mini)
                        .help("\(store.pendingPreviews) link önizlemesi geliyor")
                }
            }
            .padding(.horizontal, 16)
            .frame(height: BarSize.height)
            .barBackground()
            .fixedSize()

            folderTabs
            HStack(spacing: 0) { typeFilter }

            HStack(spacing: BarSize.gap) {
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
            .frame(height: BarSize.height)
            .barBackground()
            .fixedSize()
            .animation(.spring(response: 0.32, dampingFraction: 0.78), value: globeMode)

            // (Not in a glass group: that draws its glass over their rims.)
            HStack(spacing: BarSize.gap) {
                // In the X folder, what the folder is for: the latest from there.
                if let x = store.xFolder, store.folderFilter == x.id {
                    BarButton(symbol: "arrow.clockwise", help: "X'ten yenileri getir (⌘⇧X)") { XBookmarks.shared.fetchNew() }
                }
                BarButton(symbol: "tray.and.arrow.down", help: "Yer imlerini içe aktar (⌘⇧I)") { store.showImport = true }
                BarButton(symbol: "gearshape", help: "Ayarlar (⌘,)") { ShortcutsWindow.show() }
                if let newer = settings.newerVersion {
                    BarButton(symbol: "arrow.down.circle.fill", help: "SaveX \(newer) çıktı. Güncelle…") { settings.showUpdate() }
                }
            }
            .fixedSize()
            }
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
                    Image(systemName: "plus").font(.system(size: BarSize.icon, weight: .semibold))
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
        .frame(height: BarSize.height)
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
            .frame(height: BarSize.height)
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
            .calmGlass(in: Capsule())
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var updateStrip: some View {
        if settings.announcesUpdate, let version = settings.newerVersion {
            HStack(spacing: 12) {
                if settings.updating {
                    ProgressView().controlSize(.small)
                    Text("SaveX \(version) indiriliyor…")
                        .font(.system(size: 13, weight: .medium))
                } else {
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 15)).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("SaveX \(version) çıktı").font(.system(size: 13, weight: .semibold))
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
                    .help("Yeni sürümü indirir, yerine koyar ve SaveX'i yeniden açar. Kitaplığına dokunulmaz.")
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
            .calmGlass(in: Capsule())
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
            .calmGlass(in: Capsule())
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
                let fitting = min(Self.columnRange.upperBound, max(Self.columnRange.lowerBound, Int(geo.size.width / 360)))
                CardWall(items: store.items, version: store.itemsVersion, columns: gridColumns == 0 ? fitting : gridColumns, selection: selection, focus: focusID) { tap($0) }
                .ignoresSafeArea()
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

    /// The one ground of everything in the top bar. Bare glass takes on whatever card is under it, so next to
    /// each other one group came out dark and tall and another pale with its edges gone. A shared shade and a
    /// thin rim give them all the same outline over any picture.
    func barBackground(interactive: Bool = false) -> some View {
        calmGlass(in: Capsule(), interactive: interactive)
    }

    /// Glass to read on, over the cards: the glass alone lets a picture's shapes and colours through, right
    /// under the words. Here what is behind is blurred until only its colour is left, and dimmed.
    /// (The blur is a small layer of our own. The system's materials did the same at three times the memory, and
    /// the grid dropped every other frame under them.)
    func calmGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        background {
            ZStack {
                CalmBlur(corner: (shape as? RoundedRectangle)?.cornerSize.width)
                shape.fill(Color(white: 0.06).opacity(0.62))
            }
        }
        .glass(in: shape, interactive: interactive)
        .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1).allowsHitTesting(false))
    }

    /// The floating bar is a window of its own over other apps, with nothing of ours behind it to blur.
    @ViewBuilder
    func calmGlass<S: InsettableShape>(in shape: S, unless floating: Bool) -> some View {
        if floating { glass(in: shape) } else { calmGlass(in: shape) }
    }
}

/// The top bar's measures: every group is as tall as the next, and so is everything inside them.
private enum BarSize {
    static let height = 38.0, inner = 30.0, gap = 8.0, icon = 13.0, text = 13.0
}

/// The SAVEX logotype, drawn from the bundled artwork so the letterforms stay exact.
struct Wordmark: View {
    private static let image: NSImage? = {
        guard let url = Bundle.main.url(forResource: "savex-wordmark-white", withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        return image
    }()

    var body: some View {
        if let image = Self.image {
            Image(nsImage: image).resizable().scaledToFit().foregroundStyle(.white)
        } else {
            Text("SAVEX").font(.system(size: 14, weight: .heavy)).fixedSize()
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
                Image(systemName: symbol).font(.system(size: BarSize.icon, weight: .semibold))
                if let label { Text(label).font(.system(size: BarSize.text, weight: .semibold)) }
            }
            .foregroundStyle(active ? Color.black : Color.white.opacity(hover ? 0.95 : 0.6))
            .padding(.horizontal, 12)
            .frame(height: BarSize.inner)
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
                Image(systemName: kind.barSymbol).font(.system(size: BarSize.icon, weight: .semibold))
                if active || labelled { Text(kind.label).font(.system(size: 13, weight: .semibold)).fixedSize() }
                Text("\(count)")
                    .font(.system(size: BarSize.text, weight: .medium))
                    .monospacedDigit()
                    .opacity(active ? 0.55 : 0.7)
            }
            .foregroundStyle(active ? Color.black : Color.white.opacity(hover ? 0.95 : 0.6))
            .padding(.horizontal, 12)
            .frame(height: BarSize.inner)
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
                .font(.system(size: BarSize.icon, weight: .semibold))
                .foregroundStyle(hover ? .primary : .secondary)
                .frame(width: BarSize.height, height: BarSize.height)
                .contentShape(Circle())
                .barBackground(interactive: true)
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

/// The top bar: the name at the left, the views at the right, and between them the folders and kinds.
/// The folders take the room they need as far as there is any, keeping some air on both sides; when there
/// is not enough they scroll. In a narrow window it is the air that goes first.
private struct TopBarLayout: Layout {
    private let spacing = BarSize.gap

    private func air(_ width: Double) -> Double { min(100, max(14, (width - 900) * 0.16)) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 1000, height: subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 38)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 4 else { return }
        let name = subviews[0].sizeThatFits(.unspecified), kinds = subviews[2].sizeThatFits(.unspecified), views = subviews[3].sizeThatFits(.unspecified)
        let between = kinds.width > 0 ? spacing : 0, all = subviews[1].sizeThatFits(.unspecified).width
        let free = bounds.width - name.width - views.width - kinds.width - between
        var air = air(bounds.width)
        // Short of showing every folder by only a little: some of the air is given up for that.
        if free - 2 * air < all, free - all >= 2 * min(air, 36) { air = (free - all) / 2 }
        let folders = max(120, min(all, free - 2 * air))
        let group = folders + between + kinds.width
        // In the middle of the window, unless that would bring it too close to either end.
        let left = bounds.minX + name.width + air, right = bounds.maxX - views.width - air - group
        let x = max(left, min(bounds.midX - group / 2, right))
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: folders, height: 38))
        subviews[2].place(at: CGPoint(x: x + folders + between, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        subviews[3].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
    }
}

/// The corner of a card: a spinner while its picture is being made, and under the pointer a
/// button that goes straight to the link (the page itself, or where a picture came from).
struct CardCorner: View {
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

/// Behind the bars the cards go out of focus, a little at the bar's inner side and more towards the window's
/// edge, so what is written on the bars is read against something soft. It ends where the bars end.
private struct EdgeBlur: View {
    let edge: VerticalEdge

    var body: some View {
        let outer: UnitPoint = edge == .top ? .top : .bottom
        let inner: UnitPoint = edge == .top ? .bottom : .top
        ProgressiveBlur(edge: edge)
            // A light shade with it, for white cards under white words; dark at the very edge, where a card
            // has to be gone and not a slab of itself.
            .overlay(LinearGradient(stops: [.init(color: Color(white: 0.035).opacity(0.9), location: 0),
                                            .init(color: Color(white: 0.035).opacity(0.45), location: 0.3),
                                            .init(color: Color(white: 0.035).opacity(0.2), location: 0.7),
                                            .init(color: .clear, location: 1)], startPoint: outer, endPoint: inner))
    }
}

/// An even, strong blur of what is behind, with round corners (`corner` nil: as round as it is tall). Worked
/// out at a quarter of the size: nothing fine is left in it anyway.
private struct CalmBlur: NSViewRepresentable {
    let corner: CGFloat?

    func makeNSView(context: Context) -> Pane { Pane() }
    func updateNSView(_ view: Pane, context: Context) { view.corner = corner; view.needsLayout = true }

    final class Pane: NSView {
        var corner: CGFloat?
        private var pane: CALayer?

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            guard ProgressiveBlur.available, let kind = NSClassFromString("CABackdropLayer") as? CALayer.Type,
                  let filters = NSClassFromString("CAFilter") as? NSObject.Type,
                  let blur = filters.perform(Selector(("filterWithType:")), with: "gaussianBlur")?.takeUnretainedValue() as? NSObject else { return }
            blur.setValue(22.0, forKey: "inputRadius")
            blur.setValue(true, forKey: "inputNormalizeEdges")
            let layer = kind.init()
            layer.filters = [blur]
            layer.setValue(0.25, forKey: "scale")
            layer.masksToBounds = true
            layer.cornerCurve = .continuous
            self.layer?.addSublayer(layer)
            pane = layer
        }

        required init?(coder: NSCoder) { fatalError("not used") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pane?.frame = bounds
            pane?.cornerRadius = corner ?? bounds.height / 2
            CATransaction.commit()
        }
    }
}

/// A blur whose strength follows a gradient: none at the inner side, full at the window's edge. It is the
/// layer the system's own toolbars use, reached by name because it has no public one; should a later macOS
/// not have it, a pane of thin material fading out takes its place.
private struct ProgressiveBlur: View {
    let edge: VerticalEdge
    static let available: Bool = NSClassFromString("CABackdropLayer") is CALayer.Type
        && (NSClassFromString("CAFilter") as? NSObject.Type)?.responds(to: Selector(("filterWithType:"))) == true

    var body: some View {
        if Self.available { Pane(edge: edge) } else {
            Rectangle().fill(.ultraThinMaterial)
                .mask(LinearGradient(colors: [.black, .black.opacity(0.6), .clear], startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top))
        }
    }

    private struct Pane: NSViewRepresentable {
        let edge: VerticalEdge
        func makeNSView(context: Context) -> Strip { Strip(edge: edge) }
        func updateNSView(_ view: Strip, context: Context) {}
    }

    private final class Strip: NSView {
        /// (A layer of its own: AppKit clears the filters of a view's main layer.)
        private var pane: CALayer?

        init(edge: VerticalEdge) {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = true
            pane = Self.make(top: edge == .top)
            if let pane { layer?.addSublayer(pane) }
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pane?.frame = bounds
            CATransaction.commit()
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        private static func make(top: Bool) -> CALayer? {
            guard let kind = NSClassFromString("CABackdropLayer") as? CALayer.Type,
                  let filters = NSClassFromString("CAFilter") as? NSObject.Type,
                  let blur = filters.perform(Selector(("filterWithType:")), with: "variableBlur")?.takeUnretainedValue() as? NSObject,
                  let ramp = ramp(top: top) else { return nil }
            blur.setValue(7.0, forKey: "inputRadius")
            blur.setValue(ramp, forKey: "inputMaskImage")
            blur.setValue(true, forKey: "inputNormalizeEdges")
            let layer = kind.init()
            layer.filters = [blur]
            layer.setValue(0.5, forKey: "scale")
            return layer
        }

        /// How strong the blur is from the window's edge (opaque) inwards (clear): gentle behind the bar.
        private static func ramp(top: Bool) -> CGImage? {
            guard let context = CGContext(data: nil, width: 1, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            for row in 0..<64 {
                let out = Double(row) / 63, away = top ? out : 1 - out   // 0 at the window's edge
                context.setFillColor(CGColor(gray: 0, alpha: pow(1 - away, 1.2)))
                context.fill(CGRect(x: 0, y: 63 - row, width: 1, height: 1))
            }
            return context.makeImage()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// MARK: Shared actions

/// Menu entries shared by the card context menu and the detail sidebar.
struct ItemActions: View {
    @EnvironmentObject private var store: LibraryStore
    let item: Item

    var body: some View {
        if let picture = store.pictureURL(item) {
            Button(item.kind == .image || item.kind == .link ? "Görseli Kopyala" : "Önizleme Görselini Kopyala") { ItemActions.copy(file: picture, asImage: true) }
            Divider()
        }
        if let link = item.url.flatMap(URL.init(string:)) {
            Button("Tarayıcıda Aç") { NSWorkspace.shared.open(link) }
            Button("Linki Kopyala") { ItemActions.copy(string: link.absoluteString) }
            if item.kind == .link {
                Button("Önizlemeye Sayfanın Görüntüsünü Koy") { Task { await store.shootCover(for: item.id) } }
            }
        }
        if let file = store.fileURL(item) {
            Button("Aç") { NSWorkspace.shared.open(file) }
            if item.kind != .image { Button("Dosyayı Kopyala") { ItemActions.copy(file: file, asImage: false) } }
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

    static func copy(file: URL, asImage: Bool, to pb: NSPasteboard = .general) {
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
