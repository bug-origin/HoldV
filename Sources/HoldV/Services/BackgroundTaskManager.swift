import AppKit
import Foundation
import HoldVCore
import Observation

// MARK: - Thread-Safe Cancellable Subprocess / Operation Token

/// Thread-safe cooperative cancellation handle shared between `@MainActor` UI and off-actor workers.
/// Cancelling immediately terminates any attached `Process` (`SIGTERM`, followed by `SIGKILL` escalation
/// if the subprocess ignores `SIGTERM`) and fires any registered cleanup / cancellation hooks.
nonisolated final class CancellableOperationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var _isCancelled: Bool = false
    private weak var attachedProcess: Process?
    private var cancelHooks: [@Sendable () -> Void] = []

    var isCancelled: Bool {
        lock.withLock { _isCancelled }
    }

    /// Attaches a running subprocess so cancelling the token kills it immediately (zero zombie processes).
    func attach(process: Process) {
        let shouldTerminateNow: Bool = lock.withLock {
            if _isCancelled {
                return true
            }
            attachedProcess = process
            return false
        }
        if shouldTerminateNow {
            Self.terminateProcess(process)
        }
    }

    func detachProcess() {
        lock.withLock {
            attachedProcess = nil
        }
    }

    /// Registers an additional cancellation callback (e.g., `AVAssetExportSession.cancelExport()` or `SFSpeechRecognitionTask.cancel()`).
    func addCancelHook(_ hook: @escaping @Sendable () -> Void) {
        let shouldInvokeNow: Bool = lock.withLock {
            if _isCancelled {
                return true
            }
            cancelHooks.append(hook)
            return false
        }
        if shouldInvokeNow {
            hook()
        }
    }

    func cancel() {
        let (proc, hooks): (Process?, [@Sendable () -> Void]) = lock.withLock {
            guard !_isCancelled else { return (nil, []) }
            _isCancelled = true
            let p = attachedProcess
            attachedProcess = nil
            let h = cancelHooks
            cancelHooks.removeAll()
            return (p, h)
        }
        if let proc {
            Self.terminateProcess(proc)
        }
        for hook in hooks {
            hook()
        }
    }

    private static func terminateProcess(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        if pid > 0 {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.45) {
                if process.isRunning {
                    _ = Darwin.kill(pid, SIGKILL)
                }
            }
        }
    }
}

// MARK: - App-Wide Observable Background Task Manager

/// Owns all long-running large-file background operations (archive extraction/compression,
/// video/audio subtitle transcription, heavy image studio renders) independently of the floating panel lifecycle.
/// Closing Quick Peek or switching apps never kills or corrupts in-flight work.
@Observable
final class BackgroundTaskManager {
    private(set) var state = BackgroundTaskCoordinatorState()
    /// Remembers extracted destination folders by source archive path so reopening Quick Peek keeps "Reveal in Finder".
    private(set) var extractedDestinationBySourcePath: [String: URL] = [:]
    /// Monotonic revision bumped whenever any task changes so observers can react with zero overhead.
    private(set) var revision: Int = 0

    /// When `true` (user hovering inside expanded Notch task card), auto-dismiss timers wait cleanly so buttons never vanish under the pointer!
    @ObservationIgnored var isHoverPaused: Bool = false {
        didSet {
            if !isHoverPaused && oldValue {
                reschedulePendingAutoDismissals()
            }
        }
    }

    @ObservationIgnored var onTasksChanged: (() -> Void)?

    @ObservationIgnored private var runningSwiftTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var cancelTokens: [UUID: CancellableOperationToken] = [:]
    @ObservationIgnored private var copyHandlers: [UUID: () -> Void] = [:]
    @ObservationIgnored private var promotionTimers: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var autoDismissTimers: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastProgressEmit: [UUID: (date: Date, progress: Double?, status: String)] = [:]

    var tasks: [BackgroundTaskSnapshot] { state.tasks }
    var promotedTasks: [BackgroundTaskSnapshot] { state.promotedTasks }
    var primaryNotchTask: BackgroundTaskSnapshot? { state.primaryNotchTask }
    var hasPromotedTasks: Bool { state.hasPromotedTasks }
    var hasRunningTasks: Bool { state.hasRunningTasks }
    var activeRunningCount: Int { state.activeRunningCount }

