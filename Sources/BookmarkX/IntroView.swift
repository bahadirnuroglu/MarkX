import AppKit
import AVFoundation
import SwiftUI

/// What a new install shows after the launch film: three short screens, one idea each.
/// A line of words, and under it the thing itself happening, small and looping. You go through
/// at your own pace (Return or the button), or skip (Esc).
struct IntroView: View {
    let onFinish: () -> Void

    static let seenKey = "intro.seen"
    static let show = Notification.Name("markx.intro.show")

    @ObservedObject private var shortcuts = Shortcuts.shared
    @State private var step = 0
    /// The sound of the scene on screen. Each scene has its own, made to its clock
    /// (scripts/make-sounds.py); it plays once when the screen comes up, not on every loop.
    @State private var sceneSound: AVAudioPlayer?
    @State private var forward = true
    @State private var began = Date()
    @State private var keyMonitor: Any?
    /// Real pictures for the cards, when there are any (see `IntroPictures`).
    @State private var pictures: [IntroPictures.Picture] = []
    /// Offered on the last screen, on unless turned off: SaveX has to be running for any of this to work.
    @State private var startWithMac = true

    /// Debug: `--intro-step <n>` starts on that screen, `--intro-at <seconds>` holds its loop on one moment.
    private static let debugStep: Int? = value(after: "--intro-step").flatMap { Int($0) }
    private static let debugHold: Double? = value(after: "--intro-at").flatMap { Double($0) }
    private static func value(after flag: String) -> String? {
        let args = CommandLine.arguments
        return args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
    }

    /// Kept clear above and below the scene, at the stage's own size.
    private static let head = 40.0, foot = 112.0

    private struct Page {
        let title: String
        let line: String
    }

    private var pages: [Page] {
        [
            Page(title: "Gördüğünü kaydet.", line: "Link, görsel, ekran görüntüsü. Bırak ya da yapıştır, bir kelime yaz."),
            Page(title: "Bir kelimeyle bul.", line: "Yazdığın kelimeyle, rengiyle ya da görseldeki yazıyla."),
            Page(title: "Her yerden.", line: "Hangi uygulamada olursan ol, \(shortcuts.display(.bar)) çubuğu açar."),
            // The browser page is left out for now; its scene (`browser`) is still below.
        ]
    }

    var body: some View {
        GeometryReader { geo in
            // On a large stage everything is larger. The words and buttons are set at the larger size
            // itself, not drawn small and enlarged: enlarged, they were pictures of text and looked soft.
            let zoom = max(1, min(1.9, min(geo.size.width / 1240, geo.size.height / 800)))
            let stage = CGSize(width: geo.size.width / zoom, height: geo.size.height / zoom)
            // The words and the scene get what is left between the corner button and the foot, whole.
            let fit = zoom * min(1, min(stage.width / 980, (stage.height - Self.head - Self.foot) / 492))
            let last = step == pages.count - 1
            ZStack {
                // On the full-screen stage, over the dimmed desktop: soft light, its own on each screen.
                GlowBackground(step: step)

                VStack(spacing: 0) {
                    Spacer(minLength: Self.head * zoom)

                    // One screen at a time: the words, then the thing itself.
                    VStack(spacing: 0) {
                        TimelineView(.animation(paused: Self.debugHold != nil)) { context in
                            let t = Self.debugHold ?? context.date.timeIntervalSince(began)
                            VStack(spacing: 0) {
                                // The line arrives a word at a time, each out of a blur.
                                HStack(spacing: 13 * fit) {
                                    let words = pages[step].title.split(separator: " ").map(String.init)
                                    ForEach(words.indices, id: \.self) { index in
                                        let shown = Self.debugHold != nil ? 1 : Self.ramp(t, 0.05 + Double(index) * 0.11, 0.6 + Double(index) * 0.11)
                                        Text(words[index])
                                            .font(.system(size: 54 * fit, weight: .semibold))
                                            .kerning(-1.5)
                                            .foregroundStyle(.white)
                                            .opacity(shown)
                                            .blur(radius: (1 - shown) * 12)
                                            .offset(y: (1 - shown) * 16)
                                    }
                                }
                                Text(pages[step].line)
                                    .font(.system(size: 17 * fit))
                                    .foregroundStyle(.white.opacity(0.55))
                                    .multilineTextAlignment(.center)
                                    .padding(.top, 12 * fit)
                                    .opacity(Self.debugHold != nil ? 1 : Self.ramp(t, 0.45, 1.0))
                                demo(step, t)
                                    .frame(width: 820, height: 380)
                                    .scaleEffect(fit)
                                    .frame(width: 820 * fit, height: 380 * fit)
                                    .padding(.top, 6 * fit)
                            }
                        }
                    }
                    .id(step)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(x: forward ? 36 : -36)),
                        removal: .opacity.combined(with: .offset(x: forward ? -36 : 36))))

                    Spacer(minLength: 0)
                    Color.clear.frame(height: Self.foot * zoom)
                }
                .frame(width: geo.size.width, height: geo.size.height)

