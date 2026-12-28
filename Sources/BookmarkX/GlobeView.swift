import AppKit
import SwiftUI

/// Smooths every input (drag, scroll wheel, fling, zoom) into one continuous motion:
/// input moves a target, and what is drawn chases it a little on every screen refresh.
@MainActor
final class GlobeMotion: NSObject, ObservableObject {
    static let zoomRange = 0.12...2.2
    /// The farthest out: far enough to see the whole globe (set by the view, which knows how big it is).
    var minZoom = 0.25
    private static let zoomKey = "globe.closeness"

    @Published private(set) var pan = CGSize.zero
    /// How close the globe is: 1 is the size it opens at.
    @Published private(set) var zoom: Double
    private var target = CGSize.zero
    private var zoomTarget: Double
    private var link: CADisplayLink?
    private var fallback: Timer?
    private var last = CACurrentMediaTime()
    var limit = CGSize(width: 1, height: 1)
    /// The dome the cards slide over, in points of screen, as it is from far away.
    var dome = 1000.0

    /// How much wider the dome is up close. From afar the cards make a ball; the nearer you come the flatter
    /// it gets, as with any ball. (With one dome for every distance, large cards at the sides were bent askew.)
    static func flattening(_ zoom: Double) -> Double { pow(max(1, zoom / 0.35), 0.9) }

    /// How far along the honeycomb (at zoom 1) a spot `off` points from the middle of the screen is.
    private func reach(_ off: Double, at zoom: Double) -> Double {
        let radius = dome * Self.flattening(zoom)
        return radius * asin(min(0.97, off / radius)) / zoom
    }
    /// False while something covers the globe.
    var enabled = true
    /// Middle of the globe in window coordinates (top-left origin), to zoom toward the pointer.
    var center = CGPoint.zero

    /// The globe on screen, for the bench.
    static weak var current: GlobeMotion?

    override init() {
        let stored = UserDefaults.standard.double(forKey: Self.zoomKey)
        let start = stored > 0 ? min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, stored)) : 1
        zoom = start
        zoomTarget = start
        super.init()
        Self.current = self
    }

    func move(to value: CGSize) {
        target = CGSize(width: min(limit.width, max(-limit.width, value.width)),
                        height: min(limit.height, max(-limit.height, value.height)))
        start()
    }

    func nudge(_ delta: CGSize) {
        move(to: CGSize(width: target.width + delta.width, height: target.height + delta.height))
    }

    var destination: CGSize { target }

    /// A zoom kept from before may be farther out than this globe allows.
    func keepZoomInRange() {
        guard zoomTarget < minZoom else { return }
        zoomTarget = minZoom
        start()
    }

    /// Zooms by `factor`, keeping what is under `point` (window coordinates) under it.
    func zoom(by factor: Double, toward point: CGPoint?) {
        let old = zoomTarget
        let new = min(Self.zoomRange.upperBound, max(minZoom, old * factor))
        guard new != old else { return }
        zoomTarget = new
        if let point {
            // How far along the dome the pointer is from its top; that spot stays put.
            let dx = point.x - center.x, dy = point.y - center.y
            let off = (dx * dx + dy * dy).squareRoot()
            if off > 1 {
                let along = (reach(off, at: new) - reach(off, at: old)) / off
                target.width += dx * along
                target.height += dy * along
            }
        }
        move(to: target)
    }

    private func start() {
        guard link == nil, fallback == nil else { return }
        last = CACurrentMediaTime()
        // In step with the display, so the motion has no judder.
        if let screen = NSApp.mainWindow?.screen ?? NSScreen.main {
            let link = screen.displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        } else {
            let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.step() }
            }
            RunLoop.main.add(timer, forMode: .common)
            fallback = timer
        }
    }

    @objc private func tick(_ link: CADisplayLink) { step() }

    private func step() {
        let now = CACurrentMediaTime()
        let dt = min(0.05, now - last)
        last = now
        let k = 1 - exp(-dt * 11.5)
        let dx = target.width - pan.width, dy = target.height - pan.height
        let dz = log(zoomTarget / zoom)
        if abs(dx) < 0.05, abs(dy) < 0.05, abs(dz) < 0.0005 {
            pan = target
            zoom = zoomTarget
            link?.invalidate()
            link = nil
            fallback?.invalidate()
            fallback = nil
            UserDefaults.standard.set(zoom, forKey: Self.zoomKey)
        } else {
            pan = CGSize(width: pan.width + dx * k, height: pan.height + dy * k)
            zoom *= exp(dz * k)
        }
    }
}

/// The second way to browse: the cards lie side by side in a honeycomb, and the window looks at it over
/// a gentle dome. Drag or scroll and the honeycomb slides across; the dome stays, so a card flattens as
/// it comes to the middle and leans away as it leaves.
struct GlobeView: View {
    let items: [Item]
    /// False while something covers the globe (the viewer), so scrolling there doesn't turn it.
    let enabled: Bool
    var selection: Set<Item.ID> = []
    /// The card the arrow keys are on: it is ringed, and the globe turns to bring it to the middle.
    var focus: Item.ID?
    let onOpen: (Item) -> Void

