import AppKit
import AVFoundation
import HoldVCore
import PDFKit
import Quartz
import SwiftUI
import VisionKit
import WebKit

/// Borderless, misty frosted-glass universal Quick Peek card supporting:
/// - Live muted-loop inline video playback (AVPlayerLayer + play/pause/mute/scrub)
/// - Live interactive Word / Excel / PPT / Pages / Numbers / Keynote / 3D / Fonts preview (QLPreviewView)
/// - Multi-page continuous native PDF preview (PDFView)
/// - Animated GIF / WebP playback + high-res image / SVG / Data-URI preview
/// - Inline audio audition with progress scrubber
/// - Zero-subprocess ZIP archive tree & folder directory preview
/// - 20+ language syntax highlighting, pretty JSON, Markdown rendering, CSV/TSV spreadsheet tables,
///   JWT decoding, Unix timestamp conversion, .env/HTTP headers, log severity highlighting, and URL query breakdown.
///
/// Every heavy decoder & native preview settles asynchronously off the main thread so list hovering stays locked at 120Hz.
enum ImageMagicAction {
    case cutout
    case redact
    case restoreOriginal
}

@Observable
final class ImageMagicActionBridge {
    var activeItemID: UUID? = nil
    var hasMagicSource: Bool = false
    var isProcessing: Bool = false
    var activeModeName: String? = nil
    var activeModeKind: String = "original"
    var detectedPrivacyCount: Int = 0
    var isAutoRedacted: Bool = false

    @ObservationIgnored
    var perform: ((ImageMagicAction) -> Void)? = nil

    func reset() {
        activeItemID = nil
        hasMagicSource = false
        isProcessing = false
        activeModeName = nil
        activeModeKind = "original"
        detectedPrivacyCount = 0
        isAutoRedacted = false
        perform = nil
    }
}

struct QuickPeekView: View {
    let appState: AppState
    let item: ClipboardItem
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var showingQRCode = false
    @State private var decodeLinkURL = false
    @State var translatedText: String? = nil
    @State private var isTranslating = false
    @State private var translationError: String? = nil
    @State private var offlineTranslateTriggerToken = 0
    @State private var subfileSlideDirection: Int = 1
    @State var imageMagicBridge = ImageMagicActionBridge()
    @State private var liveTextSelection = LiveTextSelectionBridge.shared

    /// Resolves the active target item for preview, quick actions, and share:
    /// returns the drilled-down single subfile when inspecting inside a multi-file bundle, otherwise `item`.
    var activeItem: ClipboardItem {
        appState.activeInspectedSubfileItem(for: item) ?? item
    }

    private var isInspectingSubfile: Bool {
        activeItem.id != item.id
    }

    var canGenerateQRCode: Bool {
        let target = activeItem
        return (target.kind == .link || target.kind == .text || target.kind == .code || target.kind == .color)
            && !target.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && target.plainText.utf8.count <= 1200
    }

    var offlineTranslationPlan: OfflineTranslationPlan? {
        QuickAnalysisCache.shared.offlineTranslationPlan(
            for: activeItem,
            maskSensitive: appState.preferences.maskSensitiveTokens
        )
    }

    private var activeStageIdentity: String {
        if showingQRCode && canGenerateQRCode {
            return "qr-\(item.id.uuidString)"
        }
        if translatedText != nil {
            return "tr-\(item.id.uuidString)"
        }
        return "main-\(item.id.uuidString)"
    }

    var body: some View {
        let _ = appState.languageRevision
        let stageID = activeStageIdentity
        let mainDirection = appState.quickPeekTransitionDirection
        return VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                if showingQRCode && canGenerateQRCode {
                    qrCodePreviewStage
                        .id("qr-\(item.id.uuidString)")
                        .transition(HoldVMotion.previewStageTransition(direction: 0, reduceMotion: reduceMotion))
                } else if let translated = translatedText {
                    translatedTextStage(
                        translated: translated,
                        targetName: offlineTranslationPlan?.targetDisplayName ?? ""
                    )
                    .id("tr-\(item.id.uuidString)")
                    .transition(HoldVMotion.previewStageTransition(direction: 0, reduceMotion: reduceMotion))
                } else {
                    previewContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .id("main-\(item.id.uuidString)")
                        .transition(HoldVMotion.previewStageTransition(direction: mainDirection, reduceMotion: reduceMotion))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            .animation(HoldVMotion.previewSwitch(reduceMotion: reduceMotion), value: stageID)

            if let err = translationError {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button(L10n.pick(zh: "前往设置", en: "Settings")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    Color.orange.opacity(colorScheme == .dark ? 0.14 : 0.08),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            }

            if let watermarkPath = appState.pendingPDFWatermarkPath,
               watermarkPath == activeItem.singleExistingFilePath {
                pdfWatermarkInlineBar
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            footerMetadata
        }
        .animation(.easeOut(duration: 0.16), value: appState.pendingPDFWatermarkPath != nil)
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            OfflineTranslationDriver(
                appState: appState,
                item: item,
                plan: offlineTranslationPlan,
                triggerToken: offlineTranslateTriggerToken,
                translatedText: $translatedText,
                isTranslating: $isTranslating,
                translationError: $translationError
            )
            if !GlassSurfaceFactory.usesNativeLiquidGlass {
                RadialGradient(
                    colors: colorScheme == .dark
                        ? [Color.white.opacity(0.03), Color.clear]
                        : [Color.white.opacity(0.18), Color.clear],
                    center: .center,
                    startRadius: 12,
                    endRadius: 200
                )
                .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: HoldVTheme.panelRadius, style: .continuous))
        .overlay {
            if !GlassSurfaceFactory.usesNativeLiquidGlass {
                RoundedRectangle(cornerRadius: HoldVTheme.panelRadius, style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.09) : Color.white.opacity(0.50),
                        lineWidth: 0.7
                    )
                    .allowsHitTesting(false)
            }
        }
        .tint(HoldVTheme.accent(for: colorScheme))
        .onAppear {
            appState.prioritizeContentIndexing(for: item)
        }
        .onChange(of: item.id) { _, _ in
            appState.prioritizeContentIndexing(for: item)
            imageMagicBridge.reset()
            showingQRCode = false
            decodeLinkURL = false
            translatedText = nil
            isTranslating = false
            translationError = nil
        }
        .onChange(of: appState.inspectedSubfilePath) { _, _ in
            imageMagicBridge.reset()
            showingQRCode = false
            translatedText = nil
            isTranslating = false
            translationError = nil
        }
        .onChange(of: appState.clearImageMagicToken) { _, _ in
            if translatedText != nil {
                translatedText = nil
                isTranslating = false
                translationError = nil
            }
        }
    }