                // The way through, always in the same place: the dots, and the button under them.
                VStack(spacing: 16 * zoom) {
                    HStack(spacing: 7 * zoom) {
                        ForEach(pages.indices, id: \.self) { index in
                            Capsule()
                                .fill(Color.white.opacity(index == step ? 0.95 : 0.25))
                                .frame(width: (index == step ? 22 : 6) * zoom, height: 6 * zoom)
                                .contentShape(Rectangle().inset(by: -8))
                                .onTapGesture { go(to: index) }
                        }
                    }
                    ZStack {
                        // On the way out, on either side of the button: the one thing left to set up, and the
                        // one thing to know. (Stacked under it they ran off the foot of the stage.)
                        HStack {
                            Toggle("Mac açılınca başlat", isOn: $startWithMac)
                                .toggleStyle(CircleCheck(size: 12.5 * zoom))
                                .help("Kısayollar yalnızca SaveX açıkken çalışır.")
                            Spacer()
                            Text("Her şey bu Mac'te kalır")
                                .font(.system(size: 12.5 * zoom, weight: .medium))
                                .foregroundStyle(.white.opacity(0.45))
                                .help("Bulut yok, hesap yok.")
                        }
                        .opacity(last ? 1 : 0)
                        .allowsHitTesting(last)
                        .accessibilityHidden(!last)
                        Button(action: next) {
                            HStack(spacing: 8) {
                                Text(last ? "Başla" : "Devam")
                                    .font(.system(size: 15 * zoom, weight: .semibold))
                                Text("↵").font(.system(size: 13 * zoom, weight: .semibold)).opacity(0.4)
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 30 * zoom)
                            .frame(height: 46 * zoom)
                            .background(Capsule().fill(Color.white))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.pressable)
                        .hoverLift(scale: 1.03)
                    }
                }
                .padding(.horizontal, 32 * zoom)
                .padding(.bottom, 28 * zoom)
                .frame(maxHeight: .infinity, alignment: .bottom)

