import CoreGraphics
import ImageIO
import SwiftUI

/// Names the colours that stand out in an image, so "kırmızı" finds red things nobody tagged as red.
enum ColorNames {
    /// Turkish name, extra search words (English + common synonyms), swatch.
    static let palette: [(name: String, aliases: String, swatch: Color)] = [
        ("kırmızı", "red kizil", Color(red: 0.90, green: 0.16, blue: 0.16)),
        ("turuncu", "orange", Color(red: 0.98, green: 0.55, blue: 0.10)),
        ("sarı", "yellow", Color(red: 0.98, green: 0.84, blue: 0.15)),
        ("yeşil", "green", Color(red: 0.20, green: 0.72, blue: 0.35)),
        ("turkuaz", "teal turquoise cyan camgobegi", Color(red: 0.10, green: 0.75, blue: 0.75)),
        ("mavi", "blue", Color(red: 0.16, green: 0.45, blue: 0.95)),
        ("lacivert", "navy koyu mavi", Color(red: 0.08, green: 0.16, blue: 0.45)),
        ("mor", "purple violet eflatun", Color(red: 0.55, green: 0.27, blue: 0.85)),
        ("pembe", "pink magenta", Color(red: 0.96, green: 0.35, blue: 0.65)),
        ("kahverengi", "brown", Color(red: 0.48, green: 0.31, blue: 0.18)),
        ("siyah", "black koyu dark", Color(white: 0.05)),
        ("beyaz", "white acik light", Color(white: 0.97)),
        ("gri", "gray grey", Color(white: 0.5)),
    ]

    static func swatch(_ name: String) -> Color? { palette.first { $0.name == name }?.swatch }

    /// Everything a colour list should be findable by, for the search index.
    static func searchWords(_ colors: String) -> String {
        Keywords.parse(colors)
            .compactMap { name in palette.first { $0.name == name }.map { "\($0.name) \($0.aliases)" } }
            .joined(separator: " ")
    }

    /// The colours of what is in the picture, most present first, then the background.
    /// A flat background (a white page behind an illustration) is left out of the measure,
    /// so small coloured shapes on it still count.
    static func dominant(in url: URL) -> String {
        let side = 64
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 128,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let _ = Optional(context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))),
              let data = context.data
        else { return "" }

        let pixels = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        var counts: [String: Int] = [:]
        var edge: [String: Int] = [:]
        var total = 0, edgeTotal = 0
        for y in 0..<side {
            for x in 0..<side {
                let i = y * side + x
                let alpha = Double(pixels[i * 4 + 3]) / 255
                guard alpha > 0.5 else { continue }
                let r = Double(pixels[i * 4]) / 255 / alpha
                let g = Double(pixels[i * 4 + 1]) / 255 / alpha
                let b = Double(pixels[i * 4 + 2]) / 255 / alpha
                let name = name(r: r, g: g, b: b)
                counts[name, default: 0] += 1
                total += 1
                if x < 2 || y < 2 || x >= side - 2 || y >= side - 2 {
                    edge[name, default: 0] += 1
                    edgeTotal += 1
                }
            }
        }
        guard total > 0 else { return "" }

        // One colour running around most of the border and filling a good part of the image is the background.
        var background: String?
        if let top = edge.max(by: { $0.value < $1.value }),
           Double(top.value) >= Double(edgeTotal) * 0.7,
           Double(counts[top.key] ?? 0) >= Double(total) * 0.35 {
            background = top.key
        }
        let subject = total - (background.flatMap { counts[$0] } ?? 0)
        // Almost nothing but background: that colour is all there is to say.
        guard Double(subject) >= Double(total) * 0.03 else { return background ?? "" }

        // Grey is mostly soft edges and shadows; it has to carry the picture to count.
        // On a flat background a black or white shape is drawn on purpose; in a photo it is usually shadow or glare.
        let flat = background != nil
        let floor: [String: Double] = ["gri": 0.30, "siyah": flat ? 0.05 : 0.15, "beyaz": flat ? 0.08 : 0.15]
        var names = counts
            .filter { $0.key != background }
            .map { (name: $0.key, share: Double($0.value) / Double(subject), pixels: $0.value) }
            .filter { $0.share >= (floor[$0.name] ?? 0.05) && $0.pixels >= 24 }
            .sorted { $0.share > $1.share }
            .prefix(7)
            .map(\.name)
        if let background { names.append(background) }
        return names.joined(separator: ", ")
    }

    static func name(r: Double, g: Double, b: Double) -> String {
        let maxC = max(r, g, b), minC = min(r, g, b), delta = maxC - minC
        let value = maxC
        let saturation = maxC == 0 ? 0 : delta / maxC
        if value < 0.16 { return "siyah" }
        if saturation < 0.16 { return value > 0.86 ? "beyaz" : value < 0.3 ? "siyah" : "gri" }

        var hue: Double
        if maxC == r { hue = (g - b) / delta }
        else if maxC == g { hue = 2 + (b - r) / delta }
        else { hue = 4 + (r - g) / delta }
        hue = (hue * 60).truncatingRemainder(dividingBy: 360)
        if hue < 0 { hue += 360 }

        switch hue {
        case ..<14, 345...: return "kırmızı"
        case ..<42: return value < 0.62 ? "kahverengi" : "turuncu"
        case ..<68: return value < 0.45 ? "kahverengi" : "sarı"
        case ..<165: return "yeşil"
        case ..<195: return "turkuaz"
        case ..<255: return value < 0.45 ? "lacivert" : "mavi"
        case ..<292: return "mor"
        default: return "pembe"
        }
    }
}
