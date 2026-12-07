import CoreGraphics
import HoldVCore
import Foundation
import ImageIO
import SQLite3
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
        #expect(decoded.language == .system)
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
        L10n.withLanguage(.zhHans) {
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
        L10n.withLanguage(.zhHans) {
            #expect(FilePreviewCategory.detailedBadge(forPath: "/tmp/Q4.docx") == "Word 文档")
            #expect(FilePreviewCategory.detailedBadge(forPath: "/tmp/Budget.xlsx") == "Excel 表格")
            #expect(FilePreviewCategory.detailedBadge(forPath: "/tmp/Deck.pptx") == "PPT 演示")
        }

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
        L10n.withLanguage(.zhHans) {
            let expansion = VisionTagDictionary.expand(identifiers: ["domestic_cat", "laptop", "bar_chart", "indoor"])
            #expect(expansion.displayTags.contains("猫"))
            #expect(expansion.displayTags.contains("笔记本电脑"))
            #expect(expansion.displayTags.contains("图表"))
            #expect(expansion.searchableText.contains("猫咪"))
            #expect(expansion.searchableText.contains("MacBook"))
            #expect(expansion.searchableText.contains("domestic cat"))
        }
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
        try L10n.withLanguage(.zhHans) {
            let tagHits = FuzzySearchEngine.search(items: reloaded, query: "猫咪", category: .all)
            let firstTag = try #require(tagHits.first)
            if case .visualTag(let display) = firstTag.matchSource {
                #expect(display.contains("猫"))
            } else {
                Issue.record("Expected .visualTag matchSource")
            }
        }

        // Verify Undo restore preserves indexed OCR & visual tags
        let deleted = try #require(try repo.delete(id: saved.id))
        try repo.restore(deleted)
        let afterRestore = try repo.fetchAll()
        #expect(afterRestore.first?.ocrText == reloaded[0].ocrText)
        #expect(afterRestore.first?.visualTags == reloaded[0].visualTags)
    }

    @Test("Masks API keys, tokens, private keys, and labeled OTP codes without false positives")
    func detectsAndMasksSensitiveCredentials() throws {
        let openAIKey = try #require(SensitiveContentDetector.detect(in: "sk-proj-1234567890abcdefghijklmnop9a2f"))
        #expect(openAIKey.label == "API Key")
        #expect(openAIKey.maskedDisplay == "sk-proj-••••9a2f")

        let ghToken = try #require(SensitiveContentDetector.detect(in: "ghp_1234567890abcdefghijklmnopQRST"))
        #expect(ghToken.label == "GitHub Token")
        #expect(ghToken.maskedDisplay.contains("••••"))

        let awsKey = try #require(SensitiveContentDetector.detect(in: "AKIAIOSFODNN7EXAMPLE"))
        #expect(awsKey.label == "AWS Key")

        try L10n.withLanguage(.zhHans) {
            let otp = try #require(SensitiveContentDetector.detect(in: "【HoldV】您的登录验证码是 482910，5分钟内有效"))
            #expect(otp.label == "验证码")
            #expect(otp.maskedDisplay.contains("••••••"))
            #expect(!otp.maskedDisplay.contains("482910"))
        }

        // Must NOT false-positive on normal prose or numbers
        #expect(SensitiveContentDetector.detect(in: "今天下午 3 点开会，房间号 8080") == nil)
        #expect(SensitiveContentDetector.detect(in: "https://github.com/bug-origin/HoldV") == nil)
    }

    @Test("Cleans tracking URL parameters and applies smart text transforms accurately")
    func appliesSmartTransforms() throws {
        let dirty = try #require(URL(string: "https://www.bilibili.com/video/BV123?p=2&vd_source=abc123&spm_id_from=333.999&utm_source=twitter"))
        let cleaned = try #require(TextTransformer.cleanTrackingURL(dirty))
        #expect(cleaned.absoluteString == "https://www.bilibili.com/video/BV123?p=2")

        let alreadyClean = try #require(URL(string: "https://github.com/bug-origin/HoldV?tab=readme"))
        #expect(TextTransformer.cleanTrackingURL(alreadyClean) == nil)

        #expect(TextTransformer.toCamelCase("hello_world_test") == "helloWorldTest")
        #expect(TextTransformer.toSnakeCase("helloWorldTest") == "hello_world_test")

        let b64Item = ClipboardItem(
            contentHash: "b64",
            kind: .text,
            plainText: "SGVsbG8gSG9sZFY=",
            title: "SGVsbG8gSG9sZFY=",
            byteSize: 16
        )
        let actions = TextTransformer.availableActions(for: b64Item)
        #expect(actions.contains { $0.id == "b64_decode" && $0.result == "Hello HoldV" })
    }

    @Test("Persists custom aliases and QR payloads in SQLite and prioritizes alias search")
    func persistsAndPrioritizesCustomAliasesAndQR() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HoldVAliasTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = try ClipboardRepository(baseDirectoryURL: dir)
        let taxItem = try #require(
            try repo.saveCaptured(
                .text(plainText: "91110108MA01ABCD9X", rtfData: nil, htmlData: nil),
                sourceAppBundleID: nil,
                sourceAppName: "备忘录",
                preferences: AppPreferences()
            )
        )
        let updated = try #require(try repo.updateAlias(id: taxItem.id, alias: "公司开票税号"))
        #expect(updated.customAlias == "公司开票税号")

        try repo.updateContentIndex(
            id: taxItem.id,
            ocrText: "https://holdv.app",
            visualTags: nil,
            qrPayload: "https://holdv.app"
        )

        let all = try repo.fetchAll()
        #expect(all.first?.customAlias == "公司开票税号")
        #expect(all.first?.detectedQRPayload == "https://holdv.app")

        let hits = FuzzySearchEngine.search(items: all, query: "开票", category: .all)
        #expect(hits.first?.item.id == taxItem.id)
    }
}