                // In the corner, as far from the top as from the side. On the last screen "Başla" does the same.
                SkipButton(zoom: zoom, action: onFinish)
                    .padding(16 * zoom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .opacity(last ? 0 : 1)
                    .allowsHitTesting(!last)
            }
            .animation(.spring(response: 0.5, dampingFraction: 0.86), value: step)
        }
        .ignoresSafeArea()
        .onAppear {
            pictures = IntroPictures.load()
            step = min(pages.count - 1, max(0, Self.debugStep ?? 0))
            began = Date()
            playSound()
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                // Return and → go on, ← goes back, Esc skips. Nothing else reaches the library behind.
                // (The floating bar is its own panel and keeps working, so the shortcut can be tried.)
                guard !(event.window is NSPanel) else { return event }
                if event.modifierFlags.contains(.command) { return event }
                switch event.keyCode {
                case 53: onFinish()
                case 36, 76, 124, 49: next()
                case 123: go(to: step - 1)
                default: break
                }
                return nil
            }
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            quiet()
        }
    }

    /// Starts the sound of the scene now on screen, in step with its animation.
    private func playSound() {
        quiet()
        // Debug: `--mute` plays without sound.
        guard !CommandLine.arguments.contains("--mute"),
              let track = Bundle.main.url(forResource: "scene\(step + 1)", withExtension: "m4a"),
              let player = try? AVAudioPlayer(contentsOf: track) else { return }
        player.volume = 0.5
        player.play()
        sceneSound = player
    }

    /// The sound in the air fades out quickly instead of being cut.
    private func quiet() {
        guard let old = sceneSound else { return }
        sceneSound = nil
        old.setVolume(0, fadeDuration: 0.25)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { old.stop() }
    }

    private func next() {
        if step >= pages.count - 1 {
            if startWithMac, !AppSettings.shared.launchAtLogin { AppSettings.shared.setLaunchAtLogin(true) }
            onFinish()
        } else {
            go(to: step + 1)
        }
    }

    private func go(to index: Int) {
        guard pages.indices.contains(index), index != step else { return }
        forward = index > step
        began = Date()
        step = index
        playSound()
    }

    // MARK: Timing

    /// 0 → 1 between `a` and `b`, eased.
    static func ramp(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let x = min(1, max(0, (t - a) / (b - a)))
        return x * x * (3 - 2 * x)
    }

    /// 1 between `from` and `to`, fading in and out.
    static func window(_ t: Double, _ from: Double, _ to: Double, fade: Double = 0.3) -> Double {
        ramp(t, from, from + fade) * (1 - ramp(t, to - fade, to))
    }

    /// Overshoots a little and settles: for things that land.
    static func pop(_ t: Double, _ a: Double, _ duration: Double = 0.5) -> Double {
        let x = min(1, max(0, (t - a) / duration))
        let c1 = 1.70158, c3 = c1 + 1
        return 1 + c3 * pow(x - 1, 3) + c1 * pow(x - 1, 2)
    }

    static func typed(_ text: String, _ t: Double, from: Double, to: Double) -> String {
        let shown = Int((Double(text.count) * min(1, max(0, (t - from) / (to - from)))).rounded(.down))
        return String(text.prefix(shown))
    }

    // MARK: Demos

    @ViewBuilder
    private func demo(_ step: Int, _ time: Double) -> some View {
        switch step {
        case 0: save(time.truncatingRemainder(dividingBy: 7.4))
        case 1: find(time.truncatingRemainder(dividingBy: 7.6))
        case 2: anywhere(time.truncatingRemainder(dividingBy: 7.0))
        default: browser(time.truncatingRemainder(dividingBy: 7.2))
        }
    }

    /// The film's light: the cyan and blue of its ripple, as a soft pool under whatever is on stage.
    func glow(_ strength: Double, width: CGFloat = 520, height: CGFloat = 150) -> some View {
        ZStack {
            Ellipse().fill(Color(red: 0.05, green: 0.30, blue: 1.0)).frame(width: width, height: height).blur(radius: 70)
            Ellipse().fill(Color(red: 0.25, green: 0.95, blue: 1.0)).frame(width: width * 0.5, height: height * 0.4).blur(radius: 44)
        }
        .opacity(strength)
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }

    /// The bar every scene is built around: the app's own, with the light of what it holds under it.
    func bar(symbol: String, text: String, placeholder: String, caret: Bool, lit: Double = 0,
                     @ViewBuilder leading: () -> some View = { EmptyView() },
                     @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(.white.opacity(0.65)).frame(width: 22)
            leading()
            ZStack(alignment: .leading) {
                Text(placeholder).foregroundStyle(.white.opacity(text.isEmpty ? 0.32 : 0))
                HStack(spacing: 1) {
                    Text(text).foregroundStyle(.white)
                    Rectangle().fill(Color.white.opacity(caret ? 0.9 : 0)).frame(width: 1.5, height: 20)
                }
            }
            .font(.system(size: 17))
            .lineLimit(1)
            Spacer(minLength: 0)
            trailing()
        }
        .padding(.horizontal, 22)
        .frame(width: 540, height: 62)
        .background(
            shape.fill(LinearGradient(colors: [Color(white: 0.17), Color(white: 0.09)], startPoint: .top, endPoint: .bottom))
        )
        // A lit top edge, like glass catching the room.
        .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.32 + 0.5 * lit), Color.white.opacity(0.05 + 0.4 * lit)],
                                                   startPoint: .top, endPoint: .bottom), lineWidth: 1 + lit))
        .shadow(color: Color(red: 0.1, green: 0.5, blue: 1).opacity(0.5 * lit), radius: 30)
        .shadow(color: .black.opacity(0.7), radius: 34, y: 20)
    }

    private func keycap(_ glyph: String, size: CGFloat = 26, pressed: Double = 0) -> some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        return Text(glyph)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white.opacity(0.8 + 0.2 * pressed))
            .frame(width: size, height: size)
            .background(shape.fill(LinearGradient(colors: [Color(white: 0.24 + 0.2 * pressed), Color(white: 0.11 + 0.14 * pressed)],
                                                  startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.4), Color.white.opacity(0.06)],
                                                       startPoint: .top, endPoint: .bottom)))
            // A key has depth: it sits up off the desk and goes down when pressed.
            .shadow(color: .black.opacity(0.8), radius: 0, y: size * 0.07 * (1 - pressed))
            .offset(y: size * 0.05 * pressed)
            .shadow(color: Color(red: 0.2, green: 0.7, blue: 1).opacity(0.55 * pressed), radius: size * 0.3)
    }

    /// A card for the scenes: one of the real pictures when there are any, a drawn stand-in otherwise.
    func thing(_ index: Int, fallback: MiniCard.Kind, width: CGFloat, height: CGFloat) -> MiniCard {
        MiniCard(kind: fallback, image: pictures.isEmpty ? nil : pictures[index % pictures.count].image, width: width, height: height)
    }

    /// The colour the search scene looks for: one that a few of the pictures really have.
    private var searchColour: String {
        guard !pictures.isEmpty else { return "mavi" }
        var counts: [String: Int] = [:]
        for picture in pictures.prefix(21) { for colour in picture.colours where !["siyah", "beyaz", "gri"].contains(colour) { counts[colour, default: 0] += 1 } }
        if let blue = counts["mavi"], blue >= 3 { return "mavi" }
        return counts.filter { $0.value >= 2 }.max { $0.value < $1.value }?.key ?? "mavi"
    }

    /// 1. Things arrive from all sides, gather, and go into the bar; a word, Return, saved.
    private func save(_ t: Double) -> some View {
        // where each card comes from, where it rests in the fan, and its tilt there
        let poses: [(from: CGSize, at: CGSize, turn: Double)] = [
            (CGSize(width: -520, height: -160), CGSize(width: -206, height: -66), -13),
            (CGSize(width: 540, height: -120), CGSize(width: 206, height: -62), 12),
            (CGSize(width: -420, height: 240), CGSize(width: -104, height: -84), -6),
            (CGSize(width: 440, height: 260), CGSize(width: 106, height: -82), 6),
            (CGSize(width: 0, height: -330), CGSize(width: 0, height: -92), 0),
        ]
        let kinds: [MiniCard.Kind] = [.palette, .type, .site, .photo, .poster]
        let words = Self.typed("landing, ilham", t, from: 3.6, to: 4.5)
        let enter = Self.window(t, 4.75, 5.2, fade: 0.14)
        let saved = Self.ramp(t, 5.1, 5.35)
        let gathered = Self.ramp(t, 2.5, 3.4)
        let out = 1 - Self.ramp(t, 6.8, 7.3)
        return ZStack {
            glow(0.20 + 0.5 * Self.window(t, 2.6, 5.9, fade: 0.6)).offset(y: 120)
            bar(symbol: saved > 0.5 ? "checkmark.circle.fill" : "tag",
                text: saved > 0.5 ? "5 kayıt eklendi" : words,
                placeholder: gathered > 0.6 ? "Hangi kelimeyle ararsın?" : "Link yapıştır, görsel bırak",
                caret: gathered > 0.9 && saved < 0.5 && Int(t * 2.2) % 2 == 0,
                lit: Self.window(t, 2.9, 3.6, fade: 0.3) * 0.6 + Self.window(t, 5.0, 5.7, fade: 0.2),
                leading: {
                    // What went in waits here as a small stack until it is saved.
                    ZStack {
                        ForEach(0..<3, id: \.self) { index in
                            thing(index + 2, fallback: [.photo, .site, .poster][index], width: 38, height: 27)
                                .rotationEffect(.degrees(Double(index - 1) * 7))
                                .offset(x: CGFloat(index - 1) * 4)
                        }
                    }
                    .opacity(gathered * (1 - saved))
                    .scaleEffect(0.5 + 0.5 * gathered)
                    .frame(width: gathered * (1 - saved) > 0.02 ? 52 : 0)
                },
                trailing: { keycap("↵", pressed: enter).opacity(Self.ramp(t, 4.4, 4.7) * (1 - saved)) })
                .offset(y: 132)

            ForEach(poses.indices, id: \.self) { index in
                let pose = poses[index]
                let arrive = Self.pop(t, 0.35 + Double(index) * 0.2, 0.75)
                let landed = min(1, max(0, arrive))
                // then, one after another, into the bar
                let sink = Self.ramp(t, 2.45 + Double(index) * 0.09, 3.15 + Double(index) * 0.09)
                let drift = sin(t * 0.9 + Double(index) * 1.7) * 5 * (1 - sink)
                thing(index, fallback: kinds[index], width: 188, height: 134)
                    .rotationEffect(.degrees(pose.turn * landed * (1 - sink) + (1 - landed) * pose.turn * 3))
                    .rotation3DEffect(.degrees(16 * (1 - sink)), axis: (1, 0, 0), perspective: 0.5)
                    .scaleEffect((0.7 + 0.3 * arrive) * (1 - 0.82 * sink))
                    .offset(x: pose.from.width * (1 - arrive) + pose.at.width * arrive * (1 - sink) + (-212) * sink,
                            y: pose.from.height * (1 - arrive) + (pose.at.height + drift) * arrive * (1 - sink) + 132 * sink)
                    .opacity(min(1, max(0, arrive * 1.6)) * (1 - Self.ramp(t, 2.95 + Double(index) * 0.09, 3.2 + Double(index) * 0.09)))
                    .shadow(color: .black.opacity(0.6), radius: 26, y: 18)
                    .zIndex(Double(index))
            }
        }
        .opacity(out * Self.ramp(t, 0, 0.3))
    }

    /// 2. A wall of everything you kept, leaning away; a word, and what matches comes forward.
    private func find(_ t: Double) -> some View {
        let colour = searchColour
        let query = Self.typed(colour, t, from: 1.6, to: 2.3)
        let found = Self.ramp(t, 2.4, 3.1)
        let out = 1 - Self.ramp(t, 7.0, 7.5)
        let kinds: [MiniCard.Kind] = [.poster, .site, .type, .palette, .photo, .app, .mono, .photo, .poster, .site, .app, .type,
                                      .site, .mono, .palette, .poster, .type, .photo, .app, .site, .mono]
        let columns = 7
        return ZStack {
            glow(0.12 + 0.34 * found, width: 620, height: 170).offset(y: 30)
            ZStack {
                ForEach(kinds.indices, id: \.self) { index in
                    let row = index / columns, column = index % columns
                    let kind = kinds[index]
                    let match = pictures.isEmpty ? (kind == .site || kind == .photo) : pictures[index % pictures.count].colours.contains(colour)
                    let arrive = Self.pop(t, 0.15 + Double(column) * 0.05 + Double(row) * 0.09, 0.7)
                    let x = (Double(column) - Double(columns - 1) / 2 + (row % 2 == 0 ? 0 : 0.5)) * 132 - 18 * t
                    let lift = match ? found : 0
                    thing(index, fallback: kind, width: 120, height: 86)
                        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.85 * lift), lineWidth: 1.5))
                        .shadow(color: Color(red: 0.15, green: 0.6, blue: 1).opacity(0.7 * lift), radius: 22)
                        .scaleEffect(arrive * (1 + 0.16 * lift - (match ? 0 : 0.05 * found)))
                        .offset(x: x, y: (Double(row) - 1) * 98 - 16 * lift)
                        .opacity(min(1, max(0, arrive)) * (match ? 1 : 1 - 0.8 * found))
                        .saturation(match ? 1 : 1 - 0.8 * found)
                        .blur(radius: match ? 0 : 2.5 * found)
                        .zIndex(match ? 2 : 0)
                }
            }
            .frame(width: 820, height: 300)
            // The wall leans back, so it reads as a place with depth rather than a diagram.
            .rotation3DEffect(.degrees(26), axis: (1, 0, 0), perspective: 0.55)
            .offset(y: -44)
            // It fades out on every side: no edge, just more of it than fits.
            .mask(
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                       .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0.06), .init(color: .black, location: 0.46),
                                                 .init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
            )

            bar(symbol: "magnifyingglass", text: query, placeholder: "Ara", caret: t > 1.2 && t < 6.8 && Int(t * 2.2) % 2 == 0,
                lit: found * 0.5,
                trailing: {
                    Text("\(pictures.isEmpty ? 6 : kinds.indices.filter { pictures[$0 % pictures.count].colours.contains(colour) }.count) sonuç").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.55)).opacity(found)
                })
                .offset(y: 136)
        }
        .opacity(out * Self.ramp(t, 0, 0.3))
    }

    /// 3. Other apps are open; the keys go down, and the bar is there in front of them.
    private func anywhere(_ t: Double) -> some View {
        let glyphs = shortcuts.display(.bar).map(String.init)
        let rise = Self.ramp(t, 1.9, 2.5)
        let link = Self.typed("stripe.com/pricing", t, from: 3.0, to: 4.1)
        let saved = Self.ramp(t, 4.7, 4.95)
        let out = 1 - Self.ramp(t, 6.4, 6.9)
        return ZStack {
            // Whatever you happened to be in: two windows, out of focus, drifting a little.
            ForEach(0..<2, id: \.self) { side in
                let sign: CGFloat = side == 0 ? -1 : 1
                AppWindow(variant: side)
                    .frame(width: 330, height: 220)
                    .rotation3DEffect(.degrees(Double(-sign) * 16), axis: (0, 1, 0), perspective: 0.6)
                    .offset(x: sign * 236 + sin(t * 0.5 + Double(side)) * 4, y: -52 + cos(t * 0.45 + Double(side) * 2) * 4)
                    .blur(radius: 1.2 + 2.6 * rise)
                    .opacity(0.75 - 0.4 * rise)
            }
            glow(0.12 + 0.6 * rise).offset(y: 120)
            HStack(spacing: 16) {
                ForEach(glyphs.indices, id: \.self) { index in
                    let at = 0.8 + Double(index) * 0.22
                    keycap(glyphs[index], size: 86, pressed: Self.ramp(t, at, at + 0.12) * (1 - Self.ramp(t, 1.95, 2.2)))
                        .shadow(color: .black.opacity(0.6), radius: 20, y: 14)
                }
            }
            .scaleEffect(1 - 0.12 * rise)
            .offset(y: -58 - 14 * rise)
            .opacity(1 - 0.35 * rise)
            bar(symbol: saved > 0.5 ? "checkmark.circle.fill" : "link", text: saved > 0.5 ? "Kaydedildi" : link,
                placeholder: "Link yapıştır, görsel bırak ya da not yaz",
                caret: rise > 0.9 && saved < 0.5 && Int(t * 2.2) % 2 == 0,
                lit: Self.window(t, 2.1, 2.9, fade: 0.3) * 0.7 + Self.window(t, 4.6, 5.3, fade: 0.2))
                .scaleEffect(0.9 + 0.1 * Self.pop(t, 1.9, 0.6))
                .offset(y: 132 + 46 * (1 - rise))
                .opacity(rise)
        }
        .opacity(out * Self.ramp(t, 0, 0.3))
    }
}

