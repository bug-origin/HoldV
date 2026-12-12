import AppKit
import Foundation
import HoldVCore
import SwiftUI

/// Decoded image payload extracted from Data-URI, raw Base64, or inline SVG text.
struct InlineImagePreviewPayload {
    let sourceKind: InlineImageSourceKind
    let formatName: String
    let fileExtension: String
    let rawData: Data
    let image: NSImage
    let pixelWidth: Int
    let pixelHeight: Int
    let isSVG: Bool
}

/// Pre-analyzed, cached preview payload for text, code, JSON, Markdown, CSV, JWT, timestamps,
/// SVG, Data-URI / raw Base64 images, Base64 text, and rich text — computed 100% off the main thread
/// so Quick Peek stays locked at 120Hz.
struct AnalyzedTextPreview {
    let insight: TextInsight
    let highlightedCode: AttributedString?
    let secondaryHighlightedCode: AttributedString?
    let renderedMarkdown: AttributedString?
    let inlineImagePayload: InlineImagePreviewPayload?
    let rtfAttributed: NSAttributedString?
    let truncatedCharCount: Int
    let wordCount: Int
    let lineCount: Int

    var inlineImage: NSImage? { inlineImagePayload?.image }
    var isSVGImage: Bool { inlineImagePayload?.isSVG ?? false }
}

final class TextPreviewCache {
    static let shared = TextPreviewCache()

    private struct CacheKey: Hashable {
        let itemID: UUID
        let contentHash: String
        let isDark: Bool
        let isHydrated: Bool
    }

    private var cache: [CacheKey: AnalyzedTextPreview] = [:]
    private var fileHighlightCache: [String: AttributedString] = [:]

    private init() {}

    func cachedPreview(for item: ClipboardItem, isDark: Bool) -> AnalyzedTextPreview? {
        cache[CacheKey(itemID: item.id, contentHash: item.contentHash, isDark: isDark, isHydrated: !item.hasExternalBody)]
    }

    func clearCache() {
        cache.removeAll()
        fileHighlightCache.removeAll()
    }

    func loadPreview(
        for item: ClipboardItem,
        blobs: BlobStorage,
        isDark: Bool
    ) async -> AnalyzedTextPreview {
        let key = CacheKey(itemID: item.id, contentHash: item.contentHash, isDark: isDark, isHydrated: !item.hasExternalBody)
        if let existing = cache[key] {
            return existing
        }

        let rtfURL = item.rtfBlobKey.map { blobs.url(forKey: $0) }
        let raw = await BackgroundTextAnalyzer.analyze(
            plainText: item.plainText,
            kind: item.kind,
            rtfURL: rtfURL,
            isDark: isDark
        )

        let inlinePayload: InlineImagePreviewPayload? = {
            guard let detected = raw.detectedInlineImage,
                  let nsImage = NSImage(data: detected.data) else {
                return nil
            }
            var pxW = Int(nsImage.size.width.rounded())
            var pxH = Int(nsImage.size.height.rounded())
            if let rep = nsImage.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
                pxW = rep.pixelsWide
                pxH = rep.pixelsHigh
            }
            return InlineImagePreviewPayload(
                sourceKind: detected.kind,
                formatName: detected.formatName,
                fileExtension: detected.fileExtension,
                rawData: detected.data,
                image: nsImage,
                pixelWidth: max(0, pxW),
                pixelHeight: max(0, pxH),
                isSVG: detected.isSVG
            )
        }()

        let rtfAttr: NSAttributedString? = if let rtfData = raw.rtfData {
            NSAttributedString(rtf: rtfData, documentAttributes: nil)
        } else {
            nil
        }

        let result = AnalyzedTextPreview(
            insight: raw.insight,
            highlightedCode: raw.highlightedCode,
            secondaryHighlightedCode: raw.secondaryHighlightedCode,
            renderedMarkdown: raw.renderedMarkdown,
            inlineImagePayload: inlinePayload,
            rtfAttributed: rtfAttr,
            truncatedCharCount: raw.truncatedCharCount,
            wordCount: raw.wordCount,
            lineCount: raw.lineCount
        )

