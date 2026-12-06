import AppKit
import Foundation
import HoldVCore
import Observation
import os

@Observable
final class AppState {
    let repository: ClipboardRepository
    let preferencesStore: PreferencesStore
    let autoPasteService: AutoPasteService
    let updateService: UpdateService

    private let logger = Logger(subsystem: "com.holdv.app", category: "AppState")

    var preferences: AppPreferences
    var allItems: [ClipboardItem] = []

    /// Cached search results — ONLY recomputed when `allItems`, `searchQuery`, or display timestamp changes!
    /// Eliminates O(N²) re-searching during 120Hz hover & scrolling.
    private(set) var cachedMatches: [SearchMatch] = []
    private(set) var visibleRows: [RowViewModel] = []
    private(set) var totalMatchCount: Int = 0
    private(set) var hasMorePages: Bool = false

    @ObservationIgnored private var matchByID: [UUID: SearchMatch] = [:]
    @ObservationIgnored private var indexByID: [UUID: Int] = [:]
    @ObservationIgnored private var displayPageLimit: Int = 30
    @ObservationIgnored private var lastDisplayTimestamp: Date = .distantPast
    @ObservationIgnored private var itemsVersion: Int = 0
    @ObservationIgnored private var lastRebuiltItemsVersion: Int = -1

    var searchQuery: String = "" {
        didSet {
            if oldValue != searchQuery {
                displayPageLimit = 30
                rebuildSearchCache(preferFirstSelection: true)
                onLayoutHeightMightChange?()
            }
        }
    }

    var selectedItemID: UUID? {
        didSet {
            if oldValue != selectedItemID {
                LiveTextSelectionBridge.shared.clear()
                if isRepeatStripVisible,
                   let selected = selectedMatch?.item,
                   !canRepeatPaste(selected) {
                    isRepeatStripVisible = false
                }
                scheduleAutoPeekIfAppropriate()
            }
        }
    }

    var isPanelOpen: Bool = false
    var isCyclingWithModifier: Bool = false
    var isDraggingRow: Bool = false
    /// Repeat-paste multiplier (`1...50`, resets to `1` every time panel opens/closes).
    var pendingRepeatCount: Int = 1
    /// Shows the ultra-compact bottom repeat stepper strip ONLY when triggered explicitly.
    var isRepeatStripVisible: Bool = false {
        didSet {
            if oldValue != isRepeatStripVisible {
                onLayoutHeightMightChange?()
            }
        }
    }
    /// Inline alias editor state (shows a single compact bottom whisper strip when renaming an item).
    var editingAliasItem: ClipboardItem? {
        didSet {
            if (oldValue == nil) != (editingAliasItem == nil) {
                onLayoutHeightMightChange?()
            }
        }
    }
    var aliasDraftText: String = ""
    private(set) var contentIndexer: MediaContentIndexer?
    var isQuickPeekVisible: Bool = false {
        didSet {
            if oldValue != isQuickPeekVisible {
                if !isQuickPeekVisible {
                    MiniAudioPlayer.shared.stop()
                    InlineVideoPlayerController.shared.stop()
                }
                onQuickPeekChanged?(isQuickPeekVisible)
            }
        }
    }
    var isPaused: Bool = false {
        didSet {
            if oldValue != isPaused {
                onLayoutHeightMightChange?()
            }
        }
    }
    var isAccessibilityTrusted: Bool = AccessibilityService.isTrusted
    var isCommandVInterceptorActive: Bool = false
    var lastDeletedItem: ClipboardItem? {
        didSet {
            if (oldValue == nil) != (lastDeletedItem == nil) {
                onLayoutHeightMightChange?()
            }
        }
    }
    var storageStats: StorageStats = StorageStats(totalCount: 0, pinnedCount: 0, databaseBytes: 0, blobsBytes: 0)

    var searchFocusTrigger: Int = 0
    var keyboardNavigationToken: Int = 0
    var isPointerHoverArmed: Bool = false

    // Hooks wired by AppDelegate / FloatingPanelController
    var onDismissPanel: ((_ immediately: Bool) -> Void)?
    var onLayoutHeightMightChange: (() -> Void)?
    var onQuickPeekChanged: ((Bool) -> Void)?
    var onAcknowledgeSelfWrite: (() -> Void)?
    var onCommandVConfigOrTrustChanged: (() -> Void)?
    var onPauseStateChanged: ((Bool) -> Void)?
    var onNewCapturePulse: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenUpdateWindow: (() -> Void)?
    var onPresentAccessibilityGuide: (() -> Void)?
    var onPresentQuickGuide: (() -> Void)?
    var onAccessibilityRevoked: (() -> Void)?
    var onShowToast: ((String, String) -> Void)?