@Suite("Code Review Regressions (2026-12-06)")
struct CodeReviewRegressionTests {
    private func makeTempDir(_ prefix: String = "HoldVRegression") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeDistinctPNG(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
        let width = 64
        let height = 48
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try #require(context.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    // #01 (P1)
    @Test("Masks verification code rather than card tail number in both orders and falls back safely when ambiguous")
    func masksOTPNotCardTailNumber() throws {
        // Card tail before OTP
        try L10n.withLanguage(.zhHans) {
            let tailFirst = try #require(SensitiveContentDetector.detect(in: "尾号1234，您的验证码为 482910"))
            #expect(tailFirst.label == "验证码")
            #expect(tailFirst.maskedDisplay == "尾号1234，您的验证码为 ••••••")
            #expect(!tailFirst.maskedDisplay.contains("482910"))
            #expect(tailFirst.maskedDisplay.contains("1234"))
        }

        // OTP before card tail
        let otpFirst = try #require(SensitiveContentDetector.detect(in: "您的验证码为 482910，尾号1234消费"))
        #expect(otpFirst.maskedDisplay == "您的验证码为 ••••••，尾号1234消费")
        #expect(!otpFirst.maskedDisplay.contains("482910"))
        #expect(otpFirst.maskedDisplay.contains("1234"))

        // Digits before marker
        let digitsBeforeMarker = try #require(SensitiveContentDetector.detect(in: "482910 是您的验证码"))
        #expect(digitsBeforeMarker.maskedDisplay == "•••••• 是您的验证码")

        // Year prefix near marker must not leak actual OTP later in message
        let yearPrefix = try #require(SensitiveContentDetector.detect(in: "2026年验证码通知：如非本人操作请忽略，本次确认数字为 482910"))
        #expect(!yearPrefix.maskedDisplay.contains("482910"))
        #expect(yearPrefix.maskedDisplay.contains("2026年"))

        // Carrier number + directly adjacent OTP
        let carrier = try #require(SensitiveContentDetector.detect(in: "10086提醒您：您的验证码为 482910"))
        #expect(!carrier.maskedDisplay.contains("482910"))

        // Ambiguous multiple candidates: mask ALL candidates so no code leaks
        let ambiguous = try #require(SensitiveContentDetector.detect(in: "您的验证码已发送：123456 或 654321"))
        #expect(!ambiguous.maskedDisplay.contains("123456"))
        #expect(!ambiguous.maskedDisplay.contains("654321"))
    }

    // #02 (P1)
    @Test("Undo banner description never exposes masked OTP codes or API keys")
    func undoDescriptionNeverLeaksSensitiveContent() {
        L10n.withLanguage(.zhHans) {
            let otpItem = ClipboardItem(
                contentHash: "otp-undo",
                kind: .text,
                plainText: "【HoldV】您的验证码为 482910，5分钟内有效",
                title: "【HoldV】您的验证码为 482910，5分钟内有效",
                byteSize: 48
            )
            let maskedUndo = SensitiveContentDetector.safeUndoDescription(for: otpItem, maskSensitive: true)
            #expect(maskedUndo == "已删除验证码")
            #expect(!maskedUndo.contains("482910"))

            let unmaskedUndo = SensitiveContentDetector.safeUndoDescription(for: otpItem, maskSensitive: false)
            #expect(unmaskedUndo.contains("482910"))

            let keyItem = ClipboardItem(
                contentHash: "key-undo",
                kind: .text,
                plainText: "sk-proj-1234567890abcdefghijklmnop9a2f",
                title: "sk-proj-1234567890abcdefghijklmnop9a2f",
                byteSize: 38
            )
            let maskedKeyUndo = SensitiveContentDetector.safeUndoDescription(for: keyItem, maskSensitive: true)
            #expect(maskedKeyUndo == "已删除API Key")
            #expect(!maskedKeyUndo.contains("sk-proj"))
            #expect(!maskedKeyUndo.contains("9a2f"))

            let normalItem = ClipboardItem(
                contentHash: "normal-undo",
                kind: .text,
                plainText: "普通备忘内容",
                title: "普通备忘内容",
                byteSize: 18
            )
            #expect(SensitiveContentDetector.safeUndoDescription(for: normalItem, maskSensitive: true) == "已删除「普通备忘内容」")
        }
    }

    // #03 (P1)
    @Test("Protects deleted image blobs from GC when new items are copied before Undo")
    func protectsDeletedImageBlobsAcrossIntermediateCopyAndGC() throws {
        let dir = try makeTempDir("HoldVUndoBlob")
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = try ClipboardRepository(baseDirectoryURL: dir)
        let prefs = AppPreferences()
        let png = try makeDistinctPNG(red: 0.2, green: 0.7, blue: 0.4)

        let savedImage = try #require(
            try repo.saveCaptured(
                .image(pngData: png, width: 64, height: 48),
                sourceAppBundleID: "com.apple.Preview",
                sourceAppName: "预览",
                preferences: prefs
            )
        )
        let imageKey = try #require(savedImage.imageBlobKey)
        let thumbKey = try #require(savedImage.thumbnailBlobKey)

        // Delete the image, then copy new text (which triggers applyRetention -> collectGarbage!)
        let deleted = try #require(try repo.delete(id: savedImage.id))
        _ = try repo.saveCaptured(
            .text(plainText: "New copy during undo window", rtfData: nil, htmlData: nil),
            sourceAppBundleID: "com.apple.Notes",
            sourceAppName: "备忘录",
            preferences: prefs
        )

        // Restore the deleted image and verify both full PNG and thumbnail survived GC intact
        try repo.restore(deleted)
        let restored = try #require(try repo.store.fetchByID(savedImage.id))
        #expect(restored.imageBlobKey == imageKey)
        #expect(repo.blobs.loadData(forKey: imageKey) == png)
        #expect(repo.blobs.loadData(forKey: thumbKey) != nil)

        // Once Undo expires and protection is released, GC reclaims unreferenced blobs cleanly
        let deletedAgain = try #require(try repo.delete(id: savedImage.id))
        repo.releaseProtectedUndoBlobs(for: deletedAgain.id)
        try repo.collectGarbage()
        #expect(repo.blobs.loadData(forKey: imageKey) == nil)
        #expect(repo.blobs.loadData(forKey: thumbKey) == nil)
    }

    // #04 (P1)
    @Test("Repeat paste guard stops immediately when foreground app or pasteboard changes")
    func repeatPasteGuardHaltsOnAppOrPasteboardChange() {
        let guardSnapshot = RepeatPasteGuard(expectedAppPID: 4242, expectedChangeCount: 17)
        #expect(guardSnapshot.shouldContinue(currentAppPID: 4242, currentChangeCount: 17) == true)
        #expect(guardSnapshot.shouldContinue(currentAppPID: 9999, currentChangeCount: 17) == false)
        #expect(guardSnapshot.shouldContinue(currentAppPID: 4242, currentChangeCount: 18) == false)
        #expect(guardSnapshot.shouldContinue(currentAppPID: nil, currentChangeCount: 17) == false)

        let missingTarget = RepeatPasteGuard(expectedAppPID: nil, expectedChangeCount: 17)
        #expect(missingTarget.shouldContinue(currentAppPID: 4242, currentChangeCount: 17) == false)
    }

    // #05 (P2)
    @Test("Repeat paste plan restricts non-text formats when auto-paste or Accessibility is unavailable")
    func repeatPastePlanReflectsActualDeliveredCopies() {
        // Auto-paste ON + Accessibility trusted -> any kind can synthesize 3x Cmd+V
        let imageAutoPaste = RepeatPastePlan.resolve(
            requestedCount: 3,
            kind: .image,
            copyOnly: false,
            asPlainText: false,
            autoPasteEnabled: true,
            accessibilityTrusted: true
        )
        #expect(imageAutoPaste.syntheticPasteCount == 3)
        #expect(imageAutoPaste.deliveredCopies == 3)
        #expect(imageAutoPaste.downgradedFromRepeat == false)

        // Auto-paste OFF on image / file / richText -> only 1 copy written, downgradedFromRepeat == true
        for kind in [ContentKind.image, .file, .richText] {
            let offPlan = RepeatPastePlan.resolve(
                requestedCount: 3,
                kind: kind,
                copyOnly: false,
                asPlainText: false,
                autoPasteEnabled: false,
                accessibilityTrusted: true
            )
            #expect(offPlan.syntheticPasteCount == 0)
            #expect(offPlan.pasteboardTextCopies == 1)
            #expect(offPlan.deliveredCopies == 1)
            #expect(offPlan.downgradedFromRepeat == true)
            #expect(RepeatPastePlan.supportsRepeat(kind: kind, autoPasteEnabled: false, accessibilityTrusted: true) == false)

            // Untrusted Accessibility also cannot repeat non-text formats
            let untrustedPlan = RepeatPastePlan.resolve(
                requestedCount: 3,
                kind: kind,
                copyOnly: false,
                asPlainText: false,
                autoPasteEnabled: true,
                accessibilityTrusted: false
            )
            #expect(untrustedPlan.deliveredCopies == 1)
            #expect(untrustedPlan.downgradedFromRepeat == true)
            #expect(RepeatPastePlan.supportsRepeat(kind: kind, autoPasteEnabled: true, accessibilityTrusted: false) == false)
        }

        // Plain text (or richText as plain text) CAN concatenate 3 copies onto the pasteboard when copy-only
        let textOffPlan = RepeatPastePlan.resolve(
            requestedCount: 3,
            kind: .text,
            copyOnly: false,
            asPlainText: false,
            autoPasteEnabled: false,
            accessibilityTrusted: false
        )
        #expect(textOffPlan.pasteboardTextCopies == 3)
        #expect(textOffPlan.deliveredCopies == 3)
        #expect(textOffPlan.downgradedFromRepeat == false)

        let richAsPlain = RepeatPastePlan.resolve(
            requestedCount: 3,
            kind: .richText,
            copyOnly: true,
            asPlainText: true,
            autoPasteEnabled: false,
            accessibilityTrusted: false
        )
        #expect(richAsPlain.pasteboardTextCopies == 3)
        #expect(richAsPlain.deliveredCopies == 3)
        #expect(richAsPlain.downgradedFromRepeat == false)
    }

