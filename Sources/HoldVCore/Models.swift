import Foundation

/// High-level semantic classification of a clipboard entry.
public enum ContentKind: String, Codable, Sendable, CaseIterable, Hashable {
    case text
    case richText
    case link
    case code
    case color
    case image
    case file

    public var displayName: String {
        switch self {
        case .text: "文本"
        case .richText: "富文本"
        case .link: "链接"
        case .code: "代码"
        case .color: "颜色"
        case .image: "图片"
        case .file: "文件"
        }
    }

    public var searchAliases: [String] {
        switch self {
        case .text: ["文本", "text", "plain"]
        case .richText: ["富文本", "rtf", "html", "rich", "格式"]
        case .link: ["链接", "网址", "url", "link", "http"]
        case .code: ["代码", "code", "json", "snippet", "脚本"]
        case .color: ["颜色", "色值", "color", "hex", "rgb", "hsl"]
        case .image: ["图片", "截图", "图像", "image", "png", "screenshot"]
        case .file: ["文件", "路径", "文件夹", "file", "folder", "finder"]
        }
    }

    public var sfSymbolName: String {
        switch self {
        case .text: "doc.plaintext"
        case .richText: "doc.richtext"
        case .link: "link"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .color: "paintpalette"
        case .image: "photo"
        case .file: "doc"
        }
    }
}

/// Top-level filter pill shown inside the floating panel.
public enum CategoryFilter: String, Sendable, CaseIterable, Identifiable, Hashable {
    case all
    case pinned
    case text
    case image
    case file
    case link

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "全部"
        case .pinned: "置顶"
        case .text: "文本"
        case .image: "图片"
        case .file: "文件"
        case .link: "链接"
        }
    }

    public var symbolName: String {
        switch self {
        case .all: "tray.full"
        case .pinned: "pin.fill"
        case .text: "text.alignleft"
        case .image: "photo"
        case .file: "folder"
        case .link: "link"
        }
    }

    public func matches(_ item: ClipboardItem) -> Bool {
        switch self {
        case .all:
            true
        case .pinned:
            item.isPinned
        case .text:
            item.kind == .text || item.kind == .richText || item.kind == .code || item.kind == .color
        case .image:
            item.kind == .image
        case .file:
            item.kind == .file
        case .link:
            item.kind == .link
        }
    }
}

/// Normalized RGBA color parsed from HEX, RGB(A), or HSL(A) text.
public struct ColorDescriptor: Equatable, Hashable, Codable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
        self.alpha = min(max(alpha, 0), 1)
    }

    public var redByte: Int { Int((red * 255.0).rounded()) }
    public var greenByte: Int { Int((green * 255.0).rounded()) }
    public var blueByte: Int { Int((blue * 255.0).rounded()) }
    public var alphaByte: Int { Int((alpha * 255.0).rounded()) }

    public var hexString: String {
        if alpha < 0.999 {
            return String(format: "#%02X%02X%02X%02X", redByte, greenByte, blueByte, alphaByte)
        }
        return String(format: "#%02X%02X%02X", redByte, greenByte, blueByte)
    }

    public var rgbString: String {
        if alpha < 0.999 {
            return String(format: "rgba(%d, %d, %d, %.2f)", redByte, greenByte, blueByte, alpha)
        }
        return "rgb(\(redByte), \(greenByte), \(blueByte))"
    }

    public var hslString: String {
        let maxC = max(red, green, blue)
        let minC = min(red, green, blue)
        let delta = maxC - minC
        let lightness = (maxC + minC) / 2.0

        let saturation: Double
        if delta == 0 {
            saturation = 0
        } else {
            saturation = delta / (1.0 - abs(2.0 * lightness - 1.0))
        }

        var hue: Double = 0
        if delta > 0 {
            if maxC == red {
                hue = 60.0 * (((green - blue) / delta).truncatingRemainder(dividingBy: 6.0))
            } else if maxC == green {
                hue = 60.0 * (((blue - red) / delta) + 2.0)
            } else {
                hue = 60.0 * (((red - green) / delta) + 4.0)
            }
        }
        if hue < 0 { hue += 360.0 }

        let h = Int(hue.rounded()) % 360
        let s = Int((saturation * 100.0).rounded())
        let l = Int((lightness * 100.0).rounded())
        if alpha < 0.999 {
            return String(format: "hsla(%d, %d%%, %d%%, %.2f)", h, s, l, alpha)
        }
        return "hsl(\(h), \(s)%, \(l)%)"
    }

    /// Relative luminance heuristic to pick light vs dark foreground text.
    public var isLightColor: Bool {
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return luminance > 0.62
    }
}