    func activeTask(forDedupeKey key: String) -> BackgroundTaskSnapshot? {
        state.activeTask(forDedupeKey: key)
    }

    func latestTask(forDedupeKey key: String) -> BackgroundTaskSnapshot? {
        state.latestTask(forDedupeKey: key)
    }

    func extractedDestination(forSourcePath path: String) -> URL? {
        guard let url = extractedDestinationBySourcePath[path] else { return nil }
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        return nil
    }

    func recordExtractedDestination(_ destURL: URL, forSourcePath sourcePath: String) {
        if extractedDestinationBySourcePath.count > 64 {
            extractedDestinationBySourcePath.removeAll(keepingCapacity: true)
        }
        extractedDestinationBySourcePath[sourcePath] = destURL
        bumpRevision()
    }

    /// Begins a managed background task with deduplication, smart Notch promotion, and cancellation support.
    /// Returns `(taskID, token)` if newly created, or `nil` if an identical active task (`dedupeKey`) is already running
    /// (in which case the existing task is immediately promoted to the Dynamic Island).
    func beginTask(
        dedupeKey: String,
        kind: BackgroundTaskKind,
        title: String,
        sourcePath: String? = nil,
        fileSizeBytes: Int64? = nil,
        initialStatus: String,
        initialProgress: Double? = nil,
        canCancel: Bool = true
    ) -> (id: UUID, token: CancellableOperationToken)? {
        if let existing = state.activeTask(forDedupeKey: dedupeKey) {
            _ = state.promoteToNotch(id: existing.id)
            bumpRevision()
            return nil
        }

        let promoteNow = BackgroundTaskPolicy.shouldPromoteImmediately(
            kind: kind,
            fileSizeBytes: fileSizeBytes
        )
        let snapshot = BackgroundTaskSnapshot(
            dedupeKey: dedupeKey,
            kind: kind,
            title: title,
            sourcePath: sourcePath,
            fileSizeBytes: fileSizeBytes,
            phase: .running(progress: initialProgress, statusText: initialStatus),
            isPromotedToNotch: promoteNow,
            canCancel: canCancel
        )
        let token = CancellableOperationToken()
        cancelTokens[snapshot.id] = token
        state.register(snapshot)
        bumpRevision()

        if !promoteNow {
            let taskID = snapshot.id
            promotionTimers[taskID] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(BackgroundTaskPolicy.deferredNotchPromotionDelayMs))
                guard !Task.isCancelled, let self else { return }
                self.promotionTimers.removeValue(forKey: taskID)
                guard let current = self.state.task(id: taskID), current.phase.isRunning else { return }
                if self.state.promoteToNotch(id: taskID) {
                    self.bumpRevision()
                }
            }
        }

        return (snapshot.id, token)
    }

    func attachSwiftTask(_ task: Task<Void, Never>, to id: UUID) {
        runningSwiftTasks[id] = task
    }

    /// Throttled progress update (~15 Hz max unless status text changes or delta >= 1.5%) so SwiftUI stays 0-jank.
    func updateProgress(id: UUID, progress: Double?, statusText: String) {
        let now = Date()
        if let last = lastProgressEmit[id] {
            let dt = now.timeIntervalSince(last.date)
            let sameStatus = (last.status == statusText)
            let smallDelta: Bool = {
                switch (last.progress, progress) {
                case (let a?, let b?): return abs(b - a) < 0.015
                case (nil, nil): return true
                default: return false
                }
            }()
            if dt < 0.075 && sameStatus && smallDelta {
                return
            }
        }
        guard state.updateProgress(id: id, progress: progress, statusText: statusText, at: now) else {
            return
        }
        lastProgressEmit[id] = (now, progress, statusText)
        bumpRevision()
    }

    func complete(
        id: UUID,
        summary: String,
        revealPath: String? = nil,
        copyActionTitle: String? = nil,
        onCopyAction: (() -> Void)? = nil,
        promoteIfHidden: Bool = false
    ) {
        cleanupActiveResources(for: id)
        if let onCopyAction {
            copyHandlers[id] = onCopyAction
        }
        guard state.complete(
            id: id,
            summary: summary,
            revealPath: revealPath,
            copyActionTitle: copyActionTitle,
            promoteIfHidden: promoteIfHidden
        ) else {
            copyHandlers.removeValue(forKey: id)
            return
        }
        bumpRevision()

        if let snap = state.task(id: id) {
            if snap.isPromotedToNotch {
                scheduleAutoDismiss(for: id, phase: snap.phase)
            } else {
                // Fast unpromoted task: keep briefly for Quick Peek listeners, then tidy silently
                scheduleAutoDismiss(for: id, customDelaySeconds: 1.5)
            }
        }
    }

    func fail(
        id: UUID,
        reason: String,
        fallbackOpenPath: String? = nil,
        promoteIfHidden: Bool = true
    ) {
        cleanupActiveResources(for: id)
        guard state.fail(
            id: id,
            reason: reason,
            fallbackOpenPath: fallbackOpenPath,
            promoteIfHidden: promoteIfHidden
        ) else {
            return
        }
        bumpRevision()
        if let snap = state.task(id: id) {
            scheduleAutoDismiss(for: id, phase: snap.phase)
        }
    }

    func cancel(id: UUID) {
        let token = cancelTokens[id]
        let swiftTask = runningSwiftTasks[id]
        cleanupActiveResources(for: id)
        token?.cancel()
        swiftTask?.cancel()

        if state.markCancelled(id: id) {
            bumpRevision()
            scheduleAutoDismiss(for: id, phase: .cancelled)
        }
    }

    func cancelAllRunning() {
        let ids = state.runningTasks.map(\.id)
        for id in ids {
            cancel(id: id)
        }
    }

    /// Synchronous emergency teardown called on app termination so zero subprocesses or timers survive exit.
    func cancelAllAndCleanupImmediately() {
        for (_, timer) in promotionTimers { timer.cancel() }
        for (_, timer) in autoDismissTimers { timer.cancel() }
        promotionTimers.removeAll()
        autoDismissTimers.removeAll()

        let tokens = Array(cancelTokens.values)
        let swiftTasks = Array(runningSwiftTasks.values)
        cancelTokens.removeAll()
        runningSwiftTasks.removeAll()
        copyHandlers.removeAll()
        lastProgressEmit.removeAll()

        for token in tokens { token.cancel() }
        for task in swiftTasks { task.cancel() }
    }

    func dismiss(id: UUID) {
        autoDismissTimers.removeValue(forKey: id)?.cancel()
        copyHandlers.removeValue(forKey: id)
        if state.dismiss(id: id) {
            bumpRevision()
        }
    }

    func triggerReveal(id: UUID) {
        guard let snap = state.task(id: id), let path = snap.phase.revealPath else { return }
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        dismiss(id: id)
    }

    func triggerCopyAction(id: UUID) {
        guard let handler = copyHandlers[id] else { return }
        handler()
        dismiss(id: id)
    }

    func triggerFallbackOpen(id: UUID) {
        guard let snap = state.task(id: id), let path = snap.phase.fallbackOpenPath else { return }
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        }
        dismiss(id: id)
    }

    // MARK: - Private Lifecycle Helpers

    private func cleanupActiveResources(for id: UUID) {
        promotionTimers.removeValue(forKey: id)?.cancel()
        cancelTokens.removeValue(forKey: id)
        runningSwiftTasks.removeValue(forKey: id)
        lastProgressEmit.removeValue(forKey: id)
    }

    private func scheduleAutoDismiss(for id: UUID, phase: BackgroundTaskPhase) {
        let delay = BackgroundTaskPolicy.autoDismissSeconds(for: phase)
        guard delay.isFinite else { return }
        scheduleAutoDismiss(for: id, customDelaySeconds: delay)
    }

    private func scheduleAutoDismiss(for id: UUID, customDelaySeconds delay: TimeInterval) {
        autoDismissTimers.removeValue(forKey: id)?.cancel()
        autoDismissTimers[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int((delay * 1000.0).rounded())))
            guard !Task.isCancelled, let self else { return }
            self.autoDismissTimers.removeValue(forKey: id)
            if self.isHoverPaused,
               let snap = self.state.task(id: id),
               !snap.phase.isCancelled {
                return
            }
            self.dismiss(id: id)
        }
    }

    private func reschedulePendingAutoDismissals() {
        for task in state.tasks where task.phase.isTerminal && autoDismissTimers[task.id] == nil {
            scheduleAutoDismiss(for: task.id, customDelaySeconds: 1.8)
        }
    }

    private func bumpRevision() {
        revision &+= 1
        onTasksChanged?()
    }
}
