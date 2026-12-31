import AppKit
import HoldVCore
import SwiftUI

/// Ethereal, borderless misty frosted-glass popover list engineered for locked 120fps scrolling
/// even with thousands of clipboard records.
struct ClipboardPanelView: View {
    private static let listTopAnchorID = "__holdv_list_top__"
    private static let categoryLeadingAnchorID = "__holdv_category_leading__"

    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pressedRowID: UUID?

    var body: some View {
        let _ = appState.languageRevision
        VStack(spacing: 0) {
            floatingSearchHeader

            categoryPillBar
                .padding(.bottom, 4)

            if appState.isPaused {
                pausedWhisper
                    .padding(.horizontal, 12)
                    .padding(.bottom, 5)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }

            mistyListBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if appState.multiSelectedIDs.count >= 2 {
                MultiSelectActionBar(appState: appState)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }

            if let deleted = appState.lastDeletedItem {
                undoWhisper(for: deleted)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }

            if let aliasTarget = appState.editingAliasItem {
                aliasWhisper(for: aliasTarget)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            if !GlassSurfaceFactory.usesNativeLiquidGlass {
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
        }
        .clipShape(RoundedRectangle(cornerRadius: HoldVTheme.panelRadius, style: .continuous))
        .overlay {
            if !GlassSurfaceFactory.usesNativeLiquidGlass {
                RoundedRectangle(cornerRadius: HoldVTheme.panelRadius, style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.10) : Color.white.opacity(0.55),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
        }
        .tint(HoldVTheme.accent(for: colorScheme))
        .animation(HoldVMotion.fluid(reduceMotion: reduceMotion), value: appState.lastDeletedItem?.id)
        .animation(HoldVMotion.fluid(reduceMotion: reduceMotion), value: appState.editingAliasItem?.id)
        .animation(HoldVMotion.fluid(reduceMotion: reduceMotion), value: appState.isPaused)
    }

    // MARK: - Borderless Floating Search Header

    private var floatingSearchHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(
                    appState.searchQuery.isEmpty ? Color.secondary.opacity(0.65) : Color.primary.opacity(0.85)
                )

            PanelSearchTextField(
                text: $appState.searchQuery,
                placeholder: L10n.pick(zh: "搜索…", en: "Search…"),
                focusTrigger: appState.searchFocusTrigger
            )
            .frame(height: 20)

            if appState.pendingRepeatCount > 1,
               appState.selectedMatch.map({ appState.canRepeatPaste($0.item) }) ?? true {
                Button {
                    appState.isRepeatStripVisible.toggle()
                } label: {
                    Text("×\(appState.pendingRepeatCount)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(L10n.pick(
                    zh: "连续粘贴 \(appState.pendingRepeatCount) 次（连按两次 ⌘V 或 ⌘+/⌘- 调整，Esc 重置）",
                    en: "Repeat paste \(appState.pendingRepeatCount)× (double-tap ⌘V or ⌘+/⌘- to adjust, Esc to reset)"
                ))
                .transition(.opacity)
            }

            if !appState.searchQuery.isEmpty {
                Button {
                    appState.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary.opacity(0.65))
                }
                .buttonStyle(.plain)
                .help(L10n.pick(zh: "清空搜索", en: "Clear search"))
            }

            HeaderOverflowMenuButton(
                toolTip: L10n.pick(zh: "更多选项", en: "More options"),
                onBuildMenu: { buildHeaderOverflowMenu() }
            )
            .frame(width: 24, height: 24)
            .fixedSize()
        }
        .padding(.leading, 15)
        .padding(.trailing, 11)
        .padding(.top, 11)
        .padding(.bottom, 7)
    }

    // MARK: - Native Header Overflow Menu (Click-to-Open & Click-to-Close with Cooldown)

    private func buildHeaderOverflowMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(ClosureMenuItem.make(
            title: appState.isPaused
                ? L10n.pick(zh: "恢复自动记录", en: "Resume Recording")
                : L10n.pick(zh: "暂停自动记录", en: "Pause Recording"),
            symbol: appState.isPaused ? "play.circle" : "pause.circle"
        ) {
            appState.togglePaused()
        })

        menu.addItem(ClosureMenuItem.make(
            title: appState.preferences.hideFromScreenSharing
                ? L10n.pick(zh: "关闭投屏隐身", en: "Disable Screen-Share Stealth")
                : L10n.pick(zh: "投屏隐身", en: "Hide from Screen Sharing"),
            symbol: appState.preferences.hideFromScreenSharing ? "eye.slash.fill" : "eye.slash"
        ) {
            appState.toggleScreenSharingStealth()
        })

        let clearItem = ClosureMenuItem.make(
            title: L10n.pick(zh: "清空未置顶历史", en: "Clear Unpinned History"),
            symbol: "trash",
            isDestructive: true
        ) {
            appState.clearUnpinnedHistory()
        }
        clearItem.isEnabled = !appState.allItems.allSatisfy(\.isPinned)
        menu.addItem(clearItem)

        menu.addItem(.separator())

        if let release = appState.updateService.availableRelease {
            menu.addItem(ClosureMenuItem.make(
                title: L10n.pick(
                    zh: "发现新版本 v\(release.version.normalizedString)…",
                    en: "Update Available (v\(release.version.normalizedString))…"
                ),
                symbol: "arrow.down.circle"
            ) {
                appState.openUpdateChecker()
            })
        }

        menu.addItem(ClosureMenuItem.make(
            title: L10n.pick(zh: "偏好设置…", en: "Settings…"),
            symbol: "gearshape"
        ) {
            appState.requestDismissPanel(.smooth)
            appState.onOpenSettings?()
        })