    private func translatedTextStage(translated: String, targetName: String) -> some View {
        let isDark = (colorScheme == .dark)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5.5) {
                HStack(spacing: 4) {
                    Image(systemName: "translate")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .symbolEffect(.pulse, isActive: isTranslating)
                    let prefix = L10n.pick(zh: "译文", en: "Translation")
                    Text("\(prefix)\(targetName.isEmpty ? "" : " · \(targetName)")")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if !isTranslating && !translated.isEmpty {
                    Button {
                        appState.copyCustomText(translated, label: L10n.pick(zh: "译文", en: "Translation"))
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 20)
                            .background(Color.primary.opacity(isDark ? 0.085 : 0.05), in: Capsule())
                    }
                    .buttonStyle(TactileChipButtonStyle())
                    .help(L10n.pick(zh: "仅复制译文", en: "Copy translation only"))
                }

                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        translatedText = nil
                        isTranslating = false
                        translationError = nil
                        appState.activeTextTranslationOverride = nil
                    }
                } label: {
                    Text(
                        item.kind == .image
                            ? L10n.pick(zh: "原图", en: "Image")
                            : L10n.pick(zh: "原文", en: "Original")
                    )
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3.5)
                        .background(Color.primary.opacity(isDark ? 0.09 : 0.055), in: Capsule())
                }
                .buttonStyle(TactileChipButtonStyle())

                Button {
                    appState.pasteCustomText(
                        translated,
                        label: L10n.pick(zh: "译文", en: "Translation")
                    )
                } label: {
                    HStack(spacing: 3.5) {
                        Text(L10n.pick(zh: "粘贴", en: "Paste"))
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("↩")
                            .font(.system(size: 9.5, weight: .semibold))
                            .opacity(0.82)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(TactileChipButtonStyle())
                .disabled(translated.isEmpty)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if translated.isEmpty && isTranslating {
                        LuminousShimmerLines(
                            statusText: L10n.pick(zh: "正在离线翻译…", en: "Translating offline…"),
                            tint: HoldVTheme.cobalt,
                            secondaryTint: Color(red: 0.14, green: 0.72, blue: 0.96)
                        )
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            if isTranslating {
                                LuminousProgressBar(
                                    progress: nil,
                                    tint: HoldVTheme.cobalt,
                                    secondaryTint: Color(red: 0.14, green: 0.72, blue: 0.96),
                                    height: 2.5,
                                    cornerRadius: 1.5
                                )
                                .padding(.horizontal, 10)
                                .padding(.top, 6)
                            }
                            Text(translated)
                                .font(.system(size: 13))
                                .foregroundStyle(.primary.opacity(0.95))
                                .lineSpacing(4)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                        }
                        .background(
                            Color.accentColor.opacity(isDark ? 0.12 : 0.06),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay {
                            LuminousSurfaceSweepOverlay(
                                triggerToken: isTranslating ? 0 : max(1, translated.hashValue & 0x7FFF_FFFF),
                                direction: .leftToRight,
                                tint: HoldVTheme.cobalt,
                                secondaryTint: Color(red: 0.18, green: 0.78, blue: 0.98),
                                cornerRadius: 10,
                                duration: 0.48
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(
                            (item.kind == .image || item.kind == .file)
                                ? L10n.pick(zh: "图中识别文字", en: "Extracted Text")
                                : L10n.pick(zh: "原文", en: "Original")
                        )
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary.opacity(0.68))
                        Text(OfflineTranslationHelper.translatableSourceText(for: item).prefix(400))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary.opacity(0.78))
                            .lineLimit(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 2)
                }
            }
        }
    }

    private var qrCodePreviewStage: some View {
        let payload = item.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        return AsyncQRCodeStageView(payload: payload, dimension: 176)
    }

    // MARK: - Content Switch

    @ViewBuilder
    private var previewContent: some View {
        switch item.kind {
        case .color:
            colorPreview

        case .image:
            AsyncBlobPreviewStage(
                appState: appState,
                item: item,
                fullKey: item.imageBlobKey,
                thumbKey: item.thumbnailBlobKey,
                hasDetectedText: item.ocrText?.isEmpty == false,
                blobs: appState.repository.blobs,
                actionBridge: imageMagicBridge,
                canTranslate: offlineTranslationPlan != nil,
                onTriggerTranslate: {
                    triggerOfflineTranslation()
                }
            )

        case .file:
            filePreview

        case .link:
            linkPreview

        case .text, .code, .richText:
            AnalyzedTextPeekView(
                appState: appState,
                item: item,
                isDark: colorScheme == .dark
            )
        }
    }

    // MARK: - Rich File Preview (Single & Multi-File 2-Level Drill-Down)

    @ViewBuilder
    private var filePreview: some View {
        if item.filePaths.count == 1, let path = item.filePaths.first {
            SingleFileRichPeekView(
                appState: appState,
                item: item,
                path: path,
                hasDetectedText: item.ocrText?.isEmpty == false,
                isDark: colorScheme == .dark,
                languageRevision: appState.languageRevision,
                actionBridge: imageMagicBridge,
                canTranslate: offlineTranslationPlan != nil,
                onTriggerTranslate: {
                    triggerOfflineTranslation()
                }
            )
        } else if let subPath = appState.inspectedSubfilePath,
                  let subIndex = item.filePaths.firstIndex(of: subPath) {
            let subItem = activeItem
            let total = item.filePaths.count
            let isDark = (colorScheme == .dark)

            VStack(alignment: .leading, spacing: 7) {
                // Level-2 Detail Navigation Bar (Top-Left Back + Prev/Next + Quick Paste Single File)
                HStack(spacing: 6) {
                    Button {
                        subfileSlideDirection = -1
                        withAnimation(HoldVMotion.previewSubpage(reduceMotion: reduceMotion)) {
                            appState.inspectedSubfilePath = nil
                        }
                        Haptics.tap(enabled: appState.preferences.playHapticFeedback)
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 9.5, weight: .bold))
                            Text(L10n.pick(zh: "返回", en: "Back"))
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(HoldVTheme.accent(for: colorScheme))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            HoldVTheme.cobalt.opacity(isDark ? 0.18 : 0.11),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(TactileChipButtonStyle())
                    .help(L10n.pick(zh: "返回多文件列表 (Esc)", en: "Back to file list (Esc)"))

                    HStack(spacing: 2) {
                        Button {
                            let prev = (subIndex - 1 + total) % total
                            subfileSlideDirection = -1
                            withAnimation(HoldVMotion.previewSubpage(reduceMotion: reduceMotion)) {
                                appState.inspectedSubfilePath = item.filePaths[prev]
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)

                        Text("\(subIndex + 1)/\(total)")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary.opacity(0.82))
                            .contentTransition(.numericText())

                        Button {
                            let next = (subIndex + 1) % total
                            subfileSlideDirection = 1
                            withAnimation(HoldVMotion.previewSubpage(reduceMotion: reduceMotion)) {
                                appState.inspectedSubfilePath = item.filePaths[next]
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(isDark ? 0.08 : 0.05), in: Capsule())

                    Spacer(minLength: 4)

                    Button {
                        appState.commit(item: subItem, mode: .original)
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "doc.on.clipboard")
                                .font(.system(size: 9, weight: .semibold))
                            Text(L10n.pick(zh: "粘贴此文件", en: "Paste File"))
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 3.5)
                        .background(HoldVTheme.cobalt, in: Capsule())
                    }
                    .buttonStyle(TactileChipButtonStyle())
                    .help(L10n.pick(zh: "直接粘贴当前查看的单个文件 (↩)", en: "Paste just this file (↩)"))
                }
                .frame(height: 24)

                ZStack {
                    SingleFileRichPeekView(
                        appState: appState,
                        item: subItem,
                        path: subPath,
                        hasDetectedText: false,
                        isDark: isDark,
                        languageRevision: appState.languageRevision,
                        actionBridge: imageMagicBridge,
                        canTranslate: offlineTranslationPlan != nil,
                        onTriggerTranslate: {
                            triggerOfflineTranslation()
                        }
                    )
                    .id("subfile-\(subPath)")
                    .transition(HoldVMotion.previewHorizontalTransition(direction: subfileSlideDirection, reduceMotion: reduceMotion))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .clipped()
                .animation(HoldVMotion.previewSubpage(reduceMotion: reduceMotion), value: subPath)
            }
            .transition(
                reduceMotion
                    ? .opacity
                    : .opacity.combined(with: .offset(x: 24)).combined(with: .scale(scale: 0.985, anchor: .center))
            )
        } else {
            MultiFilePeekView(
                appState: appState,
                paths: item.filePaths,
                isDark: colorScheme == .dark,
                onSelectFile: { path in
                    subfileSlideDirection = 1
                    withAnimation(HoldVMotion.previewSubpage(reduceMotion: reduceMotion)) {
                        appState.inspectedSubfilePath = path
                    }
                    Haptics.tap(enabled: appState.preferences.playHapticFeedback)
                }
            )
            .transition(
                reduceMotion
                    ? .opacity
                    : .opacity.combined(with: .offset(x: -20)).combined(with: .scale(scale: 0.985, anchor: .center))
            )
        }
    }

    /// Sleek inline PDF diagonal watermark bar docked right inside the Quick Peek preview card (zero standalone windows).
    private var pdfWatermarkInlineBar: some View {
        let isDark = (colorScheme == .dark)
        return HStack(spacing: 6) {
            HStack(spacing: 3.5) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(L10n.pick(zh: "水印", en: "Mark"))
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(HoldVTheme.emerald)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(HoldVTheme.emerald.opacity(isDark ? 0.22 : 0.14), in: Capsule())

            PanelSearchTextField(
                text: Binding(
                    get: { appState.pdfWatermarkDraftText },
                    set: { appState.pdfWatermarkDraftText = $0 }
                ),
                placeholder: L10n.pick(zh: "输入水印文案后按回车…", en: "Watermark text & press Return…"),
                focusTrigger: appState.pdfWatermarkFocusTrigger
            )
            .frame(height: 18)

            Button {
                appState.commitPDFWatermarkPrompt()
            } label: {
                Text(L10n.pick(zh: "应用 ↩", en: "Apply ↩"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(HoldVTheme.emerald, in: Capsule())
            }
            .buttonStyle(TactileChipButtonStyle())

            Button {
                appState.cancelPDFWatermarkPrompt()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary.opacity(0.8))
                    .frame(width: 18, height: 18)
                    .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Circle())
            }
            .buttonStyle(.plain)
            .help(L10n.pick(zh: "取消 (Esc)", en: "Cancel (Esc)"))
        }
        .padding(.horizontal, 9)
        .frame(height: 32)
        .background(
            HoldVTheme.emerald.opacity(isDark ? 0.14 : 0.08),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(HoldVTheme.emerald.opacity(isDark ? 0.34 : 0.24), lineWidth: 0.7)
                .allowsHitTesting(false)
        }
    }

    // MARK: - Color & Link Previews

    @ViewBuilder
    private var colorPreview: some View {
        if let c = item.colorDescriptor {
            let swiftColor = Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: c.alpha)
            let fg: Color = c.isLightColor ? Color.black.opacity(0.84) : Color.white.opacity(0.95)
            let luminance = Self.relativeLuminance(r: c.red, g: c.green, b: c.blue)
            let contrastWhite = (1.05) / (luminance + 0.05)
            let contrastBlack = (luminance + 0.05) / 0.05
            VStack(spacing: 10) {
                ZStack {
                    CheckerboardBackdrop(tileSize: 8)
                    swiftColor
                    Text(c.hexString)
                        .font(.system(size: 22, weight: .semibold, design: .monospaced))
                        .foregroundStyle(fg)
                }
                .frame(height: 126)
                .overlay(alignment: .bottomTrailing) {
                    Text(String(format: "W %.1f:1 · B %.1f:1", contrastWhite, contrastBlack))
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(fg.opacity(0.82))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background((c.isLightColor ? Color.white : Color.black).opacity(0.24), in: Capsule())
                        .padding(7)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(spacing: 5) {
                    quickCopyRow(label: "HEX", value: c.hexString)
                    quickCopyRow(label: "RGB", value: c.rgbString)
                    quickCopyRow(label: "HSL", value: c.hslString)
                }
            }
        } else {
            AnalyzedTextPeekView(appState: appState, item: item, isDark: colorScheme == .dark)
        }
    }

    private static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    private var linkPreview: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let url = item.parsedURL {
                let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let queryItems = components?.queryItems ?? []
                let decodedRaw = item.plainText.removingPercentEncoding
                let canDecodeURL = item.plainText.contains("%") && decodedRaw != nil && decodedRaw != item.plainText
                let displayURLText = (decodeLinkURL && canDecodeURL) ? (decodedRaw ?? item.plainText) : item.plainText

                HStack(spacing: 7) {
                    Button {
                        appState.openExternal(item)
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.accentColor.opacity(0.14))
                                .frame(width: 30, height: 30)
                            Image(systemName: url.scheme?.lowercased() == "https" ? "lock.fill" : "globe")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .buttonStyle(TactileChipButtonStyle())
                    .help(L10n.pick(zh: "在浏览器中打开 (⌘O)", en: "Open in Browser (⌘O)"))

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(url.host ?? L10n.pick(zh: "网页链接", en: "Web Link"))
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        if url.path.isEmpty || url.path == "/" {
                            Button {
                                appState.openExternal(item)
                            } label: {
                                HStack(spacing: 3.5) {
                                    Image(systemName: "safari")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text(L10n.pick(zh: "在浏览器中打开", en: "Open in Browser"))
                                        .font(.system(size: 10, weight: .medium))
                                    Text("⌘O")
                                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                        .opacity(0.7)
                                }
                                .foregroundStyle(Color.accentColor.opacity(0.92))
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(decodeLinkURL ? (url.path.removingPercentEncoding ?? url.path) : url.path)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary.opacity(0.8))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 4)

                    if canDecodeURL {
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) {
                                decodeLinkURL.toggle()
                            }
                        } label: {
                            Text(
                                decodeLinkURL
                                    ? L10n.pick(zh: "已解码", en: "Decoded")
                                    : L10n.pick(zh: "解码", en: "Decode")
                            )
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(decodeLinkURL ? Color.white : Color.secondary.opacity(0.9))
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(
                                decodeLinkURL ? Color.accentColor : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(TactileChipButtonStyle())
                    }

                    if let cleaned = TextTransformer.cleanTrackingURL(url) {
                        Button {
                            appState.pasteCustomText(
                                cleaned.absoluteString,
                                label: L10n.pick(zh: "净化链接", en: "Clean URL")
                            )
                        } label: {
                            Text(L10n.pick(zh: "去追踪", en: "Clean"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(TactileChipButtonStyle())
                        .help(L10n.pick(zh: "移除 utm/spm 等追踪参数并粘贴", en: "Strip utm/spm tracking parameters and paste"))
                    } else if !canDecodeURL {
                        semanticPill(url.scheme?.uppercased() ?? "URL", tint: .accentColor)
                    }
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Button {
                            if decodeLinkURL, let decodedRaw {
                                appState.pasteCustomText(
                                    decodedRaw,
                                    label: L10n.pick(zh: "解码链接", en: "Decoded URL")
                                )
                            } else {
                                appState.commit(item: item, mode: .original)
                            }
                        } label: {
                            Text(displayURLText)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.primary.opacity(0.88))
                                .lineSpacing(3.5)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(9)
                                .background(
                                    Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.035),
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)

                        if !queryItems.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L10n.pick(
                                    zh: "查询参数（\(queryItems.count) · 点击复制值）",
                                    en: "Query Params (\(queryItems.count) · click to copy)"
                                ))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary.opacity(0.75))
                                ForEach(Array(queryItems.prefix(16).enumerated()), id: \.offset) { _, q in
                                    let val = q.value ?? ""
                                    Button {
                                        appState.pasteCustomText(val.isEmpty ? q.name : val, label: q.name)
                                    } label: {
                                        HStack(alignment: .top, spacing: 6) {
                                            Text(q.name)
                                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                                .foregroundStyle(Color.accentColor)
                                            Text(val)
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(.primary.opacity(0.84))
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                            Spacer(minLength: 4)
                                            Image(systemName: "doc.on.doc")
                                                .font(.system(size: 9))
                                                .foregroundStyle(.secondary.opacity(0.5))
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(
                                            Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.03),
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                    }
                                    .buttonStyle(TactileChipButtonStyle())
                                }
                            }
                        }
                    }
                }
            } else {
                ScrollView {
                    Text(item.plainText)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.88))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func quickCopyRow(label: String, value: String) -> some View {
        Button {
            appState.pasteCustomText(value, label: label)
        } label: {
            HStack {
                Text(label)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary.opacity(0.8))
                    .frame(width: 34, alignment: .leading)
                Text(value)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.92))
                    .lineLimit(1)
                Spacer()
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary.opacity(0.6))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.04),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
        }
        .buttonStyle(TactileChipButtonStyle())
    }

    // MARK: - Unified Footer & Contextual Quick Actions Menu

    var hasActiveStageOverlay: Bool {
        if imageMagicBridge.activeItemID == activeItem.id, imageMagicBridge.activeModeName != nil {
            return true
        }
        return translatedText != nil || showingQRCode
    }

    private var isQuickActionsProcessing: Bool {
        (imageMagicBridge.activeItemID == activeItem.id && imageMagicBridge.isProcessing)
            || isTranslating
    }

    private var activeQuickModeLabel: String? {
        if imageMagicBridge.activeItemID == activeItem.id, let name = imageMagicBridge.activeModeName {
            return name
        }
        if translatedText != nil {
            return L10n.pick(zh: "译文", en: "Translated")
        }
        if showingQRCode {
            return L10n.pick(zh: "扫码", en: "QR")
        }
        if appState.isRepeatStripVisible || appState.pendingRepeatCount > 1 {
            return "×\(max(appState.pendingRepeatCount, 1))"
        }
        return nil
    }

    private var footerMetadata: some View {
        let statText = activeItem.conciseStatText
        let metaKey = "\(activeItem.id.uuidString)-\(statText)"
        return HStack(spacing: 5) {
            quickActionsMenuOrb
            quickShareOrbButton

            Spacer(minLength: 6)

            HStack(spacing: 5) {
                AsyncAppIconView(
                    bundleID: item.sourceAppBundleID,
                    fallbackSymbol: item.kind.sfSymbolName,
                    size: 13,
                    frameSize: 13
                )
                Text(item.sourceAppName ?? L10n.pick(zh: "剪贴板", en: "Clipboard"))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("·")
                    .opacity(0.5)
                Text(RelativeTimeFormatter.shortString(for: item.updatedAt))
                    .lineLimit(1)

                if !statText.isEmpty {
                    Text("·")
                        .opacity(0.45)
                    Text(statText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .id(metaKey)
            .transition(.opacity)
            .animation(.easeOut(duration: 0.18), value: metaKey)
        }
        .font(.system(size: 10.5, weight: .regular).monospacedDigit())
        .foregroundStyle(.secondary.opacity(0.78))
    }

    private var quickShareOrbButton: some View {
        let isDark = (colorScheme == .dark)
        return NativeShareOrbControl(
            isDark: isDark,
            onShare: { anchorView in
                appState.presentNativeSharePicker(
                    for: activeItem,
                    anchorView: anchorView,
                    anchorRect: anchorView.bounds,
                    preferredEdge: .minY
                )
            }
        )
        .frame(width: 22, height: 22)
        .help(L10n.pick(
            zh: "系统共享（AirDrop、信息、备忘录等）",
            en: "Share via macOS (AirDrop, Messages, Notes & more)"
        ))
    }

    /// Clean bottom-left contextual utilities menu giving 1-click access to all open-source
    /// Quick Peek tools (Vision Cutout/Redact, Offline Translate, PDF/Media/ZIP Toolkit, Markdown↔RichText, QR, Find, Repeat).
    private var quickActionsMenuOrb: some View {
        let isDark = (colorScheme == .dark)
        let activeLabel = activeQuickModeLabel
        let isModeHighlighted = (activeLabel != nil)
        let target = activeItem

        return Menu {
            if hasActiveStageOverlay {
                Button {
                    restoreAllPreviewModes()
                } label: {
                    Label(L10n.pick(zh: "返回原始内容", en: "Restore Original"), systemImage: "arrow.uturn.backward")
                }
                Divider()
            }

            // Image Magic & Media Optimization (Clipboard Image or Image File)
            if target.kind == .image || target.singleFileCategory == .image {
                if imageMagicBridge.activeItemID == target.id && imageMagicBridge.hasMagicSource {
                    Button {
                        imageMagicBridge.perform?(.cutout)
                    } label: {
                        Label(L10n.pick(zh: "智能抠图 / 贴纸", en: "Subject Cutout / Sticker"), systemImage: "sparkles")
                    }
                    Button {
                        imageMagicBridge.perform?(.redact)
                    } label: {
                        Label(L10n.pick(zh: "隐私打码", en: "Smart Privacy Redact"), systemImage: "eye.slash.fill")
                    }
                    Divider()
                }

                Button {
                    appState.stripImageEXIFAndPaste(target)
                } label: {
                    Label(L10n.pick(zh: "清除 EXIF 隐私并粘贴", en: "Strip EXIF & Paste"), systemImage: "camera.metering.unknown")
                }

                Button {
                    appState.compressImageToJPGAndPaste(target)
                } label: {
                    Label(L10n.pick(zh: "压缩为轻量 JPG 并粘贴", en: "Compact JPG & Paste"), systemImage: "arrow.down.right.and.arrow.up.left")
                }
            }

            // Single-file Offline Utilities (PDF / Video / Archive / SHA-256 / ZIP)
            if target.kind == .file, let filePath = target.singleExistingFilePath {
                let category = target.singleFileCategory
                if category == .pdf {
                    Button {
                        appState.compressPDFInBackground(filePath: filePath)
                    } label: {
                        Label(L10n.pick(zh: "离线瘦身 PDF", en: "Compress PDF"), systemImage: "doc.zipper")
                    }
                    Button {
                        appState.beginPDFWatermarkPrompt(filePath: filePath)
                    } label: {
                        Label(L10n.pick(zh: "添加斜向水印…", en: "Add Diagonal Watermark…"), systemImage: "checkmark.shield")
                    }
                    Button {
                        appState.exportPDFPageToPNGAndPaste(filePath: filePath)
                    } label: {
                        Label(L10n.pick(zh: "首页导出高清 PNG", en: "Export First Page as PNG"), systemImage: "photo")
                    }
                    Divider()
                } else if category == .video {
                    Button {
                        appState.compressVideoToMP4InBackground(filePath: filePath)
                    } label: {
                        Label(L10n.pick(zh: "转码轻量 MP4", en: "Compact MP4"), systemImage: "film")
                    }
                    Button {
                        appState.convertVideoToGIFInBackground(filePath: filePath)
                    } label: {
                        Label(L10n.pick(zh: "转换为动图 GIF", en: "Convert to GIF"), systemImage: "sparkles.tv")
                    }
                    Divider()
                }

                if category != .archive {
                    Button {
                        appState.zipFilePathsInBackground([filePath])
                    } label: {
                        Label(L10n.pick(zh: "打包为干净 ZIP", en: "Create Clean ZIP"), systemImage: "archivebox")
                    }
                }

                if category != .folder {
                    Button {
                        appState.computeAndCopyFileSHA256(filePath: filePath)
                    } label: {
                        Label(L10n.pick(zh: "计算并复制 SHA-256", en: "Copy File SHA-256"), systemImage: "number.square")
                    }
                }
            }

            // Bidirectional Markdown <-> Rich Text
            if target.kind == .richText {
                Button {
                    appState.pasteRichTextAsMarkdown(item: target)
                } label: {
                    Label(L10n.pick(zh: "转为 Markdown 粘贴", en: "Paste as Markdown"), systemImage: "doc.plaintext")
                }
            } else if (target.kind == .text || target.kind == .code),
                      MarkdownRichTextEngine.looksLikeMarkdown(target.plainText) {
                Button {
                    appState.pasteMarkdownAsRichText(target.plainText)
                } label: {
                    Label(L10n.pick(zh: "Markdown 转富文本粘贴", en: "Paste Markdown as Rich Text"), systemImage: "doc.richtext")
                }
            }

            // Offline Translation (Text / OCR / Document)
            if offlineTranslationPlan != nil {
                Button {
                    triggerOfflineTranslation()
                } label: {
                    Label(
                        translatedText != nil
                            ? L10n.pick(zh: "返回原文", en: "Show Original")
                            : L10n.pick(zh: "系统离线翻译", en: "Offline Translate"),
                        systemImage: "translate"
                    )
                }
            }

            // QR Code
            if canGenerateQRCode {
                Button {
                    toggleQRCode()
                } label: {
                    Label(
                        showingQRCode
                            ? L10n.pick(zh: "关闭二维码", en: "Hide QR Code")
                            : L10n.pick(zh: "生成二维码", en: "Show QR Code"),
                        systemImage: "qrcode"
                    )
                }
            }

            // System Find Pasteboard & Repeat Paste & AirDrop
            Divider()

            if target.kind == .text || target.kind == .code || target.kind == .link || target.kind == .richText || target.kind == .color {
                Button {
                    appState.writeItemToSystemFindPasteboard(target)
                } label: {
                    Label(L10n.pick(zh: "发送到系统查找 (⌘E)", en: "Use for System Find (⌘E)"), systemImage: "text.magnifyingglass")
                }
            }

            if appState.canRepeatPaste(target) {
                Button {
                    toggleRepeat()
                } label: {
                    Label(L10n.pick(zh: "连续粘贴次数 (⌘V×2)", en: "Repeat Paste (⌘V×2)"), systemImage: "repeat")
                }
            }

            Button {
                appState.shareItemViaAirDrop(target)
            } label: {
                Label(L10n.pick(zh: "通过隔空投送分享", en: "Share via AirDrop"), systemImage: "airplayaudio")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: activeLabel != nil ? "checkmark.circle.fill" : "wand.and.stars")
                    .font(.system(size: activeLabel != nil ? 10.5 : 11, weight: .semibold))
                    .symbolEffect(.pulse, isActive: isQuickActionsProcessing)
                if let activeLabel {
                    Text(activeLabel)
                        .font(.system(size: 10.5, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(
                isModeHighlighted
                    ? Color.white.opacity(0.96)
                    : Color.primary.opacity(isDark ? 0.80 : 0.72)
            )
            .padding(.horizontal, activeLabel != nil ? 8 : 0)
            .frame(minWidth: 22, minHeight: 22)
            .background {
                Capsule()
                    .fill(
                        isModeHighlighted
                            ? AnyShapeStyle(HoldVTheme.cobalt)
                            : AnyShapeStyle(Color.primary.opacity(isDark ? 0.10 : 0.06))
                    )
            }
            .overlay {
                if isQuickActionsProcessing {
                    AppleIntelligencePillRim()
                        .allowsHitTesting(false)
                } else if !isModeHighlighted {
                    Capsule()
                        .strokeBorder(Color.primary.opacity(isDark ? 0.12 : 0.08), lineWidth: 0.55)
                        .allowsHitTesting(false)
                }
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .layoutPriority(1)
        .animation(.easeOut(duration: 0.14), value: activeLabel)
        .help(L10n.pick(zh: "快捷工具与离线转换", en: "Quick tools & offline utilities"))
    }

    func restoreAllPreviewModes() {
        if imageMagicBridge.activeItemID == activeItem.id, imageMagicBridge.activeModeName != nil {
            imageMagicBridge.perform?(.restoreOriginal)
        }
        if translatedText != nil {
            withAnimation(.easeOut(duration: 0.14)) {
                translatedText = nil
                translationError = nil
                appState.activeTextTranslationOverride = nil
            }
        }
        if showingQRCode {
            withAnimation(.easeOut(duration: 0.14)) {
                showingQRCode = false
            }
        }
    }

    func triggerOfflineTranslation() {
        if translatedText != nil {
            withAnimation(.easeOut(duration: 0.14)) {
                translatedText = nil
                isTranslating = false
                translationError = nil
                appState.activeTextTranslationOverride = nil
            }
            return
        }
        showingQRCode = false
        offlineTranslateTriggerToken &+= 1
    }

    func toggleQRCode() {
        if !showingQRCode, translatedText != nil {
            translatedText = nil
            translationError = nil
            appState.activeTextTranslationOverride = nil
        }
        withAnimation(.easeOut(duration: 0.14)) {
            showingQRCode.toggle()
        }
    }

    func toggleRepeat() {
        if appState.isRepeatStripVisible {
            appState.dismissRepeatStrip(resetCount: true)
        } else {
            appState.openRepeatStrip(for: activeItem)
        }
    }

}

// MARK: - Async Semantic Text / Code / Markdown / CSV / JWT / Timestamp Peek

private struct AnalyzedTextPeekView: View {
    let appState: AppState
    let item: ClipboardItem
    let isDark: Bool
    @State private var analyzed: AnalyzedTextPreview?
    @State private var revealSensitive = false
    @State private var showMarkdownSource = false
    @State private var showJWTHeader = false
    @State private var showBase64Decoded = true
    @State private var showRichTextAsCode = false

    private var sensitiveDetection: SensitiveContentDetector.Detection? {
        guard appState.preferences.maskSensitiveTokens else { return nil }
        return QuickAnalysisCache.shared.sensitiveDetection(for: item)
    }

    var body: some View {
        let resolved = analyzed ?? TextPreviewCache.shared.cachedPreview(for: item, isDark: isDark)
        let isMasked = (sensitiveDetection != nil && !revealSensitive)
        let liveChips: [LiveSmartChip] = isMasked ? [] : QuickAnalysisCache.shared.smartChips(for: item)
        let cronSchedule: CronScheduleSummary? = (!isMasked && liveChips.contains(where: { $0.kind == .cron }))
            ? CronExpressionEngine.parse(item.plainText)
            : nil

        VStack(alignment: .leading, spacing: 7) {
            if !isMasked && !liveChips.isEmpty {
                LiveSmartChipsStripView(
                    appState: appState,
                    chips: liveChips,
                    isDark: isDark
                )
            }

            if let cronSchedule {
                cronNextRunsCard(cronSchedule)
            }

            Group {
                if let sensitive = sensitiveDetection, !revealSensitive {
                    maskedSensitiveStage(sensitive)
                } else if let resolved {
                    content(for: resolved)
                } else {
                    // Lightweight zero-work instant fallback while background analysis finishes (~1–2ms)
                    ScrollView {
                        Text(item.plainText.prefix(2048))
                            .font(item.kind == .code ? .system(size: 11.5, design: .monospaced) : .system(size: 12.5))
                            .foregroundStyle(.primary.opacity(0.9))
                            .lineSpacing(3.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay {
                ForceTouchMonitorOverlay(isEnabled: !isMasked) { view, localPoint in
                    // Prefer active user selection, else pick the concise headline/first meaningful word for macOS Dictionary lookup
                    let rawSelection = LiveTextSelectionBridge.shared.selectedText
                    let lookupText: String = {
                        if !rawSelection.isEmpty {
                            return String(rawSelection.prefix(120))
                        }
                        let trimmed = item.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.count <= 48 {
                            return trimmed
                        }
                        let firstLine = trimmed.components(separatedBy: .newlines).first ?? trimmed
                        let words = firstLine.split(whereSeparator: { $0.isWhitespace })
                        return words.prefix(3).joined(separator: " ")
                    }()
                    guard !lookupText.isEmpty else { return }
                    LiveTextSelectionBridge.shared.markDataDetectorInteraction()
                    let attr = NSAttributedString(
                        string: lookupText,
                        attributes: [.font: NSFont.systemFont(ofSize: 13)]
                    )
                    view.showDefinition(for: attr, at: localPoint)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: item.id) { _, _ in
            revealSensitive = false
            showMarkdownSource = false
            showJWTHeader = false
            showBase64Decoded = true
            showRichTextAsCode = false
        }
        .task(id: "\(item.id.uuidString)-\(isDark)-\(appState.languageRevision)") {
            if let cached = TextPreviewCache.shared.cachedPreview(for: item, isDark: isDark) {
                analyzed = cached
                return
            }
            analyzed = await TextPreviewCache.shared.loadPreview(
                for: item,
                blobs: appState.repository.blobs,
                isDark: isDark
            )
        }
    }

    private func cronNextRunsCard(_ schedule: CronScheduleSummary) -> some View {
        let runs = schedule.formattedNextRuns()
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "calendar.badge.clock")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.purple)
                Text(L10n.pick(zh: "未来 5 次执行", en: "Next 5 Runs"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    let text = ([schedule.humanDescription] + runs).joined(separator: "\n")
                    appState.pasteCustomText(text, label: L10n.pick(zh: "Cron 时间表", en: "Cron Schedule"))
                } label: {
                    Text(L10n.pick(zh: "粘贴时间表", en: "Paste Schedule"))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.purple)
                }
                .buttonStyle(.plain)
            }
            ForEach(Array(runs.enumerated()), id: \.offset) { idx, runText in
                HStack(spacing: 6) {
                    Text("\(idx + 1).")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary.opacity(0.65))
                        .frame(width: 14, alignment: .trailing)
                    Text(runText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.88))
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            Color.purple.opacity(isDark ? 0.13 : 0.07),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.purple.opacity(isDark ? 0.28 : 0.18), lineWidth: 0.6)
        }
    }

    private func maskedSensitiveStage(_ detection: SensitiveContentDetector.Detection) -> some View {
        VStack(spacing: 12) {
            HStack {
                semanticPill(
                    "\(detection.label) · \(L10n.pick(zh: "已脱敏", en: "Masked"))",
                    tint: .orange
                )
                Spacer()
                Button {
                    revealSensitive = true
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "eye")
                            .font(.system(size: 10))
                        Text(L10n.pick(zh: "显示原文", en: "Reveal"))
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(isDark ? 0.08 : 0.05), in: Capsule())
                }
                .buttonStyle(TactileChipButtonStyle())
            }

            Spacer(minLength: 0)

            Image(systemName: "lock.shield")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.orange.opacity(0.85))

            Text(detection.maskedDisplay)
                .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.9))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 12)

            Text(L10n.pick(zh: "粘贴时将自动还原为完整原文", en: "Original value will be pasted automatically"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary.opacity(0.75))

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func content(for info: AnalyzedTextPreview) -> some View {
        if let payload = info.inlineImagePayload {
            Base64ImagePreviewStage(
                appState: appState,
                itemID: item.id,
                payload: payload,
                rawText: item.plainText,
                isDark: isDark
            )
        } else if let rtf = info.rtfAttributed {
            let embeddedLang: CodeLanguage? = {
                if case .code(let lang) = info.insight { return lang }
                return nil
            }()
            if showRichTextAsCode, let embeddedLang {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        HStack(spacing: 1) {
                            miniSegmentButton(
                                title: L10n.pick(zh: "富文本", en: "Rich"),
                                active: false
                            ) {
                                withAnimation(.easeOut(duration: 0.14)) { showRichTextAsCode = false }
                            }
                            miniSegmentButton(
                                title: embeddedLang.displayName,
                                active: true
                            ) {}
                        }
                        .padding(2)
                        .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
                        Spacer()
                    }
                    InteractiveCodeView(
                        appState: appState,
                        itemID: item.id,
                        badge: embeddedLang.displayName,
                        tint: languageTint(embeddedLang),
                        language: embeddedLang,
                        rawSource: item.plainText,
                        metaLabel: L10n.lineCount(info.lineCount),
                        isDark: isDark
                    )
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        semanticPill(ContentKind.richText.displayName, tint: .purple)
                        if let embeddedLang {
                            Button {
                                withAnimation(.easeOut(duration: 0.14)) { showRichTextAsCode = true }
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                                        .font(.system(size: 8.5, weight: .semibold))
                                    Text(L10n.pick(
                                        zh: "以 \(embeddedLang.displayName) 查看",
                                        en: "View as \(embeddedLang.displayName)"
                                    ))
                                    .font(.system(size: 9.5, weight: .semibold))
                                }
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(TactileChipButtonStyle())
                        }
                        Spacer()
                        Text(L10n.charCount(item.plainText.count))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary.opacity(0.75))
                    }
                    RichTextPreviewView(attributedString: rtf)
                }
            }
        } else {
            switch info.insight {
            case .jwt(let jwt):
                jwtCard(
                    jwt,
                    payloadHighlighted: info.highlightedCode,
                    headerHighlighted: info.secondaryHighlightedCode
                )

            case .timestamp(let ts):
                timestampCard(ts)

            case .csvTable(let table):
                csvTableCard(table)

            case .markdown:
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        semanticPill("Markdown", tint: .indigo)

                        HStack(spacing: 1) {
                            miniSegmentButton(
                                title: L10n.pick(zh: "渲染", en: "Preview"),
                                active: !showMarkdownSource
                            ) {
                                withAnimation(.easeOut(duration: 0.14)) { showMarkdownSource = false }
                            }
                            miniSegmentButton(
                                title: L10n.pick(zh: "源码", en: "Source"),
                                active: showMarkdownSource
                            ) {
                                withAnimation(.easeOut(duration: 0.14)) { showMarkdownSource = true }
                            }
                        }
                        .padding(2)
                        .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())

                        Spacer()
                        Text("\(L10n.lineCount(info.lineCount)) · \(L10n.charCount(item.plainText.count))")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary.opacity(0.75))
                    }
                    ScrollView {
                        ZStack(alignment: .topLeading) {
                            if !showMarkdownSource, let rendered = info.renderedMarkdown {
                                Text(rendered)
                                    .lineSpacing(4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .transition(.opacity)
                            } else {
                                Text(item.plainText.prefix(6144))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.primary.opacity(0.9))
                                    .lineSpacing(3.5)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .transition(.opacity)
                            }
                        }
                        .animation(.easeOut(duration: 0.16), value: showMarkdownSource)
                    }
                }

            case .keyValue(let pairs, let formatName):
                keyValueCard(pairs: pairs, title: formatName)

            case .base64Text(let decoded):
                base64TextCard(decoded: decoded, highlightedDecoded: info.highlightedCode)

            case .json(let pretty, let summary):
                InteractiveCodeView(
                    appState: appState,
                    itemID: item.id,
                    badge: "JSON",
                    tint: .blue,
                    language: .json,
                    rawSource: item.plainText,
                    defaultPrettySource: pretty,
                    metaLabel: summary,
                    isDark: isDark
                )

            case .code(let lang):
                InteractiveCodeView(
                    appState: appState,
                    itemID: item.id,
                    badge: lang.displayName,
                    tint: languageTint(lang),
                    language: lang,
                    rawSource: item.plainText,
                    metaLabel: L10n.lineCount(info.lineCount),
                    isDark: isDark
                )

            case .logTrace(let errs, let warns, let lines):
                let meta = [
                    errs > 0 ? L10n.pick(zh: "\(errs) 错误", en: "\(errs) \(errs == 1 ? "error" : "errors")") : nil,
                    warns > 0 ? L10n.pick(zh: "\(warns) 警告", en: "\(warns) \(warns == 1 ? "warning" : "warnings")") : nil,
                    L10n.lineCount(lines)
                ].compactMap { $0 }.joined(separator: " · ")
                InteractiveCodeView(
                    appState: appState,
                    itemID: item.id,
                    badge: L10n.pick(zh: "日志", en: "Log"),
                    tint: errs > 0 ? .red : .orange,
                    language: .generic,
                    rawSource: item.plainText,
                    metaLabel: meta,
                    isLog: true,
                    isDark: isDark
                )

            case .email(let addr):
                singleTokenCard(
                    badge: L10n.pick(zh: "电子邮箱", en: "Email"),
                    symbol: "envelope.fill",
                    tint: .blue,
                    value: addr,
                    actionLabel: L10n.pick(zh: "写邮件", en: "Compose Mail")
                ) {
                    if let url = URL(string: "mailto:\(addr)") {
                        NSWorkspace.shared.open(url)
                    }
                }

            case .uuid(let uuid):
                singleTokenCard(
                    badge: "UUID",
                    symbol: "number.square.fill",
                    tint: .purple,
                    value: uuid,
                    actionLabel: L10n.pick(zh: "复制小写", en: "Copy Lowercase")
                ) {
                    appState.pasteCustomText(uuid.lowercased(), label: "UUID")
                }

            case .ipAddress(let ip):
                singleTokenCard(
                    badge: L10n.pick(zh: "IP 地址", en: "IP Address"),
                    symbol: "network",
                    tint: .teal,
                    value: ip,
                    actionLabel: nil,
                    action: nil
                )

            case .phone(let phone):
                singleTokenCard(
                    badge: L10n.pick(zh: "电话号码", en: "Phone Number"),
                    symbol: "phone.fill",
                    tint: .green,
                    value: phone,
                    actionLabel: L10n.pick(zh: "复制纯数字", en: "Copy Digits Only")
                ) {
                    let digits = phone.filter(\.isNumber)
                    appState.pasteCustomText(
                        digits,
                        label: L10n.pick(zh: "号码", en: "Number")
                    )
                }

            case .plain:
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        semanticPill(ContentKind.text.displayName, tint: .secondary)
                        Spacer()
                        Text(info.lineCount > 1 ? "\(L10n.charCount(item.plainText.count)) · \(L10n.lineCount(info.lineCount))" : L10n.charCount(item.plainText.count))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary.opacity(0.75))
                    }
                    ScrollView {
                        Text(item.plainText.prefix(8192))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary.opacity(0.92))
                            .lineSpacing(4.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private func miniSegmentButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Color.primary : Color.secondary.opacity(0.8))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    active
                        ? (isDark ? Color.white.opacity(0.16) : Color.white.opacity(0.85))
                        : Color.clear,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    private func base64TextCard(decoded: String, highlightedDecoded: AttributedString?) -> some View {
        let prettyIfJSON = CodeFormatter.format(decoded, language: .json) ?? decoded
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                semanticPill("Base64", tint: .teal)

                HStack(spacing: 1) {
                    miniSegmentButton(
                        title: L10n.pick(zh: "解码", en: "Decoded"),
                        active: showBase64Decoded
                    ) {
                        withAnimation(.easeOut(duration: 0.14)) { showBase64Decoded = true }
                    }
                    miniSegmentButton(
                        title: L10n.pick(zh: "原文", en: "Base64"),
                        active: !showBase64Decoded
                    ) {
                        withAnimation(.easeOut(duration: 0.14)) { showBase64Decoded = false }
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())

                Spacer(minLength: 4)

                Button {
                    appState.pasteCustomText(
                        prettyIfJSON,
                        label: L10n.pick(zh: "Base64 解码", en: "Decoded Base64")
                    )
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 9, weight: .semibold))
                        Text(L10n.pick(zh: "粘贴解码", en: "Paste"))
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 2.5)
                    .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(TactileChipButtonStyle())
            }

            ScrollView([.vertical, .horizontal]) {
                Group {
                    if showBase64Decoded {
                        if let highlightedDecoded {
                            Text(highlightedDecoded)
                                .font(.system(size: 11.5, design: .monospaced))
                        } else {
                            Text(prettyIfJSON.prefix(6144))
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.primary.opacity(0.92))
                        }
                    } else {
                        Text(item.plainText.prefix(4096))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary.opacity(0.9))
                    }
                }
                .lineSpacing(3.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
            }
            .background(
                Color.primary.opacity(isDark ? 0.065 : 0.035),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
        }
    }

    private func jwtCard(
        _ jwt: JWTPreview,
        payloadHighlighted: AttributedString?,
        headerHighlighted: AttributedString?
    ) -> some View {
        let activeJSON = showJWTHeader ? jwt.headerJSON : jwt.payloadJSON
        let activeHighlight = showJWTHeader ? headerHighlighted : payloadHighlighted

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                semanticPill("JWT", tint: .orange)
                if let expiry = jwt.expiryLabel {
                    semanticPill(expiry, tint: (jwt.isExpired == true) ? .red : .green)
                }

                HStack(spacing: 1) {
                    miniSegmentButton(title: "Payload", active: !showJWTHeader) {
                        withAnimation(.easeOut(duration: 0.14)) { showJWTHeader = false }
                    }
                    miniSegmentButton(title: "Header", active: showJWTHeader) {
                        withAnimation(.easeOut(duration: 0.14)) { showJWTHeader = true }
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())

                Spacer(minLength: 2)

                Button {
                    appState.pasteCustomText(activeJSON, label: showJWTHeader ? "JWT Header" : "JWT Payload")
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary.opacity(0.85))
                        .frame(width: 22, height: 20)
                        .background(Color.primary.opacity(isDark ? 0.09 : 0.05), in: Capsule())
                }
                .buttonStyle(TactileChipButtonStyle())
                .help(L10n.pick(zh: "复制解码 JSON", en: "Copy decoded JSON"))
            }

            if !showJWTHeader, let subject = jwt.subject, !subject.isEmpty {
                HStack(spacing: 5) {
                    Text(L10n.pick(zh: "主体", en: "Subject"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(subject)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.9))
                        .lineLimit(1)
                }
            }

            ScrollView([.vertical, .horizontal]) {
                Group {
                    if let activeHighlight {
                        Text(activeHighlight)
                    } else {
                        Text(activeJSON)
                    }
                }
                .font(.system(size: 11, design: .monospaced))
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .background(
                Color.primary.opacity(isDark ? 0.065 : 0.035),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
        }
    }

    private func timestampCard(_ ts: TimestampPreview) -> some View {
        let date = Date(timeIntervalSince1970: ts.epochSeconds)
        let relative = RelativeTimeFormatter.shortString(for: date)
        let secString = "\(Int64(ts.epochSeconds.rounded()))"
        let msString = "\(Int64((ts.epochSeconds * 1000.0).rounded()))"

        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                semanticPill(L10n.pick(zh: "Unix 时间戳", en: "Unix Timestamp"), tint: .blue)
                semanticPill(ts.precisionLabel, tint: .secondary)
                Spacer()
                Text(relative)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.85))
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.pick(zh: "本地时间", en: "Local Time"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Text(ts.localFormatted)
                    .font(.system(size: 19, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)
            }

            VStack(spacing: 4.5) {
                timestampCopyRow(
                    label: L10n.pick(zh: "本地", en: "Local"),
                    value: ts.localFormatted
                )
                timestampCopyRow(label: "ISO", value: ts.iso8601UTC)
                HStack(spacing: 5) {
                    timestampCopyRow(
                        label: L10n.pick(zh: "秒", en: "Sec"),
                        value: secString
                    )
                    timestampCopyRow(
                        label: L10n.pick(zh: "毫秒", en: "ms"),
                        value: msString
                    )
                }
            }

            Spacer(minLength: 0)
        }
    }

    private func timestampCopyRow(label: String, value: String) -> some View {
        Button {
            appState.pasteCustomText(value, label: label)
        } label: {
            HStack(spacing: 5) {
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(value)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 2)
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary.opacity(0.55))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                Color.primary.opacity(isDark ? 0.07 : 0.04),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
        }
        .buttonStyle(TactileChipButtonStyle())
    }

    private func csvTableCard(_ table: CSVTablePreview) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                semanticPill(table.delimiterName, tint: .green)

                Button {
                    appState.pasteCustomText(table.toMarkdownTable(), label: "Markdown")
                } label: {
                    Text(L10n.pick(zh: "转 MD", en: "Markdown"))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
                .buttonStyle(TactileChipButtonStyle())

                if let json = table.toJSONString() {
                    Button {
                        appState.pasteCustomText(json, label: "JSON")
                    } label: {
                        Text(L10n.pick(zh: "转 JSON", en: "JSON"))
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary.opacity(0.9))
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(Color.primary.opacity(isDark ? 0.09 : 0.055), in: Capsule())
                    }
                    .buttonStyle(TactileChipButtonStyle())
                }

                Spacer()
                Text("\(L10n.columnCount(table.headers.count)) · \(L10n.lineCount(table.totalRowCount))")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary.opacity(0.78))
            }

            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 0) {
                    // Header row
                    HStack(spacing: 0) {
                        ForEach(Array(table.headers.enumerated()), id: \.offset) { _, h in
                            Text(h.isEmpty ? "—" : h)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.primary.opacity(0.92))
                                .lineLimit(1)
                                .frame(width: 92, alignment: .leading)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 5)
                        }
                    }
                    .background(Color.primary.opacity(isDark ? 0.11 : 0.065))

                    ForEach(Array(table.rows.enumerated()), id: \.offset) { rIdx, row in
                        HStack(spacing: 0) {
                            ForEach(0..<table.headers.count, id: \.self) { cIdx in
                                let cell = cIdx < row.count ? row[cIdx] : ""
                                Button {
                                    guard !cell.isEmpty else { return }
                                    let colName = cIdx < table.headers.count ? table.headers[cIdx] : "Cell"
                                    appState.pasteCustomText(cell, label: colName)
                                } label: {
                                    Text(cell)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.primary.opacity(0.84))
                                        .lineLimit(1)
                                        .frame(width: 92, alignment: .leading)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 4)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .background(rIdx.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(isDark ? 0.04 : 0.025))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .background(
                Color.primary.opacity(isDark ? 0.05 : 0.025),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
        }
    }

    private func keyValueCard(pairs: [KeyValuePair], title: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                semanticPill(title, tint: .teal)
                Spacer()
                Text(L10n.pick(
                    zh: "\(L10n.shortItemCount(pairs.count)) · 点击复制值",
                    en: "\(L10n.shortItemCount(pairs.count)) · click to copy"
                ))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary.opacity(0.75))
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                        Button {
                            appState.pasteCustomText(pair.value, label: pair.key)
                        } label: {
                            HStack(alignment: .top, spacing: 7) {
                                Text(pair.key)
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Color.accentColor)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(pair.value)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.primary.opacity(0.86))
                                    .lineLimit(2)
                                    .multilineTextAlignment(.trailing)
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary.opacity(0.48))
                                    .padding(.top, 2)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .background(
                                Color.primary.opacity(isDark ? 0.06 : 0.035),
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                        }
                        .buttonStyle(TactileChipButtonStyle())
                    }
                }
            }
        }
    }

    private func singleTokenCard(
        badge: String,
        symbol: String,
        tint: Color,
        value: String,
        actionLabel: String?,
        action: (() -> Void)?
    ) -> some View {
        VStack(spacing: 12) {
            HStack {
                semanticPill(badge, tint: tint)
                Spacer()
            }
            Spacer(minLength: 0)
            ZStack {
                Circle()
                    .fill(tint.opacity(0.14))
                    .frame(width: 48, height: 48)
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(tint)
            }
            Text(value)
                .font(.system(size: 14, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 8)

            if let actionLabel, let action {
                Button(actionLabel, action: action)
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                    .buttonStyle(TactileChipButtonStyle())
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    private func languageTint(_ lang: CodeLanguage) -> Color {
        switch lang {
        case .swift: .orange
        case .python: .blue
        case .typescript, .javascript: .yellow
        case .rust: .red
        case .go: .cyan
        case .sql: .indigo
        case .shell, .dockerfile: .green
        case .html, .css, .xml: .pink
        case .diff: .purple
        default: .teal
        }
    }
}

// MARK: - Universal Single-File Rich Peek (Video Player, Live Office/QL, Live PDF, Animated GIF, ZIP, Code)

private struct SingleFileRichPeekView: View {
    let appState: AppState
    let item: ClipboardItem
    let path: String
    let hasDetectedText: Bool
    let isDark: Bool
    let languageRevision: Int
    let actionBridge: ImageMagicActionBridge
    let canTranslate: Bool
    let onTriggerTranslate: () -> Void

    private var itemID: UUID { item.id }

    @State private var preview: RichFilePreview?
    @State private var isLiveViewSettled: Bool = false
    @State private var renderedFileMarkdown: AttributedString?
    @State private var showFileMarkdownSource: Bool = false
    @State private var showExtractedDocView: Bool = false
    @State private var checksumMatch: ChecksumVerificationResult? = nil
    @State private var audioPlayer = MiniAudioPlayer.shared
    @State private var videoController = InlineVideoPlayerController.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let resolved = preview ?? FilePreviewService.shared.cachedRichPreview(forPath: path)

        ZStack(alignment: .bottomLeading) {
            if let resolved {
                renderedContent(for: resolved)
                    .transition(.opacity)
            } else {
                loadingPlaceholder
                    .transition(.opacity)
            }

            if let checksumMatch {
                fileChecksumBadge(checksumMatch)
                    .padding(7)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .animation(.easeOut(duration: 0.14), value: resolved != nil)
        .animation(.easeOut(duration: 0.16), value: checksumMatch != nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(path)-\(languageRevision)") {
            isLiveViewSettled = false
            renderedFileMarkdown = nil
            showFileMarkdownSource = false
            showExtractedDocView = false
            checksumMatch = nil

            let loaded: RichFilePreview
            if let cached = FilePreviewService.shared.cachedRichPreview(forPath: path) {
                loaded = cached
            } else {
                preview = nil
                loaded = await FilePreviewService.shared.loadRichPreview(forPath: path)
            }
            guard !Task.isCancelled else { return }
            preview = loaded

            // Markdown render for Markdown files
            if loaded.category == .textCode,
               let snippet = loaded.textSnippet,
               case .markdown = loaded.fileTextInsight {
                renderedFileMarkdown = CodeSyntaxHighlighter.renderMarkdownPreview(snippet, isDark: isDark)
            }

            if !loaded.exists {
                return
            }

            // 85ms settle window before activating heavy native live players / QuickLook XPC / PDFView / SHA-256:
            // Rapidly scrubbing across 50 videos, PDFs, or Word/Excel/PPT files spawns ZERO heavy decoders or disk hashes!
            try? await Task.sleep(for: .milliseconds(85))
            guard !Task.isCancelled else { return }

            // Zero-overhead auto SHA-256 verification: only hash once settled AND when clipboard holds a SHA-256 digest!
            let recentHashes = appState.recentChecksumCandidates()
            if !recentHashes.isEmpty && loaded.category != .folder {
                let targetPath = path
                Task(priority: .utility) {
                    guard let digest = await MediaOptimizationService.computeFileSHA256(
                        fileURL: URL(fileURLWithPath: targetPath)
                    ) else { return }
                    guard !Task.isCancelled else { return }
                    let verified = FileChecksumMatcher.verify(fileSHA256: digest, againstRecentCandidates: recentHashes)
                    await MainActor.run {
                        if self.path == targetPath {
                            self.checksumMatch = verified
                        }
                    }
                }
            }
            guard !Task.isCancelled else { return }
            isLiveViewSettled = true

            if loaded.category == .video && loaded.isPlayableVideo {
                videoController.activate(path: path)
            }
        }
        .onDisappear {
            if videoController.activePath == path {
                videoController.stop()
            }
        }
    }

    @ViewBuilder
    private func renderedContent(for info: RichFilePreview) -> some View {
        switch info.category {
        case .image:
            imageFileStage(info: info)

        case .pdf:
            pdfLiveStage(info: info)

        case .video:
            videoPlayerStage(info: info)

        case .audio:
            audioCard(info: info)

        case .textCode:
            textCodeFileStage(info: info)

        case .folder:
            folderCard(info: info)

        case .archive:
            archiveCard(info: info)

        case .document:
            officeAndDocumentLiveStage(info: info)

        case .generic:
            if let img = info.thumbnail {
                documentThumbnailBackdrop(info: info, image: img)
            } else if let text = info.textSnippet, !text.isEmpty {
                ScrollView {
                    Text(text)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.9))
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                genericFileCard(info: info)
            }
        }
    }

    // MARK: - Live Inline Video Stage (Zoomable/Draggable AVPlayerLayer + Speed + Frame Capture + Scrub)

    private func videoPlayerStage(info: RichFilePreview) -> some View {
        let isThisVideoActive = videoController.activePath == info.path && videoController.isReady
        let totalDur = videoController.duration > 0 ? videoController.duration : (info.durationSeconds ?? 0)
        let rateLabel: String = {
            let r = videoController.playbackRate
            if abs(r - 1.0) < 0.05 { return "1×" }
            if abs(r - 2.0) < 0.05 { return "2×" }
            return String(format: "%.1f×", r)
        }()

        return VStack(spacing: 7) {
            // Fixed 28pt Top Bar — matches Image Quick Peek layout & gives instant access to offline MP4/GIF tools
            HStack(spacing: 6) {
                Button {
                    appState.compressVideoToMP4InBackground(filePath: info.path)
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "film")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(L10n.pick(zh: "压缩 MP4", en: "MP4"))
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(.primary.opacity(0.90))
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(isDark ? 0.11 : 0.065), in: Capsule())
                }
                .buttonStyle(TactileChipButtonStyle())
                .help(L10n.pick(zh: "后台转码为更轻量的 H.264 MP4", en: "Transcode to compact H.264 MP4 in background"))

                Button {
                    appState.convertVideoToGIFInBackground(filePath: info.path)
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "sparkles.tv")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(L10n.pick(zh: "转 GIF", en: "GIF"))
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(.primary.opacity(0.90))
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(isDark ? 0.11 : 0.065), in: Capsule())
                }
                .buttonStyle(TactileChipButtonStyle())
                .help(L10n.pick(zh: "截取前 10 秒转为流畅 GIF 动图", en: "Convert clip to animated GIF in background"))

                Spacer(minLength: 4)

                if let w = info.pixelWidth, let h = info.pixelHeight {
                    Text("\(w) × \(h)")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.72))
                }
            }
            .frame(height: 28)

            ZoomableMediaStage(
                resetID: "video-\(info.path)",
                allowRotate: false,
                cornerRadius: 11,
                enableDoubleClickZoomAt1x: true,
                onSingleTapAt1x: info.isPlayableVideo ? {
                    if isThisVideoActive {
                        videoController.togglePlayPause()
                    } else {
                        videoController.activate(path: info.path)
                    }
                } : nil
            ) { transform in
                ZStack {
                    // Instant cached poster frame (0ms flash-free display)
                    if let img = info.thumbnail {
                        Image(nsImage: img)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .scaleEffect(transform.scale)
                            .offset(transform.offset)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Color.black.opacity(0.25)
                    }

                    // Live GPU-composited AVPlayerLayer fades in smoothly once settled & ready
                    if isThisVideoActive, let player = videoController.player {
                        InlineVideoLayerView(
                            player: player,
                            zoomScale: transform.scale,
                            panOffset: transform.offset
                        )
                        .transition(.opacity)
                    }

                    // Play indicator when paused or non-native codec
                    if !isThisVideoActive || !videoController.isPlaying {
                        Image(systemName: "play.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.95))
                            .padding(13)
                            .background(Color.black.opacity(0.45), in: Circle())
                            .allowsHitTesting(false)
                    }
                }
                .background(Color.black.opacity(0.18))
            }
            .overlay(alignment: .bottom) {
            if info.isPlayableVideo {
                HStack(spacing: 6) {
                    Button {
                        if isThisVideoActive {
                            videoController.togglePlayPause()
                        } else {
                            videoController.activate(path: info.path)
                        }
                    } label: {
                        Image(systemName: (isThisVideoActive && videoController.isPlaying) ? "pause.fill" : "play.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)

                    // Scrubbable progress bar
                    ScrubProgressBar(progress: isThisVideoActive ? videoController.progress : 0) { fraction in
                        if isThisVideoActive {
                            videoController.seek(toFraction: fraction)
                        }
                    }
                    .frame(height: 16)

                    if totalDur > 0 {
                        let elapsed = isThisVideoActive ? videoController.currentTime : 0
                        Text("\(FilePreviewService.formatDuration(elapsed))/\(FilePreviewService.formatDuration(totalDur))")
                            .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.9))
                            .fixedSize()
                    }

                    // Playback speed cycle (1× / 1.5× / 2× / 0.5×)
                    Button {
                        if isThisVideoActive {
                            videoController.cyclePlaybackRate()
                        }
                    } label: {
                        Text(rateLabel)
                            .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(abs(videoController.playbackRate - 1.0) > 0.05 ? 1.0 : 0.78))
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(abs(videoController.playbackRate - 1.0) > 0.05 ? 0.22 : 0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.pick(zh: "切换倍速", en: "Playback speed"))

                    // Capture current video frame as PNG image
                    Button {
                        Task { @MainActor in
                            if let png = await videoController.captureCurrentFramePNG() {
                                appState.pasteConvertedImage(
                                    data: png,
                                    isSVG: false,
                                    label: L10n.pick(zh: "视频帧", en: "Video Frame")
                                )
                            }
                        }
                    } label: {
                        Image(systemName: "camera")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.86))
                            .frame(width: 20, height: 20)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.pick(zh: "截取当前画面为图片", en: "Capture current frame as image"))

                    Button {
                        if isThisVideoActive {
                            videoController.toggleMute()
                        }
                    } label: {
                        Image(systemName: videoController.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(videoController.isMuted ? 0.78 : 1.0))
                            .frame(width: 20, height: 20)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(
                        videoController.isMuted
                            ? L10n.pick(zh: "开启声音", en: "Unmute")
                            : L10n.pick(zh: "静音", en: "Mute")
                    )
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: Capsule())
                .environment(\.colorScheme, .dark)
                .padding(7)
            } else {
                Button {
                    appState.openFileWithDefaultApp(path: info.path)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.rectangle.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                        if let dur = info.durationSeconds {
                            Text(FilePreviewService.formatDuration(dur))
                                .font(.system(size: 10, weight: .medium).monospacedDigit())
                            Text("·").opacity(0.5)
                        }
                        Text(L10n.pick(zh: "系统播放", en: "Open"))
                            .font(.system(size: 10, weight: .medium))
                        Text("⌘O")
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .opacity(0.72)
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .environment(\.colorScheme, .dark)
                }
                .buttonStyle(TactileChipButtonStyle())
                .padding(7)
                .help(L10n.pick(zh: "使用系统默认播放器打开 (⌘O)", en: "Open with system player (⌘O)"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Default Live Interactive System Preview (Zoomable QLPreviewView) + Content View Switch

    private func officeAndDocumentLiveStage(info: RichFilePreview) -> some View {
        let filename = URL(fileURLWithPath: info.path).lastPathComponent
        let hasNativeExtracted = (info.officeDocument != nil || info.rtfAttributed != nil)
        let extractedText = info.extractedDocumentText ?? ""
        let canTranslateDoc = canTranslate
            || (!extractedText.isEmpty && OfflineTranslationHelper.plan(for: extractedText, kind: .file, isOCR: true) != nil)

        return VStack(alignment: .leading, spacing: 7) {
            // Single fixed 28pt Top Bar — filename + 1 key copy button + [系统预览 | 内容预览]
            HStack(spacing: 6) {
                Image(nsImage: AssetCache.shared.fileIcon(forPath: info.path))
                    .resizable()
                    .frame(width: 15, height: 15)
                Text(filename)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                if case .spreadsheet(let book) = info.officeDocument, let firstSheet = book.sheets.first {
                    Button {
                        appState.pasteCustomText(firstSheet.toTSV(), label: firstSheet.name)
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "tablecells")
                                .font(.system(size: 9, weight: .semibold))
                            Text(L10n.pick(zh: "复制表格", en: "Copy Sheet"))
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(HoldVTheme.emerald)
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3.5)
                        .background(HoldVTheme.emerald.opacity(isDark ? 0.16 : 0.10), in: Capsule())
                    }
                    .buttonStyle(TactileChipButtonStyle())
                } else if !extractedText.isEmpty {
                    let copyLabel: String = {
                        if case .presentation = info.officeDocument {
                            return L10n.pick(zh: "复制讲稿", en: "Copy Deck")
                        }
                        return L10n.pick(zh: "复制正文", en: "Copy Text")
                    }()
                    Button {
                        appState.pasteCustomText(extractedText, label: copyLabel)
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 9, weight: .semibold))
                            Text(copyLabel)
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(.primary.opacity(0.86))
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3.5)
                        .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
                    }
                    .buttonStyle(TactileChipButtonStyle())
                }

                if hasNativeExtracted {
                    HStack(spacing: 1) {
                        fileSegmentButton(
                            title: L10n.pick(zh: "系统预览", en: "System"),
                            active: !showExtractedDocView
                        ) {
                            withAnimation(HoldVMotion.previewSwitch(reduceMotion: reduceMotion)) { showExtractedDocView = false }
                        }
                        fileSegmentButton(
                            title: L10n.pick(zh: "内容预览", en: "Content"),
                            active: showExtractedDocView
                        ) {
                            withAnimation(HoldVMotion.previewSwitch(reduceMotion: reduceMotion)) { showExtractedDocView = true }
                        }
                    }
                    .padding(2)
                    .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
                } else {
                    semanticPill(info.detailedBadge, tint: documentBadgeTint(forPath: info.path))
                }
            }
            .frame(height: 28)

            ZStack {
                if showExtractedDocView && hasNativeExtracted {
                    OfficeNativeDocumentReaderView(
                        appState: appState,
                        info: info,
                        isDark: isDark,
                        onTriggerTranslate: onTriggerTranslate,
                        canTranslate: canTranslateDoc,
                        onToggleSystemQuickLook: {
                            withAnimation(HoldVMotion.previewSwitch(reduceMotion: reduceMotion)) {
                                showExtractedDocView = false
                            }
                        }
                    )
                    .overlay {
                        LuminousSurfaceSweepOverlay(
                            triggerToken: 1,
                            direction: .topToBottom,
                            tint: HoldVTheme.cobalt,
                            secondaryTint: HoldVTheme.emerald,
                            cornerRadius: 10,
                            duration: 0.44
                        )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(HoldVMotion.previewStageTransition(direction: 0, reduceMotion: reduceMotion))
                } else {
                    // Default for ALL Office & document files (.pptx, .docx, .xlsx, .pages, .numbers, .key, .rtf, etc.):
                    // Live, fully interactive macOS System Preview (multi-slide / multi-page / Excel sheet tabs /
                    // text selection) with crisp Retina vector zoom (pinch, ⌘+scroll, or bottom-right zoom pill).
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isDark ? Color.white.opacity(0.06) : Color.white.opacity(0.86))

                        if let poster = info.thumbnail, !isLiveViewSettled {
                            Image(nsImage: poster)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .padding(6)
                                .transition(.opacity)
                        } else if !isLiveViewSettled {
                            ProgressView()
                                .controlSize(.small)
                                .transition(.opacity)
                        }

                        if isLiveViewSettled {
                            LiveZoomableQuickLookStage(path: info.path)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .transition(.opacity)
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(isDark ? 0.10 : 0.07), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                    .animation(.easeOut(duration: 0.18), value: isLiveViewSettled)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(HoldVMotion.previewStageTransition(direction: 0, reduceMotion: reduceMotion))
                }
            }
            .animation(HoldVMotion.previewSwitch(reduceMotion: reduceMotion), value: showExtractedDocView)
        }
    }

    // MARK: - Live Multi-Page PDF Stage (PDFView)

    private func pdfLiveStage(info: RichFilePreview) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if let img = info.thumbnail {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if isLiveViewSettled {
                LivePDFPreviewView(path: info.path)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .transition(.opacity)
            }

            if let pages = info.pageCount {
                floatingPillBadge(L10n.pick(
                    zh: "PDF · 共 \(pages) 页",
                    en: "PDF · \(pages) \(pages == 1 ? "page" : "pages")"
                ))
            }
        }
        .animation(.easeOut(duration: 0.16), value: isLiveViewSettled)
    }

    // MARK: - Image & Animated GIF Stage (Zoomable, Pannable, Rotatable + Live Text at 1×)

    private func imageFileStage(info: RichFilePreview) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if info.isAnimatedImage && isLiveViewSettled {
                ZoomableMediaStage(
                    resetID: "anim-\(info.path)",
                    allowRotate: true,
                    cornerRadius: 10,
                    enableDoubleClickZoomAt1x: true
                ) { transform in
                    AnimatedImageNSView(
                        path: info.path,
                        zoomScale: transform.scale,
                        panOffset: transform.offset,
                        quarterTurns: transform.quarterTurns
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let img = info.thumbnail {
                ImageMagicPreviewStage(
                    appState: appState,
                    item: item,
                    magicSource: ImageMagicSource(cacheKey: "file:\(info.path)", fileURL: URL(fileURLWithPath: info.path)),
                    resetID: "imgfile-\(info.path)",
                    previewImage: img,
                    highResLoader: {
                        let targetPath = info.path
                        return await Task.detached(priority: .userInitiated) { () -> NSImage? in
                            let url = URL(fileURLWithPath: targetPath)
                            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                            let opts: [CFString: Any] = [
                                kCGImageSourceCreateThumbnailFromImageAlways: true,
                                kCGImageSourceThumbnailMaxPixelSize: 2800,
                                kCGImageSourceCreateThumbnailWithTransform: true
                            ]
                            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
                                ?? CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
                            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                        }.value
                    },
                    liveTextCacheKey: "file-\(info.path)",
                    hasDetectedText: hasDetectedText,
                    hasKnownSensitiveText: item.hasPreDetectedCapability(.privacy)
                        || item.hasPreDetectedCapability(.face)
                        || PrivacyRedactionDetector.hasSensitiveContent(in: item.ocrText),
                    dimensionMetadataText: {
                        let dims = (info.pixelWidth != nil && info.pixelHeight != nil)
                            ? "\(info.pixelWidth!) × \(info.pixelHeight!)"
                            : nil
                        let animTag = L10n.pick(zh: "动图", en: "Animated")
                        let badge = [info.isAnimatedImage ? animTag : nil, dims].compactMap { $0 }.joined(separator: " · ")
                        return badge.isEmpty ? nil : badge
                    }(),
                    canTranslate: canTranslate,
                    onTriggerTranslate: onTriggerTranslate,
                    actionBridge: actionBridge
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                genericFileCard(info: info)
            }

            if info.isAnimatedImage && isLiveViewSettled {
                let dims = (info.pixelWidth != nil && info.pixelHeight != nil)
                    ? "\(info.pixelWidth!) × \(info.pixelHeight!)"
                    : nil
                let animTag = L10n.pick(zh: "动图", en: "Animated")
                let badge = [animTag, dims].compactMap { $0 }.joined(separator: " · ")
                if !badge.isEmpty {
                    floatingPillBadge(badge)
                }
            }
        }
    }

    // MARK: - Syntax-Highlighted Source / CSV / Markdown File Stage

    @ViewBuilder
    private func textCodeFileStage(info: RichFilePreview) -> some View {
        if let snippet = info.textSnippet, !snippet.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(nsImage: AssetCache.shared.fileIcon(forPath: info.path))
                        .resizable()
                        .frame(width: 15, height: 15)
                    Text(URL(fileURLWithPath: info.path).lastPathComponent)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()

                    if case .markdown = info.fileTextInsight {
                        HStack(spacing: 1) {
                            fileSegmentButton(
                                title: L10n.pick(zh: "渲染", en: "Preview"),
                                active: !showFileMarkdownSource
                            ) {
                                withAnimation(.easeOut(duration: 0.14)) { showFileMarkdownSource = false }
                            }
                            fileSegmentButton(
                                title: L10n.pick(zh: "源码", en: "Source"),
                                active: showFileMarkdownSource
                            ) {
                                withAnimation(.easeOut(duration: 0.14)) { showFileMarkdownSource = true }
                            }
                        }
                        .padding(2)
                        .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
                    }

                    if info.fileSize > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: info.fileSize, countStyle: .file))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary.opacity(0.75))
                    }
                }

                if case .csvTable(let table) = info.fileTextInsight {
                    ScrollView([.vertical, .horizontal]) {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 0) {
                                ForEach(Array(table.headers.enumerated()), id: \.offset) { _, h in
                                    Text(h.isEmpty ? "—" : h)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .lineLimit(1)
                                        .frame(width: 92, alignment: .leading)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 5)
                                }
                            }
                            .background(Color.primary.opacity(isDark ? 0.11 : 0.065))

                            ForEach(Array(table.rows.enumerated()), id: \.offset) { rIdx, row in
                                HStack(spacing: 0) {
                                    ForEach(0..<table.headers.count, id: \.self) { cIdx in
                                        let cell = cIdx < row.count ? row[cIdx] : ""
                                        Button {
                                            guard !cell.isEmpty else { return }
                                            let col = cIdx < table.headers.count ? table.headers[cIdx] : "Cell"
                                            appState.pasteCustomText(cell, label: col)
                                        } label: {
                                            Text(cell)
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .lineLimit(1)
                                                .frame(width: 92, alignment: .leading)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 4)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .background(rIdx.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(isDark ? 0.04 : 0.025))
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .background(
                        Color.primary.opacity(isDark ? 0.055 : 0.03),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )
                } else if case .markdown = info.fileTextInsight, !showFileMarkdownSource, let renderedFileMarkdown {
                    ScrollView {
                        Text(renderedFileMarkdown)
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .background(
                        Color.primary.opacity(isDark ? 0.055 : 0.03),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )
                } else {
                    let resolvedLang: CodeLanguage = {
                        if case .json = info.fileTextInsight { return .json }
                        if let extLang = info.fileCodeLanguage { return extLang }
                        if case .code(let detected) = info.fileTextInsight { return detected }
                        return .generic
                    }()
                    let prettyJSON: String? = {
                        if case .json(let pretty, _) = info.fileTextInsight { return pretty }
                        return nil
                    }()
                    InteractiveCodeView(
                        appState: appState,
                        itemID: itemID,
                        badge: info.detailedBadge,
                        tint: .blue,
                        language: resolvedLang,
                        rawSource: snippet,
                        defaultPrettySource: prettyJSON,
                        isDark: isDark
                    )
                }
            }
        } else {
            genericFileCard(info: info)
        }
    }

    private func fileSegmentButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Color.primary : Color.secondary.opacity(0.8))
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(
                    active
                        ? (isDark ? Color.white.opacity(0.16) : Color.white.opacity(0.85))
                        : Color.clear,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Audio / Folder / Archive / Generic Cards

    private func audioCard(info: RichFilePreview) -> some View {
        let playing = audioPlayer.isPlaying(path: info.path)
        let title = info.audioTitle ?? URL(fileURLWithPath: info.path).deletingPathExtension().lastPathComponent
        let totalDur = (playing && audioPlayer.duration > 0) ? audioPlayer.duration : (info.durationSeconds ?? 0)
        let subtitle: String = {
            var parts: [String] = []
            if let artist = info.audioArtist, !artist.isEmpty { parts.append(artist) }
            if totalDur > 0 { parts.append(FilePreviewService.formatDuration(totalDur)) }
            if info.fileSize > 0 {
                parts.append(ByteCountFormatter.string(fromByteCount: info.fileSize, countStyle: .file))
            }
            return parts.joined(separator: " · ")
        }()

        return VStack(spacing: 12) {
            Spacer(minLength: 0)
            if let art = info.thumbnail {
                Image(nsImage: art)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 88, height: 88)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                ZStack {
                    Circle()
                        .fill(Color.primary.opacity(0.07))
                        .frame(width: 70, height: 70)
                    Image(systemName: "waveform")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.8))
                        .symbolEffect(.variableColor.iterative.dimInactiveLayers, isActive: playing)
                }
            }

            VStack(spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.82))
                        .lineLimit(1)
                }
            }

            if playing && totalDur > 0 {
                HStack(spacing: 8) {
                    Text(FilePreviewService.formatDuration(audioPlayer.currentTime))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                    ScrubProgressBar(progress: audioPlayer.progress, tint: .accentColor) { frac in
                        audioPlayer.seek(path: info.path, toFraction: frac)
                    }
                    .frame(height: 14)
                    Text(FilePreviewService.formatDuration(totalDur))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 18)
            }

            Button {
                audioPlayer.toggle(path: info.path)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 11))
                    Text(
                        playing
                            ? L10n.pick(zh: "暂停试听", en: "Pause")
                            : L10n.pick(zh: "轻声试听", en: "Preview Audio")
                    )
                        .font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.09), in: Capsule())
            }
            .buttonStyle(TactileChipButtonStyle())

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    private func folderCard(info: RichFilePreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(nsImage: AssetCache.shared.fileIcon(forPath: info.path))
                    .resizable()
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(URL(fileURLWithPath: info.path).lastPathComponent)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(L10n.pick(
                        zh: "文件夹 · 共 \(info.folderTotalCount) 个项目",
                        en: "Folder · \(L10n.itemCount(info.folderTotalCount))"
                    ))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.8))
                }
                Spacer()
            }

            if info.folderEntries.isEmpty {
                Text(L10n.pick(zh: "空文件夹", en: "Empty Folder"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary.opacity(0.75))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(info.folderEntries) { child in
                            HStack(spacing: 7) {
                                Image(nsImage: AssetCache.shared.fileIcon(forPath: child.path))
                                    .resizable()
                                    .frame(width: 16, height: 16)
                                Text(child.name)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.primary.opacity(0.88))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 1.5)
                        }
                        if info.folderTotalCount > info.folderEntries.count {
                            let more = info.folderTotalCount - info.folderEntries.count
                            Text(L10n.pick(
                                zh: "还有 \(more) 个项目…",
                                en: "\(more) more items…"
                            ))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary.opacity(0.65))
                                .padding(.top, 2)
                        }
                    }
                }
            }
        }
    }

    private func archiveCard(info: RichFilePreview) -> some View {
        ArchiveTreePreviewView(appState: appState, info: info, isDark: isDark)
    }

    private func documentThumbnailBackdrop(info: RichFilePreview, image: NSImage) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            let size = info.fileSize > 0
                ? ByteCountFormatter.string(fromByteCount: info.fileSize, countStyle: .file)
                : nil
            let badge = [info.detailedBadge, size].compactMap { $0 }.joined(separator: " · ")
            if !badge.isEmpty {
                floatingPillBadge(badge)
            }
        }
    }

    private func genericFileCard(info: RichFilePreview) -> some View {
        let url = URL(fileURLWithPath: info.path)
        let ext = url.pathExtension.uppercased()
        let sizeText = info.fileSize > 0
            ? ByteCountFormatter.string(fromByteCount: info.fileSize, countStyle: .file)
            : nil

        return VStack(spacing: 10) {
            Spacer(minLength: 0)
            Image(nsImage: AssetCache.shared.fileIcon(forPath: info.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 58, height: 58)

            VStack(spacing: 3) {
                Text(url.lastPathComponent)
                    .font(.system(size: 13.5, weight: .medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)

                let missingText = L10n.pick(zh: "文件已移动或删除", en: "File moved or deleted")
                let meta = [info.exists ? nil : missingText, ext.isEmpty ? nil : ext, sizeText]
                    .compactMap { $0 }
                    .joined(separator: " · ")
                if !meta.isEmpty {
                    Text(meta)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.8))
                }

                Text(url.deletingLastPathComponent().path)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary.opacity(0.62))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    private func fileChecksumBadge(_ result: ChecksumVerificationResult) -> some View {
        let isMatch: Bool
        let label: String
        let digestToCopy: String
        let tooltip: String
        switch result {
        case .matched(_, let digest, let src):
            isMatch = true
            label = L10n.pick(zh: "SHA-256 一致", en: "SHA-256 Verified")
            digestToCopy = digest
            tooltip = L10n.pick(
                zh: "与剪贴板校验码「\(src)」完全一致 · 点击复制完整 SHA-256",
                en: "Matches clipboard checksum \"\(src)\" · Click to copy full SHA-256"
            )
        case .mismatched(_, let actual, let expected, let src):
            isMatch = false
            label = L10n.pick(zh: "SHA-256 不一致", en: "SHA-256 Mismatch")
            digestToCopy = actual
            tooltip = L10n.pick(
                zh: "实测 \(actual.prefix(10))… ≠ 「\(src)」(\(expected.prefix(10))…) · 点击复制实测哈希",
                en: "Actual \(actual.prefix(10))… != \"\(src)\" (\(expected.prefix(10))…) · Click to copy actual"
            )
        }

        let tint: Color = isMatch ? HoldVTheme.emerald : .red
        return Button {
            appState.copyCustomTextOnly(digestToCopy, label: "SHA-256")
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isMatch ? "checkmark.seal.fill" : "xmark.seal.fill")
                    .font(.system(size: 10, weight: .semibold))
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8.5)
            .padding(.vertical, 4)
            .background(tint.opacity(0.90), in: Capsule())
            .shadow(color: tint.opacity(0.32), radius: 5, y: 1.5)
        }
        .buttonStyle(TactileChipButtonStyle())
        .help(tooltip)
    }

    private var loadingPlaceholder: some View {
        VStack(spacing: 8) {
            Image(nsImage: AssetCache.shared.fileIcon(forPath: path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 46, height: 46)
            Text(URL(fileURLWithPath: path).lastPathComponent)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func documentBadgeTint(forPath path: String) -> Color {
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "doc", "docx", "pages", "wps": .blue
        case "xls", "xlsx", "numbers", "et": .green
        case "ppt", "pptx", "key", "dps": .orange
        case "psd", "ai", "sketch", "fig": .purple
        case "usdz", "obj", "stl": .teal
        default: .secondary
        }
    }
}

// MARK: - Native Live AppKit Preview Bridges (AVPlayerLayer, QLPreviewView, PDFView, Animated NSImageView)

/// Zero-overhead GPU-composited AVPlayerLayer bridge with live zoom & drag-pan transform support.
private final class PlayerLayerHostView: NSView {
    let playerLayer = AVPlayerLayer()
    var zoomScale: CGFloat = 1.0
    var panOffset: CGSize = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = 11
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        applyTransform()
    }

    func applyTransform() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.transform = CATransform3DIdentity
        playerLayer.frame = bounds
        if zoomScale > 1.001 || panOffset != .zero {
            var t = CATransform3DIdentity
            // AppKit NSView layer Y increases upward, while SwiftUI offset.height increases downward
            t = CATransform3DTranslate(t, panOffset.width, -panOffset.height, 0)
            t = CATransform3DScale(t, zoomScale, zoomScale, 1.0)
            playerLayer.transform = t
        }
        CATransaction.commit()
    }
}

