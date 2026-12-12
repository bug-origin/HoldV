import Foundation
import SQLite3

public enum SQLiteStoreError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case executeFailed(String)
    case prepareFailed(String)
    case stepFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg):
            L10n.pick(
                zh: "无法打开数据库：\(msg)",
                en: "Unable to open database: \(msg)"
            )
        case .executeFailed(let msg):
            L10n.pick(
                zh: "执行 SQL 失败：\(msg)",
                en: "SQL execution failed: \(msg)"
            )
        case .prepareFailed(let msg):
            L10n.pick(
                zh: "编译 SQL 语句失败：\(msg)",
                en: "SQL prepare failed: \(msg)"
            )
        case .stepFailed(let msg):
            L10n.pick(
                zh: "写入或读取数据失败：\(msg)",
                en: "Database read/write failed: \(msg)"
            )
        }
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Zero-dependency, WAL-enabled SQLite v2 persistence engine with cold/hot body separation,
/// FTS5 trigram full-text search, and prepared statement caching.
public final class SQLiteStore {
    public static let currentSchemaVersion: Int32 = 2
    public static let inlinePreviewCharacterLimit: Int = 2048
    public static let inlineOCRPreviewCharacterLimit: Int = 1024

    public let databaseURL: URL
    private var db: OpaquePointer?
    private var cachedStatements: [String: OpaquePointer] = [:]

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
        try execute("PRAGMA temp_store = MEMORY;")
        try execute("PRAGMA cache_size = -8000;")
        try execute("PRAGMA mmap_size = 67108864;")
        try migrate()
    }

    deinit {
        for stmt in cachedStatements.values {
            sqlite3_finalize(stmt)
        }
        cachedStatements.removeAll()
        if let db {
            sqlite3_close(db)
        }
    }

    private func migrate() throws {
        let tables = try existingTables()
        let hasItemsTable = tables.contains("clipboard_items")

        if !hasItemsTable {
            // Fresh database -> create v2 cold/hot schema directly
            try createV2CoreSchema(tableName: "clipboard_items")
            try execute("PRAGMA user_version = \(Self.currentSchemaVersion);")
        } else {
            let cols = try existingColumns(in: "clipboard_items")
            if !cols.contains("preview_text") && cols.contains("plain_text") {
                // Legacy v1 database -> lossless transactional v1 -> v2 migration with automatic backup
                try migrateLegacyV1ToV2(existingCols: cols)
            } else {
                // Already v2 -> ensure all columns & auxiliary tables exist
                try ensureV2CompatibilityColumns(existingCols: cols)
                try createV2AuxiliaryTablesAndIndexes()
                try execute("PRAGMA user_version = \(Self.currentSchemaVersion);")
            }
        }
    }

    private func createV2CoreSchema(tableName: String) throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS \(tableName) (
            id TEXT PRIMARY KEY NOT NULL,
            content_hash TEXT NOT NULL UNIQUE,
            kind TEXT NOT NULL,
            preview_text TEXT NOT NULL,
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
            last_used_at REAL,
            preview_ocr TEXT,
            ocr_text TEXT,
            visual_tags TEXT,
            content_indexed_at REAL,
            content_index_version INTEGER NOT NULL DEFAULT 0,
            custom_alias TEXT,
            detected_qr_payload TEXT,
            is_remote_handoff INTEGER NOT NULL DEFAULT 0,
            char_count INTEGER NOT NULL DEFAULT 0,
            line_count INTEGER NOT NULL DEFAULT 1,
            has_external_body INTEGER NOT NULL DEFAULT 0
        );
        """)
        if tableName == "clipboard_items" {
            try createV2AuxiliaryTablesAndIndexes()
        }
    }

    private func createV2AuxiliaryTablesAndIndexes() throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS clipboard_bodies (
            item_id TEXT PRIMARY KEY NOT NULL REFERENCES clipboard_items(id) ON DELETE CASCADE,
            plain_text TEXT NOT NULL,
            ocr_text TEXT
        );
        """)

        try execute("""
        CREATE VIRTUAL TABLE IF NOT EXISTS clipboard_fts USING fts5(
            title,
            custom_alias,
            plain_text,
            ocr_text,
            visual_tags,
            tokenize = 'trigram'
        );
        """)

        try execute("""
        CREATE TRIGGER IF NOT EXISTS trg_items_fts_delete
        AFTER DELETE ON clipboard_items
        BEGIN
            DELETE FROM clipboard_fts WHERE rowid = OLD.rowid;
        END;
        """)

        try execute("""
        CREATE INDEX IF NOT EXISTS idx_items_pin_updated
        ON clipboard_items(is_pinned DESC, updated_at DESC);
        """)

        try execute("""
        CREATE INDEX IF NOT EXISTS idx_items_kind_updated
        ON clipboard_items(kind, updated_at DESC);
        """)

        try execute("""
        CREATE INDEX IF NOT EXISTS idx_items_blobs
        ON clipboard_items(image_blob_key, thumbnail_blob_key, rtf_blob_key, html_blob_key)
        WHERE image_blob_key IS NOT NULL
           OR thumbnail_blob_key IS NOT NULL
           OR rtf_blob_key IS NOT NULL
           OR html_blob_key IS NOT NULL;
        """)
    }

    private func ensureV2CompatibilityColumns(existingCols columns: Set<String>) throws {
        if !columns.contains("preview_ocr") {
            try execute("ALTER TABLE clipboard_items ADD COLUMN preview_ocr TEXT;")
        }
        if !columns.contains("ocr_text") {
            try execute("ALTER TABLE clipboard_items ADD COLUMN ocr_text TEXT;")
        }
        if !columns.contains("visual_tags") {
            try execute("ALTER TABLE clipboard_items ADD COLUMN visual_tags TEXT;")
        }
        if !columns.contains("content_indexed_at") {
            try execute("ALTER TABLE clipboard_items ADD COLUMN content_indexed_at REAL;")
        }
        if !columns.contains("content_index_version") {
            try execute("ALTER TABLE clipboard_items ADD COLUMN content_index_version INTEGER NOT NULL DEFAULT 0;")
        }
        if !columns.contains("custom_alias") {
            try execute("ALTER TABLE clipboard_items ADD COLUMN custom_alias TEXT;")
        }
        if !columns.contains("detected_qr_payload") {
            try execute("ALTER TABLE clipboard_items ADD COLUMN detected_qr_payload TEXT;")
        }
        if !columns.contains("is_remote_handoff") {
            try execute("ALTER TABLE clipboard_items ADD COLUMN is_remote_handoff INTEGER NOT NULL DEFAULT 0;")
        }
        if !columns.contains("char_count") {
            try execute("ALTER TABLE clipboard_items ADD COLUMN char_count INTEGER NOT NULL DEFAULT 0;")
        }
        if !columns.contains("line_count") {
            try execute("ALTER TABLE clipboard_items ADD COLUMN line_count INTEGER NOT NULL DEFAULT 1;")
        }
        if !columns.contains("has_external_body") {
            try execute("ALTER TABLE clipboard_items ADD COLUMN has_external_body INTEGER NOT NULL DEFAULT 0;")
        }
    }

    private func migrateLegacyV1ToV2(existingCols columns: Set<String>) throws {
        // Ensure any missing legacy columns exist before reading from legacy table
        if !columns.contains("ocr_text") { try execute("ALTER TABLE clipboard_items ADD COLUMN ocr_text TEXT;") }
        if !columns.contains("visual_tags") { try execute("ALTER TABLE clipboard_items ADD COLUMN visual_tags TEXT;") }
        if !columns.contains("content_indexed_at") { try execute("ALTER TABLE clipboard_items ADD COLUMN content_indexed_at REAL;") }
        if !columns.contains("content_index_version") {
            try execute("ALTER TABLE clipboard_items ADD COLUMN content_index_version INTEGER NOT NULL DEFAULT 0;")
            try execute("UPDATE clipboard_items SET content_index_version = 1 WHERE content_indexed_at IS NOT NULL;")
        }
        if !columns.contains("custom_alias") { try execute("ALTER TABLE clipboard_items ADD COLUMN custom_alias TEXT;") }
        if !columns.contains("detected_qr_payload") { try execute("ALTER TABLE clipboard_items ADD COLUMN detected_qr_payload TEXT;") }
        if !columns.contains("is_remote_handoff") { try execute("ALTER TABLE clipboard_items ADD COLUMN is_remote_handoff INTEGER NOT NULL DEFAULT 0;") }

        // Save a one-time v1 backup on disk before altering table structure
        if databaseURL.isFileURL && FileManager.default.fileExists(atPath: databaseURL.path) {
            let backupURL = URL(fileURLWithPath: databaseURL.path + ".v1.bak")
            if !FileManager.default.fileExists(atPath: backupURL.path) {
                _ = try? execute("PRAGMA wal_checkpoint(TRUNCATE);")
                try? FileManager.default.copyItem(at: databaseURL, to: backupURL)
            }
        }

        // Read all v1 items before swapping tables
        var legacyRows: [ClipboardItem] = []
        let readStmt = try prepare("""
        SELECT id, content_hash, kind, plain_text, title,
               image_blob_key, thumbnail_blob_key, rtf_blob_key, html_blob_key,
               image_width, image_height, byte_size, file_paths_json,
               source_app_bundle_id, source_app_name,
               is_pinned, use_count, created_at, updated_at, last_used_at,
               ocr_text, visual_tags, content_indexed_at, content_index_version, custom_alias, detected_qr_payload,
               is_remote_handoff
        FROM clipboard_items;
        """)
        defer { sqlite3_finalize(readStmt) }
        while sqlite3_step(readStmt) == SQLITE_ROW {
            if let item = decodeItem(from: readStmt, hasV2MetadataColumns: false) {
                legacyRows.append(item)
            }
        }

        try execute("PRAGMA foreign_keys = OFF;")
        try execute("BEGIN IMMEDIATE;")
        do {
            try execute("DROP TABLE IF EXISTS clipboard_items_v2;")
            try execute("DROP TABLE IF EXISTS clipboard_bodies;")
            try execute("DROP TABLE IF EXISTS clipboard_fts;")
            try createV2CoreSchema(tableName: "clipboard_items_v2")
            try execute("DROP TABLE clipboard_items;")
            try execute("ALTER TABLE clipboard_items_v2 RENAME TO clipboard_items;")
            try createV2AuxiliaryTablesAndIndexes()

            for item in legacyRows {
                try writeRowInternal(item, replace: true)
            }

            try execute("PRAGMA user_version = \(Self.currentSchemaVersion);")
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            try? execute("PRAGMA foreign_keys = ON;")
            throw error
        }
        try execute("PRAGMA foreign_keys = ON;")
    }

    // MARK: - CRUD Operations

    /// Inserts a new item, or deduplicates by `contentHash` (bumping `updatedAt` and refreshing
    /// latest source app / blobs while preserving `id`, `isPinned`, `useCount`, and `createdAt`).
    public func upsert(_ item: ClipboardItem) throws -> ClipboardItem {
        if let existing = try fetchByContentHash(item.contentHash) {
            let mergedPlainText = item.hasExternalBody ? existing.plainText : item.plainText
            let mergedOCR = item.ocrText ?? existing.ocrText
            let updated = ClipboardItem(
                id: existing.id,
                contentHash: existing.contentHash,
                kind: item.kind,
                plainText: mergedPlainText,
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
                lastUsedAt: existing.lastUsedAt,
                ocrText: mergedOCR,
                visualTags: item.visualTags ?? existing.visualTags,
                contentIndexedAt: item.contentIndexedAt ?? existing.contentIndexedAt,
                contentIndexVersion: max(item.contentIndexVersion, existing.contentIndexVersion),
                customAlias: item.customAlias ?? existing.customAlias,
                detectedQRPayload: item.detectedQRPayload ?? existing.detectedQRPayload,
                isRemoteHandoff: item.isRemoteHandoff || existing.isRemoteHandoff,
                charCount: mergedPlainText.count,
                lineCount: ClipboardItem.fastLineCount(of: mergedPlainText),
                hasExternalBody: false
            )
            // Fast atomic metadata bump when body text & FTS-indexed fields are unchanged (never rewrites cold bodies!)
            let bodyUnchanged = (existing.plainText == updated.plainText) && (existing.ocrText == updated.ocrText)
            let ftsUnchanged = bodyUnchanged
                && existing.title == updated.title
                && existing.customAlias == updated.customAlias
                && existing.visualTags == updated.visualTags
            if ftsUnchanged {
                try bumpDuplicateMetadata(updated)
            } else {
                try updateRow(updated)
            }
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

    /// Hot-table fetch: reads compact `preview_text` / `preview_ocr` directly from `clipboard_items`
    /// without dragging multi-MB `clipboard_bodies` into RAM. Items with `hasExternalBody == true`
    /// can be hydrated lazily on demand via `fetchBody(id:)`.
    public func fetchAll(limit: Int? = nil) throws -> [ClipboardItem] {
        let sql: String
        if let limit {
            sql = """
            SELECT \(Self.hotSelectColumns) FROM clipboard_items
            ORDER BY is_pinned DESC, updated_at DESC
            LIMIT \(limit);
            """
        } else {
            sql = """
            SELECT \(Self.hotSelectColumns) FROM clipboard_items
            ORDER BY is_pinned DESC, updated_at DESC;
            """
        }

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var items: [ClipboardItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = decodeItem(from: stmt, hasV2MetadataColumns: true) {
                items.append(item)
            }
        }
        return items
    }

    /// Loads full external `plain_text` and `ocr_text` for a single item from `clipboard_bodies`.
    public func fetchBody(id: UUID) throws -> (plainText: String, ocrText: String?)? {
        let stmt = try cachedPrepare(
            key: "fetchBody",
            sql: "SELECT plain_text, ocr_text FROM clipboard_bodies WHERE item_id = ? LIMIT 1;"
        )
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        bindText(stmt, index: 1, value: id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let plainText = columnText(stmt, index: 0) else {
            return nil
        }
        return (plainText, columnText(stmt, index: 1))
    }

    public func fetchByID(_ id: UUID) throws -> ClipboardItem? {
        let stmt = try cachedPrepare(
            key: "fetchByID",
            sql: """
            SELECT \(Self.hydratedSelectColumns)
            FROM clipboard_items i
            LEFT JOIN clipboard_bodies b ON b.item_id = i.id
            WHERE i.id = ? LIMIT 1;
            """
        )
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        bindText(stmt, index: 1, value: id.uuidString)

        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeItem(from: stmt, hasV2MetadataColumns: true, forceHydrated: true)
    }

    public func fetchByContentHash(_ hash: String) throws -> ClipboardItem? {
        let stmt = try cachedPrepare(
            key: "fetchByContentHash",
            sql: """
            SELECT \(Self.hydratedSelectColumns)
            FROM clipboard_items i
            LEFT JOIN clipboard_bodies b ON b.item_id = i.id
            WHERE i.content_hash = ? LIMIT 1;
            """
        )
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        bindText(stmt, index: 1, value: hash)

        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeItem(from: stmt, hasV2MetadataColumns: true, forceHydrated: true)
    }

    /// Trigram FTS5 full-text search across hot + external cold bodies (`title`, `custom_alias`, `plain_text`, `ocr_text`, `visual_tags`).
    /// Returns matching item UUIDs ordered by pin & recency in sub-millisecond time even on 50k+ rows.
    public func searchFTS(query rawQuery: String, limit: Int = 300) throws -> [UUID] {
        let tokens = rawQuery
            .split(whereSeparator: \.isWhitespace)
            .map { String($0).replacingOccurrences(of: "\"", with: "") }
            .filter { $0.count >= 3 }
        guard !tokens.isEmpty else { return [] }
        let matchExpr = tokens.map { "\"\($0)\"" }.joined(separator: " ")

        let stmt = try cachedPrepare(
            key: "searchFTS",
            sql: """
            SELECT i.id
            FROM clipboard_fts f
            JOIN clipboard_items i ON i.rowid = f.rowid
            WHERE clipboard_fts MATCH ?
            ORDER BY i.is_pinned DESC, i.updated_at DESC
            LIMIT ?;
            """
        )
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        bindText(stmt, index: 1, value: matchExpr)
        sqlite3_bind_int(stmt, 2, Int32(max(1, limit)))

        var ids: [UUID] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let str = columnText(stmt, index: 0), let id = UUID(uuidString: str) {
                ids.append(id)
            }
        }
        return ids
    }

    /// Persists background-extracted OCR text, visual tags, QR payload, indexing timestamp, and schema version without altering `updated_at`.
    public func updateContentIndex(
        id: UUID,
        ocrText: String?,
        visualTags: String?,
        qrPayload: String? = nil,
        indexedAt: Date = Date(),
        indexVersion: Int = ClipboardItem.currentContentIndexVersion
    ) throws {
        let ocrPreview = ocrText.map { Self.makePreviewText($0, maxChars: Self.inlineOCRPreviewCharacterLimit) }
        let ocrNeedsExternal = (ocrText?.count ?? 0) > Self.inlineOCRPreviewCharacterLimit

        let stmt = try cachedPrepare(
            key: "updateContentIndex",
            sql: """
            UPDATE clipboard_items
            SET preview_ocr = ?, ocr_text = ?, visual_tags = ?, detected_qr_payload = ?,
                content_indexed_at = ?, content_index_version = ?,
                has_external_body = CASE WHEN ? = 1 THEN 1 ELSE has_external_body END
            WHERE id = ?;
            """
        )
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        bindOptionalText(stmt, index: 1, value: ocrPreview)
        bindOptionalText(stmt, index: 2, value: ocrPreview)
        bindOptionalText(stmt, index: 3, value: visualTags)
        bindOptionalText(stmt, index: 4, value: qrPayload)
        sqlite3_bind_double(stmt, 5, indexedAt.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 6, Int32(indexVersion))
        sqlite3_bind_int(stmt, 7, ocrNeedsExternal ? 1 : 0)
        bindText(stmt, index: 8, value: id.uuidString)
        try stepDone(stmt)

        if ocrNeedsExternal, let fullOCR = ocrText {
            let bodyUpsert = try prepare("""
            INSERT INTO clipboard_bodies (item_id, plain_text, ocr_text)
            SELECT id, preview_text, ? FROM clipboard_items WHERE id = ?
            ON CONFLICT(item_id) DO UPDATE SET ocr_text = excluded.ocr_text;
            """)
            defer { sqlite3_finalize(bodyUpsert) }
            bindText(bodyUpsert, index: 1, value: fullOCR)
            bindText(bodyUpsert, index: 2, value: id.uuidString)
            try stepDone(bodyUpsert)
        }

        try syncFTSRow(forItemID: id)
    }

    /// Updates or clears the user's custom alias on a clipboard item without altering list sort order (`updated_at`).
    public func updateAlias(id: UUID, alias: String?) throws -> ClipboardItem? {
        guard try fetchByID(id) != nil else { return nil }
        let cleaned = alias?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (cleaned?.isEmpty == false) ? cleaned : nil
        let stmt = try cachedPrepare(
            key: "updateAlias",
            sql: "UPDATE clipboard_items SET custom_alias = ? WHERE id = ?;"
        )
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        bindOptionalText(stmt, index: 1, value: normalized)
        bindText(stmt, index: 2, value: id.uuidString)
        try stepDone(stmt)
        try syncFTSRow(forItemID: id)
        return try fetchByID(id)
    }

    /// Clears all indexed content metadata so a fresh re-index can run cleanly if requested.
    public func clearAllContentIndexes() throws {
        try execute("UPDATE clipboard_items SET preview_ocr = NULL, ocr_text = NULL, visual_tags = NULL, detected_qr_payload = NULL, content_indexed_at = NULL, content_index_version = 0;")
        try execute("UPDATE clipboard_bodies SET ocr_text = NULL;")
        try rebuildFTSTable()
    }

    public func togglePin(id: UUID) throws -> ClipboardItem? {
        guard var item = try fetchByID(id) else { return nil }
        item.isPinned.toggle()
        let stmt = try cachedPrepare(
            key: "togglePin",
            sql: "UPDATE clipboard_items SET is_pinned = ? WHERE id = ?;"
        )
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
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

        let stmt = try cachedPrepare(
            key: "markUsed",
            sql: """
            UPDATE clipboard_items
            SET use_count = ?, last_used_at = ?, updated_at = ?
            WHERE id = ?;
            """
        )
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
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
            WHERE rowid IN (
                SELECT rowid FROM clipboard_items
                WHERE is_pinned = 0
                ORDER BY updated_at DESC
                LIMIT -1 OFFSET ?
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
        FROM clipboard_items
        WHERE image_blob_key IS NOT NULL
           OR thumbnail_blob_key IS NOT NULL
           OR rtf_blob_key IS NOT NULL
           OR html_blob_key IS NOT NULL;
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

    private static let hotSelectColumns = """
    id, content_hash, kind, preview_text, title,
    image_blob_key, thumbnail_blob_key, rtf_blob_key, html_blob_key,
    image_width, image_height, byte_size, file_paths_json,
    source_app_bundle_id, source_app_name,
    is_pinned, use_count, created_at, updated_at, last_used_at,
    COALESCE(preview_ocr, ocr_text), visual_tags, content_indexed_at, content_index_version, custom_alias, detected_qr_payload,
    is_remote_handoff, char_count, line_count, has_external_body
    """

    private static let hydratedSelectColumns = """
    i.id, i.content_hash, i.kind, COALESCE(b.plain_text, i.preview_text), i.title,
    i.image_blob_key, i.thumbnail_blob_key, i.rtf_blob_key, i.html_blob_key,
    i.image_width, i.image_height, i.byte_size, i.file_paths_json,
    i.source_app_bundle_id, i.source_app_name,
    i.is_pinned, i.use_count, i.created_at, i.updated_at, i.last_used_at,
    COALESCE(b.ocr_text, i.preview_ocr, i.ocr_text), i.visual_tags, i.content_indexed_at, i.content_index_version, i.custom_alias, i.detected_qr_payload,
    i.is_remote_handoff, i.char_count, i.line_count, i.has_external_body
    """

    private static func makePreviewText(_ full: String, maxChars: Int) -> String {
        guard full.count > maxChars else { return full }
        return String(full.prefix(maxChars))
    }

    private func existingTables() throws -> Set<String> {
        let stmt = try prepare("SELECT name FROM sqlite_master WHERE type = 'table';")
        defer { sqlite3_finalize(stmt) }
        var names = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = columnText(stmt, index: 0) {
                names.insert(name)
            }
        }
        return names
    }

    private func existingColumns(in table: String) throws -> Set<String> {
        let stmt = try prepare("PRAGMA table_info(\(table));")
        defer { sqlite3_finalize(stmt) }
        var names = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = columnText(stmt, index: 1) {
                names.insert(name)
            }
        }
        return names
    }

    private func insertRow(_ item: ClipboardItem) throws {
        try writeRow(item, replace: false)
    }

    private func insertOrReplaceRow(_ item: ClipboardItem) throws {
        try writeRow(item, replace: true)
    }

    private func writeRow(_ item: ClipboardItem, replace: Bool) throws {
        try execute("SAVEPOINT sp_write_item;")
        do {
            try writeRowInternal(item, replace: replace)
            try execute("RELEASE SAVEPOINT sp_write_item;")
        } catch {
            try? execute("ROLLBACK TO SAVEPOINT sp_write_item;")
            try? execute("RELEASE SAVEPOINT sp_write_item;")
            throw error
        }
    }

    private func writeRowInternal(
        _ item: ClipboardItem,
        replace: Bool
    ) throws {
        let fullPlain = item.plainText
        let fullOCR = item.ocrText
        let previewPlain = Self.makePreviewText(fullPlain, maxChars: Self.inlinePreviewCharacterLimit)
        let previewOCR = fullOCR.map { Self.makePreviewText($0, maxChars: Self.inlineOCRPreviewCharacterLimit) }
        let needsBody = fullPlain.count > Self.inlinePreviewCharacterLimit
            || (fullOCR?.count ?? 0) > Self.inlineOCRPreviewCharacterLimit

        let verb = replace ? "INSERT OR REPLACE INTO" : "INSERT INTO"
        let stmt = try prepare("""
        \(verb) clipboard_items (
            id, content_hash, kind, preview_text, title,
            image_blob_key, thumbnail_blob_key, rtf_blob_key, html_blob_key,
            image_width, image_height, byte_size, file_paths_json,
            source_app_bundle_id, source_app_name,
            is_pinned, use_count, created_at, updated_at, last_used_at,
            preview_ocr, ocr_text, visual_tags, content_indexed_at, content_index_version, custom_alias, detected_qr_payload,
            is_remote_handoff, char_count, line_count, has_external_body
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """)
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: item.id.uuidString)
        bindText(stmt, index: 2, value: item.contentHash)
        bindText(stmt, index: 3, value: item.kind.rawValue)
        bindText(stmt, index: 4, value: previewPlain)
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
        bindOptionalText(stmt, index: 21, value: previewOCR)
        bindOptionalText(stmt, index: 22, value: previewOCR)
        bindOptionalText(stmt, index: 23, value: item.visualTags)
        if let indexedAt = item.contentIndexedAt {
            sqlite3_bind_double(stmt, 24, indexedAt.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, 24)
        }
        sqlite3_bind_int(stmt, 25, Int32(item.contentIndexVersion))
        bindOptionalText(stmt, index: 26, value: item.customAlias)
        bindOptionalText(stmt, index: 27, value: item.detectedQRPayload)
        sqlite3_bind_int(stmt, 28, item.isRemoteHandoff ? 1 : 0)
        sqlite3_bind_int(stmt, 29, Int32(item.charCount))
        sqlite3_bind_int(stmt, 30, Int32(item.lineCount))
        sqlite3_bind_int(stmt, 31, needsBody ? 1 : 0)

        try stepDone(stmt)

        if needsBody {
            let bodyStmt = try cachedPrepare(
                key: "upsertBody",
                sql: "INSERT OR REPLACE INTO clipboard_bodies (item_id, plain_text, ocr_text) VALUES (?, ?, ?);"
            )
            defer {
                sqlite3_reset(bodyStmt)
                sqlite3_clear_bindings(bodyStmt)
            }
            bindText(bodyStmt, index: 1, value: item.id.uuidString)
            bindText(bodyStmt, index: 2, value: fullPlain)
            bindOptionalText(bodyStmt, index: 3, value: fullOCR)
            try stepDone(bodyStmt)
        } else {
            let delBody = try cachedPrepare(key: "deleteBody", sql: "DELETE FROM clipboard_bodies WHERE item_id = ?;")
            defer {
                sqlite3_reset(delBody)
                sqlite3_clear_bindings(delBody)
            }
            bindText(delBody, index: 1, value: item.id.uuidString)
            try stepDone(delBody)
        }

        try syncFTSRow(forItemID: item.id, title: item.title, alias: item.customAlias, plainText: fullPlain, ocrText: fullOCR, visualTags: item.visualTags)
    }

    private func bumpDuplicateMetadata(_ item: ClipboardItem) throws {
        let stmt = try cachedPrepare(
            key: "bumpDuplicate",
            sql: """
            UPDATE clipboard_items SET
                image_blob_key = ?, thumbnail_blob_key = ?, rtf_blob_key = ?, html_blob_key = ?,
                image_width = ?, image_height = ?, byte_size = ?, file_paths_json = ?,
                source_app_bundle_id = ?, source_app_name = ?,
                updated_at = ?,
                detected_qr_payload = ?, is_remote_handoff = ?
            WHERE id = ?;
            """
        )
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        bindOptionalText(stmt, index: 1, value: item.imageBlobKey)
        bindOptionalText(stmt, index: 2, value: item.thumbnailBlobKey)
        bindOptionalText(stmt, index: 3, value: item.rtfBlobKey)
        bindOptionalText(stmt, index: 4, value: item.htmlBlobKey)
        bindOptionalInt(stmt, index: 5, value: item.imageWidth)
        bindOptionalInt(stmt, index: 6, value: item.imageHeight)
        sqlite3_bind_int64(stmt, 7, item.byteSize)
        bindText(stmt, index: 8, value: encodeFilePaths(item.filePaths))
        bindOptionalText(stmt, index: 9, value: item.sourceAppBundleID)
        bindOptionalText(stmt, index: 10, value: item.sourceAppName)
        sqlite3_bind_double(stmt, 11, item.updatedAt.timeIntervalSince1970)
        bindOptionalText(stmt, index: 12, value: item.detectedQRPayload)
        sqlite3_bind_int(stmt, 13, item.isRemoteHandoff ? 1 : 0)
        bindText(stmt, index: 14, value: item.id.uuidString)
        try stepDone(stmt)
    }

    private func updateRow(_ item: ClipboardItem) throws {
        let fullPlain = item.plainText
        let fullOCR = item.ocrText
        let previewPlain = Self.makePreviewText(fullPlain, maxChars: Self.inlinePreviewCharacterLimit)
        let previewOCR = fullOCR.map { Self.makePreviewText($0, maxChars: Self.inlineOCRPreviewCharacterLimit) }
        let needsBody = fullPlain.count > Self.inlinePreviewCharacterLimit
            || (fullOCR?.count ?? 0) > Self.inlineOCRPreviewCharacterLimit

        try execute("SAVEPOINT sp_update_item;")
        do {
            let stmt = try prepare("""
            UPDATE clipboard_items SET
                kind = ?, preview_text = ?, title = ?,
                image_blob_key = ?, thumbnail_blob_key = ?, rtf_blob_key = ?, html_blob_key = ?,
                image_width = ?, image_height = ?, byte_size = ?, file_paths_json = ?,
                source_app_bundle_id = ?, source_app_name = ?,
                is_pinned = ?, use_count = ?, updated_at = ?, last_used_at = ?,
                preview_ocr = ?, ocr_text = ?, visual_tags = ?, content_indexed_at = ?, content_index_version = ?, custom_alias = ?, detected_qr_payload = ?,
                is_remote_handoff = ?, char_count = ?, line_count = ?, has_external_body = ?
            WHERE id = ?;
            """)
            defer { sqlite3_finalize(stmt) }

            bindText(stmt, index: 1, value: item.kind.rawValue)
            bindText(stmt, index: 2, value: previewPlain)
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
            bindOptionalText(stmt, index: 18, value: previewOCR)
            bindOptionalText(stmt, index: 19, value: previewOCR)
            bindOptionalText(stmt, index: 20, value: item.visualTags)
            if let indexedAt = item.contentIndexedAt {
                sqlite3_bind_double(stmt, 21, indexedAt.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 21)
            }
            sqlite3_bind_int(stmt, 22, Int32(item.contentIndexVersion))
            bindOptionalText(stmt, index: 23, value: item.customAlias)
            bindOptionalText(stmt, index: 24, value: item.detectedQRPayload)
            sqlite3_bind_int(stmt, 25, item.isRemoteHandoff ? 1 : 0)
            sqlite3_bind_int(stmt, 26, Int32(item.charCount))
            sqlite3_bind_int(stmt, 27, Int32(item.lineCount))
            sqlite3_bind_int(stmt, 28, needsBody ? 1 : 0)
            bindText(stmt, index: 29, value: item.id.uuidString)

            try stepDone(stmt)

            if needsBody {
                let bodyStmt = try cachedPrepare(
                    key: "upsertBody",
                    sql: "INSERT OR REPLACE INTO clipboard_bodies (item_id, plain_text, ocr_text) VALUES (?, ?, ?);"
                )
                defer {
                    sqlite3_reset(bodyStmt)
                    sqlite3_clear_bindings(bodyStmt)
                }
                bindText(bodyStmt, index: 1, value: item.id.uuidString)
                bindText(bodyStmt, index: 2, value: fullPlain)
                bindOptionalText(bodyStmt, index: 3, value: fullOCR)
                try stepDone(bodyStmt)
            } else {
                let delBody = try cachedPrepare(key: "deleteBody", sql: "DELETE FROM clipboard_bodies WHERE item_id = ?;")
                defer {
                    sqlite3_reset(delBody)
                    sqlite3_clear_bindings(delBody)
                }
                bindText(delBody, index: 1, value: item.id.uuidString)
                try stepDone(delBody)
            }

            try syncFTSRow(forItemID: item.id, title: item.title, alias: item.customAlias, plainText: fullPlain, ocrText: fullOCR, visualTags: item.visualTags)
            try execute("RELEASE SAVEPOINT sp_update_item;")
        } catch {
            try? execute("ROLLBACK TO SAVEPOINT sp_update_item;")
            try? execute("RELEASE SAVEPOINT sp_update_item;")
            throw error
        }
    }

    private func syncFTSRow(
        forItemID id: UUID,
        title: String,
        alias: String?,
        plainText: String,
        ocrText: String?,
        visualTags: String?
    ) throws {
        let rowidStmt = try cachedPrepare(key: "fetchRowID", sql: "SELECT rowid FROM clipboard_items WHERE id = ? LIMIT 1;")
        defer {
            sqlite3_reset(rowidStmt)
            sqlite3_clear_bindings(rowidStmt)
        }
        bindText(rowidStmt, index: 1, value: id.uuidString)
        guard sqlite3_step(rowidStmt) == SQLITE_ROW else { return }
        let rowid = sqlite3_column_int64(rowidStmt, 0)

        let delFTS = try cachedPrepare(key: "deleteFTSRow", sql: "DELETE FROM clipboard_fts WHERE rowid = ?;")
        defer {
            sqlite3_reset(delFTS)
            sqlite3_clear_bindings(delFTS)
        }
        sqlite3_bind_int64(delFTS, 1, rowid)
        try stepDone(delFTS)

        let insFTS = try cachedPrepare(
            key: "insertFTSRow",
            sql: "INSERT INTO clipboard_fts (rowid, title, custom_alias, plain_text, ocr_text, visual_tags) VALUES (?, ?, ?, ?, ?, ?);"
        )
        defer {
            sqlite3_reset(insFTS)
            sqlite3_clear_bindings(insFTS)
        }
        sqlite3_bind_int64(insFTS, 1, rowid)
        bindText(insFTS, index: 2, value: title)
        bindOptionalText(insFTS, index: 3, value: alias)
        // Bound FTS payload to 64K chars so pathological multi-MB pastes stay instantaneous
        bindText(insFTS, index: 4, value: Self.makePreviewText(plainText, maxChars: 65_536))
        bindOptionalText(insFTS, index: 5, value: ocrText.map { Self.makePreviewText($0, maxChars: 32_768) })
        bindOptionalText(insFTS, index: 6, value: visualTags)
        try stepDone(insFTS)
    }

    private func syncFTSRow(forItemID id: UUID) throws {
        guard let hydrated = try fetchByID(id) else { return }
        try syncFTSRow(
            forItemID: id,
            title: hydrated.title,
            alias: hydrated.customAlias,
            plainText: hydrated.plainText,
            ocrText: hydrated.ocrText,
            visualTags: hydrated.visualTags
        )
    }

    private func rebuildFTSTable() throws {
        try execute("DELETE FROM clipboard_fts;")
        try execute("""
        INSERT INTO clipboard_fts (rowid, title, custom_alias, plain_text, ocr_text, visual_tags)
        SELECT i.rowid, i.title, i.custom_alias,
               substr(COALESCE(b.plain_text, i.preview_text), 1, 65536),
               substr(COALESCE(b.ocr_text, i.preview_ocr, i.ocr_text), 1, 32768),
               i.visual_tags
        FROM clipboard_items i
        LEFT JOIN clipboard_bodies b ON b.item_id = i.id;
        """)
    }

    private func decodeItem(
        from stmt: OpaquePointer,
        hasV2MetadataColumns: Bool,
        forceHydrated: Bool = false
    ) -> ClipboardItem? {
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
        let ocrText = columnText(stmt, index: 20)
        let visualTags = columnText(stmt, index: 21)
        let contentIndexedAt: Date? = sqlite3_column_type(stmt, 22) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 22))
        let contentIndexVersion = Int(sqlite3_column_int(stmt, 23))
        let customAlias = columnText(stmt, index: 24)
        let detectedQRPayload = columnText(stmt, index: 25)
        let isRemoteHandoff = sqlite3_column_int(stmt, 26) != 0

        let charCount: Int
        let lineCount: Int
        let hasExternalBody: Bool
        if hasV2MetadataColumns {
            let storedCharCount = Int(sqlite3_column_int(stmt, 27))
            let storedLineCount = Int(sqlite3_column_int(stmt, 28))
            let rawExternal = sqlite3_column_int(stmt, 29) != 0
            hasExternalBody = forceHydrated ? false : rawExternal
            charCount = (forceHydrated || storedCharCount <= 0) ? plainText.count : storedCharCount
            lineCount = (forceHydrated || storedLineCount <= 0) ? ClipboardItem.fastLineCount(of: plainText) : storedLineCount
        } else {
            charCount = plainText.count
            lineCount = ClipboardItem.fastLineCount(of: plainText)
            hasExternalBody = false
        }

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
            lastUsedAt: lastUsedAt,
            ocrText: ocrText,
            visualTags: visualTags,
            contentIndexedAt: contentIndexedAt,
            contentIndexVersion: contentIndexVersion,
            customAlias: customAlias,
            detectedQRPayload: detectedQRPayload,
            isRemoteHandoff: isRemoteHandoff,
            charCount: charCount,
            lineCount: lineCount,
            hasExternalBody: hasExternalBody
        )
    }

    private func cachedPrepare(key: String, sql: String) throws -> OpaquePointer {
        if let existing = cachedStatements[key] {
            sqlite3_reset(existing)
            sqlite3_clear_bindings(existing)
            return existing
        }
        let prepared = try prepare(sql)
        cachedStatements[key] = prepared
        return prepared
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

    private static let sharedJSONEncoder = JSONEncoder()
    private static let sharedJSONDecoder = JSONDecoder()

    private func encodeFilePaths(_ paths: [String]) -> String {
        guard !paths.isEmpty,
              let data = try? Self.sharedJSONEncoder.encode(paths),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    private func decodeFilePaths(_ json: String) -> [String] {
        // 95%+ of clipboard rows are non-file items with literal "[]"; skip UTF-8/JSONDecoder entirely.
        guard json.utf8.count > 2,
              json != "[]",
              let data = json.data(using: .utf8),
              let paths = try? Self.sharedJSONDecoder.decode([String].self, from: data) else {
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