        return menu
    }

    // MARK: - Compact Category Filter Strip

    private var categoryPillBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    // Non-lazy leading sentinel keeps the first pill ("All") inset cleanly from the panel edge
                    Color.clear
                        .frame(width: 0, height: 1)
                        .id(Self.categoryLeadingAnchorID)

                    HStack(spacing: 4) {
                        ForEach(CategoryFilter.allCases) { category in
                            let tint: Color = (category == .pinned) ? .orange : .accentColor
                            categoryPill(
                                title: category.title,
                                symbol: category == .all ? nil : category.symbolName,
                                tint: tint,
                                isSelected: appState.activeCategory == category
                            ) {
                                appState.selectCategory(category)
                            }
                            .id(category)
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .animation(HoldVMotion.snappy(reduceMotion: reduceMotion), value: appState.activeCategory)
            }
            .padding(.horizontal, 8)
            .onAppear {
                scrollCategoryBarImmediately(proxy)
            }
            .onChange(of: appState.activeCategory) { _, newCategory in
                if reduceMotion {
                    if newCategory == .all {
                        proxy.scrollTo(Self.categoryLeadingAnchorID, anchor: .leading)
                    } else {
                        proxy.scrollTo(newCategory, anchor: .center)
                    }
                } else {
                    withAnimation(HoldVMotion.fluid(reduceMotion: false)) {
                        if newCategory == .all {
                            proxy.scrollTo(Self.categoryLeadingAnchorID, anchor: .leading)
                        } else {
                            proxy.scrollTo(newCategory, anchor: .center)
                        }
                    }
                }
            }
            .onChange(of: appState.searchFocusTrigger) { _, _ in
                scrollCategoryBarImmediately(proxy)
            }
        }
        .frame(height: 26)
    }

    private func scrollCategoryBarImmediately(_ proxy: ScrollViewProxy) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            if appState.activeCategory == .all {
                proxy.scrollTo(Self.categoryLeadingAnchorID, anchor: .leading)
            } else {
                proxy.scrollTo(appState.activeCategory, anchor: .center)
            }
        }
    }

    private func categoryPill(
        title: String,
        symbol: String?,
        tint: Color,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(isSelected ? .white : tint.opacity(0.9))
                }
                Text(title)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .white : .primary.opacity(0.78))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8.5)
            .frame(height: 22)
            .background(
                isSelected
                    ? tint.opacity(0.92)
                    : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - High-Performance Equatable Paged List

    @ViewBuilder
    private var mistyListBody: some View {
        let rows = appState.visibleRows
        if rows.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: emptyStateSymbol)
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(.secondary.opacity(0.75))
                Text(emptyStateText)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.secondary.opacity(0.85))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 16)
        } else {
            let activeID = appState.selectedItemID ?? rows.first?.id
            let showPinGap = appState.searchQuery.isEmpty && appState.activeCategory == .all && rows.first?.item.isPinned == true
            let firstUnpinnedIndex = showPinGap ? rows.firstIndex(where: { !$0.item.isPinned }) : nil
            let firstUnpinnedID = firstUnpinnedIndex.map { rows[$0].id }
            let rowHoverSlots: [ListRowHoverSlot] = {
                let rowHeight: CGFloat = 46.0
                let rowStride: CGFloat = 48.0 // 46pt row height + 2pt LazyVStack spacing
                var cursorY: CGFloat = 0.0
                var slots: [ListRowHoverSlot] = []
                slots.reserveCapacity(rows.count)
                for (rowIdx, vm) in rows.enumerated() {
                    if let splitIdx = firstUnpinnedIndex, rowIdx == splitIdx {
                        cursorY += 10.0 // 8pt pin spacer + 2pt spacing
                    }
                    slots.append(
                        ListRowHoverSlot(
                            id: vm.id,
                            minY: cursorY,
                            maxY: cursorY + rowHeight,
                            isInteractive: appState.pendingDeletions[vm.id] == nil
                        )
                    )
                    cursorY += rowStride
                }
                return slots
            }()
            let activeRowTargetY: CGFloat? = activeID.flatMap { id in
                guard appState.pendingDeletions[id] == nil else { return nil }
                return rowHoverSlots.first(where: { $0.id == id })?.minY
            }
            let activeRowPressed = (activeID != nil && pressedRowID == activeID)
            let backdropSnapContext = "\(appState.isPanelOpen)|\(appState.activeCategory.rawValue)|\(appState.searchQuery)"

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        // Non-lazy top sentinel guarantees exact y = 0 scroll reset even when scrolled deep down
                        Color.clear
                            .frame(height: 0)
                            .id(Self.listTopAnchorID)

                        LazyVStack(spacing: 2) {
                            ForEach(rows) { vm in
                                if let splitID = firstUnpinnedID, vm.id == splitID {
                                    Color.clear.frame(height: 8)
                                }

                                MistyClipboardRow(
                                    vm: vm,
                                    isSelected: activeID == vm.id,
                                    isMultiSelected: appState.multiSelectedIDs.contains(vm.id),
                                    pendingDeletion: appState.pendingDeletions[vm.id],
                                    languageRevision: appState.languageRevision,
                                    blobs: appState.repository.blobs,
                                    hydrateItem: { appState.hydratedItem(for: $0) },
                                    rendersSelectionBackdrop: false,
                                    onHoverChanged: nil,
                                    onPressedChanged: { pressed in
                                        if pressed {
                                            pressedRowID = vm.id
                                        } else if pressedRowID == vm.id {
                                            pressedRowID = nil
                                        }
                                    },
                                    onCommit: { mode in
                                        if NSEvent.modifierFlags.contains(.command) {
                                            appState.toggleMultiSelect(vm.item)
                                        } else {
                                            appState.commit(item: vm.item, mode: mode)
                                        }
                                    },
                                    onForceTouch: { _ in
                                        appState.selectedItemID = vm.id
                                        appState.flushQuickPeekTargetImmediately()
                                        appState.toggleQuickPeek()
                                    },
                                    onDragBegan: {
                                        appState.handleRowDragBegan()
                                    },
                                    onDragOutsideChanged: { isOutside in
                                        appState.handleRowDragOutsideChanged(isOutside)
                                    },
                                    onDragFinished: { completion in
                                        appState.handleRowDragFinished(completion)
                                    },
                                    onTogglePin: {
                                        appState.togglePin(vm.item)
                                    },
                                    onCancelPendingDelete: {
                                        appState.cancelPendingDeletion(id: vm.id)
                                    },
                                    onBuildContextMenu: {
                                        buildLazyRowContextMenu(for: vm)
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
                        .background(alignment: .top) {
                            GlidingRowSelectionBackdrop(
                                targetY: activeRowTargetY,
                                isPressed: activeRowPressed,
                                isPanelOpen: appState.isPanelOpen,
                                snapContextKey: backdropSnapContext,
                                rowSlots: rowHoverSlots,
                                onHoveredRowChanged: { id in
                                    appState.noteRowHoverChanged(id: id, isHovering: true)
                                },
                                onHoveredRowExited: { id in
                                    appState.noteRowHoverChanged(id: id, isHovering: false)
                                }
                            )
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 2)
                        .padding(.bottom, 10)
                    }
                }
                .onAppear {
                    scrollListToTopImmediately(proxy)
                }
                .onChange(of: appState.searchFocusTrigger) { _, _ in
                    scrollListToTopImmediately(proxy)
                }
                .onChange(of: appState.isPanelOpen) { _, isOpen in
                    if isOpen {
                        scrollListToTopImmediately(proxy)
                    } else {
                        pressedRowID = nil
                    }
                }
                .onChange(of: appState.activeCategory) { _, _ in
                    scrollListToTopImmediately(proxy)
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

    private func scrollListToTopImmediately(_ proxy: ScrollViewProxy) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(Self.listTopAnchorID, anchor: .top)
        }
    }

    // MARK: - Ultra-Minimal Lazy Native Right-Click Menu (0ms Cost During 120fps Scrolling)

    private func buildLazyRowContextMenu(for vm: RowViewModel) -> NSMenu {
        let item = vm.item
        let menu = NSMenu()

        // Group 1 — Core Actions (2–4 items max, strictly contextual)
        menu.addItem(ClosureMenuItem.make(
            title: L10n.pick(zh: "粘贴", en: "Paste"),
            symbol: "doc.on.clipboard"
        ) {
            appState.commit(item: item, mode: .original)
        })

        if item.kind == .richText {
            menu.addItem(ClosureMenuItem.make(
                title: L10n.pick(zh: "纯文本粘贴", en: "Paste as Plain Text"),
                symbol: "text.alignleft"
            ) {
                appState.commit(item: item, mode: .plainText)
            })
        } else if item.kind == .file {
            menu.addItem(ClosureMenuItem.make(
                title: L10n.pick(zh: "粘贴路径", en: "Paste File Path"),
                symbol: "doc.plaintext"
            ) {
                appState.commit(item: item, mode: .plainText)
            })
        }

        menu.addItem(ClosureMenuItem.make(
            title: L10n.pick(zh: "仅复制", en: "Copy Only"),
            symbol: "doc.on.doc"
        ) {
            appState.commit(item: item, mode: .copyOnly)
        })

        if item.kind == .link, item.parsedURL != nil {
            menu.addItem(ClosureMenuItem.make(
                title: L10n.pick(zh: "打开链接", en: "Open Link"),
                symbol: "safari"
            ) {
                appState.openExternal(item)
            })
        } else if item.kind == .file,
                  item.filePaths.prefix(5).contains(where: { FileManager.default.fileExists(atPath: $0) }) {
            menu.addItem(ClosureMenuItem.make(
                title: L10n.pick(zh: "在访达显示", en: "Reveal in Finder"),
                symbol: "folder"
            ) {
                appState.openExternal(item)
            })
        }

        // Group 2 — Organization (2–3 items max)
        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem.make(
            title: item.isPinned
                ? L10n.pick(zh: "取消置顶", en: "Unpin")
                : L10n.pick(zh: "置顶", en: "Pin"),
            symbol: item.isPinned ? "pin.slash" : "pin"
        ) {
            appState.togglePin(item)
        })

        menu.addItem(ClosureMenuItem.make(
            title: (item.customAlias?.isEmpty == false)
                ? L10n.pick(zh: "修改别名…", en: "Edit Alias…")
                : L10n.pick(zh: "设置别名…", en: "Set Alias…"),
            symbol: "tag"
        ) {
            appState.beginEditingAlias(for: item)
        })

        let isMultiSelected = appState.multiSelectedIDs.contains(item.id)
        menu.addItem(ClosureMenuItem.make(
            title: isMultiSelected
                ? L10n.pick(zh: "取消多选", en: "Deselect")
                : L10n.pick(zh: "加入多选 (⌘点击)", en: "Multi-Select (⌘-Click)"),
            symbol: isMultiSelected ? "checkmark.circle.fill" : "checkmark.circle"
        ) {
            appState.toggleMultiSelect(item)
        })

        // Group 3 — Destructive (1 item)
        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem.make(
            title: L10n.pick(zh: "删除", en: "Delete"),
            symbol: "trash",
            isDestructive: true
        ) {
            appState.delete(item)
        })

        return menu
    }

    private var emptyStateSymbol: String {
        if !appState.searchQuery.isEmpty { return "magnifyingglass" }
        switch appState.activeCategory {
        case .all: return "doc.on.clipboard"
        case .pinned: return "pin"
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .file: return "folder"
        case .link: return "link"
        }
    }

    private var emptyStateText: String {
        if !appState.searchQuery.isEmpty {
            return L10n.pick(zh: "没有找到匹配项", en: "No matching items")
        }
        switch appState.activeCategory {
        case .all:
            return L10n.pick(zh: "复制内容后将自动浮现", en: "Copied items will appear here")
        case .pinned:
            return L10n.pick(zh: "暂无置顶记录", en: "No pinned items yet")
        case .text:
            return L10n.pick(zh: "暂无文本记录", en: "No text items yet")
        case .image:
            return L10n.pick(zh: "暂无图片记录", en: "No image items yet")
        case .file:
            return L10n.pick(zh: "暂无文件记录", en: "No file items yet")
        case .link:
            return L10n.pick(zh: "暂无链接记录", en: "No link items yet")
        }
    }

    // MARK: - Borderless Whisper Strips

    private var pausedWhisper: some View {
        Button {
            appState.togglePaused()
        } label: {
            HStack(spacing: 6) {
                Circle().fill(Color.orange.opacity(0.9)).frame(width: 5.5, height: 5.5)
                Text(L10n.pick(zh: "记录已暂停", en: "Recording paused"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L10n.pick(zh: "恢复", en: "Resume"))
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
            Text(SensitiveContentDetector.safeUndoDescription(
                for: item,
                maskSensitive: appState.preferences.maskSensitiveTokens
            ))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button(L10n.pick(zh: "撤销 ⌘Z", en: "Undo ⌘Z")) {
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

    private func aliasWhisper(for item: ClipboardItem) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "tag")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.accentColor)

            PanelSearchTextField(
                text: $appState.aliasDraftText,
                placeholder: L10n.pick(
                    zh: "输入别名（回车保存，留空清除）",
                    en: "Enter alias (Return to save, empty to clear)"
                ),
                focusTrigger: item.id.hashValue
            )
            .frame(height: 18)

            Button(L10n.pick(zh: "保存", en: "Save")) {
                appState.saveEditingAlias()
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .buttonStyle(.plain)

            Button {
                appState.cancelEditingAlias()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(0.75))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Color.primary.opacity(0.065), in: Capsule())
    }
}

// MARK: - Frosted Repeat Count Companion Card (Docked Below Content Preview Card)

struct RepeatCountDockView: View {
    @Bindable var appState: AppState
    @State private var isInputFocused = false
    @Environment(\.colorScheme) private var colorScheme

    private var activeCustomCount: Int? {
        if let typed = appState.parsedRepeatInputCount {
            return typed
        }
        return appState.pendingRepeatCount > 1 ? appState.pendingRepeatCount : nil
    }

    var body: some View {
        let _ = appState.languageRevision
        let presets = appState.recommendedRepeatCounts

        VStack(spacing: 9) {
            // Top bar: icon + title + subtle shortcut pill / live Paste action + close
            HStack(spacing: 7) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14))
                        .frame(width: 20, height: 20)
                    Image(systemName: "repeat")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }

                Text(L10n.pick(zh: "粘贴次数", en: "Repeat Paste"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.88))

                if activeCustomCount == nil {
                    Text("⌘V×2")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary.opacity(0.62))
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05), in: Capsule())
                }

                Spacer(minLength: 4)

                if let count = activeCustomCount {
                    Button {
                        appState.commitRepeatFromStrip(plainText: false)
                    } label: {
                        HStack(spacing: 3.5) {
                            Text(L10n.pick(
                                zh: "粘贴 ×\(count)",
                                en: "Paste ×\(count)"
                            ))
                            .contentTransition(.numericText())
                            Text("↩")
                                .opacity(0.82)
                        }
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3.5)
                        .background(Color.accentColor, in: Capsule())
                    }
                    .buttonStyle(RepeatChipPressStyle())
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }

                Button {
                    appState.dismissRepeatStrip(resetCount: true)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.secondary.opacity(0.78))
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06), in: Circle())
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.pick(
                    zh: "关闭 (Esc 或 ⌘V×2)",
                    en: "Close (Esc or ⌘V×2)"
                ))
            }

            // Bottom row: 3 spacious adaptive preset pills + recessed custom numeric input pill
            HStack(spacing: 7) {
                ForEach(presets, id: \.self) { count in
                    RepeatPresetChip(
                        count: count,
                        isHighlighted: activeCustomCount == count
                    ) {
                        appState.commitSelection(mode: .original, repeatCount: count)
                    }
                }

                // Inline custom count input pill
                HStack(alignment: .center, spacing: 3) {
                    Text("×")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(
                            appState.repeatInputText.isEmpty
                                ? Color.secondary.opacity(0.5)
                                : Color.accentColor
                        )
                        .onTapGesture {
                            appState.repeatInputFocusTrigger &+= 1
                        }

                    RepeatCountTextField(
                        text: $appState.repeatInputText,
                        isFocused: $isInputFocused,
                        placeholder: L10n.pick(zh: "输入", en: "Custom"),
                        focusTrigger: appState.repeatInputFocusTrigger,
                        isActive: appState.isRepeatStripVisible,
                        maxValue: RepeatPastePlan.maxRepeatCount
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.horizontal, 9)
                .frame(width: 96, height: 32)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.055))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(
                                    isInputFocused
                                        ? Color.accentColor.opacity(0.68)
                                        : Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.075),
                                    lineWidth: isInputFocused ? 1.05 : 0.6
                                )
                        }
                }
                .animation(.easeOut(duration: 0.14), value: isInputFocused)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: FloatingPanelController.repeatSize.width, height: FloatingPanelController.repeatSize.height)
        .background {
            if !GlassSurfaceFactory.usesNativeLiquidGlass {
                RadialGradient(
                    colors: colorScheme == .dark
                        ? [Color.white.opacity(0.03), Color.clear]
                        : [Color.white.opacity(0.18), Color.clear],
                    center: .center,
                    startRadius: 10,
                    endRadius: 200
                )
                .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .animation(.easeOut(duration: 0.15), value: activeCustomCount)
    }
}

