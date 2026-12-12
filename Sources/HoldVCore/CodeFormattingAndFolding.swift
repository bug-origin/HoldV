import Foundation

// MARK: - Pure Multi-Language Code Formatter

/// Zero-dependency, string- and comment-aware formatter for code snippets previewed in HoldV.
public enum CodeFormatter {
    private static let maxFormattableChars = 256_000

    /// Returns a formatted version of `source`, or `nil` if formatting isn't applicable or makes no change.
    public static func format(_ source: String, language: CodeLanguage) -> String? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxFormattableChars else { return nil }

        let formatted: String?
        switch language {
        case .json:
            formatted = formatJSON(trimmed)
        case .xml, .html:
            formatted = formatMarkup(trimmed)
        case .css:
            formatted = formatCSS(trimmed)
        case .sql:
            formatted = formatSQL(trimmed)
        case .shell:
            formatted = formatShell(trimmed)
        case .python:
            formatted = normalizeIndentation(source, tabWidth: 4)
        case .yaml, .toml, .dockerfile:
            formatted = normalizeIndentation(source, tabWidth: 2)
        case .diff:
            formatted = nil
        case .swift, .javascript, .typescript, .go, .rust, .cpp, .java, .graphql, .generic:
            formatted = formatBraceLanguage(trimmed)
        }