private struct SkipButton: View {
    let zoom: Double
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text("Geç")
                .font(.system(size: 12.5 * zoom, weight: .medium))
                .foregroundStyle(.white.opacity(hover ? 0.95 : 0.6))
                .padding(.horizontal, 14 * zoom)
                .frame(height: 28 * zoom)
                .background(Capsule().fill(Color.white.opacity(hover ? 0.16 : 0.08)))
                .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
        .onHover { hover = $0 }
        .animation(Motion.hover, value: hover)
        .help("Tanıtımı geç (esc)")
    }
}

/// A check in the introduction's own black and white, in place of the system's blue box.
private struct CircleCheck: ToggleStyle {
    let size: Double

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: size * 0.6) {
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: size * 1.25, weight: .medium))
                    .foregroundStyle(.white.opacity(configuration.isOn ? 0.95 : 0.45))
                configuration.label
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
            }
            .frame(height: size * 2.4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

extension IntroView {
    /// 4. In the browser: right-click something, choose SaveX, and it is in the bar.
    func browser(_ t: Double) -> some View {
        let menu = Self.pop(t, 1.3, 0.45)
        let pick = Self.ramp(t, 2.3, 2.6)
        let fly = Self.ramp(t, 2.9, 3.7)
        let words = Self.typed("ilham", t, from: 4.0, to: 4.6)
        let saved = Self.ramp(t, 5.2, 5.45)
        let out = 1 - Self.ramp(t, 6.6, 7.1)
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return ZStack {
            // a page in a browser, with a picture on it
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.white.opacity(0.22)).frame(width: 9, height: 9) }
                    Capsule().fill(Color.white.opacity(0.10)).frame(height: 18).padding(.leading, 12)
                }
                HStack(alignment: .top, spacing: 14) {
                    thing(3, fallback: .photo, width: 250, height: 170)
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.8 * pick * (1 - fly)), lineWidth: 2))
                    VStack(alignment: .leading, spacing: 9) {
                        Capsule().fill(Color.white.opacity(0.55)).frame(width: 150, height: 10)
                        Capsule().fill(Color.white.opacity(0.22)).frame(width: 190, height: 7)
                        Capsule().fill(Color.white.opacity(0.22)).frame(width: 160, height: 7)
                        Capsule().fill(Color.white.opacity(0.22)).frame(width: 120, height: 7)
                    }
                    .padding(.top, 8)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(width: 520, height: 250)
            .background(shape.fill(LinearGradient(colors: [Color(white: 0.16), Color(white: 0.08)], startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.28), Color.white.opacity(0.04)], startPoint: .top, endPoint: .bottom)))
            .shadow(color: .black.opacity(0.6), radius: 30, y: 20)
            .offset(y: -62)

            // the context menu, opening where the pointer is
            VStack(alignment: .leading, spacing: 2) {
                ForEach(["Görseli yeni sekmede aç", "Görseli kopyala", "SaveX'e Kaydet"], id: \.self) { title in
                    let ours = title.hasPrefix("SaveX")
                    HStack(spacing: 8) {
                        if ours { Image(systemName: "xmark").font(.system(size: 9, weight: .heavy)) }
                        Text(title).font(.system(size: 13, weight: ours ? .semibold : .regular))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(ours && pick > 0.5 ? Color.black : Color.white.opacity(ours ? 1 : 0.6))
                    .padding(.horizontal, 10)
                    .frame(width: 196, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(ours ? pick : 0)))
                }
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(white: 0.14)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.18)))
            .shadow(color: .black.opacity(0.6), radius: 22, y: 12)
            .scaleEffect(max(0.001, menu), anchor: .topLeading)
            .opacity(min(1, max(0, menu)) * (1 - Self.ramp(t, 2.75, 2.95)))
            .offset(x: -6, y: -40)

            glow(0.14 + 0.5 * Self.window(t, 3.2, 6.2, fade: 0.5)).offset(y: 120)
            bar(symbol: saved > 0.5 ? "checkmark.circle.fill" : "tag", text: saved > 0.5 ? "Kaydedildi" : words,
                placeholder: fly > 0.9 ? "Hangi kelimeyle ararsın?" : "Link yapıştır, görsel bırak",
                caret: fly > 0.95 && saved < 0.5 && Int(t * 2.2) % 2 == 0,
                lit: Self.window(t, 3.5, 4.1, fade: 0.25) * 0.7 + Self.window(t, 5.1, 5.8, fade: 0.2),
                leading: {
                    thing(3, fallback: .photo, width: 40, height: 28)
                        .opacity(Self.ramp(t, 3.55, 3.75) * (1 - saved))
                        .frame(width: fly > 0.9 && saved < 0.5 ? 40 : 0)
                })
                .offset(y: 132)
            // the picture itself, on its way from the page to the bar
            thing(3, fallback: .photo, width: 250, height: 170)
                .scaleEffect(1 - 0.84 * fly)
                .offset(x: -119 - 93 * fly, y: -47 + 179 * fly * fly)
                .opacity(Self.ramp(t, 2.85, 2.95) * (1 - Self.ramp(t, 3.55, 3.75)))
                .shadow(color: .black.opacity(0.5), radius: 20, y: 12)
        }
        .opacity(out * Self.ramp(t, 0, 0.3))
    }
}

