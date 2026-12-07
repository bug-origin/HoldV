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
    private let repeatPasteScheduler = RepeatPasteScheduler()

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    /// Cancels any in-flight multi-paste sequence immediately.
    func cancelPendingRepeatPaste() {
        repeatPasteScheduler.cancel()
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

    /// Writes plain string directly (used for color format copy buttons HEX/RGB/HSL and transforms).
    func writeRawString(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let markerType = NSPasteboard.PasteboardType(PrivacyPolicy.selfWriteMarkerType)
        pasteboard.setData(Data([1]), forType: markerType)
    }

    /// Compresses a clipboard image (or local image file) to JPEG and places it onto NSPasteboard.
    /// Returns compressed byte size if successful.
    func writeCompressedImageToPasteboard(
        item: ClipboardItem,
        blobs: BlobStorage,
        maxDimension: CGFloat = 1920,
        quality: CGFloat = 0.80
    ) -> Int64? {
        let sourceData: Data?
        if item.kind == .image, let key = item.imageBlobKey {
            sourceData = blobs.loadData(forKey: key)
        } else if let path = item.singleImageFilePath {
            sourceData = try? Data(contentsOf: URL(fileURLWithPath: path))
        } else {
            sourceData = nil
        }

        guard let sourceData,
              let source = CGImageSourceCreateWithData(sourceData as CFData, nil) else {
            return nil
        }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxDimension),
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let jpegData = rep.representation(
            using: .jpeg,
            properties: [.compressionFactor: quality]
        ) else {
            return nil
        }

        pasteboard.clearContents()
        pasteboard.setData(jpegData, forType: NSPasteboard.PasteboardType("public.jpeg"))
        if let nsImg = NSImage(data: jpegData), let tiff = nsImg.tiffRepresentation {
            pasteboard.setData(tiff, forType: .tiff)
        }
        let markerType = NSPasteboard.PasteboardType(PrivacyPolicy.selfWriteMarkerType)
        pasteboard.setData(Data([1]), forType: markerType)
        return Int64(jpegData.count)
    }

    /// Saves a clipboard image directly to ~/Desktop with a unique, non-overwriting timestamped filename.
    func saveImageToDesktop(item: ClipboardItem, blobs: BlobStorage) -> URL? {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop", isDirectory: true)

        if item.kind == .image, let key = item.imageBlobKey, let data = blobs.loadData(forKey: key) {
            do {
                return try UniqueFileSaver.saveData(data, toDirectory: desktop, prefix: "HoldV", fileExtension: "png")
            } catch {
                logger.error("Failed to save image to Desktop: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }

        if let path = item.singleImageFilePath {
            let src = URL(fileURLWithPath: path)
            do {
                return try UniqueFileSaver.copyFile(at: src, toDirectory: desktop, prefix: "HoldV")
            } catch {
                logger.error("Failed to copy image to Desktop: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        return nil
    }

    /// Converts raw image bytes (from Base64, Data-URI, SVG, or captured video frame) into crisp PNG + TIFF
    /// and writes them onto `NSPasteboard`.
    @discardableResult
    func writeImageDataToPasteboard(_ imageData: Data, isSVG: Bool) -> Bool {
        guard let pngData = Self.rasterizeToPNG(imageData, isSVG: isSVG),
              let nsImg = NSImage(data: pngData) else {
            return false
        }
        pasteboard.clearContents()
        pasteboard.setData(pngData, forType: .png)
        if let tiff = nsImg.tiffRepresentation {
            pasteboard.setData(tiff, forType: .tiff)
        }
        let markerType = NSPasteboard.PasteboardType(PrivacyPolicy.selfWriteMarkerType)
        pasteboard.setData(Data([1]), forType: markerType)
        return true
    }

    /// Saves decoded Base64 / SVG / video-frame image bytes directly to `~/Desktop` with a unique filename.
    func saveRawImageDataToDesktop(
        _ imageData: Data,
        isSVG: Bool,
        suggestedExtension: String = "png",
        prefix: String = "HoldV"
    ) -> URL? {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop", isDirectory: true)
        let outputData: Data
        let ext: String
        if isSVG {
            if let png = Self.rasterizeToPNG(imageData, isSVG: true) {
                outputData = png
                ext = "png"
            } else {
                outputData = imageData
                ext = "svg"
            }
        } else {
            outputData = imageData
            ext = suggestedExtension.isEmpty ? "png" : suggestedExtension
        }
        do {
            return try UniqueFileSaver.saveData(outputData, toDirectory: desktop, prefix: prefix, fileExtension: ext)
        } catch {
            logger.error("Failed to save converted image to Desktop: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Encodes a clipboard image (or single image file) into a `data:image/...;base64,...` URI.
    /// Bounded to `maxBytes` so giant raw images don't freeze target editors.
    func encodeImageAsBase64DataURI(
        item: ClipboardItem,
        blobs: BlobStorage,
        maxBytes: Int = 2_500_000
    ) -> String? {
        let rawData: Data
        let mime: String
        if item.kind == .image, let key = item.imageBlobKey, let data = blobs.loadData(forKey: key) {
            rawData = data
            mime = "image/png"
        } else if let path = item.singleImageFilePath,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: path)) {
            rawData = data
            let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
            mime = switch ext {
            case "jpg", "jpeg": "image/jpeg"
            case "gif": "image/gif"
            case "webp": "image/webp"
            case "svg": "image/svg+xml"
            case "bmp": "image/bmp"
            default: "image/png"
            }
        } else {
            return nil
        }

        guard !rawData.isEmpty, rawData.count <= maxBytes else { return nil }
        return "data:\(mime);base64,\(rawData.base64EncodedString())"
    }

    private static func rasterizeToPNG(_ rawData: Data, isSVG: Bool) -> Data? {
        guard let nsImage = NSImage(data: rawData) else { return nil }
        if !isSVG {
            // Fast path if input is already PNG
            let prefix = [UInt8](rawData.prefix(8))
            if prefix == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] {
                return rawData
            }
            if let tiff = nsImage.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                return png
            }
        }
        // Rasterize SVG (or vector rep) cleanly at 2x Retina scale up to 1600px
        let baseW = max(1, nsImage.size.width)
        let baseH = max(1, nsImage.size.height)
        let scale = min(2.0, 1600.0 / max(baseW, baseH))
        let targetW = max(1, Int((baseW * scale).rounded()))
        let targetH = max(1, Int((baseH * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetW,
            pixelsHigh: targetH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = NSSize(width: targetW, height: targetH)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        nsImage.draw(
            in: NSRect(x: 0, y: 0, width: targetW, height: targetH),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// Synthesizes 1..maxRepeatCount Cmd+V keystrokes after the floating panel yields key focus back to the previous app.
    /// Captures both the target foreground application PID and pasteboard generation up front, and aborts
    /// immediately before any stroke if either changes (e.g., user switches apps or copies new content).
    func sendCommandV(afterDelayMilliseconds delayMs: UInt64 = 40, repeatCount: Int = 1) {
        let guardSnapshot = RepeatPasteGuard(
            expectedAppPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            expectedChangeCount: pasteboard.changeCount
        )

        repeatPasteScheduler.schedule(
            delayNanoseconds: delayMs * 1_000_000,
            intervalNanoseconds: RepeatPastePlan.intervalNanoseconds(for: repeatCount),
            repeatCount: repeatCount,
            guardSnapshot: guardSnapshot,
            currentState: { [weak self] in
                (
                    pid: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                    changeCount: self?.pasteboard.changeCount ?? -1
                )
            },
            onStep: {
                Self.postImmediateCommandV()
            },
            onAborted: { [weak self] idx, total in
                self?.logger.info("Stopped synthetic paste at \(idx)/\(total): target app or pasteboard changed")
            }
        )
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

    /// Synthesizes a clean left-click at top-left CoreGraphics screen coordinates to focus an unfocused
    /// external input box right where the user dropped a dragged text item.
    static func postLeftClick(at cgPoint: CGPoint) {
        guard AccessibilityService.isTrusted else { return }
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let mouseDown = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseDown,
            mouseCursorPosition: cgPoint,
            mouseButton: .left
        ),
        let mouseUp = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseUp,
            mouseCursorPosition: cgPoint,
            mouseButton: .left
        ) else {
            return
        }
        mouseDown.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
        mouseUp.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
        mouseDown.post(tap: .cghidEventTap)
        mouseUp.post(tap: .cghidEventTap)
    }
}
