import Foundation

// MARK: - Live Activity Surface Routing (Dynamic Island = Enhancement, Floating HUD = Universal Fallback)

public enum LiveActivitySurfaceMode: Equatable, Sendable {
    case notchIsland
    case floatingHUD

    public static func resolve(isNotchIslandEnabled: Bool) -> LiveActivitySurfaceMode {
        isNotchIslandEnabled ? .notchIsland : .floatingHUD
    }
}

// MARK: - Unified Background Task Domain Models (Pure Sendable Core)

public enum BackgroundTaskKind: String, CaseIterable, Equatable, Hashable, Sendable {
    case archiveExtract
    case archiveCompress
    case imageProcess
    case fileOperation

    public var sfSymbolName: String {
        switch self {
        case .archiveExtract: "archivebox.fill"
        case .archiveCompress: "doc.zipper"
        case .imageProcess: "sparkles"
        case .fileOperation: "doc.fill"
        }
    }

    public var activeVerb: String {
        switch self {
        case .archiveExtract: L10n.pick(zh: "解压中", en: "Extracting")
        case .archiveCompress: L10n.pick(zh: "打包中", en: "Archiving")
        case .imageProcess: L10n.pick(zh: "处理中", en: "Processing")
        case .fileOperation: L10n.pick(zh: "处理中", en: "Working")
        }
    }

    public var completedVerb: String {
        switch self {
        case .archiveExtract: L10n.pick(zh: "已解压", en: "Extracted")
        case .archiveCompress: L10n.pick(zh: "已打包", en: "Archived")
        case .imageProcess: L10n.pick(zh: "已完成", en: "Done")
        case .fileOperation: L10n.pick(zh: "已完成", en: "Done")
        }
    }
}

public enum BackgroundTaskPhase: Equatable, Sendable {
    /// Task is actively executing; `progress` is `0...1` when measurable or `nil` for indeterminate streaming work.
    case running(progress: Double?, statusText: String)
    /// Task finished successfully, with optional Finder reveal path and optional copyable payload label.
    case completed(summary: String, revealPath: String?, copyActionTitle: String?)
    /// Task was explicitly cancelled by the user or app shutdown.
    case cancelled
    /// Task failed cleanly with a human-readable explanation and optional system-open fallback path.
    case failed(reason: String, fallbackOpenPath: String?)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    public var isCompleted: Bool {
        if case .completed = self { return true }
        return false
    }

    public var isCancelled: Bool {
        if case .cancelled = self { return true }
        return false
    }

    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    public var isTerminal: Bool {
        !isRunning
    }

    public var progressValue: Double? {
        switch self {
        case .running(let progress, _):
            return progress.map { min(max($0, 0.0), 1.0) }
        case .completed:
            return 1.0
        case .cancelled, .failed:
            return nil
        }
    }

    public var statusLine: String {
        switch self {
        case .running(_, let statusText):
            return statusText
        case .completed(let summary, _, _):
            return summary
        case .cancelled:
            return L10n.pick(zh: "已取消", en: "Cancelled")
        case .failed(let reason, _):
            return reason
        }
    }

    public var revealPath: String? {
        if case .completed(_, let path, _) = self { return path }
        return nil
    }

    public var copyActionTitle: String? {
        if case .completed(_, _, let title) = self { return title }
        return nil
    }

    public var fallbackOpenPath: String? {
        if case .failed(_, let path) = self { return path }
        return nil
    }
}

public struct BackgroundTaskSnapshot: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let dedupeKey: String
    public let kind: BackgroundTaskKind
    public let title: String
    public let sourcePath: String?
    public let fileSizeBytes: Int64?
    public let startedAt: Date
    public var updatedAt: Date
    public var phase: BackgroundTaskPhase
    /// Whether this task has crossed the size or duration threshold to surface inside the Dynamic Island.
    public var isPromotedToNotch: Bool
    public let canCancel: Bool

    public init(
        id: UUID = UUID(),
        dedupeKey: String,
        kind: BackgroundTaskKind,
        title: String,
        sourcePath: String? = nil,
        fileSizeBytes: Int64? = nil,
        startedAt: Date = Date(),
        updatedAt: Date? = nil,
        phase: BackgroundTaskPhase,
        isPromotedToNotch: Bool,
        canCancel: Bool = true
    ) {
        self.id = id
        self.dedupeKey = dedupeKey
        self.kind = kind
        self.title = title
        self.sourcePath = sourcePath
        self.fileSizeBytes = fileSizeBytes
        self.startedAt = startedAt
        self.updatedAt = updatedAt ?? startedAt
        self.phase = phase
        self.isPromotedToNotch = isPromotedToNotch
        self.canCancel = canCancel
    }

    public var formattedPercentage: String? {
        guard case .running(let progress, _) = phase, let progress else { return nil }
        let clamped = Int((min(max(progress, 0.0), 1.0) * 100.0).rounded())
        return "\(clamped)%"
    }
}