        guard let result = formatted, !result.isEmpty, result != source else {
            return nil
        }
        return result
    }

    /// Minifies valid JSON into a compact single line, returning `nil` if invalid or unchanged.
    public static func minifyJSON(_ source: String) -> String? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= maxFormattableChars,
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let minData = try? JSONSerialization.data(
                  withJSONObject: obj,
                  options: [.sortedKeys, .withoutEscapingSlashes]
              ),
              let minified = String(data: minData, encoding: .utf8),
              minified != source else {
            return nil
        }
        return minified
    }

    // MARK: - JSON

    private static func formatJSON(_ trimmed: String) -> String? {
        guard (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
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

    // MARK: - XML / HTML / SVG

    private static let htmlVoidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "param", "source", "track", "wbr"
    ]

    private static func formatMarkup(_ source: String) -> String? {
        guard source.contains("<"), source.contains(">") else { return nil }
        let tokens = tokenizeMarkup(source)
        guard tokens.count >= 2 else { return nil }

        var lines: [String] = []
        var indent = 0
        var i = 0

        while i < tokens.count {
            let tok = tokens[i]
            if tok.hasPrefix("<!--") || tok.hasPrefix("<!") || tok.hasPrefix("<?") {
                lines.append(String(repeating: "  ", count: indent) + tok)
                i += 1
                continue
            }

            if tok.hasPrefix("</") {
                indent = max(0, indent - 1)
                lines.append(String(repeating: "  ", count: indent) + tok)
                i += 1
                continue
            }

            if tok.hasPrefix("<") {
                let tagName = extractTagName(tok)
                let isSelfClosing = tok.hasSuffix("/>") || htmlVoidTags.contains(tagName)

                // Keep compact inline leaf elements (<title>Hello</title>) on one line
                if !isSelfClosing,
                   i + 2 < tokens.count,
                   !tokens[i + 1].hasPrefix("<"),
                   tokens[i + 2].hasPrefix("</"),
                   extractTagName(tokens[i + 2]) == tagName,
                   tokens[i + 1].count <= 60,
                   !tokens[i + 1].contains("\n") {
                    lines.append(String(repeating: "  ", count: indent) + tok + tokens[i + 1] + tokens[i + 2])
                    i += 3
                    continue
                }

                // Keep empty pair <div class="x"></div> on one line
                if !isSelfClosing,
                   i + 1 < tokens.count,
                   tokens[i + 1].hasPrefix("</"),
                   extractTagName(tokens[i + 1]) == tagName {
                    lines.append(String(repeating: "  ", count: indent) + tok + tokens[i + 1])
                    i += 2
                    continue
                }

                lines.append(String(repeating: "  ", count: indent) + tok)
                if !isSelfClosing {
                    indent += 1
                }
                i += 1
                continue
            }

            // Text node
            lines.append(String(repeating: "  ", count: indent) + tok)
            i += 1
        }

        return lines.joined(separator: "\n")
    }

    private static func tokenizeMarkup(_ source: String) -> [String] {
        var tokens: [String] = []
        let chars = Array(source)
        let n = chars.count
        var i = 0

        while i < n {
            if chars[i] == "<" {
                let start = i
                // Comment <!-- ... -->
                if i + 3 < n && chars[i + 1] == "!" && chars[i + 2] == "-" && chars[i + 3] == "-" {
                    i += 4
                    while i + 2 < n && !(chars[i] == "-" && chars[i + 1] == "-" && chars[i + 2] == ">") {
                        i += 1
                    }
                    i = min(n, i + 3)
                } else {
                    var quote: Character? = nil
                    i += 1
                    while i < n {
                        let c = chars[i]
                        if let q = quote {
                            if c == q { quote = nil }
                        } else if c == "\"" || c == "'" {
                            quote = c
                        } else if c == ">" {
                            i += 1
                            break
                        }
                        i += 1
                    }
                }
                let raw = String(chars[start..<i]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty { tokens.append(raw) }
            } else {
                let start = i
                while i < n && chars[i] != "<" {
                    i += 1
                }
                let text = String(chars[start..<i]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { tokens.append(text) }
            }
        }
        return tokens
    }

    private static func extractTagName(_ tag: String) -> String {
        var idx = tag.startIndex
        guard idx < tag.endIndex, tag[idx] == "<" else { return "" }
        idx = tag.index(after: idx)
        if idx < tag.endIndex, tag[idx] == "/" {
            idx = tag.index(after: idx)
        }
        let start = idx
        while idx < tag.endIndex {
            let c = tag[idx]
            if c.isWhitespace || c == ">" || c == "/" { break }
            idx = tag.index(after: idx)
        }
        return tag[start..<idx].lowercased()
    }

    // MARK: - CSS / SCSS

    private static func formatCSS(_ source: String) -> String? {
        guard source.contains("{") && source.contains("}") else { return nil }
        let chars = Array(source)
        let n = chars.count
        var out = ""
        out.reserveCapacity(n + n / 4)
        var indent = 0
        var i = 0
        var inString: Character? = nil

        func appendNewline() {
            while out.last == " " || out.last == "\t" { out.removeLast() }
            if out.last != "\n" && !out.isEmpty {
                out.append("\n")
            }
            out.append(String(repeating: "  ", count: indent))
        }

        while i < n {
            let c = chars[i]

            if let q = inString {
                out.append(c)
                if c == "\\" && i + 1 < n {
                    i += 1
                    out.append(chars[i])
                } else if c == q {
                    inString = nil
                }
                i += 1
                continue
            }

            // Block comment /* ... */
            if c == "/" && i + 1 < n && chars[i + 1] == "*" {
                if !out.isEmpty && out.last != "\n" && out.last != " " { appendNewline() }
                while i < n {
                    out.append(chars[i])
                    if chars[i] == "*" && i + 1 < n && chars[i + 1] == "/" {
                        i += 1
                        out.append(chars[i])
                        i += 1
                        break
                    }
                    i += 1
                }
                appendNewline()
                continue
            }

            if c == "\"" || c == "'" {
                inString = c
                out.append(c)
                i += 1
                continue
            }

            if c == "{" {
                while out.last == " " || out.last == "\t" { out.removeLast() }
                if !out.isEmpty && out.last != "\n" { out.append(" ") }
                out.append("{")
                indent += 1
                appendNewline()
                i += 1
                while i < n && (chars[i] == " " || chars[i] == "\t" || chars[i] == "\n" || chars[i] == "\r") { i += 1 }
                continue
            }

            if c == "}" {
                indent = max(0, indent - 1)
                appendNewline()
                out.append("}")
                i += 1
                while i < n && (chars[i] == " " || chars[i] == "\t" || chars[i] == "\n" || chars[i] == "\r") { i += 1 }
                if i < n {
                    out.append("\n")
                    if indent == 0 && chars[i] != "}" {
                        out.append("\n")
                    }
                    out.append(String(repeating: "  ", count: indent))
                }
                continue
            }

            if c == ";" {
                while out.last == " " || out.last == "\t" { out.removeLast() }
                out.append(";")
                i += 1
                while i < n && (chars[i] == " " || chars[i] == "\t" || chars[i] == "\n" || chars[i] == "\r") { i += 1 }
                if i < n && chars[i] != "}" {
                    appendNewline()
                }
                continue
            }

            if c == "\n" || c == "\r" || c == "\t" || c == " " {
                if out.last != " " && out.last != "\n" && !out.isEmpty {
                    out.append(" ")
                }
                i += 1
                continue
            }

            // Space after property colon inside declaration block (not pseudo-selectors outside or double-colon)
            if c == ":" && indent > 0 && (i + 1 < n && chars[i + 1] != ":") && (i > 0 && chars[i - 1] != ":") {
                out.append(":")
                if i + 1 < n && chars[i + 1] != " " {
                    out.append(" ")
                }
                i += 1
                continue
            }

            out.append(c)
            i += 1
        }

        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - SQL

    private static let sqlTopClauses: [String] = [
        "SELECT", "FROM", "WHERE", "GROUP BY", "ORDER BY", "HAVING",
        "LEFT OUTER JOIN", "RIGHT OUTER JOIN", "FULL OUTER JOIN",
        "INNER JOIN", "LEFT JOIN", "RIGHT JOIN", "FULL JOIN", "CROSS JOIN", "JOIN",
        "UNION ALL", "UNION", "INSERT INTO", "VALUES", "UPDATE", "SET",
        "DELETE FROM", "LIMIT", "OFFSET", "RETURNING", "WITH"
    ]

    private static let sqlSubClauses: [String] = ["AND", "OR", "ON"]

    private static func formatSQL(_ source: String) -> String? {
        // Tokenize preserving strings, comments, identifiers, punctuation
        var tokens: [String] = []
        let chars = Array(source)
        let n = chars.count
        var i = 0

        while i < n {
            let c = chars[i]
            if c.isWhitespace {
                i += 1
                continue
            }
            if c == "'" || c == "\"" || c == "`" {
                let q = c
                let start = i
                i += 1
                while i < n {
                    if chars[i] == "\\" && i + 1 < n {
                        i += 2
                        continue
                    }
                    if chars[i] == q {
                        if i + 1 < n && chars[i + 1] == q {
                            i += 2
                            continue
                        }
                        i += 1
                        break
                    }
                    i += 1
                }
                tokens.append(String(chars[start..<i]))
                continue
            }
            if c == "-" && i + 1 < n && chars[i + 1] == "-" {
                let start = i
                while i < n && chars[i] != "\n" { i += 1 }
                tokens.append(String(chars[start..<i]))
                continue
            }
            if c == "/" && i + 1 < n && chars[i + 1] == "*" {
                let start = i
                i += 2
                while i + 1 < n && !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                i = min(n, i + 2)
                tokens.append(String(chars[start..<i]))
                continue
            }
            if c == "," || c == "(" || c == ")" || c == ";" {
                tokens.append(String(c))
                i += 1
                continue
            }
            let start = i
            while i < n && !chars[i].isWhitespace && ![",", "(", ")", ";", "'", "\"", "`"].contains(chars[i]) {
                i += 1
            }
            tokens.append(String(chars[start..<i]))
        }

        guard tokens.count >= 3 else { return nil }

        var out = ""
        var parenDepth = 0
        var inSelectList = false
        var idx = 0

        func matchPhrase(_ phrases: [String], at index: Int) -> (phrase: String, count: Int)? {
            for phrase in phrases {
                let words = phrase.split(separator: " ")
                guard index + words.count <= tokens.count else { continue }
                var matched = true
                for (offset, w) in words.enumerated() {
                    if tokens[index + offset].uppercased() != w {
                        matched = false
                        break
                    }
                }
                if matched {
                    return (phrase, words.count)
                }
            }
            return nil
        }

        while idx < tokens.count {
            let tok = tokens[idx]

            if parenDepth == 0, let top = matchPhrase(sqlTopClauses, at: idx) {
                if !out.isEmpty {
                    out.append("\n")
                }
                out.append(top.phrase)
                inSelectList = (top.phrase == "SELECT" || top.phrase == "SET")
                idx += top.count
                continue
            }

            if parenDepth == 0, let sub = matchPhrase(sqlSubClauses, at: idx) {
                if !out.isEmpty {
                    out.append("\n  ")
                }
                out.append(sub.phrase)
                idx += sub.count
                continue
            }

            if tok == "(" {
                if let last = out.last, last != " ", last != "\n", last != "(" {
                    out.append(" ")
                }
                out.append("(")
                parenDepth += 1
            } else if tok == ")" {
                parenDepth = max(0, parenDepth - 1)
                out.append(")")
            } else if tok == "," {
                out.append(",")
                if parenDepth == 0 && inSelectList {
                    out.append("\n  ")
                } else {
                    out.append(" ")
                }
            } else if tok == ";" {
                out.append(";")
                if idx + 1 < tokens.count {
                    out.append("\n\n")
                }
                inSelectList = false
            } else {
                if let last = out.last, last != " ", last != "\n", last != "(" {
                    out.append(" ")
                }
                out.append(tok)
            }

            idx += 1
        }

        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Shell / cURL

    private static func formatShell(_ source: String) -> String? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains("\n") else {
            return normalizeIndentation(source, tabWidth: 2)
        }

        // Format long one-line curl commands onto clean multi-line backslash flags
        if trimmed.lowercased().hasPrefix("curl ") && trimmed.count > 64 {
            let args = splitShellArgs(trimmed)
            guard args.count >= 4 else { return nil }
            let flagSet: Set<String> = [
                "-X", "--request", "-H", "--header", "-d", "--data", "--data-raw",
                "--data-binary", "--data-urlencode", "-F", "--form", "-u", "--user",
                "-b", "--cookie", "-A", "--user-agent", "-o", "--output", "--json"
            ]
            var lines: [String] = []
            var current = args[0]
            var i = 1
            while i < args.count {
                let arg = args[i]
                if flagSet.contains(arg) {
                    lines.append(current)
                    if i + 1 < args.count {
                        current = "  \(arg) \(args[i + 1])"
                        i += 2
                    } else {
                        current = "  \(arg)"
                        i += 1
                    }
                } else if arg == "|" {
                    lines.append(current)
                    current = "| "
                    i += 1
                } else {
                    current += current.hasSuffix(" ") ? arg : " \(arg)"
                    i += 1
                }
            }
            if !current.isEmpty { lines.append(current) }
            if lines.count >= 2 {
                var result = ""
                for (idx, line) in lines.enumerated() {
                    if idx + 1 < lines.count {
                        result += "\(line) \\\n"
                    } else {
                        result += line
                    }
                }
                return result
            }
        }

        // Break long single-line pipe chains (> 72 chars)
        if trimmed.count > 72 && trimmed.contains(" | ") {
            let stages = splitUnquotedPipes(trimmed)
            if stages.count >= 2 {
                return stages.enumerated().map { idx, part in
                    idx == 0 ? part : "  | \(part)"
                }.joined(separator: " \\\n")
            }
        }

        return nil
    }

    private static func splitShellArgs(_ cmd: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character? = nil
        let chars = Array(cmd)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                current.append(c)
                if c == "\\" && q != "'" && i + 1 < chars.count {
                    i += 1
                    current.append(chars[i])
                } else if c == q {
                    quote = nil
                }
            } else if c == "\"" || c == "'" {
                quote = c
                current.append(c)
            } else if c.isWhitespace {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
            } else {
                current.append(c)
            }
            i += 1
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static func splitUnquotedPipes(_ cmd: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var quote: Character? = nil
        let chars = Array(cmd)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                current.append(c)
                if c == "\\" && q != "'" && i + 1 < chars.count {
                    i += 1
                    current.append(chars[i])
                } else if c == q {
                    quote = nil
                }
            } else if c == "\"" || c == "'" {
                quote = c
                current.append(c)
            } else if c == "|" && (i + 1 >= chars.count || chars[i + 1] != "|") && (i == 0 || chars[i - 1] != "|") {
                let part = current.trimmingCharacters(in: .whitespaces)
                if !part.isEmpty { parts.append(part) }
                current = ""
            } else {
                current.append(c)
            }
            i += 1
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { parts.append(tail) }
        return parts
    }

    // MARK: - Indentation-Significant Languages (Python, YAML, TOML)

    private static func normalizeIndentation(_ source: String, tabWidth: Int) -> String? {
        let tabSpaces = String(repeating: " ", count: tabWidth)
        let rawLines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line -> String in
            var s = line.contains("\t")
                ? String(line).replacingOccurrences(of: "\t", with: tabSpaces)
                : String(line)
            while let last = s.last, last.isWhitespace {
                s.removeLast()
            }
            return s
        }
        let nonEmptyIndents = rawLines.compactMap { line -> Int? in
            guard !line.isEmpty else { return nil }
            return line.prefix(while: { $0 == " " }).count
        }
        let minIndent = nonEmptyIndents.min() ?? 0
        let normalized = rawLines.map { line -> String in
            guard !line.isEmpty, minIndent > 0 else { return line }
            return String(line.dropFirst(min(minIndent, line.count)))
        }.joined(separator: "\n").trimmingCharacters(in: .newlines)
        return normalized.isEmpty ? nil : normalized
    }

    // MARK: - Brace-Based Languages (Swift, JS, TS, Go, Rust, C/C++, Java, GraphQL)

    private static func formatBraceLanguage(_ source: String) -> String? {
        let chars = Array(source)
        let n = chars.count
        let isLikelyMinified = !source.contains("\n") && (source.contains("{") || source.contains(";"))

        // If already multi-line and no braces to expand, perform clean brace-aware re-indentation
        if !isLikelyMinified {
            return reindentBraceMultiline(source)
        }

        // Expand minified single-line brace/semicolon code cleanly while protecting strings, comments, and (...)
        var out = ""
        out.reserveCapacity(n + n / 3)
        var indent = 0
        var parenDepth = 0
        var i = 0
        var quote: Character? = nil

        func nextNonSpace(after index: Int) -> Character? {
            var j = index + 1
            while j < n && chars[j].isWhitespace { j += 1 }
            return j < n ? chars[j] : nil
        }

        func emitNewline() {
            while out.last == " " || out.last == "\t" { out.removeLast() }
            if !out.isEmpty && out.last != "\n" {
                out.append("\n")
            }
            out.append(String(repeating: "  ", count: indent))
        }

        while i < n {
            let c = chars[i]

            if let q = quote {
                out.append(c)
                if c == "\\" && i + 1 < n {
                    i += 1
                    out.append(chars[i])
                } else if c == q {
                    quote = nil
                }
                i += 1
                continue
            }

            // Block comment /* ... */
            if c == "/" && i + 1 < n && chars[i + 1] == "*" {
                while i < n {
                    out.append(chars[i])
                    if chars[i] == "*" && i + 1 < n && chars[i + 1] == "/" {
                        i += 1
                        out.append(chars[i])
                        i += 1
                        break
                    }
                    i += 1
                }
                continue
            }

            if c == "\"" || c == "'" || c == "`" {
                quote = c
                out.append(c)
                i += 1
                continue
            }

            if c == "(" {
                parenDepth += 1
                out.append(c)
                i += 1
                continue
            }
            if c == ")" {
                parenDepth = max(0, parenDepth - 1)
                out.append(c)
                i += 1
                continue
            }

            if c == "{" {
                if nextNonSpace(after: i) == "}" {
                    if let last = out.last, !last.isWhitespace, last != "(", last != "[" {
                        out.append(" ")
                    }
                    out.append("{}")
                    i += 1
                    while i < n && chars[i] != "}" { i += 1 }
                    i += 1
                    continue
                }
                if let last = out.last, !last.isWhitespace, last != "(", last != "[" {
                    out.append(" ")
                }
                out.append("{")
                indent += 1
                emitNewline()
                i += 1
                while i < n && chars[i].isWhitespace { i += 1 }
                continue
            }

            if c == "}" {
                indent = max(0, indent - 1)
                emitNewline()
                out.append("}")
                i += 1
                while i < n && chars[i].isWhitespace { i += 1 }
                if i < n && ![";", ",", ")", "]", "}"].contains(chars[i]) {
                    emitNewline()
                }
                continue
            }

            if c == ";" && parenDepth == 0 {
                out.append(";")
                i += 1
                while i < n && chars[i].isWhitespace { i += 1 }
                if i < n && chars[i] != "}" {
                    emitNewline()
                }
                continue
            }

            if c.isWhitespace {
                if out.last != " " && out.last != "\n" && !out.isEmpty {
                    out.append(" ")
                }
                i += 1
                continue
            }

            out.append(c)
            i += 1
        }

        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func reindentBraceMultiline(_ source: String) -> String? {
        let rawLines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var result: [String] = []
        result.reserveCapacity(rawLines.count)

        var indent = 0
        var inBlockComment = false
        var consecutiveBlanks = 0

        for rawLine in rawLines {
            let trimmed = String(rawLine).trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                consecutiveBlanks += 1
                if consecutiveBlanks <= 1 && !result.isEmpty {
                    result.append("")
                }
                continue
            }
            consecutiveBlanks = 0

            let (leadingClose, netDelta, stillInComment) = braceDelta(forLine: trimmed, inBlockComment: inBlockComment)
            inBlockComment = stillInComment

            let lineIndent = max(0, indent - leadingClose)
            result.append(String(repeating: "  ", count: lineIndent) + trimmed)
            indent = max(0, indent + netDelta)
        }

        while result.last?.isEmpty == true { result.removeLast() }
        return result.joined(separator: "\n")
    }

    private static func braceDelta(
        forLine line: String,
        inBlockComment: Bool
    ) -> (leadingClose: Int, netDelta: Int, inBlockComment: Bool) {
        let chars = Array(line)
        let n = chars.count
        var i = 0
        var blockComment = inBlockComment
        var quote: Character? = nil
        var leadingClose = 0
        var sawCodeToken = false
        var delta = 0

        while i < n {
            let c = chars[i]
            if blockComment {
                if c == "*" && i + 1 < n && chars[i + 1] == "/" {
                    blockComment = false
                    i += 2
                } else {
                    i += 1
                }
                continue
            }

            if let q = quote {
                if c == "\\" && i + 1 < n {
                    i += 2
                    continue
                }
                if c == q { quote = nil }
                i += 1
                continue
            }

            if c == "/" && i + 1 < n && chars[i + 1] == "/" {
                break
            }
            if c == "/" && i + 1 < n && chars[i + 1] == "*" {
                blockComment = true
                i += 2
                continue
            }
            if c == "\"" || c == "'" || c == "`" {
                sawCodeToken = true
                quote = c
                i += 1
                continue
            }

            if c == "}" || c == "]" || c == ")" {
                if !sawCodeToken {
                    leadingClose += 1
                }
                delta -= 1
            } else if c == "{" || c == "[" || c == "(" {
                sawCodeToken = true
                delta += 1
            } else if !c.isWhitespace {
                sawCodeToken = true
            }
            i += 1
        }

        return (leadingClose, delta, blockComment)
    }
}

// MARK: - Interactive Code Fold Analyzer

public struct CodeFoldRegion: Equatable, Hashable, Sendable {
    public enum Kind: Equatable, Hashable, Sendable {
        case braces
        case brackets
        case tag
        case indent
    }

    public let startLine: Int
    public let endLine: Int
    public let kind: Kind
    public let summary: String

    public init(startLine: Int, endLine: Int, kind: Kind, summary: String) {
        self.startLine = startLine
        self.endLine = endLine
        self.kind = kind
        self.summary = summary
    }

    public var hiddenLineCount: Int {
        max(0, endLine - startLine)
    }
}

/// Fast O(n) foldable block detector for JSON, brace languages, HTML/XML/SVG, and indented languages.
public enum CodeFoldAnalyzer {
    private static let maxAnalyzedLines = 600

    public static func analyzeRegions(in source: String, language: CodeLanguage) -> [CodeFoldRegion] {
        // Bounded prefix line extraction: stops after `maxAnalyzedLines` instead of splitting 100k-line files.
        var lines: [String] = []
        lines.reserveCapacity(min(256, maxAnalyzedLines))
        var idx = source.startIndex
        let end = source.endIndex
        while idx < end && lines.count < maxAnalyzedLines {
            var lineEnd = idx
            while lineEnd < end && !source[lineEnd].isNewline {
                lineEnd = source.index(after: lineEnd)
            }
            lines.append(String(source[idx..<lineEnd]))
            if lineEnd < end {
                if source[lineEnd] == "\r" {
                    lineEnd = source.index(after: lineEnd)
                    if lineEnd < end && source[lineEnd] == "\n" {
                        lineEnd = source.index(after: lineEnd)
                    }
                } else {
                    lineEnd = source.index(after: lineEnd)
                }
            }
            idx = lineEnd
        }
        guard lines.count >= 3 else { return [] }

        switch language {
        case .html, .xml:
            let tagRegions = detectMarkupRegions(lines: lines)
            return tagRegions.isEmpty ? detectBraceRegions(lines: lines, isJSON: false) : tagRegions
        case .python, .yaml:
            let indentRegions = detectIndentRegions(lines: lines)
            return indentRegions.isEmpty ? detectBraceRegions(lines: lines, isJSON: false) : indentRegions
        case .json:
            return detectBraceRegions(lines: lines, isJSON: true)
        default:
            let braceRegions = detectBraceRegions(lines: lines, isJSON: false)
            if !braceRegions.isEmpty {
                return braceRegions
            }
            return detectIndentRegions(lines: lines)
        }
    }

    /// Computes the ordered list of visible 0-based line indices given the currently folded start lines.
    public static func visibleLines(
        totalLines: Int,
        regionsByStartLine: [Int: CodeFoldRegion],
        foldedStartLines: Set<Int>
    ) -> [Int] {
        guard totalLines > 0 else { return [] }
        var result: [Int] = []
        result.reserveCapacity(totalLines)
        var line = 0
        while line < totalLines {
            result.append(line)
            if foldedStartLines.contains(line), let region = regionsByStartLine[line] {
                line = max(line + 1, region.endLine + 1)
            } else {
                line += 1
            }
        }
        return result
    }

    // MARK: - Brace / Bracket Regions

    private static func detectBraceRegions(lines: [String], isJSON: Bool) -> [CodeFoldRegion] {
        struct OpenEntry {
            let line: Int
            let openChar: Character
            let closeChar: Character
        }

        var stack: [OpenEntry] = []
        var byStart: [Int: CodeFoldRegion] = [:]
        var inBlockComment = false

        for (lineIdx, line) in lines.enumerated() {
            let chars = Array(line)
            let n = chars.count
            var i = 0
            var quote: Character? = nil

            while i < n {
                let c = chars[i]
                if inBlockComment {
                    if c == "*" && i + 1 < n && chars[i + 1] == "/" {
                        inBlockComment = false
                        i += 2
                    } else {
                        i += 1
                    }
                    continue
                }
                if let q = quote {
                    if c == "\\" && i + 1 < n {
                        i += 2
                        continue
                    }
                    if c == q { quote = nil }
                    i += 1
                    continue
                }
                if !isJSON && c == "/" && i + 1 < n && chars[i + 1] == "/" {
                    break
                }
                if !isJSON && c == "/" && i + 1 < n && chars[i + 1] == "*" {
                    inBlockComment = true
                    i += 2
                    continue
                }
                if c == "\"" || (!isJSON && (c == "'" || c == "`")) {
                    quote = c
                    i += 1
                    continue
                }

                if c == "{" {
                    stack.append(OpenEntry(line: lineIdx, openChar: "{", closeChar: "}"))
                } else if c == "[" {
                    stack.append(OpenEntry(line: lineIdx, openChar: "[", closeChar: "]"))
                } else if c == "}" || c == "]" {
                    if let matchIdx = stack.lastIndex(where: { $0.closeChar == c }) {
                        let opened = stack.remove(at: matchIdx)
                        if lineIdx >= opened.line + 2 {
                            let kind: CodeFoldRegion.Kind = (opened.openChar == "{") ? .braces : .brackets
                            let count = lineIdx - opened.line
                            let summary: String
                            if opened.openChar == "{" {
                                summary = "{\u{2026} \(L10n.lineCount(count))}"
                            } else {
                                summary = "[\u{2026} \(L10n.lineCount(count))]"
                            }
                            let region = CodeFoldRegion(
                                startLine: opened.line,
                                endLine: lineIdx,
                                kind: kind,
                                summary: summary
                            )
                            // Prefer the outermost block when multiple open on the same line
                            if let existing = byStart[opened.line] {
                                if region.endLine > existing.endLine {
                                    byStart[opened.line] = region
                                }
                            } else {
                                byStart[opened.line] = region
                            }
                        }
                    }
                }
                i += 1
            }
        }

        return byStart.values.sorted { $0.startLine < $1.startLine }
    }

    // MARK: - Markup Tag Regions (HTML / XML / SVG)

    private static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "param", "source", "track", "wbr"
    ]

    private static func detectMarkupRegions(lines: [String]) -> [CodeFoldRegion] {
        var stack: [(tag: String, line: Int)] = []
        var byStart: [Int: CodeFoldRegion] = [:]

        for (lineIdx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.contains("<") else { continue }

            // Scan tags on this line
            let chars = Array(trimmed)
            let n = chars.count
            var i = 0
            while i < n {
                guard chars[i] == "<" else {
                    i += 1
                    continue
                }
                let start = i
                var quote: Character? = nil
                i += 1
                while i < n {
                    let c = chars[i]
                    if let q = quote {
                        if c == q { quote = nil }
                    } else if c == "\"" || c == "'" {
                        quote = c
                    } else if c == ">" {
                        i += 1
                        break
                    }
                    i += 1
                }
                let tagToken = String(chars[start..<i])
                if tagToken.hasPrefix("<!--") || tagToken.hasPrefix("<!") || tagToken.hasPrefix("<?") {
                    continue
                }
                if tagToken.hasPrefix("</") {
                    let name = tagName(tagToken)
                    if let matchIdx = stack.lastIndex(where: { $0.tag == name }) {
                        let opened = stack.remove(at: matchIdx)
                        if lineIdx >= opened.line + 2 {
                            let count = lineIdx - opened.line
                            let region = CodeFoldRegion(
                                startLine: opened.line,
                                endLine: lineIdx,
                                kind: .tag,
                                summary: "… \(L10n.lineCount(count))"
                            )
                            if byStart[opened.line] == nil {
                                byStart[opened.line] = region
                            }
                        }
                    }
                } else if !tagToken.hasSuffix("/>") {
                    let name = tagName(tagToken)
                    if !name.isEmpty && !voidTags.contains(name) {
                        stack.append((name, lineIdx))
                    }
                }
            }
        }

        return byStart.values.sorted { $0.startLine < $1.startLine }
    }

    private static func tagName(_ token: String) -> String {
        var idx = token.startIndex
        guard idx < token.endIndex, token[idx] == "<" else { return "" }
        idx = token.index(after: idx)
        if idx < token.endIndex, token[idx] == "/" {
            idx = token.index(after: idx)
        }
        let start = idx
        while idx < token.endIndex {
            let c = token[idx]
            if c.isWhitespace || c == ">" || c == "/" { break }
            idx = token.index(after: idx)
        }
        return token[start..<idx].lowercased()
    }

    // MARK: - Indentation Regions (Python, YAML, etc.)

    private static func detectIndentRegions(lines: [String]) -> [CodeFoldRegion] {
        func indentWidth(_ line: String) -> Int? {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
            var w = 0
            for c in line {
                if c == " " { w += 1 }
                else if c == "\t" { w += 4 }
                else { break }
            }
            return w
        }

        let indents = lines.map(indentWidth)
        var regions: [CodeFoldRegion] = []

        for i in 0..<lines.count {
            guard let baseIndent = indents[i] else { continue }

            // Find next non-blank line
            var next = i + 1
            while next < lines.count && indents[next] == nil { next += 1 }
            guard next < lines.count, let childIndent = indents[next], childIndent > baseIndent else {
                continue
            }

            var lastBodyLine = next
            var j = next + 1
            while j < lines.count {
                if let w = indents[j] {
                    if w > baseIndent {
                        lastBodyLine = j
                    } else {
                        break
                    }
                }
                j += 1
            }

            if lastBodyLine >= i + 2 {
                let count = lastBodyLine - i
                regions.append(CodeFoldRegion(
                    startLine: i,
                    endLine: lastBodyLine,
                    kind: .indent,
                    summary: "… \(L10n.lineCount(count))"
                ))
            }
        }

        return regions
    }
}

