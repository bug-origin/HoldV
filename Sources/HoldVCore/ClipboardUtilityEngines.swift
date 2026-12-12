import Foundation

// MARK: - 1. Bidirectional Markdown <-> Rich HTML Engine (Zero External Dependencies)

public enum MarkdownRichTextEngine {

    /// Returns `true` when plain text contains clear Markdown formatting cues (headings, bold,
    /// fenced code, inline code, links, lists, blockquotes, or pipe tables).
    public static func looksLikeMarkdown(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, trimmed.count <= 200_000 else { return false }
        // Exclude raw JSON objects/arrays
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) {
            return false
        }

        let lines = trimmed.components(separatedBy: .newlines)
        var score = 0

        if trimmed.contains("```") { score += 3 }
        if trimmed.contains("**") && trimmed.components(separatedBy: "**").count >= 3 { score += 2 }
        if trimmed.range(of: #"\[[^\]\n]{1,120}\]\(https?://[^\s\)]+\)"#, options: .regularExpression) != nil {
            score += 2
        }
        if trimmed.range(of: #"`[^`\n]{1,80}`"#, options: .regularExpression) != nil {
            score += 1
        }

        var headingLines = 0
        var bulletLines = 0
        var quoteLines = 0
        var pipeLines = 0

        for line in lines.prefix(120) {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.range(of: #"^#{1,6}\s+\S"#, options: .regularExpression) != nil {
                headingLines += 1
            } else if l.range(of: #"^([-*+]|\d+\.)\s+\S"#, options: .regularExpression) != nil {
                bulletLines += 1
            } else if l.hasPrefix("> ") {
                quoteLines += 1
            } else if l.hasPrefix("|") && l.hasSuffix("|") && l.filter({ $0 == "|" }).count >= 3 {
                pipeLines += 1
            }
        }

        if headingLines >= 1 { score += 2 }
        if bulletLines >= 2 { score += 2 }
        if quoteLines >= 1 { score += 1 }
        if pipeLines >= 2 { score += 3 }

