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
    private let pngDataProvider: @Sendable () -> Data
    let actionLabel: String
    let toastSymbol: String
    let desktopPrefix: String

    var pngData: Data {
        pngDataProvider()
    }

    init(
        itemID: UUID,
        pngData: Data,
        actionLabel: String,
        toastSymbol: String,
        desktopPrefix: String
    ) {
        self.itemID = itemID
        self.pngDataProvider = { pngData }
        self.actionLabel = actionLabel
        self.toastSymbol = toastSymbol
        self.desktopPrefix = desktopPrefix
    }

    init(
        itemID: UUID,
        pngDataProvider: @escaping @Sendable () -> Data,
        actionLabel: String,
        toastSymbol: String,
        desktopPrefix: String
    ) {
        self.itemID = itemID
        self.pngDataProvider = pngDataProvider
        self.actionLabel = actionLabel
        self.toastSymbol = toastSymbol
        self.desktopPrefix = desktopPrefix
    }
}

/// Active macOS on-device offline translation preview shown in Quick Peek so pressing `Return` pastes it directly.
struct ActiveTextTranslationOverride {
    let itemID: UUID
    let translatedText: String
}

/// Active inline ⌘D soft-delete countdown state for a list row, allowing effortless one-click cancellation.
struct PendingRowDeletion: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case clipboardItem(UUID)
    }

    let id: UUID
    let target: Target
    let startedAt: Date
    let duration: TimeInterval

    static let defaultDuration: TimeInterval = 2.2
}

