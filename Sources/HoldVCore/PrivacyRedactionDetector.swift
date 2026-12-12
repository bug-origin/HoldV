import Foundation

/// High-level privacy category detected in a screenshot for selective or one-click offline redaction.
public enum RedactionCategory: String, CaseIterable, Hashable, Sendable {
    case face
    case phone
    case email
    case secret
    case otp
    case idCard
    case bankCard
    case ipAddress

    public var isFace: Bool { self == .face }

    public var sfSymbolName: String {
        switch self {
        case .face: "face.smiling"
        case .phone: "phone.fill"
        case .email: "envelope.fill"
        case .secret: "key.fill"
        case .otp: "lock.shield.fill"
        case .idCard: "person.text.rectangle.fill"
        case .bankCard: "creditcard.fill"
        case .ipAddress: "network"
        }
    }

    public var displayName: String {
        switch self {
        case .face:
            L10n.pick(zh: "人脸", en: "Face")
        case .phone:
            L10n.pick(zh: "手机号", en: "Phone")
        case .email:
            L10n.pick(zh: "邮箱", en: "Email")
        case .secret:
            L10n.pick(zh: "密钥", en: "API Key")
        case .otp:
            L10n.pick(zh: "验证码", en: "OTP")
        case .idCard:
            L10n.pick(zh: "证件号", en: "ID")
        case .bankCard:
            L10n.pick(zh: "银行卡", en: "Card")
        case .ipAddress:
            L10n.pick(zh: "IP 地址", en: "IP")
        }
    }
}

/// Exact character span inside an OCR line that should be visually redacted.
public struct SensitiveTextSpan: Equatable, Sendable {
    public let category: RedactionCategory
    public let range: Range<String.Index>
    public let matchedText: String

    public init(category: RedactionCategory, range: Range<String.Index>, matchedText: String) {
        self.category = category
        self.range = range
        self.matchedText = matchedText
    }
}

/// Pure-Swift, deterministic, zero-network sensitive span detector designed for Vision OCR lines.
/// Returns exact sub-string `Range<String.Index>` values so `VNRecognizedText.boundingBox(for:)`
/// can surgically redact ONLY the sensitive token (phone, email, API key, OTP, ID, card, IP)
/// while leaving surrounding conversation or UI copy crisp and readable.
public enum PrivacyRedactionDetector {

    private static let otpMarkers: [String] = [
        "验证码", "校验码", "动态码", "确认码", "登录码",
        "verification code", "security code", "one-time code", "otp", "2fa", "passcode",
        "認証コード", "確認コード", "ワンタイムパスワード",
        "인증번호", "인증 코드", "보안 코드",
        "código de verificación", "código de seguridad", "código de acceso"
    ]

    private static let nonOTPPrefixes: [String] = [
        "尾号", "卡号", "账号", "手机号", "订单号", "流水号", "编号", "后四位", "后4位",
        "ending in", "last 4", "card", "order", "port", "端口"
    ]

    private static let nonOTPSuffixes: [String] = [
        "年", "元", "分钟", "小时", "秒", "天", "月", "日", "px", "ms", "kb", "mb", "gb"
    ]