    private var undoExpirationTask: Task<Void, Never>?
    private var autoPeekTask: Task<Void, Never>?
    private var accessibilityWatchTask: Task<Void, Never>?

    init(
        repository: ClipboardRepository,
        preferencesStore: PreferencesStore = PreferencesStore(),
        autoPasteService: AutoPasteService = AutoPasteService()
    ) {
        self.repository = repository
        self.preferencesStore = preferencesStore
        self.autoPasteService = autoPasteService
        self.updateService = UpdateService(preferencesStore: preferencesStore)
        self.preferences = preferencesStore.load()
        self.contentIndexer = MediaContentIndexer { [weak self] result in
            self?.applyIndexedContent(result)
        }
        reloadFromStore()
    }

    var indexedMediaCount: Int {
        allItems.reduce(0) { count, item in
            let hasContent = (item.ocrText?.isEmpty == false) || (item.visualTags?.isEmpty == false)
            return count + (hasContent ? 1 : 0)
        }
    }

    func startBackgroundContentBackfill() {
        contentIndexer?.enqueueBackfill(
            allItems,
            blobs: repository.blobs,
            enabled: preferences.enableMediaContentIndexing
        )
    }

    func reindexAllMediaContent() {
        contentIndexer?.stop()
        contentIndexer?.resetRetryCooldowns()
        do {
            try repository.clearAllContentIndexes()
            reloadFromStore()
            startBackgroundContentBackfill()
            onShowToast?("已开始后台重新索引图片、视频与文档", "sparkles")
        } catch {
            logger.error("Failed to reset content indexes: \(error.localizedDescription, privacy: .public)")
        }
    }

    func stopBackgroundServices() {
        autoPasteService.cancelPendingRepeatPaste()
        contentIndexer?.stop()
    }

    private func applyIndexedContent(_ result: IndexedContentResult) {
        // When the backing file is temporarily unavailable (e.g. unmounted external drive)
        // or Vision fails at runtime, do NOT overwrite existing metadata or bump `contentIndexVersion`.
        // The indexer's session cooldown prevents tight retries while allowing clean recovery later.
        guard result.didAnalyzeSource else {
            return
        }

        let now = Date()
        do {
            try repository.updateContentIndex(
                id: result.itemID,
                ocrText: result.ocrText,
                visualTags: result.visualTags,
                qrPayload: result.qrPayload,
                indexedAt: now,
                indexVersion: ClipboardItem.currentContentIndexVersion
            )
        } catch {
            logger.error("Failed to persist content index: \(error.localizedDescription, privacy: .public)")
            return
        }

        guard let idx = allItems.firstIndex(where: { $0.id == result.itemID }) else { return }
        allItems[idx].ocrText = result.ocrText
        allItems[idx].visualTags = result.visualTags
        allItems[idx].detectedQRPayload = result.qrPayload
        allItems[idx].contentIndexedAt = now
        allItems[idx].contentIndexVersion = ClipboardItem.currentContentIndexVersion

        // Update cached search & Quick Peek silently without disturbing active browsing or scrolling
        if !searchQuery.isEmpty {
            rebuildSearchCache(preferFirstSelection: false)
        } else if let matchIdx = cachedMatches.firstIndex(where: { $0.item.id == result.itemID }) {
            let old = cachedMatches[matchIdx]
            let updatedMatch = SearchMatch(
                item: allItems[idx],
                score: old.score,
                titleHighlightRanges: old.titleHighlightRanges,
                matchSource: old.matchSource
            )
            cachedMatches[matchIdx] = updatedMatch
            matchByID[result.itemID] = updatedMatch
            if matchIdx < visibleRows.count {
                visibleRows[matchIdx] = RowViewModel.build(
                    from: updatedMatch,
                    index: matchIdx,
                    now: lastDisplayTimestamp,
                    maskSensitive: preferences.maskSensitiveTokens
                )
            }
        }
    }

    // MARK: - O(1) Lookups (Zero Per-Frame Search Work!)

    var matches: [SearchMatch] { cachedMatches }

    var selectedMatch: SearchMatch? {
        if let selectedItemID, let exact = matchByID[selectedItemID] {
            return exact
        }
        return cachedMatches.first
    }

