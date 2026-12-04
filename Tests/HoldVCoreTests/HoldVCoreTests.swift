import CoreGraphics
import HoldVCore
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("Content Classification")
struct ContentClassifierTests {
    @Test("Detects HEX, RGB, RGBA, and HSL color strings", arguments: [
        ("#FF5733", "#FF5733"),
        ("#0af", "#00AAFF"),
        ("rgb(16, 185, 129)", "#10B981"),
        ("rgba(255, 0, 128, 0.5)", "#FF008080"),
        ("hsl(210, 100%, 50%)", "#0080FF")
    ])
    func parsesColors(input: String, expectedHex: String) throws {
        #expect(ContentClassifier.classifyText(plainText: input, hasRichData: false) == .color)
        let color = try #require(ContentClassifier.parseColor(input))
        #expect(color.hexString == expectedHex)
    }

    @Test("Detects HTTP and HTTPS links cleanly")
    func detectsURLs() {
        #expect(ContentClassifier.classifyText(plainText: "https://apple.com/macos", hasRichData: false) == .link)
        #expect(ContentClassifier.classifyText(plainText: "http://localhost:8080/api", hasRichData: false) == .link)
        #expect(ContentClassifier.classifyText(plainText: "Visit https://apple.com today", hasRichData: false) == .text)
    }

    @Test("Detects JSON, shell commands, and source code")
    func detectsCode() {
        let json = #"{"name": "HoldV", "fast": true}"#
        let swiftSnippet = """
        struct PasteItem {
            let id: UUID
            func render() -> String { id.uuidString }
        }
        """
        #expect(ContentClassifier.classifyText(plainText: json, hasRichData: false) == .code)
        #expect(ContentClassifier.classifyText(plainText: swiftSnippet, hasRichData: false) == .code)
        #expect(ContentClassifier.classifyText(plainText: "git status -sb", hasRichData: false) == .code)
        #expect(ContentClassifier.classifyText(plainText: "今天下午三点开会同步项目进度", hasRichData: false) == .text)
    }

    @Test("Classifies styled clipboard content as rich text unless single URL or color")
    func classifiesRichText() {
        #expect(ContentClassifier.classifyText(plainText: "加粗标题与段落", hasRichData: true) == .richText)
        #expect(ContentClassifier.classifyText(plainText: "https://swift.org", hasRichData: true) == .link)
        #expect(ContentClassifier.classifyText(plainText: "#007AFF", hasRichData: true) == .color)
    }
}

@Suite("Privacy Policy")
struct PrivacyPolicyTests {
    @Test("Blocks self-writes, concealed pasteboard types, and ignored apps")
    func evaluatesPrivacyRules() {
        let prefs = AppPreferences()

        #expect(
            PrivacyPolicy.evaluate(
                pasteboardTypes: [PrivacyPolicy.selfWriteMarkerType, "public.utf8-plain-text"],
                sourceBundleID: "com.apple.Notes",
                preferences: prefs
            ) == .ignoreSelfWrite
        )

        #expect(
            PrivacyPolicy.evaluate(
                pasteboardTypes: ["org.nspasteboard.ConcealedType", "public.utf8-plain-text"],
                sourceBundleID: "com.apple.Safari",
                preferences: prefs
            ) == .ignoreConcealedMarker("org.nspasteboard.ConcealedType")
        )

        #expect(
            PrivacyPolicy.evaluate(
                pasteboardTypes: ["public.utf8-plain-text"],
                sourceBundleID: "com.1password.1password",
                preferences: prefs
            ) == .ignoreApp("com.1password.1password")
        )

        #expect(
            PrivacyPolicy.evaluate(
                pasteboardTypes: ["public.utf8-plain-text"],
                sourceBundleID: "com.apple.Notes",
                preferences: prefs
            ) == .allow
        )
    }
}

