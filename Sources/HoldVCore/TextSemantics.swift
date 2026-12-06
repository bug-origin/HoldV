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
        case .generic: L10n.pick(zh: "代码", en: "Code", ja: "コード", ko: "코드", es: "Código")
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
                en: "Timestamp · \(ts.precisionLabel)",
                ja: "タイムスタンプ · \(ts.precisionLabel)",
                ko: "타임스탬프 · \(ts.precisionLabel)",
                es: "Marca temporal · \(ts.precisionLabel)"
            )
        case .logTrace(let errs, let warns, _):
            if errs > 0 {
                L10n.pick(
                    zh: "日志 · \(errs) 错误",
                    en: "Log · \(errs) \(errs == 1 ? "error" : "errors")",
                    ja: "ログ · \(errs) エラー",
                    ko: "로그 · 오류 \(errs)개",
                    es: "Registro · \(errs) \(errs == 1 ? "error" : "errores")"
                )
            } else if warns > 0 {
                L10n.pick(
                    zh: "日志 · \(warns) 警告",
                    en: "Log · \(warns) \(warns == 1 ? "warning" : "warnings")",
                    ja: "ログ · \(warns) 警告",
                    ko: "로그 · 경고 \(warns)개",
                    es: "Registro · \(warns) \(warns == 1 ? "aviso" : "avisos")"
                )
            } else {
                L10n.pick(zh: "日志堆栈", en: "Log Trace", ja: "ログトレース", ko: "로그 트레이스", es: "Traza de registro")
            }
        case .base64Text:
            "Base64"
        case .email: L10n.pick(zh: "邮箱", en: "Email", ja: "メール", ko: "이메일", es: "Correo")
        case .uuid: "UUID"
        case .ipAddress: L10n.pick(zh: "IP 地址", en: "IP Address", ja: "IP アドレス", ko: "IP 주소", es: "Dirección IP")
        case .phone: L10n.pick(zh: "电话", en: "Phone", ja: "電話", ko: "전화", es: "Teléfono")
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
                L10n.pick(zh: "Base64 图片", en: "Base64 Image", ja: "Base64 画像", ko: "Base64 이미지", es: "Imagen Base64"),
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
                    L10n.pick(zh: "时间戳", en: "Timestamp", ja: "タイムスタンプ", ko: "타임스탬프", es: "Marca temporal"),
                    ["timestamp", "时间戳", "epoch", "date"]
                )
            }
            if isUUID(sample) {
                return ("UUID", ["uuid", "guid"])
            }
            if isEmail(sample) {
                return (
                    L10n.pick(zh: "邮箱", en: "Email", ja: "メール", ko: "이메일", es: "Correo"),
                    ["email", "mail", "邮箱"]
                )
            }
            if isIPAddress(sample) {
                return ("IP", ["ip", "ipv4", "网络"])
            }
            if isPhoneNumber(sample) {
                return (
                    L10n.pick(zh: "电话", en: "Phone", ja: "電話", ko: "전화", es: "Teléfono"),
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
                L10n.pick(zh: "表格", en: "Table", ja: "表", ko: "표", es: "Tabla"),
                ["csv", "tsv", "表格", "table"]
            )
        }
        if looksLikeMarkdown(sample) != nil {
            return ("Markdown", ["markdown", "md", "文档"])
        }
        if looksLikeLogTrace(sample) != nil {
            return (
                L10n.pick(zh: "日志", en: "Log", ja: "ログ", ko: "로그", es: "Registro"),
                ["log", "error", "stack", "日志", "报错"]
            )
        }
        if looksLikeKeyValue(sample) != nil {
            return (
                L10n.pick(zh: "配置", en: "Config", ja: "設定", ko: "설정", es: "Config"),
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

    // MARK: - Code Language Detection (Bounded & Deterministic)

    public static func detectCodeLanguage(_ raw: String) -> CodeLanguage? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return nil }

        // 1. Valid JSON object or array
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) {
            if trimmed.utf8.count <= 512_000,
               let data = trimmed.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) != nil {
                return .json
            }
        }

        let sample = String(trimmed.prefix(3072))
        let lines = sample.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let firstLine = lines.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let lowerSample = sample.lowercased()

        // 2. Git diff / unified patch
        if firstLine.hasPrefix("diff --git ")
            || (sample.contains("\n--- ") && sample.contains("\n+++ ") && sample.contains("\n@@ ")) {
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
            let dockerKeywords = ["RUN ", "WORKDIR ", "COPY ", "ADD ", "CMD ", "ENTRYPOINT ", "ENV ", "EXPOSE "]
            if lines.dropFirst().contains(where: { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                return dockerKeywords.contains(where: { t.hasPrefix($0) })
            }) {
                return .dockerfile
            }
        }

        // 5. HTML & XML
        if lowerSample.hasPrefix("<!doctype html") || lowerSample.hasPrefix("<html") {
            return .html
        }
        if lowerSample.hasPrefix("<?xml") || lowerSample.hasPrefix("<svg") {
            return .xml
        }
        if sample.hasPrefix("<") && sample.contains("</") && sample.contains(">") {
            let htmlTags = ["<div", "<span", "<section", "<header", "<footer", "<main", "<script", "<style", "<a ", "<img ", "<p>", "<ul", "<li", "<form", "<input", "<button"]
            if htmlTags.contains(where: { lowerSample.contains($0) }) {
                return .html
            }
            if lines.count >= 2 || sample.contains("xmlns") {
                return .xml
            }
        }

        // 6. SQL (case-insensitive)
        let upperFirst = firstLine.uppercased()
        let sqlStarters = [
            "SELECT ", "INSERT INTO ", "UPDATE ", "DELETE FROM ", "CREATE TABLE",
            "CREATE INDEX", "ALTER TABLE", "DROP TABLE", "WITH ", "EXPLAIN "
        ]
        if sqlStarters.contains(where: { upperFirst.hasPrefix($0) }) {
            let upper = sample.uppercased()
            if upper.contains(" FROM ") || upper.contains(" VALUES") || upper.contains(" SET ")
                || upper.contains(" TABLE ") || upper.contains(" JOIN ") || upper.contains(" WHERE ")
                || upper.contains(" SELECT ") {
                return .sql
            }
        }

        // 7. Shell commands / cURL / CLI one-liners & scripts
        let cliStarters = [
            "git ", "docker ", "docker-compose ", "kubectl ", "curl ", "wget ",
            "swift ", "xcodebuild ", "xcrun ", "npm ", "pnpm ", "yarn ", "npx ", "bun ",
            "brew ", "ssh ", "scp ", "rsync ", "ffmpeg ", "gh ", "aws ", "wrangler ",
            "cargo ", "pip ", "pip3 ", "uv ", "python ", "python3 ", "node ",
            "chmod ", "chown ", "sudo ", "mkdir ", "rm -", "cp -", "mv ",
            "tar ", "unzip ", "sed ", "awk ", "jq ", "rg ", "grep ", "find ", "lsof ", "kill "
        ]
        if cliStarters.contains(where: { firstLine.hasPrefix($0) }) {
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
            && sample.contains("{") && sample.contains("}") {
            return .graphql
        }

        // 9. Language-specific feature scoring for multi-line or rich snippets
        var scores: [CodeLanguage: Int] = [:]

        // Swift
        addScore(&scores, .swift, sample, patterns: [
            ("import SwiftUI", 5), ("import AppKit", 5), ("import Foundation", 4), ("import UIKit", 5),
            ("@MainActor", 4), ("@Observable", 4), ("@State ", 3), ("@Binding ", 3), ("some View", 4),
            ("guard let ", 4), ("if let ", 3), ("func ", 2), ("struct ", 2), ("protocol ", 3),
            ("extension ", 3), ("enum ", 2), (" -> ", 2)
        ])

        // Python
        addScore(&scores, .python, sample, patterns: [
            ("def ", 3), ("async def ", 4), ("elif ", 4), ("if __name__ ==", 5),
            ("from ", 1), (" import ", 2), ("self.", 3), ("print(", 2),
            ("@dataclass", 4), ("None", 1), ("lambda ", 2), ("):", 3)
        ])
        if sample.contains("def ") && sample.contains("):") { scores[.python, default: 0] += 3 }

        // TypeScript
        addScore(&scores, .typescript, sample, patterns: [
            ("interface ", 4), ("export type ", 5), ("export interface ", 5),
            (": string", 3), (": number", 3), (": boolean", 3), (": Promise<", 4),
            ("as const", 4), ("readonly ", 3), ("Record<", 3), ("Partial<", 3),
            ("const ", 1), ("=> {", 2), ("export const ", 2), ("import {", 2)
        ])

        // JavaScript
        addScore(&scores, .javascript, sample, patterns: [
            ("function ", 3), ("const ", 2), ("let ", 1), ("export default", 4),
            ("module.exports", 5), ("require(", 3), ("console.log(", 4),
            ("document.", 3), ("window.", 2), ("=> {", 2), ("async (", 2), ("await ", 1)
        ])

        // Rust
        addScore(&scores, .rust, sample, patterns: [
            ("fn main(", 5), ("pub fn ", 5), ("let mut ", 5), ("impl ", 4),
            ("println!(", 5), ("use std::", 5), ("#[derive(", 5), ("-> Result<", 4),
            ("-> Option<", 4), ("match ", 2), ("::", 2), ("&str", 4)
        ])

        // Go
        addScore(&scores, .go, sample, patterns: [
            ("package main", 5), ("func (", 4), (":= ", 4), ("fmt.Print", 5),
            ("if err != nil", 5), ("go func(", 5), ("chan ", 3), ("defer ", 3),
            ("make(", 2), ("struct {", 3)
        ])

        // C / C++ / Objective-C
        addScore(&scores, .cpp, sample, patterns: [
            ("#include <", 5), ("#include \"", 5), ("std::", 5), ("nullptr", 4),
            ("int main(", 4), ("printf(", 3), ("@interface ", 5), ("@implementation ", 5),
            ("template <", 4), ("sizeof(", 3), ("#define ", 4)
        ])

        // Java / Kotlin
        addScore(&scores, .java, sample, patterns: [
            ("public class ", 5), ("public static void main", 6), ("System.out.println", 5),
            ("private final ", 4), ("@Override", 4), ("data class ", 5),
            ("companion object", 5), ("fun ", 3), ("val ", 2), ("implements ", 3)
        ])

        // CSS / SCSS
        addScore(&scores, .css, sample, patterns: [
            ("display:", 3), ("background:", 2), ("background-color:", 3),
            ("border-radius:", 3), ("font-size:", 3), ("padding:", 2), ("margin:", 2),
            ("@media ", 4), ("flex-direction:", 3), ("grid-template", 4), ("color: #", 3)
        ])
        if sample.contains("{") && sample.contains("}") && sample.contains(";") && (scores[.css] ?? 0) >= 4 {
            scores[.css, default: 0] += 3
        }

        // Shell scripts (multi-line with pipes / env / conditionals)
        addScore(&scores, .shell, sample, patterns: [
            ("echo ", 2), ("export ", 2), ("if [[ ", 4), ("fi\n", 3), ("done\n", 2),
            (" | grep ", 3), (" | awk ", 3), (" | jq ", 3), ("$(", 2), ("&& \\\n", 3)
        ])

        if let best = scores.max(by: { $0.value < $1.value }), best.value >= 5 {
            // Prefer TypeScript over JavaScript when TS-specific tokens exist
            if best.key == .javascript, (scores[.typescript] ?? 0) >= best.value {
                return .typescript
            }
            return best.key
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
                return bestLanguageFallback(scores)
            }
            if sample.contains("=>") || sample.contains("();") || sample.contains("::") {
                return .generic
            }
            return nil
        }

        var genericScore = 0
        if sample.contains("{") && sample.contains("}") { genericScore += 2 }
        if sample.contains(";") { genericScore += 1 }
        if sample.contains("->") || sample.contains("=>") { genericScore += 2 }
        if sample.contains("==") || sample.contains("!=") { genericScore += 1 }
        if sample.contains("()") || sample.contains("):") { genericScore += 1 }
        if lines.contains(where: { $0.hasPrefix("    ") || $0.hasPrefix("\t") || $0.hasPrefix("  ") }) {
            genericScore += 1
        }
        if sample.contains("//") || sample.contains("/*") { genericScore += 1 }
        if genericScore >= 3 {
            return bestLanguageFallback(scores)
        }

        return nil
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
                en: "Object · \(dict.count) \(dict.count == 1 ? "key" : "keys")",
                ja: "オブジェクト · \(dict.count) キー",
                ko: "객체 · \(dict.count)개 키",
                es: "Objeto · \(dict.count) \(dict.count == 1 ? "clave" : "claves")"
            )
        } else if let arr = obj as? [Any] {
            summary = L10n.pick(
                zh: "数组 · \(arr.count) 项",
                en: "Array · \(arr.count) \(arr.count == 1 ? "item" : "items")",
                ja: "配列 · \(arr.count) 項目",
                ko: "배열 · \(arr.count)개",
                es: "Arreglo · \(arr.count) \(arr.count == 1 ? "elem." : "elems.")"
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
                    en: "Expired (\(formatted))",
                    ja: "期限切れ (\(formatted))",
                    ko: "만료됨 (\(formatted))",
                    es: "Expirado (\(formatted))"
                )
                : L10n.pick(
                    zh: "有效至 \(formatted)",
                    en: "Valid until \(formatted)",
                    ja: "有効期限 \(formatted)",
                    ko: "유효 기간 \(formatted)",
                    es: "Válido hasta \(formatted)"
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
                ? L10n.pick(zh: "毫秒级", en: "Milliseconds", ja: "ミリ秒", ko: "밀리초", es: "Milisegundos")
                : L10n.pick(zh: "秒级", en: "Seconds", ja: "秒", ko: "초", es: "Segundos")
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
                ? L10n.pick(zh: "TSV 表格", en: "TSV Table", ja: "TSV 表", ko: "TSV 표", es: "Tabla TSV")
                : L10n.pick(zh: "CSV 表格", en: "CSV Table", ja: "CSV 表", ko: "CSV 표", es: "Tabla CSV")
        )
    }

    // MARK: - Fast Signal Helpers

    private static func addScore(
        _ scores: inout [CodeLanguage: Int],
        _ lang: CodeLanguage,
        _ sample: String,
        patterns: [(String, Int)]
    ) {
        var total = 0
        for (pattern, weight) in patterns where sample.contains(pattern) {
            total += weight
        }
        if total > 0 {
            scores[lang, default: 0] += total
        }
    }

    private static func bestLanguageFallback(_ scores: [CodeLanguage: Int]) -> CodeLanguage {
        if let best = scores.max(by: { $0.value < $1.value }), best.value >= 2 {
            return best.key
        }
        return .generic
    }

    private static func looksLikeJSONPrefix(_ sample: String) -> Bool {
        (sample.hasPrefix("{") && sample.contains("\":"))
            || (sample.hasPrefix("[") && (sample.contains("{") || sample.contains("\"")))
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
        let lines = sample.split(whereSeparator: \.isNewline)
        guard lines.count >= 2 else { return nil }

        var headings = 0
        var bullets = 0
        var hasCodeFence = false
        var hasMarkdownLink = false
        var hasBold = false

        for rawLine in lines.prefix(60) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("# ") || line.hasPrefix("## ") || line.hasPrefix("### ") || line.hasPrefix("#### ") {
                headings += 1
            } else if line.hasPrefix("- [ ] ") || line.hasPrefix("- [x] ") || line.hasPrefix("- ") || line.hasPrefix("* ") {
                bullets += 1
            } else if line.hasPrefix("```") {
                hasCodeFence = true
            }
            if line.contains("](") && line.contains("[") { hasMarkdownLink = true }
            if line.contains("**") { hasBold = true }
        }

        var signals = 0
        if headings >= 1 { signals += 2 }
        if bullets >= 2 { signals += 1 }
        if hasCodeFence { signals += 2 }
        if hasMarkdownLink { signals += 1 }
        if hasBold { signals += 1 }

        return signals >= 2 ? (headings, hasCodeFence) : nil
    }

    private static func looksLikeLogTrace(_ sample: String) -> (errors: Int, warnings: Int, lines: Int)? {
        let lines = sample.split(whereSeparator: \.isNewline)
        guard lines.count >= 2 else { return nil }

        var errorLines = 0
        var warnLines = 0
        var traceLines = 0

        for rawLine in lines.prefix(80) {
            let line = String(rawLine)
            let upper = line.uppercased()
            if upper.contains("ERROR") || upper.contains("FATAL") || upper.contains("EXCEPTION") || upper.contains("PANIC") {
                errorLines += 1
            } else if upper.contains("WARN") {
                warnLines += 1
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("at ") || trimmed.hasPrefix("File \"") || trimmed.hasPrefix("Caused by:")
                || trimmed.hasPrefix("Traceback (most recent call last):") || trimmed.contains("[INFO]") || trimmed.contains("[ERROR]") {
                traceLines += 1
            }
        }

        if traceLines >= 2 || (errorLines >= 1 && (traceLines >= 1 || warnLines >= 1 || lines.count >= 3 && sample.contains(":"))) {
            if traceLines >= 1 || errorLines + warnLines >= 2 {
                return (errorLines, warnLines, lines.count)
            }
        }
        return nil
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
                L10n.pick(zh: ".env 配置", en: ".env Config", ja: ".env 設定", ko: ".env 설정", es: "Config .env")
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
                L10n.pick(zh: "HTTP 请求头", en: "HTTP Headers", ja: "HTTP ヘッダー", ko: "HTTP 헤더", es: "Encabezados HTTP")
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
