import Foundation

/// High-level storage repository unifying SQLite persistence, content-addressed blob storage,
/// semantic classification, retention pruning, and undo restoration.
public final class ClipboardRepository {
    public let store: SQLiteStore
    public let blobs: BlobStorage
    public let baseDirectoryURL: URL

    /// Blob keys belonging to recently deleted items inside their active Undo window,
    /// shielded from intermediate GC passes triggered by newly copied items.
    private var protectedUndoBlobKeys: [UUID: Set<String>] = [:]

    public init(baseDirectoryURL: URL) throws {
        self.baseDirectoryURL = baseDirectoryURL
        try FileManager.default.createDirectory(at: baseDirectoryURL, withIntermediateDirectories: true)
        self.blobs = try BlobStorage(baseDirectoryURL: baseDirectoryURL)
        self.store = try SQLiteStore(databaseURL: baseDirectoryURL.appendingPathComponent("history.sqlite"))
    }

    public static func defaultBaseDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("HoldV", isDirectory: true)
    }

    @discardableResult
    public func saveCaptured(
        _ payload: CapturedPayload,
        sourceAppBundleID: String?,
        sourceAppName: String?,
        preferences: AppPreferences,
        now: Date = Date()
    ) throws -> ClipboardItem? {
        let candidate: ClipboardItem

        switch payload {
        case .text(let plainText, let rtfData, let htmlData):
            let trimmed = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty || rtfData != nil else { return nil }

            let hasRichData = rtfData != nil || htmlData != nil
            let kind = ContentClassifier.classifyText(plainText: plainText, hasRichData: hasRichData)
            let title = ContentClassifier.makeTitle(forText: plainText)

            var rtfKey: String?
            var htmlKey: String?
            var extraBytes: Int64 = 0

            if let rtfData, !rtfData.isEmpty {
                let stored = try blobs.saveData(rtfData, fileExtension: "rtf")
                rtfKey = stored.key
                extraBytes += stored.byteSize
            }
            if let htmlData, !htmlData.isEmpty {
                let stored = try blobs.saveData(htmlData, fileExtension: "html")
                htmlKey = stored.key
                extraBytes += stored.byteSize
            }

            // Deduplicate primarily by exact plainText + presence/content of rich data
            var hashInput = "text:\(plainText)"
            if let rtfKey { hashInput += "|rtf:\(rtfKey)" }
            let hash = BlobStorage.sha256Hex(hashInput)

            candidate = ClipboardItem(
                contentHash: hash,
                kind: kind,
                plainText: plainText,
                title: title,
                rtfBlobKey: rtfKey,
                htmlBlobKey: htmlKey,
                byteSize: Int64(plainText.utf8.count) + extraBytes,
                sourceAppBundleID: sourceAppBundleID,
                sourceAppName: sourceAppName,
                createdAt: now,
                updatedAt: now
            )

        case .image(let pngData, let width, let height):
            guard !pngData.isEmpty else { return nil }
            let stored = try blobs.saveImage(pngData, width: width, height: height)
            let hash = "img:\(BlobStorage.sha256Hex(pngData))"
            let dimLabel = stored.width > 0 && stored.height > 0
                ? "\(stored.width) × \(stored.height)"
                : "剪贴板图片"
            let title = "图片 \(dimLabel)"

            candidate = ClipboardItem(
                contentHash: hash,
                kind: .image,
                plainText: "\(title) \(sourceAppName ?? "")".trimmingCharacters(in: .whitespaces),
                title: title,
                imageBlobKey: stored.imageKey,
                thumbnailBlobKey: stored.thumbnailKey,
                imageWidth: stored.width > 0 ? stored.width : nil,
                imageHeight: stored.height > 0 ? stored.height : nil,
                byteSize: stored.byteSize,
                sourceAppBundleID: sourceAppBundleID,
                sourceAppName: sourceAppName,
                createdAt: now,
                updatedAt: now
            )

        case .files(let paths, let totalByteSize):
            let cleaned = paths.filter { !$0.isEmpty }
            guard !cleaned.isEmpty else { return nil }
            let joined = cleaned.joined(separator: "\n")
            let hash = "files:\(BlobStorage.sha256Hex(joined))"
            let title = ContentClassifier.makeTitle(forFiles: cleaned)

            candidate = ClipboardItem(
                contentHash: hash,
                kind: .file,
                plainText: joined,
                title: title,
                byteSize: totalByteSize,
                filePaths: cleaned,
                sourceAppBundleID: sourceAppBundleID,
                sourceAppName: sourceAppName,
                createdAt: now,
                updatedAt: now
            )
        }

        let saved = try store.upsert(candidate)
        try applyRetention(preferences: preferences, now: now)
        return saved
    }

    public func fetchAll() throws -> [ClipboardItem] {
        try store.fetchAll()
    }

    public func togglePin(id: UUID) throws -> ClipboardItem? {
        try store.togglePin(id: id)
    }

    public func markUsed(id: UUID, moveToTop: Bool, now: Date = Date()) throws -> ClipboardItem? {
        try store.markUsed(id: id, at: now, moveToTop: moveToTop)
    }

    public func updateContentIndex(
        id: UUID,
        ocrText: String?,
        visualTags: String?,
        qrPayload: String? = nil,
        indexedAt: Date = Date(),
        indexVersion: Int = ClipboardItem.currentContentIndexVersion
    ) throws {
        try store.updateContentIndex(
            id: id,
            ocrText: ocrText,
            visualTags: visualTags,
            qrPayload: qrPayload,
            indexedAt: indexedAt,
            indexVersion: indexVersion
        )
    }

    public func updateAlias(id: UUID, alias: String?) throws -> ClipboardItem? {
        try store.updateAlias(id: id, alias: alias)
    }

    public func clearAllContentIndexes() throws {
        try store.clearAllContentIndexes()
    }

    /// Deletes the item from SQLite while shielding its blob files from intermediate GC
    /// until `restore(_:)` or `releaseProtectedUndoBlobs(for:)` is called,
    /// so instant Undo brings back images and rich text losslessly even if new items are copied meanwhile.
    public func delete(id: UUID) throws -> ClipboardItem? {
        guard let deleted = try store.delete(id: id) else { return nil }
        let keys = Set(deleted.allBlobKeys)
        if !keys.isEmpty {
            protectedUndoBlobKeys[deleted.id] = keys
        }
        return deleted
    }

    public func restore(_ item: ClipboardItem) throws {
        try store.restore(item)
        protectedUndoBlobKeys.removeValue(forKey: item.id)
    }

    /// Releases GC protection for a deleted item's blobs once its Undo window expires or is superseded.
    public func releaseProtectedUndoBlobs(for id: UUID? = nil) {
        if let id {
            protectedUndoBlobKeys.removeValue(forKey: id)
        } else {
            protectedUndoBlobKeys.removeAll()
        }
    }

    public func clearUnpinned() throws {
        protectedUndoBlobKeys.removeAll()
        try store.clearUnpinned()
        try collectGarbage()
    }

    public func applyRetention(preferences: AppPreferences, now: Date = Date()) throws {
        let cutoff: Date? = if preferences.retentionDays > 0 {
            now.addingTimeInterval(-Double(preferences.retentionDays) * 86_400)
        } else {
            nil
        }
        try store.prune(maxUnpinnedCount: preferences.maxHistoryCount, olderThan: cutoff)
        try collectGarbage()
    }

    public func collectGarbage() throws {
        var keepKeys = try store.activeBlobKeys()
        for keys in protectedUndoBlobKeys.values {
            keepKeys.formUnion(keys)
        }
        blobs.collectGarbage(keeping: keepKeys)
    }

    public func stats() throws -> StorageStats {
        try store.stats(blobBytes: blobs.totalByteSize())
    }
}