private struct InlineVideoLayerView: NSViewRepresentable {
    let player: AVPlayer
    var zoomScale: CGFloat = 1.0
    var panOffset: CGSize = .zero

    func makeNSView(context: Context) -> PlayerLayerHostView {
        let view = PlayerLayerHostView()
        view.playerLayer.player = player
        view.zoomScale = zoomScale
        view.panOffset = panOffset
        return view
    }

    func updateNSView(_ nsView: PlayerLayerHostView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
        if nsView.zoomScale != zoomScale || nsView.panOffset != panOffset {
            nsView.zoomScale = zoomScale
            nsView.panOffset = panOffset
            nsView.applyTransform()
        }
    }

    static func dismantleNSView(_ nsView: PlayerLayerHostView, coordinator: ()) {
        nsView.playerLayer.player = nil
    }
}

/// Shared observable zoom state connecting `ZoomableQuickLookContainerView` with the bottom-right zoom pill.
@MainActor
@Observable
private final class QuickLookZoomState {
    var scale: CGFloat = 1.0
    @ObservationIgnored var onStepZoom: ((CGFloat) -> Void)?
    @ObservationIgnored var onResetZoom: (() -> Void)?

    var isZoomed: Bool { scale > 1.01 }
    var canZoomIn: Bool { scale < ZoomableQuickLookContainerView.maxScale - 0.01 }
    var percentText: String { "\(Int((scale * 100).rounded()))%" }
}

