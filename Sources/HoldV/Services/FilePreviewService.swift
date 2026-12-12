import AppKit
import AVFoundation
import Foundation
import HoldVCore
import ImageIO
import Observation
import PDFKit
import QuickLookThumbnailing

struct FolderChildEntry: Identifiable, Hashable, Sendable {
    var id: String { path }
    let name: String
    let path: String
    let isDirectory: Bool
}

nonisolated struct ArchiveEntry: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let isDirectory: Bool
    let uncompressedSize: UInt64
    let compressedSize: UInt64

    init(name: String, isDirectory: Bool, uncompressedSize: UInt64, compressedSize: UInt64 = 0) {
        self.name = name
        self.isDirectory = isDirectory
        self.uncompressedSize = uncompressedSize
        self.compressedSize = compressedSize
    }
}

struct RichFilePreview {
    let path: String
    let exists: Bool
    let category: FilePreviewCategory
    let detailedBadge: String
    let thumbnail: NSImage?
    let isAnimatedImage: Bool
    let isPlayableVideo: Bool
    let textSnippet: String?
    let fileCodeLanguage: CodeLanguage?
    let fileTextInsight: TextInsight?
    let officeDocument: OfficeDocumentPreview?
    let rtfAttributed: NSAttributedString?
    let pageCount: Int?
    let pixelWidth: Int?
    let pixelHeight: Int?
    let durationSeconds: Double?
    let audioTitle: String?
    let audioArtist: String?
    let folderEntries: [FolderChildEntry]
    let folderTotalCount: Int
    let archiveEntries: [ArchiveEntry]
    let archiveTotalCount: Int
    let archiveTotalUncompressedBytes: UInt64
    var archiveListingSkippedTooLarge: Bool = false
    let fileSize: Int64

    /// Best immediately-available extracted plain text for document/code files (zero wait for background indexer).
    var extractedDocumentText: String? {
        if let office = officeDocument?.plainText.trimmingCharacters(in: .whitespacesAndNewlines), !office.isEmpty {
            return office
        }
        if let rtf = rtfAttributed?.string.trimmingCharacters(in: .whitespacesAndNewlines), !rtf.isEmpty {
            return rtf
        }
        if let snippet = textSnippet?.trimmingCharacters(in: .whitespacesAndNewlines), !snippet.isEmpty {
            return snippet
        }
        return nil
    }
}

