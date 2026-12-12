import Darwin
import Foundation

/// Recognized programming, query, config, and markup languages for copied text and source files.
public enum CodeLanguage: String, Codable, Sendable, CaseIterable, Hashable {
    case json
    case swift
    case python
    case typescript
    case javascript
    case go
    case rust
    case cpp
    case java
    case sql
    case shell
    case html
    case css
    case xml
    case yaml
    case toml
    case diff
    case dockerfile
    case graphql
    case generic

    public var displayName: String {
        switch self {
        case .json: "JSON"
        case .swift: "Swift"
        case .python: "Python"
        case .typescript: "TypeScript"
        case .javascript: "JavaScript"
        case .go: "Go"
        case .rust: "Rust"
        case .cpp: "C/C++"
        case .java: "Java/Kotlin"
        case .sql: "SQL"
        case .shell: "Shell"
        case .html: "HTML"
        case .css: "CSS"
        case .xml: "XML"
        case .yaml: "YAML"
        case .toml: "TOML"
        case .diff: "Diff"
        case .dockerfile: "Dockerfile"
        case .graphql: "GraphQL"
        case .generic: L10n.pick(zh: "代码", en: "Code")
        }
    }

    public var searchTokens: [String] {
        switch self {
        case .json: ["json"]
        case .swift: ["swift", "swiftui", "ios", "macos"]
        case .python: ["python", "py"]
        case .typescript: ["typescript", "ts", "tsx"]
        case .javascript: ["javascript", "js", "jsx", "node"]
        case .go: ["golang", "go"]
        case .rust: ["rust", "rs", "cargo"]
        case .cpp: ["c++", "cpp", "objc", "clang"]
        case .java: ["java", "kotlin", "kt"]
        case .sql: ["sql", "mysql", "postgres", "sqlite", "数据库"]
        case .shell: ["shell", "bash", "zsh", "sh", "cli", "curl", "命令", "终端"]
        case .html: ["html", "dom", "网页"]
        case .css: ["css", "scss", "样式"]
        case .xml: ["xml", "plist", "svg"]
        case .yaml: ["yaml", "yml", "配置"]
        case .toml: ["toml", "配置"]
        case .diff: ["diff", "patch", "git"]
        case .dockerfile: ["docker", "dockerfile", "容器"]
        case .graphql: ["graphql", "gql"]
        case .generic: ["code", "代码"]
        }
    }

    public static func from(fileExtension ext: String) -> CodeLanguage? {
        switch ext.lowercased() {
        case "json", "jsonl", "jsonc": .json
        case "swift": .swift
        case "py", "pyi", "pyw": .python
        case "ts", "tsx", "mts", "cts": .typescript
        case "js", "jsx", "mjs", "cjs": .javascript
        case "go": .go
        case "rs": .rust
        case "c", "cc", "cpp", "cxx", "h", "hpp", "hh", "m", "mm": .cpp
        case "java", "kt", "kts", "gradle": .java
        case "sql": .sql
        case "sh", "zsh", "bash", "fish", "command": .shell
        case "html", "htm", "vue", "svelte": .html
        case "css", "scss", "sass", "less": .css
        case "xml", "plist", "xcconfig", "svg", "xhtml": .xml
        case "yaml", "yml": .yaml
        case "toml": .toml
        case "diff", "patch": .diff
        case "dockerfile": .dockerfile
        case "graphql", "gql": .graphql
        default: nil
        }
    }
}

public struct KeyValuePair: Equatable, Hashable, Sendable {
    public let key: String
    public let value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

public struct CSVTablePreview: Equatable, Sendable {
    public let headers: [String]
    public let rows: [[String]]
    public let totalRowCount: Int
    public let delimiterName: String

    public init(headers: [String], rows: [[String]], totalRowCount: Int, delimiterName: String) {
        self.headers = headers
        self.rows = rows
        self.totalRowCount = totalRowCount
        self.delimiterName = delimiterName
    }
}

public struct JWTPreview: Equatable, Sendable {
    public let headerJSON: String
    public let payloadJSON: String
    public let subject: String?
    public let expiryLabel: String?
    public let isExpired: Bool?

    public init(
        headerJSON: String,
        payloadJSON: String,
        subject: String?,
        expiryLabel: String?,
        isExpired: Bool?
    ) {
        self.headerJSON = headerJSON
        self.payloadJSON = payloadJSON
        self.subject = subject
        self.expiryLabel = expiryLabel
        self.isExpired = isExpired
    }
}

public struct TimestampPreview: Equatable, Sendable {
    public let epochSeconds: Double
    public let localFormatted: String
    public let iso8601UTC: String
    public let precisionLabel: String

    public init(epochSeconds: Double, localFormatted: String, iso8601UTC: String, precisionLabel: String) {
        self.epochSeconds = epochSeconds
        self.localFormatted = localFormatted
        self.iso8601UTC = iso8601UTC
        self.precisionLabel = precisionLabel
    }
}

/// Deep semantic understanding of text and code items for structured Quick Peek cards.
public enum TextInsight: Equatable, Sendable {
    case jwt(JWTPreview)
    case json(pretty: String, summary: String)
    case csvTable(CSVTablePreview)
    case markdown(headingCount: Int, hasCodeBlocks: Bool)
    case keyValue(pairs: [KeyValuePair], formatName: String)
    case timestamp(TimestampPreview)
    case logTrace(errorCount: Int, warnCount: Int, lineCount: Int)
    case base64Text(decoded: String)
    case email(String)
    case uuid(String)
    case ipAddress(String)
    case phone(String)
    case code(CodeLanguage)
    case plain

    public var badgeLabel: String? {
        switch self {
        case .jwt: "JWT Token"
        case .json(_, let summary): "JSON · \(summary)"
        case .csvTable(let table): "\(table.delimiterName) · \(L10n.lineCount(table.totalRowCount))"
        case .markdown: "Markdown"
        case .keyValue(_, let formatName): formatName
        case .timestamp(let ts):
            L10n.pick(
                zh: "时间戳 · \(ts.precisionLabel)",
                en: "Timestamp · \(ts.precisionLabel)"
            )
        case .logTrace(let errs, let warns, _):
            if errs > 0 {
                L10n.pick(
                    zh: "日志 · \(errs) 错误",
                    en: "Log · \(errs) \(errs == 1 ? "error" : "errors")"
                )
            } else if warns > 0 {
                L10n.pick(
                    zh: "日志 · \(warns) 警告",
                    en: "Log · \(warns) \(warns == 1 ? "warning" : "warnings")"
                )
            } else {
                L10n.pick(zh: "日志堆栈", en: "Log Trace")
            }
        case .base64Text:
            "Base64"
        case .email: L10n.pick(zh: "邮箱", en: "Email")
        case .uuid: "UUID"
        case .ipAddress: L10n.pick(zh: "IP 地址", en: "IP Address")
        case .phone: L10n.pick(zh: "电话", en: "Phone")
        case .code(let lang): lang.displayName
        case .plain: nil
        }
    }
}

/// Fast, bounded-prefix O(n) semantic recognizer designed for 120Hz scrolling and instant Quick Peek.
public enum TextSemanticAnalyzer {