/// Off-main-thread storage maintenance so blob GC and disk size scans NEVER stall 120Hz UI frames.
nonisolated private enum BackgroundStorageWorker {
    @concurrent
    static func collectGarbage(blobs: BlobStorage, keeping activeKeys: Set<String>) async {
        blobs.collectGarbage(keeping: activeKeys)
    }

    @concurrent
    static func totalBlobBytes(blobs: BlobStorage) async -> Int64 {
        blobs.totalByteSize()
    }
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

    var activeCategory: CategoryFilter = .all {
        didSet {
            if oldValue != activeCategory {
                cancelAllPendingDeletions()
                hoveredRowID = nil
                quickPeekCoalesceTask?.cancel()
                quickPeekCoalesceTask = nil
                pendingHoverPeekTargetID = nil
                displayPageLimit = 30
                rebuildSearchCache(preferFirstSelection: true)
            }
        }
    }

    /// Cached search results — ONLY recomputed when `allItems`, `activeCategory`, `searchQuery`, or display timestamp changes!
    /// Eliminates O(N²) re-searching during 120Hz hover & scrolling.
    private(set) var cachedMatches: [SearchMatch] = []
    private(set) var visibleRows: [RowViewModel] = []
    private(set) var totalMatchCount: Int = 0
    private(set) var hasMorePages: Bool = false

    @ObservationIgnored private var searchIndex = ClipboardSearchIndex()
    @ObservationIgnored private var matchByID: [UUID: SearchMatch] = [:]
    @ObservationIgnored private var indexByID: [UUID: Int] = [:]
    @ObservationIgnored private var displayPageLimit: Int = 30
    @ObservationIgnored private var lastDisplayTimestamp: Date = .distantPast
    @ObservationIgnored private var itemsVersion: Int = 0
    var currentItemsVersion: Int { itemsVersion }
    @ObservationIgnored private var lastRebuiltItemsVersion: Int = -1
    @ObservationIgnored private var cachedBlobBytes: Int64 = 0

    private enum SelectionChangeSource {
        case programmatic
        case keyboard
        case hover
    }

    /// Deliberate hover dwell required before switching Quick Peek so gliding across list rows stays locked at 120Hz.
    private static let hoverQuickPeekDebounceMs: Int = 120

    @ObservationIgnored private var maintenanceTask: Task<Void, Never>?
    @ObservationIgnored private var statsRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var quickPeekCoalesceTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSelectionChangeSource: SelectionChangeSource = .programmatic
    @ObservationIgnored private var pendingHoverPeekTargetID: UUID?
    @ObservationIgnored private var lastSelectionChangedUptime: TimeInterval = 0
    @ObservationIgnored private var scrollHoverSuppressUntil: TimeInterval = 0

    /// Decoupled Quick Peek target ID: instant (0ms) on panel open / programmatic switches,
    /// coalesced (45ms) during rapid keyboard repeat, and debounced (120ms) on mouse hover so
    /// list hover tracking stays 120Hz with zero Quick Peek churn.
    var quickPeekItemID: UUID?
    /// Visual transition direction when switching Quick Peek items:
    /// `+1` moving down the list, `-1` moving up the list, `0` neutral / panel open.
    var quickPeekTransitionDirection: Int = 0

    var searchQuery: String = "" {
        didSet {
            if oldValue != searchQuery {
                displayPageLimit = 30
                rebuildSearchCache(preferFirstSelection: true)
            }
        }
    }

    var selectedItemID: UUID? {
        didSet {
            if oldValue != selectedItemID {
                let source = pendingSelectionChangeSource
                if isRepeatStripVisible,
                   let selected = selectedMatch?.item,
                   !canRepeatPaste(selected) {
                    isRepeatStripVisible = false
                }
                syncQuickPeekTarget(to: selectedItemID, source: source)
                if source != .hover {
                    scheduleAutoPeekIfAppropriate()
                }
            }
        }
    }

    private func applyQuickPeekTarget(_ targetID: UUID?) {
        guard quickPeekItemID != targetID else { return }
        if let oldID = quickPeekItemID,
           let newID = targetID,
           let oldIdx = indexByID[oldID],
           let newIdx = indexByID[newID],
           oldIdx != newIdx {
            quickPeekTransitionDirection = (newIdx > oldIdx) ? 1 : -1
        } else {
            quickPeekTransitionDirection = 0
        }
        LiveTextSelectionBridge.shared.clear()
        if inspectedSubfilePath != nil {
            inspectedSubfilePath = nil
        }
        if pendingPDFWatermarkPath != nil {
            pendingPDFWatermarkPath = nil
        }
        if activeImageMagicOverride?.itemID != targetID {
            activeImageMagicOverride = nil
        }
        if activeTextTranslationOverride?.itemID != targetID {
            activeTextTranslationOverride = nil
        }
        quickPeekItemID = targetID
    }

    private func syncQuickPeekTarget(to targetID: UUID?, source: SelectionChangeSource) {
        quickPeekCoalesceTask?.cancel()
        quickPeekCoalesceTask = nil
        pendingHoverPeekTargetID = nil

        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastSelectionChangedUptime
        lastSelectionChangedUptime = now

        guard let targetID else {
            applyQuickPeekTarget(nil)
            return
        }

        switch source {
        case .programmatic:
            applyQuickPeekTarget(targetID)

        case .keyboard:
            if !isQuickPeekVisible || elapsed > 0.14 {
                applyQuickPeekTarget(targetID)
                return
            }
            quickPeekCoalesceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(45))
                guard let self, !Task.isCancelled else { return }
                self.quickPeekCoalesceTask = nil
                self.applyQuickPeekTarget(self.selectedItemID)
            }

        case .hover:
            pendingHoverPeekTargetID = targetID
            quickPeekCoalesceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Self.hoverQuickPeekDebounceMs))
                guard let self,
                      !Task.isCancelled,
                      self.isPanelOpen,
                      self.hoveredRowID == targetID,
                      self.selectedItemID == targetID else {
                    return
                }
                self.quickPeekCoalesceTask = nil
                self.pendingHoverPeekTargetID = nil
                self.applyQuickPeekTarget(targetID)
                self.scheduleAutoPeekIfAppropriate(forHoverSettle: true)
            }
        }
    }

    func flushQuickPeekTargetImmediately() {
        quickPeekCoalesceTask?.cancel()
        quickPeekCoalesceTask = nil
        pendingHoverPeekTargetID = nil
        applyQuickPeekTarget(selectedItemID)
    }

    var isActivelyScrolling: Bool {
        ProcessInfo.processInfo.systemUptime < scrollHoverSuppressUntil
    }

    func notifyScrollWheelActivity() {
        scrollHoverSuppressUntil = ProcessInfo.processInfo.systemUptime + 0.09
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
    var editingAliasItem: ClipboardItem?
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
    var isPaused: Bool = false
    var isAccessibilityTrusted: Bool = AccessibilityService.isTrusted
    var isCommandVInterceptorActive: Bool = false
    var lastDeletedItem: ClipboardItem?
    /// Inline single-line PDF diagonal watermark prompt hosted directly inside the Quick Peek preview card.
    var pendingPDFWatermarkPath: String? = nil {
        didSet {
            if oldValue != pendingPDFWatermarkPath {
                onPDFWatermarkPromptChanged?(pendingPDFWatermarkPath)
            }
        }
    }
    var pdfWatermarkDraftText: String = ""
    var pdfWatermarkFocusTrigger: Int = 0
    /// Active Level-2 drilled-down subfile path when inspecting a multi-file clipboard entry in Quick Peek.
    var inspectedSubfilePath: String? = nil {
        didSet {
            if oldValue != inspectedSubfilePath {
                LiveTextSelectionBridge.shared.clear()
                if pendingPDFWatermarkPath != nil && pendingPDFWatermarkPath != inspectedSubfilePath {
                    pendingPDFWatermarkPath = nil
                }
                activeImageMagicOverride = nil
                activeTextTranslationOverride = nil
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
    /// Multi-selected item IDs for batch merge / ZIP / PDF merge.
    var multiSelectedIDs: Set<UUID> = []
    @ObservationIgnored private var imageMagicContextTask: Task<Void, Never>?
    var searchFocusTrigger: Int = 0
    var keyboardNavigationToken: Int = 0
    var languageRevision: Int = 0

    /// Unified app-wide async background task manager (outlives floating panel lifecycle & drives Notch / HUD live progress).
    let backgroundTasks = BackgroundTaskManager()

    /// Rows currently counting down to deletion via ⌘D (supports concurrent multi-row arming & individual cancel).
    var pendingDeletions: [UUID: PendingRowDeletion] = [:]
    @ObservationIgnored private var pendingDeletionOrder: [UUID] = []
    @ObservationIgnored private var pendingDeletionTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var hydratedBodyCache: [UUID: ClipboardItem] = [:]
    @ObservationIgnored var hoveredRowID: UUID? = nil
    @ObservationIgnored var isPointerHoverArmed: Bool = false

    // Hooks wired by AppDelegate / FloatingPanelController
    var onDismissPanel: ((_ style: PanelDismissStyle, _ completion: (() -> Void)?) -> Void)?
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
    var onPDFWatermarkPromptChanged: ((String?) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenSettingsSection: ((SettingsSection) -> Void)?
    var onOpenUpdateWindow: (() -> Void)?
    var onPresentAccessibilityGuide: (() -> Void)?
    var onPresentQuickGuide: (() -> Void)?
    var onAccessibilityRevoked: (() -> Void)?
    var onLanguageChanged: (() -> Void)?
    var onShowToast: ((String, String) -> Void)?

    private var undoExpirationTask: Task<Void, Never>?
    private var autoPeekTask: Task<Void, Never>?
    private var accessibilityWatchTask: Task<Void, Never>?
    @ObservationIgnored private var idleMemoryTrimTask: Task<Void, Never>?
    @ObservationIgnored private var memoryPressureSource: DispatchSourceMemoryPressure?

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
        installMemoryPressureHandler()
        L10n.setPreference(self.preferences.language)
        self.preferencesStore.syncAppAppleLanguages(for: self.preferences.language)
        ScreenSharingStealthCoordinator.shared.setGlobalStealthEnabled(self.preferences.hideFromScreenSharing)
        self.contentIndexer = MediaContentIndexer { [weak self] result in
            self?.applyIndexedContent(result)
        }
        reloadFromStore(refreshDiskStatsSync: false)
        refreshStorageStatsAsync()
    }

    var isNotchIslandEffectivelyEnabled: Bool {
        preferences.enableNotchIsland
    }

    var isMediaIndexingEffectivelyEnabled: Bool {
        preferences.enableMediaContentIndexing
    }

    var effectiveMaxHistoryCount: Int {
        preferences.maxHistoryCount
    }

    var effectiveRetentionDays: Int {
        preferences.retentionDays
    }

    var effectiveMaxRepeatCount: Int {
        RepeatPastePlan.maxRepeatCount
    }

    var unpinnedCount: Int {
        allItems.reduce(0) { $0 + ($1.isPinned ? 0 : 1) }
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

    func openSettings(section: SettingsSection = .general) {
        requestDismissPanel(.smooth)
        if let onOpenSettingsSection {
            onOpenSettingsSection(section)
        } else {
            onOpenSettings?()
        }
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
                    en: "Re-indexing images, videos, and documents in the background"
                ),
                "sparkles"
            )
        } catch {
            logger.error("Failed to reset content indexes: \(error.localizedDescription, privacy: .public)")
        }
    }

    func stopBackgroundServices() {
        maintenanceTask?.cancel()
        statsRefreshTask?.cancel()
        idleMemoryTrimTask?.cancel()
        idleMemoryTrimTask = nil
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        autoPasteService.cancelPendingRepeatPaste()
        backgroundTasks.cancelAllAndCleanupImmediately()
        contentIndexer?.stop()
    }

    private func installMemoryPressureHandler() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.handleMemoryPressure()
            }
        }
        source.resume()
        self.memoryPressureSource = source
    }

    private func handleMemoryPressure() {
        hydratedBodyCache.removeAll(keepingCapacity: false)
        ImageMagicService.shared.trimHeavyCaches()
        TextPreviewCache.shared.clearCache()
        if !isPanelOpen {
            AssetCache.shared.clearImages()
        }
    }

    private func scheduleIdleMemoryTrim() {
        idleMemoryTrimTask?.cancel()
        idleMemoryTrimTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self, !self.isPanelOpen else { return }
            ImageMagicService.shared.trimHeavyCaches()
            self.idleMemoryTrimTask = nil
        }
    }

    private func applyIndexedContent(_ result: IndexedContentResult) {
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
        hydratedBodyCache.removeValue(forKey: result.itemID)
        let ocrLimit = SQLiteStore.inlineOCRPreviewCharacterLimit
        let ocrNeedsExternal = (result.ocrText?.count ?? 0) > ocrLimit
        let previewOCR = result.ocrText.map { ocrNeedsExternal ? String($0.prefix(ocrLimit)) : $0 }
        var updatedItem = allItems[idx]
        updatedItem.ocrText = previewOCR
        updatedItem.visualTags = result.visualTags
        updatedItem.detectedQRPayload = result.qrPayload
        updatedItem.contentIndexedAt = now
        updatedItem.contentIndexVersion = ClipboardItem.currentContentIndexVersion
        if ocrNeedsExternal && !updatedItem.hasExternalBody {
            updatedItem = ClipboardItem(
                id: updatedItem.id,
                contentHash: updatedItem.contentHash,
                kind: updatedItem.kind,
                plainText: updatedItem.plainText,
                title: updatedItem.title,
                imageBlobKey: updatedItem.imageBlobKey,
                thumbnailBlobKey: updatedItem.thumbnailBlobKey,
                rtfBlobKey: updatedItem.rtfBlobKey,
                htmlBlobKey: updatedItem.htmlBlobKey,
                imageWidth: updatedItem.imageWidth,
                imageHeight: updatedItem.imageHeight,
                byteSize: updatedItem.byteSize,
                filePaths: updatedItem.filePaths,
                sourceAppBundleID: updatedItem.sourceAppBundleID,
                sourceAppName: updatedItem.sourceAppName,
                isPinned: updatedItem.isPinned,
                useCount: updatedItem.useCount,
                createdAt: updatedItem.createdAt,
                updatedAt: updatedItem.updatedAt,
                lastUsedAt: updatedItem.lastUsedAt,
                ocrText: updatedItem.ocrText,
                visualTags: updatedItem.visualTags,
                contentIndexedAt: updatedItem.contentIndexedAt,
                contentIndexVersion: updatedItem.contentIndexVersion,
                customAlias: updatedItem.customAlias,
                detectedQRPayload: updatedItem.detectedQRPayload,
                isRemoteHandoff: updatedItem.isRemoteHandoff,
                charCount: updatedItem.charCount,
                lineCount: updatedItem.lineCount,
                hasExternalBody: true
            )
        }
        allItems[idx] = updatedItem
        searchIndex.updateInPlace(allItems[idx])
        itemsVersion &+= 1

        // When panel is closed, skip UI cache mutations completely; `prepareForDisplay()` refreshes once on open.
        guard isPanelOpen else { return }

        // Update cached search & Quick Peek silently without disturbing active browsing or scrolling
        if !searchQuery.isEmpty {
            rebuildSearchCache(preferFirstSelection: false)
        } else if let matchIdx = indexByID[result.itemID], matchIdx < cachedMatches.count {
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

    var quickPeekMatch: SearchMatch? {
        if let id = quickPeekItemID, let exact = matchByID[id] {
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
        storageStats.pinnedCount
    }

    /// Fixed height shared by both the Main List Panel and Quick Peek Preview Panel so filtering
    /// down to few/zero items never shrinks or jumps either window.
    static let fixedPanelHeight: CGFloat = 376

    /// Fixed card height for both Main List Panel and Quick Peek Preview Panel.
    var preferredPanelHeight: CGFloat {
        Self.fixedPanelHeight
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

    // MARK: - Lazy External Body Hydration (SQLite v2 Cold/Hot Split)

    /// Returns a fully hydrated copy of `item` (loading full `plainText`/`ocrText` from `clipboard_bodies`
    /// ONLY when `item.hasExternalBody == true`), backed by a small bounded RAM cache so active Quick Peek,
    /// transforms, drag, and paste stay O(1) while idle RAM stays minimal.
    func hydratedItem(for item: ClipboardItem) -> ClipboardItem {
        guard item.hasExternalBody else { return item }
        if let cached = hydratedBodyCache[item.id],
           cached.contentHash == item.contentHash,
           cached.updatedAt == item.updatedAt,
           cached.contentIndexedAt == item.contentIndexedAt {
            return cached
        }
        let full = repository.hydrateItem(item)
        if hydratedBodyCache.count >= 24 {
            hydratedBodyCache.removeAll(keepingCapacity: true)
        }
        hydratedBodyCache[item.id] = full
        return full
    }

    private func compactForHotList(_ item: ClipboardItem) -> ClipboardItem {
        let textLimit = SQLiteStore.inlinePreviewCharacterLimit
        let ocrLimit = SQLiteStore.inlineOCRPreviewCharacterLimit
        if !item.hasExternalBody && (item.plainText.count > textLimit || (item.ocrText?.count ?? 0) > ocrLimit) {
            if hydratedBodyCache.count >= 24 {
                hydratedBodyCache.removeAll(keepingCapacity: true)
            }
            hydratedBodyCache[item.id] = item
            return item.withHotPreview(textLimit: textLimit, ocrLimit: ocrLimit)
        }
        if item.hasExternalBody {
            hydratedBodyCache.removeValue(forKey: item.id)
        }
        return item
    }

    // MARK: - Lifecycle, Incremental Mutations & Async Storage Maintenance

    func reloadFromStore(refreshDiskStatsSync: Bool = false) {
        do {
            hydratedBodyCache.removeAll(keepingCapacity: true)
            allItems = try repository.fetchAll()
            searchIndex.rebuild(from: allItems)
            itemsVersion &+= 1
            if refreshDiskStatsSync {
                let fresh = try repository.stats()
                cachedBlobBytes = fresh.blobsBytes
                storageStats = fresh
            } else {
                updateLightweightStorageCounts()
            }
            lastDisplayTimestamp = Date()
            rebuildSearchCache(preferFirstSelection: false)
        } catch {
            logger.error("Failed to fetch clipboard history: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Computes exact disk usage (`blobs/` + SQLite) asynchronously off `@MainActor`.
    func refreshStorageStatsAsync() {
        statsRefreshTask?.cancel()
        let blobs = repository.blobs
        statsRefreshTask = Task(priority: .utility) { [weak self] in
            let blobBytes = await BackgroundStorageWorker.totalBlobBytes(blobs: blobs)
            guard !Task.isCancelled, let self else { return }
            self.cachedBlobBytes = blobBytes
            if let fresh = try? self.repository.stats(blobBytes: blobBytes) {
                self.storageStats = fresh
            } else {
                self.updateLightweightStorageCounts()
            }
        }
    }

    private func updateLightweightStorageCounts() {
        var pinned = 0
        for item in allItems {
            if item.isPinned { pinned += 1 }
            else { break }
        }
        storageStats = StorageStats(
            totalCount: allItems.count,
            pinnedCount: pinned,
            databaseBytes: storageStats.databaseBytes,
            blobsBytes: cachedBlobBytes
        )
    }

    private func scheduleBackgroundMaintenanceAndStats() {
        maintenanceTask?.cancel()
        let blobs = repository.blobs
        maintenanceTask = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled, let self else { return }
            let keepKeys = (try? self.repository.activeAndProtectedBlobKeys()) ?? []
            guard !Task.isCancelled else { return }
            await BackgroundStorageWorker.collectGarbage(blobs: blobs, keeping: keepKeys)
            let blobBytes = await BackgroundStorageWorker.totalBlobBytes(blobs: blobs)
            guard !Task.isCancelled else { return }
            self.cachedBlobBytes = blobBytes
            if let fresh = try? self.repository.stats(blobBytes: blobBytes) {
                self.storageStats = fresh
            }
        }
    }

    private func applyUpsertedItemInMemory(_ rawItem: ClipboardItem, enforceRetentionCap: Bool) {
        let item = compactForHotList(rawItem)
        if let existingIdx = allItems.firstIndex(where: { $0.id == item.id }) {
            allItems.remove(at: existingIdx)
        }
        var lo = 0
        var hi = allItems.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            let existing = allItems[mid]
            let comesBefore: Bool = (item.isPinned != existing.isPinned)
                ? (item.isPinned && !existing.isPinned)
                : (item.updatedAt > existing.updatedAt)
            if comesBefore { hi = mid } else { lo = mid + 1 }
        }
        allItems.insert(item, at: lo)

        if enforceRetentionCap {
            let maxUnpinned = effectiveMaxHistoryCount
            if maxUnpinned > 0 {
                var pinnedCount = 0
                for candidate in allItems {
                    if candidate.isPinned { pinnedCount += 1 } else { break }
                }
                let allowedTotal = pinnedCount + maxUnpinned
                if allItems.count > allowedTotal {
                    for idx in allowedTotal..<allItems.count {
                        searchIndex.remove(id: allItems[idx].id)
                    }
                    allItems.removeSubrange(allowedTotal..<allItems.count)
                }
            }
        }

        searchIndex.upsert(item)
        itemsVersion &+= 1
        updateLightweightStorageCounts()

        if isPanelOpen {
            lastDisplayTimestamp = Date()
            rebuildSearchCache(preferFirstSelection: false)
        }
    }

    private func applyInPlaceItemUpdate(_ rawUpdated: ClipboardItem) {
        let updated = compactForHotList(rawUpdated)
        if let idx = allItems.firstIndex(where: { $0.id == updated.id }) {
            allItems[idx] = updated
        } else {
            applyUpsertedItemInMemory(updated, enforceRetentionCap: false)
            return
        }
        searchIndex.updateInPlace(updated)
        itemsVersion &+= 1
        if isPanelOpen {
            lastDisplayTimestamp = Date()
            rebuildSearchCache(preferFirstSelection: false)
        }
    }

    private func applyRemovedItemInMemory(id: UUID) {
        hydratedBodyCache.removeValue(forKey: id)
        allItems.removeAll { $0.id == id }
        searchIndex.remove(id: id)
        itemsVersion &+= 1
        updateLightweightStorageCounts()
        if isPanelOpen {
            lastDisplayTimestamp = Date()
            rebuildSearchCache(preferFirstSelection: false)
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
        guard let rawFirst = cachedMatches.first?.item else { return }
        let firstItem = hydratedItem(for: rawFirst)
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
        idleMemoryTrimTask?.cancel()
        idleMemoryTrimTask = nil
        contentIndexer?.setPausedForInteractiveUI(true)
        isCyclingWithModifier = false
        isDraggingRow = false
        pendingRepeatCount = 1
        repeatInputText = ""
        isRepeatStripVisible = false
        editingAliasItem = nil
        aliasDraftText = ""
        cancelAllPendingDeletions()
        hoveredRowID = nil
        pendingPDFWatermarkPath = nil
        pdfWatermarkDraftText = ""
        inspectedSubfilePath = nil
        activeImageMagicOverride = nil
        activeTextTranslationOverride = nil
        multiSelectedIDs.removeAll()
        LiveTextSelectionBridge.shared.clear()
        quickPeekCoalesceTask?.cancel()
        quickPeekCoalesceTask = nil
        pendingHoverPeekTargetID = nil
        quickPeekTransitionDirection = 0
        scrollHoverSuppressUntil = 0
        cancelAutoPeek()
        isQuickPeekVisible = false
        isPointerHoverArmed = false
        displayPageLimit = 30

        let now = Date()
        let wasNonDefaultCategory = activeCategory != .all
        if wasNonDefaultCategory {
            activeCategory = .all
        }
        let cacheFresh = searchQuery.isEmpty
            && !wasNonDefaultCategory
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

        selectedItemID = cachedMatches.first?.item.id
        flushQuickPeekTargetImmediately()
        searchFocusTrigger &+= 1
        prewarmTopItemPreview()
        scheduleAutoPeekIfAppropriate(initialOpen: true)

        let bundleIDs = visibleRows.prefix(20).compactMap(\.item.sourceAppBundleID)
        AssetCache.shared.prewarmAppIconsAsync(for: bundleIDs)
    }

    func handlePanelDidClose() {
        isPanelOpen = false
        contentIndexer?.setPausedForInteractiveUI(false)
        isCyclingWithModifier = false
        isDraggingRow = false
        pendingRepeatCount = 1
        repeatInputText = ""
        isRepeatStripVisible = false
        editingAliasItem = nil
        aliasDraftText = ""
        cancelAllPendingDeletions()
        hoveredRowID = nil
        pendingPDFWatermarkPath = nil
        pdfWatermarkDraftText = ""
        inspectedSubfilePath = nil
        activeImageMagicOverride = nil
        activeTextTranslationOverride = nil
        multiSelectedIDs.removeAll()
        LiveTextSelectionBridge.shared.clear()
        quickPeekCoalesceTask?.cancel()
        quickPeekCoalesceTask = nil
        pendingHoverPeekTargetID = nil
        quickPeekTransitionDirection = 0
        scrollHoverSuppressUntil = 0
        cancelAutoPeek()
        MiniAudioPlayer.shared.stop()
        InlineVideoPlayerController.shared.stop()
        isQuickPeekVisible = false
        hydratedBodyCache.removeAll(keepingCapacity: false)
        scheduleIdleMemoryTrim()
    }

    func toggleQuickPeek() {
        guard selectedMatch != nil else { return }
        cancelAutoPeek()
        flushQuickPeekTargetImmediately()
        isQuickPeekVisible.toggle()
        Haptics.tap(enabled: preferences.playHapticFeedback)
    }

    func refreshAccessibilityStatus() {
        let trusted = AccessibilityService.isTrusted
        isAccessibilityTrusted = trusted
        if !trusted {
            onAccessibilityRevoked?()
            return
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
    }

    func handleCapturedEvent(_ event: CapturedClipboardEvent) {
        autoPasteService.cancelPendingRepeatPaste()
        do {
            let saved = try repository.saveCaptured(
                event.payload,
                sourceAppBundleID: event.sourceAppBundleID,
                sourceAppName: event.sourceAppName,
                preferences: preferences,
                maxHistoryCountOverride: preferences.maxHistoryCount,
                deferGarbageCollection: true,
                isRemoteHandoff: event.isRemoteHandoff
            )
            if let saved {
                applyUpsertedItemInMemory(saved, enforceRetentionCap: true)
                scheduleBackgroundMaintenanceAndStats()

                QuickAnalysisCache.shared.prewarmForCapture(saved, maskSensitive: preferences.maskSensitiveTokens)
                if isMediaIndexingEffectivelyEnabled {
                    contentIndexer?.enqueueImmediate(
                        saved,
                        blobs: repository.blobs,
                        enabled: true
                    )
                }
                if preferences.showMenuBarCapturePulse {
                    onNewCapturePulse?()
                }
                if isNotchIslandEffectivelyEnabled {
                    onItemCaptured?(saved)
                } else if saved.isRemoteHandoff {
                    onShowToast?(
                        L10n.pick(
                            zh: "iPhone 接力已同步 · \(saved.title.prefix(18))",
                            en: "iPhone Handoff · \(saved.title.prefix(18))"
                        ),
                        "iphone.radiowaves.left.and.right"
                    )
                }
            }
        } catch {
            logger.error("Failed to save captured clipboard item: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Promotes an actively previewed item to the very front of the background Vision pre-detection queue
    /// if it hasn't been stamped with the latest capability tags yet.
    func prioritizeContentIndexing(for item: ClipboardItem) {
        guard isMediaIndexingEffectivelyEnabled, item.needsContentIndexing else { return }
        contentIndexer?.enqueueImmediate(item, blobs: repository.blobs, enabled: true)
    }

    // MARK: - Navigation (O(1))

    func selectCategory(_ category: CategoryFilter, haptic: Bool = false) {
        guard category != activeCategory else { return }
        activeCategory = category
        if haptic {
            Haptics.tap(enabled: preferences.playHapticFeedback)
        }
    }

    func cycleCategory(delta: Int) {
        let all = CategoryFilter.allCases
        guard let currentIdx = all.firstIndex(of: activeCategory) else { return }
        let nextIdx = (currentIdx + delta + all.count) % all.count
        selectCategory(all[nextIdx], haptic: true)
    }

    func moveSelection(delta: Int, wrap: Bool = false) {
        guard !cachedMatches.isEmpty else {
            selectedItemID = nil
            return
        }
        isPointerHoverArmed = false
        let currentIdx = selectedItemID.flatMap { indexByID[$0] } ?? 0
        let nextIdx: Int
        if wrap {
            nextIdx = (currentIdx + delta + cachedMatches.count) % cachedMatches.count
        } else {
            nextIdx = min(max(currentIdx + delta, 0), cachedMatches.count - 1)
        }

        // Expand visible history page cleanly if keyboard arrows walk past current page boundary
        if nextIdx >= displayPageLimit {
            loadMoreVisibleRowsIfNeeded()
        }

        if nextIdx != currentIdx || selectedItemID == nil {
            pendingSelectionChangeSource = .keyboard
            selectedItemID = cachedMatches[nextIdx].item.id
            pendingSelectionChangeSource = .programmatic
            keyboardNavigationToken &+= 1
            Haptics.tap(enabled: preferences.playHapticFeedback)
        }
    }

    func noteRowHoverChanged(id: UUID, isHovering: Bool) {
        if isHovering {
            hoveredRowID = id
            selectByHover(id)
        } else {
            if hoveredRowID == id {
                hoveredRowID = nil
            }
            if pendingHoverPeekTargetID == id {
                quickPeekCoalesceTask?.cancel()
                quickPeekCoalesceTask = nil
                pendingHoverPeekTargetID = nil
            }
        }
    }

    func selectByHover(_ id: UUID) {
        guard isPointerHoverArmed, !isActivelyScrolling else { return }
        if selectedItemID != id {
            pendingSelectionChangeSource = .hover
            selectedItemID = id
            pendingSelectionChangeSource = .programmatic
        } else if quickPeekItemID != id, pendingHoverPeekTargetID != id {
            // Re-arm the 120ms hover preview debounce if the user re-entered the already-highlighted row
            syncQuickPeekTarget(to: id, source: .hover)
        }
    }

    /// Immediately highlights whichever row the cursor is already resting over the moment pointer hover arms.
    func selectHoveredRowIfArmed() {
        guard isPointerHoverArmed, !isActivelyScrolling else { return }
        if let rowID = hoveredRowID {
            selectByHover(rowID)
        }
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
                if let updated = try repository.markUsed(id: item.id, moveToTop: preferences.moveUsedItemToTop) {
                    applyUpsertedItemInMemory(updated, enforceRetentionCap: false)
                }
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
        //    target `<input>`, and inserts the text via pasteboard + Cmd+V.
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
            if let updated = try repository.markUsed(id: item.id, moveToTop: preferences.moveUsedItemToTop) {
                applyUpsertedItemInMemory(updated, enforceRetentionCap: false)
            }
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
                let hydrated = self.hydratedItem(for: item)
                let wrote = self.autoPasteService.writeToPasteboard(
                    item: hydrated,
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
                    en: "Repeat paste for this format requires Auto-Paste on Select"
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
                    en: "Repeat paste for this format requires Auto-Paste on Select"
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
            if let updated = try repository.updateAlias(id: target.id, alias: draft.isEmpty ? nil : draft) {
                applyInPlaceItemUpdate(updated)
            }
            selectedItemID = target.id
            Haptics.tap(enabled: preferences.playHapticFeedback)
            onShowToast?(
                draft.isEmpty
                    ? L10n.pick(zh: "已清除别名", en: "Alias cleared")
                    : L10n.pick(
                        zh: "已设别名「\(draft)」",
                        en: "Alias set to \"\(draft)\""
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
                L10n.pick(zh: "压缩图片失败", en: "Failed to compress image"),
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
                    en: "Compressed to \(sizeStr) & pasted"
                ),
                "arrow.down.right.and.arrow.up.left"
            )
        } else {
            requestDismissPanel(.smooth)
            onShowToast?(
                L10n.pick(
                    zh: "已压缩至 \(sizeStr) 并复制",
                    en: "Compressed to \(sizeStr) & copied"
                ),
                "checkmark.circle.fill"
            )
        }
    }

    func saveImageToDesktop(_ item: ClipboardItem) {
        guard let url = autoPasteService.saveImageToDesktop(item: item, blobs: repository.blobs) else {
            onShowToast?(
                L10n.pick(zh: "保存图片失败", en: "Failed to save image"),
                "exclamationmark.triangle"
            )
            return
        }
        Haptics.commit(enabled: preferences.playHapticFeedback)
        onShowToast?(
            L10n.pick(
                zh: "已保存到桌面：\(url.lastPathComponent)",
                en: "Saved to Desktop: \(url.lastPathComponent)"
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
                L10n.pick(zh: "图片转换失败", en: "Image conversion failed"),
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
                    en: "Converted to image & pasted"
                ),
                "photo.badge.checkmark"
            )
        } else {
            requestDismissPanel(.smooth)
            onShowToast?(
                L10n.pick(
                    zh: "已复制为图片（\(label)）",
                    en: "Copied as image (\(label))"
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
                L10n.pick(zh: "保存图片失败", en: "Failed to save image"),
                "exclamationmark.triangle"
            )
            return
        }
        Haptics.commit(enabled: preferences.playHapticFeedback)
        onShowToast?(
            L10n.pick(
                zh: "已保存到桌面：\(url.lastPathComponent)",
                en: "Saved to Desktop: \(url.lastPathComponent)"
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
                    en: "Image too large or unreadable for Base64 (2.5 MB max)"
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
                L10n.pick(zh: "图片处理失败", en: "Image processing failed"),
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
                    en: "Pasted \(label)"
                ),
                symbol
            )
        } else {
            requestDismissPanel(.smooth)
            onShowToast?(
                L10n.pick(
                    zh: "已复制\(label)",
                    en: "Copied \(label)"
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
                L10n.pick(zh: "保存图片失败", en: "Failed to save image"),
                "exclamationmark.triangle"
            )
            return
        }
        Haptics.commit(enabled: preferences.playHapticFeedback)
        onShowToast?(
            L10n.pick(
                zh: "已保存到桌面：\(url.lastPathComponent)",
                en: "Saved to Desktop: \(url.lastPathComponent)"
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

    // MARK: - Unified Async Large-File Background Operations (Notch / HUD Live Activity)

    static func archiveExtractDedupeKey(filePath: String) -> String {
        "archive-extract:\(filePath)"
    }

    func fileByteSize(atPath path: String) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let num = attrs[.size] as? NSNumber else {
            return nil
        }
        return max(0, num.int64Value)
    }

    /// Launches a panel-independent async archive extraction managed by `backgroundTasks`.
    /// Large archives (>= 5 MB) surface live progress immediately in the Notch Island / Floating Activity HUD;
    /// smaller archives promote automatically only if still running after 320 ms (zero flicker for tiny ZIPs).
    @discardableResult
    func startArchiveExtraction(
        filePath: String,
        estimatedUncompressedBytes: UInt64 = 0,
        fileSizeBytes: Int64? = nil,
        revealInFinderOnCompleteIfUnpromoted: Bool = false
    ) -> UUID? {
        let resolvedSize = fileSizeBytes ?? fileByteSize(atPath: filePath)
        let fileName = URL(fileURLWithPath: filePath).lastPathComponent
        let dedupeKey = Self.archiveExtractDedupeKey(filePath: filePath)

        guard let registration = backgroundTasks.beginTask(
            dedupeKey: dedupeKey,
            kind: .archiveExtract,
            title: fileName,
            sourcePath: filePath,
            fileSizeBytes: resolvedSize,
            initialStatus: L10n.pick(zh: "准备解压…", en: "Preparing extraction…"),
            initialProgress: 0.02,
            canCancel: true
        ) else {
            return backgroundTasks.activeTask(forDedupeKey: dedupeKey)?.id
        }

        let taskID = registration.id
        let token = registration.token
        let manager = backgroundTasks

        let swiftTask = Task { @MainActor [weak self] in
            let outcome = await ArchiveInspectorService.extractArchive(
                filePath: filePath,
                estimatedUncompressedBytes: estimatedUncompressedBytes,
                cancelToken: token,
                onProgress: { progress, status in
                    Task { @MainActor in
                        manager.updateProgress(id: taskID, progress: progress, statusText: status)
                    }
                }
            )
            guard let self else { return }

            switch outcome {
            case .extracted(let destURL, let count, let fellBackToDownloads):
                manager.recordExtractedDestination(destURL, forSourcePath: filePath)
                let wasPromoted = manager.state.task(id: taskID)?.isPromotedToNotch ?? false
                let summary: String = if fellBackToDownloads {
                    L10n.pick(
                        zh: "已解压到「下载」· \(destURL.lastPathComponent)",
                        en: "Extracted to Downloads · \(destURL.lastPathComponent)"
                    )
                } else {
                    L10n.pick(
                        zh: "已解压 \(count) 项 · \(destURL.lastPathComponent)",
                        en: "Extracted \(count) item(s) · \(destURL.lastPathComponent)"
                    )
                }
                manager.complete(
                    id: taskID,
                    summary: summary,
                    revealPath: destURL.path,
                    promoteIfHidden: !self.isPanelOpen
                )
                Haptics.commit(enabled: self.preferences.playHapticFeedback)
                if !wasPromoted {
                    self.onShowToast?(summary, "archivebox.fill")
                    if revealInFinderOnCompleteIfUnpromoted {
                        NSWorkspace.shared.activateFileViewerSelecting([destURL])
                    }
                }

            case .cancelled:
                manager.cancel(id: taskID)

            case .toolRequired(let hint):
                manager.fail(
                    id: taskID,
                    reason: hint,
                    fallbackOpenPath: filePath,
                    promoteIfHidden: !self.isPanelOpen
                )
                if self.isPanelOpen {
                    self.onShowToast?(hint, "exclamationmark.triangle")
                }

            case .failed(let reason):
                manager.fail(
                    id: taskID,
                    reason: reason,
                    fallbackOpenPath: filePath,
                    promoteIfHidden: !self.isPanelOpen
                )
                if self.isPanelOpen {
                    self.onShowToast?(reason, "exclamationmark.triangle")
                }
            }
        }
        backgroundTasks.attachSwiftTask(swiftTask, to: taskID)
        return taskID
    }

    /// Smart delivery for async image renders:
    /// - Fast render while panel is still open: immediate auto-paste (zero behavior regression).
    /// - Heavy/slow render after the user moved on: copy cleanly to clipboard + Live Activity confirmation (never pastes into the wrong app!).
    func deliverAsyncMagicImage(
        taskID: UUID,
        pngData: Data,
        label: String,
        symbol: String,
        startedAt: Date
    ) {
        let elapsed = Date().timeIntervalSince(startedAt)
        let safeToAutoPaste = isPanelOpen && elapsed <= BackgroundTaskPolicy.safeAutoPasteMaxElapsedSeconds

        if safeToAutoPaste {
            backgroundTasks.complete(
                id: taskID,
                summary: L10n.pick(zh: "已完成\(label)", en: "\(label) ready"),
                promoteIfHidden: false
            )
            pasteMagicImage(pngData: pngData, label: label, symbol: symbol)
            return
        }

        guard autoPasteService.writeImageDataToPasteboard(pngData, isSVG: false) else {
            backgroundTasks.fail(
                id: taskID,
                reason: L10n.pick(zh: "写入剪贴板失败", en: "Failed to write image to clipboard"),
                promoteIfHidden: true
            )
            return
        }
        onAcknowledgeSelfWrite?()
        Haptics.commit(enabled: preferences.playHapticFeedback)
        let summary = L10n.pick(
            zh: "已复制\(label)，按 ⌘V 粘贴",
            en: "Copied \(label) — press ⌘V"
        )
        backgroundTasks.complete(
            id: taskID,
            summary: summary,
            promoteIfHidden: true
        )
    }

    /// One-click right-click action: offline foreground cutout (or die-cut white-border sticker) and smart async delivery.
    func magicCutoutAndPaste(_ item: ClipboardItem, stickerBorder: Bool) {
        guard let source = imageMagicSource(for: item) else { return }
        let fileSize = fileByteSize(atPath: source.fileURL.path)
        let title = stickerBorder
            ? L10n.pick(zh: "生成贴纸", en: "Sticker Cutout")
            : L10n.pick(zh: "智能抠图", en: "Subject Cutout")
        let dedupeKey = "image-cutout:\(source.cacheKey):\(stickerBorder)"
        guard let registration = backgroundTasks.beginTask(
            dedupeKey: dedupeKey,
            kind: .imageProcess,
            title: title,
            sourcePath: source.fileURL.path,
            fileSizeBytes: fileSize,
            initialStatus: L10n.pick(zh: "正在识别主体轮廓…", en: "Lifting foreground subject…"),
            initialProgress: nil,
            canCancel: true
        ) else {
            return
        }
        let taskID = registration.id
        let token = registration.token
        let startedAt = Date()
        let manager = backgroundTasks

        imageMagicContextTask?.cancel()
        let swiftTask = Task { @MainActor [weak self] in
            let outcome = await ImageMagicService.shared.extractSubjectLift(from: source)
            guard !Task.isCancelled, !token.isCancelled, let self else {
                manager.cancel(id: taskID)
                return
            }
            switch outcome {
            case .ready(let artifact):
                manager.updateProgress(id: taskID, progress: 0.72, statusText: L10n.pick(zh: "正在渲染透明 PNG…", en: "Rendering transparent PNG…"))
                guard let rendered = await ImageMagicService.shared.renderSubjectCutout(
                    artifact: artifact,
                    stickerBorder: stickerBorder
                ), !Task.isCancelled, !token.isCancelled else {
                    if token.isCancelled || Task.isCancelled {
                        manager.cancel(id: taskID)
                    } else {
                        let msg = L10n.pick(zh: "抠图渲染失败", en: "Cutout rendering failed")
                        manager.fail(id: taskID, reason: msg, promoteIfHidden: !self.isPanelOpen)
                        if self.isPanelOpen { self.onShowToast?(msg, "exclamationmark.triangle") }
                    }
                    return
                }
                self.deliverAsyncMagicImage(
                    taskID: taskID,
                    pngData: rendered.pngData,
                    label: rendered.actionLabel,
                    symbol: stickerBorder ? "face.smiling" : "sparkles",
                    startedAt: startedAt
                )
            case .noSubjectFound:
                let msg = L10n.pick(zh: "未在图中识别到可分离的主体", en: "No foreground subject detected")
                manager.fail(id: taskID, reason: msg, promoteIfHidden: !self.isPanelOpen)
                if self.isPanelOpen { self.onShowToast?(msg, "sparkles") }
            case .failed:
                let msg = L10n.pick(zh: "无法处理此图片", en: "Could not process image")
                manager.fail(id: taskID, reason: msg, promoteIfHidden: !self.isPanelOpen)
                if self.isPanelOpen { self.onShowToast?(msg, "exclamationmark.triangle") }
            }
        }
        imageMagicContextTask = swiftTask
        backgroundTasks.attachSwiftTask(swiftTask, to: taskID)
    }

    /// One-click right-click action: offline face + sensitive text smart frosted redaction and smart async delivery.
    func magicRedactAndPaste(_ item: ClipboardItem, style: RedactionStyle = .frostedGlass) {
        guard let source = imageMagicSource(for: item) else { return }
        let fileSize = fileByteSize(atPath: source.fileURL.path)
        let dedupeKey = "image-redact:\(source.cacheKey):\(style.rawValue)"
        guard let registration = backgroundTasks.beginTask(
            dedupeKey: dedupeKey,
            kind: .imageProcess,
            title: L10n.pick(zh: "隐私智能打码", en: "Smart Privacy Redact"),
            sourcePath: source.fileURL.path,
            fileSizeBytes: fileSize,
            initialStatus: L10n.pick(zh: "正在检测人脸与敏感字段…", en: "Scanning faces & sensitive text…"),
            initialProgress: nil,
            canCancel: true
        ) else {
            return
        }
        let taskID = registration.id
        let token = registration.token
        let startedAt = Date()
        let manager = backgroundTasks

        imageMagicContextTask?.cancel()
        let swiftTask = Task { @MainActor [weak self] in
            let artifact = await ImageMagicService.shared.analyzeRedaction(from: source)
            guard !Task.isCancelled, !token.isCancelled, let self else {
                manager.cancel(id: taskID)
                return
            }
            guard let artifact else {
                let msg = L10n.pick(zh: "无法分析此图片", en: "Could not analyze image")
                manager.fail(id: taskID, reason: msg, promoteIfHidden: !self.isPanelOpen)
                if self.isPanelOpen { self.onShowToast?(msg, "exclamationmark.triangle") }
                return
            }
            guard !artifact.regions.isEmpty else {
                let msg = L10n.pick(zh: "未检测到人脸或敏感信息", en: "No faces or sensitive text found")
                manager.complete(id: taskID, summary: msg, promoteIfHidden: !self.isPanelOpen)
                if self.isPanelOpen { self.onShowToast?(msg, "checkmark.shield") }
                return
            }
            manager.updateProgress(id: taskID, progress: 0.72, statusText: L10n.pick(zh: "正在生成隐私打码图像…", en: "Rendering redacted image…"))
            guard let rendered = await ImageMagicService.shared.renderRedactedImage(
                artifact: artifact,
                style: style,
                includeFaces: true,
                includeText: true
            ), !Task.isCancelled, !token.isCancelled else {
                manager.cancel(id: taskID)
                return
            }
            let summary = ImageMagicService.summaryText(for: artifact.regions, includeFaces: true, includeText: true)
            self.deliverAsyncMagicImage(
                taskID: taskID,
                pngData: rendered.pngData,
                label: "\(rendered.actionLabel)（\(summary)）",
                symbol: "eye.slash.fill",
                startedAt: startedAt
            )
        }
        imageMagicContextTask = swiftTask
        backgroundTasks.attachSwiftTask(swiftTask, to: taskID)
    }

    // MARK: - Paste & Item Actions

    func commitSelection(mode: PasteMode, repeatCount: Int? = nil) {
        guard let baseItem = selectedMatch?.item else { return }
        let item = activeInspectedSubfileItem(for: baseItem) ?? baseItem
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
                label: L10n.pick(zh: "译文", en: "Translation")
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

    func commit(item rawItem: ClipboardItem, mode: PasteMode, repeatCount: Int? = nil) {
        // HoldV requires Accessibility permission; if revoked at runtime, immediately return to setup.
        guard AccessibilityService.isTrusted else {
            requestDismissPanel(.immediate)
            onAccessibilityRevoked?()
            return
        }

        let item = hydratedItem(for: rawItem)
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
                    en: "Item file is no longer available"
                ),
                "exclamationmark.triangle"
            )
            return
        }

        if requestedCount >= 2 && !plan.downgradedFromRepeat {
            recordRepeatCountUsage(requestedCount)
        }

        onAcknowledgeSelfWrite?()
        Haptics.commit(enabled: preferences.playHapticFeedback)

        let itemIDToMarkUsed = item.id
        let moveUsedToTop = preferences.moveUsedItemToTop
        let recordUsageAfterCommit: () -> Void = { [weak self] in
            guard let self else { return }
            do {
                if let updated = try self.repository.markUsed(id: itemIDToMarkUsed, moveToTop: moveUsedToTop) {
                    self.applyUpsertedItemInMemory(updated, enforceRetentionCap: false)
                }
            } catch {
                self.logger.error("Failed to mark item used: \(error.localizedDescription, privacy: .public)")
            }
        }

        if plan.syntheticPasteCount > 0 {
            let syntheticCount = plan.syntheticPasteCount
            // Dismiss & dispatch ⌘V immediately; defer SQLite `markUsed` until after paste triggers so commit feels instantaneous!
            requestDismissPanel(.fastCommit) { [weak self] in
                self?.autoPasteService.sendCommandV(afterDelayMilliseconds: 12, repeatCount: syntheticCount)
                recordUsageAfterCommit()
            }
            if syntheticCount > 1 {
                onShowToast?(
                    L10n.pick(
                        zh: "正在连续粘贴 \(syntheticCount) 次",
                        en: "Pasting \(syntheticCount)× in a row"
                    ),
                    "repeat"
                )
            }
        } else {
            requestDismissPanel(.smooth)
            recordUsageAfterCommit()
            let msg: String
            if plan.deliveredCopies > 1 {
                msg = L10n.pick(
                    zh: "已复制 \(plan.deliveredCopies) 份到剪贴板",
                    en: "Copied \(plan.deliveredCopies) copies to clipboard"
                )
            } else if plan.downgradedFromRepeat {
                msg = L10n.pick(
                    zh: "已复制 1 份（此格式连贴需开启「选中后自动粘贴」）",
                    en: "Copied 1 copy (repeat paste for this format requires Auto-Paste)"
                )
            } else {
                msg = shouldWritePlainText
                    ? L10n.pick(zh: "已复制纯文本", en: "Copied plain text")
                    : L10n.pick(zh: "已复制到剪贴板", en: "Copied to clipboard")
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
                en: "Copied \(label)"
            ),
            "checkmark.circle.fill"
        )
    }

    func copyCustomText(_ text: String, label: String) {
        guard !text.isEmpty else { return }
        autoPasteService.writeRawString(text)
        onAcknowledgeSelfWrite?()
        Haptics.tap(enabled: preferences.playHapticFeedback)
        onShowToast?(
            L10n.pick(zh: "已复制 · \(label)", en: "Copied · \(label)"),
            "doc.on.doc"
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
                    en: "Copied \(label)"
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
                applyUpsertedItemInMemory(updated, enforceRetentionCap: false)
                selectedItemID = updated.id
                Haptics.tap(enabled: preferences.playHapticFeedback)
            }
        } catch {
            logger.error("Failed to toggle pin: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - ⌘D Inline Rose-Coral Countdown Delete (Reversible & Multi-Row Safe)

    func togglePendingDeleteForHoveredOrSelected() {
        let candidateID = (isPointerHoverArmed ? hoveredRowID : nil)
            ?? selectedItemID
            ?? cachedMatches.first?.item.id
        guard let targetID = candidateID else { return }

        if pendingDeletions[targetID] != nil {
            cancelPendingDeletion(id: targetID)
            return
        }

        if cachedMatches.contains(where: { $0.item.id == targetID }) {
            armPendingDeletion(id: targetID, target: .clipboardItem(targetID))
        }
    }

    private func armPendingDeletion(id: UUID, target: PendingRowDeletion.Target) {
        pendingDeletionTasks[id]?.cancel()
        let duration = PendingRowDeletion.defaultDuration
        let state = PendingRowDeletion(
            id: id,
            target: target,
            startedAt: Date(),
            duration: duration
        )
        pendingDeletions[id] = state
        pendingDeletionOrder.removeAll { $0 == id }
        pendingDeletionOrder.append(id)
        Haptics.tap(enabled: preferences.playHapticFeedback)

        let sleepMs = max(100, Int((duration * 1000.0).rounded()))
        pendingDeletionTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(sleepMs))
            guard !Task.isCancelled, let self else { return }
            self.commitPendingDeletion(id: id)
        }
    }

    func cancelPendingDeletion(id: UUID, haptic: Bool = true) {
        pendingDeletionTasks[id]?.cancel()
        pendingDeletionTasks.removeValue(forKey: id)
        let removed = pendingDeletions.removeValue(forKey: id) != nil
        pendingDeletionOrder.removeAll { $0 == id }
        if removed && haptic {
            Haptics.tap(enabled: preferences.playHapticFeedback)
        }
    }

    @discardableResult
    func cancelMostRecentPendingDeletion() -> Bool {
        while let latestID = pendingDeletionOrder.popLast() {
            if pendingDeletions[latestID] != nil {
                cancelPendingDeletion(id: latestID, haptic: true)
                return true
            }
        }
        if let fallbackID = pendingDeletions.keys.first {
            cancelPendingDeletion(id: fallbackID, haptic: true)
            return true
        }
        return false
    }

    func cancelAllPendingDeletions(haptic: Bool = false) {
        let hadAny = !pendingDeletions.isEmpty
        for task in pendingDeletionTasks.values {
            task.cancel()
        }
        pendingDeletionTasks.removeAll()
        pendingDeletions.removeAll()
        pendingDeletionOrder.removeAll()
        if hadAny && haptic {
            Haptics.tap(enabled: preferences.playHapticFeedback)
        }
    }

    private func commitPendingDeletion(id: UUID) {
        pendingDeletionTasks.removeValue(forKey: id)
        pendingDeletionOrder.removeAll { $0 == id }
        guard let pending = pendingDeletions.removeValue(forKey: id) else { return }

        switch pending.target {
        case .clipboardItem(let itemID):
            if let item = cachedMatches.first(where: { $0.item.id == itemID })?.item
                ?? allItems.first(where: { $0.id == itemID }) {
                delete(item, allowUndo: false)
            }
        }
    }

    func deleteSelected() {
        guard let item = selectedMatch?.item else { return }
        delete(item)
    }

    func delete(_ item: ClipboardItem, allowUndo: Bool = true) {
        cancelPendingDeletion(id: item.id, haptic: false)
        let oldIndex = indexByID[item.id]

        do {
            // Release any previously superseded pending-undo item's protected blobs
            if let superseded = lastDeletedItem {
                repository.releaseProtectedUndoBlobs(for: superseded.id)
            }
            guard let deleted = try repository.delete(id: item.id) else { return }
            if allowUndo {
                lastDeletedItem = deleted
            } else {
                repository.releaseProtectedUndoBlobs(for: deleted.id)
                undoExpirationTask?.cancel()
                undoExpirationTask = nil
                lastDeletedItem = nil
            }
            applyRemovedItemInMemory(id: deleted.id)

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
            if allowUndo {
                scheduleUndoExpiration()
            }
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
            applyUpsertedItemInMemory(item, enforceRetentionCap: false)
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
            QuickAnalysisCache.shared.clearAll()
            reloadFromStore(refreshDiskStatsSync: false)
            refreshStorageStatsAsync()
            onShowToast?(
                L10n.pick(
                    zh: "已清空未置顶历史（置顶项已保留）",
                    en: "Cleared unpinned history (pinned items kept)"
                ),
                "trash"
            )
        } catch {
            logger.error("Failed to clear unpinned history: \(error.localizedDescription, privacy: .public)")
        }
    }

    func openSelectedExternal() {
        guard let baseItem = selectedMatch?.item else { return }
        let target = activeInspectedSubfileItem(for: baseItem) ?? baseItem
        openExternal(target)
    }

    /// Synthesizes a single-file `ClipboardItem` when the user has drilled into a specific subfile
    /// inside a multi-file Quick Peek list so every preview stage, share orb,
    /// and keyboard shortcut works identically to a standalone copied file.
    func activeInspectedSubfileItem(for parent: ClipboardItem) -> ClipboardItem? {
        guard parent.kind == .file,
              parent.filePaths.count > 1,
              let subPath = inspectedSubfilePath,
              parent.filePaths.contains(subPath) else {
            return nil
        }
        let url = URL(fileURLWithPath: subPath)
        let size = (try? FileManager.default.attributesOfItem(atPath: subPath)[.size] as? NSNumber)?.int64Value ?? 0
        let digest = BlobStorage.sha256Hex("\(parent.id.uuidString)::\(subPath)")
        let hexChars = Array(digest.prefix(32))
        let uuidString = "\(String(hexChars[0..<8]))-\(String(hexChars[8..<12]))-\(String(hexChars[12..<16]))-\(String(hexChars[16..<20]))-\(String(hexChars[20..<32]))"
        let stableID = UUID(uuidString: uuidString) ?? UUID()
        return ClipboardItem(
            id: stableID,
            contentHash: "subfile:\(subPath)",
            kind: .file,
            plainText: subPath,
            title: url.lastPathComponent,
            byteSize: size,
            filePaths: [subPath],
            sourceAppBundleID: parent.sourceAppBundleID,
            sourceAppName: parent.sourceAppName,
            isPinned: parent.isPinned,
            createdAt: parent.createdAt,
            updatedAt: parent.updatedAt
        )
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
                L10n.pick(zh: "已暂停剪贴板记录", en: "Clipboard recording paused"),
                "pause.circle.fill"
            )
        } else {
            onShowToast?(
                L10n.pick(zh: "已恢复剪贴板记录", en: "Clipboard recording resumed"),
                "play.circle.fill"
            )
        }
    }

    func toggleNotchIsland() {
        updatePreferences { $0.enableNotchIsland.toggle() }
        Haptics.tap(enabled: preferences.playHapticFeedback)
        onShowToast?(
            preferences.enableNotchIsland
                ? L10n.pick(zh: "已开启刘海灵动岛剪贴板", en: "Notch Clipboard Island enabled")
                : L10n.pick(zh: "已关闭刘海灵动岛剪贴板", en: "Notch Clipboard Island disabled"),
            "menubar.dock.rectangle"
        )
    }

    // MARK: - Preferences Updates

    func updatePreferences(_ mutate: (inout AppPreferences) -> Void) {
        let oldLanguage = preferences.language
        let oldCommandVMode = preferences.commandVMode
        let oldCommandVLongPressMs = preferences.commandVLongPressMs
        let oldMax = preferences.maxHistoryCount
        let oldRetention = preferences.retentionDays
        let oldIndexing = preferences.enableMediaContentIndexing
        let oldMask = preferences.maskSensitiveTokens
        let oldStealth = preferences.hideFromScreenSharing
        let oldNotch = preferences.enableNotchIsland

        mutate(&preferences)
        preferencesStore.save(preferences)

        let languageChanged = preferences.language != oldLanguage
        if languageChanged {
            L10n.setPreference(preferences.language)
            preferencesStore.syncAppAppleLanguages(for: preferences.language)
            TextPreviewCache.shared.clearCache()
            FilePreviewService.shared.clearCache()
            QuickAnalysisCache.shared.invalidateLanguageSensitiveCaches()
            itemsVersion &+= 1
            languageRevision &+= 1
            updateService.languageRevision &+= 1
        }

        if preferences.commandVMode != oldCommandVMode || preferences.commandVLongPressMs != oldCommandVLongPressMs {
            onCommandVConfigOrTrustChanged?()
        }
        if preferences.maxHistoryCount != oldMax || preferences.retentionDays != oldRetention {
            try? repository.applyRetention(
                maxUnpinnedCount: preferences.maxHistoryCount,
                retentionDays: preferences.retentionDays,
                deferGarbageCollection: true
            )
            reloadFromStore(refreshDiskStatsSync: false)
            scheduleBackgroundMaintenanceAndStats()
        } else if preferences.maskSensitiveTokens != oldMask || languageChanged {
            rebuildSearchCache(preferFirstSelection: false)
        }
        if preferences.enableMediaContentIndexing != oldIndexing {
            if isMediaIndexingEffectivelyEnabled {
                startBackgroundContentBackfill()
            } else {
                contentIndexer?.stop()
            }
        }
        if preferences.enableNotchIsland != oldNotch {
            onNotchIslandPreferenceChanged?(isNotchIslandEffectivelyEnabled)
        }
        if preferences.hideFromScreenSharing != oldStealth {
            ScreenSharingStealthCoordinator.shared.setGlobalStealthEnabled(preferences.hideFromScreenSharing)
        }
        if languageChanged {
            onLanguageChanged?()
        }
    }

    // MARK: - Search & ViewModel Cache Builder

    /// Fast pre-indexed search exposed to companion views (e.g. Notch Island inline search)
    /// so they share the exact same pre-lowercased `ClipboardSearchIndex` + Bloom filter + FTS5 deep body recall.
    func searchItems(query: String, category: CategoryFilter = .all) -> [SearchMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let ftsIDs: Set<UUID> = trimmed.count >= 3
            ? Set(repository.searchFTS(query: trimmed, limit: 200))
            : []
        return FuzzySearchEngine.search(
            index: searchIndex,
            query: query,
            category: category,
            ftsCandidateIDs: ftsIDs
        )
    }

    private func rebuildSearchCache(preferFirstSelection: Bool) {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let ftsCandidateIDs: Set<UUID> = trimmedQuery.count >= 3
            ? Set(repository.searchFTS(query: trimmedQuery, limit: 250))
            : []

        let results = FuzzySearchEngine.search(
            index: searchIndex,
            query: searchQuery,
            category: activeCategory,
            ftsCandidateIDs: ftsCandidateIDs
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
        if searchQuery.isEmpty && activeCategory == .all {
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

    private func scheduleAutoPeekIfAppropriate(initialOpen: Bool = false, forHoverSettle: Bool = false) {
        cancelAutoPeek()
        guard isPanelOpen else { return }

        guard let item = quickPeekMatch?.item else {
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

        if forHoverSettle {
            isQuickPeekVisible = true
            return
        }

        // Choreographed two-window entrance: Window 1 launches at t=0ms, then Window 2 glides out
        // right on its momentum crest ~42ms later (30ms under Reduce Motion).
        let targetID = item.id
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let delayMs: Int = if initialOpen {
            reduceMotion ? 30 : 42
        } else {
            65
        }
        autoPeekTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self,
                  self.isPanelOpen,
                  self.quickPeekMatch?.item.id == targetID else {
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
        if let selectedItemID, indexByID[selectedItemID] != nil {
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
            self.scheduleBackgroundMaintenanceAndStats()
        }
    }

    // MARK: - Native macOS Integrations (Stealth, Find Pasteboard, AirDrop)

    func toggleScreenSharingStealth() {
        updatePreferences { $0.hideFromScreenSharing.toggle() }
        Haptics.tap(enabled: preferences.playHapticFeedback)
        let enabled = preferences.hideFromScreenSharing
        onShowToast?(
            enabled
                ? L10n.pick(zh: "投屏与录屏隐身已开启", en: "Hidden from screen sharing & recordings")
                : L10n.pick(zh: "投屏与录屏隐身已关闭", en: "Visible in screen sharing & recordings"),
            enabled ? "eye.slash.fill" : "eye.fill"
        )
    }

    func writeItemToSystemFindPasteboard(_ rawItem: ClipboardItem) {
        let candidate: String
        if let textOverride = activeTextTranslationOverride, textOverride.itemID == rawItem.id {
            candidate = textOverride.translatedText
        } else {
            candidate = hydratedItem(for: rawItem).plainText
        }
        guard SystemFindPasteboardService.write(candidate) else { return }
        Haptics.tap(enabled: preferences.playHapticFeedback)
        requestDismissPanel(.smooth)
        onShowToast?(
            L10n.pick(zh: "已设为全局查找词 · 按 ⌘G 即可搜索", en: "Loaded into System Find · Press ⌘G to search"),
            "magnifyingglass"
        )
    }

    func shareItemViaAirDrop(_ item: ClipboardItem) {
        Haptics.tap(enabled: preferences.playHapticFeedback)
        if !NativeSharingService.sendViaAirDrop(item: item, appState: self) {
            NativeSharingService.presentSharePicker(for: item, appState: self)
        }
    }

    func presentNativeSharePicker(
        for item: ClipboardItem,
        anchorView: NSView? = nil,
        anchorRect: NSRect = .zero,
        preferredEdge: NSRectEdge = .maxY
    ) {
        Haptics.tap(enabled: preferences.playHapticFeedback)
        NativeSharingService.presentSharePicker(
            for: item,
            appState: self,
            anchorView: anchorView,
            anchorRect: anchorRect,
            preferredEdge: preferredEdge
        )
    }
}
