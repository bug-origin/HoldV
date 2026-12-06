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
    @State private var liveTextSelection = LiveTextSelectionBridge.shared

    private var canGenerateQRCode: Bool {
        (item.kind == .link || item.kind == .text || item.kind == .code || item.kind == .color)
            && !item.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && item.plainText.utf8.count <= 1200
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                if showingQRCode && canGenerateQRCode {
                    qrCodePreviewStage
                        .id("qr-\(item.id.uuidString)")
                        .transition(.opacity)
                } else {
                    previewContent
                        .id(item.id)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(.easeOut(duration: 0.13), value: item.id)
            .animation(.easeOut(duration: 0.14), value: showingQRCode)

            if !showingQRCode && shouldShowContentInsightStrip {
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
            Text("手机扫码直接获取")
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
                itemID: item.id,
                fullKey: item.imageBlobKey,
                thumbKey: item.thumbnailBlobKey,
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
            SingleFileRichPeekView(itemID: item.id, path: path, isDark: colorScheme == .dark)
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
            VStack(spacing: 10) {
                ZStack {
                    CheckerboardBackdrop(tileSize: 8)
                    swiftColor
                    Text(c.hexString)
                        .font(.system(size: 22, weight: .semibold, design: .monospaced))
                        .foregroundStyle(fg)
                }
                .frame(height: 126)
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

    private var linkPreview: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let url = item.parsedURL {
                let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let queryItems = components?.queryItems ?? []

                HStack(spacing: 9) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 32, height: 32)
                        Image(systemName: url.scheme?.lowercased() == "https" ? "lock.fill" : "globe")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(url.host ?? "网页链接")
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                        Text(url.path.isEmpty || url.path == "/" ? "按 ⌘O 可直接在浏览器打开" : url.path)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary.opacity(0.8))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    if let cleaned = TextTransformer.cleanTrackingURL(url) {
                        Button {
                            appState.pasteCustomText(cleaned.absoluteString, label: "净化链接")
                        } label: {
                            Text("去追踪参数")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(TactileChipButtonStyle())
                        .help("移除 utm/spm 等追踪参数并粘贴")
                    } else {
                        semanticPill(url.scheme?.uppercased() ?? "URL", tint: .accentColor)
                    }
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(item.plainText)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.primary.opacity(0.88))
                            .lineSpacing(3.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(9)
                            .background(
                                Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.035),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )

                        if !queryItems.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("查询参数（\(queryItems.count)）")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary.opacity(0.75))
                                ForEach(Array(queryItems.prefix(12).enumerated()), id: \.offset) { _, q in
                                    HStack(alignment: .top, spacing: 6) {
                                        Text(q.name)
                                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                            .foregroundStyle(Color.accentColor)
                                        Text(q.value ?? "")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(.primary.opacity(0.84))
                                            .lineLimit(2)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(
                                        Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.03),
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    )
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
            if item.kind == .image { return "复制图中文字" }
            if let path = item.filePaths.first {
                let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
                if ["mp4", "mov", "m4v", "mkv", "avi", "webm"].contains(ext) {
                    return "复制画面文字"
                }
                if ClipboardItem.imageFileExtensions.contains(ext) {
                    return "复制图中文字"
                }
            }
            return "复制提取文字"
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
                        appState.pasteCustomText(qrPayload, label: "二维码内容")
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "qrcode")
                            .font(.system(size: 9.5, weight: .medium))
                        Text(qrURL != nil ? "打开二维码" : "复制二维码")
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
                    appState.pasteCustomText(liveSelected, label: "选中文字")
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "text.cursor")
                            .font(.system(size: 10, weight: .semibold))
                        Text("复制选中文字")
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
                    appState.pasteCustomText(ocrText, label: "识别文字")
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
        HStack(spacing: 6) {
            if let appIcon = AssetCache.shared.appIcon(forBundleID: item.sourceAppBundleID) {
                Image(nsImage: appIcon)
                    .resizable()
                    .frame(width: 13, height: 13)
            }
            Text(item.sourceAppName ?? "剪贴板")
                .lineLimit(1)
            Text("·")
                .opacity(0.5)
            Text(RelativeTimeFormatter.shortString(for: item.updatedAt))
            Spacer()
            if item.kind == .richText || item.kind == .file {
                Text(item.kind == .file ? "⇧↩ 路径 · ⌘O 访达" : "⇧↩ 纯文本")
                    .foregroundStyle(.secondary.opacity(0.78))
            } else if item.kind == .link {
                Text("⌘O 浏览器打开")
                    .foregroundStyle(.secondary.opacity(0.78))
            } else {
                Text(item.conciseStatText)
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
                .help(showingQRCode ? "返回内容预览" : "生成二维码（手机扫码带走）")
            }

            if appState.canRepeatPaste(item) {
                Button {
                    appState.openRepeatStrip(for: item)
                } label: {
                    Image(systemName: "repeat")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(appState.isRepeatStripVisible || appState.pendingRepeatCount > 1 ? Color.accentColor : Color.secondary.opacity(0.72))
                        .frame(width: 20, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("连续粘贴多次（⌘+/⌘- 也可直接调节）")
            }
        }
        .font(.system(size: 10.5, weight: .regular).monospacedDigit())
        .foregroundStyle(.secondary.opacity(0.75))
    }
}

// MARK: - Async Semantic Text / Code / Markdown / CSV / JWT / Timestamp Peek

private struct AnalyzedTextPeekView: View {
    let appState: AppState
    let item: ClipboardItem
    let isDark: Bool
    @State private var analyzed: AnalyzedTextPreview?
    @State private var revealSensitive = false

    private var sensitiveDetection: SensitiveContentDetector.Detection? {
        guard appState.preferences.maskSensitiveTokens else { return nil }
        return SensitiveContentDetector.detect(in: item.plainText)
    }

    var body: some View {
        let resolved = analyzed ?? TextPreviewCache.shared.cachedPreview(for: item, isDark: isDark)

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
        .onChange(of: item.id) { _, _ in
            revealSensitive = false
        }
        .task(id: "\(item.id.uuidString)-\(isDark)") {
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
                semanticPill("\(detection.label) · 已脱敏", tint: .orange)
                Spacer()
                Button {
                    revealSensitive = true
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "eye")
                            .font(.system(size: 10))
                        Text("显示原文")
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

            Text("粘贴时将自动还原为完整原文")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary.opacity(0.75))

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func content(for info: AnalyzedTextPreview) -> some View {
        if let img = info.inlineImage {
            ZStack {
                if info.isSVGImage {
                    CheckerboardBackdrop(tileSize: 8)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottomTrailing) {
                floatingPillBadge(info.isSVGImage ? "SVG 矢量图" : "Data-URI 图片")
            }
        } else if let rtf = info.rtfAttributed {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    semanticPill("富文本", tint: .purple)
                    Spacer()
                    Text("\(item.plainText.count) 字")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.75))
                }
                RichTextPreviewView(attributedString: rtf)
            }
        } else {
            switch info.insight {
            case .jwt(let jwt):
                jwtCard(jwt, payloadHighlighted: info.highlightedCode)

            case .timestamp(let ts):
                timestampCard(ts)

            case .csvTable(let table):
                csvTableCard(table)

            case .markdown:
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        semanticPill("Markdown", tint: .indigo)
                        Spacer()
                        Text("\(info.lineCount) 行 · \(item.plainText.count) 字")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary.opacity(0.75))
                    }
                    ScrollView {
                        if let rendered = info.renderedMarkdown {
                            Text(rendered)
                                .lineSpacing(4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text(item.plainText.prefix(4096))
                                .font(.system(size: 12))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }

            case .keyValue(let pairs, let formatName):
                keyValueCard(pairs: pairs, title: formatName)

            case .json(_, let summary):
                highlightedCodeCard(
                    badge: "JSON",
                    meta: summary,
                    tint: .blue,
                    attributed: info.highlightedCode,
                    fallbackText: item.plainText,
                    truncated: info.truncatedCharCount
                )

            case .code(let lang):
                highlightedCodeCard(
                    badge: lang.displayName,
                    meta: "\(info.lineCount) 行",
                    tint: languageTint(lang),
                    attributed: info.highlightedCode,
                    fallbackText: item.plainText,
                    truncated: info.truncatedCharCount
                )

            case .logTrace(let errs, let warns, let lines):
                let meta = [
                    errs > 0 ? "\(errs) 错误" : nil,
                    warns > 0 ? "\(warns) 警告" : nil,
                    "\(lines) 行"
                ].compactMap { $0 }.joined(separator: " · ")
                highlightedCodeCard(
                    badge: "日志",
                    meta: meta,
                    tint: errs > 0 ? .red : .orange,
                    attributed: info.highlightedCode,
                    fallbackText: item.plainText,
                    truncated: info.truncatedCharCount
                )

            case .email(let addr):
                singleTokenCard(
                    badge: "电子邮箱",
                    symbol: "envelope.fill",
                    tint: .blue,
                    value: addr,
                    actionLabel: "写邮件"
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
                    actionLabel: "复制小写"
                ) {
                    appState.pasteCustomText(uuid.lowercased(), label: "UUID")
                }

            case .ipAddress(let ip):
                singleTokenCard(
                    badge: "IP 地址",
                    symbol: "network",
                    tint: .teal,
                    value: ip,
                    actionLabel: nil,
                    action: nil
                )

            case .phone(let phone):
                singleTokenCard(
                    badge: "电话号码",
                    symbol: "phone.fill",
                    tint: .green,
                    value: phone,
                    actionLabel: "复制纯数字"
                ) {
                    let digits = phone.filter(\.isNumber)
                    appState.pasteCustomText(digits, label: "号码")
                }

            case .plain:
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        semanticPill("文本", tint: .secondary)
                        Spacer()
                        Text(info.lineCount > 1 ? "\(item.plainText.count) 字 · \(info.lineCount) 行" : "\(item.plainText.count) 字")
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

    private func highlightedCodeCard(
        badge: String,
        meta: String,
        tint: Color,
        attributed: AttributedString?,
        fallbackText: String,
        truncated: Int
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                semanticPill(badge, tint: tint)
                Spacer()
                Text(meta)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary.opacity(0.78))
            }

            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 6) {
                    if let attributed {
                        Text(attributed)
                            .font(.system(size: 11.5, design: .monospaced))
                            .lineSpacing(3.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(fallbackText.prefix(4096))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.primary.opacity(0.9))
                            .lineSpacing(3.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if truncated > 0 {
                        Text("… 还有 \(truncated) 字符（粘贴时保持完整内容）")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary.opacity(0.68))
                    }
                }
                .padding(9)
            }
            .background(
                Color.primary.opacity(isDark ? 0.065 : 0.035),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
        }
    }

    private func jwtCard(_ jwt: JWTPreview, payloadHighlighted: AttributedString?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                semanticPill("JWT Token", tint: .orange)
                if let expiry = jwt.expiryLabel {
                    semanticPill(expiry, tint: (jwt.isExpired == true) ? .red : .green)
                }
                Spacer()
            }

            if let subject = jwt.subject, !subject.isEmpty {
                HStack(spacing: 5) {
                    Text("主体")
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
                    if let payloadHighlighted {
                        Text(payloadHighlighted)
                    } else {
                        Text(jwt.payloadJSON)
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
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                semanticPill("Unix 时间戳", tint: .blue)
                semanticPill(ts.precisionLabel, tint: .secondary)
                Spacer()
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 4) {
                Text("本地时间")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Text(ts.localFormatted)
                    .font(.system(size: 20, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)
            }

            VStack(spacing: 5) {
                timestampCopyRow(label: "本地", value: ts.localFormatted)
                timestampCopyRow(label: "ISO", value: ts.iso8601UTC)
            }

            Spacer(minLength: 0)
        }
    }

    private func timestampCopyRow(label: String, value: String) -> some View {
        Button {
            appState.pasteCustomText(value, label: label)
        } label: {
            HStack {
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, alignment: .leading)
                Text(value)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.9))
                Spacer()
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary.opacity(0.6))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .background(
                Color.primary.opacity(isDark ? 0.07 : 0.04),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
        }
        .buttonStyle(TactileChipButtonStyle())
    }

    private func csvTableCard(_ table: CSVTablePreview) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                semanticPill(table.delimiterName, tint: .green)
                Spacer()
                Text("\(table.headers.count) 列 · \(table.totalRowCount) 行")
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
                                Text(cell)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.primary.opacity(0.84))
                                    .lineLimit(1)
                                    .frame(width: 92, alignment: .leading)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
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
                Text("\(pairs.count) 项")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary.opacity(0.75))
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                        HStack(alignment: .top, spacing: 8) {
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
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(
                            Color.primary.opacity(isDark ? 0.06 : 0.035),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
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
    let itemID: UUID
    let path: String
    let isDark: Bool

    @State private var preview: RichFilePreview?
    @State private var isLiveViewSettled: Bool = false
    @State private var highlightedFileCode: AttributedString?
    @State private var renderedFileMarkdown: AttributedString?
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
        .task(id: path) {
            isLiveViewSettled = false
            highlightedFileCode = nil
            renderedFileMarkdown = nil

            let loaded: RichFilePreview
            if let cached = FilePreviewService.shared.cachedRichPreview(forPath: path) {
                loaded = cached
            } else {
                loaded = await FilePreviewService.shared.loadRichPreview(forPath: path)
            }
            guard !Task.isCancelled else { return }
            preview = loaded

            // Syntax highlight / Markdown render for text & code files off the main thread
            if loaded.category == .textCode, let snippet = loaded.textSnippet {
                if case .markdown = loaded.fileTextInsight {
                    renderedFileMarkdown = CodeSyntaxHighlighter.renderMarkdownPreview(snippet, isDark: isDark)
                } else if case .json(let pretty, _) = loaded.fileTextInsight {
                    highlightedFileCode = await TextPreviewCache.shared.loadHighlightedFileSnippet(
                        path: path,
                        snippet: pretty,
                        language: .json,
                        isDark: isDark
                    )
                } else {
                    let lang = loaded.fileCodeLanguage ?? {
                        if case .code(let detected) = loaded.fileTextInsight { return detected }
                        return .generic
                    }()
                    highlightedFileCode = await TextPreviewCache.shared.loadHighlightedFileSnippet(
                        path: path,
                        snippet: snippet,
                        language: lang,
                        isDark: isDark
                    )
                }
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

    // MARK: - Live Inline Video Stage (AVPlayerLayer + Controls + Scrub)

    private func videoPlayerStage(info: RichFilePreview) -> some View {
        let isThisVideoActive = videoController.activePath == info.path && videoController.isReady
        let totalDur = videoController.duration > 0 ? videoController.duration : (info.durationSeconds ?? 0)

        return ZStack {
            // Instant cached poster frame (0ms flash-free display)
            if let img = info.thumbnail {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.black.opacity(0.25))
            }

            // Live GPU-composited AVPlayerLayer fades in smoothly once settled & ready
            if isThisVideoActive, let player = videoController.player {
                InlineVideoLayerView(player: player)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .transition(.opacity)
            }

            // Center tap to play/pause when playable
            if info.isPlayableVideo {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if isThisVideoActive {
                            videoController.togglePlayPause()
                        } else {
                            videoController.activate(path: info.path)
                        }
                    }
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
        .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if let w = info.pixelWidth, let h = info.pixelHeight {
                floatingPillBadge("\(w)×\(h)")
            }
        }
        .overlay(alignment: .bottom) {
            if info.isPlayableVideo {
                HStack(spacing: 8) {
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
                            .frame(width: 22, height: 22)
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

                    Button {
                        if isThisVideoActive {
                            videoController.toggleMute()
                        }
                    } label: {
                        Image(systemName: videoController.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(videoController.isMuted ? 0.78 : 1.0))
                            .frame(width: 22, height: 22)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(videoController.isMuted ? "开启声音" : "静音")
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(.ultraThinMaterial, in: Capsule())
                .environment(\.colorScheme, .dark)
                .padding(7)
            } else {
                let parts = [
                    info.durationSeconds.map(FilePreviewService.formatDuration),
                    "⌘O 系统播放"
                ].compactMap { $0 }.joined(separator: " · ")
                floatingPillBadge(parts)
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
                floatingPillBadge("PDF · 共 \(pages) 页")
            }
        }
        .animation(.easeOut(duration: 0.16), value: isLiveViewSettled)
    }

    // MARK: - Image & Animated GIF Stage

    private func imageFileStage(info: RichFilePreview) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if info.isAnimatedImage && isLiveViewSettled {
                AnimatedImageNSView(path: info.path)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let img = info.thumbnail {
                LiveTextImageView(
                    itemID: itemID,
                    cacheKey: "file-\(info.path)",
                    image: img
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                genericFileCard(info: info)
            }

            let dims = (info.pixelWidth != nil && info.pixelHeight != nil)
                ? "\(info.pixelWidth!) × \(info.pixelHeight!)"
                : nil
            let badge = [info.isAnimatedImage ? "动图" : nil, dims].compactMap { $0 }.joined(separator: " · ")
            if !badge.isEmpty {
                floatingPillBadge(badge)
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
                    semanticPill(info.detailedBadge, tint: .blue)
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
                                        Text(cIdx < row.count ? row[cIdx] : "")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .lineLimit(1)
                                            .frame(width: 92, alignment: .leading)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 4)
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
                } else if case .markdown = info.fileTextInsight, let renderedFileMarkdown {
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
                    ScrollView([.vertical, .horizontal]) {
                        Group {
                            if let highlightedFileCode {
                                Text(highlightedFileCode)
                            } else {
                                Text(snippet)
                                    .foregroundStyle(.primary.opacity(0.90))
                            }
                        }
                        .font(.system(size: 11, design: .monospaced))
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }
                    .background(
                        Color.primary.opacity(isDark ? 0.06 : 0.035),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )
                }
            }
        } else {
            genericFileCard(info: info)
        }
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
                    Text(playing ? "暂停试听" : "轻声试听")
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
                    Text("文件夹 · 共 \(info.folderTotalCount) 个项目")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.8))
                }
                Spacer()
            }

            if info.folderEntries.isEmpty {
                Text("空文件夹")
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
                            Text("还有 \(info.folderTotalCount - info.folderEntries.count) 个项目…")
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
                        "共 \(info.archiveTotalCount) 项",
                        compressedStr.isEmpty ? nil : compressedStr,
                        uncompressedStr.isEmpty ? nil : "解压 \(uncompressedStr)"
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
                        Text("还有 \(info.archiveTotalCount - info.archiveEntries.count) 个文件…")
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

                let meta = [info.exists ? nil : "文件已移动或删除", ext.isEmpty ? nil : ext, sizeText]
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

/// Zero-overhead GPU-composited AVPlayerLayer bridge for smooth inline video playback.
private final class PlayerLayerHostView: NSView {
    let playerLayer = AVPlayerLayer()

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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

private struct InlineVideoLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerHostView {
        let view = PlayerLayerHostView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ nsView: PlayerLayerHostView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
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

/// Animated GIF / WebP NSImageView bridge.
private struct AnimatedImageNSView: NSViewRepresentable {
    let path: String

    func makeNSView(context: Context) -> NSImageView {
        let iv = NSImageView()
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.animates = true
        iv.canDrawSubviewsIntoLayer = true
        iv.image = NSImage(contentsOfFile: path)
        return iv
    }

    func updateNSView(_ nsView: NSImageView, context: Context) {
        nsView.animates = true
    }

    static func dismantleNSView(_ nsView: NSImageView, coordinator: ()) {
        nsView.animates = false
        nsView.image = nil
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
                semanticPill("多文件 · \(paths.count) 项", tint: .blue)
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
                        Text("已移动")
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
    private static let timeOnlyFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "M月d日 HH:mm"
        return df
    }()

    static func shortString(for date: Date, now: Date = Date()) -> String {
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 15 { return "刚刚" }
        if elapsed < 60 { return "\(Int(elapsed))秒前" }
        if elapsed < 3600 { return "\(Int(elapsed / 60))分钟前" }
        if elapsed < 86_400 { return "\(Int(elapsed / 3600))小时前" }
        let cal = Calendar.current
        if cal.isDateInYesterday(date) {
            return "昨天 \(timeOnlyFormatter.string(from: date))"
        }
        return dateTimeFormatter.string(from: date)
    }
}

private struct AsyncBlobPreviewStage: View {
    let itemID: UUID
    let fullKey: String?
    let thumbKey: String?
    let blobs: BlobStorage
    @State private var fullImage: NSImage?

    var body: some View {
        let highRes = fullImage ?? AssetCache.shared.cachedBlobImage(forKey: fullKey, maxPixels: 960)
        let thumbFallback = AssetCache.shared.cachedBlobImage(forKey: thumbKey, maxPixels: 160)

        ZStack {
            if let highRes {
                LiveTextImageView(
                    itemID: itemID,
                    cacheKey: "blob-hi-\(fullKey ?? thumbKey ?? itemID.uuidString)",
                    image: highRes
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
