import AppKit
import AVFoundation
import Compression
import CoreGraphics
import Foundation
import HoldVCore
import ImageIO
import Observation
import os
import PDFKit
import Vision

nonisolated struct IndexedContentResult: Sendable {
    let itemID: UUID
    let ocrText: String?
    let visualTags: String?
    let qrPayload: String?
    /// True when the backing image/file was readable and analyzed; false when missing/unreadable
    /// so historical metadata is never wiped during a version backfill.
    let didAnalyzeSource: Bool
    /// Zero-bitmap copy-time pre-detection payloads seeded cleanly on MainActor (0ms Quick Peek hits).
    let magicCacheKey: String?
    let preDetectedRedactionSpans: [PreDetectedRedactionSpan]?
    let preParsedOfficePath: String?
    let preParsedOfficeDoc: OfficeDocumentPreview?
    let preScannedArchivePath: String?
    let preScannedArchive: ArchiveInspectorService.ScanResult?

    init(
        itemID: UUID,
        ocrText: String?,
        visualTags: String?,
        qrPayload: String?,
        didAnalyzeSource: Bool,
        magicCacheKey: String? = nil,
        preDetectedRedactionSpans: [PreDetectedRedactionSpan]? = nil,
        preParsedOfficePath: String? = nil,
        preParsedOfficeDoc: OfficeDocumentPreview? = nil,
        preScannedArchivePath: String? = nil,
        preScannedArchive: ArchiveInspectorService.ScanResult? = nil
    ) {
        self.itemID = itemID
        self.ocrText = ocrText
        self.visualTags = visualTags
        self.qrPayload = qrPayload
        self.didAnalyzeSource = didAnalyzeSource
        self.magicCacheKey = magicCacheKey
        self.preDetectedRedactionSpans = preDetectedRedactionSpans
        self.preParsedOfficePath = preParsedOfficePath
        self.preParsedOfficeDoc = preParsedOfficeDoc
        self.preScannedArchivePath = preScannedArchivePath
        self.preScannedArchive = preScannedArchive
    }
}

/// Low-priority, strictly serial, 100% offline background content indexing engine powered by
/// Apple Vision (Neural Engine OCR + 1,000+ Scene/Object Classification + QR/Barcode Detection),
/// AVFoundation keyframe sampling, PDFKit, and zero-subprocess pure-Swift Office XML extraction.
@Observable
final class MediaContentIndexer {
    private let logger = Logger(subsystem: "com.holdv.app", category: "MediaContentIndexer")

    private(set) var isIndexing: Bool = false
    private(set) var pendingCount: Int = 0

    @ObservationIgnored private var queue: [IndexJob] = []
    @ObservationIgnored private var queuedIDs: Set<UUID> = []
    @ObservationIgnored private var retryTracker = ContentIndexRetryTracker(cooldownInterval: 600)
    @ObservationIgnored private var workerTask: Task<Void, Never>?
    @ObservationIgnored private var onItemIndexed: ((IndexedContentResult) -> Void)?
    @ObservationIgnored private var isPausedForInteractiveUI: Bool = false
    @ObservationIgnored private var resumeContinuations: [CheckedContinuation<Void, Never>] = []

    struct IndexJob: Sendable {
        let itemID: UUID
        let kind: ContentKind
        let imageBlobKey: String?
        let imageBlobURL: URL?
        let filePath: String?
        let isBackfill: Bool
    }

    init(onItemIndexed: @escaping (IndexedContentResult) -> Void) {
        self.onItemIndexed = onItemIndexed
    }

    static func isEligibleForIndexing(_ item: ClipboardItem) -> Bool {
        item.isEligibleForContentIndexing
    }

