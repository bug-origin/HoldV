import Foundation

/// Execution plan for single or repeat paste/copy actions, ensuring user feedback always matches
/// what was actually written or pasted for the item's format and current permissions.
public struct RepeatPastePlan: Equatable, Sendable {
    public static let maxRepeatCount: Int = 999

    public let requestedCount: Int
    /// Number of concatenated plain-text copies to write onto NSPasteboard (`> 1` only when
    /// not auto-pasting via synthetic Cmd+V and the format supports plain-text repetition).
    public let pasteboardTextCopies: Int
    /// Number of synthetic `Cmd+V` keystrokes to dispatch (`0` when copy-only or untrusted).
    public let syntheticPasteCount: Int
    /// Actual effective copy/paste count delivered to the user.
    public let deliveredCopies: Int
    /// True if user asked for `> 1` copies but the format cannot represent multiple copies on
    /// the pasteboard without synthetic auto-paste, so it cleanly fell back to 1 copy.
    public let downgradedFromRepeat: Bool

    /// Adaptive keystroke pacing so small batches stay conservative while large batches (e.g. 100×) finish briskly.
    public static func intervalNanoseconds(for repeatCount: Int) -> UInt64 {
        switch repeatCount {
        case ...15: 42_000_000
        case 16...50: 28_000_000
        default: 20_000_000
        }
    }

    public static func supportsRepeat(
        kind: ContentKind,
        autoPasteEnabled: Bool,
        accessibilityTrusted: Bool,
        asPlainText: Bool = false,
        copyOnly: Bool = false
    ) -> Bool {
        if !copyOnly && autoPasteEnabled && accessibilityTrusted {
            return true
        }
        return canConcatenateAsPlainText(kind: kind, asPlainText: asPlainText)
    }

    public static func canConcatenateAsPlainText(kind: ContentKind, asPlainText: Bool) -> Bool {
        if asPlainText { return true }
        switch kind {
        case .text, .code, .link, .color:
            return true
        case .image, .file, .richText:
            return false
        }
    }

    public static func resolve(
        requestedCount: Int,
        kind: ContentKind,
        copyOnly: Bool,
        asPlainText: Bool,
        autoPasteEnabled: Bool,
        accessibilityTrusted: Bool
    ) -> RepeatPastePlan {
        let clamped = min(max(requestedCount, 1), Self.maxRepeatCount)
        let willSynthesizePaste = !copyOnly && autoPasteEnabled && accessibilityTrusted

        if willSynthesizePaste {
            return RepeatPastePlan(
                requestedCount: clamped,
                pasteboardTextCopies: 1,
                syntheticPasteCount: clamped,
                deliveredCopies: clamped,
                downgradedFromRepeat: false
            )
        }

        if clamped > 1 && canConcatenateAsPlainText(kind: kind, asPlainText: asPlainText) {
            return RepeatPastePlan(
                requestedCount: clamped,
                pasteboardTextCopies: clamped,
                syntheticPasteCount: 0,
                deliveredCopies: clamped,
                downgradedFromRepeat: false
            )
        }

        return RepeatPastePlan(
            requestedCount: clamped,
            pasteboardTextCopies: 1,
            syntheticPasteCount: 0,
            deliveredCopies: 1,
            downgradedFromRepeat: clamped > 1
        )
    }
}

/// Snapshot guard checked before every synthetic `Cmd+V` keystroke in a repeat-paste sequence.
/// Immediately halts remaining pastes if the user switches foreground apps or copies new content.
public struct RepeatPasteGuard: Equatable, Sendable {
    public let expectedAppPID: pid_t?
    public let expectedChangeCount: Int

    public init(expectedAppPID: pid_t?, expectedChangeCount: Int) {
        self.expectedAppPID = expectedAppPID
        self.expectedChangeCount = expectedChangeCount
    }

    public func shouldContinue(currentAppPID: pid_t?, currentChangeCount: Int) -> Bool {
        guard currentChangeCount == expectedChangeCount else { return false }
        guard let expectedAppPID else { return false }
        return currentAppPID == expectedAppPID
    }
}

