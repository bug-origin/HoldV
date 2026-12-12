import AppKit
import HoldVCore
import SwiftUI

/// Refined native macOS multi-format Archive Inspector & 1-Click Extractor for Quick Peek.
/// Supports ZIP / TAR / TAR.GZ / TGZ / TAR.BZ2 / TAR.XZ / 7Z / RAR / GZ / BZ2 / XZ / ZST / AAR / DMG,
/// with collapsible directory trees, semantic file-type icons, safe sibling extraction, and Finder reveal.
struct ArchiveTreePreviewView: View {
    let appState: AppState
    let info: RichFilePreview
    let isDark: Bool

    @State private var collapsedPaths: Set<String> = []
    @State private var hoveredRowID: String? = nil
    @State private var completionSweepToken: Int = 0
    @State private var lastCompletedURL: URL? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var extractDedupeKey: String {
        AppState.archiveExtractDedupeKey(filePath: info.path)
    }

    private var activeTask: BackgroundTaskSnapshot? {
        let _ = appState.backgroundTasks.revision
        return appState.backgroundTasks.latestTask(forDedupeKey: extractDedupeKey)
    }

    private var isExtracting: Bool {
        activeTask?.phase.isRunning == true
    }

    private var extractProgress: Double? {
        activeTask?.phase.progressValue
    }

    private var extractStatusText: String? {
        guard let task = activeTask, task.phase.isRunning else { return nil }
        return task.phase.statusLine
    }

