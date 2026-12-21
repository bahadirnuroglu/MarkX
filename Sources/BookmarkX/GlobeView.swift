import AppKit
import SwiftUI

/// Smooths every input (drag, scroll wheel, fling, zoom) into one continuous motion:
/// input moves a target, and what is drawn chases it a little on every screen refresh.
@MainActor
final class GlobeMotion: NSObject, ObservableObject {
    static let zoomRange = 0.25...2.2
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

    override init() {
        let stored = UserDefaults.standard.double(forKey: Self.zoomKey)
        let start = stored > 0 ? min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, stored)) : 1
        zoom = start
        zoomTarget = start
        super.init()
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

    /// Zooms by `factor`, keeping what is under `point` (window coordinates) under it.
    func zoom(by factor: Double, toward point: CGPoint?) {
        let old = zoomTarget
        let new = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, old * factor))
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

    /// Pixels between neighbouring cards at the centre of the view.
    private let gap = 14.0
    private let stepX = 0.27
    private var pan: CGSize { motion.pan }

    private var columns: Int { max(1, Int((Double(items.count) * 1.6).squareRoot().rounded(.up))) }
    private var rows: Int { max(1, Int((Double(items.count) / Double(columns)).rounded(.up))) }

    private struct Metrics {
        let radius, cardWidth, cardHeight, stepY: Double
        /// Cards are laid out at this many times their normal size, text included, so they stay sharp up close.
        let zoom: Double
        /// How strongly a turned card narrows toward its far edge: the card's width over the viewing distance.
        let perspective: Double
    }

    private func metrics(_ size: CGSize) -> Metrics {
        let zoom = motion.zoom
        let cardWidth = min(340, max(210, size.width * 0.24))
        let cardHeight = cardWidth * 0.76
        let radius = (cardWidth + gap) * zoom / stepX
        return Metrics(radius: radius, cardWidth: cardWidth, cardHeight: cardHeight,
                       stepY: (cardHeight + gap + 4) * zoom / radius, zoom: zoom,
                       perspective: cardWidth * zoom / (radius * 2.4))
    }

    var body: some View {
        GeometryReader { geo in
            let m = metrics(geo.size)
            let radius = m.radius
            let _ = motion.enabled = enabled
            let _ = motion.center = CGPoint(x: geo.frame(in: .global).midX, y: geo.frame(in: .global).midY)
            let baseRadius = radius / m.zoom
            ZStack {
                ForEach(placements(m)) { place in
                    GlobeCard(item: place.item, size: CGSize(width: m.cardWidth * m.zoom, height: m.cardHeight * m.zoom), zoom: m.zoom, selected: selection.contains(place.item.id), focused: focus == place.item.id) { lifted in
                        if lifted { liftedID = place.item.id } else if liftedID == place.item.id { liftedID = nil }
                    }
                        .frame(width: m.cardWidth * m.zoom, height: m.cardHeight * m.zoom)
                        .onTapGesture { onOpen(place.item) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(place.item.displayTitle)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { onOpen(place.item) }
                        // One turn that lays the card flat on the sphere where it sits. (Two separate turns,
                        // each with its own perspective, bent the cards near the edges.)
                        .rotation3DEffect(.radians(place.turn), axis: place.axis, perspective: m.perspective)
                        .scaleEffect(place.scale)
                        .opacity(place.opacity)
                        .offset(x: place.x, y: place.y)
                        .zIndex(place.depth + (liftedID == place.item.id ? 10 : 0))
                }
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
                updateLimit(m)
                installScroll()
            }
            .onChange(of: baseRadius) { _, new in
                motion.baseRadius = new
                updateLimit(m)
                motion.nudge(.zero)
            }
            .zoomScroll(enabled: enabled) { factor, point in
                motion.zoom(by: factor, toward: point)
            }
            .onChange(of: items.count) { _, _ in
                updateLimit(m)
                motion.nudge(.zero)
            }
            .onChange(of: focus) { _, id in
                guard let id, let index = items.firstIndex(where: { $0.id == id }) else { return }
                let row = index / columns, column = index % columns
                let stagger = row.isMultiple(of: 2) ? 0.0 : 0.5
                motion.move(to: CGSize(width: -(Double(column) - Double(columns - 1) / 2 + stagger) * stepX,
                                       height: -(Double(row) - Double(rows - 1) / 2) * m.stepY))
            }
            .onDisappear {
                if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
                scrollMonitor = nil
            }
        }
    }

    // MARK: Layout

    private struct Placement: Identifiable {
        let item: Item
        let x, y, scale, opacity, depth: Double
        /// The card's tilt as a single rotation: how far, and around what.
        let turn: Double
        let axis: (x: CGFloat, y: CGFloat, z: CGFloat)
        var id: Item.ID { item.id }
    }

    private func placements(_ m: Metrics) -> [Placement] {
        let columns = columns, rows = rows, radius = m.radius
        let distance = radius * 2.4
        var result: [Placement] = []
        for (index, item) in items.enumerated() {
            let row = index / columns, column = index % columns
            let stagger = row.isMultiple(of: 2) ? 0.0 : 0.5
            let ax = (Double(column) - Double(columns - 1) / 2 + stagger) * stepX + pan.width
            let ay = (Double(row) - Double(rows - 1) / 2) * m.stepY + pan.height
            guard abs(ax) < 1.3, abs(ay) < 1.2 else { continue }
            let facing = cos(ax) * cos(ay)
            guard facing > 0.25 else { continue }
            let scale = distance / (distance + radius * (1 - facing))
            // The card leans straight away from the middle of the view, by as much as it is off-centre.
            // No twist around its own face: cards stay upright, like the reference, and rows stay rows.
            let sx = sin(ax) * cos(ay), sy = sin(ay)
            let off = (sx * sx + sy * sy).squareRoot()
            // A little less than the true angle: at the full amount the corner cards turn into diamonds.
            let turn = acos(min(1, max(-1, facing))) * 0.72
            let axis: (x: CGFloat, y: CGFloat, z: CGFloat) = off < 1e-6 ? (0, 1, 0) : (-sy / off, sx / off, 0)
            result.append(Placement(
                item: item,
                x: radius * sin(ax),
                y: radius * sin(ay),
                scale: scale,
                opacity: min(1, max(0, (facing - 0.25) / 0.25)),
                depth: facing,
                turn: turn,
                axis: axis))
        }
        return result
    }

    private func updateLimit(_ m: Metrics) {
        motion.limit = CGSize(width: Double(columns) / 2 * stepX, height: Double(rows) / 2 * m.stepY)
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

private struct GlobeCard: View {
    let item: Item
    let size: CGSize
    /// Everything on the card is measured in these units, so it is drawn at its real size instead of being stretched.
    var zoom = 1.0
    var selected = false
    var focused = false
    let onLift: (Bool) -> Void
    @State private var hover = false
    /// Where the pointer is on the card, from -1 (left/top) to 1 (right/bottom).
    @State private var lean = CGPoint.zero

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.unitsStyle = .short
        return formatter
    }()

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
                .background(Capsule().fill(.ultraThinMaterial))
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
        // A soft light that follows the pointer across the card.
        .overlay(
            RadialGradient(colors: [.white.opacity(0.07), .clear],
                           center: UnitPoint(x: (lean.x + 1) / 2, y: (lean.y + 1) / 2),
                           startRadius: 0, endRadius: size.width * 0.7)
                .blendMode(.plusLighter)
                .opacity(hover ? 1 : 0)
                .allowsHitTesting(false)
        )
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(selected ? 1 : focused ? 0.9 : hover ? 0.3 : 0.14), lineWidth: selected ? 3 : focused ? 2.5 : max(0.5, zoom)))
        .overlay(alignment: .topTrailing) { if selected { SelectedBadge().scaleEffect(max(0.6, zoom), anchor: .topTrailing).padding(12 * zoom) } }
        .shadow(color: .black.opacity(hover ? 0.7 : 0.5), radius: (hover ? 34 : 18) * zoom, y: (hover ? 22 : 10) * zoom)
        .contentShape(shape)
        // Hover: the card rises toward you and leans to follow the pointer, then springs back.
        .rotation3DEffect(.degrees(Double(lean.x) * -3), axis: (0, 1, 0), perspective: 0.6)
        .rotation3DEffect(.degrees(Double(lean.y) * 3), axis: (1, 0, 0), perspective: 0.6)
        .scaleEffect(hover ? 1.035 : 1)
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let point):
                if !hover { hover = true; onLift(true) }
                lean = CGPoint(x: min(1, max(-1, point.x / size.width * 2 - 1)),
                               y: min(1, max(-1, point.y / size.height * 2 - 1)))
            case .ended:
                hover = false
                lean = .zero
                onLift(false)
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.62), value: hover)
        .animation(.interactiveSpring(response: 0.22, dampingFraction: 0.75), value: lean)
        .contextMenu { ItemActions(item: item) }
    }

    @ViewBuilder
    private var face: some View {
        if let image = ThumbCache.shared.image(named: item.thumbName) {
            Color.white.overlay(Image(nsImage: image).resizable().scaledToFill())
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
                Image(systemName: item.kind.symbol).font(.system(size: 30 * zoom, weight: .light)).foregroundStyle(.tertiary))
        }
    }
}