// MARK: - Base64 Image, SVG & Base64 Text Inspector

public enum InlineImageSourceKind: Equatable, Sendable {
    case dataURI
    case rawBase64
    case inlineSVG
}

public struct DetectedInlineImage: Equatable, Sendable {
    public let kind: InlineImageSourceKind
    public let formatName: String
    public let fileExtension: String
    public let data: Data
    public let isSVG: Bool

    public init(
        kind: InlineImageSourceKind,
        formatName: String,
        fileExtension: String,
        data: Data,
        isSVG: Bool
    ) {
        self.kind = kind
        self.formatName = formatName
        self.fileExtension = fileExtension
        self.data = data
        self.isSVG = isSVG
    }
}

/// Pure, strict detector for Data-URI images, raw Base64 images (PNG/JPEG/GIF/WebP/BMP/ICO/TIFF/SVG),
/// inline SVG markup, and Base64-encoded UTF-8 text.
public enum Base64Inspector {
    private static let maxRawBase64Chars = 12_000_000
    private static let maxSVGChars = 512_000

    public static func detectInlineImage(in raw: String) -> DetectedInlineImage? {
        // O(1) leading-whitespace UTF-8 pre-check before copying or lowercasing multi-MB strings!
        let utf8 = raw.utf8
        var start = utf8.startIndex
        while start < utf8.endIndex {
            let b = utf8[start]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                start = utf8.index(after: start)
            } else {
                break
            }
        }
        guard start < utf8.endIndex else { return nil }
        let firstByte = utf8[start]
        // Quick byte rejection: Data-URI starts with d/D, SVG with <, raw Base64 image prefixes start with i, /, _, R, U, A, S, T, P
        let plausibleStart: Bool = switch firstByte {
        case 0x64, 0x44, // d / D ("data:image/")
             0x3C,       // '<' ("<svg" / "<?xml")
             0x69, 0x2F, 0x5F, 0x52, 0x55, 0x41, 0x53, 0x54, 0x50: // i, /, _, R, U, A, S, T, P
            true
        default:
            false
        }
        guard plausibleStart else { return nil }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Data-URI image (data:image/<fmt>;base64,... or data:image/svg+xml;utf8,...)
        if trimmed.prefix(16).lowercased().hasPrefix("data:image/") {
            return parseDataURIImage(trimmed)
        }