/// Interactive, Retina-vector-zoomable host for Apple's `QLPreviewView`:
/// - For `WKWebView`-backed Office bundles (`.docx`, `.doc`, `.xlsx`, `.xls`, `.rtf`, `.rtfd`), drives
///   native `WKWebView.setMagnification` so scrolling, Excel sheet tabs, links, and text selection remain
///   100% operable at every zoom level (100%–400%).
/// - For `QLPDFContainerView`-backed slide/page bundles (`.pptx`, `.ppt`, `.key`, `.pages`, `.numbers`),
///   resizes `QLPreviewView` cleanly inside an `NSScrollView` so `QLPDFLayer` re-renders every slide at full
///   Retina vector sharpness, with 100% native slide scrolling at 1× and smooth 2D drag/scroll panning when zoomed.
private final class ZoomableQuickLookContainerView: NSView {
    static let minScale: CGFloat = 1.0
    static let maxScale: CGFloat = 4.0

    let scrollView: NSScrollView
    let previewView: QLPreviewView
    weak var zoomState: QuickLookZoomState?

    private(set) var zoomScale: CGFloat = 1.0
    nonisolated(unsafe) private var localMonitor: Any?
    private var isDraggingPan: Bool = false
    private var dragStartScreenPoint: NSPoint = .zero
    private var dragStartScrollOrigin: NSPoint = .zero
    private var lastAppliedBoundsSize: CGSize = .zero