    /// Detects all sensitive character spans across multi-line OCR text (preserving 2-line OTP context).
    public static func detectAllSpans(inMultilineText text: String) -> [SensitiveTextSpan] {
        guard !text.isEmpty else { return [] }
        var all: [SensitiveTextSpan] = []
        var prev: String? = nil
        var lineCount = 0
        text.enumerateLines { rawLine, stop in
            lineCount += 1
            if lineCount > 120 {
                stop = true
                return
            }
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return }
            all.append(contentsOf: detectSpans(in: line, previousLineContext: prev))
            prev = line
        }
        return all
    }

    /// Fast boolean check for whether multi-line OCR text contains any redactable PII or secret.
    public static func hasSensitiveContent(in text: String?) -> Bool {
        guard let text, !text.isEmpty else { return false }
        var found = false
        var prev: String? = nil
        var lineCount = 0
        text.enumerateLines { rawLine, stop in
            lineCount += 1
            if lineCount > 120 {
                stop = true
                return
            }
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return }
            if !detectSpans(in: line, previousLineContext: prev).isEmpty {
                found = true
                stop = true
                return
            }
            prev = line
        }
        return found
    }

    /// Detects all sensitive character spans inside a single OCR line, deduplicated and ordered left-to-right.
    public static func detectSpans(in line: String, previousLineContext: String? = nil) -> [SensitiveTextSpan] {
        guard !line.isEmpty, line.count <= 2048 else { return [] }

        // Single-pass zero-allocation UTF-8 feature scan gates heavy ICU regexes!
        var hasAt = false
        var hasEqOrColon = false
        var hasDashOrUnderscore = false
        var hasASCIILetter = false
        var digitCount = 0
        var dotCount = 0
        for b in line.utf8 {
            if b >= 0x30 && b <= 0x39 {
                digitCount += 1
            } else if (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) {
                hasASCIILetter = true
            } else if b == 0x40 { // '@'
                hasAt = true
            } else if b == 0x2E { // '.'
                dotCount += 1
            } else if b == 0x3D || b == 0x3A { // '=' or ':'
                hasEqOrColon = true
            } else if b == 0x2D || b == 0x5F { // '-' or '_'
                hasDashOrUnderscore = true
            }
        }

        var rawMatches: [(priority: Int, span: SensitiveTextSpan)] = []

        // 1. Embedded API keys, tokens, JWTs, and KEY=secret assignments (highest priority)
        if hasASCIILetter && (hasDashOrUnderscore || hasEqOrColon || dotCount >= 2 || line.utf8.count >= 20) {
            for span in detectSecrets(in: line, hasEqOrColon: hasEqOrColon) {
                rawMatches.append((100, span))
            }
        }

        // 2. Email addresses
        if hasAt && dotCount >= 1 {
            for span in detectEmails(in: line) {
                rawMatches.append((90, span))
            }
        }

        // 3. 18-digit Chinese Resident ID numbers
        if digitCount >= 17 {
            for span in detectChinaIDCards(in: line) {
                rawMatches.append((85, span))
            }
        }

        // 4. Bank / Credit card numbers (16–19 digits with Luhn or UnionPay prefix check)
        if digitCount >= 16 {
            for span in detectBankCards(in: line) {
                rawMatches.append((80, span))
            }
        }

        // 5. Phone numbers (Chinese mobile & formatted international numbers)
        if digitCount >= 9 {
            for span in detectPhoneNumbers(in: line) {
                rawMatches.append((70, span))
            }
        }

        // 6. Labeled OTP / 2FA verification codes (including 2-line wrapped SMS codes)
        if digitCount >= 4 {
            for span in detectVerificationCodes(in: line, previousLineContext: previousLineContext) {
                rawMatches.append((65, span))
            }
        }

        // 7. IPv4 addresses (server/terminal screenshots; excludes 0.0.0.0 and version numbers like v1.2.3.4)
        if digitCount >= 4 && dotCount >= 3 {
            for span in detectIPv4Addresses(in: line) {
                rawMatches.append((55, span))
            }
        }

        return resolveOverlaps(rawMatches)
    }

    // MARK: - 1. Secrets, API Keys, JWT & Key-Value Assignments

    private static let tokenPrefixPatterns: [String] = [
        #"sk-proj-[A-Za-z0-9_\-]{16,}"#,
        #"sk-ant-[A-Za-z0-9_\-]{16,}"#,
        #"sk-live-[A-Za-z0-9_\-]{14,}"#,
        #"sk_live_[A-Za-z0-9_\-]{14,}"#,
        #"rk_live_[A-Za-z0-9_\-]{14,}"#,
        #"sk-[A-Za-z0-9_\-]{20,}"#,
        #"github_pat_[A-Za-z0-9_]{20,}"#,
        #"gh[pous]_[A-Za-z0-9]{20,}"#,
        #"xox[bpars]-[A-Za-z0-9\-]{16,}"#,
        #"AIza[0-9A-Za-z_\-]{30,}"#,
        #"hf_[A-Za-z0-9]{20,}"#,
        #"npm_[A-Za-z0-9]{24,}"#,
        #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#,
        #"eyJ[A-Za-z0-9_\-]{8,}\.eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}"#
    ]

    private static let bearerRegex = try! NSRegularExpression(
        pattern: #"(?i)\bBearer\s+([A-Za-z0-9._\-~+/]{16,}=*)"#
    )

    private static let envSecretRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:API_KEY|API_SECRET|SECRET_KEY|ACCESS_KEY|ACCESS_TOKEN|AUTH_TOKEN|PRIVATE_KEY|CLIENT_SECRET|REFRESH_TOKEN|PASSWORD|PASSWD|DB_PASS|DATABASE_URL|OPENAI_API_KEY|ANTHROPIC_API_KEY|GEMINI_API_KEY|STRIPE_SECRET|AWS_SECRET_ACCESS_KEY|FIREBASE_TOKEN|CLOUDFLARE_API_TOKEN)\s*[:=]\s*["']?([^\s"'`,;]{6,})["']?"#
    )

    /// Single unified alternation regex replacing 14 separate ICU regex invocations per OCR line.
    private static let compiledCombinedTokenRegex = try! NSRegularExpression(
        pattern: "(?:" + tokenPrefixPatterns.joined(separator: "|") + ")"
    )

    private static func detectSecrets(in line: String, hasEqOrColon: Bool) -> [SensitiveTextSpan] {
        var spans: [SensitiveTextSpan] = []
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)

        for match in compiledCombinedTokenRegex.matches(in: line, range: nsRange) {
            if let range = Range(match.range, in: line) {
                spans.append(SensitiveTextSpan(category: .secret, range: range, matchedText: String(line[range])))
            }
        }

        if line.range(of: "bearer", options: .caseInsensitive) != nil {
            for match in bearerRegex.matches(in: line, range: nsRange) where match.numberOfRanges >= 2 {
                if let range = Range(match.range(at: 1), in: line) {
                    spans.append(SensitiveTextSpan(category: .secret, range: range, matchedText: String(line[range])))
                }
            }
        }

        if hasEqOrColon {
            for match in envSecretRegex.matches(in: line, range: nsRange) where match.numberOfRanges >= 2 {
                if let range = Range(match.range(at: 1), in: line) {
                    let value = String(line[range])
                    // Skip obvious placeholders like `<your-key>`, `your_api_key`, `***`, `••••`
                    let lower = value.lowercased()
                    if lower.hasPrefix("<") || lower.hasPrefix("$") || lower.contains("your_") || lower.contains("example") || value.allSatisfy({ $0 == "*" || $0 == "•" || $0 == "x" || $0 == "X" }) {
                        continue
                    }
                    spans.append(SensitiveTextSpan(category: .secret, range: range, matchedText: value))
                }
            }
        }

        return spans
    }

    // MARK: - 2. Email Addresses

    private static let emailRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9._%+\-])[A-Za-z0-9._%+\-]{1,64}@[A-Za-z0-9.\-]{1,128}\.[A-Za-z]{2,14}\b"#
    )

    private static func detectEmails(in line: String) -> [SensitiveTextSpan] {
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
        return emailRegex.matches(in: line, range: nsRange).compactMap { match in
            guard let range = Range(match.range, in: line) else { return nil }
            let raw = String(line[range])
            guard !raw.contains("..") else { return nil }
            return SensitiveTextSpan(category: .email, range: range, matchedText: raw)
        }
    }

    // MARK: - 3. Chinese 18-Digit Resident ID Numbers

    private static let chinaIDRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx](?!\d)"#
    )

    private static func detectChinaIDCards(in line: String) -> [SensitiveTextSpan] {
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
        return chinaIDRegex.matches(in: line, range: nsRange).compactMap { match in
            guard let range = Range(match.range, in: line) else { return nil }
            let raw = String(line[range])
            guard isValidChinaIDChecksum(raw) else { return nil }
            return SensitiveTextSpan(category: .idCard, range: range, matchedText: raw)
        }
    }

    /// ISO 7064:1983 MOD 11-2 checksum validation eliminates false positives on random 18-digit order numbers!
    private static func isValidChinaIDChecksum(_ id: String) -> Bool {
        let chars = Array(id.uppercased())
        guard chars.count == 18 else { return false }
        let weights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        let checkChars: [Character] = ["1", "0", "X", "9", "8", "7", "6", "5", "4", "3", "2"]
        var sum = 0
        for i in 0..<17 {
            guard let digit = chars[i].wholeNumberValue else { return false }
            sum += digit * weights[i]
        }
        return checkChars[sum % 11] == chars[17]
    }

    // MARK: - 4. Bank & Credit Card Numbers

    private static let bankCardRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(?:[3-6]\d{3}(?:[\s\-]?\d{4}){3}(?:[\s\-]?\d{1,3})?)(?!\d)"#
    )

    private static func detectBankCards(in line: String) -> [SensitiveTextSpan] {
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
        return bankCardRegex.matches(in: line, range: nsRange).compactMap { match in
            guard let range = Range(match.range, in: line) else { return nil }
            let raw = String(line[range])
            let digits = raw.filter(\.isNumber)
            guard (16...19).contains(digits.count) else { return nil }
            guard isValidLuhn(digits) || digits.hasPrefix("62") else { return nil }
            return SensitiveTextSpan(category: .bankCard, range: range, matchedText: raw)
        }
    }

    private static func isValidLuhn(_ digits: String) -> Bool {
        var sum = 0
        let reversed = digits.reversed()
        for (idx, ch) in reversed.enumerated() {
            guard var val = ch.wholeNumberValue else { return false }
            if idx % 2 == 1 {
                val *= 2
                if val > 9 { val -= 9 }
            }
            sum += val
        }
        return sum % 10 == 0
    }

    // MARK: - 5. Phone Numbers (Mainland China + Formatted Global Numbers)

    private static let chinaPhoneRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(?:\+?86[\s\-]?)?1[3-9]\d[\s\-]?\d{4}[\s\-]?\d{4}(?!\d)"#
    )

    private static let intlPhoneRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(?:\+\d{1,3}[\s\-]?(?:\(\d{1,4}\)[\s\-]?|\d{1,4}[\s\-])\d{3,4}[\s\-]\d{3,4}|\(\d{3}\)[\s\-]?\d{3}[\s\-]\d{4}|(?:0[1-9]\d)[\-]\d{3,4}[\-]\d{4})(?!\d)"#
    )

    private static func detectPhoneNumbers(in line: String) -> [SensitiveTextSpan] {
        var spans: [SensitiveTextSpan] = []
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)

        for match in chinaPhoneRegex.matches(in: line, range: nsRange) {
            if let range = Range(match.range, in: line) {
                spans.append(SensitiveTextSpan(category: .phone, range: range, matchedText: String(line[range])))
            }
        }

        for match in intlPhoneRegex.matches(in: line, range: nsRange) {
            if let range = Range(match.range, in: line) {
                let raw = String(line[range])
                let digitCount = raw.filter(\.isNumber).count
                guard (9...15).contains(digitCount) else { continue }
                spans.append(SensitiveTextSpan(category: .phone, range: range, matchedText: raw))
            }
        }

        return spans
    }

    // MARK: - 6. Verification Codes / OTP (Single-Line & 2-Line Wrapped SMS)

    private static func detectVerificationCodes(in line: String, previousLineContext: String?) -> [SensitiveTextSpan] {
        guard line.count <= 260 else { return [] }

        let lineHasMarker = otpMarkers.contains { line.range(of: $0, options: .caseInsensitive) != nil }
        let prevHasMarker = previousLineContext.map { prev in
            otpMarkers.contains { prev.range(of: $0, options: .caseInsensitive) != nil }
        } ?? false

        guard lineHasMarker || prevHasMarker else { return [] }

        // Collect all standalone 4..8 ASCII digit spans
        var digitRanges: [Range<String.Index>] = []
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch.isASCII && ch.isNumber {
                let start = idx
                var count = 0
                while idx < line.endIndex && line[idx].isASCII && line[idx].isNumber {
                    idx = line.index(after: idx)
                    count += 1
                }
                if (4...8).contains(count) {
                    digitRanges.append(start..<idx)
                }
            } else {
                idx = line.index(after: idx)
            }
        }
        guard !digitRanges.isEmpty else { return [] }

        // If marker was on the previous OCR line, only redact when this line is clean/short (e.g. "482910" or "Code: 482910")
        if !lineHasMarker && prevHasMarker {
            let nonDigits = line.filter { !$0.isNumber && !$0.isWhitespace && !$0.isPunctuation }
            guard nonDigits.count <= 12 else { return [] }
        }

        var plausible: [Range<String.Index>] = []
        for range in digitRanges {
            var windowStart = range.lowerBound
            for _ in 0..<12 where windowStart > line.startIndex {
                windowStart = line.index(before: windowStart)
            }
            let prefix = String(line[windowStart..<range.lowerBound])
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":：为是-()（）[]【】")))
                .lowercased()
            let isNonOTPPrefix = nonOTPPrefixes.contains { prefix.hasSuffix($0) }

            var windowEnd = range.upperBound
            for _ in 0..<4 where windowEnd < line.endIndex {
                windowEnd = line.index(after: windowEnd)
            }
            let suffix = String(line[range.upperBound..<windowEnd]).trimmingCharacters(in: .whitespaces).lowercased()
            let isNonOTPSuffix = nonOTPSuffixes.contains { suffix.hasPrefix($0) }

            if !isNonOTPPrefix && !isNonOTPSuffix {
                plausible.append(range)
            }
        }

        return plausible.map { range in
            SensitiveTextSpan(category: .otp, range: range, matchedText: String(line[range]))
        }
    }

    // MARK: - 7. IPv4 Addresses

    private static let ipv4Regex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9.])(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?![0-9.])"#
    )

    private static func detectIPv4Addresses(in line: String) -> [SensitiveTextSpan] {
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
        return ipv4Regex.matches(in: line, range: nsRange).compactMap { match in
            guard let range = Range(match.range, in: line) else { return nil }
            let raw = String(line[range])
            if raw == "0.0.0.0" || raw == "255.255.255.255" {
                return nil
            }
            return SensitiveTextSpan(category: .ipAddress, range: range, matchedText: raw)
        }
    }

    // MARK: - Overlap Resolution

    private static func resolveOverlaps(_ entries: [(priority: Int, span: SensitiveTextSpan)]) -> [SensitiveTextSpan] {
        guard !entries.isEmpty else { return [] }
        let sorted = entries.sorted { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority > rhs.priority
            }
            return lhs.span.matchedText.count > rhs.span.matchedText.count
        }

        var accepted: [SensitiveTextSpan] = []
        for entry in sorted {
            let overlaps = accepted.contains { existing in
                entry.span.range.overlaps(existing.range)
            }
            if !overlaps {
                accepted.append(entry.span)
            }
        }
        return accepted.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
}
