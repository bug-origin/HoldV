import Foundation

/// Concrete UI languages supported by HoldV.
public enum ResolvedLanguage: String, Codable, Sendable, CaseIterable, Hashable {
    case en = "en"
    case zhHans = "zh-Hans"
    case ja = "ja"
    case ko = "ko"
    case es = "es"

    /// Native self-name shown in pickers so users can always recognize their own language.
    public var nativeName: String {
        switch self {
        case .en: "English"
        case .zhHans: "简体中文"
        case .ja: "日本語"
        case .ko: "한국어"
        case .es: "Español"
        }
    }

    public var localeIdentifier: String {
        switch self {
        case .en: "en_US"
        case .zhHans: "zh_Hans_CN"
        case .ja: "ja_JP"
        case .ko: "ko_KR"
        case .es: "es_ES"
        }
    }
}

/// User-facing language preference persisted in `AppPreferences` (defaults to `.system`).
public enum AppLanguage: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case system = "system"
    case en = "en"
    case zhHans = "zh-Hans"
    case ja = "ja"
    case ko = "ko"
    case es = "es"

    public var id: String { rawValue }

    /// Resolves macOS preferred languages in priority order to the closest supported language,
    /// falling back cleanly to English when none of the 5 supported languages match.
    public static func resolveSystemLanguage(
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> ResolvedLanguage {
        for raw in preferredLanguages {
            let normalized = raw.lowercased().replacingOccurrences(of: "_", with: "-")
            if normalized == "zh" || normalized.hasPrefix("zh-") {
                return .zhHans
            }
            if normalized == "ja" || normalized.hasPrefix("ja-") {
                return .ja
            }
            if normalized == "ko" || normalized.hasPrefix("ko-") {
                return .ko
            }
            if normalized == "es" || normalized.hasPrefix("es-") {
                return .es
            }
            if normalized == "en" || normalized.hasPrefix("en-") {
                return .en
            }
        }
        return .en
    }

    public func resolved(preferredLanguages: [String] = Locale.preferredLanguages) -> ResolvedLanguage {
        switch self {
        case .system:
            Self.resolveSystemLanguage(preferredLanguages: preferredLanguages)
        case .en:
            .en
        case .zhHans:
            .zhHans
        case .ja:
            .ja
        case .ko:
            .ko
        case .es:
            .es
        }
    }

    /// Label displayed in Settings language selector.
    /// Fixed languages always display their native self-name; `.system` shows localized "Follow System"
    /// plus the active system language in parentheses for immediate clarity.
    public var pickerDisplayName: String {
        switch self {
        case .system:
            let detected = Self.resolveSystemLanguage()
            return L10n.pick(
                zh: "跟随系统（\(detected.nativeName)）",
                en: "Follow System (\(detected.nativeName))",
                ja: "システムに従う（\(detected.nativeName)）",
                ko: "시스템 설정 따르기 (\(detected.nativeName))",
                es: "Seguir al sistema (\(detected.nativeName))"
            )
        case .en:
            return ResolvedLanguage.en.nativeName
        case .zhHans:
            return ResolvedLanguage.zhHans.nativeName
        case .ja:
            return ResolvedLanguage.ja.nativeName
        case .ko:
            return ResolvedLanguage.ko.nativeName
        case .es:
            return ResolvedLanguage.es.nativeName
        }
    }
}

/// Zero-dependency, thread-safe localization hub shared across `HoldVCore` and `HoldV`.
/// Supports instant live language switching without app restart and task-local isolation for parallel tests.
public enum L10n {
    private final class LanguageStore: @unchecked Sendable {
        private let lock = NSLock()
        private var preference: AppLanguage = .system

        func get() -> AppLanguage {
            lock.withLock { preference }
        }

        func set(_ newValue: AppLanguage) {
            lock.withLock { preference = newValue }
        }
    }

    private static let store = LanguageStore()

    /// Task-local override used in tests or scoped formatting without mutating global app state.
    @TaskLocal public static var taskLanguageOverride: ResolvedLanguage?

    public static var currentPreference: AppLanguage {
        store.get()
    }

    public static func setPreference(_ preference: AppLanguage) {
        store.set(preference)
    }

    public static var resolved: ResolvedLanguage {
        if let override = taskLanguageOverride {
            return override
        }
        return store.get().resolved()
    }

    /// Executes `operation` with a scoped language override isolated to the current task.
    public static func withLanguage<T>(
        _ language: ResolvedLanguage,
        operation: () throws -> T
    ) rethrows -> T {
        try $taskLanguageOverride.withValue(language, operation: operation)
    }

    /// Compile-time exhaustive 5-language picker so no string can ever miss a translation.
    @inline(__always)
    public static func pick(
        zh: String,
        en: String,
        ja: String,
        ko: String,
        es: String
    ) -> String {
        switch resolved {
        case .zhHans: zh
        case .en: en
        case .ja: ja
        case .ko: ko
        case .es: es
        }
    }

    // MARK: - Shared Formatting Helpers

    public static func itemCount(_ count: Int) -> String {
        pick(
            zh: "\(count) 个项目",
            en: count == 1 ? "1 item" : "\(count) items",
            ja: "\(count) 項目",
            ko: "\(count)개 항목",
            es: count == 1 ? "1 elemento" : "\(count) elementos"
        )
    }