/// Generation-guarded async repeat-paste scheduler that guarantees a cancelled predecessor task
/// can NEVER clear a newer active task's handle, and verifies `RepeatPasteGuard` before every step.
@MainActor
public final class RepeatPasteScheduler {
    private var activeTask: Task<Void, Never>?
    private var generation: UInt64 = 0

    public var hasActiveTask: Bool {
        activeTask != nil
    }

    public init() {}

    public func cancel() {
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
    }

    public func schedule(
        delayNanoseconds: UInt64,
        intervalNanoseconds: UInt64,
        repeatCount: Int,
        guardSnapshot: RepeatPasteGuard,
        currentState: @escaping @MainActor () -> (pid: pid_t?, changeCount: Int),
        onStep: @escaping @MainActor () -> Void,
        onAborted: (@MainActor (_ stepIndex: Int, _ total: Int) -> Void)? = nil
    ) {
        cancel()

        let token = generation
        let clamped = min(max(repeatCount, 1), RepeatPastePlan.maxRepeatCount)

        activeTask = Task { [weak self] in
            defer {
                if let self, self.generation == token {
                    self.activeTask = nil
                }
            }
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            for idx in 0..<clamped {
                guard !Task.isCancelled, let self, self.generation == token else { return }
                let state = currentState()
                guard guardSnapshot.shouldContinue(
                    currentAppPID: state.pid,
                    currentChangeCount: state.changeCount
                ) else {
                    onAborted?(idx, clamped)
                    return
                }
                onStep()
                if idx + 1 < clamped && intervalNanoseconds > 0 {
                    try? await Task.sleep(nanoseconds: intervalNanoseconds)
                }
            }
        }
    }
}

/// Adaptive top-3 repeat-count recommender that starts with `[5, 10, 100]` and gradually
/// evolves toward the user's most frequently & recently entered values using exponential decay.
/// Always yields exactly 3 distinct values `>= 2`, sorted ascending for effortless visual scanning.
public struct RepeatCountRecommender: Codable, Equatable, Sendable {
    public static let defaultPresets: [Int] = [5, 10, 100]
    public static let recommendationCount: Int = 3
    public static let decayFactor: Double = 0.94
    private static let maxTrackedEntries: Int = 32

    private var weights: [Int: Double]

    public init() {
        // Gentle baseline prior (~1.5) so a single one-off entry doesn't immediately wipe out defaults,
        // while repeating a value 2+ times naturally promotes it into the top 3.
        self.weights = [
            5: 1.52,
            10: 1.51,
            100: 1.50
        ]
    }

    /// Records a committed repeat count (`2...maxRepeatCount`), smoothly decaying older entries
    /// so long-term habit changes naturally surface without old defaults resurfacing.
    public mutating func record(_ count: Int) {
        guard count >= 2 else { return }
        let clamped = min(count, RepeatPastePlan.maxRepeatCount)

        for key in Array(weights.keys) {
            if let old = weights[key] {
                weights[key] = old * Self.decayFactor
            }
        }
        weights[clamped, default: 0] += 1.0

        if weights.count > Self.maxTrackedEntries {
            let kept = weights
                .sorted { lhs, rhs in
                    if lhs.value != rhs.value { return lhs.value > rhs.value }
                    return lhs.key < rhs.key
                }
                .prefix(Self.maxTrackedEntries)
            weights = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
    }

    /// Always returns exactly 3 distinct recommended repeat counts sorted ascending.
    public var recommendedCounts: [Int] {
        let ranked = weights
            .filter { $0.key >= 2 && $0.key <= RepeatPastePlan.maxRepeatCount && $0.value > 0 }
            .sorted { lhs, rhs in
                if abs(lhs.value - rhs.value) > 1e-9 {
                    return lhs.value > rhs.value
                }
                return lhs.key < rhs.key
            }
            .map(\.key)

        var selected: [Int] = []
        selected.reserveCapacity(Self.recommendationCount)
        for value in ranked where !selected.contains(value) {
            selected.append(value)
            if selected.count == Self.recommendationCount {
                break
            }
        }
        for fallback in Self.defaultPresets where !selected.contains(fallback) && selected.count < Self.recommendationCount {
            selected.append(fallback)
        }
        return selected.sorted()
    }
}

/// Session-scoped retry cooldown tracker for background content indexing so temporarily unavailable files
/// (e.g. an unmounted external drive) or transient Vision errors neither spin in a tight loop nor get
/// permanently stamped as completed in SQLite.
public struct ContentIndexRetryTracker: Sendable {
    public let cooldownInterval: TimeInterval
    private var lastFailureAt: [UUID: Date] = [:]

