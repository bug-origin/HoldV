import AppKit
import HoldVCore
import Foundation
import ImageIO
import os
import PDFKit
import UniformTypeIdentifiers

struct CapturedClipboardEvent {
    let payload: CapturedPayload
    let sourceAppBundleID: String?
    let sourceAppName: String?
}

/// Low-power NSPasteboard observer that watches `changeCount` and extracts
/// files/folders, images (PNG/TIFF/JPEG/GIF/WebP/HEIC/vector PDF), rich text (RTF/RTFD/HTML),
/// native NSColor objects, URLs, and plain text while honoring macOS privacy conventions.
final class PasteboardMonitor {
    private let pasteboard: NSPasteboard
    private let logger = Logger(subsystem: "com.holdv.app", category: "Pasteboard")
    private var timer: Timer?
    private var lastChangeCount: Int

    var isPaused: Bool = false
    var preferencesProvider: () -> AppPreferences
    var onCapture: (CapturedClipboardEvent) -> Void

    init(
        pasteboard: NSPasteboard = .general,
        preferencesProvider: @escaping () -> AppPreferences,
        onCapture: @escaping (CapturedClipboardEvent) -> Void
    ) {
        self.pasteboard = pasteboard
        self.lastChangeCount = pasteboard.changeCount
        self.preferencesProvider = preferencesProvider
        self.onCapture = onCapture
    }

    func start() {
        stop()
        lastChangeCount = pasteboard.changeCount
        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollIfNeeded()
            }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        logger.info("Pasteboard monitor started")
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Synchronizes `lastChangeCount` immediately after HoldV writes to the pasteboard.
    func acknowledgeSelfWrite() {
        lastChangeCount = pasteboard.changeCount
    }

    private func pollIfNeeded() {
        let currentCount = pasteboard.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount

        guard !isPaused else { return }

        let types = Set((pasteboard.types ?? []).map(\.rawValue))
        guard !types.isEmpty else { return }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let bundleID = frontApp?.bundleIdentifier
        let appName = frontApp?.localizedName
        let prefs = preferencesProvider()

        let decision = PrivacyPolicy.evaluate(
            pasteboardTypes: types,
            sourceBundleID: bundleID,
            preferences: prefs
        )

        switch decision {
        case .allow:
            break
        case .ignoreSelfWrite:
            return
        case .ignoreConcealedMarker(let marker):
            logger.debug("Skipped sensitive pasteboard marker: \(marker, privacy: .public)")
            return
        case .ignoreApp(let ignored):
            logger.debug("Skipped ignored app: \(ignored, privacy: .public)")
            return
        }

        guard let payload = extractPayload(from: pasteboard, sourceBundleID: bundleID) else { return }
        onCapture(
            CapturedClipboardEvent(
                payload: payload,
                sourceAppBundleID: bundleID,
                sourceAppName: appName
            )
        )
    }

