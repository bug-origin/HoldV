import Foundation
import os

/// Concrete UI languages supported by HoldV (English & Simplified Chinese).
public enum ResolvedLanguage: String, Codable, Sendable, CaseIterable, Hashable {
    case en = "en"
    case zhHans = "zh-Hans"

    /// Native self-name shown in pickers so users can always recognize their own language.
    public var nativeName: String {
        switch self {
        case .en: "English"
        case .zhHans: "简体中文"
        }
    }

    public var localeIdentifier: String {
        switch self {
        case .en: "en_US"
        case .zhHans: "zh_Hans_CN"
        }
    }
}

/// User-facing language preference persisted in `AppPreferences` (defaults to `.system`).
public enum AppLanguage: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case system = "system"
    case en = "en"
    case zhHans = "zh-Hans"

    public var id: String { rawValue }

    /// Backward-compatible decoding so legacy saved preferences (e.g. `"ja"`, `"ko"`, `"es"`)
    /// gracefully fall back to `.system` instead of failing to decode `AppPreferences`.
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "system"
        self = AppLanguage(rawValue: raw) ?? .system
    }

    /// Resolves macOS preferred languages in priority order to the closest supported language,
    /// falling back cleanly to English when neither Chinese nor English matches.
    public static func resolveSystemLanguage(
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> ResolvedLanguage {
        for raw in preferredLanguages {
            let normalized = raw.lowercased().replacingOccurrences(of: "_", with: "-")
            if normalized == "zh" || normalized.hasPrefix("zh-") {
                return .zhHans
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
        }
    }

    /// Label displayed in Settings language selector.
    /// Fixed languages always display their native self-name; `.system` shows localized "Follow System"
    /// plus the active system language in parentheses for immediate clarity.
    public var pickerDisplayName: String {
        switch self {
        case .system:
            let detected = L10n.resolvedSystemLanguage
            return L10n.pick(
                zh: "跟随系统（\(detected.nativeName)）",
                en: "Follow System (\(detected.nativeName))"
            )
        case .en:
            return ResolvedLanguage.en.nativeName
        case .zhHans:
            return ResolvedLanguage.zhHans.nativeName
        }
    }
}

/// Zero-dependency, thread-safe localization hub shared across `HoldVCore` and `HoldV`.
/// Supports instant live language switching without app restart and task-local isolation for parallel tests.
public enum L10n {
    private struct LanguageState: Sendable {
        var preference: AppLanguage
        var systemResolved: ResolvedLanguage
        var effective: ResolvedLanguage
    }

    private final class LanguageStore: @unchecked Sendable {
        private let lock: OSAllocatedUnfairLock<LanguageState>
        private var localeObserver: NSObjectProtocol?

        init() {
            let sys = AppLanguage.resolveSystemLanguage()
            self.lock = OSAllocatedUnfairLock(
                initialState: LanguageState(
                    preference: .system,
                    systemResolved: sys,
                    effective: sys
                )
            )
            self.localeObserver = NotificationCenter.default.addObserver(
                forName: NSLocale.currentLocaleDidChangeNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.refreshSystemLanguage()
            }
        }

        deinit {
            if let localeObserver {
                NotificationCenter.default.removeObserver(localeObserver)
            }
        }

        @inline(__always)
        func preference() -> AppLanguage {
            lock.withLock { $0.preference }
        }

        @inline(__always)
        func systemResolved() -> ResolvedLanguage {
            lock.withLock { $0.systemResolved }
        }

        @inline(__always)
        func effectiveResolved() -> ResolvedLanguage {
            lock.withLock { $0.effective }
        }

        func set(_ newValue: AppLanguage) {
            lock.withLock { state in
                state.preference = newValue
                switch newValue {
                case .system:
                    state.effective = state.systemResolved
                case .en:
                    state.effective = .en
                case .zhHans:
                    state.effective = .zhHans
                }
            }
        }

        func refreshSystemLanguage() {
            let sys = AppLanguage.resolveSystemLanguage()
            lock.withLock { state in
                state.systemResolved = sys
                if state.preference == .system {
                    state.effective = sys
                }
            }
        }
    }

    private static let store = LanguageStore()

    /// Task-local override used in tests or scoped formatting without mutating global app state.
    @TaskLocal public static var taskLanguageOverride: ResolvedLanguage?

    public static var currentPreference: AppLanguage {
        store.preference()
    }

    public static var resolvedSystemLanguage: ResolvedLanguage {
        store.systemResolved()
    }

    public static func setPreference(_ preference: AppLanguage) {
        store.set(preference)
    }

    @inline(__always)
    public static var resolved: ResolvedLanguage {
        if let override = taskLanguageOverride {
            return override
        }
        return store.effectiveResolved()
    }

    /// Executes `operation` with a scoped language override isolated to the current task.
    public static func withLanguage<T>(
        _ language: ResolvedLanguage,
        operation: () throws -> T
    ) rethrows -> T {
        try $taskLanguageOverride.withValue(language, operation: operation)
    }

    /// Compile-time exhaustive bilingual picker (Simplified Chinese & English).
    /// Lazily evaluates only the active language branch via `@autoclosure` to avoid double allocations.
    @inline(__always)
    public static func pick(
        zh: @autoclosure () -> String,
        en: @autoclosure () -> String
    ) -> String {
        switch resolved {
        case .zhHans: zh()
        case .en: en()
        }
    }

    // MARK: - Shared Formatting Helpers

    public static func itemCount(_ count: Int) -> String {
        pick(
            zh: "\(count) 个项目",
            en: count == 1 ? "1 item" : "\(count) items"
        )
    }

    public static func shortItemCount(_ count: Int) -> String {
        pick(
            zh: "\(count) 项",
            en: count == 1 ? "1 item" : "\(count) items"
        )
    }

    public static func charCount(_ count: Int) -> String {
        pick(
            zh: "\(count) 字",
            en: count == 1 ? "1 char" : "\(count) chars"
        )
    }

    public static func lineCount(_ count: Int) -> String {
        pick(
            zh: "\(count) 行",
            en: count == 1 ? "1 line" : "\(count) lines"
        )
    }

    public static func columnCount(_ count: Int) -> String {
        pick(
            zh: "\(count) 列",
            en: count == 1 ? "1 col" : "\(count) cols"
        )
    }

    public static var clipboardImage: String {
        pick(
            zh: "剪贴板图片",
            en: "Clipboard Image"
        )
    }

    public static func imageTitle(width: Int?, height: Int?) -> String {
        guard let w = width, let h = height, w > 0, h > 0 else {
            return clipboardImage
        }
        let prefix = pick(zh: "图片", en: "Image")
        return "\(prefix) \(w)×\(h)"
    }

    public static func filesTitle(paths: [String]) -> String {
        guard let first = paths.first else {
            return pick(zh: "空文件", en: "Empty File")
        }
        let firstName = URL(fileURLWithPath: first).lastPathComponent
        if paths.count == 1 {
            return firstName
        }
        return pick(
            zh: "\(firstName) 等 \(paths.count) 个项目",
            en: "\(firstName) and \(paths.count - 1) more"
        )
    }

    public static func relativeTime(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 15 {
            return pick(zh: "刚刚", en: "Just now")
        }
        if elapsed < 60 {
            let s = Int(elapsed)
            return pick(
                zh: "\(s)秒前",
                en: "\(s)s ago"
            )
        }
        if elapsed < 3600 {
            let m = Int(elapsed / 60)
            return pick(
                zh: "\(m)分钟前",
                en: "\(m)m ago"
            )
        }
        if elapsed < 86_400 {
            let h = Int(elapsed / 3600)
            return pick(
                zh: "\(h)小时前",
                en: "\(h)h ago"
            )
        }

        let hm = CachedDateFormatters.shared.hourMinute(from: date)

        if calendar.isDateInYesterday(date) {
            return pick(
                zh: "昨天 \(hm)",
                en: "Yesterday \(hm)"
            )
        }

        return CachedDateFormatters.shared.monthDayHourMinute(from: date, language: resolved)
    }

    private final class CachedDateFormatters: @unchecked Sendable {
        static let shared = CachedDateFormatters()

        private let lock = NSLock()
        private let hmFormatter: DateFormatter = {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "HH:mm"
            return df
        }()
        private var monthDayFormatters: [ResolvedLanguage: DateFormatter] = [:]

        func hourMinute(from date: Date) -> String {
            lock.withLock { hmFormatter.string(from: date) }
        }

        func monthDayHourMinute(from date: Date, language: ResolvedLanguage) -> String {
            lock.withLock {
                if let cached = monthDayFormatters[language] {
                    return cached.string(from: date)
                }
                let df = DateFormatter()
                df.locale = Locale(identifier: language.localeIdentifier)
                switch language {
                case .zhHans:
                    df.dateFormat = "M月d日 HH:mm"
                case .en:
                    df.dateFormat = "MMM d, HH:mm"
                }
                monthDayFormatters[language] = df
                return df.string(from: date)
            }
        }
    }

    public static var sensitivePrivateKey: String {
        pick(
            zh: "私钥",
            en: "Private Key"
        )
    }

    public static var sensitiveVerificationCode: String {
        pick(
            zh: "验证码",
            en: "Verification Code"
        )
    }

    public static func deletedSensitive(_ label: String) -> String {
        pick(
            zh: "已删除\(label)",
            en: "Deleted \(label)"
        )
    }

    public static func deletedNamed(_ name: String) -> String {
        pick(
            zh: "已删除「\(name)」",
            en: "Deleted \"\(name)\""
        )
    }
}