    override init(frame frameRect: NSRect) {
        let initialFrame = (frameRect.width > 1 && frameRect.height > 1)
            ? frameRect
            : NSRect(x: 0, y: 0, width: 364, height: 296)
        self.scrollView = NSScrollView(frame: NSRect(origin: .zero, size: initialFrame.size))
        self.previewView = QLPreviewView(frame: NSRect(origin: .zero, size: initialFrame.size), style: .normal)
            ?? QLPreviewView(frame: NSRect(origin: .zero, size: initialFrame.size))
        super.init(frame: initialFrame)

        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.autoresizingMask = [.width, .height]

        previewView.shouldCloseWithWindow = false
        previewView.autostarts = true
        scrollView.documentView = previewView
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installEventMonitorIfNeeded()
        } else {
            removeEventMonitor()
        }
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        guard bounds.width > 1, bounds.height > 1 else { return }

        if let wk = findEmbeddedWebView() {
            wk.allowsMagnification = true
            if abs(previewView.frame.width - bounds.width) > 0.5 || abs(previewView.frame.height - bounds.height) > 0.5 {
                previewView.frame = NSRect(origin: .zero, size: bounds.size)
            }
        } else if zoomScale <= 1.001 {
            if abs(previewView.frame.width - bounds.width) > 0.5 || abs(previewView.frame.height - bounds.height) > 0.5 {
                previewView.frame = NSRect(origin: .zero, size: bounds.size)
                scrollView.contentView.scroll(to: .zero)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        } else if abs(lastAppliedBoundsSize.width - bounds.width) > 0.5 || abs(lastAppliedBoundsSize.height - bounds.height) > 0.5 {
            let scaledW = round(bounds.width * zoomScale)
            let scaledH = round(bounds.height * zoomScale)
            previewView.frame = NSRect(origin: .zero, size: CGSize(width: scaledW, height: scaledH))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        lastAppliedBoundsSize = bounds.size
    }

    func loadPreviewItem(path: String) {
        resetZoomInternal(notify: true)
        previewView.previewItem = URL(fileURLWithPath: path) as NSURL
    }

    func stepZoom(factor: CGFloat) {
        let base = currentEffectiveScale()
        let next = base * factor
        let snapped = (factor < 1.0 && next < 1.08) ? 1.0 : next
        applyZoom(to: snapped, anchorInContainer: nil)
    }

    func resetZoom() {
        applyZoom(to: 1.0, anchorInContainer: nil)
    }

    func teardown() {
        removeEventMonitor()
        previewView.previewItem = nil
        previewView.close()
    }

    private func resetZoomInternal(notify: Bool) {
        isDraggingPan = false
        zoomScale = 1.0
        if let wk = findEmbeddedWebView() {
            wk.allowsMagnification = true
            wk.setMagnification(1.0, centeredAt: NSPoint(x: wk.bounds.midX, y: wk.bounds.midY))
        }
        if bounds.width > 1, bounds.height > 1 {
            previewView.frame = NSRect(origin: .zero, size: bounds.size)
        }
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        if notify {
            zoomState?.scale = 1.0
        }
    }

    private func findEmbeddedWebView(in view: NSView? = nil) -> WKWebView? {
        let root = view ?? previewView
        if let wk = root as? WKWebView {
            return wk
        }
        for sub in root.subviews {
            if let found = findEmbeddedWebView(in: sub) {
                return found
            }
        }
        return nil
    }

    private func currentEffectiveScale() -> CGFloat {
        if let wk = findEmbeddedWebView() {
            return max(Self.minScale, min(Self.maxScale, wk.magnification))
        }
        return zoomScale
    }

    private func applyZoom(to rawScale: CGFloat, anchorInContainer: NSPoint?) {
        var clamped = min(max(rawScale, Self.minScale), Self.maxScale)
        if clamped < 1.02 {
            clamped = 1.0
        }

        if let wk = findEmbeddedWebView() {
            wk.allowsMagnification = true
            if abs(previewView.frame.width - bounds.width) > 0.5 || abs(previewView.frame.height - bounds.height) > 0.5 {
                previewView.frame = NSRect(origin: .zero, size: bounds.size)
            }
            let centerInWK: NSPoint
            if let anchor = anchorInContainer {
                centerInWK = wk.convert(anchor, from: self)
            } else {
                centerInWK = NSPoint(x: wk.bounds.midX, y: wk.bounds.midY)
            }
            wk.setMagnification(clamped, centeredAt: centerInWK)
            zoomScale = clamped
            zoomState?.scale = clamped
            return
        }

        let vp = scrollView.contentView.bounds.size
        guard vp.width > 1, vp.height > 1 else { return }

        let oldW = max(1, previewView.frame.width)
        let oldH = max(1, previewView.frame.height)
        let oldOrigin = scrollView.documentVisibleRect.origin
        let anchor = anchorInContainer ?? NSPoint(x: vp.width * 0.5, y: vp.height * 0.5)
        let clampedAnchorX = min(max(anchor.x, 0), vp.width)
        let clampedAnchorY = min(max(anchor.y, 0), vp.height)

        let fracX = (oldOrigin.x + clampedAnchorX) / oldW
        let fracY = (oldOrigin.y + clampedAnchorY) / oldH

        let newW = round(vp.width * clamped)
        let newH = round(vp.height * clamped)
        previewView.frame = NSRect(origin: .zero, size: CGSize(width: newW, height: newH))

        let maxOriginX = max(0, newW - vp.width)
        let maxOriginY = max(0, newH - vp.height)
        let nextX = (clamped <= 1.001) ? 0 : min(max(0, fracX * newW - clampedAnchorX), maxOriginX)
        let nextY = (clamped <= 1.001) ? 0 : min(max(0, fracY * newH - clampedAnchorY), maxOriginY)

        scrollView.contentView.scroll(to: NSPoint(x: nextX, y: nextY))
        scrollView.reflectScrolledClipView(scrollView.contentView)

        zoomScale = clamped
        lastAppliedBoundsSize = bounds.size
        zoomState?.scale = clamped
    }

    private func installEventMonitorIfNeeded() {
        guard localMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [
            .magnify,
            .smartMagnify,
            .scrollWheel,
            .leftMouseDown,
            .leftMouseDragged,
            .leftMouseUp
        ]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalEvent(event)
        }
    }

    private func removeEventMonitor() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    private func isEventTargetingPreviewContent(_ event: NSEvent) -> Bool {
        guard let window = self.window, event.window === window, !isHiddenOrHasHiddenAncestor else {
            return false
        }
        let localPt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(localPt) else { return false }
        // Never hijack events aimed at sibling SwiftUI overlay controls (e.g. bottom-right `- 100% +` pill)
        if let hit = window.contentView?.hitTest(event.locationInWindow),
           !hit.isDescendant(of: self) {
            return false
        }
        return true
    }

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        if event.type == .leftMouseDragged, isDraggingPan {
            let current = NSEvent.mouseLocation
            let dx = current.x - dragStartScreenPoint.x
            let dy = current.y - dragStartScreenPoint.y
            panScrollView(to: NSPoint(
                x: dragStartScrollOrigin.x - dx,
                y: dragStartScrollOrigin.y - dy
            ))
            return nil
        }
        if event.type == .leftMouseUp, isDraggingPan {
            isDraggingPan = false
            NSCursor.arrow.set()
            return nil
        }

        guard isEventTargetingPreviewContent(event) else { return event }
        let localPt = convert(event.locationInWindow, from: nil)

        switch event.type {
        case .magnify:
            if let wk = findEmbeddedWebView() {
                wk.allowsMagnification = true
                // Let WKWebView pinch-zoom natively and mirror its live magnification to the zoom pill.
                DispatchQueue.main.async { [weak self, weak wk] in
                    guard let self, let wk else { return }
                    let live = min(max(wk.magnification, Self.minScale), Self.maxScale)
                    self.zoomScale = live
                    self.zoomState?.scale = live
                }
                return event
            }
            let factor = max(0.5, 1.0 + event.magnification)
            applyZoom(to: zoomScale * factor, anchorInContainer: localPt)
            return nil

        case .smartMagnify:
            let next: CGFloat = (currentEffectiveScale() > 1.05) ? 1.0 : 2.0
            applyZoom(to: next, anchorInContainer: localPt)
            return nil

        case .scrollWheel:
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if mods.contains(.command) || mods.contains(.option) {
                let rawDelta = event.hasPreciseScrollingDeltas ? (event.scrollingDeltaY * 0.008) : (event.scrollingDeltaY * 0.09)
                guard abs(rawDelta) > 0.0005 else { return nil }
                let factor = max(0.65, min(1.5, 1.0 + rawDelta))
                applyZoom(to: currentEffectiveScale() * factor, anchorInContainer: localPt)
                return nil
            }

            // WKWebView natively scrolls both X/Y & pages at any zoom level;
            // QLPDFContainerView natively scrolls slides at 100%.
            if findEmbeddedWebView() != nil || zoomScale <= 1.001 {
                return event
            }

            // Zoomed PDF/Slide Quick Look: pan smoothly within the enlarged viewport;
            // at the top/bottom vertical boundary, allow pure vertical scroll to advance slides!
            let dx = event.hasPreciseScrollingDeltas ? event.scrollingDeltaX : (event.scrollingDeltaX * 14)
            let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : (event.scrollingDeltaY * 14)
            let cur = scrollView.documentVisibleRect.origin
            let vp = scrollView.contentView.bounds.size
            let maxX = max(0, previewView.frame.width - vp.width)
            let maxY = max(0, previewView.frame.height - vp.height)
            let desiredX = min(max(0, cur.x - dx), maxX)
            let desiredY = min(max(0, cur.y + dy), maxY)
            let didPanX = abs(desiredX - cur.x) > 0.25
            let didPanY = abs(desiredY - cur.y) > 0.25
            if !didPanX && !didPanY && abs(dy) > abs(dx) {
                return event
            }
            panScrollView(to: NSPoint(x: desiredX, y: desiredY))
            return nil

        case .leftMouseDown:
            // At 100% or inside WKWebView, pass every click straight through so Excel sheet tabs,
            // links, and native text selection remain 100% operable.
            if findEmbeddedWebView() != nil || zoomScale <= 1.001 {
                return event
            }
            if event.clickCount == 2 {
                resetZoom()
                return nil
            }
            isDraggingPan = true
            dragStartScreenPoint = NSEvent.mouseLocation
            dragStartScrollOrigin = scrollView.documentVisibleRect.origin
            NSCursor.closedHand.set()
            return nil

        default:
            return event
        }
    }

    private func panScrollView(to origin: NSPoint) {
        let vp = scrollView.contentView.bounds.size
        let maxX = max(0, previewView.frame.width - vp.width)
        let maxY = max(0, previewView.frame.height - vp.height)
        let clamped = NSPoint(
            x: min(max(0, origin.x), maxX),
            y: min(max(0, origin.y), maxY)
        )
        scrollView.contentView.scroll(to: clamped)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

private struct LiveQuickLookRepresentable: NSViewRepresentable {
    let path: String
    let zoomState: QuickLookZoomState

    final class Coordinator {
        var currentPath: String?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ZoomableQuickLookContainerView {
        let container = ZoomableQuickLookContainerView(frame: NSRect(x: 0, y: 0, width: 364, height: 296))
        container.zoomState = zoomState
        zoomState.onStepZoom = { [weak container] factor in
            container?.stepZoom(factor: factor)
        }
        zoomState.onResetZoom = { [weak container] in
            container?.resetZoom()
        }
        context.coordinator.currentPath = path
        container.loadPreviewItem(path: path)
        return container
    }

    func updateNSView(_ nsView: ZoomableQuickLookContainerView, context: Context) {
        nsView.zoomState = zoomState
        zoomState.onStepZoom = { [weak nsView] factor in
            nsView?.stepZoom(factor: factor)
        }
        zoomState.onResetZoom = { [weak nsView] in
            nsView?.resetZoom()
        }
        if context.coordinator.currentPath != path {
            context.coordinator.currentPath = path
            nsView.loadPreviewItem(path: path)
        }
    }

    static func dismantleNSView(_ nsView: ZoomableQuickLookContainerView, coordinator: Coordinator) {
        nsView.teardown()
    }
}

/// Live interactive macOS System Preview (`QLPreviewView`) paired with a bottom-right hover zoom pill
/// (`- 100% +`) positioned cleanly away from Excel's top-left sheet tabs and document titles.
private struct LiveZoomableQuickLookStage: View {
    let path: String
    @State private var zoomState = QuickLookZoomState()
    @State private var isHovered: Bool = false

    var body: some View {
        LiveQuickLookRepresentable(path: path, zoomState: zoomState)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottomTrailing) {
                if isHovered || zoomState.isZoomed {
                    HStack(spacing: 2) {
                        Button {
                            zoomState.onStepZoom?(1.0 / 1.35)
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.white.opacity(zoomState.isZoomed ? 0.95 : 0.42))
                                .frame(width: 20, height: 20)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!zoomState.isZoomed)
                        .help(L10n.pick(zh: "缩小", en: "Zoom Out"))

                        Button {
                            zoomState.onResetZoom?()
                        } label: {
                            Text(zoomState.percentText)
                                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.95))
                                .frame(minWidth: 32)
                                .padding(.horizontal, 2)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.pick(
                            zh: "点击还原 100%（双指捏合 / ⌘+滚轮缩放）",
                            en: "Reset to 100% (pinch or ⌘+scroll to zoom)"
                        ))

                        Button {
                            zoomState.onStepZoom?(1.35)
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.white.opacity(zoomState.canZoomIn ? 0.95 : 0.42))
                                .frame(width: 20, height: 20)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!zoomState.canZoomIn)
                        .help(L10n.pick(zh: "放大", en: "Zoom In"))
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2.5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                    }
                    .environment(\.colorScheme, .dark)
                    .padding(8)
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.14), value: isHovered || zoomState.isZoomed)
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

/// Off-main async QR stage so SwiftUI `body` hits O(1) cache synchronously and never blocks on CoreImage.
private struct AsyncQRCodeStageView: View {
    let payload: String
    let dimension: CGFloat
    @State private var loadedImage: NSImage?