    /// Enqueues a newly captured (or actively inspected) item at the very front of the serial queue (~80–250ms).
    /// If the item was already sitting deeper in the background backfill queue, promotes it to index 0 immediately.
    func enqueueImmediate(_ item: ClipboardItem, blobs: BlobStorage, enabled: Bool) {
        guard enabled, item.needsContentIndexing, retryTracker.canAttempt(item.id) else { return }
        if !queuedIDs.insert(item.id).inserted {
            if let existingIdx = queue.firstIndex(where: { $0.itemID == item.id }), existingIdx > 0 {
                let promoted = queue.remove(at: existingIdx)
                queue.insert(promoted, at: 0)
            }
            return
        }

        let job = makeJob(for: item, blobs: blobs, isBackfill: false)
        queue.insert(job, at: 0)
        pendingCount = queue.count
        // Wake paused backfill loop if an explicit immediate job arrived
        if !resumeContinuations.isEmpty {
            let waiting = resumeContinuations
            resumeContinuations.removeAll(keepingCapacity: true)
            for cont in waiting { cont.resume() }
        }
        startWorkerIfNeeded()
    }

    /// Quietly schedules unindexed historical items and legacy v1 images/videos awaiting one-time v2 QR backfill.
    func enqueueBackfill(_ items: [ClipboardItem], blobs: BlobStorage, enabled: Bool, limit: Int = 120) {
        guard enabled else { return }
        let now = Date()
        var added = 0
        for item in items where item.needsContentIndexing && retryTracker.canAttempt(item.id, now: now) {
            guard added < limit else { break }
            if queuedIDs.insert(item.id).inserted {
                queue.append(makeJob(for: item, blobs: blobs, isBackfill: true))
                added += 1
            }
        }
        pendingCount = queue.count
        if !queue.isEmpty {
            startWorkerIfNeeded()
        }
    }

    /// Pauses background backfill Vision/AVFoundation indexing while HoldV's interactive panel is open
    /// so 100% of CPU/GPU/ANE serves 120Hz scrolling & Quick Peek, resuming seamlessly on panel close.
    func setPausedForInteractiveUI(_ paused: Bool) {
        guard isPausedForInteractiveUI != paused else { return }
        isPausedForInteractiveUI = paused
        if !paused {
            let waiting = resumeContinuations
            resumeContinuations.removeAll(keepingCapacity: true)
            for cont in waiting {
                cont.resume()
            }
            if !queue.isEmpty {
                startWorkerIfNeeded()
            }
        }
    }