    var selectedIndex: Int? {
        if let selectedItemID, let idx = indexByID[selectedItemID] {
            return idx
        }
        return cachedMatches.isEmpty ? nil : 0
    }

    var pinnedCount: Int {
        allItems.reduce(0) { $0 + ($1.isPinned ? 1 : 0) }
    }

    /// Computes exact compact glass popover height in O(1).
    var preferredPanelHeight: CGFloat {
        let count = totalMatchCount
        var height: CGFloat = 44
        height += 10

        if count == 0 {
            height += 96
        } else {
            let visibleCount = min(count, 6)
            height += CGFloat(visibleCount) * 46 + CGFloat(max(0, visibleCount - 1)) * 3
            let hasPinnedDivider = searchQuery.isEmpty
                && cachedMatches.first?.item.isPinned == true
                && cachedMatches.prefix(visibleCount).contains(where: { !$0.item.isPinned })
            if hasPinnedDivider {
                height += 11
            }
        }

        if isPaused { height += 32 }
        if lastDeletedItem != nil { height += 34 }
        if isRepeatStripVisible { height += 36 }
        if editingAliasItem != nil { height += 38 }

        return min(max(height, 104), 446)
    }

    /// Loads the next batch of rows seamlessly when the user scrolls near the bottom of a long list.
    func loadMoreVisibleRowsIfNeeded() {
        guard hasMorePages else { return }
        let oldLimit = displayPageLimit
        displayPageLimit = min(cachedMatches.count, displayPageLimit + 80)
        guard displayPageLimit > oldLimit else { return }

        let now = lastDisplayTimestamp
        let newSlice = cachedMatches[oldLimit..<displayPageLimit]
        var appended: [RowViewModel] = []
        appended.reserveCapacity(newSlice.count)
        for (offset, match) in newSlice.enumerated() {
            appended.append(
                RowViewModel.build(
                    from: match,
                    index: oldLimit + offset,
                    now: now,
                    maskSensitive: preferences.maskSensitiveTokens
                )
            )
        }
        visibleRows.append(contentsOf: appended)
        hasMorePages = displayPageLimit < cachedMatches.count
    }

    // MARK: - Lifecycle & Persistence