    var body: some View {
        let displayImage = QRCodeGenerator.shared.cachedQRImage(for: payload, dimension: dimension) ?? loadedImage
        VStack(spacing: 10) {
            Spacer(minLength: 0)
            if let qrImg = displayImage {
                Image(nsImage: qrImg)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: dimension, height: dimension)
                    .padding(10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        LuminousSurfaceSweepOverlay(
                            triggerToken: 1,
                            direction: .topToBottom,
                            tint: Color(red: 0.08, green: 0.72, blue: 0.66),
                            secondaryTint: HoldVTheme.cobalt,
                            cornerRadius: 14,
                            duration: 0.44
                        )
                    }
                    .shadow(color: Color.black.opacity(0.08), radius: 8, y: 2)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: dimension + 20, height: dimension + 20)
            }
            Text(L10n.pick(zh: "手机扫码直接获取", en: "Scan with your phone"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: payload) {
            if let cached = QRCodeGenerator.shared.cachedQRImage(for: payload, dimension: dimension) {
                loadedImage = cached
                return
            }
            loadedImage = nil
            let rendered = await QRCodeGenerator.shared.generateQRImageAsync(for: payload, dimension: dimension)
            guard !Task.isCancelled else { return }
            loadedImage = rendered
        }
    }
}

/// Native multi-page continuous PDFKit preview view with non-blocking off-main `PDFDocument` loading.
private struct LivePDFPreviewView: NSViewRepresentable {
    let path: String

    final class Coordinator {
        var currentPath: String?
        var loadGeneration: UInt64 = 0

        func loadAsync(path: String, into pdfView: PDFView) {
            currentPath = path
            loadGeneration &+= 1
            let gen = loadGeneration
            pdfView.document = nil
            let url = URL(fileURLWithPath: path)
            DispatchQueue.global(qos: .userInitiated).async { [weak self, weak pdfView] in
                let doc = PDFDocument(url: url)
                DispatchQueue.main.async {
                    guard let self, let pdfView, self.loadGeneration == gen else { return }
                    pdfView.document = doc
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.wantsLayer = true
        pdfView.layer?.cornerRadius = 10
        pdfView.layer?.masksToBounds = true
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = .clear
        context.coordinator.loadAsync(path: path, into: pdfView)
        return pdfView
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if context.coordinator.currentPath != path {
            context.coordinator.loadAsync(path: path, into: nsView)
        }
    }

    static func dismantleNSView(_ nsView: PDFView, coordinator: Coordinator) {
        coordinator.loadGeneration &+= 1
        coordinator.currentPath = nil
        nsView.document = nil
    }
}

/// Animated GIF / WebP NSImageView bridge with smooth GPU zoom, pan, and 90° rotation.
private final class AnimatedImageContainerNSView: NSView {
    let imageView = NSImageView()
    var zoomScale: CGFloat = 1.0
    var panOffset: CGSize = .zero
    var quarterTurns: Int = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = 10

        imageView.wantsLayer = true
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.animates = true
        imageView.canDrawSubviewsIntoLayer = true
        addSubview(imageView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        applyTransform()
    }

    func applyTransform() {
        imageView.frame = bounds
        guard let ivLayer = imageView.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w = bounds.width
        let h = bounds.height
        let cx = w * 0.5
        let cy = h * 0.5
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, cx + panOffset.width, cy - panOffset.height, 0)
        t = CATransform3DScale(t, zoomScale, zoomScale, 1.0)
        if quarterTurns % 4 != 0 {
            let radians = -CGFloat(quarterTurns) * (.pi / 2.0)
            t = CATransform3DRotate(t, radians, 0, 0, 1)
        }
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        ivLayer.transform = t
        CATransaction.commit()
    }
}

private struct AnimatedImageNSView: NSViewRepresentable {
    let path: String
    var zoomScale: CGFloat = 1.0
    var panOffset: CGSize = .zero
    var quarterTurns: Int = 0

    func makeNSView(context: Context) -> AnimatedImageContainerNSView {
        let container = AnimatedImageContainerNSView()
        container.imageView.image = NSImage(contentsOfFile: path)
        container.zoomScale = zoomScale
        container.panOffset = panOffset
        container.quarterTurns = quarterTurns
        return container
    }

    func updateNSView(_ nsView: AnimatedImageContainerNSView, context: Context) {
        nsView.imageView.animates = true
        if nsView.zoomScale != zoomScale || nsView.panOffset != panOffset || nsView.quarterTurns != quarterTurns {
            nsView.zoomScale = zoomScale
            nsView.panOffset = panOffset
            nsView.quarterTurns = quarterTurns
            nsView.applyTransform()
        }
    }

    static func dismantleNSView(_ nsView: AnimatedImageContainerNSView, coordinator: ()) {
        nsView.imageView.animates = false
        nsView.imageView.image = nil
    }
}

// MARK: - Interactive Scrub Progress Bar (Video & Audio)

private struct ScrubProgressBar: View {
    let progress: Double
    var tint: Color = .white
    let onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let fillWidth = width * min(max(progress, 0), 1)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(tint.opacity(0.24))
                    .frame(height: 3.5)

                Capsule()
                    .fill(tint.opacity(0.95))
                    .frame(width: fillWidth, height: 3.5)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        onSeek(Double(value.location.x / width))
                    }
            )
        }
    }
}

// MARK: - Interactive Async Multi-File Batch Peek (Level-1 List -> Level-2 Single File Detail)

private struct MultiFilePeekView: View {
    let appState: AppState
    let paths: [String]
    let isDark: Bool
    let onSelectFile: (String) -> Void

    private var mergeablePDFCount: Int {
        paths.reduce(0) { acc, path in
            let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
            let eligible = (ext == "pdf" || ClipboardItem.imageFileExtensions.contains(ext))
                && FileManager.default.fileExists(atPath: path)
            return acc + (eligible ? 1 : 0)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                semanticPill(
                    L10n.pick(
                        zh: "多文件 · \(paths.count) 项",
                        en: "Multiple Files · \(paths.count)"
                    ),
                    tint: .blue
                )

                Text(L10n.pick(zh: "点击查看详情", en: "Click to inspect"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary.opacity(0.72))
                    .lineLimit(1)

                Spacer(minLength: 4)

                if mergeablePDFCount >= 2 {
                    Button {
                        appState.mergeFilePathsToPDF(paths)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "doc.fill.badge.plus")
                                .font(.system(size: 9, weight: .semibold))
                            Text("PDF")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(HoldVTheme.accent(for: isDark ? .dark : .light))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(HoldVTheme.cobalt.opacity(isDark ? 0.18 : 0.11), in: Capsule())
                    }
                    .buttonStyle(TactileChipButtonStyle())
                    .help(L10n.pick(zh: "合并其中的图片/PDF 为单个 PDF", en: "Merge images/PDFs into one PDF"))
                }

                Button {
                    appState.zipFilePathsInBackground(paths)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "doc.zipper")
                            .font(.system(size: 9, weight: .semibold))
                        Text("ZIP")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(HoldVTheme.emerald)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(HoldVTheme.emerald.opacity(isDark ? 0.16 : 0.10), in: Capsule())
                }
                .buttonStyle(TactileChipButtonStyle())
                .help(L10n.pick(zh: "打包为 Windows 干净 ZIP", en: "Create clean ZIP archive"))
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(paths, id: \.self) { path in
                        AsyncMultiFileRow(
                            path: path,
                            isDark: isDark,
                            onSelect: { onSelectFile(path) }
                        )
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct AsyncMultiFileRow: View {
    let path: String
    let isDark: Bool
    let onSelect: () -> Void

    @State private var thumb: NSImage?
    @State private var exists: Bool = true
    @State private var fileSize: Int64 = 0
    @State private var isHovered: Bool = false

    var body: some View {
        let url = URL(fileURLWithPath: path)
        let cat = FilePreviewCategory.classify(path: path)
        let badge = FilePreviewCategory.detailedBadge(forPath: path, category: cat)
        let sizeText = fileSize > 0
            ? ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
            : nil

        Button(action: onSelect) {
            HStack(spacing: 9) {
                if let thumb {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 30, height: 24)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                } else {
                    Image(nsImage: AssetCache.shared.fileIcon(forPath: path))
                        .resizable()
                        .frame(width: 24, height: 24)
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(url.lastPathComponent)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.94))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if !exists {
                            Text(L10n.pick(zh: "已移动", en: "Moved"))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.orange)
                        }
                    }

                    HStack(spacing: 5) {
                        Text(badge)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary.opacity(0.82))
                        if let sizeText {
                            Text("·")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary.opacity(0.5))
                            Text(sizeText)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary.opacity(0.75))
                        }
                    }
                    .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(isHovered ? HoldVTheme.accent(for: isDark ? .dark : .light) : .secondary.opacity(0.45))
                    .offset(x: isHovered ? 1.5 : 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(
                        isHovered
                            ? HoldVTheme.cobalt.opacity(isDark ? 0.16 : 0.09)
                            : Color.primary.opacity(isDark ? 0.05 : 0.03)
                    )
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .strokeBorder(
                        isHovered
                            ? HoldVTheme.cobalt.opacity(isDark ? 0.34 : 0.22)
                            : Color.primary.opacity(isDark ? 0.07 : 0.045),
                        lineWidth: 0.55
                    )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .onHover { hovering in
            isHovered = hovering
        }
        .disabled(!exists)
        .help(L10n.pick(zh: "点击进入文件详情预览与操作", en: "Click to open file detail preview & actions"))
        .task(id: path) {
            let fileExists = FileManager.default.fileExists(atPath: path)
            exists = fileExists
            guard fileExists else { return }
            fileSize = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
            thumb = await FilePreviewService.shared.loadListThumbnail(forPath: path)
        }
    }
}

// MARK: - Shared Helpers & Blob Stage

