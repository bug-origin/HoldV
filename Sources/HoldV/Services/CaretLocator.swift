import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import HoldVCore

/// Locates the exact screen coordinates of the active text caret or focused control
/// via macOS Accessibility APIs, converting AX top-left coordinates into AppKit bottom-left coordinates.
enum CaretLocator {
    private static let axSelectedTextMarkerRange = "AXSelectedTextMarkerRange" as CFString
    private static let axBoundsForTextMarkerRange = "AXBoundsForTextMarkerRange" as CFString
    private static let axLengthForTextMarkerRange = "AXLengthForTextMarkerRange" as CFString
    private static let axUIElementForTextMarker = "AXUIElementForTextMarker" as CFString
    private static let axManualAccessibility = "AXManualAccessibility" as CFString
    /// Strict 40ms IPC ceiling so a hung/beachballing third-party app can never stall HoldV's 120Hz main thread.
    private static let axMessagingTimeoutSeconds: Float = 0.04

    /// PIDs for which we already opted into Chromium/Electron's lightweight manual accessibility tree.
    private static var primedManualAXPIDs: Set<pid_t> = []

    /// Lazily opts Chromium/Electron apps into lightweight `AXManualAccessibility` ONLY when needed
    /// (skips native Apple apps completely to avoid pointless IPC).
    static func primeAppAccessibility(for app: NSRunningApplication?) {
        guard AXIsProcessTrusted(), let app else { return }
        if let bid = app.bundleIdentifier, bid.hasPrefix("com.apple.") {
            return
        }
        let pid = app.processIdentifier
        guard pid > 0, !primedManualAXPIDs.contains(pid) else { return }
        primedManualAXPIDs.insert(pid)
        if primedManualAXPIDs.count > 128 {
            primedManualAXPIDs.removeAll(keepingCapacity: true)
            primedManualAXPIDs.insert(pid)
        }
        let appElement = makeAppElement(pid: pid)
        AXUIElementSetAttributeValue(appElement, axManualAccessibility, kCFBooleanTrue)
    }

    /// Caret lookup used by HoldV's FloatingPanel positioning (`atCaretOrCursor`).
    static func currentCaretScreenRect() -> NSRect? {
        guard AXIsProcessTrusted() else { return nil }
        primeFrontmostAppAccessibilityIfNeeded()
        guard let focused = focusedUIElement() else { return nil }
        if let textRect = textRangeSelectionRect(on: focused, maxHeight: 240, requireNonEmptySelection: false) {
            return textRect
        }
        if let markerRect = textMarkerSelectionRect(startingAt: focused, maxHeight: 240, requireNonEmpty: false) {
            return markerRect
        }
        return compactFocusedControlRect(focused, singleLineOnly: true)
    }