    func reloadFromStore() {
        do {
            allItems = try repository.fetchAll()
            itemsVersion &+= 1
            storageStats = try repository.stats()
            lastDisplayTimestamp = Date()
            rebuildSearchCache(preferFirstSelection: false)
            onLayoutHeightMightChange?()
        } catch {
            logger.error("Failed to fetch clipboard history: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Quietly warms app icons and top visible thumbnails/previews in the background right after launch.
    func prewarmInitialAssets() {
        let bundleIDs = visibleRows.prefix(18).compactMap(\.item.sourceAppBundleID)
        AssetCache.shared.prewarmAppIconsAsync(for: bundleIDs)

        let topItems = Array(visibleRows.prefix(6).map(\.item))
        let blobs = repository.blobs
        Task(priority: .utility) {
            for item in topItems {
                if item.kind == .image, let key = item.thumbnailBlobKey ?? item.imageBlobKey {
                    _ = await AssetCache.shared.loadBlobImageAsync(forKey: key, blobs: blobs, maxPixels: 160)
                }
            }
        }
        prewarmTopItemPreview()
    }

    private func prewarmTopItemPreview() {
        guard let firstItem = cachedMatches.first?.item else { return }
        let blobs = repository.blobs
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        Task(priority: .userInitiated) {
            switch firstItem.kind {
            case .image:
                if let key = firstItem.imageBlobKey {
                    _ = await AssetCache.shared.loadBlobImageAsync(forKey: key, blobs: blobs, maxPixels: 900)
                }
            case .text, .code, .richText:
                _ = await TextPreviewCache.shared.loadPreview(for: firstItem, blobs: blobs, isDark: isDark)
            default:
                break
            }
        }
    }

    func prepareForDisplay() {
        autoPasteService.cancelPendingRepeatPaste()
        isAccessibilityTrusted = AccessibilityService.isTrusted
        isPanelOpen = true
        isCyclingWithModifier = false
        isDraggingRow = false
        pendingRepeatCount = 1
        isRepeatStripVisible = false
        editingAliasItem = nil
        aliasDraftText = ""
        LiveTextSelectionBridge.shared.clear()
        cancelAutoPeek()
        isQuickPeekVisible = false
        isPointerHoverArmed = false
        displayPageLimit = 30

        let now = Date()
        let cacheFresh = searchQuery.isEmpty
            && lastRebuiltItemsVersion == itemsVersion
            && now.timeIntervalSince(lastDisplayTimestamp) < 20
            && !visibleRows.isEmpty

        if !searchQuery.isEmpty {
            lastDisplayTimestamp = now
            searchQuery = "" // triggers rebuildSearchCache via didSet
        } else if !cacheFresh {
            lastDisplayTimestamp = now
            rebuildSearchCache(preferFirstSelection: true)
        }

        // Set selection quietly and kick off top-item preview pre-decode immediately at t=0ms
        // so Window 2 already has decoded content in RAM when it glides out ~70ms later.
        selectedItemID = cachedMatches.first?.item.id
        searchFocusTrigger &+= 1
        prewarmTopItemPreview()
        scheduleAutoPeekIfAppropriate(initialOpen: true)

        // Pre-warm app icons asynchronously (NEVER blocks Frame 0)
        let bundleIDs = visibleRows.prefix(20).compactMap(\.item.sourceAppBundleID)
        AssetCache.shared.prewarmAppIconsAsync(for: bundleIDs)
    }

    func handlePanelDidClose() {
        isPanelOpen = false
        isCyclingWithModifier = false
        isDraggingRow = false
        pendingRepeatCount = 1
        isRepeatStripVisible = false
        editingAliasItem = nil
        aliasDraftText = ""
        LiveTextSelectionBridge.shared.clear()
        cancelAutoPeek()
        MiniAudioPlayer.shared.stop()
        InlineVideoPlayerController.shared.stop()
        isQuickPeekVisible = false
    }

    func toggleQuickPeek() {
        guard selectedMatch != nil else { return }
        cancelAutoPeek()
        isQuickPeekVisible.toggle()
        Haptics.tap(enabled: preferences.playHapticFeedback)
    }

    func refreshAccessibilityStatus() {
        let trusted = AccessibilityService.isTrusted
        let changed = (trusted != isAccessibilityTrusted)
        isAccessibilityTrusted = trusted
        if !trusted {
            onAccessibilityRevoked?()
            return
        }
        if changed {
            onLayoutHeightMightChange?()
        }
        onCommandVConfigOrTrustChanged?()
    }

    func openQuickGuide() {
        onDismissPanel?(false)
        onPresentQuickGuide?()
    }

    func openUpdateChecker() {
        onDismissPanel?(false)
        if !updateService.state.isBusy, updateService.availableRelease == nil {
            updateService.checkNow()
        }
        onOpenUpdateWindow?()
    }

    func beginAccessibilityOnboarding() {
        onDismissPanel?(false)
        if let onPresentAccessibilityGuide {
            onPresentAccessibilityGuide()
            return
        }

        AccessibilityService.openSystemSettings()

        accessibilityWatchTask?.cancel()
        accessibilityWatchTask = Task { [weak self] in
            for _ in 0..<50 {
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled, let self else { return }
                if AccessibilityService.isTrusted {
                    self.handleAccessibilityGranted()
                    return
                }
            }
        }
    }

    func handleAccessibilityGranted() {
        isAccessibilityTrusted = true
        onCommandVConfigOrTrustChanged?()
        onLayoutHeightMightChange?()
    }

    func handleCapturedEvent(_ event: CapturedClipboardEvent) {
        autoPasteService.cancelPendingRepeatPaste()
        do {
            let saved = try repository.saveCaptured(
                event.payload,
                sourceAppBundleID: event.sourceAppBundleID,
                sourceAppName: event.sourceAppName,
                preferences: preferences
            )
            if saved != nil {
                reloadFromStore()
                if let saved {
                    contentIndexer?.enqueueImmediate(
                        saved,
                        blobs: repository.blobs,
                        enabled: preferences.enableMediaContentIndexing
                    )
                }
                if preferences.showMenuBarCapturePulse {
                    onNewCapturePulse?()
                }
            }
        } catch {
            logger.error("Failed to save captured clipboard item: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Navigation (O(1))

    func moveSelection(delta: Int, wrap: Bool = false) {
        guard !cachedMatches.isEmpty else {
            selectedItemID = nil
            return
        }
        isPointerHoverArmed = false
        let currentIdx = selectedIndex ?? 0
        let nextIdx: Int
        if wrap {
            nextIdx = (currentIdx + delta + cachedMatches.count) % cachedMatches.count
        } else {
            nextIdx = min(max(currentIdx + delta, 0), cachedMatches.count - 1)
        }

        // Expand visible page cleanly if keyboard arrows walk past current page boundary
        if nextIdx >= displayPageLimit {
            loadMoreVisibleRowsIfNeeded()
        }

        if nextIdx != currentIdx || selectedItemID == nil {
            selectedItemID = cachedMatches[nextIdx].item.id
            keyboardNavigationToken &+= 1
            Haptics.tap(enabled: preferences.playHapticFeedback)
        }
    }

    func selectByHover(_ id: UUID) {
        guard isPointerHoverArmed, selectedItemID != id else { return }
        selectedItemID = id
    }

    func handleRowDragBegan() {
        isDraggingRow = true
        cancelAutoPeek()
        isQuickPeekVisible = false
    }

    func handleRowDragFinished(item: ClipboardItem, succeeded: Bool) {
        isDraggingRow = false
        guard succeeded else { return }
        do {
            _ = try repository.markUsed(id: item.id, moveToTop: preferences.moveUsedItemToTop)
            reloadFromStore()
        } catch {
            logger.error("Failed to mark dragged item used: \(error.localizedDescription, privacy: .public)")
        }
        Haptics.commit(enabled: preferences.playHapticFeedback)
        handlePanelDidClose()
        onDismissPanel?(false)
    }

    // MARK: - Repeat Paste, Custom Alias & Smart Transforms

    func canRepeatPaste(_ item: ClipboardItem, mode: PasteMode = .original) -> Bool {
        RepeatPastePlan.supportsRepeat(
            kind: item.kind,
            autoPasteEnabled: preferences.autoPasteOnSelect,
            accessibilityTrusted: true,
            asPlainText: mode == .plainText,
            copyOnly: mode == .copyOnly
        )
    }

    func adjustRepeatCount(delta: Int) {
        if delta > 0, let selected = selectedMatch?.item, !canRepeatPaste(selected) {
            onShowToast?("此格式连续粘贴需开启「选中后自动粘贴」", "info.circle")
            return
        }
        let next = min(max(pendingRepeatCount + delta, 1), 50)
        if next != pendingRepeatCount {
            pendingRepeatCount = next
            Haptics.tap(enabled: preferences.playHapticFeedback)
        }
    }

    func openRepeatStrip(for item: ClipboardItem? = nil) {
        let target = item ?? selectedMatch?.item
        if let target, !canRepeatPaste(target) {
            onShowToast?("此格式连续粘贴需开启「选中后自动粘贴」", "info.circle")
            return
        }
        if let item {
            selectedItemID = item.id
        }
        editingAliasItem = nil
        if pendingRepeatCount < 2 {
            pendingRepeatCount = 2
        }
        isRepeatStripVisible = true
    }

    func dismissRepeatStrip(resetCount: Bool = true) {
        isRepeatStripVisible = false
        if resetCount {
            pendingRepeatCount = 1
        }
    }

    func beginEditingAlias(for item: ClipboardItem) {
        isRepeatStripVisible = false
        selectedItemID = item.id
        aliasDraftText = item.customAlias ?? ""
        editingAliasItem = item
    }

    func saveEditingAlias() {
        guard let target = editingAliasItem else { return }
        let draft = aliasDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
        editingAliasItem = nil
        aliasDraftText = ""

        do {
            _ = try repository.updateAlias(id: target.id, alias: draft.isEmpty ? nil : draft)
            reloadFromStore()
            selectedItemID = target.id
            Haptics.tap(enabled: preferences.playHapticFeedback)
            onShowToast?(draft.isEmpty ? "已清除别名" : "已设别名「\(draft)」", "tag.fill")
        } catch {
            logger.error("Failed to save alias: \(error.localizedDescription, privacy: .public)")
        }
    }

    func cancelEditingAlias() {
        editingAliasItem = nil
        aliasDraftText = ""
        searchFocusTrigger &+= 1
    }

    func commitCompressedImage(_ item: ClipboardItem) {
        guard AccessibilityService.isTrusted else {
            handlePanelDidClose()
            onDismissPanel?(true)
            onAccessibilityRevoked?()
            return
        }
        guard let compressedBytes = autoPasteService.writeCompressedImageToPasteboard(
            item: item,
            blobs: repository.blobs
        ) else {
            onShowToast?("压缩图片失败", "exclamationmark.triangle")
            return
        }
        onAcknowledgeSelfWrite?()
        Haptics.commit(enabled: preferences.playHapticFeedback)

        let sizeStr = ByteCountFormatter.string(fromByteCount: compressedBytes, countStyle: .file)
        handlePanelDidClose()
        onDismissPanel?(true)
        if preferences.autoPasteOnSelect {
            autoPasteService.sendCommandV(afterDelayMilliseconds: 40)
            onShowToast?("已压缩至 \(sizeStr) 并粘贴", "arrow.down.right.and.arrow.up.left")
        } else {
            onShowToast?("已压缩至 \(sizeStr) 并复制", "checkmark.circle.fill")
        }
    }

    func saveImageToDesktop(_ item: ClipboardItem) {
        guard let url = autoPasteService.saveImageToDesktop(item: item, blobs: repository.blobs) else {
            onShowToast?("保存图片失败", "exclamationmark.triangle")
            return
        }
        Haptics.commit(enabled: preferences.playHapticFeedback)
        onShowToast?("已保存到桌面：\(url.lastPathComponent)", "square.and.arrow.down")
    }

    func openExternalURLString(_ raw: String) {
        guard let url = ContentClassifier.parseURL(raw) else { return }
        handlePanelDidClose()
        onDismissPanel?(false)
        NSWorkspace.shared.open(url)
    }

    // MARK: - Paste & Item Actions

    func commitSelection(mode: PasteMode, repeatCount: Int? = nil) {
        guard let item = selectedMatch?.item else { return }
        commit(item: item, mode: mode, repeatCount: repeatCount)
    }

    func pasteQuickSlot(_ slot: Int, plainText: Bool = false) {
        let index = slot - 1
        guard index >= 0, index < cachedMatches.count else { return }
        commit(item: cachedMatches[index].item, mode: plainText ? .plainText : .original)
    }

    func commit(item: ClipboardItem, mode: PasteMode, repeatCount: Int? = nil) {
        // HoldV requires Accessibility permission; if revoked at runtime, immediately return to setup.
        guard AccessibilityService.isTrusted else {
            handlePanelDidClose()
            onDismissPanel?(true)
            onAccessibilityRevoked?()
            return
        }

        let requestedCount = min(max(repeatCount ?? pendingRepeatCount, 1), 50)
        let shouldWritePlainText = (mode == .plainText)

        let plan = RepeatPastePlan.resolve(
            requestedCount: requestedCount,
            kind: item.kind,
            copyOnly: mode == .copyOnly,
            asPlainText: shouldWritePlainText,
            autoPasteEnabled: preferences.autoPasteOnSelect,
            accessibilityTrusted: true
        )

        let wrote: Bool
        if plan.pasteboardTextCopies > 1 {
            let sep = item.plainText.contains(where: \.isNewline) ? "\n" : ""
            autoPasteService.writeRawString(
                Array(repeating: item.plainText, count: plan.pasteboardTextCopies).joined(separator: sep)
            )
            wrote = true
        } else {
            wrote = autoPasteService.writeToPasteboard(
                item: item,
                blobs: repository.blobs,
                asPlainText: shouldWritePlainText
            )
        }

        guard wrote else {
            onShowToast?("内容文件已不可用", "exclamationmark.triangle")
            return
        }

        onAcknowledgeSelfWrite?()

        do {
            _ = try repository.markUsed(id: item.id, moveToTop: preferences.moveUsedItemToTop)
            reloadFromStore()
        } catch {
            logger.error("Failed to mark item used: \(error.localizedDescription, privacy: .public)")
        }

        Haptics.commit(enabled: preferences.playHapticFeedback)

        handlePanelDidClose()
        onDismissPanel?(true)

        if plan.syntheticPasteCount > 0 {
            autoPasteService.sendCommandV(afterDelayMilliseconds: 40, repeatCount: plan.syntheticPasteCount)
            if plan.syntheticPasteCount > 1 {
                onShowToast?("正在连续粘贴 \(plan.syntheticPasteCount) 次", "repeat")
            }
        } else {
            let msg: String
            if plan.deliveredCopies > 1 {
                msg = "已复制 \(plan.deliveredCopies) 份到剪贴板"
            } else if plan.downgradedFromRepeat {
                msg = "已复制 1 份（此格式连贴需开启「选中后自动粘贴」）"
            } else {
                msg = shouldWritePlainText ? "已复制纯文本" : "已复制到剪贴板"
            }
            onShowToast?(msg, "checkmark.circle.fill")
        }
    }

    func copyCustomTextOnly(_ text: String, label: String) {
        autoPasteService.writeRawString(text)
        onAcknowledgeSelfWrite?()
        Haptics.tap(enabled: preferences.playHapticFeedback)
        onShowToast?("已复制 \(label)", "checkmark.circle.fill")
    }

    func pasteCustomText(_ text: String, label: String) {
        guard AccessibilityService.isTrusted else {
            handlePanelDidClose()
            onDismissPanel?(true)
            onAccessibilityRevoked?()
            return
        }
        autoPasteService.writeRawString(text)
        onAcknowledgeSelfWrite?()
        Haptics.commit(enabled: preferences.playHapticFeedback)

        handlePanelDidClose()
        onDismissPanel?(true)
        if preferences.autoPasteOnSelect {
            autoPasteService.sendCommandV(afterDelayMilliseconds: 40)
        } else {
            onShowToast?("已复制 \(label)", "checkmark.circle.fill")
        }
    }

    func togglePinSelected() {
        guard let item = selectedMatch?.item else { return }
        togglePin(item)
    }

    func togglePin(_ item: ClipboardItem) {
        do {
            if let updated = try repository.togglePin(id: item.id) {
                reloadFromStore()
                selectedItemID = updated.id
                Haptics.tap(enabled: preferences.playHapticFeedback)
            }
        } catch {
            logger.error("Failed to toggle pin: \(error.localizedDescription, privacy: .public)")
        }
    }

    func deleteSelected() {
        guard let item = selectedMatch?.item else { return }
        delete(item)
    }

    func delete(_ item: ClipboardItem) {
        let oldIndex = indexByID[item.id]

        do {
            // Release any previously superseded pending-undo item's protected blobs
            if let superseded = lastDeletedItem {
                repository.releaseProtectedUndoBlobs(for: superseded.id)
            }
            guard let deleted = try repository.delete(id: item.id) else { return }
            lastDeletedItem = deleted
            reloadFromStore()

            if let oldIndex, !cachedMatches.isEmpty {
                let targetIdx = min(oldIndex, cachedMatches.count - 1)
                selectedItemID = cachedMatches[targetIdx].item.id
            } else {
                selectedItemID = cachedMatches.first?.item.id
            }

            if cachedMatches.isEmpty {
                isQuickPeekVisible = false
            }

            Haptics.tap(enabled: preferences.playHapticFeedback)
            scheduleUndoExpiration()
        } catch {
            logger.error("Failed to delete item: \(error.localizedDescription, privacy: .public)")
        }
    }

    func undoLastDelete() {
        guard let item = lastDeletedItem else { return }
        undoExpirationTask?.cancel()
        undoExpirationTask = nil
        do {
            try repository.restore(item)
            lastDeletedItem = nil
            reloadFromStore()
            selectedItemID = item.id
            Haptics.commit(enabled: preferences.playHapticFeedback)
        } catch {
            logger.error("Failed to restore deleted item: \(error.localizedDescription, privacy: .public)")
        }
    }

    func clearUnpinnedHistory() {
        undoExpirationTask?.cancel()
        lastDeletedItem = nil
        do {
            try repository.clearUnpinned()
            AssetCache.shared.clearImages()
            FilePreviewService.shared.clearCache()
            TextPreviewCache.shared.clearCache()
            reloadFromStore()
            onShowToast?("已清空未置顶历史（置顶项已保留）", "trash")
        } catch {
            logger.error("Failed to clear unpinned history: \(error.localizedDescription, privacy: .public)")
        }
    }

    func openSelectedExternal() {
        guard let item = selectedMatch?.item else { return }
        switch item.kind {
        case .link:
            if let url = item.parsedURL {
                handlePanelDidClose()
                onDismissPanel?(false)
                NSWorkspace.shared.open(url)
            }
        case .file:
            let existingURLs = item.filePaths
                .filter { FileManager.default.fileExists(atPath: $0) }
                .map { URL(fileURLWithPath: $0) }
            if !existingURLs.isEmpty {
                handlePanelDidClose()
                onDismissPanel?(false)
                NSWorkspace.shared.activateFileViewerSelecting(existingURLs)
            }
        default:
            break
        }
    }

    func togglePaused() {
        isPaused.toggle()
        onPauseStateChanged?(isPaused)
        Haptics.tap(enabled: preferences.playHapticFeedback)
        if isPaused {
            onShowToast?("已暂停剪贴板记录", "pause.circle.fill")
        } else {
            onShowToast?("已恢复剪贴板记录", "play.circle.fill")
        }
    }

    // MARK: - Preferences Updates

    func updatePreferences(_ mutate: (inout AppPreferences) -> Void) {
        let oldCommandVMode = preferences.commandVMode
        let oldMax = preferences.maxHistoryCount
        let oldRetention = preferences.retentionDays
        let oldIndexing = preferences.enableMediaContentIndexing
        let oldMask = preferences.maskSensitiveTokens

        mutate(&preferences)
        preferencesStore.save(preferences)

        if preferences.commandVMode != oldCommandVMode {
            onCommandVConfigOrTrustChanged?()
        }
        if preferences.maxHistoryCount != oldMax || preferences.retentionDays != oldRetention {
            try? repository.applyRetention(preferences: preferences)
            reloadFromStore()
        } else if preferences.maskSensitiveTokens != oldMask {
            rebuildSearchCache(preferFirstSelection: false)
        }
        if preferences.enableMediaContentIndexing != oldIndexing {
            if preferences.enableMediaContentIndexing {
                startBackgroundContentBackfill()
            } else {
                contentIndexer?.stop()
            }
        }
    }

    // MARK: - Search & ViewModel Cache Builder

    private func rebuildSearchCache(preferFirstSelection: Bool) {
        let results = FuzzySearchEngine.search(
            items: allItems,
            query: searchQuery,
            category: .all
        )
        cachedMatches = results
        totalMatchCount = results.count

        var byID: [UUID: SearchMatch] = [:]
        var idxMap: [UUID: Int] = [:]
        byID.reserveCapacity(results.count)
        idxMap.reserveCapacity(results.count)
        for (i, match) in results.enumerated() {
            byID[match.item.id] = match
            idxMap[match.item.id] = i
        }
        matchByID = byID
        indexByID = idxMap

        let limit = min(results.count, displayPageLimit)
        let now = lastDisplayTimestamp
        var rows: [RowViewModel] = []
        rows.reserveCapacity(limit)
        for i in 0..<limit {
            rows.append(
                RowViewModel.build(
                    from: results[i],
                    index: i,
                    now: now,
                    maskSensitive: preferences.maskSensitiveTokens
                )
            )
        }
        visibleRows = rows
        hasMorePages = limit < results.count
        if searchQuery.isEmpty {
            lastRebuiltItemsVersion = itemsVersion
        }

        ensureValidSelection(preferFirst: preferFirstSelection)
    }

    // MARK: - Auto-Peek Intelligence

    /// Auto-previews every previewable clipboard item smoothly so the companion card stays rock-steady
    /// while browsing — heavy players & Quick Look views debounce internally to preserve locked 120Hz hover.
    private func shouldAutoPeek(_ item: ClipboardItem) -> Bool {
        switch item.kind {
        case .image, .file, .color, .richText, .code, .link:
            return true
        case .text:
            return !item.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func scheduleAutoPeekIfAppropriate(initialOpen: Bool = false) {
        cancelAutoPeek()
        guard isPanelOpen else { return }

        guard let item = selectedMatch?.item else {
            isQuickPeekVisible = false
            return
        }

        guard shouldAutoPeek(item) else {
            if isQuickPeekVisible {
                isQuickPeekVisible = false
            }
            return
        }

        if isQuickPeekVisible {
            MiniAudioPlayer.shared.stop()
            if InlineVideoPlayerController.shared.activePath != item.filePaths.first {
                InlineVideoPlayerController.shared.stop()
            }
            return
        }

        // Choreographed two-window entrance: Window 1 establishes at t=0ms, then Window 2 glides out
        // cleanly from behind Window 1's edge ~70ms later (50ms under Reduce Motion).
        let targetID = item.id
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let delayMs: Int = if initialOpen {
            reduceMotion ? 50 : 70
        } else {
            75
        }
        autoPeekTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self,
                  self.isPanelOpen,
                  self.selectedMatch?.item.id == targetID else {
                return
            }
            self.isQuickPeekVisible = true
        }
    }

    private func cancelAutoPeek() {
        autoPeekTask?.cancel()
        autoPeekTask = nil
    }

    private func ensureValidSelection(preferFirst: Bool) {
        guard !cachedMatches.isEmpty else {
            selectedItemID = nil
            return
        }
        if preferFirst {
            selectedItemID = cachedMatches[0].item.id
            return
        }
        if let selectedItemID, matchByID[selectedItemID] != nil {
            return
        }
        selectedItemID = cachedMatches[0].item.id
    }

    private func scheduleUndoExpiration() {
        undoExpirationTask?.cancel()
        undoExpirationTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled, let self else { return }
            self.lastDeletedItem = nil
            self.repository.releaseProtectedUndoBlobs()
            try? self.repository.collectGarbage()
            self.reloadFromStore()
        }
    }
}
