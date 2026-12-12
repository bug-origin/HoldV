import AppKit
import CoreGraphics
import Foundation
import HoldVCore
import ImageIO
import PDFKit
import UniformTypeIdentifiers

enum PDFMergeSource: Sendable {
    case pdf(URL)
    case image(URL)
}

enum PDFOperationOutcome: Sendable {
    case created(url: URL, pageCount: Int, byteSize: Int64)
    case cancelled
    case failed(String)
}

enum PDFCompressOutcome: Sendable {
    case compressed(url: URL, originalBytes: Int64, compressedBytes: Int64, pageCount: Int)
    case alreadyOptimal(originalBytes: Int64)
    case cancelled
    case failed(String)
}

enum PDFPNGExportOutcome: Sendable {
    case exported(pngData: Data, width: Int, height: Int, pageCount: Int)
    case failed(String)
}

/// Pure-native offline PDF toolbox powered exclusively by `PDFKit + CoreGraphics + ImageIO`
/// (zero third-party dependencies, zero network uploads — ideal for resumes, IDs, and contracts).
enum PDFToolboxService {
    private nonisolated static let maxCompressPages = 240
    private nonisolated static let maxWatermarkPages = 300

    /// Collects all mergeable PDF files and images (both clipboard blobs and local image files) in selection order.
    static func mergeableSources(from items: [ClipboardItem], blobs: BlobStorage) -> [PDFMergeSource] {
        var out: [PDFMergeSource] = []
        var seenPaths = Set<String>()
        let fm = FileManager.default

        for item in items {
            if item.kind == .image, let key = item.imageBlobKey {
                let url = blobs.url(forKey: key)
                if fm.fileExists(atPath: url.path) {
                    out.append(.image(url))
                }
                continue
            }
            if item.kind == .file {
                for rawPath in item.filePaths {
                    guard fm.fileExists(atPath: rawPath), seenPaths.insert(rawPath).inserted else { continue }
                    let ext = URL(fileURLWithPath: rawPath).pathExtension.lowercased()
                    if ext == "pdf" {
                        out.append(.pdf(URL(fileURLWithPath: rawPath)))
                    } else if ClipboardItem.imageFileExtensions.contains(ext) {
                        out.append(.image(URL(fileURLWithPath: rawPath)))
                    }
                }
            }
        }
        return out
    }

    // MARK: - 1. Merge Multiple Images / PDFs into One PDF