    @StateObject private var motion = GlobeMotion()
    @State private var dragStart: CGSize?
    @State private var scrollMonitor: Any?
    @State private var hovering = false
    /// The card under the pointer comes forward, so it must also draw above its neighbours.
    @State private var liftedID: Item.ID?
    @State private var hoverID: Item.ID?

    /// Points between neighbouring cards in a row, at zoom 1.
    private let gap = 20.0
    private var pan: CGSize { motion.pan }

    /// Where the cards sit, in points from the middle at zoom 1: rows shifted by half a card, filled from
    /// the middle outwards. The first item is in the middle, the next ones around it.
    fileprivate struct Layout {
        let cells: [CGPoint]
        /// How far the outermost cards are, sideways and up or down.
        let reach: CGSize

        static func make(count: Int, cellWidth: Double, cellHeight: Double) -> Layout {
            guard count > 0 else { return Layout(cells: [], reach: .zero) }
            // A patch a little wider than tall, like the window.
            let wide = 1.25
            let across = (Double(count) * cellWidth * cellHeight / .pi).squareRoot()
            let columns = Int(across * wide / cellWidth) + 3, rows = Int(across / cellHeight) + 3
            var cells: [(point: CGPoint, away: Double)] = []
            for row in -rows...rows {
                let shift = row.isMultiple(of: 2) ? 0.0 : 0.5
                for column in -columns...columns {
                    let x = (Double(column) + shift) * cellWidth, y = Double(row) * cellHeight
                    cells.append((CGPoint(x: x, y: y), x * x / (wide * wide) + y * y))
                }
            }
            // Equally far ones go top to bottom, left to right, so the order never depends on chance.
            cells.sort { a, b in
                if abs(a.away - b.away) > 0.01 { return a.away < b.away }
                return a.point.y != b.point.y ? a.point.y < b.point.y : a.point.x < b.point.x
            }
            let used = cells.prefix(count).map(\.point)
            return Layout(cells: used, reach: CGSize(width: used.map { abs($0.x) }.max() ?? 0, height: used.map { abs($0.y) }.max() ?? 0))
        }
    }

    private static var walked: (count: Int, layout: Layout)?

    /// The card next to `index` in a direction, for the arrow keys.
    static func neighbour(of index: Int, dx: Int, dy: Int, count: Int) -> Int? {
        if walked?.count != count { walked = (count, Layout.make(count: count, cellWidth: 360, cellHeight: 277)) }
        guard let cells = walked?.layout.cells, cells.indices.contains(index) else { return nil }
        let here = cells[index]
        let near = cells.indices.filter { i in
            let x = cells[i].x - here.x, y = cells[i].y - here.y
            return dx != 0 ? abs(y) < 1 && x * Double(dx) > 1 : abs(y - Double(dy) * 277) < 1
        }
        return near.min { hypot(cells[$0].x - here.x, cells[$0].y - here.y) < hypot(cells[$1].x - here.x, cells[$1].y - here.y) }
    }

    /// The layout is worked out once for a library of a size, not on every frame of a turn.
    private final class LayoutCache {
        var key = ""
        var layout = Layout(cells: [], reach: .zero)
    }
    @State private var layoutCache = LayoutCache()

    private func layout(cardWidth: Double, cardHeight: Double) -> Layout {
        let key = "\(items.count)|\(Int(cardWidth))"
        if layoutCache.key != key {
            layoutCache.key = key
            layoutCache.layout = Layout.make(count: items.count, cellWidth: cardWidth + gap, cellHeight: cardHeight + gap + 2)
        }
        return layoutCache.layout
    }

    private struct Metrics {
        /// The dome's radius in points of screen: from afar, and at this zoom.
        let dome, radius: Double
        let cardWidth, cardHeight: Double
        let layout: Layout
        /// Cards are laid out at this many times their normal size, text included, so they stay sharp up close.
        let zoom: Double
        /// How strongly a turned card narrows toward its far edge: the card's width over the viewing distance.
        let perspective: Double
    }

    private func metrics(_ size: CGSize) -> Metrics {
        let zoom = motion.zoom
        let cardWidth = min(340, max(210, size.width * 0.25))
        let cardHeight = cardWidth * 0.75
        // Three quarters of the window's width; never so small that the dome's own edge comes into view.
        let corner = (size.width * size.width + size.height * size.height).squareRoot() / 2
        let dome = max(size.width * 0.75, corner / 0.8, 1)
        let radius = dome * GlobeMotion.flattening(zoom)
        return Metrics(dome: dome, radius: radius, cardWidth: cardWidth, cardHeight: cardHeight,
                       layout: layout(cardWidth: cardWidth, cardHeight: cardHeight), zoom: zoom,
                       perspective: cardWidth * zoom / (radius * 2.4))
    }

