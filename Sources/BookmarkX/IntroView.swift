import AppKit
import SwiftUI

/// The first thing a new install shows: a short film, drawn live, of what MarkX is for.
/// Everything is a function of the seconds since it began, so it plays the same every time.
struct IntroView: View {
    /// Where in the story to begin (seconds). The launch film hands over mid-way, after its own logo.
    var startAt = 0.0
    /// Hold on one moment and do nothing else: used to draw the frame the launch wave uncovers.
    var heldAt: Double?
    let onFinish: () -> Void

    /// Where the story starts after the launch film: past its own logo scene, as the cards begin to arrive.
    static let handover = 3.4

    static let seenKey = "intro.seen"
    static let show = Notification.Name("markx.intro.show")

    @State private var start = Date()
    @State private var keyMonitor: Any?
    /// Debug: `--intro-at <seconds>` holds the film on one moment.
    private static let debugHold: Double? = {
        guard let i = CommandLine.arguments.firstIndex(of: "--intro-at") else { return nil }
        return CommandLine.arguments.dropFirst(i + 1).first.flatMap(Double.init)
    }()
    private var frozen: Double? { heldAt ?? Self.debugHold }

    var body: some View {
        TimelineView(.animation(paused: frozen != nil)) { context in
            let t = frozen ?? context.date.timeIntervalSince(start)
            GeometryReader { geo in
                ZStack {
                    Color.black
                    RadialGradient(colors: [Color(white: 0.16), .clear], center: .center,
                                   startRadius: 0, endRadius: max(geo.size.width, geo.size.height) * 0.7)
                        .opacity(Self.window(t, 2.0, 99, fade: 2.5))

                    globe(t, size: geo.size)
                    // Headroom for the words: the cards sink into the dark toward the top.
                    LinearGradient(colors: [.black.opacity(0.92), .black.opacity(0.5), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: geo.size.height * 0.42)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .opacity(Self.window(t, 4.0, 17.2, fade: 1.0))
                        .allowsHitTesting(false)
                    wordmark(t)
                    caption("Gördüğünü kaydet.", t, 4.8, 8.8, size: geo.size)
                    caption("Bir kelimeyle bul.", t, 9.4, 13.4, size: geo.size)
                    searchBar(t, size: geo.size)
                    keys(t)
                    caption("Her yerden.", t, 13.9, 17.2, size: geo.size)
                    // The edges fall off into the dark, like a lens.
                    RadialGradient(colors: [.clear, .black.opacity(0.55)], center: .center,
                                   startRadius: min(geo.size.width, geo.size.height) * 0.45,
                                   endRadius: max(geo.size.width, geo.size.height) * 0.75)
                        .allowsHitTesting(false)
                    ending(t)
                    skip(t)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
            }
        }
        .ignoresSafeArea()
        .onAppear {
            start = Date().addingTimeInterval(-startAt)
            guard heldAt == nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                // Esc skips; Return starts once the button is there. Nothing else reaches the library behind.
                // (The floating bar is its own panel and keeps working.)
                guard !(event.window is NSPanel) else { return event }
                if event.modifierFlags.contains(.command) { return event }
                if event.keyCode == 53 { onFinish() }
                if event.keyCode == 36, Date().timeIntervalSince(start) > Self.endAt { onFinish() }
                return nil
            }
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
    }

    private static let endAt = 17.6

    // MARK: Timing helpers

    /// 0 → 1 between `a` and `b`, eased.
    static func ramp(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let x = min(1, max(0, (t - a) / (b - a)))
        return x * x * (3 - 2 * x)
    }

    /// 1 between `from` and `to`, fading in and out over `fade` seconds.
    static func window(_ t: Double, _ from: Double, _ to: Double, fade: Double = 0.6) -> Double {
        ramp(t, from, from + fade) * (1 - ramp(t, to - fade, to))
    }

    /// Overshoots a little past 1 and settles: for things that pop in.
    static func pop(_ t: Double, _ a: Double, _ duration: Double = 0.55) -> Double {
        let x = min(1, max(0, (t - a) / duration))
        let c1 = 1.70158, c3 = c1 + 1
        return 1 + c3 * pow(x - 1, 3) + c1 * pow(x - 1, 2)
    }

    // MARK: Scenes

    private func wordmark(_ t: Double) -> some View {
        let shown = Self.window(t, 0.5, 3.8, fade: 1.1)
        return Wordmark()
            .frame(height: 60)
            .opacity(shown)
            .blur(radius: (1 - shown) * 18)
            // A slow push in the whole time it is up.
            .scaleEffect(0.9 + 0.14 * min(1, max(0, (t - 0.5) / 3.3)))
    }

    /// One short line, big, and nothing else.
    private func caption(_ title: String, _ t: Double, _ from: Double, _ to: Double, size: CGSize) -> some View {
        let shown = Self.window(t, from, to, fade: 0.9)
        let life = min(1, max(0, (t - from) / (to - from)))
        return Text(title)
            .font(.system(size: min(64, max(40, size.width * 0.05)), weight: .semibold))
            .kerning(-1.2)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.9), radius: 24)
            .opacity(shown)
            .blur(radius: (1 - shown) * 14)
            // Drifts up a little while it is on screen instead of sitting still.
            .scaleEffect(0.97 + 0.04 * life)
            .offset(y: -size.height * 0.33 + (0.5 - life) * 10)
    }