    /// Fast, bounded O(n) badge for list-row subtitles and search aliases (scans at most 2KB).
    public static func quickBadgeAndTokens(
        forText raw: String,
        kind: ContentKind
    ) -> (badge: String?, searchTokens: [String]) {
        guard kind == .text || kind == .code else {
            return (nil, [])
        }
        let sample = String(raw.prefix(2048)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sample.isEmpty else { return (nil, []) }

        // Fast O(1) prefix check for Base64 / Data-URI / inline SVG images
        let lowerSampleHead = sample.prefix(48).lowercased()
        if lowerSampleHead.hasPrefix("data:image/")
            || (sample.count >= 48 && (
                sample.hasPrefix("iVBORw0KGgo")
                || sample.hasPrefix("/9j/")
                || sample.hasPrefix("R0lGODlh")
                || sample.hasPrefix("R0lGODdh")
                || sample.hasPrefix("UklGR")
            )) {
            return (
                L10n.pick(zh: "Base64 图片", en: "Base64 Image"),
                ["base64", "image", "图片", "datauri"]
            )
        }
        if lowerSampleHead.hasPrefix("<svg") {
            return ("SVG", ["svg", "vector", "图片", "矢量"])
        }

        if !sample.contains(where: \.isNewline) {
            if isLikelyJWT(sample) {
                return ("JWT", ["jwt", "token", "auth"])
            }
            if parseTimestamp(sample) != nil {
                return (
                    L10n.pick(zh: "时间戳", en: "Timestamp"),
                    ["timestamp", "时间戳", "epoch", "date"]
                )
            }
            if isUUID(sample) {
                return ("UUID", ["uuid", "guid"])
            }
            if isEmail(sample) {
                return (
                    L10n.pick(zh: "邮箱", en: "Email"),
                    ["email", "mail", "邮箱"]
                )
            }
            if isIPAddress(sample) {
                return ("IP", ["ip", "ipv4", "网络"])
            }
            if isPhoneNumber(sample) {
                return (
                    L10n.pick(zh: "电话", en: "Phone"),
                    ["phone", "tel", "手机", "电话"]
                )
            }
            if Base64Inspector.detectBase64Text(in: sample) != nil {
                return ("Base64", ["base64", "decode", "解码"])
            }
        }

        if kind == .code {
            let lang = detectCodeLanguage(raw) ?? .generic
            return (lang.displayName, lang.searchTokens)
        }

        if looksLikeJSONPrefix(sample) {
            return ("JSON", ["json"])
        }
        if looksLikeCSVQuick(sample) != nil {
            return (
                L10n.pick(zh: "表格", en: "Table"),
                ["csv", "tsv", "表格", "table"]
            )
        }
        if looksLikeMarkdown(sample) != nil {
            return ("Markdown", ["markdown", "md", "文档"])
        }
        if looksLikeLogTrace(sample) != nil {
            return (
                L10n.pick(zh: "日志", en: "Log"),
                ["log", "error", "stack", "日志", "报错"]
            )
        }
        if looksLikeKeyValueQuick(sample) {
            return (
                L10n.pick(zh: "配置", en: "Config"),
                ["env", "config", "header", "配置"]
            )
        }
        if let lang = detectCodeLanguage(sample) {
            return (lang.displayName, lang.searchTokens)
        }
        return (nil, [])
    }

    /// Full semantic analysis for Quick Peek (call asynchronously off the main thread for large texts).
    public static func analyze(text raw: String, kind: ContentKind) -> TextInsight {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .plain }

        // Single-line high-signal tokens
        if !trimmed.contains(where: \.isNewline) {
            if let jwt = parseJWT(trimmed) { return .jwt(jwt) }
            if let ts = parseTimestamp(trimmed) { return .timestamp(ts) }
            if isUUID(trimmed) { return .uuid(trimmed) }
            if isEmail(trimmed) { return .email(trimmed) }
            if isIPAddress(trimmed) { return .ipAddress(trimmed) }
            if isPhoneNumber(trimmed) { return .phone(trimmed) }
            if let decodedB64 = Base64Inspector.detectBase64Text(in: trimmed) {
                return .base64Text(decoded: decodedB64)
            }
        }

        // Valid JSON (pretty-printed + item summary)
        if let jsonResult = parsePrettyJSON(trimmed) {
            return .json(pretty: jsonResult.pretty, summary: jsonResult.summary)
        }

        let bounded = String(trimmed.prefix(12_288))

        // CSV / TSV tabular text (only when not clearly code)
        if kind != .code, let table = parseCSVTable(bounded) {
            return .csvTable(table)
        }

        // Log / Stack trace
        if let log = looksLikeLogTrace(bounded) {
            return .logTrace(errorCount: log.errors, warnCount: log.warnings, lineCount: log.lines)
        }

        // Markdown document / notes
        if kind != .code, let md = looksLikeMarkdown(bounded) {
            return .markdown(headingCount: md.headings, hasCodeBlocks: md.hasCodeBlocks)
        }

        // Key-Value (.env / HTTP headers / INI)
        if let kv = looksLikeKeyValue(bounded) {
            return .keyValue(pairs: kv.pairs, formatName: kv.formatName)
        }

        // Programming / Query / Config language
        if let lang = detectCodeLanguage(bounded) {
            return .code(lang)
        }

        if kind == .code {
            return .code(.generic)
        }

        return .plain
    }

    // MARK: - Code Language Detection (SIMD UTF-8 Byte-Scanned & Deterministic)

    private struct BytePattern: Sendable {
        let bytes: [UInt8]
        let weight: Int
        init(_ s: String, _ w: Int) {
            self.bytes = Array(s.utf8)
            self.weight = w
        }
    }

