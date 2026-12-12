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
    /// Reused `@MainActor` recognizer eliminating per-clip `NLLanguageRecognizer` CoreNLP allocation overhead.
    private static let sharedRecognizer = NLLanguageRecognizer()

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

    /// Resolves the natural text to translate for a clipboard item (body text for text/code items,
    /// or extracted Office/RTF/PDF/Vision OCR text for images and document files).
    static func translatableSourceText(for item: ClipboardItem) -> String {
        if item.kind == .file,
           let path = item.singleExistingFilePath,
           let richText = FilePreviewService.shared.cachedRichPreview(forPath: path)?.extractedDocumentText,
           !richText.isEmpty {
            return richText
        }
        if item.kind == .image || item.kind == .file {
            return (item.ocrText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return item.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Evaluates whether a clipboard text item (or extracted OCR text from an image/file) is good
    /// natural prose/docs/UI text for 1-click offline translation.
    /// Excludes pure URLs, hex colors, raw JSON, UUIDs, and short 1-char symbols.
    static func plan(for text: String, kind: ContentKind, isOCR: Bool = false) -> OfflineTranslationPlan? {
        guard isSystemTranslationAvailable else { return nil }
        if isOCR {
            guard kind == .image || kind == .file else { return nil }
        } else {
            guard kind == .text || kind == .richText || kind == .code else { return nil }
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxChars = isOCR ? 4000 : 2400
        guard trimmed.count >= 3, trimmed.count <= maxChars else { return nil }
        if !trimmed.contains("\n") && (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")) {
            return nil
        }
        if !isOCR {
            if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") { return nil }
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") { return nil }
        }

        // Require meaningful letters / CJK characters (avoid pure numbers, math, or punctuation)
        var letterCount = 0
        var cjkCount = 0
        var asciiLatinCount = 0
        for scalar in trimmed.prefix(400).unicodeScalars {
            let v = scalar.value
            if (v >= 0x4E00 && v <= 0x9FFF) || (v >= 0x3400 && v <= 0x4DBF) {
                cjkCount += 1
                letterCount += 1
            } else if (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) {
                asciiLatinCount += 1
                letterCount += 1
            } else if CharacterSet.letters.contains(scalar) {
                letterCount += 1
            }
        }
        guard letterCount >= 3 else { return nil }

        // ~20ns fast-path for clearly Chinese snippets; avoids NLLanguageRecognizer overhead completely.
        let sourceCode: String
        if cjkCount >= 3 && cjkCount * 5 >= letterCount {
            sourceCode = "zh-Hans"
        } else {
            let recognizer = sharedRecognizer
            recognizer.reset()
            recognizer.processString(String(trimmed.prefix(400)))
            if let dominant = recognizer.dominantLanguage, dominant != .undetermined {
                let code = canonicalLanguageCode(from: dominant)
                guard supportedOfflineCodes.contains(code) else { return nil }
                sourceCode = code
            } else if isOCR && asciiLatinCount >= 4 && cjkCount == 0 {
                // Short English UI labels / button screenshots often return `.undetermined` in CoreNLP
                sourceCode = "en"
            } else {
                return nil
            }
        }

        // Pick user's native target language (or flip to English when text is already in user's native language)
        let homeCode: String = switch L10n.resolved {
        case .zhHans: "zh-Hans"
        case .en: "en"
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
            zh: "译为\(targetName)",
            en: "Translate → \(targetName)"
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
            L10n.pick(zh: "中文", en: "Chinese")
        case "en":
            L10n.pick(zh: "英文", en: "English")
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
        case .cron: .purple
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
        .buttonStyle(HoldVTactileButtonStyle())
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
        .buttonStyle(HoldVTactileButtonStyle())
        .disabled(isTranslating)
        .help(
            translatedText != nil
                ? L10n.pick(zh: "返回原文 (Esc)", en: "Back to original (Esc)")
                : plan.buttonTitle
        )
        .translationTask(
            translationConfig,
            action: Self.makeTranslationHandler(
                targetItemID: item.id,
                sourceText: OfflineTranslationHelper.translatableSourceText(for: item),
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
                        zh: "请先在「系统设置 → 通用 → 语言与地区 → 翻译语言」下载对应语言包",
                        en: "Download the language pack in System Settings → General → Language & Region → Translation Languages"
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

/// Headless driver that keeps macOS 15+ `TranslationSession` alive in Quick Peek without
/// occupying visible footer chrome, so the Unified Radial Wheel can invoke offline translation seamlessly.
struct OfflineTranslationDriver: View {
    let appState: AppState
    let item: ClipboardItem
    let plan: OfflineTranslationPlan?
    let triggerToken: Int

    @Binding var translatedText: String?
    @Binding var isTranslating: Bool
    @Binding var translationError: String?

    var body: some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *), let plan {
            OfflineTranslationDriverMac15(
                appState: appState,
                item: item,
                plan: plan,
                triggerToken: triggerToken,
                translatedText: $translatedText,
                isTranslating: $isTranslating,
                translationError: $translationError
            )
        }
        #endif
    }
}

#if canImport(Translation)
@available(macOS 15.0, *)
private struct OfflineTranslationDriverMac15: View {
    let appState: AppState
    let item: ClipboardItem
    let plan: OfflineTranslationPlan
    let triggerToken: Int

    @Binding var translatedText: String?
    @Binding var isTranslating: Bool
    @Binding var translationError: String?

    @State private var translationConfig: TranslationSession.Configuration?

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onChange(of: triggerToken) { _, _ in
                triggerOfflineTranslation()
            }
            .onChange(of: item.id) { _, _ in
                translationConfig = nil
            }
            .translationTask(
                translationConfig,
                action: Self.makeTranslationHandler(
                    targetItemID: item.id,
                    sourceText: OfflineTranslationHelper.translatableSourceText(for: item),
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
                            en: "Download offline language pack in System Settings → General → Language & Region → Translation Languages"
                        )
                    }
                )
            )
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
