import AppKit
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import HoldVCore
import ImageIO
import os
import UniformTypeIdentifiers
import Vision

/// Visual redaction style for Smart Privacy Redact.
nonisolated enum RedactionStyle: String, CaseIterable, Sendable {
    case frostedGlass
    case pixelMosaic

    var title: String {
        switch self {
        case .frostedGlass:
            L10n.pick(zh: "毛玻璃", en: "Frost")
        case .pixelMosaic:
            L10n.pick(zh: "像素", en: "Pixel")
        }
    }
}

/// Source image locator for offline Vision Magic Wand operations (works on both clipboard blobs and image files).
nonisolated struct ImageMagicSource: Sendable {
    let cacheKey: String
    let fileURL: URL
}

/// One detected face or sensitive text box ready for live GPU redaction and selective toggling.
nonisolated struct RedactionRegion: Identifiable, Equatable, Sendable {
    let id: UUID
    let category: RedactionCategory
    /// Pixel-space rectangle in CoreImage coordinates (origin at bottom-left, matching `CIImage.extent`).
    let ciRect: CGRect
    /// Normalized rectangle in top-left SwiftUI display coordinates (`0...1`) for interactive hit-testing if needed.
    let normalizedTopLeftRect: CGRect
}

/// Lightweight normalized Vision rect (`0...1`, origin bottom-left) cached at copy time (~40 bytes/span, zero bitmaps).
nonisolated struct PreDetectedRedactionSpan: Sendable {
    let category: RedactionCategory
    let normalizedVisionRect: CGRect
}

/// Cached Neural Engine foreground subject mask for instant `<15ms` Cutout ↔ Die-Cut Sticker toggling.
nonisolated final class SubjectLiftArtifact: @unchecked Sendable {
    let sourceImage: CIImage
    let maskImage: CIImage
    /// Tight bounding box of the foreground subject in `sourceImage` coordinates (origin bottom-left).
    let subjectBounds: CGRect
    let imageExtent: CGRect

    init(sourceImage: CIImage, maskImage: CIImage, subjectBounds: CGRect, imageExtent: CGRect) {
        self.sourceImage = sourceImage
        self.maskImage = maskImage
        self.subjectBounds = subjectBounds
        self.imageExtent = imageExtent
    }
}

/// Cached Vision Face + Sensitive OCR detection result for instant `<15ms` Frosted ↔ Pixel & scope re-rendering.
nonisolated final class RedactionArtifact: @unchecked Sendable {
    let sourceImage: CIImage
    let imageExtent: CGRect
    let regions: [RedactionRegion]

    var faceCount: Int { regions.filter { $0.category == .face }.count }
    var textCount: Int { regions.filter { !$0.category.isFace }.count }

    init(sourceImage: CIImage, imageExtent: CGRect, regions: [RedactionRegion]) {
        self.sourceImage = sourceImage
        self.imageExtent = imageExtent
        self.regions = regions
    }
}

/// Thread-safe on-demand PNG encoder cache so live filter/preset previews skip 200-450ms full PNG
/// compression until the user actually copies, pastes, drags, or saves the rendered image.
nonisolated final class LazyPNGDataStore: @unchecked Sendable {
    private let state: OSAllocatedUnfairLock<(cached: Data?, producer: (@Sendable () -> Data)?)>

    init(eagerData: Data) {
        self.state = OSAllocatedUnfairLock(initialState: (eagerData, nil))
    }

    init(producer: @escaping @Sendable () -> Data) {
        self.state = OSAllocatedUnfairLock(initialState: (nil, producer))
    }

    func resolve() -> Data {
        let fast = state.withLock { $0.cached }
        if let fast { return fast }
        let producer = state.withLock { $0.producer }
        let encoded = producer?() ?? Data()
        state.withLock { box in
            if box.cached == nil {
                box.cached = encoded
                box.producer = nil
            }
        }
        return state.withLock { $0.cached } ?? encoded
    }
}

/// Rendered Magic Wand output ready for instant live preview, Desktop save, and lossless transparent PNG paste.
nonisolated struct ImageMagicRenderedResult: Sendable {
    let previewImage: NSImage
    /// Soft alpha-only silhouette outline aligned 1:1 with `previewImage` for Apple Photos–style Lift Subject contour glow.
    let contourImage: NSImage?
    private let pngStore: LazyPNGDataStore
    let pixelWidth: Int
    let pixelHeight: Int
    let actionLabel: String
    let desktopPrefix: String

    var pngData: Data {
        pngStore.resolve()
    }

    init(
        previewImage: NSImage,
        contourImage: NSImage?,
        pngData: Data,
        pixelWidth: Int,
        pixelHeight: Int,
        actionLabel: String,
        desktopPrefix: String
    ) {
        self.previewImage = previewImage
        self.contourImage = contourImage
        self.pngStore = LazyPNGDataStore(eagerData: pngData)
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.actionLabel = actionLabel
        self.desktopPrefix = desktopPrefix
    }

    init(
        previewImage: NSImage,
        contourImage: NSImage?,
        lazyPNGProvider: @escaping @Sendable () -> Data,
        pixelWidth: Int,
        pixelHeight: Int,
        actionLabel: String,
        desktopPrefix: String
    ) {
        self.previewImage = previewImage
        self.contourImage = contourImage
        self.pngStore = LazyPNGDataStore(producer: lazyPNGProvider)
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.actionLabel = actionLabel
        self.desktopPrefix = desktopPrefix
    }
}