        // 2. Inline <svg>...</svg> markup
        if trimmed.count <= maxSVGChars {
            let lowerPrefix = trimmed.prefix(128).lowercased()
            if (lowerPrefix.hasPrefix("<svg") || (lowerPrefix.hasPrefix("<?xml") && lowerPrefix.contains("<svg")))
                && trimmed.range(of: "</svg>", options: [.caseInsensitive, .backwards]) != nil,
               let svgData = trimmed.data(using: .utf8) {
                return DetectedInlineImage(
                    kind: .inlineSVG,
                    formatName: "SVG",
                    fileExtension: "svg",
                    data: svgData,
                    isSVG: true
                )
            }
        }

        // 3. Raw Base64 image payload (without data:image/ prefix!)
        guard trimmed.count >= 48, trimmed.count <= maxRawBase64Chars else { return nil }
        return parseRawBase64Image(trimmed)
    }

    /// Detects standalone Base64-encoded UTF-8 text (excluding images, JWTs, and ordinary words).
    public static func detectBase64Text(in raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8, trimmed.count <= 32_768 else { return nil }
        // Exclude JWT (header.payload.signature), URLs, data URIs, and multiline code
        if trimmed.contains(".") || trimmed.contains(":") || trimmed.contains(" ") {
            return nil
        }

        let compact = trimmed.filter { !$0.isNewline && !$0.isWhitespace }
        guard compact.count >= 8, compact.count % 4 == 0 else { return nil }

        let standardCharset = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        guard compact.unicodeScalars.allSatisfy({ standardCharset.contains($0) }) else {
            return nil
        }

        // Avoid decoding image Base64 as text
        if detectInlineImage(in: compact) != nil {
            return nil
        }

        guard let data = Data(base64Encoded: compact),
              !data.isEmpty,
              let decoded = String(data: data, encoding: .utf8),
              decoded != compact else {
            return nil
        }

        // Must be clean printable UTF-8 text (no binary garbage / control chars)
        let isCleanText = decoded.unicodeScalars.allSatisfy { scalar in
            scalar == "\n" || scalar == "\r" || scalar == "\t" || (scalar.value >= 32 && scalar.value != 127)
        }
        guard isCleanText else { return nil }

        // Require strong Base64 signal so plain ASCII identifiers like "HelloWorld12" don't false-positive:
        // Either explicit '=' padding, Base64 '+'/'/' symbols, OR decoded text contains spaces / JSON / punctuation / CJK.
        let hasBase64Hint = compact.hasSuffix("=") || compact.contains("+") || compact.contains("/")
        let decodedLooksMeaningful = decoded.contains(" ")
            || decoded.contains("\n")
            || decoded.contains("{")
            || decoded.contains(":")
            || decoded.contains("=")
            || decoded.unicodeScalars.contains(where: { $0.value > 127 })

        guard hasBase64Hint || (compact.count >= 16 && decodedLooksMeaningful) else {
            return nil
        }
        return decoded
    }

    // MARK: - Private Decoders

    private static func parseDataURIImage(_ trimmed: String) -> DetectedInlineImage? {
        guard let commaIdx = trimmed.firstIndex(of: ",") else { return nil }
        let header = trimmed[..<commaIdx].lowercased()
        let payload = String(trimmed[trimmed.index(after: commaIdx)...])
        guard !payload.isEmpty else { return nil }

        // Handle URL-encoded / UTF-8 SVG data URIs (e.g. data:image/svg+xml;utf8,<svg...>)
        if header.contains("image/svg+xml") && !header.contains(";base64") {
            let unescaped = payload.removingPercentEncoding ?? payload
            if unescaped.lowercased().contains("<svg"), let data = unescaped.data(using: .utf8) {
                return DetectedInlineImage(
                    kind: .dataURI,
                    formatName: "SVG",
                    fileExtension: "svg",
                    data: data,
                    isSVG: true
                )
            }
            return nil
        }

        guard header.contains(";base64"),
              let data = decodeBase64Flexible(payload),
              !data.isEmpty else {
            return nil
        }

        if header.contains("svg") {
            if let text = String(data: data, encoding: .utf8), text.lowercased().contains("<svg") {
                return DetectedInlineImage(
                    kind: .dataURI,
                    formatName: "SVG",
                    fileExtension: "svg",
                    data: data,
                    isSVG: true
                )
            }
            return nil
        }

        if let sniffed = sniffImageFormat(from: data) {
            return DetectedInlineImage(
                kind: .dataURI,
                formatName: sniffed.format,
                fileExtension: sniffed.ext,
                data: data,
                isSVG: sniffed.isSVG
            )
        }

        // Fall back to declared subtype if magic bytes are an uncommon Apple-supported format (e.g. HEIC/AVIF)
        let subtype = header
            .replacingOccurrences(of: "data:image/", with: "")
            .split(separator: ";")
            .first
            .map(String.init) ?? "png"
        let (fmt, ext): (String, String) = switch subtype {
        case "jpeg", "jpg": ("JPEG", "jpg")
        case "png": ("PNG", "png")
        case "gif": ("GIF", "gif")
        case "webp": ("WebP", "webp")
        case "heic", "heif": ("HEIC", "heic")
        case "avif": ("AVIF", "avif")
        case "x-icon", "vnd.microsoft.icon": ("ICO", "ico")
        default: (subtype.uppercased(), "png")
        }
        return DetectedInlineImage(kind: .dataURI, formatName: fmt, fileExtension: ext, data: data, isSVG: false)
    }

    private static func parseRawBase64Image(_ trimmed: String) -> DetectedInlineImage? {
        // Fast prefix check before allocating stripped copy of multi-megabyte strings
        let head = String(trimmed.prefix(24).filter { !$0.isWhitespace && !$0.isNewline })
        let knownPrefixes = [
            "iVBORw0KGgo", // PNG
            "/9j/",        // JPEG
            "_9j_",        // URL-safe JPEG
            "R0lGODlh",    // GIF89a
            "R0lGODdh",    // GIF87a
            "UklGR",       // WebP (RIFF)
            "AAABAA",      // ICO
            "SUkqAA",      // TIFF LE
            "TU0AKg",      // TIFF BE
            "PHN2Zw",      // <svg
            "PHN2Zy",      // <svg
            "PD94bWw"      // <?xml (checked for <svg below)
        ]
        guard knownPrefixes.contains(where: { head.hasPrefix($0) }) else {
            return nil
        }

        // Verify full string contains only Base64 characters and whitespace
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=_- \t\n\r")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              let data = decodeBase64Flexible(trimmed),
              data.count >= 24,
              let sniffed = sniffImageFormat(from: data) else {
            return nil
        }

        return DetectedInlineImage(
            kind: .rawBase64,
            formatName: sniffed.format,
            fileExtension: sniffed.ext,
            data: data,
            isSVG: sniffed.isSVG
        )
    }

    private static func decodeBase64Flexible(_ raw: String) -> Data? {
        var cleaned = raw.filter { !$0.isWhitespace && !$0.isNewline }
        guard !cleaned.isEmpty else { return nil }
        // Support URL-safe Base64 (- and _)
        if cleaned.contains("-") || cleaned.contains("_") {
            cleaned = cleaned.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        }
        let remainder = cleaned.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 {
            cleaned.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters)
    }

    private static func sniffImageFormat(from data: Data) -> (format: String, ext: String, isSVG: Bool)? {
        let bytes = [UInt8](data.prefix(16))
        guard bytes.count >= 6 else { return nil }

        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if bytes.count >= 8,
           bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47,
           bytes[4] == 0x0D, bytes[5] == 0x0A, bytes[6] == 0x1A, bytes[7] == 0x0A {
            return ("PNG", "png", false)
        }
        // JPEG: FF D8 FF
        if bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return ("JPEG", "jpg", false)
        }
        // GIF87a / GIF89a
        if bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38,
           (bytes[4] == 0x39 || bytes[4] == 0x37), bytes[5] == 0x61 {
            return ("GIF", "gif", false)
        }
        // WebP: RIFF .... WEBP
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return ("WebP", "webp", false)
        }
        // ICO: 00 00 01 00
        if bytes[0] == 0x00, bytes[1] == 0x00, bytes[2] == 0x01, bytes[3] == 0x00 {
            return ("ICO", "ico", false)
        }
        // TIFF: II*\0 or MM\0*
        if (bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00)
            || (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A) {
            return ("TIFF", "tiff", false)
        }
        // Base64-encoded SVG
        if data.count <= maxSVGChars,
           let text = String(data: data, encoding: .utf8) {
            let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if (lower.hasPrefix("<svg") || (lower.hasPrefix("<?xml") && lower.contains("<svg")))
                && lower.contains("</svg>") {
                return ("SVG", "svg", true)
            }
        }
        return nil
    }
}