    var body: some View {
        GeometryReader { geo in
            let m = metrics(geo.size)
            let _ = motion.enabled = enabled
            let _ = motion.center = CGPoint(x: geo.frame(in: .global).midX, y: geo.frame(in: .global).midY)
            let _ = motion.dome = m.dome
            let places = placements(m, in: geo.size)
            let cardSize = CGSize(width: m.cardWidth * m.zoom, height: m.cardHeight * m.zoom)
            ZStack {
                // The ball itself is not drawn: only the cards are, and their curve is what shows its shape.
                // Every card is a picture on a layer that the graphics card moves; nothing is laid out again
                // while the globe turns. (As SwiftUI views, a few hundred cards were rebuilt on every frame.)
                GlobeLayers(places: places, cardSize: cardSize, zoom: m.zoom, perspective: m.perspective,
                            selection: selection, focus: focus, lifted: liftedID, onOpen: onOpen)
                // Only the card under the pointer is a live view: it lifts, leans, and has the menu.
                if let place = places.first(where: { $0.item.id == liftedID }) {
                    GlobeCard(item: place.item, size: cardSize, zoom: m.zoom, selected: selection.contains(place.item.id), focused: focus == place.item.id)
                        .frame(width: cardSize.width, height: cardSize.height)
                        .onTapGesture { onOpen(place.item) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(place.item.displayTitle)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { onOpen(place.item) }
                        .rotation3DEffect(.radians(place.turn), axis: place.axis, perspective: m.perspective)
                        .scaleEffect(place.scale)
                        .opacity(place.opacity)
                        .offset(x: place.x, y: place.y)
                        .id(place.item.id)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let point):
                    let hit = Self.card(at: point, in: geo.size, places: places, cardSize: cardSize)?.item.id
                    hoverID = hit
                    if let hit { liftedID = hit } else { settle() }
                case .ended:
                    hoverID = nil
                    settle()
                }
            }
            .onTapGesture { point in
                if let place = Self.card(at: point, in: geo.size, places: places, cardSize: cardSize) { onOpen(place.item) }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        let start = dragStart ?? motion.destination
                        dragStart = start
                        motion.move(to: CGSize(width: start.width + value.translation.width / m.zoom,
                                               height: start.height + value.translation.height / m.zoom))
                    }
                    .onEnded { value in
                        let start = dragStart ?? motion.destination
                        dragStart = nil
                        // Let go and it glides on a little: half of what the system would make of the fling.
                        let on = 0.48
                        func end(_ now: Double, _ predicted: Double) -> Double { (now + (predicted - now) * on) / m.zoom }
                        motion.move(to: CGSize(width: start.width + end(value.translation.width, value.predictedEndTranslation.width),
                                               height: start.height + end(value.translation.height, value.predictedEndTranslation.height)))
                    }
            )
            .onHover { hovering = $0 }
            .onAppear {
                updateLimit(m, geo.size)
                installScroll()
            }
            .onChange(of: geo.size) { _, size in
                updateLimit(metrics(size), size)
                motion.nudge(.zero)
            }
            .zoomScroll(enabled: enabled) { factor, point in
                motion.zoom(by: factor, toward: point)
            }
            .onChange(of: items.count) { _, _ in
                updateLimit(m, geo.size)
                motion.nudge(.zero)
            }
            .onChange(of: focus) { _, id in
                guard let id, let index = items.firstIndex(where: { $0.id == id }), index < m.layout.cells.count else { return }
                let cell = m.layout.cells[index]
                motion.move(to: CGSize(width: -cell.x, height: -cell.y))
            }
            .onDisappear {
                if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
                scrollMonitor = nil
            }
        }
    }

    // MARK: Layout

    fileprivate struct Placement: Identifiable {
        let item: Item
        let x, y, scale, opacity, depth: Double
        /// The card's tilt as a single rotation: how far, and around what.
        let turn: Double
        let axis: (x: CGFloat, y: CGFloat, z: CGFloat)
        var id: Item.ID { item.id }
    }

    private func placements(_ m: Metrics, in size: CGSize) -> [Placement] {
        let cells = m.layout.cells
        var result: [Placement] = []
        // Only what the window shows, and half a card around it: that much is ready before it slides in.
        let edgeX = size.width / 2 + m.cardWidth * m.zoom, edgeY = size.height / 2 + m.cardHeight * m.zoom
        // Positions first; an item is only touched once its card is known to show.
        for index in 0..<min(items.count, cells.count) {
            // How far along the dome from its top, and which way.
            let u = (cells[index].x + pan.width) * m.zoom, v = (cells[index].y + pan.height) * m.zoom
            let along = (u * u + v * v).squareRoot()
            let turn = along / m.radius
            // Over the edge. (The window's corners are well short of it.)
            guard turn < 1.35 else { continue }
            let dirX = along < 1e-6 ? 0 : u / along, dirY = along < 1e-6 ? 0 : v / along
            let out = m.radius * sin(turn)
            guard abs(out * dirX) < edgeX, abs(out * dirY) < edgeY else { continue }
            result.append(Placement(
                item: items[index],
                x: out * dirX,
                y: out * dirY,
                scale: 1,
                opacity: min(1, (1.35 - turn) / 0.15),
                depth: cos(turn),
                // Lying flat on the dome, it leans away from the middle of the view.
                turn: turn,
                axis: along < 1e-6 ? (0, 1, 0) : (-dirY, dirX, 0)))
        }
        return result
    }

    /// The card whose face is under `point`.
    private static func card(at point: CGPoint, in size: CGSize, places: [Placement], cardSize: CGSize) -> Placement? {
        let x = point.x - size.width / 2, y = point.y - size.height / 2
        return places.first {
            abs(x - $0.x) < cardSize.width * $0.scale / 2 && abs(y - $0.y) < cardSize.height * $0.scale / 2 && $0.opacity > 0.3
        }
    }

    /// The pointer left the card: give it a moment to spring back before it becomes a picture again.
    private func settle() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if hoverID == nil { liftedID = nil }
        }
    }

    private func updateLimit(_ m: Metrics, _ viewSize: CGSize) {
        // Any card can be brought to the middle, and there it ends: the library is never lost off screen.
        motion.limit = m.layout.reach
        // Far enough out to see all of it with some room around, and no farther.
        let whole = CGSize(width: 2 * m.layout.reach.width + m.cardWidth, height: 2 * m.layout.reach.height + m.cardHeight)
        motion.minZoom = min(1, max(GlobeMotion.zoomRange.lowerBound, 0.8 * min(viewSize.width / whole.width, viewSize.height / whole.height)))
        motion.keepZoomInRange()
    }

    private func installScroll() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard motion.enabled, hovering, !(event.window is NSPanel), !flags.contains(.command) else { return event }
            let factor = (event.hasPreciseScrollingDeltas ? 1.0 : 10.0) / motion.zoom
            var dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            // ⇧ + wheel goes sideways, whether or not the system already turned the wheel for us.
            if flags.contains(.shift) {
                if dx == 0 { dx = dy }
                dy = 0
            }
            motion.nudge(CGSize(width: dx * factor, height: dy * factor))
            return nil
        }
    }
}

