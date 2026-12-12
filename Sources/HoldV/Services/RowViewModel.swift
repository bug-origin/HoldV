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
            let info = QuickAnalysisCache.shared.fileInfo(forPath: first)
            if info.exists {
                singleFilePath = first
                fileCat = info.category
            }
        }

        let colorDesc = item.kind == .color ? ContentClassifier.parseColor(item.plainText) : nil
        let isDataURI = (item.kind == .text || item.kind == .code || item.kind == .link)
            && item.hasDataURIImagePrefix
        let isSVG = item.isInlineSVG

        let sensitiveDetection: SensitiveContentDetector.Detection? = if maskSensitive {
            QuickAnalysisCache.shared.sensitiveDetection(for: item)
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
                return L10n.imageTitle(width: item.imageWidth, height: item.imageHeight)
            case .file where item.filePaths.count > 1:
                return L10n.filesTitle(paths: item.filePaths)
            default:
                return item.title
            }
        }()

        let subtitle: String = {
            switch match.matchSource {
            case .ocrText(let snippet):
                if item.kind == .image || fileCat == .image {
                    return L10n.pick(
                        zh: "图中文字：\(snippet)",
                        en: "Image text: \(snippet)"
                    )
                } else if fileCat == .video {
                    return L10n.pick(
                        zh: "视频画面文字：\(snippet)",
                        en: "Video text: \(snippet)"
                    )
                } else {
                    return L10n.pick(
                        zh: "文件内容：\(snippet)",
                        en: "File content: \(snippet)"
                    )
                }
            case .visualTag(let tags):
                if fileCat == .video {
                    return L10n.pick(
                        zh: "视频画面：\(tags) · \(time)",
                        en: "Video scene: \(tags) · \(time)"
                    )
                }
                return L10n.pick(
                    zh: "画面：\(tags) · \(time)",
                    en: "Scene: \(tags) · \(time)"
                )
            case .standard:
                break
            }

            if hasAlias {
                let preview = sensitiveDetection?.maskedDisplay ?? item.title
                let short = preview.count > 26 ? String(preview.prefix(26)) + "…" : preview
                return "\(short) · \(time)"
            }

            if let sensitiveDetection {
                let maskedTag = L10n.pick(zh: "已脱敏", en: "Masked")
                if let app = item.sourceAppName, !app.isEmpty {
                    return "\(sensitiveDetection.label) · \(maskedTag) · \(app) · \(time)"
                }
                return "\(sensitiveDetection.label) · \(maskedTag) · \(time)"
            }

            switch item.kind {
            case .image:
                let size = ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file)
                let capTag = item.primaryPreDetectedTag?.displayBadge
                let parts = [capTag, item.sourceAppName.flatMap { $0.isEmpty ? nil : $0 }, size, time].compactMap { $0 }
                return parts.joined(separator: " · ")

            case .color:
                if let colorDesc {
                    return "\(colorDesc.rgbString) · \(time)"
                }
                return "\(ContentKind.color.displayName) · \(time)"

            case .link:
                if let host = item.parsedURL?.host {
                    return "\(host) · \(time)"
                }
                return "\(ContentKind.link.displayName) · \(time)"

            case .file:
                if item.filePaths.count > 1 {
                    let total = item.byteSize > 0
                        ? " · \(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file))"
                        : ""
                    return "\(L10n.itemCount(item.filePaths.count))\(total) · \(time)"
                }
                if let fileCat, let existingPath = singleFilePath {
                    if fileCat == .folder {
                        return "\(FilePreviewCategory.folder.displayBadge) · \(time)"
                    }
                    let detailed = FilePreviewCategory.detailedBadge(forPath: existingPath, category: fileCat)
                    let capTag = (fileCat == .image) ? item.primaryPreDetectedTag?.displayBadge : nil
                    let sizeStr = item.byteSize > 0
                        ? ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file)
                        : nil
                    return [detailed, capTag, sizeStr, time].compactMap { $0 }.joined(separator: " · ")
                }
                if let first = item.filePaths.first {
                    let folder = URL(fileURLWithPath: first).deletingLastPathComponent().lastPathComponent
                    return "\(folder) · \(time)"
                }
                return "\(ContentKind.file.displayName) · \(time)"

            case .richText:
                if let app = item.sourceAppName, !app.isEmpty {
                    return "\(ContentKind.richText.displayName) · \(app) · \(time)"
                }
                return "\(ContentKind.richText.displayName) · \(time)"

            case .code:
                let badge = QuickAnalysisCache.shared.quickBadge(for: item) ?? ContentKind.code.displayName
                if let app = item.sourceAppName, !app.isEmpty {
                    return "\(badge) · \(app) · \(time)"
                }
                return "\(badge) · \(time)"

            case .text:
                let semantic = QuickAnalysisCache.shared.quickBadge(for: item)
                if let semantic {
                    if let app = item.sourceAppName, !app.isEmpty {
                        return "\(semantic) · \(app) · \(time)"
                    }
                    return "\(semantic) · \(time)"
                }
                if let app = item.sourceAppName, !app.isEmpty {
                    return "\(app) · \(time)"
                }
                return "\(L10n.charCount(item.charCount)) · \(time)"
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