        if cache.count > 160 {
            cache.removeAll()
        }
        cache[key] = result
        return result
    }

    func loadHighlightedFileSnippet(
        path: String,
        snippet: String,
        language: CodeLanguage,
        isDark: Bool
    ) async -> AttributedString {
        let key = "\(path)|\(isDark ? "d" : "l")|\(snippet.count)"
        if let cached = fileHighlightCache[key] {
            return cached
        }
        let highlighted = await BackgroundTextAnalyzer.highlightCode(
            snippet,
            language: language,
            isDark: isDark
        )
        if fileHighlightCache.count > 120 {
            fileHighlightCache.removeAll()
        }
        fileHighlightCache[key] = highlighted
        return highlighted
    }
}

// MARK: - Off-Main-Thread Analyzer & Single-Pass Syntax Highlighter

nonisolated private enum BackgroundTextAnalyzer {
    struct RawAnalysisResult: Sendable {
        let insight: TextInsight
        let highlightedCode: AttributedString?
        let secondaryHighlightedCode: AttributedString?
        let renderedMarkdown: AttributedString?
        let detectedInlineImage: DetectedInlineImage?
        let rtfData: Data?
        let truncatedCharCount: Int
        let wordCount: Int
        let lineCount: Int
    }

    private static let maxHighlightChars = 6144

    @concurrent
    static func analyze(
        plainText: String,
        kind: ContentKind,
        rtfURL: URL?,
        isDark: Bool
    ) async -> RawAnalysisResult {
        let lineCount = max(1, plainText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count)
        let wordCount = plainText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count

        // 1. Data-URI, Raw Base64, or Inline SVG image check (100% off main thread, even when copied with RTF styling!)
        if (kind == .text || kind == .code || kind == .link || kind == .richText),
           let detectedImage = Base64Inspector.detectInlineImage(in: plainText) {
            let svgHighlight: AttributedString? = if detectedImage.isSVG {
                CodeSyntaxHighlighter.highlight(
                    boundedSlice(plainText, limit: maxHighlightChars).0,
                    language: .xml,
                    isDark: isDark
                )
            } else {
                nil
            }
            return RawAnalysisResult(
                insight: detectedImage.isSVG ? .code(.xml) : .plain,
                highlightedCode: svgHighlight,
                secondaryHighlightedCode: nil,
                renderedMarkdown: nil,
                detectedInlineImage: detectedImage,
                rtfData: nil,
                truncatedCharCount: 0,
                wordCount: wordCount,
                lineCount: lineCount
            )
        }

        // 2. Rich Text RTF disk read (off main thread!) — also detect embedded code/JSON (e.g. copied from Xcode/VS Code)
        if kind == .richText, let rtfURL, let data = try? Data(contentsOf: rtfURL) {
            let embeddedCodeInsight: TextInsight = {
                if let lang = TextSemanticAnalyzer.detectCodeLanguage(plainText) {
                    return .code(lang)
                }
                return .plain
            }()
            return RawAnalysisResult(
                insight: embeddedCodeInsight,
                highlightedCode: nil,
                secondaryHighlightedCode: nil,
                renderedMarkdown: nil,
                detectedInlineImage: nil,
                rtfData: data,
                truncatedCharCount: 0,
                wordCount: wordCount,
                lineCount: lineCount
            )
        }

        // 3. Deep semantic insight
        let insight = TextSemanticAnalyzer.analyze(text: plainText, kind: kind)

        var highlighted: AttributedString?
        var secondaryHighlighted: AttributedString?
        var renderedMarkdown: AttributedString?
        var truncated = 0

        switch insight {
        case .json(let pretty, _):
            let (slice, rem) = boundedSlice(pretty, limit: maxHighlightChars)
            truncated = rem
            highlighted = CodeSyntaxHighlighter.highlight(slice, language: .json, isDark: isDark)

        case .code(let lang):
            let (slice, rem) = boundedSlice(plainText, limit: maxHighlightChars)
            truncated = rem
            highlighted = CodeSyntaxHighlighter.highlight(slice, language: lang, isDark: isDark)

        case .logTrace:
            let (slice, rem) = boundedSlice(plainText, limit: maxHighlightChars)
            truncated = rem
            highlighted = CodeSyntaxHighlighter.highlightLog(slice, isDark: isDark)

        case .markdown:
            let (slice, rem) = boundedSlice(plainText, limit: 6144)
            truncated = rem
            renderedMarkdown = CodeSyntaxHighlighter.renderMarkdownPreview(slice, isDark: isDark)

        case .jwt(let jwt):
            highlighted = CodeSyntaxHighlighter.highlight(jwt.payloadJSON, language: .json, isDark: isDark)
            secondaryHighlighted = CodeSyntaxHighlighter.highlight(jwt.headerJSON, language: .json, isDark: isDark)

        case .base64Text(let decoded):
            if let prettyJSON = CodeFormatter.format(decoded, language: .json) {
                highlighted = CodeSyntaxHighlighter.highlight(
                    boundedSlice(prettyJSON, limit: maxHighlightChars).0,
                    language: .json,
                    isDark: isDark
                )
            } else if let lang = TextSemanticAnalyzer.detectCodeLanguage(decoded) {
                highlighted = CodeSyntaxHighlighter.highlight(
                    boundedSlice(decoded, limit: maxHighlightChars).0,
                    language: lang,
                    isDark: isDark
                )
            }

        default:
            break
        }

        return RawAnalysisResult(
            insight: insight,
            highlightedCode: highlighted,
            secondaryHighlightedCode: secondaryHighlighted,
            renderedMarkdown: renderedMarkdown,
            detectedInlineImage: nil,
            rtfData: nil,
            truncatedCharCount: truncated,
            wordCount: wordCount,
            lineCount: lineCount
        )
    }

    @concurrent
    static func highlightCode(
        _ source: String,
        language: CodeLanguage,
        isDark: Bool
    ) async -> AttributedString {
        let (slice, _) = boundedSlice(source, limit: maxHighlightChars)
        return CodeSyntaxHighlighter.highlight(slice, language: language, isDark: isDark)
    }

    private static func boundedSlice(_ text: String, limit: Int) -> (String, Int) {
        if text.count <= limit {
            return (text, 0)
        }
        let end = text.index(text.startIndex, offsetBy: limit)
        return (String(text[..<end]), text.count - limit)
    }
}