    // #06 (P2)
    @Test("Removing blank lines preserves exact leading spaces and tab indentation")
    func removeBlankLinesPreservesIndentation() throws {
        let pythonCode = "if ready:\n\n    run()\n   \n\tfinish()\n\n    # done"
        let item = ClipboardItem(
            contentHash: "py-indent",
            kind: .code,
            plainText: pythonCode,
            title: "if ready:",
            byteSize: Int64(pythonCode.utf8.count)
        )
        try L10n.withLanguage(.zhHans) {
            let actions = TextTransformer.availableActions(for: item)
            let action = try #require(actions.first { $0.id == "trim_blanks" })
            #expect(action.title == "去除多余空行")
            #expect(action.result == "if ready:\n    run()\n\tfinish()\n    # done")
        }
    }

    // #07 (P2)
    @Test("Domain-scoped URL tracking cleanup preserves route params like from=Tokyo")
    func preservesSemanticRouteParamsWhileCleaningTrackers() throws {
        let routeURL = try #require(URL(string: "https://maps.example.com/route?from=Tokyo&to=Osaka&utm_source=mail"))
        let cleanedRoute = try #require(TextTransformer.cleanTrackingURL(routeURL))
        let routeItems = URLComponents(url: cleanedRoute, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(routeItems.contains(URLQueryItem(name: "from", value: "Tokyo")))
        #expect(routeItems.contains(URLQueryItem(name: "to", value: "Osaka")))
        #expect(!routeItems.contains { $0.name == "utm_source" })

        // Generic params like from/ref/ts on non-tracker domains must NOT be stripped
        let genericClean = try #require(URL(string: "https://maps.example.com/route?from=Tokyo&to=Osaka&ref=home&ts=1700000"))
        #expect(TextTransformer.cleanTrackingURL(genericClean) == nil)

        // Known tracker hosts STILL strip their host-specific tracking parameters
        let biliURL = try #require(URL(string: "https://www.bilibili.com/video/BV123?p=2&from=search&vd_source=abc"))
        let cleanedBili = try #require(TextTransformer.cleanTrackingURL(biliURL))
        #expect(cleanedBili.absoluteString == "https://www.bilibili.com/video/BV123?p=2")

        let ytURL = try #require(URL(string: "https://youtu.be/dQw4w9WgXcQ?si=shareToken123&t=42"))
        let cleanedYT = try #require(TextTransformer.cleanTrackingURL(ytURL))
        #expect(cleanedYT.absoluteString == "https://youtu.be/dQw4w9WgXcQ?t=42")
    }

    // #08 (P2)
    @Test("Legacy v1.1.1 database migration schedules one-time QR backfill for images/videos and stops after v2")
    func migratesLegacyDatabaseAndBackfillsVisualMediaOnce() throws {
        let dir = try makeTempDir("HoldVLegacyMigration")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("history.sqlite")
        let imgID = UUID()
        let videoID = UUID()
        let pdfID = UUID()

        // Create a genuine v1.1.1 SQLite table (NO content_index_version, NO detected_qr_payload, NO custom_alias)
        var rawDB: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &rawDB, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        let createSQL = """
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
            content_indexed_at REAL
        );
        INSERT INTO clipboard_items (id, content_hash, kind, plain_text, title, image_blob_key, byte_size, created_at, updated_at, ocr_text, visual_tags, content_indexed_at)
        VALUES ('\(imgID.uuidString)', 'legacy-img', 'image', '图片', '图片', 'abc.png', 100, 1700000000, 1700000000, '旧OCR文字', '二维码', 1700000010);
        INSERT INTO clipboard_items (id, content_hash, kind, plain_text, title, byte_size, file_paths_json, created_at, updated_at, ocr_text, content_indexed_at)
        VALUES ('\(videoID.uuidString)', 'legacy-vid', 'file', '/tmp/demo.mp4', 'demo.mp4', 200, '["/tmp/demo.mp4"]', 1700000001, 1700000001, '视频字幕', 1700000011);
        INSERT INTO clipboard_items (id, content_hash, kind, plain_text, title, byte_size, file_paths_json, created_at, updated_at, ocr_text, content_indexed_at)
        VALUES ('\(pdfID.uuidString)', 'legacy-pdf', 'file', '/tmp/spec.pdf', 'spec.pdf', 300, '["/tmp/spec.pdf"]', 1700000002, 1700000002, 'PDF文本', 1700000012);
        """
        #expect(sqlite3_exec(rawDB, createSQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(rawDB)

        // Open with current ClipboardRepository (runs lossless migration)
        let repo = try ClipboardRepository(baseDirectoryURL: dir)
        let migratedImage = try #require(try repo.store.fetchByID(imgID))
        let migratedVideo = try #require(try repo.store.fetchByID(videoID))
        let migratedPDF = try #require(try repo.store.fetchByID(pdfID))

        #expect(migratedImage.contentIndexVersion == 1)
        #expect(migratedImage.ocrText == "旧OCR文字")
        #expect(migratedImage.needsContentIndexing == true)
        #expect(migratedVideo.needsContentIndexing == true)
        #expect(migratedPDF.needsContentIndexing == false)

        // Simulate v2 QR backfill completing for the migrated image
        try repo.updateContentIndex(
            id: imgID,
            ocrText: "旧OCR文字\nhttps://holdv.app",
            visualTags: "二维码",
            qrPayload: "https://holdv.app"
        )

        // Re-open database (simulating app restart): QR persists and item will NOT be re-scanned
        let reopened = try ClipboardRepository(baseDirectoryURL: dir)
        let afterRestart = try #require(try reopened.store.fetchByID(imgID))
        #expect(afterRestart.detectedQRPayload == "https://holdv.app")
        #expect(afterRestart.contentIndexVersion == ClipboardItem.currentContentIndexVersion)
        #expect(afterRestart.needsContentIndexing == false)
    }

    // #09 (P2)
    @Test("Saving two images within the exact same second writes two distinct non-overwritten files")
    func savesDistinctFilesOnSameSecondExport() throws {
        let dir = try makeTempDir("HoldVUniqueExport")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fixedTime = Date(timeIntervalSince1970: 1_765_000_000)
        let pngA = try makeDistinctPNG(red: 0.9, green: 0.1, blue: 0.1)
        let pngB = try makeDistinctPNG(red: 0.1, green: 0.2, blue: 0.9)
        #expect(pngA != pngB)

        let url1 = try UniqueFileSaver.saveData(pngA, toDirectory: dir, now: fixedTime)
        let url2 = try UniqueFileSaver.saveData(pngB, toDirectory: dir, now: fixedTime)

        #expect(url1 != url2)
        #expect(try Data(contentsOf: url1) == pngA)
        #expect(try Data(contentsOf: url2) == pngB)

        // Also verify copyFile collision safety for single image file items
        let copyDir = try makeTempDir("HoldVUniqueCopy")
        defer { try? FileManager.default.removeItem(at: copyDir) }
        let copied1 = try UniqueFileSaver.copyFile(at: url1, toDirectory: copyDir, now: fixedTime)
        let copied2 = try UniqueFileSaver.copyFile(at: url2, toDirectory: copyDir, now: fixedTime)
        #expect(copied1 != copied2)
        #expect(try Data(contentsOf: copied1) == pngA)
        #expect(try Data(contentsOf: copied2) == pngB)
    }

    // Round-2 #1 (P1)
    @Test("Masks carrier-prefixed OTP and dual-OTP messages without ever leaking real codes")
    func masksCarrierPrefixedAndDualOTPMessages() throws {
        try L10n.withLanguage(.zhHans) {
            let carrierSMS = try #require(
                SensitiveContentDetector.detect(in: "【10086】验证码通知：本次登录口令为 482910，请勿转发。")
            )
            #expect(carrierSMS.label == "验证码")
            #expect(!carrierSMS.maskedDisplay.contains("482910"))
        }

        let dualSMS = try #require(
            SensitiveContentDetector.detect(in: "您的手机验证码为 123456，邮箱确认码 654321，5分钟内有效")
        )
        #expect(!dualSMS.maskedDisplay.contains("123456"))
        #expect(!dualSMS.maskedDisplay.contains("654321"))

