import Foundation

/// High-precision, zero-backtracking detector for API keys, bearer tokens, private keys,
/// and labeled SMS/2FA verification codes so HoldV can mask them visually in the list,
/// Quick Peek, and Undo strip while still pasting the exact unmasked original on commit.
public enum SensitiveContentDetector {

    public struct Detection: Equatable, Sendable {
        public let label: String
        public let maskedDisplay: String

        public init(label: String, maskedDisplay: String) {
            self.label = label
            self.maskedDisplay = maskedDisplay
        }
    }

    /// Returns a privacy-safe single-line display title matching list row rendering
    /// (custom alias → masked credential/OTP display → localized image/files title → item title).
    public static func safeDisplayTitle(for item: ClipboardItem, maskSensitive: Bool) -> String {
        if let alias = item.customAlias?.trimmingCharacters(in: .whitespacesAndNewlines), !alias.isEmpty {
            return alias
        }
        if maskSensitive && (item.kind == .text || item.kind == .code || item.kind == .richText),
           let detection = detect(in: item.plainText) {
            return detection.maskedDisplay
        }
        switch item.kind {
        case .image:
            return L10n.imageTitle(width: item.imageWidth, height: item.imageHeight)
        case .file where item.filePaths.count > 1:
            return L10n.filesTitle(paths: item.filePaths)
        default:
            return item.title
        }
    }

    /// Returns a privacy-safe Undo banner description that never leaks masked credentials or OTP codes.
    public static func safeUndoDescription(for item: ClipboardItem, maskSensitive: Bool) -> String {
        if maskSensitive && (item.kind == .text || item.kind == .code || item.kind == .richText),
           let detection = detect(in: item.plainText) {
            return L10n.deletedSensitive(detection.label)
        }
        if let alias = item.customAlias?.trimmingCharacters(in: .whitespacesAndNewlines), !alias.isEmpty {
            return L10n.deletedNamed(alias)
        }
        return L10n.deletedNamed(item.title)
    }

    public static func detect(in raw: String) -> Detection? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6, trimmed.count <= 4096 else { return nil }

        // 1. PEM private keys
        if trimmed.contains("-----BEGIN ") && trimmed.contains("PRIVATE KEY-----") {
            return Detection(label: L10n.sensitivePrivateKey, maskedDisplay: "-----BEGIN PRIVATE KEY ••••••••-----")
        }

        // 2. Single-line tokens & API keys
        if !trimmed.contains(where: \.isNewline) {
            if let tokenDetection = detectSingleLineToken(trimmed) {
                return tokenDetection
            }
        }

        // 3. Explicit SMS / 2FA verification code messages (e.g. "尾号1234，您的验证码为 482910")
        if let otp = detectLabeledVerificationCode(trimmed) {
            return otp
        }

