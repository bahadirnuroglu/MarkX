import AppKit
import SwiftUI

/// Smooths every input (drag, scroll wheel, fling, zoom) into one continuous motion:
/// input moves a target, and what is drawn chases it a little on every screen refresh.
@MainActor
final class GlobeMotion: NSObject, ObservableObject {
    static let zoomRange = 0.02...2.2
    /// The farthest out: far enough to see the whole globe (set by the view, which knows how big it is).
    var minZoom = 0.25
    private static let zoomKey = "globe.zoom"

    @Published private(set) var pan = CGSize.zero
    /// How close the globe is: 1 is the size it opens at.
    @Published private(set) var zoom: Double
    private var target = CGSize.zero
    private var zoomTarget: Double
    private var link: CADisplayLink?
    private var fallback: Timer?
    private var last = CACurrentMediaTime()
    var limit = CGSize(width: 1, height: 1)
    /// Pixels per radian at zoom 1.
    var baseRadius = 1000.0
    /// Pixels per radian right now; the scroll wheel reads it so it stays right after a zoom or resize.
    var radius: Double { baseRadius * zoom }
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
        let r0 = baseRadius * old, r1 = baseRadius * new
        if let point {
            let dx = point.x - center.x, dy = point.y - center.y
            // Only while the pointer is on the face of the globe; past its edge there is nothing to hold on to.
            if abs(dx) < r0 * 0.9, abs(dy) < r0 * 0.9 {
                func angle(_ offset: Double, _ radius: Double) -> Double { asin(max(-1, min(1, offset / radius))) }
                target.width += angle(dx, r1) - angle(dx, r0)
                target.height += angle(dy, r1) - angle(dy, r0)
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
        let k = 1 - exp(-dt * 11)
        let dx = target.width - pan.width, dy = target.height - pan.height
        let dz = log(zoomTarget / zoom)
        if abs(dx) < 0.0002, abs(dy) < 0.0002, abs(dz) < 0.0005 {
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

/// The second way to browse: every item sits on the surface of a big sphere.
/// Drag or scroll to turn it; whatever faces you is sharp, the rest curves away.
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

    /// Pixels between neighbouring cards at the centre of the view.
    private let gap = 14.0
    private var pan: CGSize { motion.pan }

    /// Where the cards sit on the globe: rings of cells from pole to pole, as many in a ring as fit
    /// around it there, on a globe just big enough to hold every item once. The first item faces
    /// you when the globe is at rest, the next ones spread out around it, the last are at the back.
    fileprivate struct Layout {
        /// The globe's radius in card-sized units of screen (at zoom 1).
        let radius: Double
        let cells: [(lon: Double, lat: Double)]

        static func make(count: Int, cellWidth: Double, cellHeight: Double) -> Layout {
            // The globe never starts small: it is a big ball from the first item (room for a couple of
            // hundred cards, each curving away only gently), and what has been saved so far covers a
            // patch of it that spreads as more comes in. Once that ball is full, it grows.
            var radius = max(cellWidth / 0.27, (Double(max(count, 1)) * cellWidth * cellHeight / (4 * .pi)).squareRoot())
            while true {
                let rings = max(3, Int(.pi * radius / cellHeight))
                var cells: [(lon: Double, lat: Double)] = []
                for ring in 0..<rings {
                    let lat = -Double.pi / 2 + (Double(ring) + 0.5) * .pi / Double(rings)
                    let around = Int(2 * .pi * radius * cos(lat) / cellWidth)
                    // The very top and bottom, where fewer than three would fit, stay bare.
                    guard around >= 3 else { continue }
                    let shift = ring.isMultiple(of: 2) ? 0.0 : 0.5
                    for column in 0..<around {
                        var lon = 2 * .pi * (Double(column) + shift) / Double(around)
                        if lon > .pi { lon -= 2 * .pi }
                        cells.append((lon, lat))
                    }
                }
                if cells.count >= count {
                    func away(_ cell: (lon: Double, lat: Double)) -> Double { acos(max(-1, min(1, cos(cell.lat) * cos(cell.lon)))) }
                    return Layout(radius: radius, cells: cells.sorted { away($0) < away($1) })
                }
                radius *= 1.03
            }
        }
    }

    /// The layout is worked out once for a library of a size, not on every frame of a turn.
    private final class LayoutCache {
        var key = ""
        var layout = Layout(radius: 1, cells: [])
    }
    @State private var layoutCache = LayoutCache()

    private func layout(cardWidth: Double, cardHeight: Double) -> Layout {
        let key = "\(items.count)|\(Int(cardWidth))"
        if layoutCache.key != key {
            layoutCache.key = key
            layoutCache.layout = Layout.make(count: items.count, cellWidth: cardWidth + gap, cellHeight: cardHeight + gap + 4)
        }
        return layoutCache.layout
    }

    private struct Metrics {
        let radius, cardWidth, cardHeight: Double
        let layout: Layout
        /// Cards are laid out at this many times their normal size, text included, so they stay sharp up close.
        let zoom: Double
        /// How strongly a turned card narrows toward its far edge: the card's width over the viewing distance.
        let perspective: Double
    }

    private func metrics(_ size: CGSize) -> Metrics {
        let zoom = motion.zoom
        let cardWidth = min(340, max(210, size.width * 0.24))
        let cardHeight = cardWidth * 0.76
        let layout = layout(cardWidth: cardWidth, cardHeight: cardHeight)
        let radius = layout.radius * zoom
        return Metrics(radius: radius, cardWidth: cardWidth, cardHeight: cardHeight, layout: layout, zoom: zoom,
                       perspective: cardWidth * zoom / (radius * 2.4))
    }

    var body: some View {
        GeometryReader { geo in
            let m = metrics(geo.size)
            let radius = m.radius
            let _ = motion.enabled = enabled
            let _ = motion.center = CGPoint(x: geo.frame(in: .global).midX, y: geo.frame(in: .global).midY)
            let baseRadius = radius / m.zoom
            let places = placements(m)
            let cardSize = CGSize(width: m.cardWidth * m.zoom, height: m.cardHeight * m.zoom)
            ZStack {
                // The globe itself: a dark ball the cards lie on, so its shape reads where cards are
                // edge-on at the rim and where there are none.
                Circle()
                    .fill(RadialGradient(colors: [Color(white: 0.13), Color(white: 0.075), Color(white: 0.03)],
                                         center: UnitPoint(x: 0.42, y: 0.36), startRadius: 0, endRadius: radius * 1.25))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.07), lineWidth: 1))
                    .frame(width: radius * 2, height: radius * 2)
                    .shadow(color: .black.opacity(0.5), radius: 40, y: 20)
                    .allowsHitTesting(false)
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
                        .rotationEffect(.radians(place.twist))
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
                        motion.move(to: CGSize(width: start.width + value.translation.width / radius,
                                               height: start.height + value.translation.height / radius))
                    }
                    .onEnded { value in
                        let start = dragStart ?? motion.destination
                        dragStart = nil
                        // Let go and it keeps gliding to where the fling was heading.
                        motion.move(to: CGSize(width: start.width + value.predictedEndTranslation.width / radius,
                                               height: start.height + value.predictedEndTranslation.height / radius))
                    }
            )
            .onHover { hovering = $0 }
            .onAppear {
                motion.baseRadius = baseRadius
                updateLimit(m, geo.size)
                installScroll()
            }
            .onChange(of: geo.size) { _, size in updateLimit(m, size) }
            .onChange(of: baseRadius) { _, new in
                motion.baseRadius = new
                updateLimit(m, geo.size)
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
                // Round the globe the short way from where it is now.
                let here = motion.destination.width
                let turns = ((here + cell.lon) / (2 * .pi)).rounded()
                motion.move(to: CGSize(width: -cell.lon + turns * 2 * .pi, height: -cell.lat))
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
        /// Its turn in its own plane, so its top edge runs along its ring of the globe.
        let twist: Double
        var id: Item.ID { item.id }
    }

    private func placements(_ m: Metrics) -> [Placement] {
        let radius = m.radius
        let distance = radius * 2.4
        let cells = m.layout.cells
        let sinPitch = sin(pan.height), cosPitch = cos(pan.height)
        var result: [Placement] = []
        for (index, item) in items.enumerated() where index < cells.count {
            let cell = cells[index]
            let lon = cell.lon + pan.width
            let cosLat = cos(cell.lat), sinLat = sin(cell.lat)
            // The point on the ball, turned round its upright axis and then tipped toward or away from you.
            // x is right, y is down, z is toward you.
            let nx = cosLat * sin(lon)
            let y0 = sinLat, z0 = cosLat * cos(lon)
            let ny = y0 * cosPitch + z0 * sinPitch
            let facing = -y0 * sinPitch + z0 * cosPitch
            // The far side and the very rim are not drawn.
            guard facing > 0.06 else { continue }
            let scale = distance / (distance + radius * (1 - facing))
            // The card lies flat on the ball: it leans away from the middle of the view by its angle there…
            let off = (nx * nx + ny * ny).squareRoot()
            let turn = acos(min(1, max(-1, facing)))
            let axis: (x: CGFloat, y: CGFloat, z: CGFloat) = off < 1e-6 ? (0, 1, 0) : (-ny / off, nx / off, 0)
            // …and turns in its own plane so its top edge follows its ring (east on the ball).
            let ex = cos(lon), ez = -sin(lon)
            let ey = ez * sinPitch, ezz = ez * cosPitch
            let k = 1 / (1 + facing)
            // Where the lean alone would leave the card's own right and down edges.
            let rx = 1 - nx * nx * k, ry = -nx * ny * k, rz = -nx
            let dx = -nx * ny * k, dy = 1 - ny * ny * k, dz = -ny
            let twist = atan2(ex * dx + ey * dy + ezz * dz, ex * rx + ey * ry + ezz * rz)
            result.append(Placement(
                item: item,
                x: radius * nx,
                y: radius * ny,
                scale: scale,
                opacity: min(1, max(0, (facing - 0.06) / 0.22)),
                depth: facing,
                turn: turn,
                axis: axis,
                twist: twist))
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
        // Round and round sideways; up and down as far as just short of the poles.
        motion.limit = CGSize(width: 1e9, height: 1.25)
        // Far enough out to see the whole ball with room around it, and no farther.
        let ball = m.layout.radius
        motion.minZoom = min(1, max(GlobeMotion.zoomRange.lowerBound, min(viewSize.width, viewSize.height) * 0.36 / ball))
        motion.keepZoomInRange()
    }

    private func installScroll() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard motion.enabled, hovering, !(event.window is NSPanel), !flags.contains(.command) else { return event }
            let factor = (event.hasPreciseScrollingDeltas ? 1.0 : 10.0) / motion.radius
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
        } else if item.kind == .note {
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
        cache.totalCostLimit = 260 * 1024 * 1024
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

    /// Draws the card as it would appear at `step`. On the main thread, a few milliseconds each: callers ration it.
    func draw(_ item: Item, key: String, step: Int, aspect: Double, selected: Bool, focused: Bool, image: CGImage?, scale: Double) -> CGImage? {
        let pixelWidth = Self.width(ofStep: step)
        let width = pixelWidth / scale
        let zoom = width / GlobeLayerView.baseCardWidth
        let renderer = ImageRenderer(content: GlobeCardFace(item: item, size: CGSize(width: width, height: width * aspect), zoom: zoom,
                                                            selected: selected, focused: focused, image: image))
        renderer.scale = scale
        renderer.isOpaque = false
        guard let picture = renderer.cgImage else { return nil }
        cache.setObject(picture, forKey: key as NSString, cost: picture.bytesPerRow * picture.height)
        return picture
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
    private var queue: [Item.ID] = []
    private var loading: Set<String> = []
    private var draining = false
    /// Thumbnails that could not be read: their cards are drawn without a picture, once.
    private var unreadable: Set<String> = []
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

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
    }

    required init?(coder: NSCoder) { fatalError() }

    // Clicks, hovering and scrolling belong to the SwiftUI views around this one.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        if let last { show(last.places, cardSize: last.cardSize, zoom: last.zoom, perspective: last.perspective, selection: last.selection, focus: last.focus, lifted: last.lifted) }
    }

    fileprivate func show(_ places: [GlobeView.Placement], cardSize: CGSize, zoom: Double, perspective: Double,
                          selection: Set<Item.ID>, focus: Item.ID?, lifted: Item.ID?) {
        last = (places, cardSize, zoom, perspective, selection, focus, lifted)
        guard let root = layer, cardSize.width > 1 else { return }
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
                    card.layer.contents = ready
                    card.layer.backgroundColor = nil
                    card.key = wanted
                } else if !zooming || card.key.isEmpty {
                    request(id)
                }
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
            var t = CATransform3DMakeRotation(place.twist, 0, 0, 1)
            t = CATransform3DConcat(t, CATransform3DMakeRotation(-place.turn, place.axis.x, place.axis.y, place.axis.z))
            t = CATransform3DConcat(t, eye)
            t = CATransform3DConcat(t, CATransform3DMakeScale(place.scale, place.scale, 1))
            layer.transform = t
        }
        if cards.count != seen.count {
            for (id, card) in cards where !seen.contains(id) {
                card.layer.removeFromSuperlayer()
                cards[id] = nil
            }
        }
        CATransaction.commit()
    }

    private func request(_ id: Item.ID) {
        guard let card = cards[id] else { return }
        let wanted = card.wanted
        guard !loading.contains(wanted) else { return }
        loading.insert(wanted)
        if let name = card.item.thumbName {
            let pixels = GlobeCardStore.thumbPixels(GlobeCardStore.width(ofStep: card.step))
            Task { @MainActor [weak self] in
                if await ThumbCache.shared.prepare(named: name, pixels: pixels) == nil { self?.unreadable.insert(name) }
                self?.enqueue(id)
            }
        } else {
            enqueue(id)
        }
    }

    private func enqueue(_ id: Item.ID) {
        queue.append(id)
        drain()
    }

    /// Draws waiting cards a few at a time, so a screenful arriving at once never holds up a frame.
    private func drain() {
        guard !draining, !queue.isEmpty else { return }
        draining = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.draining = false
                let start = CACurrentMediaTime()
                let scale = self.window?.backingScaleFactor ?? 2
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                while !self.queue.isEmpty, CACurrentMediaTime() - start < 0.004 {
                    let id = self.queue.removeFirst()
                    guard let card = self.cards[id] else { continue }
                    let wanted = card.wanted
                    self.loading.remove(wanted)
                    guard card.key != wanted else { continue }
                    let image = card.item.thumbName.flatMap {
                        ThumbCache.shared.ready(named: $0, pixels: GlobeCardStore.thumbPixels(GlobeCardStore.width(ofStep: card.step)))
                    }
                    // The card changed size while its picture was being read (a zoom, the window settling):
                    // the picture for the new size is asked for, instead of drawing the card without one.
                    if image == nil, let name = card.item.thumbName, !self.unreadable.contains(name),
                       GlobeCardStore.shared.picture(wanted) == nil {
                        self.request(id)
                        continue
                    }
                    let picture = GlobeCardStore.shared.picture(wanted)
                        ?? GlobeCardStore.shared.draw(card.item, key: wanted, step: card.step, aspect: self.aspect,
                                                      selected: card.selected, focused: card.focused, image: image, scale: scale)
                    if let picture {
                        card.layer.contents = picture
                        card.layer.backgroundColor = nil
                        card.layer.cornerRadius = 0
                        card.key = wanted
                    }
                }
                CATransaction.commit()
                self.drain()
            }
        }
    }
}