/// A saved thing, drawn with enough in it to be recognised: a page, a poster, a palette, a photo…
/// These stand in for a new user's library, which is still empty.
struct MiniCard: View {
    enum Kind { case site, poster, palette, photo, app, type, mono }
    let kind: Kind
    /// A real picture to show instead of the drawn face.
    var image: NSImage?
    var width: CGFloat = 170
    var height: CGFloat = 120

    private var u: CGFloat { width / 170 }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 15 * u, style: .continuous) }

    var body: some View {
        Group {
            if let image {
                Color(white: 0.1).overlay(Image(nsImage: image).resizable().interpolation(.high).scaledToFill())
            } else {
                face
            }
        }
            .frame(width: width, height: height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.35), Color.white.opacity(0.06)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: max(0.6, u)))
    }

    private func line(_ w: CGFloat, _ opacity: Double, height h: CGFloat = 5) -> some View {
        Capsule().fill(Color.white.opacity(opacity)).frame(width: w * u, height: h * u)
    }

    @ViewBuilder
    private var face: some View {
        switch kind {
        case .site:
            // a landing page: window dots, a hero block, a headline, a button
            ZStack(alignment: .topLeading) {
                Color(red: 0.06, green: 0.07, blue: 0.11)
                VStack(alignment: .leading, spacing: 7 * u) {
                    HStack(spacing: 3 * u) {
                        ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.white.opacity(0.25)).frame(width: 4 * u, height: 4 * u) }
                    }
                    RoundedRectangle(cornerRadius: 7 * u, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.18, green: 0.36, blue: 1.0), Color(red: 0.20, green: 0.85, blue: 0.98)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(height: 52 * u)
                        .overlay(alignment: .bottomLeading) {
                            Circle().fill(Color.white.opacity(0.35)).frame(width: 46 * u).blur(radius: 10 * u).offset(x: 20 * u, y: 16 * u)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 7 * u, style: .continuous))
                    line(92, 0.85, height: 6)
                    HStack(spacing: 6 * u) {
                        line(58, 0.3)
                        Capsule().fill(Color.white).frame(width: 30 * u, height: 9 * u)
                    }
                }
                .padding(11 * u)
            }
        case .poster:
            ZStack {
                LinearGradient(colors: [Color(red: 1.0, green: 0.45, blue: 0.20), Color(red: 0.96, green: 0.22, blue: 0.52)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Circle().fill(Color(red: 1.0, green: 0.85, blue: 0.3)).frame(width: 90 * u).blur(radius: 22 * u).offset(x: 46 * u, y: -34 * u)
                VStack(alignment: .leading, spacing: 4 * u) {
                    Text("Aa").font(.system(size: 46 * u, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                    line(70, 0.8)
                    line(44, 0.5)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(13 * u)
            }
        case .palette:
            ZStack {
                Color(red: 0.95, green: 0.94, blue: 0.91)
                HStack(spacing: 5 * u) {
                    ForEach([Color(red: 0.10, green: 0.12, blue: 0.16), Color(red: 0.93, green: 0.36, blue: 0.22),
                             Color(red: 0.98, green: 0.78, blue: 0.30), Color(red: 0.30, green: 0.62, blue: 0.52)], id: \.self) { color in
                        RoundedRectangle(cornerRadius: 8 * u, style: .continuous).fill(color)
                    }
                }
                .padding(12 * u)
            }
        case .photo:
            // dusk over hills
            ZStack {
                LinearGradient(colors: [Color(red: 0.05, green: 0.10, blue: 0.36), Color(red: 0.14, green: 0.42, blue: 0.92), Color(red: 0.55, green: 0.80, blue: 0.98)],
                               startPoint: .top, endPoint: .bottom)
                Circle().fill(Color.white.opacity(0.95)).frame(width: 22 * u).blur(radius: 1.5 * u).offset(x: 34 * u, y: -18 * u)
                Circle().fill(Color.white.opacity(0.5)).frame(width: 60 * u).blur(radius: 18 * u).offset(x: 34 * u, y: -18 * u)
                Hills(phase: 0.0).fill(Color(red: 0.07, green: 0.20, blue: 0.52)).offset(y: 18 * u)
                Hills(phase: 1.7).fill(Color(red: 0.03, green: 0.09, blue: 0.28)).offset(y: 34 * u)
            }
        case .app:
            ZStack {
                Color(white: 0.07)
                VStack(spacing: 9 * u) {
                    ForEach(0..<2, id: \.self) { row in
                        HStack(spacing: 9 * u) {
                            ForEach(0..<3, id: \.self) { column in
                                let colors: [[Color]] = [
                                    [Color(red: 0.99, green: 0.76, blue: 0.20), Color(red: 0.98, green: 0.50, blue: 0.16)],
                                    [Color(red: 0.36, green: 0.86, blue: 0.56), Color(red: 0.12, green: 0.62, blue: 0.48)],
                                    [Color(red: 0.98, green: 0.36, blue: 0.48), Color(red: 0.80, green: 0.16, blue: 0.42)],
                                    [Color(white: 0.92), Color(white: 0.70)],
                                    [Color(red: 0.72, green: 0.46, blue: 0.98), Color(red: 0.44, green: 0.26, blue: 0.90)],
                                    [Color(red: 0.99, green: 0.60, blue: 0.40), Color(red: 0.94, green: 0.32, blue: 0.30)],
                                ]
                                RoundedRectangle(cornerRadius: 9 * u, style: .continuous)
                                    .fill(LinearGradient(colors: colors[row * 3 + column], startPoint: .top, endPoint: .bottom))
                                    .frame(width: 36 * u, height: 36 * u)
                            }
                        }
                    }
                }
            }
        case .type:
            ZStack(alignment: .bottomLeading) {
                Color(red: 0.93, green: 0.91, blue: 0.86)
                VStack(alignment: .leading, spacing: -4 * u) {
                    Text("Less,").font(.system(size: 34 * u, weight: .heavy)).foregroundStyle(Color(white: 0.08))
                    Text("but better").font(.system(size: 22 * u, weight: .medium, design: .serif)).italic().foregroundStyle(Color(white: 0.08))
                }
                .padding(13 * u)
            }
        case .mono:
            // a dark interface screenshot
            ZStack(alignment: .topLeading) {
                Color(white: 0.11)
                HStack(alignment: .top, spacing: 8 * u) {
                    VStack(alignment: .leading, spacing: 6 * u) {
                        line(26, 0.5); line(20, 0.2); line(24, 0.2); line(18, 0.2)
                    }
                    VStack(alignment: .leading, spacing: 6 * u) {
                        RoundedRectangle(cornerRadius: 6 * u, style: .continuous).fill(Color.white.opacity(0.10)).frame(height: 40 * u)
                        HStack(spacing: 6 * u) {
                            RoundedRectangle(cornerRadius: 6 * u, style: .continuous).fill(Color.white.opacity(0.07)).frame(height: 34 * u)
                            RoundedRectangle(cornerRadius: 6 * u, style: .continuous).fill(Color.white.opacity(0.16)).frame(height: 34 * u)
                        }
                    }
                }
                .padding(12 * u)
            }
        }
    }
}

/// A line of soft hills across the bottom of a card.
private struct Hills: Shape {
    var phase: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        let steps = 24
        for step in 0...steps {
            let x = Double(step) / Double(steps)
            let y = 0.62 - 0.10 * sin(x * 5.2 + phase) - 0.05 * sin(x * 11.0 + phase * 2.3)
            path.addLine(to: CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Some other app's window, seen in passing.
private struct AppWindow: View {
    let variant: Int

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.white.opacity(0.22)).frame(width: 9, height: 9) }
                Spacer()
                Capsule().fill(Color.white.opacity(0.10)).frame(width: 120, height: 14)
                Spacer()
            }
            if variant == 0 {
                // a browser on a page
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.45, green: 0.30, blue: 0.95), Color(red: 0.95, green: 0.40, blue: 0.60)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(height: 96)
                Capsule().fill(Color.white.opacity(0.5)).frame(width: 190, height: 9)
                Capsule().fill(Color.white.opacity(0.2)).frame(width: 130, height: 7)
            } else {
                // a design tool with a canvas
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(0..<5, id: \.self) { index in Capsule().fill(Color.white.opacity(index == 1 ? 0.45 : 0.16)).frame(width: 54, height: 7) }
                    }
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.07))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(LinearGradient(colors: [Color(red: 0.20, green: 0.80, blue: 0.70), Color(red: 0.15, green: 0.45, blue: 0.95)],
                                                     startPoint: .top, endPoint: .bottom))
                                .frame(width: 84, height: 84))
                }
                .frame(height: 136)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(shape.fill(LinearGradient(colors: [Color(white: 0.16), Color(white: 0.08)], startPoint: .top, endPoint: .bottom)))
        .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.28), Color.white.opacity(0.04)], startPoint: .top, endPoint: .bottom)))
        .shadow(color: .black.opacity(0.6), radius: 30, y: 20)
    }
}