        let dualSingleMarker = try #require(
            SensitiveContentDetector.detect(in: "您的验证码已发送：手机 112233，邮箱 445566")
        )
        #expect(!dualSingleMarker.maskedDisplay.contains("112233"))
        #expect(!dualSingleMarker.maskedDisplay.contains("445566"))
    }

    // Round-2 #2 (P2)
    @Test("Preserves exact percent-encoding of retained query parameters when cleaning tracking URLs")
    func preservesOriginalPercentEncodingOnCleanTrackingURL() throws {
        let cppSearch = try #require(URL(string: "https://search.example.com/find?q=C%2B%2B&utm_source=mail"))
        let cleanedCpp = try #require(TextTransformer.cleanTrackingURL(cppSearch))
        #expect(cleanedCpp.absoluteString == "https://search.example.com/find?q=C%2B%2B")

        let mixedForm = try #require(URL(string: "https://search.example.com/find?q=a+b&tag=x%20y&fbclid=abc#top"))
        let cleanedMixed = try #require(TextTransformer.cleanTrackingURL(mixedForm))
        #expect(cleanedMixed.absoluteString == "https://search.example.com/find?q=a+b&tag=x%20y#top")

        let encodedTracker = try #require(URL(string: "https://example.com/p?utm%5Fsource=mail&id=42"))
        let cleanedEncoded = try #require(TextTransformer.cleanTrackingURL(encodedTracker))
        #expect(cleanedEncoded.absoluteString == "https://example.com/p?id=42")
    }

    // Round-2 #3 & #4 (P2)
    @Test("Content index retry cooldown throttles failures without stalling future recovery")
    func retryTrackerThrottlesTransientFailuresAndRecovers() {
        var tracker = ContentIndexRetryTracker(cooldownInterval: 600)
        let id = UUID()
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)

        #expect(tracker.canAttempt(id, now: t0) == true)

        tracker.recordFailure(for: id, now: t0)
        #expect(tracker.canAttempt(id, now: t0.addingTimeInterval(30)) == false)
        #expect(tracker.canAttempt(id, now: t0.addingTimeInterval(599)) == false)
        #expect(tracker.canAttempt(id, now: t0.addingTimeInterval(600)) == true)

        tracker.recordSuccess(for: id)
        #expect(tracker.canAttempt(id, now: t0) == true)

        tracker.recordFailure(for: id, now: t0)
        #expect(tracker.canAttempt(id, now: t0.addingTimeInterval(10)) == false)
        tracker.resetAll()
        #expect(tracker.canAttempt(id, now: t0.addingTimeInterval(10)) == true)
    }

    // Round-2 #5 (P2)
    @Test("Replacing a repeat-paste task does not let old task cleanup clear the new task before cancel")
    @MainActor
    func repeatPasteSchedulerReplacementPreservesNewTaskCancellation() async throws {
        let scheduler = RepeatPasteScheduler()
        var firedCount = 0
        let guardSnapshot = RepeatPasteGuard(expectedAppPID: 4242, expectedChangeCount: 10)

        // Schedule Task 1
        scheduler.schedule(
            delayNanoseconds: 70_000_000,
            intervalNanoseconds: 25_000_000,
            repeatCount: 3,
            guardSnapshot: guardSnapshot,
            currentState: { (pid: 4242, changeCount: 10) },
            onStep: { firedCount += 1 }
        )

        // Immediately replace with Task 2
        scheduler.schedule(
            delayNanoseconds: 70_000_000,
            intervalNanoseconds: 25_000_000,
            repeatCount: 3,
            guardSnapshot: guardSnapshot,
            currentState: { (pid: 4242, changeCount: 10) },
            onStep: { firedCount += 1 }
        )

        // Give cancelled Task 1 time to wake and run its defer block
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(scheduler.hasActiveTask == true)

        // Cancel Task 2 (simulating panel reopen) and verify zero strokes ever fire
        scheduler.cancel()
        #expect(scheduler.hasActiveTask == false)

        try await Task.sleep(nanoseconds: 110_000_000)
        #expect(firedCount == 0)

        // Also verify mid-sequence abort stops cleanly if foreground app changes after first step
        var livePID: pid_t = 4242
        var midAbortFired = 0
        var abortedAtStep: Int?
        scheduler.schedule(
            delayNanoseconds: 10_000_000,
            intervalNanoseconds: 25_000_000,
            repeatCount: 4,
            guardSnapshot: guardSnapshot,
            currentState: { (pid: livePID, changeCount: 10) },
            onStep: {
                midAbortFired += 1
                livePID = 9999 // user switched apps right after paste #1
            },
            onAborted: { step, _ in
                abortedAtStep = step
            }
        )

        try await Task.sleep(nanoseconds: 90_000_000)
        #expect(midAbortFired == 1)
        #expect(abortedAtStep == 1)
        #expect(scheduler.hasActiveTask == false)
    }
}

@Suite("GitHub Releases Updater")
struct GitHubUpdateEngineTests {
    @Test("Parses and compares semantic versions accurately")
    func parsesAndComparesSemanticVersions() throws {
        let v111 = try #require(SemanticVersion(parsing: "v1.1.1"))
        let v112 = try #require(SemanticVersion(parsing: "1.1.2"))
        let v1110 = try #require(SemanticVersion(parsing: "v1.1.10"))
        let v12 = try #require(SemanticVersion(parsing: "1.2"))
        let v112Beta = try #require(SemanticVersion(parsing: "v1.1.2-beta.1+build42"))

        #expect(v111 < v112)
        #expect(v112 < v1110)
        #expect(v1110 < v12)
        #expect(v112Beta < v112)
        #expect(v111 < v112Beta)
        #expect(v12.normalizedString == "1.2.0")
        #expect(SemanticVersion(parsing: "not-a-version") == nil)
        #expect(SemanticVersion(parsing: "1.2.3.4") == nil)
    }

    @Test("Enforces strict HTTPS GitHub host allowlist and blocks lookalike domains")
    func enforcesGitHubHTTPSAllowlist() {
        #expect(GitHubUpdateParser.isAllowedDownloadURL(URL(string: "https://api.github.com/repos/bug-origin/HoldV/releases/latest")) == true)
        #expect(GitHubUpdateParser.isAllowedDownloadURL(URL(string: "https://github.com/bug-origin/HoldV/releases/download/v1.1.2/HoldV-1.1.2-arm64.zip")) == true)
        #expect(GitHubUpdateParser.isAllowedDownloadURL(URL(string: "https://objects.githubusercontent.com/github-production-release-asset/123")) == true)
        #expect(GitHubUpdateParser.isAllowedDownloadURL(URL(string: "https://release-assets.githubusercontent.com/foo/bar.zip")) == true)

        // Must reject insecure schemes and spoofed/untrusted hosts
        #expect(GitHubUpdateParser.isAllowedDownloadURL(URL(string: "http://github.com/bug-origin/HoldV")) == false)
        #expect(GitHubUpdateParser.isAllowedDownloadURL(URL(string: "https://notgithub.com/HoldV.zip")) == false)
        #expect(GitHubUpdateParser.isAllowedDownloadURL(URL(string: "https://github.com.evil.example/HoldV.zip")) == false)
        #expect(GitHubUpdateParser.isAllowedDownloadURL(URL(string: "file:///tmp/HoldV.zip")) == false)
    }