// MARK: Cards

/// What a card looks like. Drawn once into a picture for the globe, and live for the card under the pointer.
private struct GlobeCardFace: View {
    let item: Item
    let size: CGSize
    /// Everything on the card is measured in these units, so it is drawn at its real size instead of being stretched.
    var zoom = 1.0
    var selected = false
    var focused = false
    var hover = false
    let image: CGImage?

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 28 * zoom, style: .continuous) }

    var body: some View {
        ZStack {
            face
            LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5 * zoom) {
                    Image(systemName: item.kind.symbol).font(.system(size: 10 * zoom, weight: .semibold))
                    Text(item.kind.singular).font(.system(size: 11 * zoom, weight: .semibold))
                }
                .padding(.horizontal, 9 * zoom)
                .frame(height: 22 * zoom)
                .background(Capsule().fill(Color.black.opacity(0.42)))
                Spacer(minLength: 0)
                Text(item.displayTitle)
                    .font(.system(size: 14 * zoom, weight: .semibold))
                    .lineLimit(1)
                Text(RelativeTime.text(item.createdAt))
                    .font(.system(size: 11 * zoom, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.top, 3 * zoom)
            }
            .foregroundStyle(.white)
            .padding(14 * zoom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(selected ? 1 : focused ? 0.9 : hover ? 0.3 : 0.14), lineWidth: selected ? 3 : focused ? 2.5 : max(0.5, zoom)))
        .overlay(alignment: .topTrailing) { if selected { SelectedBadge().scaleEffect(max(0.6, zoom), anchor: .topTrailing).padding(12 * zoom) } }
    }

    @ViewBuilder
    private var face: some View {
        if item.thumbName != nil {
            Color(white: 0.16).overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
        } else if item.showsText {
            Color(white: 0.16).overlay(alignment: .topLeading) {
                Text(item.note)
                    .font(.system(size: 13 * zoom))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(5)
                    .padding(.horizontal, 14 * zoom)
                    .padding(.top, 46 * zoom)
            }
        } else {
            Color(white: 0.16).overlay(
                VStack(spacing: 8 * zoom) {
                    Image(systemName: item.kind.symbol).font(.system(size: (item.host == nil ? 30 : 18) * zoom, weight: .light)).foregroundStyle(.tertiary)
                    if let host = item.host {
                        Text(host).font(.system(size: 17 * zoom, weight: .semibold)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                })
        }
    }
}

/// The card under the pointer: it rises toward you and leans to follow the pointer.
private struct GlobeCard: View {
    let item: Item
    let size: CGSize
    var zoom = 1.0
    var selected = false
    var focused = false
    @State private var hover = false
    /// Where the pointer is on the card, from -1 (left/top) to 1 (right/bottom).
    @State private var lean = CGPoint.zero
    @State private var image: CGImage?

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 28 * zoom, style: .continuous) }

    var body: some View {
        GlobeCardFace(item: item, size: size, zoom: zoom, selected: selected, focused: focused, hover: hover,
                      image: image ?? item.thumbName.flatMap { ThumbCache.shared.ready(named: $0, pixels: GlobeCardStore.thumbPixels(size.width * 2)) })
            // A soft light that follows the pointer across the card.
            .overlay {
                if hover {
                    RadialGradient(colors: [.white.opacity(0.07), .clear],
                                   center: UnitPoint(x: (lean.x + 1) / 2, y: (lean.y + 1) / 2),
                                   startRadius: 0, endRadius: size.width * 0.7)
                        .blendMode(.plusLighter)
                        .clipShape(shape)
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: .black.opacity(hover ? 0.7 : 0), radius: hover ? 34 * zoom : 0, y: hover ? 22 * zoom : 0)
            .contentShape(shape)
            .rotation3DEffect(.degrees(Double(lean.x) * -3), axis: (0, 1, 0), perspective: 0.6)
            .rotation3DEffect(.degrees(Double(lean.y) * 3), axis: (1, 0, 0), perspective: 0.6)
            .scaleEffect(hover ? 1.035 : 1)
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let point):
                    hover = true
                    lean = CGPoint(x: min(1, max(-1, point.x / size.width * 2 - 1)),
                                   y: min(1, max(-1, point.y / size.height * 2 - 1)))
                case .ended:
                    hover = false
                    lean = .zero
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.62), value: hover)
            .animation(.interactiveSpring(response: 0.22, dampingFraction: 0.75), value: lean)
            .contextMenu { ItemActions(item: item) }
            // No drag-out here: on the globe a pull always turns the globe, also when it starts on a card.
            // (Taking a card to another app is done from the grid or the viewer.)
            .task(id: item.thumbName) {
                guard let name = item.thumbName else { return }
                image = await ThumbCache.shared.prepare(named: name, pixels: GlobeCardStore.thumbPixels(size.width * 2))
            }
    }
}

