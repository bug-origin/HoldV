import AppKit
import ApplicationServices
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import HoldVCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Outcome payload reported when a row drag session completes.
struct RowDragCompletion {
    let item: ClipboardItem
    let isVisualTextDrag: Bool
    let succeededNatively: Bool
    let dropScreenPoint: NSPoint
    let optionHeld: Bool
}

/// Borderless, click-through floating drag ghost window for text-like items.
/// Visually identical to native macOS drag-and-drop, while bypassing CoreDrag's unreliable
/// text-drop rejection so releasing over any `<input>` directly focuses & inserts the text.
final class TextDragGhostController {
    static let shared = TextDragGhostController()

    private var panel: NSPanel?
    private var imageView: NSImageView?
    private var ghostSize: NSSize = .zero
    private var generation: Int = 0
    private var activeCancelHandler: (() -> Void)?

    private init() {}

    var isActive: Bool {
        panel?.isVisible == true
    }

    func begin(image: NSImage, at cursorPoint: NSPoint, onCancel: @escaping () -> Void) {
        generation &+= 1
        activeCancelHandler = onCancel
        ghostSize = image.size

        let p: NSPanel
        let iv: NSImageView
        if let existing = panel, let existingIV = imageView {
            p = existing
            iv = existingIV
        } else {
            let win = NSPanel(
                contentRect: NSRect(origin: .zero, size: image.size),
                styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered,
                defer: false
            )
            win.isFloatingPanel = true
            win.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            win.backgroundColor = .clear
            win.isOpaque = false
            win.hasShadow = true
            win.ignoresMouseEvents = true
            win.hidesOnDeactivate = false

            let view = NSImageView(frame: NSRect(origin: .zero, size: image.size))
            view.imageScaling = .scaleNone
            win.contentView = view
            self.panel = win
            self.imageView = view
            p = win
            iv = view
        }

        iv.image = image
        iv.frame = NSRect(origin: .zero, size: image.size)
        let origin = Self.panelOrigin(forCursor: cursorPoint, ghostSize: image.size)
        p.setFrame(NSRect(origin: origin, size: image.size), display: true)
        p.alphaValue = 0.0
        p.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.09
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            p.animator().alphaValue = 0.96
        }
        NSCursor.dragCopy.set()
    }

    func move(to cursorPoint: NSPoint, showCopyCursor: Bool) {
        guard let panel, panel.isVisible else { return }
        let origin = Self.panelOrigin(forCursor: cursorPoint, ghostSize: ghostSize)
        panel.setFrameOrigin(origin)
        if showCopyCursor {
            NSCursor.dragCopy.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    func finish(accepted: Bool) {
        activeCancelHandler = nil
        NSCursor.arrow.set()
        guard let panel, panel.isVisible else { return }
        generation &+= 1
        let gen = generation
        let duration: CFTimeInterval = accepted ? 0.075 : 0.11
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.0, 0.18, 1.0)
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self, weak panel] in
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                panel?.orderOut(nil)
                panel?.alphaValue = 1.0
            }
        })
    }

    func cancel() {
        generation &+= 1
        let handler = activeCancelHandler
        activeCancelHandler = nil
        NSCursor.arrow.set()
        panel?.orderOut(nil)
        panel?.alphaValue = 1.0
        handler?()
    }

    /// Places the drag ghost cleanly to the bottom-right of the cursor tip so the pointer
    /// remains 100% unobstructed when aiming at narrow `<input>` fields.
    private static func panelOrigin(forCursor cursor: NSPoint, ghostSize: NSSize) -> NSPoint {
        NSPoint(
            x: cursor.x + 12,
            y: cursor.y - ghostSize.height - 6
        )
    }
}

/// Inspects the external macOS UI element under a drop point via Accessibility so visual text drags
/// work across 100% of apps/inputs while safely avoiding accidental clicks on Dock, Menu Bar, or Desktop.
enum DropTargetInspector {
    struct TargetInfo {
        let isAllowed: Bool
        let targetPID: pid_t?
    }

