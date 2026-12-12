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
/// Lazy on-demand `NSFilePromiseProvider` that writes dropped images, stickers, SVGs, or text files
/// directly into Finder / Desktop / WeChat / Figma asynchronously ONLY when the user releases the drop,
/// while simultaneously advertising inline pasteboard data for non-file-promise apps.
nonisolated final class HoldVFilePromiseProvider: NSFilePromiseProvider, @unchecked Sendable {
    private static let promiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.holdv.filePromise"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = 2
        return q
    }()

    nonisolated final class DataBackingDelegate: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
        let suggestedFileName: String
        let dataProvider: @Sendable () -> Data?

        init(suggestedFileName: String, dataProvider: @escaping @Sendable () -> Data?) {
            self.suggestedFileName = suggestedFileName
            self.dataProvider = dataProvider
        }

        func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
            suggestedFileName
        }

        func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
            HoldVFilePromiseProvider.promiseQueue
        }

        func filePromiseProvider(
            _ filePromiseProvider: NSFilePromiseProvider,
            writePromiseTo url: URL,
            completionHandler: @escaping (Error?) -> Void
        ) {
            guard let data = dataProvider() else {
                completionHandler(NSError(domain: "com.holdv.filePromise", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "No data available to materialize file promise"
                ]))
                return
            }
            do {
                try data.write(to: url, options: .atomic)
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        }
    }

    private let strongDelegate: DataBackingDelegate
    private let inlineRepresentations: [NSPasteboard.PasteboardType: Data]
    private let inlineStrings: [NSPasteboard.PasteboardType: String]

    init(
        fileType: UTType,
        suggestedFileName: String,
        inlineRepresentations: [NSPasteboard.PasteboardType: Data] = [:],
        inlineStrings: [NSPasteboard.PasteboardType: String] = [:],
        dataProvider: @escaping @Sendable () -> Data?
    ) {
        let backing = DataBackingDelegate(suggestedFileName: suggestedFileName, dataProvider: dataProvider)
        self.strongDelegate = backing
        self.inlineRepresentations = inlineRepresentations
        self.inlineStrings = inlineStrings
        super.init()
        self.fileType = fileType.identifier
        self.delegate = backing
    }

    override init() {
        let backing = DataBackingDelegate(suggestedFileName: "HoldV-Item.dat", dataProvider: { nil })
        self.strongDelegate = backing
        self.inlineRepresentations = [:]
        self.inlineStrings = [:]
        super.init()
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        var types = super.writableTypes(for: pasteboard)
        for t in inlineRepresentations.keys where !types.contains(t) {
            types.append(t)
        }
        for t in inlineStrings.keys where !types.contains(t) {
            types.append(t)
        }
        return types
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        if inlineRepresentations[type] != nil || inlineStrings[type] != nil {
            return []
        }
        return super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if let data = inlineRepresentations[type] {
            return data
        }
        if let str = inlineStrings[type] {
            return str
        }
        return super.pasteboardPropertyList(forType: type)
    }

    static func makeTimestampedFileName(prefix: String, ext: String) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        let safePrefix = prefix
            .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "\(safePrefix.isEmpty ? "HoldV" : safePrefix)-\(df.string(from: Date())).\(ext)"
    }
}

/// Native AppKit click + Force Touch + drag-and-drop overlay placed over each clipboard row.
/// - Normal click commits paste; Option-click pastes plain text; right-click opens lazy native NSMenu.
/// - Force Touch (stage 2 deep click) smoothly opens the Liquid Glass Radial Wheel right under the cursor.
/// - Images, Data-URI images, and inline SVGs use lazy `NSFilePromiseProvider` (zero eager temp disk files!).
/// - Files use real macOS `NSDraggingSession`; text uses a silky floating drag ghost.
final class RowClickAndDragNSView: NSView, NSDraggingSource {
    var item: ClipboardItem?
    var displayTitle: String = ""
    var blobs: BlobStorage?
    var hydrateItem: ((ClipboardItem) -> ClipboardItem)?

