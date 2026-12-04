import AppKit
import HoldVCore
import SwiftUI

/// Borderless, hazy frosted-glass universal preview card supporting images, PDFs, videos,
/// audio (with inline audition), Office/iWork/Design docs (Quick Look), code/text files,
/// folders, multi-file batches, colors, links, SVG, Data-URI images, and pretty JSON.
struct QuickPeekView: View {
    let appState: AppState
    let item: ClipboardItem
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                previewContent
                    .id(item.id)
                    .transition(.opacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(.easeOut(duration: 0.14), value: item.id)

            footerMetadata
        }
        .padding(14)
        .frame(width: 340, height: 264)
        .background {
            RadialGradient(
                colors: colorScheme == .dark
                    ? [Color.white.opacity(0.03), Color.clear]
                    : [Color.white.opacity(0.18), Color.clear],
                center: .center,
                startRadius: 10,
                endRadius: 170
            )
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Content Switch

    @ViewBuilder
    private var previewContent: some View {
        if let dataURI = item.decodedDataURIImageData, let img = NSImage(data: dataURI) {
            imagePreviewStage(img)
        } else if item.isInlineSVG,
                  let svgData = item.plainText.data(using: .utf8),
                  let img = NSImage(data: svgData) {
            imagePreviewStage(img, showCheckerboard: true)
        } else {
            switch item.kind {
            case .color:
                colorPreview
            case .image:
                AsyncBlobPreviewStage(
                    fullKey: item.imageBlobKey,
                    thumbKey: item.thumbnailBlobKey,
                    blobs: appState.repository.blobs
                )
            case .file:
                filePreview
            case .richText:
                if let rtfKey = item.rtfBlobKey,
                   let rtfData = appState.repository.blobs.loadData(forKey: rtfKey),
                   let attributed = NSAttributedString(rtf: rtfData, documentAttributes: nil) {
                    RichTextPreviewView(attributedString: attributed)
                } else {
                    scrollableText(item.plainText)
                }
            case .code:
                codePreview(item.prettyFormattedJSON ?? item.plainText)
            case .link:
                linkPreview
            case .text:
                if let prettyJSON = item.prettyFormattedJSON {
                    codePreview(prettyJSON)
                } else {
                    scrollableText(item.plainText)
                }
            }
        }
    }

    // MARK: - Rich File Preview (Single & Multi)

    @ViewBuilder
    private var filePreview: some View {
        if let singlePath = item.singleExistingFilePath {
            SingleFileRichPeekView(path: singlePath)
        } else {
            MultiFilePeekView(paths: item.filePaths)
        }
    }

    // MARK: - Color / Link / Code / Text / Image Stages

    @ViewBuilder
    private var colorPreview: some View {
        if let c = item.colorDescriptor {
            let swiftColor = Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: c.alpha)
            let fg: Color = c.isLightColor ? Color.black.opacity(0.84) : Color.white.opacity(0.95)
            VStack(spacing: 8) {
                ZStack {
                    CheckerboardBackdrop(tileSize: 8)
                    swiftColor
                    Text(c.hexString)
                        .font(.system(size: 20, weight: .semibold, design: .monospaced))
                        .foregroundStyle(fg)
                }
                .frame(height: 98)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(spacing: 4) {
                    colorMiniButton("HEX", c.hexString)
                    colorMiniButton("RGB", c.rgbString)
                    colorMiniButton("HSL", c.hslString)
                }
            }
        } else {
            scrollableText(item.plainText)
        }
    }

