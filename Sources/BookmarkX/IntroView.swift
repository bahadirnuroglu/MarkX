import AppKit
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
    @State private var forward = true
    @State private var began = Date()
    @State private var keyMonitor: Any?

    /// Debug: `--intro-step <n>` starts on that screen, `--intro-at <seconds>` holds its loop on one moment.
    private static let debugStep: Int? = value(after: "--intro-step").flatMap { Int($0) }
    private static let debugHold: Double? = value(after: "--intro-at").flatMap { Double($0) }
    private static func value(after flag: String) -> String? {
        let args = CommandLine.arguments
        return args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
    }

    private struct Page {
        let title: String
        let line: String
    }

    private var pages: [Page] {
        [
            Page(title: "Gördüğünü kaydet.", line: "Link, görsel, ekran görüntüsü. Bırak ya da yapıştır, bir kelime yaz."),
            Page(title: "Bir kelimeyle bul.", line: "Yazdığın kelimeyle, rengiyle ya da görseldeki yazıyla."),
            Page(title: "Her yerden.", line: "Hangi uygulamada olursan ol, \(shortcuts.display(.bar)) çubuğu açar."),
        ]
    }

    var body: some View {
        GeometryReader { geo in
            let fit = min(1, min(geo.size.width / 980, geo.size.height / 700))
            ZStack {
                Color.black
                // The film ends on black; this is the same dark, with the faintest lift in the middle.
                RadialGradient(colors: [Color(white: 0.105), .black], center: .center,
                               startRadius: 0, endRadius: max(geo.size.width, geo.size.height) * 0.62)

                VStack(spacing: 0) {
                    HStack {
                        Wordmark().frame(height: 13).opacity(0.55)
                        Spacer()
                        Button("Geç", action: onFinish)
                            .buttonStyle(.plain)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.5))
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .contentShape(Rectangle())
                            .help("Tanıtımı geç (esc)")
                    }
                    .padding(.horizontal, 30)
                    .padding(.top, 34)

                    Spacer(minLength: 16)

                    // One screen at a time: the words, then the thing itself.
                    VStack(spacing: 0) {
                        Text(pages[step].title)
                            .font(.system(size: 52 * fit, weight: .semibold))
                            .kerning(-1.4)
                            .foregroundStyle(.white)
                        Text(pages[step].line)
                            .font(.system(size: 17 * fit))
                            .foregroundStyle(.white.opacity(0.55))
                            .multilineTextAlignment(.center)
                            .padding(.top, 14 * fit)
                        TimelineView(.animation(paused: Self.debugHold != nil)) { context in
                            let t = Self.debugHold ?? context.date.timeIntervalSince(began)
                            demo(step, t)
                                .frame(width: 640, height: 290)
                                .scaleEffect(fit)
                                .frame(width: 640 * fit, height: 290 * fit)
                        }
                        .padding(.top, 34 * fit)
                    }
                    .id(step)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(x: forward ? 36 : -36)),
                        removal: .opacity.combined(with: .offset(x: forward ? -36 : 36))))

                    Spacer(minLength: 16)

                    VStack(spacing: 22) {
                        HStack(spacing: 7) {
                            ForEach(pages.indices, id: \.self) { index in
                                Capsule()
                                    .fill(Color.white.opacity(index == step ? 0.95 : 0.25))
                                    .frame(width: index == step ? 22 : 6, height: 6)
                                    .contentShape(Rectangle().inset(by: -8))
                                    .onTapGesture { go(to: index) }
                            }
                        }
                        Button(action: next) {
                            HStack(spacing: 8) {
                                Text(step == pages.count - 1 ? "Başla" : "Devam")
                                    .font(.system(size: 15, weight: .semibold))
                                Text("↵").font(.system(size: 13, weight: .semibold)).opacity(0.4)
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 30)
                            .frame(height: 46)
                            .background(Capsule().fill(Color.white))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.pressable)
                        .hoverLift(scale: 1.03)
                        // Said once, quietly, on the way out.
                        Text("Hepsi bu Mac'te kalır. Bulut yok, hesap yok.")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(step == pages.count - 1 ? 0.4 : 0))
                    }
                    .padding(.bottom, 34)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .animation(.spring(response: 0.5, dampingFraction: 0.86), value: step)
        }
        .ignoresSafeArea()
        .onAppear {
            step = min(pages.count - 1, max(0, Self.debugStep ?? 0))
            began = Date()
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
        }
    }

    private func next() {
        if step >= pages.count - 1 { onFinish() } else { go(to: step + 1) }
    }

    private func go(to index: Int) {
        guard pages.indices.contains(index), index != step else { return }
        forward = index > step
        began = Date()
        step = index
    }

    // MARK: Timing

    /// 0 → 1 between `a` and `b`, eased.
    private static func ramp(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let x = min(1, max(0, (t - a) / (b - a)))
        return x * x * (3 - 2 * x)
    }

    /// 1 between `from` and `to`, fading in and out.
    private static func window(_ t: Double, _ from: Double, _ to: Double, fade: Double = 0.3) -> Double {
        ramp(t, from, from + fade) * (1 - ramp(t, to - fade, to))
    }

    /// Overshoots a little and settles: for things that land.
    private static func pop(_ t: Double, _ a: Double, _ duration: Double = 0.5) -> Double {
        let x = min(1, max(0, (t - a) / duration))
        let c1 = 1.70158, c3 = c1 + 1
        return 1 + c3 * pow(x - 1, 3) + c1 * pow(x - 1, 2)
    }

    private static func typed(_ text: String, _ t: Double, from: Double, to: Double) -> String {
        let shown = Int((Double(text.count) * min(1, max(0, (t - from) / (to - from)))).rounded(.down))
        return String(text.prefix(shown))
    }

    // MARK: Demos

    @ViewBuilder
    private func demo(_ step: Int, _ time: Double) -> some View {
        switch step {
        case 0: save(time.truncatingRemainder(dividingBy: 5.4))
        case 1: find(time.truncatingRemainder(dividingBy: 6.0))
        default: anywhere(time.truncatingRemainder(dividingBy: 5.2))
        }
    }

    /// The bar every demo is built around: the app's own, in miniature.
    private func bar(symbol: String, text: String, placeholder: String, caret: Bool, lit: Double = 0,
                     @ViewBuilder leading: () -> some View = { EmptyView() },
                     @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(.white.opacity(0.6)).frame(width: 22)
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
        .padding(.horizontal, 20)
        .frame(width: 520, height: 60)
        .background(shape.fill(Color(white: 0.11)))
        .overlay(shape.strokeBorder(Color.white.opacity(0.12 + 0.6 * lit), lineWidth: 1 + lit))
        .shadow(color: .black.opacity(0.6), radius: 30, y: 16)
    }

    /// A saved thing: a card with a picture in it, as far as the eye needs.
    private func card(_ colors: [Color], symbol: String = "photo", width: CGFloat = 170, height: CGFloat = 120) -> some View {
        let shape = RoundedRectangle(cornerRadius: width * 0.11, style: .continuous)
        return shape
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(Image(systemName: symbol).font(.system(size: width * 0.17, weight: .medium)).foregroundStyle(.white.opacity(0.85)))
            .overlay(shape.strokeBorder(Color.white.opacity(0.18)))
            .frame(width: width, height: height)
    }

    private func keycap(_ glyph: String, size: CGFloat = 26, pressed: Double = 0) -> some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
        return Text(glyph)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white.opacity(0.75 + 0.25 * pressed))
            .frame(width: size, height: size)
            .background(shape.fill(Color.white.opacity(0.10 + 0.22 * pressed)))
            .overlay(shape.strokeBorder(Color.white.opacity(0.16 + 0.4 * pressed)))
            .scaleEffect(1 - 0.08 * pressed)
    }

    /// 1. Something is dropped into the bar, a word is typed, Return: saved.
    private func save(_ t: Double) -> some View {
        let drop = Self.ramp(t, 0.5, 1.45)
        let landed = Self.ramp(t, 1.35, 1.6)
        let words = Self.typed("landing, ilham", t, from: 1.9, to: 3.0)
        let enter = Self.window(t, 3.25, 3.75, fade: 0.14)
        let saved = Self.ramp(t, 3.6, 3.85)
        let out = 1 - Self.ramp(t, 4.9, 5.3)
        return ZStack {
            bar(symbol: saved > 0.5 ? "checkmark.circle.fill" : "tag",
                text: saved > 0.5 ? "Kaydedildi" : words,
                placeholder: landed > 0.5 ? "Hangi kelimeyle ararsın?" : "Link yapıştır, görsel bırak",
                caret: landed > 0.5 && saved < 0.5 && Int(t * 2.2) % 2 == 0,
                lit: Self.window(t, 3.5, 4.1, fade: 0.2),
                leading: {
                    // What was dropped waits here, small, until it is saved.
                    card([Color(red: 0.36, green: 0.42, blue: 0.98), Color(red: 0.72, green: 0.38, blue: 0.95)], width: 40, height: 28)
                        .opacity(landed * (1 - saved))
                        .scaleEffect(0.6 + 0.4 * landed)
                        .frame(width: landed * (1 - saved) > 0.01 ? 40 : 0)
                },
                trailing: { keycap("↵", pressed: enter).opacity(Self.ramp(t, 2.9, 3.2) * (1 - saved)) })
                .offset(y: 92)
            // The thing itself, coming in from above and settling into the bar.
            card([Color(red: 0.36, green: 0.42, blue: 0.98), Color(red: 0.72, green: 0.38, blue: 0.95)])
                .rotationEffect(.degrees(7 * (1 - drop)))
                .scaleEffect(1 - 0.76 * drop)
                .offset(x: 120 - 310 * drop, y: -70 + 162 * drop * drop)
                .opacity(Self.ramp(t, 0.15, 0.5) * (1 - Self.ramp(t, 1.3, 1.5)))
                .shadow(color: .black.opacity(0.5), radius: 24, y: 14)
        }
        .opacity(out * Self.ramp(t, 0, 0.3))
    }

    /// 2. A word is typed and the library answers: what matches stays, the rest steps back.
    private func find(_ t: Double) -> some View {
        let query = Self.typed("mavi", t, from: 1.0, to: 1.7)
        let found = Self.ramp(t, 1.75, 2.25)
        let out = 1 - Self.ramp(t, 5.4, 5.85)
        let things: [(colors: [Color], symbol: String, match: Bool)] = [
            ([Color(red: 0.98, green: 0.55, blue: 0.22), Color(red: 0.95, green: 0.30, blue: 0.35)], "photo", false),
            ([Color(red: 0.20, green: 0.48, blue: 0.98), Color(red: 0.16, green: 0.75, blue: 0.92)], "link", true),
            ([Color(white: 0.32), Color(white: 0.16)], "doc.text", false),
            ([Color(red: 0.14, green: 0.30, blue: 0.82), Color(red: 0.42, green: 0.36, blue: 0.95)], "photo", true),
            ([Color(red: 0.96, green: 0.42, blue: 0.68), Color(red: 0.98, green: 0.72, blue: 0.40)], "photo", false),
        ]
        return ZStack {
            HStack(spacing: 14) {
                ForEach(things.indices, id: \.self) { index in
                    let thing = things[index]
                    let arrive = Self.pop(t, 0.12 + Double(index) * 0.07)
                    card(thing.colors, symbol: thing.symbol, width: 112, height: 82)
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(thing.match ? 0.9 * found : 0), lineWidth: 2))
                        .scaleEffect(arrive * (thing.match ? 1 + 0.07 * found : 1 - 0.07 * found))
                        .offset(y: thing.match ? -10 * found : 0)
                        .opacity((thing.match ? 1 : 1 - 0.84 * found) * min(1, arrive))
                        .saturation(thing.match ? 1 : 1 - 0.7 * found)
                }
            }
            .offset(y: -44)
            bar(symbol: "magnifyingglass", text: query, placeholder: "Ara",
                caret: t > 0.7 && t < 5.2 && Int(t * 2.2) % 2 == 0,
                trailing: {
                    Text("2 sonuç").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.5)).opacity(found)
                })
                .offset(y: 92)
        }
        .opacity(out * Self.ramp(t, 0, 0.3))
    }

    /// 3. The shortcut is pressed, wherever you are, and the bar is there.
    private func anywhere(_ t: Double) -> some View {
        let glyphs = shortcuts.display(.bar).map(String.init)
        let rise = Self.ramp(t, 1.5, 2.0)
        let out = 1 - Self.ramp(t, 4.6, 5.05)
        return ZStack {
            HStack(spacing: 14) {
                ForEach(glyphs.indices, id: \.self) { index in
                    let at = 0.6 + Double(index) * 0.2
                    // Each key goes down in turn and they are let go together.
                    keycap(glyphs[index], size: 84, pressed: Self.ramp(t, at, at + 0.12) * (1 - Self.ramp(t, 1.55, 1.8)))
                        .shadow(color: .black.opacity(0.5), radius: 18, y: 10)
                }
            }
            .offset(y: -42 - 8 * rise)
            bar(symbol: "plus", text: "", placeholder: "Link yapıştır, görsel bırak ya da not yaz",
                caret: rise > 0.9 && Int(t * 2.2) % 2 == 0)
                .scaleEffect(0.94 + 0.06 * rise)
                .offset(y: 92 + 30 * (1 - rise))
                .opacity(rise)
        }
        .opacity(out * Self.ramp(t, 0, 0.3))
    }
}