/// Core persisted record representing one clipboard item.
public struct ClipboardItem: Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public let contentHash: String
    public let kind: ContentKind
    public let plainText: String
    public let title: String
    public let imageBlobKey: String?
    public let thumbnailBlobKey: String?
    public let rtfBlobKey: String?
    public let htmlBlobKey: String?
    public let imageWidth: Int?
    public let imageHeight: Int?
    public let byteSize: Int64
    public let filePaths: [String]
    public let sourceAppBundleID: String?
    public let sourceAppName: String?
    public var isPinned: Bool
    public var useCount: Int
    public let createdAt: Date
    public var updatedAt: Date
    public var lastUsedAt: Date?
    /// Background-extracted OCR text, QR payloads, video keyframe subtitles, or document text.
    public var ocrText: String?
    /// Background-extracted bilingual scene & object labels from Apple Vision.
    public var visualTags: String?
    /// Timestamp when background content indexing finished (`nil` = pending indexing).
    public var contentIndexedAt: Date?
    /// Schema version of background content indexing (`0` = unindexed, `1` = v1.1.1, `2` = v1.1.2+ with QR backfill).
    public var contentIndexVersion: Int
    /// Optional user-assigned short alias/label (e.g. "开票信息", "公司地址") for instant search.
    public var customAlias: String?
    /// First QR/barcode payload recognized inside an image or video frame.
    public var detectedQRPayload: String?

    /// Current schema version of background content indexing:
    /// - 0: never indexed
    /// - 1: OCR + visual tags + document text (v1.1.1)
    /// - 2: adds dedicated QR/barcode payload extraction for images and video keyframes (v1.1.2+)
    public static let currentContentIndexVersion: Int = 2

    public init(
        id: UUID = UUID(),
        contentHash: String,
        kind: ContentKind,
        plainText: String,
        title: String,
        imageBlobKey: String? = nil,
        thumbnailBlobKey: String? = nil,
        rtfBlobKey: String? = nil,
        htmlBlobKey: String? = nil,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        byteSize: Int64,
        filePaths: [String] = [],
        sourceAppBundleID: String? = nil,
        sourceAppName: String? = nil,
        isPinned: Bool = false,
        useCount: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastUsedAt: Date? = nil,
        ocrText: String? = nil,
        visualTags: String? = nil,
        contentIndexedAt: Date? = nil,
        contentIndexVersion: Int = 0,
        customAlias: String? = nil,
        detectedQRPayload: String? = nil
    ) {
        self.id = id
        self.contentHash = contentHash
        self.kind = kind
        self.plainText = plainText
        self.title = title
        self.imageBlobKey = imageBlobKey
        self.thumbnailBlobKey = thumbnailBlobKey
        self.rtfBlobKey = rtfBlobKey
        self.htmlBlobKey = htmlBlobKey
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.byteSize = byteSize
        self.filePaths = filePaths
        self.sourceAppBundleID = sourceAppBundleID
        self.sourceAppName = sourceAppName
        self.isPinned = isPinned
        self.useCount = useCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastUsedAt = lastUsedAt
        self.ocrText = ocrText
        self.visualTags = visualTags
        self.contentIndexedAt = contentIndexedAt
        self.contentIndexVersion = contentIndexVersion
        self.customAlias = customAlias
        self.detectedQRPayload = detectedQRPayload
    }

    public var colorDescriptor: ColorDescriptor? {
        guard kind == .color else { return nil }
        return ContentClassifier.parseColor(plainText)
    }

    public var parsedURL: URL? {
        guard kind == .link else { return nil }
        return ContentClassifier.parseURL(plainText)
    }

    public static let imageFileExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "avif",
        "svg", "ico", "icns", "raw", "dng", "cr2", "nef", "arw"
    ]

    public static let videoFileExtensions: Set<String> = [
        "mp4", "mov", "m4v", "mkv", "avi", "webm", "flv", "wmv", "ts"
    ]

    /// Whether this item can be analyzed by the offline media/document content indexer.
    public var isEligibleForContentIndexing: Bool {
        switch kind {
        case .image:
            return imageBlobKey != nil
        case .file:
            guard filePaths.count == 1, let path = filePaths.first else { return false }
            let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
            if Self.imageFileExtensions.contains(ext) { return true }
            if Self.videoFileExtensions.contains(ext) { return true }
            if ext == "pdf" { return true }
            if ["docx", "xlsx", "pptx", "rtf"].contains(ext) { return true }
            if FilePreviewCategory.classify(path: path) == .textCode { return true }
            return false
        default:
            return false
        }
    }

    /// Whether this item is an image or video whose Vision pass extracts QR/barcode payloads.
    public var isVisualMediaForIndexing: Bool {
        switch kind {
        case .image:
            return imageBlobKey != nil
        case .file:
            guard filePaths.count == 1, let path = filePaths.first else { return false }
            let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
            return Self.imageFileExtensions.contains(ext) || Self.videoFileExtensions.contains(ext)
        default:
            return false
        }
    }

    /// Whether the background indexer should schedule this item (either never indexed,
    /// or a legacy v1 image/video awaiting one-time v2 QR backfill).
    public var needsContentIndexing: Bool {
        guard isEligibleForContentIndexing else { return false }
        if contentIndexedAt == nil {
            return true
        }
        return contentIndexVersion < Self.currentContentIndexVersion && isVisualMediaForIndexing
    }

    /// If this item is a single local file that still exists on disk, returns its path.
    public var singleExistingFilePath: String? {
        guard kind == .file, filePaths.count == 1, let path = filePaths.first,
              FileManager.default.fileExists(atPath: path) else {
            return nil
        }
        return path
    }

    /// If this item is a single local image file that still exists on disk, returns its path.
    public var singleImageFilePath: String? {
        guard let path = singleExistingFilePath else { return nil }
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return Self.imageFileExtensions.contains(ext) ? path : nil
    }

    public var singleFileCategory: FilePreviewCategory? {
        guard let path = singleExistingFilePath else { return nil }
        return FilePreviewCategory.classify(path: path)
    }

    public var isImageLike: Bool {
        kind == .image || singleImageFilePath != nil || decodedDataURIImageData != nil || isInlineSVG
    }

    public var isInlineSVG: Bool {
        guard kind == .code || kind == .text else { return false }
        let trimmed = plainText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix("<svg") && trimmed.contains("</svg>")
    }

    /// Decodes inline `data:image/...;base64,...` strings so copied data URIs also preview visually.
    public var decodedDataURIImageData: Data? {
        guard kind == .text || kind == .code || kind == .link else { return nil }
        let trimmed = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:image/"),
              let range = trimmed.range(of: ";base64,") else {
            return nil
        }
        let base64 = String(trimmed[range.upperBound...])
        return Data(base64Encoded: base64, options: .ignoreUnknownCharacters)
    }

    /// Pretty-prints minified JSON for comfortable reading in Quick Peek (without altering pasted text).
    public var prettyFormattedJSON: String? {
        guard kind == .code || kind == .text else { return nil }
        let trimmed = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
              trimmed.utf8.count <= 256_000,
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let prettyData = try? JSONSerialization.data(
                  withJSONObject: obj,
                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ),
              let pretty = String(data: prettyData, encoding: .utf8) else {
            return nil
        }
        return pretty
    }

    public var allBlobKeys: [String] {
        [imageBlobKey, thumbnailBlobKey, rtfBlobKey, htmlBlobKey].compactMap { $0 }
    }

    public var conciseStatText: String {
        switch kind {
        case .image:
            let dims = if let w = imageWidth, let h = imageHeight { "\(w)×\(h)" } else { "图片" }
            return "\(dims) · \(ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file))"
        case .file:
            if filePaths.count > 1 {
                return "\(filePaths.count) 个项目"
            }
            if let cat = singleFileCategory, cat == .folder {
                return "文件夹"
            }
            if byteSize > 0 {
                return ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file)
            }
            return singleFileCategory?.displayBadge ?? "文件"
        case .color:
            return colorDescriptor?.hexString ?? "颜色"
        case .link:
            return parsedURL?.host ?? "链接"
        case .richText:
            return "富文本 · \(plainText.count) 字"
        case .code:
            let lines = plainText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
            return lines > 1 ? "代码 · \(lines) 行" : "代码 · \(plainText.count) 字"
        case .text:
            let lines = plainText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
            if lines > 1 {
                return "\(plainText.count) 字 · \(lines) 行"
            }
            return "\(plainText.count) 字"
        }
    }
}