    private var linkPreview: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let url = item.parsedURL {
                HStack(spacing: 8) {
                    Image(systemName: "globe")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(url.host ?? "网页链接")
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                        Text("按 ⌘O 可直接在浏览器打开")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary.opacity(0.75))
                    }
                    Spacer()
                }
            }
            ScrollView {
                Text(item.plainText)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineSpacing(3.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func codePreview(_ text: String) -> some View {
        ScrollView([.vertical, .horizontal]) {
            Text(text)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.92))
                .lineSpacing(3.5)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func imagePreviewStage(_ image: NSImage?, showCheckerboard: Bool = false) -> some View {
        ZStack {
            if showCheckerboard {
                CheckerboardBackdrop(tileSize: 8)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            if let image {
                Image(nsImage: image)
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
    }

    private func scrollableText(_ text: String) -> some View {
        ScrollView {
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(.primary.opacity(0.92))
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func colorMiniButton(_ label: String, _ value: String) -> some View {
        Button {
            appState.pasteCustomText(value, label: label)
        } label: {
            HStack {
                Text(label)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary.opacity(0.75))
                    .frame(width: 28, alignment: .leading)
                Text(value)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.9))
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.04),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
        }
        .buttonStyle(TactileChipButtonStyle())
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
            } else {
                Text(item.conciseStatText)
            }
        }
        .font(.system(size: 10.5, weight: .regular).monospacedDigit())
        .foregroundStyle(.secondary.opacity(0.75))
    }
}

// MARK: - Universal Single-File Rich Peek

private struct SingleFileRichPeekView: View {
    let path: String
    @State private var preview: RichFilePreview?
    @State private var audioPlayer = MiniAudioPlayer.shared

    var body: some View {
        ZStack {
            if let preview = preview ?? FilePreviewService.shared.cachedRichPreview(forPath: path) {
                renderedContent(for: preview)
                    .transition(.opacity)
            } else {
                loadingPlaceholder
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: preview != nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: path) {
            if let cached = FilePreviewService.shared.cachedRichPreview(forPath: path) {
                preview = cached
                return
            }
            preview = await FilePreviewService.shared.loadRichPreview(forPath: path)
        }
    }

    @ViewBuilder
    private func renderedContent(for info: RichFilePreview) -> some View {
        switch info.category {
        case .image:
            ZStack(alignment: .bottomTrailing) {
                if let img = info.thumbnail {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    genericFileCard(info: info)
                }

                if let w = info.pixelWidth, let h = info.pixelHeight {
                    floatingBadge("\(w) × \(h)")
                }
            }

        case .pdf:
            ZStack(alignment: .bottomTrailing) {
                if let img = info.thumbnail {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    genericFileCard(info: info)
                }

                if let pages = info.pageCount {
                    floatingBadge("PDF · 共 \(pages) 页")
                }
            }

        case .video:
            ZStack {
                if let img = info.thumbnail {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    genericFileCard(info: info)
                }

                Image(systemName: "play.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(12)
                    .background(Color.black.opacity(0.38), in: Circle())
            }
            .overlay(alignment: .bottomTrailing) {
                let parts: [String] = [
                    info.durationSeconds.map(FilePreviewService.formatDuration),
                    (info.pixelWidth != nil && info.pixelHeight != nil)
                        ? "\(info.pixelWidth!)×\(info.pixelHeight!)"
                        : nil
                ].compactMap { $0 }
                if !parts.isEmpty {
                    floatingBadge(parts.joined(separator: " · "))
                }
            }

        case .audio:
            audioCard(info: info)

        case .textCode:
            if let text = info.textSnippet, !text.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(nsImage: AssetCache.shared.fileIcon(forPath: info.path))
                            .resizable()
                            .frame(width: 16, height: 16)
                        Text(URL(fileURLWithPath: info.path).lastPathComponent)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                        Spacer()
                        if info.fileSize > 0 {
                            Text(ByteCountFormatter.string(fromByteCount: info.fileSize, countStyle: .file))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.secondary.opacity(0.75))
                        }
                    }

                    ScrollView([.vertical, .horizontal]) {
                        Text(text)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.primary.opacity(0.90))
                            .lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                genericFileCard(info: info)
            }

        case .folder:
            folderCard(info: info)

        case .document, .archive, .generic:
            if let img = info.thumbnail {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    let ext = URL(fileURLWithPath: info.path).pathExtension.uppercased()
                    let size = info.fileSize > 0
                        ? ByteCountFormatter.string(fromByteCount: info.fileSize, countStyle: .file)
                        : ""
                    let badge = [ext.isEmpty ? nil : ext, size.isEmpty ? nil : size]
                        .compactMap { $0 }
                        .joined(separator: " · ")
                    if !badge.isEmpty {
                        floatingBadge(badge)
                    }
                }
            } else if let text = info.textSnippet, !text.isEmpty {
                ScrollView {
                    Text(text)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.90))
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                genericFileCard(info: info)
            }
        }
    }

    private func audioCard(info: RichFilePreview) -> some View {
        let playing = audioPlayer.isPlaying(path: info.path)
        let title = info.audioTitle ?? URL(fileURLWithPath: info.path).deletingPathExtension().lastPathComponent
        let subtitle: String = {
            var parts: [String] = []
            if let artist = info.audioArtist, !artist.isEmpty { parts.append(artist) }
            if let dur = info.durationSeconds { parts.append(FilePreviewService.formatDuration(dur)) }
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
                    .frame(width: 78, height: 78)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                ZStack {
                    Circle()
                        .fill(Color.primary.opacity(0.07))
                        .frame(width: 64, height: 64)
                    Image(systemName: "waveform")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.8))
                        .symbolEffect(.variableColor.iterative.dimInactiveLayers, isActive: playing)
                }
            }

            VStack(spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.8))
                        .lineLimit(1)
                }
            }

            Button {
                audioPlayer.toggle(path: info.path)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 10.5))
                    Text(playing ? "暂停试听" : "轻声试听")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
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
                        .font(.system(size: 13, weight: .medium))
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
                .frame(width: 56, height: 56)

            VStack(spacing: 3) {
                Text(url.lastPathComponent)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)

                let meta = [ext.isEmpty ? nil : ext, sizeText]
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

    private func floatingBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.95))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.45), in: Capsule())
            .padding(6)
    }

    private var loadingPlaceholder: some View {
        VStack(spacing: 8) {
            Image(nsImage: AssetCache.shared.fileIcon(forPath: path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 44, height: 44)
            Text(URL(fileURLWithPath: path).lastPathComponent)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Multi-File Batch Peek

private struct MultiFilePeekView: View {
    let paths: [String]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(paths, id: \.self) { path in
                    let url = URL(fileURLWithPath: path)
                    let exists = FileManager.default.fileExists(atPath: path)
                    let isImg = exists && ClipboardItem.imageFileExtensions.contains(url.pathExtension.lowercased())

                    HStack(spacing: 8) {
                        if isImg, let thumb = AssetCache.shared.imageFileThumbnail(forPath: path, maxPixels: 96) {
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
                }
            }
        }
    }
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
    let fullKey: String?
    let thumbKey: String?
    let blobs: BlobStorage
    @State private var fullImage: NSImage?

    var body: some View {
        let resolved = fullImage
            ?? AssetCache.shared.cachedBlobImage(forKey: fullKey, maxPixels: 900)
            ?? AssetCache.shared.cachedBlobImage(forKey: thumbKey, maxPixels: 160)

        ZStack {
            if let resolved {
                Image(nsImage: resolved)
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
            if let cached = AssetCache.shared.cachedBlobImage(forKey: fullKey, maxPixels: 900) {
                fullImage = cached
                return
            }
            fullImage = await AssetCache.shared.loadBlobImageAsync(
                forKey: fullKey ?? thumbKey,
                blobs: blobs,
                maxPixels: 900
            )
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
