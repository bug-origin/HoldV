import AppKit
import Foundation
import HoldVCore
import ImageIO
import UniformTypeIdentifiers

/// Precomputed, pure-value row model so SwiftUI list rendering performs ZERO disk I/O,
/// ZERO date math, ZERO color/JSON parsing, and ZERO formatter allocations during 120fps scrolling & hovering.
struct RowViewModel: Identifiable, Equatable {
    let id: UUID
    let item: ClipboardItem
    let displayTitle: String
    let subtitle: String
    let highlightRanges: [Range<String.Index>]
    let quickSlot: Int?
    let colorDescriptor: ColorDescriptor?
    let singleExistingFilePath: String?
    let fileCategory: FilePreviewCategory?
    let isDataURIImage: Bool
    let isInlineSVG: Bool
    let isSensitiveMasked: Bool
    let sensitiveLabel: String?

    static func build(
        from match: SearchMatch,
        index: Int,
        now: Date,
        maskSensitive: Bool = true
    ) -> RowViewModel {
        let item = match.item
        let time = RelativeTimeFormatter.shortString(for: item.updatedAt, now: now)

        var singleFilePath: String?
        var fileCat: FilePreviewCategory?
        if item.kind == .file, item.filePaths.count == 1, let first = item.filePaths.first {
            if FileManager.default.fileExists(atPath: first) {
                singleFilePath = first
                fileCat = FilePreviewCategory.classify(path: first)
            }
        }

        let colorDesc = item.kind == .color ? ContentClassifier.parseColor(item.plainText) : nil
        let isDataURI = (item.kind == .text || item.kind == .code || item.kind == .link)
            && item.plainText.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("data:image/")
        let isSVG = item.isInlineSVG

        let sensitiveDetection: SensitiveContentDetector.Detection? = if maskSensitive && (item.kind == .text || item.kind == .code || item.kind == .richText) {
            SensitiveContentDetector.detect(in: item.plainText)
        } else {
            nil
        }

        let customAlias = item.customAlias?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAlias = (customAlias?.isEmpty == false)

        let displayTitle: String = {
            if let customAlias, !customAlias.isEmpty {
                return customAlias
            }
            if let sensitiveDetection {
                return sensitiveDetection.maskedDisplay
            }
            switch item.kind {
            case .image:
                if let w = item.imageWidth, let h = item.imageHeight {
                    return "图片 \(w)×\(h)"
                }
                return item.title
            default:
                return item.title
            }
        }()

        let subtitle: String = {
            switch match.matchSource {
            case .ocrText(let snippet):
                if item.kind == .image || fileCat == .image {
                    return "图中文字：\(snippet)"
                } else if fileCat == .video {
                    return "视频画面文字：\(snippet)"
                } else {
                    return "文件内容：\(snippet)"
                }
            case .visualTag(let tags):
                if fileCat == .video {
                    return "视频画面：\(tags) · \(time)"
                }
                return "画面：\(tags) · \(time)"
            case .standard:
                break
            }

            if hasAlias {
                let preview = sensitiveDetection?.maskedDisplay ?? item.title
                let short = preview.count > 26 ? String(preview.prefix(26)) + "…" : preview
                return "\(short) · \(time)"
            }

            if let sensitiveDetection {
                if let app = item.sourceAppName, !app.isEmpty {
                    return "\(sensitiveDetection.label) · 已脱敏 · \(app) · \(time)"
                }
                return "\(sensitiveDetection.label) · 已脱敏 · \(time)"
            }

            switch item.kind {
            case .image:
                let size = ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file)
                if let app = item.sourceAppName, !app.isEmpty {
                    return "\(app) · \(size) · \(time)"
                }
                return "\(size) · \(time)"

            case .color:
                if let colorDesc {
                    return "\(colorDesc.rgbString) · \(time)"
                }
                return "色值 · \(time)"

            case .link:
                if let host = item.parsedURL?.host {
                    return "\(host) · \(time)"
                }
                return "链接 · \(time)"

            case .file:
                if item.filePaths.count > 1 {
                    let total = item.byteSize > 0
                        ? " · \(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file))"
                        : ""
                    return "\(item.filePaths.count) 个项目\(total) · \(time)"
                }
                if let fileCat, let existingPath = singleFilePath {
                    if fileCat == .folder {
                        return "文件夹 · \(time)"
                    }
                    let detailed = FilePreviewCategory.detailedBadge(forPath: existingPath, category: fileCat)
                    if item.byteSize > 0 {
                        let sizeStr = ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file)
                        return "\(detailed) · \(sizeStr) · \(time)"
                    }
                    return "\(detailed) · \(time)"
                }
                if let first = item.filePaths.first {
                    let folder = URL(fileURLWithPath: first).deletingLastPathComponent().lastPathComponent
                    return "\(folder) · \(time)"
                }
                return "文件 · \(time)"

            case .richText:
                if let app = item.sourceAppName, !app.isEmpty {
                    return "富文本 · \(app) · \(time)"
                }
                return "富文本 · \(time)"

            case .code:
                let badge = TextSemanticAnalyzer.quickBadgeAndTokens(forText: item.plainText, kind: .code).badge ?? "代码"
                if let app = item.sourceAppName, !app.isEmpty {
                    return "\(badge) · \(app) · \(time)"
                }
                return "\(badge) · \(time)"

            case .text:
                let semantic = TextSemanticAnalyzer.quickBadgeAndTokens(forText: item.plainText, kind: .text).badge
                if let semantic {
                    if let app = item.sourceAppName, !app.isEmpty {
                        return "\(semantic) · \(app) · \(time)"
                    }
                    return "\(semantic) · \(time)"
                }
                if let app = item.sourceAppName, !app.isEmpty {
                    return "\(app) · \(time)"
                }
                return "\(item.plainText.count) 字 · \(time)"
            }
        }()

        return RowViewModel(
            id: item.id,
            item: item,
            displayTitle: displayTitle,
            subtitle: subtitle,
            highlightRanges: match.titleHighlightRanges,
            quickSlot: index < 9 ? (index + 1) : nil,
            colorDescriptor: colorDesc,
            singleExistingFilePath: singleFilePath,
            fileCategory: fileCat,
            isDataURIImage: isDataURI,
            isInlineSVG: isSVG,
            isSensitiveMasked: sensitiveDetection != nil,
            sensitiveLabel: sensitiveDetection?.label
        )
    }
}

/// Off-main-thread concurrent image & file decoding utilities so scrolling NEVER blocks the main actor.
nonisolated enum BackgroundMediaDecoder {
    @concurrent
    static func decodeBlobThumbnail(url: URL, maxPixels: Int = 160) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    @concurrent
    static func decodeFullImage(url: URL, maxPixels: Int = 900) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    @concurrent
    static func decodeDataURI(_ rawText: String, maxPixels: Int = 160) async -> CGImage? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:image/"),
              let range = trimmed.range(of: ";base64,") else {
            return nil
        }
        let base64 = String(trimmed[range.upperBound...])
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
