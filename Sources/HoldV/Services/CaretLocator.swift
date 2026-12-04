import AppKit
import ApplicationServices
import Foundation

/// Locates the current text insertion caret on screen via macOS Accessibility APIs,
/// converting AX top-left coordinates to AppKit bottom-left screen coordinates.
enum CaretLocator {
    /// Returns the caret rectangle in AppKit global screen coordinates, or `nil` if unavailable.
    static func currentCaretScreenRect() -> NSRect? {
        guard AXIsProcessTrusted() else { return nil }

        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        let focusErr = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard focusErr == .success, let focusedRef else { return nil }
        let focusedElement = focusedRef as! AXUIElement

        // Query selected text range on the focused UI element
        var rangeRef: CFTypeRef?
        let rangeErr = AXUIElementCopyAttributeValue(
            focusedElement,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeRef
        )
        guard rangeErr == .success, let rangeRef else {
            return fallbackElementTopLeftRect(focusedElement)
        }

        // Query screen bounds for that text range
        var boundsRef: CFTypeRef?
        let boundsErr = AXUIElementCopyParameterizedAttributeValue(
            focusedElement,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeRef,
            &boundsRef
        )
        guard boundsErr == .success, let boundsRef else {
            return fallbackElementTopLeftRect(focusedElement)
        }

        var axRect = CGRect.zero
        let axValue = boundsRef as! AXValue
        guard AXValueGetType(axValue) == .cgRect,
              AXValueGetValue(axValue, .cgRect, &axRect) else {
            return nil
        }

        // Reject bogus/empty bounds returned by some non-native or Chromium views
        guard axRect.height > 2,
              axRect.height < 240,
              axRect.width < 1200,
              !(axRect.origin.x == 0 && axRect.origin.y == 0 && axRect.width <= 1) else {
            return nil
        }

        return convertAXRectToAppKit(axRect)
    }

    /// Fallback: if an app exposes a focused text field frame without per-character bounds,
    /// only use it when it's a compact single-line text input (so we never jump to a giant window corner).
    private static func fallbackElementTopLeftRect(_ element: AXUIElement) -> NSRect? {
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
              size.height > 10, size.height <= 48,
              size.width > 20, size.width < 1200 else {
            return nil
        }
        let rect = CGRect(x: pos.x, y: pos.y, width: min(size.width, 40), height: size.height)
        return convertAXRectToAppKit(rect)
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

        // Confirm the resulting rect actually lies on a connected display
        let center = NSPoint(x: converted.midX, y: converted.midY)
        guard NSScreen.screens.contains(where: { NSMouseInRect(center, $0.frame, false) }) else {
            return nil
        }
        return converted
    }
}