// MARK: - Large-File Boundary Guards & Adaptive Policies

public enum BackgroundTaskPolicy {
    /// Files at or above 5 MB promote to the Dynamic Island immediately so the user sees instant progress feedback.
    public static let immediateNotchPromotionBytes: Int64 = 5 * 1024 * 1024
    /// Images at or above 8 MB promote to the Dynamic Island immediately during Vision processing.
    public static let immediateImageNotchPromotionBytes: Int64 = 8 * 1024 * 1024
    /// Smaller fast tasks promote only if still running past 320 ms (zero notch flicker for sub-200 ms operations).
    public static let deferredNotchPromotionDelayMs: Int = 320
    /// If an async transform finishes faster than this window and the user hasn't switched away, direct auto-paste is safe.
    public static let safeAutoPasteMaxElapsedSeconds: TimeInterval = 1.35

    /// Maximum single-edge pixel cap when rasterizing raw clipboard bitmaps so giant 16K+ canvases cannot OOM HoldV.
    public static let maxClipboardRasterPixelDimension: Int = 6144
    /// Maximum `.rtfd` package size loaded into `NSAttributedString` for Quick Peek.
    public static let maxRTFDPreviewBytes: Int64 = 15 * 1024 * 1024
    /// Maximum `.rtf` / `.doc` file size loaded into `NSAttributedString` for Quick Peek.
    public static let maxRichDocumentPreviewBytes: Int64 = 8 * 1024 * 1024

    /// Safety reserve kept free on the target volume before writing extracted/compressed outputs (64 MB).
    public static let diskSpaceSafetyReserveBytes: Int64 = 64 * 1024 * 1024
    /// Suspicious decompression bomb threshold: > 64 GB total AND > 500× compressed ratio.
    public static let suspiciousArchiveBombBytes: UInt64 = 64 * 1024 * 1024 * 1024
    public static let suspiciousArchiveBombRatio: UInt64 = 500
    /// Hard wall-clock safety ceiling for any single extraction subprocess (30 minutes).
    public static let hardMaxExtractionSeconds: TimeInterval = 1800.0

    public static func shouldPromoteImmediately(kind: BackgroundTaskKind, fileSizeBytes: Int64?) -> Bool {
        let size = fileSizeBytes ?? 0
        switch kind {
        case .archiveExtract, .archiveCompress:
            return size >= immediateNotchPromotionBytes
        case .imageProcess, .fileOperation:
            return size >= immediateImageNotchPromotionBytes
        }
    }

    /// Maximum file size eligible for synchronous live listing in Quick Peek without stalling on full-stream decompression.
    /// Returns `nil` for O(1) tail-seek formats (ZIP Central Directory, single `.gz` trailer).
    public static func maxLiveListingBytes(for format: ArchiveFormatKind) -> Int64? {
        switch format {
        case .zipLike, .singleCompressed:
            return nil
        case .tarBundle:
            return 120 * 1024 * 1024 // 120 MB streaming tar.gz / tar.xz / tar.bz2
        case .sevenZip, .rar:
            return 250 * 1024 * 1024 // 250 MB solid archives
        case .appleArchive:
            return 150 * 1024 * 1024
        case .diskImage:
            return 0
        }
    }

    public static func isTooLargeForLiveListing(format: ArchiveFormatKind, fileSizeBytes: Int64) -> Bool {
        guard fileSizeBytes > 0, let cap = maxLiveListingBytes(for: format) else { return false }
        return cap > 0 && fileSizeBytes > cap
    }

