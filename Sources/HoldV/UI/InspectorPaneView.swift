import AppKit
import AVFoundation
import HoldVCore
import PDFKit
import Quartz
import SwiftUI
import VisionKit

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
struct QuickPeekView: View {
    let appState: AppState
    let item: ClipboardItem
    @Environment(\.colorScheme) private var colorScheme
    @State private var showingQRCode = false
    @State private var decodeLinkURL = false
    @State private var translatedText: String? = nil
    @State private var isTranslating = false
    @State private var translationError: String? = nil
    @State private var liveTextSelection = LiveTextSelectionBridge.shared

    private var canGenerateQRCode: Bool {
        (item.kind == .link || item.kind == .text || item.kind == .code || item.kind == .color)
            && !item.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && item.plainText.utf8.count <= 1200
    }

    private var offlineTranslationPlan: OfflineTranslationPlan? {
        guard item.kind == .text || item.kind == .richText || item.kind == .code else { return nil }
        if appState.preferences.maskSensitiveTokens,
           SensitiveContentDetector.detect(in: item.plainText) != nil {
            return nil
        }
        return OfflineTranslationHelper.plan(for: item.plainText, kind: item.kind)
    }

    var body: some View {
        let _ = appState.languageRevision
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                if showingQRCode && canGenerateQRCode {
                    qrCodePreviewStage
                        .id("qr-\(item.id.uuidString)")
                        .transition(.opacity)
                } else if let translated = translatedText {
                    translatedTextStage(
                        translated: translated,
                        targetName: offlineTranslationPlan?.targetDisplayName ?? ""
                    )
                    .id("tr-\(item.id.uuidString)")
                    .transition(.opacity)
                } else {
                    previewContent
                        .id(item.id)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(.easeOut(duration: 0.09), value: item.id)
            .animation(.easeOut(duration: 0.14), value: showingQRCode)
            .animation(.easeOut(duration: 0.14), value: translatedText != nil)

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
                    Button(L10n.pick(zh: "前往设置", en: "Settings", ja: "設定", ko: "설정", es: "Ajustes")) {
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

            if !showingQRCode && translatedText == nil && shouldShowContentInsightStrip {
                contentInsightStrip
            }

            footerMetadata
        }
        .padding(14)
        .frame(width: FloatingPanelController.peekSize.width, height: FloatingPanelController.peekSize.height)
        .background {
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
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onChange(of: item.id) { _, _ in
            showingQRCode = false
            decodeLinkURL = false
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
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "airplane")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(
                        L10n.pick(
                            zh: "离线译文\(targetName.isEmpty ? "" : " · \(targetName)")",
                            en: "Offline Translation\(targetName.isEmpty ? "" : " · \(targetName)")",
                            ja: "オフライン翻訳\(targetName.isEmpty ? "" : " · \(targetName)")",
                            ko: "오프라인 번역\(targetName.isEmpty ? "" : " · \(targetName)")",
                            es: "Traducción offline\(targetName.isEmpty ? "" : " · \(targetName)")"
                        )
                    )
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                }
                Spacer()
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        translatedText = nil
                        translationError = nil
                        appState.activeTextTranslationOverride = nil
                    }
                } label: {
                    Text(L10n.pick(zh: "原文", en: "Original", ja: "原文", ko: "원문", es: "Original"))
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
                        label: L10n.pick(zh: "离线译文", en: "Translation", ja: "翻訳結果", ko: "번역 결과", es: "Traducción")
                    )
                } label: {
                    HStack(spacing: 3.5) {
                        Text(L10n.pick(zh: "粘贴译文", en: "Paste", ja: "貼付", ko: "붙여넣기", es: "Pegar"))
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
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(translated)
                        .font(.system(size: 13))
                        .foregroundStyle(.primary.opacity(0.95))
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(
                            Color.accentColor.opacity(isDark ? 0.12 : 0.06),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )

                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.pick(zh: "原文", en: "Original", ja: "原文", ko: "원문", es: "Original"))
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary.opacity(0.68))
                        Text(item.plainText.prefix(400))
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
        return VStack(spacing: 10) {
            Spacer(minLength: 0)
            if let qrImg = QRCodeGenerator.shared.qrImage(for: payload, dimension: 176) {
                Image(nsImage: qrImg)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 176, height: 176)
                    .padding(10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: Color.black.opacity(0.08), radius: 8, y: 2)
            }
            Text(L10n.pick(zh: "手机扫码直接获取", en: "Scan with your phone", ja: "スマホでスキャンして取得", ko: "휴대폰으로 스캔하여 가져오기", es: "Escanea con tu teléfono"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                itemID: item.id,
                fullKey: item.imageBlobKey,
                thumbKey: item.thumbnailBlobKey,
                hasDetectedText: item.ocrText?.isEmpty == false,
                blobs: appState.repository.blobs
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

    // MARK: - Rich File Preview (Single & Multi)

    @ViewBuilder
    private var filePreview: some View {
        if item.filePaths.count == 1, let path = item.filePaths.first {
            SingleFileRichPeekView(
                appState: appState,
                itemID: item.id,
                path: path,
                hasDetectedText: item.ocrText?.isEmpty == false,
                isDark: colorScheme == .dark,
                languageRevision: appState.languageRevision
            )
        } else {
            MultiFilePeekView(paths: item.filePaths)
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
                    .help(L10n.pick(zh: "在浏览器中打开 (⌘O)", en: "Open in Browser (⌘O)", ja: "ブラウザで開く (⌘O)", ko: "브라우저에서 열기 (⌘O)", es: "Abrir en el navegador (⌘O)"))

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(url.host ?? L10n.pick(zh: "网页链接", en: "Web Link", ja: "Web リンク", ko: "웹 링크", es: "Enlace web"))
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        if url.path.isEmpty || url.path == "/" {
                            Button {
                                appState.openExternal(item)
                            } label: {
                                HStack(spacing: 3.5) {
                                    Image(systemName: "safari")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text(L10n.pick(zh: "在浏览器中打开", en: "Open in Browser", ja: "ブラウザで開く", ko: "브라우저에서 열기", es: "Abrir en navegador"))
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
                                    ? L10n.pick(zh: "已解码", en: "Decoded", ja: "デコード済", ko: "디코딩됨", es: "Decod.")
                                    : L10n.pick(zh: "解码", en: "Decode", ja: "デコード", ko: "디코딩", es: "Decod.")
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
                                label: L10n.pick(zh: "净化链接", en: "Clean URL", ja: "クリーン URL", ko: "정리된 URL", es: "URL limpia")
                            )
                        } label: {
                            Text(L10n.pick(zh: "去追踪", en: "Clean", ja: "追跡除去", ko: "추적 제거", es: "Limpiar"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(TactileChipButtonStyle())
                        .help(L10n.pick(zh: "移除 utm/spm 等追踪参数并粘贴", en: "Strip utm/spm tracking parameters and paste", ja: "utm/spm 等のトラッキングパラメータを削除してペースト", ko: "utm/spm 등 추적 매개변수를 제거하고 붙여넣기", es: "Quitar parámetros de rastreo utm/spm y pegar"))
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
                                    label: L10n.pick(zh: "解码链接", en: "Decoded URL", ja: "デコード URL", ko: "디코딩 URL", es: "URL decodificada")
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
                                    en: "Query Params (\(queryItems.count) · click to copy)",
                                    ja: "クエリパラメータ（\(queryItems.count) · クリックでコピー）",
                                    ko: "쿼리 매개변수 (\(queryItems.count) · 클릭하여 복사)",
                                    es: "Parámetros (\(queryItems.count) · clic para copiar)"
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

    // MARK: - Indexed Visual Tags, QR Code & Live Text / OCR Copy Strip

    private var activeLiveSelectedText: String? {
        guard liveTextSelection.activeItemID == item.id,
              !liveTextSelection.selectedText.isEmpty else {
            return nil
        }
        return liveTextSelection.selectedText
    }

    private var shouldShowContentInsightStrip: Bool {
        guard item.kind == .image || item.kind == .file else { return false }
        // Give the active Vision Magic action bar uncluttered breathing room
        if appState.activeImageMagicOverride?.itemID == item.id {
            return false
        }
        let hasOCR = item.ocrText?.isEmpty == false
        let hasTags = item.visualTags?.isEmpty == false
        let hasQR = item.detectedQRPayload?.isEmpty == false
        return hasOCR || hasTags || hasQR || activeLiveSelectedText != nil
    }

    private var contentInsightStrip: some View {
        let tags = VisionTagDictionary.displayTags(fromSearchableText: item.visualTags, limit: 2)
        let qrPayload = item.detectedQRPayload
        let qrURL = qrPayload.flatMap { ContentClassifier.parseURL($0) }
        let liveSelected = activeLiveSelectedText
        let ocrText = item.ocrText
        let ocrButtonLabel: String = {
            if item.kind == .image {
                return L10n.pick(zh: "复制图中文字", en: "Copy Image Text", ja: "画像内テキストをコピー", ko: "이미지 텍스트 복사", es: "Copiar texto")
            }
            if let path = item.filePaths.first {
                let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
                if ["mp4", "mov", "m4v", "mkv", "avi", "webm"].contains(ext) {
                    return L10n.pick(zh: "复制画面文字", en: "Copy Video Text", ja: "動画内テキストをコピー", ko: "비디오 텍스트 복사", es: "Copiar texto")
                }
                if ClipboardItem.imageFileExtensions.contains(ext) {
                    return L10n.pick(zh: "复制图中文字", en: "Copy Image Text", ja: "画像内テキストをコピー", ko: "이미지 텍스트 복사", es: "Copiar texto")
                }
            }
            return L10n.pick(zh: "复制提取文字", en: "Copy Extracted Text", ja: "抽出テキストをコピー", ko: "추출 텍스트 복사", es: "Copiar texto")
        }()

        return HStack(spacing: 6) {
            if !tags.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "eye")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary.opacity(0.75))
                    Text(tags.joined(separator: " · "))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary.opacity(0.85))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if let qrPayload, !qrPayload.isEmpty {
                Button {
                    if qrURL != nil {
                        appState.openExternalURLString(qrPayload)
                    } else {
                        appState.pasteCustomText(
                            qrPayload,
                            label: L10n.pick(zh: "二维码内容", en: "QR Payload", ja: "QR 内容", ko: "QR 내용", es: "contenido QR")
                        )
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "qrcode")
                            .font(.system(size: 9.5, weight: .medium))
                        Text(
                            qrURL != nil
                                ? L10n.pick(zh: "打开二维码", en: "Open QR", ja: "QR を開く", ko: "QR 열기", es: "Abrir QR")
                                : L10n.pick(zh: "复制二维码", en: "Copy QR", ja: "QR をコピー", ko: "QR 복사", es: "Copiar QR")
                        )
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
                .buttonStyle(TactileChipButtonStyle())
            }

            if let liveSelected {
                Button {
                    appState.pasteCustomText(
                        liveSelected,
                        label: L10n.pick(zh: "选中文字", en: "Selected Text", ja: "選択テキスト", ko: "선택한 텍스트", es: "texto seleccionado")
                    )
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "text.cursor")
                            .font(.system(size: 10, weight: .semibold))
                        Text(L10n.pick(zh: "复制选中文字", en: "Copy Selection", ja: "選択部分をコピー", ko: "선택 복사", es: "Copiar selección"))
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(TactileChipButtonStyle())
            } else if let ocrText, !ocrText.isEmpty {
                Button {
                    appState.pasteCustomText(
                        ocrText,
                        label: L10n.pick(zh: "识别文字", en: "Extracted Text", ja: "認識テキスト", ko: "인식된 텍스트", es: "texto extraído")
                    )
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "text.viewfinder")
                            .font(.system(size: 10, weight: .medium))
                        Text(ocrButtonLabel)
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.primary.opacity(0.88))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06),
                        in: Capsule()
                    )
                }
                .buttonStyle(TactileChipButtonStyle())
            }
        }
    }

    // MARK: - Footer

    private var footerMetadata: some View {
        HStack(spacing: 5) {
            if let appIcon = AssetCache.shared.appIcon(forBundleID: item.sourceAppBundleID) {
                Image(nsImage: appIcon)
                    .resizable()
                    .frame(width: 13, height: 13)
            }
            Text(item.sourceAppName ?? L10n.pick(zh: "剪贴板", en: "Clipboard", ja: "クリップボード", ko: "클립보드", es: "Portapapeles"))
                .lineLimit(1)
                .truncationMode(.tail)
            Text("·")
                .opacity(0.5)
            Text(RelativeTimeFormatter.shortString(for: item.updatedAt))
                .lineLimit(1)
            Spacer(minLength: 4)

            if item.kind == .file {
                QuickPeekShortcutPill(
                    symbol: "doc.plaintext",
                    label: L10n.pick(zh: "路径", en: "Path", ja: "パス", ko: "경로", es: "Ruta"),
                    shortcut: "⇧↩",
                    helpText: L10n.pick(zh: "粘贴文件路径 (⇧↩)", en: "Paste file path (⇧↩)", ja: "ファイルパスを貼付 (⇧↩)", ko: "파일 경로 붙여넣기 (⇧↩)", es: "Pegar ruta (⇧↩)")
                ) {
                    appState.commit(item: item, mode: .plainText)
                }

                QuickPeekShortcutPill(
                    symbol: "folder",
                    label: L10n.pick(zh: "访达", en: "Finder", ja: "Finder", ko: "Finder", es: "Finder"),
                    shortcut: "⌘O",
                    helpText: L10n.pick(zh: "在访达中显示 (⌘O)", en: "Reveal in Finder (⌘O)", ja: "Finder で表示 (⌘O)", ko: "Finder에서 보기 (⌘O)", es: "Mostrar en Finder (⌘O)")
                ) {
                    appState.openExternal(item)
                }
            } else if item.kind == .richText {
                QuickPeekShortcutPill(
                    symbol: "textformat",
                    label: L10n.pick(zh: "纯文本", en: "Plain", ja: "テキスト", ko: "일반", es: "Texto"),
                    shortcut: "⇧↩",
                    helpText: L10n.pick(zh: "以纯文本粘贴 (⇧↩)", en: "Paste as plain text (⇧↩)", ja: "プレーンテキストで貼付 (⇧↩)", ko: "일반 텍스트로 붙여넣기 (⇧↩)", es: "Pegar sin formato (⇧↩)")
                ) {
                    appState.commit(item: item, mode: .plainText)
                }
            } else if item.kind == .link {
                QuickPeekShortcutPill(
                    symbol: "safari",
                    label: L10n.pick(zh: "打开", en: "Open", ja: "開く", ko: "열기", es: "Abrir"),
                    shortcut: "⌘O",
                    helpText: L10n.pick(zh: "在浏览器中打开 (⌘O)", en: "Open in browser (⌘O)", ja: "ブラウザで開く (⌘O)", ko: "브라우저에서 열기 (⌘O)", es: "Abrir en el navegador (⌘O)")
                ) {
                    appState.openExternal(item)
                }
            } else {
                Text(item.conciseStatText)
                    .lineLimit(1)
            }

            if let plan = offlineTranslationPlan {
                OfflineTranslationFooterButton(
                    appState: appState,
                    item: item,
                    plan: plan,
                    translatedText: $translatedText,
                    isTranslating: $isTranslating,
                    translationError: $translationError,
                    onBeforeTranslate: {
                        showingQRCode = false
                    }
                )
            }

            if canGenerateQRCode {
                Button {
                    showingQRCode.toggle()
                } label: {
                    Image(systemName: "qrcode")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(showingQRCode ? Color.accentColor : Color.secondary.opacity(0.72))
                        .frame(width: 20, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(
                    showingQRCode
                        ? L10n.pick(zh: "返回内容预览", en: "Back to preview", ja: "プレビューに戻る", ko: "미리보기로 돌아가기", es: "Volver a la vista previa")
                        : L10n.pick(zh: "生成二维码（手机扫码带走）", en: "Show QR code for phone", ja: "QR コードを表示（スマホで読み取り）", ko: "QR 코드 표시 (휴대폰으로 스캔)", es: "Mostrar código QR para teléfono")
                )
            }

            if appState.canRepeatPaste(item) {
                Button {
                    if appState.isRepeatStripVisible {
                        appState.dismissRepeatStrip(resetCount: true)
                    } else {
                        appState.openRepeatStrip(for: item)
                    }
                } label: {
                    Image(systemName: "repeat")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(appState.isRepeatStripVisible || appState.pendingRepeatCount > 1 ? Color.accentColor : Color.secondary.opacity(0.72))
                        .frame(width: 20, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.pick(zh: "连续粘贴多次（弹窗内连按两次 ⌘V 或 ⌘+/⌘-）", en: "Repeat paste multiple times (double-tap ⌘V or ⌘+/⌘-)", ja: "複数回連続ペースト（⌘V×2 または ⌘+/⌘-）", ko: "여러 번 연속 붙여넣기 (⌘V 두 번 또는 ⌘+/⌘-)", es: "Pegar varias veces (pulsa ⌘V dos veces o ⌘+/⌘-)"))
            }
        }
        .font(.system(size: 10.5, weight: .regular).monospacedDigit())
        .foregroundStyle(.secondary.opacity(0.75))
    }
}

/// Interactive hoverable shortcut pill for Quick Peek footer actions (e.g. `safari` + `⌘O`, `folder` + `⌘O`, `⇧↩`).
/// Clickable directly with mouse/trackpad while also showing the keyboard shortcut cleanly.
private struct QuickPeekShortcutPill: View {
    let symbol: String
    let label: String
    let shortcut: String
    let helpText: String
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: symbol)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(isHovered ? Color.accentColor : Color.secondary.opacity(0.88))
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(isHovered ? Color.primary.opacity(0.92) : Color.secondary.opacity(0.88))
                Text(shortcut)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isHovered ? Color.accentColor.opacity(0.92) : Color.secondary.opacity(0.62))
            }
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(
                isHovered
                    ? Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.11)
                    : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        isHovered
                            ? Color.accentColor.opacity(0.32)
                            : Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06),
                        lineWidth: 0.6
                    )
            }
            .fixedSize()
        }
        .buttonStyle(TactileChipButtonStyle())
        .layoutPriority(1)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .help(helpText)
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
        return SensitiveContentDetector.detect(in: item.plainText)
    }

    var body: some View {
        let resolved = analyzed ?? TextPreviewCache.shared.cachedPreview(for: item, isDark: isDark)
        let isMasked = (sensitiveDetection != nil && !revealSensitive)
        let liveChips: [LiveSmartChip] = isMasked ? [] : LiveSmartChipEngine.analyze(item.plainText)

        VStack(alignment: .leading, spacing: 7) {
            if !isMasked && !liveChips.isEmpty {
                LiveSmartChipsStripView(
                    appState: appState,
                    chips: liveChips,
                    isDark: isDark
                )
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

    private func maskedSensitiveStage(_ detection: SensitiveContentDetector.Detection) -> some View {
        VStack(spacing: 12) {
            HStack {
                semanticPill(
                    "\(detection.label) · \(L10n.pick(zh: "已脱敏", en: "Masked", ja: "マスク済み", ko: "가려짐", es: "Oculto"))",
                    tint: .orange
                )
                Spacer()
                Button {
                    revealSensitive = true
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "eye")
                            .font(.system(size: 10))
                        Text(L10n.pick(zh: "显示原文", en: "Reveal", ja: "原文を表示", ko: "원본 보기", es: "Mostrar"))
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

            Text(L10n.pick(zh: "粘贴时将自动还原为完整原文", en: "Original value will be pasted automatically", ja: "ペースト時は元の内容がそのまま入力されます", ko: "붙여넣을 때 원본 내용이 자동으로 입력됩니다", es: "Se pegará el contenido original completo"))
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
                                title: L10n.pick(zh: "富文本", en: "Rich", ja: "リッチ", ko: "서식", es: "Rico"),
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
                                        en: "View as \(embeddedLang.displayName)",
                                        ja: "\(embeddedLang.displayName) 表示",
                                        ko: "\(embeddedLang.displayName) 보기",
                                        es: "Ver como \(embeddedLang.displayName)"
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
                                title: L10n.pick(zh: "渲染", en: "Preview", ja: "表示", ko: "미리보기", es: "Vista"),
                                active: !showMarkdownSource
                            ) {
                                withAnimation(.easeOut(duration: 0.14)) { showMarkdownSource = false }
                            }
                            miniSegmentButton(
                                title: L10n.pick(zh: "源码", en: "Source", ja: "原文", ko: "원본", es: "Código"),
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
                        if !showMarkdownSource, let rendered = info.renderedMarkdown {
                            Text(rendered)
                                .lineSpacing(4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text(item.plainText.prefix(6144))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.primary.opacity(0.9))
                                .lineSpacing(3.5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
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
                    errs > 0 ? L10n.pick(zh: "\(errs) 错误", en: "\(errs) \(errs == 1 ? "error" : "errors")", ja: "\(errs) エラー", ko: "오류 \(errs)개", es: "\(errs) \(errs == 1 ? "error" : "errores")") : nil,
                    warns > 0 ? L10n.pick(zh: "\(warns) 警告", en: "\(warns) \(warns == 1 ? "warning" : "warnings")", ja: "\(warns) 警告", ko: "경고 \(warns)개", es: "\(warns) \(warns == 1 ? "aviso" : "avisos")") : nil,
                    L10n.lineCount(lines)
                ].compactMap { $0 }.joined(separator: " · ")
                InteractiveCodeView(
                    appState: appState,
                    itemID: item.id,
                    badge: L10n.pick(zh: "日志", en: "Log", ja: "ログ", ko: "로그", es: "Registro"),
                    tint: errs > 0 ? .red : .orange,
                    language: .generic,
                    rawSource: item.plainText,
                    metaLabel: meta,
                    isLog: true,
                    isDark: isDark
                )

            case .email(let addr):
                singleTokenCard(
                    badge: L10n.pick(zh: "电子邮箱", en: "Email", ja: "メール", ko: "이메일", es: "Correo electrónico"),
                    symbol: "envelope.fill",
                    tint: .blue,
                    value: addr,
                    actionLabel: L10n.pick(zh: "写邮件", en: "Compose Mail", ja: "メールを作成", ko: "메일 쓰기", es: "Escribir correo")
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
                    actionLabel: L10n.pick(zh: "复制小写", en: "Copy Lowercase", ja: "小文字でコピー", ko: "소문자 복사", es: "Copiar en minúsculas")
                ) {
                    appState.pasteCustomText(uuid.lowercased(), label: "UUID")
                }

            case .ipAddress(let ip):
                singleTokenCard(
                    badge: L10n.pick(zh: "IP 地址", en: "IP Address", ja: "IP アドレス", ko: "IP 주소", es: "Dirección IP"),
                    symbol: "network",
                    tint: .teal,
                    value: ip,
                    actionLabel: nil,
                    action: nil
                )

            case .phone(let phone):
                singleTokenCard(
                    badge: L10n.pick(zh: "电话号码", en: "Phone Number", ja: "電話番号", ko: "전화번호", es: "Número de teléfono"),
                    symbol: "phone.fill",
                    tint: .green,
                    value: phone,
                    actionLabel: L10n.pick(zh: "复制纯数字", en: "Copy Digits Only", ja: "数字のみコピー", ko: "숫자만 복사", es: "Copiar solo dígitos")
                ) {
                    let digits = phone.filter(\.isNumber)
                    appState.pasteCustomText(
                        digits,
                        label: L10n.pick(zh: "号码", en: "Number", ja: "番号", ko: "번호", es: "número")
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
                        title: L10n.pick(zh: "解码", en: "Decoded", ja: "デコード", ko: "디코딩", es: "Decod."),
                        active: showBase64Decoded
                    ) {
                        withAnimation(.easeOut(duration: 0.14)) { showBase64Decoded = true }
                    }
                    miniSegmentButton(
                        title: L10n.pick(zh: "原文", en: "Base64", ja: "原文", ko: "원문", es: "Base64"),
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
                        label: L10n.pick(zh: "Base64 解码", en: "Decoded Base64", ja: "Base64 デコード", ko: "Base64 디코딩", es: "Base64 decodificado")
                    )
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 9, weight: .semibold))
                        Text(L10n.pick(zh: "粘贴解码", en: "Paste", ja: "貼付", ko: "붙여넣기", es: "Pegar"))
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
                .help(L10n.pick(zh: "复制解码 JSON", en: "Copy decoded JSON", ja: "デコード JSON をコピー", ko: "디코딩 JSON 복사", es: "Copiar JSON decodificado"))
            }

            if !showJWTHeader, let subject = jwt.subject, !subject.isEmpty {
                HStack(spacing: 5) {
                    Text(L10n.pick(zh: "主体", en: "Subject", ja: "対象", ko: "주체", es: "Sujeto"))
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
                semanticPill(L10n.pick(zh: "Unix 时间戳", en: "Unix Timestamp", ja: "Unix タイムスタンプ", ko: "Unix 타임스탬프", es: "Marca Unix"), tint: .blue)
                semanticPill(ts.precisionLabel, tint: .secondary)
                Spacer()
                Text(relative)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.85))
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.pick(zh: "本地时间", en: "Local Time", ja: "ローカル時刻", ko: "로컬 시간", es: "Hora local"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Text(ts.localFormatted)
                    .font(.system(size: 19, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)
            }

            VStack(spacing: 4.5) {
                timestampCopyRow(
                    label: L10n.pick(zh: "本地", en: "Local", ja: "ローカル", ko: "로컬", es: "Local"),
                    value: ts.localFormatted
                )
                timestampCopyRow(label: "ISO", value: ts.iso8601UTC)
                HStack(spacing: 5) {
                    timestampCopyRow(
                        label: L10n.pick(zh: "秒", en: "Sec", ja: "秒", ko: "초", es: "Seg"),
                        value: secString
                    )
                    timestampCopyRow(
                        label: L10n.pick(zh: "毫秒", en: "ms", ja: "ms", ko: "ms", es: "ms"),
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
                    Text(L10n.pick(zh: "转 MD", en: "Markdown", ja: "MD 変換", ko: "MD 변환", es: "Markdown"))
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
                        Text(L10n.pick(zh: "转 JSON", en: "JSON", ja: "JSON", ko: "JSON", es: "JSON"))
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
                    en: "\(L10n.shortItemCount(pairs.count)) · click to copy",
                    ja: "\(L10n.shortItemCount(pairs.count)) · クリックでコピー",
                    ko: "\(L10n.shortItemCount(pairs.count)) · 클릭하여 복사",
                    es: "\(L10n.shortItemCount(pairs.count)) · clic para copiar"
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
    let itemID: UUID
    let path: String
    let hasDetectedText: Bool
    let isDark: Bool
    let languageRevision: Int

    @State private var preview: RichFilePreview?
    @State private var isLiveViewSettled: Bool = false
    @State private var renderedFileMarkdown: AttributedString?
    @State private var showFileMarkdownSource: Bool = false
    @State private var audioPlayer = MiniAudioPlayer.shared
    @State private var videoController = InlineVideoPlayerController.shared

    var body: some View {
        let resolved = preview ?? FilePreviewService.shared.cachedRichPreview(forPath: path)

        ZStack {
            if let resolved {
                renderedContent(for: resolved)
                    .transition(.opacity)
            } else {
                loadingPlaceholder
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.14), value: resolved != nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(path)-\(languageRevision)") {
            isLiveViewSettled = false
            renderedFileMarkdown = nil
            showFileMarkdownSource = false

            let loaded: RichFilePreview
            if let cached = FilePreviewService.shared.cachedRichPreview(forPath: path) {
                loaded = cached
            } else {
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

            // 110ms settle window before activating heavy native live players / QuickLook XPC / PDFView:
            // Rapidly scrubbing across 50 videos or Word/Excel/PPT files spawns ZERO heavy decoders!
            try? await Task.sleep(for: .milliseconds(110))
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
            if !info.archiveEntries.isEmpty {
                archiveCard(info: info)
            } else {
                genericFileCard(info: info)
            }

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

        return ZoomableMediaStage(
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
        .overlay(alignment: .topTrailing) {
            if let w = info.pixelWidth, let h = info.pixelHeight {
                floatingPillBadge("\(w)×\(h)")
            }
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
                    .help(L10n.pick(zh: "切换倍速", en: "Playback speed", ja: "再生速度を切り替え", ko: "재생 속도 전환", es: "Velocidad de reproducción"))

                    // Capture current video frame as PNG image
                    Button {
                        Task { @MainActor in
                            if let png = await videoController.captureCurrentFramePNG() {
                                appState.pasteConvertedImage(
                                    data: png,
                                    isSVG: false,
                                    label: L10n.pick(zh: "视频帧", en: "Video Frame", ja: "動画フレーム", ko: "비디오 프레임", es: "Fotograma")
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
                    .help(L10n.pick(zh: "截取当前画面为图片", en: "Capture current frame as image", ja: "現在のフレームを画像として取得", ko: "현재 프레임을 이미지로 캡처", es: "Capturar fotograma como imagen"))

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
                            ? L10n.pick(zh: "开启声音", en: "Unmute", ja: "ミュート解除", ko: "음소거 해제", es: "Activar sonido")
                            : L10n.pick(zh: "静音", en: "Mute", ja: "ミュート", ko: "음소거", es: "Silenciar")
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
                        Text(L10n.pick(zh: "系统播放", en: "Open", ja: "再生", ko: "열기", es: "Abrir"))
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
                .help(L10n.pick(zh: "使用系统默认播放器打开 (⌘O)", en: "Open with system player (⌘O)", ja: "システムプレーヤーで開く (⌘O)", ko: "기본 플레이어로 열기 (⌘O)", es: "Abrir con el reproductor del sistema (⌘O)"))
            }
        }
    }

    // MARK: - Live Office / iWork / Design / 3D / Font Preview (QLPreviewView)

    private func officeAndDocumentLiveStage(info: RichFilePreview) -> some View {
        let filename = URL(fileURLWithPath: info.path).lastPathComponent
        let sizeText = info.fileSize > 0
            ? ByteCountFormatter.string(fromByteCount: info.fileSize, countStyle: .file)
            : nil

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(nsImage: AssetCache.shared.fileIcon(forPath: info.path))
                    .resizable()
                    .frame(width: 16, height: 16)
                Text(filename)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                semanticPill(info.detailedBadge, tint: documentBadgeTint(forPath: info.path))
                if let sizeText {
                    Text(sizeText)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.75))
                }
            }

            ZStack {
                // Instant zero-flash cached Quick Look thumbnail underneath
                if let img = info.thumbnail {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(isDark ? 0.06 : 0.04))
                }

                // Live interactive multi-page / multi-sheet Apple QLPreviewView after 110ms settle
                if isLiveViewSettled {
                    LiveQuickLookPreviewView(path: info.path)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.16), value: isLiveViewSettled)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    en: "PDF · \(pages) \(pages == 1 ? "page" : "pages")",
                    ja: "PDF · 全 \(pages) ページ",
                    ko: "PDF · 총 \(pages)페이지",
                    es: "PDF · \(pages) \(pages == 1 ? "página" : "páginas")"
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
                    itemID: itemID,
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
                    bottomTrailingBadge: {
                        let dims = (info.pixelWidth != nil && info.pixelHeight != nil)
                            ? "\(info.pixelWidth!) × \(info.pixelHeight!)"
                            : nil
                        let animTag = L10n.pick(zh: "动图", en: "Animated", ja: "アニメ", ko: "애니메이션", es: "Animado")
                        let badge = [info.isAnimatedImage ? animTag : nil, dims].compactMap { $0 }.joined(separator: " · ")
                        return badge.isEmpty ? nil : badge
                    }()
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                genericFileCard(info: info)
            }

            if info.isAnimatedImage && isLiveViewSettled {
                let dims = (info.pixelWidth != nil && info.pixelHeight != nil)
                    ? "\(info.pixelWidth!) × \(info.pixelHeight!)"
                    : nil
                let animTag = L10n.pick(zh: "动图", en: "Animated", ja: "アニメ", ko: "애니메이션", es: "Animado")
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
                                title: L10n.pick(zh: "渲染", en: "Preview", ja: "表示", ko: "미리보기", es: "Vista"),
                                active: !showFileMarkdownSource
                            ) {
                                withAnimation(.easeOut(duration: 0.14)) { showFileMarkdownSource = false }
                            }
                            fileSegmentButton(
                                title: L10n.pick(zh: "源码", en: "Source", ja: "原文", ko: "원본", es: "Código"),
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
                            ? L10n.pick(zh: "暂停试听", en: "Pause", ja: "一時停止", ko: "일시 정지", es: "Pausar")
                            : L10n.pick(zh: "轻声试听", en: "Preview Audio", ja: "試聴する", ko: "미리 듣기", es: "Escuchar")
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
                        en: "Folder · \(L10n.itemCount(info.folderTotalCount))",
                        ja: "フォルダ · 全 \(info.folderTotalCount) 項目",
                        ko: "폴더 · 총 \(info.folderTotalCount)개 항목",
                        es: "Carpeta · \(L10n.itemCount(info.folderTotalCount))"
                    ))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.8))
                }
                Spacer()
            }

            if info.folderEntries.isEmpty {
                Text(L10n.pick(zh: "空文件夹", en: "Empty Folder", ja: "空のフォルダ", ko: "빈 폴더", es: "Carpeta vacía"))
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
                                en: "\(more) more items…",
                                ja: "他 \(more) 項目…",
                                ko: "\(more)개 항목 더 있음…",
                                es: "\(more) elementos más…"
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
        let compressedStr = info.fileSize > 0
            ? ByteCountFormatter.string(fromByteCount: info.fileSize, countStyle: .file)
            : ""
        let uncompressedStr = info.archiveTotalUncompressedBytes > 0
            ? ByteCountFormatter.string(fromByteCount: Int64(min(info.archiveTotalUncompressedBytes, UInt64(Int64.max))), countStyle: .file)
            : ""

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(nsImage: AssetCache.shared.fileIcon(forPath: info.path))
                    .resizable()
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(URL(fileURLWithPath: info.path).lastPathComponent)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    let meta = [
                        L10n.pick(
                            zh: "共 \(info.archiveTotalCount) 项",
                            en: L10n.itemCount(info.archiveTotalCount),
                            ja: "全 \(info.archiveTotalCount) 項目",
                            ko: "총 \(info.archiveTotalCount)개",
                            es: L10n.itemCount(info.archiveTotalCount)
                        ),
                        compressedStr.isEmpty ? nil : compressedStr,
                        uncompressedStr.isEmpty ? nil : L10n.pick(
                            zh: "解压 \(uncompressedStr)",
                            en: "Unpacked \(uncompressedStr)",
                            ja: "展開後 \(uncompressedStr)",
                            ko: "압축 해제 \(uncompressedStr)",
                            es: "Descomprimido \(uncompressedStr)"
                        )
                    ].compactMap { $0 }.joined(separator: " · ")
                    Text(meta)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.8))
                }
                Spacer()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(info.archiveEntries) { entry in
                        HStack(spacing: 7) {
                            Image(systemName: entry.isDirectory ? "folder.fill" : "doc.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary.opacity(0.75))
                                .frame(width: 14)
                            Text(entry.name)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.primary.opacity(0.88))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            if !entry.isDirectory && entry.uncompressedSize > 0 {
                                Text(ByteCountFormatter.string(fromByteCount: Int64(min(entry.uncompressedSize, UInt64(Int64.max))), countStyle: .file))
                                    .font(.system(size: 9.5).monospacedDigit())
                                    .foregroundStyle(.secondary.opacity(0.68))
                            }
                        }
                        .padding(.vertical, 1.5)
                    }
                    if info.archiveTotalCount > info.archiveEntries.count {
                        let more = info.archiveTotalCount - info.archiveEntries.count
                        Text(L10n.pick(
                            zh: "还有 \(more) 个文件…",
                            en: "\(more) more files…",
                            ja: "他 \(more) ファイル…",
                            ko: "\(more)개 파일 더 있음…",
                            es: "\(more) archivos más…"
                        ))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary.opacity(0.65))
                            .padding(.top, 2)
                    }
                }
            }
        }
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

                let missingText = L10n.pick(zh: "文件已移动或删除", en: "File moved or deleted", ja: "ファイルが移動または削除されました", ko: "파일이 이동되었거나 삭제됨", es: "Archivo movido o eliminado")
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