    var onHoverChanged: ((Bool) -> Void)? {
        didSet {
            if onHoverChanged == nil {
                teardownTrackingArea()
            } else if hoverTrackingArea == nil, window != nil {
                updateTrackingAreas()
            }
        }
    }
    var onPressedChanged: ((Bool) -> Void)?
    var onClick: ((_ isOptionHeld: Bool) -> Void)?
    var onForceTouch: ((_ screenPoint: NSPoint) -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragOutsideChanged: ((Bool) -> Void)?
    var onDragFinished: ((RowDragCompletion) -> Void)?
    var onBuildContextMenu: (() -> NSMenu?)?

    private var hoverTrackingArea: NSTrackingArea?
    private var mouseDownEvent: NSEvent?
    private var didBeginDrag = false
    private var didTriggerForceTouch = false
    private var isGhostDraggingText = false
    private var lastReportedOutside = false
    private var activeDraggedItem: ClipboardItem?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryDeepClick)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            teardownTrackingArea()
        }
    }

    func teardownTrackingArea() {
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
            self.hoverTrackingArea = nil
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        teardownTrackingArea()
        guard onHoverChanged != nil, window != nil else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    private func isValidLiveHoverEvent(_ event: NSEvent) -> Bool {
        guard onHoverChanged != nil,
              let win = window,
              event.window === win,
              !isHiddenOrHasHiddenAncestor else {
            return false
        }
        let local = convert(event.locationInWindow, from: nil)
        guard !visibleRect.isEmpty, visibleRect.contains(local), bounds.contains(local) else {
            return false
        }
        if let hit = win.contentView?.hitTest(event.locationInWindow),
           hit is RowClickAndDragNSView,
           hit !== self {
            return false
        }
        return true
    }

    override func mouseEntered(with event: NSEvent) {
        guard isValidLiveHoverEvent(event) else { return }
        onHoverChanged?(true)
    }

    override func mouseMoved(with event: NSEvent) {
        guard isValidLiveHoverEvent(event) else { return }
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        guard onHoverChanged != nil else { return }
        // Ignore transient exits into sibling overlay controls (e.g. the trailing Pin button inside the same row)
        let local = convert(event.locationInWindow, from: nil)
        if !bounds.contains(local) {
            onHoverChanged?(false)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onBuildContextMenu?()
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = onBuildContextMenu?() {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        super.rightMouseDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = onBuildContextMenu?() {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        mouseDownEvent = event
        didBeginDrag = false
        didTriggerForceTouch = false
        isGhostDraggingText = false
        lastReportedOutside = false
        onPressedChanged?(true)
    }

    override func pressureChange(with event: NSEvent) {
        guard !didBeginDrag, !didTriggerForceTouch, mouseDownEvent != nil else { return }
        if event.stage >= 2 {
            didTriggerForceTouch = true
            mouseDownEvent = nil
            onPressedChanged?(false)
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            onForceTouch?(NSEvent.mouseLocation)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if didTriggerForceTouch { return }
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
        let resolvedItem = hydrateItem?(item) ?? item
        activeDraggedItem = resolvedItem
        mouseDownEvent = nil
        onPressedChanged?(false)

        let supportsLazyFilePromise: Bool = {
            if resolvedItem.kind == .file || resolvedItem.kind == .image { return true }
            if resolvedItem.kind == .text || resolvedItem.kind == .code {
                return Base64Inspector.detectInlineImage(in: resolvedItem.plainText) != nil
            }
            return false
        }()

        // Pure text items: smooth visual drag ghost + direct click-and-paste on release!
        if !supportsLazyFilePromise {
            let ghost = Self.makeGhostImage(
                for: resolvedItem,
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

        // Files, Images, Data-URI Images & Inline SVGs: real macOS NSDraggingSession with lazy NSFilePromiseProvider
        let draggingItems = Self.makeDraggingItems(
            for: resolvedItem,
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
        if didTriggerForceTouch {
            didTriggerForceTouch = false
            mouseDownEvent = nil
            onPressedChanged?(false)
            return
        }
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
            var inlineReps: [NSPasteboard.PasteboardType: Data] = [.png: pngData]
            if let nsImg = NSImage(data: pngData), let tiff = nsImg.tiffRepresentation {
                inlineReps[.tiff] = tiff
            }
            let promise = HoldVFilePromiseProvider(
                fileType: .png,
                suggestedFileName: HoldVFilePromiseProvider.makeTimestampedFileName(prefix: "HoldV-Image", ext: "png"),
                inlineRepresentations: inlineReps,
                dataProvider: { pngData }
            )

            let dragItem = NSDraggingItem(pasteboardWriter: promise)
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
            if let detected = Base64Inspector.detectInlineImage(in: item.plainText) {
                if detected.isSVG {
                    let svgData = detected.data
                    let svgString = String(data: svgData, encoding: .utf8) ?? item.plainText
                    let promise = HoldVFilePromiseProvider(
                        fileType: .svg,
                        suggestedFileName: HoldVFilePromiseProvider.makeTimestampedFileName(prefix: "HoldV-Vector", ext: "svg"),
                        inlineStrings: [.string: svgString],
                        dataProvider: { svgData }
                    )
                    let dragItem = NSDraggingItem(pasteboardWriter: promise)
                    let ghost = makeGhostImage(for: item, title: "SVG Vector", blobs: blobs, filePreviewPath: nil)
                    let origin = NSPoint(x: anchorInView.x - ghost.size.width * 0.35, y: anchorInView.y - ghost.size.height * 0.5)
                    dragItem.setDraggingFrame(NSRect(origin: origin, size: ghost.size), contents: ghost)
                    return [dragItem]
                } else {
                    let imgData = detected.data
                    let utType = UTType(filenameExtension: detected.fileExtension) ?? .png
                    var inlineReps: [NSPasteboard.PasteboardType: Data] = [.png: imgData]
                    if let nsImg = NSImage(data: imgData), let tiff = nsImg.tiffRepresentation {
                        inlineReps[.tiff] = tiff
                    }
                    let promise = HoldVFilePromiseProvider(
                        fileType: utType,
                        suggestedFileName: HoldVFilePromiseProvider.makeTimestampedFileName(prefix: "HoldV-Image", ext: detected.fileExtension),
                        inlineRepresentations: inlineReps,
                        dataProvider: { imgData }
                    )
                    let dragItem = NSDraggingItem(pasteboardWriter: promise)
                    let ghost = (NSImage(data: imgData).map { roundedThumbnailGhost(image: $0, maxSize: NSSize(width: 96, height: 68)) })
                        ?? makeGhostImage(for: item, title: displayTitle, blobs: blobs, filePreviewPath: nil)
                    let origin = NSPoint(x: anchorInView.x - ghost.size.width * 0.5, y: anchorInView.y - ghost.size.height * 0.5)
                    dragItem.setDraggingFrame(NSRect(origin: origin, size: ghost.size), contents: ghost)
                    return [dragItem]
                }
            }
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
        pruneStaleTempFiles(in: dir, maxAgeSeconds: 3600)
        let ms = Int64(Date().timeIntervalSince1970 * 1000)
        let suffix = UUID().uuidString.prefix(6)
        let dest = dir.appendingPathComponent("HoldV-\(ms)-\(suffix).png")
        do {
            try data.write(to: dest, options: .atomic)
            return dest
        } catch {
            return nil
        }
    }

    private static func pruneStaleTempFiles(in dir: URL, maxAgeSeconds: TimeInterval) {
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            let cutoff = Date().addingTimeInterval(-maxAgeSeconds)
            for url in items {
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if modified < cutoff {
                    try? fm.removeItem(at: url)
                }
            }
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
    var hydrateItem: ((ClipboardItem) -> ClipboardItem)? = nil
    var onHoverChanged: ((Bool) -> Void)? = nil
    let onPressedChanged: (Bool) -> Void
    let onClick: (Bool) -> Void
    var onForceTouch: ((NSPoint) -> Void)? = nil
    let onDragBegan: () -> Void
    let onDragOutsideChanged: (Bool) -> Void
    let onDragFinished: (RowDragCompletion) -> Void
    let onBuildContextMenu: () -> NSMenu?

    func makeNSView(context: Context) -> RowClickAndDragNSView {
        let view = RowClickAndDragNSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: RowClickAndDragNSView, context: Context) {
        apply(to: nsView)
    }

    static func dismantleNSView(_ nsView: RowClickAndDragNSView, coordinator: ()) {
        nsView.onHoverChanged = nil
        nsView.teardownTrackingArea()
    }

    private func apply(to view: RowClickAndDragNSView) {
        view.item = item
        view.displayTitle = displayTitle
        view.blobs = blobs
        view.hydrateItem = hydrateItem
        view.onHoverChanged = onHoverChanged
        view.onPressedChanged = onPressedChanged
        view.onClick = onClick
        view.onForceTouch = onForceTouch
        view.onDragBegan = onDragBegan
        view.onDragOutsideChanged = onDragOutsideChanged
        view.onDragFinished = onDragFinished
        view.onBuildContextMenu = onBuildContextMenu
    }
}

/// Zero-interference Force Touch listener (`hitTest == nil`) for Quick Peek views:
/// - Passes 100% of clicks, drags, scroll gestures, and Live Text selections through untouched.
/// - Detects stage-2 MacBook trackpad Force Click inside bounds and invokes `onDeepPress(view, localPoint)`.
struct ForceTouchMonitorOverlay: NSViewRepresentable {
    let isEnabled: Bool
    let onDeepPress: @MainActor (NSView, NSPoint) -> Void

    final class MonitorNSView: NSView {
        var isEnabled: Bool = true
        var onDeepPress: (@MainActor (NSView, NSPoint) -> Void)?
        nonisolated(unsafe) private var monitor: Any?
        private var armedForNextStage2 = true

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            installMonitorIfNeeded()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                removeMonitor()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        private func installMonitorIfNeeded() {
            guard window != nil, monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .pressure) { [weak self] event in
                guard let self, self.isEnabled, let win = self.window, win.isVisible, event.window === win else {
                    return event
                }
                if event.stage <= 1 {
                    self.armedForNextStage2 = true
                    return event
                }
                guard event.stage >= 2, self.armedForNextStage2 else { return event }
                let local = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(local) else { return event }
                self.armedForNextStage2 = false
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                self.onDeepPress?(self, local)
                return event
            }
        }

        private func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }

    func makeNSView(context: Context) -> MonitorNSView {
        let v = MonitorNSView()
        v.isEnabled = isEnabled
        v.onDeepPress = onDeepPress
        return v
    }

    func updateNSView(_ nsView: MonitorNSView, context: Context) {
        nsView.isEnabled = isEnabled
        nsView.onDeepPress = onDeepPress
    }
}

/// Lazy `NSFilePromiseProvider` drag-out handle placed over processed Magic Wand images in Quick Peek
/// so lifted stickers, redacted images, polished cards, and scanned docs can be dragged directly to
/// Keynote, Figma, WeChat, or Finder without creating temp files until drop.
struct MagicImageFilePromiseDragOverlay: NSViewRepresentable {
    let pngDataProvider: @MainActor () -> Data
    let previewImage: NSImage
    let filePrefix: String

    final class DragHostNSView: NSView, NSDraggingSource {
        var pngDataProvider: (@MainActor () -> Data)?
        var previewImage: NSImage?
        var filePrefix: String = "HoldV-Magic"
        private var mouseDownEvent: NSEvent?
        private var didBeginDrag = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            mouseDownEvent = event
            didBeginDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let down = mouseDownEvent, !didBeginDrag, let provider = pngDataProvider else { return }
            let d = hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y)
            guard d >= 6 else { return }
            didBeginDrag = true
            mouseDownEvent = nil

            let dataCopy = provider()
            guard !dataCopy.isEmpty else { return }
            let inlineReps: [NSPasteboard.PasteboardType: Data] = [.png: dataCopy]
            let promise = HoldVFilePromiseProvider(
                fileType: .png,
                suggestedFileName: HoldVFilePromiseProvider.makeTimestampedFileName(prefix: filePrefix, ext: "png"),
                inlineRepresentations: inlineReps,
                dataProvider: { dataCopy }
            )
            let dragItem = NSDraggingItem(pasteboardWriter: promise)
            let anchor = convert(down.locationInWindow, from: nil)
            let ghostSize: NSSize
            let ghostImage: NSImage
            if let previewImage {
                let aspect = max(previewImage.size.width, 1) / max(previewImage.size.height, 1)
                let maxSide: CGFloat = 112
                ghostSize = aspect >= 1
                    ? NSSize(width: maxSide, height: max(36, maxSide / aspect))
                    : NSSize(width: max(36, maxSide * aspect), height: maxSide)
                ghostImage = NSImage(size: ghostSize, flipped: false) { rect in
                    previewImage.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.94)
                    return true
                }
            } else {
                ghostSize = NSSize(width: 84, height: 84)
                ghostImage = NSImage(size: ghostSize)
            }
            dragItem.setDraggingFrame(
                NSRect(x: anchor.x - ghostSize.width / 2, y: anchor.y - ghostSize.height / 2, width: ghostSize.width, height: ghostSize.height),
                contents: ghostImage
            )
            let session = beginDraggingSession(with: [dragItem], event: down, source: self)
            session.animatesToStartingPositionsOnCancelOrFail = true
        }

        override func mouseUp(with event: NSEvent) {
            mouseDownEvent = nil
            didBeginDrag = false
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            [.copy, .generic]
        }
    }

    func makeNSView(context: Context) -> DragHostNSView {
        let v = DragHostNSView()
        v.pngDataProvider = pngDataProvider
        v.previewImage = previewImage
        v.filePrefix = filePrefix
        return v
    }

    func updateNSView(_ nsView: DragHostNSView, context: Context) {
        nsView.pngDataProvider = pngDataProvider
        nsView.previewImage = previewImage
        nsView.filePrefix = filePrefix
    }
}

/// Real AppKit-backed 22×22 circular Share orb so `NSSharingServicePicker.show(relativeTo:of:preferredEdge:)`
/// anchors pixel-accurately to the Share button inside the non-activating Quick Peek panel without dismissing HoldV.
struct NativeShareOrbControl: NSViewRepresentable {
    let isDark: Bool
    let onShare: @MainActor (NSView) -> Void

    final class OrbNSView: NSView {
        var isDark: Bool = true { didSet { needsDisplay = true } }
        var onShare: (@MainActor (NSView) -> Void)?
        private var isHovered = false { didSet { needsDisplay = true } }
        private var isPressed = false { didSet { needsDisplay = true } }
        private var trackingArea: NSTrackingArea?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .pointingHand)
        }

        override func mouseEntered(with event: NSEvent) {
            isHovered = true
        }

        override func mouseExited(with event: NSEvent) {
            isHovered = false
            isPressed = false
        }

        override func mouseDown(with event: NSEvent) {
            isPressed = true
            LiveTextSelectionBridge.shared.markDataDetectorInteraction()
        }

        override func mouseUp(with event: NSEvent) {
            let wasPressed = isPressed
            isPressed = false
            guard wasPressed else { return }
            let local = convert(event.locationInWindow, from: nil)
            guard bounds.contains(local) else { return }
            onShare?(self)
        }

        override func draw(_ dirtyRect: NSRect) {
            let circleRect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(ovalIn: circleRect)

            let fillAlpha: CGFloat
            if isPressed {
                fillAlpha = isDark ? 0.20 : 0.13
            } else if isHovered {
                fillAlpha = isDark ? 0.16 : 0.10
            } else {
                fillAlpha = isDark ? 0.10 : 0.06
            }
            NSColor.labelColor.withAlphaComponent(fillAlpha).setFill()
            path.fill()

            NSColor.labelColor.withAlphaComponent(isDark ? 0.12 : 0.08).setStroke()
            path.lineWidth = 0.55
            path.stroke()

            let config = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
            let iconAlpha: CGFloat = isDark ? 0.82 : 0.74
            if let symbol = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share")?
                .withSymbolConfiguration(config) {
                let tinted = NSImage(size: symbol.size, flipped: false) { r in
                    symbol.draw(in: r)
                    NSColor.labelColor.withAlphaComponent(iconAlpha).set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                let drawRect = NSRect(
                    x: (bounds.width - symbol.size.width) * 0.5,
                    y: (bounds.height - symbol.size.height) * 0.5 + 0.5,
                    width: symbol.size.width,
                    height: symbol.size.height
                )
                tinted.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            }
        }
    }

    func makeNSView(context: Context) -> OrbNSView {
        let v = OrbNSView()
        v.isDark = isDark
        v.onShare = onShare
        return v
    }

    func updateNSView(_ nsView: OrbNSView, context: Context) {
        nsView.isDark = isDark
        nsView.onShare = onShare
    }
}

/// Zero-overhead closure-backed NSMenuItem builder for lazy AppKit context menus (0ms cost during scrolling).
enum ClosureMenuItem {
    private final class TargetBox: NSObject {
        let handler: @MainActor () -> Void
        init(_ handler: @escaping @MainActor () -> Void) { self.handler = handler }
        @objc func invoke() { handler() }
    }

    static func make(
        title: String,
        symbol: String? = nil,
        isDestructive: Bool = false,
        handler: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
        let box = TargetBox(handler)
        let item = NSMenuItem(title: title, action: #selector(TargetBox.invoke), keyEquivalent: "")
        item.target = box
        item.representedObject = box
        if let symbol,
           let baseImage = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            if isDestructive {
                let redConfig = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
                item.image = baseImage.withSymbolConfiguration(redConfig) ?? baseImage
            } else {
                item.image = baseImage
            }
        }
        if isDestructive {
            item.attributedTitle = NSAttributedString(
                string: title,
                attributes: [.foregroundColor: NSColor.systemRed]
            )
        }
        return item
    }
}

/// Zero-dependency native CoreImage QR Code generator with pixel-sharp nearest-neighbor rendering & cache.
final class QRCodeGenerator {
    static let shared = QRCodeGenerator()

    private nonisolated static let qrQueue = DispatchQueue(label: "com.holdv.qr.render", qos: .userInitiated)
    private nonisolated static let sharedContext = CIContext(options: [.useSoftwareRenderer: false])
    private nonisolated(unsafe) let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 40
        cache.totalCostLimit = 8 * 1024 * 1024
    }

    /// Instant O(1) memory-only lookup safe to invoke inside SwiftUI `body` with zero CoreImage work.
    func cachedQRImage(for text: String, dimension: CGFloat = 188) -> NSImage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 1400 else { return nil }
        let key = "\(Int(dimension))|\(trimmed)" as NSString
        return cache.object(forKey: key)
    }

    /// Renders a QR code off the main thread on cache miss, caching the resulting `NSImage`.
    func generateQRImageAsync(for text: String, dimension: CGFloat = 188) async -> NSImage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 1400 else { return nil }
        let key = "\(Int(dimension))|\(trimmed)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let cgImage: CGImage? = await withCheckedContinuation { continuation in
            Self.qrQueue.async {
                let rendered = Self.renderQRCGImage(trimmed: trimmed, dimension: dimension)
                continuation.resume(returning: rendered)
            }
        }
        guard let cgImage else { return nil }
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: dimension, height: dimension))
        let cost = max(1, Int(cgImage.bytesPerRow * cgImage.height))
        cache.setObject(nsImage, forKey: key, cost: cost)
        return nsImage
    }

    func qrImage(for text: String, dimension: CGFloat = 188) -> NSImage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 1400 else { return nil }

        let key = "\(Int(dimension))|\(trimmed)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        guard let cgImage = Self.renderQRCGImage(trimmed: trimmed, dimension: dimension) else { return nil }
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: dimension, height: dimension))
        let cost = max(1, Int(cgImage.bytesPerRow * cgImage.height))
        cache.setObject(nsImage, forKey: key, cost: cost)
        return nsImage
    }

    private nonisolated static func renderQRCGImage(trimmed: String, dimension: CGFloat) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(trimmed.utf8)
        filter.correctionLevel = "M"

        guard let output = filter.outputImage else { return nil }
        let scale = max(1, floor(dimension / max(output.extent.width, 1)))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return sharedContext.createCGImage(scaled, from: scaled.extent)
    }
}