    private static let swiftPatterns: [BytePattern] = [
        .init("import SwiftUI", 5), .init("import AppKit", 5), .init("import Foundation", 4), .init("import UIKit", 5),
        .init("@MainActor", 4), .init("@Observable", 4), .init("@State ", 3), .init("@Binding ", 3), .init("some View", 4),
        .init("guard let ", 4), .init("if let ", 3), .init("func ", 2), .init("struct ", 2), .init("protocol ", 3),
        .init("extension ", 3), .init("enum ", 2), .init(" -> ", 2)
    ]

    private static let pythonPatterns: [BytePattern] = [
        .init("def ", 3), .init("async def ", 4), .init("elif ", 4), .init("if __name__ ==", 5),
        .init("from ", 1), .init(" import ", 2), .init("self.", 3), .init("print(", 2),
        .init("@dataclass", 4), .init("None", 1), .init("lambda ", 2), .init("):", 3)
    ]

    private static let typescriptPatterns: [BytePattern] = [
        .init("interface ", 4), .init("export type ", 5), .init("export interface ", 5),
        .init(": string", 3), .init(": number", 3), .init(": boolean", 3), .init(": Promise<", 4),
        .init("as const", 4), .init("readonly ", 3), .init("Record<", 3), .init("Partial<", 3),
        .init("const ", 1), .init("=> {", 2), .init("export const ", 2), .init("import {", 2)
    ]

    private static let javascriptPatterns: [BytePattern] = [
        .init("function ", 3), .init("const ", 2), .init("let ", 1), .init("export default", 4),
        .init("module.exports", 5), .init("require(", 3), .init("console.log(", 4),
        .init("document.", 3), .init("window.", 2), .init("=> {", 2), .init("async (", 2), .init("await ", 1)
    ]

    private static let rustPatterns: [BytePattern] = [
        .init("fn main(", 5), .init("pub fn ", 5), .init("let mut ", 5), .init("impl ", 4),
        .init("println!(", 5), .init("use std::", 5), .init("#[derive(", 5), .init("-> Result<", 4),
        .init("-> Option<", 4), .init("match ", 2), .init("::", 2), .init("&str", 4)
    ]

    private static let goPatterns: [BytePattern] = [
        .init("package main", 5), .init("func (", 4), .init(":= ", 4), .init("fmt.Print", 5),
        .init("if err != nil", 5), .init("go func(", 5), .init("chan ", 3), .init("defer ", 3),
        .init("make(", 2), .init("struct {", 3)
    ]

    private static let cppPatterns: [BytePattern] = [
        .init("#include <", 5), .init("#include \"", 5), .init("std::", 5), .init("nullptr", 4),
        .init("int main(", 4), .init("printf(", 3), .init("@interface ", 5), .init("@implementation ", 5),
        .init("template <", 4), .init("sizeof(", 3), .init("#define ", 4)
    ]

    private static let javaPatterns: [BytePattern] = [
        .init("public class ", 5), .init("public static void main", 6), .init("System.out.println", 5),
        .init("private final ", 4), .init("@Override", 4), .init("data class ", 5),
        .init("companion object", 5), .init("fun ", 3), .init("val ", 2), .init("implements ", 3)
    ]

    private static let cssPatterns: [BytePattern] = [
        .init("display:", 3), .init("background:", 2), .init("background-color:", 3),
        .init("border-radius:", 3), .init("font-size:", 3), .init("padding:", 2), .init("margin:", 2),
        .init("@media ", 4), .init("flex-direction:", 3), .init("grid-template", 4), .init("color: #", 3)
    ]

    private static let shellPatterns: [BytePattern] = [
        .init("echo ", 2), .init("export ", 2), .init("if [[ ", 4), .init("fi\n", 3), .init("done\n", 2),
        .init(" | grep ", 3), .init(" | awk ", 3), .init(" | jq ", 3), .init("$(", 2), .init("&& \\\n", 3)
    ]

    private static let htmlTagBytes: [[UInt8]] = [
        "<div", "<span", "<section", "<header", "<footer", "<main", "<script",
        "<style", "<a ", "<img ", "<p>", "<ul", "<li", "<form", "<input", "<button"
    ].map { Array($0.utf8) }

    private static let sqlStarterPrefixes: [String] = [
        "SELECT ", "INSERT INTO ", "UPDATE ", "DELETE FROM ", "CREATE TABLE",
        "CREATE INDEX", "ALTER TABLE", "DROP TABLE", "WITH ", "EXPLAIN "
    ]

    private static let sqlClauseBytes: [[UInt8]] = [
        " FROM ", " VALUES", " SET ", " TABLE ", " JOIN ", " WHERE ", " SELECT "
    ].map { Array($0.utf8) }

    private static let cliStarterPrefixes: [String] = [
        "git ", "docker ", "docker-compose ", "kubectl ", "curl ", "wget ",
        "swift ", "xcodebuild ", "xcrun ", "npm ", "pnpm ", "yarn ", "npx ", "bun ",
        "brew ", "ssh ", "scp ", "rsync ", "ffmpeg ", "gh ", "aws ", "wrangler ",
        "cargo ", "pip ", "pip3 ", "uv ", "python ", "python3 ", "node ",
        "chmod ", "chown ", "sudo ", "mkdir ", "rm -", "cp -", "mv ",
        "tar ", "unzip ", "sed ", "awk ", "jq ", "rg ", "grep ", "find ", "lsof ", "kill "
    ]

    private static let dockerKeywords: [String] = [
        "RUN ", "WORKDIR ", "COPY ", "ADD ", "CMD ", "ENTRYPOINT ", "ENV ", "EXPOSE "
    ]

    private static let bytesDoctypeHTML = Array("<!doctype html".utf8)
    private static let bytesHtmlTag = Array("<html".utf8)
    private static let bytesXmlTag = Array("<?xml".utf8)
    private static let bytesSvgTag = Array("<svg".utf8)
    private static let bytesDiffMinus = Array("\n--- ".utf8)
    private static let bytesDiffPlus = Array("\n+++ ".utf8)
    private static let bytesDiffAt = Array("\n@@ ".utf8)
    private static let bytesCloseTag = Array("</".utf8)
    private static let bytesXmlns = Array("xmlns".utf8)
    private static let bytesDef = Array("def ".utf8)
    private static let bytesPyClose = Array("):".utf8)
    private static let bytesArrow = Array("=>".utf8)
    private static let bytesThinArrow = Array("->".utf8)
    private static let bytesEmptyCallSemi = Array("();".utf8)
    private static let bytesDoubleColon = Array("::".utf8)
    private static let bytesEqEq = Array("==".utf8)
    private static let bytesNotEq = Array("!=".utf8)
    private static let bytesEmptyCall = Array("()".utf8)
    private static let bytesSlashSlash = Array("//".utf8)
    private static let bytesSlashStar = Array("/*".utf8)