/// Off-main-thread file I/O, rasterization, and pure-Swift ZIP Central Directory parser
/// so scrolling & quick-peeking stay locked at 120fps.
nonisolated private enum BackgroundFileWorker {
    struct PDFRenderResult: Sendable {
        let cgImage: CGImage
        let pageCount: Int
    }

    struct ImageInfoResult: Sendable {
        let width: Int?
        let height: Int?
        let isAnimated: Bool
    }

    struct FolderScanResult: Sendable {
        let entries: [FolderChildEntry]
        let totalCount: Int
    }

    struct ArchiveScanResult: Sendable {
        let entries: [ArchiveEntry]
        let totalCount: Int
        let totalUncompressedBytes: UInt64
    }

    @concurrent
    static func renderPDFThumbnail(path: String, maxDimension: CGFloat) async -> PDFRenderResult? {
        let url = URL(fileURLWithPath: path)
        guard let doc = PDFDocument(url: url),
              let page = doc.page(at: 0) else {
            return nil
        }
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else {
            return nil
        }
        let aspect = min(max(bounds.width / max(bounds.height, 1), 0.05), 20.0)
        let width: Int
        let height: Int
        if aspect >= 1 {
            width = max(1, Int(maxDimension.rounded()))
            height = max(1, Int((maxDimension / aspect).rounded()))
        } else {
            width = max(1, Int((maxDimension * aspect).rounded()))
            height = max(1, Int(maxDimension.rounded()))
        }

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

        let scaleX = CGFloat(width) / max(bounds.width, 1)
        let scaleY = CGFloat(height) / max(bounds.height, 1)
        ctx.scaleBy(x: scaleX, y: scaleY)
        ctx.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
        page.draw(with: .mediaBox, to: ctx)

        guard let cg = ctx.makeImage() else { return nil }
        return PDFRenderResult(cgImage: cg, pageCount: doc.pageCount)
    }

    @concurrent
    static func readImageInfo(url: URL) async -> ImageInfoResult {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return ImageInfoResult(width: nil, height: nil, isAnimated: false)
        }
        let frameCount = CGImageSourceGetCount(source)
        let isAnimated = frameCount > 1

        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return ImageInfoResult(width: nil, height: nil, isAnimated: isAnimated)
        }
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        let dims = (5...8).contains(orientation) ? (h, w) : (w, h)
        return ImageInfoResult(width: dims.0, height: dims.1, isAnimated: isAnimated)
    }

    @concurrent
    static func readSafeTextSnippet(url: URL, maxBytes: Int) async -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes), !data.isEmpty else { return nil }
        if data.contains(0) { return nil }

        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        for drop in 1...3 where data.count > drop {
            if let utf8 = String(data: data.dropLast(drop), encoding: .utf8) {
                return utf8
            }
        }
        return nil
    }

    @concurrent
    static func analyzeTextFileSnippet(_ snippet: String, fileExtension: String) async -> TextInsight {
        let lower = fileExtension.lowercased()
        if lower == "csv" || lower == "tsv", let table = TextSemanticAnalyzer.parseCSVTable(snippet) {
            return .csvTable(table)
        }
        if lower == "json" || lower == "jsonc", let json = TextSemanticAnalyzer.parsePrettyJSON(snippet) {
            return .json(pretty: json.pretty, summary: json.summary)
        }
        if lower == "md" || lower == "markdown" {
            return .markdown(headingCount: 1, hasCodeBlocks: snippet.contains("```"))
        }
        if let lang = CodeLanguage.from(fileExtension: lower) {
            return .code(lang)
        }
        return TextSemanticAnalyzer.analyze(text: snippet, kind: .text)
    }

    @concurrent
    static func inspectFolder(url: URL, maxEntries: Int) async -> FolderScanResult {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return FolderScanResult(entries: [], totalCount: 0)
        }

        let sorted = urls.sorted { lhs, rhs in
            let lDir = (try? lhs.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let rDir = (try? rhs.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if lDir != rDir { return lDir && !rDir }
            return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
        }

        let entries = sorted.prefix(maxEntries).map { child in
            let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            return FolderChildEntry(
                name: child.lastPathComponent,
                path: child.path,
                isDirectory: isDir
            )
        }
        return FolderScanResult(entries: entries, totalCount: sorted.count)
    }

    @concurrent
    static func parseOfficeDocument(url: URL) async -> OfficeDocumentPreview? {
        OfficeDocumentParser.parse(url: url)
    }

    @concurrent
    static func loadRichDocumentData(url: URL, fileExtension ext: String) async -> Data? {
        guard ext == "rtf" || ext == "doc" else { return nil }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64,
              size > 0, size <= BackgroundTaskPolicy.maxRichDocumentPreviewBytes else {
            return nil
        }
        return try? Data(contentsOf: url)
    }

    /// Bounded directory size check so gigantic `.rtfd` bundles packed with uncompressed images never OOM MainActor.
    @concurrent
    static func isRTFDPackageWithinLimit(url: URL, maxBytes: Int64 = BackgroundTaskPolicy.maxRTFDPreviewBytes) async -> Bool {
        isRTFDPackageWithinLimitSync(url: url, maxBytes: maxBytes)
    }

    private static func isRTFDPackageWithinLimitSync(url: URL, maxBytes: Int64) -> Bool {
        guard let en = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        var total: Int64 = 0
        var visited = 0
        for case let item as URL in en {
            visited += 1
            if visited > 500 { return false }
            if let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]),
               vals.isDirectory != true,
               let sz = vals.fileSize, sz > 0 {
                total += Int64(sz)
                if total > maxBytes { return false }
            }
        }
        return total > 0 && total <= maxBytes
    }

    /// Zero-subprocess, O(entries) ZIP Central Directory parser (reads only the tail of the file).
    @concurrent
    static func inspectZipArchive(url: URL, maxEntries: Int) async -> ArchiveScanResult? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let fileSize = try? handle.seekToEnd(), fileSize >= 22 else { return nil }

        // Read up to 65KB + 22 bytes from end to locate End of Central Directory (0x06054b50)
        let tailReadSize = min(fileSize, UInt64(65_557))
        let tailStart = fileSize - tailReadSize
        do {
            try handle.seek(toOffset: tailStart)
        } catch {
            return nil
        }
        guard let tailData = try? handle.read(upToCount: Int(tailReadSize)),
              tailData.count >= 22 else {
            return nil
        }

        // Scan backwards for EOCD signature: 0x50 0x4b 0x05 0x06
        var eocdOffset: Int?
        let minOffset = tailData.count - 22
        for pos in stride(from: minOffset, through: 0, by: -1) {
            if tailData[pos] == 0x50 && tailData[pos + 1] == 0x4b
                && tailData[pos + 2] == 0x05 && tailData[pos + 3] == 0x06 {
                eocdOffset = pos
                break
            }
        }
        guard let eocd = eocdOffset else { return nil }

        let cdSize = UInt64(readUInt32LE(tailData, at: eocd + 12))
        let cdOffset = UInt64(readUInt32LE(tailData, at: eocd + 16))
        guard cdSize > 0, cdSize <= 8_388_608, cdOffset + cdSize <= fileSize else {
            return nil
        }

        do {
            try handle.seek(toOffset: cdOffset)
        } catch {
            return nil
        }
        guard let cdData = try? handle.read(upToCount: Int(cdSize)),
              cdData.count >= 46 else {
            return nil
        }

        var entries: [ArchiveEntry] = []
        var totalCount = 0
        var totalUncompressed: UInt64 = 0
        var cursor = 0

        while cursor + 46 <= cdData.count {
            guard cdData[cursor] == 0x50 && cdData[cursor + 1] == 0x4b
                && cdData[cursor + 2] == 0x01 && cdData[cursor + 3] == 0x02 else {
                break
            }

            let compressedSize = UInt64(readUInt32LE(cdData, at: cursor + 20))
            let uncompressedSize = UInt64(readUInt32LE(cdData, at: cursor + 24))
            let nameLen = Int(readUInt16LE(cdData, at: cursor + 28))
            let extraLen = Int(readUInt16LE(cdData, at: cursor + 30))
            let commentLen = Int(readUInt16LE(cdData, at: cursor + 32))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= cdData.count else { break }

            let nameSlice = cdData[nameStart..<nameEnd]
            if let rawName = String(data: nameSlice, encoding: .utf8),
               !rawName.hasPrefix("__MACOSX/"),
               !rawName.hasSuffix("/.DS_Store"),
               rawName != ".DS_Store" {
                let isDir = rawName.hasSuffix("/")
                totalCount += 1
                totalUncompressed += uncompressedSize
                if entries.count < maxEntries {
                    let display = isDir ? String(rawName.dropLast()) : rawName
                    entries.append(ArchiveEntry(
                        name: display,
                        isDirectory: isDir,
                        uncompressedSize: uncompressedSize,
                        compressedSize: compressedSize
                    ))
                }
            }

            cursor = nameEnd + extraLen + commentLen
        }

        guard totalCount > 0 else { return nil }
        return ArchiveScanResult(
            entries: entries,
            totalCount: totalCount,
            totalUncompressedBytes: totalUncompressed
        )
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