    /// Whether to skip the blocking `bsdtar -tvf` pre-scan before extraction and rely on quarantined staging + post-extract symlink/containment audit.
    public static func shouldSkipPreflightListing(format: ArchiveFormatKind, fileSizeBytes: Int64) -> Bool {
        switch format {
        case .tarBundle:
            return fileSizeBytes > 80 * 1024 * 1024
        case .sevenZip, .rar:
            return fileSizeBytes > 150 * 1024 * 1024
        case .zipLike:
            return fileSizeBytes > 512 * 1024 * 1024
        case .singleCompressed, .appleArchive, .diskImage:
            return true
        }
    }

    /// Stall timeout (seconds with zero staging growth) scaled for large solid/LZMA blocks so multi-GB archives never time out prematurely.
    public static func stallTimeoutSeconds(for fileSizeBytes: Int64) -> TimeInterval {
        if fileSizeBytes >= 500 * 1024 * 1024 {
            return 120.0
        }
        if fileSizeBytes >= 100 * 1024 * 1024 {
            return 90.0
        }
        return 45.0
    }

    /// Detects pathological decompression bombs from archive headers before writing to disk.
    public static func isSuspiciousDecompressionBomb(archiveSizeBytes: Int64, uncompressedBytes: UInt64) -> Bool {
        guard archiveSizeBytes > 0, uncompressedBytes >= suspiciousArchiveBombBytes else { return false }
        let ratio = uncompressedBytes / UInt64(max(1, archiveSizeBytes))
        return ratio >= suspiciousArchiveBombRatio
    }

    /// Conservative estimate of disk bytes required to unpack an archive safely.
    public static func estimatedRequiredExtractionBytes(archiveSizeBytes: Int64, knownUncompressedBytes: UInt64) -> Int64 {
        if knownUncompressedBytes > 0 {
            let clamped = min(knownUncompressedBytes, UInt64(Int64.max / 2))
            return max(Int64(clamped), max(0, archiveSizeBytes))
        }
        let safeSize = max(0, archiveSizeBytes)
        // Assume ~1.8× expansion when uncompressed size is unknown (clamped safely against Int64 overflow)
        if safeSize > Int64.max / 3 {
            return safeSize
        }
        return max(1_048_576, Int64(Double(safeSize) * 1.8))
    }

    /// Checks whether `availableBytes` can hold `requiredBytes` plus the safety reserve cushion.
    public static func hasSufficientDiskSpace(availableBytes: Int64?, requiredBytes: Int64) -> Bool {
        guard let availableBytes, availableBytes >= 0 else { return true }
        let needed = requiredBytes > (Int64.max - diskSpaceSafetyReserveBytes)
            ? Int64.max
            : (requiredBytes + diskSpaceSafetyReserveBytes)
        return availableBytes >= needed
    }

    /// Auto-dismiss dwell time (seconds) for terminal tasks once shown in the Dynamic Island.
    public static func autoDismissSeconds(for phase: BackgroundTaskPhase) -> TimeInterval {
        switch phase {
        case .running:
            return .infinity
        case .completed(_, let revealPath, let copyTitle):
            return (revealPath != nil || copyTitle != nil) ? 5.2 : 3.0
        case .failed:
            return 5.0
        case .cancelled:
            return 1.15
        }
    }
}

// MARK: - Pure Testable Background Task Coordinator State Machine

public struct BackgroundTaskCoordinatorState: Equatable, Sendable {
    public private(set) var tasks: [BackgroundTaskSnapshot] = []
    public let maxRetainedTerminalTasks: Int

    public init(maxRetainedTerminalTasks: Int = 3) {
        self.maxRetainedTerminalTasks = max(1, maxRetainedTerminalTasks)
    }

    public var runningTasks: [BackgroundTaskSnapshot] {
        tasks.filter { $0.phase.isRunning }
    }

    public var promotedTasks: [BackgroundTaskSnapshot] {
        tasks.filter { $0.isPromotedToNotch }
    }

    public var hasPromotedTasks: Bool {
        tasks.contains { $0.isPromotedToNotch }
    }

    public var hasRunningTasks: Bool {
        tasks.contains { $0.phase.isRunning }
    }

    public var activeRunningCount: Int {
        tasks.reduce(0) { $0 + ($1.phase.isRunning ? 1 : 0) }
    }

    /// Lead task featured in the compact Dynamic Island wing:
    /// prefers actively running tasks (newest first), then completed/failed tasks awaiting feedback.
    public var primaryNotchTask: BackgroundTaskSnapshot? {
        if let running = tasks.first(where: { $0.isPromotedToNotch && $0.phase.isRunning }) {
            return running
        }
        return tasks.first(where: { $0.isPromotedToNotch })
    }

