import Foundation

/// Kind of live instant conversion chip surfaced at the top of HoldV Quick Peek.
public enum LiveSmartChipKind: String, Equatable, Hashable, Sendable {
    case math
    case unit
    case timezone
    case currency
    case cron
}

/// One ready-to-paste instant local computation result (zero network, deterministic, sub-millisecond).
public struct LiveSmartChip: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let kind: LiveSmartChipKind
    /// Compact pill display shown inside Quick Peek (e.g. "= 2,456.5", "北京时间 次日 04:00", "≈ ¥362.4").
    public let displayText: String
    /// Clean value pasted when the user clicks the chip (e.g. "2456.5", "北京时间 次日 04:00", "¥362.4").
    public let pasteValue: String
    /// Concise detail tooltip explaining the conversion (e.g. "2890 × 0.85", "68°F → 摄氏度", "离线参考汇率").
    public let detailHint: String
    public let symbolName: String

    public init(
        id: String,
        kind: LiveSmartChipKind,
        displayText: String,
        pasteValue: String,
        detailHint: String,
        symbolName: String
    ) {
        self.id = id
        self.kind = kind
        self.displayText = displayText
        self.pasteValue = pasteValue
        self.detailHint = detailHint
        self.symbolName = symbolName
    }
}

/// Pure-Swift, zero-network, crash-free local smart conversion engine powering HoldV's Live Smart Chips:
/// 1. Safe recursive-descent arithmetic evaluator (`2890 * 0.85`, `(120+80)/4`, `15% of 2800`, `2^10`, `$49.99 * 3`)
/// 2. Unit conversions (Temperature, Length/Height, Weight, Speed, Data Size, CSS `px ↔ rem`)
/// 3. Timezone & relative-day conversions (`明天 3pm EST`, `10:30 AM PST`, `14:00 UTC`, `9pm JST`)
/// 4. Offline reference currency estimates (`$49.99`, `€120`, `£89`, `¥9800`)
public enum LiveSmartChipEngine {

    /// Analyzes copied clipboard text and returns up to 2 crisp, high-signal Live Smart Chips.
    public static func analyze(
        _ rawText: String,
        now: Date = Date(),
        localTimeZone: TimeZone = .current
    ) -> [LiveSmartChip] {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 160, !trimmed.contains(where: \.isNewline) else {
            return []
        }

        // Skip URLs, emails, obvious code/JSON blocks, and pure-word strings with zero digits (except `@daily` cron)
        let firstByte = trimmed.utf8.first
        if firstByte == 0x7B || firstByte == 0x5B { // '{' or '['
            return []
        }
        var hasDigit = false
        for b in trimmed.utf8 where b >= 0x30 && b <= 0x39 {
            hasDigit = true
            break
        }
        if !hasDigit && firstByte != 0x40 { // '@' for @daily/@weekly cron aliases
            return []
        }
        let lowerHead = trimmed.prefix(8).lowercased()
        if lowerHead.hasPrefix("http://") || lowerHead.hasPrefix("https://") {
            return []
        }

        var chips: [LiveSmartChip] = []

        // 0. 5-Field Cron Expression ("0 9 * * 1-5", "*/15 * * * *", "@daily")
        if let cron = CronExpressionEngine.parse(trimmed, now: now, timeZone: localTimeZone) {
            let runs = cron.formattedNextRuns(timeZone: localTimeZone)
            let runsBlock = runs.joined(separator: "\n")
            let pasteSummary = "\(cron.humanDescription)\n\(runsBlock)"
            chips.append(LiveSmartChip(
                id: "cron:\(cron.expression)",
                kind: .cron,
                displayText: cron.humanDescription,
                pasteValue: pasteSummary,
                detailHint: L10n.pick(
                    zh: "未来 5 次执行：\n\(runsBlock)",
                    en: "Next 5 runs:\n\(runsBlock)"
                ),
                symbolName: "clock.arrow.2.circlepath"
            ))
            return chips
        }

        // 1. Live Math Expression (takes priority for expressions like "$49.99 * 3" or "2890 * 0.85")
        if let mathChip = evaluateMathExpression(trimmed) {
            chips.append(mathChip)
        }

        // 2. Timezone & Relative Time Conversion ("明天 3pm EST", "3pm EST", "14:00 UTC")
        if let tzChip = evaluateTimezoneConversion(trimmed, now: now, localTimeZone: localTimeZone) {
            chips.append(tzChip)
        }

        // 3. Unit Conversion ("68°F", "6.7 inch", "150 lbs", "5'11\"", "2.5 GB", "24px")
        if let unitChip = evaluateUnitConversion(trimmed) {
            chips.append(unitChip)
        }

        // 4. Offline Currency Reference Conversion ("$49.99", "€120", "£89", "¥9800")
        //    Only run if we didn't already parse a multi-operand math expression unless it's a pure currency value.
        if chips.isEmpty, let currencyChip = evaluateCurrencyConversion(trimmed) {
            chips.append(currencyChip)
        }

        return Array(chips.prefix(2))
    }

