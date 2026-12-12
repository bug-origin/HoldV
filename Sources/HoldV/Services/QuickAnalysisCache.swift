import Foundation
import HoldVCore

/// Bounded in-memory memoization cache for fast per-item semantic detectors & filesystem stats.
/// Eliminates redundant regex scans, NLLanguageRecognizer allocations, LiveSmartChip parsing,
/// and repeated `FileManager.fileExists` syscalls during SwiftUI redraws & 120Hz scrolling.
final class QuickAnalysisCache {
    static let shared = QuickAnalysisCache()

    private struct ItemKey: Hashable {
        let id: UUID
        let hash: String
    }

    private struct LocalizedItemKey: Hashable {
        let id: UUID
        let hash: String
        let language: ResolvedLanguage
    }

    private struct FileInfoEntry {
        let exists: Bool
        let category: FilePreviewCategory?
        let timestamp: TimeInterval
    }

    /// Zero-cliff two-generation bounded cache: O(1) reads/writes, never drops hot working set to 0%.
    private struct TwoGenCache<Key: Hashable, Value> {
        private let halfCapacity: Int
        private var current: [Key: Value] = [:]
        private var previous: [Key: Value] = [:]

        init(maxEntries: Int) {
            self.halfCapacity = max(16, maxEntries / 2)
        }

        mutating func get(_ key: Key) -> Value? {
            if let v = current[key] {
                return v
            }
            if let v = previous[key] {
                // Promote hit into current generation
                current[key] = v
                return v
            }
            return nil
        }

        mutating func set(_ key: Key, value: Value) {
            if current.count >= halfCapacity {
                previous = current
                current.removeAll(keepingCapacity: true)
            }
            current[key] = value
        }

        mutating func removeAll(keepingCapacity: Bool = false) {
            current.removeAll(keepingCapacity: keepingCapacity)
            previous.removeAll(keepingCapacity: keepingCapacity)
        }
    }

    private var sensitiveCache = TwoGenCache<ItemKey, SensitiveContentDetector.Detection?>(maxEntries: 600)
    private var quickBadgeCache = TwoGenCache<LocalizedItemKey, String?>(maxEntries: 800)
    private var smartChipsCache = TwoGenCache<LocalizedItemKey, [LiveSmartChip]>(maxEntries: 300)
    private var translationPlanCache = TwoGenCache<LocalizedItemKey, OfflineTranslationPlan?>(maxEntries: 250)
    private var fileInfoCache = TwoGenCache<String, FileInfoEntry>(maxEntries: 400)

    private init() {}

    /// `<0.4ms` copy-time pre-warm for text/code/link items so the very first Quick Peek & list render
    /// hits warm in-memory results with zero regex/classifier jitter.
    func prewarmForCapture(_ item: ClipboardItem, maskSensitive: Bool) {
        switch item.kind {
        case .text, .code, .richText:
            if maskSensitive {
                _ = sensitiveDetection(for: item)
            }
            if item.kind == .text || item.kind == .code {
                _ = quickBadge(for: item)
            }
            if item.charCount <= 4096 {
                _ = smartChips(for: item)
            }
        case .file:
            if item.filePaths.count == 1, let first = item.filePaths.first {
                _ = fileInfo(forPath: first)
            }
        default:
            break
        }
    }

    func sensitiveDetection(for item: ClipboardItem) -> SensitiveContentDetector.Detection? {
        guard item.kind == .text || item.kind == .code || item.kind == .richText else { return nil }
        let key = ItemKey(id: item.id, hash: item.contentHash)
        if let cached = sensitiveCache.get(key) {
            return cached
        }
        let detected = SensitiveContentDetector.detect(in: item.plainText)
        sensitiveCache.set(key, value: detected)
        return detected
    }

    func quickBadge(for item: ClipboardItem) -> String? {
        guard item.kind == .code || item.kind == .text else { return nil }
        let key = LocalizedItemKey(id: item.id, hash: item.contentHash, language: L10n.resolved)
        if let cached = quickBadgeCache.get(key) {
            return cached
        }
        let badge = TextSemanticAnalyzer.quickBadgeAndTokens(forText: item.plainText, kind: item.kind).badge
        quickBadgeCache.set(key, value: badge)
        return badge
    }

    func smartChips(for item: ClipboardItem) -> [LiveSmartChip] {
        guard item.kind == .text || item.kind == .code || item.kind == .richText else { return [] }
        let suffix = item.hasExternalBody ? "|p" : "|f"
        let key = LocalizedItemKey(id: item.id, hash: item.contentHash + suffix, language: L10n.resolved)
        if let cached = smartChipsCache.get(key) {
            return cached
        }
        let chips = LiveSmartChipEngine.analyze(item.plainText)
        smartChipsCache.set(key, value: chips)
        return chips
    }

    func offlineTranslationPlan(for item: ClipboardItem, maskSensitive: Bool) -> OfflineTranslationPlan? {
        let sourceText: String
        let isOCR: Bool
        if item.kind == .image || item.kind == .file {
            let richDocText: String? = if item.kind == .file, let path = item.singleExistingFilePath {
                FilePreviewService.shared.cachedRichPreview(forPath: path)?.extractedDocumentText
            } else {
                nil
            }
            let resolved = (richDocText?.isEmpty == false ? richDocText : item.ocrText) ?? ""
            guard !resolved.isEmpty else { return nil }
            if maskSensitive && SensitiveContentDetector.detect(in: resolved) != nil {
                return nil
            }
            sourceText = resolved
            isOCR = true
        } else if item.kind == .text || item.kind == .richText || item.kind == .code {
            if maskSensitive && sensitiveDetection(for: item) != nil {
                return nil
            }
            sourceText = item.plainText
            isOCR = false
        } else {
            return nil
        }

        let suffix = item.hasExternalBody ? "|p" : "|f"
        let cacheHash = isOCR ? "\(item.contentHash)|ocr:\(sourceText.count)\(suffix)" : (item.contentHash + suffix)
        let key = LocalizedItemKey(id: item.id, hash: cacheHash, language: L10n.resolved)
        if let cached = translationPlanCache.get(key) {
            return cached
        }
        let plan = OfflineTranslationHelper.plan(for: sourceText, kind: item.kind, isOCR: isOCR)
        translationPlanCache.set(key, value: plan)
        return plan
    }

    func fileInfo(forPath path: String) -> (exists: Bool, category: FilePreviewCategory?) {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = fileInfoCache.get(path), (now - cached.timestamp) < 5.0 {
            return (cached.exists, cached.category)
        }
        let exists = FileManager.default.fileExists(atPath: path)
        let category: FilePreviewCategory? = exists ? FilePreviewCategory.classify(path: path) : nil
        fileInfoCache.set(path, value: FileInfoEntry(exists: exists, category: category, timestamp: now))
        return (exists, category)
    }

    func invalidateLanguageSensitiveCaches() {
        quickBadgeCache.removeAll(keepingCapacity: true)
        smartChipsCache.removeAll(keepingCapacity: true)
        translationPlanCache.removeAll(keepingCapacity: true)
    }

    func clearAll() {
        sensitiveCache.removeAll()
        quickBadgeCache.removeAll()
        smartChipsCache.removeAll()
        translationPlanCache.removeAll()
        fileInfoCache.removeAll()
    }
}