// MARK: - CSV / TSV Export Helpers

public extension CSVTablePreview {
    /// Converts the parsed CSV/TSV table into a clean GitHub-Flavored Markdown table.
    func toMarkdownTable() -> String {
        guard !headers.isEmpty else { return "" }
        func escape(_ cell: String) -> String {
            cell.replacingOccurrences(of: "|", with: "\\|")
                .replacingOccurrences(of: "\n", with: " ")
        }
        let headerRow = "| " + headers.map(escape).joined(separator: " | ") + " |"
        let separator = "| " + headers.map { _ in "---" }.joined(separator: " | ") + " |"
        let bodyRows = rows.map { row -> String in
            let cells = (0..<headers.count).map { idx in
                idx < row.count ? escape(row[idx]) : ""
            }
            return "| " + cells.joined(separator: " | ") + " |"
        }
        return ([headerRow, separator] + bodyRows).joined(separator: "\n")
    }

    /// Converts the parsed CSV/TSV table into a formatted JSON array of objects.
    func toJSONString() -> String? {
        guard !headers.isEmpty else { return nil }
        let records: [[String: String]] = rows.map { row in
            var obj: [String: String] = [:]
            for (idx, key) in headers.enumerated() {
                let normalizedKey = key.isEmpty ? "col_\(idx + 1)" : key
                obj[normalizedKey] = idx < row.count ? row[idx] : ""
            }
            return obj
        }
        guard let data = try? JSONSerialization.data(
            withJSONObject: records,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