/// Out-of-process Apple Quick Look live view for Word, Excel, PowerPoint, Pages, Numbers, Keynote,
/// PSD, AI, 3D USDZ models, Fonts, and RTFD — with deterministic close() teardown.
private final class QuickLookContainerView: NSView {
    let previewView: QLPreviewView

    override init(frame frameRect: NSRect) {
        self.previewView = QLPreviewView(frame: frameRect, style: .compact) ?? QLPreviewView(frame: frameRect)
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        previewView.shouldCloseWithWindow = false
        previewView.autostarts = true
        previewView.autoresizingMask = [.width, .height]
        previewView.frame = bounds
        addSubview(previewView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private struct LiveQuickLookPreviewView: NSViewRepresentable {
    let path: String

    final class Coordinator {
        var currentPath: String?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> QuickLookContainerView {
        let container = QuickLookContainerView(frame: .zero)
        context.coordinator.currentPath = path
        container.previewView.previewItem = URL(fileURLWithPath: path) as NSURL
        return container
    }

    func updateNSView(_ nsView: QuickLookContainerView, context: Context) {
        if context.coordinator.currentPath != path {
            context.coordinator.currentPath = path
            nsView.previewView.previewItem = URL(fileURLWithPath: path) as NSURL
        }
    }

    static func dismantleNSView(_ nsView: QuickLookContainerView, coordinator: Coordinator) {
        nsView.previewView.previewItem = nil
        nsView.previewView.close()
    }
}

/// Native multi-page continuous PDFKit preview view.
private struct LivePDFPreviewView: NSViewRepresentable {
    let path: String

    final class Coordinator {
        var currentPath: String?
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
        context.coordinator.currentPath = path
        pdfView.document = PDFDocument(url: URL(fileURLWithPath: path))
        return pdfView
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if context.coordinator.currentPath != path {
            context.coordinator.currentPath = path
            nsView.document = PDFDocument(url: URL(fileURLWithPath: path))
        }
    }

    static func dismantleNSView(_ nsView: PDFView, coordinator: Coordinator) {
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

// MARK: - Async Multi-File Batch Peek (Zero Main-Thread I/O)

private struct MultiFilePeekView: View {
    let paths: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                semanticPill(
                    L10n.pick(
                        zh: "多文件 · \(paths.count) 项",
                        en: "Multiple Files · \(paths.count)",
                        ja: "複数ファイル · \(paths.count) 件",
                        ko: "다중 파일 · \(paths.count)개",
                        es: "Varios archivos · \(paths.count)"
                    ),
                    tint: .blue
                )
                Spacer()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(paths, id: \.self) { path in
                        AsyncMultiFileRow(path: path)
                    }
                }
            }
        }
    }
}

private struct AsyncMultiFileRow: View {
    let path: String
    @State private var thumb: NSImage?
    @State private var exists: Bool = true

    var body: some View {
        let url = URL(fileURLWithPath: path)
        HStack(spacing: 8) {
            if let thumb {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 28, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else {
                Image(nsImage: AssetCache.shared.fileIcon(forPath: path))
                    .resizable()
                    .frame(width: 22, height: 22)
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(url.lastPathComponent)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    if !exists {
                        Text(L10n.pick(zh: "已移动", en: "Moved", ja: "移動済み", ko: "이동됨", es: "Movido"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.orange)
                    }
                }
                Text(url.deletingLastPathComponent().path)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary.opacity(0.7))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .task(id: path) {
            let fileExists = FileManager.default.fileExists(atPath: path)
            exists = fileExists
            guard fileExists else { return }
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
    let itemID: UUID
    let fullKey: String?
    let thumbKey: String?
    let hasDetectedText: Bool
    let blobs: BlobStorage
    @State private var fullImage: NSImage?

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
                ImageMagicPreviewStage(
                    appState: appState,
                    itemID: itemID,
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
                    bottomTrailingBadge: nil
                )
            } else if let thumbFallback {
                Image(nsImage: thumbFallback)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: fullKey) {
            if let cached = AssetCache.shared.cachedBlobImage(forKey: fullKey, maxPixels: 960) {
                fullImage = cached
                return
            }
            fullImage = await AssetCache.shared.loadBlobImageAsync(
                forKey: fullKey ?? thumbKey,
                blobs: blobs,
                maxPixels: 960
            )
        }
    }
}

// MARK: - Offline Vision Magic Wand Stage (Subject Lift / Die-Cut Sticker + Smart Privacy Redact)

private struct ImageMagicPreviewStage: View {
    private enum ActiveMode: Equatable {
        case original
        case cutout
        case redact
    }

    let appState: AppState
    let itemID: UUID
    let magicSource: ImageMagicSource?
    let resetID: String
    let previewImage: NSImage
    let highResLoader: @MainActor () async -> NSImage?
    let liveTextCacheKey: String
    let hasDetectedText: Bool
    let bottomTrailingBadge: String?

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

    // Live rendered output & Apple Intelligence / Photos Lift reveal feedback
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
                            Image(nsImage: magicImg)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .overlay {
                                    if activeMode == .cutout,
                                       let contourImg = renderedResult?.contourImage,
                                       contourRevealToken > 0 {
                                        SubjectLiftContourRevealOverlay(
                                            contourImage: contourImg,
                                            triggerToken: contourRevealToken
                                        )
                                        .allowsHitTesting(false)
                                    } else if activeMode == .redact,
                                              let artifact = redactArtifact,
                                              redactRevealToken > 0 {
                                        let activeRegions = artifact.regions.filter {
                                            $0.category.isFace ? includeFaces : includeText
                                        }
                                        RedactionLockOnRevealOverlay(
                                            regions: activeRegions,
                                            triggerToken: redactRevealToken
                                        )
                                        .allowsHitTesting(false)
                                    }
                                }
                                .padding(activeMode == .cutout ? 8 : 0)
                                .shadow(
                                    color: activeMode == .cutout
                                        ? Color.black.opacity(stickerBorder ? 0.14 : 0.28)
                                        : .clear,
                                    radius: activeMode == .cutout ? (subjectLiftBounce ? 14 : 9) : 0,
                                    y: activeMode == .cutout ? (subjectLiftBounce ? 6 : 3) : 0
                                )
                                .scaleEffect(subjectLiftBounce && !reduceMotion ? 1.048 : 1.0)
                                .rotationEffect(.degrees(Double(transform.quarterTurns) * 90.0))
                                .scaleEffect(transform.scale)
                                .offset(transform.offset)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    if isProcessing {
                        AppleIntelligenceScanOverlay(cornerRadius: 10)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if magicSource != nil {
                        magicTriggerPill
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
                .overlay(alignment: .bottomTrailing) {
                    if !isMagicActive, inlineNotice == nil, let badge = bottomTrailingBadge {
                        floatingPillBadge(badge)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if isMagicActive {
                activeMagicToolbar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.86), value: isMagicActive)
        .animation(.easeOut(duration: 0.16), value: isProcessing)
        .animation(.easeOut(duration: 0.16), value: inlineNotice?.text)
        .onChange(of: itemID) { _, _ in
            resetMagicState(clearAppOverride: false)
            ultraResImage = nil
        }
        .onChange(of: appState.clearImageMagicToken) { _, _ in
            if activeMode != .original {
                resetMagicState(clearAppOverride: false)
            }
        }
        .onDisappear {
            activeTask?.cancel()
            noticeTask?.cancel()
        }
    }

    // MARK: - Top-Right Floating Vision Magic Pill

    private var magicTriggerPill: some View {
        HStack(spacing: 2) {
            Button {
                if activeMode == .cutout && !isProcessing {
                    resetMagicState(clearAppOverride: true)
                } else {
                    runCutout()
                }
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 9.5, weight: .semibold))
                        .symbolEffect(.pulse, isActive: isProcessing && processingMode == .cutout)
                    Text(L10n.pick(zh: "抠图", en: "Cutout", ja: "切抜", ko: "누끼", es: "Recorte"))
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(activeMode == .cutout ? Color.white : Color.white.opacity(0.92))
                .padding(.horizontal, 7.5)
                .padding(.vertical, 3.5)
                .background(
                    activeMode == .cutout ? Color.accentColor : Color.clear,
                    in: Capsule()
                )
                .contentShape(Capsule())
            }
            .buttonStyle(TactileChipButtonStyle())
            .help(L10n.pick(
                zh: "离线一键抠图 / 制作白边贴纸（透明 PNG）",
                en: "Offline subject cutout & white-border sticker (transparent PNG)",
                ja: "オフライン背景切り抜き・白フチステッカー（透過 PNG）",
                ko: "오프라인 피사체 누끼 및 흰 테두리 스티커 (투명 PNG)",
                es: "Recorte sin conexión y sticker con borde blanco (PNG transparente)"
            ))

            Rectangle()
                .fill(Color.white.opacity(0.22))
                .frame(width: 0.5, height: 11)

            Button {
                if activeMode == .redact && !isProcessing {
                    resetMagicState(clearAppOverride: true)
                } else {
                    runSmartRedact()
                }
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .symbolEffect(.pulse, isActive: isProcessing && processingMode == .redact)
                    Text(L10n.pick(zh: "打码", en: "Redact", ja: "ぼかし", ko: "가림", es: "Ocultar"))
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(activeMode == .redact ? Color.white : Color.white.opacity(0.92))
                .padding(.horizontal, 7.5)
                .padding(.vertical, 3.5)
                .background(
                    activeMode == .redact ? Color.accentColor : Color.clear,
                    in: Capsule()
                )
                .contentShape(Capsule())
            }
            .buttonStyle(TactileChipButtonStyle())
            .help(L10n.pick(
                zh: "离线智能打码：自动识别人脸、手机号、邮箱、API Key 与验证码",
                en: "Offline smart redact: auto-blur faces, phones, emails, API keys & OTPs",
                ja: "オフライン自動ぼかし：顔・電話番号・メール・APIキー・認証コードを検出",
                ko: "오프라인 스마트 가림: 얼굴·전화번호·이메일·API 키·인증번호 자동 모자이크",
                es: "Censura sin conexión: oculta rostros, teléfonos, correos, claves API y códigos"
            ))
        }
        .padding(2.5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            if isProcessing {
                AppleIntelligencePillRim()
                    .allowsHitTesting(false)
            }
        }
        .environment(\.colorScheme, .dark)
        .shadow(color: Color.black.opacity(0.18), radius: 6, y: 1.5)
        .padding(7)
    }

    // MARK: - Bottom Active Magic Action Bar

    private var activeMagicToolbar: some View {
        HStack(spacing: 5) {
            // Restore original
            Button {
                resetMagicState(clearAppOverride: true)
                Haptics.tap(enabled: appState.preferences.playHapticFeedback)
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06), in: Circle())
            }
            .buttonStyle(TactileChipButtonStyle())
            .help(L10n.pick(zh: "还原原图 (Esc)", en: "Restore Original (Esc)", ja: "元に戻す (Esc)", ko: "원본 복원 (Esc)", es: "Restaurar original (Esc)"))

            if activeMode == .cutout {
                // Hand-journal Die-Cut White Sticker Border toggle (<15ms GPU re-composite)
                Button {
                    stickerBorder.toggle()
                    rerenderCutout()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: stickerBorder ? "checkmark.circle.fill" : "sparkles.rectangle.stack")
                            .font(.system(size: 10, weight: .semibold))
                        Text(L10n.pick(zh: "贴纸白边", en: "Sticker", ja: "白フチ", ko: "스티커 테두리", es: "Sticker"))
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(stickerBorder ? Color.white : Color.primary.opacity(0.88))
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4.5)
                    .background(
                        stickerBorder
                            ? Color.accentColor
                            : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06),
                        in: Capsule()
                    )
                }
                .buttonStyle(TactileChipButtonStyle())
                .help(L10n.pick(
                    zh: "自动添加手账白边与柔和阴影，秒变微信/Telegram 表情贴纸",
                    en: "Add die-cut white outline & soft shadow for instant chat stickers",
                    ja: "白いフチと影を付けてステッカー化",
                    ko: "흰색 스티커 테두리와 그림자 추가",
                    es: "Añade borde blanco y sombra tipo pegatina"
                ))

                if let res = renderedResult {
                    Text("\(res.pixelWidth)×\(res.pixelHeight)")
                        .font(.system(size: 9.5).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.7))
                        .lineLimit(1)
                }
            } else if activeMode == .redact {
                // Frosted Glass vs Pixel Mosaic style segmented toggle
                HStack(spacing: 1) {
                    ForEach(RedactionStyle.allCases, id: \.self) { style in
                        let selected = (redactStyle == style)
                        Button {
                            guard redactStyle != style else { return }
                            redactStyle = style
                            rerenderRedaction()
                        } label: {
                            Text(style.title)
                                .font(.system(size: 10, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? Color.primary : Color.secondary.opacity(0.8))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .background(
                                    selected
                                        ? (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.88))
                                        : Color.clear,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06), in: Capsule())

                // Selective Face / Sensitive Text toggles
                if let art = redactArtifact {
                    let fullSummary = ImageMagicService.summaryText(
                        for: art.regions,
                        includeFaces: includeFaces,
                        includeText: includeText
                    )
                    if art.faceCount > 0 {
                        redactScopeToggleChip(
                            symbol: "face.smiling",
                            count: art.faceCount,
                            active: includeFaces,
                            tooltip: "\(L10n.pick(zh: "切换人脸打码", en: "Toggle face redaction", ja: "顔のぼかし切替", ko: "얼굴 가림 전환", es: "Alternar rostros")) · \(fullSummary)"
                        ) {
                            includeFaces.toggle()
                            rerenderRedaction()
                        }
                    }
                    if art.textCount > 0 {
                        redactScopeToggleChip(
                            symbol: "lock.shield.fill",
                            count: art.textCount,
                            active: includeText,
                            tooltip: "\(L10n.pick(zh: "切换敏感信息打码", en: "Toggle sensitive text redaction", ja: "機密テキスト切替", ko: "민감정보 가림 전환", es: "Alternar datos sensibles")) · \(fullSummary)"
                        ) {
                            includeText.toggle()
                            rerenderRedaction()
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            if let res = renderedResult {
                // Save PNG to Desktop
                Button {
                    appState.saveMagicPNGToDesktop(pngData: res.pngData, prefix: res.desktopPrefix)
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.85))
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06), in: Circle())
                }
                .buttonStyle(TactileChipButtonStyle())
                .help(L10n.pick(zh: "保存 PNG 到桌面", en: "Save PNG to Desktop", ja: "PNG をデスクトップに保存", ko: "데스크탑에 PNG 저장", es: "Guardar PNG en el Escritorio"))

                // Prominent Paste (Enter) button
                Button {
                    let symbol = activeMode == .cutout
                        ? (stickerBorder ? "face.smiling" : "sparkles")
                        : "eye.slash.fill"
                    appState.pasteMagicImage(pngData: res.pngData, label: res.actionLabel, symbol: symbol)
                } label: {
                    HStack(spacing: 4) {
                        Text(L10n.pick(zh: "粘贴", en: "Paste", ja: "貼付", ko: "붙여넣기", es: "Pegar"))
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("↩")
                            .font(.system(size: 9.5, weight: .semibold))
                            .opacity(0.82)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(TactileChipButtonStyle())
                .help(L10n.pick(
                    zh: "直接按回车键也可立即粘贴",
                    en: "Or press Return to paste immediately",
                    ja: "Return キーでもすぐペーストできます",
                    ko: "Return 키를 눌러 바로 붙여넣을 수도 있습니다",
                    es: "También puedes pulsar Intro para pegar al instante"
                ))
            }
        }
    }

    private func redactScopeToggleChip(
        symbol: String,
        count: Int,
        active: Bool,
        tooltip: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 9.5, weight: .semibold))
                Text("\(count)")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
            }
            .foregroundStyle(active ? Color.accentColor : Color.secondary.opacity(0.65))
            .padding(.horizontal, 6.5)
            .padding(.vertical, 4)
            .background(
                active
                    ? Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.13)
                    : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
                in: Capsule()
            )
        }
        .buttonStyle(TactileChipButtonStyle())
        .help(tooltip)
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
                    L10n.pick(zh: "未识别到可分离主体", en: "No foreground subject found", ja: "対象が見つかりません", ko: "피사체를 찾지 못함", es: "Sin sujeto detectable"),
                    symbol: "sparkles"
                )

            case .failed:
                isProcessing = false
                showInlineNotice(
                    L10n.pick(zh: "无法处理此图片", en: "Could not process image", ja: "画像を処理できません", ko: "이미지 처리 실패", es: "Error al procesar"),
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

    private func runSmartRedact() {
        guard let source = magicSource else { return }
        activeTask?.cancel()
        inlineNotice = nil
        let isCached = ImageMagicService.shared.cachedRedaction(forKey: source.cacheKey) != nil
        processingMode = .redact
        if !isCached {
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
                showInlineNotice(
                    L10n.pick(zh: "无法分析此图片", en: "Could not analyze image", ja: "画像を解析できません", ko: "이미지 분석 실패", es: "Error al analizar"),
                    symbol: "exclamationmark.triangle"
                )
                return
            }

            guard !artifact.regions.isEmpty else {
                isProcessing = false
                showInlineNotice(
                    L10n.pick(zh: "未检测到人脸或敏感信息", en: "No faces or sensitive info found", ja: "顔や機密情報は未検出", ko: "얼굴·민감정보 미감지", es: "Sin rostros ni datos sensibles"),
                    symbol: "checkmark.shield"
                )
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

            if !isCached && !reduceMotion {
                let elapsed = startedAt.duration(to: .now)
                let minDisplay = Duration.milliseconds(380)
                if elapsed < minDisplay {
                    try? await Task.sleep(for: minDisplay - elapsed)
                }
            }
            guard !Task.isCancelled, itemID == targetItemID else { return }

            renderedResult = rendered
            activeMode = .redact
            isProcessing = false
            publishAppOverride(rendered, symbol: "eye.slash.fill")
            redactRevealToken &+= 1
            Haptics.tap(enabled: appState.preferences.playHapticFeedback)

            let summary = ImageMagicService.summaryText(for: artifact.regions, includeFaces: useFaces, includeText: useText)
            showInlineNotice(
                L10n.pick(
                    zh: "已打码：\(summary)",
                    en: "Redacted: \(summary)",
                    ja: "保護済み：\(summary)",
                    ko: "가림 완료: \(summary)",
                    es: "Ocultado: \(summary)"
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
            Haptics.tap(enabled: appState.preferences.playHapticFeedback)
        }
    }

    private func publishAppOverride(_ result: ImageMagicRenderedResult, symbol: String) {
        appState.activeImageMagicOverride = ActiveImageMagicOverride(
            itemID: itemID,
            pngData: result.pngData,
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
        TimelineView(.animation(paused: reduceMotion)) { timeline in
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
        TimelineView(.animation(paused: reduceMotion)) { timeline in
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

/// Authentic iOS 18 / macOS Sequoia Photos Lift Subject reveal:
/// Sweeps a luminous iridescent-white light wave directly along the exact GPU-extracted silhouette contour
/// over `0.72s`, then stops `TimelineView` completely (0% idle GPU).
private struct SubjectLiftContourRevealOverlay: View {
    let contourImage: NSImage
    let triggerToken: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date()
    @State private var isPlaying = false
    @State private var stopTask: Task<Void, Never>?

    private let duration: TimeInterval = 0.72

    var body: some View {
        Group {
            if isPlaying && !reduceMotion {
                TimelineView(.animation) { timeline in
                    let raw = timeline.date.timeIntervalSince(startDate) / duration
                    let p = min(max(raw, 0.0), 1.0)
                    // Smooth ease-out curve for the traveling contour wave
                    let eased = 1.0 - pow(1.0 - p, 2.6)
                    // Fade in fast (0 -> 0.16), stay radiant, melt away cleanly (0.45 -> 1.0)
                    let envelope: Double = if p < 0.16 {
                        p / 0.16
                    } else {
                        max(0.0, 1.0 - pow((p - 0.16) / 0.84, 1.7))
                    }

                    let waveCenter = -0.35 + eased * 1.75
                    let sweep = LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0.12), location: min(1.0, max(0.0, waveCenter - 0.55))),
                            .init(color: Color(red: 0.74, green: 0.54, blue: 1.0).opacity(0.46), location: min(1.0, max(0.0, waveCenter - 0.24))),
                            .init(color: Color(red: 0.46, green: 0.85, blue: 1.0).opacity(0.62), location: min(1.0, max(0.0, waveCenter - 0.10))),
                            .init(color: Color.white.opacity(0.92), location: min(1.0, max(0.0, waveCenter))),
                            .init(color: Color(red: 1.0, green: 0.52, blue: 0.72).opacity(0.54), location: min(1.0, max(0.0, waveCenter + 0.12))),
                            .init(color: Color.white.opacity(0.10), location: min(1.0, max(0.0, waveCenter + 0.45)))
                        ],
                        startPoint: .bottomLeading,
                        endPoint: .topTrailing
                    )

                    let maskView = Image(nsImage: contourImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)

                    ZStack {
                        // Outer soft bloom aura
                        sweep
                            .mask(maskView)
                            .blur(radius: 4.5)
                            .opacity(envelope * 0.55)

                        // Crisp glowing contour trace hugging the subject silhouette
                        sweep
                            .mask(maskView)
                            .blur(radius: 0.5)
                            .opacity(envelope * 0.85)
                    }
                    .blendMode(.plusLighter)
                }
            }
        }
        .onAppear { startPulse() }
        .onChange(of: triggerToken) { _, _ in startPulse() }
        .onDisappear { stopTask?.cancel() }
    }

    private func startPulse() {
        stopTask?.cancel()
        guard !reduceMotion else {
            isPlaying = false
            return
        }
        startDate = Date()
        isPlaying = true
        stopTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int((duration + 0.06) * 1000)))
            guard !Task.isCancelled else { return }
            isPlaying = false
        }
    }
}