    public static func shortItemCount(_ count: Int) -> String {
        pick(
            zh: "\(count) 项",
            en: count == 1 ? "1 item" : "\(count) items",
            ja: "\(count) 件",
            ko: "\(count)개",
            es: count == 1 ? "1 elem." : "\(count) elems."
        )
    }

    public static func charCount(_ count: Int) -> String {
        pick(
            zh: "\(count) 字",
            en: count == 1 ? "1 char" : "\(count) chars",
            ja: "\(count) 文字",
            ko: "\(count)자",
            es: count == 1 ? "1 car." : "\(count) cars."
        )
    }

    public static func lineCount(_ count: Int) -> String {
        pick(
            zh: "\(count) 行",
            en: count == 1 ? "1 line" : "\(count) lines",
            ja: "\(count) 行",
            ko: "\(count)줄",
            es: count == 1 ? "1 línea" : "\(count) líneas"
        )
    }

    public static func columnCount(_ count: Int) -> String {
        pick(
            zh: "\(count) 列",
            en: count == 1 ? "1 col" : "\(count) cols",
            ja: "\(count) 列",
            ko: "\(count)열",
            es: count == 1 ? "1 col." : "\(count) cols."
        )
    }

    public static var clipboardImage: String {
        pick(
            zh: "剪贴板图片",
            en: "Clipboard Image",
            ja: "クリップボード画像",
            ko: "클립보드 이미지",
            es: "Imagen del portapapeles"
        )
    }

    public static func imageTitle(width: Int?, height: Int?) -> String {
        guard let w = width, let h = height, w > 0, h > 0 else {
            return clipboardImage
        }
        let prefix = pick(zh: "图片", en: "Image", ja: "画像", ko: "이미지", es: "Imagen")
        return "\(prefix) \(w)×\(h)"
    }

    public static func filesTitle(paths: [String]) -> String {
        guard let first = paths.first else {
            return pick(zh: "空文件", en: "Empty File", ja: "空のファイル", ko: "빈 파일", es: "Archivo vacío")
        }
        let firstName = URL(fileURLWithPath: first).lastPathComponent
        if paths.count == 1 {
            return firstName
        }
        return pick(
            zh: "\(firstName) 等 \(paths.count) 个项目",
            en: "\(firstName) and \(paths.count - 1) more",
            ja: "\(firstName) ほか \(paths.count - 1) 項目",
            ko: "\(firstName) 외 \(paths.count - 1)개",
            es: "\(firstName) y \(paths.count - 1) más"
        )
    }

    public static func relativeTime(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 15 {
            return pick(zh: "刚刚", en: "Just now", ja: "たった今", ko: "방금", es: "Ahora")
        }
        if elapsed < 60 {
            let s = Int(elapsed)
            return pick(
                zh: "\(s)秒前",
                en: "\(s)s ago",
                ja: "\(s)秒前",
                ko: "\(s)초 전",
                es: "hace \(s) s"
            )
        }
        if elapsed < 3600 {
            let m = Int(elapsed / 60)
            return pick(
                zh: "\(m)分钟前",
                en: "\(m)m ago",
                ja: "\(m)分前",
                ko: "\(m)분 전",
                es: "hace \(m) min"
            )
        }
        if elapsed < 86_400 {
            let h = Int(elapsed / 3600)
            return pick(
                zh: "\(h)小时前",
                en: "\(h)h ago",
                ja: "\(h)時間前",
                ko: "\(h)시간 전",
                es: "hace \(h) h"
            )
        }

        let timeDF = DateFormatter()
        timeDF.locale = Locale(identifier: "en_US_POSIX")
        timeDF.dateFormat = "HH:mm"
        let hm = timeDF.string(from: date)

        if calendar.isDateInYesterday(date) {
            return pick(
                zh: "昨天 \(hm)",
                en: "Yesterday \(hm)",
                ja: "昨日 \(hm)",
                ko: "어제 \(hm)",
                es: "Ayer \(hm)"
            )
        }

        let dateDF = DateFormatter()
        let lang = resolved
        dateDF.locale = Locale(identifier: lang.localeIdentifier)
        switch lang {
        case .zhHans, .ja:
            dateDF.dateFormat = "M月d日 HH:mm"
        case .ko:
            dateDF.dateFormat = "M월 d일 HH:mm"
        case .en:
            dateDF.dateFormat = "MMM d, HH:mm"
        case .es:
            dateDF.dateFormat = "d MMM, HH:mm"
        }
        return dateDF.string(from: date)
    }

    public static var sensitivePrivateKey: String {
        pick(
            zh: "私钥",
            en: "Private Key",
            ja: "秘密鍵",
            ko: "개인 키",
            es: "Clave privada"
        )
    }

    public static var sensitiveVerificationCode: String {
        pick(
            zh: "验证码",
            en: "Verification Code",
            ja: "認証コード",
            ko: "인증번호",
            es: "Código de verificación"
        )
    }

    public static func deletedSensitive(_ label: String) -> String {
        pick(
            zh: "已删除\(label)",
            en: "Deleted \(label)",
            ja: "\(label)を削除しました",
            ko: "\(label) 삭제됨",
            es: "\(label) eliminado"
        )
    }

    public static func deletedNamed(_ name: String) -> String {
        pick(
            zh: "已删除「\(name)」",
            en: "Deleted \"\(name)\"",
            ja: "「\(name)」を削除しました",
            ko: "'\(name)' 삭제됨",
            es: "Eliminado «\(name)»"
        )
    }
}