private struct RepeatPresetChip: View {
    let count: Int
    let isHighlighted: Bool
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Text("×\(count)")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .contentTransition(.numericText())
                .foregroundStyle(foregroundColor)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(backgroundColor)
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(borderColor, lineWidth: isHighlighted || isHovered ? 0.85 : 0.55)
                        }
                }
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(RepeatChipPressStyle())
        .onHover { hovering in
            isHovered = hovering
        }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .animation(.easeOut(duration: 0.14), value: isHighlighted)
        .help(L10n.pick(
            zh: "立即连续粘贴 \(count) 次",
            en: "Paste \(count)× immediately"
        ))
    }

    private var foregroundColor: Color {
        if isHighlighted { return .white }
        if isHovered { return .accentColor }
        return .primary.opacity(0.88)
    }

    private var backgroundColor: Color {
        if isHighlighted {
            return .accentColor
        }
        if isHovered {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.13)
        }
        return colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.62)
    }

    private var borderColor: Color {
        if isHighlighted {
            return Color.accentColor.opacity(0.9)
        }
        if isHovered {
            return Color.accentColor.opacity(0.45)
        }
        return colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.07)
    }
}

private struct RepeatChipPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.955 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(.easeOut(duration: 0.11), value: configuration.isPressed)
    }
}