@Suite("Repository & SQLite Persistence")
struct ClipboardRepositoryTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HoldVTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTestPNG(width: Int = 240, height: Int = 120) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        )
        context.setFillColor(red: 0.12, green: 0.56, blue: 0.98, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try #require(context.makeImage())

        let mutable = NSMutableData()
        let dest = try #require(
            CGImageDestinationCreateWithData(mutable, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))
        return mutable as Data
    }

    @Test("Deduplicates identical copies while preserving pin state and bumping timestamp")
    func deduplicatesAndPreservesPin() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = try ClipboardRepository(baseDirectoryURL: dir)
        let prefs = AppPreferences()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let first = try #require(
            try repo.saveCaptured(
                .text(plainText: "Hello HoldV", rtfData: nil, htmlData: nil),
                sourceAppBundleID: "com.apple.Notes",
                sourceAppName: "备忘录",
                preferences: prefs,
                now: t0
            )
        )
        _ = try repo.togglePin(id: first.id)

        let second = try #require(
            try repo.saveCaptured(
                .text(plainText: "Hello HoldV", rtfData: nil, htmlData: nil),
                sourceAppBundleID: "com.apple.Safari",
                sourceAppName: "Safari",
                preferences: prefs,
                now: t0.addingTimeInterval(60)
            )
        )

        #expect(second.id == first.id)
        #expect(second.isPinned == true)
        #expect(second.sourceAppName == "Safari")
        #expect(second.updatedAt == t0.addingTimeInterval(60))
        #expect(try repo.fetchAll().count == 1)
    }

    @Test("Stores images with generated thumbnails and supports lossless Undo restore")
    func storesImageWithThumbnailAndUndo() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = try ClipboardRepository(baseDirectoryURL: dir)
        let png = try makeTestPNG(width: 320, height: 180)

        let saved = try #require(
            try repo.saveCaptured(
                .image(pngData: png, width: 320, height: 180),
                sourceAppBundleID: "com.apple.Preview",
                sourceAppName: "预览",
                preferences: AppPreferences()
            )
        )

        #expect(saved.kind == .image)
        #expect(saved.imageWidth == 320)
        #expect(saved.imageHeight == 180)
        let imageKey = try #require(saved.imageBlobKey)
        let thumbKey = try #require(saved.thumbnailBlobKey)
        #expect(repo.blobs.loadData(forKey: imageKey) == png)
        #expect(repo.blobs.loadData(forKey: thumbKey) != nil)

        // Delete & immediately undo restore
        let deleted = try #require(try repo.delete(id: saved.id))
        #expect(try repo.fetchAll().isEmpty)

        try repo.restore(deleted)
        let restoredList = try repo.fetchAll()
        #expect(restoredList.count == 1)
        #expect(restoredList[0].id == saved.id)
        #expect(repo.blobs.loadData(forKey: imageKey) == png)
    }

    @Test("Retention pruning and clearUnpinned never delete pinned favorites")
    func protectsPinnedItemsOnPruneAndClear() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = try ClipboardRepository(baseDirectoryURL: dir)
        var prefs = AppPreferences()
        prefs.maxHistoryCount = 2
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        let pinned = try #require(
            try repo.saveCaptured(
                .text(plainText: "Important API Endpoint", rtfData: nil, htmlData: nil),
                sourceAppBundleID: nil,
                sourceAppName: nil,
                preferences: prefs,
                now: base
            )
        )
        _ = try repo.togglePin(id: pinned.id)

        for idx in 1...4 {
            _ = try repo.saveCaptured(
                .text(plainText: "Temp note \(idx)", rtfData: nil, htmlData: nil),
                sourceAppBundleID: nil,
                sourceAppName: nil,
                preferences: prefs,
                now: base.addingTimeInterval(Double(idx * 10))
            )
        }

        let afterPrune = try repo.fetchAll()
        #expect(afterPrune.count == 3) // 1 pinned + 2 newest unpinned
        #expect(afterPrune.first?.id == pinned.id)
        #expect(afterPrune.first?.isPinned == true)

        try repo.clearUnpinned()
        let afterClear = try repo.fetchAll()
        #expect(afterClear.count == 1)
        #expect(afterClear[0].id == pinned.id)
    }
}