// MARK: Layers

/// Card pictures, made once per card and size, kept while there is room.
@MainActor
private final class GlobeCardStore {
    static let shared = GlobeCardStore()
    private let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()

    /// The card picture is asked for in steps of size, so a slow zoom doesn't redraw every card at every step.
    /// (Below 72 pixels a card is a speck on the far globe: one picture serves every size of speck,
    /// or zooming the whole globe would redraw thousands of them again and again.)
    static func step(_ pixelWidth: Double) -> Int { Int((log(max(72, pixelWidth)) / log(1.18)).rounded()) }
    static func width(ofStep step: Int) -> Double { pow(1.18, Double(step)) }
    /// Small cards are made from a small unpacking of the thumbnail, large ones from all of it.
    nonisolated static func thumbPixels(_ pixelWidth: Double) -> Int { pixelWidth > 560 ? 1000 : pixelWidth > 260 ? 640 : pixelWidth > 110 ? 320 : 128 }

    static func key(_ item: Item, step: Int, selected: Bool, focused: Bool) -> String {
        "\(item.id)|\(step)|\(selected ? 1 : 0)\(focused ? 1 : 0)|\(item.title.hashValue)|\(item.thumbName ?? "-")|\(item.kind.rawValue)"
    }

    func picture(_ key: String) -> CGImage? { cache.object(forKey: key as NSString) }

    func trim() { cache.removeAllObjects() }
    func keep(_ picture: CGImage, key: String) { cache.setObject(picture, forKey: key as NSString, cost: picture.bytesPerRow * picture.height) }
}

/// Everything needed to draw a card away from the main thread.
private struct GlobeInk: Sendable {
    let title: String, when: String, kind: String, symbol: String
    let note: String?, host: String?
    let pixelWidth: Double, aspect: Double, scale: Double
    let selected: Bool, focused: Bool
    /// Points on the card per point at zoom 1.
    let zoom: Double

    @MainActor
    init(_ item: Item, step: Int, aspect: Double, selected: Bool, focused: Bool, scale: Double) {
        title = item.displayTitle
        when = RelativeTime.text(item.createdAt)
        kind = item.kind.singular
        symbol = item.kind.symbol
        note = item.showsText ? String(item.note.prefix(400)) : nil
        host = item.thumbName == nil ? item.host : nil
        pixelWidth = GlobeCardStore.width(ofStep: step)
        (self.aspect, self.scale, self.selected, self.focused) = (aspect, scale, selected, focused)
        zoom = pixelWidth / scale / GlobeLayerView.baseCardWidth
    }