    /// A stand-in library: cards on the same sphere the real globe uses, flying in from far away.
    private func globe(_ t: Double, size: CGSize) -> some View {
        let columns = 8, rows = 3, stepX = 0.27
        let arrive = Self.ramp(t, 3.0, 8.0)
        // A long glide in, then it never quite stops moving.
        let zoom = 0.12 + 0.6 * (1 - pow(1 - arrive, 2.2)) + 0.006 * max(0, t - 8.0)
        let cardW = min(300, max(200, size.width * 0.22)), cardH = cardW * 0.76
        let radius = (cardW + 14) * zoom / stepX
        let stepY = (cardH + 18) * zoom / radius
        let pan = -0.46 + 0.026 * t
        let typed = Self.ramp(t, 10.4, 11.8)
        let away = Self.ramp(t, 13.4, 14.6)
        let visible = Self.ramp(t, 3.0, 4.6)
        let distance = radius * 2.4

        return ZStack {
            ForEach(0..<(columns * rows), id: \.self) { index in
                let row = index / columns, column = index % columns
                let ax = (Double(column) - Double(columns - 1) / 2 + (row.isMultiple(of: 2) ? 0 : 0.5)) * stepX + pan
                let ay = (Double(row) - Double(rows - 1) / 2) * stepY
                let facing = cos(ax) * cos(ay)
                if facing > 0.25, abs(ax) < 1.3 {
                    let match = index % 3 == 1
                    IntroCard(index: index, zoom: zoom, highlight: match ? typed : 0)
                        .frame(width: cardW * zoom, height: cardH * zoom)
                        .rotation3DEffect(.radians(ax), axis: (0, 1, 0), perspective: 0.25)
                        .rotation3DEffect(.radians(-ay), axis: (1, 0, 0), perspective: 0.25)
                        .scaleEffect(distance / (distance + radius * (1 - facing)))
                        .opacity(min(1, (facing - 0.25) / 0.25) * (match ? 1 : 1 - 0.82 * typed))
                        .offset(x: radius * sin(ax), y: radius * sin(ay) + size.height * 0.07)
                        .zIndex(facing)
                }
            }
        }
        .opacity(visible * (1 - 0.8 * away))
        .blur(radius: away * 14)
    }