/// Universal macOS file preview & thumbnail engine combining QuickLookThumbnailing,
/// PDFKit, AVFoundation, ImageIO, pure-Swift ZIP inspection, and off-main-thread text analysis.
final class FilePreviewService {
    static let shared = FilePreviewService()

    private nonisolated final class PreParsedOfficeBox: @unchecked Sendable {
        let doc: OfficeDocumentPreview
        init(_ doc: OfficeDocumentPreview) { self.doc = doc }
    }

    private nonisolated final class PreScannedArchiveBox: @unchecked Sendable {
        let scan: ArchiveInspectorService.ScanResult
        init(_ scan: ArchiveInspectorService.ScanResult) { self.scan = scan }
    }

    private let listThumbCache = NSCache<NSString, NSImage>()
    private var richPreviewCache: [String: RichFilePreview] = [:]
    private var negativeListThumbPaths: Set<String> = []
    /// Zero-bitmap copy-time pre-parsed caches (thread-safe `NSCache`, <0.2 MB total).
    private nonisolated(unsafe) let preParsedOfficeCache = NSCache<NSString, PreParsedOfficeBox>()
    private nonisolated(unsafe) let preScannedArchiveCache = NSCache<NSString, PreScannedArchiveBox>()

    private init() {
        listThumbCache.countLimit = 260
        preParsedOfficeCache.countLimit = 24
        preScannedArchiveCache.countLimit = 28
    }

    nonisolated func seedPreParsedOffice(_ doc: OfficeDocumentPreview, forPath path: String) {
        preParsedOfficeCache.setObject(PreParsedOfficeBox(doc), forKey: path as NSString)
    }

    nonisolated func seedPreScannedArchive(_ scan: ArchiveInspectorService.ScanResult, forPath path: String) {
        preScannedArchiveCache.setObject(PreScannedArchiveBox(scan), forKey: path as NSString)
    }

    nonisolated static func inspectZipArchiveFast(url: URL, maxEntries: Int = 220) async -> ArchiveInspectorService.ScanResult? {
        guard let scan = await BackgroundFileWorker.inspectZipArchive(url: url, maxEntries: maxEntries) else {
            return nil
        }
        return ArchiveInspectorService.ScanResult(
            entries: scan.entries,
            totalCount: scan.totalCount,
            totalUncompressedBytes: scan.totalUncompressedBytes
        )
    }

    func cachedListThumbnail(forPath path: String) -> NSImage? {
        listThumbCache.object(forKey: path as NSString)
    }

    func cachedRichPreview(forPath path: String) -> RichFilePreview? {
        richPreviewCache[path]
    }

    func clearCache() {
        listThumbCache.removeAllObjects()
        richPreviewCache.removeAll()
        negativeListThumbPaths.removeAll()
    }