/// Coordinates active VisionKit Live Text selection and Data Detector popover/menu interactions
/// inside Quick Peek with Cmd+C, the 1-click Copy button, and FloatingPanelController focus retention.
@Observable
final class LiveTextSelectionBridge {
    static let shared = LiveTextSelectionBridge()

    private(set) var activeItemID: UUID?
    private(set) var selectedText: String = ""
    private(set) var isOverlayMenuOpen: Bool = false
    private(set) var lastDataDetectorInteractionAt: Date = .distantPast

    @ObservationIgnored
    var hitTestInteractiveOverlay: ((NSWindow, NSPoint) -> Bool)?

    private init() {}

    func update(itemID: UUID, selectedText: String) {
        let trimmed = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.activeItemID = trimmed.isEmpty ? nil : itemID
        self.selectedText = trimmed
    }

    func markDataDetectorInteraction() {
        lastDataDetectorInteractionAt = Date()
    }

    func setOverlayMenuOpen(_ open: Bool) {
        isOverlayMenuOpen = open
        // Bump interaction timestamp on both open and close: choosing an item such as
        // "Create Event…" from a Data Detectors menu opens an XPC NSPopover right after close.
        lastDataDetectorInteractionAt = Date()
    }

    @discardableResult
    func markInteractionIfInteractive(in window: NSWindow, windowPoint: NSPoint) -> Bool {
        guard hitTestInteractiveOverlay?(window, windowPoint) == true else { return false }
        markDataDetectorInteraction()
        return true
    }

    func resetTransientInteractionState() {
        isOverlayMenuOpen = false
        lastDataDetectorInteractionAt = .distantPast
    }

    func clear(for itemID: UUID? = nil) {
        if let itemID, activeItemID != itemID { return }
        activeItemID = nil
        selectedText = ""
    }
}