        return nil
    }

    private static func detectSingleLineToken(_ s: String) -> Detection? {
        // Bearer <token>
        if s.lowercased().hasPrefix("bearer ") {
            let token = String(s.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            if token.count >= 20 && !token.contains(where: \.isWhitespace) {
                return Detection(label: "Bearer Token", maskedDisplay: "Bearer \(maskToken(token, prefixKeep: 4, suffixKeep: 4))")
            }
        }

        guard !s.contains(where: \.isWhitespace) else { return nil }

        let prefixRules: [(prefix: String, minLen: Int, label: String, keep: Int)] = [
            ("sk-proj-", 28, "API Key", 8),
            ("sk-ant-", 28, "API Key", 7),
            ("sk-live-", 24, "API Key", 8),
            ("sk_live_", 24, "Stripe Key", 8),
            ("rk_live_", 24, "Stripe Key", 8),
            ("sk-", 24, "API Key", 5),
            ("github_pat_", 32, "GitHub Token", 11),
            ("ghp_", 28, "GitHub Token", 4),
            ("gho_", 28, "GitHub Token", 4),
            ("ghu_", 28, "GitHub Token", 4),
            ("ghs_", 28, "GitHub Token", 4),
            ("xoxb-", 24, "Slack Token", 5),
            ("xoxp-", 24, "Slack Token", 5),
            ("AIza", 35, "Google API Key", 6),
            ("hf_", 24, "HF Token", 4),
            ("npm_", 28, "npm Token", 4)
        ]

        for rule in prefixRules {
            if s.hasPrefix(rule.prefix) && s.count >= rule.minLen {
                return Detection(
                    label: rule.label,
                    maskedDisplay: maskToken(s, prefixKeep: rule.keep, suffixKeep: 4)
                )
            }
        }

        // AWS Access Key ID: AKIA/ASIA + 16 uppercase alphanumeric chars
        if s.count == 20 && (s.hasPrefix("AKIA") || s.hasPrefix("ASIA")) {
            let tail = s.dropFirst(4)
            if tail.allSatisfy({ ($0.isASCII && $0.isUppercase) || $0.isNumber }) {
                return Detection(
                    label: "AWS Key",
                    maskedDisplay: maskToken(s, prefixKeep: 4, suffixKeep: 4)
                )
            }
        }

        return nil
    }

    private struct DigitCandidate {
        let range: Range<String.Index>
        let isNonOTP: Bool
    }

    private static func detectLabeledVerificationCode(_ text: String) -> Detection? {
        guard text.count <= 260 else { return nil }

        let markers = [
            "验证码", "校验码", "动态码", "确认码", "登录码",
            "verification code", "security code", "one-time code", "otp",
            "認証コード", "確認コード", "ワンタイムパスワード",
            "인증번호", "인증 코드", "보안 코드",
            "código de verificación", "código de seguridad", "código de acceso"
        ]
        let nonOTPPrefixes = ["尾号", "卡号", "账号", "手机号", "订单号", "流水号", "编号", "后四位", "后4位", "ending in", "last 4", "card", "order"]
        let nonOTPSuffixes = ["年", "元", "分钟", "小时", "秒", "天", "月", "日"]

        // Require at least one explicit verification-code marker in the message
        let hasMarker = markers.contains { marker in
            text.range(of: marker, options: .caseInsensitive) != nil
        }
        guard hasMarker else { return nil }

        // Collect all standalone 4..8 ASCII digit spans
        var digitRanges: [Range<String.Index>] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if ch.isASCII && ch.isNumber {
                let start = idx
                var count = 0
                while idx < text.endIndex && text[idx].isASCII && text[idx].isNumber {
                    idx = text.index(after: idx)
                    count += 1
                }
                if (4...8).contains(count) {
                    digitRanges.append(start..<idx)
                }
            } else {
                idx = text.index(after: idx)
            }
        }
        guard !digitRanges.isEmpty else { return nil }

        // Exclude ONLY candidates explicitly labeled as non-OTP (card/account tail, order number, date/amount/duration).
        // Mask EVERY remaining plausible candidate so carrier prefixes (e.g. "【10086】") or dual-OTP messages
        // can NEVER leave a real verification code exposed.
        let candidates: [DigitCandidate] = digitRanges.map { range in
            // Inspect up to 12 characters immediately preceding the digits
            var windowStart = range.lowerBound
            for _ in 0..<12 where windowStart > text.startIndex {
                windowStart = text.index(before: windowStart)
            }
            let immediatePrefix = String(text[windowStart..<range.lowerBound])
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":：为是-()（）[]【】")))
                .lowercased()
            let hasNonOTPPrefix = nonOTPPrefixes.contains(where: { immediatePrefix.hasSuffix($0) })

            // Inspect up to 4 characters immediately following the digits (e.g. "2026年", "1000元")
            var windowEnd = range.upperBound
            for _ in 0..<4 where windowEnd < text.endIndex {
                windowEnd = text.index(after: windowEnd)
            }
            let immediateSuffix = String(text[range.upperBound..<windowEnd])
                .trimmingCharacters(in: .whitespaces)
            let hasNonOTPSuffix = nonOTPSuffixes.contains(where: { immediateSuffix.hasPrefix($0) })

            return DigitCandidate(
                range: range,
                isNonOTP: hasNonOTPPrefix || hasNonOTPSuffix
            )
        }

        let plausible = candidates.filter { !$0.isNonOTP }
        let rangesToMask = plausible.isEmpty ? candidates.map(\.range) : plausible.map(\.range)

        // Apply masks from right to left so String.Index values stay valid
        var masked = text
        for range in rangesToMask.sorted(by: { $0.lowerBound > $1.lowerBound }) {
            let len = masked.distance(from: range.lowerBound, to: range.upperBound)
            masked.replaceSubrange(range, with: String(repeating: "•", count: len))
        }
        return Detection(label: L10n.sensitiveVerificationCode, maskedDisplay: masked)
    }

    private static func maskToken(_ s: String, prefixKeep: Int, suffixKeep: Int) -> String {
        guard s.count > prefixKeep + suffixKeep + 2 else {
            return String(repeating: "•", count: max(6, s.count))
        }
        let head = s.prefix(prefixKeep)
        let tail = s.suffix(suffixKeep)
        return "\(head)••••\(tail)"
    }
}