// MARK: - 120Hz Pure-GPU Gliding & Pointer-Magnetic Row Hover Backdrop (Zero SwiftUI Per-Frame Diffs)

private struct ListRowHoverSlot: Equatable {
    let id: UUID
    let minY: CGFloat
    let maxY: CGFloat
    let isInteractive: Bool
}

/// Hosts a single frosted-glass highlight pill behind `LazyVStack` rows rendered 100% in Core Animation:
/// 1. True physical spring glide (`CADisplayLink` @ 120Hz, velocity-carrying across rapid row sweeps + liquid stretch)
/// 2. Live intra-row magnetic micro-pull + soft radial glass spotlight sheen tracking the cursor at 120Hz (0 SwiftUI diffs)
/// 3. Single-source-of-truth unified geometric hover hit-testing (zero per-row NSTrackingArea leaks or post-swipe bounce)
/// 4. Instant 0ms snap on panel open / scope switch / search reset and automatic 0Hz idle shutdown once settled
private struct GlidingRowSelectionBackdrop: NSViewRepresentable {
    let targetY: CGFloat?
    let isPressed: Bool
    let isPanelOpen: Bool
    let snapContextKey: String
    let rowSlots: [ListRowHoverSlot]
    let onHoveredRowChanged: (UUID) -> Void
    let onHoveredRowExited: (UUID) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> GlidingRowBackdropNSView {
        let view = GlidingRowBackdropNSView()
        view.configure(
            targetY: targetY,
            isPressed: isPressed,
            isPanelOpen: isPanelOpen,
            snapContextKey: snapContextKey,
            rowSlots: rowSlots,
            onHoveredRowChanged: onHoveredRowChanged,
            onHoveredRowExited: onHoveredRowExited,
            isDark: colorScheme == .dark,
            reduceMotion: reduceMotion
        )
        return view
    }

    func updateNSView(_ nsView: GlidingRowBackdropNSView, context: Context) {
        nsView.configure(
            targetY: targetY,
            isPressed: isPressed,
            isPanelOpen: isPanelOpen,
            snapContextKey: snapContextKey,
            rowSlots: rowSlots,
            onHoveredRowChanged: onHoveredRowChanged,
            onHoveredRowExited: onHoveredRowExited,
            isDark: colorScheme == .dark,
            reduceMotion: reduceMotion
        )
    }

    static func dismantleNSView(_ nsView: GlidingRowBackdropNSView, coordinator: ()) {
        nsView.teardown()
    }
}

private final class GlidingRowBackdropNSView: NSView {
    private static let rowHeight: CGFloat = 46
    private static let cornerRadius: CGFloat = HoldVTheme.rowRadius
    // Fluid ~185ms silky Apple spring (ζ ≈ 0.825): unmistakable smooth glide with crisp settle & full velocity carry
    private static let springStiffness: CGFloat = 280.0
    private static let springDamping: CGFloat = 27.6

    private let pillLayer = CALayer()
    private let sheenLayer = CALayer()
    private static var cachedSheenImage: CGImage?
    private static weak var activeInstance: GlidingRowBackdropNSView?

    private nonisolated(unsafe) var mouseMoveMonitor: Any?
    private nonisolated(unsafe) var globalMouseMoveMonitor: Any?
    private var activeTrackingArea: NSTrackingArea?
    private nonisolated(unsafe) var displayLink: CADisplayLink?
    private var lastFrameTime: CFTimeInterval = 0
    private var lastPointerScreenPoint: NSPoint = NSPoint(x: -10_000, y: -10_000)
    private var lastPointerHandledAt: CFTimeInterval = 0

    // Target & live physics state (100% off SwiftUI!)
    private var hasTarget = false
    private var targetY: CGFloat = 0
    private var currentY: CGFloat = 0
    private var velocityY: CGFloat = 0
    private var lastSnapContext: String = ""

    private var isDark = false
    private var reduceMotion = false
    private var isPanelOpen = false
    private var targetPress: CGFloat = 0
    private var currentPress: CGFloat = 0

    // Unified single-source-of-truth hover resolution table
    private var rowSlots: [ListRowHoverSlot] = []
    private var onHoveredRowChanged: ((UUID) -> Void)?
    private var onHoveredRowExited: ((UUID) -> Void)?
    private var lastHoveredRowID: UUID?