    /// The bar rises and a word types itself; the cards that match stay lit.
    private func searchBar(_ t: Double, size: CGSize) -> some View {
        let shown = Self.window(t, 9.4, 13.5, fade: 0.8)
        let word = "landing"
        let count = Int((min(1, max(0, (t - 10.4) / 1.4)) * Double(word.count)).rounded(.down))
        let caret = Int(t * 2.2) % 2 == 0
        return HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary)
            HStack(spacing: 1) {
                Text(String(word.prefix(count))).font(.system(size: 17))
                Rectangle().fill(Color.white).frame(width: 1.5, height: 20).opacity(caret ? 1 : 0)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .frame(width: min(560, size.width - 80), height: 58)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(white: 0.1).opacity(0.88)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(0.18)))
        .glass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.6), radius: 30, y: 14)
        .opacity(shown)
        .offset(y: size.height * 0.39 + (1 - Self.ramp(t, 9.4, 10.3)) * 46)
    }

    /// The real shortcut, as keys pressed one after another.
    private func keys(_ t: Double) -> some View {
        let shown = Self.window(t, 14.2, 17.2, fade: 0.7)
        let caps = Array(Shortcuts.shared.display(.bar)).map(String.init)
        return HStack(spacing: 14) {
            ForEach(Array(caps.enumerated()), id: \.offset) { index, cap in
                let begin = 14.4 + Double(index) * 0.22
                Text(cap)
                    .font(.system(size: 40, weight: .medium, design: .rounded))
                    .frame(width: 96, height: 96)
                    .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color(white: 0.14).opacity(0.9)))
                    .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.white.opacity(0.2)))
                    .glass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                    .scaleEffect(0.6 + 0.4 * Self.pop(t, begin, 0.7))
                    .opacity(Self.ramp(t, begin, begin + 0.25))
            }
        }
        .opacity(shown)
        .blur(radius: (1 - shown) * 8)
    }

    private func ending(_ t: Double) -> some View {
        let shown = Self.ramp(t, Self.endAt, Self.endAt + 1.2)
        return VStack(spacing: 26) {
            Wordmark().frame(height: 26).opacity(0.7)
            VStack(spacing: 12) {
                Text("Hepsi bu Mac'te.").font(.system(size: 54, weight: .semibold)).kerning(-1.2)
                Text("Bulut yok. Hesap yok.")
                    .font(.system(size: 17)).foregroundStyle(.white.opacity(0.55))
            }
            Button(action: onFinish) {
                HStack(spacing: 8) {
                    Text("Başla").font(.system(size: 15, weight: .semibold))
                    Image(systemName: "arrow.right").font(.system(size: 12, weight: .bold))
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 26)
                .frame(height: 46)
                .background(Capsule().fill(Color.white).shadow(color: .white.opacity(0.3), radius: 18))
                .contentShape(Capsule())
            }
            .buttonStyle(.pressable)
            .hoverLift()
            .padding(.top, 6)
            .accessibilityLabel("Başla")
        }
        .foregroundStyle(.white)
        .opacity(shown)
        .blur(radius: (1 - shown) * 10)
        .offset(y: (1 - shown) * 16)
        .allowsHitTesting(shown > 0.5)
    }

    private func skip(_ t: Double) -> some View {
        Button(action: onFinish) {
            Text("Geç")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
                .padding(.horizontal, 14)
                .frame(height: 30)
                .glass(in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
        .help("Tanıtımı geç (esc)")
        .opacity(Self.ramp(t, 1.5, 2.5) * (1 - Self.ramp(t, Self.endAt - 0.6, Self.endAt)))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.top, 14)
        .padding(.trailing, 24)
    }
}

/// A card that stands for something saved. Drawn, not photographed: each one is a small piece of
/// the kind of work that ends up here (a landing page, a type specimen, an icon, a palette…), in black and white.
private struct IntroCard: View {
    let index: Int
    let zoom: Double
    /// 0…1: how lit it is as a search result.
    let highlight: Double

    /// Mixed so that no row or column repeats itself.
    private static let order = [0, 5, 1, 4, 6, 7, 3, 2,  7, 2, 4, 0, 5, 3, 1, 6,  3, 6, 0, 7, 2, 1, 5, 4]
    private var kind: Int { Self.order[index % Self.order.count] }
    /// A few are white pages, the rest dark; two carry the only colour in the film.
    private var paper: Bool { [0, 3, 6].contains(kind) }
    private var ink: Color { paper ? .black : .white }