    /// Generates a crisp list-row thumbnail completely off the main thread.
    func loadListThumbnail(forPath path: String) async -> NSImage? {
        if let cached = listThumbCache.object(forKey: path as NSString) {
            return cached
        }
        if negativeListThumbPaths.contains(path) {
            return nil
        }

        let category = FilePreviewCategory.classify(path: path)
        switch category {
        case .folder, .archive, .textCode:
            negativeListThumbPaths.insert(path)
            return nil

        case .image:
            if let img = await AssetCache.shared.loadImageFileThumbnailAsync(forPath: path, maxPixels: 140) {
                listThumbCache.setObject(img, forKey: path as NSString)
                return img
            }
            if let ql = await generateQuickLookThumbnail(path: path, size: CGSize(width: 84, height: 60)) {
                listThumbCache.setObject(ql, forKey: path as NSString)
                return ql
            }
            negativeListThumbPaths.insert(path)
            return nil

        case .pdf:
            if let rendered = await BackgroundFileWorker.renderPDFThumbnail(path: path, maxDimension: 120) {
                let img = NSImage(
                    cgImage: rendered.cgImage,
                    size: NSSize(width: rendered.cgImage.width, height: rendered.cgImage.height)
                )
                listThumbCache.setObject(img, forKey: path as NSString)
                return img
            }
            negativeListThumbPaths.insert(path)
            return nil

        case .video, .document, .audio, .generic:
            if let ql = await generateQuickLookThumbnail(path: path, size: CGSize(width: 84, height: 60)) {
                listThumbCache.setObject(ql, forKey: path as NSString)
                return ql
            }
            negativeListThumbPaths.insert(path)
            return nil
        }
    }

    /// Generates a comprehensive Quick Peek preview payload tailored to the file's real format.
    func loadRichPreview(forPath path: String) async -> RichFilePreview {
        if let cached = richPreviewCache[path] {
            return cached
        }

        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        let exists = FileManager.default.fileExists(atPath: path)
        let category = FilePreviewCategory.classify(path: path)
        let detailedBadge = FilePreviewCategory.detailedBadge(forPath: path, category: category)
        let size = exists
            ? ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0)
            : 0

        if !exists {
            return RichFilePreview(
                path: path,
                exists: false,
                category: .generic,
                detailedBadge: L10n.pick(zh: "文件已移动", en: "File Moved"),
                thumbnail: nil,
                isAnimatedImage: false,
                isPlayableVideo: false,
                textSnippet: nil,
                fileCodeLanguage: nil,
                fileTextInsight: nil,
                officeDocument: nil,
                rtfAttributed: nil,
                pageCount: nil,
                pixelWidth: nil,
                pixelHeight: nil,
                durationSeconds: nil,
                audioTitle: nil,
                audioArtist: nil,
                folderEntries: [],
                folderTotalCount: 0,
                archiveEntries: [],
                archiveTotalCount: 0,
                archiveTotalUncompressedBytes: 0,
                fileSize: 0
            )
        }