    private func waitWhilePausedForBackfill() async {
        while isPausedForInteractiveUI && !Task.isCancelled {
            // Wake cleanly either when the panel closes OR if an immediate non-backfill job arrives at index 0
            if let head = queue.first, !head.isBackfill {
                return
            }
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                resumeContinuations.append(cont)
            }
        }
    }

    func resetRetryCooldowns() {
        retryTracker.resetAll()
    }

    func stop() {
        workerTask?.cancel()
        workerTask = nil
        let waiting = resumeContinuations
        resumeContinuations.removeAll(keepingCapacity: false)
        for cont in waiting {
            cont.resume()
        }
        queue.removeAll()
        queuedIDs.removeAll()
        pendingCount = 0
        isIndexing = false
    }

    private func makeJob(for item: ClipboardItem, blobs: BlobStorage, isBackfill: Bool) -> IndexJob {
        let blobURL = item.imageBlobKey.map { blobs.url(forKey: $0) }
        return IndexJob(
            itemID: item.id,
            kind: item.kind,
            imageBlobKey: item.imageBlobKey,
            imageBlobURL: blobURL,
            filePath: item.filePaths.first,
            isBackfill: isBackfill
        )
    }

    private func startWorkerIfNeeded() {
        guard workerTask == nil else { return }
        isIndexing = true

        workerTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                guard !self.queue.isEmpty else { break }

                // Yield completely to 120Hz interactive UI when only background backfill jobs remain
                if self.isPausedForInteractiveUI && self.queue.first?.isBackfill == true {
                    await self.waitWhilePausedForBackfill()
                    guard !Task.isCancelled, !self.queue.isEmpty else { break }
                }

                // Under Low Power Mode or Critical Thermal state, pause background backfill gracefully
                if self.queue.first?.isBackfill == true {
                    let info = ProcessInfo.processInfo
                    if info.thermalState == .critical || info.isLowPowerModeEnabled {
                        try? await Task.sleep(for: .seconds(info.thermalState == .critical ? 4 : 2))
                        guard !Task.isCancelled else { break }
                        continue
                    }
                }

                let job = self.queue.removeFirst()
                self.pendingCount = self.queue.count

                let result = await BackgroundVisionWorker.process(job: job)
                self.queuedIDs.remove(job.itemID)

                guard !Task.isCancelled else { break }
                if result.didAnalyzeSource {
                    self.retryTracker.recordSuccess(for: job.itemID)
                    self.seedPreDetectionCaches(from: result)
                } else {
                    self.retryTracker.recordFailure(for: job.itemID)
                }
                self.onItemIndexed?(result)

                // Thermal-aware breathing room between background backfill jobs so CPU & Mac chassis stay whisper-cool
                if job.isBackfill && !self.queue.isEmpty {
                    let delayMs: Int = switch ProcessInfo.processInfo.thermalState {
                    case .nominal, .fair: 90
                    case .serious: 350
                    case .critical: 900
                    @unknown default: 120
                    }
                    try? await Task.sleep(for: .milliseconds(delayMs))
                }
            }

            self.isIndexing = false
            self.pendingCount = self.queue.count
            self.workerTask = nil
        }
    }

    /// Seeds zero-bitmap in-memory pre-detection caches (`<0.05ms`) so opening Quick Peek,
    /// auto-redacting, or viewing Office/Archives skips redundant disk/Vision work.
    private func seedPreDetectionCaches(from result: IndexedContentResult) {
        if let key = result.magicCacheKey, let spans = result.preDetectedRedactionSpans {
            ImageMagicService.shared.seedPreDetectedRedactionSpans(spans, forKey: key)
        }
        if let path = result.preParsedOfficePath, let doc = result.preParsedOfficeDoc {
            FilePreviewService.shared.seedPreParsedOffice(doc, forPath: path)
        }
        if let path = result.preScannedArchivePath, let scan = result.preScannedArchive {
            FilePreviewService.shared.seedPreScannedArchive(scan, forPath: path)
        }
    }
}

// MARK: - Off-Main-Thread Neural Engine & Document Extraction Worker