    /// Converts AppKit bottom-left screen coordinates into CoreGraphics / AX top-left coordinates.
    /// Uses `NSScreen.screens[0]` (always primary screen) so multi-monitor coordinates stay exact.
    static func cgPoint(fromAppKit screenPoint: NSPoint) -> CGPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: screenPoint.x, y: primaryHeight - screenPoint.y)
    }

    /// Evaluates whether dropping visual-dragged text at `screenPoint` should click & paste into the target.
    /// Allows all normal app windows/inputs (Chrome, Safari, Electron, Antigravity, WeChat, VS Code, Notes,
    /// Terminal, etc.) while excluding OS chrome (Menu Bar, Dock, Control Center, and Finder Desktop wallpaper).
    static func inspectDropTarget(at screenPoint: NSPoint) -> TargetInfo {
        let pt = cgPoint(fromAppKit: screenPoint)

        // Never click into the macOS top menu bar
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(screenPoint, $0.frame, false) }) {
            let menuBarBottomY = screen.visibleFrame.maxY
            if screenPoint.y > menuBarBottomY {
                return TargetInfo(isAllowed: false, targetPID: nil)
            }
        }

        guard AccessibilityService.isTrusted else {
            return TargetInfo(isAllowed: false, targetPID: nil)
        }

        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(pt.x), Float(pt.y), &hit) == .success,
              let hit else {
            return TargetInfo(isAllowed: true, targetPID: nil)
        }

        var pid: pid_t = 0
        guard AXUIElementGetPid(hit, &pid) == .success,
              pid != 0 else {
            return TargetInfo(isAllowed: true, targetPID: nil)
        }

        if pid == ProcessInfo.processInfo.processIdentifier {
            return TargetInfo(isAllowed: false, targetPID: pid)
        }

        let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.lowercased() ?? ""
        let excludedBundles: Set<String> = [
            "com.apple.dock",
            "com.apple.windowmanager",
            "com.apple.controlcenter",
            "com.apple.notificationcenterui",
            "com.apple.systemuiserver",
            "com.apple.loginwindow"
        ]
        if excludedBundles.contains(bundleID) {
            return TargetInfo(isAllowed: false, targetPID: pid)
        }

        let directRole = axString(hit, kAXRoleAttribute) ?? ""
        let forbiddenDirectRoles: Set<String> = [
            "AXMenuBar", "AXMenuBarItem", "AXMenu", "AXMenuItem",
            "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton",
            "AXDesktop"
        ]
        if forbiddenDirectRoles.contains(directRole) {
            return TargetInfo(isAllowed: false, targetPID: pid)
        }

        // For Finder, allow dropping into Finder text fields (search bar, file rename),
        // but block dropping onto desktop icons / wallpaper / folder background.
        if bundleID == "com.apple.finder" {
            var cursor: AXUIElement? = hit
            for _ in 0..<5 {
                guard let node = cursor else { break }
                let role = axString(node, kAXRoleAttribute) ?? ""
                if role == kAXTextFieldRole as String
                    || role == kAXTextAreaRole as String
                    || role == kAXComboBoxRole as String
                    || role == "AXSearchField" {
                    return TargetInfo(isAllowed: true, targetPID: pid)
                }
                cursor = axParent(node)
            }
            return TargetInfo(isAllowed: false, targetPID: pid)
        }

        return TargetInfo(isAllowed: true, targetPID: pid)
    }

    private static func axString(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func axParent(_ element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &value) == .success,
              let ref = value,
              CFGetTypeID(ref) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(ref, to: AXUIElement.self)
    }
}

/// Native AppKit click + drag-out bridge for HoldV rows inside a non-activating NSPanel.
/// - Files & images use native macOS `NSDraggingSession` (for Finder, WeChat, Chrome uploads, Figma).
/// - Text / code / links / colors / rich text use a silky floating drag ghost (`TextDragGhostController`)
///   that visibly drags like native macOS and on release focuses & pastes directly into any `<input>`.
final class RowClickAndDragNSView: NSView, NSDraggingSource {
    var item: ClipboardItem?
    var displayTitle: String = ""
    var blobs: BlobStorage?

    var onPressedChanged: ((Bool) -> Void)?
    var onClick: ((_ isOptionHeld: Bool) -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragOutsideChanged: ((Bool) -> Void)?
    var onDragFinished: ((RowDragCompletion) -> Void)?

    private var mouseDownEvent: NSEvent?
    private var didBeginDrag = false
    private var isGhostDraggingText = false
    private var lastReportedOutside = false
    private var activeDraggedItem: ClipboardItem?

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
        isGhostDraggingText = false
        lastReportedOutside = false
        onPressedChanged?(true)
    }