        let preview: RichFilePreview
        switch category {
        case .image:
            async let imgInfo = BackgroundFileWorker.readImageInfo(url: url)
            async let fastThumb = AssetCache.shared.loadImageFileThumbnailAsync(forPath: path, maxPixels: 820)
            let resolvedInfo = await imgInfo
            let img: NSImage?
            if let fast = await fastThumb {
                img = fast
            } else {
                img = await generateQuickLookThumbnail(path: path, size: CGSize(width: 680, height: 480))
            }
            preview = RichFilePreview(
                path: path,
                exists: true,
                category: .image,
                detailedBadge: resolvedInfo.isAnimated
                    ? L10n.pick(
                        zh: "动图 \(ext.uppercased())",
                        en: "Animated \(ext.uppercased())"
                    )
                    : detailedBadge,
                thumbnail: img,
                isAnimatedImage: resolvedInfo.isAnimated,
                isPlayableVideo: false,
                textSnippet: nil,
                fileCodeLanguage: nil,
                fileTextInsight: nil,
                officeDocument: nil,
                rtfAttributed: nil,
                pageCount: nil,
                pixelWidth: resolvedInfo.width,
                pixelHeight: resolvedInfo.height,
                durationSeconds: nil,
                audioTitle: nil,
                audioArtist: nil,
                folderEntries: [],
                folderTotalCount: 0,
                archiveEntries: [],
                archiveTotalCount: 0,
                archiveTotalUncompressedBytes: 0,
                fileSize: size
            )

        case .pdf:
            let pdfResult = await BackgroundFileWorker.renderPDFThumbnail(path: path, maxDimension: 680)
            let thumb: NSImage?
            if let cg = pdfResult?.cgImage {
                thumb = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            } else {
                thumb = await generateQuickLookThumbnail(path: path, size: CGSize(width: 640, height: 480))
            }
            preview = RichFilePreview(
                path: path,
                exists: true,
                category: .pdf,
                detailedBadge: detailedBadge,
                thumbnail: thumb,
                isAnimatedImage: false,
                isPlayableVideo: false,
                textSnippet: nil,
                fileCodeLanguage: nil,
                fileTextInsight: nil,
                officeDocument: nil,
                rtfAttributed: nil,
                pageCount: pdfResult?.pageCount,
                pixelWidth: nil,
                pixelHeight: nil,
                durationSeconds: nil,
                audioTitle: nil,
                audioArtist: nil,
                folderEntries: [],
                folderTotalCount: 0,
                archiveEntries: [],
                archiveTotalCount: 0,
                archiveTotalUncompressedBytes: 0,
                fileSize: size
            )

        case .video:
            let videoMeta = await loadVideoMetadata(url: url)
            let thumb: NSImage?
            if let frame = videoMeta.frame {
                thumb = frame
            } else {
                thumb = await generateQuickLookThumbnail(path: path, size: CGSize(width: 680, height: 440))
            }
            preview = RichFilePreview(
                path: path,
                exists: true,
                category: .video,
                detailedBadge: detailedBadge,
                thumbnail: thumb,
                isAnimatedImage: false,
                isPlayableVideo: videoMeta.isPlayable,
                textSnippet: nil,
                fileCodeLanguage: nil,
                fileTextInsight: nil,
                officeDocument: nil,
                rtfAttributed: nil,
                pageCount: nil,
                pixelWidth: videoMeta.width,
                pixelHeight: videoMeta.height,
                durationSeconds: videoMeta.duration,
                audioTitle: nil,
                audioArtist: nil,
                folderEntries: [],
                folderTotalCount: 0,
                archiveEntries: [],
                archiveTotalCount: 0,
                archiveTotalUncompressedBytes: 0,
                fileSize: size
            )

        case .audio:
            let audioMeta = await loadAudioMetadata(url: url)
            let thumb: NSImage?
            if let artwork = audioMeta.artwork {
                thumb = artwork
            } else {
                thumb = await generateQuickLookThumbnail(path: path, size: CGSize(width: 300, height: 300))
            }
            preview = RichFilePreview(
                path: path,
                exists: true,
                category: .audio,
                detailedBadge: detailedBadge,
                thumbnail: thumb,
                isAnimatedImage: false,
                isPlayableVideo: false,
                textSnippet: nil,
                fileCodeLanguage: nil,
                fileTextInsight: nil,
                officeDocument: nil,
                rtfAttributed: nil,
                pageCount: nil,
                pixelWidth: nil,
                pixelHeight: nil,
                durationSeconds: audioMeta.duration,
                audioTitle: audioMeta.title,
                audioArtist: audioMeta.artist,
                folderEntries: [],
                folderTotalCount: 0,
                archiveEntries: [],
                archiveTotalCount: 0,
                archiveTotalUncompressedBytes: 0,
                fileSize: size
            )

        case .textCode:
            let snippet = await BackgroundFileWorker.readSafeTextSnippet(url: url, maxBytes: 8192)
            let fileLang = CodeLanguage.from(fileExtension: ext)
            let insight: TextInsight? = if let snippet {
                await BackgroundFileWorker.analyzeTextFileSnippet(snippet, fileExtension: ext)
            } else {
                nil
            }
            preview = RichFilePreview(
                path: path,
                exists: true,
                category: .textCode,
                detailedBadge: detailedBadge,
                thumbnail: nil,
                isAnimatedImage: false,
                isPlayableVideo: false,
                textSnippet: snippet,
                fileCodeLanguage: fileLang,
                fileTextInsight: insight,
                officeDocument: nil,
                rtfAttributed: nil,
                pageCount: nil,
                pixelWidth: nil,
                pixelHeight: nil,
                durationSeconds: nil,
                audioTitle: nil,
                audioArtist: nil,
                folderEntries: [],
                folderTotalCount: 0,
                archiveEntries: [],
                archiveTotalCount: 0,
                archiveTotalUncompressedBytes: 0,
                fileSize: size
            )

        case .folder:
            let scan = await BackgroundFileWorker.inspectFolder(url: url, maxEntries: 14)
            preview = RichFilePreview(
                path: path,
                exists: true,
                category: .folder,
                detailedBadge: detailedBadge,
                thumbnail: nil,
                isAnimatedImage: false,
                isPlayableVideo: false,
                textSnippet: nil,
                fileCodeLanguage: nil,
                fileTextInsight: nil,
                officeDocument: nil,
                rtfAttributed: nil,
                pageCount: nil,
                pixelWidth: nil,
                pixelHeight: nil,
                durationSeconds: nil,
                audioTitle: nil,
                audioArtist: nil,
                folderEntries: scan.entries,
                folderTotalCount: scan.totalCount,
                archiveEntries: [],
                archiveTotalCount: 0,
                archiveTotalUncompressedBytes: 0,
                fileSize: size
            )

        case .archive:
            var scanEntries: [ArchiveEntry] = []
            var scanTotalCount = 0
            var scanTotalUncompressed: UInt64 = 0
            var skippedTooLarge = false

            if let preScanned = preScannedArchiveCache.object(forKey: path as NSString)?.scan {
                scanEntries = preScanned.entries
                scanTotalCount = preScanned.totalCount
                scanTotalUncompressed = preScanned.totalUncompressedBytes
            } else {
                let archiveFormat = ArchiveFormatKind.detect(path: path)
                if archiveFormat == .zipLike {
                    if let zipScan = await BackgroundFileWorker.inspectZipArchive(url: url, maxEntries: 220) {
                        scanEntries = zipScan.entries
                        scanTotalCount = zipScan.totalCount
                        scanTotalUncompressed = zipScan.totalUncompressedBytes
                    } else if size > 250 * 1024 * 1024 {
                        // Large ZIP64 fallback: skip streaming bsdtar -tvf stall, offer direct background extraction!
                        skippedTooLarge = true
                    } else if let fallbackScan = await ArchiveInspectorService.inspectNonZipArchive(
                        url: url,
                        format: .zipLike,
                        maxEntries: 220
                    ) {
                        scanEntries = fallbackScan.entries
                        scanTotalCount = fallbackScan.totalCount
                        scanTotalUncompressed = fallbackScan.totalUncompressedBytes
                    }
                } else if let archiveFormat {
                    if BackgroundTaskPolicy.isTooLargeForLiveListing(format: archiveFormat, fileSizeBytes: size) {
                        skippedTooLarge = true
                    } else if let multiScan = await ArchiveInspectorService.inspectNonZipArchive(
                        url: url,
                        format: archiveFormat,
                        maxEntries: 220
                    ) {
                        scanEntries = multiScan.entries
                        scanTotalCount = multiScan.totalCount
                        scanTotalUncompressed = multiScan.totalUncompressedBytes
                    }
                }
            }

            let qlThumb = (scanEntries.isEmpty && !skippedTooLarge)
                ? await generateQuickLookThumbnail(path: path, size: CGSize(width: 600, height: 420))
                : nil
            preview = RichFilePreview(
                path: path,
                exists: true,
                category: .archive,
                detailedBadge: detailedBadge,
                thumbnail: qlThumb,
                isAnimatedImage: false,
                isPlayableVideo: false,
                textSnippet: nil,
                fileCodeLanguage: nil,
                fileTextInsight: nil,
                officeDocument: nil,
                rtfAttributed: nil,
                pageCount: nil,
                pixelWidth: nil,
                pixelHeight: nil,
                durationSeconds: nil,
                audioTitle: nil,
                audioArtist: nil,
                folderEntries: [],
                folderTotalCount: 0,
                archiveEntries: scanEntries,
                archiveTotalCount: scanTotalCount,
                archiveTotalUncompressedBytes: scanTotalUncompressed,
                archiveListingSkippedTooLarge: skippedTooLarge,
                fileSize: size
            )

        case .document, .generic:
            var officeDoc: OfficeDocumentPreview? = nil
            var rtfAttr: NSAttributedString? = nil
            var qlThumb: NSImage? = nil
            var fallbackText: String? = nil

            if category == .document && ["docx", "xlsx", "pptx"].contains(ext) {
                // Live interactive macOS System Preview (QLPreviewView) renders directly from the file URL;
                // only grab a quick lightweight poster frame (0.9s cap) so huge decks like 85MB PPTX never stall!
                async let quickPoster = generateQuickLookThumbnail(
                    path: path,
                    size: CGSize(width: 560, height: 420),
                    timeoutSeconds: 0.9
                )
                if let cachedOffice = preParsedOfficeCache.object(forKey: path as NSString)?.doc {
                    officeDoc = cachedOffice
                    qlThumb = await quickPoster
                } else {
                    async let parsedOffice = BackgroundFileWorker.parseOfficeDocument(url: url)
                    qlThumb = await quickPoster
                    officeDoc = await parsedOffice
                }
            } else if category == .document && ["rtf", "rtfd", "doc"].contains(ext) {
                async let quickPoster = generateQuickLookThumbnail(
                    path: path,
                    size: CGSize(width: 560, height: 420),
                    timeoutSeconds: 0.9
                )
                if ext == "rtfd" {
                    if await BackgroundFileWorker.isRTFDPackageWithinLimit(url: url) {
                        rtfAttr = try? NSAttributedString(
                            url: url,
                            options: [.documentType: NSAttributedString.DocumentType.rtfd],
                            documentAttributes: nil
                        )
                    }
                } else if let data = await BackgroundFileWorker.loadRichDocumentData(url: url, fileExtension: ext) {
                    if ext == "rtf" {
                        rtfAttr = NSAttributedString(rtf: data, documentAttributes: nil)
                    } else if ext == "doc" {
                        rtfAttr = try? NSAttributedString(
                            data: data,
                            options: [.documentType: NSAttributedString.DocumentType.docFormat],
                            documentAttributes: nil
                        )
                    }
                }
                qlThumb = await quickPoster
            } else {
                let targetSize = (category == .document)
                    ? CGSize(width: 560, height: 420)
                    : CGSize(width: 660, height: 480)
                let timeout = (category == .document) ? 0.9 : 2.5
                qlThumb = await generateQuickLookThumbnail(path: path, size: targetSize, timeoutSeconds: timeout)
                if qlThumb == nil && category == .generic && size > 0 && size <= 512_000 {
                    fallbackText = await BackgroundFileWorker.readSafeTextSnippet(url: url, maxBytes: 4096)
                }
            }

            preview = RichFilePreview(
                path: path,
                exists: true,
                category: category,
                detailedBadge: detailedBadge,
                thumbnail: qlThumb,
                isAnimatedImage: false,
                isPlayableVideo: false,
                textSnippet: fallbackText,
                fileCodeLanguage: nil,
                fileTextInsight: nil,
                officeDocument: officeDoc,
                rtfAttributed: rtfAttr,
                pageCount: nil,
                pixelWidth: nil,
                pixelHeight: nil,
                durationSeconds: nil,
                audioTitle: nil,
                audioArtist: nil,
                folderEntries: [],
                folderTotalCount: 0,
                archiveEntries: [],
                archiveTotalCount: 0,
                archiveTotalUncompressedBytes: 0,
                fileSize: size
            )
        }