nonisolated enum SubjectLiftOutcome: Sendable {
    case ready(SubjectLiftArtifact)
    case noSubjectFound
    case failed
}

/// 100% offline, zero-model-download macOS 14+ Vision + CoreImage Metal Magic Wand engine:
/// 1. Foreground Subject Cutout & Hand-Journal Die-Cut Sticker (`VNGenerateForegroundInstanceMaskRequest`)
/// 2. Smart Screenshot Privacy Redaction (`VNDetectFaceRectanglesRequest` + surgical word-level `VNRecognizeTextRequest` + `PrivacyRedactionDetector`)
final class ImageMagicService {
    static let shared = ImageMagicService()

    /// Dedicated serial Vision queue so Neural Engine synchronous calls never block MainActor or Swift's cooperative pool.
    private nonisolated static let visionQueue = DispatchQueue(label: "com.holdv.vision.magic", qos: .userInitiated)
    private nonisolated static let ciContext: CIContext = {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CIContext(options: [
            .workingColorSpace: colorSpace,
            .outputColorSpace: colorSpace,
            .useSoftwareRenderer: false,
            .highQualityDownsample: true
        ])
    }()

    /// Shared GPU-backed CIContext to avoid duplicate Metal heap allocations.
    nonisolated static var sharedCIContext: CIContext { ciContext }

    private nonisolated final class PreDetectedSpansBox: @unchecked Sendable {
        let spans: [PreDetectedRedactionSpan]
        init(_ spans: [PreDetectedRedactionSpan]) { self.spans = spans }
    }

    private let liftCache = NSCache<NSString, SubjectLiftArtifact>()
    private let redactCache = NSCache<NSString, RedactionArtifact>()
    /// Zero-bitmap normalized redaction coordinates seeded at copy time (~40 bytes/span) so Quick Peek skips duplicate Vision OCR/Face passes.
    private nonisolated(unsafe) let preDetectedSpansCache = NSCache<NSString, PreDetectedSpansBox>()

    private init() {
        liftCache.countLimit = 6
        liftCache.totalCostLimit = 96 * 1024 * 1024
        redactCache.countLimit = 6
        redactCache.totalCostLimit = 64 * 1024 * 1024
        preDetectedSpansCache.countLimit = 48
    }

    /// Releases heavy `CIImage`/mask bitmap caches (~160 MB ceiling) during idle or OS memory pressure
    /// while preserving lightweight zero-bitmap `preDetectedSpansCache` coordinates.
    func trimHeavyCaches() {
        liftCache.removeAllObjects()
        redactCache.removeAllObjects()
    }

    private static func estimatedByteCost(for extent: CGRect, layerCount: Int) -> Int {
        let pixels = max(1, Int(extent.width.rounded()) * Int(extent.height.rounded()))
        return pixels * 4 * max(1, layerCount)
    }

    /// Seeds lightweight normalized redaction coordinates from the copy-time Vision pass (zero bitmaps retained).
    nonisolated func seedPreDetectedRedactionSpans(_ spans: [PreDetectedRedactionSpan], forKey key: String) {
        preDetectedSpansCache.setObject(PreDetectedSpansBox(spans), forKey: key as NSString)
    }

    /// Returns true when copy-time Vision already proved this image contains zero faces and zero sensitive PII,
    /// allowing Quick Peek auto-redaction to short-circuit in `<0.01ms` with zero disk I/O.
    nonisolated func hasPreDetectedNoRedactionRegions(forKey key: String) -> Bool {
        guard let box = preDetectedSpansCache.object(forKey: key as NSString) else { return false }
        return box.spans.isEmpty
    }

    /// Extracts normalized Vision redaction coordinates from already-completed Vision face + OCR observations (`<0.8ms` CPU).
    nonisolated static func extractNormalizedRedactionSpans(
        faces: [VNFaceObservation],
        textObservations: [VNRecognizedTextObservation]
    ) -> [PreDetectedRedactionSpan] {
        var spans: [PreDetectedRedactionSpan] = []

        for face in faces {
            let box = face.boundingBox
            guard box.width >= 0.02, box.height >= 0.02 else { continue }
            spans.append(PreDetectedRedactionSpan(category: .face, normalizedVisionRect: box))
        }

        let sortedTextObs = textObservations.sorted { lhs, rhs in
            if abs(lhs.boundingBox.midY - rhs.boundingBox.midY) > 0.015 {
                return lhs.boundingBox.midY > rhs.boundingBox.midY
            }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }

        var previousLine: String? = nil
        for obs in sortedTextObs {
            guard let candidate = obs.topCandidates(1).first else { continue }
            let line = candidate.string
            let detected = PrivacyRedactionDetector.detectSpans(in: line, previousLineContext: previousLine)
            previousLine = line

            for span in detected {
                let normBox: CGRect
                if let subBox = try? candidate.boundingBox(for: span.range)?.boundingBox,
                   subBox.width > 0.001, subBox.height > 0.001 {
                    normBox = subBox
                } else {
                    normBox = obs.boundingBox
                }
                spans.append(PreDetectedRedactionSpan(category: span.category, normalizedVisionRect: normBox))
            }
        }
        return spans
    }

