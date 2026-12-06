import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import HoldVCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Native AppKit click + drag-out bridge for HoldV rows inside a non-activating NSPanel.
/// Solves SwiftUI `Button` swallowing `mouseDragged` and delivers universal drag payloads
/// (Finder/Desktop files, WeChat/Chrome/Figma images, links, RTF, and plain text) with a crisp drag ghost.
final class RowClickAndDragNSView: NSView, NSDraggingSource {
    var item: ClipboardItem?
    var displayTitle: String = ""
    var blobs: BlobStorage?

    var onPressedChanged: ((Bool) -> Void)?
    var onClick: ((_ isOptionHeld: Bool) -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragFinished: ((_ succeeded: Bool) -> Void)?

    private var mouseDownEvent: NSEvent?
    private var didBeginDrag = false

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Pass right-click & Ctrl+click straight through to SwiftUI's .contextMenu
        if let event = NSApp.currentEvent {
            if event.type == .rightMouseDown || event.type == .rightMouseUp
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
                return nil
            }
        }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        // Control+Click opens SwiftUI's contextMenu cleanly
        if event.modifierFlags.contains(.control) {
            super.mouseDown(with: event)
            return
        }
        mouseDownEvent = event
        didBeginDrag = false
        onPressedChanged?(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let downEvent = mouseDownEvent, !didBeginDrag, let item, let blobs else {
            return
        }
        let start = downEvent.locationInWindow
        let now = event.locationInWindow
        guard hypot(now.x - start.x, now.y - start.y) >= 5.0 else {
            return
        }

        didBeginDrag = true
        mouseDownEvent = nil
        onPressedChanged?(false)

        let draggingItems = Self.makeDraggingItems(
            for: item,
            displayTitle: displayTitle,
            blobs: blobs,
            anchorInView: convert(downEvent.locationInWindow, from: nil)
        )
        guard !draggingItems.isEmpty else { return }

        onDragBegan?()
        let session = beginDraggingSession(with: draggingItems, event: downEvent, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func mouseUp(with event: NSEvent) {
        let wasTrackingClick = (mouseDownEvent != nil) && !didBeginDrag
        mouseDownEvent = nil
        didBeginDrag = false
        onPressedChanged?(false)

        guard wasTrackingClick else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        if bounds.contains(localPoint) {
            let isOption = event.modifierFlags.contains(.option)
            onClick?(isOption)
        }
    }

    // MARK: - NSDraggingSource

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        // Always .copy (never .move) so dragging files or cached images never moves originals out of place
        [.copy, .link, .generic]
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        onDragFinished?(!operation.isEmpty)
    }

    // MARK: - Dragging Item & Ghost Builders

    private static func makeDraggingItems(
        for item: ClipboardItem,
        displayTitle: String,
        blobs: BlobStorage,
        anchorInView: NSPoint
    ) -> [NSDraggingItem] {
        switch item.kind {
        case .file:
            let existingURLs = item.filePaths
                .filter { FileManager.default.fileExists(atPath: $0) }
                .map { URL(fileURLWithPath: $0) }

            if !existingURLs.isEmpty {
                return existingURLs.enumerated().map { idx, fileURL in
                    let dragItem = NSDraggingItem(pasteboardWriter: fileURL as NSURL)
                    let ghost = makeGhostImage(
                        for: item,
                        title: existingURLs.count == 1 ? fileURL.lastPathComponent : "\(fileURL.lastPathComponent)",
                        blobs: blobs,
                        filePreviewPath: fileURL.path
                    )
                    let origin = NSPoint(
                        x: anchorInView.x - ghost.size.width * 0.35 + CGFloat(idx * 4),
                        y: anchorInView.y - ghost.size.height * 0.5 - CGFloat(idx * 4)
                    )
                    dragItem.setDraggingFrame(NSRect(origin: origin, size: ghost.size), contents: ghost)
                    return dragItem
                }
            }
            return [makeTextDraggingItem(text: item.plainText, title: displayTitle, item: item, blobs: blobs, anchor: anchorInView)]

        case .image:
            guard let key = item.imageBlobKey,
                  let pngData = blobs.loadData(forKey: key) else {
                return []
            }
            let pbItem = NSPasteboardItem()
            if let tempFileURL = writeFriendlyTempPNG(data: pngData) {
                pbItem.setString(tempFileURL.absoluteString, forType: .fileURL)
            }
            pbItem.setData(pngData, forType: .png)
            if let nsImg = NSImage(data: pngData), let tiff = nsImg.tiffRepresentation {
                pbItem.setData(tiff, forType: .tiff)
            }

            let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
            let ghost = makeGhostImage(for: item, title: displayTitle, blobs: blobs, filePreviewPath: nil)
            let origin = NSPoint(
                x: anchorInView.x - ghost.size.width * 0.5,
                y: anchorInView.y - ghost.size.height * 0.5
            )
            dragItem.setDraggingFrame(NSRect(origin: origin, size: ghost.size), contents: ghost)
            return [dragItem]

        case .link:
            let pbItem = NSPasteboardItem()
            if let url = item.parsedURL {
                pbItem.setString(url.absoluteString, forType: .URL)
            }
            pbItem.setString(item.plainText, forType: .string)
            let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
            let ghost = makeGhostImage(for: item, title: displayTitle, blobs: blobs, filePreviewPath: nil)
            let origin = NSPoint(x: anchorInView.x - ghost.size.width * 0.35, y: anchorInView.y - ghost.size.height * 0.5)
            dragItem.setDraggingFrame(NSRect(origin: origin, size: ghost.size), contents: ghost)
            return [dragItem]

        case .richText:
            let pbItem = NSPasteboardItem()
            if let rtfKey = item.rtfBlobKey, let rtfData = blobs.loadData(forKey: rtfKey) {
                pbItem.setData(rtfData, forType: .rtf)
            }
            pbItem.setString(item.plainText, forType: .string)
            let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
            let ghost = makeGhostImage(for: item, title: displayTitle, blobs: blobs, filePreviewPath: nil)
            let origin = NSPoint(x: anchorInView.x - ghost.size.width * 0.35, y: anchorInView.y - ghost.size.height * 0.5)
            dragItem.setDraggingFrame(NSRect(origin: origin, size: ghost.size), contents: ghost)
            return [dragItem]

        case .text, .code, .color:
            return [makeTextDraggingItem(text: item.plainText, title: displayTitle, item: item, blobs: blobs, anchor: anchorInView)]
        }
    }

    private static func makeTextDraggingItem(
        text: String,
        title: String,
        item: ClipboardItem,
        blobs: BlobStorage,
        anchor: NSPoint
    ) -> NSDraggingItem {
        let pbItem = NSPasteboardItem()
        pbItem.setString(text, forType: .string)
        let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
        let ghost = makeGhostImage(for: item, title: title, blobs: blobs, filePreviewPath: nil)
        let origin = NSPoint(x: anchor.x - ghost.size.width * 0.35, y: anchor.y - ghost.size.height * 0.5)
        dragItem.setDraggingFrame(NSRect(origin: origin, size: ghost.size), contents: ghost)
        return dragItem
    }

    private static func writeFriendlyTempPNG(data: Data) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HoldV-Drag", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let dest = dir.appendingPathComponent("HoldV-\(df.string(from: Date())).png")
        do {
            try data.write(to: dest, options: .atomic)
            return dest
        } catch {
            return nil
        }
    }