        if richPreviewCache.count > 120 {
            richPreviewCache.removeAll()
        }
        richPreviewCache[path] = preview
        return preview
    }

    // MARK: - Native System Thumbnail & Media Extractors

    private func generateQuickLookThumbnail(path: String, size: CGSize, timeoutSeconds: Double = 2.5) async -> NSImage? {
        let url = URL(fileURLWithPath: path)
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: scale,
            representationTypes: .thumbnail
        )
        return await withCheckedContinuation { continuation in
            var resumed = false
            var timeoutTask: Task<Void, Never>?

            let finish: @MainActor (NSImage?) -> Void = { img in
                guard !resumed else { return }
                resumed = true
                timeoutTask?.cancel()
                timeoutTask = nil
                continuation.resume(returning: img)
            }

            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
                let image = rep?.nsImage
                Task { @MainActor in
                    finish(image)
                }
            }

            timeoutTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1000)))
                guard !Task.isCancelled, !resumed else { return }
                QLThumbnailGenerator.shared.cancel(request)
                finish(nil)
            }
        }
    }

    private func loadVideoMetadata(url: URL) async -> (frame: NSImage?, duration: Double?, width: Int?, height: Int?, isPlayable: Bool) {
        let asset = AVURLAsset(url: url)
        let isPlayable = (try? await asset.load(.isPlayable)) ?? false
        let duration = (try? await asset.load(.duration)).map { CMTimeGetSeconds($0) }
        let validDuration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }

        var width: Int?
        var height: Int?
        if let tracks = try? await asset.loadTracks(withMediaType: .video),
           let track = tracks.first,
           let naturalSize = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform) {
            let transformed = naturalSize.applying(transform)
            width = Int(abs(transformed.width).rounded())
            height = Int(abs(transformed.height).rounded())
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 480)
        let sampleTime = CMTime(seconds: min(1.0, (validDuration ?? 0) * 0.15), preferredTimescale: 600)
        let frame: NSImage? = if let result = try? await generator.image(at: sampleTime) {
            NSImage(cgImage: result.image, size: NSSize(width: result.image.width, height: result.image.height))
        } else {
            nil
        }

        return (frame, validDuration, width, height, isPlayable)
    }

    private func loadAudioMetadata(url: URL) async -> (artwork: NSImage?, duration: Double?, title: String?, artist: String?) {
        let asset = AVURLAsset(url: url)
        let duration = (try? await asset.load(.duration)).map { CMTimeGetSeconds($0) }
        let validDuration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }

        var title: String?
        var artist: String?
        var artwork: NSImage?

        if let metadata = try? await asset.load(.commonMetadata) {
            for item in metadata {
                guard let key = item.commonKey else { continue }
                switch key {
                case .commonKeyTitle:
                    title = try? await item.load(.stringValue)
                case .commonKeyArtist:
                    artist = try? await item.load(.stringValue)
                case .commonKeyArtwork:
                    if let data = try? await item.load(.dataValue), let img = NSImage(data: data) {
                        artwork = img
                    }
                default:
                    break
                }
            }
        }
        return (artwork, validDuration, title, artist)
    }

    static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - Single-Instance Inline Video Player Controller (Zero Decoder Leaks)

