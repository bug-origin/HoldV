import AppKit
import HoldVCore
import SwiftUI

/// Ethereal, borderless misty frosted-glass popover list engineered for locked 120fps scrolling
/// even with thousands of clipboard records.
struct ClipboardPanelView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            floatingSearchHeader

            if appState.isPaused {
                pausedWhisper
                    .padding(.horizontal, 12)
                    .padding(.bottom, 5)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }

            mistyListBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let deleted = appState.lastDeletedItem {
                undoWhisper(for: deleted)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }

            if !appState.isAccessibilityTrusted && appState.preferences.autoPasteOnSelect {
                accessibilityWhisper
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(.opacity)
            }
        }
        .frame(width: FloatingPanelController.panelWidth)
        .frame(height: appState.preferredPanelHeight)
        .background {
            RadialGradient(
                colors: colorScheme == .dark
                    ? [Color.white.opacity(0.03), Color.clear]
                    : [Color.white.opacity(0.20), Color.clear],
                center: .center,
                startRadius: 10,
                endRadius: 170
            )
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .animation(.easeOut(duration: 0.18), value: appState.lastDeletedItem?.id)
        .animation(.easeOut(duration: 0.18), value: appState.isPaused)
    }

    // MARK: - Borderless Floating Search Header

    private var floatingSearchHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(appState.searchQuery.isEmpty ? Color.secondary.opacity(0.65) : Color.primary.opacity(0.85))

            PanelSearchTextField(
                text: $appState.searchQuery,
                placeholder: "搜索文字、图片内容、视频或文件…",
                focusTrigger: appState.searchFocusTrigger
            )
            .frame(height: 20)

            if !appState.searchQuery.isEmpty {
                Button {
                    appState.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary.opacity(0.65))
                }
                .buttonStyle(.plain)
                .help("清空搜索")
            }

            Menu {
                Button(appState.isPaused ? "恢复自动记录" : "暂停自动记录") {
                    appState.togglePaused()
                }
                Button("清空未置顶历史") {
                    appState.clearUnpinnedHistory()
                }
                .disabled(appState.allItems.allSatisfy(\.isPinned))

                Divider()

                Button("偏好设置…") {
                    appState.onDismissPanel?(false)
                    appState.onOpenSettings?()
                }
                Button("退出 HoldV") {
                    NSApp.terminate(nil)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.65))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多选项")
        }
        .padding(.leading, 15)
        .padding(.trailing, 11)
        .padding(.top, 11)
        .padding(.bottom, 7)
    }

    // MARK: - High-Performance Equatable Paged List

    @ViewBuilder
    private var mistyListBody: some View {
        let rows = appState.visibleRows
        if rows.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: appState.allItems.isEmpty ? "doc.on.clipboard" : "magnifyingglass")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(.secondary.opacity(0.75))
                Text(appState.allItems.isEmpty ? "复制内容后将自动浮现" : "没有找到匹配项")
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.secondary.opacity(0.85))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 16)
        } else {
            let activeID = appState.selectedItemID ?? rows.first?.id
            let showPinGap = appState.searchQuery.isEmpty && rows.first?.item.isPinned == true
            let firstUnpinnedID = showPinGap ? rows.first(where: { !$0.item.isPinned })?.id : nil

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { vm in
                            if let splitID = firstUnpinnedID, vm.id == splitID {
                                Color.clear.frame(height: 8)
                            }

                            MistyClipboardRow(
                                vm: vm,
                                isSelected: activeID == vm.id,
                                blobs: appState.repository.blobs,
                                onHoverActive: {
                                    appState.selectByHover(vm.id)
                                },
                                onCommit: { mode in
                                    appState.commit(item: vm.item, mode: mode)
                                },
                                onTogglePin: {
                                    appState.togglePin(vm.item)
                                },
                                onDelete: {
                                    appState.delete(vm.item)
                                },
                                onCopyOCRText: vm.item.ocrText.flatMap { text in
                                    !text.isEmpty && (vm.item.kind == .image || vm.item.kind == .file)
                                        ? { appState.pasteCustomText(text, label: "识别文字") }
                                        : nil
                                }
                            )
                            .equatable()
                            .id(vm.id)
                        }

                        if appState.hasMorePages {
                            Color.clear
                                .frame(height: 1)
                                .onAppear {
                                    appState.loadMoreVisibleRowsIfNeeded()
                                }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 2)
                    .padding(.bottom, 10)
                }
                .onChange(of: appState.keyboardNavigationToken) { _, _ in
                    if let id = appState.selectedItemID {
                        if reduceMotion {
                            proxy.scrollTo(id, anchor: .center)
                        } else {
                            withAnimation(.easeOut(duration: 0.14)) {
                                proxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Borderless Whisper Strips

    private var pausedWhisper: some View {
        Button {
            appState.togglePaused()
        } label: {
            HStack(spacing: 6) {
                Circle().fill(Color.orange.opacity(0.9)).frame(width: 5.5, height: 5.5)
                Text("记录已暂停")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("恢复")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Color.orange.opacity(0.10), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func undoWhisper(for item: ClipboardItem) -> some View {
        HStack(spacing: 6) {
            Text("已删除「\(item.title)」")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button("撤销 ⌘Z") {
                appState.undoLastDelete()
            }
            .font(.system(size: 11, weight: .medium))
            .buttonStyle(.plain)
            .foregroundStyle(.primary.opacity(0.85))
        }
        .padding(.horizontal, 10)
        .frame(height: 25)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }

    private var accessibilityWhisper: some View {
        Button {
            appState.beginAccessibilityOnboarding()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text("开启辅助功能：解锁长按 ⌘V 与自动上屏")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Color.primary.opacity(0.055), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Equatable Zero-I/O Misty Row

private struct MistyClipboardRow: View, Equatable {
    let vm: RowViewModel
    let isSelected: Bool
    let blobs: BlobStorage
    let onHoverActive: () -> Void
    let onCommit: (PasteMode) -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void
    let onCopyOCRText: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (lhs: MistyClipboardRow, rhs: MistyClipboardRow) -> Bool {
        lhs.vm == rhs.vm && lhs.isSelected == rhs.isSelected
    }

    private var item: ClipboardItem { vm.item }

    var body: some View {
        Button {
            let isOption = NSEvent.modifierFlags.contains(.option)
            onCommit(isOption ? .plainText : .original)
        } label: {
            HStack(spacing: 10) {
                leadingVisual

                VStack(alignment: .leading, spacing: 2) {
                    rowTitle
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(vm.subtitle)
                        .font(.system(size: 10.5, weight: .regular).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(isSelected ? 0.88 : 0.62))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Fixed trailing reserve eliminates any horizontal layout shift on hover
                HStack(spacing: 4) {
                    Color.clear.frame(width: 20, height: 20)

                    if let quickSlot = vm.quickSlot {
                        Text("⌘\(quickSlot)")
                            .font(.system(size: 10, weight: .regular, design: .monospaced))
                            .foregroundStyle(.secondary.opacity(isSelected ? 0.82 : 0.42))
                            .frame(width: 20, alignment: .trailing)
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 46)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(
            MistyRowPressButtonStyle(
                isSelected: isSelected,
                colorScheme: colorScheme,
                reduceMotion: reduceMotion
            )
        )
        .overlay(alignment: .trailing) {
            Button {
                onTogglePin()
            } label: {
                Image(systemName: item.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(item.isPinned ? Color.orange.opacity(0.92) : Color.secondary.opacity(0.62))
                    .symbolEffect(.bounce, value: item.isPinned)
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(item.isPinned ? 1.0 : (isSelected ? 0.85 : 0.0))
            .animation(.easeOut(duration: 0.08), value: isSelected)
            .allowsHitTesting(item.isPinned || isSelected)
            .padding(.trailing, vm.quickSlot != nil ? 34 : 10)
            .help(item.isPinned ? "取消置顶" : "置顶常用")
        }
        .onContinuousHover(coordinateSpace: .local) { phase in
            if case .active = phase {
                onHoverActive()
            }
        }
        .contextMenu {
            Button("立即粘贴") { onCommit(.original) }
            Button(item.kind == .file ? "粘贴文件路径" : "纯文本粘贴 (⇧↩)") { onCommit(.plainText) }
            Button("仅复制到剪贴板") { onCommit(.copyOnly) }
            if let onCopyOCRText {
                Button("粘贴识别出的文字 (OCR)") { onCopyOCRText() }
            }
            Divider()
            Button(item.isPinned ? "取消置顶" : "置顶常用") { onTogglePin() }
            Button("删除", role: .destructive) { onDelete() }
        }
    }

    // MARK: - Non-Blocking Leading Visuals

    @ViewBuilder
    private var leadingVisual: some View {
        switch item.kind {
        case .color:
            if let c = vm.colorDescriptor {
                let swiftColor = Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: c.alpha)
                ZStack {
                    CheckerboardBackdrop(tileSize: 4)
                    swiftColor
                }
                .frame(width: 22, height: 22)
                .clipShape(Circle())
                .shadow(color: swiftColor.opacity(0.32), radius: 4, x: 0, y: 1)
                .frame(width: 26, height: 26)
            } else {
                floatingSymbol("paintpalette")
            }

        case .image:
            BlobThumbnailView(
                blobKey: item.thumbnailBlobKey ?? item.imageBlobKey,
                blobs: blobs
            )

        case .file:
            if let existingPath = vm.singleExistingFilePath,
               let category = vm.fileCategory {
                FileRowThumbnailView(path: existingPath, category: category)
            } else if let firstPath = item.filePaths.first {
                Image(nsImage: AssetCache.shared.fileIcon(forPath: firstPath))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 22, height: 22)
                    .frame(width: 26, height: 26)
            } else {
                floatingSymbol("doc")
            }

        case .link, .code, .richText, .text:
            if vm.isDataURIImage {
                DataURIThumbnailView(id: item.id, rawText: item.plainText)
            } else if vm.isInlineSVG {
                floatingSymbol("square.on.circle")
            } else if let appIcon = AssetCache.shared.appIcon(forBundleID: item.sourceAppBundleID) {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 22, height: 22)
                    .frame(width: 26, height: 26)
            } else {
                floatingSymbol(item.kind.sfSymbolName)
            }
        }
    }

    private func floatingSymbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 13.5, weight: .regular))
            .foregroundStyle(.secondary.opacity(0.85))
            .frame(width: 26, height: 26)
    }

    // MARK: - Constant-Weight Typography (Zero Horizontal Shift)

    private var rowTitle: Text {
        let base = vm.displayTitle
        let font: Font = (item.kind == .code || item.kind == .color)
            ? .system(size: 12.5, weight: .regular, design: .monospaced)
            : .system(size: 13, weight: .regular)

        if vm.highlightRanges.isEmpty || base != item.title {
            return Text(base)
                .font(font)
                .foregroundStyle(.primary.opacity(isSelected ? 1.0 : 0.85))
        }

        var attributed = AttributedString(base)
        attributed.foregroundColor = .primary.opacity(isSelected ? 1.0 : 0.85)
        attributed.font = font

        for range in vm.highlightRanges {
            if let lower = AttributedString.Index(range.lowerBound, within: attributed),
               let upper = AttributedString.Index(range.upperBound, within: attributed) {
                attributed[lower..<upper].foregroundColor = .accentColor
                attributed[lower..<upper].font = .system(size: 13, weight: .semibold)
            }
        }
        return Text(attributed)
    }
}

// MARK: - Off-Main-Thread Async Thumbnail Views

private struct BlobThumbnailView: View {
    let blobKey: String?
    let blobs: BlobStorage
    @State private var image: NSImage?

    var body: some View {
        let resolved = image ?? AssetCache.shared.cachedBlobImage(forKey: blobKey, maxPixels: 160)
        Group {
            if let resolved {
                Image(nsImage: resolved)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 42, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .frame(width: 42, height: 30)
                    .overlay {
                        Image(systemName: "photo")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary.opacity(0.6))
                    }
            }
        }
        .animation(.easeOut(duration: 0.14), value: resolved != nil)
        .task(id: blobKey) {
            if let cached = AssetCache.shared.cachedBlobImage(forKey: blobKey, maxPixels: 160) {
                image = cached
                return
            }
            image = await AssetCache.shared.loadBlobImageAsync(forKey: blobKey, blobs: blobs, maxPixels: 160)
        }
    }
}

private struct DataURIThumbnailView: View {
    let id: UUID
    let rawText: String
    @State private var image: NSImage?

    var body: some View {
        let resolved = image ?? AssetCache.shared.cachedDataURIImage(forID: id)
        Group {
            if let resolved {
                Image(nsImage: resolved)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 42, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary.opacity(0.7))
                    .frame(width: 26, height: 26)
            }
        }
        .task(id: id) {
            if let cached = AssetCache.shared.cachedDataURIImage(forID: id) {
                image = cached
                return
            }
            image = await AssetCache.shared.loadDataURIImageAsync(id: id, rawText: rawText, maxPixels: 140)
        }
    }
}

private struct FileRowThumbnailView: View {
    let path: String
    let category: FilePreviewCategory
    @State private var thumbnail: NSImage?

    var body: some View {
        let resolved = thumbnail ?? FilePreviewService.shared.cachedListThumbnail(forPath: path)
        Group {
            if let resolved {
                ZStack {
                    Image(nsImage: resolved)
                        .resizable()
                        .aspectRatio(contentMode: category == .pdf ? .fit : .fill)
                        .frame(width: category == .pdf ? 30 : 42, height: 30)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    if category == .video {
                        Image(systemName: "play.fill")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(Color.black.opacity(0.45), in: Circle())
                    }
                }
            } else {
                Image(nsImage: AssetCache.shared.fileIcon(forPath: path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 22, height: 22)
                    .frame(width: 26, height: 26)
            }
        }
        .animation(.easeOut(duration: 0.14), value: resolved != nil)
        .task(id: path) {
            if let cached = FilePreviewService.shared.cachedListThumbnail(forPath: path) {
                thumbnail = cached
                return
            }
            thumbnail = await FilePreviewService.shared.loadListThumbnail(forPath: path)
        }
    }
}

/// Tactile pointer-down compression + 65ms velvet mist fade (1:1 tracking with zero wobble).
private struct MistyRowPressButtonStyle: ButtonStyle {
    let isSelected: Bool
    let colorScheme: ColorScheme
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        let mistOpacity: Double = if configuration.isPressed {
            colorScheme == .dark ? 0.18 : 0.62
        } else if isSelected {
            colorScheme == .dark ? 0.12 : 0.48
        } else {
            0.0
        }

        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(mistOpacity))
                    .animation(.easeOut(duration: 0.065), value: isSelected)
                    .animation(.easeOut(duration: 0.07), value: configuration.isPressed)
            }
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.982 : 1.0)
            .animation(.easeOut(duration: 0.09), value: configuration.isPressed)
    }
}