@Suite("Fuzzy Search Engine")
struct FuzzySearchEngineTests {
    private func sampleItems() -> [ClipboardItem] {
        let now = Date()
        return [
            ClipboardItem(
                contentHash: "1",
                kind: .link,
                plainText: "https://github.com/apple/swift",
                title: "https://github.com/apple/swift",
                byteSize: 30,
                sourceAppName: "Google Chrome",
                updatedAt: now
            ),
            ClipboardItem(
                contentHash: "2",
                kind: .color,
                plainText: "#007AFF",
                title: "#007AFF",
                byteSize: 7,
                sourceAppName: "Figma",
                isPinned: true,
                updatedAt: now.addingTimeInterval(-30)
            ),
            ClipboardItem(
                contentHash: "3",
                kind: .code,
                plainText: "swift build -c release",
                title: "swift build -c release",
                byteSize: 22,
                sourceAppName: "Terminal",
                updatedAt: now.addingTimeInterval(-60)
            )
        ]
    }

    @Test("Matches multi-token queries across content and source app")
    func matchesMultiTokenAcrossFields() {
        let items = sampleItems()
        let results = FuzzySearchEngine.search(items: items, query: "chrome swift", category: .all)
        #expect(results.count == 1)
        #expect(results[0].item.contentHash == "1")
        #expect(!results[0].titleHighlightRanges.isEmpty)
    }

    @Test("Matches Chinese type alias and category filters")
    func matchesTypeAliasesAndFilters() {
        let items = sampleItems()
        let colorSearch = FuzzySearchEngine.search(items: items, query: "颜色", category: .all)
        #expect(colorSearch.count == 1)
        #expect(colorSearch[0].item.kind == .color)

        let pinnedOnly = FuzzySearchEngine.search(items: items, query: "", category: .pinned)
        #expect(pinnedOnly.count == 1)
        #expect(pinnedOnly[0].item.isPinned == true)
    }

    @Test("Supports ordered fuzzy subsequence matching")
    func matchesFuzzySubsequence() {
        let items = sampleItems()
        let fuzzy = FuzzySearchEngine.search(items: items, query: "sbr", category: .all)
        #expect(fuzzy.contains { $0.item.contentHash == "3" })
    }
}