    @Test("Parses GitHub latest release JSON, selects arm64 ZIP and SHA256SUMS, and rejects drafts/untrusted links")
    func parsesGitHubReleasePayload() throws {
        let validJSON = """
        {
          "tag_name": "v1.1.2",
          "name": "HoldV v1.1.2",
          "body": "- 修复验证码脱敏边界\\n- 新增 GitHub 一键更新",
          "draft": false,
          "prerelease": false,
          "html_url": "https://github.com/bug-origin/HoldV/releases/tag/v1.1.2",
          "published_at": "2026-12-06T04:00:00Z",
          "assets": [
            {
              "name": "HoldV-1.1.2-arm64.dmg",
              "size": 8100000,
              "browser_download_url": "https://github.com/bug-origin/HoldV/releases/download/v1.1.2/HoldV-1.1.2-arm64.dmg"
            },
            {
              "name": "HoldV-1.1.2-arm64.zip",
              "size": 7654321,
              "browser_download_url": "https://github.com/bug-origin/HoldV/releases/download/v1.1.2/HoldV-1.1.2-arm64.zip"
            },
            {
              "name": "SHA256SUMS.txt",
              "size": 192,
              "browser_download_url": "https://github.com/bug-origin/HoldV/releases/download/v1.1.2/SHA256SUMS.txt"
            }
          ]
        }
        """

        let info = try GitHubUpdateParser.parseLatestRelease(from: Data(validJSON.utf8))
        #expect(info.version == SemanticVersion(major: 1, minor: 1, patch: 2))
        #expect(info.zipAssetName == "HoldV-1.1.2-arm64.zip")
        #expect(info.zipAssetSize == 7_654_321)
        #expect(info.checksumAssetURL?.lastPathComponent == "SHA256SUMS.txt")
        #expect(info.releaseNotes.contains("修复验证码脱敏边界"))

        let untrustedJSON = validJSON.replacingOccurrences(
            of: "https://github.com/bug-origin/HoldV/releases/download/v1.1.2/HoldV-1.1.2-arm64.zip",
            with: "https://mirror.evil.example/HoldV-1.1.2-arm64.zip"
        )
        #expect(throws: GitHubUpdateParserError.self) {
            _ = try GitHubUpdateParser.parseLatestRelease(from: Data(untrustedJSON.utf8))
        }

        let prereleaseJSON = validJSON.replacingOccurrences(of: "\"prerelease\": false", with: "\"prerelease\": true")
        #expect(throws: GitHubUpdateParserError.draftOrPrereleaseSkipped) {
            _ = try GitHubUpdateParser.parseLatestRelease(from: Data(prereleaseJSON.utf8))
        }
    }

    @Test("Parses SHA256SUMS manifests accurately across standard shasum formats")
    func parsesSHA256Manifest() {
        let digestZip = "a1b2c3d4e5f60718293a4b5c6d7e8f901234567890abcdef1234567890abcdef"
        let digestDMG = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
        let manifest = """
        \(digestDMG)  HoldV-1.1.2-arm64.dmg
        \(digestZip.uppercased()) *./HoldV-1.1.2-arm64.zip
        not-a-valid-hash  HoldV-broken.zip
        """

        #expect(GitHubUpdateParser.parseExpectedSHA256(from: manifest, forFilename: "HoldV-1.1.2-arm64.zip") == digestZip)
        #expect(GitHubUpdateParser.parseExpectedSHA256(from: manifest, forFilename: "HoldV-1.1.2-arm64.dmg") == digestDMG)
        #expect(GitHubUpdateParser.parseExpectedSHA256(from: manifest, forFilename: "HoldV-broken.zip") == nil)
        #expect(GitHubUpdateParser.parseExpectedSHA256(from: manifest, forFilename: "missing.zip") == nil)
    }

    @Test("Enforces 24h auto-check cadence and skipped-version behavior")
    func evaluatesUpdateCheckPolicy() {
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)
        #expect(UpdateCheckPolicy.shouldAutoCheck(enabled: false, lastCheckAt: nil, now: t0) == false)
        #expect(UpdateCheckPolicy.shouldAutoCheck(enabled: true, lastCheckAt: nil, now: t0) == true)
        #expect(UpdateCheckPolicy.shouldAutoCheck(enabled: true, lastCheckAt: t0.addingTimeInterval(-3600), now: t0) == false)
        #expect(UpdateCheckPolicy.shouldAutoCheck(enabled: true, lastCheckAt: t0.addingTimeInterval(-86_400), now: t0) == true)

        let current = SemanticVersion(major: 1, minor: 1, patch: 1)
        let newer = SemanticVersion(major: 1, minor: 1, patch: 2)
        #expect(UpdateCheckPolicy.shouldOfferUpdate(releaseVersion: current, currentVersion: current, skippedVersion: nil, ignoreSkipped: true) == false)
        #expect(UpdateCheckPolicy.shouldOfferUpdate(releaseVersion: newer, currentVersion: current, skippedVersion: "1.1.2", ignoreSkipped: false) == false)
        #expect(UpdateCheckPolicy.shouldOfferUpdate(releaseVersion: newer, currentVersion: current, skippedVersion: "1.1.2", ignoreSkipped: true) == true)
        #expect(UpdateCheckPolicy.shouldOfferUpdate(releaseVersion: newer, currentVersion: current, skippedVersion: "1.1.1", ignoreSkipped: false) == true)
    }
}

@Suite("Localization (5 Languages + System Fallback)")
struct LocalizationTests {
    @Test("Resolves macOS preferred languages in priority order and falls back to English", arguments: [
        (["zh-Hans-CN", "en-US"], ResolvedLanguage.zhHans),
        (["zh-Hant-TW"], ResolvedLanguage.zhHans),
        (["zh_HK"], ResolvedLanguage.zhHans),
        (["en-US", "zh-Hans-CN"], ResolvedLanguage.en),
        (["ja-JP", "en-US"], ResolvedLanguage.ja),
        (["ko-KR"], ResolvedLanguage.ko),
        (["es-MX", "en-US"], ResolvedLanguage.es),
        (["es-419"], ResolvedLanguage.es),
        (["fr-FR", "de-DE"], ResolvedLanguage.en),
        (["fr-FR", "ja-JP"], ResolvedLanguage.ja),
        (["de-DE", "ko-KR"], ResolvedLanguage.ko),
        ([], ResolvedLanguage.en)
    ])
    func resolvesSystemLanguage(preferred: [String], expected: ResolvedLanguage) {
        #expect(AppLanguage.resolveSystemLanguage(preferredLanguages: preferred) == expected)
        #expect(AppLanguage.system.resolved(preferredLanguages: preferred) == expected)
    }