nonisolated private enum BackgroundVisionWorker {
    private static let maxIndexedTextChars = 4096
    /// Dedicated serial GCD queue so Vision's synchronous `perform(...)` NEVER occupies Swift's cooperative thread pool.
    private static let visionQueue = DispatchQueue(label: "com.holdv.vision.indexer", qos: .utility)

    @concurrent
    static func process(job: MediaContentIndexer.IndexJob) async -> IndexedContentResult {
        switch job.kind {
        case .image:
            guard let url = job.imageBlobURL,
                  let cgImage = loadDownscaledCGImage(url: url, maxPixels: 1600),
                  let vision = await analyzeCGImageOffPool(cgImage) else {
                return IndexedContentResult(itemID: job.itemID, ocrText: nil, visualTags: nil, qrPayload: nil, didAnalyzeSource: false)
            }
            let cacheKey = job.imageBlobKey.map { "blob:\($0)" }
            return buildImageIndexResult(itemID: job.itemID, cgImage: cgImage, vision: vision, magicCacheKey: cacheKey)

        case .file:
            guard let path = job.filePath,
                  FileManager.default.fileExists(atPath: path) else {
                return IndexedContentResult(itemID: job.itemID, ocrText: nil, visualTags: nil, qrPayload: nil, didAnalyzeSource: false)
            }
            return await indexSingleFile(itemID: job.itemID, path: path)

        default:
            return IndexedContentResult(itemID: job.itemID, ocrText: nil, visualTags: nil, qrPayload: nil, didAnalyzeSource: false)
        }
    }

    private static func indexSingleFile(itemID: UUID, path: String) async -> IndexedContentResult {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        let category = FilePreviewCategory.classify(path: path)

        switch category {
        case .image:
            guard let cgImage = loadDownscaledCGImage(url: url, maxPixels: 1600),
                  let vision = await analyzeCGImageOffPool(cgImage) else {
                return IndexedContentResult(itemID: itemID, ocrText: nil, visualTags: nil, qrPayload: nil, didAnalyzeSource: false)
            }
            return buildImageIndexResult(itemID: itemID, cgImage: cgImage, vision: vision, magicCacheKey: "file:\(path)")

        case .video:
            return await indexVideoFile(itemID: itemID, url: url)

        case .pdf:
            guard let doc = PDFDocument(url: url), doc.pageCount > 0 else {
                return IndexedContentResult(itemID: itemID, ocrText: nil, visualTags: nil, qrPayload: nil, didAnalyzeSource: false)
            }
            let text = extractPDFText(from: doc, maxPages: 12)
            return IndexedContentResult(
                itemID: itemID,
                ocrText: normalizedNonEmpty(text),
                visualTags: nil,
                qrPayload: nil,
                didAnalyzeSource: true
            )

        case .document:
            guard FileManager.default.isReadableFile(atPath: path) else {
                return IndexedContentResult(itemID: itemID, ocrText: nil, visualTags: nil, qrPayload: nil, didAnalyzeSource: false)
            }
            var parsedDoc: OfficeDocumentPreview? = nil
            let text: String? = switch ext {
            case "docx", "xlsx", "pptx":
                {
                    if let parsed = OfficeDocumentParser.parse(url: url) {
                        parsedDoc = parsed
                        return parsed.plainText
                    }
                    return nil
                }()
            case "rtf", "rtfd", "doc":
                await extractRichDocumentText(url: url, fileExtension: ext)
            default:
                nil
            }
            return IndexedContentResult(
                itemID: itemID,
                ocrText: normalizedNonEmpty(text),
                visualTags: nil,
                qrPayload: nil,
                didAnalyzeSource: true,
                preParsedOfficePath: parsedDoc != nil ? path : nil,
                preParsedOfficeDoc: parsedDoc
            )

        case .archive:
            guard FileManager.default.isReadableFile(atPath: path),
                  let format = ArchiveFormatKind.detect(path: path) else {
                return IndexedContentResult(itemID: itemID, ocrText: nil, visualTags: nil, qrPayload: nil, didAnalyzeSource: false)
            }
            let fileSize = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
            var scan: ArchiveInspectorService.ScanResult? = nil
            if format == .zipLike {
                // O(1) tail read of ZIP Central Directory (~1ms regardless of archive size)
                scan = await FilePreviewService.inspectZipArchiveFast(url: url, maxEntries: 220)
            } else if format != .diskImage && fileSize > 0 && fileSize <= 80_000_000 {
                scan = await ArchiveInspectorService.inspectNonZipArchive(url: url, format: format, maxEntries: 220)
            }
            if let scan {
                let searchableNames = scan.entries
                    .prefix(80)
                    .map(\.name)
                    .joined(separator: "\n")
                return IndexedContentResult(
                    itemID: itemID,
                    ocrText: normalizedNonEmpty(searchableNames),
                    visualTags: nil,
                    qrPayload: nil,
                    didAnalyzeSource: true,
                    preScannedArchivePath: path,
                    preScannedArchive: scan
                )
            }
            return IndexedContentResult(itemID: itemID, ocrText: nil, visualTags: nil, qrPayload: nil, didAnalyzeSource: true)

        case .textCode:
            guard FileManager.default.isReadableFile(atPath: path) else {
                return IndexedContentResult(itemID: itemID, ocrText: nil, visualTags: nil, qrPayload: nil, didAnalyzeSource: false)
            }
            let text = readSafeUTF8Prefix(url: url, maxBytes: 4096)
            return IndexedContentResult(
                itemID: itemID,
                ocrText: normalizedNonEmpty(text),
                visualTags: nil,
                qrPayload: nil,
                didAnalyzeSource: true
            )

        default:
            return IndexedContentResult(itemID: itemID, ocrText: nil, visualTags: nil, qrPayload: nil, didAnalyzeSource: false)
        }
    }

    // MARK: - Video Keyframe Sampling + Deduplicated Vision Analysis

    /// Video container extensions unsupported by native AVFoundation (`isPlayable == false`),
    /// skipped cleanly on first sight instead of retrying every cooldown interval forever.
    private static let unsupportedAVFoundationVideoExtensions: Set<String> = [
        "mkv", "webm", "flv", "wmv", "avi", "rmvb", "ogv"
    ]

    private static func indexVideoFile(itemID: UUID, url: URL) async -> IndexedContentResult {
        if unsupportedAVFoundationVideoExtensions.contains(url.pathExtension.lowercased()) {
            return IndexedContentResult(itemID: itemID, ocrText: nil, visualTags: nil, qrPayload: nil, didAnalyzeSource: true)
        }
        let asset = AVURLAsset(url: url)
        guard let isPlayable = try? await asset.load(.isPlayable), isPlayable else {
            return IndexedContentResult(itemID: itemID, ocrText: nil, visualTags: nil, qrPayload: nil, didAnalyzeSource: true)
        }

        let durationSeconds = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        let validDuration = (durationSeconds.isFinite && durationSeconds > 0.2) ? durationSeconds : 0

        // Collect embedded video title / description metadata if available
        var seenLines = Set<String>()
        var mergedLines: [String] = []
        if let commonMeta = try? await asset.load(.commonMetadata) {
            for item in commonMeta {
                guard let key = item.commonKey,
                      (key == .commonKeyTitle || key == .commonKeyDescription || key == .commonKeySubject) else {
                    continue
                }
                if let str = try? await item.load(.stringValue) {
                    appendUniqueLine(str, into: &mergedLines, seen: &seenLines)
                }
            }
        }

        // Sample 3..6 evenly spaced keyframes across 8%..92% of the video (capped to 3 under thermal pressure)
        let isThermalConstrained = ProcessInfo.processInfo.thermalState == .serious
            || ProcessInfo.processInfo.thermalState == .critical
        let sampleTimes: [CMTime]
        if validDuration <= 0 {
            sampleTimes = [CMTime(seconds: 0.5, preferredTimescale: 600)]
        } else {
            let baseCount: Int = if validDuration < 12 { 3 } else if validDuration < 60 { 4 } else { 6 }
            let count = isThermalConstrained ? min(baseCount, 3) : baseCount
            sampleTimes = (0..<count).map { idx in
                let fraction = count == 1 ? 0.25 : (0.08 + 0.84 * (Double(idx) / Double(count - 1)))
                return CMTime(seconds: validDuration * fraction, preferredTimescale: 600)
            }
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 720)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)

        var labelScores: [String: Float] = [:]
        var detectedQR: String?
        var analyzedFrameCount = 0
        var previousFrameFingerprint: [UInt8]?

        for time in sampleTimes {
            if Task.isCancelled { break }
            guard let frame = try? await generator.image(at: time) else { continue }
            // Fast 16x16 luma perceptual dedup: skips redundant Vision OCR/Classification on static screen-recording frames!
            let isDuplicate: Bool = autoreleasepool {
                let fp = computeLumaFingerprint(frame.image)
                if let prev = previousFrameFingerprint, isNearlyIdenticalFrame(prev, fp) {
                    return true
                }
                previousFrameFingerprint = fp
                return false
            }
            if isDuplicate {
                continue
            }

            guard let vision = await analyzeCGImageOffPool(frame.image) else { continue }
            analyzedFrameCount += 1
            for line in vision.ocrLines {
                appendUniqueLine(line, into: &mergedLines, seen: &seenLines)
            }
            if detectedQR == nil, let qr = vision.firstBarcodePayload {
                detectedQR = qr
            }
            for (label, conf) in vision.scoredLabels {
                labelScores[label] = max(labelScores[label] ?? 0, conf)
            }
        }

        // Only mark video indexing succeeded if at least one keyframe completed Vision analysis cleanly.
        guard analyzedFrameCount > 0 else {
            return IndexedContentResult(itemID: itemID, ocrText: nil, visualTags: nil, qrPayload: nil, didAnalyzeSource: false)
        }

        let topLabels = labelScores
            .sorted { $0.value > $1.value }
            .prefix(10)
            .map(\.key)
        let tags = VisionTagDictionary.expand(identifiers: topLabels).searchableText

        return IndexedContentResult(
            itemID: itemID,
            ocrText: normalizedNonEmpty(mergedLines.joined(separator: "\n")),
            visualTags: normalizedNonEmpty(tags),
            qrPayload: normalizedNonEmpty(detectedQR),
            didAnalyzeSource: true
        )
    }

    // MARK: - Single-Pass Apple Vision Pipeline (2D Spatial OCR/Table + Faces + Tilted Doc Quad + Scene Labels + QR)

    private struct VisionAnalysisResult: Sendable {
        let ocrLines: [String]
        let isTable: Bool
        let extractedTableRows: [[String]]?
        let hasFace: Bool
        let hasTiltedDocumentQuad: Bool
        let redactionSpans: [PreDetectedRedactionSpan]
        let classificationIDs: [String]
        let scoredLabels: [(String, Float)]
        let firstBarcodePayload: String?
    }

    private static func buildImageIndexResult(
        itemID: UUID,
        cgImage: CGImage,
        vision: VisionAnalysisResult,
        magicCacheKey: String?
    ) -> IndexedContentResult {
        _ = cgImage
        let joinedOCR = normalizedNonEmpty(vision.ocrLines.joined(separator: "\n"))
        let qrPayload = normalizedNonEmpty(vision.firstBarcodePayload)
        let baseSceneTags = VisionTagDictionary.expand(identifiers: vision.classificationIDs).searchableText

        var capabilities = Set<ImageCapabilityTag>()
        if qrPayload != nil {
            capabilities.insert(.qr)
        }
        if vision.hasFace {
            capabilities.insert(.face)
            capabilities.insert(.privacy)
        }
        if !vision.redactionSpans.isEmpty || (joinedOCR.map { PrivacyRedactionDetector.hasSensitiveContent(in: $0) } ?? false) {
            capabilities.insert(.privacy)
        }
        if vision.isTable {
            capabilities.insert(.table)
        }
        if !vision.isTable, let ocr = joinedOCR, ImageCapabilityTag.looksLikeCodeScreenshot(ocr) {
            capabilities.insert(.code)
        }
        if !vision.isTable && !capabilities.contains(.code) {
            let isDenseDocument = (joinedOCR?.count ?? 0) >= 110 && vision.ocrLines.count >= 6
            if vision.hasTiltedDocumentQuad || isDenseDocument {
                capabilities.insert(.document)
            }
        }
        if !vision.isTable && qrPayload == nil && !capabilities.contains(.privacy) && (joinedOCR?.count ?? 0) < 28 {
            capabilities.insert(.subject)
        }

        let taggedVisual = ImageCapabilityTag.encode(capabilities, into: baseSceneTags)
        return IndexedContentResult(
            itemID: itemID,
            ocrText: joinedOCR,
            visualTags: normalizedNonEmpty(taggedVisual),
            qrPayload: qrPayload,
            didAnalyzeSource: true,
            magicCacheKey: magicCacheKey,
            preDetectedRedactionSpans: vision.redactionSpans
        )
    }

    private static func analyzeCGImageOffPool(_ cgImage: CGImage) async -> VisionAnalysisResult? {
        await withCheckedContinuation { continuation in
            visionQueue.async {
                continuation.resume(returning: analyzeCGImage(cgImage))
            }
        }
    }

    /// Ultra-fast 16×16 grayscale thumbnail fingerprint (<0.1ms) to skip duplicate Vision passes on static video frames.
    private static func computeLumaFingerprint(_ cgImage: CGImage) -> [UInt8] {
        let dim = 16
        var pixels = [UInt8](repeating: 0, count: dim * dim)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return []
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: dim, height: dim))
        return pixels
    }

    private static func isNearlyIdenticalFrame(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard !a.isEmpty, a.count == b.count else { return false }
        var totalDiff = 0
        for i in 0..<a.count {
            totalDiff += abs(Int(a[i]) - Int(b[i]))
        }
        // Average per-pixel luma diff < 4.5 / 255 indicates virtually identical static slide/screen frame
        return (totalDiff * 2) < (a.count * 9)
    }

    private static func analyzeCGImage(_ cgImage: CGImage) -> VisionAnalysisResult? {
        autoreleasepool {
            let textReq = VNRecognizeTextRequest()
            textReq.recognitionLevel = .accurate
            textReq.usesLanguageCorrection = true
            // Pin strictly to Chinese & English (disabling 18-language auto-detection cuts latency ~25% and prevents foreign misreads)
            textReq.automaticallyDetectsLanguage = false
            textReq.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            textReq.minimumTextHeight = 0.012

            let classifyReq = VNClassifyImageRequest()
            let barcodeReq = VNDetectBarcodesRequest()
            // Focus on real-world QR & retail/shipping barcodes instead of running all 25+ obscure postal/GS1 detectors
            barcodeReq.symbologies = [.qr, .ean13, .ean8, .code128, .pdf417, .aztec, .dataMatrix, .upce]
            let faceReq = VNDetectFaceRectanglesRequest()
            let rectReq = VNDetectRectanglesRequest()
            rectReq.maximumObservations = 1
            rectReq.minimumSize = 0.26
            rectReq.minimumAspectRatio = 0.35
            rectReq.quadratureTolerance = 28

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([textReq, classifyReq, barcodeReq, faceReq, rectReq])
            } catch {
                return nil
            }

            let textObservations = textReq.results ?? []
            var spatialBoxes: [SpatialTextBox] = []
            for obs in textObservations {
                if let candidate = obs.topCandidates(1).first, candidate.confidence >= 0.35 {
                    let bb = obs.boundingBox
                    spatialBoxes.append(SpatialTextBox(
                        text: candidate.string,
                        minX: Double(bb.minX),
                        maxX: Double(bb.maxX),
                        midY: Double(bb.midY),
                        height: Double(bb.height)
                    ))
                }
            }

            let spatialLayout = VisionSpatialLayoutAnalyzer.analyze(spatialBoxes)
            var lines: [String] = []
            var seen = Set<String>()
            for rowLine in spatialLayout.formattedLines {
                appendUniqueLine(rowLine, into: &lines, seen: &seen)
            }

            var firstBarcode: String?
            if let barcodeObs = barcodeReq.results {
                for obs in barcodeObs {
                    if let payload = obs.payloadStringValue {
                        let cleaned = payload.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !cleaned.isEmpty {
                            if firstBarcode == nil {
                                firstBarcode = cleaned
                            }
                            appendUniqueLine(cleaned, into: &lines, seen: &seen)
                        }
                    }
                }
            }

            let faceObservations = faceReq.results ?? []
            let hasFace: Bool = faceObservations.contains { face in
                face.boundingBox.width >= 0.025 && face.boundingBox.height >= 0.025
            }

            // Detect genuinely tilted photographed paper / whiteboard / receipt (top/bottom edge skewed >= 2.5°)
            let hasTiltedDocumentQuad: Bool = {
                guard let quad = rectReq.results?.first else { return false }
                let area = quad.boundingBox.width * quad.boundingBox.height
                guard area >= 0.22 && area <= 0.94 else { return false }
                let topAngle = abs(atan2(quad.topRight.y - quad.topLeft.y, max(0.001, quad.topRight.x - quad.topLeft.x))) * 180.0 / .pi
                let bottomAngle = abs(atan2(quad.bottomRight.y - quad.bottomLeft.y, max(0.001, quad.bottomRight.x - quad.bottomLeft.x))) * 180.0 / .pi
                return max(topAngle, bottomAngle) >= 2.5
            }()

            let redactionSpans = ImageMagicService.extractNormalizedRedactionSpans(
                faces: faceObservations,
                textObservations: textObservations
            )

            var scoredLabels: [(String, Float)] = []
            if let classObs = classifyReq.results {
                scoredLabels = classObs
                    .filter { $0.confidence >= 0.22 }
                    .sorted { $0.confidence > $1.confidence }
                    .prefix(10)
                    .map { ($0.identifier, $0.confidence) }
            }

            return VisionAnalysisResult(
                ocrLines: lines,
                isTable: spatialLayout.isTable,
                extractedTableRows: spatialLayout.extractedTableRows,
                hasFace: hasFace,
                hasTiltedDocumentQuad: hasTiltedDocumentQuad,
                redactionSpans: redactionSpans,
                classificationIDs: scoredLabels.map(\.0),
                scoredLabels: scoredLabels,
                firstBarcodePayload: firstBarcode
            )
        }
    }

    // MARK: - Native PDF, RTF & Pure-Swift Office (DOCX / XLSX / PPTX) Text Extractors

    private static func extractPDFText(from doc: PDFDocument, maxPages: Int) -> String? {
        var chunks: [String] = []
        var charTotal = 0
        for idx in 0..<min(doc.pageCount, maxPages) {
            autoreleasepool {
                if let pageText = doc.page(at: idx)?.string {
                    let cleaned = pageText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        chunks.append(cleaned)
                        charTotal += cleaned.count
                    }
                }
            }
            if charTotal >= maxIndexedTextChars { break }
        }
        return chunks.isEmpty ? nil : chunks.joined(separator: "\n")
    }

    private static func extractRichDocumentText(url: URL, fileExtension ext: String) async -> String? {
        if ext == "rtfd" {
            guard !Task.isCancelled else { return nil }
            return await MainActor.run {
                (try? NSAttributedString(
                    url: url,
                    options: [.documentType: NSAttributedString.DocumentType.rtfd],
                    documentAttributes: nil
                ))?.string
            }
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64,
              size > 0, size <= 4_000_000,
              let data = try? Data(contentsOf: url),
              !Task.isCancelled else {
            return nil
        }
        if ext == "rtf" {
            return await MainActor.run {
                NSAttributedString(rtf: data, documentAttributes: nil)?.string
            }
        }
        if ext == "doc" {
            return await MainActor.run {
                (try? NSAttributedString(
                    data: data,
                    options: [.documentType: NSAttributedString.DocumentType.docFormat],
                    documentAttributes: nil
                ))?.string
            }
        }
        return nil
    }

    // MARK: - Shared Helpers

    private static func loadDownscaledCGImage(url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func readSafeUTF8Prefix(url: URL, maxBytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes), !data.isEmpty, !data.contains(0) else {
            return nil
        }
        if let s = String(data: data, encoding: .utf8) { return s }
        for drop in 1...3 where data.count > drop {
            if let s = String(data: data.dropLast(drop), encoding: .utf8) { return s }
        }
        return nil
    }

    private static func appendUniqueLine(_ raw: String, into lines: inout [String], seen: inout Set<String>) {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let key = cleaned.lowercased()
        if seen.insert(key).inserted {
            lines.append(cleaned)
        }
    }

    private static func normalizedNonEmpty(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count <= maxIndexedTextChars {
            return trimmed
        }
        let end = trimmed.index(trimmed.startIndex, offsetBy: maxIndexedTextChars)
        return String(trimmed[..<end])
    }
}