/// Semantic classification for a single local file path to drive rich previews.
public enum FilePreviewCategory: String, Sendable, Equatable {
    case image
    case video
    case audio
    case pdf
    case textCode
    case folder
    case archive
    case document // Office, iWork, PSD, AI, Sketch, 3D, Fonts, etc. (rendered via Quick Look)
    case generic

    public static func classify(path: String) -> FilePreviewCategory {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
            let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
            if ["pages", "numbers", "key", "rtfd", "app", "playground", "xcodeproj"].contains(ext) {
                return .document
            }
            return .folder
        }

        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        if ClipboardItem.imageFileExtensions.contains(ext) { return .image }
        if ["mp4", "mov", "m4v", "mkv", "avi", "webm", "flv", "wmv", "ts"].contains(ext) { return .video }
        if ["mp3", "m4a", "wav", "flac", "aac", "ogg", "aiff", "aif", "opus", "caf"].contains(ext) { return .audio }
        if ext == "pdf" { return .pdf }
        if [
            "txt", "md", "markdown", "json", "jsonl", "yaml", "yml", "xml", "csv", "tsv",
            "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "rb", "go", "rs",
            "java", "kt", "kts", "c", "cc", "cpp", "cxx", "h", "hpp", "m", "mm",
            "html", "htm", "css", "scss", "less", "sql", "sh", "zsh", "bash", "fish",
            "toml", "ini", "conf", "cfg", "env", "log", "plist", "dockerfile", "makefile",
            "vue", "svelte", "php", "lua", "r", "dart", "gradle", "properties"
        ].contains(ext) {
            return .textCode
        }
        if ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "iso", "jar", "ipa", "apk", "whl"].contains(ext) {
            return .archive
        }
        if [
            "doc", "docx", "xls", "xlsx", "ppt", "pptx", "wps", "et", "dps",
            "pages", "numbers", "key", "rtf", "rtfd", "odt", "ods", "odp", "epub",
            "psd", "ai", "eps", "sketch", "fig", "xd", "usdz", "obj", "stl", "dae",
            "ttf", "otf", "ttc", "woff", "woff2"
        ].contains(ext) {
            return .document
        }
        return .generic
    }

    public var displayBadge: String {
        switch self {
        case .image: "图片"
        case .video: "视频"
        case .audio: "音频"
        case .pdf: "PDF"
        case .textCode: "文本文件"
        case .folder: "文件夹"
        case .archive: "压缩包"
        case .document: "文档"
        case .generic: "文件"
        }
    }

    /// Rich human-readable format badge for rows & Quick Peek headers (Word / Excel / PPT / Swift / etc.).
    public static func detailedBadge(forPath path: String, category: FilePreviewCategory? = nil) -> String {
        let resolved = category ?? classify(path: path)
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        switch ext {
        case "doc", "docx", "wps": return "Word 文档"
        case "xls", "xlsx", "et": return "Excel 表格"
        case "ppt", "pptx", "dps": return "PPT 演示"
        case "pages": return "Pages 文档"
        case "numbers": return "Numbers 表格"
        case "key": return "Keynote 演示"
        case "pdf": return "PDF 文档"
        case "rtf", "rtfd": return "富文本文档"
        case "md", "markdown": return "Markdown"
        case "csv": return "CSV 表格"
        case "tsv": return "TSV 表格"
        case "epub": return "电子书"
        case "psd", "ai", "sketch", "fig", "xd": return "设计稿"
        case "usdz", "obj", "stl", "dae": return "3D 模型"
        case "ttf", "otf", "ttc", "woff", "woff2": return "字体文件"
        default:
            if resolved == .textCode, let lang = CodeLanguage.from(fileExtension: ext) {
                return "\(lang.displayName) 文件"
            }
            return resolved.displayBadge
        }
    }

    /// Search aliases for a file path so typing "word", "excel", "ppt", "视频", "音频" finds it immediately.
    public static func searchKeywords(forPath path: String) -> [String] {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        switch ext {
        case "doc", "docx", "wps": return ["word", "doc", "docx", "文档"]
        case "xls", "xlsx", "et": return ["excel", "xls", "xlsx", "表格", "电子表格"]
        case "ppt", "pptx", "dps": return ["ppt", "pptx", "powerpoint", "演示", "幻灯片"]
        case "pages": return ["pages", "文档"]
        case "numbers": return ["numbers", "表格"]
        case "key": return ["keynote", "演示", "幻灯片"]
        case "pdf": return ["pdf", "文档"]
        case "mp4", "mov", "m4v", "mkv", "avi", "webm": return ["video", "视频", ext]
        case "mp3", "m4a", "wav", "flac", "aac", "ogg", "aiff": return ["audio", "music", "音频", "音乐", ext]
        case "zip", "tar", "gz", "tgz", "7z", "rar", "dmg": return ["archive", "zip", "压缩包", ext]
        case "md", "markdown": return ["markdown", "md", "文档"]
        case "csv", "tsv": return ["csv", "tsv", "表格"]
        default:
            if let lang = CodeLanguage.from(fileExtension: ext) {
                return lang.searchTokens
            }
            return ext.isEmpty ? [] : [ext]
        }
    }
}