    nonisolated static func mergeToPDF(
        sources: [PDFMergeSource],
        cancelToken: CancellableOperationToken = CancellableOperationToken(),
        onProgress: (@Sendable (Double?, String) -> Void)? = nil
    ) async -> PDFOperationOutcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = mergeToPDFSync(sources: sources, cancelToken: cancelToken, onProgress: onProgress)
                continuation.resume(returning: result)
            }
        }
    }

    private nonisolated static func mergeToPDFSync(
        sources: [PDFMergeSource],
        cancelToken: CancellableOperationToken,
        onProgress: (@Sendable (Double?, String) -> Void)?
    ) -> PDFOperationOutcome {
        guard !sources.isEmpty else {
            return .failed(L10n.pick(zh: "没有可合并的图片或 PDF", en: "No images or PDFs to merge"))
        }
        if cancelToken.isCancelled { return .cancelled }

        let fm = FileManager.default
        let outDir = fm.temporaryDirectory.appendingPathComponent("HoldV-PDFs", isDirectory: true)
        do {
            try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        } catch {
            return .failed(error.localizedDescription)
        }

        let stamp = Int(Date().timeIntervalSince1970)
        let suffix = UUID().uuidString.prefix(5)
        let outURL = outDir.appendingPathComponent("HoldV-Merged-\(stamp)-\(suffix).pdf")

        let merged = PDFDocument()
        var insertedPages = 0

        for (idx, source) in sources.enumerated() {
            if cancelToken.isCancelled { return .cancelled }
            let frac = Double(idx) / Double(max(1, sources.count))
            onProgress?(0.06 + frac * 0.80, L10n.pick(
                zh: "正在合并 (\(idx + 1)/\(sources.count))…",
                en: "Merging (\(idx + 1)/\(sources.count))…"
            ))

            switch source {
            case .pdf(let url):
                guard let doc = PDFDocument(url: url) else { continue }
                for pageIdx in 0..<doc.pageCount {
                    if cancelToken.isCancelled { return .cancelled }
                    if let page = doc.page(at: pageIdx) {
                        merged.insert(page, at: insertedPages)
                        insertedPages += 1
                    }
                }

            case .image(let url):
                guard let page = makePDFPage(fromImageURL: url) else { continue }
                merged.insert(page, at: insertedPages)
                insertedPages += 1
            }
        }

        guard insertedPages > 0 else {
            return .failed(L10n.pick(zh: "未能读取有效页面", en: "No readable pages found"))
        }
        if cancelToken.isCancelled { return .cancelled }

        onProgress?(0.92, L10n.pick(zh: "正在写入合并后的 PDF…", en: "Writing merged PDF…"))
        guard merged.write(to: outURL) else {
            return .failed(L10n.pick(zh: "保存合并 PDF 失败", en: "Failed to save merged PDF"))
        }

        let size = (try? fm.attributesOfItem(atPath: outURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        return .created(url: outURL, pageCount: insertedPages, byteSize: size)
    }

    private nonisolated static func makePDFPage(fromImageURL url: URL) -> PDFPage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 2400,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }

        // Normalize oversized camera photos to an A4-proportional PDF coordinate box (max width 612pt)
        let pxW = CGFloat(cgImage.width)
        let pxH = CGFloat(cgImage.height)
        guard pxW > 0, pxH > 0 else { return nil }
        let maxPageDimension: CGFloat = 842
        let scale = min(1.0, maxPageDimension / max(pxW, pxH))
        let pageSize = NSSize(width: round(pxW * scale), height: round(pxH * scale))
        let image = NSImage(cgImage: cgImage, size: pageSize)
        return PDFPage(image: image)
    }

    // MARK: - 2. Offline PDF Compression (CoreGraphics + ImageIO JPEG Re-encode)

    nonisolated static func compressPDF(
        sourceURL: URL,
        jpegQuality: CGFloat = 0.60,
        targetDPI: CGFloat = 144,
        cancelToken: CancellableOperationToken = CancellableOperationToken(),
        onProgress: (@Sendable (Double?, String) -> Void)? = nil
    ) async -> PDFCompressOutcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = compressPDFSync(
                    sourceURL: sourceURL,
                    jpegQuality: jpegQuality,
                    targetDPI: targetDPI,
                    cancelToken: cancelToken,
                    onProgress: onProgress
                )
                continuation.resume(returning: result)
            }
        }
    }

    private nonisolated static func compressPDFSync(
        sourceURL: URL,
        jpegQuality: CGFloat,
        targetDPI: CGFloat,
        cancelToken: CancellableOperationToken,
        onProgress: (@Sendable (Double?, String) -> Void)?
    ) -> PDFCompressOutcome {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceURL.path) else {
            return .failed(L10n.pick(zh: "PDF 文件不存在", en: "PDF file not found"))
        }
        let originalBytes = (try? fm.attributesOfItem(atPath: sourceURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard let doc = PDFDocument(url: sourceURL), doc.pageCount > 0 else {
            return .failed(L10n.pick(zh: "无法读取此 PDF（可能已加密）", en: "Could not open PDF (may be encrypted)"))
        }
        if doc.isLocked {
            return .failed(L10n.pick(zh: "已加密 PDF 暂不支持离线压缩", en: "Encrypted PDFs cannot be compressed offline"))
        }
        guard doc.pageCount <= maxCompressPages else {
            return .failed(L10n.pick(
                zh: "PDF 页数过多（\(doc.pageCount) 页，上限 \(maxCompressPages) 页）",
                en: "PDF has too many pages (\(doc.pageCount), max \(maxCompressPages))"
            ))
        }

        let outDir = fm.temporaryDirectory.appendingPathComponent("HoldV-PDFs", isDirectory: true)
        do {
            try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        } catch {
            return .failed(error.localizedDescription)
        }

        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let stamp = Int(Date().timeIntervalSince1970)
        let outURL = outDir.appendingPathComponent("\(stem)_压缩_\(stamp).pdf")

        guard let consumer = CGDataConsumer(url: outURL as CFURL) else {
            return .failed(L10n.pick(zh: "无法创建输出文件", en: "Could not create output PDF"))
        }
        var initialBox = doc.page(at: 0)?.bounds(for: .mediaBox) ?? CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let pdfCtx = CGContext(consumer: consumer, mediaBox: &initialBox, nil) else {
            return .failed(L10n.pick(zh: "无法初始化 PDF 压缩引擎", en: "Could not initialize PDF context"))
        }

        let total = doc.pageCount
        let renderScale = targetDPI / 72.0

        for idx in 0..<total {
            if cancelToken.isCancelled {
                pdfCtx.closePDF()
                try? fm.removeItem(at: outURL)
                return .cancelled
            }
            onProgress?(Double(idx) / Double(total), L10n.pick(
                zh: "离线压缩第 \(idx + 1)/\(total) 页…",
                en: "Compressing page \(idx + 1)/\(total)…"
            ))

            autoreleasepool {
                guard let page = doc.page(at: idx) else { return }
                var box = page.bounds(for: .mediaBox)
                if box.width < 1 || box.height < 1 {
                    box = CGRect(x: 0, y: 0, width: 595, height: 842)
                }
                let pxW = max(1, min(2600, Int((box.width * renderScale).rounded())))
                let pxH = max(1, min(2600, Int((box.height * renderScale).rounded())))

                let colorSpace = CGColorSpaceCreateDeviceRGB()
                guard let bitmapCtx = CGContext(
                    data: nil,
                    width: pxW,
                    height: pxH,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ) else { return }

                bitmapCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                bitmapCtx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
                bitmapCtx.interpolationQuality = .high
                bitmapCtx.scaleBy(x: CGFloat(pxW) / box.width, y: CGFloat(pxH) / box.height)
                bitmapCtx.translateBy(x: -box.origin.x, y: -box.origin.y)
                page.draw(with: .mediaBox, to: bitmapCtx)

                guard let rendered = bitmapCtx.makeImage() else { return }
                let jpegData = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(
                    jpegData,
                    UTType.jpeg.identifier as CFString,
                    1,
                    nil
                ) else { return }
                let destProps: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: jpegQuality]
                CGImageDestinationAddImage(dest, rendered, destProps as CFDictionary)
                guard CGImageDestinationFinalize(dest),
                      let jpegProvider = CGDataProvider(data: jpegData as CFData),
                      let jpegImage = CGImage(
                        jpegDataProviderSource: jpegProvider,
                        decode: nil,
                        shouldInterpolate: true,
                        intent: .defaultIntent
                      ) else {
                    return
                }

                var pageBox = CGRect(origin: .zero, size: box.size)
                pdfCtx.beginPage(mediaBox: &pageBox)
                pdfCtx.draw(jpegImage, in: pageBox)
                pdfCtx.endPage()
            }
        }

        pdfCtx.closePDF()

        let compressedBytes = (try? fm.attributesOfItem(atPath: outURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard compressedBytes > 0 else {
            try? fm.removeItem(at: outURL)
            return .failed(L10n.pick(zh: "压缩输出为空", en: "Compressed PDF was empty"))
        }

        // If original PDF was already tiny vector text and re-encoding did not shrink it, report cleanly
        if originalBytes > 0 && compressedBytes >= Int64(Double(originalBytes) * 0.96) {
            try? fm.removeItem(at: outURL)
            return .alreadyOptimal(originalBytes: originalBytes)
        }

        return .compressed(
            url: outURL,
            originalBytes: originalBytes,
            compressedBytes: compressedBytes,
            pageCount: total
        )
    }

    // MARK: - 3. Vector-Preserving Diagonal Anti-Theft Watermark

    nonisolated static func applyDiagonalWatermark(
        sourceURL: URL,
        watermarkText: String,
        cancelToken: CancellableOperationToken = CancellableOperationToken(),
        onProgress: (@Sendable (Double?, String) -> Void)? = nil
    ) async -> PDFOperationOutcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = applyDiagonalWatermarkSync(
                    sourceURL: sourceURL,
                    watermarkText: watermarkText,
                    cancelToken: cancelToken,
                    onProgress: onProgress
                )
                continuation.resume(returning: result)
            }
        }
    }

    private nonisolated static func applyDiagonalWatermarkSync(
        sourceURL: URL,
        watermarkText: String,
        cancelToken: CancellableOperationToken,
        onProgress: (@Sendable (Double?, String) -> Void)?
    ) -> PDFOperationOutcome {
        let cleanText = watermarkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else {
            return .failed(L10n.pick(zh: "水印文字不能为空", en: "Watermark text cannot be empty"))
        }
        let fm = FileManager.default
        guard let doc = PDFDocument(url: sourceURL), doc.pageCount > 0 else {
            return .failed(L10n.pick(zh: "无法读取此 PDF", en: "Could not open PDF"))
        }
        if doc.isLocked {
            return .failed(L10n.pick(zh: "已加密 PDF 暂不支持添加水印", en: "Encrypted PDFs cannot be watermarked"))
        }
        guard doc.pageCount <= maxWatermarkPages else {
            return .failed(L10n.pick(
                zh: "PDF 页数超过上限（\(maxWatermarkPages) 页）",
                en: "PDF exceeds \(maxWatermarkPages)-page limit"
            ))
        }

        let outDir = fm.temporaryDirectory.appendingPathComponent("HoldV-PDFs", isDirectory: true)
        do {
            try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        } catch {
            return .failed(error.localizedDescription)
        }

        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let stamp = Int(Date().timeIntervalSince1970)
        let outURL = outDir.appendingPathComponent("\(stem)_水印_\(stamp).pdf")

        guard let consumer = CGDataConsumer(url: outURL as CFURL) else {
            return .failed(L10n.pick(zh: "无法创建输出文件", en: "Could not create watermarked PDF"))
        }
        var initialBox = doc.page(at: 0)?.bounds(for: .mediaBox) ?? CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let pdfCtx = CGContext(consumer: consumer, mediaBox: &initialBox, nil) else {
            return .failed(L10n.pick(zh: "无法初始化 PDF 绘制上下文", en: "Could not initialize PDF context"))
        }

        let total = doc.pageCount
        for idx in 0..<total {
            if cancelToken.isCancelled {
                pdfCtx.closePDF()
                try? fm.removeItem(at: outURL)
                return .cancelled
            }
            onProgress?(Double(idx) / Double(total), L10n.pick(
                zh: "正在加水印 (\(idx + 1)/\(total))…",
                en: "Watermarking page \(idx + 1)/\(total)…"
            ))

            autoreleasepool {
                guard let page = doc.page(at: idx) else { return }
                var box = page.bounds(for: .mediaBox)
                if box.width < 1 || box.height < 1 {
                    box = CGRect(x: 0, y: 0, width: 595, height: 842)
                }
                var pageBox = CGRect(origin: .zero, size: box.size)
                pdfCtx.beginPage(mediaBox: &pageBox)

                // 1. Draw original PDF page at 100% original vector fidelity
                pdfCtx.saveGState()
                pdfCtx.translateBy(x: -box.origin.x, y: -box.origin.y)
                page.draw(with: .mediaBox, to: pdfCtx)
                pdfCtx.restoreGState()

                // 2. Stamp subtle tiled diagonal anti-theft watermark across the page
                drawDiagonalWatermarkOverlay(text: cleanText, in: pageBox, context: pdfCtx)

                pdfCtx.endPage()
            }
        }

        pdfCtx.closePDF()
        let byteSize = (try? fm.attributesOfItem(atPath: outURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        return .created(url: outURL, pageCount: total, byteSize: byteSize)
    }

    private nonisolated static func drawDiagonalWatermarkOverlay(
        text: String,
        in pageRect: CGRect,
        context: CGContext
    ) {
        let baseFontSize = max(14, min(26, min(pageRect.width, pageRect.height) * 0.032))
        let font = NSFont.systemFont(ofSize: baseFontSize, weight: .semibold)
        let color = NSColor(srgbRed: 0.44, green: 0.47, blue: 0.53, alpha: 0.24)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let textSize = attrStr.size()
        guard textSize.width > 0, textSize.height > 0 else { return }

        let stepX = max(textSize.width + 72, pageRect.width * 0.42)
        let stepY = max(textSize.height + 96, pageRect.height * 0.24)
        let diag = hypot(pageRect.width, pageRect.height)

        context.saveGState()
        context.translateBy(x: pageRect.midX, y: pageRect.midY)
        context.rotate(by: -30.0 * .pi / 180.0)

        let nsCtx = NSGraphicsContext(cgContext: context, flipped: false)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = nsCtx
        defer { NSGraphicsContext.current = previous }

        var y = -diag * 0.65
        var rowIndex = 0
        while y <= diag * 0.65 {
            var x = -diag * 0.65 + (rowIndex % 2 == 1 ? stepX * 0.45 : 0)
            while x <= diag * 0.65 {
                attrStr.draw(at: NSPoint(x: x - textSize.width * 0.5, y: y - textSize.height * 0.5))
                x += stepX
            }
            y += stepY
            rowIndex += 1
        }

        context.restoreGState()
    }

    // MARK: - 4. Export Crisp High-Res PNG from PDF Page

    nonisolated static func exportPageToPNG(
        sourceURL: URL,
        pageIndex: Int = 0,
        maxPixels: CGFloat = 2200
    ) async -> PDFPNGExportOutcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = exportPageToPNGSync(sourceURL: sourceURL, pageIndex: pageIndex, maxPixels: maxPixels)
                continuation.resume(returning: result)
            }
        }
    }

    private nonisolated static func exportPageToPNGSync(
        sourceURL: URL,
        pageIndex: Int,
        maxPixels: CGFloat
    ) -> PDFPNGExportOutcome {
        guard let doc = PDFDocument(url: sourceURL), doc.pageCount > 0 else {
            return .failed(L10n.pick(zh: "无法读取 PDF 页面", en: "Could not open PDF page"))
        }
        let safeIndex = min(max(0, pageIndex), doc.pageCount - 1)
        guard let page = doc.page(at: safeIndex) else {
            return .failed(L10n.pick(zh: "PDF 页面不可用", en: "PDF page unavailable"))
        }
        let box = page.bounds(for: .mediaBox)
        guard box.width > 0, box.height > 0 else {
            return .failed(L10n.pick(zh: "PDF 页面尺寸异常", en: "Invalid PDF page bounds"))
        }

        let scale = min(3.0, maxPixels / max(box.width, box.height))
        let pxW = max(1, Int((box.width * scale).rounded()))
        let pxH = max(1, Int((box.height * scale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return .failed(L10n.pick(zh: "渲染 PNG 失败", en: "Failed to render PNG"))
        }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: CGFloat(pxW) / box.width, y: CGFloat(pxH) / box.height)
        ctx.translateBy(x: -box.origin.x, y: -box.origin.y)
        page.draw(with: .mediaBox, to: ctx)

        guard let cgImage = ctx.makeImage() else {
            return .failed(L10n.pick(zh: "生成 PNG 图像失败", en: "Failed to generate PNG"))
        }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else {
            return .failed(L10n.pick(zh: "编码 PNG 失败", en: "Failed to encode PNG"))
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            return .failed(L10n.pick(zh: "写入 PNG 失败", en: "Failed to finalize PNG"))
        }
        return .exported(pngData: mutableData as Data, width: pxW, height: pxH, pageCount: doc.pageCount)
    }
}