    // MARK: - 1. Foreground Subject Cutout & Sticker

    func cachedSubjectLift(forKey key: String) -> SubjectLiftArtifact? {
        liftCache.object(forKey: key as NSString)
    }

    func extractSubjectLift(from source: ImageMagicSource) async -> SubjectLiftOutcome {
        if let cached = liftCache.object(forKey: source.cacheKey as NSString) {
            return .ready(cached)
        }

        let outcome: SubjectLiftOutcome = await withCheckedContinuation { continuation in
            Self.visionQueue.async {
                let result = Self.performSubjectLiftSync(fileURL: source.fileURL)
                continuation.resume(returning: result)
            }
        }

        if case .ready(let artifact) = outcome {
            let cost = Self.estimatedByteCost(for: artifact.imageExtent, layerCount: 2)
            liftCache.setObject(artifact, forKey: source.cacheKey as NSString, cost: cost)
        }
        return outcome
    }

    func renderSubjectCutout(
        artifact: SubjectLiftArtifact,
        stickerBorder: Bool
    ) async -> ImageMagicRenderedResult? {
        await withCheckedContinuation { continuation in
            Self.visionQueue.async {
                let rendered = Self.compositeCutoutSync(artifact: artifact, stickerBorder: stickerBorder)
                continuation.resume(returning: rendered)
            }
        }
    }

    // MARK: - 2. Smart Screenshot Privacy Redaction

    func cachedRedaction(forKey key: String) -> RedactionArtifact? {
        redactCache.object(forKey: key as NSString)
    }

    func analyzeRedaction(from source: ImageMagicSource) async -> RedactionArtifact? {
        if let cached = redactCache.object(forKey: source.cacheKey as NSString) {
            return cached
        }

        // Fast path: reuse copy-time pre-detected Vision coordinates (skips duplicate Vision OCR + Face pass -> 20x faster!)
        let preDetected = preDetectedSpansCache.object(forKey: source.cacheKey as NSString)?.spans

        let artifact: RedactionArtifact? = await withCheckedContinuation { continuation in
            Self.visionQueue.async {
                let result: RedactionArtifact?
                if let preDetected {
                    result = Self.buildRedactionArtifactFromPreDetected(fileURL: source.fileURL, spans: preDetected)
                } else {
                    result = Self.performRedactionAnalysisSync(fileURL: source.fileURL)
                }
                continuation.resume(returning: result)
            }
        }

        if let artifact {
            let cost = Self.estimatedByteCost(for: artifact.imageExtent, layerCount: 1)
            redactCache.setObject(artifact, forKey: source.cacheKey as NSString, cost: cost)
        }
        return artifact
    }

    func renderRedactedImage(
        artifact: RedactionArtifact,
        style: RedactionStyle,
        includeFaces: Bool,
        includeText: Bool
    ) async -> ImageMagicRenderedResult? {
        await withCheckedContinuation { continuation in
            Self.visionQueue.async {
                let rendered = Self.compositeRedactionSync(
                    artifact: artifact,
                    style: style,
                    includeFaces: includeFaces,
                    includeText: includeText
                )
                continuation.resume(returning: rendered)
            }
        }
    }

    /// Generates a concise localized summary of active redacted regions (e.g. "2 人脸 · 1 手机号 · 1 密钥").
    static func summaryText(
        for regions: [RedactionRegion],
        includeFaces: Bool,
        includeText: Bool
    ) -> String {
        let active = regions.filter { region in
            region.category.isFace ? includeFaces : includeText
        }
        guard !active.isEmpty else {
            return L10n.pick(zh: "未勾选打码区域", en: "No regions selected")
        }

        var counts: [RedactionCategory: Int] = [:]
        for region in active {
            counts[region.category, default: 0] += 1
        }

        let order: [RedactionCategory] = [.face, .phone, .email, .secret, .otp, .idCard, .bankCard, .ipAddress]
        let parts: [String] = order.compactMap { cat in
            guard let n = counts[cat], n > 0 else { return nil }
            return "\(n) \(cat.displayName)"
        }
        return parts.prefix(3).joined(separator: " · ")
    }

    // MARK: - Private Synchronous Vision & CoreImage Metal Workers