/// Raw content captured from NSPasteboard before persistence.
public enum CapturedPayload: Sendable {
    case text(plainText: String, rtfData: Data?, htmlData: Data?)
    case image(pngData: Data, width: Int, height: Int)
    case files(paths: [String], totalByteSize: Int64)
}

/// Summary metrics for Settings storage diagnostics.
public struct StorageStats: Equatable, Sendable {
    public let totalCount: Int
    public let pinnedCount: Int
    public let databaseBytes: Int64
    public let blobsBytes: Int64

    public init(totalCount: Int, pinnedCount: Int, databaseBytes: Int64, blobsBytes: Int64) {
        self.totalCount = totalCount
        self.pinnedCount = pinnedCount
        self.databaseBytes = databaseBytes
        self.blobsBytes = blobsBytes
    }

    public var totalDiskBytes: Int64 { databaseBytes + blobsBytes }
}

/// Positioning preference for the floating clipboard panel.
public enum PanelPositionMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case atCaretOrCursor
    case nearMouseCursor
    case screenTopCenter

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .atCaretOrCursor: "输入光标处（自动兼容鼠标位置，推荐）"
        case .nearMouseCursor: "始终跟随鼠标光标"
        case .screenTopCenter: "屏幕上方居中"
        }
    }
}

/// Ignored application entry shown in Privacy settings.
public struct IgnoredApp: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { bundleID }
    public let bundleID: String
    public let displayName: String

    public init(bundleID: String, displayName: String) {
        self.bundleID = bundleID
        self.displayName = displayName
    }
}