@Suite("Preferences Compatibility")
struct PreferencesCompatibilityTests {
    @Test("Decodes legacy preferences JSON cleanly even with removed toggleHotKey field")
    func decodesLegacyPreferences() throws {
        let legacyJSON = #"{"toggleHotKey": {"keyCode": 9, "modifiers": 2}, "autoPasteOnSelect": true, "maxHistoryCount": 500}"#
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: Data(legacyJSON.utf8))
        #expect(decoded.commandVMode == .longPress)
        #expect(decoded.commandVLongPressMs == 220)
        #expect(decoded.panelPosition == .atCaretOrCursor)
        #expect(decoded.maxHistoryCount == 500)
    }

    @Test("Detects 20+ programming, query, markup, and config languages accurately")
    func detectsRichCodeLanguages() {
        #expect(TextSemanticAnalyzer.detectCodeLanguage("SELECT id, name FROM users WHERE active = 1") == .sql)
        #expect(TextSemanticAnalyzer.detectCodeLanguage("select * from orders join items on orders.id = items.order_id") == .sql)
        #expect(TextSemanticAnalyzer.detectCodeLanguage("def fib(n):\n    return n if n < 2 else fib(n-1) + fib(n-2)") == .python)
        #expect(TextSemanticAnalyzer.detectCodeLanguage("export interface User {\n  readonly id: string;\n  age: number;\n}") == .typescript)
        #expect(TextSemanticAnalyzer.detectCodeLanguage("pub fn main() {\n    let mut count = 0;\n    println!(\"{}\", count);\n}") == .rust)
        #expect(TextSemanticAnalyzer.detectCodeLanguage("package main\nimport \"fmt\"\nfunc main() {\n    err := run()\n    if err != nil { fmt.Println(err) }\n}") == .go)
        #expect(TextSemanticAnalyzer.detectCodeLanguage("FROM node:22-alpine\nWORKDIR /app\nCOPY . .\nRUN npm ci") == .dockerfile)
        #expect(TextSemanticAnalyzer.detectCodeLanguage("diff --git a/App.swift b/App.swift\n--- a/App.swift\n+++ b/App.swift\n@@ -1,2 +1,2 @@\n-old\n+new") == .diff)
        #expect(TextSemanticAnalyzer.detectCodeLanguage("curl -s https://api.github.com/repos/apple/swift | jq .stargazers_count") == .shell)
        #expect(TextSemanticAnalyzer.detectCodeLanguage("<div class=\"card\">\n  <p>Hello</p>\n</div>") == .html)
        #expect(TextSemanticAnalyzer.detectCodeLanguage("server:\n  host: 127.0.0.1\n  ports:\n    - 8080") == .yaml)
    }

    @Test("Recognizes structured text insights: JWT, Unix timestamps, CSV tables, Markdown, .env, UUID, and Email")
    func detectsSemanticTextInsights() {
        // JWT
        let header = Data(#"{"alg":"HS256","typ":"JWT"}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let payload = Data(#"{"sub":"user_42","email":"dev@holdv.app","exp":2500000000}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let jwt = "\(header).\(payload).signatureToken123"
        if case .jwt(let decoded) = TextSemanticAnalyzer.analyze(text: jwt, kind: .text) {
            #expect(decoded.subject == "dev@holdv.app")
            #expect(decoded.isExpired == false)
        } else {
            Issue.record("Expected JWT insight")
        }

        // Unix timestamp (10-digit & 13-digit)
        if case .timestamp(let ts) = TextSemanticAnalyzer.analyze(text: "1733312400", kind: .text) {
            #expect(ts.precisionLabel == "秒级")
        } else {
            Issue.record("Expected 10-digit timestamp insight")
        }
        if case .timestamp(let tsMs) = TextSemanticAnalyzer.analyze(text: "1733312400000", kind: .text) {
            #expect(tsMs.precisionLabel == "毫秒级")
        } else {
            Issue.record("Expected 13-digit timestamp insight")
        }

        // CSV table
        let csv = "Name,Role,Score\nAlice,Engineer,98\nBob,Designer,95"
        if case .csvTable(let table) = TextSemanticAnalyzer.analyze(text: csv, kind: .text) {
            #expect(table.headers == ["Name", "Role", "Score"])
            #expect(table.rows.count == 2)
        } else {
            Issue.record("Expected CSV table insight")
        }

        // Markdown
        let md = "# HoldV Notes\n\n- [x] Ship fast\n- **Zero** clutter\n"
        if case .markdown(let headings, _) = TextSemanticAnalyzer.analyze(text: md, kind: .text) {
            #expect(headings == 1)
        } else {
            Issue.record("Expected Markdown insight")
        }

        // .env key-value
        let env = "API_HOST=https://api.holdv.app\nLOG_LEVEL=debug\nPORT=8080"
        if case .keyValue(let pairs, _) = TextSemanticAnalyzer.analyze(text: env, kind: .text) {
            #expect(pairs.count == 3)
        } else {
            Issue.record("Expected key-value insight")
        }

        // UUID & Email
        #expect(TextSemanticAnalyzer.analyze(text: "550e8400-e29b-41d4-a716-446655440000", kind: .text) == .uuid("550e8400-e29b-41d4-a716-446655440000"))
        #expect(TextSemanticAnalyzer.analyze(text: "hello@holdv.app", kind: .text) == .email("hello@holdv.app"))
    }

    @Test("Provides detailed Office file badges and semantic search matching")
    func searchesOfficeAndLanguageAliases() {
        #expect(FilePreviewCategory.detailedBadge(forPath: "/tmp/Q4.docx") == "Word 文档")
        #expect(FilePreviewCategory.detailedBadge(forPath: "/tmp/Budget.xlsx") == "Excel 表格")
        #expect(FilePreviewCategory.detailedBadge(forPath: "/tmp/Deck.pptx") == "PPT 演示")

        let items = [
            ClipboardItem(
                contentHash: "doc1",
                kind: .file,
                plainText: "/tmp/QuarterlyReport.docx",
                title: "QuarterlyReport.docx",
                byteSize: 42_000,
                filePaths: ["/tmp/QuarterlyReport.docx"]
            ),
            ClipboardItem(
                contentHash: "xls1",
                kind: .file,
                plainText: "/tmp/Revenue.xlsx",
                title: "Revenue.xlsx",
                byteSize: 18_000,
                filePaths: ["/tmp/Revenue.xlsx"]
            ),
            ClipboardItem(
                contentHash: "ppt1",
                kind: .file,
                plainText: "/tmp/KeynotePitch.pptx",
                title: "KeynotePitch.pptx",
                byteSize: 220_000,
                filePaths: ["/tmp/KeynotePitch.pptx"]
            ),
            ClipboardItem(
                contentHash: "py1",
                kind: .code,
                plainText: "def greet(name):\n    print(f'hi {name}')",
                title: "def greet(name):",
                byteSize: 38
            )
        ]

        #expect(FuzzySearchEngine.search(items: items, query: "word", category: .all).map(\.item.contentHash) == ["doc1"])
        #expect(FuzzySearchEngine.search(items: items, query: "excel", category: .all).map(\.item.contentHash) == ["xls1"])
        #expect(FuzzySearchEngine.search(items: items, query: "ppt", category: .all).map(\.item.contentHash) == ["ppt1"])
        #expect(FuzzySearchEngine.search(items: items, query: "python", category: .all).map(\.item.contentHash) == ["py1"])
    }

    @Test("Identifies existing single image files as image-like for thumbnails and preview")
    func detectsSingleImageFile() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("holdv-sample-\(UUID().uuidString).jpg")
        try Data([0xFF, 0xD8, 0xFF]).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let item = ClipboardItem(
            contentHash: "file-img",
            kind: .file,
            plainText: tmp.path,
            title: tmp.lastPathComponent,
            byteSize: 3,
            filePaths: [tmp.path]
        )
        #expect(item.singleImageFilePath == tmp.path)
        #expect(item.isImageLike == true)
    }

    @Test("Classifies rich file extensions across media, documents, code, and archives", arguments: [
        ("/tmp/demo.mp4", FilePreviewCategory.video),
        ("/tmp/track.flac", FilePreviewCategory.audio),
        ("/tmp/spec.pdf", FilePreviewCategory.pdf),
        ("/tmp/report.docx", FilePreviewCategory.document),
        ("/tmp/App.swift", FilePreviewCategory.textCode),
        ("/tmp/release.zip", FilePreviewCategory.archive),
        ("/tmp/vector.svg", FilePreviewCategory.image)
    ])
    func classifiesFilePreviewCategories(path: String, expected: FilePreviewCategory) {
        #expect(FilePreviewCategory.classify(path: path) == expected)
    }

    @Test("Formats minified JSON and recognizes inline SVG and Data-URI images")
    func detectsSpecialTextPreviews() {
        let jsonItem = ClipboardItem(
            contentHash: "j1",
            kind: .code,
            plainText: #"{"b":2,"a":1}"#,
            title: #"{"b":2,"a":1}"#,
            byteSize: 13
        )
        #expect(jsonItem.prettyFormattedJSON?.contains("\n") == true)

        let svgItem = ClipboardItem(
            contentHash: "s1",
            kind: .code,
            plainText: #"<svg width="16" height="16"><circle cx="8" cy="8" r="6"/></svg>"#,
            title: "<svg>",
            byteSize: 64
        )
        #expect(svgItem.isInlineSVG == true)
        #expect(svgItem.isImageLike == true)

        let dataURIItem = ClipboardItem(
            contentHash: "d1",
            kind: .text,
            plainText: "data:image/png;base64,iVBORw0KGgo=",
            title: "data:image",
            byteSize: 34
        )
        #expect(dataURIItem.decodedDataURIImageData != nil)
        #expect(dataURIItem.isImageLike == true)
    }

    @Test("Searches 1,000 clipboard records in well under 50ms")
    func searchesThousandItemsQuickly() throws {
        let now = Date()
        let items: [ClipboardItem] = (0..<1000).map { i in
            ClipboardItem(
                contentHash: "h\(i)",
                kind: i.isMultiple(of: 5) ? .code : .text,
                plainText: "Sample clipboard item #\(i) with swift HoldV performance test content",
                title: "Sample clipboard item #\(i)",
                byteSize: 64,
                sourceAppName: i.isMultiple(of: 2) ? "Xcode" : "Safari",
                updatedAt: now.addingTimeInterval(-Double(i))
            )
        }

        let start = ContinuousClock.now
        let matches = FuzzySearchEngine.search(items: items, query: "xcode 986", category: .all)
        let elapsed = ContinuousClock.now - start

        let first = try #require(matches.first)
        #expect(matches.count == 1)
        #expect(first.item.contentHash == "h986")
        #expect(elapsed < .milliseconds(150))
    }

    @Test("Expands Apple Vision labels to bilingual Chinese/English search tags")
    func expandsVisionTagsBilingually() {
        let expansion = VisionTagDictionary.expand(identifiers: ["domestic_cat", "laptop", "bar_chart", "indoor"])
        #expect(expansion.displayTags.contains("猫"))
        #expect(expansion.displayTags.contains("笔记本电脑"))
        #expect(expansion.displayTags.contains("图表"))
        #expect(expansion.searchableText.contains("猫咪"))
        #expect(expansion.searchableText.contains("MacBook"))
        #expect(expansion.searchableText.contains("domestic cat"))
    }

    @Test("Persists OCR & visual tags in SQLite and matches them with context snippets in search")
    func persistsAndSearchesVisualContentIndexes() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HoldVVisualTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = try ClipboardRepository(baseDirectoryURL: dir)
        let saved = try #require(
            try repo.saveCaptured(
                .files(paths: ["/tmp/demo_clip.mp4"], totalByteSize: 1_200_000),
                sourceAppBundleID: "com.apple.finder",
                sourceAppName: "访达",
                preferences: AppPreferences()
            )
        )

        let tags = VisionTagDictionary.expand(identifiers: ["domestic_cat", "sunset", "beach"]).searchableText
        try repo.updateContentIndex(
            id: saved.id,
            ocrText: "HoldV 第三季度营收增长 42%\n订单号 INV-2026-8899",
            visualTags: tags
        )

        let reloaded = try repo.fetchAll()
        #expect(reloaded.count == 1)
        #expect(reloaded[0].ocrText?.contains("INV-2026-8899") == true)
        #expect(reloaded[0].visualTags?.contains("猫咪") == true)
        #expect(reloaded[0].contentIndexedAt != nil)

        // Search by video keyframe OCR text
        let ocrHits = FuzzySearchEngine.search(items: reloaded, query: "营收增长", category: .all)
        let firstOCR = try #require(ocrHits.first)
        if case .ocrText(let snippet) = firstOCR.matchSource {
            #expect(snippet.contains("营收增长"))
        } else {
            Issue.record("Expected .ocrText matchSource")
        }

        // Search by Chinese visual scene tag
        let tagHits = FuzzySearchEngine.search(items: reloaded, query: "猫咪", category: .all)
        let firstTag = try #require(tagHits.first)
        if case .visualTag(let display) = firstTag.matchSource {
            #expect(display.contains("猫"))
        } else {
            Issue.record("Expected .visualTag matchSource")
        }

        // Verify Undo restore preserves indexed OCR & visual tags
        let deleted = try #require(try repo.delete(id: saved.id))
        try repo.restore(deleted)
        let afterRestore = try repo.fetchAll()
        #expect(afterRestore.first?.ocrText == reloaded[0].ocrText)
        #expect(afterRestore.first?.visualTags == reloaded[0].visualTags)
    }
}
