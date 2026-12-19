import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Wraps the floating bar and takes anything dragged onto it, including things SwiftUI's
/// own drop handling misses: the screenshot thumbnail and images dragged out of browsers
/// arrive as *promised* files, which only exist once we ask for them.
final class DropCatcher: NSView {
    var onHover: (Bool) -> Void = { _ in }
    var onCapture: (Capture) -> Void = { _ in }

    private let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(
            NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
                + [.fileURL, .URL, .png, .tiff, .string])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Clicks and typing belong to the bar underneath; only drags stop here.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onHover(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { onHover(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { onHover(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onHover(false)
        let board = sender.draggingPasteboard

        // Real files (Finder, desktop).
        if let urls = board.readObjects(forClasses: [NSURL.self],
                                        options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            onCapture(.files(urls))
            return true
        }

        // Promised files (screenshot thumbnail, Photos, browsers): have them written out, then take them.
        if let receivers = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver],
           !receivers.isEmpty {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("markx-drops/\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let deliver = onCapture
            for receiver in receivers {
                receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: promiseQueue) { url, error in
                    guard error == nil else { return }
                    DispatchQueue.main.async { deliver(.files([url])) }
                }
            }
            return true
        }

        // Bare image data.
        if let image = NSImage(pasteboard: board), let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            onCapture(.image(png))
            return true
        }

        if let url = (board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first {
            onCapture(.url(url))
            return true
        }

        if let text = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            onCapture(TextFold.detectURL(text).map { .url($0) } ?? .text(String(text.prefix(2000))))
            return true
        }
        return false
    }
}

/// Makes the whole window this is placed in accept drops, through a `DropCatcher` laid over its content.
struct WindowDrop: NSViewRepresentable {
    var onHover: (Bool) -> Void = { _ in }
    var onCapture: (Capture) -> Void

    final class Anchor: NSView {
        let catcher = DropCatcher(frame: .zero)

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            catcher.removeFromSuperview()
            // Beside the SwiftUI content rather than inside it: SwiftUI's hosting view
            // decides for itself who gets a drag among its own subviews.
            guard let content = window?.contentView, let frame = content.superview else { return }
            catcher.frame = content.frame
            catcher.autoresizingMask = [.width, .height]
            frame.addSubview(catcher, positioned: .above, relativeTo: content)
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.catcher.onHover = onHover
        view.catcher.onCapture = onCapture
    }
}
