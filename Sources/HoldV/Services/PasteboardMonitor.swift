import AppKit
import HoldVCore
import Foundation
import ImageIO
import os
import PDFKit
import UniformTypeIdentifiers

struct CapturedClipboardEvent: Sendable {
    let payload: CapturedPayload
    let sourceAppBundleID: String?
    let sourceAppName: String?
    let isRemoteHandoff: Bool

    init(
        payload: CapturedPayload,
        sourceAppBundleID: String?,
        sourceAppName: String?,
        isRemoteHandoff: Bool = false
    ) {
        self.payload = payload
        self.sourceAppBundleID = sourceAppBundleID
        self.sourceAppName = sourceAppName
        self.isRemoteHandoff = isRemoteHandoff
    }
}

/// Raw pasteboard snapshot extracted synchronously on `@MainActor` (microseconds),
/// allowing heavy TIFF/JPEG/HEIC/WebP/PDF-to-PNG rasterization to execute completely off the main thread.
private nonisolated enum RawDeferredImageSource: Sendable {
    case pngData(Data)
    case encodedImageData(Data)
    case tiffData(Data)
    case pdfData(Data)
    case imageFilePath(String)
}

private nonisolated enum BackgroundPasteboardImageEncoder {
    @concurrent
    static func encode(_ source: RawDeferredImageSource) async -> CapturedPayload? {
        switch source {
        case .pngData(let data):
            guard !data.isEmpty else { return nil }
            let dims = imageDimensions(from: data)
            return .image(pngData: data, width: dims.width, height: dims.height)

        case .encodedImageData(let data):
            guard !data.isEmpty,
                  let imageSource = CGImageSourceCreateWithData(data as CFData, nil) else {
                return nil
            }
            return rasterizeImageSourceToPNG(imageSource)

        case .tiffData(let data):
            guard !data.isEmpty else { return nil }
            if let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
               let payload = rasterizeImageSourceToPNG(imageSource) {
                return payload
            }
            return nil

        case .pdfData(let data):
            guard let doc = PDFDocument(data: data),
                  let page = doc.page(at: 0) else {
                return nil
            }
            let bounds = page.bounds(for: .mediaBox)
            let scale: CGFloat = min(2.0, 1600.0 / max(bounds.width, bounds.height, 1.0))
            let width = max(1, Int((bounds.width * scale).rounded()))
            let height = max(1, Int((bounds.height * scale).rounded()))
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return nil
            }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.scaleBy(x: CGFloat(width) / max(bounds.width, 1), y: CGFloat(height) / max(bounds.height, 1))
            ctx.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
            page.draw(with: .mediaBox, to: ctx)
            guard let cgImage = ctx.makeImage(),
                  let png = encodeCGImageToPNG(cgImage) else {
                return nil
            }
            return .image(pngData: png, width: cgImage.width, height: cgImage.height)

        case .imageFilePath(let path):
            let url = URL(fileURLWithPath: path)
            guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                return nil
            }
            return rasterizeImageSourceToPNG(imageSource)
        }
    }

    private static func imageDimensions(from data: Data) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return (0, 0)
        }
        let w = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let h = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        return (5...8).contains(orientation) ? (h, w) : (w, h)
    }

    private static func rasterizeImageSourceToPNG(_ source: CGImageSource) -> CapturedPayload? {
        let maxEdgeCap = BackgroundTaskPolicy.maxClipboardRasterPixelDimension
        let targetMaxPixels: Int
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int,
           max(w, h) > 0 {
            targetMaxPixels = min(max(w, h), maxEdgeCap)
        } else {
            targetMaxPixels = maxEdgeCap
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMaxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)

        guard let cgImage, let png = encodeCGImageToPNG(cgImage) else { return nil }
        return .image(pngData: png, width: cgImage.width, height: cgImage.height)
    }

    private static func encodeCGImageToPNG(_ cgImage: CGImage) -> Data? {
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
        return mutable as Data
    }
}

