import Foundation
import HoldVCore
import SQLite3
import Testing

@Suite("SQLite v2 Cold/Hot Migration, FTS5 & Search Performance")
struct StorageV2AndPerformanceTests {

    private func makeTempDir(tag: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HoldV-V2Tests-\(tag)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func execRawSQL(_ db: OpaquePointer, _ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "rc=\(rc)"
            sqlite3_free(errMsg)
            throw NSError(domain: "RawSQL", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    @Test("Losslessly migrates legacy v1 SQLite database to v2 with .v1.bak, external bodies, and FTS5 intact")
    func migratesLegacyV1DatabaseToV2() throws {
        let dir = try makeTempDir(tag: "v1-migrate")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("history.sqlite")
        var rawDB: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &rawDB) == SQLITE_OK)
        guard let db = rawDB else { return }

        // Create authentic HoldV v1 schema (plain_text column, no clipboard_bodies/clipboard_fts, user_version = 1)
        try execRawSQL(db, """
        PRAGMA user_version = 1;
        CREATE TABLE clipboard_items (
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
            last_used_at REAL,
            ocr_text TEXT,
            visual_tags TEXT,
            content_indexed_at REAL,
            content_index_version INTEGER NOT NULL DEFAULT 0,
            custom_alias TEXT,
            detected_qr_payload TEXT,
            is_remote_handoff INTEGER NOT NULL DEFAULT 0
        );
        """)

        let shortID = UUID()
        let largeID = UUID()
        let ocrID = UUID()

        let largeBody = (0..<120).map { "Line \($0): Swift concurrency architecture note." }.joined(separator: "\n")
            + "\nDEEP_TAIL_MARKER_QUANTUM_7788\nEnd of document."
        let deepOCR = String(repeating: "Invoice header text block. ", count: 65) + "OCR_DEEP_NEEDLE_9921"
        let now = Date().timeIntervalSince1970

        func insertV1Item(
            id: UUID,
            hash: String,
            kind: String,
            plain: String,
            title: String,
            pinned: Int,
            ocr: String?,
            alias: String?,
            ts: Double
        ) throws {
            var stmt: OpaquePointer?
            let sql = """
            INSERT INTO clipboard_items (
                id, content_hash, kind, plain_text, title, byte_size, is_pinned,
                created_at, updated_at, ocr_text, custom_alias
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            #expect(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, id.uuidString, -1, transient)
            sqlite3_bind_text(stmt, 2, hash, -1, transient)
            sqlite3_bind_text(stmt, 3, kind, -1, transient)
            sqlite3_bind_text(stmt, 4, plain, -1, transient)
            sqlite3_bind_text(stmt, 5, title, -1, transient)
            sqlite3_bind_int64(stmt, 6, Int64(plain.utf8.count))
            sqlite3_bind_int(stmt, 7, Int32(pinned))
            sqlite3_bind_double(stmt, 8, ts)
            sqlite3_bind_double(stmt, 9, ts)
            if let ocr { sqlite3_bind_text(stmt, 10, ocr, -1, transient) } else { sqlite3_bind_null(stmt, 10) }
            if let alias { sqlite3_bind_text(stmt, 11, alias, -1, transient) } else { sqlite3_bind_null(stmt, 11) }
            #expect(sqlite3_step(stmt) == SQLITE_DONE)
        }

        try insertV1Item(
            id: shortID,
            hash: "h-short",
            kind: "text",
            plain: "Short note",
            title: "Short note",
            pinned: 0,
            ocr: nil,
            alias: nil,
            ts: now - 30
        )
        try insertV1Item(
            id: largeID,
            hash: "h-large",
            kind: "text",
            plain: largeBody,
            title: "Line 0: Swift concurrency architecture note.",
            pinned: 0,
            ocr: nil,
            alias: nil,
            ts: now - 10
        )
        try insertV1Item(
            id: ocrID,
            hash: "h-ocr",
            kind: "image",
            plain: "Image 1024x768",
            title: "Image 1024x768",
            pinned: 1,
            ocr: deepOCR,
            alias: "发票截图",
            ts: now - 20
        )

        sqlite3_close(db)

        // Open via ClipboardRepository -> triggers automatic transactional v1 -> v2 migration
        let repo = try ClipboardRepository(baseDirectoryURL: dir)

        // 1. Pre-migration safety backup exists
        let backupURL = dir.appendingPathComponent("history.sqlite.v1.bak")
        #expect(FileManager.default.fileExists(atPath: backupURL.path))

        // 2. All 3 items loaded with compact hot preview + exact charCount / lineCount
        let hotItems = try repo.fetchAll()
        #expect(hotItems.count == 3)

        let hotShort = try #require(hotItems.first { $0.id == shortID })
        #expect(hotShort.hasExternalBody == false)
        #expect(hotShort.plainText == "Short note")
        #expect(hotShort.charCount == 10)

        let hotLarge = try #require(hotItems.first { $0.id == largeID })
        #expect(hotLarge.hasExternalBody == true)
        #expect(hotLarge.plainText.count == SQLiteStore.inlinePreviewCharacterLimit)
        #expect(hotLarge.charCount == largeBody.count)
        #expect(hotLarge.lineCount == ClipboardItem.fastLineCount(of: largeBody))

        let hotOCR = try #require(hotItems.first { $0.id == ocrID })
        #expect(hotOCR.isPinned == true)
        #expect(hotOCR.customAlias == "发票截图")
        #expect(hotOCR.hasExternalBody == true)
        #expect((hotOCR.ocrText?.count ?? 0) == SQLiteStore.inlineOCRPreviewCharacterLimit)

        // 3. Lazy hydration restores 100% byte-identical text & OCR
        let hydratedLarge = repo.hydrateItem(hotLarge)
        #expect(hydratedLarge.hasExternalBody == false)
        #expect(hydratedLarge.plainText == largeBody)

        let hydratedOCR = repo.hydrateItem(hotOCR)
        #expect(hydratedOCR.hasExternalBody == false)
        #expect(hydratedOCR.ocrText == deepOCR)

        // 4. FTS5 trigram search finds deep tail needles past the 2KB preview boundary
        let ftsBodyHits = repo.searchFTS(query: "QUANTUM_7788")
        #expect(ftsBodyHits.contains(largeID))

        let ftsOCRHits = repo.searchFTS(query: "OCR_DEEP_NEEDLE_9921")
        #expect(ftsOCRHits.contains(ocrID))

        // 5. FuzzySearchEngine combines Bloom + FTS5 candidates seamlessly
        let index = ClipboardSearchIndex(items: hotItems)
        let mergedHits = FuzzySearchEngine.search(
            index: index,
            query: "QUANTUM_7788",
            category: .all,
            ftsCandidateIDs: Set(ftsBodyHits)
        )
        #expect(mergedHits.map(\.item.id).contains(largeID))

        // 6. Re-opening an already-v2 DB is idempotent and preserves all rows
        let repo2 = try ClipboardRepository(baseDirectoryURL: dir)
        let reopened = try repo2.fetchAll()
        #expect(reopened.count == 3)
        #expect(repo2.hydrateItem(try #require(reopened.first { $0.id == largeID })).plainText == largeBody)
    }

    @Test("Bloom filter, incremental prefix cache, allowedIDs, and Top-K match exact search across 2,000 items")
    func searchScalabilityAndExactness() {
        let baseDate = Date()
        var items: [ClipboardItem] = []
        items.reserveCapacity(2000)

        for i in 0..<2000 {
            let text: String
            let kind: ContentKind
            if i % 40 == 0 {
                text = "func renderSwiftUIGlassPanel_\(i)() { print(\"HoldV 120Hz\") }"
                kind = .code
            } else if i % 25 == 0 {
                text = "项目进度周报 #\(i) — 性能优化与 SQLite 升级"
                kind = .text
            } else {
                text = "Clipboard entry #\(i) payload alpha beta gamma \(i * 7)"
                kind = .text
            }
            items.append(ClipboardItem(
                contentHash: "hash-\(i)",
                kind: kind,
                plainText: text,
                title: ContentClassifier.makeTitle(forText: text),
                byteSize: Int64(text.utf8.count),
                isPinned: i < 5,
                useCount: i % 7,
                createdAt: baseDate.addingTimeInterval(Double(-i)),
                updatedAt: baseDate.addingTimeInterval(Double(-i))
            ))
        }

        let index = ClipboardSearchIndex(items: items)

        // Progressive typing + backspace verifies prefix narrowing cache exactness
        for q in ["sw", "swi", "swif", "swift", "swiftui", "swif", "性能"] {
            let indexed = FuzzySearchEngine.search(index: index, query: q, category: .all)
            let direct = FuzzySearchEngine.search(items: items, query: q, category: .all)
            #expect(indexed.map(\.item.id) == direct.map(\.item.id))
        }

        // Top-K matches exact prefix of full sort
        let fullAlpha = FuzzySearchEngine.search(index: index, query: "alpha", category: .all)
        let top25Alpha = FuzzySearchEngine.search(index: index, query: "alpha", category: .all, limit: 25)
        #expect(fullAlpha.count > 100)
        #expect(top25Alpha.count == 25)
        #expect(top25Alpha.map(\.item.id) == Array(fullAlpha.prefix(25).map(\.item.id)))

        // Collection allowedIDs mask avoids rebuilding index while matching exact subset
        let subsetIDs = Set(items.prefix(120).map(\.id))
        let scoped = FuzzySearchEngine.search(index: index, query: "swift", category: .all, allowedIDs: subsetIDs)
        let expectedScoped = FuzzySearchEngine.search(items: Array(items.prefix(120)), query: "swift", category: .all)
        #expect(scoped.map(\.item.id) == expectedScoped.map(\.item.id))
    }

    @Test("makeTitle early-stop handles huge documents cleanly")
    func titleEarlyStopHandlesHugeDocuments() {
        let huge = (0..<20_000).map { "Log line \($0) payload text" }.joined(separator: "\n")
        let title = ContentClassifier.makeTitle(forText: huge)
        #expect(title.hasPrefix("Log line 0 payload text ↵ Log line 1 payload text ↵ Log line 2 payload text"))
    }
}
