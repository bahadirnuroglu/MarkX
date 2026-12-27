import AppKit
import Combine
import SwiftUI

/// The grid. Every card is a few layers with finished pictures on them, placed once and moved by the
/// scroll view, so scrolling builds nothing and lays nothing out. (As SwiftUI views each card was put
/// together again as it came in, and at speed that was all the app did.) A screenful above and below is
/// kept ready. Only the card under the pointer gets a live view on top: its corner button, menu and drag.
struct CardWall: NSViewRepresentable {
    let items: [Item]
    var version = 0
    let columns: Int
    var selection: Set<Item.ID> = []
    var focus: Item.ID?
    let onOpen: (Item) -> Void

    func makeNSView(context: Context) -> CardWallView { CardWallView() }

    func updateNSView(_ view: CardWallView, context: Context) {
        view.wall.onOpen = onOpen
        view.wall.show(items, version: version, columns: columns, selection: selection, focus: focus)
    }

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
}

final class CardWallView: NSScrollView {
    let wall = Wall()

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasVerticalScroller = true
        scrollerStyle = .overlay
        automaticallyAdjustsContentInsets = false
        horizontalScrollElasticity = .none
        contentView.drawsBackground = false
        documentView = wall
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func moved() { wall.scrolled() }

    override func layout() {
        super.layout()
        wall.fit(width: contentView.bounds.width)
    }
}

/// The long sheet the cards are on.
final class Wall: NSView {
    private struct Spot {
        let item: Item
        let frame: CGRect
        let faceHeight: Double
    }

    private final class Card {
        let root = CALayer(), face = CALayer(), words = CALayer(), caption = CALayer()
        var badge: CALayer?
        /// What is on it now, to know when it has to change.
        var faceKey = "", captionKey = "", sharp = false
        var task: Task<Void, Never>?
        var asked = 0.0
    }

    var onOpen: (Item) -> Void = { _ in }

    /// (`top`: under the title bar and the tabs.)
    private static let side = 24.0, spacing = 16.0, top = 92.0, bottom = 120.0
    private static let rim = 6.0, corner = 24.0

    private var items: [Item] = []
    private var version = -1
    private var columns = 0
    private var width = 0.0
    private var selection: Set<Item.ID> = []
    private var focus: Item.ID?

    /// By column, each from the top down.
    private var spots: [[Spot]] = []
    private var place: [Item.ID: (column: Int, row: Int)] = [:]
    private var cards: [Item.ID: Card] = [:]
    private var spare: [Card] = []

    private var hover: NSHostingView<HoverCard>?
    private var hovered: Item.ID?
    private var hoverWait: DispatchWorkItem?
    private var pressed: Item.ID?
    private var busy: [Item.ID: NSHostingView<CardCorner>] = [:]
    private var watching: AnyCancellable?
    private var elements: [CardElement] = []
    /// Where the window stood when the cards were last seen to.
    private var doneAt = -1e9

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        NotificationCenter.default.addObserver(self, selector: #selector(rest), name: Rest.begin, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(wake), name: Rest.end, object: nil)
        watching = CoverActivity.shared.$ids.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.showBusy() }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Nobody is looking: the cards come down, and go back up when somebody is.
    @objc private func rest() {
        for card in cards.values { card.task?.cancel(); card.root.removeFromSuperlayer() }
        cards = [:]
        spare = []
        CardInk.trim()
        hideHover()
    }

    @objc private func wake() { refresh() }

    // MARK: What to show

    func show(_ items: [Item], version: Int, columns: Int, selection: Set<Item.ID>, focus: Item.ID?) {
        let fresh = version != self.version, turned = columns != self.columns
        let marks = selection != self.selection || focus != self.focus
        let moveTo = focus != self.focus ? focus : nil
        guard fresh || turned || marks else { return }
        (self.items, self.version, self.columns, self.selection, self.focus) = (items, version, columns, selection, focus)
        if fresh || turned { arrange(glide: turned && !spots.isEmpty) } else { refresh() }
        if let moveTo { bring(moveTo) }
    }

    func fit(width: Double) {
        guard abs(width - self.width) > 0.5, width > 100 else { return }
        self.width = width
        arrange(glide: false)
    }