    // Live cursor tracking state for intra-row magnetism & glass spotlight
    private var isPointerInside = false
    private var pointerLocalPoint: NSPoint = .zero
    private var targetMagnetX: CGFloat = 0
    private var currentMagnetX: CGFloat = 0
    private var targetMagnetY: CGFloat = 0
    private var currentMagnetY: CGFloat = 0
    private var targetSheenX: CGFloat = 140
    private var currentSheenX: CGFloat = 140
    private var targetSheenY: CGFloat = 23
    private var currentSheenY: CGFloat = 23
    private var targetSheenAlpha: CGFloat = 0
    private var currentSheenAlpha: CGFloat = 0

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupLayersIfNeeded()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let monitor = mouseMoveMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let globalMonitor = globalMouseMoveMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        displayLink?.invalidate()
    }

    private func setupLayersIfNeeded() {
        guard let rootLayer = self.layer else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        rootLayer.backgroundColor = NSColor.clear.cgColor
        rootLayer.masksToBounds = false
        if pillLayer.superlayer !== rootLayer {
            pillLayer.isGeometryFlipped = true
            pillLayer.cornerRadius = Self.cornerRadius
            pillLayer.cornerCurve = .continuous
            pillLayer.borderWidth = 0.75
            pillLayer.masksToBounds = true
            pillLayer.opacity = 0
            rootLayer.addSublayer(pillLayer)
        }
        pillLayer.contentsScale = scale
        if sheenLayer.superlayer !== pillLayer {
            sheenLayer.bounds = CGRect(x: 0, y: 0, width: 228, height: 94)
            sheenLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            sheenLayer.contents = Self.sheenGlowImage()
            sheenLayer.opacity = 0
            pillLayer.addSublayer(sheenLayer)
        }
        sheenLayer.contentsScale = scale
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            stopDisplayLink()
            removeMouseMonitor()
            teardownTrackingArea()
            lastHoveredRowID = nil
        }
    }

    func teardown() {
        if Self.activeInstance === self {
            Self.activeInstance = nil
        }
        stopDisplayLink()
        removeMouseMonitor()
        teardownTrackingArea()
        lastHoveredRowID = nil
        onHoveredRowChanged = nil
        onHoveredRowExited = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        setupLayersIfNeeded()
        if window != nil && isPanelOpen {
            Self.activeInstance = self
            installMouseMonitorIfNeeded()
            updateTrackingAreas()
        }
        applyLayers()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        teardownTrackingArea()
        guard window != nil, isPanelOpen else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        activeTrackingArea = area
    }

    private func teardownTrackingArea() {
        if let activeTrackingArea {
            removeTrackingArea(activeTrackingArea)
            self.activeTrackingArea = nil
        }
    }

    override func mouseEntered(with event: NSEvent) {
        handlePointerScreenMove(NSEvent.mouseLocation)
    }

    override func mouseMoved(with event: NSEvent) {
        handlePointerScreenMove(NSEvent.mouseLocation)
    }

    override func mouseExited(with event: NSEvent) {
        handlePointerScreenMove(NSEvent.mouseLocation)
    }

    override func layout() {
        super.layout()
        setupLayersIfNeeded()
        applyLayers()
    }

    func configure(
        targetY: CGFloat?,
        isPressed: Bool,
        isPanelOpen: Bool,
        snapContextKey: String,
        rowSlots: [ListRowHoverSlot],
        onHoveredRowChanged: @escaping (UUID) -> Void,
        onHoveredRowExited: @escaping (UUID) -> Void,
        isDark: Bool,
        reduceMotion: Bool
    ) {
        let appearanceChanged = (self.isDark != isDark)
        let contextChanged = (snapContextKey != lastSnapContext)
        let shouldSnap = contextChanged || !hasTarget || reduceMotion || !isPanelOpen

        self.isDark = isDark
        self.reduceMotion = reduceMotion
        self.isPanelOpen = isPanelOpen
        self.lastSnapContext = snapContextKey
        self.rowSlots = rowSlots
        self.onHoveredRowChanged = onHoveredRowChanged
        self.onHoveredRowExited = onHoveredRowExited
        self.targetPress = isPressed ? 1.0 : 0.0

        if contextChanged || !isPanelOpen {
            lastHoveredRowID = nil
        }

        setupLayersIfNeeded()

        if !isPanelOpen {
            isPointerInside = false
            resetPointerTargets()
            removeMouseMonitor()
            teardownTrackingArea()
            stopDisplayLink()
        } else {
            Self.activeInstance = self
            installMouseMonitorIfNeeded()
            if activeTrackingArea == nil, window != nil {
                updateTrackingAreas()
            }
        }

        if let targetY {
            let wasHidden = !hasTarget
            hasTarget = true
            self.targetY = targetY

            if shouldSnap || wasHidden {
                currentY = targetY
                velocityY = 0
                currentMagnetX = 0
                targetMagnetX = 0
                currentMagnetY = 0
                targetMagnetY = 0
                if reduceMotion {
                    currentPress = targetPress
                    currentSheenAlpha = 0
                    targetSheenAlpha = 0
                }
                applyLayers()
            } else {
                syncLivePointerFromWindow()
                refreshPointerMagnetTargets()
                startDisplayLinkIfNeeded()
            }
        } else {
            hasTarget = false
            resetPointerTargets()
            stopDisplayLink()
            applyLayers()
        }

        if appearanceChanged || abs(currentPress - targetPress) > 0.005 {
            if reduceMotion {
                currentPress = targetPress
                applyLayers()
            } else if hasTarget && isPanelOpen {
                applyLayers()
                startDisplayLinkIfNeeded()
            }
        }
    }

    // MARK: - Unoccluded 120Hz Window-Scoped Pointer Tracking (Zero SwiftUI Diffs!)

    private func installMouseMonitorIfNeeded() {
        guard window != nil, isPanelOpen else { return }
        if mouseMoveMonitor == nil {
            mouseMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .mouseExited]) { [weak self] event in
                self?.handlePointerScreenMove(NSEvent.mouseLocation)
                return event
            }
        }
        if globalMouseMoveMonitor == nil {
            globalMouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handlePointerScreenMove(NSEvent.mouseLocation)
                }
            }
        }
    }

    private func removeMouseMonitor() {
        if let monitor = mouseMoveMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMoveMonitor = nil
        }
        if let globalMonitor = globalMouseMoveMonitor {
            NSEvent.removeMonitor(globalMonitor)
            globalMouseMoveMonitor = nil
        }
        lastPointerScreenPoint = NSPoint(x: -10_000, y: -10_000)
        lastPointerHandledAt = 0
    }

    private func handlePointerScreenMove(_ screenPoint: NSPoint) {
        guard Self.activeInstance === self,
              let win = window,
              win.isVisible,
              superview != nil,
              isPanelOpen,
              !isHiddenOrHasHiddenAncestor else {
            return
        }
        let now = CACurrentMediaTime()
        if abs(screenPoint.x - lastPointerScreenPoint.x) < 0.01
            && abs(screenPoint.y - lastPointerScreenPoint.y) < 0.01
            && (now - lastPointerHandledAt) < 0.004 {
            return
        }
        lastPointerScreenPoint = screenPoint
        lastPointerHandledAt = now

        let cardFrame = win.frame.insetBy(dx: GlassSurfaceFactory.mainHaloInset, dy: GlassSurfaceFactory.mainHaloInset)
        guard cardFrame.contains(screenPoint) else {
            if isPointerInside || lastHoveredRowID != nil {
                handlePointerExited()
            }
            return
        }

        let winPoint = win.convertPoint(fromScreen: screenPoint)
        let local = convert(winPoint, from: nil)
        handlePointerMoved(localPoint: local)
    }

    /// Keeps cursor coordinates synced even when rows move beneath a stationary pointer during trackpad scrolling.
    private func syncLivePointerFromWindow() {
        guard let win = window, isPanelOpen, !visibleRect.isEmpty else { return }
        let local = convert(win.mouseLocationOutsideOfEventStream, from: nil)
        if visibleRect.contains(local) {
            isPointerInside = true
            pointerLocalPoint = local
        } else {
            isPointerInside = false
        }
    }

    private func handlePointerMoved(localPoint: NSPoint) {
        guard !visibleRect.isEmpty, visibleRect.contains(localPoint) else {
            if isPointerInside || lastHoveredRowID != nil {
                handlePointerExited()
            }
            return
        }
        isPointerInside = true
        pointerLocalPoint = localPoint

        if let hit = rowSlots.first(where: { localPoint.y >= $0.minY && localPoint.y <= $0.maxY }) {
            if hit.isInteractive {
                lastHoveredRowID = hit.id
                onHoveredRowChanged?(hit.id)
            } else if let prev = lastHoveredRowID {
                lastHoveredRowID = nil
                onHoveredRowExited?(prev)
            }
        }

        if hasTarget {
            refreshPointerMagnetTargets()
            if !reduceMotion {
                startDisplayLinkIfNeeded()
            }
        }
    }

    private func handlePointerExited() {
        isPointerInside = false
        if let prev = lastHoveredRowID {
            lastHoveredRowID = nil
            onHoveredRowExited?(prev)
        }
        resetPointerTargets()
        if !reduceMotion && hasTarget && isPanelOpen {
            startDisplayLinkIfNeeded()
        } else {
            currentMagnetX = 0
            currentMagnetY = 0
            currentSheenAlpha = 0
            applyLayers()
        }
    }

    private func resetPointerTargets() {
        targetMagnetX = 0
        targetMagnetY = 0
        targetSheenAlpha = 0
    }

    private func refreshPointerMagnetTargets() {
        guard !reduceMotion, isPointerInside, hasTarget, bounds.width > 8 else {
            resetPointerTargets()
            return
        }
        let rowCenterY = targetY + Self.rowHeight * 0.5
        let dy = pointerLocalPoint.y - rowCenterY
        // Apply live magnetic pull & glass spotlight whenever cursor is near/inside the active row;
        // automatically neutralizes smoothly when navigating away with keyboard ↑/↓
        guard abs(dy) <= Self.rowHeight * 0.85,
              pointerLocalPoint.x >= -8,
              pointerLocalPoint.x <= bounds.width + 8 else {
            resetPointerTargets()
            return
        }

        let normX = max(-1.0, min(1.0, (pointerLocalPoint.x - bounds.width * 0.5) / max(bounds.width * 0.5, 1.0)))
        let normY = max(-1.0, min(1.0, dy / (Self.rowHeight * 0.5)))

        // Tangible visionOS/iPadOS pointer magnetism: pill visibly leans & follows cursor inside the row
        targetMagnetX = normX * 4.0
        targetMagnetY = normY * 5.0
        targetSheenX = max(12, min(bounds.width - 12, pointerLocalPoint.x))
        targetSheenY = max(4, min(Self.rowHeight - 4, pointerLocalPoint.y - targetY))
        if currentSheenAlpha < 0.05 {
            currentSheenX = targetSheenX
            currentSheenY = targetSheenY
        }
        targetSheenAlpha = 1.0
    }

    // MARK: - 120Hz Self-Stopping Window-Bound Physics Loop

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil, let win = window, !reduceMotion else { return }
        lastFrameTime = CACurrentMediaTime()
        let link = win.displayLink(target: self, selector: #selector(stepFrame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func stepFrame(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let totalDt = min(max(now - lastFrameTime, 1.0 / 240.0), 1.0 / 30.0)
        lastFrameTime = now

        // Sub-step if >10ms so 60Hz & 120Hz displays have identical rock-solid spring integration
        let steps = totalDt > 0.010 ? 2 : 1
        let dt = CGFloat(totalDt / Double(steps))
        for _ in 0..<steps {
            let accel = (targetY - currentY) * Self.springStiffness - velocityY * Self.springDamping
            velocityY += accel * dt
            currentY += velocityY * dt
        }

        let magStep = CGFloat(1.0 - exp(-22.0 * totalDt))
        currentMagnetX += (targetMagnetX - currentMagnetX) * magStep
        currentMagnetY += (targetMagnetY - currentMagnetY) * magStep

        let sheenPosStep = CGFloat(1.0 - exp(-30.0 * totalDt))
        currentSheenX += (targetSheenX - currentSheenX) * sheenPosStep
        currentSheenY += (targetSheenY - currentSheenY) * sheenPosStep

        let sheenAlphaStep = CGFloat(1.0 - exp(-16.0 * totalDt))
        currentSheenAlpha += (targetSheenAlpha - currentSheenAlpha) * sheenAlphaStep

        let pressStep = CGFloat(1.0 - exp(-28.0 * totalDt))
        currentPress += (targetPress - currentPress) * pressStep

        applyLayers()

        let settled = abs(targetY - currentY) < 0.08
            && abs(velocityY) < 0.8
            && abs(targetMagnetX - currentMagnetX) < 0.04
            && abs(targetMagnetY - currentMagnetY) < 0.04
            && abs(targetSheenX - currentSheenX) < 0.25
            && abs(targetSheenY - currentSheenY) < 0.25
            && abs(targetSheenAlpha - currentSheenAlpha) < 0.008
            && abs(targetPress - currentPress) < 0.008

        if settled {
            currentY = targetY
            velocityY = 0
            currentMagnetX = targetMagnetX
            currentMagnetY = targetMagnetY
            currentSheenX = targetSheenX
            currentSheenY = targetSheenY
            currentSheenAlpha = targetSheenAlpha
            currentPress = targetPress
            applyLayers()
            stopDisplayLink()
        }
    }

    private func applyLayers() {
        setupLayersIfNeeded()
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        guard hasTarget, bounds.width > 1 else {
            pillLayer.opacity = 0
            CATransaction.commit()
            return
        }

        let w = bounds.width
        let h = Self.rowHeight
        pillLayer.opacity = 1.0
        pillLayer.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        pillLayer.position = CGPoint(
            x: w * 0.5 + currentMagnetX,
            y: currentY + h * 0.5 + currentMagnetY
        )

        // Liquid velocity stretch during fast vertical cursor sweeps + tactile press compression
        let speedNorm = reduceMotion ? 0 : min(abs(velocityY) / 1800.0, 1.0)
        let pressScale = reduceMotion ? 1.0 : (1.0 - currentPress * 0.016)
        let scaleX = pressScale * (1.0 - speedNorm * 0.014)
        let scaleY = pressScale * (1.0 + speedNorm * 0.055)
        pillLayer.transform = CATransform3DMakeScale(scaleX, scaleY, 1.0)

        let baseAlpha: CGFloat = isDark ? 0.125 : 0.50
        let pressBoost: CGFloat = isDark ? 0.07 : 0.15
        let fillAlpha = baseAlpha + currentPress * pressBoost
        pillLayer.backgroundColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: fillAlpha)
        pillLayer.borderColor = isDark
            ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.13)
            : CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.065)

        // Pointer-tracking glass spotlight sheen gliding 1:1 inside the frosted pill
        sheenLayer.position = CGPoint(x: currentSheenX, y: currentSheenY)
        let maxSheenOpacity: CGFloat = isDark ? 0.26 : 0.54
        sheenLayer.opacity = Float(currentSheenAlpha * maxSheenOpacity)

        CATransaction.commit()
    }

    private static func sheenGlowImage() -> CGImage? {
        if let cached = cachedSheenImage {
            return cached
        }
        let width = 228
        let height = 94
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.scaleBy(x: 1.0, y: CGFloat(height) / CGFloat(width))
        let colors = [
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1.0),
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.42),
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.10),
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.0)
        ] as CFArray
        let locations: [CGFloat] = [0.0, 0.38, 0.72, 1.0]
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
            let center = CGPoint(x: CGFloat(width) * 0.5, y: CGFloat(width) * 0.5)
            ctx.drawRadialGradient(
                gradient,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: CGFloat(width) * 0.5,
                options: []
            )
        }
        let img = ctx.makeImage()
        cachedSheenImage = img
        return img
    }
}

