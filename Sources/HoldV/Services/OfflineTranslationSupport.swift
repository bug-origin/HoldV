import AppKit
import Foundation
import HoldVCore
import NaturalLanguage
import SwiftUI
#if canImport(Translation)
import Translation
#endif

/// Detected natural-language candidate eligible for macOS 15+ 100% offline on-device Translation.
struct OfflineTranslationPlan: Equatable, Sendable {
    let sourceCode: String
    let targetCode: String
    let buttonTitle: String
    let targetDisplayName: String
}

/// Pure-local `NaturalLanguage` detector + bounded in-memory translation cache so hovering back
/// onto a previously translated clipboard item renders instantaneously (`0ms`) even in Airplane Mode.
final class OfflineTranslationHelper {
    static let shared = OfflineTranslationHelper()

    private var cache: [String: String] = [:]

    private init() {}

    /// Whether the current macOS runtime supports native on-device `Translation.framework` (macOS 15+).
    static var isSystemTranslationAvailable: Bool {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            return true
        }
        #endif
        return false
    }

    func cachedTranslation(itemID: UUID, targetCode: String) -> String? {
        cache["\(itemID.uuidString):\(targetCode)"]
    }

    func storeTranslation(_ text: String, itemID: UUID, targetCode: String) {
        if cache.count >= 40 {
            cache.removeAll(keepingCapacity: true)
        }
        cache["\(itemID.uuidString):\(targetCode)"] = text
    }

    /// Evaluates whether a clipboard text item is good natural prose/docs/errors for 1-click offline translation.
    /// Excludes pure URLs, hex colors, raw JSON, UUIDs, and short 1-char symbols.
    static func plan(for text: String, kind: ContentKind) -> OfflineTranslationPlan? {
        guard isSystemTranslationAvailable else { return nil }
        guard kind == .text || kind == .richText || kind == .code else { return nil }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, trimmed.count <= 2400 else { return nil }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") { return nil }
        if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") { return nil }
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") { return nil }

        // Require meaningful letters / CJK characters (avoid pure numbers, math, or punctuation)
        let letterCount = trimmed.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard letterCount >= 3 else { return nil }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(trimmed.prefix(400)))
        guard let dominant = recognizer.dominantLanguage, dominant != .undetermined else {
            return nil
        }

        let sourceCode = canonicalLanguageCode(from: dominant)
        guard supportedOfflineCodes.contains(sourceCode) else { return nil }

        // Pick user's native target language (or flip to English when text is already in user's native language)
        let homeCode: String = switch L10n.resolved {
        case .zhHans: "zh-Hans"
        case .en: "en"
        case .ja: "ja"
        case .ko: "ko"
        case .es: "es"
        }

        let isSourceChinese = sourceCode.hasPrefix("zh")
        let isHomeChinese = homeCode.hasPrefix("zh")
        let targetCode: String
        if (isSourceChinese && isHomeChinese) || sourceCode == homeCode {
            targetCode = (homeCode == "en") ? "zh-Hans" : "en"
        } else {
            targetCode = homeCode
        }

        let targetName = localizedTargetName(for: targetCode)
        let title = L10n.pick(
            zh: "离线译为\(targetName)",
            en: "Translate → \(targetName)",
            ja: "\(targetName)にオフライン翻訳",
            ko: "\(targetName) 오프라인 번역",
            es: "Traducir → \(targetName)"
        )
        return OfflineTranslationPlan(
            sourceCode: sourceCode,
            targetCode: targetCode,
            buttonTitle: title,
            targetDisplayName: targetName
        )
    }

    private static let supportedOfflineCodes: Set<String> = [
        "en", "zh-Hans", "zh-Hant", "ja", "ko", "es", "fr", "de", "it", "pt", "ru",
        "ar", "nl", "pl", "tr", "vi", "th", "id", "uk", "hi"
    ]

    private static func canonicalLanguageCode(from nl: NLLanguage) -> String {
        switch nl {
        case .simplifiedChinese: "zh-Hans"
        case .traditionalChinese: "zh-Hant"
        case .english: "en"
        case .japanese: "ja"
        case .korean: "ko"
        case .spanish: "es"
        case .french: "fr"
        case .german: "de"
        case .italian: "it"
        case .portuguese: "pt"
        case .russian: "ru"
        case .arabic: "ar"
        case .dutch: "nl"
        case .polish: "pl"
        case .turkish: "tr"
        case .vietnamese: "vi"
        case .thai: "th"
        case .indonesian: "id"
        case .ukrainian: "uk"
        case .hindi: "hi"
        default: nl.rawValue
        }
    }

    private static func localizedTargetName(for code: String) -> String {
        switch code {
        case "zh-Hans":
            L10n.pick(zh: "中文", en: "Chinese", ja: "中国語", ko: "중국어", es: "Chino")
        case "en":
            L10n.pick(zh: "英文", en: "English", ja: "英語", ko: "영어", es: "Inglés")
        case "ja":
            L10n.pick(zh: "日文", en: "Japanese", ja: "日本語", ko: "일본어", es: "Japonés")
        case "ko":
            L10n.pick(zh: "韩文", en: "Korean", ja: "韓国語", ko: "한국어", es: "Coreano")
        case "es":
            L10n.pick(zh: "西语", en: "Spanish", ja: "スペイン語", ko: "스페인어", es: "Español")
        default:
            code.uppercased()
        }
    }
}