    /// The same card as `GlobeCardFace`, in plain drawing: a fraction of the time, and on any thread.
    func draw(_ image: CGImage?) -> CGImage? {
        let w = Int(pixelWidth.rounded()), h = Int((pixelWidth * aspect).rounded())
        guard w > 0, h > 0, let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        let size = CGSize(width: Double(w) / scale, height: Double(h) / scale), all = CGRect(origin: .zero, size: size)
        let edge = CGPath(roundedRect: all, cornerWidth: min(28 * zoom, size.height / 2), cornerHeight: min(28 * zoom, size.height / 2), transform: nil)
        context.saveGState()
        context.addPath(edge)
        context.clip()
        context.setFillColor(CGColor(gray: 0.16, alpha: 1))
        context.fill(all)
        if let image {
            let fill = max(size.width / Double(image.width), size.height / Double(image.height))
            let shown = CGSize(width: Double(image.width) * fill, height: Double(image.height) * fill)
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: (size.width - shown.width) / 2, y: (size.height - shown.height) / 2, width: shown.width, height: shown.height))
        }
        if let shade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.72)] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(shade, start: CGPoint(x: 0, y: size.height / 2), end: .zero, options: [])
        }
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        // Below this the words are too small to be seen, let alone read.
        if zoom > 0.12 { words(size) }
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
        let line = selected ? 3 : focused ? 2.5 : max(0.5, zoom)
        context.addPath(CGPath(roundedRect: all.insetBy(dx: line / 2, dy: line / 2), cornerWidth: max(1, min(28 * zoom, size.height / 2) - line / 2), cornerHeight: max(1, min(28 * zoom, size.height / 2) - line / 2), transform: nil))
        context.setStrokeColor(CGColor(gray: 1, alpha: selected ? 1 : focused ? 0.9 : 0.14))
        context.setLineWidth(line)
        context.strokePath()
        return context.makeImage()
    }

    private func text(_ string: String, _ points: Double, _ weight: NSFont.Weight, _ alpha: Double, in box: CGRect, centred: Bool = false, lines: Int = 1) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        style.alignment = centred ? .center : .left
        NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: points * zoom, weight: weight), .foregroundColor: NSColor(white: 1, alpha: alpha), .paragraphStyle: style])
            .draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func glyph(_ points: Double, _ weight: NSFont.Weight, _ alpha: Double, at centre: CGPoint, name: String? = nil, black: Bool = false) -> Double {
        let look = NSImage.SymbolConfiguration(pointSize: points * zoom, weight: weight).applying(.init(paletteColors: [NSColor(white: black ? 0 : 1, alpha: alpha)]))
        guard let image = NSImage(systemSymbolName: name ?? symbol, accessibilityDescription: nil)?.withSymbolConfiguration(look) else { return 0 }
        image.draw(in: CGRect(x: centre.x - image.size.width / 2, y: centre.y - image.size.height / 2, width: image.size.width, height: image.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        return image.size.width
    }

    private func words(_ size: CGSize) {
        let z = zoom, pad = 14 * z
        if let note {
            text(note, 13, .regular, 0.85, in: CGRect(x: pad, y: 46 * z, width: size.width - 2 * pad, height: 5 * 16 * z), lines: 5)
        } else if let host {
            _ = glyph(18, .light, 0.28, at: CGPoint(x: size.width / 2, y: size.height / 2 - 15 * z))
            text(host, 17, .semibold, 0.6, in: CGRect(x: pad, y: size.height / 2 + 1 * z, width: size.width - 2 * pad, height: 22 * z), centred: true)
        }
        let label = NSAttributedString(string: kind, attributes: [.font: NSFont.systemFont(ofSize: 11 * z, weight: .semibold)]).size().width
        let pill = CGRect(x: pad, y: pad, width: label + 34 * z, height: 22 * z)
        NSColor(white: 0, alpha: 0.42).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        _ = glyph(10, .semibold, 1, at: CGPoint(x: pill.minX + 15 * z, y: pill.midY))
        text(kind, 11, .semibold, 1, in: CGRect(x: pill.minX + 25 * z, y: pill.midY - 7 * z, width: label + 4, height: 15 * z))
        text(when, 11, .medium, 0.7, in: CGRect(x: pad, y: size.height - pad - 13.5 * z, width: size.width - 2 * pad, height: 15 * z))
        text(title, 14, .semibold, 1, in: CGRect(x: pad, y: size.height - pad - 33.5 * z, width: size.width - 2 * pad, height: 19 * z))
        if selected {
            let r = 24 * max(0.6, z), box = CGRect(x: size.width - 12 * z - r, y: 12 * z, width: r, height: r)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: box).fill()
            _ = glyph(11 * max(0.6, z) / z, .heavy, 1, at: CGPoint(x: box.midX, y: box.midY), name: "checkmark", black: true)
        }
    }
}

private struct GlobeLayers: NSViewRepresentable {
    let places: [GlobeView.Placement]
    let cardSize: CGSize
    let zoom: Double
    let perspective: Double
    let selection: Set<Item.ID>
    let focus: Item.ID?
    let lifted: Item.ID?

    var onOpen: (Item) -> Void = { _ in }

    func makeNSView(context: Context) -> GlobeLayerView { GlobeLayerView() }

    func updateNSView(_ view: GlobeLayerView, context: Context) {
        view.onOpen = onOpen
        view.show(places, cardSize: cardSize, zoom: zoom, perspective: perspective, selection: selection, focus: focus, lifted: lifted)
    }
}

final class GlobeLayerView: NSView {
    /// The card width that `zoom` 1 stands for is not fixed (it follows the window), so sizes are passed in; this
    /// is only the unit the face's own measurements (type, corners) are scaled against.
    nonisolated(unsafe) static var baseCardWidth = 300.0

    private final class Card {
        let layer = CALayer()
        var key = ""
        var wanted = ""
        var item: Item
        var step = 0
        var selected = false, focused = false
        init(item: Item) { self.item = item }
    }