@Observable
final class InlineVideoPlayerController {
    static let shared = InlineVideoPlayerController()

    private(set) var activePath: String?
    private(set) var player: AVPlayer?
    private(set) var isPlaying: Bool = false
    private(set) var isMuted: Bool = true
    private(set) var playbackRate: Float = 1.0
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var isReady: Bool = false

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?

    private init() {}

    var progress: Double {
        guard duration > 0.05 else { return 0 }
        return min(max(currentTime / duration, 0), 1)
    }

    /// Loads & begins smooth muted loop playback for a single video path; immediately releases any previous player.
    func activate(path: String) {
        if activePath == path && player != nil {
            return
        }
        stop()
        activePath = path

        loadTask = Task { [weak self] in
            let url = URL(fileURLWithPath: path)
            let asset = AVURLAsset(url: url)
            let playable = (try? await asset.load(.isPlayable)) ?? false
            guard !Task.isCancelled, playable, let self, self.activePath == path else { return }

            let cmDuration = try? await asset.load(.duration)
            let secs = cmDuration.map(CMTimeGetSeconds) ?? 0
            guard !Task.isCancelled, self.activePath == path else { return }

            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 2.0

            let avPlayer = AVPlayer(playerItem: item)
            avPlayer.isMuted = true
            avPlayer.actionAtItemEnd = .none

            self.player = avPlayer
            self.duration = (secs.isFinite && secs > 0) ? secs : 0
            self.currentTime = 0
            self.isMuted = true
            self.playbackRate = 1.0
            self.isReady = true
            self.isPlaying = true

            // Loop cleanly when playback reaches end
            self.endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self, weak avPlayer] _ in
                MainActor.assumeIsolated {
                    guard let avPlayer else { return }
                    avPlayer.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                    avPlayer.play()
                    if let rate = self?.playbackRate, rate != 1.0 {
                        avPlayer.rate = rate
                    }
                }
            }