    public init(cooldownInterval: TimeInterval = 600) {
        self.cooldownInterval = cooldownInterval
    }

    public func canAttempt(_ itemID: UUID, now: Date = Date()) -> Bool {
        guard let failedAt = lastFailureAt[itemID] else { return true }
        return now.timeIntervalSince(failedAt) >= cooldownInterval
    }

    public mutating func recordFailure(for itemID: UUID, now: Date = Date()) {
        lastFailureAt[itemID] = now
    }

    public mutating func recordSuccess(for itemID: UUID) {
        lastFailureAt.removeValue(forKey: itemID)
    }

    public mutating func resetAll() {
        lastFailureAt.removeAll()
    }
}

/// Collision-safe file export helper using atomic non-overwriting file creation (`O_CREAT | O_EXCL`).
public enum UniqueFileSaver {
    /// Writes `data` into `directory` as `<prefix>-yyyyMMdd-HHmmss.<ext>` (or `-2`, `-3`, ... on same-second collision)
    /// without ever overwriting an existing file.
    public static func saveData(
        _ data: Data,
        toDirectory directory: URL,
        prefix: String = "HoldV",
        fileExtension: String = "png",
        now: Date = Date()
    ) throws -> URL {
        let ext = sanitizedExtension(fileExtension)
        let baseName = "\(prefix)-\(timestampString(for: now))"

        for attempt in 1...999 {
            let candidate = candidateURL(in: directory, baseName: baseName, attempt: attempt, ext: ext)
            do {
                try data.write(to: candidate, options: .withoutOverwriting)
                return candidate
            } catch let error as NSError where isFileExistsError(error) {
                continue
            }
        }

        let fallback = directory.appendingPathComponent("\(baseName)-\(UUID().uuidString.prefix(8)).\(ext)")
        try data.write(to: fallback, options: .withoutOverwriting)
        return fallback
    }

    /// Copies `sourceURL` into `directory` as `<prefix>-yyyyMMdd-HHmmss.<ext>` (or `-2`, `-3`, ... on collision)
    /// without ever overwriting an existing destination file.
    public static func copyFile(
        at sourceURL: URL,
        toDirectory directory: URL,
        prefix: String = "HoldV",
        now: Date = Date()
    ) throws -> URL {
        let rawExt = sourceURL.pathExtension.isEmpty ? "png" : sourceURL.pathExtension
        let ext = sanitizedExtension(rawExt)
        let baseName = "\(prefix)-\(timestampString(for: now))"

        for attempt in 1...999 {
            let candidate = candidateURL(in: directory, baseName: baseName, attempt: attempt, ext: ext)
            do {
                try FileManager.default.copyItem(at: sourceURL, to: candidate)
                return candidate
            } catch let error as NSError where isFileExistsError(error) {
                continue
            }
        }

        let fallback = directory.appendingPathComponent("\(baseName)-\(UUID().uuidString.prefix(8)).\(ext)")
        try FileManager.default.copyItem(at: sourceURL, to: fallback)
        return fallback
    }

    private static func candidateURL(in directory: URL, baseName: String, attempt: Int, ext: String) -> URL {
        let filename = attempt == 1 ? "\(baseName).\(ext)" : "\(baseName)-\(attempt).\(ext)"
        return directory.appendingPathComponent(filename)
    }

    private static func timestampString(for date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd-HHmmss"
        return df.string(from: date)
    }

    private static func sanitizedExtension(_ raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        return cleaned.isEmpty ? "png" : cleaned
    }

    private static func isFileExistsError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isFileExistsError(underlying)
        }
        return false
    }
}