    /// Renders a clean macOS-style floating thumbnail or frosted pill ghost under the dragged cursor.
    private static func makeGhostImage(
        for item: ClipboardItem,
        title: String,
        blobs: BlobStorage,
        filePreviewPath: String?
    ) -> NSImage {
        // 1. Crisp thumbnail ghost for images / image files
        if item.kind == .image,
           let img = AssetCache.shared.cachedBlobImage(forKey: item.thumbnailBlobKey ?? item.imageBlobKey, maxPixels: 160)
               ?? (item.imageBlobKey.flatMap { blobs.loadData(forKey: $0) }.flatMap { NSImage(data: $0) }) {
            return roundedThumbnailGhost(image: img, maxSize: NSSize(width: 96, height: 68))
        }
        if let path = filePreviewPath,
           let thumb = FilePreviewService.shared.cachedListThumbnail(forPath: path) {
            return roundedThumbnailGhost(image: thumb, maxSize: NSSize(width: 96, height: 68))
        }

        // 2. Clean translucent pill ghost for text / code / links / files
        let size = NSSize(width: 210, height: 36)
        let icon: NSImage? = if let path = filePreviewPath {
            AssetCache.shared.fileIcon(forPath: path)
        } else {
            AssetCache.shared.appIcon(forBundleID: item.sourceAppBundleID)
        }

        let ghost = NSImage(size: size, flipped: false) { rect in
            let pill = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 11, yRadius: 11)
            NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
            pill.fill()
            NSColor.separatorColor.withAlphaComponent(0.35).setStroke()
            pill.lineWidth = 0.75
            pill.stroke()

            var textX: CGFloat = 11
            if let icon {
                icon.draw(in: NSRect(x: 9, y: 8, width: 20, height: 20))
                textX = 35
            }

            let clipped = title.count > 24 ? String(title.prefix(24)) + "…" : title
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.labelColor
            ]
            let str = NSAttributedString(string: clipped, attributes: attrs)
            let strSize = str.size()
            let textRect = NSRect(
                x: textX,
                y: (rect.height - strSize.height) / 2,
                width: rect.width - textX - 10,
                height: strSize.height
            )
            str.draw(in: textRect)
            return true
        }
        return ghost
    }

    private static func roundedThumbnailGhost(image: NSImage, maxSize: NSSize) -> NSImage {
        let aspect = max(image.size.width, 1) / max(image.size.height, 1)
        let target: NSSize
        if aspect >= maxSize.width / maxSize.height {
            target = NSSize(width: maxSize.width, height: max(28, maxSize.width / aspect))
        } else {
            target = NSSize(width: max(28, maxSize.height * aspect), height: maxSize.height)
        }
        return NSImage(size: target, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
            path.addClip()
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.94)
            NSColor.white.withAlphaComponent(0.32).setStroke()
            path.lineWidth = 1
            path.stroke()
            return true
        }
    }
}