/// The pictures the introduction's cards show. A new library is empty, so they come with the app:
/// any images in the bundle's `IntroImages` folder. If there are none, the ones already saved in
/// this library are used; and if there are none of those either, the cards are drawn.
enum IntroPictures {
    struct Picture {
        let image: NSImage
        /// Colour names found in it, for the search scene.
        let colours: [String]
    }

    @MainActor
    static func load() -> [Picture] {
        let bundled = (Bundle.main.urls(forResourcesWithExtension: nil, subdirectory: "IntroImages") ?? [])
            .filter { ["jpg", "jpeg", "png", "webp", "heic"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let fromBundle = bundled.compactMap { url -> Picture? in
            guard let image = NSImage(contentsOf: url) else { return nil }
            return Picture(image: image, colours: Keywords.parse(ColorNames.dominant(in: url)))
        }
        if fromBundle.count >= 5 { return fromBundle }
        // What is already here: images first, the newest first.
        let saved = LibraryStore.shared.search("", limit: 60)
            .sorted { ($0.kind == .image ? 0 : 1) < ($1.kind == .image ? 0 : 1) }
            .compactMap { item -> Picture? in
                guard let image = ThumbCache.shared.image(named: item.thumbName) else { return nil }
                return Picture(image: image, colours: Keywords.parse(item.colors))
            }
        return saved.count >= 5 ? Array(saved.prefix(21)) : []
    }
}