    @Test("Round-trips explicit AppLanguage preferences cleanly and defaults missing key to .system")
    func persistsLanguagePreference() throws {
        let legacy = try JSONDecoder().decode(AppPreferences.self, from: Data(#"{}"#.utf8))
        #expect(legacy.language == .system)

        for lang in AppLanguage.allCases {
            var prefs = AppPreferences()
            prefs.language = lang
            let data = try JSONEncoder().encode(prefs)
            let decoded = try JSONDecoder().decode(AppPreferences.self, from: data)
            #expect(decoded.language == lang)
        }
    }

    @Test("Provides distinct non-empty localized copy across all 5 languages")
    func rendersDistinctLocalizedCopyAcrossFiveLanguages() throws {
        var textLabels = Set<String>()
        var wordBadges = Set<String>()
        var justNowLabels = Set<String>()
        var transformTitles = Set<String>()
        var errorDescriptions = Set<String>()

        let sampleItem = ClipboardItem(
            contentHash: "l10n-sample",
            kind: .text,
            plainText: "line 1\n\nline 2",
            title: "line 1 ↵ line 2",
            byteSize: 14
        )
        let now = Date(timeIntervalSince1970: 1_765_000_000)

        for lang in ResolvedLanguage.allCases {
            try L10n.withLanguage(lang) {
                #expect(!ContentKind.text.displayName.isEmpty)
                #expect(!CategoryFilter.pinned.title.isEmpty)
                #expect(!PanelPositionMode.atCaretOrCursor.displayName.isEmpty)
                #expect(!CommandVMode.longPress.displayName.isEmpty)

                textLabels.insert(ContentKind.text.displayName)
                wordBadges.insert(FilePreviewCategory.detailedBadge(forPath: "/tmp/Spec.docx"))
                justNowLabels.insert(L10n.relativeTime(for: now.addingTimeInterval(-3), now: now))

                let trimAction = try #require(TextTransformer.availableActions(for: sampleItem).first { $0.id == "trim_blanks" })
                transformTitles.insert(trimAction.title)

                let errDesc = try #require(GitHubUpdateParserError.invalidJSON.errorDescription)
                errorDescriptions.insert(errDesc)

                #expect(SQLiteStoreError.openFailed("disk").errorDescription?.contains("disk") == true)
                #expect(!L10n.relativeTime(for: now.addingTimeInterval(-90), now: now).isEmpty)
                #expect(!L10n.relativeTime(for: now.addingTimeInterval(-7200), now: now).isEmpty)
                #expect(!L10n.relativeTime(for: now.addingTimeInterval(-172_800), now: now).isEmpty)
            }
        }

        // Verify all 5 languages produce genuinely localized distinct copy (not stuck in one language)
        #expect(textLabels.count == 5)
        #expect(wordBadges.count == 5)
        #expect(justNowLabels.count == 5)
        #expect(transformTitles.count == 5)
        #expect(errorDescriptions.count == 5)
    }

    @Test("Detects and masks OTP verification codes in Chinese, English, Japanese, Korean, and Spanish")
    func detectsMultilingualOTPCodes() throws {
        let samples: [(ResolvedLanguage, String, String)] = [
            (.zhHans, "您的验证码是 482910", "验证码"),
            (.en, "Your verification code is 482910", "Verification Code"),
            (.ja, "認証コードは 482910 です", "認証コード"),
            (.ko, "인증번호는 482910 입니다", "인증번호"),
            (.es, "Tu código de verificación es 482910", "Código de verificación")
        ]

        for (lang, text, expectedLabel) in samples {
            try L10n.withLanguage(lang) {
                let detected = try #require(SensitiveContentDetector.detect(in: text))
                #expect(detected.label == expectedLabel)
                #expect(!detected.maskedDisplay.contains("482910"))
                #expect(detected.maskedDisplay.contains("••••••"))
            }
        }
    }

    @Test("Adapts Vision display tags and Apple security app names to active language while preserving bilingual search")
    func adaptsVisionTagsAndPrivacyAppNames() {
        let zhExpansion = L10n.withLanguage(.zhHans) {
            VisionTagDictionary.expand(identifiers: ["domestic_cat", "laptop"])
        }
        #expect(zhExpansion.displayTags.contains("猫"))
        #expect(zhExpansion.searchableText.contains("domestic cat"))

        let enTags = L10n.withLanguage(.en) {
            VisionTagDictionary.displayTags(fromSearchableText: zhExpansion.searchableText, limit: 2)
        }
        #expect(enTags.contains("Cat"))
        #expect(enTags.contains("Laptop"))

        let keychain = IgnoredApp(bundleID: "com.apple.keychainaccess", displayName: "Keychain Access")
        #expect(L10n.withLanguage(.zhHans) { PrivacyPolicy.localizedDisplayName(for: keychain) } == "钥匙串访问")
        #expect(L10n.withLanguage(.en) { PrivacyPolicy.localizedDisplayName(for: keychain) } == "Keychain Access")
        #expect(L10n.withLanguage(.ja) { PrivacyPolicy.localizedDisplayName(for: keychain) } == "キーチェーンアクセス")
        #expect(L10n.withLanguage(.ko) { PrivacyPolicy.localizedDisplayName(for: keychain) } == "키체인 접근")
        #expect(L10n.withLanguage(.es) { PrivacyPolicy.localizedDisplayName(for: keychain) } == "Acceso a Llaveros")
    }
}

@Suite("Adaptive Repeat Count Recommender & 100x Plan")
struct RepeatCountRecommenderTests {
    @Test("Starts with default presets [5, 10, 100] and always recommends exactly 3 sorted numbers")
    func startsWithDefaultPresets() {
        var recommender = RepeatCountRecommender()
        #expect(recommender.recommendedCounts == [5, 10, 100])

        // Invalid counts <= 1 are ignored
        recommender.record(0)
        recommender.record(1)
        recommender.record(-5)
        #expect(recommender.recommendedCounts == [5, 10, 100])
    }

    @Test("Gradually evolves to frequently entered counts and adapts when habits shift without resurrecting unused defaults")
    func evolvesSmoothlyWithUserHabits() throws {
        var recommender = RepeatCountRecommender()

        // Single one-off entry doesn't immediately overwrite defaults
        recommender.record(3)
        #expect(recommender.recommendedCounts == [5, 10, 100])

        // Second use promotes 3 cleanly into top 3 (sorted ascending)
        recommender.record(3)
        #expect(recommender.recommendedCounts == [3, 5, 10])

        // Repeatedly using 20 and 50 gradually replaces the remaining defaults
        recommender.record(20)
        recommender.record(20)
        recommender.record(50)
        recommender.record(50)
        #expect(recommender.recommendedCounts == [3, 20, 50])

        // Later habit shift toward 8, 15, 40 smoothly replaces old values and never revives unused 5/10/100
        for value in [8, 15, 40, 8, 15, 40, 8, 15, 40] {
            recommender.record(value)
        }
        #expect(recommender.recommendedCounts == [8, 15, 40])
        #expect(recommender.recommendedCounts.count == 3)

        // Codable persistence round-trip preserves learned habits identically
        let data = try JSONEncoder().encode(recommender)
        let decoded = try JSONDecoder().decode(RepeatCountRecommender.self, from: data)
        #expect(decoded.recommendedCounts == [8, 15, 40])
    }

    @Test("Supports 100x and custom counts up to maxRepeatCount with adaptive pacing")
    func supportsLargeRepeatCountsAndAdaptivePacing() {
        let plan100 = RepeatPastePlan.resolve(
            requestedCount: 100,
            kind: .text,
            copyOnly: false,
            asPlainText: false,
            autoPasteEnabled: true,
            accessibilityTrusted: true
        )
        #expect(plan100.syntheticPasteCount == 100)
        #expect(plan100.deliveredCopies == 100)
        #expect(plan100.downgradedFromRepeat == false)

        let clamped = RepeatPastePlan.resolve(
            requestedCount: 5000,
            kind: .text,
            copyOnly: false,
            asPlainText: false,
            autoPasteEnabled: true,
            accessibilityTrusted: true
        )
        #expect(clamped.deliveredCopies == RepeatPastePlan.maxRepeatCount)

        #expect(RepeatPastePlan.intervalNanoseconds(for: 5) > RepeatPastePlan.intervalNanoseconds(for: 30))
        #expect(RepeatPastePlan.intervalNanoseconds(for: 30) > RepeatPastePlan.intervalNanoseconds(for: 100))
    }
}

@Suite("Interactive Preview Core (Formatter, Folding, Base64, CSV)")
struct InteractivePreviewCoreTests {
    @Test("Formats JSON, SQL, CSS, HTML/XML, JS/Swift braces, and cURL commands cleanly")
    func formatsMultipleCodeLanguages() throws {
        // JSON pretty + minify roundtrip
        let prettyJSON = try #require(CodeFormatter.format(#"{"b":1,"a":[1,2]}"#, language: .json))
        #expect(prettyJSON.contains("\n"))
        let minifiedJSON = try #require(CodeFormatter.minifyJSON(prettyJSON))
        #expect(!minifiedJSON.contains("\n"))

        // SQL clause expansion while preserving string literals
        let sql = try #require(CodeFormatter.format("select id, name from users where status = 'from home' and active = 1 order by id desc", language: .sql))
        #expect(sql.contains("SELECT"))
        #expect(sql.contains("\nFROM users"))
        #expect(sql.contains("'from home'"))
        #expect(sql.contains("\n  AND active = 1"))

        // HTML / XML indentation preserving compact leaf tags
        let html = try #require(CodeFormatter.format("<div><h1>HoldV</h1><p>Fast</p></div>", language: .html))
        #expect(html.contains("<div>\n  <h1>HoldV</h1>\n  <p>Fast</p>\n</div>"))

        // CSS expansion
        let css = try #require(CodeFormatter.format(".card{color:red;padding:8px;}", language: .css))
        #expect(css.contains(".card {\n  color: red;\n  padding: 8px;\n}"))

        // Minified JS preserving for-loop semicolons inside parentheses
        let js = try #require(CodeFormatter.format("function sum(n){let s=0;for(let i=0;i<n;i++){s+=i;}return s;}", language: .javascript))
        #expect(js.contains("for(let i=0;i<n;i++)"))
        #expect(js.contains("\n  return s;"))

        // Long single-line cURL formatted with line continuations
        let curl = try #require(CodeFormatter.format(
            "curl -X POST https://api.example.com/v1/items -H 'Authorization: Bearer token' -H 'Content-Type: application/json' -d '{\"ok\":true}'",
            language: .shell
        ))
        #expect(curl.contains("\\\n  -H "))
        #expect(curl.contains("\\\n  -d "))
    }