/// Compact top Live Smart Chips row docked inside `AnalyzedTextPeekView` (only shown for math/unit/timezone/currency).
struct LiveSmartChipsStripView: View {
    let appState: AppState
    let chips: [LiveSmartChip]
    let isDark: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(chips) { chip in
                    LiveSmartChipPillButton(chip: chip, isDark: isDark) {
                        appState.pasteCustomText(chip.pasteValue, label: chip.displayText)
                    }
                }
            }
        }
    }
}

private struct LiveSmartChipPillButton: View {
    let chip: LiveSmartChip
    let isDark: Bool
    let action: () -> Void

    private var accent: Color {
        switch chip.kind {
        case .math: .indigo
        case .unit: .teal
        case .timezone: .blue
        case .currency: .orange
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                Image(systemName: chip.symbolName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(accent)
                Text(chip.displayText)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary.opacity(0.94))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8.5)
            .padding(.vertical, 4)
            .background {
                Capsule()
                    .fill(accent.opacity(isDark ? 0.17 : 0.10))
                    .overlay {
                        Capsule()
                            .strokeBorder(accent.opacity(isDark ? 0.36 : 0.22), lineWidth: 0.7)
                    }
            }
        }
        .buttonStyle(.plain)
        .help(chip.detailHint)
    }
}

/// Compact bottom-right footer button for macOS 15+ native on-device offline translation,
/// matching the QR & Repeat footer icon language cleanly without taking vertical reading space.
struct OfflineTranslationFooterButton: View {
    let appState: AppState
    let item: ClipboardItem
    let plan: OfflineTranslationPlan

    @Binding var translatedText: String?
    @Binding var isTranslating: Bool
    @Binding var translationError: String?
    let onBeforeTranslate: () -> Void

    var body: some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            OfflineTranslationFooterButtonMac15(
                appState: appState,
                item: item,
                plan: plan,
                translatedText: $translatedText,
                isTranslating: $isTranslating,
                translationError: $translationError,
                onBeforeTranslate: onBeforeTranslate
            )
        }
        #endif
    }
}

#if canImport(Translation)
@available(macOS 15.0, *)
private struct OfflineTranslationFooterButtonMac15: View {
    let appState: AppState
    let item: ClipboardItem
    let plan: OfflineTranslationPlan

    @Binding var translatedText: String?
    @Binding var isTranslating: Bool
    @Binding var translationError: String?
    let onBeforeTranslate: () -> Void

    @State private var translationConfig: TranslationSession.Configuration?

    private var isActive: Bool {
        translatedText != nil || isTranslating
    }