/// Low-power NSPasteboard observer that watches `changeCount` and extracts
/// files/folders, images (PNG/TIFF/JPEG/GIF/WebP/HEIC/vector PDF), rich text (RTF/RTFD/HTML),
/// native NSColor objects, URLs, and plain text while honoring macOS privacy conventions.
/// Heavy image transcoding runs off the main actor so `⌘C` on 4K/5K screenshots never drops a UI frame.
final class PasteboardMonitor {
    private let pasteboard: NSPasteboard
    private let logger = Logger(subsystem: "com.holdv.app", category: "Pasteboard")
    private var timer: Timer?
    private var fastNudgeTask: Task<Void, Never>?
    private var lastChangeCount: Int
    private var encodingGeneration: Int = 0
    private var activeImageTask: Task<Void, Never>?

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
        let timer = Timer(timeInterval: 0.30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollIfNeeded()
            }
        }
        timer.tolerance = 0.08
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        logger.info("Pasteboard monitor started")
    }

    func stop() {
        fastNudgeTask?.cancel()
        fastNudgeTask = nil
        timer?.invalidate()
        timer = nil
        activeImageTask?.cancel()
        activeImageTask = nil
    }

    /// Triggered immediately at `⌘C` / `⌘X` key-down (from CGEventTap) to schedule fast pasteboard
    /// checks (~42ms / ~117ms) instead of waiting for the 300ms idle poll.
    func nudgeFastCheck() {
        guard !isPaused else { return }
        fastNudgeTask?.cancel()
        fastNudgeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(42))
            guard !Task.isCancelled else { return }
            self.pollIfNeeded()
            try? await Task.sleep(for: .milliseconds(75))
            guard !Task.isCancelled else { return }
            self.pollIfNeeded()
        }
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

        let isRemoteHandoff = types.contains("com.apple.is-remote-clipboard")
            || types.contains("com.apple.remote-pasteboard")
            || types.contains("com.apple.continuity.pasteboard")

        let frontApp = NSWorkspace.shared.frontmostApplication
        let bundleID = isRemoteHandoff ? "com.apple.universal-clipboard" : frontApp?.bundleIdentifier
        let appName = isRemoteHandoff
            ? L10n.pick(zh: "附近 Apple 设备", en: "Nearby Apple Device")
            : frontApp?.localizedName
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

        switch extractPayloadOrDeferredImage(from: pasteboard, sourceBundleID: bundleID) {
        case .immediate(let payload):
            onCapture(
                CapturedClipboardEvent(
                    payload: payload,
                    sourceAppBundleID: bundleID,
                    sourceAppName: appName,
                    isRemoteHandoff: isRemoteHandoff
                )
            )
        case .deferredImage(let rawSource, let fallbackFilePaths):
            encodingGeneration &+= 1
            let gen = encodingGeneration
            activeImageTask?.cancel()
            activeImageTask = Task(priority: .userInitiated) { [weak self] in
                if let imagePayload = await BackgroundPasteboardImageEncoder.encode(rawSource) {
                    guard !Task.isCancelled, let self, self.encodingGeneration == gen else { return }
                    self.onCapture(
                        CapturedClipboardEvent(
                            payload: imagePayload,
                            sourceAppBundleID: bundleID,
                            sourceAppName: appName,
                            isRemoteHandoff: isRemoteHandoff
                        )
                    )
                } else if let fallbackFilePaths, !fallbackFilePaths.isEmpty {
                    let size = Self.totalFileSize(for: fallbackFilePaths)
                    guard !Task.isCancelled, let self, self.encodingGeneration == gen else { return }
                    self.onCapture(
                        CapturedClipboardEvent(
                            payload: .files(paths: fallbackFilePaths, totalByteSize: size),
                            sourceAppBundleID: bundleID,
                            sourceAppName: appName,
                            isRemoteHandoff: isRemoteHandoff
                        )
                    )
                }
            }
        case .none:
            break
        }
    }

    private enum ExtractionResult {
        case immediate(CapturedPayload)
        case deferredImage(RawDeferredImageSource, fallbackFilePaths: [String]?)
        case none
    }

    private func extractPayloadOrDeferredImage(from pb: NSPasteboard, sourceBundleID: String?) -> ExtractionResult {
        // 1. Local file references (Finder, WeChat, QQ, Lark, Telegram, IDEs, etc.).
        let localPaths = extractLocalFilePaths(from: pb)
        if !localPaths.isEmpty {
            if localPaths.count == 1,
               let onlyPath = localPaths.first,
               shouldPromoteFileToImage(path: onlyPath, sourceBundleID: sourceBundleID, pasteboard: pb) {
                if let deferred = extractRawImageSource(from: pb) {
                    return .deferredImage(deferred, fallbackFilePaths: localPaths)
                }
                return .deferredImage(.imageFilePath(onlyPath), fallbackFilePaths: localPaths)
            }

            let totalSize = Self.totalFileSize(for: localPaths)
            return .immediate(.files(paths: localPaths, totalByteSize: totalSize))
        }

        // 2. Check available pasteboard types ONCE before querying heavy payloads (avoids triggering lazy promises).
        let availableTypes = Set(pb.types ?? [])
        let plainText: String? = if availableTypes.contains(.string) {
            pb.string(forType: .string)
        } else if availableTypes.contains(.URL) {
            pb.string(forType: .URL)
        } else {
            nil
        }
        let rtfData: Data? = if availableTypes.contains(.rtf) {
            pb.data(forType: .rtf)
        } else if availableTypes.contains(.rtfd) {
            extractRTFFromRTFD(pb)
        } else {
            nil
        }
        let htmlData: Data? = availableTypes.contains(.html) ? pb.data(forType: .html) : nil
        let hasSubstantialPlainText = !(plainText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

        // 3. Explicit images (screenshots, browser "Copy Image", Figma/Preview, vector PDFs):
        if !hasSubstantialPlainText, let rawImage = extractRawImageSource(from: pb, availableTypes: availableTypes) {
            return .deferredImage(rawImage, fallbackFilePaths: nil)
        }

        // 4. Native NSColor copied from macOS Color Panel / Keynote / Design apps without text
        if !hasSubstantialPlainText, rtfData == nil,
           availableTypes.contains(.color),
           let color = NSColor(from: pb)?.usingColorSpace(.sRGB) {
            let desc = ColorDescriptor(
                red: Double(color.redComponent),
                green: Double(color.greenComponent),
                blue: Double(color.blueComponent),
                alpha: Double(color.alphaComponent)
            )
            return .immediate(.text(plainText: desc.hexString, rtfData: nil, htmlData: nil))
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
                return .immediate(.text(plainText: resolvedPlainText, rtfData: rtfData, htmlData: htmlData))
            }
        }

        // 6. Fallback image check
        if let rawImage = extractRawImageSource(from: pb, availableTypes: availableTypes) {
            return .deferredImage(rawImage, fallbackFilePaths: nil)
        }

        return .none
    }

    private static func totalFileSize(for paths: [String]) -> Int64 {
        var totalSize: Int64 = 0
        // Cap synchronous stat work on huge multi-hundred-file Finder copies to keep MainActor snappy
        for path in paths.prefix(256) {
            var st = stat()
            if lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG {
                totalSize += Int64(st.st_size)
            }
        }
        return totalSize
    }

    private func extractLocalFilePaths(from pb: NSPasteboard) -> [String] {
        if let fileURLs = pb.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !fileURLs.isEmpty {
            let paths = fileURLs.filter(\.isFileURL).map(\.path)
            if !paths.isEmpty { return paths }
        }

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

        if sourceBundleID?.lowercased() == "com.apple.finder" {
            return false
        }

        if path.contains("/Library/Containers/")
            || path.contains("/Library/Group Containers/")
            || path.contains("/Library/Caches/")
            || path.contains("/Library/Application Support/")
            || path.contains("/var/folders/")
            || path.hasPrefix("/tmp/") {
            return true
        }

        // Type-only check avoids double-reading multi-MB PNG/TIFF or triggering lazy pasteboard promises.
        let types = Set(pasteboard.types ?? [])
        return types.contains(.png) || types.contains(.tiff)
    }

    private func extractRawImageSource(
        from pb: NSPasteboard,
        availableTypes: Set<NSPasteboard.PasteboardType>? = nil
    ) -> RawDeferredImageSource? {
        let types = availableTypes ?? Set(pb.types ?? [])

        if types.contains(.png), let pngData = pb.data(forType: .png), !pngData.isEmpty {
            return .pngData(pngData)
        }

        let extraImageTypes: [NSPasteboard.PasteboardType] = [
            NSPasteboard.PasteboardType("public.jpeg"),
            NSPasteboard.PasteboardType("org.webmproject.webp"),
            NSPasteboard.PasteboardType("public.heic"),
            NSPasteboard.PasteboardType("com.compuserve.gif")
        ]
        for type in extraImageTypes where types.contains(type) {
            if let data = pb.data(forType: type), !data.isEmpty {
                return .encodedImageData(data)
            }
        }

        if types.contains(.tiff), let tiffData = pb.data(forType: .tiff), !tiffData.isEmpty {
            return .tiffData(tiffData)
        }

        if types.contains(.pdf), let pdfData = pb.data(forType: .pdf), !pdfData.isEmpty {
            return .pdfData(pdfData)
        }

        return nil
    }
}