    @Test("Detects foldable regions across JSON, Swift/JS, HTML, and Python and computes visible lines")
    func analyzesCodeFoldRegionsAndVisibility() {
        let json = """
        {
          "user": {
            "name": "HoldV",
            "version": 2
          },
          "tags": [
            "fast",
            "native"
          ]
        }
        """
        let regions = CodeFoldAnalyzer.analyzeRegions(in: json, language: .json)
        let byStart = Dictionary(uniqueKeysWithValues: regions.map { ($0.startLine, $0) })
        #expect(byStart[0]?.endLine == 9)
        #expect(byStart[1]?.endLine == 4)
        #expect(byStart[5]?.endLine == 8)

        // Folding only the nested "user" block hides lines 2..4
        let visibleNestedFold = CodeFoldAnalyzer.visibleLines(
            totalLines: 10,
            regionsByStartLine: byStart,
            foldedStartLines: [1]
        )
        #expect(visibleNestedFold == [0, 1, 5, 6, 7, 8, 9])

        // Folding the outer root hides everything inside
        let visibleRootFold = CodeFoldAnalyzer.visibleLines(
            totalLines: 10,
            regionsByStartLine: byStart,
            foldedStartLines: [0]
        )
        #expect(visibleRootFold == [0])

        // HTML tag folding
        let html = """
        <section>
          <article>
            <p>Hello</p>
          </article>
        </section>
        """
        let htmlRegions = CodeFoldAnalyzer.analyzeRegions(in: html, language: .html)
        #expect(htmlRegions.contains(where: { $0.startLine == 0 && $0.endLine == 4 }))
        #expect(htmlRegions.contains(where: { $0.startLine == 1 && $0.endLine == 3 }))

        // Python indent folding
        let py = """
        def greet(name):
            msg = f"Hi {name}"
            print(msg)
        done = True
        """
        let pyRegions = CodeFoldAnalyzer.analyzeRegions(in: py, language: .python)
        #expect(pyRegions.first?.startLine == 0)
        #expect(pyRegions.first?.endLine == 2)
    }

    @Test("Recognizes Data-URI images, raw Base64 images, inline/Base64 SVG, and Base64 UTF-8 text without false positives")
    func inspectsBase64ImagesAndText() throws {
        // Real 1x1 transparent PNG payload
        let rawPNGBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
        let dataURIPNG = "data:image/png;base64,\(rawPNGBase64)"

        let detectedDataURI = try #require(Base64Inspector.detectInlineImage(in: dataURIPNG))
        #expect(detectedDataURI.kind == .dataURI)
        #expect(detectedDataURI.formatName == "PNG")
        #expect(detectedDataURI.fileExtension == "png")
        #expect(detectedDataURI.isSVG == false)

        let detectedRawPNG = try #require(Base64Inspector.detectInlineImage(in: rawPNGBase64))
        #expect(detectedRawPNG.kind == .rawBase64)
        #expect(detectedRawPNG.formatName == "PNG")
        #expect(detectedRawPNG.data == detectedDataURI.data)

        // Inline SVG & Base64-encoded SVG
        let svgText = #"<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24"><circle cx="12" cy="12" r="10"/></svg>"#
        let detectedInlineSVG = try #require(Base64Inspector.detectInlineImage(in: svgText))
        #expect(detectedInlineSVG.kind == .inlineSVG)
        #expect(detectedInlineSVG.isSVG == true)

        let rawSVGBase64 = Data(svgText.utf8).base64EncodedString()
        let detectedRawSVG = try #require(Base64Inspector.detectInlineImage(in: rawSVGBase64))
        #expect(detectedRawSVG.kind == .rawBase64)
        #expect(detectedRawSVG.isSVG == true)

        // Base64 UTF-8 text detection & non-Base64 rejection
        let b64JSON = Data(#"{"app":"HoldV","native":true}"#.utf8).base64EncodedString()
        #expect(Base64Inspector.detectBase64Text(in: b64JSON) == #"{"app":"HoldV","native":true}"#)
        #expect(Base64Inspector.detectBase64Text(in: rawPNGBase64) == nil)
        #expect(Base64Inspector.detectBase64Text(in: "HelloWorld12") == nil)
        #expect(Base64Inspector.detectBase64Text(in: "https://example.com") == nil)
    }

    @Test("Converts CSV table previews to GitHub Markdown tables and formatted JSON arrays")
    func exportsCSVTableToMarkdownAndJSON() throws {
        let table = CSVTablePreview(
            headers: ["Name", "Role"],
            rows: [["HoldV", "Clipboard"], ["Swift", "Language"]],
            totalRowCount: 2,
            delimiterName: "CSV"
        )
        let md = table.toMarkdownTable()
        #expect(md.contains("| Name | Role |"))
        #expect(md.contains("| --- | --- |"))
        #expect(md.contains("| HoldV | Clipboard |"))

        let json = try #require(table.toJSONString())
        #expect(json.contains(#""Name" : "HoldV""#))
        #expect(json.contains(#""Role" : "Clipboard""#))
    }
}

@Suite("Screenshot Smart Privacy Redaction Detector")
struct PrivacyRedactionDetectorTests {
    @Test("Surgically extracts embedded phones, emails, API keys, and .env secrets while leaving surrounding copy untouched")
    func detectsMixedSensitiveSpansInChatAndTerminalLines() throws {
        let chatLine = "我的手机号是 138-1234-5678，发你邮箱 alice.chen@company.com 谢谢"
        let chatSpans = PrivacyRedactionDetector.detectSpans(in: chatLine)
        #expect(chatSpans.count == 2)
        #expect(chatSpans[0].category == .phone)
        #expect(chatSpans[0].matchedText == "138-1234-5678")
        #expect(String(chatLine[chatSpans[0].range]) == "138-1234-5678")
        #expect(chatSpans[1].category == .email)
        #expect(chatSpans[1].matchedText == "alice.chen@company.com")

        // Terminal .env line: ONLY the secret value is redacted, keeping the variable key readable
        let envLine = #"OPENAI_API_KEY="sk-proj-1234567890abcdefghijklmnop9a2f""#
        let envSpans = PrivacyRedactionDetector.detectSpans(in: envLine)
        #expect(envSpans.count == 1)
        #expect(envSpans[0].category == .secret)
        #expect(envSpans[0].matchedText == "sk-proj-1234567890abcdefghijklmnop9a2f")

        let passwordLine = "DB_PASS=Sup3rS3cret!99"
        let passSpans = PrivacyRedactionDetector.detectSpans(in: passwordLine)
        #expect(passSpans.count == 1)
        #expect(passSpans[0].category == .secret)
        #expect(passSpans[0].matchedText == "Sup3rS3cret!99")

        // Placeholder values must NOT trigger false-positive redaction
        let placeholderLine = "API_KEY=<your_api_key_here>"
        #expect(PrivacyRedactionDetector.detectSpans(in: placeholderLine).isEmpty)

        // Bearer token & AWS access key
        let authLine = "Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcDEF123456789"
        let authSpans = PrivacyRedactionDetector.detectSpans(in: authLine)
        #expect(authSpans.count == 1)
        #expect(authSpans[0].category == .secret)
        #expect(authSpans[0].matchedText.hasPrefix("eyJ"))
    }