// MARK: - Ultra-Fast Equatable Zero-I/O Misty Row (120fps Locked Scrolling)

private struct MistyClipboardRow: View, Equatable {
    let vm: RowViewModel
    let isSelected: Bool
    let isMultiSelected: Bool
    let pendingDeletion: PendingRowDeletion?
    let languageRevision: Int
    let blobs: BlobStorage
    var hydrateItem: ((ClipboardItem) -> ClipboardItem)? = nil
    var isInteractive: Bool = true
    var rendersSelectionBackdrop: Bool = true
    var onHoverChanged: ((Bool) -> Void)? = nil
    var onPressedChanged: ((Bool) -> Void)? = nil
    let onCommit: (PasteMode) -> Void
    let onForceTouch: (NSPoint) -> Void
    let onDragBegan: () -> Void
    let onDragOutsideChanged: (Bool) -> Void
    let onDragFinished: (RowDragCompletion) -> Void
    let onTogglePin: () -> Void
    let onCancelPendingDelete: () -> Void
    let onBuildContextMenu: () -> NSMenu?

    @State private var isPressed = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (lhs: MistyClipboardRow, rhs: MistyClipboardRow) -> Bool {
        lhs.vm == rhs.vm
            && lhs.isSelected == rhs.isSelected
            && lhs.isMultiSelected == rhs.isMultiSelected
            && lhs.pendingDeletion == rhs.pendingDeletion
            && lhs.languageRevision == rhs.languageRevision
            && lhs.isInteractive == rhs.isInteractive
            && lhs.rendersSelectionBackdrop == rhs.rendersSelectionBackdrop
    }

