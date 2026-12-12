import AppKit
import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import HoldVCore
import ImageIO
import UniformTypeIdentifiers

enum ImageOptimizeOutcome: Sendable {
    case processed(
        fileURL: URL,
        imageData: Data,
        originalBytes: Int64,
        outputBytes: Int64,
        strippedTagSummary: String?
    )
    case failed(String)
}

enum MediaFileOperationOutcome: Sendable {
    case created(url: URL, originalBytes: Int64, outputBytes: Int64, detail: String)
    case cancelled
    case failed(String)
}

/// Pure-native macOS image & video optimization + streaming SHA-256 engine
/// (`ImageIO` + `AVFoundation` + `CryptoKit`, zero third-party binaries or network calls).
enum MediaOptimizationService {

    // MARK: - 1. Strip EXIF / GPS / Camera Privacy Metadata

    nonisolated static func stripImageMetadata(
        sourceURL: URL?,
        sourceData: Data?,
        suggestedStem: String = "image"
    ) async -> ImageOptimizeOutcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = stripImageMetadataSync(
                    sourceURL: sourceURL,
                    sourceData: sourceData,
                    suggestedStem: suggestedStem
                )
                continuation.resume(returning: result)
            }
        }
    }

    private nonisolated static func stripImageMetadataSync(
        sourceURL: URL?,
        sourceData: Data?,
        suggestedStem: String
    ) -> ImageOptimizeOutcome {
        let fm = FileManager.default
        let imageSource: CGImageSource?
        let originalBytes: Int64
        let stem: String

        if let url = sourceURL, fm.fileExists(atPath: url.path) {
            imageSource = CGImageSourceCreateWithURL(url as CFURL, nil)
            originalBytes = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            stem = url.deletingPathExtension().lastPathComponent
        } else if let data = sourceData {
            imageSource = CGImageSourceCreateWithData(data as CFData, nil)
            originalBytes = Int64(data.count)
            stem = suggestedStem
        } else {
            return .failed(L10n.pick(zh: "找不到图片数据", en: "Image data not found"))
        }

        guard let src = imageSource else {
            return .failed(L10n.pick(zh: "无法解码图片格式", en: "Could not decode image"))
        }

        // Inspect existing metadata dictionaries to report what sensitive metadata was scrubbed
        let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
        var foundTags: [String] = []
        if props[kCGImagePropertyGPSDictionary] != nil { foundTags.append("GPS") }
        if props[kCGImagePropertyExifDictionary] != nil { foundTags.append("EXIF") }
        if props[kCGImagePropertyIPTCDictionary] != nil { foundTags.append("IPTC") }
        if props[kCGImagePropertyMakerAppleDictionary] != nil { foundTags.append("Apple Maker") }

        let decodeOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 6144,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(src, 0, decodeOpts as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return .failed(L10n.pick(zh: "解码图片像素失败", en: "Failed to decode image pixels"))
        }

        let hasAlpha = cgImageHasAlpha(cgImage)
        let targetType: UTType = hasAlpha ? .png : .jpeg
        let ext = hasAlpha ? "png" : "jpg"

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, targetType.identifier as CFString, 1, nil) else {
            return .failed(L10n.pick(zh: "创建纯净图片编码器失败", en: "Failed to create clean image encoder"))
        }

        // Explicitly write ZERO EXIF / GPS / TIFF / IPTC dictionaries
        var destProps: [CFString: Any] = [:]
        if !hasAlpha {
            destProps[kCGImageDestinationLossyCompressionQuality] = 0.92
        }
        CGImageDestinationAddImage(dest, cgImage, destProps.isEmpty ? nil : (destProps as CFDictionary))
        guard CGImageDestinationFinalize(dest) else {
            return .failed(L10n.pick(zh: "写出纯净图片失败", en: "Failed to write clean image"))
        }

        let finalData = outData as Data
        let outDir = fm.temporaryDirectory.appendingPathComponent("HoldV-Media", isDirectory: true)
        try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970)
        let outURL = outDir.appendingPathComponent("\(stem)_无EXIF_\(stamp).\(ext)")
        do {
            try finalData.write(to: outURL, options: .atomic)
        } catch {
            return .failed(error.localizedDescription)
        }

        let summary: String? = foundTags.isEmpty ? nil : foundTags.joined(separator: " / ")
        return .processed(
            fileURL: outURL,
            imageData: finalData,
            originalBytes: originalBytes,
            outputBytes: Int64(finalData.count),
            strippedTagSummary: summary
        )
    }

    // MARK: - 2. Universal Convert & Compress to Compact JPG (HEIC / WebP / PNG / Large JPG)

    nonisolated static func compressToCompactJPG(
        sourceURL: URL?,
        sourceData: Data?,
        suggestedStem: String = "image",
        quality: CGFloat = 0.80,
        maxPixels: Int = 2400
    ) async -> ImageOptimizeOutcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = compressToCompactJPGSync(
                    sourceURL: sourceURL,
                    sourceData: sourceData,
                    suggestedStem: suggestedStem,
                    quality: quality,
                    maxPixels: maxPixels
                )
                continuation.resume(returning: result)
            }
        }
    }

    private nonisolated static func compressToCompactJPGSync(
        sourceURL: URL?,
        sourceData: Data?,
        suggestedStem: String,
        quality: CGFloat,
        maxPixels: Int
    ) -> ImageOptimizeOutcome {
        let fm = FileManager.default
        let imageSource: CGImageSource?
        let originalBytes: Int64
        let stem: String

        if let url = sourceURL, fm.fileExists(atPath: url.path) {
            imageSource = CGImageSourceCreateWithURL(url as CFURL, nil)
            originalBytes = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            stem = url.deletingPathExtension().lastPathComponent
        } else if let data = sourceData {
            imageSource = CGImageSourceCreateWithData(data as CFData, nil)
            originalBytes = Int64(data.count)
            stem = suggestedStem
        } else {
            return .failed(L10n.pick(zh: "找不到图片数据", en: "Image data not found"))
        }

        guard let src = imageSource else {
            return .failed(L10n.pick(zh: "无法解码图片格式", en: "Could not decode image"))
        }

        let decodeOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(src, 0, decodeOpts as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return .failed(L10n.pick(zh: "解码图片失败", en: "Failed to decode image"))
        }

        // Flatten alpha onto crisp white background so transparent PNGs never turn black in JPG
        let opaqueImage: CGImage
        if cgImageHasAlpha(decoded),
           let ctx = CGContext(
            data: nil,
            width: decoded.width,
            height: decoded.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
           ) {
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: decoded.width, height: decoded.height))
            ctx.draw(decoded, in: CGRect(x: 0, y: 0, width: decoded.width, height: decoded.height))
            opaqueImage = ctx.makeImage() ?? decoded
        } else {
            opaqueImage = decoded
        }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return .failed(L10n.pick(zh: "无法创建 JPG 编码器", en: "Failed to create JPG encoder"))
        }
        let destProps: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(dest, opaqueImage, destProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return .failed(L10n.pick(zh: "生成 JPG 失败", en: "Failed to finalize JPG"))
        }

        let finalData = outData as Data
        let outDir = fm.temporaryDirectory.appendingPathComponent("HoldV-Media", isDirectory: true)
        try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970)
        let outURL = outDir.appendingPathComponent("\(stem)_compact_\(stamp).jpg")
        do {
            try finalData.write(to: outURL, options: .atomic)
        } catch {
            return .failed(error.localizedDescription)
        }

        return .processed(
            fileURL: outURL,
            imageData: finalData,
            originalBytes: originalBytes,
            outputBytes: Int64(finalData.count),
            strippedTagSummary: nil
        )
    }

    // MARK: - 3. Compress Video to Shareable Compact MP4 (AVFoundation)

    static func compressVideoToMP4(
        sourceURL: URL,
        cancelToken: CancellableOperationToken = CancellableOperationToken(),
        onProgress: (@Sendable (Double?, String) -> Void)? = nil
    ) async -> MediaFileOperationOutcome {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceURL.path) else {
            return .failed(L10n.pick(zh: "视频文件不存在", en: "Video file not found"))
        }
        let originalBytes = (try? fm.attributesOfItem(atPath: sourceURL.path)[.size] as? NSNumber)?.int64Value ?? 0

        if let vals = try? fm.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            let avail = vals.volumeAvailableCapacityForImportantUsage ?? vals.volumeAvailableCapacity.map(Int64.init)
            if !BackgroundTaskPolicy.hasSufficientDiskSpace(availableBytes: avail, requiredBytes: max(4_194_304, originalBytes)) {
                return .failed(L10n.pick(zh: "磁盘可用空间不足，无法压缩视频", en: "Not enough disk space to compress video"))
            }
        }

        let asset = AVURLAsset(url: sourceURL)
        let tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        guard let videoTrack = tracks.first else {
            return .failed(L10n.pick(zh: "该文件不含可转码视频轨道", en: "No video track available"))
        }
        let naturalSize = (try? await videoTrack.load(.naturalSize)) ?? CGSize(width: 1280, height: 720)
        let maxSide = max(abs(naturalSize.width), abs(naturalSize.height))
        let preferredPreset = (maxSide > 1280) ? AVAssetExportPreset1280x720 : AVAssetExportPresetMediumQuality
        let preset: String
        if await AVAssetExportSession.compatibility(ofExportPreset: preferredPreset, with: asset, outputFileType: .mp4) {
            preset = preferredPreset
        } else if await AVAssetExportSession.compatibility(ofExportPreset: AVAssetExportPresetMediumQuality, with: asset, outputFileType: .mp4) {
            preset = AVAssetExportPresetMediumQuality
        } else {
            preset = AVAssetExportPresetHighestQuality
        }

        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            return .failed(L10n.pick(zh: "系统无法为此视频创建 MP4 转码器", en: "Could not create MP4 export session"))
        }

        let outDir = fm.temporaryDirectory.appendingPathComponent("HoldV-Media", isDirectory: true)
        try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let stamp = Int(Date().timeIntervalSince1970)
        let outURL = outDir.appendingPathComponent("\(stem)_compact_\(stamp).mp4")
        try? fm.removeItem(at: outURL)

        session.outputURL = outURL
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true

        onProgress?(0.04, L10n.pick(zh: "正在压瘦视频为 MP4…", en: "Compressing video to MP4…"))

        let progressPoller = Task { @MainActor in
            while !Task.isCancelled {
                if cancelToken.isCancelled {
                    session.cancelExport()
                    return
                }
                let p = Double(session.progress)
                if p > 0.01 && p < 0.99 {
                    let pct = Int((p * 100).rounded())
                    onProgress?(p, L10n.pick(
                        zh: "正在压瘦 MP4 · \(pct)%",
                        en: "Compressing MP4 · \(pct)%"
                    ))
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
        }

        await session.export()
        progressPoller.cancel()

        if cancelToken.isCancelled || session.status == .cancelled {
            try? fm.removeItem(at: outURL)
            return .cancelled
        }

        guard session.status == .completed, fm.fileExists(atPath: outURL.path) else {
            try? fm.removeItem(at: outURL)
            let errMsg = session.error?.localizedDescription ?? L10n.pick(zh: "MP4 转码失败", en: "MP4 export failed")
            return .failed(errMsg)
        }

        let outBytes = (try? fm.attributesOfItem(atPath: outURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let beforeStr = ByteCountFormatter.string(fromByteCount: originalBytes, countStyle: .file)
        let afterStr = ByteCountFormatter.string(fromByteCount: outBytes, countStyle: .file)
        return .created(
            url: outURL,
            originalBytes: originalBytes,
            outputBytes: outBytes,
            detail: "\(beforeStr) → \(afterStr)"
        )
    }

    // MARK: - 4. Convert Short Video / Screen Recording to Animated GIF (AVFoundation + ImageIO)

    static func convertVideoToGIF(
        sourceURL: URL,
        maxDurationSeconds: Double = 12.0,
        fps: Int = 10,
        maxWidth: CGFloat = 560,
        cancelToken: CancellableOperationToken = CancellableOperationToken(),
        onProgress: (@Sendable (Double?, String) -> Void)? = nil
    ) async -> MediaFileOperationOutcome {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceURL.path) else {
            return .failed(L10n.pick(zh: "视频文件不存在", en: "Video file not found"))
        }
        let originalBytes = (try? fm.attributesOfItem(atPath: sourceURL.path)[.size] as? NSNumber)?.int64Value ?? 0

        let asset = AVURLAsset(url: sourceURL)
        let durationCM = (try? await asset.load(.duration)) ?? .zero
        let totalDuration = CMTimeGetSeconds(durationCM)
        guard totalDuration.isFinite, totalDuration > 0.1 else {
            return .failed(L10n.pick(zh: "无法读取视频时长", en: "Could not read video duration"))
        }

        let clipDuration = min(totalDuration, maxDurationSeconds)
        let safeFPS = max(5, min(15, fps))
        let frameCount = max(2, min(120, Int((clipDuration * Double(safeFPS)).rounded())))
        let frameDelay = 1.0 / Double(safeFPS)

        let outDir = fm.temporaryDirectory.appendingPathComponent("HoldV-Media", isDirectory: true)
        try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let stamp = Int(Date().timeIntervalSince1970)
        let outURL = outDir.appendingPathComponent("\(stem)_\(stamp).gif")
        try? fm.removeItem(at: outURL)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth)
        generator.requestedTimeToleranceBefore = CMTime(seconds: frameDelay * 0.4, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: frameDelay * 0.4, preferredTimescale: 600)

        guard let dest = CGImageDestinationCreateWithURL(
            outURL as CFURL,
            UTType.gif.identifier as CFString,
            frameCount,
            nil
        ) else {
            return .failed(L10n.pick(zh: "无法创建 GIF 编码器", en: "Could not create GIF encoder"))
        }

        let gifFileProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0
            ]
        ]
        CGImageDestinationSetProperties(dest, gifFileProps as CFDictionary)

        let frameProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: frameDelay,
                kCGImagePropertyGIFUnclampedDelayTime: frameDelay
            ]
        ]

        var writtenFrames = 0
        for idx in 0..<frameCount {
            if cancelToken.isCancelled {
                try? fm.removeItem(at: outURL)
                return .cancelled
            }
            let t = CMTime(seconds: Double(idx) * frameDelay, preferredTimescale: 600)
            if let (cgImage, _) = try? await generator.image(at: t) {
                CGImageDestinationAddImage(dest, cgImage, frameProps as CFDictionary)
                writtenFrames += 1
            }
            if idx % 3 == 0 || idx == frameCount - 1 {
                let frac = Double(idx + 1) / Double(frameCount)
                onProgress?(0.08 + frac * 0.84, L10n.pick(
                    zh: "正在生成 GIF 帧 (\(idx + 1)/\(frameCount))…",
                    en: "Rendering GIF frame \(idx + 1)/\(frameCount)…"
                ))
            }
        }

        guard writtenFrames >= 2 else {
            try? fm.removeItem(at: outURL)
            return .failed(L10n.pick(zh: "无法从视频提取有效画面帧", en: "Could not extract frames from video"))
        }

        onProgress?(0.95, L10n.pick(zh: "正在封装动态 GIF…", en: "Finalizing GIF…"))
        guard CGImageDestinationFinalize(dest) else {
            try? fm.removeItem(at: outURL)
            return .failed(L10n.pick(zh: "GIF 写入失败", en: "Failed to finalize GIF"))
        }

        let outBytes = (try? fm.attributesOfItem(atPath: outURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let sizeStr = ByteCountFormatter.string(fromByteCount: outBytes, countStyle: .file)
        let clippedSuffix = totalDuration > maxDurationSeconds
            ? L10n.pick(zh: " · 前 \(Int(maxDurationSeconds))s", en: " · first \(Int(maxDurationSeconds))s")
            : ""
        return .created(
            url: outURL,
            originalBytes: originalBytes,
            outputBytes: outBytes,
            detail: "\(sizeStr)\(clippedSuffix)"
        )
    }

    // MARK: - 5. Streaming File SHA-256 Calculator (Constant-Memory + Cache)

    private actor HashCacheStore {
        private var cache: [String: String] = [:]

        func get(_ key: String) -> String? { cache[key] }

        func set(_ value: String, for key: String) {
            if cache.count > 120 {
                cache.removeAll(keepingCapacity: true)
            }
            cache[key] = value
        }
    }

    private static let sha256Cache = HashCacheStore()

    static func computeFileSHA256(
        fileURL: URL,
        maxBytes: Int64 = 1_500_000_000
    ) async -> String? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: fileURL.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
              let byteSize = (attrs[.size] as? NSNumber)?.int64Value,
              byteSize >= 0, byteSize <= maxBytes else {
            return nil
        }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(fileURL.path)|\(byteSize)|\(mtime)"
        if let cached = await sha256Cache.get(key) {
            return cached
        }

        let computed: String? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
                    continuation.resume(returning: nil)
                    return
                }
                defer { try? handle.close() }
                var hasher = SHA256()
                while true {
                    let chunk = autoreleasepool {
                        (try? handle.read(upToCount: 1_048_576)) ?? Data()
                    }
                    if chunk.isEmpty { break }
                    hasher.update(data: chunk)
                }
                let digest = hasher.finalize()
                let hex = digest.map { String(format: "%02x", $0) }.joined()
                continuation.resume(returning: hex)
            }
        }
        if let computed {
            await sha256Cache.set(computed, for: key)
        }
        return computed
    }

    // MARK: - Helpers

    private nonisolated static func cgImageHasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast:
            return true
        default:
            return false
        }
    }
}