/// Zero-dependency, O(n) single-pass syntax highlighter calibrated for Apple Light & Dark glass surfaces.
nonisolated enum CodeSyntaxHighlighter {

    private struct Palette {
        let base: Color
        let keyword: Color
        let string: Color
        let comment: Color
        let number: Color
        let type: Color
        let key: Color
        let diffAdd: Color
        let diffRemove: Color
        let warn: Color

        static func make(isDark: Bool) -> Palette {
            if isDark {
                return Palette(
                    base: Color.white.opacity(0.90),
                    keyword: Color(red: 0.99, green: 0.42, blue: 0.64),
                    string: Color(red: 0.99, green: 0.52, blue: 0.42),
                    comment: Color(red: 0.48, green: 0.56, blue: 0.62),
                    number: Color(red: 0.82, green: 0.75, blue: 0.44),
                    type: Color(red: 0.44, green: 0.84, blue: 0.96),
                    key: Color(red: 0.56, green: 0.82, blue: 0.99),
                    diffAdd: Color(red: 0.34, green: 0.85, blue: 0.52),
                    diffRemove: Color(red: 1.0, green: 0.44, blue: 0.44),
                    warn: Color(red: 1.0, green: 0.72, blue: 0.30)
                )
            } else {
                return Palette(
                    base: Color.black.opacity(0.86),
                    keyword: Color(red: 0.61, green: 0.14, blue: 0.58),
                    string: Color(red: 0.77, green: 0.10, blue: 0.09),
                    comment: Color(red: 0.36, green: 0.44, blue: 0.48),
                    number: Color(red: 0.11, green: 0.00, blue: 0.81),
                    type: Color(red: 0.04, green: 0.43, blue: 0.55),
                    key: Color(red: 0.05, green: 0.37, blue: 0.65),
                    diffAdd: Color(red: 0.07, green: 0.50, blue: 0.22),
                    diffRemove: Color(red: 0.76, green: 0.12, blue: 0.14),
                    warn: Color(red: 0.76, green: 0.42, blue: 0.0)
                )
            }
        }
    }

    static func highlight(_ source: String, language: CodeLanguage, isDark: Bool) -> AttributedString {
        let palette = Palette.make(isDark: isDark)

        switch language {
        case .diff:
            return highlightDiff(source, palette: palette)
        case .json:
            return highlightJSON(source, palette: palette)
        case .yaml, .toml:
            return highlightConfig(source, language: language, palette: palette)
        case .html, .xml:
            return highlightMarkup(source, palette: palette)
        default:
            return highlightGeneral(source, language: language, palette: palette)
        }
    }

    static func highlightLog(_ source: String, isDark: Bool) -> AttributedString {
        let palette = Palette.make(isDark: isDark)
        var result = AttributedString()
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (idx, rawLine) in lines.enumerated() {
            var lineAttr = AttributedString(String(rawLine))
            let upper = rawLine.uppercased()
            if upper.contains("ERROR") || upper.contains("FATAL") || upper.contains("EXCEPTION") || upper.contains("PANIC") {
                lineAttr.foregroundColor = palette.diffRemove
            } else if upper.contains("WARN") {
                lineAttr.foregroundColor = palette.warn
            } else if upper.contains("INFO") {
                lineAttr.foregroundColor = palette.key
            } else if rawLine.trimmingCharacters(in: .whitespaces).hasPrefix("at ")
                || rawLine.trimmingCharacters(in: .whitespaces).hasPrefix("File \"") {
                lineAttr.foregroundColor = palette.comment
            } else {
                lineAttr.foregroundColor = palette.base
            }
            result.append(lineAttr)
            if idx < lines.count - 1 {
                result.append(AttributedString("\n"))
            }
        }
        return result
    }

    static func renderMarkdownPreview(_ source: String, isDark: Bool) -> AttributedString {
        let palette = Palette.make(isDark: isDark)
        var result = AttributedString()
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var inCodeFence = false

        for (idx, rawSub) in lines.enumerated() {
            let line = String(rawSub)
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                inCodeFence.toggle()
                var fence = AttributedString(line)
                fence.foregroundColor = palette.comment
                fence.font = .system(size: 10.5, design: .monospaced)
                result.append(fence)
            } else if inCodeFence {
                var codeLine = AttributedString(line)
                codeLine.foregroundColor = palette.type
                codeLine.font = .system(size: 11, design: .monospaced)
                result.append(codeLine)
            } else if trimmed.hasPrefix("### ") {
                var h = AttributedString(String(trimmed.dropFirst(4)))
                h.font = .system(size: 12.5, weight: .semibold)
                h.foregroundColor = palette.base
                result.append(h)
            } else if trimmed.hasPrefix("## ") {
                var h = AttributedString(String(trimmed.dropFirst(3)))
                h.font = .system(size: 13.5, weight: .bold)
                h.foregroundColor = palette.base
                result.append(h)
            } else if trimmed.hasPrefix("# ") {
                var h = AttributedString(String(trimmed.dropFirst(2)))
                h.font = .system(size: 15, weight: .bold)
                h.foregroundColor = palette.base
                result.append(h)
            } else if trimmed.hasPrefix("> ") {
                var q = AttributedString("│ " + String(trimmed.dropFirst(2)))
                q.foregroundColor = palette.comment
                q.font = .system(size: 12)
                result.append(q)
            } else if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
                var item = AttributedString("☑ " + String(trimmed.dropFirst(6)))
                item.foregroundColor = palette.diffAdd
                item.font = .system(size: 12)
                result.append(item)
            } else if trimmed.hasPrefix("- [ ] ") {
                var item = AttributedString("☐ " + String(trimmed.dropFirst(6)))
                item.foregroundColor = palette.base
                item.font = .system(size: 12)
                result.append(item)
            } else if let parsed = try? AttributedString(
                markdown: line,
                options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            ) {
                var styled = parsed
                styled.foregroundColor = palette.base
                styled.font = .system(size: 12)
                result.append(styled)
            } else {
                var plain = AttributedString(line)
                plain.foregroundColor = palette.base
                plain.font = .system(size: 12)
                result.append(plain)
            }

            if idx < lines.count - 1 {
                result.append(AttributedString("\n"))
            }
        }
        return result
    }

    // MARK: - Language Highlighters

    private static func highlightDiff(_ source: String, palette: Palette) -> AttributedString {
        var result = AttributedString()
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (idx, rawLine) in lines.enumerated() {
            var attr = AttributedString(String(rawLine))
            if rawLine.hasPrefix("@@") {
                attr.foregroundColor = palette.keyword
            } else if rawLine.hasPrefix("+++") || rawLine.hasPrefix("---") || rawLine.hasPrefix("diff --git") {
                attr.foregroundColor = palette.type
            } else if rawLine.hasPrefix("+") {
                attr.foregroundColor = palette.diffAdd
            } else if rawLine.hasPrefix("-") {
                attr.foregroundColor = palette.diffRemove
            } else {
                attr.foregroundColor = palette.base
            }
            result.append(attr)
            if idx < lines.count - 1 {
                result.append(AttributedString("\n"))
            }
        }
        return result
    }

    private static func highlightJSON(_ source: String, palette: Palette) -> AttributedString {
        var result = AttributedString()
        let chars = Array(source)
        let n = chars.count
        var i = 0

        func flushPlain(_ s: String, color: Color) {
            var a = AttributedString(s)
            a.foregroundColor = color
            result.append(a)
        }

        while i < n {
            let ch = chars[i]
            if ch == "\"" {
                let start = i
                i += 1
                while i < n {
                    if chars[i] == "\\" && i + 1 < n {
                        i += 2
                        continue
                    }
                    if chars[i] == "\"" {
                        i += 1
                        break
                    }
                    i += 1
                }
                let token = String(chars[start..<i])
                // Peek past whitespace to see if this string is a JSON object key
                var j = i
                while j < n && (chars[j] == " " || chars[j] == "\t") { j += 1 }
                let isKey = j < n && chars[j] == ":"
                flushPlain(token, color: isKey ? palette.key : palette.string)
            } else if ch == "-" || ch.isNumber {
                let start = i
                i += 1
                while i < n && (chars[i].isNumber || chars[i] == "." || chars[i] == "e" || chars[i] == "E" || chars[i] == "+" || chars[i] == "-") {
                    i += 1
                }
                flushPlain(String(chars[start..<i]), color: palette.number)
            } else if ch.isLetter {
                let start = i
                while i < n && chars[i].isLetter { i += 1 }
                let word = String(chars[start..<i])
                let color = (word == "true" || word == "false" || word == "null") ? palette.keyword : palette.base
                flushPlain(word, color: color)
            } else {
                let start = i
                i += 1
                while i < n && chars[i] != "\"" && !chars[i].isNumber && !chars[i].isLetter && chars[i] != "-" {
                    i += 1
                }
                flushPlain(String(chars[start..<i]), color: palette.base)
            }
        }
        return result
    }

    private static func highlightConfig(_ source: String, language: CodeLanguage, palette: Palette) -> AttributedString {
        var result = AttributedString()
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (idx, rawLine) in lines.enumerated() {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                var a = AttributedString(line)
                a.foregroundColor = palette.comment
                result.append(a)
            } else if language == .toml && trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                var a = AttributedString(line)
                a.foregroundColor = palette.keyword
                result.append(a)
            } else {
                let sep: Character = (language == .toml) ? "=" : ":"
                if let sepIdx = line.firstIndex(of: sep) {
                    var k = AttributedString(String(line[..<sepIdx]))
                    k.foregroundColor = palette.key
                    var s = AttributedString(String(sep))
                    s.foregroundColor = palette.base
                    let valStr = String(line[line.index(after: sepIdx)...])
                    var v = AttributedString(valStr)
                    let trimVal = valStr.trimmingCharacters(in: .whitespaces)
                    if trimVal.hasPrefix("\"") || trimVal.hasPrefix("'") {
                        v.foregroundColor = palette.string
                    } else if trimVal == "true" || trimVal == "false" || trimVal == "null" {
                        v.foregroundColor = palette.keyword
                    } else if Double(trimVal) != nil {
                        v.foregroundColor = palette.number
                    } else {
                        v.foregroundColor = palette.base
                    }
                    result.append(k)
                    result.append(s)
                    result.append(v)
                } else {
                    var a = AttributedString(line)
                    a.foregroundColor = palette.base
                    result.append(a)
                }
            }
            if idx < lines.count - 1 {
                result.append(AttributedString("\n"))
            }
        }
        return result
    }

    private static func highlightMarkup(_ source: String, palette: Palette) -> AttributedString {
        var result = AttributedString()
        let chars = Array(source)
        let n = chars.count
        var i = 0

        func append(_ s: String, color: Color) {
            var a = AttributedString(s)
            a.foregroundColor = color
            result.append(a)
        }

        while i < n {
            if chars[i] == "<" {
                // Comment <!-- ... -->
                if i + 3 < n && chars[i+1] == "!" && chars[i+2] == "-" && chars[i+3] == "-" {
                    let start = i
                    i += 4
                    while i + 2 < n && !(chars[i] == "-" && chars[i+1] == "-" && chars[i+2] == ">") { i += 1 }
                    i = min(n, i + 3)
                    append(String(chars[start..<i]), color: palette.comment)
                    continue
                }
                append("<", color: palette.comment)
                i += 1
                if i < n && (chars[i] == "/" || chars[i] == "!" || chars[i] == "?") {
                    append(String(chars[i]), color: palette.comment)
                    i += 1
                }
                let tagStart = i
                while i < n && !chars[i].isWhitespace && chars[i] != ">" && chars[i] != "/" { i += 1 }
                if i > tagStart {
                    append(String(chars[tagStart..<i]), color: palette.keyword)
                }
                // Attributes until '>'
                while i < n && chars[i] != ">" {
                    if chars[i] == "\"" || chars[i] == "'" {
                        let q = chars[i]
                        let start = i
                        i += 1
                        while i < n && chars[i] != q { i += 1 }
                        if i < n { i += 1 }
                        append(String(chars[start..<i]), color: palette.string)
                    } else if chars[i].isLetter || chars[i] == "-" || chars[i] == ":" {
                        let start = i
                        while i < n && (chars[i].isLetter || chars[i].isNumber || chars[i] == "-" || chars[i] == ":" || chars[i] == "_") { i += 1 }
                        append(String(chars[start..<i]), color: palette.type)
                    } else {
                        append(String(chars[i]), color: palette.comment)
                        i += 1
                    }
                }
                if i < n && chars[i] == ">" {
                    append(">", color: palette.comment)
                    i += 1
                }
            } else {
                let start = i
                while i < n && chars[i] != "<" { i += 1 }
                append(String(chars[start..<i]), color: palette.base)
            }
        }
        return result
    }

    private static func highlightGeneral(_ source: String, language: CodeLanguage, palette: Palette) -> AttributedString {
        let kwSet = keywords(for: language)
        let usesHashComments = (language == .python || language == .shell || language == .dockerfile || language == .graphql)
        let usesDashComments = (language == .sql)
        let caseInsensitiveKW = (language == .sql || language == .dockerfile)

        var result = AttributedString()
        let chars = Array(source)
        let n = chars.count
        var i = 0

        func append(_ s: String, color: Color) {
            var a = AttributedString(s)
            a.foregroundColor = color
            result.append(a)
        }

        while i < n {
            let ch = chars[i]

            // Line comments: // ... or # ... or -- ...
            if (ch == "/" && i + 1 < n && chars[i+1] == "/")
                || (usesHashComments && ch == "#")
                || (usesDashComments && ch == "-" && i + 1 < n && chars[i+1] == "-") {
                let start = i
                while i < n && chars[i] != "\n" { i += 1 }
                append(String(chars[start..<i]), color: palette.comment)
                continue
            }

            // Block comments /* ... */
            if ch == "/" && i + 1 < n && chars[i+1] == "*" {
                let start = i
                i += 2
                while i + 1 < n && !(chars[i] == "*" && chars[i+1] == "/") { i += 1 }
                i = min(n, i + 2)
                append(String(chars[start..<i]), color: palette.comment)
                continue
            }

            // Strings "...", '...', `...`
            if ch == "\"" || ch == "'" || ch == "`" {
                let quote = ch
                let start = i
                i += 1
                while i < n {
                    if chars[i] == "\\" && i + 1 < n {
                        i += 2
                        continue
                    }
                    if chars[i] == quote {
                        i += 1
                        break
                    }
                    if chars[i] == "\n" && quote != "`" {
                        break
                    }
                    i += 1
                }
                append(String(chars[start..<i]), color: palette.string)
                continue
            }

            // @annotations / $variables / --flags
            if (ch == "@" || ch == "$") && i + 1 < n && (chars[i+1].isLetter || chars[i+1] == "_" || chars[i+1] == "{") {
                let start = i
                i += 1
                while i < n && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_" || chars[i] == "{" || chars[i] == "}") {
                    i += 1
                }
                append(String(chars[start..<i]), color: palette.type)
                continue
            }

            // Numbers
            if ch.isNumber {
                let start = i
                while i < n && (chars[i].isNumber || chars[i] == "." || chars[i] == "_" || chars[i] == "x" || chars[i] == "X" || chars[i].isHexDigit) {
                    i += 1
                }
                append(String(chars[start..<i]), color: palette.number)
                continue
            }

            // Identifiers & keywords
            if ch.isLetter || ch == "_" {
                let start = i
                while i < n && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    i += 1
                }
                let word = String(chars[start..<i])
                let lookup = caseInsensitiveKW ? word.uppercased() : word
                if kwSet.contains(lookup) {
                    append(word, color: palette.keyword)
                } else if let first = word.first, first.isUppercase, word.count >= 2, !caseInsensitiveKW {
                    append(word, color: palette.type)
                } else {
                    append(word, color: palette.base)
                }
                continue
            }

            // Batch consecutive punctuation/whitespace for speed
            let start = i
            i += 1
            while i < n {
                let c = chars[i]
                if c == "/" || c == "\"" || c == "'" || c == "`" || c == "@" || c == "$"
                    || c.isNumber || c.isLetter || c == "_"
                    || (usesHashComments && c == "#")
                    || (usesDashComments && c == "-") {
                    break
                }
                i += 1
            }
            append(String(chars[start..<i]), color: palette.base)
        }

        return result
    }

    private static func keywords(for language: CodeLanguage) -> Set<String> {
        switch language {
        case .swift:
            return ["import", "struct", "class", "enum", "protocol", "extension", "func", "let", "var",
                    "if", "else", "guard", "switch", "case", "default", "for", "in", "while", "repeat",
                    "return", "throw", "throws", "try", "catch", "async", "await", "actor", "nonisolated",
                    "public", "private", "fileprivate", "internal", "open", "static", "final", "override",
                    "init", "deinit", "self", "Self", "nil", "true", "false", "some", "any", "where", "as", "is", "defer", "weak"]
        case .python:
            return ["import", "from", "as", "def", "async", "await", "class", "return", "yield", "if",
                    "elif", "else", "for", "in", "while", "break", "continue", "pass", "try", "except",
                    "finally", "raise", "with", "lambda", "and", "or", "not", "is", "None", "True", "False", "self"]
        case .typescript, .javascript:
            return ["import", "export", "default", "from", "const", "let", "var", "function", "async",
                    "await", "return", "if", "else", "switch", "case", "for", "of", "in", "while", "try",
                    "catch", "finally", "throw", "new", "class", "extends", "implements", "interface",
                    "type", "enum", "readonly", "public", "private", "protected", "static", "true", "false", "null", "undefined", "this", "as"]
        case .go:
            return ["package", "import", "func", "type", "struct", "interface", "var", "const", "if",
                    "else", "switch", "case", "default", "for", "range", "return", "go", "defer", "chan",
                    "select", "map", "nil", "true", "false", "err", "make", "append"]
        case .rust:
            return ["fn", "pub", "let", "mut", "const", "struct", "enum", "impl", "trait", "for", "in",
                    "if", "else", "match", "while", "loop", "return", "use", "mod", "crate", "self",
                    "Self", "async", "await", "where", "move", "ref", "true", "false", "Some", "None", "Ok", "Err"]
        case .cpp:
            return ["include", "define", "if", "else", "for", "while", "switch", "case", "return", "class",
                    "struct", "enum", "namespace", "template", "typename", "public", "private", "protected",
                    "virtual", "override", "const", "constexpr", "static", "auto", "void", "int", "double",
                    "float", "bool", "char", "nullptr", "true", "false", "new", "delete", "this"]
        case .java:
            return ["package", "import", "public", "private", "protected", "class", "interface", "enum",
                    "extends", "implements", "static", "final", "void", "return", "if", "else", "for",
                    "while", "switch", "case", "try", "catch", "finally", "throw", "new", "this", "super",
                    "true", "false", "null", "fun", "val", "var", "data", "object", "companion", "when"]
        case .sql:
            return ["SELECT", "FROM", "WHERE", "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "ON", "GROUP",
                    "BY", "ORDER", "HAVING", "LIMIT", "OFFSET", "INSERT", "INTO", "VALUES", "UPDATE",
                    "SET", "DELETE", "CREATE", "TABLE", "INDEX", "ALTER", "DROP", "AS", "AND", "OR",
                    "NOT", "IN", "IS", "NULL", "DISTINCT", "COUNT", "SUM", "AVG", "WITH", "UNION", "CASE", "WHEN", "THEN", "ELSE", "END"]
        case .shell:
            return ["if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "case", "esac",
                    "function", "export", "local", "return", "echo", "exit", "set", "cd", "sudo", "git",
                    "docker", "kubectl", "curl", "swift", "npm", "pnpm", "yarn", "brew", "ffmpeg", "gh", "aws"]
        case .dockerfile:
            return ["FROM", "RUN", "CMD", "LABEL", "EXPOSE", "ENV", "ADD", "COPY", "ENTRYPOINT", "VOLUME", "USER", "WORKDIR", "ARG", "AS"]
        case .graphql:
            return ["query", "mutation", "subscription", "fragment", "on", "type", "input", "enum", "interface", "union", "scalar", "schema"]
        case .css:
            return ["display", "flex", "grid", "position", "absolute", "relative", "fixed", "color",
                    "background", "border", "padding", "margin", "width", "height", "font", "none", "auto", "important"]
        default:
            return ["import", "export", "func", "function", "def", "class", "struct", "enum", "const",
                    "let", "var", "if", "else", "for", "while", "return", "async", "await", "true", "false", "null", "nil"]
        }
    }

    /// Splits a full syntax-highlighted `AttributedString` cleanly on newline boundaries while preserving
    /// every token color across multi-line comments and strings (for foldable, line-numbered code views).
    static func highlightLines(
        _ source: String,
        language: CodeLanguage,
        isDark: Bool,
        isLog: Bool = false
    ) -> [AttributedString] {
        let full = isLog
            ? highlightLog(source, isDark: isDark)
            : highlight(source, language: language, isDark: isDark)
        var lines: [AttributedString] = []
        let chars = full.characters
        var lineStart = chars.startIndex
        var idx = chars.startIndex

        while idx < chars.endIndex {
            let ch = chars[idx]
            if ch == "\n" || ch == "\r\n" {
                lines.append(AttributedString(full[lineStart..<idx]))
                idx = chars.index(after: idx)
                lineStart = idx
            } else {
                idx = chars.index(after: idx)
            }
        }
        lines.append(AttributedString(full[lineStart..<chars.endIndex]))
        return lines
    }
}
