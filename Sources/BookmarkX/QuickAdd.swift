import AppKit
import SwiftUI

extension Capture {
    /// What's worth saving from the clipboard right now, if anything.
    static func fromPasteboard(_ pb: NSPasteboard = .general) -> Capture? {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            return .files(urls)
        }
        if let png = pb.data(forType: .png) { return .image(png) }
        if let tiff = pb.data(forType: .tiff),
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            return .image(png)
        }
        if let string = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty {
            if let url = TextFold.detectURL(string) { return .url(url) }
            // Copied text becomes a note. Longer than a long article, it is almost never meant as one.
            if string.count <= Capture.noteLimit { return .text(string) }
        }
        return nil
    }
}