    override func mouseDragged(with event: NSEvent) {
        if isGhostDraggingText {
            updateVisualTextDrag(at: NSEvent.mouseLocation)
            return
        }

        guard let downEvent = mouseDownEvent, !didBeginDrag, let item, let blobs else {
            return
        }
        let start = downEvent.locationInWindow
        let now = event.locationInWindow
        guard hypot(now.x - start.x, now.y - start.y) >= 5.0 else {
            return
        }

        didBeginDrag = true
        activeDraggedItem = item
        mouseDownEvent = nil
        onPressedChanged?(false)

        // Text-like items: smooth visual drag ghost + direct click-and-paste on release!
        if item.kind != .file && item.kind != .image {
            let ghost = Self.makeGhostImage(
                for: item,
                title: displayTitle,
                blobs: blobs,
                filePreviewPath: nil
            )
            isGhostDraggingText = true
            onDragBegan?()
            let cursor = NSEvent.mouseLocation
            TextDragGhostController.shared.begin(image: ghost, at: cursor) { [weak self] in
                guard let self else { return }
                self.isGhostDraggingText = false
                self.didBeginDrag = false
                self.activeDraggedItem = nil
                if self.lastReportedOutside {
                    self.lastReportedOutside = false
                    self.onDragOutsideChanged?(false)
                }
            }
            updateVisualTextDrag(at: cursor)
            return
        }

        // Files & Images: real macOS NSDraggingSession
        let draggingItems = Self.makeDraggingItems(
            for: item,
            displayTitle: displayTitle,
            blobs: blobs,
            anchorInView: convert(downEvent.locationInWindow, from: nil)
        )
        guard !draggingItems.isEmpty else {
            didBeginDrag = false
            activeDraggedItem = nil
            return
        }

        onDragBegan?()
        let session = beginDraggingSession(with: draggingItems, event: downEvent, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func mouseUp(with event: NSEvent) {
        if isGhostDraggingText {
            let cursor = NSEvent.mouseLocation
            let draggedItem = activeDraggedItem ?? item
            let optionHeld = event.modifierFlags.contains(.option)
            let insideWindow = window.map { NSMouseInRect(cursor, $0.frame.insetBy(dx: 18, dy: 18), false) } ?? false

            isGhostDraggingText = false
            didBeginDrag = false
            activeDraggedItem = nil
            if lastReportedOutside {
                lastReportedOutside = false
                onDragOutsideChanged?(false)
            }
            TextDragGhostController.shared.finish(accepted: !insideWindow)

            if let draggedItem {
                onDragFinished?(RowDragCompletion(
                    item: draggedItem,
                    isVisualTextDrag: true,
                    succeededNatively: false,
                    dropScreenPoint: cursor,
                    optionHeld: optionHeld
                ))
            }
            return
        }

        let wasTrackingClick = (mouseDownEvent != nil) && !didBeginDrag
        mouseDownEvent = nil
        didBeginDrag = false
        activeDraggedItem = nil
        onPressedChanged?(false)

        guard wasTrackingClick else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        if bounds.contains(localPoint) {
            let isOption = event.modifierFlags.contains(.option)
            onClick?(isOption)
        }
    }

    private func updateVisualTextDrag(at cursor: NSPoint) {
        let cardFrame = window?.frame.insetBy(dx: 18, dy: 18) ?? .zero
        let isInsideCard = NSMouseInRect(cursor, cardFrame, false)
        let isInSearchBand = isInsideCard && cursor.y >= cardFrame.maxY - 46
        let isOutside = !isInsideCard

        if isOutside != lastReportedOutside {
            lastReportedOutside = isOutside
            onDragOutsideChanged?(isOutside)
        }

        let showCopy = isInSearchBand || isOutside
        TextDragGhostController.shared.move(to: cursor, showCopyCursor: showCopy)
    }

    // MARK: - NSDraggingSource (Files & Images)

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
        let draggedItem = activeDraggedItem ?? item
        let cursorPoint = NSEvent.mouseLocation
        didBeginDrag = false
        activeDraggedItem = nil
        guard let draggedItem else { return }
        onDragFinished?(RowDragCompletion(
            item: draggedItem,
            isVisualTextDrag: false,
            succeededNatively: !operation.isEmpty,
            dropScreenPoint: cursorPoint,
            optionHeld: NSEvent.modifierFlags.contains(.option)
        ))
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
            pbItem.setString(item.plainText, forType: NSPasteboard.PasteboardType(UTType.plainText.identifier))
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
            if let htmlKey = item.htmlBlobKey, let htmlData = blobs.loadData(forKey: htmlKey) {
                pbItem.setData(htmlData, forType: .html)
            }
            pbItem.setString(item.plainText, forType: .string)
            pbItem.setString(item.plainText, forType: NSPasteboard.PasteboardType(UTType.plainText.identifier))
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
        pbItem.setString(text, forType: NSPasteboard.PasteboardType(UTType.plainText.identifier))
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
    let onDragOutsideChanged: (Bool) -> Void
    let onDragFinished: (RowDragCompletion) -> Void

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
        view.onDragOutsideChanged = onDragOutsideChanged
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