    private var item: ClipboardItem { vm.item }
    private var isPendingDelete: Bool { pendingDeletion != nil }

    private var mistOpacity: Double {
        if isPressed {
            return colorScheme == .dark ? 0.18 : 0.62
        } else if isSelected {
            return colorScheme == .dark ? 0.12 : 0.48
        }
        return 0.0
    }

    var body: some View {
        HStack(spacing: 10) {
            if isMultiSelected && !isPendingDelete {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(HoldVTheme.cobalt)
            }
            leadingVisual
                .opacity(isPendingDelete ? 0.78 : 1.0)

            VStack(alignment: .leading, spacing: 2) {
                rowTitle
                    .lineLimit(1)
                    .truncationMode(.tail)

                if isPendingDelete {
                    RowPendingDeleteSubtitle()
                        .transition(.opacity)
                } else {
                    Text(vm.subtitle)
                        .font(.system(size: 10.5, weight: .regular).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(isSelected ? 0.88 : 0.62))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Fixed trailing reserve eliminates any horizontal layout shift on hover or ⌘D cancel button
            HStack(spacing: 4) {
                Color.clear.frame(width: (isPendingDelete && vm.quickSlot == nil) ? 28 : 20, height: 20)

                if let quickSlot = vm.quickSlot {
                    Text("⌘\(quickSlot)")
                        .font(.system(size: 10, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary.opacity(isSelected ? 0.82 : 0.42))
                        .frame(width: 20, alignment: .trailing)
                        .opacity(isPendingDelete ? 0.0 : 1.0)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 46)
        .background {
            ZStack {
                if rendersSelectionBackdrop && (isSelected || isPressed) {
                    RoundedRectangle(cornerRadius: HoldVTheme.rowRadius, style: .continuous)
                        .fill(Color.white.opacity(isPendingDelete ? 0.0 : mistOpacity))
                        .overlay {
                            if isSelected && !isPendingDelete {
                                RoundedRectangle(cornerRadius: HoldVTheme.rowRadius, style: .continuous)
                                    .strokeBorder(
                                        colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.055),
                                        lineWidth: 0.65
                                    )
                            }
                        }
                }
                if let pendingDeletion {
                    RowPendingDeleteBackdrop(
                        startedAt: pendingDeletion.startedAt,
                        duration: pendingDeletion.duration,
                        cornerRadius: HoldVTheme.rowRadius
                    )
                    .transition(.opacity)
                }
            }
        }
        .scaleEffect(!reduceMotion && isPressed && !isPendingDelete ? 0.985 : 1.0)
        .contentShape(RoundedRectangle(cornerRadius: HoldVTheme.rowRadius, style: .continuous))
        .overlay {
            if isInteractive && !isPendingDelete {
                RowClickAndDragOverlay(
                    item: item,
                    displayTitle: vm.displayTitle,
                    blobs: blobs,
                    hydrateItem: hydrateItem,
                    onHoverChanged: onHoverChanged,
                    onPressedChanged: { pressed in
                        isPressed = pressed
                        onPressedChanged?(pressed)
                    },
                    onClick: { isOption in
                        onCommit(isOption ? .plainText : .original)
                    },
                    onForceTouch: onForceTouch,
                    onDragBegan: onDragBegan,
                    onDragOutsideChanged: onDragOutsideChanged,
                    onDragFinished: onDragFinished,
                    onBuildContextMenu: onBuildContextMenu
                )
            }
        }
        .overlay(alignment: .trailing) {
            if isPendingDelete {
                RowPendingDeleteCancelButton(onCancel: onCancelPendingDelete)
                    .padding(.trailing, 10)
            } else if item.isPinned || isSelected {
                Button {
                    onTogglePin()
                } label: {
                    Image(systemName: item.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(item.isPinned ? Color.orange.opacity(0.92) : Color.secondary.opacity(0.62))
                        .frame(width: 20, height: 20)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, vm.quickSlot != nil ? 34 : 10)
            }
        }
        .pendingDeleteEnvelope(pendingDeletion)
        .animation(HoldVMotion.fluid(reduceMotion: reduceMotion), value: isPendingDelete)
        .onChange(of: isPendingDelete) { _, deleting in
            if deleting {
                isPressed = false
                onPressedChanged?(false)
            }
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
                .overlay {
                    Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                }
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
            if item.filePaths.count > 1 {
                MultiFileStackIconView(paths: item.filePaths)
            } else if let existingPath = vm.singleExistingFilePath,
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
                DataURIThumbnailView(
                    item: item,
                    hydrateItem: hydrateItem
                )
            } else if vm.isInlineSVG {
                floatingSymbol("square.on.circle")
            } else {
                AsyncAppIconView(
                    bundleID: item.sourceAppBundleID,
                    fallbackSymbol: item.kind.sfSymbolName,
                    size: 22,
                    frameSize: 26
                )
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
    let item: ClipboardItem
    let hydrateItem: ((ClipboardItem) -> ClipboardItem)?
    @State private var image: NSImage?

    var body: some View {
        let resolved = image ?? AssetCache.shared.cachedDataURIImage(forID: item.id)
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
        .task(id: item.id) {
            if let cached = AssetCache.shared.cachedDataURIImage(forID: item.id) {
                image = cached
                return
            }
            let fullText = (hydrateItem?(item) ?? item).plainText
            image = await AssetCache.shared.loadDataURIImageAsync(id: item.id, rawText: fullText, maxPixels: 140)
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
        .task(id: path) {
            if let cached = FilePreviewService.shared.cachedListThumbnail(forPath: path) {
                thumbnail = cached
                return
            }
            thumbnail = await FilePreviewService.shared.loadListThumbnail(forPath: path)
        }
    }
}

/// Tactile fanned stack of up to 3 real macOS file icons + subtle count badge so multi-file clipboard
/// entries are unmistakably recognizable at a single glance (O(1) cached icons, locked 120fps).
struct MultiFileStackIconView: View {
    let paths: [String]
    @Environment(\.colorScheme) private var colorScheme

    /// Picks up to 3 representative paths, preferring distinct extensions first so mixed batches
    /// (e.g. PNG + PDF + PPTX) visibly display their real individual file type icons.
    private var sampledPaths: [String] {
        var picked: [String] = []
        var seenExts = Set<String>()
        for path in paths {
            let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
            if seenExts.insert(ext).inserted {
                picked.append(path)
                if picked.count == 3 { return picked }
            }
        }
        for path in paths where !picked.contains(path) {
            picked.append(path)
            if picked.count == 3 { break }
        }
        return picked
    }

    private var countLabel: String {
        paths.count > 99 ? "99+" : "\(paths.count)"
    }

    var body: some View {
        let icons = sampledPaths.map { AssetCache.shared.fileIcon(forPath: $0) }
        let isDark = (colorScheme == .dark)

        ZStack {
            if icons.count >= 3 {
                // Back-left icon
                Image(nsImage: icons[2])
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 19, height: 19)
                    .rotationEffect(.degrees(-12))
                    .offset(x: -5.5, y: -2.0)
                    .opacity(0.86)
                    .shadow(color: Color.black.opacity(isDark ? 0.36 : 0.16), radius: 2, y: 1)

                // Back-right icon
                Image(nsImage: icons[1])
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 19, height: 19)
                    .rotationEffect(.degrees(11))
                    .offset(x: 5.5, y: -1.0)
                    .opacity(0.92)
                    .shadow(color: Color.black.opacity(isDark ? 0.38 : 0.18), radius: 2, y: 1)

                // Front hero icon
                Image(nsImage: icons[0])
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 21, height: 21)
                    .offset(x: 0, y: 1.5)
                    .shadow(color: Color.black.opacity(isDark ? 0.45 : 0.22), radius: 2.5, y: 1)
            } else if icons.count == 2 {
                // Back-right icon
                Image(nsImage: icons[1])
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
                    .rotationEffect(.degrees(11))
                    .offset(x: 4.5, y: -1.5)
                    .opacity(0.90)
                    .shadow(color: Color.black.opacity(isDark ? 0.36 : 0.16), radius: 2, y: 1)

                // Front-left icon
                Image(nsImage: icons[0])
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 21, height: 21)
                    .rotationEffect(.degrees(-5))
                    .offset(x: -3.5, y: 1.5)
                    .shadow(color: Color.black.opacity(isDark ? 0.45 : 0.22), radius: 2.5, y: 1)
            } else if let first = icons.first {
                Image(nsImage: first)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 22, height: 22)
            }
        }
        .frame(width: 34, height: 28)
        .overlay(alignment: .bottomTrailing) {
            Text(countLabel)
                .font(.system(size: 8.5, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .frame(minWidth: 14, minHeight: 13)
                .background(HoldVTheme.cobalt, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(
                            isDark ? Color.black.opacity(0.55) : Color.white.opacity(0.92),
                            lineWidth: 0.9
                        )
                }
                .shadow(color: HoldVTheme.cobalt.opacity(0.35), radius: 2.5, y: 0.8)
                .offset(x: 2, y: 2)
        }
    }
}

// MARK: - Multi-Select Batch Action Bar

private struct MultiSelectActionBar: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let selected = appState.multiSelectedItemsOrdered
        let textCount = selected.filter {
            $0.kind == .text || $0.kind == .richText || $0.kind == .code || $0.kind == .link || $0.kind == .color
        }.count
        let pdfSourceCount = PDFToolboxService.mergeableSources(from: selected, blobs: appState.repository.blobs).count
        let fileCount = MultiItemActionService.existingFilePaths(from: selected).count

        HStack(spacing: 6) {
            Text(L10n.pick(
                zh: "已选 \(selected.count) 项",
                en: "\(selected.count) selected"
            ))
            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(HoldVTheme.accent(for: colorScheme))
            .lineLimit(1)

            Spacer(minLength: 2)

            if textCount >= 2 {
                Menu {
                    ForEach(MultiTextMergeStyle.allCases) { style in
                        Button(style.title) {
                            appState.multiSelectMergeText(style: style)
                        }
                    }
                } label: {
                    actionChip(symbol: "text.append", label: L10n.pick(zh: "合并", en: "Merge"), primary: true)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            if pdfSourceCount >= 2 {
                Button {
                    appState.multiSelectMergePDF()
                } label: {
                    actionChip(
                        symbol: "doc.fill.badge.plus",
                        label: "PDF",
                        primary: textCount < 2
                    )
                }
                .buttonStyle(HoldVTactileButtonStyle())
                .help(L10n.pick(zh: "离线合并所选图片 / PDF 为单个 PDF", en: "Merge selected images / PDFs into one PDF"))
            }

            if fileCount >= 1 {
                Button {
                    appState.multiSelectZipFiles()
                } label: {
                    actionChip(symbol: "doc.zipper", label: "ZIP", primary: textCount < 2 && pdfSourceCount < 2)
                }
                .buttonStyle(HoldVTactileButtonStyle())
                .help(L10n.pick(zh: "打包为 Windows 兼容干净 ZIP", en: "Create clean UTF-8 ZIP archive"))
            }

            Button {
                appState.clearMultiSelect()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06), in: Circle())
            }
            .buttonStyle(.plain)
            .help(L10n.pick(zh: "取消多选 (Esc)", en: "Clear selection (Esc)"))
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(
            HoldVTheme.cobalt.opacity(colorScheme == .dark ? 0.15 : 0.08),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(HoldVTheme.cobalt.opacity(0.28), lineWidth: 0.7)
        }
    }

    private func actionChip(symbol: String, label: String, primary: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .semibold))
            Text(label)
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(primary ? Color.white : Color.primary.opacity(0.86))
        .padding(.horizontal, 7.5)
        .padding(.vertical, 3.5)
        .background(
            primary
                ? AnyShapeStyle(HoldVTheme.cobalt)
                : AnyShapeStyle(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.07)),
            in: Capsule()
        )
    }
}

/// AppKit-backed `...` overflow button with `acceptsFirstMouse` and a post-close cooldown
/// so clicking the icon a second time while its menu is open cleanly closes it instead of reopening.
private struct HeaderOverflowMenuButton: NSViewRepresentable {
    let toolTip: String
    let onBuildMenu: () -> NSMenu