    private var extractedURL: URL? {
        let _ = appState.backgroundTasks.revision
        if let path = activeTask?.phase.revealPath {
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return appState.backgroundTasks.extractedDestination(forSourcePath: info.path)
    }

    private var extractionNotice: String? {
        guard let task = activeTask, case .failed(let reason, _) = task.phase else { return nil }
        return reason
    }

    private var hasFallbackOpen: Bool {
        activeTask?.phase.fallbackOpenPath != nil
    }

    private var archiveFormat: ArchiveFormatKind? {
        ArchiveFormatKind.detect(path: info.path)
    }

    private var formatBadge: String {
        let badge = ArchiveFormatKind.shortFormatBadge(forPath: info.path)
        return badge.isEmpty ? "ARCHIVE" : badge
    }

    private var summary: ArchiveTreeSummary {
        let raw = info.archiveEntries.map {
            RawArchiveItem(
                path: $0.name,
                isDirectory: $0.isDirectory,
                uncompressedSize: $0.uncompressedSize,
                compressedSize: $0.compressedSize
            )
        }
        return ArchiveTreeBuilder.build(from: raw)
    }

    var body: some View {
        let tree = summary
        let visibleRows = filteredRows(from: tree.rows)
        let archiveName = URL(fileURLWithPath: info.path).lastPathComponent
        let compressedStr = info.fileSize > 0
            ? ByteCountFormatter.string(fromByteCount: info.fileSize, countStyle: .file)
            : nil
        let uncompressedBytes = max(info.archiveTotalUncompressedBytes, tree.totalUncompressedBytes)
        let uncompressedStr = uncompressedBytes > 0
            ? ByteCountFormatter.string(fromByteCount: Int64(min(uncompressedBytes, UInt64(Int64.max))), countStyle: .file)
            : nil
        let isDiskImage = (archiveFormat == .diskImage)

        VStack(alignment: .leading, spacing: 7) {
            // 1. Single Fixed Top Bar — Archive Info + Extract / Reveal Action + Icon Tree Copy (ZERO Layout Jump!)
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(formatAccentColor.opacity(isDark ? 0.16 : 0.10))
                        .frame(width: 28, height: 28)
                    Image(nsImage: AssetCache.shared.fileIcon(forPath: info.path))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 20, height: 20)
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(archiveName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Text(formatBadge)
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(formatAccentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(formatAccentColor.opacity(isDark ? 0.16 : 0.10), in: Capsule())
                            .fixedSize()
                    }

                    HStack(spacing: 5) {
                        if !tree.rows.isEmpty {
                            Text(L10n.pick(
                                zh: "\(tree.fileCount) 文件\(tree.folderCount > 0 ? " · \(tree.folderCount) 目录" : "")",
                                en: "\(tree.fileCount) files\(tree.folderCount > 0 ? " · \(tree.folderCount) dirs" : "")"
                            ))
                        } else if isDiskImage {
                            Text(L10n.pick(zh: "磁盘镜像", en: "Disk Image"))
                        } else {
                            Text(info.detailedBadge)
                        }

                        if let compressedStr, let uncompressedStr, uncompressedBytes > 0 {
                            Text("· \(compressedStr) → \(uncompressedStr)")
                        } else if let compressedStr {
                            Text("· \(compressedStr)")
                        }

                        if let savedPct = tree.compressionSavingsPercent {
                            Text(L10n.pick(zh: "· 省 \(savedPct)%", en: "· -\(savedPct)%"))
                                .foregroundStyle(HoldVTheme.emerald)
                        }
                    }
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary.opacity(0.82))
                    .lineLimit(1)
                }

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    extractActionButton(isDiskImage: isDiskImage)

                    if let dest = extractedURL {
                        Button {
                            appState.copyCustomTextOnly(
                                dest.path,
                                label: L10n.pick(zh: "解压路径", en: "Extracted Path")
                            )
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Circle())
                        }
                        .buttonStyle(HoldVTactileButtonStyle())
                        .help(L10n.pick(zh: "复制解压目录路径", en: "Copy extracted path"))
                    } else if !tree.rows.isEmpty {
                        Button {
                            appState.copyCustomTextOnly(
                                tree.formattedASCIITree(),
                                label: L10n.pick(zh: "目录树", en: "Archive Tree")
                            )
                        } label: {
                            Image(systemName: "list.bullet.indent")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Circle())
                        }
                        .buttonStyle(HoldVTactileButtonStyle())
                        .help(L10n.pick(zh: "复制压缩包目录结构树", en: "Copy formatted directory tree"))
                    }
                }
            }
            .frame(height: 32)

            // 2. Pure Inset Tree Container (0px layout shift during extraction!)
            if !visibleRows.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(visibleRows.enumerated()), id: \.element.id) { idx, row in
                            treeRowView(row: row, isAlternate: idx.isMultiple(of: 2) == false)
                        }

                        if info.archiveTotalCount > info.archiveEntries.count {
                            let more = info.archiveTotalCount - info.archiveEntries.count
                            HStack(spacing: 5) {
                                Image(systemName: "ellipsis.circle")
                                    .font(.system(size: 10))
                                Text(L10n.pick(
                                    zh: "另有 \(more) 个未展开项目",
                                    en: "\(more) more entries not shown"
                                ))
                                .font(.system(size: 10, weight: .medium))
                            }
                            .foregroundStyle(.secondary.opacity(0.7))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .background(
                    Color.primary.opacity(isDark ? 0.055 : 0.03),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay(alignment: .top) {
                    if isExtracting {
                        LuminousProgressBar(
                            progress: extractProgress,
                            tint: HoldVTheme.emerald,
                            secondaryTint: HoldVTheme.cobalt,
                            height: 3.5,
                            cornerRadius: 2
                        )
                        .padding(.horizontal, 4)
                        .padding(.top, 2)
                        .transition(.opacity)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let notice = extractionNotice {
                        extractionNoticeOverlay(notice: notice)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(isDark ? 0.10 : 0.07), lineWidth: 0.5)
                }
                .overlay {
                    LuminousSurfaceSweepOverlay(
                        triggerToken: completionSweepToken,
                        direction: .topToBottom,
                        tint: HoldVTheme.emerald,
                        secondaryTint: HoldVTheme.cobalt,
                        cornerRadius: 10,
                        duration: 0.52,
                        playOnAppear: false
                    )
                }
            } else {
                emptyListingFallbackCard(isDiskImage: isDiskImage)
                    .overlay(alignment: .top) {
                        if isExtracting {
                            LuminousProgressBar(
                                progress: extractProgress,
                                tint: HoldVTheme.emerald,
                                secondaryTint: HoldVTheme.cobalt,
                                height: 3.5,
                                cornerRadius: 2
                            )
                            .padding(.horizontal, 4)
                            .padding(.top, 2)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let notice = extractionNotice {
                            extractionNoticeOverlay(notice: notice)
                        }
                    }
            }
        }
        .animation(.easeOut(duration: 0.16), value: isExtracting)
        .animation(.easeOut(duration: 0.16), value: extractedURL)
        .animation(.easeOut(duration: 0.16), value: extractionNotice)
        .onChange(of: info.path) { _, _ in
            // Do NOT cancel active background extraction when switching items — it continues smoothly in Dynamic Island!
            collapsedPaths.removeAll()
            hoveredRowID = nil
            completionSweepToken = 0
            lastCompletedURL = extractedURL
        }
        .onChange(of: extractedURL) { _, newURL in
            if let newURL, newURL != lastCompletedURL {
                lastCompletedURL = newURL
                completionSweepToken &+= 1
            }
        }
    }

    // MARK: - Direct Extraction Action Button & Runner

    @ViewBuilder
    private func extractActionButton(isDiskImage: Bool) -> some View {
        if isDiskImage {
            Button {
                appState.openFileWithDefaultApp(path: info.path)
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "externaldrive.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(L10n.pick(zh: "挂载", en: "Mount"))
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8.5)
                .padding(.vertical, 4)
                .background(HoldVTheme.cobalt, in: Capsule())
            }
            .buttonStyle(HoldVTactileButtonStyle())
            .help(L10n.pick(zh: "挂载 DMG 磁盘镜像", en: "Mount DMG disk image"))
        } else if isExtracting, let runningTask = activeTask {
            HStack(spacing: 4) {
                HStack(spacing: 4) {
                    Image(systemName: "archivebox.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .symbolEffect(.pulse, isActive: !reduceMotion)
                    Text(runningTask.formattedPercentage ?? L10n.pick(zh: "解压中", en: "Busy"))
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .contentTransition(.numericText())
                }
                .foregroundStyle(HoldVTheme.emerald)
                .padding(.leading, 8)
                .padding(.trailing, 3)

                Button {
                    appState.backgroundTasks.cancel(id: runningTask.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(HoldVTheme.emerald.opacity(0.9))
                        .frame(width: 17, height: 17)
                        .background(HoldVTheme.emerald.opacity(isDark ? 0.24 : 0.16), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 3)
                .help(L10n.pick(zh: "取消后台解压", en: "Cancel background extraction"))
            }
            .frame(height: 22)
            .background(HoldVTheme.emerald.opacity(isDark ? 0.18 : 0.11), in: Capsule())
        } else if let dest = extractedURL {
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 9, weight: .semibold))
                    Text(L10n.pick(zh: "在访达显示", en: "Finder"))
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(HoldVTheme.emerald)
                .padding(.horizontal, 8.5)
                .padding(.vertical, 4)
                .background(HoldVTheme.emerald.opacity(isDark ? 0.20 : 0.12), in: Capsule())
            }
            .buttonStyle(HoldVTactileButtonStyle())
            .help(L10n.pick(zh: "已解压：\(dest.lastPathComponent)，点击在访达显示", en: "Extracted: \(dest.lastPathComponent) — reveal in Finder"))
        } else {
            Button {
                triggerDirectExtract()
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "archivebox.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(L10n.pick(zh: "解压", en: "Extract"))
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8.5)
                .padding(.vertical, 4)
                .background(HoldVTheme.emerald, in: Capsule())
            }
            .buttonStyle(HoldVTactileButtonStyle())
            .help(
                appState.isNotchIslandEffectivelyEnabled
                    ? L10n.pick(zh: "后台安全解压到同目录（大文件自动在灵动岛显示进度）", en: "Extract in background (large files show live progress in Dynamic Island)")
                    : L10n.pick(zh: "后台安全解压到同目录（大文件自动在后台悬浮窗显示进度）", en: "Extract in background (large files show live progress in floating HUD)")
            )
        }
    }

    private func triggerDirectExtract() {
        guard !isExtracting else { return }
        let uncompressedBytes = max(info.archiveTotalUncompressedBytes, summary.totalUncompressedBytes)
        appState.startArchiveExtraction(
            filePath: info.path,
            estimatedUncompressedBytes: uncompressedBytes,
            fileSizeBytes: info.fileSize > 0 ? info.fileSize : nil
        )
    }

    private func emptyListingFallbackCard(isDiskImage: Bool) -> some View {
        let sizeText = info.fileSize > 0
            ? ByteCountFormatter.string(fromByteCount: info.fileSize, countStyle: .file)
            : nil

        return VStack(spacing: 10) {
            Spacer(minLength: 0)
            Image(nsImage: AssetCache.shared.fileIcon(forPath: info.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 48, height: 48)

            if info.archiveListingSkippedTooLarge {
                VStack(spacing: 4) {
                    Text(L10n.pick(
                        zh: "大型流式压缩包\(sizeText.map { "（\($0)）" } ?? "")",
                        en: "Large Streaming Archive\(sizeText.map { " (\($0))" } ?? "")"
                    ))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.92))

                    Text(
                        appState.isNotchIslandEffectivelyEnabled
                            ? L10n.pick(
                                zh: "为保持 120fps 流畅已跳过全量列表扫描，支持一键后台异步解压并在灵动岛实时查看进度",
                                en: "Skipped full-stream listing for instant preview. Extract asynchronously with live Dynamic Island progress."
                            )
                            : L10n.pick(
                                zh: "为保持 120fps 流畅已跳过全量列表扫描，支持一键后台异步解压并在右下角悬浮窗实时查看进度",
                                en: "Skipped full-stream listing for instant preview. Extract asynchronously with live floating HUD progress."
                            )
                    )
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary.opacity(0.84))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 26)
                }

                if isExtracting, let status = extractStatusText {
                    Text(status)
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(HoldVTheme.emerald)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(HoldVTheme.emerald.opacity(isDark ? 0.16 : 0.10), in: Capsule())
                } else {
                    HStack(spacing: 8) {
                        Button {
                            triggerDirectExtract()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "archivebox.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(L10n.pick(zh: "后台解压", en: "Extract in Background"))
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5.5)
                            .background(HoldVTheme.emerald, in: Capsule())
                        }
                        .buttonStyle(HoldVTactileButtonStyle())

                        Button {
                            appState.openFileWithDefaultApp(path: info.path)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.up.forward.app")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(L10n.pick(zh: "系统打开", en: "Open"))
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5.5)
                            .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
                        }
                        .buttonStyle(HoldVTactileButtonStyle())
                    }
                }
            } else {
                Text(
                    isDiskImage
                        ? L10n.pick(zh: "macOS 磁盘镜像 · 点击「挂载」直接打开", en: "macOS Disk Image · Click Mount to open")
                        : (archiveFormat == .rar
                            ? L10n.pick(zh: "该 RAR 暂无法预览列表，可直接点击右上角「解压」或用系统应用打开", en: "RAR listing unavailable — click Extract or open with default app")
                            : L10n.pick(zh: "暂无可展开的内部目录列表", en: "No inspectable entries in this archive"))
                )
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary.opacity(0.84))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

                if isDiskImage || archiveFormat == .rar {
                    Button {
                        appState.openFileWithDefaultApp(path: info.path)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: isDiskImage ? "externaldrive.fill" : "arrow.up.forward.app")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(isDiskImage ? L10n.pick(zh: "挂载镜像", en: "Mount Image") : L10n.pick(zh: "用系统默认应用打开", en: "Open with Default App"))
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(HoldVTheme.accent(for: isDark ? .dark : .light))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .background(HoldVTheme.cobalt.opacity(isDark ? 0.18 : 0.11), in: Capsule())
                    }
                    .buttonStyle(HoldVTactileButtonStyle())
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            Color.primary.opacity(isDark ? 0.055 : 0.03),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(isDark ? 0.10 : 0.07), lineWidth: 0.5)
        }
    }

    private var formatAccentColor: Color {
        switch archiveFormat {
        case .zipLike:
            return HoldVTheme.cobalt
        case .tarBundle:
            return HoldVTheme.indigo
        case .sevenZip:
            return HoldVTheme.emerald
        case .rar:
            return HoldVTheme.amber
        case .singleCompressed:
            return Color(red: 0.08, green: 0.72, blue: 0.66)
        case .appleArchive, .diskImage, .none:
            return HoldVTheme.cobalt
        }
    }

    // MARK: - Tree Row & Visual Connectors

    private func treeRowView(row: ArchiveTreeRow, isAlternate: Bool) -> some View {
        let isCollapsed = collapsedPaths.contains(row.fullPath)
        let isHovered = (hoveredRowID == row.id)
        let iconSpec = fileTypeIconSpec(for: row)

        return Button {
            if row.isDirectory {
                withAnimation(.easeOut(duration: 0.14)) {
                    if isCollapsed {
                        collapsedPaths.remove(row.fullPath)
                    } else {
                        collapsedPaths.insert(row.fullPath)
                    }
                }
            } else {
                appState.extractSingleArchiveEntry(
                    archivePath: info.path,
                    entryPath: row.fullPath,
                    entryName: row.name,
                    expectedSize: row.uncompressedSize
                )
            }
        } label: {
            HStack(spacing: 0) {
                if row.depth > 0 {
                    HStack(spacing: 0) {
                        ForEach(0..<row.depth, id: \.self) { level in
                            treeGuideSegment(row: row, level: level)
                                .frame(width: 14, height: 24)
                        }
                    }
                }

                Group {
                    if row.isDirectory {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundStyle(.secondary.opacity(0.75))
                            .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 12, height: 12)

                Image(systemName: iconSpec.symbol)
                    .font(.system(size: row.isDirectory ? 11.5 : 10.5, weight: .medium))
                    .foregroundStyle(iconSpec.color)
                    .frame(width: 17, alignment: .center)
                    .padding(.trailing, 4)

                Text(row.name)
                    .font(.system(size: 11.5, weight: row.isDirectory ? .semibold : .regular))
                    .foregroundStyle(Color.primary.opacity(row.isDirectory ? 0.95 : 0.86))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 6)

                if row.isDirectory {
                    if row.childFileCount > 0 {
                        Text(L10n.pick(zh: "\(row.childFileCount) 项", en: "\(row.childFileCount)"))
                            .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary.opacity(0.72))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Color.primary.opacity(isDark ? 0.08 : 0.045), in: Capsule())
                    }
                } else {
                    if isHovered {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.down.doc.fill")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text(L10n.pick(zh: "提取", en: "Extract"))
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(HoldVTheme.emerald)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(HoldVTheme.emerald.opacity(isDark ? 0.18 : 0.11), in: Capsule())
                        .padding(.trailing, 5)
                    }
                    let sizeLabel = row.uncompressedSize > 0
                        ? ByteCountFormatter.string(
                            fromByteCount: Int64(min(row.uncompressedSize, UInt64(Int64.max))),
                            countStyle: .file
                        )
                        : "—"
                    Text(sizeLabel)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary.opacity(0.74))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                isHovered
                    ? HoldVTheme.cobalt.opacity(isDark ? 0.16 : 0.09)
                    : (isAlternate ? Color.primary.opacity(isDark ? 0.03 : 0.018) : Color.clear),
                in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
            )
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredRowID = hovering ? row.id : (hoveredRowID == row.id ? nil : hoveredRowID)
        }
        .help(
            row.isDirectory
                ? L10n.pick(zh: "点击折叠/展开目录", en: "Click to toggle folder")
                : L10n.pick(zh: "点击单独提取此文件（免整包解压）· \(row.fullPath)", en: "Click to extract just this file · \(row.fullPath)")
        )
    }

    @ViewBuilder
    private func treeGuideSegment(row: ArchiveTreeRow, level: Int) -> some View {
        let strokeColor = Color.primary.opacity(isDark ? 0.16 : 0.13)
        let isConnectorColumn = (level == row.depth - 1)

        Canvas { ctx, size in
            let midX = floor(size.width * 0.5) + 0.5
            let midY = floor(size.height * 0.5) + 0.5

            if isConnectorColumn {
                var path = Path()
                path.move(to: CGPoint(x: midX, y: 0))
                path.addLine(to: CGPoint(x: midX, y: row.isLastSibling ? midY : size.height))
                path.move(to: CGPoint(x: midX, y: midY))
                path.addLine(to: CGPoint(x: size.width, y: midY))
                ctx.stroke(path, with: .color(strokeColor), lineWidth: 1)
            } else if level < row.ancestorHasMoreSiblings.count && row.ancestorHasMoreSiblings[level] {
                var path = Path()
                path.move(to: CGPoint(x: midX, y: 0))
                path.addLine(to: CGPoint(x: midX, y: size.height))
                ctx.stroke(path, with: .color(strokeColor), lineWidth: 1)
            }
        }
    }

    private func filteredRows(from rows: [ArchiveTreeRow]) -> [ArchiveTreeRow] {
        guard !collapsedPaths.isEmpty else { return rows }
        return rows.filter { row in
            for collapsed in collapsedPaths {
                if row.fullPath.hasPrefix(collapsed + "/") {
                    return false
                }
            }
            return true
        }
    }

    private func extractionNoticeOverlay(notice: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(HoldVTheme.amber)
            Text(notice)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(1)
                .truncationMode(.tail)
            if hasFallbackOpen {
                Button(L10n.pick(zh: "系统打开", en: "Open")) {
                    appState.openFileWithDefaultApp(path: info.path)
                }
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(HoldVTheme.amber)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
        .padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func fileTypeIconSpec(for row: ArchiveTreeRow) -> (symbol: String, color: Color) {
        if row.isDirectory {
            return ("folder.fill", Color(red: 0.24, green: 0.62, blue: 0.98))
        }
        let ext = URL(fileURLWithPath: row.name).pathExtension.lowercased()
        switch ext {
        case "swift":
            return ("swift", .orange)
        case "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "go", "rs", "java", "kt", "c", "cpp", "h", "hpp", "rb", "php", "dart":
            return ("chevron.left.forwardslash.chevron.right", Color(red: 0.25, green: 0.56, blue: 0.98))
        case "sh", "zsh", "bash", "fish":
            return ("terminal.fill", HoldVTheme.emerald)
        case "json", "jsonl", "yaml", "yml", "toml", "ini", "env", "plist", "xml", "cfg", "conf":
            return ("curlybraces", HoldVTheme.amber)
        case "md", "markdown", "txt", "rtf", "doc", "docx", "pdf":
            return ("doc.richtext.fill", HoldVTheme.indigo)
        case "csv", "tsv", "xls", "xlsx", "numbers":
            return ("tablecells.fill", HoldVTheme.emerald)
        case "ppt", "pptx", "key":
            return ("rectangle.stack.fill", .orange)
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "ico", "icns", "psd", "fig":
            return ("photo.fill", Color(red: 0.90, green: 0.34, blue: 0.62))
        case "mp4", "mov", "m4v", "mkv", "webm":
            return ("film.fill", Color(red: 0.93, green: 0.30, blue: 0.58))
        case "mp3", "m4a", "wav", "flac", "aac", "ogg":
            return ("waveform", Color(red: 0.08, green: 0.72, blue: 0.66))
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "zst", "7z", "rar", "dmg", "pkg", "ipa", "apk":
            return ("doc.zipper", .secondary)
        default:
            return ("doc.fill", .secondary.opacity(0.75))
        }
    }
}
