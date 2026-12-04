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
    @ObservationIgnored private var displayPageLimit: Int = 60
    @ObservationIgnored private var lastDisplayTimestamp: Date = Date()

    var searchQuery: String = "" {
        didSet {
            if oldValue != searchQuery {
                displayPageLimit = 60
                rebuildSearchCache(preferFirstSelection: true)
                onLayoutHeightMightChange?()
            }
        }
    }

    var selectedItemID: UUID? {
        didSet {
            if oldValue != selectedItemID {
                scheduleAutoPeekIfAppropriate()
            }
        }
    }

    var isPanelOpen: Bool = false
    var isCyclingWithModifier: Bool = false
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
    var onPresentAccessibilityGuide: (() -> Void)?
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
        contentIndexer?.stop()
    }

    private func applyIndexedContent(_ result: IndexedContentResult) {
        let now = Date()
        do {
            try repository.updateContentIndex(
                id: result.itemID,
                ocrText: result.ocrText,
                visualTags: result.visualTags,
                indexedAt: now
            )
        } catch {
            logger.error("Failed to persist content index: \(error.localizedDescription, privacy: .public)")
            return
        }

        guard let idx = allItems.firstIndex(where: { $0.id == result.itemID }) else { return }
        allItems[idx].ocrText = result.ocrText
        allItems[idx].visualTags = result.visualTags
        allItems[idx].contentIndexedAt = now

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
                    now: lastDisplayTimestamp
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
        if !isAccessibilityTrusted && preferences.autoPasteOnSelect { height += 34 }

        return min(max(height, 104), 412)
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
            appended.append(RowViewModel.build(from: match, index: oldLimit + offset, now: now))
        }
        visibleRows.append(contentsOf: appended)
        hasMorePages = displayPageLimit < cachedMatches.count
    }

    // MARK: - Lifecycle & Persistence

    func reloadFromStore() {
        do {
            allItems = try repository.fetchAll()
            storageStats = try repository.stats()
            lastDisplayTimestamp = Date()
            rebuildSearchCache(preferFirstSelection: false)
            onLayoutHeightMightChange?()
        } catch {
            logger.error("Failed to fetch clipboard history: \(error.localizedDescription, privacy: .public)")
        }
    }

    func prepareForDisplay() {
        isAccessibilityTrusted = AccessibilityService.isTrusted
        isPanelOpen = true
        isCyclingWithModifier = false
        cancelAutoPeek()
        isQuickPeekVisible = false
        isPointerHoverArmed = false
        displayPageLimit = 60
        lastDisplayTimestamp = Date()

        // Avoid redundant SQLite fetch if already in sync — just refresh relative timestamps & reset query
        if !searchQuery.isEmpty {
            searchQuery = "" // triggers rebuildSearchCache via didSet
        } else {
            rebuildSearchCache(preferFirstSelection: true)
        }
        selectedItemID = cachedMatches.first?.item.id
        searchFocusTrigger &+= 1
        scheduleAutoPeekIfAppropriate()

        // Pre-warm app icons for first page so scrolling never hits LaunchServices
        let bundleIDs = visibleRows.prefix(24).compactMap(\.item.sourceAppBundleID)
        AssetCache.shared.prewarmAppIcons(for: bundleIDs)
    }

    func handlePanelDidClose() {
        isPanelOpen = false
        isCyclingWithModifier = false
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
        if trusted != isAccessibilityTrusted {
            isAccessibilityTrusted = trusted
            onLayoutHeightMightChange?()
        }
        onCommandVConfigOrTrustChanged?()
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

    // MARK: - Paste & Item Actions

    func commitSelection(mode: PasteMode) {
        guard let item = selectedMatch?.item else { return }
        commit(item: item, mode: mode)
    }

    func pasteQuickSlot(_ slot: Int, plainText: Bool = false) {
        let index = slot - 1
        guard index >= 0, index < cachedMatches.count else { return }
        commit(item: cachedMatches[index].item, mode: plainText ? .plainText : .original)
    }

    func commit(item: ClipboardItem, mode: PasteMode) {
        let shouldWritePlainText = (mode == .plainText)
        let wrote = autoPasteService.writeToPasteboard(
            item: item,
            blobs: repository.blobs,
            asPlainText: shouldWritePlainText
        )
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

        let wantsAutoPaste = (mode != .copyOnly) && preferences.autoPasteOnSelect
        let trusted = AccessibilityService.isTrusted
        isAccessibilityTrusted = trusted

        handlePanelDidClose()
        onDismissPanel?(true)

        if wantsAutoPaste {
            if trusted {
                autoPasteService.sendCommandV(afterDelayMilliseconds: 40)
            } else {
                onShowToast?("已复制，按 ⌘V 即可粘贴", "doc.on.clipboard")
            }
        } else {
            let msg = shouldWritePlainText ? "已复制纯文本" : "已复制到剪贴板"
            onShowToast?(msg, "checkmark.circle.fill")
        }
    }

    func pasteCustomText(_ text: String, label: String) {
        autoPasteService.writeRawString(text)
        onAcknowledgeSelfWrite?()
        Haptics.commit(enabled: preferences.playHapticFeedback)

        let wantsAutoPaste = preferences.autoPasteOnSelect && AccessibilityService.isTrusted
        handlePanelDidClose()
        onDismissPanel?(true)
        if wantsAutoPaste {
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

        mutate(&preferences)
        preferencesStore.save(preferences)

        if preferences.commandVMode != oldCommandVMode {
            onCommandVConfigOrTrustChanged?()
        }
        if preferences.maxHistoryCount != oldMax || preferences.retentionDays != oldRetention {
            try? repository.applyRetention(preferences: preferences)
            reloadFromStore()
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
            rows.append(RowViewModel.build(from: results[i], index: i, now: now))
        }
        visibleRows = rows
        hasMorePages = limit < results.count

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

    private func scheduleAutoPeekIfAppropriate() {
        cancelAutoPeek()
        guard isPanelOpen, !isCyclingWithModifier else { return }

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

        let targetID = item.id
        let delayMs = (item.kind == .image || item.kind == .file) ? 120 : 160
        autoPeekTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self,
                  self.isPanelOpen,
                  !self.isCyclingWithModifier,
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
            try? self.repository.collectGarbage()
            self.reloadFromStore()
        }
    }
}