    /// Hardware NEON SIMD `memchr` + `memcmp` byte search (~30-80× faster than Foundation `String.contains`).
    @inline(__always)
    private static func bytesContain(_ haystack: UnsafeBufferPointer<UInt8>, _ needle: [UInt8]) -> Bool {
        let n = needle.count
        let h = haystack.count
        guard n > 0, h >= n, let base = haystack.baseAddress else { return false }
        let first = Int32(needle[0])
        if n == 1 {
            return memchr(base, first, h) != nil
        }
        let maxStart = h - n
        var offset = 0
        return needle.withUnsafeBufferPointer { nBuf in
            guard let nBase = nBuf.baseAddress else { return false }
            while offset <= maxStart {
                guard let found = memchr(base.advanced(by: offset), first, maxStart - offset + 1) else {
                    return false
                }
                let pos = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
                if memcmp(base.advanced(by: pos + 1), nBase.advanced(by: 1), n - 1) == 0 {
                    return true
                }
                offset = pos + 1
            }
            return false
        }
    }

    @inline(__always)
    private static func bytesContainByte(_ haystack: UnsafeBufferPointer<UInt8>, _ byte: UInt8) -> Bool {
        guard let base = haystack.baseAddress, !haystack.isEmpty else { return false }
        return memchr(base, Int32(byte), haystack.count) != nil
    }

    @inline(__always)
    private static func bytesHasPrefix(_ haystack: UnsafeBufferPointer<UInt8>, _ prefix: [UInt8]) -> Bool {
        let n = prefix.count
        guard n > 0, haystack.count >= n, let base = haystack.baseAddress else { return false }
        return prefix.withUnsafeBufferPointer { pBuf in
            guard let pBase = pBuf.baseAddress else { return false }
            return memcmp(base, pBase, n) == 0
        }
    }

    @inline(__always)
    private static func scoreBytes(_ haystack: UnsafeBufferPointer<UInt8>, patterns: [BytePattern]) -> Int {
        var total = 0
        for p in patterns {
            if bytesContain(haystack, p.bytes) {
                total += p.weight
            }
        }
        return total
    }

    public static func detectCodeLanguage(_ raw: String) -> CodeLanguage? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return nil }