    // MARK: - 1. Safe Recursive-Descent Math Evaluator

    private static let dateOrPhoneGuardRegex = try! NSRegularExpression(
        pattern: #"^(?:\d{4}[-/.]\d{1,2}[-/.]\d{1,2}|\d{1,2}[-/.]\d{1,2}[-/.]\d{2,4}|\+?\d[\d\s\-()]{7,18}|(?:\d+\.){2,}\d+)$"#
    )

    private static func evaluateMathExpression(_ input: String) -> LiveSmartChip? {
        let nsRange = NSRange(input.startIndex..<input.endIndex, in: input)
        if dateOrPhoneGuardRegex.firstMatch(in: input, range: nsRange) != nil {
            return nil
        }

        // Pattern: "15% of 2800" / "2800 的 15%"
        if let pctChip = evaluatePercentOfPhrase(input) {
            return pctChip
        }

        // Detect optional leading currency sign on an arithmetic expression (e.g. "$49.99 * 3", "¥2890 * 0.85")
        var currencyPrefix = ""
        var expr = input
        if expr.hasSuffix("=") {
            expr = String(expr.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        if let first = expr.first, ["$", "¥", "￥", "€", "£"].contains(first) {
            currencyPrefix = first == "￥" ? "¥" : String(first)
            expr = String(expr.dropFirst()).trimmingCharacters(in: .whitespaces)
        }

        // Normalize common Unicode math symbols & thousands separators cleanly
        let normalized = normalizeMathString(expr)
        guard !normalized.isEmpty else { return nil }

        // Require at least one real binary operator or power/percent so standalone numbers don't trigger math
        let hasOperator = normalized.contains { ["+", "-", "*", "/", "^", "%"].contains($0) }
        guard hasOperator else { return nil }

        // Reject strings with alphabetic identifiers (prevents evaluating "v2-beta" or "utf-8")
        if normalized.contains(where: { $0.isLetter }) {
            return nil
        }

        // Reject bare negative numbers like "-42" or "-3.14"
        if normalized.hasPrefix("-") && !normalized.dropFirst().contains(where: { ["+", "-", "*", "/", "^", "%"].contains($0) }) {
            return nil
        }

        var parser = MathParser(normalized)
        guard let value = parser.parseExpression(), parser.isAtEnd, value.isFinite else {
            return nil
        }

        let formattedDisplay = formatNumber(value, grouping: true)
        let formattedPaste = formatNumber(value, grouping: false)
        // Avoid trivial identity like "100" -> "= 100"
        if formattedPaste == normalized.trimmingCharacters(in: .whitespaces) {
            return nil
        }

        let displayWithCurrency = currencyPrefix.isEmpty ? "= \(formattedDisplay)" : "= \(currencyPrefix)\(formattedDisplay)"
        let pasteWithCurrency = currencyPrefix.isEmpty ? formattedPaste : "\(currencyPrefix)\(formattedPaste)"

        return LiveSmartChip(
            id: "math:\(pasteWithCurrency)",
            kind: .math,
            displayText: displayWithCurrency,
            pasteValue: pasteWithCurrency,
            detailHint: L10n.pick(
                zh: "点击直接粘贴计算结果",
                en: "Click to paste calculated result"
            ),
            symbolName: "equal.circle.fill"
        )
    }

    private static let percentOfRegex = try! NSRegularExpression(
        pattern: #"^(?i)(\d+(?:[.,]\d+)?)\s*%\s*(?:of|×|\*)\s*([$¥￥€£]?)(\d[\d,]*(?:\.\d+)?)$"#
    )
    private static let zhPercentOfRegex = try! NSRegularExpression(
        pattern: #"^([$¥￥€£]?)(\d[\d,]*(?:\.\d+)?)\s*的\s*(\d+(?:\.\d+)?)\s*%$"#
    )
    private static let thousandsCommaRegex = try! NSRegularExpression(
        pattern: #"(?<=\d),(?=\d{3}(?!\d))"#
    )

    private static func evaluatePercentOfPhrase(_ input: String) -> LiveSmartChip? {
        guard input.utf8.contains(0x25) else { return nil } // '%'
        let nsRange = NSRange(input.startIndex..<input.endIndex, in: input)
        if let m = percentOfRegex.firstMatch(in: input, range: nsRange),
           let r1 = Range(m.range(at: 1), in: input),
           let r2 = Range(m.range(at: 2), in: input),
           let r3 = Range(m.range(at: 3), in: input),
           let pct = Double(input[r1].replacingOccurrences(of: ",", with: ".")),
           let base = Double(input[r3].replacingOccurrences(of: ",", with: "")) {
            let sym = input[r2] == "￥" ? "¥" : String(input[r2])
            let val = base * (pct / 100.0)
            let disp = sym.isEmpty ? "= \(formatNumber(val, grouping: true))" : "= \(sym)\(formatNumber(val, grouping: true))"
            let paste = sym.isEmpty ? formatNumber(val, grouping: false) : "\(sym)\(formatNumber(val, grouping: false))"
            return LiveSmartChip(
                id: "math-pct:\(paste)",
                kind: .math,
                displayText: disp,
                pasteValue: paste,
                detailHint: "\(input) = \(paste)",
                symbolName: "percent"
            )
        }
        if let m = zhPercentOfRegex.firstMatch(in: input, range: nsRange),
           let r1 = Range(m.range(at: 1), in: input),
           let r2 = Range(m.range(at: 2), in: input),
           let r3 = Range(m.range(at: 3), in: input),
           let base = Double(input[r2].replacingOccurrences(of: ",", with: "")),
           let pct = Double(input[r3]) {
            let sym = input[r1] == "￥" ? "¥" : String(input[r1])
            let val = base * (pct / 100.0)
            let disp = sym.isEmpty ? "= \(formatNumber(val, grouping: true))" : "= \(sym)\(formatNumber(val, grouping: true))"
            let paste = sym.isEmpty ? formatNumber(val, grouping: false) : "\(sym)\(formatNumber(val, grouping: false))"
            return LiveSmartChip(
                id: "math-zhpct:\(paste)",
                kind: .math,
                displayText: disp,
                pasteValue: paste,
                detailHint: "\(input) = \(paste)",
                symbolName: "percent"
            )
        }
        return nil
    }

    private static func normalizeMathString(_ raw: String) -> String {
        var s = raw
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "·", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: "**", with: "^")
        // Strip thousands commas inside digits (e.g. "2,890 * 0.85" -> "2890 * 0.85")
        if s.utf8.contains(0x2C) {
            let r = NSRange(s.startIndex..<s.endIndex, in: s)
            s = thousandsCommaRegex.stringByReplacingMatches(in: s, range: r, withTemplate: "")
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    private struct MathParser {
        private let chars: [Character]
        private var index: Int = 0
        private var depth: Int = 0

        init(_ text: String) {
            self.chars = Array(text)
        }

        var isAtEnd: Bool {
            var i = index
            while i < chars.count && chars[i].isWhitespace { i += 1 }
            return i >= chars.count
        }

        private mutating func skipSpaces() {
            while index < chars.count && chars[index].isWhitespace {
                index += 1
            }
        }

        mutating func parseExpression() -> Double? {
            guard var lhs = parseTerm() else { return nil }
            while true {
                skipSpaces()
                guard index < chars.count else { break }
                let op = chars[index]
                if op == "+" || op == "-" {
                    index += 1
                    // Support natural "+ 15%" / "- 20%" on base value (e.g. "200 + 10%" -> 220)
                    let saved = index
                    if let (rhsRaw, isPercent) = parsePercentageTerm() {
                        if isPercent {
                            lhs = (op == "+") ? lhs * (1.0 + rhsRaw / 100.0) : lhs * (1.0 - rhsRaw / 100.0)
                            continue
                        }
                    }
                    index = saved
                    guard let rhs = parseTerm() else { return nil }
                    lhs = (op == "+") ? (lhs + rhs) : (lhs - rhs)
                } else {
                    break
                }
            }
            return lhs
        }

        private mutating func parsePercentageTerm() -> (Double, Bool)? {
            skipSpaces()
            guard let num = parseNumberLiteral() else { return nil }
            skipSpaces()
            if index < chars.count && chars[index] == "%" {
                index += 1
                // Make sure "%" is not immediately followed by "*" or "/" (in which case regular precedence applies)
                skipSpaces()
                if index < chars.count && (chars[index] == "*" || chars[index] == "/" || chars[index] == "^") {
                    return nil
                }
                return (num, true)
            }
            return nil
        }

        private mutating func parseTerm() -> Double? {
            guard var lhs = parsePower() else { return nil }
            while true {
                skipSpaces()
                guard index < chars.count else { break }
                let op = chars[index]
                if op == "*" || op == "/" {
                    index += 1
                    guard let rhs = parsePower() else { return nil }
                    if op == "*" {
                        lhs *= rhs
                    } else {
                        guard abs(rhs) > 1e-12 else { return nil }
                        lhs /= rhs
                    }
                } else {
                    break
                }
            }
            return lhs
        }

        private mutating func parsePower() -> Double? {
            guard var base = parseUnary() else { return nil }
            skipSpaces()
            if index < chars.count && chars[index] == "^" {
                index += 1
                guard let exp = parsePower() else { return nil }
                guard abs(exp) <= 200 else { return nil }
                base = pow(base, exp)
            }
            return base
        }

        private mutating func parseUnary() -> Double? {
            skipSpaces()
            guard index < chars.count else { return nil }
            if chars[index] == "+" {
                index += 1
                return parseUnary()
            }
            if chars[index] == "-" {
                index += 1
                guard let v = parseUnary() else { return nil }
                return -v
            }
            return parsePrimary()
        }

        private mutating func parsePrimary() -> Double? {
            skipSpaces()
            guard index < chars.count else { return nil }
            var value: Double
            if chars[index] == "(" {
                depth += 1
                guard depth <= 24 else { return nil }
                index += 1
                guard let inner = parseExpression() else { return nil }
                skipSpaces()
                guard index < chars.count && chars[index] == ")" else { return nil }
                index += 1
                depth -= 1
                value = inner
            } else {
                guard let num = parseNumberLiteral() else { return nil }
                value = num
            }

            skipSpaces()
            if index < chars.count && chars[index] == "%" {
                index += 1
                value /= 100.0
            }
            return value
        }

        private mutating func parseNumberLiteral() -> Double? {
            skipSpaces()
            let start = index
            var sawDigit = false
            var sawDot = false
            while index < chars.count {
                let c = chars[index]
                if c.isASCII && c.isNumber {
                    sawDigit = true
                    index += 1
                } else if c == "." && !sawDot {
                    sawDot = true
                    index += 1
                } else {
                    break
                }
            }
            guard sawDigit else { return nil }
            return Double(String(chars[start..<index]))
        }
    }

    // MARK: - 2. Unit Conversions (Temperature, Length, Height, Weight, Speed, Data, CSS)

    private static let feetInchesRegex = try! NSRegularExpression(
        pattern: #"^(\d)\s*['’]\s*(\d{1,2})\s*["”]?$"#
    )
    private static let valueUnitRegex = try! NSRegularExpression(
        pattern: #"^(-?\d+(?:\.\d+)?)\s*(°\s*[FCKfc]|℉|℃|inches?|inch|in|feet|foot|ft|miles?|mi|yards?|yd|cm|mm|km|m|lbs?|pounds?|oz|ounces?|kg|g|mph|km/h|kph|tb|gb|mb|kb|px|rem)$"#,
        options: .caseInsensitive
    )

    private static func evaluateUnitConversion(_ input: String) -> LiveSmartChip? {
        let nsRange = NSRange(input.startIndex..<input.endIndex, in: input)

        // Height like 5'11" -> 180.3 cm
        if let m = feetInchesRegex.firstMatch(in: input, range: nsRange),
           let r1 = Range(m.range(at: 1), in: input),
           let r2 = Range(m.range(at: 2), in: input),
           let ft = Double(input[r1]),
           let inch = Double(input[r2]),
           inch < 12 {
            let cm = (ft * 12.0 + inch) * 2.54
            let val = "\(formatNumber(cm, maxDecimals: 1, grouping: false)) cm"
            return LiveSmartChip(
                id: "unit:height:\(val)",
                kind: .unit,
                displayText: "= \(val)",
                pasteValue: val,
                detailHint: "\(input) → \(val)",
                symbolName: "ruler.fill"
            )
        }

        guard let m = valueUnitRegex.firstMatch(in: input, range: nsRange),
              let rVal = Range(m.range(at: 1), in: input),
              let rUnit = Range(m.range(at: 2), in: input),
              let v = Double(input[rVal]) else {
            return nil
        }

        let unit = input[rUnit].lowercased().replacingOccurrences(of: " ", with: "")
        let converted: (display: String, paste: String, symbol: String)? = switch unit {
        case "°f", "℉":
            {
                let c = (v - 32.0) * 5.0 / 9.0
                let s = "\(formatNumber(c, maxDecimals: 1, grouping: false))°C"
                return ("= \(s)", s, "thermometer.medium")
            }()
        case "°c", "℃":
            {
                let f = v * 9.0 / 5.0 + 32.0
                let s = "\(formatNumber(f, maxDecimals: 1, grouping: false))°F"
                return ("= \(s)", s, "thermometer.medium")
            }()
        case "°k":
            {
                let c = v - 273.15
                let s = "\(formatNumber(c, maxDecimals: 1, grouping: false))°C"
                return ("= \(s)", s, "thermometer.medium")
            }()
        case "in", "inch", "inches":
            {
                let cm = v * 2.54
                let s = "\(formatNumber(cm, maxDecimals: 2, grouping: false)) cm"
                return ("= \(s)", s, "ruler.fill")
            }()
        case "ft", "foot", "feet":
            {
                let meters = v * 0.3048
                let s = "\(formatNumber(meters, maxDecimals: 2, grouping: false)) m"
                return ("= \(s)", s, "ruler.fill")
            }()
        case "yd", "yard", "yards":
            {
                let meters = v * 0.9144
                let s = "\(formatNumber(meters, maxDecimals: 2, grouping: false)) m"
                return ("= \(s)", s, "ruler.fill")
            }()
        case "mi", "mile", "miles":
            {
                let km = v * 1.609344
                let s = "\(formatNumber(km, maxDecimals: 2, grouping: false)) km"
                return ("= \(s)", s, "road.lanes")
            }()
        case "km":
            {
                let mi = v / 1.609344
                let s = "\(formatNumber(mi, maxDecimals: 2, grouping: false)) mi"
                return ("= \(s)", s, "road.lanes")
            }()
        case "cm":
            {
                let inches = v / 2.54
                let s = "\(formatNumber(inches, maxDecimals: 2, grouping: false)) in"
                return ("= \(s)", s, "ruler.fill")
            }()
        case "m":
            {
                let ft = v / 0.3048
                let s = "\(formatNumber(ft, maxDecimals: 2, grouping: false)) ft"
                return ("= \(s)", s, "ruler.fill")
            }()
        case "lb", "lbs", "pound", "pounds":
            {
                let kg = v * 0.45359237
                let s = "\(formatNumber(kg, maxDecimals: 2, grouping: false)) kg"
                return ("= \(s)", s, "scalemass.fill")
            }()
        case "kg":
            {
                let lbs = v / 0.45359237
                let s = "\(formatNumber(lbs, maxDecimals: 2, grouping: false)) lbs"
                return ("= \(s)", s, "scalemass.fill")
            }()
        case "oz", "ounce", "ounces":
            {
                let g = v * 28.3495231
                let s = "\(formatNumber(g, maxDecimals: 1, grouping: false)) g"
                return ("= \(s)", s, "scalemass.fill")
            }()
        case "mph":
            {
                let kmh = v * 1.609344
                let s = "\(formatNumber(kmh, maxDecimals: 1, grouping: false)) km/h"
                return ("= \(s)", s, "gauge.with.needle.fill")
            }()
        case "km/h", "kph":
            {
                let mph = v / 1.609344
                let s = "\(formatNumber(mph, maxDecimals: 1, grouping: false)) mph"
                return ("= \(s)", s, "gauge.with.needle.fill")
            }()
        case "tb":
            {
                let gb = v * 1024.0
                let s = "\(formatNumber(gb, maxDecimals: 1, grouping: true)) GB"
                return ("= \(s)", "\(formatNumber(gb, maxDecimals: 1, grouping: false)) GB", "internaldrive.fill")
            }()
        case "gb":
            {
                let mb = v * 1024.0
                let s = "\(formatNumber(mb, maxDecimals: 1, grouping: true)) MB"
                return ("= \(s)", "\(formatNumber(mb, maxDecimals: 1, grouping: false)) MB", "internaldrive.fill")
            }()
        case "mb":
            {
                if v >= 512 {
                    let gb = v / 1024.0
                    let s = "\(formatNumber(gb, maxDecimals: 2, grouping: false)) GB"
                    return ("= \(s)", s, "internaldrive.fill")
                } else {
                    let kb = v * 1024.0
                    let s = "\(formatNumber(kb, maxDecimals: 0, grouping: true)) KB"
                    return ("= \(s)", "\(formatNumber(kb, maxDecimals: 0, grouping: false)) KB", "internaldrive.fill")
                }
            }()
        case "kb":
            {
                let mb = v / 1024.0
                let s = "\(formatNumber(mb, maxDecimals: 2, grouping: false)) MB"
                return ("= \(s)", s, "internaldrive.fill")
            }()
        case "px":
            {
                guard v > 0 else { return nil }
                let rem = v / 16.0
                let s = "\(formatNumber(rem, maxDecimals: 3, grouping: false))rem"
                return ("= \(s)", s, "chevron.left.forwardslash.chevron.right")
            }()
        case "rem":
            {
                guard v > 0 else { return nil }
                let px = v * 16.0
                let s = "\(formatNumber(px, maxDecimals: 1, grouping: false))px"
                return ("= \(s)", s, "chevron.left.forwardslash.chevron.right")
            }()
        default:
            nil
        }

        guard let converted else { return nil }
        return LiveSmartChip(
            id: "unit:\(converted.paste)",
            kind: .unit,
            displayText: converted.display,
            pasteValue: converted.paste,
            detailHint: "\(input) → \(converted.paste)",
            symbolName: converted.symbol
        )
    }

    // MARK: - 3. Timezone & Relative Time Conversion

    private static let tzOffsetsSeconds: [String: Int] = [
        "UTC": 0, "GMT": 0, "Z": 0,
        "EST": -5 * 3600, "EDT": -4 * 3600, "ET": -5 * 3600,
        "CST": -6 * 3600, "CDT": -5 * 3600, "CT": -6 * 3600,
        "MST": -7 * 3600, "MDT": -6 * 3600, "MT": -7 * 3600,
        "PST": -8 * 3600, "PDT": -7 * 3600, "PT": -8 * 3600,
        "BST": 1 * 3600, "CET": 1 * 3600, "CEST": 2 * 3600,
        "IST": 5 * 3600 + 1800,
        "SGT": 8 * 3600, "HKT": 8 * 3600, "BJT": 8 * 3600,
        "JST": 9 * 3600, "KST": 9 * 3600,
        "AEST": 10 * 3600, "AEDT": 11 * 3600
    ]

    private static let tzTimeRegex = try! NSRegularExpression(
        pattern: #"(?i)^(?:(今天|今日|明天|明日|后天|昨天|昨日|today|tomorrow|yesterday)\s*)?(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)?\s*(UTC|GMT|EST|EDT|ET|CST|CDT|CT|MST|MDT|MT|PST|PDT|PT|BST|CET|CEST|IST|SGT|HKT|BJT|JST|KST|AEST|AEDT)(?:\s+(today|tomorrow|yesterday))?$"#
    )

    private static func evaluateTimezoneConversion(
        _ input: String,
        now: Date,
        localTimeZone: TimeZone
    ) -> LiveSmartChip? {
        // Every timezone abbreviation contains ASCII letters; bail out in O(n) for pure numbers/math
        guard input.utf8.contains(where: { ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) }) else {
            return nil
        }
        let nsRange = NSRange(input.startIndex..<input.endIndex, in: input)
        guard let m = tzTimeRegex.firstMatch(in: input, range: nsRange),
              let hourRange = Range(m.range(at: 2), in: input),
              let tzRange = Range(m.range(at: 5), in: input),
              var hour = Int(input[hourRange]) else {
            return nil
        }

        let minute: Int = {
            guard m.range(at: 3).location != NSNotFound, let r = Range(m.range(at: 3), in: input) else { return 0 }
            return Int(input[r]) ?? 0
        }()
        guard (0...59).contains(minute) else { return nil }

        let ampm: String? = {
            guard m.range(at: 4).location != NSNotFound, let r = Range(m.range(at: 4), in: input) else { return nil }
            return input[r].lowercased()
        }()

        if let ampm {
            guard (1...12).contains(hour) else { return nil }
            if ampm == "am" {
                hour = (hour == 12) ? 0 : hour
            } else {
                hour = (hour == 12) ? 12 : (hour + 12)
            }
        } else {
            guard (0...23).contains(hour) else { return nil }
        }

        let tzAbbr = input[tzRange].uppercased()
        guard let sourceOffset = tzOffsetsSeconds[tzAbbr],
              let sourceTZ = TimeZone(secondsFromGMT: sourceOffset) else {
            return nil
        }

        // Skip trivial conversion if source timezone already matches user's local offset
        if sourceTZ.secondsFromGMT(for: now) == localTimeZone.secondsFromGMT(for: now) {
            return nil
        }

        let dayWord: String? = {
            if m.range(at: 1).location != NSNotFound, let r = Range(m.range(at: 1), in: input) {
                return input[r].lowercased()
            }
            if m.range(at: 6).location != NSNotFound, let r = Range(m.range(at: 6), in: input) {
                return input[r].lowercased()
            }
            return nil
        }()

        let explicitDayOffset: Int = switch dayWord {
        case "明天", "明日", "tomorrow": 1
        case "后天": 2
        case "昨天", "昨日", "yesterday": -1
        default: 0
        }

        var srcCal = Calendar(identifier: .gregorian)
        srcCal.timeZone = sourceTZ
        guard let shiftedRef = srcCal.date(byAdding: .day, value: explicitDayOffset, to: now) else { return nil }
        var srcComps = srcCal.dateComponents([.year, .month, .day], from: shiftedRef)
        srcComps.hour = hour
        srcComps.minute = minute
        srcComps.second = 0
        guard let targetDate = srcCal.date(from: srcComps) else { return nil }

        var localCal = Calendar(identifier: .gregorian)
        localCal.timeZone = localTimeZone
        let localComps = localCal.dateComponents([.year, .month, .day, .hour, .minute], from: targetDate)
        let todayStart = localCal.startOfDay(for: now)
        let targetStart = localCal.startOfDay(for: targetDate)
        let dayDiff = localCal.dateComponents([.day], from: todayStart, to: targetStart).day ?? 0

        let hhmm = String(format: "%02d:%02d", localComps.hour ?? 0, localComps.minute ?? 0)
        let tzName = friendlyLocalZoneLabel(localTimeZone)
        let dayTag: String? = switch dayDiff {
        case 0: nil
        case 1: L10n.pick(zh: "次日", en: "Tomorrow")
        case 2: L10n.pick(zh: "后天", en: "+2d")
        case -1: L10n.pick(zh: "昨日", en: "Yesterday")
        default: dayDiff > 0 ? "+\(dayDiff)d" : "\(dayDiff)d"
        }

        let formatted = [tzName, dayTag, hhmm].compactMap { $0 }.joined(separator: " ")
        return LiveSmartChip(
            id: "tz:\(formatted)",
            kind: .timezone,
            displayText: formatted,
            pasteValue: formatted,
            detailHint: "\(input) → \(formatted)",
            symbolName: "clock.arrow.2.circlepath"
        )
    }

    private static func friendlyLocalZoneLabel(_ tz: TimeZone) -> String {
        let id = tz.identifier
        if id == "Asia/Shanghai" || id == "Asia/Chongqing" || id == "Asia/Harbin" || id == "Asia/Urumqi" {
            return L10n.pick(zh: "北京时间", en: "Beijing")
        }
        if id == "Asia/Tokyo" {
            return L10n.pick(zh: "东京时间", en: "Tokyo")
        }
        if id == "Asia/Seoul" {
            return L10n.pick(zh: "首尔时间", en: "Seoul")
        }
        if id == "Asia/Hong_Kong" {
            return L10n.pick(zh: "香港时间", en: "HKT")
        }
        if id == "Asia/Taipei" {
            return L10n.pick(zh: "台北时间", en: "Taipei")
        }
        return L10n.pick(zh: "本地", en: "Local")
    }

    // MARK: - 4. Offline Currency Reference Conversion

    /// Static offline USD-base reference rates (clearly displayed with `≈` so zero network calls ever happen).
    private static let usdPerUnit: [String: Double] = [
        "USD": 1.0,
        "CNY": 1.0 / 7.25,
        "EUR": 1.0 / 0.92,
        "GBP": 1.0 / 0.79,
        "JPY": 1.0 / 152.0,
        "KRW": 1.0 / 1385.0,
        "HKD": 1.0 / 7.78,
        "TWD": 1.0 / 32.3,
        "SGD": 1.0 / 1.34,
        "AUD": 1.0 / 1.53,
        "CAD": 1.0 / 1.39
    ]

    private static let currencyPrefixRegex = try! NSRegularExpression(
        pattern: #"^(US\$|HK\$|NT\$|S\$|A\$|C\$|[$€£¥￥₩]|USD|EUR|GBP|JPY|CNY|RMB|HKD|KRW|TWD|SGD|AUD|CAD)\s*(\d[\d,]*(?:\.\d{1,2})?)$"#,
        options: .caseInsensitive
    )
    private static let currencySuffixRegex = try! NSRegularExpression(
        pattern: #"^(\d[\d,]*(?:\.\d{1,2})?)\s*(USD|EUR|GBP|JPY|CNY|RMB|HKD|KRW|TWD|SGD|AUD|CAD|美元|美金|欧元|英镑|日元|港币|韩元|人民币|元)$"#,
        options: .caseInsensitive
    )

    private static func evaluateCurrencyConversion(_ input: String) -> LiveSmartChip? {
        let nsRange = NSRange(input.startIndex..<input.endIndex, in: input)
        var sourceCode: String?
        var amount: Double?

        if let m = currencyPrefixRegex.firstMatch(in: input, range: nsRange),
           let r1 = Range(m.range(at: 1), in: input),
           let r2 = Range(m.range(at: 2), in: input),
           let val = Double(input[r2].replacingOccurrences(of: ",", with: "")) {
            sourceCode = canonicalCurrencyCode(String(input[r1]))
            amount = val
        } else if let m = currencySuffixRegex.firstMatch(in: input, range: nsRange),
                  let r1 = Range(m.range(at: 1), in: input),
                  let r2 = Range(m.range(at: 2), in: input),
                  let val = Double(input[r1].replacingOccurrences(of: ",", with: "")) {
            sourceCode = canonicalCurrencyCode(String(input[r2]))
            amount = val
        }

        guard let sourceCode, let amount, amount > 0, let srcToUSD = usdPerUnit[sourceCode] else {
            return nil
        }

        // Choose natural home currency based on active app/system language
        let preferredHome: String = switch L10n.resolved {
        case .zhHans: "CNY"
        case .en: "USD"
        }

        let targetCode: String = if sourceCode == preferredHome {
            (preferredHome == "USD") ? "EUR" : "USD"
        } else {
            preferredHome
        }

        guard let tgtToUSD = usdPerUnit[targetCode] else { return nil }
        let converted = (amount * srcToUSD) / tgtToUSD
        let maxDecimals = (targetCode == "JPY" || targetCode == "KRW" || targetCode == "TWD") ? 0 : 2
        let formattedNum = formatNumber(converted, maxDecimals: maxDecimals, grouping: true)
        let symbol = currencySymbol(for: targetCode)
        let cleanPaste = "\(symbol)\(formatNumber(converted, maxDecimals: maxDecimals, grouping: false))"
        let display = "≈ \(symbol)\(formattedNum)"

        return LiveSmartChip(
            id: "fx:\(sourceCode)->\(targetCode):\(cleanPaste)",
            kind: .currency,
            displayText: display,
            pasteValue: cleanPaste,
            detailHint: L10n.pick(
                zh: "参考汇率（\(sourceCode) → \(targetCode)）· 点击粘贴",
                en: "Reference rate (\(sourceCode) → \(targetCode)) · Click to paste"
            ),
            symbolName: "arrow.left.arrow.right.circle.fill"
        )
    }

    private static func canonicalCurrencyCode(_ token: String) -> String? {
        switch token.uppercased() {
        case "$", "US$", "USD", "美元", "美金": "USD"
        case "€", "EUR", "欧元": "EUR"
        case "£", "GBP", "英镑": "GBP"
        case "HK$", "HKD", "港币": "HKD"
        case "NT$", "TWD": "TWD"
        case "S$", "SGD": "SGD"
        case "A$", "AUD": "AUD"
        case "C$", "CAD": "CAD"
        case "₩", "KRW", "韩元": "KRW"
        case "RMB", "CNY", "人民币", "元": "CNY"
        case "JPY", "日元": "JPY"
        case "¥", "￥":
            "CNY"
        default: nil
        }
    }

    private static func currencySymbol(for code: String) -> String {
        switch code {
        case "USD": "$"
        case "CNY": "¥"
        case "JPY": "¥"
        case "EUR": "€"
        case "GBP": "£"
        case "KRW": "₩"
        case "HKD": "HK$"
        default: "\(code) "
        }
    }

    // MARK: - Number Formatting

    private static func formatNumber(_ value: Double, maxDecimals: Int = 4, grouping: Bool) -> String {
        let rounded = abs(value - value.rounded()) < 1e-9 ? value.rounded() : value
        let formatter = NumberFormatter()
        formatter.numberStyle = grouping ? .decimal : .none
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = maxDecimals
        formatter.usesGroupingSeparator = grouping
        return formatter.string(from: NSNumber(value: rounded)) ?? String(rounded)
    }
}
