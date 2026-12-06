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

struct IndexedContentResult: Sendable {
    let itemID: UUID
    let ocrText: String?
    let visualTags: String?
    let qrPayload: String?
    /// True when the backing image/file was readable and analyzed; false when missing/unreadable
    /// so historical metadata is never wiped during a version backfill.
    let didAnalyzeSource: Bool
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

    struct IndexJob: Sendable {
        let itemID: UUID
        let kind: ContentKind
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

    /// Enqueues a newly captured item at the front of the serial queue for rapid indexing (~80–300ms).
    func enqueueImmediate(_ item: ClipboardItem, blobs: BlobStorage, enabled: Bool) {
        guard enabled, item.needsContentIndexing, retryTracker.canAttempt(item.id) else { return }
        guard queuedIDs.insert(item.id).inserted else { return }

        let job = makeJob(for: item, blobs: blobs, isBackfill: false)
        queue.insert(job, at: 0)
        pendingCount = queue.count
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

    func resetRetryCooldowns() {
        retryTracker.resetAll()
    }

    func stop() {
        workerTask?.cancel()
        workerTask = nil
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
                let job = self.queue.removeFirst()
                self.pendingCount = self.queue.count

                let result = await BackgroundVisionWorker.process(job: job)
                self.queuedIDs.remove(job.itemID)

                guard !Task.isCancelled else { break }
                if result.didAnalyzeSource {
                    self.retryTracker.recordSuccess(for: job.itemID)
                } else {
                    self.retryTracker.recordFailure(for: job.itemID)
                }
                self.onItemIndexed?(result)

                // Gentle breathing room between background backfill jobs to keep CPU & battery whisper-quiet
                if job.isBackfill && !self.queue.isEmpty {
                    try? await Task.sleep(for: .milliseconds(90))
                }
            }

            self.isIndexing = false
            self.pendingCount = self.queue.count
            self.workerTask = nil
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
            let tags = VisionTagDictionary.expand(identifiers: vision.classificationIDs).searchableText
            return IndexedContentResult(
                itemID: job.itemID,
                ocrText: normalizedNonEmpty(vision.ocrLines.joined(separator: "\n")),
                visualTags: normalizedNonEmpty(tags),
                qrPayload: normalizedNonEmpty(vision.firstBarcodePayload),
                didAnalyzeSource: true
            )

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
            let tags = VisionTagDictionary.expand(identifiers: vision.classificationIDs).searchableText
            return IndexedContentResult(
                itemID: itemID,
                ocrText: normalizedNonEmpty(vision.ocrLines.joined(separator: "\n")),
                visualTags: normalizedNonEmpty(tags),
                qrPayload: normalizedNonEmpty(vision.firstBarcodePayload),
                didAnalyzeSource: true
            )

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
            let text: String? = switch ext {
            case "docx", "xlsx", "pptx":
                extractOfficeXMLText(url: url, fileExtension: ext)
            case "rtf":
                extractRTFText(url: url)
            default:
                nil
            }
            return IndexedContentResult(
                itemID: itemID,
                ocrText: normalizedNonEmpty(text),
                visualTags: nil,
                qrPayload: nil,
                didAnalyzeSource: true
            )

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

    private static func indexVideoFile(itemID: UUID, url: URL) async -> IndexedContentResult {
        let asset = AVURLAsset(url: url)
        guard let isPlayable = try? await asset.load(.isPlayable), isPlayable else {
            return IndexedContentResult(itemID: itemID, ocrText: nil, visualTags: nil, qrPayload: nil, didAnalyzeSource: false)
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

        // Sample 3..6 evenly spaced keyframes across 8%..92% of the video
        let sampleTimes: [CMTime]
        if validDuration <= 0 {
            sampleTimes = [CMTime(seconds: 0.5, preferredTimescale: 600)]
        } else {
            let count: Int = if validDuration < 12 { 3 } else if validDuration < 60 { 4 } else { 6 }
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

        for time in sampleTimes {
            if Task.isCancelled { break }
            guard let frame = try? await generator.image(at: time),
                  let vision = await analyzeCGImageOffPool(frame.image) else { continue }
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

    // MARK: - Single-Pass Apple Vision Pipeline (OCR + Scene Labels + Barcodes/QR)

    private struct VisionAnalysisResult: Sendable {
        let ocrLines: [String]
        let classificationIDs: [String]
        let scoredLabels: [(String, Float)]
        let firstBarcodePayload: String?
    }

    private static func analyzeCGImageOffPool(_ cgImage: CGImage) async -> VisionAnalysisResult? {
        await withCheckedContinuation { continuation in
            visionQueue.async {
                continuation.resume(returning: analyzeCGImage(cgImage))
            }
        }
    }

    private static func analyzeCGImage(_ cgImage: CGImage) -> VisionAnalysisResult? {
        autoreleasepool {
            let textReq = VNRecognizeTextRequest()
            textReq.recognitionLevel = .accurate
            textReq.usesLanguageCorrection = true
            textReq.automaticallyDetectsLanguage = true
            textReq.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP"]

            let classifyReq = VNClassifyImageRequest()
            let barcodeReq = VNDetectBarcodesRequest()

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([textReq, classifyReq, barcodeReq])
            } catch {
                return nil
            }

            var lines: [String] = []
            var seen = Set<String>()
            var firstBarcode: String?

            if let textObs = textReq.results {
                for obs in textObs {
                    if let candidate = obs.topCandidates(1).first, candidate.confidence >= 0.35 {
                        appendUniqueLine(candidate.string, into: &lines, seen: &seen)
                    }
                }
            }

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
            if let pageText = doc.page(at: idx)?.string {
                let cleaned = pageText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    chunks.append(cleaned)
                    charTotal += cleaned.count
                    if charTotal >= maxIndexedTextChars { break }
                }
            }
        }
        return chunks.isEmpty ? nil : chunks.joined(separator: "\n")
    }

    private static func extractRTFText(url: URL) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64,
              size > 0, size <= 512_000,
              let data = try? Data(contentsOf: url),
              let attributed = NSAttributedString(rtf: data, documentAttributes: nil) else {
            return nil
        }
        return attributed.string
    }

    /// Zero-subprocess, pure-Swift OOXML text extractor for `.docx`, `.xlsx`, and `.pptx`
    /// using ZIP Central Directory lookup + Apple's native `Compression` (raw deflate).
    private static func extractOfficeXMLText(url: URL, fileExtension ext: String) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let fileSize = try? handle.seekToEnd(),
              fileSize >= 22, fileSize <= 50_000_000 else {
            return nil
        }

        let targetMatcher: (String) -> Bool = switch ext {
        case "docx":
            { $0 == "word/document.xml" }
        case "xlsx":
            { $0 == "xl/sharedStrings.xml" }
        case "pptx":
            { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
        default:
            { _ in false }
        }

        let entries = locateZipEntries(handle: handle, fileSize: fileSize, matching: targetMatcher, maxMatches: 12)
        guard !entries.isEmpty else { return nil }

        var extractedParts: [String] = []
        var totalChars = 0

        for entry in entries {
            guard let xmlData = readAndInflateZipEntry(handle: handle, entry: entry, fileSize: fileSize),
                  let xmlString = String(data: xmlData, encoding: .utf8) else {
                continue
            }
            let plain = stripXMLTags(xmlString)
            if !plain.isEmpty {
                extractedParts.append(plain)
                totalChars += plain.count
                if totalChars >= maxIndexedTextChars { break }
            }
        }

        return extractedParts.isEmpty ? nil : extractedParts.joined(separator: "\n")
    }

    private struct ZipEntryLocation {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    private static func locateZipEntries(
        handle: FileHandle,
        fileSize: UInt64,
        matching predicate: (String) -> Bool,
        maxMatches: Int
    ) -> [ZipEntryLocation] {
        let tailReadSize = min(fileSize, UInt64(65_557))
        do { try handle.seek(toOffset: fileSize - tailReadSize) } catch { return [] }
        guard let tailData = try? handle.read(upToCount: Int(tailReadSize)),
              tailData.count >= 22 else { return [] }

        var eocdOffset: Int?
        for pos in stride(from: tailData.count - 22, through: 0, by: -1) {
            if tailData[pos] == 0x50 && tailData[pos + 1] == 0x4b
                && tailData[pos + 2] == 0x05 && tailData[pos + 3] == 0x06 {
                eocdOffset = pos
                break
            }
        }
        guard let eocd = eocdOffset else { return [] }

        let cdSize = UInt64(readUInt32LE(tailData, at: eocd + 12))
        let cdOffset = UInt64(readUInt32LE(tailData, at: eocd + 16))
        guard cdSize > 0, cdSize <= 8_388_608, cdOffset + cdSize <= fileSize else { return [] }

        do { try handle.seek(toOffset: cdOffset) } catch { return [] }
        guard let cdData = try? handle.read(upToCount: Int(cdSize)),
              cdData.count >= 46 else { return [] }

        var results: [ZipEntryLocation] = []
        var cursor = 0
        while cursor + 46 <= cdData.count {
            guard cdData[cursor] == 0x50 && cdData[cursor + 1] == 0x4b
                && cdData[cursor + 2] == 0x01 && cdData[cursor + 3] == 0x02 else {
                break
            }
            let method = readUInt16LE(cdData, at: cursor + 10)
            let compSize = UInt64(readUInt32LE(cdData, at: cursor + 20))
            let uncompSize = UInt64(readUInt32LE(cdData, at: cursor + 24))
            let nameLen = Int(readUInt16LE(cdData, at: cursor + 28))
            let extraLen = Int(readUInt16LE(cdData, at: cursor + 30))
            let commentLen = Int(readUInt16LE(cdData, at: cursor + 32))
            let localOffset = UInt64(readUInt32LE(cdData, at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= cdData.count else { break }

            if let name = String(data: cdData[nameStart..<nameEnd], encoding: .utf8),
               predicate(name),
               (method == 0 || method == 8),
               compSize > 0, compSize <= 2_097_152,
               uncompSize <= 4_194_304 {
                results.append(ZipEntryLocation(
                    name: name,
                    compressionMethod: method,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize,
                    localHeaderOffset: localOffset
                ))
                if results.count >= maxMatches { break }
            }
            cursor = nameEnd + extraLen + commentLen
        }
        return results.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func readAndInflateZipEntry(
        handle: FileHandle,
        entry: ZipEntryLocation,
        fileSize: UInt64
    ) -> Data? {
        guard entry.localHeaderOffset + 30 <= fileSize else { return nil }
        do { try handle.seek(toOffset: entry.localHeaderOffset) } catch { return nil }
        guard let localHeader = try? handle.read(upToCount: 30), localHeader.count == 30,
              localHeader[0] == 0x50, localHeader[1] == 0x4b,
              localHeader[2] == 0x03, localHeader[3] == 0x04 else {
            return nil
        }

        let nameLen = UInt64(readUInt16LE(localHeader, at: 26))
        let extraLen = UInt64(readUInt16LE(localHeader, at: 28))
        let dataOffset = entry.localHeaderOffset + 30 + nameLen + extraLen
        guard dataOffset + entry.compressedSize <= fileSize else { return nil }

        do { try handle.seek(toOffset: dataOffset) } catch { return nil }
        guard let payload = try? handle.read(upToCount: Int(entry.compressedSize)),
              payload.count == Int(entry.compressedSize) else {
            return nil
        }

        if entry.compressionMethod == 0 {
            return payload
        }
        guard entry.compressionMethod == 8 else { return nil }

        // Raw RFC 1951 deflate via Apple Compression framework (COMPRESSION_ZLIB)
        let dstCapacity = min(max(Int(entry.uncompressedSize) + 256, 4096), 4_194_304)
        var output = Data(count: dstCapacity)
        let decodedSize = payload.withUnsafeBytes { srcBuf -> Int in
            guard let srcBase = srcBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return output.withUnsafeMutableBytes { dstBuf in
                guard let dstBase = dstBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstBase,
                    dstCapacity,
                    srcBase,
                    payload.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedSize > 0 else { return nil }
        output.count = decodedSize
        return output
    }

    private static func stripXMLTags(_ xml: String) -> String {
        var result = ""
        result.reserveCapacity(min(xml.count / 2, maxIndexedTextChars))
        var inTag = false
        var lastWasSpace = true

        for ch in xml {
            if ch == "<" {
                inTag = true
                if !lastWasSpace {
                    result.append(" ")
                    lastWasSpace = true
                }
            } else if ch == ">" {
                inTag = false
            } else if !inTag {
                if ch.isWhitespace || ch.isNewline {
                    if !lastWasSpace {
                        result.append(" ")
                        lastWasSpace = true
                    }
                } else {
                    result.append(ch)
                    lastWasSpace = false
                }
                if result.count >= maxIndexedTextChars + 256 { break }
            }
        }

        return result
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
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

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