    var body: some View {
        Button {
            if translatedText != nil {
                withAnimation(.easeOut(duration: 0.14)) {
                    translatedText = nil
                    translationError = nil
                    appState.activeTextTranslationOverride = nil
                }
            } else {
                onBeforeTranslate()
                triggerOfflineTranslation()
            }
        } label: {
            Image(systemName: "translate")
                .font(.system(size: 11, weight: .medium))
                .symbolEffect(.pulse, isActive: isTranslating)
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary.opacity(0.72))
                .frame(width: 20, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isTranslating)
        .help(
            translatedText != nil
                ? L10n.pick(zh: "返回原文预览 (Esc)", en: "Back to original (Esc)", ja: "原文に戻る (Esc)", ko: "원문으로 돌아가기 (Esc)", es: "Volver al original (Esc)")
                : "\(plan.buttonTitle) · \(L10n.pick(zh: "离线断网可用", en: "Offline on-device", ja: "オフライン対応", ko: "오프라인 지원", es: "Sin conexión"))"
        )
        .translationTask(
            translationConfig,
            action: Self.makeTranslationHandler(
                targetItemID: item.id,
                sourceText: item.plainText.trimmingCharacters(in: .whitespacesAndNewlines),
                targetCode: plan.targetCode,
                onSuccess: { targetItemID, targetCode, output in
                    guard item.id == targetItemID else { return }
                    OfflineTranslationHelper.shared.storeTranslation(output, itemID: targetItemID, targetCode: targetCode)
                    withAnimation(.easeOut(duration: 0.16)) {
                        translatedText = output
                        isTranslating = false
                        translationError = nil
                    }
                    appState.activeTextTranslationOverride = ActiveTextTranslationOverride(
                        itemID: targetItemID,
                        translatedText: output
                    )
                    Haptics.tap(enabled: appState.preferences.playHapticFeedback)
                },
                onFailure: { targetItemID in
                    guard item.id == targetItemID else { return }
                    isTranslating = false
                    translationError = L10n.pick(
                        zh: "请先在「系统设置 → 通用 → 语言与地区 → 翻译语言」下载离线语言包",
                        en: "Download offline language pack in System Settings → General → Language & Region → Translation Languages",
                        ja: "「システム設定 → 一般 → 言語と地域 → 翻訳言語」でオフラインパックをダウンロードしてください",
                        ko: "'시스템 설정 → 일반 → 언어 및 지역 → 번역 언어'에서 오프라인 언어 팩을 다운로드하세요",
                        es: "Descarga el paquete en Ajustes del Sistema → General → Idioma y región → Idiomas de traducción"
                    )
                }
            )
        )
        .onChange(of: item.id) { _, _ in
            translationConfig = nil
        }
    }

    private nonisolated static func makeTranslationHandler(
        targetItemID: UUID,
        sourceText: String,
        targetCode: String?,
        onSuccess: @escaping @MainActor (UUID, String, String) -> Void,
        onFailure: @escaping @MainActor (UUID) -> Void
    ) -> (TranslationSession) async -> Void {
        { session in
            guard let targetCode else { return }
            do {
                let response = try await session.translate(sourceText)
                await onSuccess(targetItemID, targetCode, response.targetText)
            } catch {
                await onFailure(targetItemID)
            }
        }
    }

    private func triggerOfflineTranslation() {
        translationError = nil
        if let cached = OfflineTranslationHelper.shared.cachedTranslation(itemID: item.id, targetCode: plan.targetCode) {
            withAnimation(.easeOut(duration: 0.15)) {
                translatedText = cached
            }
            appState.activeTextTranslationOverride = ActiveTextTranslationOverride(
                itemID: item.id,
                translatedText: cached
            )
            Haptics.tap(enabled: appState.preferences.playHapticFeedback)
            return
        }

        isTranslating = true
        let src = Locale.Language(identifier: plan.sourceCode)
        let tgt = Locale.Language(identifier: plan.targetCode)
        if translationConfig == nil {
            translationConfig = TranslationSession.Configuration(source: src, target: tgt)
        } else {
            translationConfig?.source = src
            translationConfig?.target = tgt
            translationConfig?.invalidate()
        }
    }
}
#endif