    private static func axTitleUIElementLabel(_ element: AXUIElement) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXTitleUIElementAttribute as CFString, &ref) == .success,
              let ref else {
            return nil
        }
        let labelEl = ref as! AXUIElement
        AXUIElementSetMessagingTimeout(labelEl, axMessagingTimeoutSeconds)
        for attr in [kAXValueAttribute as CFString, kAXTitleAttribute as CFString, kAXDescriptionAttribute as CFString] {
            if let text = axStringAttribute(labelEl, attr), !text.isEmpty {
                return text
            }
        }
        return nil
    }

    private static func axStringAttribute(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func axURLOrDocumentString(_ element: AXUIElement) -> String? {
        for attr in ["AXURL" as CFString, kAXDocumentAttribute as CFString] {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attr, &value) == .success, let value else { continue }
            if let url = value as? URL {
                return url.absoluteString
            }
            if let nsurl = value as? NSURL, let str = nsurl.absoluteString, !str.isEmpty {
                return str
            }
            if let str = value as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    /// Full 4-tier content-bounds resolver for copy takeoff animations:
    /// - Tier 1: Native `AXSelectedTextRange` + `AXBoundsForRange` (Xcode, Notes, Terminal, TextEdit, AppKit/SwiftUI)
    /// - Tier 2: Web/Electron `AXSelectedTextMarkerRange` + `AXBoundsForTextMarkerRange` (plus start-marker leaf fallback!)
    /// - Tier 3: Selected UI children/rows/cells (`AXSelectedChildren` / `AXSelectedRows` / `AXSelectedCells` — Finder, Photos, lists)
    /// - Tier 4: Compact focused element frame (single-line inputs, cards, image views; strictly rejects full-window frames)
    private static func currentSelectedContentScreenRect(preferText: Bool) -> (rect: NSRect, tier: String)? {
        guard AXIsProcessTrusted() else { return nil }
        let focused = focusedUIElement()

        if preferText {
            if let focused {
                // 1a. Non-empty text range selection on focused element or immediate ancestors
                if let r = ancestorTextRangeSelectionRect(startingAt: focused, maxHeight: nil, requireNonEmptySelection: true) {
                    return (r, "textRangeSelection")
                }
                // 2. WebKit / Chromium / Electron text-marker range (walks up to 14 ancestors + leaf marker fallback)
                if let r = textMarkerSelectionRect(startingAt: focused, maxHeight: nil) {
                    return (r, "textMarkerRange")
                }
                // 1b. Collapsed text caret (e.g. copying whole line in Xcode/VSCode with no highlight)
                if let r = ancestorTextRangeSelectionRect(startingAt: focused, maxHeight: nil, requireNonEmptySelection: false) {
                    return (r, "textRangeCaret")
                }
            }
            // 2b. Shallow BFS inside focused window for AXWebArea / AXTextArea (works even if focusedUIElement is outer container or nil!)
            if let r = webAreaSelectionRectInFocusedWindow(maxHeight: nil) {
                return (r, "windowWebArea")
            }
            if let focused {
                if let r = selectedChildrenUnionRect(startingAt: focused) {
                    return (r, "selectedChildren")
                }
                if let r = compactFocusedControlRect(focused, singleLineOnly: false) {
                    return (r, "compactControl")
                }
            }
            return nil
        } else {
            if let focused, let r = selectedChildrenUnionRect(startingAt: focused) {
                return (r, "selectedChildren")
            }
            if let focused, let r = textMarkerSelectionRect(startingAt: focused, maxHeight: nil) {
                return (r, "textMarkerRange")
            }
            if let r = webAreaSelectionRectInFocusedWindow(maxHeight: nil) {
                return (r, "windowWebArea")
            }
            if let focused, let r = ancestorTextRangeSelectionRect(startingAt: focused, maxHeight: nil, requireNonEmptySelection: false) {
                return (r, "textRange")
            }
            if let focused, let r = compactFocusedControlRect(focused, singleLineOnly: false) {
                return (r, "compactControl")
            }
            return nil
        }
    }

    // MARK: - Chromium / Electron Lightweight AX Opt-In

    private static func primeFrontmostAppAccessibilityIfNeeded() {
        primeAppAccessibility(for: NSWorkspace.shared.frontmostApplication)
    }

    private static func makeAppElement(pid: pid_t) -> AXUIElement {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, axMessagingTimeoutSeconds)
        return appElement
    }

    // MARK: - Focused Element Lookup (App-Scoped First, System-Wide Fallback!)

    /// Queries the frontmost application's `AXFocusedUIElement` FIRST — on macOS + Electron/Chromium,
    /// `AXUIElementCreateSystemWide()` frequently fails with `-25204` (`kAXErrorCannotComplete`) while
    /// `AXUIElementCreateApplication(pid)` succeeds cleanly!
    private static func focusedUIElement() -> AXUIElement? {
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid > 0 {
            let appElement = makeAppElement(pid: pid)
            var focusedRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(
                appElement,
                kAXFocusedUIElementAttribute as CFString,
                &focusedRef
            ) == .success, let focusedRef {
                let el = focusedRef as! AXUIElement
                AXUIElementSetMessagingTimeout(el, axMessagingTimeoutSeconds)
                return el
            }
        }

        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, axMessagingTimeoutSeconds)
        var sysRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &sysRef
        ) == .success, let sysRef else {
            return nil
        }
        let el = sysRef as! AXUIElement
        AXUIElementSetMessagingTimeout(el, axMessagingTimeoutSeconds)
        return el
    }

    // MARK: - Tier 1: Native AXSelectedTextRange Bounds

    private static func ancestorTextRangeSelectionRect(
        startingAt element: AXUIElement,
        maxHeight: CGFloat?,
        requireNonEmptySelection: Bool
    ) -> NSRect? {
        var current: AXUIElement? = element
        for _ in 0..<4 {
            guard let node = current else { break }
            if let rect = textRangeSelectionRect(
                on: node,
                maxHeight: maxHeight,
                requireNonEmptySelection: requireNonEmptySelection
            ) {
                return rect
            }
            current = parentElement(of: node)
        }
        return nil
    }

    private static func textRangeSelectionRect(
        on element: AXUIElement,
        maxHeight: CGFloat?,
        requireNonEmptySelection: Bool
    ) -> NSRect? {
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeRef
        ) == .success, let rangeRef else {
            return nil
        }

        if requireNonEmptySelection {
            var cfRange = CFRange(location: 0, length: 0)
            guard AXValueGetType(rangeRef as! AXValue) == .cfRange,
                  AXValueGetValue(rangeRef as! AXValue, .cfRange, &cfRange),
                  cfRange.length > 0 else {
                return nil
            }
        }

        var boundsRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeRef,
            &boundsRef
        ) == .success, let boundsRef else {
            return nil
        }

        return validatedAppKitRect(fromAXValue: boundsRef, maxHeight: maxHeight)
    }

    // MARK: - Tier 2: WebKit / Chromium / Electron AXSelectedTextMarkerRange Bounds

    private static func textMarkerSelectionRect(
        startingAt element: AXUIElement,
        maxHeight: CGFloat?,
        requireNonEmpty: Bool = true
    ) -> NSRect? {
        var current: AXUIElement? = element
        // Electron/Chromium DOM trees frequently wrap highlighted elements inside 6-12 AXGroup ancestors
        for _ in 0..<14 {
            guard let node = current else { break }
            if let rect = markerRangeBounds(on: node, maxHeight: maxHeight, requireNonEmpty: requireNonEmpty) {
                return rect
            }
            current = parentElement(of: node)
        }
        return nil
    }

    private static func markerRangeBounds(on node: AXUIElement, maxHeight: CGFloat?, requireNonEmpty: Bool = true) -> NSRect? {
        var markerRangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, axSelectedTextMarkerRange, &markerRangeRef) == .success,
              let markerRangeRef else {
            return nil
        }

        if requireNonEmpty {
            var lengthRef: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                node,
                axLengthForTextMarkerRange,
                markerRangeRef,
                &lengthRef
            ) == .success, let length = (lengthRef as? NSNumber)?.intValue, length <= 0 {
                return nil
            }
        }

        // First try direct pixel-accurate AXBoundsForTextMarkerRange
        var boundsRef: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(
            node,
            axBoundsForTextMarkerRange,
            markerRangeRef,
            &boundsRef
        ) == .success, let boundsRef,
           let rect = validatedAppKitRect(fromAXValue: boundsRef, maxHeight: maxHeight) {
            return rect
        }

        // Fallback when Chromium/WebKit returns a full-window box for a webview marker range:
        // extract the exact start & end AXTextMarkers and resolve their concrete DOM leaf AXUIElements!
        if CFGetTypeID(markerRangeRef) == AXTextMarkerRangeGetTypeID() {
            let markerRange = markerRangeRef as! AXTextMarkerRange
            let startMarker = AXTextMarkerRangeCopyStartMarker(markerRange)
            let endMarker = AXTextMarkerRangeCopyEndMarker(markerRange)
            var unionRect: NSRect?
            for marker in [startMarker, endMarker] {
                var leafRef: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(
                    node,
                    axUIElementForTextMarker,
                    marker,
                    &leafRef
                ) == .success, let leafRef {
                    let leaf = leafRef as! AXUIElement
                    if let leafRect = elementAppKitRect(leaf, maxWidthFraction: 0.85, maxHeightFraction: 0.65) {
                        unionRect = unionRect?.union(leafRect) ?? leafRect
                    }
                }
            }
            if let unionRect {
                return unionRect
            }
        }
        return nil
    }

    /// Bounded shallow BFS inside the frontmost window to locate an active `AXWebArea` or `AXTextArea`
    /// holding a selection (catches Safari/Chrome/Electron windows when outer containers hold focus).
    private static func webAreaSelectionRectInFocusedWindow(maxHeight: CGFloat?) -> NSRect? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid > 0 else {
            return nil
        }
        let appElement = makeAppElement(pid: pid)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let winRef else {
            return nil
        }
        let window = winRef as! AXUIElement
        AXUIElementSetMessagingTimeout(window, axMessagingTimeoutSeconds)

        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        let maxVisited = 24

        while !queue.isEmpty && visited < maxVisited {
            let (node, depth) = queue.removeFirst()
            visited += 1

            var roleRef: CFTypeRef?
            let role = (AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &roleRef) == .success)
                ? (roleRef as? String)
                : nil

            if role == "AXWebArea" || role == (kAXTextAreaRole as String) {
                if let rect = markerRangeBounds(on: node, maxHeight: maxHeight) {
                    return rect
                }
                if let rangeRect = textRangeSelectionRect(on: node, maxHeight: maxHeight, requireNonEmptySelection: true) {
                    return rangeRect
                }
                // Don't descend into thousands of DOM children inside a web area
                continue
            }

            guard depth < 6 else { continue }
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children.prefix(8) {
                    queue.append((child, depth + 1))
                }
            }
        }
        return nil
    }

    // MARK: - Tier 3: Selected Children / Rows / Cells (Finder, Photos, Lists)

    private static func selectedChildrenUnionRect(startingAt element: AXUIElement) -> NSRect? {
        let attributes: [CFString] = [
            kAXSelectedChildrenAttribute as CFString,
            kAXSelectedRowsAttribute as CFString,
            kAXSelectedCellsAttribute as CFString,
        ]

        var current: AXUIElement? = element
        for _ in 0..<6 {
            guard let node = current else { break }
            for attr in attributes {
                var listRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(node, attr, &listRef) == .success,
                      let items = listRef as? [AXUIElement],
                      !items.isEmpty else {
                    continue
                }
                var unionRect: NSRect?
                for child in items.prefix(8) {
                    guard let frame = elementAppKitRect(child, maxWidthFraction: 0.78, maxHeightFraction: 0.65) else {
                        continue
                    }
                    unionRect = unionRect?.union(frame) ?? frame
                }
                if let unionRect {
                    return unionRect
                }
            }
            current = parentElement(of: node)
        }
        return nil
    }

    // MARK: - Tier 4: Compact Focused Control Fallback

    private static func compactFocusedControlRect(_ element: AXUIElement, singleLineOnly: Bool) -> NSRect? {
        guard let rawRect = rawElementAXRect(element) else { return nil }
        if singleLineOnly {
            guard rawRect.height > 10, rawRect.height <= 48,
                  rawRect.width > 20, rawRect.width < 1200 else {
                return nil
            }
            let caretEdge = CGRect(x: rawRect.origin.x, y: rawRect.origin.y, width: min(rawRect.width, 40), height: rawRect.height)
            return convertAXRectToAppKit(caretEdge)
        }
        // Only accept genuinely compact controls (input fields, cards, thumbnails, message bubbles),
        // strictly rejecting full editor panes or whole app windows!
        guard rawRect.height > 10, rawRect.height <= 420,
              rawRect.width > 16, rawRect.width <= 760 else {
            return nil
        }
        return convertAXRectToAppKit(rawRect)
    }

    // MARK: - AX Geometry Helpers

    private static func parentElement(of element: AXUIElement) -> AXUIElement? {
        var parentRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parentRef) == .success,
              let parentRef else {
            return nil
        }
        return (parentRef as! AXUIElement)
    }

    private static func rawElementAXRect(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef else {
            return nil
        }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size),
              size.width > 1, size.height > 1 else {
            return nil
        }
        return CGRect(origin: pos, size: size)
    }

    private static func elementAppKitRect(
        _ element: AXUIElement,
        maxWidthFraction: CGFloat,
        maxHeightFraction: CGFloat
    ) -> NSRect? {
        guard let axRect = rawElementAXRect(element),
              let converted = convertAXRectToAppKit(axRect) else {
            return nil
        }
        guard let screen = screenContaining(point: NSPoint(x: converted.midX, y: converted.midY)) else {
            return nil
        }
        guard converted.width <= screen.frame.width * maxWidthFraction,
              converted.height <= screen.frame.height * maxHeightFraction else {
            return nil
        }
        return converted
    }

    private static func validatedAppKitRect(fromAXValue valueRef: CFTypeRef, maxHeight: CGFloat?) -> NSRect? {
        var axRect = CGRect.zero
        let axValue = valueRef as! AXValue
        guard AXValueGetType(axValue) == .cgRect,
              AXValueGetValue(axValue, .cgRect, &axRect) else {
            return nil
        }

        // Reject bogus zero/empty bounds returned by uninitialized views
        guard axRect.height > 2,
              !(axRect.origin.x == 0 && axRect.origin.y == 0 && axRect.width <= 2) else {
            return nil
        }
        if let maxHeight, axRect.height >= maxHeight {
            return nil
        }

        guard let converted = convertAXRectToAppKit(axRect),
              let screen = screenContaining(point: NSPoint(x: converted.midX, y: converted.midY)) else {
            return nil
        }
        // Reject full-screen/full-window bogus boxes pretending to be a text selection
        if converted.width > screen.frame.width * 0.88 && converted.height > screen.frame.height * 0.72 {
            return nil
        }
        return converted
    }

    private static func screenContaining(point: NSPoint) -> NSScreen? {
        NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) })
    }

    private static func convertAXRectToAppKit(_ axRect: CGRect) -> NSRect? {
        // AX coordinates use the primary screen's top-left corner as (0, 0) with Y growing downward.
        guard let primaryScreen = NSScreen.screens.first(where: { $0.frame.origin == .zero })
            ?? NSScreen.screens.first else {
            return nil
        }
        let primaryHeight = primaryScreen.frame.height
        let appKitY = primaryHeight - axRect.origin.y - axRect.height
        let converted = NSRect(
            x: axRect.origin.x,
            y: appKitY,
            width: max(axRect.width, 2),
            height: axRect.height
        )

        let center = NSPoint(x: converted.midX, y: converted.midY)
        guard screenContaining(point: center) != nil else {
            return nil
        }
        return converted
    }
}