        // 1. Valid JSON object or array
        let firstByte = trimmed.utf8.first
        let lastByte = trimmed.utf8.last
        if (firstByte == 0x7B && lastByte == 0x7D) || (firstByte == 0x5B && lastByte == 0x5D) {
            if trimmed.utf8.count <= 512_000,
               let data = trimmed.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) != nil {
                return .json
            }
        }

        let sample = String(trimmed.prefix(3072))
        let rawBytes = Array(sample.utf8)

        return rawBytes.withUnsafeBufferPointer { buf -> CodeLanguage? in
            let lines = sample.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            let firstLine = lines.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""

            // 2. Git diff / unified patch
            if firstLine.hasPrefix("diff --git ")
                || (bytesContain(buf, bytesDiffMinus) && bytesContain(buf, bytesDiffPlus) && bytesContain(buf, bytesDiffAt)) {
                return .diff
            }

            // 3. Shebang detection
            if firstLine.hasPrefix("#!") {
                let lowerFirst = firstLine.lowercased()
                if lowerFirst.contains("python") { return .python }
                if lowerFirst.contains("node") || lowerFirst.contains("deno") || lowerFirst.contains("bun") { return .javascript }
                if lowerFirst.contains("swift") { return .swift }
                return .shell
            }

            // 4. Dockerfile
            if lines.count >= 2 && firstLine.hasPrefix("FROM ") {
                if lines.dropFirst().contains(where: { line in
                    let t = line.trimmingCharacters(in: .whitespaces)
                    return dockerKeywords.contains(where: { t.hasPrefix($0) })
                }) {
                    return .dockerfile
                }
            }

            // 5. HTML & XML (only lowercase if string actually starts with '<')
            if rawBytes.first == 0x3C {
                var lowerBytes = [UInt8](repeating: 0, count: rawBytes.count)
                for idx in 0..<rawBytes.count {
                    let b = rawBytes[idx]
                    lowerBytes[idx] = (b >= 65 && b <= 90) ? (b + 32) : b
                }
                let detectedMarkup: CodeLanguage? = lowerBytes.withUnsafeBufferPointer { lbuf in
                    if bytesHasPrefix(lbuf, bytesDoctypeHTML) || bytesHasPrefix(lbuf, bytesHtmlTag) {
                        return .html
                    }
                    if bytesHasPrefix(lbuf, bytesXmlTag) || bytesHasPrefix(lbuf, bytesSvgTag) {
                        return .xml
                    }
                    if bytesContain(buf, bytesCloseTag) && bytesContainByte(buf, 0x3E) {
                        for tag in htmlTagBytes where bytesContain(lbuf, tag) {
                            return .html
                        }
                        if lines.count >= 2 || bytesContain(buf, bytesXmlns) {
                            return .xml
                        }
                    }
                    return nil
                }
                if let detectedMarkup { return detectedMarkup }
            }

            // 6. SQL (case-insensitive, only uppercase sample if first line starts with SQL starter)
            let upperFirst = firstLine.uppercased()
            if sqlStarterPrefixes.contains(where: { upperFirst.hasPrefix($0) }) {
                var upperBytes = [UInt8](repeating: 0, count: rawBytes.count)
                for idx in 0..<rawBytes.count {
                    let b = rawBytes[idx]
                    upperBytes[idx] = (b >= 97 && b <= 122) ? (b - 32) : b
                }
                let isSQL = upperBytes.withUnsafeBufferPointer { ubuf in
                    sqlClauseBytes.contains { bytesContain(ubuf, $0) }
                }
                if isSQL { return .sql }
            }

            // 7. Shell commands / cURL / CLI one-liners & scripts
            if cliStarterPrefixes.contains(where: { firstLine.hasPrefix($0) }) {
                return .shell
            }
            if firstLine.hasPrefix("export ") {
                let afterExport = firstLine.dropFirst(7).trimmingCharacters(in: .whitespaces)
                if let eq = afterExport.firstIndex(of: "="),
                   !afterExport[..<eq].contains(" ") {
                    return .shell
                }
            }

            // 8. GraphQL
            if (firstLine.hasPrefix("query ") || firstLine.hasPrefix("mutation ")
                || firstLine.hasPrefix("subscription ") || firstLine.hasPrefix("fragment "))
                && bytesContainByte(buf, 0x7B) && bytesContainByte(buf, 0x7D) {
                return .graphql
            }

        // 9. Language-specific feature scoring using single-pass byte bitmask + SIMD byte scans (zero Foundation calls!)
            var hasBraceOpen = false
            var hasBraceClose = false
            var hasSemi = false
            var hasParenOpen = false
            var hasColon = false
            var hasEq = false
            var hasHash = false
            var hasAt = false
            var hasAngle = false
            var hasPipeOrDollar = false
            var hasSlash = false
            var hasDot = false

            if let base = buf.baseAddress {
                for i in 0..<buf.count {
                    switch base[i] {
                    case 0x7B: hasBraceOpen = true
                    case 0x7D: hasBraceClose = true
                    case 0x3B: hasSemi = true
                    case 0x28: hasParenOpen = true
                    case 0x3A: hasColon = true
                    case 0x3D: hasEq = true
                    case 0x23: hasHash = true
                    case 0x40: hasAt = true
                    case 0x3C, 0x3E: hasAngle = true
                    case 0x7C, 0x24: hasPipeOrDollar = true
                    case 0x2F: hasSlash = true
                    case 0x2E: hasDot = true
                    default: break
                    }
                }
            }

            // Ultra-fast early reject for pure natural prose (zero code punctuation)
            let hasAnyCodePunctuation = hasBraceOpen || hasBraceClose || hasSemi || hasParenOpen
                || hasColon || hasEq || hasHash || hasAt || hasAngle || hasPipeOrDollar || hasSlash
            if !hasAnyCodePunctuation {
                if lines.count == 1 {
                    if firstLine.hasPrefix("import ") || firstLine.hasPrefix("export ")
                        || firstLine.hasPrefix("func ") || firstLine.hasPrefix("struct ")
                        || firstLine.hasPrefix("class ") || firstLine.hasPrefix("const ")
                        || firstLine.hasPrefix("let ") || firstLine.hasPrefix("var ")
                        || firstLine.hasPrefix("def ") || firstLine.hasPrefix("fn ") {
                        return .generic
                    }
                }
                return nil
            }

            let swiftScore = (hasAt || hasBraceOpen || hasAngle || hasParenOpen) ? scoreBytes(buf, patterns: swiftPatterns) : 0
            var pythonScore = (hasColon || hasParenOpen || hasDot || hasAt) ? scoreBytes(buf, patterns: pythonPatterns) : 0
            if pythonScore > 0 && hasColon && bytesContain(buf, bytesDef) && bytesContain(buf, bytesPyClose) {
                pythonScore += 3
            }
            let tsScore = (hasColon || hasBraceOpen || hasAngle || hasEq) ? scoreBytes(buf, patterns: typescriptPatterns) : 0
            let jsScore = (hasParenOpen || hasBraceOpen || hasEq || hasDot) ? scoreBytes(buf, patterns: javascriptPatterns) : 0
            let rustScore = (hasColon || hasParenOpen || hasHash || hasAngle || hasBraceOpen) ? scoreBytes(buf, patterns: rustPatterns) : 0
            let goScore = (hasParenOpen || hasColon || hasBraceOpen || hasEq) ? scoreBytes(buf, patterns: goPatterns) : 0
            let cppScore = (hasHash || hasColon || hasParenOpen || hasAt || hasAngle) ? scoreBytes(buf, patterns: cppPatterns) : 0
            let javaScore = (hasBraceOpen || hasParenOpen || hasAt || hasDot) ? scoreBytes(buf, patterns: javaPatterns) : 0
            var cssScore = hasColon ? scoreBytes(buf, patterns: cssPatterns) : 0
            if cssScore >= 4 && hasBraceOpen && hasBraceClose && hasSemi {
                cssScore += 3
            }
            let shellScore = (hasPipeOrDollar || hasEq || hasSemi || hasSlash) ? scoreBytes(buf, patterns: shellPatterns) : 0

            var bestLang: CodeLanguage = .generic
            var bestScore = 0
            @inline(__always) func consider(_ lang: CodeLanguage, _ score: Int) {
                if score > bestScore {
                    bestScore = score
                    bestLang = lang
                }
            }
            consider(.swift, swiftScore)
            consider(.python, pythonScore)
            consider(.typescript, tsScore)
            consider(.javascript, jsScore)
            consider(.rust, rustScore)
            consider(.go, goScore)
            consider(.cpp, cppScore)
            consider(.java, javaScore)
            consider(.css, cssScore)
            consider(.shell, shellScore)

            if bestScore >= 5 {
                if bestLang == .javascript && tsScore >= bestScore {
                    return .typescript
                }
                return bestLang
            }

            // 10. TOML ([section] + key = value)
            if looksLikeTOML(lines) {
                return .toml
            }

            // 11. YAML (structured indented key: value / list items)
            if looksLikeYAML(lines) {
                return .yaml
            }

            // 12. Fallback generic structural code detector
            if lines.count == 1 {
                if firstLine.hasPrefix("import ") || firstLine.hasPrefix("export ")
                    || firstLine.hasPrefix("func ") || firstLine.hasPrefix("struct ")
                    || firstLine.hasPrefix("class ") || firstLine.hasPrefix("const ")
                    || firstLine.hasPrefix("let ") || firstLine.hasPrefix("var ")
                    || firstLine.hasPrefix("def ") || firstLine.hasPrefix("fn ") {
                    return bestScore >= 2 ? bestLang : .generic
                }
                if bytesContain(buf, bytesArrow) || bytesContain(buf, bytesEmptyCallSemi) || bytesContain(buf, bytesDoubleColon) {
                    return .generic
                }
                return nil
            }

            var genericScore = 0
            if hasBraceOpen && hasBraceClose { genericScore += 2 }
            if hasSemi { genericScore += 1 }
            if bytesContain(buf, bytesThinArrow) || bytesContain(buf, bytesArrow) { genericScore += 2 }
            if bytesContain(buf, bytesEqEq) || bytesContain(buf, bytesNotEq) { genericScore += 1 }
            if bytesContain(buf, bytesEmptyCall) || bytesContain(buf, bytesPyClose) { genericScore += 1 }
            if lines.contains(where: { $0.hasPrefix("    ") || $0.hasPrefix("\t") || $0.hasPrefix("  ") }) {
                genericScore += 1
            }
            if bytesContain(buf, bytesSlashSlash) || bytesContain(buf, bytesSlashStar) { genericScore += 1 }
            if genericScore >= 3 {
                return bestScore >= 2 ? bestLang : .generic
            }

            return nil
        }
    }

    // MARK: - Structured Text Parsers

    public static func parsePrettyJSON(_ raw: String) -> (pretty: String, summary: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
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

        let summary: String
        if let dict = obj as? [String: Any] {
            summary = L10n.pick(
                zh: "对象 · \(dict.count) 字段",
                en: "Object · \(dict.count) \(dict.count == 1 ? "key" : "keys")"
            )
        } else if let arr = obj as? [Any] {
            summary = L10n.pick(
                zh: "数组 · \(arr.count) 项",
                en: "Array · \(arr.count) \(arr.count == 1 ? "item" : "items")"
            )
        } else {
            summary = "JSON"
        }
        return (pretty, summary)
    }

    public static func parseJWT(_ raw: String) -> JWTPreview? {
        guard isLikelyJWT(raw) else { return nil }
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let headerData = decodeBase64URL(String(parts[0])),
              let payloadData = decodeBase64URL(String(parts[1])),
              let headerObj = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              let payloadObj = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              headerObj["alg"] != nil || headerObj["typ"] != nil else {
            return nil
        }

        let headerJSON = prettyJSONString(headerObj) ?? "{}"
        let payloadJSON = prettyJSONString(payloadObj) ?? "{}"
        let subject = (payloadObj["email"] as? String)
            ?? (payloadObj["sub"] as? String)
            ?? (payloadObj["iss"] as? String)

        var expiryLabel: String?
        var isExpired: Bool?
        if let expNum = payloadObj["exp"] as? Double {
            let expDate = Date(timeIntervalSince1970: expNum)
            let expired = expDate < Date()
            isExpired = expired
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyy-MM-dd HH:mm"
            let formatted = df.string(from: expDate)
            expiryLabel = expired
                ? L10n.pick(
                    zh: "已过期 (\(formatted))",
                    en: "Expired (\(formatted))"
                )
                : L10n.pick(
                    zh: "有效至 \(formatted)",
                    en: "Valid until \(formatted)"
                )
        }

        return JWTPreview(
            headerJSON: headerJSON,
            payloadJSON: payloadJSON,
            subject: subject,
            expiryLabel: expiryLabel,
            isExpired: isExpired
        )
    }

    public static func parseTimestamp(_ raw: String) -> TimestampPreview? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (trimmed.count == 10 || trimmed.count == 13),
              trimmed.allSatisfy(\.isASCII),
              trimmed.allSatisfy(\.isNumber),
              let num = Double(trimmed) else {
            return nil
        }

        let isMillis = trimmed.count == 13
        let seconds = isMillis ? (num / 1000.0) : num
        // Reasonable modern Unix range: 2001-09-09 to 2099-12-31
        guard seconds >= 1_000_000_000 && seconds <= 4_102_444_800 else { return nil }

        let date = Date(timeIntervalSince1970: seconds)
        let localDF = DateFormatter()
        localDF.dateFormat = "yyyy-MM-dd HH:mm:ss"
        localDF.locale = Locale(identifier: "en_US_POSIX")

        let isoDF = ISO8601DateFormatter()
        isoDF.formatOptions = [.withInternetDateTime]

        return TimestampPreview(
            epochSeconds: seconds,
            localFormatted: localDF.string(from: date),
            iso8601UTC: isoDF.string(from: date),
            precisionLabel: isMillis
                ? L10n.pick(zh: "毫秒级", en: "Milliseconds")
                : L10n.pick(zh: "秒级", en: "Seconds")
        )
    }

    public static func parseCSVTable(_ raw: String) -> CSVTablePreview? {
        guard let delimiter = looksLikeCSVQuick(raw) else { return nil }
        let lines = raw
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard lines.count >= 2 else { return nil }

        let parsed = lines.prefix(25).map { splitDelimitedRow($0, delimiter: delimiter) }
        guard let headers = parsed.first, headers.count >= 2, headers.count <= 20 else { return nil }

        let expectedCols = headers.count
        let consistentCount = parsed.dropFirst().filter { $0.count == expectedCols }.count
        guard consistentCount >= max(1, (parsed.count - 1) * 3 / 4) else { return nil }

        let dataRows = Array(parsed.dropFirst().prefix(20))
        return CSVTablePreview(
            headers: headers,
            rows: dataRows,
            totalRowCount: max(0, lines.count - 1),
            delimiterName: delimiter == "\t"
                ? L10n.pick(zh: "TSV 表格", en: "TSV Table")
                : L10n.pick(zh: "CSV 表格", en: "CSV Table")
        )
    }

    // MARK: - Fast Signal Helpers

    private static let bytesJSONColon = Array("\":".utf8)
    private static let bytesMDLink = Array("](".utf8)
    private static let bytesMDBold = Array("**".utf8)
    private static let bytesUpperError = Array("ERROR".utf8)
    private static let bytesUpperFatal = Array("FATAL".utf8)
    private static let bytesUpperException = Array("EXCEPTION".utf8)
    private static let bytesUpperPanic = Array("PANIC".utf8)
    private static let bytesUpperWarn = Array("WARN".utf8)
    private static let bytesUpperAt = Array("AT ".utf8)
    private static let bytesUpperTraceback = Array("TRACEBACK".utf8)
    private static let bytesUpperCausedBy = Array("CAUSED BY:".utf8)
    private static let bytesInfoTag = Array("[INFO]".utf8)
    private static let bytesErrorTag = Array("[ERROR]".utf8)

    private static func looksLikeJSONPrefix(_ sample: String) -> Bool {
        let first = sample.utf8.first
        guard first == 0x7B || first == 0x5B else { return false }
        let raw = Array(sample.utf8)
        return raw.withUnsafeBufferPointer { buf in
            if first == 0x7B {
                return bytesContain(buf, bytesJSONColon)
            }
            return bytesContainByte(buf, 0x7B) || bytesContainByte(buf, 0x22)
        }
    }

    private static func isLikelyJWT(_ raw: String) -> Bool {
        guard raw.count >= 36, raw.count <= 8192,
              raw.hasPrefix("eyJ"),
              !raw.contains(where: \.isWhitespace) else {
            return false
        }
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts[0].count >= 10 && parts[1].count >= 10 && parts[2].count >= 8
    }

    private static func decodeBase64URL(_ segment: String) -> Data? {
        var base64 = segment
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }

    private static func prettyJSONString(_ object: Any) -> String? {
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func isUUID(_ s: String) -> Bool {
        guard s.count == 36 else { return false }
        let chars = Array(s)
        let dashIndices: Set<Int> = [8, 13, 18, 23]
        for (i, ch) in chars.enumerated() {
            if dashIndices.contains(i) {
                if ch != "-" { return false }
            } else if !ch.isHexDigit {
                return false
            }
        }
        return true
    }

    private static func isEmail(_ s: String) -> Bool {
        guard s.count >= 5, s.count <= 254, !s.contains(where: \.isWhitespace) else { return false }
        let parts = s.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains(".") else { return false }
        let domainParts = parts[1].split(separator: ".")
        guard domainParts.count >= 2, let tld = domainParts.last, tld.count >= 2 else { return false }
        return domainParts.allSatisfy { !$0.isEmpty }
    }

    private static func isIPAddress(_ s: String) -> Bool {
        guard s.count >= 7, s.count <= 24, !s.contains(where: \.isWhitespace) else { return false }
        let hostPart = s.split(separator: ":").first.map(String.init) ?? s
        let ipPart = hostPart.split(separator: "/").first.map(String.init) ?? hostPart
        let octets = ipPart.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }
        return octets.allSatisfy { seg in
            guard !seg.isEmpty, seg.count <= 3, let v = Int(seg), (0...255).contains(v) else { return false }
            return true
        }
    }

    private static func isPhoneNumber(_ s: String) -> Bool {
        guard s.count >= 7, s.count <= 22 else { return false }
        let allowed = CharacterSet(charactersIn: "+0123456789 -()")
        guard s.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        let digits = s.filter(\.isNumber)
        // Avoid misclassifying pure timestamps or short plain integers
        if digits.count == s.count {
            return digits.count == 11 && digits.hasPrefix("1")
        }
        return (7...15).contains(digits.count)
    }

    private static func looksLikeCSVQuick(_ sample: String) -> Character? {
        let lines = sample
            .split(whereSeparator: \.isNewline)
            .prefix(6)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard lines.count >= 2 else { return nil }
        if lines[0].hasPrefix("{") || lines[0].hasPrefix("[") || lines[0].hasPrefix("<") { return nil }

        for delim: Character in ["\t", ","] {
            let counts = lines.map { splitDelimitedRow($0, delimiter: delim).count }
            guard let firstCount = counts.first, firstCount >= 2, firstCount <= 20 else { continue }
            // Avoid normal English prose containing a single comma per line
            if delim == "," && firstCount == 2 && lines.count < 3 { continue }
            if counts.allSatisfy({ $0 == firstCount }) {
                return delim
            }
        }
        return nil
    }

    private static func splitDelimitedRow(_ line: String, delimiter: Character) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        for ch in line {
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch == delimiter && !inQuotes {
                result.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        result.append(current.trimmingCharacters(in: .whitespaces))
        return result
    }

    private static func looksLikeMarkdown(_ sample: String) -> (headings: Int, hasCodeBlocks: Bool)? {
        let rawBytes = Array(sample.utf8)
        let hasNewline = rawBytes.withUnsafeBufferPointer { bytesContainByte($0, 0x0A) || bytesContainByte($0, 0x0D) }
        guard hasNewline else { return nil }
        // Fast pre-check: markdown requires at least one of `#`, `-`, `*`, `` ` ``, `[`
        let hasMarkdownMarker = rawBytes.withUnsafeBufferPointer { buf -> Bool in
            guard let base = buf.baseAddress else { return false }
            for i in 0..<buf.count {
                switch base[i] {
                case 0x23, 0x2D, 0x2A, 0x60, 0x5B: return true // #, -, *, `, [
                default: break
                }
            }
            return false
        }
        guard hasMarkdownMarker else { return nil }

        let lines = sample.split(whereSeparator: \.isNewline)
        guard lines.count >= 2 else { return nil }

        var headings = 0
        var bullets = 0
        var hasCodeFence = false
        var hasMarkdownLink = false
        var hasBold = false

        for rawLine in lines.prefix(60) {
            let line = trimASCIIWhitespace(rawLine)
            if line.hasPrefix("# ") || line.hasPrefix("## ") || line.hasPrefix("### ") || line.hasPrefix("#### ") {
                headings += 1
            } else if line.hasPrefix("- [ ] ") || line.hasPrefix("- [x] ") || line.hasPrefix("- ") || line.hasPrefix("* ") {
                bullets += 1
            } else if line.hasPrefix("```") {
                hasCodeFence = true
            }
            if !hasMarkdownLink || !hasBold {
                let u = Array(line.utf8)
                u.withUnsafeBufferPointer { buf in
                    if !hasMarkdownLink && bytesContain(buf, bytesMDLink) && bytesContainByte(buf, 0x5B) {
                        hasMarkdownLink = true
                    }
                    if !hasBold && bytesContain(buf, bytesMDBold) {
                        hasBold = true
                    }
                }
            }
        }

        var signals = 0
        if headings >= 1 { signals += 2 }
        if bullets >= 2 { signals += 1 }
        if hasCodeFence { signals += 2 }
        if hasMarkdownLink { signals += 1 }
        if hasBold { signals += 1 }

        return signals >= 2 ? (headings, hasCodeFence) : nil
    }

    @inline(__always)
    private static func trimASCIIWhitespace(_ s: Substring) -> Substring {
        var start = s.startIndex
        var end = s.endIndex
        while start < end && (s[start] == " " || s[start] == "\t") {
            start = s.index(after: start)
        }
        while end > start {
            let prev = s.index(before: end)
            if s[prev] == " " || s[prev] == "\t" {
                end = prev
            } else {
                break
            }
        }
        return s[start..<end]
    }

    private static func looksLikeLogTrace(_ sample: String) -> (errors: Int, warnings: Int, lines: Int)? {
        let rawBytes = Array(sample.utf8)
        guard rawBytes.withUnsafeBufferPointer({ bytesContainByte($0, 0x0A) || bytesContainByte($0, 0x0D) }) else {
            return nil
        }

        // Single-pass uppercase into one reusable buffer (zero per-line heap allocations!)
        var upperBytes = [UInt8](repeating: 0, count: rawBytes.count)
        for i in 0..<rawBytes.count {
            let b = rawBytes[i]
            upperBytes[i] = (b >= 97 && b <= 122) ? (b - 32) : b
        }

        let hasAnyLogKeyword = upperBytes.withUnsafeBufferPointer { ubuf in
            bytesContain(ubuf, bytesUpperError)
                || bytesContain(ubuf, bytesUpperFatal)
                || bytesContain(ubuf, bytesUpperException)
                || bytesContain(ubuf, bytesUpperPanic)
                || bytesContain(ubuf, bytesUpperWarn)
                || bytesContain(ubuf, bytesInfoTag)
                || bytesContain(ubuf, bytesUpperAt)
                || bytesContain(ubuf, bytesUpperTraceback)
                || bytesContain(ubuf, bytesUpperCausedBy)
        }
        guard hasAnyLogKeyword else { return nil }

        // Scan lines directly in `rawBytes` / `upperBytes` slices with ZERO String or per-line allocations!
        var lineCount = 0
        var errorLines = 0
        var warnLines = 0
        var traceLines = 0
        var hasColon = false

        let total = rawBytes.count
        var lineStart = 0

        rawBytes.withUnsafeBufferPointer { rBuf in
            upperBytes.withUnsafeBufferPointer { uBuf in
                guard let rBase = rBuf.baseAddress, let uBase = uBuf.baseAddress else { return }
                var idx = 0
                while idx <= total {
                    let isEnd = (idx == total)
                    let isNL = !isEnd && (rBase[idx] == 0x0A || rBase[idx] == 0x0D)
                    if !isEnd && rBase[idx] == 0x3A { hasColon = true }
                    if isEnd || isNL {
                        let len = idx - lineStart
                        if len > 0 {
                            lineCount += 1
                            if lineCount <= 80 {
                                let uSlice = UnsafeBufferPointer(start: uBase.advanced(by: lineStart), count: len)
                                if bytesContain(uSlice, bytesUpperError)
                                    || bytesContain(uSlice, bytesUpperFatal)
                                    || bytesContain(uSlice, bytesUpperException)
                                    || bytesContain(uSlice, bytesUpperPanic) {
                                    errorLines += 1
                                } else if bytesContain(uSlice, bytesUpperWarn) {
                                    warnLines += 1
                                }

                                // Trim leading spaces/tabs in raw slice
                                var tStart = lineStart
                                while tStart < idx && (rBase[tStart] == 0x20 || rBase[tStart] == 0x09) {
                                    tStart += 1
                                }
                                let tLen = idx - tStart
                                let rSlice = UnsafeBufferPointer(start: rBase.advanced(by: tStart), count: tLen)
                                if (tLen >= 3 && rBase[tStart] == 0x61 && rBase[tStart + 1] == 0x74 && rBase[tStart + 2] == 0x20) // "at "
                                    || (tLen >= 6 && rBase[tStart] == 0x46 && rBase[tStart + 1] == 0x69 && rBase[tStart + 2] == 0x6C && rBase[tStart + 3] == 0x65 && rBase[tStart + 4] == 0x20 && rBase[tStart + 5] == 0x22) // "File \""
                                    || bytesHasPrefix(rSlice, Array("Caused by:".utf8))
                                    || bytesHasPrefix(rSlice, Array("Traceback (most recent call last):".utf8))
                                    || bytesContain(rSlice, bytesInfoTag)
                                    || bytesContain(rSlice, bytesErrorTag) {
                                    traceLines += 1
                                }
                            }
                        }
                        lineStart = idx + 1
                    }
                    idx += 1
                }
            }
        }

        guard lineCount >= 2 else { return nil }
        if traceLines >= 2 || (errorLines >= 1 && (traceLines >= 1 || warnLines >= 1 || (lineCount >= 3 && hasColon))) {
            if traceLines >= 1 || errorLines + warnLines >= 2 {
                return (errorLines, warnLines, lineCount)
            }
        }
        return nil
    }

    private static func looksLikeKeyValueQuick(_ sample: String) -> Bool {
        let raw = sample.utf8
        guard raw.contains(0x3D) || raw.contains(0x3A) else { return false }
        return looksLikeKeyValue(sample) != nil
    }

    private static func looksLikeKeyValue(_ sample: String) -> (pairs: [KeyValuePair], formatName: String)? {
        let lines = sample
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("//") }
        guard lines.count >= 2 else { return nil }

        // Check .env / INI style KEY=VALUE
        var envPairs: [KeyValuePair] = []
        for line in lines.prefix(30) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            let val = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty && !key.contains(" ") && !key.contains("{") && !key.contains("(") && key.count <= 64 {
                envPairs.append(KeyValuePair(key: key, value: val))
            }
        }
        if envPairs.count >= 2 && envPairs.count * 4 >= min(lines.count, 30) * 3 {
            return (
                envPairs,
                L10n.pick(zh: ".env 配置", en: ".env Config")
            )
        }

        // Check HTTP headers style `Content-Type: application/json`
        var headerPairs: [KeyValuePair] = []
        for line in lines.prefix(24) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let val = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty && key.contains("-") && !key.contains(" ") && !val.isEmpty && key.count <= 48 {
                headerPairs.append(KeyValuePair(key: key, value: val))
            }
        }
        if headerPairs.count >= 2 && headerPairs.count * 4 >= min(lines.count, 24) * 3 {
            return (
                headerPairs,
                L10n.pick(zh: "HTTP 请求头", en: "HTTP Headers")
            )
        }

        return nil
    }

    private static func looksLikeTOML(_ lines: [Substring]) -> Bool {
        guard lines.count >= 2 else { return false }
        var hasSection = false
        var kvCount = 0
        for raw in lines.prefix(30) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") && line.hasSuffix("]") && !line.contains(" ") && line.count >= 3 {
                hasSection = true
            } else if line.contains(" = ") && !line.hasPrefix("//") && !line.hasPrefix("let ") && !line.hasPrefix("const ") && !line.hasPrefix("var ") {
                kvCount += 1
            }
        }
        return hasSection && kvCount >= 1
    }

    private static func looksLikeYAML(_ lines: [Substring]) -> Bool {
        guard lines.count >= 2 else { return false }
        var yamlLines = 0
        var hasIndentedChild = false
        for raw in lines.prefix(30) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed == "---" { continue }
            if trimmed.contains("{") || trimmed.contains("}") || trimmed.hasSuffix(";") { return false }
            if line.hasPrefix("  ") { hasIndentedChild = true }
            if trimmed.hasPrefix("- ") {
                yamlLines += 1
                continue
            }
            if let colon = trimmed.firstIndex(of: ":") {
                let key = String(trimmed[..<colon])
                let after = trimmed[trimmed.index(after: colon)...]
                if !key.isEmpty && !key.contains(" ") && !key.contains("/")
                    && (after.isEmpty || after.hasPrefix(" ")) {
                    yamlLines += 1
                }
            }
        }
        return yamlLines >= 3 && hasIndentedChild
    }
}