    private func extractPayload(from pb: NSPasteboard, sourceBundleID: String?) -> CapturedPayload? {
        // 1. Local file references (Finder, WeChat, QQ, Lark, Telegram, IDEs, etc.).
        let localPaths = extractLocalFilePaths(from: pb)
        if !localPaths.isEmpty {
            // Chat apps (WeChat, QQ, Lark, etc.) copy images as temporary/container image file URLs.
            // Promote those into first-class persisted `.image` items so thumbnails, previews, and
            // cross-app pasting work reliably even if the source app purges its cache later.
            if localPaths.count == 1,
               let onlyPath = localPaths.first,
               shouldPromoteFileToImage(path: onlyPath, sourceBundleID: sourceBundleID, pasteboard: pb),
               let imagePayload = extractImagePayload(from: pb) ?? extractImagePayload(fromFilePath: onlyPath) {
                return imagePayload
            }

            var totalSize: Int64 = 0
            for path in localPaths {
                let url = URL(fileURLWithPath: path)
                if let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey]),
                   values.isDirectory != true,
                   let size = values.fileSize {
                    totalSize += Int64(size)
                }
            }
            return .files(paths: localPaths, totalByteSize: totalSize)
        }

        // 2. Check plain/rich text availability.
        let plainText = pb.string(forType: .string) ?? pb.string(forType: .URL)
        let rtfData = pb.data(forType: .rtf) ?? extractRTFFromRTFD(pb)
        let htmlData = pb.data(forType: .html)
        let hasSubstantialPlainText = !(plainText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

        // 3. Explicit images (screenshots, browser "Copy Image", Figma/Preview, vector PDFs):
        //    When plain text is absent, prefer image representations first.
        if !hasSubstantialPlainText, let imagePayload = extractImagePayload(from: pb) {
            return imagePayload
        }

        // 4. Native NSColor copied from macOS Color Panel / Keynote / Design apps without text
        if !hasSubstantialPlainText, rtfData == nil,
           let color = NSColor(from: pb)?.usingColorSpace(.sRGB) {
            let desc = ColorDescriptor(
                red: Double(color.redComponent),
                green: Double(color.greenComponent),
                blue: Double(color.blueComponent),
                alpha: Double(color.alphaComponent)
            )
            return .text(plainText: desc.hexString, rtfData: nil, htmlData: nil)
        }

        // 5. Text / Rich Text (handles Numbers/Pages/Keynote/Docs where preview TIFF coexists with RTF/text).
        if hasSubstantialPlainText || rtfData != nil {
            let resolvedPlainText: String
            if let plainText, !plainText.isEmpty {
                resolvedPlainText = plainText
            } else if let rtfData,
                      let attributed = NSAttributedString(rtf: rtfData, documentAttributes: nil) {
                resolvedPlainText = attributed.string
            } else {
                resolvedPlainText = ""
            }

            if !resolvedPlainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || rtfData != nil {
                return .text(plainText: resolvedPlainText, rtfData: rtfData, htmlData: htmlData)
            }
        }

        // 6. Fallback image check (e.g. whitespace-only text accompanied by an image)
        if let imagePayload = extractImagePayload(from: pb) {
            return imagePayload
        }

        return nil
    }

    private func extractLocalFilePaths(from pb: NSPasteboard) -> [String] {
        if let fileURLs = pb.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !fileURLs.isEmpty {
            let paths = fileURLs.filter(\.isFileURL).map(\.path)
            if !paths.isEmpty { return paths }
        }

        // Legacy fallback for older Electron/Java/Carbon apps using NSFilenamesPboardType
        let legacyType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        if let list = pb.propertyList(forType: legacyType) as? [String], !list.isEmpty {
            return list.filter { !$0.isEmpty }
        }

        return []
    }

    private func extractRTFFromRTFD(_ pb: NSPasteboard) -> Data? {
        guard let rtfdData = pb.data(forType: .rtfd),
              let attributed = NSAttributedString(rtfd: rtfdData, documentAttributes: nil) else {
            return nil
        }
        return try? attributed.data(
            from: NSRange(location: 0, length: attributed.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )
    }

    private func shouldPromoteFileToImage(
        path: String,
        sourceBundleID: String?,
        pasteboard: NSPasteboard
    ) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        guard ClipboardItem.imageFileExtensions.contains(ext) else { return false }

        // Never promote explicit Finder file copies so pasting back into Finder preserves file copy semantics.
        if sourceBundleID?.lowercased() == "com.apple.finder" {
            return false
        }

        // App containers, caches, and temp directories (WeChat, QQ, Lark, Telegram, Chrome, etc.)
        if path.contains("/Library/Containers/")
            || path.contains("/Library/Group Containers/")
            || path.contains("/Library/Caches/")
            || path.contains("/Library/Application Support/")
            || path.contains("/var/folders/")
            || path.hasPrefix("/tmp/") {
            return true
        }

        // Non-Finder app that placed both a file URL and raw image data on the pasteboard
        return pasteboard.data(forType: .png) != nil || pasteboard.data(forType: .tiff) != nil
    }

    private func extractImagePayload(fromFilePath path: String) -> CapturedPayload? {
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return rasterizeImageSourceToPNG(source)
    }

    private func extractImagePayload(from pb: NSPasteboard) -> CapturedPayload? {
        // 1. Lossless PNG directly
        if let pngData = pb.data(forType: .png), !pngData.isEmpty {
            let dims = imageDimensions(from: pngData)
            return .image(pngData: pngData, width: dims.width, height: dims.height)
        }

        // 2. Modern encoded image formats (JPEG, WebP, HEIC, GIF)
        let extraImageTypes: [NSPasteboard.PasteboardType] = [
            NSPasteboard.PasteboardType("public.jpeg"),
            NSPasteboard.PasteboardType("org.webmproject.webp"),
            NSPasteboard.PasteboardType("public.heic"),
            NSPasteboard.PasteboardType("com.compuserve.gif")
        ]
        for type in extraImageTypes {
            if let data = pb.data(forType: type),
               !data.isEmpty,
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let payload = rasterizeImageSourceToPNG(source) {
                return payload
            }
        }

        // 3. Classic macOS TIFF
        if let tiffData = pb.data(forType: .tiff),
           let bitmap = NSBitmapImageRep(data: tiffData),
           let pngData = bitmap.representation(using: .png, properties: [:]) {
            return .image(pngData: pngData, width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
        }

        // 4. Vector PDF graphic copied from Illustrator / Keynote / Preview / OmniGraffle
        if let pdfData = pb.data(forType: .pdf),
           let doc = PDFDocument(data: pdfData),
           let page = doc.page(at: 0) {
            let bounds = page.bounds(for: .mediaBox)
            let scale: CGFloat = min(2.0, 1600.0 / max(bounds.width, bounds.height, 1.0))
            let targetSize = NSSize(
                width: max(1, (bounds.width * scale).rounded()),
                height: max(1, (bounds.height * scale).rounded())
            )
            let rendered = page.thumbnail(of: targetSize, for: .mediaBox)
            if let tiff = rendered.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                return .image(pngData: png, width: rep.pixelsWide, height: rep.pixelsHigh)
            }
        }

        return nil
    }

    private func rasterizeImageSourceToPNG(_ source: CGImageSource) -> CapturedPayload? {
        let cgImage: CGImage?
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int,
           max(w, h) > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: max(w, h),
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
        } else {
            cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }

        guard let cgImage else { return nil }

        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutable,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }

        return .image(pngData: mutable as Data, width: cgImage.width, height: cgImage.height)
    }

    private func imageDimensions(from data: Data) -> (width: Int, height: Int) {
        if let rep = NSBitmapImageRep(data: data) {
            return (rep.pixelsWide, rep.pixelsHigh)
        }
        return (0, 0)
    }
}