    private var cards: [Item.ID: Card] = [:]
    private var queue: [Turn] = []
    private var loading: Set<String> = []
    private var lastZoom = 0.0
    private var zoomChanged = 0.0
    private var settleTimer: Timer?
    private var aspect = 0.76
    private var last: (places: [GlobeView.Placement], cardSize: CGSize, zoom: Double, perspective: Double, selection: Set<Item.ID>, focus: Item.ID?, lifted: Item.ID?)?

    var onOpen: (Item) -> Void = { _ in }

    /// A card as assistive software sees it: a button with the item's title, where the card is drawn.
    private final class CardElement: NSAccessibilityElement {
        var press: () -> Void = {}
        override func accessibilityPerformPress() -> Bool { press(); return true }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Küre" }

    override func accessibilityChildren() -> [Any]? {
        guard let last, let window else { return [] }
        // Kept alive here: the system refers back to these objects after this call returns.
        cardElements = last.places.filter { $0.opacity > 0.3 }.map { place in
            let element = CardElement()
            let size = CGSize(width: last.cardSize.width * place.scale, height: last.cardSize.height * place.scale)
            let local = CGRect(x: bounds.midX + place.x - size.width / 2, y: bounds.midY + place.y - size.height / 2, width: size.width, height: size.height)
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel(place.item.displayTitle)
            element.setAccessibilityParent(self)
            element.setAccessibilityFrame(window.convertToScreen(convert(local, to: nil)))
            let item = place.item
            element.press = { [weak self] in self?.onOpen(item) }
            return element
        }
        return cardElements
    }

    private var cardElements: [CardElement] = []

    override var isFlipped: Bool { true }

    static func trim() { GlobeCardStore.shared.trim() }