    private nonisolated static func loadOrientedCGImage(from url: URL, maxPixels: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let rawW = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let rawH = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let orientationRaw = props?[kCGImagePropertyOrientation] as? UInt32 ?? 1

        // If already within budget and upright, decode full fidelity directly (preserves exact alpha!)
        if rawW > 0, rawH > 0, max(rawW, rawH) <= maxPixels, orientationRaw == 1,
           let direct = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            return direct
        }

        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    private nonisolated static func performSubjectLiftSync(fileURL: URL) -> SubjectLiftOutcome {
        autoreleasepool {
            guard let cgImage = loadOrientedCGImage(from: fileURL, maxPixels: 2048) else {
                return .failed
            }

            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return .failed
            }

            guard let observation = request.results?.first,
                  !observation.allInstances.isEmpty else {
                return .noSubjectFound
            }

            let maskBuffer: CVPixelBuffer
            do {
                maskBuffer = try observation.generateScaledMaskForImage(
                    forInstances: observation.allInstances,
                    from: handler
                )
            } catch {
                return .failed
            }

            let sourceCI = CIImage(cgImage: cgImage)
            var maskCI = CIImage(cvPixelBuffer: maskBuffer)
            let extent = sourceCI.extent

            // Ensure mask aligns pixel-for-pixel with sourceCI extent
            if maskCI.extent.width > 0 && maskCI.extent.height > 0 && maskCI.extent != extent {
                let sx = extent.width / maskCI.extent.width
                let sy = extent.height / maskCI.extent.height
                maskCI = maskCI
                    .transformed(by: CGAffineTransform(translationX: -maskCI.extent.origin.x, y: -maskCI.extent.origin.y))
                    .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                    .cropped(to: extent)
            }

            guard let tightBounds = computeForegroundBounds(maskBuffer: maskBuffer, targetExtent: extent) else {
                return .noSubjectFound
            }

            return .ready(
                SubjectLiftArtifact(
                    sourceImage: sourceCI,
                    maskImage: maskCI,
                    subjectBounds: tightBounds,
                    imageExtent: extent
                )
            )
        }
    }

    /// Scans the float32 foreground mask pixel buffer directly to compute the exact tight subject bounding box
    /// in CoreImage bottom-left coordinates (O(pixels) strided scan, <2ms on Apple Silicon!).
    private nonisolated static func computeForegroundBounds(
        maskBuffer: CVPixelBuffer,
        targetExtent: CGRect
    ) -> CGRect? {
        CVPixelBufferLockBaseAddress(maskBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(maskBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(maskBuffer)
        let height = CVPixelBufferGetHeight(maskBuffer)
        guard width > 0, height > 0, let baseAddress = CVPixelBufferGetBaseAddress(maskBuffer) else {
            return nil
        }

        let bytesPerRow = CVPixelBufferGetBytesPerRow(maskBuffer)
        let format = CVPixelBufferGetPixelFormatType(maskBuffer)
        let step = max(1, min(width, height) / 512)

        var minX = width
        var maxX = -1
        var minYTop = height
        var maxYTop = -1

        if format == kCVPixelFormatType_OneComponent32Float {
            for y in stride(from: 0, to: height, by: step) {
                let row = baseAddress.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float32.self)
                for x in stride(from: 0, to: width, by: step) {
                    if row[x] > 0.14 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minYTop { minYTop = y }
                        if y > maxYTop { maxYTop = y }
                    }
                }
            }
        } else {
            for y in stride(from: 0, to: height, by: step) {
                let row = baseAddress.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
                for x in stride(from: 0, to: width, by: step) {
                    if row[x] > 36 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minYTop { minYTop = y }
                        if y > maxYTop { maxYTop = y }
                    }
                }
            }
        }

        guard maxX >= minX, maxYTop >= minYTop else { return nil }

        // Expand slightly by step to account for strided scan, then convert top-left CVPixelBuffer Y -> bottom-left CoreImage Y
        let sx = targetExtent.width / CGFloat(width)
        let sy = targetExtent.height / CGFloat(height)

        let left = max(0, CGFloat(minX - step) * sx)
        let right = min(targetExtent.width, CGFloat(maxX + step + 1) * sx)
        let topFromTop = max(0, CGFloat(minYTop - step) * sy)
        let bottomFromTop = min(targetExtent.height, CGFloat(maxYTop + step + 1) * sy)

        let ciMinY = max(0, targetExtent.height - bottomFromTop)
        let ciMaxY = min(targetExtent.height, targetExtent.height - topFromTop)

        let rect = CGRect(x: left, y: ciMinY, width: max(1, right - left), height: max(1, ciMaxY - ciMinY))
        // Ignore microscopic noise (< 0.15% of image area)
        guard rect.width * rect.height >= targetExtent.width * targetExtent.height * 0.0015 else {
            return nil
        }
        return rect.integral
    }

    private nonisolated static func compositeCutoutSync(
        artifact: SubjectLiftArtifact,
        stickerBorder: Bool
    ) -> ImageMagicRenderedResult? {
        // 1. Cut foreground subject onto pure transparent canvas
        let blendFilter = CIFilter.blendWithMask()
        blendFilter.inputImage = artifact.sourceImage
        blendFilter.backgroundImage = CIImage.empty()
        blendFilter.maskImage = artifact.maskImage
        guard let cutoutCI = blendFilter.outputImage else { return nil }

        let subjectDim = min(artifact.subjectBounds.width, artifact.subjectBounds.height)
        let finalCI: CIImage
        let renderRect: CGRect
        let contourSourceMask: CIImage

        if stickerBorder {
            // Smooth Apple Messages / Hand-Journal Die-Cut White Sticker Border + Realistic Soft Paper Shadow!
            let borderRadius = min(max((subjectDim * 0.036).rounded(), 9.0), 30.0)
            let shadowBlur = max(6.0, borderRadius * 0.72)
            let shadowOffsetY = -max(3.0, borderRadius * 0.28)
            let pad = ceil(borderRadius + shadowBlur * 2.0 + 10.0)

            let canvasRect = artifact.subjectBounds.insetBy(dx: -pad, dy: -pad).integral

            // Embed mask inside transparent padded canvas so morphological dilation never hits image edge clipping!
            let paddedMask = artifact.maskImage
                .cropped(to: artifact.imageExtent)
                .composited(over: CIImage(color: .black).cropped(to: canvasRect))
                .cropped(to: canvasRect)

            // Dilate mask symmetrically using CIMorphologyMaximum, then gently round & anti-alias corners
            let dilate = CIFilter.morphologyMaximum()
            dilate.inputImage = paddedMask
            dilate.radius = Float(borderRadius)
            guard let dilated = dilate.outputImage else { return nil }

            let smoothBlur = CIFilter.gaussianBlur()
            smoothBlur.inputImage = dilated.clampedToExtent()
            smoothBlur.radius = Float(max(1.8, borderRadius * 0.18))
            guard let smoothed = smoothBlur.outputImage?.cropped(to: canvasRect) else { return nil }

            // Convert smoothed luminance into a crisp, clamped [0, 1] anti-aliased alpha silhouette:
            // alpha = clamp((R - 0.34) * 5.2, 0, 1)
            let whiteBorderFilter = CIFilter.colorMatrix()
            whiteBorderFilter.inputImage = smoothed
            whiteBorderFilter.rVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            whiteBorderFilter.gVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            whiteBorderFilter.bVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            whiteBorderFilter.aVector = CIVector(x: 5.2, y: 0, z: 0, w: 0)
            whiteBorderFilter.biasVector = CIVector(x: 1.0, y: 1.0, z: 1.0, w: -1.76)

            let clampFilter = CIFilter.colorClamp()
            clampFilter.inputImage = whiteBorderFilter.outputImage
            clampFilter.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
            clampFilter.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)

            guard let clampedAlphaMask = clampFilter.outputImage?.cropped(to: canvasRect) else { return nil }
            let whiteFill = CIImage(color: CIColor(red: 0.995, green: 0.995, blue: 0.992, alpha: 1.0)).cropped(to: canvasRect)
            let stickerOutlineFilter = CIFilter.blendWithAlphaMask()
            stickerOutlineFilter.inputImage = whiteFill
            stickerOutlineFilter.backgroundImage = CIImage.empty()
            stickerOutlineFilter.maskImage = clampedAlphaMask
            guard let whiteOutlineCI = stickerOutlineFilter.outputImage?.cropped(to: canvasRect) else { return nil }

            // Soft die-cut paper drop shadow behind the white outline
            let shadowColorFilter = CIFilter.colorMatrix()
            shadowColorFilter.inputImage = whiteOutlineCI
            shadowColorFilter.rVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            shadowColorFilter.gVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            shadowColorFilter.bVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            shadowColorFilter.aVector = CIVector(x: 0, y: 0, z: 0, w: 0.28)
            shadowColorFilter.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)

            let shadowBlurFilter = CIFilter.gaussianBlur()
            shadowBlurFilter.inputImage = (shadowColorFilter.outputImage ?? whiteOutlineCI)
                .transformed(by: CGAffineTransform(translationX: 0, y: shadowOffsetY))
            shadowBlurFilter.radius = Float(shadowBlur)
            let shadowCI = (shadowBlurFilter.outputImage ?? CIImage.empty()).cropped(to: canvasRect)

            // Composite: Soft Paper Shadow -> Smooth White Die-Cut Border -> Crisp Cutout Subject
            let withOutline = cutoutCI.composited(over: whiteOutlineCI)
            finalCI = withOutline.composited(over: shadowCI).cropped(to: canvasRect)
            renderRect = canvasRect
            contourSourceMask = smoothed
        } else {
            let pad = max(8.0, (subjectDim * 0.035).rounded())
            let cropRect = artifact.subjectBounds
                .insetBy(dx: -pad, dy: -pad)
                .intersection(artifact.imageExtent)
                .integral
            renderRect = cropRect.isEmpty ? artifact.imageExtent : cropRect
            finalCI = cutoutCI.cropped(to: renderRect)
            contourSourceMask = artifact.maskImage
                .cropped(to: artifact.imageExtent)
                .composited(over: CIImage(color: .black).cropped(to: renderRect))
                .cropped(to: renderRect)
        }

        guard let cgOut = ciContext.createCGImage(finalCI, from: renderRect) else {
            return nil
        }

        let contour = makeSubjectContourImage(silhouetteMask: contourSourceMask, renderRect: renderRect)
        let preview = NSImage(cgImage: cgOut, size: NSSize(width: cgOut.width, height: cgOut.height))
        let label = stickerBorder
            ? L10n.pick(zh: "贴纸 PNG", en: "Sticker PNG")
            : L10n.pick(zh: "抠图 PNG", en: "Cutout PNG")
        return ImageMagicRenderedResult(
            previewImage: preview,
            contourImage: contour,
            lazyPNGProvider: { ImageMagicService.encodePNG(cgImage: cgOut) ?? Data() },
            pixelWidth: cgOut.width,
            pixelHeight: cgOut.height,
            actionLabel: label,
            desktopPrefix: stickerBorder ? "HoldV-Sticker" : "HoldV-Cutout"
        )
    }

    /// Generates a fast (<3ms) alpha-transparent white silhouette contour aligned 1:1 with `renderRect`
    /// so SwiftUI can sweep an authentic Apple Photos–style luminous contour glow along the exact lifted subject edge.
    private nonisolated static func makeSubjectContourImage(
        silhouetteMask: CIImage,
        renderRect: CGRect
    ) -> NSImage? {
        guard renderRect.width > 4, renderRect.height > 4 else { return nil }
        let maxSide = max(renderRect.width, renderRect.height)
        let scale = min(1.0, 520.0 / maxSide)

        let normalized = silhouetteMask
            .cropped(to: renderRect)
            .transformed(by: CGAffineTransform(translationX: -renderRect.origin.x, y: -renderRect.origin.y))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let scaledRect = CGRect(
            x: 0,
            y: 0,
            width: max(4, (renderRect.width * scale).rounded()),
            height: max(4, (renderRect.height * scale).rounded())
        )
        let padded = normalized
            .composited(over: CIImage(color: .black).cropped(to: scaledRect))
            .cropped(to: scaledRect)

        let outerFilter = CIFilter.morphologyMaximum()
        outerFilter.inputImage = padded
        outerFilter.radius = 4.2
        guard let outer = outerFilter.outputImage?.cropped(to: scaledRect) else { return nil }

        let innerFilter = CIFilter.morphologyMinimum()
        innerFilter.inputImage = padded
        innerFilter.radius = 1.6
        guard let inner = innerFilter.outputImage?.cropped(to: scaledRect) else { return nil }

        let diffFilter = CIFilter.differenceBlendMode()
        diffFilter.inputImage = outer
        diffFilter.backgroundImage = inner
        guard let ring = diffFilter.outputImage?.cropped(to: scaledRect) else { return nil }

        let blurFilter = CIFilter.gaussianBlur()
        blurFilter.inputImage = ring.clampedToExtent()
        blurFilter.radius = 1.6
        guard let softRing = blurFilter.outputImage?.cropped(to: scaledRect) else { return nil }

        // Map ring luminance -> pure alpha [0, 1]
        let alphaMatrix = CIFilter.colorMatrix()
        alphaMatrix.inputImage = softRing
        alphaMatrix.rVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        alphaMatrix.gVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        alphaMatrix.bVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        alphaMatrix.aVector = CIVector(x: 2.8, y: 0, z: 0, w: 0)
        alphaMatrix.biasVector = CIVector(x: 1, y: 1, z: 1, w: -0.04)

        let clamp = CIFilter.colorClamp()
        clamp.inputImage = alphaMatrix.outputImage
        clamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        clamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)

        guard let clampedMask = clamp.outputImage?.cropped(to: scaledRect) else { return nil }
        let whiteFill = CIImage(color: .white).cropped(to: scaledRect)
        let alphaBlend = CIFilter.blendWithAlphaMask()
        alphaBlend.inputImage = whiteFill
        alphaBlend.backgroundImage = CIImage.empty()
        alphaBlend.maskImage = clampedMask

        guard let outCI = alphaBlend.outputImage?.cropped(to: scaledRect),
              let cg = ciContext.createCGImage(outCI, from: scaledRect) else {
            return nil
        }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private nonisolated static func buildRedactionArtifactFromPreDetected(
        fileURL: URL,
        spans: [PreDetectedRedactionSpan]
    ) -> RedactionArtifact? {
        autoreleasepool {
            guard let cgImage = loadOrientedCGImage(from: fileURL, maxPixels: 2400) else {
                return nil
            }
            let width = CGFloat(cgImage.width)
            let height = CGFloat(cgImage.height)
            guard width > 4, height > 4 else { return nil }
            let imageBounds = CGRect(x: 0, y: 0, width: width, height: height)
            let regions = projectRedactionRegions(from: spans, imageBounds: imageBounds)
            let sourceCI = CIImage(cgImage: cgImage)
            return RedactionArtifact(
                sourceImage: sourceCI,
                imageExtent: sourceCI.extent,
                regions: regions
            )
        }
    }

    private nonisolated static func projectRedactionRegions(
        from spans: [PreDetectedRedactionSpan],
        imageBounds: CGRect
    ) -> [RedactionRegion] {
        let width = imageBounds.width
        let height = imageBounds.height
        var regions: [RedactionRegion] = []
        regions.reserveCapacity(spans.count)

        for span in spans {
            let box = span.normalizedVisionRect
            let rawRect = CGRect(
                x: box.origin.x * width,
                y: box.origin.y * height,
                width: box.size.width * width,
                height: box.size.height * height
            )
            let padX = span.category.isFace ? rawRect.width * 0.14 : max(4.0, rawRect.height * 0.22)
            let padY = span.category.isFace ? rawRect.height * 0.18 : max(3.0, rawRect.height * 0.20)
            let padded = rawRect.insetBy(dx: -padX, dy: -padY).intersection(imageBounds).integral
            guard padded.width >= 6, padded.height >= 6 else { continue }
            regions.append(
                RedactionRegion(
                    id: UUID(),
                    category: span.category,
                    ciRect: padded,
                    normalizedTopLeftRect: normalizedTopLeft(fromCIRect: padded, imageSize: imageBounds.size)
                )
            )
        }
        return regions
    }

    private nonisolated static func performRedactionAnalysisSync(fileURL: URL) -> RedactionArtifact? {
        autoreleasepool {
            guard let cgImage = loadOrientedCGImage(from: fileURL, maxPixels: 2400) else {
                return nil
            }

            let width = CGFloat(cgImage.width)
            let height = CGFloat(cgImage.height)
            guard width > 4, height > 4 else { return nil }

            let faceRequest = VNDetectFaceRectanglesRequest()
            let textRequest = VNRecognizeTextRequest()
            textRequest.recognitionLevel = .accurate
            // Disable language correction & 18-language auto-detection so API keys, emails, IPs, and phones are faster & unaltered
            textRequest.usesLanguageCorrection = false
            textRequest.automaticallyDetectsLanguage = false
            textRequest.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([faceRequest, textRequest])
            } catch {
                return nil
            }

            let imageBounds = CGRect(x: 0, y: 0, width: width, height: height)
            let spans = extractNormalizedRedactionSpans(
                faces: faceRequest.results ?? [],
                textObservations: textRequest.results ?? []
            )
            let regions = projectRedactionRegions(from: spans, imageBounds: imageBounds)

            let sourceCI = CIImage(cgImage: cgImage)
            return RedactionArtifact(
                sourceImage: sourceCI,
                imageExtent: sourceCI.extent,
                regions: regions
            )
        }
    }

    private nonisolated static func compositeRedactionSync(
        artifact: RedactionArtifact,
        style: RedactionStyle,
        includeFaces: Bool,
        includeText: Bool
    ) -> ImageMagicRenderedResult? {
        let activeRegions = artifact.regions.filter { region in
            region.category.isFace ? includeFaces : includeText
        }

        let extent = artifact.imageExtent
        let width = Int(extent.width)
        let height = Int(extent.height)
        guard width > 0, height > 0 else { return nil }

        let finalCI: CIImage
        if activeRegions.isEmpty {
            finalCI = artifact.sourceImage
        } else {
            // Apply separate adaptive blur/mosaic scales for text spans vs. faces so BOTH tiny phone numbers
            // and large 4K faces are completely unreadable with crisp, natural frosted/pixel fidelity!
            let textRegions = activeRegions.filter { !$0.category.isFace }
            let faceRegions = activeRegions.filter { $0.category.isFace }
            var currentCI = artifact.sourceImage

            if !textRegions.isEmpty {
                let heights = textRegions.map { min($0.ciRect.width, $0.ciRect.height) }.sorted()
                let medianTextH = heights[heights.count / 2]
                let blurR = Float(min(max(medianTextH * 0.44, 12.0), 26.0))
                let pixScale = Float(min(max(medianTextH * 0.34, 8.0), 18.0))
                currentCI = applyRedactionPass(
                    baseImage: currentCI,
                    regions: textRegions,
                    style: style,
                    blurRadius: blurR,
                    pixelScale: pixScale,
                    extent: extent,
                    width: width,
                    height: height
                )
            }

            if !faceRegions.isEmpty {
                let maxFaceDim = faceRegions.map { max($0.ciRect.width, $0.ciRect.height) }.max() ?? 160.0
                let blurR = Float(min(max(maxFaceDim * 0.16, 22.0), 54.0))
                let pixScale = Float(min(max(maxFaceDim * 0.11, 14.0), 34.0))
                currentCI = applyRedactionPass(
                    baseImage: currentCI,
                    regions: faceRegions,
                    style: style,
                    blurRadius: blurR,
                    pixelScale: pixScale,
                    extent: extent,
                    width: width,
                    height: height
                )
            }

            finalCI = currentCI
        }

        guard let cgOut = ciContext.createCGImage(finalCI, from: extent) else {
            return nil
        }

        let preview = NSImage(cgImage: cgOut, size: NSSize(width: cgOut.width, height: cgOut.height))
        let label = L10n.pick(zh: "已打码图片", en: "Redacted Image")
        return ImageMagicRenderedResult(
            previewImage: preview,
            contourImage: nil,
            lazyPNGProvider: { ImageMagicService.encodePNG(cgImage: cgOut) ?? Data() },
            pixelWidth: cgOut.width,
            pixelHeight: cgOut.height,
            actionLabel: label,
            desktopPrefix: "HoldV-Redacted"
        )
    }

    private nonisolated static func applyRedactionPass(
        baseImage: CIImage,
        regions: [RedactionRegion],
        style: RedactionStyle,
        blurRadius: Float,
        pixelScale: Float,
        extent: CGRect,
        width: Int,
        height: Int
    ) -> CIImage {
        guard let maskCG = renderRegionMaskCGImage(
            regions: regions,
            width: width,
            height: height,
            softenEdges: style == .frostedGlass
        ) else {
            return baseImage
        }
        let maskCI = CIImage(cgImage: maskCG)

        // Tight ROI crop: blur/pixellate ONLY the padded bounding union of sensitive regions (5x-20x fewer GPU pixels!)
        var unionRect = CGRect.null
        for r in regions {
            unionRect = unionRect.union(r.ciRect)
        }
        let margin = CGFloat(style == .frostedGlass ? blurRadius * 3.0 + 16.0 : pixelScale * 2.5 + 12.0)
        let roiRect = unionRect.isNull
            ? extent
            : unionRect.insetBy(dx: -margin, dy: -margin).intersection(extent).integral
        let croppedSource = baseImage.cropped(to: roiRect)

        let obscuredROI: CIImage
        switch style {
        case .frostedGlass:
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = croppedSource.clampedToExtent()
            blur.radius = blurRadius
            let blurred = (blur.outputImage ?? croppedSource).cropped(to: roiRect)
            // Subtle Apple-style frosted luminance veil over blurred pixels
            let frostTint = CIImage(color: CIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.13)).cropped(to: roiRect)
            obscuredROI = frostTint.composited(over: blurred)

        case .pixelMosaic:
            let pixellate = CIFilter.pixellate()
            pixellate.inputImage = croppedSource.clampedToExtent()
            pixellate.scale = pixelScale
            pixellate.center = CGPoint(x: extent.midX, y: extent.midY)
            obscuredROI = (pixellate.outputImage ?? croppedSource).cropped(to: roiRect)
        }

        let blend = CIFilter.blendWithMask()
        blend.inputImage = obscuredROI
        blend.backgroundImage = baseImage
        blend.maskImage = maskCI
        return (blend.outputImage ?? baseImage).cropped(to: extent)
    }

    /// Draws an anti-aliased grayscale mask (white = redact, black = keep original) in CoreImage bottom-left coordinates.
    private nonisolated static func renderRegionMaskCGImage(
        regions: [RedactionRegion],
        width: Int,
        height: Int,
        softenEdges: Bool
    ) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }

        // CoreGraphics CGBitmapContext natively uses bottom-left origin — matches CIImage coordinates 1:1!
        ctx.setFillColor(gray: 0.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setFillColor(gray: 1.0, alpha: 1.0)

        for region in regions {
            let rect = region.ciRect
            if region.category.isFace {
                ctx.addEllipse(in: rect)
                ctx.fillPath()
            } else {
                let cornerR = min(rect.width, rect.height) * (softenEdges ? 0.28 : 0.14)
                let path = CGPath(roundedRect: rect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
                ctx.addPath(path)
                ctx.fillPath()
            }
        }

        guard let crispMask = ctx.makeImage() else { return nil }
        guard softenEdges else { return crispMask }

        // Subtle 2.5px feather on frosted glass masks so the frosted blur melts seamlessly into the screenshot
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let feather = CIFilter.gaussianBlur()
        feather.inputImage = CIImage(cgImage: crispMask).clampedToExtent()
        feather.radius = 2.5
        if let blurred = feather.outputImage?.cropped(to: extent),
           let out = ciContext.createCGImage(blurred, from: extent) {
            return out
        }
        return crispMask
    }

    private nonisolated static func normalizedTopLeft(fromCIRect rect: CGRect, imageSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let x = rect.minX / imageSize.width
        let y = (imageSize.height - rect.maxY) / imageSize.height
        return CGRect(x: x, y: y, width: rect.width / imageSize.width, height: rect.height / imageSize.height)
    }

    nonisolated static func encodePNG(cgImage: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
