import Foundation

/// Pure, zero-dependency text and URL transformations for HoldV's minimalist "Transform & Paste" actions.
public enum TextTransformer {

    public struct TransformAction: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let result: String

        public init(id: String, title: String, result: String) {
            self.id = id
            self.title = title
            self.result = result
        }
    }

    /// Unambiguous tracking query parameters safe to strip on any domain.
    private static let universalTrackingParams: Set<String> = [
        "fbclid", "gclid", "dclid", "msclkid", "yclid", "twclid",
        "spm", "spm_id_from", "vd_source", "share_source", "share_medium",
        "share_plat", "share_session_id", "share_tag", "bbid",
        "isappinstalled", "wx_header",
        "igshid", "igsh", "ref_src", "ref_url",
        "mc_cid", "mc_eid", "_hsenc", "_hsmi", "mkt_tok", "vero_id", "oly_anon_id"
    ]

    /// Generic parameter names (like `from`, `ref`, `ts`, `si`) that are only stripped on hosts
    /// known to use them strictly as tracking tags — preserving route/query params such as `from=Tokyo`.
    private static let hostScopedTrackingParams: [(hostSuffix: String, params: Set<String>)] = [
        ("bilibili.com", ["from", "ts", "seid", "buvid", "share_from"]),
        ("b23.tv", ["from", "ts", "seid", "buvid", "share_from"]),
        ("youtube.com", ["si", "feature", "pp"]),
        ("youtu.be", ["si", "feature", "pp"]),
        ("weixin.qq.com", ["from", "scene", "subscene", "chksm"]),
        ("amazon.com", ["ref", "ref_"]),
        ("amazon.co.jp", ["ref", "ref_"]),
        ("amazon.cn", ["ref", "ref_"]),
        ("amazon.co.uk", ["ref", "ref_"]),
        ("x.com", ["s", "t"]),
        ("twitter.com", ["s", "t"]),
        ("xiaohongshu.com", ["xsec_source", "share_from_user_hidden", "apptime"]),
        ("xhslink.com", ["xsec_source", "share_from_user_hidden", "apptime"]),
        ("taobao.com", ["from"]),
        ("tmall.com", ["from"]),
        ("jd.com", ["from"])
    ]

    /// Removes known tracking query parameters from a URL while preserving the exact original
    /// percent-encoding of every retained parameter (e.g. `q=C%2B%2B` remains `q=C%2B%2B`).
    /// Returns `nil` if the URL was already clean.
    public static func cleanTrackingURL(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawQuery = components.percentEncodedQuery, !rawQuery.isEmpty else {
            return nil
        }

        let host = (components.host ?? "").lowercased()
        var domainScoped = Set<String>()
        for rule in hostScopedTrackingParams {
            if host == rule.hostSuffix || host.hasSuffix(".\(rule.hostSuffix)") {
                domainScoped.formUnion(rule.params)
            }
        }

        let rawPairs = rawQuery.split(separator: "&", omittingEmptySubsequences: false)
        var keptPairs: [Substring] = []
        keptPairs.reserveCapacity(rawPairs.count)
        var removedCount = 0

        for pair in rawPairs {
            let rawName: Substring = if let eq = pair.firstIndex(of: "=") {
                pair[..<eq]
            } else {
                pair
            }
            let decodedName = (String(rawName).removingPercentEncoding ?? String(rawName)).lowercased()
            let isTracker = decodedName.hasPrefix("utm_")
                || decodedName.hasPrefix("ga_")
                || decodedName.hasPrefix("hsa_")
                || universalTrackingParams.contains(decodedName)
                || domainScoped.contains(decodedName)

            if isTracker {
                removedCount += 1
            } else {
                keptPairs.append(pair)
            }
        }

        guard removedCount > 0 else { return nil }
        let nonEmptyKept = keptPairs.filter { !$0.isEmpty }
        components.percentEncodedQuery = nonEmptyKept.isEmpty ? nil : nonEmptyKept.joined(separator: "&")
        return components.url
    }

    /// Returns context-aware, high-value transform actions tailored to the given clipboard item.
    public static func availableActions(for item: ClipboardItem) -> [TransformAction] {
        guard item.kind == .text || item.kind == .code || item.kind == .link || item.kind == .richText else {
            return []
        }

        let raw = item.plainText
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 256_000 else { return [] }

        var actions: [TransformAction] = []

        // 1. Clean URL tracking parameters (high priority for links)
        if item.kind == .link, let url = item.parsedURL, let cleaned = cleanTrackingURL(url) {
            actions.append(TransformAction(
                id: "clean_url",
                title: L10n.pick(
                    zh: "去除追踪参数并粘贴",
                    en: "Strip Tracking Params & Paste",
                    ja: "トラッキングパラメータを除去してペースト",
                    ko: "추적 매개변수 제거 후 붙여넣기",
                    es: "Quitar parámetros de rastreo y pegar"
                ),
                result: cleaned.absoluteString
            ))
        }

        // 2. JSON Pretty / Minify, or Multi-Language Code Format (SQL / HTML / XML / CSS / JS / Swift / cURL)
        if let jsonPair = jsonTransforms(trimmed) {
            if jsonPair.pretty != raw {
                actions.append(TransformAction(
                    id: "json_pretty",
                    title: L10n.pick(zh: "格式化 JSON", en: "Format JSON", ja: "JSON を整形", ko: "JSON 정렬", es: "Formatear JSON"),
                    result: jsonPair.pretty
                ))
            }
            if jsonPair.minified != raw {
                actions.append(TransformAction(
                    id: "json_minify",
                    title: L10n.pick(
                        zh: "压缩为单行 JSON",
                        en: "Minify JSON",
                        ja: "JSON を1行に圧縮",
                        ko: "JSON 한 줄로 압축",
                        es: "Minificar JSON"
                    ),
                    result: jsonPair.minified
                ))
            }
        } else if let lang = TextSemanticAnalyzer.detectCodeLanguage(trimmed),
                  lang != .json,
                  let formattedCode = CodeFormatter.format(raw, language: lang) {
            actions.append(TransformAction(
                id: "code_format",
                title: L10n.pick(
                    zh: "格式化 \(lang.displayName)",
                    en: "Format \(lang.displayName)",
                    ja: "\(lang.displayName) を整形",
                    ko: "\(lang.displayName) 정렬",
                    es: "Formatear \(lang.displayName)"
                ),
                result: formattedCode
            ))
        }

        // 3. Whitespace & Line cleanup (preserves indentation on non-blank lines!)
        if raw.contains(where: \.isNewline) {
            let noBlankLines = raw
                .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .map(String.init)
                .joined(separator: "\n")
            if noBlankLines != raw && !noBlankLines.isEmpty {
                actions.append(TransformAction(
                    id: "trim_blanks",
                    title: L10n.pick(
                        zh: "去除多余空行",
                        en: "Remove Blank Lines",
                        ja: "空行を削除",
                        ko: "빈 줄 제거",
                        es: "Eliminar líneas vacías"
                    ),
                    result: noBlankLines
                ))
            }

            let merged = trimmed
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if merged != raw && !merged.isEmpty {
                actions.append(TransformAction(
                    id: "single_line",
                    title: L10n.pick(
                        zh: "合并为单行",
                        en: "Join into Single Line",
                        ja: "1行に結合",
                        ko: "한 줄로 합치기",
                        es: "Unir en una línea"
                    ),
                    result: merged
                ))
            }
        } else if raw != trimmed {
            actions.append(TransformAction(
                id: "trim",
                title: L10n.pick(
                    zh: "去除首尾空格",
                    en: "Trim Whitespace",
                    ja: "前後の空白を削除",
                    ko: "앞뒤 공백 제거",
                    es: "Recortar espacios"
                ),
                result: trimmed
            ))
        }

        // 4. Case & Identifier transforms (for short ASCII-heavy text/code)
        if trimmed.count <= 500 && trimmed.contains(where: { $0.isASCII && $0.isLetter }) {
            let upper = trimmed.uppercased()
            let lower = trimmed.lowercased()
            if upper != trimmed {
                actions.append(TransformAction(
                    id: "upper",
                    title: L10n.pick(zh: "转为全大写", en: "UPPERCASE", ja: "大文字に変換", ko: "대문자로 변환", es: "MAYÚSCULAS"),
                    result: upper
                ))
            }
            if lower != trimmed {
                actions.append(TransformAction(
                    id: "lower",
                    title: L10n.pick(zh: "转为全小写", en: "lowercase", ja: "小文字に変換", ko: "소문자로 변환", es: "minúsculas"),
                    result: lower
                ))
            }

            if !trimmed.contains(where: \.isNewline) && trimmed.count <= 80 {
                if trimmed.contains("_") || trimmed.contains("-") || trimmed.contains(" ") {
                    let camel = toCamelCase(trimmed)
                    if camel != trimmed && !camel.isEmpty {
                        actions.append(TransformAction(
                            id: "camel",
                            title: L10n.pick(
                                zh: "转为 camelCase",
                                en: "Convert to camelCase",
                                ja: "camelCase に変換",
                                ko: "camelCase로 변환",
                                es: "Convertir a camelCase"
                            ),
                            result: camel
                        ))
                    }
                }
                let snake = toSnakeCase(trimmed)
                if snake != trimmed && snake.contains("_") {
                    actions.append(TransformAction(
                        id: "snake",
                        title: L10n.pick(
                            zh: "转为 snake_case",
                            en: "Convert to snake_case",
                            ja: "snake_case に変換",
                            ko: "snake_case로 변환",
                            es: "Convertir a snake_case"
                        ),
                        result: snake
                    ))
                }
            }
        }

        // 5. URL Decode / Encode
        if trimmed.contains("%"),
           let decoded = trimmed.removingPercentEncoding,
           decoded != trimmed {
            actions.append(TransformAction(
                id: "url_decode",
                title: L10n.pick(zh: "URL 解码", en: "URL Decode", ja: "URL デコード", ko: "URL 디코딩", es: "Decodificar URL"),
                result: decoded
            ))
        } else if !trimmed.contains(where: \.isNewline), trimmed.count <= 2048,
                  let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  encoded != trimmed {
            actions.append(TransformAction(
                id: "url_encode",
                title: L10n.pick(zh: "URL 编码", en: "URL Encode", ja: "URL エンコード", ko: "URL 인코딩", es: "Codificar URL"),
                result: encoded
            ))
        }

        // 6. Base64 Decode / Encode
        if let decodedB64 = decodeValidUTF8Base64(trimmed) {
            actions.append(TransformAction(
                id: "b64_decode",
                title: L10n.pick(zh: "Base64 解码", en: "Base64 Decode", ja: "Base64 デコード", ko: "Base64 디코딩", es: "Decodificar Base64"),
                result: decodedB64
            ))
        } else if trimmed.count <= 8192 {
            let encodedB64 = Data(trimmed.utf8).base64EncodedString()
            actions.append(TransformAction(
                id: "b64_encode",
                title: L10n.pick(zh: "Base64 编码", en: "Base64 Encode", ja: "Base64 エンコード", ko: "Base64 인코딩", es: "Codificar Base64"),
                result: encodedB64
            ))
        }

        return actions
    }

    // MARK: - Helpers

    private static func jsonTransforms(_ trimmed: String) -> (pretty: String, minified: String)? {
        guard (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let prettyData = try? JSONSerialization.data(
                  withJSONObject: obj,
                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ),
              let minData = try? JSONSerialization.data(
                  withJSONObject: obj,
                  options: [.sortedKeys, .withoutEscapingSlashes]
              ),
              let pretty = String(data: prettyData, encoding: .utf8),
              let minified = String(data: minData, encoding: .utf8) else {
            return nil
        }
        return (pretty, minified)
    }

    public static func toCamelCase(_ raw: String) -> String {
        let parts = raw
            .split(whereSeparator: { $0 == "_" || $0 == "-" || $0.isWhitespace })
            .map { String($0) }
            .filter { !$0.isEmpty }
        guard let first = parts.first else { return raw }
        let head = first.lowercased()
        let tail = parts.dropFirst().map { word -> String in
            let lower = word.lowercased()
            return lower.prefix(1).uppercased() + lower.dropFirst()
        }
        return ([head] + tail).joined()
    }

    public static func toSnakeCase(_ raw: String) -> String {
        var result = ""
        let chars = Array(raw)
        for (i, ch) in chars.enumerated() {
            if ch == "-" || ch.isWhitespace {
                if !result.isEmpty && result.last != "_" { result.append("_") }
            } else if ch.isUppercase {
                if i > 0 {
                    let prev = chars[i - 1]
                    if prev.isLowercase || prev.isNumber {
                        result.append("_")
                    }
                }
                result.append(ch.lowercased())
            } else {
                result.append(ch)
            }
        }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    }

    private static func decodeValidUTF8Base64(_ s: String) -> String? {
        guard s.count >= 8, s.count <= 16_384, s.count % 4 == 0,
              !s.contains(where: \.isWhitespace) else {
            return nil
        }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        guard s.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              let data = Data(base64Encoded: s),
              !data.isEmpty,
              let decoded = String(data: data, encoding: .utf8),
              decoded != s,
              decoded.unicodeScalars.allSatisfy({ $0.value >= 9 && ($0.value >= 32 || $0 == "\n" || $0 == "\r" || $0 == "\t") }) else {
            return nil
        }
        return decoded
    }
}
