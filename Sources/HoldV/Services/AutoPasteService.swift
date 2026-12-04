import AppKit
import Carbon.HIToolbox
import HoldVCore
import Foundation
import os

enum PasteMode {
    case original
    case plainText
    case copyOnly
}

enum PasteOutcome: Equatable {
    case pasted(plainText: Bool)
    case copiedOnly
    case copiedNeedsAccessibility
}

/// Restores any clipboard entry faithfully back onto NSPasteboard and, when Accessibility
/// permission is granted, dispatches a clean Cmd+V keystroke to the active app.
final class AutoPasteService {
    /// Custom marker stamped onto synthetic Cmd+V events so CommandVInterceptor passes them through instantly.
    static let syntheticEventMarker: Int64 = 0x484C_4456_0001

    private let pasteboard: NSPasteboard
    private let logger = Logger(subsystem: "com.holdv.app", category: "AutoPaste")

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    /// Writes the selected item to NSPasteboard immediately. Returns whether write succeeded.
    @discardableResult
    func writeToPasteboard(
        item: ClipboardItem,
        blobs: BlobStorage,
        asPlainText: Bool
    ) -> Bool {
        pasteboard.clearContents()

        let markerType = NSPasteboard.PasteboardType(PrivacyPolicy.selfWriteMarkerType)

        if asPlainText {
            pasteboard.setString(item.plainText, forType: .string)
            pasteboard.setData(Data([1]), forType: markerType)
            return true
        }

        switch item.kind {
        case .file:
            let urls = item.filePaths.map { URL(fileURLWithPath: $0) as NSURL }
            if !urls.isEmpty {
                pasteboard.writeObjects(urls)
                pasteboard.setData(Data([1]), forType: markerType)
                return true
            }
            pasteboard.setString(item.plainText, forType: .string)
            pasteboard.setData(Data([1]), forType: markerType)
            return true

        case .image:
            guard let key = item.imageBlobKey,
                  let pngData = blobs.loadData(forKey: key) else {
                return false
            }
            pasteboard.setData(pngData, forType: .png)
            if let image = NSImage(data: pngData),
               let tiff = image.tiffRepresentation {
                pasteboard.setData(tiff, forType: .tiff)
            }
            pasteboard.setData(Data([1]), forType: markerType)
            return true

        case .richText:
            if let rtfKey = item.rtfBlobKey, let rtfData = blobs.loadData(forKey: rtfKey) {
                pasteboard.setData(rtfData, forType: .rtf)
            }
            if let htmlKey = item.htmlBlobKey, let htmlData = blobs.loadData(forKey: htmlKey) {
                pasteboard.setData(htmlData, forType: .html)
            }
            pasteboard.setString(item.plainText, forType: .string)
            pasteboard.setData(Data([1]), forType: markerType)
            return true

        case .text, .link, .code, .color:
            pasteboard.setString(item.plainText, forType: .string)
            pasteboard.setData(Data([1]), forType: markerType)
            return true
        }
    }

    /// Writes plain string directly (used for color format copy buttons HEX/RGB/HSL).
    func writeRawString(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let markerType = NSPasteboard.PasteboardType(PrivacyPolicy.selfWriteMarkerType)
        pasteboard.setData(Data([1]), forType: markerType)
    }

    /// Synthesizes Cmd+V after the floating panel yields key focus back to the previous app.
    func sendCommandV(afterDelayMilliseconds delayMs: UInt64 = 40) {
        Task {
            try? await Task.sleep(for: .milliseconds(delayMs))
            Self.postImmediateCommandV()
        }
    }

    static func postImmediateCommandV() {
        guard AccessibilityService.isTrusted else { return }

        let source = CGEventSource(stateID: .combinedSessionState)
        let vKeyCode = CGKeyCode(kVK_ANSI_V)

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
            return
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
        keyUp.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}