/// Google Circle-to-Search × Apple Visual Intelligence target lock-on reveal for Smart Redact:
/// Briefly illuminates each detected face (oval) and phone/email/API key (capsule) with staggered
/// prismatic glass rings + corner starlight (`✦`) that melt smoothly into the frosted blur over `0.68s`.
private struct RedactionLockOnRevealOverlay: View {
    let regions: [RedactionRegion]
    let triggerToken: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date()
    @State private var isPlaying = false
    @State private var stopTask: Task<Void, Never>?

    private let duration: TimeInterval = 0.70

    var body: some View {
        Group {
            if isPlaying && !reduceMotion && !regions.isEmpty {
                TimelineView(.animation) { timeline in
                    let elapsed = timeline.date.timeIntervalSince(startDate)
                    GeometryReader { geo in
                        Canvas { ctx, size in
                            for (idx, region) in regions.enumerated() {
                                let delay = min(0.18, Double(idx) * 0.032)
                                let localT = (elapsed - delay) / (duration - delay)
                                guard localT > 0.0 && localT < 1.0 else { continue }

                                // Crisp lock-in snap (1.12 -> 1.0) + smooth luminous fade out
                                let scale = 1.0 + 0.12 * pow(1.0 - min(localT * 2.6, 1.0), 2.5)
                                let alpha: Double = if localT < 0.18 {
                                    localT / 0.18
                                } else {
                                    max(0.0, 1.0 - pow((localT - 0.18) / 0.82, 1.65))
                                }

                                let nr = region.normalizedTopLeftRect
                                let baseW = max(10, nr.width * size.width)
                                let baseH = max(10, nr.height * size.height)
                                let cx = (nr.minX + nr.width * 0.5) * size.width
                                let cy = (nr.minY + nr.height * 0.5) * size.height
                                let w = baseW * CGFloat(scale)
                                let h = baseH * CGFloat(scale)
                                let rect = CGRect(x: cx - w * 0.5, y: cy - h * 0.5, width: w, height: h)

                                let shapePath: Path = if region.category.isFace {
                                    Path(ellipseIn: rect)
                                } else {
                                    Path(roundedRect: rect, cornerRadius: min(w, h) * 0.28)
                                }

                                let tintA = Color(red: 0.46, green: 0.85, blue: 1.0).opacity(alpha * 0.68)
                                let tintB = Color(red: 0.74, green: 0.54, blue: 1.0).opacity(alpha * 0.68)
                                let tintC = Color(red: 1.0, green: 0.48, blue: 0.70).opacity(alpha * 0.64)
                                let strokeGrad = GraphicsContext.Shading.linearGradient(
                                    Gradient(colors: [tintA, tintB, tintC]),
                                    startPoint: CGPoint(x: rect.minX, y: rect.minY),
                                    endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                                )

                                // Soft translucent white-violet flash fill
                                ctx.fill(shapePath, with: .color(Color.white.opacity(alpha * 0.13)))
                                // Soft outer aura stroke
                                ctx.stroke(shapePath, with: strokeGrad, lineWidth: 2.2)
                                // Razor white highlight inner edge
                                ctx.stroke(shapePath, with: .color(Color.white.opacity(alpha * 0.65)), lineWidth: 0.9)

                                // Tiny 4-point Gemini sparkle twinkling at the top-right corner of the locked target
                                let starPt = CGPoint(x: rect.maxX - 1, y: rect.minY + 1)
                                let starR = CGFloat(4.5 * sin(min(localT * 1.4, 1.0) * .pi))
                                if starR > 0.6 {
                                    let star = AppleIntelligencePalette.fourPointStarPath(
                                        center: starPt,
                                        radius: starR,
                                        rotation: localT * 1.4
                                    )
                                    ctx.fill(star, with: .color(Color.white.opacity(alpha * 0.95)))
                                }
                            }
                        }
                        .blendMode(.plusLighter)
                    }
                }
            }
        }
        .onAppear { startPulse() }
        .onChange(of: triggerToken) { _, _ in startPulse() }
        .onDisappear { stopTask?.cancel() }
    }

    private func startPulse() {
        stopTask?.cancel()
        guard !reduceMotion else {
            isPlaying = false
            return
        }
        startDate = Date()
        isPlaying = true
        stopTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int((duration + 0.06) * 1000)))
            guard !Task.isCancelled else { return }
            isPlaying = false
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
        scheduleAnalysis(on: host, coordinator: context.coordinator)
        return host
    }

    func updateNSView(_ nsView: LiveTextHostNSView, context: Context) {
        context.coordinator.itemID = itemID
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
        LiveTextSelectionBridge.shared.clear(for: coordinator.itemID)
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