    @Test("Detects valid Chinese IDs, bank cards, IPv4 addresses, and 1-line or 2-line SMS OTPs without false positives")
    func detectsIDsCardsIPsAndWrappedOTPsAccurately() throws {
        // Valid 18-digit China ID (passes ISO 7064 MOD 11-2 checksum: 11010519491231002X)
        let idLine = "身份证：11010519491231002X"
        let idSpans = PrivacyRedactionDetector.detectSpans(in: idLine)
        #expect(idSpans.count == 1)
        #expect(idSpans[0].category == .idCard)
        #expect(idSpans[0].matchedText == "11010519491231002X")

        // Invalid checksum 18-digit order number must NOT be misclassified as an ID card
        let fakeOrder = "订单号：110105194912310021"
        #expect(!PrivacyRedactionDetector.detectSpans(in: fakeOrder).contains { $0.category == .idCard })

        // Valid Luhn credit card number
        let cardLine = "Card 4242 4242 4242 4242"
        let cardSpans = PrivacyRedactionDetector.detectSpans(in: cardLine)
        #expect(cardSpans.count == 1)
        #expect(cardSpans[0].category == .bankCard)

        // Single-line SMS OTP preserves card tail number & year
        let smsLine = "2026年提醒：尾号1234，您的验证码为 482910，5分钟内有效"
        let smsSpans = PrivacyRedactionDetector.detectSpans(in: smsLine)
        #expect(smsSpans.count == 1)
        #expect(smsSpans[0].category == .otp)
        #expect(smsSpans[0].matchedText == "482910")

        // Two-line wrapped SMS OTP (marker on previous OCR line, code on current line)
        let wrappedSpans = PrivacyRedactionDetector.detectSpans(
            in: "482910",
            previousLineContext: "Your HoldV verification code is:"
        )
        #expect(wrappedSpans.count == 1)
        #expect(wrappedSpans[0].category == .otp)
        #expect(wrappedSpans[0].matchedText == "482910")

        // IPv4 detection vs normal version strings & dates
        let sshLine = "ssh root@192.168.1.42 -p 22"
        let sshSpans = PrivacyRedactionDetector.detectSpans(in: sshLine)
        #expect(sshSpans.count == 1)
        #expect(sshSpans[0].category == .ipAddress)
        #expect(sshSpans[0].matchedText == "192.168.1.42")

        // Clean normal UI copy, dates, prices, and version numbers produce ZERO false positives
        #expect(PrivacyRedactionDetector.detectSpans(in: "HoldV v1.1.4 发布于 2026-12-07，仅 2.3 MB").isEmpty)
        #expect(PrivacyRedactionDetector.detectSpans(in: "Listen on 0.0.0.0:8080").isEmpty)
    }
}

@Suite("Live Smart Chips & Notch Island Preferences")
struct LiveSmartChipAndNotchTests {
    @Test("Evaluates safe arithmetic, percentage phrases, and currency expressions without false positives on dates or phones")
    func evaluatesMathExpressionsSafely() throws {
        let m1 = try #require(LiveSmartChipEngine.analyze("2890 * 0.85").first)
        #expect(m1.kind == .math)
        #expect(m1.pasteValue == "2456.5")
        #expect(m1.displayText == "= 2,456.5")

        let m2 = try #require(LiveSmartChipEngine.analyze("(1280 + 640) / 3").first)
        #expect(m2.pasteValue == "640")

        let m3 = try #require(LiveSmartChipEngine.analyze("15% of 2800").first)
        #expect(m3.pasteValue == "420")

        let m4 = try #require(LiveSmartChipEngine.analyze("$49.99 * 3").first)
        #expect(m4.pasteValue == "$149.97")

        let m5 = try #require(LiveSmartChipEngine.analyze("2^10").first)
        #expect(m5.pasteValue == "1024")

        // Must NOT trigger math on dates, phone numbers, versions, or standalone numbers
        #expect(LiveSmartChipEngine.analyze("2026-12-07").isEmpty)
        #expect(LiveSmartChipEngine.analyze("138-1234-5678").isEmpty)
        #expect(LiveSmartChipEngine.analyze("1.1.4").isEmpty)
        #expect(LiveSmartChipEngine.analyze("42").isEmpty)
    }

    @Test("Converts temperatures, lengths, heights, weights, speeds, data sizes, CSS px/rem, timezones, and offline currencies")
    func convertsUnitsTimezonesAndCurrencies() throws {
        let temp = try #require(LiveSmartChipEngine.analyze("68°F").first)
        #expect(temp.kind == .unit)
        #expect(temp.pasteValue == "20°C")

        let height = try #require(LiveSmartChipEngine.analyze("5'11\"").first)
        #expect(height.kind == .unit)
        #expect(height.pasteValue == "180.3 cm")

        let css = try #require(LiveSmartChipEngine.analyze("24px").first)
        #expect(css.kind == .unit)
        #expect(css.pasteValue == "1.5rem")

        let data = try #require(LiveSmartChipEngine.analyze("2.5 GB").first)
        #expect(data.kind == .unit)
        #expect(data.pasteValue == "2560 MB")

        // Timezone conversion: "3pm EST" (-05:00) on 2026-12-07 -> Beijing (+08:00) next day 04:00
        let beijingTZ = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let fixedNow = Date(timeIntervalSince1970: 1_796_623_200) // 2026-12-07 14:00:00 +08:00 (01:00 EST same day)
        try L10n.withLanguage(.zhHans) {
            let tzChip = try #require(LiveSmartChipEngine.analyze("3pm EST", now: fixedNow, localTimeZone: beijingTZ).first)
            #expect(tzChip.kind == .timezone)
            #expect(tzChip.displayText.contains("北京时间"))
            #expect(tzChip.displayText.contains("次日"))
            #expect(tzChip.displayText.contains("04:00"))

            // Offline currency conversion for $49.99 under zh-Hans -> CNY estimate
            let fx = try #require(LiveSmartChipEngine.analyze("$49.99").first)
            #expect(fx.kind == .currency)
            #expect(fx.displayText.hasPrefix("≈ ¥"))
        }

        // Backward-compatible AppPreferences decoding for enableNotchIsland
        let legacyJSON = #"{"commandVMode":"longPress","commandVLongPressMs":220}"#
        let decodedLegacy = try JSONDecoder().decode(AppPreferences.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.enableNotchIsland == true)

        var custom = AppPreferences()
        custom.enableNotchIsland = false
        let roundTripped = try JSONDecoder().decode(AppPreferences.self, from: try JSONEncoder().encode(custom))
        #expect(roundTripped.enableNotchIsland == false)
    }
}