    /// For the bench: cards on screen, and how many of them are still only a stand-in.
    static weak var current: GlobeLayerView?
    var unfinished: (of: Int, stuck: Int) {
        let shown = cards.values.filter { $0.layer.frame.intersects(bounds) }
        return (shown.count, shown.filter { $0.key != $0.wanted }.count)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        Self.current = self
        NotificationCenter.default.addObserver(self, selector: #selector(rest), name: Rest.begin, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(wake), name: Rest.end, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    // Clicks, hovering and scrolling belong to the SwiftUI views around this one.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Nobody is looking: the cards come down, and go back up when somebody is.
    @objc private func rest() {
        for card in cards.values { card.layer.removeFromSuperlayer() }
        cards = [:]
        queue = []
        loading = []
    }

    @objc private func wake() { needsLayout = true }

    override func layout() {
        super.layout()
        if let last { show(last.places, cardSize: last.cardSize, zoom: last.zoom, perspective: last.perspective, selection: last.selection, focus: last.focus, lifted: last.lifted) }
    }

    fileprivate func show(_ places: [GlobeView.Placement], cardSize: CGSize, zoom: Double, perspective: Double,
                          selection: Set<Item.ID>, focus: Item.ID?, lifted: Item.ID?) {
        last = (places, cardSize, zoom, perspective, selection, focus, lifted)
        guard let root = layer, cardSize.width > 1, !Rest.resting else { return }
        let now = CACurrentMediaTime()
        if abs(zoom - lastZoom) > 0.0005 {
            lastZoom = zoom
            zoomChanged = now
            // Once the zoom comes to rest the cards are drawn again at their new size, so type stays sharp.
            settleTimer?.invalidate()
            settleTimer = Timer.scheduledTimer(withTimeInterval: 0.16, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.layout() }
            }
        }
        let zooming = now - zoomChanged < 0.14
        aspect = cardSize.height / cardSize.width
        Self.baseCardWidth = cardSize.width / zoom
        let scale = window?.backingScaleFactor ?? 2
        let step = GlobeCardStore.step(cardSize.width * scale)
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        let depth = max(cardSize.width, cardSize.height) / max(0.0001, perspective)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var seen = Set<Item.ID>()
        seen.reserveCapacity(places.count)
        for place in places {
            let id = place.item.id
            seen.insert(id)
            let card: Card
            if let existing = cards[id] {
                card = existing
                card.item = place.item
            } else {
                card = Card(item: place.item)
                card.layer.backgroundColor = CGColor(gray: 0.16, alpha: 1)
                card.layer.contentsGravity = .resize
                card.layer.masksToBounds = true
                card.layer.minificationFilter = .trilinear
                card.layer.allowsEdgeAntialiasing = true
                root.addSublayer(card.layer)
                cards[id] = card
            }
            let selected = selection.contains(id), focused = focus == id
            let wanted = GlobeCardStore.key(place.item, step: step, selected: selected, focused: focused)
            if card.wanted != wanted {
                card.wanted = wanted
                card.step = step
                card.selected = selected
                card.focused = focused
            }
            if card.key != wanted {
                if let ready = GlobeCardStore.shared.picture(wanted) {
                    card.layer.contentsGravity = .resize
                    card.layer.contents = ready
                    card.layer.backgroundColor = nil
                    card.key = wanted
                } else if !zooming || card.key.isEmpty {
                    request(id)
                }
                // Until the card is drawn, its picture alone: the tiny one if that is all there is yet.
                if card.key.isEmpty, card.layer.contents == nil, let name = place.item.thumbName { standIn(card, name: name) }
            }
            let layer = card.layer
            layer.bounds = CGRect(origin: .zero, size: cardSize)
            layer.cornerRadius = card.key.isEmpty ? 28 * zoom : 0
            layer.position = CGPoint(x: centre.x + place.x, y: centre.y + place.y)
            layer.opacity = id == lifted ? 0 : Float(place.opacity)
            // One turn that lays the card flat on the sphere where it sits, seen from `depth` away.
            var eye = CATransform3DIdentity
            eye.m34 = -1 / depth
            // (A layer turns the other way round from a SwiftUI view for the same angle.)
            var t = CATransform3DMakeRotation(-place.turn, place.axis.x, place.axis.y, place.axis.z)
            t = CATransform3DConcat(t, eye)
            t = CATransform3DConcat(t, CATransform3DMakeScale(place.scale, place.scale, 1))
            layer.transform = t
        }
        if Bench.on {
            let near = places.filter { abs($0.x) < bounds.width / 2 && abs($0.y) < bounds.height / 2 }
            if !near.isEmpty { Bench.empties.append(Double(near.filter { cards[$0.item.id]?.layer.contents == nil }.count) / Double(near.count)) }
        }
        if cards.count != seen.count {
            for (id, card) in cards where !seen.contains(id) {
                card.layer.removeFromSuperlayer()
                cards[id] = nil
            }
        }
        CATransaction.commit()
    }

    /// The bare picture in the card's place. Costs nothing to put up, so it never waits its turn.
    private func standIn(_ card: Card, name: String) {
        let pixels = GlobeCardStore.thumbPixels(GlobeCardStore.width(ofStep: card.step))
        guard let image = ThumbCache.shared.ready(named: name, pixels: pixels) ?? ThumbCache.shared.glimpse(named: name) else { return }
        card.layer.contentsGravity = .resizeAspectFill
        card.layer.contents = image
    }

    /// Reads the card's picture and puts the card in line to be drawn, with the picture in hand.
    /// (It used to look the picture up again when its turn came. With many cards on screen the cache had
    /// let go of it by then, it was read again, and so on without end: every core busy, no card finished.)
    private func request(_ id: Item.ID) {
        guard let card = cards[id] else { return }
        let wanted = card.wanted
        guard !loading.contains(wanted) else { return }
        loading.insert(wanted)
        guard let name = card.item.thumbName else { enqueue(Turn(id: id, wanted: wanted, image: nil)); return }
        let pixels = GlobeCardStore.thumbPixels(GlobeCardStore.width(ofStep: card.step))
        Task { @MainActor [weak self] in
            // Nothing to read (a broken file): the card is drawn without a picture, once.
            let image = await ThumbCache.shared.prepare(named: name, pixels: pixels)
            guard let self else { return }
            if let image, let card = self.cards[id], card.key.isEmpty {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                card.layer.contentsGravity = .resizeAspectFill
                card.layer.contents = image
                CATransaction.commit()
            }
            self.enqueue(Turn(id: id, wanted: wanted, image: image))
        }
    }

    private struct Turn {
        let id: Item.ID, wanted: String
        let image: CGImage?
    }

    private func enqueue(_ turn: Turn) {
        queue.append(turn)
        drain()
    }

    /// Cards being drawn right now, away from the main thread.
    private var drawing = 0

    /// Hands waiting cards out to be drawn, a few at a time and the latest asked for first.
    private func drain() {
        let scale = window?.backingScaleFactor ?? 2
        while drawing < 4, let turn = queue.popLast() {
            let id = turn.id, wanted = turn.wanted, image = turn.image
            // Whatever comes of it, this request is over: the card can ask again.
            loading.remove(wanted)
            guard let card = cards[id], card.key != card.wanted else { continue }
            if let ready = GlobeCardStore.shared.picture(card.wanted) { put(ready, on: card, key: card.wanted); continue }
            // It changed (a zoom, a selection) while its picture was being read: once more, as it is now.
            if card.wanted != wanted { request(id); continue }
            let ink = GlobeInk(card.item, step: card.step, aspect: aspect, selected: card.selected, focused: card.focused, scale: scale)
            drawing += 1
            DispatchQueue.global(qos: .userInitiated).async {
                let picture = ink.draw(image)
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.drawing -= 1
                        if let picture {
                            GlobeCardStore.shared.keep(picture, key: wanted)
                            if let card = self.cards[id], card.wanted == wanted, card.key != wanted { self.put(picture, on: card, key: wanted) }
                        }
                        self.drain()
                    }
                }
            }
        }
    }

    private func put(_ picture: CGImage, on card: Card, key: String) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // From the bare picture to the finished card without a jump.
        if card.key.isEmpty, card.layer.contents != nil {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.16
            card.layer.add(fade, forKey: "contents")
        }
        card.layer.contentsGravity = .resize
        card.layer.contents = picture
        card.layer.backgroundColor = nil
        card.layer.cornerRadius = 0
        card.key = key
        CATransaction.commit()
    }
}
