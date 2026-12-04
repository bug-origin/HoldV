import Foundation

/// Pure semantic analyzer that turns raw clipboard text into rich ContentKind,
/// normalized display titles, colors, URLs, and code detection.
public enum ContentClassifier {

    public static func classifyText(
        plainText: String,
        hasRichData: Bool
    ) -> ContentKind {
        let trimmed = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return hasRichData ? .richText : .text
        }

        // Single-line color literal takes priority so designers get immediate swatches.
        if !trimmed.contains(where: \.isNewline), parseColor(trimmed) != nil {
            return .color
        }

        // Single-line valid HTTP(S) URL.
        if !trimmed.contains(where: \.isNewline), parseURL(trimmed) != nil {
            return .link
        }

        // Rich text with actual styling (when not strictly a single URL/color).
        if hasRichData {
            return .richText
        }

        if looksLikeCode(trimmed) {
            return .code
        }

        return .text
    }

    public static func makeTitle(forText text: String, maxLength: Int = 180) -> String {
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let collapsed = lines.prefix(3).joined(separator: " ↵ ")
        if collapsed.isEmpty {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if collapsed.count <= maxLength {
            return collapsed
        }
        let endIndex = collapsed.index(collapsed.startIndex, offsetBy: maxLength)
        return String(collapsed[..<endIndex]) + "…"
    }

    public static func makeTitle(forFiles paths: [String]) -> String {
        guard let first = paths.first else { return "空文件" }
        let firstName = URL(fileURLWithPath: first).lastPathComponent
        if paths.count == 1 {
            return firstName
        }
        return "\(firstName) 等 \(paths.count) 个项目"
    }

    public static func parseURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10,
              trimmed.count <= 4096,
              !trimmed.contains(where: \.isWhitespace) else {
            return nil
        }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty,
              host.contains(".") || host == "localhost" else {
            return nil
        }
        return url
    }

    public static func parseColor(_ raw: String) -> ColorDescriptor? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, trimmed.count <= 48 else { return nil }

        if trimmed.hasPrefix("#") {
            return parseHexColor(trimmed)
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("rgb(") || lower.hasPrefix("rgba(") {
            return parseRGBColor(lower)
        }
        if lower.hasPrefix("hsl(") || lower.hasPrefix("hsla(") {
            return parseHSLColor(lower)
        }
        return nil
    }

    public static func looksLikeCode(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return false }

        // Valid JSON object or array
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) {
            if let data = trimmed.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) != nil {
                return true
            }
        }

        // Strong single-line shell / SQL / code prefixes
        let strongPrefixes = [
            "#!/", "import ", "export ", "func ", "struct ", "class ", "enum ",
            "const ", "let ", "var ", "function ", "async ", "def ", "fn ",
            "SELECT ", "INSERT ", "UPDATE ", "DELETE ", "CREATE TABLE",
            "git ", "docker ", "kubectl ", "curl ", "swift ", "npm ", "pnpm ", "yarn ", "brew ", "ssh "
        ]
        for prefix in strongPrefixes where trimmed.hasPrefix(prefix) {
            return true
        }

        // Structural code signal scoring for multi-line snippets
        let lines = trimmed.split(whereSeparator: \.isNewline)
        guard lines.count >= 2 else {
            return trimmed.contains("=>") || trimmed.contains("();") || trimmed.contains("::")
        }

        var score = 0
        if trimmed.contains("{") && trimmed.contains("}") { score += 2 }
        if trimmed.contains(";") { score += 1 }
        if trimmed.contains("->") || trimmed.contains("=>") { score += 2 }
        if trimmed.contains("==") || trimmed.contains("!=") { score += 1 }
        if trimmed.contains("()") || trimmed.contains("):") { score += 1 }
        if lines.contains(where: { $0.hasPrefix("    ") || $0.hasPrefix("\t") || $0.hasPrefix("  ") }) {
            score += 1
        }
        if trimmed.contains("//") || trimmed.contains("/*") || trimmed.contains("# ") {
            score += 1
        }
        return score >= 3
    }

    // MARK: - Private Color Parsers

    private static func parseHexColor(_ raw: String) -> ColorDescriptor? {
        let hex = String(raw.dropFirst())
        guard hex.allSatisfy(\.isHexDigit) else { return nil }

        switch hex.count {
        case 3, 4:
            let chars = Array(hex)
            guard let r = Int(String([chars[0], chars[0]]), radix: 16),
                  let g = Int(String([chars[1], chars[1]]), radix: 16),
                  let b = Int(String([chars[2], chars[2]]), radix: 16) else { return nil }
            let a: Int
            if chars.count == 4 {
                guard let parsedA = Int(String([chars[3], chars[3]]), radix: 16) else { return nil }
                a = parsedA
            } else {
                a = 255
            }
            return ColorDescriptor(
                red: Double(r) / 255.0,
                green: Double(g) / 255.0,
                blue: Double(b) / 255.0,
                alpha: Double(a) / 255.0
            )
        case 6, 8:
            guard let value = UInt64(hex, radix: 16) else { return nil }
            if hex.count == 6 {
                let r = Double((value >> 16) & 0xFF) / 255.0
                let g = Double((value >> 8) & 0xFF) / 255.0
                let b = Double(value & 0xFF) / 255.0
                return ColorDescriptor(red: r, green: g, blue: b, alpha: 1.0)
            } else {
                let r = Double((value >> 24) & 0xFF) / 255.0
                let g = Double((value >> 16) & 0xFF) / 255.0
                let b = Double((value >> 8) & 0xFF) / 255.0
                let a = Double(value & 0xFF) / 255.0
                return ColorDescriptor(red: r, green: g, blue: b, alpha: a)
            }
        default:
            return nil
        }
    }

    private static func parseRGBColor(_ lower: String) -> ColorDescriptor? {
        guard lower.hasSuffix(")"),
              let openParen = lower.firstIndex(of: "(") else { return nil }
        let inner = lower[lower.index(after: openParen)..<lower.index(before: lower.endIndex)]
        let parts = inner
            .replacingOccurrences(of: "/", with: ",")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }

        guard parts.count == 3 || parts.count == 4 else { return nil }
        guard let r = Double(parts[0]),
              let g = Double(parts[1]),
              let b = Double(parts[2]),
              (0...255).contains(r),
              (0...255).contains(g),
              (0...255).contains(b) else { return nil }

        let alpha: Double
        if parts.count == 4 {
            let aStr = parts[3]
            if aStr.hasSuffix("%"), let pct = Double(aStr.dropLast()), (0...100).contains(pct) {
                alpha = pct / 100.0
            } else if let a = Double(aStr), (0...1).contains(a) {
                alpha = a
            } else {
                return nil
            }
        } else {
            alpha = 1.0
        }

        return ColorDescriptor(red: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: alpha)
    }

    private static func parseHSLColor(_ lower: String) -> ColorDescriptor? {
        guard lower.hasSuffix(")"),
              let openParen = lower.firstIndex(of: "(") else { return nil }
        let inner = lower[lower.index(after: openParen)..<lower.index(before: lower.endIndex)]
        let parts = inner
            .replacingOccurrences(of: "/", with: ",")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }

        guard parts.count == 3 || parts.count == 4 else { return nil }
        let hRaw = parts[0].replacingOccurrences(of: "deg", with: "")
        guard let h = Double(hRaw),
              parts[1].hasSuffix("%"),
              parts[2].hasSuffix("%"),
              let sPct = Double(parts[1].dropLast()),
              let lPct = Double(parts[2].dropLast()),
              (0...100).contains(sPct),
              (0...100).contains(lPct) else { return nil }

        let alpha: Double
        if parts.count == 4 {
            let aStr = parts[3]
            if aStr.hasSuffix("%"), let pct = Double(aStr.dropLast()), (0...100).contains(pct) {
                alpha = pct / 100.0
            } else if let a = Double(aStr), (0...1).contains(a) {
                alpha = a
            } else {
                return nil
            }
        } else {
            alpha = 1.0
        }

        let hue = ((h.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let s = sPct / 100.0
        let l = lPct / 100.0

        let c = (1.0 - abs(2.0 * l - 1.0)) * s
        let x = c * (1.0 - abs((hue / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = l - c / 2.0

        let (r1, g1, b1): (Double, Double, Double) = switch hue {
        case 0..<60: (c, x, 0)
        case 60..<120: (x, c, 0)
        case 120..<180: (0, c, x)
        case 180..<240: (0, x, c)
        case 240..<300: (x, 0, c)
        default: (c, 0, x)
        }

        return ColorDescriptor(red: r1 + m, green: g1 + m, blue: b1 + m, alpha: alpha)
    }
}
