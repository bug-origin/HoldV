import Foundation
import SQLite3

public enum SQLiteStoreError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case executeFailed(String)
    case prepareFailed(String)
    case stepFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): "无法打开数据库：\(msg)"
        case .executeFailed(let msg): "执行 SQL 失败：\(msg)"
        case .prepareFailed(let msg): "编译 SQL 语句失败：\(msg)"
        case .stepFailed(let msg): "写入或读取数据失败：\(msg)"
        }
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Zero-dependency, WAL-enabled SQLite persistence engine for clipboard history.
public final class SQLiteStore {
    public let databaseURL: URL
    private var db: OpaquePointer?

    public init(databaseURL: URL) throws {
        self.databaseURL = databaseURL
        let parentDir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard result == SQLITE_OK, let openedDB = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            if let handle { sqlite3_close(handle) }
            throw SQLiteStoreError.openFailed(message)
        }
        self.db = openedDB

        try execute("PRAGMA journal_mode = WAL;")
        try execute("PRAGMA synchronous = NORMAL;")
        try execute("PRAGMA foreign_keys = ON;")
        try execute("PRAGMA busy_timeout = 3000;")
        try migrate()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private func migrate() throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS clipboard_items (
            id TEXT PRIMARY KEY NOT NULL,
            content_hash TEXT NOT NULL UNIQUE,
            kind TEXT NOT NULL,
            plain_text TEXT NOT NULL,
            title TEXT NOT NULL,
            image_blob_key TEXT,
            thumbnail_blob_key TEXT,
            rtf_blob_key TEXT,
            html_blob_key TEXT,
            image_width INTEGER,
            image_height INTEGER,
            byte_size INTEGER NOT NULL DEFAULT 0,
            file_paths_json TEXT NOT NULL DEFAULT '[]',
            source_app_bundle_id TEXT,
            source_app_name TEXT,
            is_pinned INTEGER NOT NULL DEFAULT 0,
            use_count INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            last_used_at REAL
        );
        """)

        try execute("""
        CREATE INDEX IF NOT EXISTS idx_items_pin_updated
        ON clipboard_items(is_pinned DESC, updated_at DESC);
        """)

        try execute("""
        CREATE INDEX IF NOT EXISTS idx_items_kind_updated
        ON clipboard_items(kind, updated_at DESC);
        """)
    }

    // MARK: - CRUD Operations

    /// Inserts a new item, or deduplicates by `contentHash` (bumping `updatedAt` and refreshing
    /// latest source app / blobs while preserving `id`, `isPinned`, `useCount`, and `createdAt`).
    public func upsert(_ item: ClipboardItem) throws -> ClipboardItem {
        if let existing = try fetchByContentHash(item.contentHash) {
            let updated = ClipboardItem(
                id: existing.id,
                contentHash: existing.contentHash,
                kind: item.kind,
                plainText: item.plainText,
                title: item.title,
                imageBlobKey: item.imageBlobKey ?? existing.imageBlobKey,
                thumbnailBlobKey: item.thumbnailBlobKey ?? existing.thumbnailBlobKey,
                rtfBlobKey: item.rtfBlobKey ?? existing.rtfBlobKey,
                htmlBlobKey: item.htmlBlobKey ?? existing.htmlBlobKey,
                imageWidth: item.imageWidth ?? existing.imageWidth,
                imageHeight: item.imageHeight ?? existing.imageHeight,
                byteSize: item.byteSize,
                filePaths: item.filePaths.isEmpty ? existing.filePaths : item.filePaths,
                sourceAppBundleID: item.sourceAppBundleID ?? existing.sourceAppBundleID,
                sourceAppName: item.sourceAppName ?? existing.sourceAppName,
                isPinned: existing.isPinned,
                useCount: existing.useCount,
                createdAt: existing.createdAt,
                updatedAt: item.updatedAt,
                lastUsedAt: existing.lastUsedAt
            )
            try updateRow(updated)
            return updated
        } else {
            try insertRow(item)
            return item
        }
    }

    /// Re-inserts an exact snapshot (used for Undo after delete).
    public func restore(_ item: ClipboardItem) throws {
        try insertOrReplaceRow(item)
    }

    public func fetchAll(limit: Int? = nil) throws -> [ClipboardItem] {
        let sql: String
        if let limit {
            sql = """
            SELECT * FROM clipboard_items
            ORDER BY is_pinned DESC, updated_at DESC
            LIMIT \(limit);
            """
        } else {
            sql = """
            SELECT * FROM clipboard_items
            ORDER BY is_pinned DESC, updated_at DESC;
            """
        }

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var items: [ClipboardItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = decodeItem(from: stmt) {
                items.append(item)
            }
        }
        return items
    }

    public func fetchByID(_ id: UUID) throws -> ClipboardItem? {
        let stmt = try prepare("SELECT * FROM clipboard_items WHERE id = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id.uuidString)

        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeItem(from: stmt)
    }

    public func fetchByContentHash(_ hash: String) throws -> ClipboardItem? {
        let stmt = try prepare("SELECT * FROM clipboard_items WHERE content_hash = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: hash)

        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeItem(from: stmt)
    }

    public func togglePin(id: UUID) throws -> ClipboardItem? {
        guard var item = try fetchByID(id) else { return nil }
        item.isPinned.toggle()
        let stmt = try prepare("UPDATE clipboard_items SET is_pinned = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, item.isPinned ? 1 : 0)
        bindText(stmt, index: 2, value: id.uuidString)
        try stepDone(stmt)
        return item
    }

    public func markUsed(id: UUID, at date: Date = Date(), moveToTop: Bool) throws -> ClipboardItem? {
        guard var item = try fetchByID(id) else { return nil }
        item.useCount += 1
        item.lastUsedAt = date
        if moveToTop {
            item.updatedAt = date
        }

        let stmt = try prepare("""
        UPDATE clipboard_items
        SET use_count = ?, last_used_at = ?, updated_at = ?
        WHERE id = ?;
        """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(item.useCount))
        sqlite3_bind_double(stmt, 2, date.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 3, item.updatedAt.timeIntervalSince1970)
        bindText(stmt, index: 4, value: id.uuidString)
        try stepDone(stmt)
        return item
    }

    public func delete(id: UUID) throws -> ClipboardItem? {
        guard let existing = try fetchByID(id) else { return nil }
        let stmt = try prepare("DELETE FROM clipboard_items WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id.uuidString)
        try stepDone(stmt)
        return existing
    }

    /// Clears all non-pinned items, keeping pinned favorites completely safe.
    public func clearUnpinned() throws {
        try execute("DELETE FROM clipboard_items WHERE is_pinned = 0;")
    }

    /// Prunes excess or expired unpinned items; pinned items are never touched.
    public func prune(maxUnpinnedCount: Int, olderThan cutoffDate: Date?) throws {
        if let cutoffDate {
            let stmt = try prepare("""
            DELETE FROM clipboard_items
            WHERE is_pinned = 0 AND updated_at < ?;
            """)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, cutoffDate.timeIntervalSince1970)
            try stepDone(stmt)
        }

        if maxUnpinnedCount > 0 {
            let stmt = try prepare("""
            DELETE FROM clipboard_items
            WHERE is_pinned = 0 AND id NOT IN (
                SELECT id FROM clipboard_items
                WHERE is_pinned = 0
                ORDER BY updated_at DESC
                LIMIT ?
            );
            """)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(maxUnpinnedCount))
            try stepDone(stmt)
        }
    }

    public func activeBlobKeys() throws -> Set<String> {
        let stmt = try prepare("""
        SELECT image_blob_key, thumbnail_blob_key, rtf_blob_key, html_blob_key
        FROM clipboard_items;
        """)
        defer { sqlite3_finalize(stmt) }

        var keys = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            for col: Int32 in 0...3 {
                if let value = columnText(stmt, index: col) {
                    keys.insert(value)
                }
            }
        }
        return keys
    }

    public func stats(blobBytes: Int64) throws -> StorageStats {
        let stmt = try prepare("""
        SELECT COUNT(*), COALESCE(SUM(CASE WHEN is_pinned = 1 THEN 1 ELSE 0 END), 0)
        FROM clipboard_items;
        """)
        defer { sqlite3_finalize(stmt) }

        var total = 0
        var pinned = 0
        if sqlite3_step(stmt) == SQLITE_ROW {
            total = Int(sqlite3_column_int(stmt, 0))
            pinned = Int(sqlite3_column_int(stmt, 1))
        }

        let dbBytes = fileSize(databaseURL)
            + fileSize(URL(fileURLWithPath: databaseURL.path + "-wal"))
            + fileSize(URL(fileURLWithPath: databaseURL.path + "-shm"))

        return StorageStats(
            totalCount: total,
            pinnedCount: pinned,
            databaseBytes: dbBytes,
            blobsBytes: blobBytes
        )
    }

    // MARK: - Internal SQL Helpers

    private func insertRow(_ item: ClipboardItem) throws {
        try writeRow(item, replace: false)
    }

    private func insertOrReplaceRow(_ item: ClipboardItem) throws {
        try writeRow(item, replace: true)
    }

    private func writeRow(_ item: ClipboardItem, replace: Bool) throws {
        let verb = replace ? "INSERT OR REPLACE INTO" : "INSERT INTO"
        let stmt = try prepare("""
        \(verb) clipboard_items (
            id, content_hash, kind, plain_text, title,
            image_blob_key, thumbnail_blob_key, rtf_blob_key, html_blob_key,
            image_width, image_height, byte_size, file_paths_json,
            source_app_bundle_id, source_app_name,
            is_pinned, use_count, created_at, updated_at, last_used_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """)
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: item.id.uuidString)
        bindText(stmt, index: 2, value: item.contentHash)
        bindText(stmt, index: 3, value: item.kind.rawValue)
        bindText(stmt, index: 4, value: item.plainText)
        bindText(stmt, index: 5, value: item.title)
        bindOptionalText(stmt, index: 6, value: item.imageBlobKey)
        bindOptionalText(stmt, index: 7, value: item.thumbnailBlobKey)
        bindOptionalText(stmt, index: 8, value: item.rtfBlobKey)
        bindOptionalText(stmt, index: 9, value: item.htmlBlobKey)
        bindOptionalInt(stmt, index: 10, value: item.imageWidth)
        bindOptionalInt(stmt, index: 11, value: item.imageHeight)
        sqlite3_bind_int64(stmt, 12, item.byteSize)
        bindText(stmt, index: 13, value: encodeFilePaths(item.filePaths))
        bindOptionalText(stmt, index: 14, value: item.sourceAppBundleID)
        bindOptionalText(stmt, index: 15, value: item.sourceAppName)
        sqlite3_bind_int(stmt, 16, item.isPinned ? 1 : 0)
        sqlite3_bind_int(stmt, 17, Int32(item.useCount))
        sqlite3_bind_double(stmt, 18, item.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 19, item.updatedAt.timeIntervalSince1970)
        if let lastUsed = item.lastUsedAt {
            sqlite3_bind_double(stmt, 20, lastUsed.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, 20)
        }

        try stepDone(stmt)
    }

    private func updateRow(_ item: ClipboardItem) throws {
        let stmt = try prepare("""
        UPDATE clipboard_items SET
            kind = ?, plain_text = ?, title = ?,
            image_blob_key = ?, thumbnail_blob_key = ?, rtf_blob_key = ?, html_blob_key = ?,
            image_width = ?, image_height = ?, byte_size = ?, file_paths_json = ?,
            source_app_bundle_id = ?, source_app_name = ?,
            is_pinned = ?, use_count = ?, updated_at = ?, last_used_at = ?
        WHERE id = ?;
        """)
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: item.kind.rawValue)
        bindText(stmt, index: 2, value: item.plainText)
        bindText(stmt, index: 3, value: item.title)
        bindOptionalText(stmt, index: 4, value: item.imageBlobKey)
        bindOptionalText(stmt, index: 5, value: item.thumbnailBlobKey)
        bindOptionalText(stmt, index: 6, value: item.rtfBlobKey)
        bindOptionalText(stmt, index: 7, value: item.htmlBlobKey)
        bindOptionalInt(stmt, index: 8, value: item.imageWidth)
        bindOptionalInt(stmt, index: 9, value: item.imageHeight)
        sqlite3_bind_int64(stmt, 10, item.byteSize)
        bindText(stmt, index: 11, value: encodeFilePaths(item.filePaths))
        bindOptionalText(stmt, index: 12, value: item.sourceAppBundleID)
        bindOptionalText(stmt, index: 13, value: item.sourceAppName)
        sqlite3_bind_int(stmt, 14, item.isPinned ? 1 : 0)
        sqlite3_bind_int(stmt, 15, Int32(item.useCount))
        sqlite3_bind_double(stmt, 16, item.updatedAt.timeIntervalSince1970)
        if let lastUsed = item.lastUsedAt {
            sqlite3_bind_double(stmt, 17, lastUsed.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, 17)
        }
        bindText(stmt, index: 18, value: item.id.uuidString)

        try stepDone(stmt)
    }

    private func decodeItem(from stmt: OpaquePointer) -> ClipboardItem? {
        guard let idString = columnText(stmt, index: 0),
              let id = UUID(uuidString: idString),
              let hash = columnText(stmt, index: 1),
              let kindRaw = columnText(stmt, index: 2),
              let kind = ContentKind(rawValue: kindRaw),
              let plainText = columnText(stmt, index: 3),
              let title = columnText(stmt, index: 4) else {
            return nil
        }

        let imageBlobKey = columnText(stmt, index: 5)
        let thumbnailBlobKey = columnText(stmt, index: 6)
        let rtfBlobKey = columnText(stmt, index: 7)
        let htmlBlobKey = columnText(stmt, index: 8)
        let imageWidth = columnOptionalInt(stmt, index: 9)
        let imageHeight = columnOptionalInt(stmt, index: 10)
        let byteSize = sqlite3_column_int64(stmt, 11)
        let filePaths = decodeFilePaths(columnText(stmt, index: 12) ?? "[]")
        let sourceBundleID = columnText(stmt, index: 13)
        let sourceAppName = columnText(stmt, index: 14)
        let isPinned = sqlite3_column_int(stmt, 15) != 0
        let useCount = Int(sqlite3_column_int(stmt, 16))
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 17))
        let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 18))
        let lastUsedAt: Date? = sqlite3_column_type(stmt, 19) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 19))

        return ClipboardItem(
            id: id,
            contentHash: hash,
            kind: kind,
            plainText: plainText,
            title: title,
            imageBlobKey: imageBlobKey,
            thumbnailBlobKey: thumbnailBlobKey,
            rtfBlobKey: rtfBlobKey,
            htmlBlobKey: htmlBlobKey,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            byteSize: byteSize,
            filePaths: filePaths,
            sourceAppBundleID: sourceBundleID,
            sourceAppName: sourceAppName,
            isPinned: isPinned,
            useCount: useCount,
            createdAt: createdAt,
            updatedAt: updatedAt,
            lastUsedAt: lastUsedAt
        )
    }

    private func execute(_ sql: String) throws {
        var errorPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errorPtr)
        if rc != SQLITE_OK {
            let msg = errorPtr.map { String(cString: $0) } ?? lastErrorMessage()
            if let errorPtr { sqlite3_free(errorPtr) }
            throw SQLiteStoreError.executeFailed(msg)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let prepared = stmt else {
            throw SQLiteStoreError.prepareFailed(lastErrorMessage())
        }
        return prepared
    }

    private func stepDone(_ stmt: OpaquePointer) throws {
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE else {
            throw SQLiteStoreError.stepFailed(lastErrorMessage())
        }
    }

    private func lastErrorMessage() -> String {
        guard let db else { return "Database closed" }
        return String(cString: sqlite3_errmsg(db))
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalInt(_ stmt: OpaquePointer, index: Int32, value: Int?) {
        if let value {
            sqlite3_bind_int(stmt, index, Int32(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnText(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard let cString = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cString)
    }

    private func columnOptionalInt(_ stmt: OpaquePointer, index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int(stmt, index))
    }

    private func encodeFilePaths(_ paths: [String]) -> String {
        guard !paths.isEmpty,
              let data = try? JSONEncoder().encode(paths),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    private func decodeFilePaths(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let paths = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return paths
    }

    private func fileSize(_ url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return 0
        }
        return size.int64Value
    }
}
