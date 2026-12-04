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

struct RichFilePreview {
    let path: String
    let category: FilePreviewCategory
    let thumbnail: NSImage?
    let textSnippet: String?
    let pageCount: Int?
    let pixelWidth: Int?
    let pixelHeight: Int?
    let durationSeconds: Double?
    let audioTitle: String?
    let audioArtist: String?
    let folderEntries: [FolderChildEntry]
    let folderTotalCount: Int
    let fileSize: Int64
}

/// Off-main-thread file I/O and rasterization helpers so scrolling & quick-peeking stay locked at 120fps.
nonisolated private enum BackgroundFileWorker {
    struct PDFRenderResult: Sendable {
        let cgImage: CGImage
        let pageCount: Int
    }

    struct FolderScanResult: Sendable {
        let entries: [FolderChildEntry]
        let totalCount: Int
    }

    @concurrent
    static func renderPDFThumbnail(path: String, maxDimension: CGFloat) async -> PDFRenderResult? {
        let url = URL(fileURLWithPath: path)
        guard let doc = PDFDocument(url: url),
              let page = doc.page(at: 0) else {
            return nil
        }
        let bounds = page.bounds(for: .mediaBox)
        let aspect = bounds.width / max(bounds.height, 1)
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
    static func readImagePixelSize(url: URL) async -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        return (5...8).contains(orientation) ? (h, w) : (w, h)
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
}

/// Universal macOS file preview & thumbnail engine combining QuickLookThumbnailing,
/// PDFKit, AVFoundation, ImageIO, and off-main-thread UTF-8 / directory inspection.
final class FilePreviewService {
    static let shared = FilePreviewService()

    private let listThumbCache = NSCache<NSString, NSImage>()
    private var richPreviewCache: [String: RichFilePreview] = [:]
    private var negativeListThumbPaths: Set<String> = []

    private init() {
        listThumbCache.countLimit = 260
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
        let category = FilePreviewCategory.classify(path: path)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0

        let preview: RichFilePreview
        switch category {
        case .image:
            async let dims = BackgroundFileWorker.readImagePixelSize(url: url)
            async let fastThumb = AssetCache.shared.loadImageFileThumbnailAsync(forPath: path, maxPixels: 720)
            let resolvedDims = await dims
            let img: NSImage?
            if let fast = await fastThumb {
                img = fast
            } else {
                img = await generateQuickLookThumbnail(path: path, size: CGSize(width: 600, height: 420))
            }
            preview = RichFilePreview(
                path: path,
                category: .image,
                thumbnail: img,
                textSnippet: nil,
                pageCount: nil,
                pixelWidth: resolvedDims?.width,
                pixelHeight: resolvedDims?.height,
                durationSeconds: nil,
                audioTitle: nil,
                audioArtist: nil,
                folderEntries: [],
                folderTotalCount: 0,
                fileSize: size
            )

        case .pdf:
            let pdfResult = await BackgroundFileWorker.renderPDFThumbnail(path: path, maxDimension: 620)
            let thumb: NSImage?
            if let cg = pdfResult?.cgImage {
                thumb = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            } else {
                thumb = await generateQuickLookThumbnail(path: path, size: CGSize(width: 560, height: 420))
            }
            preview = RichFilePreview(
                path: path,
                category: .pdf,
                thumbnail: thumb,
                textSnippet: nil,
                pageCount: pdfResult?.pageCount,
                pixelWidth: nil,
                pixelHeight: nil,
                durationSeconds: nil,
                audioTitle: nil,
                audioArtist: nil,
                folderEntries: [],
                folderTotalCount: 0,
                fileSize: size
            )

        case .video:
            let videoMeta = await loadVideoMetadata(url: url)
            let thumb: NSImage?
            if let frame = videoMeta.frame {
                thumb = frame
            } else {
                thumb = await generateQuickLookThumbnail(path: path, size: CGSize(width: 600, height: 400))
            }
            preview = RichFilePreview(
                path: path,
                category: .video,
                thumbnail: thumb,
                textSnippet: nil,
                pageCount: nil,
                pixelWidth: videoMeta.width,
                pixelHeight: videoMeta.height,
                durationSeconds: videoMeta.duration,
                audioTitle: nil,
                audioArtist: nil,
                folderEntries: [],
                folderTotalCount: 0,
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
                category: .audio,
                thumbnail: thumb,
                textSnippet: nil,
                pageCount: nil,
                pixelWidth: nil,
                pixelHeight: nil,
                durationSeconds: audioMeta.duration,
                audioTitle: audioMeta.title,
                audioArtist: audioMeta.artist,
                folderEntries: [],
                folderTotalCount: 0,
                fileSize: size
            )

        case .textCode:
            let snippet = await BackgroundFileWorker.readSafeTextSnippet(url: url, maxBytes: 6144)
            preview = RichFilePreview(
                path: path,
                category: .textCode,
                thumbnail: nil,
                textSnippet: snippet,
                pageCount: nil,
                pixelWidth: nil,
                pixelHeight: nil,
                durationSeconds: nil,
                audioTitle: nil,
                audioArtist: nil,
                folderEntries: [],
                folderTotalCount: 0,
                fileSize: size
            )

        case .folder:
            let scan = await BackgroundFileWorker.inspectFolder(url: url, maxEntries: 10)
            preview = RichFilePreview(
                path: path,
                category: .folder,
                thumbnail: nil,
                textSnippet: nil,
                pageCount: nil,
                pixelWidth: nil,
                pixelHeight: nil,
                durationSeconds: nil,
                audioTitle: nil,
                audioArtist: nil,
                folderEntries: scan.entries,
                folderTotalCount: scan.totalCount,
                fileSize: size
            )

        case .document, .archive, .generic:
            let qlThumb = await generateQuickLookThumbnail(path: path, size: CGSize(width: 580, height: 420))
            let fallbackText: String?
            if qlThumb == nil && category == .generic && size > 0 && size <= 512_000 {
                fallbackText = await BackgroundFileWorker.readSafeTextSnippet(url: url, maxBytes: 4096)
            } else {
                fallbackText = nil
            }
            preview = RichFilePreview(
                path: path,
                category: category,
                thumbnail: qlThumb,
                textSnippet: fallbackText,
                pageCount: nil,
                pixelWidth: nil,
                pixelHeight: nil,
                durationSeconds: nil,
                audioTitle: nil,
                audioArtist: nil,
                folderEntries: [],
                folderTotalCount: 0,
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

    private func generateQuickLookThumbnail(path: String, size: CGSize) async -> NSImage? {
        let url = URL(fileURLWithPath: path)
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: scale,
            representationTypes: .thumbnail
        )
        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
                continuation.resume(returning: rep?.nsImage)
            }
        }
    }

    private func loadVideoMetadata(url: URL) async -> (frame: NSImage?, duration: Double?, width: Int?, height: Int?) {
        let asset = AVURLAsset(url: url)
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
        generator.maximumSize = CGSize(width: 640, height: 420)
        let sampleTime = CMTime(seconds: min(1.0, (validDuration ?? 0) * 0.15), preferredTimescale: 600)
        let frame: NSImage? = if let result = try? await generator.image(at: sampleTime) {
            NSImage(cgImage: result.image, size: NSSize(width: result.image.width, height: result.image.height))
        } else {
            nil
        }

        return (frame, validDuration, width, height)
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

/// Lightweight inline audio audition player for copied audio files in Quick Peek.
@Observable
final class MiniAudioPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = MiniAudioPlayer()

    private var player: AVAudioPlayer?
    private(set) var playingPath: String?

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
        }
    }

    func stop() {
        player?.stop()
        player = nil
        playingPath = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            MiniAudioPlayer.shared.stop()
        }
    }
}