    public func activeTask(forDedupeKey key: String) -> BackgroundTaskSnapshot? {
        tasks.first(where: { $0.dedupeKey == key && $0.phase.isRunning })
    }

    public func latestTask(forDedupeKey key: String) -> BackgroundTaskSnapshot? {
        tasks.first(where: { $0.dedupeKey == key })
    }

    public func task(id: UUID) -> BackgroundTaskSnapshot? {
        tasks.first(where: { $0.id == id })
    }

    @discardableResult
    public mutating func register(_ snapshot: BackgroundTaskSnapshot) -> BackgroundTaskSnapshot {
        // Remove any older finished snapshot sharing the exact same dedupe key so re-running stays tidy.
        tasks.removeAll { $0.dedupeKey == snapshot.dedupeKey && $0.phase.isTerminal }
        tasks.insert(snapshot, at: 0)
        resortTasks()
        trimTerminalOverflow()
        return snapshot
    }

    @discardableResult
    public mutating func updateProgress(
        id: UUID,
        progress: Double?,
        statusText: String,
        at now: Date = Date()
    ) -> Bool {
        guard let idx = tasks.firstIndex(where: { $0.id == id }), tasks[idx].phase.isRunning else {
            return false
        }
        let clamped = progress.map { min(max($0, 0.0), 1.0) }
        tasks[idx].phase = .running(progress: clamped, statusText: statusText)
        tasks[idx].updatedAt = now
        return true
    }

    @discardableResult
    public mutating func promoteToNotch(id: UUID, at now: Date = Date()) -> Bool {
        guard let idx = tasks.firstIndex(where: { $0.id == id }), !tasks[idx].isPromotedToNotch else {
            return false
        }
        tasks[idx].isPromotedToNotch = true
        tasks[idx].updatedAt = now
        return true
    }

    @discardableResult
    public mutating func complete(
        id: UUID,
        summary: String,
        revealPath: String? = nil,
        copyActionTitle: String? = nil,
        promoteIfHidden: Bool = false,
        at now: Date = Date()
    ) -> Bool {
        guard let idx = tasks.firstIndex(where: { $0.id == id }), tasks[idx].phase.isRunning else {
            return false
        }
        tasks[idx].phase = .completed(
            summary: summary,
            revealPath: revealPath,
            copyActionTitle: copyActionTitle
        )
        if promoteIfHidden {
            tasks[idx].isPromotedToNotch = true
        }
        tasks[idx].updatedAt = now
        resortTasks()
        trimTerminalOverflow()
        return true
    }

    @discardableResult
    public mutating func fail(
        id: UUID,
        reason: String,
        fallbackOpenPath: String? = nil,
        promoteIfHidden: Bool = true,
        at now: Date = Date()
    ) -> Bool {
        guard let idx = tasks.firstIndex(where: { $0.id == id }), tasks[idx].phase.isRunning else {
            return false
        }
        tasks[idx].phase = .failed(reason: reason, fallbackOpenPath: fallbackOpenPath)
        if promoteIfHidden {
            tasks[idx].isPromotedToNotch = true
        }
        tasks[idx].updatedAt = now
        resortTasks()
        trimTerminalOverflow()
        return true
    }

    @discardableResult
    public mutating func markCancelled(id: UUID, at now: Date = Date()) -> Bool {
        guard let idx = tasks.firstIndex(where: { $0.id == id }), tasks[idx].phase.isRunning else {
            return false
        }
        tasks[idx].phase = .cancelled
        tasks[idx].updatedAt = now
        resortTasks()
        trimTerminalOverflow()
        return true
    }

    @discardableResult
    public mutating func dismiss(id: UUID) -> Bool {
        let before = tasks.count
        tasks.removeAll { $0.id == id }
        return tasks.count != before
    }

    private mutating func resortTasks() {
        tasks.sort { lhs, rhs in
            if lhs.phase.isRunning != rhs.phase.isRunning {
                return lhs.phase.isRunning
            }
            return lhs.startedAt > rhs.startedAt
        }
    }

    private mutating func trimTerminalOverflow() {
        var terminalSeen = 0
        tasks.removeAll { item in
            guard item.phase.isTerminal else { return false }
            terminalSeen += 1
            return terminalSeen > maxRetainedTerminalTasks
        }
    }
}