    var body: some View {
        let z = zoom
        let shape = RoundedRectangle(cornerRadius: 28 * z, style: .continuous)
        // The art sits on the card, never sizes it: a wide shape is cut at the card's edge.
        background
            .overlay { art(z) }
            .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.14 + 0.76 * highlight), lineWidth: (1 + highlight) * max(0.5, z)))
        .shadow(color: .black.opacity(0.55), radius: 20 * z, y: 12 * z)
    }

    @ViewBuilder
    private var background: some View {
        switch kind {
        case 2: LinearGradient(colors: [Color(red: 0.99, green: 0.54, blue: 0.45), Color(red: 0.89, green: 0.26, blue: 0.35), Color(red: 0.4, green: 0.48, blue: 0.86)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
        case 5: LinearGradient(colors: [Color(white: 0.32), Color(white: 0.06)], startPoint: .top, endPoint: .bottom)
        default: paper ? LinearGradient(colors: [Color(white: 0.97), Color(white: 0.88)], startPoint: .top, endPoint: .bottom)
                       : LinearGradient(colors: [Color(white: 0.17), Color(white: 0.09)], startPoint: .top, endPoint: .bottom)
        }
    }

    private func bar(_ width: Double, _ height: Double, _ opacity: Double, _ z: Double) -> some View {
        Capsule().fill(ink.opacity(opacity)).frame(width: width * z, height: height * z)
    }

    @ViewBuilder
    private func art(_ z: Double) -> some View {
        switch kind {
        case 0: // Landing page: nav, headline, button.
            VStack(alignment: .leading, spacing: 9 * z) {
                HStack(spacing: 6 * z) {
                    Circle().fill(ink).frame(width: 9 * z, height: 9 * z)
                    Spacer()
                    bar(22, 4, 0.3, z); bar(22, 4, 0.3, z); bar(22, 4, 0.3, z)
                }
                Spacer(minLength: 0)
                bar(150, 13, 0.92, z)
                bar(104, 13, 0.92, z)
                bar(128, 5, 0.3, z).padding(.top, 2 * z)
                Capsule().fill(ink).frame(width: 62 * z, height: 20 * z).padding(.top, 5 * z)
            }
            .padding(18 * z)
        case 1: // Type specimen.
            VStack(alignment: .leading, spacing: 0) {
                Text("Aa").font(.system(size: 92 * z, weight: .semibold)).kerning(-4 * z).foregroundStyle(ink)
                Spacer(minLength: 0)
                HStack { bar(70, 5, 0.4, z); Spacer(); bar(30, 5, 0.25, z) }
            }
            .padding(18 * z)
        case 2: // The one colour moment: a glowing mark.
            Circle().fill(Color.white.opacity(0.95))
                .frame(width: 74 * z, height: 74 * z)
                .shadow(color: .white.opacity(0.6), radius: 26 * z)
        case 3: // Palette.
            VStack(spacing: 10 * z) {
                HStack(spacing: 8 * z) {
                    ForEach([0.92, 0.7, 0.45, 0.22, 0.08], id: \.self) { shade in
                        RoundedRectangle(cornerRadius: 9 * z, style: .continuous).fill(Color.black.opacity(shade))
                    }
                }
                HStack { bar(60, 5, 0.5, z); Spacer(); bar(36, 5, 0.25, z) }
            }
            .padding(18 * z)
        case 4: // App icon.
            RoundedRectangle(cornerRadius: 26 * z, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.98), Color(white: 0.7)], startPoint: .top, endPoint: .bottom))
                .frame(width: 96 * z, height: 96 * z)
                .overlay(Image(systemName: "sparkle").font(.system(size: 40 * z, weight: .bold)).foregroundStyle(.black))
                .shadow(color: .black.opacity(0.6), radius: 16 * z, y: 10 * z)
        case 5: // Photograph: a horizon.
            ZStack(alignment: .bottom) {
                Circle().fill(Color.white.opacity(0.9)).frame(width: 60 * z, height: 60 * z)
                    .blur(radius: 1.5 * z).offset(x: 46 * z, y: -78 * z)
                Ellipse().fill(Color.black.opacity(0.75)).frame(width: 420 * z, height: 130 * z).offset(y: 62 * z)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        case 6: // Phone screen.
            RoundedRectangle(cornerRadius: 20 * z, style: .continuous)
                .fill(Color.black)
                .frame(width: 92 * z, height: 176 * z)
                .overlay(alignment: .top) {
                    VStack(spacing: 7 * z) {
                        Capsule().fill(Color.white.opacity(0.25)).frame(width: 28 * z, height: 6 * z)
                        RoundedRectangle(cornerRadius: 10 * z, style: .continuous).fill(Color.white.opacity(0.92)).frame(width: 72 * z, height: 54 * z)
                        Capsule().fill(Color.white.opacity(0.6)).frame(width: 72 * z, height: 6 * z)
                        Capsule().fill(Color.white.opacity(0.3)).frame(width: 72 * z, height: 6 * z)
                    }
                    .padding(.top, 10 * z)
                }
                .offset(y: 26 * z)
        default: // Chart.
            HStack(alignment: .bottom, spacing: 9 * z) {
                ForEach(Array([0.35, 0.55, 0.42, 0.78, 0.6, 1.0].enumerated()), id: \.offset) { i, h in
                    RoundedRectangle(cornerRadius: 5 * z, style: .continuous)
                        .fill(Color.white.opacity(i == 5 ? 0.95 : 0.3))
                        .frame(width: 20 * z, height: 120 * h * z)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(20 * z)
        }
    }
}