struct RowClickAndDragOverlay: NSViewRepresentable {
    let item: ClipboardItem
    let displayTitle: String
    let blobs: BlobStorage
    let onPressedChanged: (Bool) -> Void
    let onClick: (Bool) -> Void
    let onDragBegan: () -> Void
    let onDragFinished: (Bool) -> Void

    func makeNSView(context: Context) -> RowClickAndDragNSView {
        let view = RowClickAndDragNSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: RowClickAndDragNSView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: RowClickAndDragNSView) {
        view.item = item
        view.displayTitle = displayTitle
        view.blobs = blobs
        view.onPressedChanged = onPressedChanged
        view.onClick = onClick
        view.onDragBegan = onDragBegan
        view.onDragFinished = onDragFinished
    }
}

/// Zero-dependency native CoreImage QR Code generator with pixel-sharp nearest-neighbor rendering & cache.
final class QRCodeGenerator {
    static let shared = QRCodeGenerator()

    private let context = CIContext(options: [.useSoftwareRenderer: false])
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 40
    }

    func qrImage(for text: String, dimension: CGFloat = 188) -> NSImage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 1400 else { return nil }

        let key = "\(trimmed.hashValue)-\(Int(dimension))" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(trimmed.utf8)
        filter.correctionLevel = "M"

        guard let output = filter.outputImage else { return nil }
        let scale = max(1, floor(dimension / max(output.extent.width, 1)))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: dimension, height: dimension))
        cache.setObject(nsImage, forKey: key)
        return nsImage
    }
}

/// Coordinates active VisionKit Live Text selection inside Quick Peek with Cmd+C and the 1-click Copy button.
@Observable
final class LiveTextSelectionBridge {
    static let shared = LiveTextSelectionBridge()

    private(set) var activeItemID: UUID?
    private(set) var selectedText: String = ""

    private init() {}

    func update(itemID: UUID, selectedText: String) {
        let trimmed = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.activeItemID = trimmed.isEmpty ? nil : itemID
        self.selectedText = trimmed
    }

    func clear(for itemID: UUID? = nil) {
        if let itemID, activeItemID != itemID { return }
        activeItemID = nil
        selectedText = ""
    }
}