private func semanticPill(_ text: String, tint: Color) -> some View {
    Text(text)
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(tint == .secondary ? Color.secondary : tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background((tint == .secondary ? Color.primary : tint).opacity(0.12), in: Capsule())
}

private func floatingPillBadge(_ text: String) -> some View {
    Text(text)
        .font(.system(size: 10, weight: .medium).monospacedDigit())
        .foregroundStyle(.white.opacity(0.95))
        .padding(.horizontal, 7.5)
        .padding(.vertical, 3)
        .background(Color.black.opacity(0.48), in: Capsule())
        .padding(7)
}

enum RelativeTimeFormatter {
    static func shortString(for date: Date, now: Date = Date()) -> String {
        L10n.relativeTime(for: date, now: now)
    }
}

private struct AsyncBlobPreviewStage: View {
    let appState: AppState
    let item: ClipboardItem
    let fullKey: String?
    let thumbKey: String?
    let hasDetectedText: Bool
    let blobs: BlobStorage
    let actionBridge: ImageMagicActionBridge
    let canTranslate: Bool
    let onTriggerTranslate: (() -> Void)?
    @State private var fullImage: NSImage?

    private var itemID: UUID { item.id }

    private var magicSource: ImageMagicSource? {
        guard let key = fullKey ?? thumbKey else { return nil }
        let url = blobs.url(forKey: key)
        return ImageMagicSource(cacheKey: "blob:\(key)", fileURL: url)
    }

    var body: some View {
        let highRes = fullImage ?? AssetCache.shared.cachedBlobImage(forKey: fullKey, maxPixels: 960)
        let thumbFallback = AssetCache.shared.cachedBlobImage(forKey: thumbKey, maxPixels: 160)

        ZStack {
            if let highRes {
                let dims: String? = {
                    let w = Int(highRes.size.width.rounded())
                    let h = Int(highRes.size.height.rounded())
                    return (w > 0 && h > 0) ? "\(w) × \(h)" : nil
                }()
                ImageMagicPreviewStage(
                    appState: appState,
                    item: item,
                    magicSource: magicSource,
                    resetID: "blob-\(itemID.uuidString)",
                    previewImage: highRes,
                    highResLoader: {
                        await AssetCache.shared.loadBlobImageAsync(
                            forKey: fullKey ?? thumbKey,
                            blobs: blobs,
                            maxPixels: 2800
                        )
                    },
                    liveTextCacheKey: "blob-hi-\(fullKey ?? thumbKey ?? itemID.uuidString)",
                    hasDetectedText: hasDetectedText,
                    hasKnownSensitiveText: item.hasPreDetectedCapability(.privacy)
                        || item.hasPreDetectedCapability(.face)
                        || PrivacyRedactionDetector.hasSensitiveContent(in: item.ocrText),
                    dimensionMetadataText: dims,
                    canTranslate: canTranslate,
                    onTriggerTranslate: onTriggerTranslate,
                    actionBridge: actionBridge
                )
                .transition(.opacity)
            } else if let thumbFallback {
                VStack(spacing: 7) {
                    Color.clear.frame(height: 28)
                    Image(nsImage: thumbFallback)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .transition(.opacity)
            } else {
                VStack(spacing: 7) {
                    Color.clear.frame(height: 28)
                    Image(systemName: "photo")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: highRes != nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: fullKey) {
            if let cached = AssetCache.shared.cachedBlobImage(forKey: fullKey, maxPixels: 960) {
                fullImage = cached
                return
            }
            fullImage = nil
            fullImage = await AssetCache.shared.loadBlobImageAsync(
                forKey: fullKey ?? thumbKey,
                blobs: blobs,
                maxPixels: 960
            )
        }
    }
}

// MARK: - Offline Vision Magic Wand Stage (Strict 2-Zone: Fixed 28pt Top Bar + Pure Zero-Jump Canvas)

private struct ImageMagicPreviewStage: View {
    private enum ActiveMode: Equatable {
        case original
        case cutout
        case redact
    }

    let appState: AppState
    let item: ClipboardItem
    let magicSource: ImageMagicSource?
    let resetID: String
    let previewImage: NSImage
    let highResLoader: @MainActor () async -> NSImage?
    let liveTextCacheKey: String
    let hasDetectedText: Bool
    let hasKnownSensitiveText: Bool
    let dimensionMetadataText: String?
    let canTranslate: Bool
    let onTriggerTranslate: (() -> Void)?
    let actionBridge: ImageMagicActionBridge

    private var itemID: UUID { item.id }
    private var liveTextSelection: LiveTextSelectionBridge { LiveTextSelectionBridge.shared }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var ultraResImage: NSImage?
    @State private var activeMode: ActiveMode = .original
    @State private var isProcessing: Bool = false
    @State private var processingMode: ActiveMode = .original

    // Cutout & Sticker state
    @State private var liftArtifact: SubjectLiftArtifact?
    @State private var stickerBorder: Bool = false
    @State private var subjectLiftBounce: Bool = false

    // Smart Privacy Redact state
    @State private var redactArtifact: RedactionArtifact?
    @State private var redactStyle: RedactionStyle = .frostedGlass
    @State private var includeFaces: Bool = true
    @State private var includeText: Bool = true
    @State private var isAutoRedacted: Bool = false
    @State private var userDismissedAutoRedactForID: UUID? = nil

    // Live rendered output & reveal feedback
    @State private var renderedResult: ImageMagicRenderedResult?
    @State private var inlineNotice: (text: String, symbol: String)?
    @State private var activeTask: Task<Void, Never>?
    @State private var noticeTask: Task<Void, Never>?
    @State private var contourRevealToken: Int = 0
    @State private var redactRevealToken: Int = 0

    private var isMagicActive: Bool {
        activeMode != .original && renderedResult != nil
    }

    var body: some View {
        let _ = appState.languageRevision
        VStack(spacing: 7) {
            // Fixed-height 28pt Top Bar — NEVER hides or changes height when switching between
            // Original / Auto-Redact / Cutout (0px layout jump!).
            imageTopActionBar
                .frame(height: 28)

            ZStack {
                ZoomableMediaStage(
                    resetID: "\(resetID)-\(activeMode)",
                    allowRotate: true,
                    cornerRadius: 10,
                    enableDoubleClickZoomAt1x: activeMode != .original || !hasDetectedText
                ) { transform in
                    if let magicImg = renderedResult?.previewImage, activeMode != .original {
                        ZStack {
                            if activeMode == .cutout {
                                CheckerboardBackdrop(tileSize: 8)
                                    .opacity(colorScheme == .dark ? 0.55 : 0.72)
                                    .transition(.opacity)
                            }
                            if activeMode == .redact,
                               let artifact = redactArtifact,
                               redactRevealToken > 0 {
                                let activeRegions = artifact.regions.filter {
                                    $0.category.isFace ? includeFaces : includeText
                                }
                                ProgressBarRedactionRevealView(
                                    originalImage: previewImage,
                                    redactedImage: magicImg,
                                    regions: activeRegions,
                                    triggerToken: redactRevealToken
                                )
                                .rotationEffect(.degrees(Double(transform.quarterTurns) * 90.0))
                                .scaleEffect(transform.scale)
                                .offset(transform.offset)
                            } else if activeMode == .cutout {
                                CutoutPeelRevealView(
                                    originalImage: previewImage,
                                    cutoutImage: magicImg,
                                    contourImage: renderedResult?.contourImage,
                                    stickerBorder: stickerBorder,
                                    isBouncing: subjectLiftBounce,
                                    triggerToken: max(1, contourRevealToken)
                                )
                                .rotationEffect(.degrees(Double(transform.quarterTurns) * 90.0))
                                .scaleEffect(transform.scale)
                                .offset(transform.offset)
                            } else {
                                Image(nsImage: magicImg)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fit)
                                    .rotationEffect(.degrees(Double(transform.quarterTurns) * 90.0))
                                    .scaleEffect(transform.scale)
                                    .offset(transform.offset)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay {
                            if let rendered = renderedResult, !transform.isTransformed {
                                MagicImageFilePromiseDragOverlay(
                                    pngDataProvider: { rendered.pngData },
                                    previewImage: magicImg,
                                    filePrefix: "HoldV-\(activeModeKey)"
                                )
                            }
                        }
                    } else {
                        let displayImg = (transform.isZoomed ? ultraResImage : nil) ?? previewImage
                        Group {
                            if transform.isTransformed {
                                Image(nsImage: displayImg)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fit)
                                    .rotationEffect(.degrees(Double(transform.quarterTurns) * 90.0))
                                    .scaleEffect(transform.scale)
                                    .offset(transform.offset)
                            } else {
                                LiveTextImageView(
                                    itemID: itemID,
                                    cacheKey: liveTextCacheKey,
                                    image: previewImage
                                )
                            }
                        }
                        .task(id: transform.isZoomed) {
                            guard transform.isZoomed, ultraResImage == nil else { return }
                            let loaded = await highResLoader()
                            if !Task.isCancelled, let loaded {
                                ultraResImage = loaded
                            }
                        }
                    }
                }
                .overlay {
                    ForceTouchMonitorOverlay(
                        isEnabled: activeMode == .original && magicSource != nil && !isProcessing
                    ) { _, _ in
                        runCutout()
                    }
                }
                .overlay {
                    if isProcessing {
                        AppleIntelligenceScanOverlay(cornerRadius: 10)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let notice = inlineNotice {
                        HStack(spacing: 5) {
                            Image(systemName: notice.symbol)
                                .font(.system(size: 10, weight: .semibold))
                            Text(notice.text)
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(.white.opacity(0.96))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .environment(\.colorScheme, .dark)
                        .shadow(color: Color.black.opacity(0.22), radius: 8, y: 2)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .allowsHitTesting(false)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(.easeOut(duration: 0.16), value: isMagicActive)
        .animation(.easeOut(duration: 0.16), value: isProcessing)
        .animation(.easeOut(duration: 0.16), value: inlineNotice?.text)
        .onAppear {
            syncActionBridge()
            appState.prioritizeContentIndexing(for: item)
        }
        .onChange(of: activeMode) { _, _ in
            syncActionBridge()
        }
        .onChange(of: isProcessing) { _, _ in
            syncActionBridge()
        }
        .task(id: "\(itemID.uuidString)-\(magicSource?.cacheKey ?? "")-\(hasKnownSensitiveText)-\(appState.preferences.maskSensitiveTokens)") {
            await performAutomaticPrivacyProtectionIfNeeded()
        }
        .onChange(of: itemID) { _, _ in
            resetMagicState(clearAppOverride: false)
            ultraResImage = nil
            redactArtifact = nil
            isAutoRedacted = false
            userDismissedAutoRedactForID = nil
            syncActionBridge()
        }
        .onChange(of: appState.clearImageMagicToken) { _, _ in
            if activeMode != .original {
                resetMagicState(clearAppOverride: false)
            }
        }
        .onDisappear {
            if actionBridge.activeItemID == itemID {
                actionBridge.reset()
            }
            activeTask?.cancel()
            noticeTask?.cancel()
        }
    }

    private func syncActionBridge() {
        actionBridge.activeItemID = itemID
        actionBridge.hasMagicSource = (magicSource != nil)
        actionBridge.isProcessing = isProcessing
        actionBridge.activeModeName = (activeMode == .original) ? nil : activeModeTitle
        actionBridge.activeModeKind = activeModeKey
        actionBridge.detectedPrivacyCount = redactArtifact?.regions.count ?? 0
        actionBridge.isAutoRedacted = isAutoRedacted
        actionBridge.perform = { action in
            switch action {
            case .cutout:
                runCutout()
            case .redact:
                userDismissedAutoRedactForID = nil
                runSmartRedact(isAutomatic: false)
            case .restoreOriginal:
                if activeMode == .redact {
                    userDismissedAutoRedactForID = itemID
                }
                resetMagicState(clearAppOverride: true)
            }
        }
    }

    private var activeModeKey: String {
        switch activeMode {
        case .original: "original"
        case .cutout: "cutout"
        case .redact: "redact"
        }
    }

    private var activeModeTitle: String {
        switch activeMode {
        case .original: L10n.pick(zh: "工具", en: "Tools")
        case .cutout: L10n.pick(zh: "抠图", en: "Cutout")
        case .redact: L10n.pick(zh: "打码", en: "Redact")
        }
    }

    // MARK: - Single Fixed-Height 28pt Top Action Bar (Zero Vertical Jump Across All Modes)

    private var imageTopActionBar: some View {
        let isDark = (colorScheme == .dark)

        return HStack(spacing: 6) {
            if isMagicActive {
                // Active Magic Mode Controls (crossfade in-place inside exact 28pt bar)
                Button {
                    if activeMode == .redact {
                        userDismissedAutoRedactForID = itemID
                    }
                    resetMagicState(clearAppOverride: true)
                    Haptics.tap(enabled: appState.preferences.playHapticFeedback)
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: activeMode == .redact ? "eye" : "arrow.uturn.backward")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(L10n.pick(zh: "原图", en: "Original"))
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
                }
                .buttonStyle(TactileChipButtonStyle())
                .help(L10n.pick(zh: "返回原图 (Esc)", en: "View Original (Esc)"))

                if activeMode == .redact {
                    HStack(spacing: 1) {
                        ForEach(RedactionStyle.allCases, id: \.self) { style in
                            let selected = (redactStyle == style)
                            Button {
                                guard redactStyle != style else { return }
                                redactStyle = style
                                rerenderRedaction()
                            } label: {
                                Text(style.title)
                                    .font(.system(size: 9.5, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? Color.primary : Color.secondary.opacity(0.8))
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 3)
                                    .background(
                                        selected
                                            ? (isDark ? Color.white.opacity(0.16) : Color.white.opacity(0.88))
                                            : Color.clear,
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
                } else if activeMode == .cutout {
                    Button {
                        stickerBorder.toggle()
                        rerenderCutout()
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: stickerBorder ? "checkmark.circle.fill" : "sparkles.rectangle.stack")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(L10n.pick(zh: "贴纸白边", en: "Sticker"))
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(stickerBorder ? Color.white : Color.primary.opacity(0.86))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            stickerBorder ? HoldVTheme.cobalt : Color.primary.opacity(isDark ? 0.10 : 0.06),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(TactileChipButtonStyle())
                }

                Spacer(minLength: 4)

                if let res = renderedResult {
                    Button {
                        appState.saveMagicPNGToDesktop(pngData: res.pngData, prefix: res.desktopPrefix)
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Circle())
                    }
                    .buttonStyle(TactileChipButtonStyle())
                    .help(L10n.pick(zh: "保存 PNG 到桌面", en: "Save PNG to Desktop"))

                    Button {
                        let symbol: String = switch activeMode {
                        case .cutout: stickerBorder ? "face.smiling" : "sparkles"
                        case .redact: "eye.slash.fill"
                        default: "sparkles"
                        }
                        appState.pasteMagicImage(pngData: res.pngData, label: res.actionLabel, symbol: symbol)
                    } label: {
                        HStack(spacing: 3.5) {
                            Text(L10n.pick(zh: "粘贴", en: "Paste"))
                                .font(.system(size: 10, weight: .semibold))
                            Text("↩")
                                .font(.system(size: 9, weight: .semibold))
                                .opacity(0.82)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(HoldVTheme.cobalt, in: Capsule())
                    }
                    .buttonStyle(TactileChipButtonStyle())
                    .help(L10n.pick(zh: "直接按回车键也可立即粘贴", en: "Or press Return to paste immediately"))
                }
            } else {
                // Idle Original Image Controls — MAX 2 calm, genuinely relevant actions
                idleImageTopActions(isDark: isDark)

                Spacer(minLength: 4)

                if let dims = dimensionMetadataText {
                    Text(dims)
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.68))
                        .lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder
    private func idleImageTopActions(isDark: Bool) -> some View {
        let qrPayload = item.detectedQRPayload?.trimmingCharacters(in: .whitespacesAndNewlines)
        let qrURL = qrPayload.flatMap { ContentClassifier.parseURL($0) }
        let ocrText = item.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasOCR = !ocrText.isEmpty
        let caps = item.preDetectedCapabilities
        let liveSelected: String? = (liveTextSelection.activeItemID == itemID && !liveTextSelection.selectedText.isEmpty)
            ? liveTextSelection.selectedText
            : nil
        let userDismissedRedact = (userDismissedAutoRedactForID == itemID)
        let willAutoRedact = appState.preferences.maskSensitiveTokens
            && !userDismissedRedact
            && (hasKnownSensitiveText || (redactArtifact?.regions.isEmpty == false))

        if let qrPayload, !qrPayload.isEmpty {
            calmImageTopButton(
                symbol: "qrcode.viewfinder",
                title: qrURL != nil
                    ? L10n.pick(zh: "打开二维码", en: "Open QR")
                    : L10n.pick(zh: "复制二维码", en: "Copy QR"),
                prominent: true,
                isDark: isDark
            ) {
                if qrURL != nil {
                    appState.openExternalURLString(qrPayload)
                } else {
                    appState.pasteCustomText(qrPayload, label: L10n.pick(zh: "二维码内容", en: "QR Content"))
                }
            }

            if hasOCR {
                calmImageTopButton(
                    symbol: "text.viewfinder",
                    title: L10n.pick(zh: "复制文字", en: "Copy Text"),
                    prominent: false,
                    isDark: isDark
                ) {
                    appState.pasteCustomText(ocrText, label: L10n.pick(zh: "图中文字", en: "Image Text"))
                }
            }
        } else if let liveSelected {
            calmImageTopButton(
                symbol: "text.cursor",
                title: L10n.pick(zh: "复制选中文字", en: "Copy Selection"),
                prominent: true,
                isDark: isDark
            ) {
                appState.pasteCustomText(liveSelected, label: L10n.pick(zh: "选中文字", en: "Selected Text"))
            }
        } else if userDismissedRedact {
            // User explicitly clicked "原图" to inspect unredacted image -> calm button to re-apply redaction
            calmImageTopButton(
                symbol: "eye.slash.fill",
                title: L10n.pick(zh: "恢复打码", en: "Re-redact"),
                prominent: false,
                isDark: isDark
            ) {
                userDismissedAutoRedactForID = nil
                runSmartRedact(isAutomatic: false)
            }

            if hasOCR {
                calmImageTopButton(
                    symbol: "text.viewfinder",
                    title: L10n.pick(zh: "复制文字", en: "Copy Text"),
                    prominent: false,
                    isDark: isDark
                ) {
                    appState.pasteCustomText(ocrText, label: L10n.pick(zh: "图中文字", en: "Image Text"))
                }
            }
        } else if willAutoRedact {
            // Auto-redaction will seamlessly sweep in ~180ms -> keep top bar calm with zero flashing buttons
            HStack(spacing: 4.5) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HoldVTheme.emerald)
                Text(L10n.pick(zh: "正在保护隐私…", en: "Protecting privacy…"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        } else if caps.contains(.code) && hasOCR {
            calmImageTopButton(
                symbol: "chevron.left.forwardslash.chevron.right",
                title: L10n.pick(zh: "复制代码", en: "Copy Code"),
                prominent: true,
                isDark: isDark
            ) {
                appState.pasteCustomText(ocrText, label: L10n.pick(zh: "图中代码", en: "Code Snapshot"))
            }

            if canTranslate, let onTriggerTranslate {
                calmImageTopButton(
                    symbol: "translate",
                    title: L10n.pick(zh: "翻译", en: "Translate"),
                    prominent: false,
                    isDark: isDark
                ) {
                    onTriggerTranslate()
                }
            }
        } else if hasOCR {
            calmImageTopButton(
                symbol: "text.viewfinder",
                title: L10n.pick(zh: "复制文字", en: "Copy Text"),
                prominent: false,
                isDark: isDark
            ) {
                appState.pasteCustomText(ocrText, label: L10n.pick(zh: "图中文字", en: "Image Text"))
            }

            if canTranslate, let onTriggerTranslate {
                calmImageTopButton(
                    symbol: "translate",
                    title: L10n.pick(zh: "翻译", en: "Translate"),
                    prominent: false,
                    isDark: isDark
                ) {
                    onTriggerTranslate()
                }
            }
        } else if magicSource != nil {
            calmImageTopButton(
                symbol: "sparkles",
                title: L10n.pick(zh: "一键抠图", en: "Cutout"),
                prominent: false,
                isDark: isDark
            ) {
                runCutout()
            }

            calmImageTopButton(
                symbol: "eye.slash.fill",
                title: L10n.pick(zh: "智能打码", en: "Redact"),
                prominent: false,
                isDark: isDark
            ) {
                userDismissedAutoRedactForID = nil
                runSmartRedact(isAutomatic: false)
            }
        }
    }

    private func calmImageTopButton(
        symbol: String,
        title: String,
        prominent: Bool,
        isDark: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: prominent ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(prominent ? Color.white : Color.primary.opacity(0.86))
            .padding(.horizontal, 8.5)
            .padding(.vertical, 4)
            .background(
                prominent
                    ? AnyShapeStyle(HoldVTheme.cobalt)
                    : AnyShapeStyle(Color.primary.opacity(isDark ? 0.10 : 0.06)),
                in: Capsule()
            )
        }
        .buttonStyle(TactileChipButtonStyle())
    }

    // MARK: - Offline Neural Engine Actions

    private func runCutout() {
        guard let source = magicSource else { return }
        activeTask?.cancel()
        inlineNotice = nil
        let isCached = ImageMagicService.shared.cachedSubjectLift(forKey: source.cacheKey) != nil
        processingMode = .cutout
        if !isCached {
            isProcessing = true
        }

        let targetItemID = itemID
        let wantsSticker = stickerBorder
        let startedAt = ContinuousClock.now
        activeTask = Task {
            let outcome = await ImageMagicService.shared.extractSubjectLift(from: source)
            guard !Task.isCancelled, itemID == targetItemID else { return }

            switch outcome {
            case .ready(let artifact):
                liftArtifact = artifact
                guard let rendered = await ImageMagicService.shared.renderSubjectCutout(
                    artifact: artifact,
                    stickerBorder: wantsSticker
                ), !Task.isCancelled, itemID == targetItemID else {
                    isProcessing = false
                    return
                }
                // Let the Apple Intelligence aurora halo complete at least one silky breath (~380ms) on cold runs
                if !isCached && !reduceMotion {
                    let elapsed = startedAt.duration(to: .now)
                    let minDisplay = Duration.milliseconds(380)
                    if elapsed < minDisplay {
                        try? await Task.sleep(for: minDisplay - elapsed)
                    }
                }
                guard !Task.isCancelled, itemID == targetItemID else { return }
                renderedResult = rendered
                activeMode = .cutout
                isProcessing = false
                publishAppOverride(rendered, symbol: wantsSticker ? "face.smiling" : "sparkles")
                contourRevealToken &+= 1
                triggerSubjectLiftBounce()

            case .noSubjectFound:
                isProcessing = false
                showInlineNotice(
                    L10n.pick(zh: "未识别到可分离主体", en: "No foreground subject found"),
                    symbol: "sparkles"
                )

            case .failed:
                isProcessing = false
                showInlineNotice(
                    L10n.pick(zh: "无法处理此图片", en: "Could not process image"),
                    symbol: "exclamationmark.triangle"
                )
            }
        }
    }

    private func rerenderCutout() {
        guard let artifact = liftArtifact else { return }
        activeTask?.cancel()
        let targetItemID = itemID
        let wantsSticker = stickerBorder
        activeTask = Task {
            guard let rendered = await ImageMagicService.shared.renderSubjectCutout(
                artifact: artifact,
                stickerBorder: wantsSticker
            ), !Task.isCancelled, itemID == targetItemID else {
                return
            }
            renderedResult = rendered
            publishAppOverride(rendered, symbol: wantsSticker ? "face.smiling" : "sparkles")
            contourRevealToken &+= 1
            triggerSubjectLiftBounce()
        }
    }

    /// Proactively detects faces and sensitive PII on images and applies instant automatic privacy redaction
    /// when sensitive token masking is enabled.
    private func performAutomaticPrivacyProtectionIfNeeded() async {
        guard appState.preferences.maskSensitiveTokens,
              let source = magicSource,
              activeMode == .original,
              !isProcessing,
              userDismissedAutoRedactForID != itemID else {
            return
        }

        // Fast path: known sensitive OCR or pre-detected privacy/face tag -> redact immediately!
        if hasKnownSensitiveText {
            runSmartRedact(isAutomatic: true)
            return
        }

        // 0.001ms short-circuit: copy-time Vision already proved zero faces & zero PII -> zero disk I/O!
        if ImageMagicService.shared.hasPreDetectedNoRedactionRegions(forKey: source.cacheKey) {
            return
        }

        // Silent background check (after 95ms settle so rapid scrolling does zero Vision work)
        // to catch faces or freshly copied screenshots before MediaContentIndexer finishes.
        let cachedArtifact = ImageMagicService.shared.cachedRedaction(forKey: source.cacheKey)
        if cachedArtifact == nil {
            try? await Task.sleep(for: .milliseconds(95))
            guard !Task.isCancelled, activeMode == .original, userDismissedAutoRedactForID != itemID else {
                return
            }
        }

        let targetItemID = itemID
        let startedAt = ContinuousClock.now
        let artifact: RedactionArtifact?
        if let cachedArtifact {
            artifact = cachedArtifact
        } else {
            artifact = await ImageMagicService.shared.analyzeRedaction(from: source)
        }
        guard !Task.isCancelled, itemID == targetItemID, activeMode == .original, userDismissedAutoRedactForID != targetItemID else {
            return
        }
        guard let artifact, !artifact.regions.isEmpty else { return }

        redactArtifact = artifact
        includeFaces = artifact.faceCount > 0
        includeText = artifact.textCount > 0
        let useFaces = includeFaces
        let useText = includeText

        guard let rendered = await ImageMagicService.shared.renderRedactedImage(
            artifact: artifact,
            style: redactStyle,
            includeFaces: useFaces,
            includeText: useText
        ), !Task.isCancelled, itemID == targetItemID, activeMode == .original, userDismissedAutoRedactForID != targetItemID else {
            return
        }

        // Let the Quick Peek window settle cleanly on the original image (~180ms) before the progress-bar wipe begins
        if !reduceMotion {
            let elapsed = startedAt.duration(to: .now)
            let openBeat = Duration.milliseconds(180)
            if elapsed < openBeat {
                try? await Task.sleep(for: openBeat - elapsed)
            }
        }
        guard !Task.isCancelled, itemID == targetItemID, activeMode == .original, userDismissedAutoRedactForID != targetItemID else {
            return
        }

        renderedResult = rendered
        isAutoRedacted = true
        activeMode = .redact
        publishAppOverride(rendered, symbol: "eye.slash.fill")
        redactRevealToken &+= 1
        syncActionBridge()

        let summary = ImageMagicService.summaryText(for: artifact.regions, includeFaces: useFaces, includeText: useText)
        showInlineNotice(
            L10n.pick(
                zh: "已自动打码：\(summary)",
                en: "Auto-redacted: \(summary)"
            ),
            symbol: "checkmark.shield.fill"
        )
    }

    private func runSmartRedact(isAutomatic: Bool = false) {
        guard let source = magicSource else { return }
        activeTask?.cancel()
        inlineNotice = nil
        let isCached = ImageMagicService.shared.cachedRedaction(forKey: source.cacheKey) != nil
        processingMode = .redact
        if !isCached && !isAutomatic {
            isProcessing = true
        }

        let targetItemID = itemID
        let style = redactStyle
        let startedAt = ContinuousClock.now
        activeTask = Task {
            let artifact = await ImageMagicService.shared.analyzeRedaction(from: source)
            guard !Task.isCancelled, itemID == targetItemID else { return }

            guard let artifact else {
                isProcessing = false
                if !isAutomatic {
                    showInlineNotice(
                        L10n.pick(zh: "无法分析此图片", en: "Could not analyze image"),
                        symbol: "exclamationmark.triangle"
                    )
                }
                return
            }

            guard !artifact.regions.isEmpty else {
                isProcessing = false
                if !isAutomatic {
                    showInlineNotice(
                        L10n.pick(zh: "未检测到人脸或敏感信息", en: "No faces or sensitive info found"),
                        symbol: "checkmark.shield"
                    )
                }
                return
            }

            redactArtifact = artifact
            includeFaces = artifact.faceCount > 0
            includeText = artifact.textCount > 0
            let useFaces = includeFaces
            let useText = includeText

            guard let rendered = await ImageMagicService.shared.renderRedactedImage(
                artifact: artifact,
                style: style,
                includeFaces: useFaces,
                includeText: useText
            ), !Task.isCancelled, itemID == targetItemID else {
                isProcessing = false
                return
            }

            if !reduceMotion {
                let elapsed = startedAt.duration(to: .now)
                let minWait: Duration = isAutomatic
                    ? Duration.milliseconds(180)
                    : (isCached ? .zero : Duration.milliseconds(320))
                if elapsed < minWait {
                    try? await Task.sleep(for: minWait - elapsed)
                }
            }
            guard !Task.isCancelled, itemID == targetItemID else { return }

            renderedResult = rendered
            isAutoRedacted = isAutomatic
            activeMode = .redact
            isProcessing = false
            publishAppOverride(rendered, symbol: "eye.slash.fill")
            redactRevealToken &+= 1
            syncActionBridge()
            if !isAutomatic {
                Haptics.tap(enabled: appState.preferences.playHapticFeedback)
            }

            let summary = ImageMagicService.summaryText(for: artifact.regions, includeFaces: useFaces, includeText: useText)
            showInlineNotice(
                L10n.pick(
                    zh: isAutomatic ? "已自动打码：\(summary)" : "已打码：\(summary)",
                    en: isAutomatic ? "Auto-redacted: \(summary)" : "Redacted: \(summary)"
                ),
                symbol: "checkmark.shield.fill"
            )
        }
    }

    private func rerenderRedaction() {
        guard let artifact = redactArtifact else { return }
        activeTask?.cancel()
        let targetItemID = itemID
        let style = redactStyle
        let useFaces = includeFaces
        let useText = includeText
        activeTask = Task {
            guard let rendered = await ImageMagicService.shared.renderRedactedImage(
                artifact: artifact,
                style: style,
                includeFaces: useFaces,
                includeText: useText
            ), !Task.isCancelled, itemID == targetItemID else {
                return
            }
            renderedResult = rendered
            publishAppOverride(rendered, symbol: "eye.slash.fill")
            redactRevealToken &+= 1
            Haptics.tap(enabled: appState.preferences.playHapticFeedback)
        }
    }

    private func publishAppOverride(_ result: ImageMagicRenderedResult, symbol: String) {
        appState.activeImageMagicOverride = ActiveImageMagicOverride(
            itemID: itemID,
            pngDataProvider: { result.pngData },
            actionLabel: result.actionLabel,
            toastSymbol: symbol,
            desktopPrefix: result.desktopPrefix
        )
    }

    private func resetMagicState(clearAppOverride: Bool) {
        activeTask?.cancel()
        noticeTask?.cancel()
        isProcessing = false
        activeMode = .original
        renderedResult = nil
        inlineNotice = nil
        subjectLiftBounce = false
        contourRevealToken = 0
        redactRevealToken = 0
        if clearAppOverride && appState.activeImageMagicOverride?.itemID == itemID {
            appState.activeImageMagicOverride = nil
        }
    }

    private func triggerSubjectLiftBounce() {
        Haptics.tap(enabled: appState.preferences.playHapticFeedback)
        guard !reduceMotion else { return }
        withAnimation(.spring(response: 0.22, dampingFraction: 0.68)) {
            subjectLiftBounce = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(210))
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                subjectLiftBounce = false
            }
        }
    }

    private func showInlineNotice(_ text: String, symbol: String) {
        noticeTask?.cancel()
        inlineNotice = (text, symbol)
        noticeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(2200))
            guard !Task.isCancelled else { return }
            inlineNotice = nil
        }
    }
}

// MARK: - Apple Intelligence × Google Circle-to-Search × iOS Photos Lift Animations

private enum AppleIntelligencePalette {
    /// Refined, airy macOS Sequoia Apple Intelligence pearlescent spectrum (softened so it whispers rather than shouts).
    static let spectrum: [Color] = [
        Color(red: 0.74, green: 0.54, blue: 1.00), // Soft Lavender Violet
        Color(red: 1.00, green: 0.46, blue: 0.68), // Pearlescent Rose
        Color(red: 1.00, green: 0.69, blue: 0.48), // Warm Apricot Mist
        Color(red: 0.46, green: 0.85, blue: 1.00), // Airy Sky Cyan
        Color(red: 0.58, green: 0.62, blue: 1.00), // Soft Periwinkle
        Color(red: 0.74, green: 0.54, blue: 1.00)  // Seamless wrap
    ]

    /// Concave 4-point Gemini / Photos Clean Up crystalline sparkle path (`✦`).
    static func fourPointStarPath(center: CGPoint, radius: CGFloat, rotation: Double) -> Path {
        var path = Path()
        let inner = radius * 0.20
        for i in 0..<4 {
            let tipAngle = rotation + Double(i) * (.pi * 0.5)
            let midAngle = tipAngle + .pi * 0.25
            let tip = CGPoint(
                x: center.x + CGFloat(cos(tipAngle)) * radius,
                y: center.y + CGFloat(sin(tipAngle)) * radius
            )
            let waist = CGPoint(
                x: center.x + CGFloat(cos(midAngle)) * inner,
                y: center.y + CGFloat(sin(midAngle)) * inner
            )
            if i == 0 {
                path.move(to: tip)
            } else {
                path.addLine(to: tip)
            }
            path.addQuadCurve(to: CGPoint(
                x: center.x + CGFloat(cos(tipAngle + .pi * 0.5)) * radius,
                y: center.y + CGFloat(sin(tipAngle + .pi * 0.5)) * radius
            ), control: waist)
        }
        path.closeSubpath()
        return path
    }
}

/// 120Hz Apple Intelligence fluid prismatic perimeter halo + organic mesh aurora wash
/// + Google Circle-to-Search / Photos Clean Up twinkling stardust field (`.plusLighter`, zero dark dim veil).
private struct AppleIntelligenceScanOverlay: View {
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date()

    /// Deterministic golden-ratio starlight coordinates across normalized `(0...1, 0...1)` canvas.
    private static let sparkles: [(x: Double, y: Double, phase: Double, size: Double, tintIndex: Int)] = (0..<24).map { idx in
        let i = Double(idx)
        let gx = (i * 0.61803398875 + 0.13).truncatingRemainder(dividingBy: 1.0)
        let gy = (i * 0.38196601125 + 0.27).truncatingRemainder(dividingBy: 1.0)
        // Inset slightly from outer border so stars dance inside the photo
        let x = 0.08 + gx * 0.84
        let y = 0.08 + gy * 0.84
        let size = 3.2 + (i.truncatingRemainder(dividingBy: 5.0)) * 0.85
        return (x, y, i * 0.43, size, idx % 5)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0.4 : timeline.date.timeIntervalSince(startDate)
            let primaryAngle = Angle.degrees(t * 250.0)
            let counterAngle = Angle.degrees(-t * 145.0 + 95.0)
            let breathe = 0.86 + 0.14 * sin(t * 5.2)

            ZStack {
                // 1. Living Apple Intelligence aurora plasma wash + Google Circle-to-Search twinkling 4-point sparkles
                Canvas { ctx, size in
                    let w = size.width
                    let h = size.height

                    // Soft drifting radial aurora blobs (emulates macOS 15 MeshGradient cleanly on macOS 14+)
                    let orbs: [(cx: Double, cy: Double, r: Double, color: Color)] = [
                        (
                            0.5 + 0.34 * cos(t * 1.9),
                            0.5 + 0.30 * sin(t * 1.5),
                            0.60,
                            Color(red: 0.74, green: 0.54, blue: 1.0).opacity(0.09)
                        ),
                        (
                            0.5 + 0.36 * sin(t * 1.6 + 1.8),
                            0.5 + 0.28 * cos(t * 2.1 + 0.7),
                            0.56,
                            Color(red: 0.46, green: 0.85, blue: 1.0).opacity(0.08)
                        ),
                        (
                            0.5 + 0.30 * cos(t * 2.3 + 3.4),
                            0.5 + 0.32 * sin(t * 1.8 + 2.5),
                            0.50,
                            Color(red: 1.0, green: 0.50, blue: 0.70).opacity(0.07)
                        )
                    ]

                    for orb in orbs {
                        let center = CGPoint(x: w * orb.cx, y: h * orb.cy)
                        let radius = max(w, h) * orb.r
                        let grad = Gradient(colors: [orb.color, .clear])
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                            with: .radialGradient(grad, center: center, startRadius: 0, endRadius: radius)
                        )
                    }

                    // Twinkling 4-point Gemini / Photos stardust riding a diagonal organic shimmer wave
                    let wavePos = ((t * 1.15).truncatingRemainder(dividingBy: 1.65)) - 0.32
                    for s in Self.sparkles {
                        let diag = s.x * 0.65 + s.y * 0.35
                        let waveDist = abs(diag - wavePos)
                        let waveBoost = exp(-(waveDist * waveDist) / 0.045)
                        let twinkle = 0.5 + 0.5 * sin(t * 7.4 + s.phase * 4.0)
                        let intensity = min(1.0, twinkle * 0.38 + waveBoost * 0.85)
                        guard intensity > 0.08 else { continue }

                        let pt = CGPoint(
                            x: w * s.x + CGFloat(cos(t * 2.2 + s.phase)) * 2.5,
                            y: h * s.y + CGFloat(sin(t * 2.0 + s.phase)) * 2.5
                        )
                        let r = CGFloat(s.size) * CGFloat(0.45 + intensity * 0.75)

                        // Soft pastel halo behind each star
                        let tint = AppleIntelligencePalette.spectrum[s.tintIndex]
                        let haloR = r * 2.2
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: pt.x - haloR, y: pt.y - haloR, width: haloR * 2, height: haloR * 2)),
                            with: .radialGradient(
                                Gradient(colors: [tint.opacity(intensity * 0.34), .clear]),
                                center: pt,
                                startRadius: 0,
                                endRadius: haloR
                            )
                        )

                        // Crisp pure-white 4-point star core
                        let starPath = AppleIntelligencePalette.fourPointStarPath(
                            center: pt,
                            radius: r,
                            rotation: t * 0.65 + s.phase
                        )
                        ctx.fill(starPath, with: .color(Color.white.opacity(intensity * 0.82)))
                    }
                }
                .blendMode(.plusLighter)

                // 2. Apple Intelligence 3-Layer Flowing Prismatic Edge Halo (delicate inward pearlescent glow)
                let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

                shape
                    .strokeBorder(
                        AngularGradient(colors: AppleIntelligencePalette.spectrum, center: .center, angle: primaryAngle),
                        lineWidth: 13
                    )
                    .blur(radius: 12)
                    .opacity(0.26 * breathe)
                    .blendMode(.screen)

                shape
                    .strokeBorder(
                        AngularGradient(colors: AppleIntelligencePalette.spectrum, center: .center, angle: counterAngle),
                        lineWidth: 3.6
                    )
                    .blur(radius: 3.0)
                    .opacity(0.48 * breathe)
                    .blendMode(.plusLighter)

                shape
                    .strokeBorder(
                        AngularGradient(colors: AppleIntelligencePalette.spectrum, center: .center, angle: primaryAngle),
                        lineWidth: 1.15
                    )
                    .opacity(0.68)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .onAppear {
            startDate = Date()
        }
    }
}

/// Delicate rotating Apple Intelligence hairline border hugging the top-right Magic Pill while processing.
private struct AppleIntelligencePillRim: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0 : timeline.date.timeIntervalSince(startDate)
            Capsule()
                .strokeBorder(
                    AngularGradient(
                        colors: AppleIntelligencePalette.spectrum,
                        center: .center,
                        angle: .degrees(t * 240.0)
                    ),
                    lineWidth: 1.0
                )
                .opacity(0.75)
                .shadow(color: Color(red: 0.74, green: 0.54, blue: 1.0).opacity(0.28), radius: 3)
        }
        .onAppear { startDate = Date() }
    }
}

/// Choreographed progress-bar wipe reveal for Smart Privacy Redaction:
/// Opens cleanly on the crisp original image, then sweeps a smooth left-to-right frosted progress bar
/// across each detected sensitive field or face (staggered top-to-bottom), covering them seamlessly
/// with the Metal-rendered redacted pixels before settling to 0% idle GPU.
private struct ProgressBarRedactionRevealView: View {
    let originalImage: NSImage
    let redactedImage: NSImage
    let regions: [RedactionRegion]
    let triggerToken: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date()
    @State private var isWiping = true
    @State private var stopTask: Task<Void, Never>?

    private let leadInDelay: TimeInterval = 0.08
    private let perRegionWipeDuration: TimeInterval = 0.44
    private let settleTailDuration: TimeInterval = 0.16

    private var orderedRegions: [RedactionRegion] {
        regions.sorted { lhs, rhs in
            if abs(lhs.normalizedTopLeftRect.minY - rhs.normalizedTopLeftRect.minY) > 0.02 {
                return lhs.normalizedTopLeftRect.minY < rhs.normalizedTopLeftRect.minY
            }
            return lhs.normalizedTopLeftRect.minX < rhs.normalizedTopLeftRect.minX
        }
    }

    private func staggerStep(count: Int) -> TimeInterval {
        guard count > 1 else { return 0 }
        return min(0.085, 0.28 / Double(count - 1))
    }

    private var totalAnimationDuration: TimeInterval {
        let count = max(1, regions.count)
        return leadInDelay + Double(count - 1) * staggerStep(count: count) + perRegionWipeDuration + settleTailDuration
    }

    private func smoothProgress(_ raw: Double) -> Double {
        let t = min(max(raw, 0.0), 1.0)
        // Smooth ease-in-out cubic curve matching a silky progress bar sweep
        return t < 0.5
            ? 4.0 * t * t * t
            : 1.0 - pow(-2.0 * t + 2.0, 3.0) / 2.0
    }

    var body: some View {
        let sorted = orderedRegions
        let step = staggerStep(count: sorted.count)

        Group {
            if isWiping && !reduceMotion && !sorted.isEmpty {
                TimelineView(.animation) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(startDate))

                    Image(nsImage: originalImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .overlay {
                            // Metal-redacted image revealed progressively left-to-right over each sensitive region
                            Image(nsImage: redactedImage)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .mask {
                                    Canvas { ctx, size in
                                        for (idx, region) in sorted.enumerated() {
                                            let startAt = leadInDelay + Double(idx) * step
                                            let p = smoothProgress((elapsed - startAt) / perRegionWipeDuration)
                                            guard p > 0.001 else { continue }

                                            let nr = region.normalizedTopLeftRect
                                            let pad: CGFloat = 8
                                            let fullRect = CGRect(
                                                x: nr.minX * size.width - pad,
                                                y: nr.minY * size.height - pad,
                                                width: nr.width * size.width + pad * 2,
                                                height: nr.height * size.height + pad * 2
                                            )
                                            let revealedRect = CGRect(
                                                x: fullRect.minX,
                                                y: fullRect.minY,
                                                width: fullRect.width * CGFloat(p),
                                                height: fullRect.height
                                            )
                                            let cornerR = region.category.isFace
                                                ? min(fullRect.width, fullRect.height) * 0.48
                                                : min(fullRect.width, fullRect.height) * 0.28
                                            let path = Path(roundedRect: revealedRect, cornerRadius: min(cornerR, revealedRect.width * 0.5))
                                            ctx.fill(path, with: .color(.white))
                                        }
                                    }
                                }
                        }
                        .overlay {
                            // Seamless feather settle: once all progress bars finish sweeping, blend in full redacted image
                            // so switching out of TimelineView has zero outer-blur halo pop.
                            let allWipesEnd = leadInDelay + Double(max(0, sorted.count - 1)) * step + perRegionWipeDuration
                            let settleAlpha = min(max((elapsed - allWipesEnd) / max(0.01, settleTailDuration), 0.0), 1.0)
                            if settleAlpha > 0.001 {
                                Image(nsImage: redactedImage)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fit)
                                    .opacity(settleAlpha)
                                    .allowsHitTesting(false)
                            }
                        }
                        .overlay {
                            // Crisp progress-bar track & glowing sweeping edge covering each sensitive region
                            Canvas { ctx, size in
                                for (idx, region) in sorted.enumerated() {
                                    let startAt = leadInDelay + Double(idx) * step
                                    let rawT = (elapsed - startAt) / perRegionWipeDuration
                                    let tailT = (elapsed - (startAt + perRegionWipeDuration)) / settleTailDuration
                                    guard rawT > -0.15 && tailT < 1.0 else { continue }

                                    let p = smoothProgress(rawT)
                                    let fadeOut: Double = tailT <= 0 ? 1.0 : max(0.0, 1.0 - tailT)
                                    let fadeIn: Double = rawT < 0 ? max(0.0, 1.0 + rawT / 0.15) : 1.0
                                    let alpha = fadeIn * fadeOut

                                    let nr = region.normalizedTopLeftRect
                                    let rect = CGRect(
                                        x: nr.minX * size.width,
                                        y: nr.minY * size.height,
                                        width: max(10, nr.width * size.width),
                                        height: max(10, nr.height * size.height)
                                    )
                                    let cornerR = region.category.isFace
                                        ? min(rect.width, rect.height) * 0.5
                                        : min(rect.width, rect.height) * 0.28
                                    let trackPath = region.category.isFace
                                        ? Path(ellipseIn: rect)
                                        : Path(roundedRect: rect, cornerRadius: cornerR)

                                    // 1. Subtle progress track frame so user clearly sees the target being covered
                                    ctx.stroke(
                                        trackPath,
                                        with: .color(Color(red: 0.36, green: 0.72, blue: 1.0).opacity(alpha * 0.36)),
                                        lineWidth: 1.0
                                    )

                                    // 2. Progress-bar sheen & bright leading sweep cursor moving left -> right
                                    if p > 0.01 && p < 0.995 {
                                        let cursorX = rect.minX + rect.width * CGFloat(p)
                                        let trailW = min(rect.width * CGFloat(p), max(16, rect.width * 0.32))
                                        let sheenRect = CGRect(
                                            x: cursorX - trailW,
                                            y: rect.minY,
                                            width: trailW,
                                            height: rect.height
                                        )
                                        ctx.drawLayer { layerCtx in
                                            layerCtx.clip(to: trackPath)
                                            let sheenGrad = GraphicsContext.Shading.linearGradient(
                                                Gradient(colors: [
                                                    Color.clear,
                                                    Color(red: 0.32, green: 0.68, blue: 1.0).opacity(alpha * 0.22),
                                                    Color.white.opacity(alpha * 0.42)
                                                ]),
                                                startPoint: CGPoint(x: sheenRect.minX, y: sheenRect.midY),
                                                endPoint: CGPoint(x: sheenRect.maxX, y: sheenRect.midY)
                                            )
                                            layerCtx.fill(Path(sheenRect), with: sheenGrad)

                                            // Crisp glowing progress bar head line
                                            let barRect = CGRect(x: cursorX - 1.5, y: rect.minY, width: 2.6, height: rect.height)
                                            layerCtx.fill(
                                                Path(roundedRect: barRect, cornerRadius: 1.3),
                                                with: .color(Color.white.opacity(alpha * 0.92))
                                            )
                                        }
                                    } else if p >= 0.995 && tailT < 1.0 {
                                        // Gentle completion seal flash that melts smoothly into the frosted glass
                                        ctx.stroke(
                                            trackPath,
                                            with: .color(Color(red: 0.20, green: 0.84, blue: 0.62).opacity(fadeOut * 0.55)),
                                            lineWidth: 1.3
                                        )
                                    }
                                }
                            }
                            .allowsHitTesting(false)
                        }
                }
            } else {
                Image(nsImage: redactedImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            }
        }
        .onAppear { startWipe() }
        .onChange(of: triggerToken) { _, _ in startWipe() }
        .onDisappear { stopTask?.cancel() }
    }

    private func startWipe() {
        stopTask?.cancel()
        guard !reduceMotion, !regions.isEmpty else {
            isWiping = false
            return
        }
        startDate = Date()
        isWiping = true
        let finishAfterMs = Int((totalAnimationDuration + 0.05) * 1000)
        stopTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(finishAfterMs))
            guard !Task.isCancelled else { return }
            isWiping = false
        }
    }
}

// MARK: - Native VisionKit Live Text Image Preview (Select & Copy Partial Text Inside Images)

private final class LiveTextAnalysisCache {
    static let shared = LiveTextAnalysisCache()

    private let analyzer = ImageAnalyzer()
    private var cache: [String: ImageAnalysis] = [:]

    private init() {}

    func cached(forKey key: String) -> ImageAnalysis? {
        cache[key]
    }

    func analyze(cacheKey: String, image: NSImage) async -> ImageAnalysis? {
        guard ImageAnalyzer.isSupported else { return nil }
        if let existing = cache[cacheKey] {
            return existing
        }
        let config = ImageAnalyzer.Configuration([.text, .machineReadableCode])
        guard let analysis = try? await analyzer.analyze(image, orientation: .up, configuration: config) else {
            return nil
        }
        if cache.count >= 30 {
            cache.removeAll()
        }
        cache[cacheKey] = analysis
        return analysis
    }
}

private final class LiveTextHostNSView: NSView {
    let imageView = NSImageView()
    let overlayView = ImageAnalysisOverlayView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.autoresizingMask = [.width, .height]
        imageView.frame = bounds
        addSubview(imageView)

        overlayView.preferredInteractionTypes = [.textSelection, .dataDetectors]
        overlayView.trackingImageView = imageView
        overlayView.autoresizingMask = [.width, .height]
        overlayView.frame = bounds
        addSubview(overlayView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private struct LiveTextImageView: NSViewRepresentable {
    let itemID: UUID
    let cacheKey: String
    let image: NSImage

    final class Coordinator: NSObject, ImageAnalysisOverlayViewDelegate {
        var itemID: UUID
        var lastCacheKey: String = ""
        var analyzeTask: Task<Void, Never>?

        init(itemID: UUID) {
            self.itemID = itemID
        }

        func textSelectionDidChange(_ overlayView: ImageAnalysisOverlayView) {
            LiveTextSelectionBridge.shared.update(
                itemID: itemID,
                selectedText: overlayView.selectedText
            )
        }

        func overlayView(
            _ overlayView: ImageAnalysisOverlayView,
            shouldBeginAt point: CGPoint,
            forAnalysisType analysisType: ImageAnalysisOverlayView.InteractionTypes
        ) -> Bool {
            if analysisType.contains(.dataDetectors) {
                LiveTextSelectionBridge.shared.markDataDetectorInteraction()
            }
            return true
        }

        func overlayView(_ overlayView: ImageAnalysisOverlayView, willOpen menu: NSMenu) {
            LiveTextSelectionBridge.shared.setOverlayMenuOpen(true)
        }

        func overlayView(_ overlayView: ImageAnalysisOverlayView, didClose menu: NSMenu) {
            LiveTextSelectionBridge.shared.setOverlayMenuOpen(false)
        }

        func cancelPending() {
            analyzeTask?.cancel()
            analyzeTask = nil
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(itemID: itemID)
    }

    func makeNSView(context: Context) -> LiveTextHostNSView {
        let host = LiveTextHostNSView(frame: .zero)
        host.overlayView.delegate = context.coordinator
        host.imageView.image = image
        registerInteractiveHitTester(for: host)
        scheduleAnalysis(on: host, coordinator: context.coordinator)
        return host
    }

    func updateNSView(_ nsView: LiveTextHostNSView, context: Context) {
        context.coordinator.itemID = itemID
        registerInteractiveHitTester(for: nsView)
        if nsView.imageView.image !== image {
            nsView.imageView.image = image
        }
        if context.coordinator.lastCacheKey != cacheKey {
            scheduleAnalysis(on: nsView, coordinator: context.coordinator)
        }
    }

    static func dismantleNSView(_ nsView: LiveTextHostNSView, coordinator: Coordinator) {
        coordinator.cancelPending()
        nsView.overlayView.analysis = nil
        nsView.overlayView.delegate = nil
        LiveTextSelectionBridge.shared.hitTestInteractiveOverlay = nil
        LiveTextSelectionBridge.shared.clear(for: coordinator.itemID)
    }

    private func registerInteractiveHitTester(for host: LiveTextHostNSView) {
        LiveTextSelectionBridge.shared.hitTestInteractiveOverlay = { [weak host] window, windowPoint in
            guard let host, host.window === window else { return false }
            let overlay = host.overlayView
            let localPoint = overlay.convert(windowPoint, from: nil)
            guard overlay.bounds.contains(localPoint) else { return false }
            return overlay.hasDataDetector(at: localPoint)
                || overlay.hasInteractiveItem(at: localPoint)
                || overlay.hasSupplementaryInterface(at: localPoint)
        }
    }

    private func scheduleAnalysis(on host: LiveTextHostNSView, coordinator: Coordinator) {
        coordinator.cancelPending()
        coordinator.lastCacheKey = cacheKey
        LiveTextSelectionBridge.shared.clear(for: itemID)

        if let cached = LiveTextAnalysisCache.shared.cached(forKey: cacheKey) {
            host.overlayView.analysis = cached
            return
        }

        host.overlayView.analysis = nil
        let targetKey = cacheKey
        let targetImage = image
        coordinator.analyzeTask = Task { @MainActor [weak host] in
            // 140ms hover settle so rapid list scrubbing spawns ZERO VisionKit Live Text work
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled, let host else { return }
            let result = await LiveTextAnalysisCache.shared.analyze(cacheKey: targetKey, image: targetImage)
            guard !Task.isCancelled else { return }
            host.overlayView.analysis = result
        }
    }
}

private struct TactileChipButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.965 : 1.0)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(.easeOut(duration: 0.09), value: configuration.isPressed)
    }
}