    func makeNSView(context: Context) -> HeaderOverflowMenuNSView {
        let view = HeaderOverflowMenuNSView()
        view.toolTip = toolTip
        view.onBuildMenu = onBuildMenu
        return view
    }

    func updateNSView(_ nsView: HeaderOverflowMenuNSView, context: Context) {
        nsView.toolTip = toolTip
        nsView.onBuildMenu = onBuildMenu
    }
}

private final class HeaderOverflowMenuNSView: NSView {
    var onBuildMenu: (() -> NSMenu)?
    private let iconView = NSImageView()
    private var hoverTrackingArea: NSTrackingArea?
    private var isHovered = false
    private var isMenuOpen = false
    private var lastMenuClosedAt: CFTimeInterval = 0

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true

        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        iconView.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        iconView.imageScaling = .scaleNone
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        refreshAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        // Clicking the button while the menu is open (or within 220ms after dismissal) closes cleanly
        guard !isMenuOpen, CACurrentMediaTime() - lastMenuClosedAt > 0.22 else { return }
        guard let menu = onBuildMenu?() else { return }
        isMenuOpen = true
        refreshAppearance()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
        isMenuOpen = false
        lastMenuClosedAt = CACurrentMediaTime()
        if let win = window {
            let local = convert(win.mouseLocationOutsideOfEventStream, from: nil)
            isHovered = bounds.contains(local)
        } else {
            isHovered = false
        }
        refreshAppearance()
    }

    private func refreshAppearance() {
        let active = isMenuOpen || isHovered
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        iconView.contentTintColor = active
            ? NSColor.labelColor.withAlphaComponent(0.88)
            : NSColor.secondaryLabelColor.withAlphaComponent(0.70)
        if active {
            let fill = isDark
                ? NSColor.white.withAlphaComponent(isMenuOpen ? 0.14 : 0.08)
                : NSColor.black.withAlphaComponent(isMenuOpen ? 0.09 : 0.05)
            layer?.backgroundColor = fill.cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}
