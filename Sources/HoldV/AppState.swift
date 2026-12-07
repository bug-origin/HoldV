import AppKit
import Foundation
import HoldVCore
import Observation
import os

enum PanelDropRegion {
    case outside
    case searchField
    case insidePanel
}

enum PanelDismissStyle {
    /// Smooth reverse-staggered close animation (Escape, click outside, menu bar toggle, copy-only).
    case smooth
    /// Crisp unified close animation (~120ms) that finishes orderOut before posting synthetic Cmd+V.
    case fastCommit
    /// Instant orderOut without animation (app suspend / Accessibility alerts).
    case immediate
}

/// Active Vision Magic Wand result displayed in Quick Peek so pressing `Return` pastes the cutout/sticker/redacted PNG directly.
struct ActiveImageMagicOverride {
    let itemID: UUID
    let pngData: Data
    let actionLabel: String
    let toastSymbol: String
    let desktopPrefix: String
}

/// Active macOS on-device offline translation shown in Quick Peek so pressing `Return` pastes the translated text directly.
struct ActiveTextTranslationOverride {
    let itemID: UUID
    let translatedText: String
}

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
                if activeImageMagicOverride?.itemID != selectedItemID {
                    activeImageMagicOverride = nil
                }
                if activeTextTranslationOverride?.itemID != selectedItemID {
                    activeTextTranslationOverride = nil
                }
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
    /// Repeat-paste multiplier (`1...RepeatPastePlan.maxRepeatCount`, resets to `1` every time panel opens/closes).
    var pendingRepeatCount: Int = 1
    /// Draft custom number typed inside the Repeat Count dock.
    var repeatInputText: String = ""
    /// Monotonic token to focus the Repeat Count numeric field reliably inside a non-activating NSPanel.
    var repeatInputFocusTrigger: Int = 0
    /// Adaptive 3-number repeat-count recommender persisted across launches (`[5, 10, 100]` initially).
    private(set) var repeatRecommender: RepeatCountRecommender
    /// Shows the Repeat Count floating card below Quick Peek when triggered explicitly (double ⌘V, menu, or repeat button).
    var isRepeatStripVisible: Bool = false {
        didSet {
            if oldValue != isRepeatStripVisible {
                onRepeatPanelChanged?(isRepeatStripVisible)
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

    /// Active Vision Magic Wand preview override (Cutout / Sticker / Smart Redact) for the currently selected image.
    var activeImageMagicOverride: ActiveImageMagicOverride? = nil
    /// Active offline translation preview override for the currently selected text item.
    var activeTextTranslationOverride: ActiveTextTranslationOverride? = nil
    /// Monotonic token incremented when Escape cancels an active Magic Wand or Translation preview back to original.
    var clearImageMagicToken: Int = 0
    @ObservationIgnored private var imageMagicContextTask: Task<Void, Never>?
    var searchFocusTrigger: Int = 0
    var keyboardNavigationToken: Int = 0
    var languageRevision: Int = 0
    var isPointerHoverArmed: Bool = false

    // Hooks wired by AppDelegate / FloatingPanelController
    var onDismissPanel: ((_ style: PanelDismissStyle, _ completion: (() -> Void)?) -> Void)?
    var onLayoutHeightMightChange: (() -> Void)?
    var onQuickPeekChanged: ((Bool) -> Void)?
    var onRepeatPanelChanged: ((Bool) -> Void)?
    var onClassifyDropPoint: ((NSPoint) -> PanelDropRegion)?
    var onDragOutsideChanged: ((Bool) -> Void)?
    var onAcknowledgeSelfWrite: (() -> Void)?
    var onCommandVConfigOrTrustChanged: (() -> Void)?
    var onPauseStateChanged: ((Bool) -> Void)?
    var onNewCapturePulse: (() -> Void)?
    var onItemCaptured: ((ClipboardItem) -> Void)?
    var onNotchIslandPreferenceChanged: ((Bool) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenUpdateWindow: (() -> Void)?
    var onPresentAccessibilityGuide: (() -> Void)?
    var onPresentQuickGuide: (() -> Void)?
    var onAccessibilityRevoked: (() -> Void)?
    var onLanguageChanged: (() -> Void)?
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
        self.repeatRecommender = preferencesStore.loadRepeatRecommender()
        L10n.setPreference(self.preferences.language)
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
            onShowToast?(
                L10n.pick(
                    zh: "已开始后台重新索引图片、视频与文档",
                    en: "Re-indexing images, videos, and documents in the background",
                    ja: "画像・動画・書類の再インデックスを開始しました",
                    ko: "이미지, 비디오, 문서 백그라운드 재인덱싱을 시작했습니다",
                    es: "Reindexando imágenes, videos y documentos en segundo plano"
                ),
                "sparkles"
            )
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
        repeatInputText = ""
        isRepeatStripVisible = false
        editingAliasItem = nil
        aliasDraftText = ""
        activeImageMagicOverride = nil
        activeTextTranslationOverride = nil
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
        repeatInputText = ""
        isRepeatStripVisible = false
        editingAliasItem = nil
        aliasDraftText = ""
        activeImageMagicOverride = nil
        activeTextTranslationOverride = nil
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

    func requestDismissPanel(_ style: PanelDismissStyle, completion: (() -> Void)? = nil) {
        if let onDismissPanel {
            onDismissPanel(style, completion)
        } else {
            handlePanelDidClose()
            completion?()
        }
    }

    func openQuickGuide() {
        requestDismissPanel(.smooth)
        onPresentQuickGuide?()
    }

    func openUpdateChecker() {
        requestDismissPanel(.smooth)
        if !updateService.state.isBusy, updateService.availableRelease == nil {
            updateService.checkNow()
        }
        onOpenUpdateWindow?()
    }

    func beginAccessibilityOnboarding() {
        requestDismissPanel(.smooth)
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
                if let saved, preferences.enableNotchIsland {
                    onItemCaptured?(saved)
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
        isRepeatStripVisible = false
    }

    func handleRowDragOutsideChanged(_ isOutside: Bool) {
        onDragOutsideChanged?(isOutside)
    }

    func handleRowDragFinished(_ completion: RowDragCompletion) {
        isDraggingRow = false
        onDragOutsideChanged?(false)
        let item = completion.item

        if completion.succeededNatively {
            do {
                _ = try repository.markUsed(id: item.id, moveToTop: preferences.moveUsedItemToTop)
                reloadFromStore()
            } catch {
                logger.error("Failed to mark dragged item used: \(error.localizedDescription, privacy: .public)")
            }
            Haptics.commit(enabled: preferences.playHapticFeedback)
            requestDismissPanel(.smooth)
            return
        }

        // 1. If dropped onto HoldV's own search bar, populate the search box cleanly.
        let region = onClassifyDropPoint?(completion.dropScreenPoint) ?? .outside
        if region == .searchField {
            let singleLine = item.plainText
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: " ")
            if !singleLine.isEmpty {
                searchQuery = String(singleLine.prefix(120))
                searchFocusTrigger &+= 1
                Haptics.tap(enabled: preferences.playHapticFeedback)
            }
            return
        }

        // 2. If dropped back inside HoldV's list / companion windows, treat as a cancelled drag.
        guard region == .outside else { return }

        // 3. Visual-drag-to-paste for text items: looks like native drag-and-drop on screen,
        //    and on release directly hides HoldV, clicks the exact drop coordinate to focus the
        //    target `<input>`, and inserts the text via pasteboard + Cmd+V (100% reliable across
        //    every browser, Electron, WeChat, Terminal, and native macOS text field).
        guard completion.isVisualTextDrag,
              AccessibilityService.isTrusted else {
            return
        }

        let target = DropTargetInspector.inspectDropTarget(at: completion.dropScreenPoint)
        guard target.isAllowed else { return }

        let cgPoint = DropTargetInspector.cgPoint(fromAppKit: completion.dropScreenPoint)
        let asPlainText = completion.optionHeld
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let needsAppActivation = (target.targetPID != nil && target.targetPID != frontmostPID)
        let focusSettleMs = needsAppActivation ? 115 : 65

        do {
            _ = try repository.markUsed(id: item.id, moveToTop: preferences.moveUsedItemToTop)
            reloadFromStore()
        } catch {
            logger.error("Failed to mark dragged item used: \(error.localizedDescription, privacy: .public)")
        }
        Haptics.commit(enabled: preferences.playHapticFeedback)

        requestDismissPanel(.immediate) { [weak self] in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(20))
                AutoPasteService.postLeftClick(at: cgPoint)
                try? await Task.sleep(for: .milliseconds(focusSettleMs))
                guard let self else { return }
                let wrote = self.autoPasteService.writeToPasteboard(
                    item: item,
                    blobs: self.repository.blobs,
                    asPlainText: asPlainText
                )
                guard wrote else { return }
                self.onAcknowledgeSelfWrite?()
                self.autoPasteService.sendCommandV(afterDelayMilliseconds: 15, repeatCount: 1)
            }
        }
    }

    // MARK: - Repeat Paste, Custom Alias & Smart Transforms

    var recommendedRepeatCounts: [Int] {
        repeatRecommender.recommendedCounts
    }

    /// Parsed custom repeat count from the Repeat Count dock input (if non-empty and >= 1).
    var parsedRepeatInputCount: Int? {
        let digits = repeatInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !digits.isEmpty, let value = Int(digits), value >= 1 else { return nil }
        return min(value, RepeatPastePlan.maxRepeatCount)
    }

    /// Active repeat count displayed on the primary Paste action inside the Repeat Count dock.
    var effectiveRepeatStripCount: Int {
        parsedRepeatInputCount ?? pendingRepeatCount
    }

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
            onShowToast?(
                L10n.pick(
                    zh: "此格式连续粘贴需开启「选中后自动粘贴」",
                    en: "Repeat paste for this format requires Auto-Paste on Select",
                    ja: "この形式の連続ペーストには「選択時に自動ペースト」が必要です",
                    ko: "이 형식의 연속 붙여넣기에는 '선택 시 자동 붙여넣기'가 필요합니다",
                    es: "El pegado repetido de este formato requiere pegado automático"
                ),
                "info.circle"
            )
            return
        }
        let base = parsedRepeatInputCount ?? pendingRepeatCount
        let next = min(max(base + delta, 1), RepeatPastePlan.maxRepeatCount)
        if next != pendingRepeatCount || (isRepeatStripVisible && parsedRepeatInputCount != next) {
            pendingRepeatCount = next
            if isRepeatStripVisible {
                repeatInputText = next > 1 ? "\(next)" : ""
            }
            Haptics.tap(enabled: preferences.playHapticFeedback)
        }
    }

    func openRepeatStrip(for item: ClipboardItem? = nil) {
        let target = item ?? selectedMatch?.item
        if let target, !canRepeatPaste(target) {
            onShowToast?(
                L10n.pick(
                    zh: "此格式连续粘贴需开启「选中后自动粘贴」",
                    en: "Repeat paste for this format requires Auto-Paste on Select",
                    ja: "この形式の連続ペーストには「選択時に自動ペースト」が必要です",
                    ko: "이 형식의 연속 붙여넣기에는 '선택 시 자동 붙여넣기'가 필요합니다",
                    es: "El pegado repetido de este formato requiere pegado automático"
                ),
                "info.circle"
            )
            return
        }
        if let item {
            selectedItemID = item.id
        }
        editingAliasItem = nil
        if pendingRepeatCount > 1 && repeatInputText.isEmpty {
            repeatInputText = "\(pendingRepeatCount)"
        }
        // Ensure the Content Preview Card is open so the Repeat Count card docks cleanly underneath it
        if selectedMatch != nil && !isQuickPeekVisible {
            cancelAutoPeek()
            isQuickPeekVisible = true
        }
        let wasVisible = isRepeatStripVisible
        isRepeatStripVisible = true
        repeatInputFocusTrigger &+= 1
        if !wasVisible {
            Haptics.tap(enabled: preferences.playHapticFeedback)
        }
    }

    func dismissRepeatStrip(resetCount: Bool = true) {
        let wasVisible = isRepeatStripVisible
        isRepeatStripVisible = false
        repeatInputText = ""
        if resetCount {
            pendingRepeatCount = 1
        }
        searchFocusTrigger &+= 1
        if wasVisible {
            Haptics.tap(enabled: preferences.playHapticFeedback)
        }
    }

    func commitRepeatFromStrip(plainText: Bool = false) {
        let count = effectiveRepeatStripCount
        commitSelection(mode: plainText ? .plainText : .original, repeatCount: count)
    }

    private func recordRepeatCountUsage(_ count: Int) {
        guard count >= 2 else { return }
        repeatRecommender.record(count)
        preferencesStore.saveRepeatRecommender(repeatRecommender)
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
            onShowToast?(
                draft.isEmpty
                    ? L10n.pick(zh: "已清除别名", en: "Alias cleared", ja: "エイリアスを削除しました", ko: "별칭을 지웠습니다", es: "Alias borrado")
                    : L10n.pick(
                        zh: "已设别名「\(draft)」",
                        en: "Alias set to \"\(draft)\"",
                        ja: "エイリアスを「\(draft)」に設定しました",
                        ko: "별칭을 '\(draft)'(으)로 설정했습니다",
                        es: "Alias establecido: «\(draft)»"
                    ),
                "tag.fill"
            )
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
            requestDismissPanel(.immediate)
            onAccessibilityRevoked?()
            return
        }
        guard let compressedBytes = autoPasteService.writeCompressedImageToPasteboard(
            item: item,
            blobs: repository.blobs
        ) else {
            onShowToast?(
                L10n.pick(zh: "压缩图片失败", en: "Failed to compress image", ja: "画像の圧縮に失敗しました", ko: "이미지 압축 실패", es: "No se pudo comprimir la imagen"),
                "exclamationmark.triangle"
            )
            return
        }
        onAcknowledgeSelfWrite?()
        Haptics.commit(enabled: preferences.playHapticFeedback)

        let sizeStr = ByteCountFormatter.string(fromByteCount: compressedBytes, countStyle: .file)
        if preferences.autoPasteOnSelect {
            requestDismissPanel(.fastCommit) { [weak self] in
                self?.autoPasteService.sendCommandV(afterDelayMilliseconds: 20)
            }
            onShowToast?(
                L10n.pick(
                    zh: "已压缩至 \(sizeStr) 并粘贴",
                    en: "Compressed to \(sizeStr) & pasted",
                    ja: "\(sizeStr) に圧縮してペーストしました",
                    ko: "\(sizeStr)로 압축하여 붙여넣었습니다",
                    es: "Comprimido a \(sizeStr) y pegado"
                ),
                "arrow.down.right.and.arrow.up.left"
            )
        } else {
            requestDismissPanel(.smooth)
            onShowToast?(
                L10n.pick(
                    zh: "已压缩至 \(sizeStr) 并复制",
                    en: "Compressed to \(sizeStr) & copied",
                    ja: "\(sizeStr) に圧縮してコピーしました",
                    ko: "\(sizeStr)로 압축하여 복사했습니다",
                    es: "Comprimido a \(sizeStr) y copiado"
                ),
                "checkmark.circle.fill"
            )
        }
    }

    func saveImageToDesktop(_ item: ClipboardItem) {
        guard let url = autoPasteService.saveImageToDesktop(item: item, blobs: repository.blobs) else {
            onShowToast?(
                L10n.pick(zh: "保存图片失败", en: "Failed to save image", ja: "画像の保存に失敗しました", ko: "이미지 저장 실패", es: "No se pudo guardar la imagen"),
                "exclamationmark.triangle"
            )
            return
        }
        Haptics.commit(enabled: preferences.playHapticFeedback)
        onShowToast?(
            L10n.pick(
                zh: "已保存到桌面：\(url.lastPathComponent)",
                en: "Saved to Desktop: \(url.lastPathComponent)",
                ja: "デスクトップに保存：\(url.lastPathComponent)",
                ko: "데스크탑에 저장됨: \(url.lastPathComponent)",
                es: "Guardado en el Escritorio: \(url.lastPathComponent)"
            ),
            "square.and.arrow.down"
        )
    }

    /// Converts decoded Base64 / Data-URI / SVG / captured video-frame bytes into a real image and pastes or copies it.
    func pasteConvertedImage(data: Data, isSVG: Bool, label: String) {
        guard AccessibilityService.isTrusted else {
            requestDismissPanel(.immediate)
            onAccessibilityRevoked?()
            return
        }
        guard autoPasteService.writeImageDataToPasteboard(data, isSVG: isSVG) else {
            onShowToast?(
                L10n.pick(zh: "图片转换失败", en: "Image conversion failed", ja: "画像の変換に失敗しました", ko: "이미지 변환 실패", es: "Error al convertir la imagen"),
                "exclamationmark.triangle"
            )
            return
        }
        onAcknowledgeSelfWrite?()
        Haptics.commit(enabled: preferences.playHapticFeedback)

        if preferences.autoPasteOnSelect {
            requestDismissPanel(.fastCommit) { [weak self] in
                self?.autoPasteService.sendCommandV(afterDelayMilliseconds: 20)
            }
            onShowToast?(
                L10n.pick(
                    zh: "已转为图片并粘贴",
                    en: "Converted to image & pasted",
                    ja: "画像に変換してペーストしました",
                    ko: "이미지로 변환하여 붙여넣었습니다",
                    es: "Convertido a imagen y pegado"
                ),
                "photo.badge.checkmark"
            )
        } else {
            requestDismissPanel(.smooth)
            onShowToast?(
                L10n.pick(
                    zh: "已复制为图片（\(label)）",
                    en: "Copied as image (\(label))",
                    ja: "画像としてコピーしました（\(label)）",
                    ko: "이미지로 복사됨 (\(label))",
                    es: "Copiado como imagen (\(label))"
                ),
                "photo.badge.checkmark"
            )
        }
    }

    /// Saves decoded Base64 / Data-URI / SVG image bytes straight to ~/Desktop.
    func saveConvertedImageToDesktop(data: Data, isSVG: Bool, fileExtension: String) {
        guard let url = autoPasteService.saveRawImageDataToDesktop(
            data,
            isSVG: isSVG,
            suggestedExtension: fileExtension
        ) else {
            onShowToast?(
                L10n.pick(zh: "保存图片失败", en: "Failed to save image", ja: "画像の保存に失敗しました", ko: "이미지 저장 실패", es: "No se pudo guardar la imagen"),
                "exclamationmark.triangle"
            )
            return
        }
        Haptics.commit(enabled: preferences.playHapticFeedback)
        onShowToast?(
            L10n.pick(
                zh: "已保存到桌面：\(url.lastPathComponent)",
                en: "Saved to Desktop: \(url.lastPathComponent)",
                ja: "デスクトップに保存：\(url.lastPathComponent)",
                ko: "데스크탑에 저장됨: \(url.lastPathComponent)",
                es: "Guardado en el Escritorio: \(url.lastPathComponent)"
            ),
            "square.and.arrow.down"
        )
    }

    /// Encodes a clipboard image or image file to a Base64 Data-URI string and pastes/copies it.
    func copyImageAsBase64(_ item: ClipboardItem) {
        guard let uri = autoPasteService.encodeImageAsBase64DataURI(item: item, blobs: repository.blobs) else {
            onShowToast?(
                L10n.pick(
                    zh: "图片过大或无法编码为 Base64（上限 2.5 MB）",
                    en: "Image too large or unreadable for Base64 (2.5 MB max)",
                    ja: "画像が大きすぎるため Base64 化できません（上限 2.5 MB）",
                    ko: "이미지가 너무 크거나 Base64로 인코딩할 수 없습니다 (최대 2.5 MB)",
                    es: "Imagen demasiado grande para Base64 (máx. 2.5 MB)"
                ),
                "exclamationmark.triangle"
            )
            return
        }
        pasteCustomText(uri, label: "Base64")
    }

    func openExternalURLString(_ raw: String) {
        guard let url = ContentClassifier.parseURL(raw) else { return }
        requestDismissPanel(.smooth)
        NSWorkspace.shared.open(url)
    }

    func clearActiveImageMagicOverride() {
        activeImageMagicOverride = nil
        activeTextTranslationOverride = nil
        clearImageMagicToken &+= 1
        Haptics.tap(enabled: preferences.playHapticFeedback)
    }

    /// Pastes (or copies) a Vision Magic Wand PNG result (transparent Cutout, white-border Sticker, or Redacted screenshot).
    func pasteMagicImage(pngData: Data, label: String, symbol: String) {
        guard AccessibilityService.isTrusted else {
            requestDismissPanel(.immediate)
            onAccessibilityRevoked?()
            return
        }
        guard autoPasteService.writeImageDataToPasteboard(pngData, isSVG: false) else {
            onShowToast?(
                L10n.pick(zh: "图片处理失败", en: "Image processing failed", ja: "画像の処理に失敗しました", ko: "이미지 처리 실패", es: "Error al procesar la imagen"),
                "exclamationmark.triangle"
            )
            return
        }
        onAcknowledgeSelfWrite?()
        Haptics.commit(enabled: preferences.playHapticFeedback)

        if preferences.autoPasteOnSelect {
            requestDismissPanel(.fastCommit) { [weak self] in
                self?.autoPasteService.sendCommandV(afterDelayMilliseconds: 20)
            }
            onShowToast?(
                L10n.pick(
                    zh: "已粘贴\(label)",
                    en: "Pasted \(label)",
                    ja: "\(label)をペーストしました",
                    ko: "\(label) 붙여넣기 완료",
                    es: "Pegado: \(label)"
                ),
                symbol
            )
        } else {
            requestDismissPanel(.smooth)
            onShowToast?(
                L10n.pick(
                    zh: "已复制\(label)",
                    en: "Copied \(label)",
                    ja: "\(label)をコピーしました",
                    ko: "\(label) 복사됨",
                    es: "Copiado: \(label)"
                ),
                symbol
            )
        }
    }

    /// Saves a Vision Magic Wand PNG result straight to ~/Desktop with a descriptive prefix.
    func saveMagicPNGToDesktop(pngData: Data, prefix: String) {
        guard let url = autoPasteService.saveRawImageDataToDesktop(
            pngData,
            isSVG: false,
            suggestedExtension: "png",
            prefix: prefix
        ) else {
            onShowToast?(
                L10n.pick(zh: "保存图片失败", en: "Failed to save image", ja: "画像の保存に失敗しました", ko: "이미지 저장 실패", es: "No se pudo guardar la imagen"),
                "exclamationmark.triangle"
            )
            return
        }
        Haptics.commit(enabled: preferences.playHapticFeedback)
        onShowToast?(
            L10n.pick(
                zh: "已保存到桌面：\(url.lastPathComponent)",
                en: "Saved to Desktop: \(url.lastPathComponent)",
                ja: "デスクトップに保存：\(url.lastPathComponent)",
                ko: "데스크탑에 저장됨: \(url.lastPathComponent)",
                es: "Guardado en el Escritorio: \(url.lastPathComponent)"
            ),
            "square.and.arrow.down"
        )
    }

    /// Resolves an image item (clipboard PNG blob or local image file) into an offline Vision Magic source.
    func imageMagicSource(for item: ClipboardItem) -> ImageMagicSource? {
        if item.kind == .image, let key = item.imageBlobKey {
            let url = repository.blobs.url(forKey: key)
            if FileManager.default.fileExists(atPath: url.path) {
                return ImageMagicSource(cacheKey: "blob:\(key)", fileURL: url)
            }
        }
        if let path = item.singleImageFilePath, FileManager.default.fileExists(atPath: path) {
            return ImageMagicSource(cacheKey: "file:\(path)", fileURL: URL(fileURLWithPath: path))
        }
        return nil
    }

    /// One-click right-click action: offline foreground cutout (or die-cut white-border sticker) and immediate paste.
    func magicCutoutAndPaste(_ item: ClipboardItem, stickerBorder: Bool) {
        guard let source = imageMagicSource(for: item) else { return }
        imageMagicContextTask?.cancel()
        imageMagicContextTask = Task { [weak self] in
            let outcome = await ImageMagicService.shared.extractSubjectLift(from: source)
            guard !Task.isCancelled, let self else { return }
            switch outcome {
            case .ready(let artifact):
                guard let rendered = await ImageMagicService.shared.renderSubjectCutout(
                    artifact: artifact,
                    stickerBorder: stickerBorder
                ), !Task.isCancelled else {
                    self.onShowToast?(
                        L10n.pick(zh: "抠图渲染失败", en: "Cutout rendering failed", ja: "切り抜きに失敗しました", ko: "누끼 생성 실패", es: "Error al recortar"),
                        "exclamationmark.triangle"
                    )
                    return
                }
                self.pasteMagicImage(
                    pngData: rendered.pngData,
                    label: rendered.actionLabel,
                    symbol: stickerBorder ? "face.smiling" : "sparkles"
                )
            case .noSubjectFound:
                self.onShowToast?(
                    L10n.pick(zh: "未在图中识别到可分离的主体", en: "No foreground subject detected", ja: "切り抜き対象が見つかりませんでした", ko: "분리할 피사체를 찾지 못했습니다", es: "No se detectó ningún sujeto"),
                    "sparkles"
                )
            case .failed:
                self.onShowToast?(
                    L10n.pick(zh: "无法处理此图片", en: "Could not process image", ja: "画像を処理できませんでした", ko: "이미지를 처리할 수 없습니다", es: "No se pudo procesar la imagen"),
                    "exclamationmark.triangle"
                )
            }
        }
    }

    /// One-click right-click action: offline face + sensitive text smart frosted redaction and immediate paste.
    func magicRedactAndPaste(_ item: ClipboardItem, style: RedactionStyle = .frostedGlass) {
        guard let source = imageMagicSource(for: item) else { return }
        imageMagicContextTask?.cancel()
        imageMagicContextTask = Task { [weak self] in
            let artifact = await ImageMagicService.shared.analyzeRedaction(from: source)
            guard !Task.isCancelled, let self else { return }
            guard let artifact else {
                self.onShowToast?(
                    L10n.pick(zh: "无法分析此图片", en: "Could not analyze image", ja: "画像を解析できませんでした", ko: "이미지를 분석할 수 없습니다", es: "No se pudo analizar la imagen"),
                    "exclamationmark.triangle"
                )
                return
            }
            guard !artifact.regions.isEmpty else {
                self.onShowToast?(
                    L10n.pick(zh: "未检测到人脸或敏感信息", en: "No faces or sensitive text found", ja: "顔や機密情報は検出されませんでした", ko: "얼굴 또는 민감한 정보가 감지되지 않음", es: "No se detectaron rostros ni datos sensibles"),
                    "checkmark.shield"
                )
                return
            }
            guard let rendered = await ImageMagicService.shared.renderRedactedImage(
                artifact: artifact,
                style: style,
                includeFaces: true,
                includeText: true
            ), !Task.isCancelled else {
                return
            }
            let summary = ImageMagicService.summaryText(for: artifact.regions, includeFaces: true, includeText: true)
            self.pasteMagicImage(
                pngData: rendered.pngData,
                label: "\(rendered.actionLabel)（\(summary)）",
                symbol: "eye.slash.fill"
            )
        }
    }

    // MARK: - Paste & Item Actions

    func commitSelection(mode: PasteMode, repeatCount: Int? = nil) {
        guard let item = selectedMatch?.item else { return }
        if mode == .original,
           repeatCount == nil,
           !isRepeatStripVisible,
           let magic = activeImageMagicOverride,
           magic.itemID == item.id {
            pasteMagicImage(pngData: magic.pngData, label: magic.actionLabel, symbol: magic.toastSymbol)
            return
        }
        if (mode == .original || mode == .plainText),
           repeatCount == nil,
           !isRepeatStripVisible,
           let trans = activeTextTranslationOverride,
           trans.itemID == item.id {
            pasteCustomText(
                trans.translatedText,
                label: L10n.pick(zh: "离线译文", en: "Translation", ja: "翻訳結果", ko: "번역 결과", es: "Traducción")
            )
            return
        }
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
            requestDismissPanel(.immediate)
            onAccessibilityRevoked?()
            return
        }

        let defaultCount = isRepeatStripVisible ? effectiveRepeatStripCount : pendingRepeatCount
        let requestedCount = min(max(repeatCount ?? defaultCount, 1), RepeatPastePlan.maxRepeatCount)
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
            onShowToast?(
                L10n.pick(
                    zh: "内容文件已不可用",
                    en: "Item file is no longer available",
                    ja: "ファイルが見つかりません",
                    ko: "항목 파일을 더 이상 사용할 수 없습니다",
                    es: "El archivo ya no está disponible"
                ),
                "exclamationmark.triangle"
            )
            return
        }

        if requestedCount >= 2 && !plan.downgradedFromRepeat {
            recordRepeatCountUsage(requestedCount)
        }

        onAcknowledgeSelfWrite?()

        do {
            _ = try repository.markUsed(id: item.id, moveToTop: preferences.moveUsedItemToTop)
            reloadFromStore()
        } catch {
            logger.error("Failed to mark item used: \(error.localizedDescription, privacy: .public)")
        }

        Haptics.commit(enabled: preferences.playHapticFeedback)

        if plan.syntheticPasteCount > 0 {
            let syntheticCount = plan.syntheticPasteCount
            requestDismissPanel(.fastCommit) { [weak self] in
                self?.autoPasteService.sendCommandV(afterDelayMilliseconds: 20, repeatCount: syntheticCount)
            }
            if syntheticCount > 1 {
                onShowToast?(
                    L10n.pick(
                        zh: "正在连续粘贴 \(syntheticCount) 次",
                        en: "Pasting \(syntheticCount)× in a row",
                        ja: "\(syntheticCount) 回連続ペースト中",
                        ko: "\(syntheticCount)회 연속 붙여넣는 중",
                        es: "Pegando \(syntheticCount) veces seguidas"
                    ),
                    "repeat"
                )
            }
        } else {
            requestDismissPanel(.smooth)
            let msg: String
            if plan.deliveredCopies > 1 {
                msg = L10n.pick(
                    zh: "已复制 \(plan.deliveredCopies) 份到剪贴板",
                    en: "Copied \(plan.deliveredCopies) copies to clipboard",
                    ja: "クリップボードに \(plan.deliveredCopies) 件コピーしました",
                    ko: "클립보드에 \(plan.deliveredCopies)개 복사됨",
                    es: "Se copiaron \(plan.deliveredCopies) copias al portapapeles"
                )
            } else if plan.downgradedFromRepeat {
                msg = L10n.pick(
                    zh: "已复制 1 份（此格式连贴需开启「选中后自动粘贴」）",
                    en: "Copied 1 copy (repeat paste for this format requires Auto-Paste)",
                    ja: "1 件コピーしました（連続ペーストには自動ペーストが必要です）",
                    ko: "1개 복사됨 (이 형식의 연속 붙여넣기는 자동 붙여넣기 필요)",
                    es: "Se copió 1 copia (el pegado repetido requiere pegado automático)"
                )
            } else {
                msg = shouldWritePlainText
                    ? L10n.pick(zh: "已复制纯文本", en: "Copied plain text", ja: "プレーンテキストをコピーしました", ko: "일반 텍스트로 복사됨", es: "Texto sin formato copiado")
                    : L10n.pick(zh: "已复制到剪贴板", en: "Copied to clipboard", ja: "クリップボードにコピーしました", ko: "클립보드에 복사됨", es: "Copiado al portapapeles")
            }
            onShowToast?(msg, "checkmark.circle.fill")
        }
    }

    func copyCustomTextOnly(_ text: String, label: String) {
        autoPasteService.writeRawString(text)
        onAcknowledgeSelfWrite?()
        Haptics.tap(enabled: preferences.playHapticFeedback)
        onShowToast?(
            L10n.pick(
                zh: "已复制 \(label)",
                en: "Copied \(label)",
                ja: "\(label)をコピーしました",
                ko: "\(label) 복사됨",
                es: "Copiado: \(label)"
            ),
            "checkmark.circle.fill"
        )
    }

    func pasteCustomText(_ text: String, label: String) {
        guard AccessibilityService.isTrusted else {
            requestDismissPanel(.immediate)
            onAccessibilityRevoked?()
            return
        }
        autoPasteService.writeRawString(text)
        onAcknowledgeSelfWrite?()
        Haptics.commit(enabled: preferences.playHapticFeedback)

        if preferences.autoPasteOnSelect {
            requestDismissPanel(.fastCommit) { [weak self] in
                self?.autoPasteService.sendCommandV(afterDelayMilliseconds: 20)
            }
        } else {
            requestDismissPanel(.smooth)
            onShowToast?(
                L10n.pick(
                    zh: "已复制 \(label)",
                    en: "Copied \(label)",
                    ja: "\(label)をコピーしました",
                    ko: "\(label) 복사됨",
                    es: "Copiado: \(label)"
                ),
                "checkmark.circle.fill"
            )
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
                isRepeatStripVisible = false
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
            onShowToast?(
                L10n.pick(
                    zh: "已清空未置顶历史（置顶项已保留）",
                    en: "Cleared unpinned history (pinned items kept)",
                    ja: "ピン留め以外の履歴を削除しました（ピン留めは保持）",
                    ko: "고정되지 않은 기록을 지웠습니다 (고정 항목 유지)",
                    es: "Historial sin fijar borrado (fijados conservados)"
                ),
                "trash"
            )
        } catch {
            logger.error("Failed to clear unpinned history: \(error.localizedDescription, privacy: .public)")
        }
    }

    func openSelectedExternal() {
        guard let item = selectedMatch?.item else { return }
        openExternal(item)
    }

    func openExternal(_ item: ClipboardItem) {
        switch item.kind {
        case .link:
            if let url = item.parsedURL {
                requestDismissPanel(.smooth)
                NSWorkspace.shared.open(url)
            }
        case .file:
            let existingURLs = item.filePaths
                .filter { FileManager.default.fileExists(atPath: $0) }
                .map { URL(fileURLWithPath: $0) }
            if !existingURLs.isEmpty {
                requestDismissPanel(.smooth)
                NSWorkspace.shared.activateFileViewerSelecting(existingURLs)
            }
        default:
            break
        }
    }

    func openFileWithDefaultApp(path: String) {
        guard FileManager.default.fileExists(atPath: path) else { return }
        requestDismissPanel(.smooth)
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func togglePaused() {
        isPaused.toggle()
        onPauseStateChanged?(isPaused)
        Haptics.tap(enabled: preferences.playHapticFeedback)
        if isPaused {
            onShowToast?(
                L10n.pick(zh: "已暂停剪贴板记录", en: "Clipboard recording paused", ja: "クリップボード記録を一時停止しました", ko: "클립보드 기록 일시 중지됨", es: "Registro del portapapeles pausado"),
                "pause.circle.fill"
            )
        } else {
            onShowToast?(
                L10n.pick(zh: "已恢复剪贴板记录", en: "Clipboard recording resumed", ja: "クリップボード記録を再開しました", ko: "클립보드 기록 재개됨", es: "Registro del portapapeles reanudado"),
                "play.circle.fill"
            )
        }
    }

    func toggleNotchIsland() {
        updatePreferences { $0.enableNotchIsland.toggle() }
        Haptics.tap(enabled: preferences.playHapticFeedback)
        onShowToast?(
            preferences.enableNotchIsland
                ? L10n.pick(zh: "已开启刘海灵动岛剪贴板", en: "Notch Clipboard Island enabled", ja: "ノッチ・ダイナミックアイランドを有効にしました", ko: "노치 다이나믹 아일랜드 활성화됨", es: "Isla del notch activada")
                : L10n.pick(zh: "已关闭刘海灵动岛剪贴板", en: "Notch Clipboard Island disabled", ja: "ノッチ・ダイナミックアイランドをオフにしました", ko: "노치 다이나믹 아일랜드 비활성화됨", es: "Isla del notch desactivada"),
            "menubar.dock.rectangle"
        )
    }

    // MARK: - Preferences Updates

    func updatePreferences(_ mutate: (inout AppPreferences) -> Void) {
        let oldLanguage = preferences.language
        let oldCommandVMode = preferences.commandVMode
        let oldMax = preferences.maxHistoryCount
        let oldRetention = preferences.retentionDays
        let oldIndexing = preferences.enableMediaContentIndexing
        let oldMask = preferences.maskSensitiveTokens
        let oldNotch = preferences.enableNotchIsland

        mutate(&preferences)
        preferencesStore.save(preferences)

        let languageChanged = preferences.language != oldLanguage
        if languageChanged {
            L10n.setPreference(preferences.language)
            TextPreviewCache.shared.clearCache()
            FilePreviewService.shared.clearCache()
            itemsVersion &+= 1
            languageRevision &+= 1
            updateService.languageRevision &+= 1
        }

        if preferences.commandVMode != oldCommandVMode {
            onCommandVConfigOrTrustChanged?()
        }
        if preferences.maxHistoryCount != oldMax || preferences.retentionDays != oldRetention {
            try? repository.applyRetention(preferences: preferences)
            reloadFromStore()
        } else if preferences.maskSensitiveTokens != oldMask || languageChanged {
            rebuildSearchCache(preferFirstSelection: false)
        }
        if preferences.enableMediaContentIndexing != oldIndexing {
            if preferences.enableMediaContentIndexing {
                startBackgroundContentBackfill()
            } else {
                contentIndexer?.stop()
            }
        }
        if preferences.enableNotchIsland != oldNotch {
            onNotchIslandPreferenceChanged?(preferences.enableNotchIsland)
        }
        if languageChanged {
            onLanguageChanged?()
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