        return score >= 2
    }

    /// Converts Markdown into clean, self-contained HTML with tasteful inline typography so pasting
    /// into WeChat, Lark/Feishu, Word, Apple Mail, Apple Notes, Notion, and Google Docs preserves layout.
    public static func markdownToCleanHTML(_ markdown: String) -> String {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var htmlParts: [String] = []
        var idx = 0

        while idx < lines.count {
            let rawLine = lines[idx]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                idx += 1
                continue
            }

            // 1. Fenced code block (```lang ... ```)
            if trimmed.hasPrefix("```") {
                var codeLines: [String] = []
                idx += 1
                while idx < lines.count {
                    if lines[idx].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        idx += 1
                        break
                    }
                    codeLines.append(lines[idx])
                    idx += 1
                }
                let escapedCode = escapeHTML(codeLines.joined(separator: "\n"))
                htmlParts.append(
                    "<pre style=\"background:#f4f5f7;border-radius:6px;padding:10px 12px;font-family:Menlo,Monaco,monospace;font-size:12.5px;line-height:1.5;overflow-x:auto;margin:8px 0;\"><code>\(escapedCode)</code></pre>"
                )
                continue
            }

            // 2. Horizontal rule
            if trimmed.range(of: #"^([-*_])(\s*\1){2,}$"#, options: .regularExpression) != nil {
                htmlParts.append("<hr style=\"border:none;border-top:1px solid #d8dce3;margin:12px 0;\">")
                idx += 1
                continue
            }

            // 3. ATX Heading (# .. ######)
            if let headingMatch = matchHeading(trimmed) {
                let sizes = [1: "20px", 2: "17px", 3: "15px", 4: "14px", 5: "13.5px", 6: "13px"]
                let fontSize = sizes[headingMatch.level] ?? "14px"
                let tag = "h\(headingMatch.level)"
                let content = renderInlineMarkdown(headingMatch.text)
                htmlParts.append(
                    "<\(tag) style=\"font-size:\(fontSize);font-weight:600;line-height:1.35;margin:12px 0 6px;\">\(content)</\(tag)>"
                )
                idx += 1
                continue
            }

            // 4. Pipe table
            if isTableHeaderRow(trimmed), idx + 1 < lines.count, isTableSeparatorRow(lines[idx + 1].trimmingCharacters(in: .whitespaces)) {
                let headers = splitTableCells(trimmed)
                idx += 2
                var bodyRows: [[String]] = []
                while idx < lines.count {
                    let candidate = lines[idx].trimmingCharacters(in: .whitespaces)
                    guard !candidate.isEmpty, candidate.contains("|") else { break }
                    bodyRows.append(splitTableCells(candidate))
                    idx += 1
                }
                var table = "<table style=\"border-collapse:collapse;margin:8px 0;font-size:13px;\"><thead><tr>"
                for h in headers {
                    table += "<th style=\"border:1px solid #d0d7de;background:#f6f8fa;padding:6px 10px;text-align:left;font-weight:600;\">\(renderInlineMarkdown(h))</th>"
                }
                table += "</tr></thead><tbody>"
                for row in bodyRows {
                    table += "<tr>"
                    let colCount = max(headers.count, row.count)
                    for c in 0..<colCount {
                        let cell = c < row.count ? row[c] : ""
                        table += "<td style=\"border:1px solid #d0d7de;padding:6px 10px;\">\(renderInlineMarkdown(cell))</td>"
                    }
                    table += "</tr>"
                }
                table += "</tbody></table>"
                htmlParts.append(table)
                continue
            }

            // 5. Blockquote
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while idx < lines.count {
                    let candidate = lines[idx].trimmingCharacters(in: .whitespaces)
                    guard candidate.hasPrefix(">") else { break }
                    var stripped = String(candidate.dropFirst())
                    if stripped.hasPrefix(" ") { stripped.removeFirst() }
                    quoteLines.append(renderInlineMarkdown(stripped))
                    idx += 1
                }
                htmlParts.append(
                    "<blockquote style=\"border-left:3px solid #3b82f6;padding:4px 12px;margin:8px 0;color:#4b5563;\">\(quoteLines.joined(separator: "<br>"))</blockquote>"
                )
                continue
            }

            // 6. Unordered list (- / * / +)
            if matchUnorderedListItem(trimmed) != nil {
                var items: [String] = []
                while idx < lines.count {
                    let candidate = lines[idx].trimmingCharacters(in: .whitespaces)
                    guard let itemText = matchUnorderedListItem(candidate) else { break }
                    items.append("<li style=\"margin:3px 0;\">\(renderInlineMarkdown(itemText))</li>")
                    idx += 1
                }
                htmlParts.append("<ul style=\"margin:6px 0;padding-left:20px;\">\(items.joined())</ul>")
                continue
            }

            // 7. Ordered list (1. / 2.)
            if matchOrderedListItem(trimmed) != nil {
                var items: [String] = []
                while idx < lines.count {
                    let candidate = lines[idx].trimmingCharacters(in: .whitespaces)
                    guard let itemText = matchOrderedListItem(candidate) else { break }
                    items.append("<li style=\"margin:3px 0;\">\(renderInlineMarkdown(itemText))</li>")
                    idx += 1
                }
                htmlParts.append("<ol style=\"margin:6px 0;padding-left:20px;\">\(items.joined())</ol>")
                continue
            }

            // 8. Paragraph (collect contiguous plain lines)
            var paraLines: [String] = []
            while idx < lines.count {
                let candidate = lines[idx].trimmingCharacters(in: .whitespaces)
                if candidate.isEmpty
                    || candidate.hasPrefix("```")
                    || candidate.hasPrefix(">")
                    || matchHeading(candidate) != nil
                    || matchUnorderedListItem(candidate) != nil
                    || matchOrderedListItem(candidate) != nil {
                    break
                }
                paraLines.append(renderInlineMarkdown(candidate))
                idx += 1
            }
            if !paraLines.isEmpty {
                htmlParts.append("<p style=\"margin:6px 0;line-height:1.6;\">\(paraLines.joined(separator: "<br>"))</p>")
            }
        }

        let body = htmlParts.joined(separator: "\n")
        return """
        <!doctype html>
        <html><head><meta charset="utf-8"></head>
        <body style="font-family:-apple-system,BlinkMacSystemFont,'PingFang SC','Helvetica Neue',sans-serif;font-size:14px;color:#1f2328;line-height:1.6;">
        \(body)
        </body></html>
        """
    }

    /// Converts pasted web or rich-text HTML into clean, readable Markdown.
    public static func htmlToMarkdown(_ rawHTML: String) -> String {
        var s = rawHTML
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // Remove head / style / script / comment blocks
        s = replacingRegex(s, pattern: #"(?is)<!--.*?-->"#, template: "")
        s = replacingRegex(s, pattern: #"(?is)<(head|style|script|noscript)[^>]*>.*?</\1>"#, template: "")

        // Fenced code blocks (<pre><code>...</code></pre> or <pre>...</pre>)
        s = replacingRegex(s, pattern: #"(?is)<pre[^>]*>\s*<code[^>]*>(.*?)</code>\s*</pre>"#) { groups in
            let inner = decodeHTMLEntities(stripHTMLTags(groups[1])).trimmingCharacters(in: .newlines)
            return "\n\n```\n\(inner)\n```\n\n"
        }
        s = replacingRegex(s, pattern: #"(?is)<pre[^>]*>(.*?)</pre>"#) { groups in
            let inner = decodeHTMLEntities(stripHTMLTags(groups[1])).trimmingCharacters(in: .newlines)
            return "\n\n```\n\(inner)\n```\n\n"
        }

        // Headings h1..h6
        for level in 1...6 {
            let hashes = String(repeating: "#", count: level)
            s = replacingRegex(s, pattern: "(?is)<h\(level)[^>]*>(.*?)</h\(level)>") { groups in
                let inner = decodeHTMLEntities(stripHTMLTags(groups[1]))
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return inner.isEmpty ? "" : "\n\n\(hashes) \(inner)\n\n"
            }
        }

        // Tables -> Markdown pipe tables
        s = replacingRegex(s, pattern: #"(?is)<table[^>]*>(.*?)</table>"#) { groups in
            convertHTMLTableToMarkdown(groups[1])
        }

        // Links
        s = replacingRegex(s, pattern: #"(?is)<a[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#) { groups in
            let href = decodeHTMLEntities(groups[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            let label = decodeHTMLEntities(stripHTMLTags(groups[2]))
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if label.isEmpty || label == href { return href }
            return "[\(label)](\(href))"
        }

        // Inline styles
        s = replacingRegex(s, pattern: #"(?is)<code[^>]*>(.*?)</code>"#) { groups in
            let inner = decodeHTMLEntities(stripHTMLTags(groups[1])).trimmingCharacters(in: .newlines)
            return inner.isEmpty ? "" : "`\(inner)`"
        }
        s = replacingRegex(s, pattern: #"(?is)<(strong|b)\b[^>]*>(.*?)</\1>"#) { groups in
            let inner = groups[2].trimmingCharacters(in: .whitespacesAndNewlines)
            return inner.isEmpty ? "" : "**\(inner)**"
        }
        s = replacingRegex(s, pattern: #"(?is)<(em|i)\b[^>]*>(.*?)</\1>"#) { groups in
            let inner = groups[2].trimmingCharacters(in: .whitespacesAndNewlines)
            return inner.isEmpty ? "" : "*\(inner)*"
        }
        s = replacingRegex(s, pattern: #"(?is)<(del|s|strike)\b[^>]*>(.*?)</\1>"#) { groups in
            let inner = groups[2].trimmingCharacters(in: .whitespacesAndNewlines)
            return inner.isEmpty ? "" : "~~\(inner)~~"
        }

        // Ordered lists
        s = replacingRegex(s, pattern: #"(?is)<ol[^>]*>(.*?)</ol>"#) { groups in
            var idx = 0
            let listText = replacingRegex(groups[1], pattern: #"(?is)<li[^>]*>(.*?)</li>"#) { liGroups in
                idx += 1
                let item = cleanBlockInlineText(liGroups[1])
                return item.isEmpty ? "" : "\n\(idx). \(item)"
            }
            return "\n\n\(listText.trimmingCharacters(in: .newlines))\n\n"
        }

        // Unordered lists
        s = replacingRegex(s, pattern: #"(?is)<ul[^>]*>(.*?)</ul>"#) { groups in
            let listText = replacingRegex(groups[1], pattern: #"(?is)<li[^>]*>(.*?)</li>"#) { liGroups in
                let item = cleanBlockInlineText(liGroups[1])
                return item.isEmpty ? "" : "\n- \(item)"
            }
            return "\n\n\(listText.trimmingCharacters(in: .newlines))\n\n"
        }

        // Stray <li>
        s = replacingRegex(s, pattern: #"(?is)<li[^>]*>(.*?)</li>"#) { groups in
            let item = cleanBlockInlineText(groups[1])
            return item.isEmpty ? "" : "\n- \(item)"
        }

        // Blockquotes
        s = replacingRegex(s, pattern: #"(?is)<blockquote[^>]*>(.*?)</blockquote>"#) { groups in
            let inner = cleanBlockInlineText(groups[1])
            let quoted = inner.components(separatedBy: "\n").map { "> \($0)" }.joined(separator: "\n")
            return "\n\n\(quoted)\n\n"
        }

        // Horizontal rules, line breaks, and block tags
        s = replacingRegex(s, pattern: #"(?is)<hr\b[^>]*/?>"#, template: "\n\n---\n\n")
        s = replacingRegex(s, pattern: #"(?is)<br\b[^>]*/?>"#, template: "\n")
        s = replacingRegex(s, pattern: #"(?is)</(p|div|section|article|header|footer)>"#, template: "\n\n")

        // Strip any remaining tags and decode HTML entities
        s = stripHTMLTags(s)
        s = decodeHTMLEntities(s)

        // Normalize whitespace while preserving intentional Markdown structure
        let cleanedLines = s.components(separatedBy: "\n").map { line -> String in
            if line.hasPrefix("    ") || line.hasPrefix("\t") {
                return line.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            }
            return line.trimmingCharacters(in: .whitespaces)
        }
        var joined = cleanedLines.joined(separator: "\n")
        joined = replacingRegex(joined, pattern: #"\n{3,}"#, template: "\n\n")
        return joined.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Private Markdown/HTML Helpers

    private static func matchHeading(_ line: String) -> (level: Int, text: String)? {
        var count = 0
        for ch in line {
            if ch == "#" { count += 1 } else { break }
        }
        guard (1...6).contains(count) else { return nil }
        let rest = line.dropFirst(count)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        let title = rest.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : (count, title)
    }

    private static func matchUnorderedListItem(_ line: String) -> String? {
        guard line.count >= 3 else { return nil }
        let first = line.first!
        guard first == "-" || first == "*" || first == "+" else { return nil }
        let after = line.dropFirst()
        guard after.first == " " || after.first == "\t" else { return nil }
        return after.trimmingCharacters(in: .whitespaces)
    }

    private static func matchOrderedListItem(_ line: String) -> String? {
        guard let dotIdx = line.firstIndex(of: "."), dotIdx > line.startIndex else { return nil }
        let prefix = line[..<dotIdx]
        guard prefix.allSatisfy(\.isNumber) else { return nil }
        let afterDot = line.index(after: dotIdx)
        guard afterDot < line.endIndex, line[afterDot] == " " || line[afterDot] == "\t" else { return nil }
        return line[afterDot...].trimmingCharacters(in: .whitespaces)
    }

    private static func isTableHeaderRow(_ line: String) -> Bool {
        line.contains("|") && splitTableCells(line).count >= 2
    }

    private static func isTableSeparatorRow(_ line: String) -> Bool {
        guard line.contains("|") || line.contains("-") else { return false }
        let cells = splitTableCells(line)
        guard cells.count >= 2 else { return false }
        return cells.allSatisfy { cell in
            let c = cell.trimmingCharacters(in: .whitespaces)
            return c.range(of: #"^:?-{2,}:?$"#, options: .regularExpression) != nil
        }
    }

    private static func splitTableCells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func renderInlineMarkdown(_ raw: String) -> String {
        // Protect inline code spans before escaping & applying bold/italic/links
        var codeSpans: [String] = []
        var work = replacingRegex(raw, pattern: #"`([^`\n]+)`"#) { groups in
            let token = "\u{E000}CODE\(codeSpans.count)\u{E001}"
            let escaped = escapeHTML(groups[1])
            codeSpans.append(
                "<code style=\"background:#f0f2f5;border-radius:4px;padding:1px 5px;font-family:Menlo,Monaco,monospace;font-size:12.5px;\">\(escaped)</code>"
            )
            return token
        }

        // Escape remaining raw HTML characters
        work = escapeHTML(work)

        // Markdown links [label](https://...)
        work = replacingRegex(work, pattern: #"\[([^\]]+)\]\((https?://[^\s\)]+)\)"#) { groups in
            "<a href=\"\(groups[2])\" style=\"color:#2563eb;text-decoration:none;\">\(groups[1])</a>"
        }

        // Bold **text** and __text__
        work = replacingRegex(work, pattern: #"\*\*([^\*\n]+)\*\*"#, template: "<strong>$1</strong>")
        work = replacingRegex(work, pattern: #"__([^_\n]+)__ "#, template: "<strong>$1</strong> ")

        // Strikethrough ~~text~~
        work = replacingRegex(work, pattern: #"~~([^~\n]+)~~"#, template: "<del>$1</del>")

        // Italic *text*
        work = replacingRegex(work, pattern: #"(?<!\*)\*([^\*\n]+)\*(?!\*)"#, template: "<em>$1</em>")

        // Restore protected inline code spans
        for (i, html) in codeSpans.enumerated() {
            work = work.replacingOccurrences(of: "\u{E000}CODE\(i)\u{E001}", with: html)
        }
        return work
    }

    private static func convertHTMLTableToMarkdown(_ tableInnerHTML: String) -> String {
        var rows: [[String]] = []
        let trRegex = try? NSRegularExpression(pattern: #"(?is)<tr[^>]*>(.*?)</tr>"#)
        let cellRegex = try? NSRegularExpression(pattern: #"(?is)<t[hd][^>]*>(.*?)</t[hd]>"#)
        let fullNS = tableInnerHTML as NSString
        let trMatches = trRegex?.matches(in: tableInnerHTML, range: NSRange(location: 0, length: fullNS.length)) ?? []

        for tr in trMatches {
            let trStr = fullNS.substring(with: tr.range(at: 1))
            let trNS = trStr as NSString
            let cells = (cellRegex?.matches(in: trStr, range: NSRange(location: 0, length: trNS.length)) ?? []).map { m -> String in
                let raw = trNS.substring(with: m.range(at: 1))
                return decodeHTMLEntities(stripHTMLTags(raw))
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "|", with: "\\|")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !cells.isEmpty {
                rows.append(cells)
            }
        }
        guard let header = rows.first, !header.isEmpty else { return "" }
        let colCount = rows.map(\.count).max() ?? header.count
        func pad(_ r: [String]) -> [String] {
            var copy = r
            while copy.count < colCount { copy.append("") }
            return copy
        }
        var md: [String] = []
        md.append("| " + pad(header).joined(separator: " | ") + " |")
        md.append("| " + Array(repeating: "---", count: colCount).joined(separator: " | ") + " |")
        for r in rows.dropFirst() {
            md.append("| " + pad(r).joined(separator: " | ") + " |")
        }
        return "\n\n" + md.joined(separator: "\n") + "\n\n"
    }

    private static func cleanBlockInlineText(_ htmlFragment: String) -> String {
        var s = replacingRegex(htmlFragment, pattern: #"(?is)<br\b[^>]*/?>"#, template: "\n")
        s = stripHTMLTags(s)
        s = decodeHTMLEntities(s)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripHTMLTags(_ s: String) -> String {
        replacingRegex(s, pattern: #"<[^>]+>"#, template: "")
    }

    private static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func decodeHTMLEntities(_ s: String) -> String {
        var out = s
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&mdash;", with: "—")
            .replacingOccurrences(of: "&ndash;", with: "–")
            .replacingOccurrences(of: "&hellip;", with: "…")

        // Numeric decimal & hex character references
        out = replacingRegex(out, pattern: #"&#(\d+);"#) { groups in
            if let code = UInt32(groups[1]), let scalar = UnicodeScalar(code) {
                return String(scalar)
            }
            return groups[0]
        }
        out = replacingRegex(out, pattern: #"&#x([0-9a-fA-F]+);"#) { groups in
            if let code = UInt32(groups[1], radix: 16), let scalar = UnicodeScalar(code) {
                return String(scalar)
            }
            return groups[0]
        }
        return out
    }

    private static func replacingRegex(_ input: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, range: range, withTemplate: template)
    }

    private static func replacingRegex(
        _ input: String,
        pattern: String,
        transform: ([String]) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        var result = ""
        var lastLoc = 0
        for match in matches {
            if match.range.location > lastLoc {
                result += ns.substring(with: NSRange(location: lastLoc, length: match.range.location - lastLoc))
            }
            var groups: [String] = []
            for g in 0..<match.numberOfRanges {
                let r = match.range(at: g)
                groups.append(r.location == NSNotFound ? "" : ns.substring(with: r))
            }
            result += transform(groups)
            lastLoc = match.range.location + match.range.length
        }
        if lastLoc < ns.length {
            result += ns.substring(from: lastLoc)
        }
        return result
    }
}

// MARK: - 2. Pure-Swift JSON <-> YAML Converter (Zero Dependencies)

public enum JSONYAMLConverter {

    /// Converts valid JSON text into clean, human-readable YAML.
    public static func jsonToYAML(_ rawJSON: String) -> String? {
        let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        guard obj is [String: Any] || obj is [Any] else { return nil }
        return serializeYAML(obj, indent: 0)
    }

    /// Returns `true` when text looks like a structured multi-line YAML document (and not JSON).
    public static func looksLikeYAML(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8, trimmed.count <= 150_000 else { return false }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") || trimmed.hasPrefix("<") { return false }
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") { return false }

        let lines = trimmed.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && $0 != "---" && $0 != "..." }
        guard lines.count >= 2 else { return false }

        var mappingLines = 0
        var listLines = 0
        for line in lines.prefix(60) {
            if line.hasPrefix("- ") {
                listLines += 1
            } else if splitYAMLKeyValue(line) != nil {
                mappingLines += 1
            }
        }
        guard mappingLines >= 2 || (mappingLines >= 1 && listLines >= 1) else { return false }
        // Confirm our parser actually converts it cleanly to JSON
        return yamlToJSON(trimmed, pretty: false) != nil
    }

    /// Converts common YAML configs (nested maps, lists, inline arrays/objects, scalars, block strings) to JSON.
    public static func yamlToJSON(_ rawYAML: String, pretty: Bool = true) -> String? {
        let normalized = rawYAML
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")
        var entries: [(indent: Int, content: String)] = []
        for line in rawLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed == "---" || trimmed == "..." {
                continue
            }
            let indent = line.prefix(while: { $0 == " " }).count
            entries.append((indent: indent, content: stripInlineYAMLComment(trimmed)))
        }
        guard !entries.isEmpty else { return nil }

        var index = 0
        guard let parsed = parseYAMLBlock(entries: entries, index: &index, minIndent: entries[0].indent),
              parsed is [String: Any] || parsed is [Any],
              JSONSerialization.isValidJSONObject(parsed) else {
            return nil
        }

        let opts: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        guard let data = try? JSONSerialization.data(withJSONObject: parsed, options: opts),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return json
    }

    // MARK: - YAML Serializer

    private static func serializeYAML(_ value: Any, indent: Int) -> String {
        let pad = String(repeating: "  ", count: indent)

        if value is NSNull {
            return "null"
        }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        }
        if let str = value as? String {
            return formatYAMLScalarString(str, indent: indent)
        }
        if let arr = value as? [Any] {
            if arr.isEmpty { return "[]" }
            var lines: [String] = []
            for element in arr {
                if let dict = element as? [String: Any], !dict.isEmpty {
                    let nested = serializeYAML(dict, indent: indent + 1)
                    let nestedLines = nested.components(separatedBy: "\n")
                    if let first = nestedLines.first {
                        let trimmedFirst = first.trimmingCharacters(in: .whitespaces)
                        lines.append("\(pad)- \(trimmedFirst)")
                        for rest in nestedLines.dropFirst() {
                            lines.append(rest)
                        }
                    }
                } else if let subArr = element as? [Any], !subArr.isEmpty {
                    lines.append("\(pad)-")
                    lines.append(serializeYAML(subArr, indent: indent + 1))
                } else {
                    lines.append("\(pad)- \(serializeYAML(element, indent: indent + 1))")
                }
            }
            return lines.joined(separator: "\n")
        }
        if let dict = value as? [String: Any] {
            if dict.isEmpty { return "{}" }
            var lines: [String] = []
            for key in dict.keys.sorted() {
                let val = dict[key] ?? NSNull()
                let formattedKey = formatYAMLKey(key)
                if let subDict = val as? [String: Any], !subDict.isEmpty {
                    lines.append("\(pad)\(formattedKey):")
                    lines.append(serializeYAML(subDict, indent: indent + 1))
                } else if let subArr = val as? [Any], !subArr.isEmpty {
                    lines.append("\(pad)\(formattedKey):")
                    lines.append(serializeYAML(subArr, indent: indent + 1))
                } else {
                    lines.append("\(pad)\(formattedKey): \(serializeYAML(val, indent: indent + 1))")
                }
            }
            return lines.joined(separator: "\n")
        }
        return String(describing: value)
    }

    private static func formatYAMLKey(_ key: String) -> String {
        let safe = key.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil
        if safe && !isYAMLReservedWord(key) {
            return key
        }
        return quoteYAMLString(key)
    }

    private static func formatYAMLScalarString(_ str: String, indent: Int) -> String {
        if str.isEmpty { return "\"\"" }
        if str.contains("\n") {
            let blockPad = String(repeating: "  ", count: indent + 1)
            let body = str.components(separatedBy: "\n").map { "\(blockPad)\($0)" }.joined(separator: "\n")
            return "|\n\(body)"
        }
        let needsQuote = isYAMLReservedWord(str)
            || Double(str) != nil
            || str.hasPrefix(" ") || str.hasSuffix(" ")
            || str.contains(": ") || str.hasSuffix(":")
            || str.contains(" #") || str.hasPrefix("#")
            || str.contains("\"") || str.contains("'")
            || ["-", "?", "[", "]", "{", "}", ",", "&", "*", "!", "|", ">", "%", "@", "`"].contains(where: { str.hasPrefix($0) })
        return needsQuote ? quoteYAMLString(str) : str
    }

    private static func isYAMLReservedWord(_ s: String) -> Bool {
        let lower = s.lowercased()
        return ["true", "false", "null", "~", "yes", "no", "on", "off"].contains(lower)
    }

    private static func quoteYAMLString(_ s: String) -> String {
        let escaped = s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }

    // MARK: - YAML Parser

    private static func parseYAMLBlock(
        entries: [(indent: Int, content: String)],
        index: inout Int,
        minIndent: Int
    ) -> Any? {
        guard index < entries.count else { return nil }
        let baseIndent = entries[index].indent
        guard baseIndent >= minIndent else { return nil }

        if entries[index].content.hasPrefix("- ") || entries[index].content == "-" {
            var arr: [Any] = []
            while index < entries.count && entries[index].indent == baseIndent {
                let line = entries[index].content
                guard line == "-" || line.hasPrefix("- ") else { break }
                let rest = line == "-" ? "" : String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                index += 1

                if rest.isEmpty {
                    if index < entries.count && entries[index].indent > baseIndent {
                        if let nested = parseYAMLBlock(entries: entries, index: &index, minIndent: baseIndent + 1) {
                            arr.append(nested)
                        }
                    } else {
                        arr.append(NSNull())
                    }
                } else if let (k, v) = splitYAMLKeyValue(rest) {
                    var itemDict: [String: Any] = [:]
                    if v.isEmpty {
                        if index < entries.count && entries[index].indent > baseIndent + 2 {
                            itemDict[k] = parseYAMLBlock(entries: entries, index: &index, minIndent: baseIndent + 3) ?? NSNull()
                        } else {
                            itemDict[k] = NSNull()
                        }
                    } else {
                        itemDict[k] = parseYAMLScalarOrFlow(v)
                    }
                    // Consume sibling keys aligned inside `- key: val` object
                    while index < entries.count && entries[index].indent > baseIndent {
                        let subIndent = entries[index].indent
                        guard let (sk, sv) = splitYAMLKeyValue(entries[index].content) else { break }
                        index += 1
                        if sv.isEmpty {
                            if index < entries.count && entries[index].indent > subIndent {
                                itemDict[sk] = parseYAMLBlock(entries: entries, index: &index, minIndent: subIndent + 1) ?? NSNull()
                            } else {
                                itemDict[sk] = NSNull()
                            }
                        } else {
                            itemDict[sk] = parseYAMLScalarOrFlow(sv)
                        }
                    }
                    arr.append(itemDict)
                } else {
                    arr.append(parseYAMLScalarOrFlow(rest))
                }
            }
            return arr
        }

        // Mapping block
        var dict: [String: Any] = [:]
        while index < entries.count && entries[index].indent == baseIndent {
            let line = entries[index].content
            guard let (key, valPart) = splitYAMLKeyValue(line) else { return nil }
            index += 1

            if valPart == "|" || valPart == ">" || valPart == "|-" || valPart == ">-" {
                var blockLines: [String] = []
                while index < entries.count && entries[index].indent > baseIndent {
                    blockLines.append(entries[index].content)
                    index += 1
                }
                dict[key] = valPart.hasPrefix(">") ? blockLines.joined(separator: " ") : blockLines.joined(separator: "\n")
            } else if valPart.isEmpty {
                if index < entries.count && entries[index].indent > baseIndent {
                    dict[key] = parseYAMLBlock(entries: entries, index: &index, minIndent: baseIndent + 1) ?? NSNull()
                } else {
                    dict[key] = NSNull()
                }
            } else {
                dict[key] = parseYAMLScalarOrFlow(valPart)
            }
        }
        return dict.isEmpty ? nil : dict
    }

    private static func splitYAMLKeyValue(_ line: String) -> (String, String)? {
        guard !line.hasPrefix("- ") else { return nil }
        var inSingle = false
        var inDouble = false
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == "\"" && !inSingle { inDouble.toggle() }
            else if ch == "'" && !inDouble { inSingle.toggle() }
            else if ch == ":" && !inSingle && !inDouble {
                let next = line.index(after: idx)
                if next == line.endIndex || line[next] == " " || line[next] == "\t" {
                    let rawKey = String(line[..<idx]).trimmingCharacters(in: .whitespaces)
                    let rawVal = next == line.endIndex ? "" : String(line[next...]).trimmingCharacters(in: .whitespaces)
                    let cleanKey = unquoteYAMLString(rawKey)
                    guard !cleanKey.isEmpty else { return nil }
                    return (cleanKey, rawVal)
                }
            }
            idx = line.index(after: idx)
        }
        return nil
    }

    private static func stripInlineYAMLComment(_ line: String) -> String {
        var inSingle = false
        var inDouble = false
        var prevWasSpace = false
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == "\"" && !inSingle { inDouble.toggle() }
            else if ch == "'" && !inDouble { inSingle.toggle() }
            else if ch == "#" && prevWasSpace && !inSingle && !inDouble {
                return String(line[..<idx]).trimmingCharacters(in: .whitespaces)
            }
            prevWasSpace = (ch == " " || ch == "\t")
            idx = line.index(after: idx)
        }
        return line
    }

    private static func parseYAMLScalarOrFlow(_ raw: String) -> Any {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed == "null" || trimmed == "~" { return NSNull() }
        if (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) || (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) {
            if let data = trimmed.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                return obj
            }
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                if inner.isEmpty { return [] }
                return inner.components(separatedBy: ",").map { parseYAMLScalarOrFlow($0) }
            }
        }
        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
            return unquoteYAMLString(trimmed)
        }
        switch trimmed.lowercased() {
        case "true": return true
        case "false": return false
        default: break
        }
        if let intVal = Int(trimmed) { return intVal }
        if let dblVal = Double(trimmed), dblVal.isFinite { return dblVal }
        return trimmed
    }

    private static func unquoteYAMLString(_ raw: String) -> String {
        guard raw.count >= 2 else { return raw }
        if raw.hasPrefix("\"") && raw.hasSuffix("\"") {
            return String(raw.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\t", with: "\t")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        if raw.hasPrefix("'") && raw.hasSuffix("'") {
            return String(raw.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return raw
    }
}

// MARK: - 3. 5-Field Cron Expression Parser & Next-5-Runs Evaluator

public struct CronScheduleSummary: Equatable, Hashable, Sendable {
    public let expression: String
    public let humanDescription: String
    public let nextRuns: [Date]

    public init(expression: String, humanDescription: String, nextRuns: [Date]) {
        self.expression = expression
        self.humanDescription = humanDescription
        self.nextRuns = nextRuns
    }

    public func formattedNextRuns(timeZone: TimeZone = .current) -> [String] {
        let formatter = DateFormatter()
        formatter.timeZone = timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm (EEE)"
        return nextRuns.map { formatter.string(from: $0) }
    }
}

public enum CronExpressionEngine {
    private static let monthAliases: [String: Int] = [
        "JAN": 1, "FEB": 2, "MAR": 3, "APR": 4, "MAY": 5, "JUN": 6,
        "JUL": 7, "AUG": 8, "SEP": 9, "OCT": 10, "NOV": 11, "DEC": 12
    ]

    private static let weekdayAliases: [String: Int] = [
        "SUN": 0, "MON": 1, "TUE": 2, "WED": 3, "THU": 4, "FRI": 5, "SAT": 6
    ]

    /// Parses a standard 5-field cron expression (`min hour dom month dow`) or preset (`@daily`, `@hourly`, etc.),
    /// returning a human-readable bilingual description and the next 5 scheduled execution timestamps.
    public static func parse(
        _ raw: String,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        maxNextRuns: Int = 5
    ) -> CronScheduleSummary? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80, !trimmed.contains("\n") else { return nil }

        let expanded: String
        switch trimmed.lowercased() {
        case "@yearly", "@annually": expanded = "0 0 1 1 *"
        case "@monthly": expanded = "0 0 1 * *"
        case "@weekly": expanded = "0 0 * * 0"
        case "@daily", "@midnight": expanded = "0 0 * * *"
        case "@hourly": expanded = "0 * * * *"
        default: expanded = trimmed
        }

        let parts = expanded.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard parts.count == 5 else { return nil }

        // Require at least one cron syntax token (`*`, `/`, `,`, `-`) or preset so ordinary 5-number lines don't match
        let hasCronSyntax = trimmed.hasPrefix("@")
            || parts.contains(where: { $0.contains("*") || $0.contains("/") || $0.contains(",") || $0.contains("-") })
        guard hasCronSyntax else { return nil }

        guard let minutes = parseField(parts[0], min: 0, max: 59, aliases: [:]),
              let hours = parseField(parts[1], min: 0, max: 23, aliases: [:]),
              let doms = parseField(parts[2], min: 1, max: 31, aliases: [:]),
              let months = parseField(parts[3], min: 1, max: 12, aliases: monthAliases),
              let dows = parseField(parts[4], min: 0, max: 7, aliases: weekdayAliases, normalizeSevenToZero: true) else {
            return nil
        }

        let domRestricted = (parts[2] != "*")
        let dowRestricted = (parts[4] != "*")
        let runs = computeNextRuns(
            from: now,
            timeZone: timeZone,
            minutes: minutes,
            hours: hours,
            doms: doms,
            months: months,
            dows: dows,
            domRestricted: domRestricted,
            dowRestricted: dowRestricted,
            count: maxNextRuns
        )
        guard !runs.isEmpty else { return nil }

        let description = describeSchedule(
            parts: parts,
            minutes: minutes,
            hours: hours,
            doms: doms,
            months: months,
            dows: dows
        )
        return CronScheduleSummary(
            expression: trimmed,
            humanDescription: description,
            nextRuns: runs
        )
    }

    private static func parseField(
        _ field: String,
        min: Int,
        max: Int,
        aliases: [String: Int],
        normalizeSevenToZero: Bool = false
    ) -> Set<Int>? {
        guard !field.isEmpty else { return nil }
        var result = Set<Int>()

        for token in field.split(separator: ",", omittingEmptySubsequences: false).map(String.init) {
            guard !token.isEmpty else { return nil }
            let stepParts = token.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard stepParts.count == 1 || stepParts.count == 2 else { return nil }

            let step: Int
            if stepParts.count == 2 {
                guard let s = Int(stepParts[1]), s > 0, s <= max + 1 else { return nil }
                step = s
            } else {
                step = 1
            }

            let rangePart = stepParts[0].uppercased()
            let lower: Int
            let upper: Int

            if rangePart == "*" {
                lower = min
                upper = normalizeSevenToZero ? 6 : max
            } else if rangePart.contains("-") {
                let bounds = rangePart.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
                guard bounds.count == 2,
                      let a = resolveCronAtom(bounds[0], aliases: aliases),
                      let b = resolveCronAtom(bounds[1], aliases: aliases),
                      a >= min, b <= max, a <= b else {
                    return nil
                }
                lower = a
                upper = b
            } else {
                guard let val = resolveCronAtom(rangePart, aliases: aliases),
                      val >= min, val <= max else {
                    return nil
                }
                lower = val
                upper = (stepParts.count == 2) ? (normalizeSevenToZero ? 6 : max) : val
            }

            var v = lower
            while v <= upper {
                result.insert((normalizeSevenToZero && v == 7) ? 0 : v)
                v += step
            }
        }

        return result.isEmpty ? nil : result
    }

    private static func resolveCronAtom(_ raw: String, aliases: [String: Int]) -> Int? {
        if let mapped = aliases[raw] { return mapped }
        guard raw.allSatisfy(\.isNumber) else { return nil }
        return Int(raw)
    }

    private static func computeNextRuns(
        from now: Date,
        timeZone: TimeZone,
        minutes: Set<Int>,
        hours: Set<Int>,
        doms: Set<Int>,
        months: Set<Int>,
        dows: Set<Int>,
        domRestricted: Bool,
        dowRestricted: Bool,
        count: Int
    ) -> [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        // Start searching from the next whole minute after `now`
        var comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        comps.second = 0
        guard var cursor = calendar.date(from: comps),
              let nextMinute = calendar.date(byAdding: .minute, value: 1, to: cursor) else {
            return []
        }
        cursor = nextMinute

        let maxLimit = calendar.date(byAdding: .year, value: 4, to: cursor) ?? cursor.addingTimeInterval(4 * 365 * 86400)
        var results: [Date] = []
        var iterations = 0

        while results.count < count && cursor <= maxLimit && iterations < 50_000 {
            iterations += 1
            let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: cursor)
            guard let month = c.month, let day = c.day, let hour = c.hour, let minute = c.minute, let weekday = c.weekday else {
                break
            }

            if !months.contains(month) {
                let nextMonth = DateComponents(year: c.year, month: month, day: 1, hour: 0, minute: 0, second: 0)
                if let startOfMonth = calendar.date(from: nextMonth),
                   let jumped = calendar.date(byAdding: .month, value: 1, to: startOfMonth) {
                    cursor = jumped
                    continue
                }
                break
            }

            // Standard cron: Sunday = 0 .. Saturday = 6 (Foundation weekday: Sunday = 1 .. Saturday = 7)
            let cronDow = weekday - 1
            let dayMatches: Bool
            if domRestricted && dowRestricted {
                dayMatches = doms.contains(day) || dows.contains(cronDow)
            } else if domRestricted {
                dayMatches = doms.contains(day)
            } else if dowRestricted {
                dayMatches = dows.contains(cronDow)
            } else {
                dayMatches = true
            }

            if !dayMatches {
                let startOfDay = calendar.startOfDay(for: cursor)
                if let nextDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) {
                    cursor = nextDay
                    continue
                }
                break
            }

            if !hours.contains(hour) {
                if let nextHour = calendar.date(from: DateComponents(year: c.year, month: month, day: day, hour: hour, minute: 0, second: 0)),
                   let jumped = calendar.date(byAdding: .hour, value: 1, to: nextHour) {
                    cursor = jumped
                    continue
                }
                break
            }

            if !minutes.contains(minute) {
                if let nextMin = calendar.date(byAdding: .minute, value: 1, to: cursor) {
                    cursor = nextMin
                    continue
                }
                break
            }

            results.append(cursor)
            guard let after = calendar.date(byAdding: .minute, value: 1, to: cursor) else { break }
            cursor = after
        }

        return results
    }

    private static func describeSchedule(
        parts: [String],
        minutes: Set<Int>,
        hours: Set<Int>,
        doms: Set<Int>,
        months: Set<Int>,
        dows: Set<Int>
    ) -> String {
        let minPart = parts[0]
        let hourPart = parts[1]
        let domPart = parts[2]
        let monthPart = parts[3]
        let dowPart = parts[4]

        if minPart == "*" && hourPart == "*" && domPart == "*" && monthPart == "*" && dowPart == "*" {
            return L10n.pick(zh: "每分钟执行", en: "Every minute")
        }
        if minPart.hasPrefix("*/"), let step = Int(minPart.dropFirst(2)),
           hourPart == "*", domPart == "*", monthPart == "*", dowPart == "*" {
            return L10n.pick(zh: "每 \(step) 分钟", en: "Every \(step) min")
        }
        if minutes.count == 1, let m = minutes.first,
           hourPart.hasPrefix("*/"), let hStep = Int(hourPart.dropFirst(2)),
           domPart == "*", monthPart == "*", dowPart == "*" {
            return m == 0
                ? L10n.pick(zh: "每 \(hStep) 小时整点", en: "Every \(hStep) hours")
                : L10n.pick(zh: "每 \(hStep) 小时第 \(m) 分", en: "Every \(hStep)h at :\(String(format: "%02d", m))")
        }
        if minutes.count == 1, let m = minutes.first,
           hourPart == "*", domPart == "*", monthPart == "*", dowPart == "*" {
            return m == 0
                ? L10n.pick(zh: "每小时整点", en: "Every hour")
                : L10n.pick(zh: "每小时第 \(m) 分", en: "Hourly at :\(String(format: "%02d", m))")
        }

        let timeText: String
        if minutes.count == 1, hours.count == 1, let m = minutes.first, let h = hours.first {
            timeText = String(format: "%02d:%02d", h, m)
        } else if minutes.count == 1, let m = minutes.first, hours.count <= 4 {
            timeText = hours.sorted().map { String(format: "%02d:%02d", $0, m) }.joined(separator: "/")
        } else {
            timeText = "\(hourPart):\(minPart)"
        }

        if domPart == "*" && monthPart == "*" {
            if dowPart == "*" {
                return L10n.pick(zh: "每天 \(timeText)", en: "Daily at \(timeText)")
            }
            if dows == Set([1, 2, 3, 4, 5]) {
                return L10n.pick(zh: "每个工作日 \(timeText)", en: "Weekdays at \(timeText)")
            }
            if dows == Set([0, 6]) {
                return L10n.pick(zh: "每周末 \(timeText)", en: "Weekends at \(timeText)")
            }
            let dayNamesZH = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
            let dayNamesEN = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
            let sortedDows = dows.sorted()
            let zhDays = sortedDows.map { dayNamesZH[$0] }.joined(separator: "、")
            let enDays = sortedDows.map { dayNamesEN[$0] }.joined(separator: ", ")
            return L10n.pick(zh: "每\(zhDays) \(timeText)", en: "\(enDays) at \(timeText)")
        }

        if monthPart == "*" && dowPart == "*", doms.count == 1, let d = doms.first {
            return L10n.pick(zh: "每月 \(d) 日 \(timeText)", en: "Day \(d) monthly at \(timeText)")
        }

        if months.count == 1, doms.count == 1, dowPart == "*", let mo = months.first, let d = doms.first {
            return L10n.pick(zh: "每年 \(mo) 月 \(d) 日 \(timeText)", en: "Yearly \(mo)/\(d) at \(timeText)")
        }

        return L10n.pick(zh: "定时任务 · \(timeText)", en: "Cron · \(timeText)")
    }
}

// MARK: - 4. File SHA-256 Checksum Extractor & Auto-Verifier

public enum ChecksumAlgorithm: String, Equatable, Hashable, Sendable {
    case sha256 = "SHA-256"
    case sha512 = "SHA-512"
    case md5 = "MD5"
}

public struct ExtractedChecksumDigest: Equatable, Hashable, Sendable {
    public let algorithm: ChecksumAlgorithm
    public let hex: String

    public init(algorithm: ChecksumAlgorithm, hex: String) {
        self.algorithm = algorithm
        self.hex = hex.lowercased()
    }
}

public enum ChecksumVerificationResult: Equatable, Sendable {
    case matched(algorithm: ChecksumAlgorithm, digest: String, sourceTitle: String)
    case mismatched(algorithm: ChecksumAlgorithm, actualDigest: String, expectedDigest: String, sourceTitle: String)
}

public enum FileChecksumMatcher {

    /// Extracts a SHA-256 (64 hex), SHA-512 (128 hex), or MD5 (32 hex) checksum digest from copied text
    /// (supports bare hashes, `sha256: <hex>`, `SHA256 (file) = <hex>`, and `shasum` output `<hex>  file`).
    public static func extractDigest(from rawText: String) -> ExtractedChecksumDigest? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 32, trimmed.count <= 600 else { return nil }
        // Never treat URLs or JWTs as standalone checksums
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("eyj") {
            return nil
        }

        // Exact bare hex string (most common when copying from a website's checksum box)
        if let bare = classifyPureHex(trimmed) {
            return bare
        }

        // First line of `shasum -a 256 file.dmg` or `SHA256 (file.dmg) = <hex>` or `sha256: <hex>`
        let firstLine = trimmed.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces) ?? trimmed
        let pattern = #"(?i)\b(?:sha-?256|sha-?512|md5)?\b[^0-9a-fA-F]{0,40}([0-9a-fA-F]{128}|[0-9a-fA-F]{64}|[0-9a-fA-F]{32})\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = firstLine as NSString
        guard let match = regex.firstMatch(in: firstLine, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else {
            return nil
        }
        let hex = ns.substring(with: match.range(at: 1))
        guard let extracted = classifyPureHex(hex) else { return nil }

        // For 32-char MD5 (could resemble UUID-without-dashes), require an explicit MD5 label or filename pair
        if extracted.algorithm == .md5 {
            let hasExplicitCue = firstLine.range(of: #"(?i)md5"#, options: .regularExpression) != nil
                || firstLine.contains("  ")
            guard hasExplicitCue else { return nil }
        }
        return extracted
    }

    /// Compares a file's computed SHA-256 digest against recent clipboard text candidates.
    /// Returns `.matched` if any recent SHA-256 matches, or `.mismatched` against the most recent SHA-256 candidate.
    public static func verify(
        fileSHA256: String,
        againstRecentCandidates candidates: [(title: String, text: String)]
    ) -> ChecksumVerificationResult? {
        let normalizedActual = fileSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalizedActual.count == 64 else { return nil }

        var firstMismatched: (expected: String, title: String)? = nil
        for candidate in candidates {
            guard let digest = extractDigest(from: candidate.text),
                  digest.algorithm == .sha256 else {
                continue
            }
            if digest.hex == normalizedActual {
                return .matched(algorithm: .sha256, digest: normalizedActual, sourceTitle: candidate.title)
            }
            if firstMismatched == nil {
                firstMismatched = (digest.hex, candidate.title)
            }
        }
        if let miss = firstMismatched {
            return .mismatched(
                algorithm: .sha256,
                actualDigest: normalizedActual,
                expectedDigest: miss.expected,
                sourceTitle: miss.title
            )
        }
        return nil
    }

    private static func classifyPureHex(_ s: String) -> ExtractedChecksumDigest? {
        let clean = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.allSatisfy({ $0.isHexDigit }) else { return nil }
        // Reject all-digit strings (e.g. 32-digit numeric barcodes) — real cryptographic digests contain hex letters a-f
        guard clean.contains(where: { ("a"..."f").contains($0.lowercased()) }) else { return nil }
        switch clean.count {
        case 64: return ExtractedChecksumDigest(algorithm: .sha256, hex: clean)
        case 128: return ExtractedChecksumDigest(algorithm: .sha512, hex: clean)
        case 32: return ExtractedChecksumDigest(algorithm: .md5, hex: clean)
        default: return nil
        }
    }
}