/// How HoldV integrates with the system Command+V shortcut.
public enum CommandVMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case longPress
    case alwaysOpen
    case disabled

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .longPress: "短按正常粘贴，长按 ⌘V 弹出历史（推荐）"
        case .alwaysOpen: "每次按 ⌘V 直接弹出历史小窗"
        case .disabled: "关闭（仅点击菜单栏图标打开）"
        }
    }
}

/// Persisted user preferences.
public struct AppPreferences: Codable, Equatable, Sendable {
    public var commandVMode: CommandVMode
    public var commandVLongPressMs: Int
    public var panelPosition: PanelPositionMode
    public var autoPasteOnSelect: Bool
    public var moveUsedItemToTop: Bool
    public var maxHistoryCount: Int
    public var retentionDays: Int // 0 = never auto-expire
    public var ignoreConcealedPasteboard: Bool
    public var ignoredApps: [IgnoredApp]
    public var playHapticFeedback: Bool
    public var showMenuBarCapturePulse: Bool
    public var enableMediaContentIndexing: Bool
    public var maskSensitiveTokens: Bool
    public var autoCheckForUpdates: Bool

    public init(
        commandVMode: CommandVMode = .longPress,
        commandVLongPressMs: Int = 220,
        panelPosition: PanelPositionMode = .atCaretOrCursor,
        autoPasteOnSelect: Bool = true,
        moveUsedItemToTop: Bool = true,
        maxHistoryCount: Int = 1000,
        retentionDays: Int = 0,
        ignoreConcealedPasteboard: Bool = true,
        ignoredApps: [IgnoredApp] = PrivacyPolicy.defaultIgnoredApps,
        playHapticFeedback: Bool = true,
        showMenuBarCapturePulse: Bool = true,
        enableMediaContentIndexing: Bool = true,
        maskSensitiveTokens: Bool = true,
        autoCheckForUpdates: Bool = true
    ) {
        self.commandVMode = commandVMode
        self.commandVLongPressMs = commandVLongPressMs
        self.panelPosition = panelPosition
        self.autoPasteOnSelect = autoPasteOnSelect
        self.moveUsedItemToTop = moveUsedItemToTop
        self.maxHistoryCount = maxHistoryCount
        self.retentionDays = retentionDays
        self.ignoreConcealedPasteboard = ignoreConcealedPasteboard
        self.ignoredApps = ignoredApps
        self.playHapticFeedback = playHapticFeedback
        self.showMenuBarCapturePulse = showMenuBarCapturePulse
        self.enableMediaContentIndexing = enableMediaContentIndexing
        self.maskSensitiveTokens = maskSensitiveTokens
        self.autoCheckForUpdates = autoCheckForUpdates
    }