    /// Works out where every card goes. `glide`: the cards on screen move there instead of jumping.
    private func arrange(glide: Bool) {
        guard width > 100, columns > 0 else { return }
        // The card nearest the top of the window stays where it is while the columns change around it.
        let port = visibleRect
        var anchor: (id: Item.ID, offset: Double)?
        if port.minY > 40 {
            for column in spots { if let spot = column.first(where: { $0.frame.maxY > port.minY + Self.top }) {
                if anchor == nil || spot.frame.minY < port.minY + anchor!.offset { anchor = (spot.item.id, spot.frame.minY - port.minY) }
            } }
        }

        let cardWidth = ((width - 2 * Self.side - Double(columns - 1) * Self.spacing) / Double(columns)).rounded(.down)
        let split = CardWall.split(items, columns: columns)
        spots = []
        place = [:]
        place.reserveCapacity(items.count)
        var tallest = 0.0
        for (c, column) in split.enumerated() {
            var y = Self.top, list: [Spot] = []
            list.reserveCapacity(column.count)
            let x = Self.side + Double(c) * (cardWidth + Self.spacing)
            for (r, item) in column.enumerated() {
                let face = CardInk.faceHeight(item, width: cardWidth - 2 * Self.rim)
                let height = (Self.rim + face + CardInk.captionHeight(item, width: cardWidth)).rounded()
                list.append(Spot(item: item, frame: CGRect(x: x, y: y, width: cardWidth, height: height), faceHeight: face))
                place[item.id] = (c, r)
                y += height + Self.spacing
            }
            tallest = max(tallest, y)
            spots.append(list)
        }
        let height = max(tallest - Self.spacing + Self.bottom, enclosingScrollView?.contentView.bounds.height ?? 0)
        setFrameSize(NSSize(width: width, height: height))
        if let anchor, let at = place[anchor.id], let clip = enclosingScrollView?.contentView {
            let y = max(0, min(spots[at.column][at.row].frame.minY - anchor.offset, height - clip.bounds.height))
            clip.scroll(to: NSPoint(x: 0, y: y))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
        hideHover()
        refresh(glide: glide)
    }

    private func bring(_ id: Item.ID) {
        guard let at = place[id], let scroll = enclosingScrollView else { return }
        let frame = spots[at.column][at.row].frame, port = scroll.contentView.bounds.height
        let y = max(0, min(frame.midY - port / 2, bounds.height - port))
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            scroll.contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: y))
        }
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    // MARK: Cards

    func scrolled() {
        // Not in the middle of a click: it would be lost with the view that took it.
        if NSEvent.pressedMouseButtons == 0 { hideHover() }
        // There is nearly a screenful ready each way: only every so often is there anything to do.
        let y = enclosingScrollView?.contentView.bounds.minY ?? 0
        if abs(y - doneAt) > 120 { refresh(moving: true) }
        scheduleHover(after: 0.09)
    }

    /// The spots within `rect`: found by halving, not by looking at every card.
    private func spots(in rect: CGRect) -> [Spot] {
        var out: [Spot] = []
        for column in spots {
            var low = 0, high = column.count
            while low < high {
                let middle = (low + high) / 2
                if column[middle].frame.maxY < rect.minY { low = middle + 1 } else { high = middle }
            }
            while low < column.count, column[low].frame.minY < rect.maxY { out.append(column[low]); low += 1 }
        }
        return out
    }

    /// `moving`: only the window has moved, so the cards already up are as they should be.
    private func refresh(glide: Bool = false, moving: Bool = false) {
        guard let root = layer, let clip = enclosingScrollView?.contentView, !Rest.resting else { return }
        let port = clip.bounds
        doneAt = port.minY
        let scale = window?.backingScaleFactor ?? 2
        // Nearest the middle of the window last: the last one asked for is the first to be unpacked.
        let wanted = spots(in: port.insetBy(dx: 0, dy: -port.height * 0.9))
            .sorted { abs($0.frame.midY - port.midY) > abs($1.frame.midY - port.midY) }
        let keep = Set(wanted.map(\.item.id))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, card) in cards where !keep.contains(id) {
            card.root.removeFromSuperlayer()
            if card.task != nil, Bench.on { Bench.gone += 1 }
            card.task?.cancel()
            card.task = nil
            card.faceKey = ""
            card.face.contents = nil
            cards[id] = nil
            if spare.count < 60 { spare.append(card) }
        }
        for spot in wanted {
            let old = cards[spot.item.id]
            if moving, old != nil { continue }
            let card = old ?? spare.popLast() ?? make()
            if old == nil {
                cards[spot.item.id] = card
                root.addSublayer(card.root)
            }
            let from = card.root.frame
            dress(card, spot, scale: scale)
            if glide, old != nil, from != card.root.frame {
                move(card.root, from: from)
            }
        }
        CATransaction.commit()
        if Bench.on {
            let near = wanted.filter { $0.item.thumbName != nil && $0.frame.intersects(port) }
            if !near.isEmpty { Bench.empties.append(Double(near.filter { cards[$0.item.id]?.face.contents == nil }.count) / Double(near.count)) }
        }
        if !busy.isEmpty || !CoverActivity.shared.ids.isEmpty { showBusy() }
    }

    private func make() -> Card {
        let card = Card()
        card.root.cornerRadius = Self.corner
        card.root.cornerCurve = .continuous
        card.root.backgroundColor = CGColor(gray: 1, alpha: 0.075)
        card.face.cornerRadius = Self.corner - Self.rim
        card.face.cornerCurve = .continuous
        card.face.masksToBounds = true
        card.face.backgroundColor = CGColor(gray: 1, alpha: 0.06)
        card.face.contentsGravity = .resizeAspectFill
        card.face.minificationFilter = .trilinear
        card.words.contentsGravity = .topLeft
        card.caption.contentsGravity = .topLeft
        for layer in [card.face, card.words, card.caption] { card.root.addSublayer(layer) }
        return card
    }

    private func dress(_ card: Card, _ spot: Spot, scale: Double) {
        let item = spot.item, frame = spot.frame
        if card.root.frame != frame {
            card.root.frame = frame
            card.face.frame = CGRect(x: Self.rim, y: Self.rim, width: frame.width - 2 * Self.rim, height: spot.faceHeight)
            card.words.frame = card.face.frame
            let y = Self.rim + spot.faceHeight
            card.caption.frame = CGRect(x: 0, y: y, width: frame.width, height: frame.height - y)
        }
        let selected = selection.contains(item.id), focused = focus == item.id
        card.root.borderColor = CGColor(gray: 1, alpha: selected ? 1 : focused ? 0.85 : 0.09)
        card.root.borderWidth = selected ? 3 : focused ? 2 : 1
        if selected, card.badge == nil {
            let badge = CALayer()
            badge.contents = CardInk.badge(scale: scale)
            card.root.addSublayer(badge)
            card.badge = badge
        } else if !selected { card.badge?.removeFromSuperlayer(); card.badge = nil }
        card.badge?.frame = CGRect(x: frame.width - 14 - 24, y: 14, width: 24, height: 24)

        let captionKey = "\(item.id)|\(Int(frame.width))|\(scale)|\(item.displayTitle)|\(CardInk.meta(item))"
        if card.captionKey != captionKey {
            card.captionKey = captionKey
            card.caption.contentsScale = scale
            card.caption.contents = CardInk.caption(item, key: captionKey, size: card.caption.bounds.size, scale: scale)
        }
        paint(card, item, scale: scale)
    }

    /// The picture (or, without one, the words) on a card's face.
    private func paint(_ card: Card, _ item: Item, scale: Double) {
        let size = card.face.bounds.size
        // By its longer side, so a tall picture is as sharp as a wide one.
        let need = max(size.width, size.height) * scale
        let pixels = need > 700 ? 1000 : need > 380 ? 640 : 320
        let key = item.thumbName.map { "\($0)@\(pixels)" } ?? "\(item.id)|\(Int(size.width))|\(item.note.hashValue)|\(item.host ?? "")"
        guard card.faceKey != key else { return }
        let same = item.thumbName.map { card.faceKey.hasPrefix($0) } ?? false
        card.faceKey = key
        card.task?.cancel()
        card.task = nil
        guard let name = item.thumbName else {
            card.face.contents = nil
            card.words.contentsScale = scale
            card.words.contents = CardInk.words(item, key: key, size: size, scale: scale)
            return
        }
        card.words.contents = nil
        if let ready = ThumbCache.shared.ready(named: name, pixels: pixels) {
            card.face.contents = ready
            if Bench.on { Bench.waits.append(0) }
            return
        }
        // Soft for the moment the real picture takes, rather than empty.
        if !same { card.face.contents = ThumbCache.shared.glimpse(named: name) }
        let asked = CACurrentMediaTime()
        card.task = Task { @MainActor [weak card] in
            let made = await ThumbCache.shared.prepare(named: name, pixels: pixels)
            guard let card, card.faceKey == key, !Task.isCancelled else { return }
            card.task = nil
            guard let made else { return }
            if Bench.on { Bench.waits.append((CACurrentMediaTime() - asked) * 1000) }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            card.face.contents = made
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.16
            card.face.add(fade, forKey: "contents")
            CATransaction.commit()
        }
    }

    /// From where it was to where it now belongs, position and size together.
    private func move(_ layer: CALayer, from old: CGRect) {
        func spring(_ path: String, _ from: Any, _ to: Any) -> CASpringAnimation {
            let a = CASpringAnimation(keyPath: path)
            (a.mass, a.stiffness, a.damping) = (1, 340, 32)
            (a.fromValue, a.toValue, a.duration) = (from, to, a.settlingDuration)
            return a
        }
        layer.add(spring("position", NSValue(point: NSPoint(x: old.midX, y: old.midY)), NSValue(point: layer.position)), forKey: "position")
        let shrink = CATransform3DMakeScale(old.width / layer.bounds.width, old.width / layer.bounds.width, 1)
        layer.add(spring("transform", NSValue(caTransform3D: shrink), NSValue(caTransform3D: CATransform3DIdentity)), forKey: "transform")
    }

    // MARK: The pointer

    private func spot(at point: NSPoint) -> Spot? {
        spots(in: CGRect(x: point.x, y: point.y, width: 1, height: 1)).first { $0.frame.contains(point) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { point(at: convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { point(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { hideHover() }

    /// While the wall is moving nothing is hovered; once it rests, whatever is under the pointer is.
    private func scheduleHover(after delay: Double) {
        hoverWait?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let window = self.window, NSApp.isActive else { return }
            let here = window.mouseLocationOutsideOfEventStream
            guard let content = window.contentView, let hit = content.hitTest(content.superview?.convert(here, from: nil) ?? here),
                  hit === self || hit.isDescendant(of: self) else { return }
            self.point(at: self.convert(here, from: nil))
        }
        hoverWait = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func point(at point: NSPoint) {
        guard let spot = spot(at: point) else { hideHover(); return }
        guard hovered != spot.item.id || hover?.superview == nil else { return }
        let view = HoverCard(item: spot.item, marked: selection.contains(spot.item.id) || focus == spot.item.id) { [weak self] in self?.onOpen(spot.item) }
        if let hover { hover.rootView = view } else {
            let fresh = NSHostingView(rootView: view)
            fresh.sizingOptions = []
            hover = fresh
        }
        hovered = spot.item.id
        hover!.frame = spot.frame
        if hover!.superview == nil { addSubview(hover!) }
    }

    private func hideHover() {
        guard hovered != nil else { return }
        hovered = nil
        hover?.removeFromSuperview()
    }

    // A click that comes before the pointer has moved (a tap right after a scroll).
    override func mouseDown(with event: NSEvent) { pressed = spot(at: convert(event.locationInWindow, from: nil))?.item.id }

    override func mouseUp(with event: NSEvent) {
        // The wall may still have been gliding: what was pressed is what is meant.
        if let pressed, let at = place[pressed] { onOpen(spots[at.column][at.row].item) }
        pressed = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        point(at: convert(event.locationInWindow, from: nil))
        if let hover, hover.superview != nil { hover.rightMouseDown(with: event) } else { super.rightMouseDown(with: event) }
    }

    /// Spinners on the cards whose page picture is being taken.
    private func showBusy() {
        let ids = CoverActivity.shared.ids
        for (id, view) in busy where !ids.contains(id) || cards[id] == nil { view.removeFromSuperview(); busy[id] = nil }
        for id in ids {
            guard cards[id] != nil, let at = place[id] else { continue }
            let spot = spots[at.column][at.row]
            let view = busy[id] ?? NSHostingView(rootView: CardCorner(item: spot.item, hover: false))
            view.frame = CGRect(x: spot.frame.minX + 14, y: spot.frame.minY + 14, width: 28, height: 28)
            if busy[id] == nil { busy[id] = view; addSubview(view) }
        }
    }

    // MARK: Assistive software

    private final class CardElement: NSAccessibilityElement {
        var press: () -> Void = {}
        override func accessibilityPerformPress() -> Bool { press(); return true }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Kayıtlar" }
    override func accessibilityChildren() -> [Any]? {
        guard let window else { return [] }
        elements = spots(in: visibleRect).map { spot in
            let element = CardElement()
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel(spot.item.displayTitle)
            element.setAccessibilityParent(self)
            element.setAccessibilityFrame(window.convertToScreen(convert(spot.frame, to: nil)))
            element.press = { [weak self] in self?.onOpen(spot.item) }
            return element
        }
        return elements
    }
}

/// What the card under the pointer gains: a brighter edge, the corner button, its menu, and being draggable.
private struct HoverCard: View {
    let item: Item
    /// Already ringed (selected, or the arrow keys are on it): no second edge.
    let marked: Bool
    let onTap: () -> Void

    var body: some View {
        RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
            .fill(Color.white.opacity(0.001))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Color.white.opacity(marked ? 0 : 0.3), lineWidth: 1))
            .overlay(alignment: .topLeading) { CardCorner(item: item, hover: true).padding(14) }
            .contentShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .onTapGesture(perform: onTap)
            // Out to another app: the file itself, or the link.
            .onDrag { ItemActions.dragProvider(for: item) } preview: {
                if let name = item.thumbName, let image = ThumbCache.shared.ready(named: name) ?? ThumbCache.shared.glimpse(named: name) {
                    Image(decorative: image, scale: 1).resizable().scaledToFit().frame(width: 180).clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    Text(item.displayTitle).font(.system(size: 13, weight: .semibold)).padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.2)))
                }
            }
            .contextMenu { ItemActions(item: item) }
            .environmentObject(LibraryStore.shared)
            .environment(\.colorScheme, .dark)
            .accessibilityHidden(true)
    }
}

/// The writing on a card, drawn once into pictures.
@MainActor
private enum CardInk {
    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let metaFont = NSFont.systemFont(ofSize: 12)
    private static let noteFont = NSFont.systemFont(ofSize: 15)
    private static let line = 16.0, metaLine = 15.0
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()
    private static var widths: [String: Double] = [:]
    private static var noteHeights: [String: Double] = [:]
    private static var symbols: [String: CGImage] = [:]

    static func trim() { cache.removeAllObjects() }

    // MARK: Sizes

    /// Whether a title needs its second line. Measured only when a guess by its length is not good enough.
    private static func twoLines(_ title: String, room: Double) -> Bool {
        let guess = Double(title.count) * 7.1
        if title.utf8.count == title.count { if guess < room * 0.7 { return false }; if guess > room * 1.6 { return true } }
        if let known = widths[title] { return known > room }
        let width = NSAttributedString(string: title, attributes: [.font: titleFont]).size().width
        widths[title] = width
        return width > room
    }

    static func captionHeight(_ item: Item, width: Double) -> Double {
        12 + (twoLines(item.displayTitle, room: width - 61) ? 2 * line : line) + 3 + metaLine + 14
    }

    static func faceHeight(_ item: Item, width: Double) -> Double {
        if item.thumbName != nil { return (width / item.layoutAspect).rounded() }
        guard item.showsText else { return (width / 2.2).rounded() }
        let key = "\(item.id)|\(Int(width))|\(item.note.count)"
        if let known = noteHeights[key] { return known }
        let text = NSAttributedString(string: String(item.note.prefix(900)), attributes: noteStyle)
        let full = text.boundingRect(with: NSSize(width: width - 40, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        let height = (min(full, 10 * 21) + 40).rounded(.up)
        noteHeights[key] = height
        return height
    }

    // MARK: Drawing

    private static let noteStyle: [NSAttributedString.Key: Any] = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        return [.font: noteFont, .foregroundColor: NSColor(white: 1, alpha: 0.86), .paragraphStyle: style]
    }()

    private static func cut(_ alignment: NSTextAlignment = .left) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = alignment
        return style
    }

    static func meta(_ item: Item) -> String {
        // Where it is from comes first: on a narrow card that is what is left when the line is cut.
        var parts: [String] = []
        if let host = item.host { parts.append(host) }
        parts.append(RelativeTime.text(item.createdAt))
        if !item.keywords.isEmpty, item.displayTitle == item.title { parts.append(Keywords.join(item.keywords)) }
        return parts.joined(separator: " · ")
    }

    static func caption(_ item: Item, key: String, size: CGSize, scale: Double) -> CGImage? {
        picture(key, size: size, scale: scale) {
            symbol(item.kind.symbol, size: 13, weight: .medium, alpha: 0.55, in: CGRect(x: 16, y: 12, width: 18, height: 18), scale: scale)
            let room = size.width - 61, title = item.displayTitle
            let two = twoLines(title, room: room)
            NSAttributedString(string: title, attributes: [.font: titleFont, .foregroundColor: NSColor.white, .paragraphStyle: two ? wrap : cut()])
                .draw(with: CGRect(x: 45, y: 12, width: room, height: two ? 2 * line + 1 : line + 1), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            NSAttributedString(string: meta(item), attributes: [.font: metaFont, .foregroundColor: NSColor(white: 1, alpha: 0.55), .paragraphStyle: cut()])
                .draw(with: CGRect(x: 45, y: 12 + (two ? 2 * line : line) + 3, width: room, height: metaLine + 1), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    private static let wrap: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        return style
    }()

    /// A card without a picture: what was written, or the name of the site.
    static func words(_ item: Item, key: String, size: CGSize, scale: Double) -> CGImage? {
        picture(key, size: size, scale: scale) {
            if item.showsText {
                NSAttributedString(string: String(item.note.prefix(900)), attributes: noteStyle)
                    .draw(with: CGRect(x: 20, y: 20, width: size.width - 40, height: size.height - 38), options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
                return
            }
            let host = item.host
            let points = host == nil ? 30.0 : 18.0
            symbol(item.kind.symbol, size: points, weight: .light, alpha: 0.28,
                   in: CGRect(x: 0, y: size.height / 2 - (host == nil ? 20 : 26), width: size.width, height: host == nil ? 40 : 24), scale: scale)
            if let host {
                NSAttributedString(string: host, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor(white: 1, alpha: 0.55), .paragraphStyle: cut(.center)])
                    .draw(with: CGRect(x: 12, y: size.height / 2 + 4, width: size.width - 24, height: 20), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
        }
    }

    static func badge(scale: Double) -> CGImage? {
        picture("badge|\(scale)", size: CGSize(width: 24, height: 24), scale: scale) {
            NSColor.white.setFill()
            NSBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 24, height: 24)).fill()
            symbol("checkmark", size: 11, weight: .heavy, alpha: 1, black: true, in: CGRect(x: 0, y: 0, width: 24, height: 24), scale: scale)
        }
    }

    private static func symbol(_ name: String, size: Double, weight: NSFont.Weight, alpha: Double, black: Bool = false, in box: CGRect, scale: Double) {
        let colour = NSColor(white: black ? 0 : 1, alpha: alpha)
        let look = NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(.init(paletteColors: [colour]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(look) else { return }
        image.draw(in: CGRect(x: box.midX - image.size.width / 2, y: box.midY - image.size.height / 2, width: image.size.width, height: image.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private static func picture(_ key: String, size: CGSize, scale: Double, _ draw: () -> Void) -> CGImage? {
        if let hit = cache.object(forKey: key as NSString) { return hit }
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
        guard w > 0, h > 0, let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.translateBy(x: 0, y: Double(h))
        context.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { return nil }
        cache.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * h)
        return image
    }
}