            // Lightweight 6.5Hz progress ticker (only runs while a video is actively visible)
            let interval = CMTime(seconds: 0.15, preferredTimescale: 600)
            self.timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                let t = CMTimeGetSeconds(time)
                guard t.isFinite else { return }
                Task { @MainActor [weak self] in
                    self?.currentTime = max(0, t)
                }
            }

            avPlayer.play()
        }
    }

    func togglePlayPause() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            if playbackRate != 1.0 {
                player.rate = playbackRate
            }
            isPlaying = true
        }
    }

    func cyclePlaybackRate() {
        let next: Float = switch playbackRate {
        case ..<0.9: 1.0
        case ..<1.4: 1.5
        case ..<1.9: 2.0
        default: 0.5
        }
        playbackRate = next
        if isPlaying, let player {
            player.rate = next
        }
    }

    /// Captures the current displayed video frame as lossless PNG bytes.
    func captureCurrentFramePNG() async -> Data? {
        guard let player, let asset = player.currentItem?.asset else { return nil }
        let timestamp = player.currentTime()
        return await Task.detached(priority: .userInitiated) {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
            guard let cgImage = try? await generator.image(at: timestamp).image else { return nil }
            let rep = NSBitmapImageRep(cgImage: cgImage)
            return rep.representation(using: .png, properties: [:])
        }.value
    }

    func toggleMute() {
        guard let player else { return }
        isMuted.toggle()
        player.isMuted = isMuted
    }

    func seek(toFraction fraction: Double) {
        guard let player, duration > 0.05 else { return }
        let clamped = min(max(fraction, 0), 1)
        let targetSeconds = clamped * duration
        currentTime = targetSeconds
        let target = CMTime(seconds: targetSeconds, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: CMTime(seconds: 0.05, preferredTimescale: 600), toleranceAfter: CMTime(seconds: 0.05, preferredTimescale: 600))
    }

    func stop() {
        loadTask?.cancel()
        loadTask = nil

        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let player {
            player.pause()
            player.replaceCurrentItem(with: nil)
            self.player = nil
        }
        activePath = nil
        isPlaying = false
        isReady = false
        playbackRate = 1.0
        currentTime = 0
        duration = 0
    }
}

// MARK: - Lightweight Inline Audio Player (with Progress & Seek)

@Observable
final class MiniAudioPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = MiniAudioPlayer()

    private var player: AVAudioPlayer?
    private(set) var playingPath: String?
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0

    @ObservationIgnored private var progressTimer: Timer?

    var progress: Double {
        guard duration > 0.05 else { return 0 }
        return min(max(currentTime / duration, 0), 1)
    }

    func isPlaying(path: String) -> Bool {
        playingPath == path && (player?.isPlaying ?? false)
    }

    func toggle(path: String) {
        if isPlaying(path: path) {
            stop()
            return
        }
        stop()
        let url = URL(fileURLWithPath: path)
        guard let newPlayer = try? AVAudioPlayer(contentsOf: url) else { return }
        newPlayer.delegate = self
        newPlayer.volume = 0.85
        if newPlayer.play() {
            player = newPlayer
            playingPath = path
            duration = newPlayer.duration
            currentTime = 0
            startTimer()
        }
    }

    func seek(path: String, toFraction fraction: Double) {
        guard playingPath == path, let player, player.duration > 0.05 else { return }
        let clamped = min(max(fraction, 0), 1)
        let target = clamped * player.duration
        player.currentTime = target
        currentTime = target
    }

    func stop() {
        progressTimer?.invalidate()
        progressTimer = nil
        player?.stop()
        player = nil
        playingPath = nil
        currentTime = 0
        duration = 0
    }

    private func startTimer() {
        progressTimer?.invalidate()
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let player = self.player, player.isPlaying else { return }
                self.currentTime = player.currentTime
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        progressTimer = timer
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            MiniAudioPlayer.shared.stop()
        }
    }
}