    // Backward-compatible decoding so existing saved preferences smoothly inherit new defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.commandVMode = try c.decodeIfPresent(CommandVMode.self, forKey: .commandVMode) ?? .longPress
        self.commandVLongPressMs = try c.decodeIfPresent(Int.self, forKey: .commandVLongPressMs) ?? 220
        self.panelPosition = try c.decodeIfPresent(PanelPositionMode.self, forKey: .panelPosition) ?? .atCaretOrCursor
        self.autoPasteOnSelect = try c.decodeIfPresent(Bool.self, forKey: .autoPasteOnSelect) ?? true
        self.moveUsedItemToTop = try c.decodeIfPresent(Bool.self, forKey: .moveUsedItemToTop) ?? true
        self.maxHistoryCount = try c.decodeIfPresent(Int.self, forKey: .maxHistoryCount) ?? 1000
        self.retentionDays = try c.decodeIfPresent(Int.self, forKey: .retentionDays) ?? 0
        self.ignoreConcealedPasteboard = try c.decodeIfPresent(Bool.self, forKey: .ignoreConcealedPasteboard) ?? true
        self.ignoredApps = try c.decodeIfPresent([IgnoredApp].self, forKey: .ignoredApps) ?? PrivacyPolicy.defaultIgnoredApps
        self.playHapticFeedback = try c.decodeIfPresent(Bool.self, forKey: .playHapticFeedback) ?? true
        self.showMenuBarCapturePulse = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarCapturePulse) ?? true
        self.enableMediaContentIndexing = try c.decodeIfPresent(Bool.self, forKey: .enableMediaContentIndexing) ?? true
        self.maskSensitiveTokens = try c.decodeIfPresent(Bool.self, forKey: .maskSensitiveTokens) ?? true
        self.autoCheckForUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckForUpdates) ?? true
    }
}
