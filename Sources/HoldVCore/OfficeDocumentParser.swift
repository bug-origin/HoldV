import Compression
import Foundation

// MARK: - Structured Office Document Models (Pure Swift, Zero Subprocess, Sendable)

public enum OfficeWordBlock: Equatable, Sendable, Identifiable {
    case heading(id: Int, level: Int, text: String)
    case paragraph(id: Int, text: String)
    case bullet(id: Int, text: String)
    case table(id: Int, headers: [String], rows: [[String]])

    public var id: Int {
        switch self {
        case .heading(let id, _, _),
             .paragraph(let id, _),
             .bullet(let id, _),
             .table(let id, _, _):
            return id
        }
    }
}

public struct OfficeWordDocument: Equatable, Sendable {
    public let blocks: [OfficeWordBlock]
    public let plainText: String
    public let paragraphCount: Int
    public let tableCount: Int

    public init(blocks: [OfficeWordBlock], plainText: String, paragraphCount: Int, tableCount: Int) {
        self.blocks = blocks
        self.plainText = plainText
        self.paragraphCount = paragraphCount
        self.tableCount = tableCount
    }
}

public struct OfficeWorksheet: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let headers: [String]
    public let rows: [[String]]
    public let totalRowCount: Int
    public let totalColumnCount: Int

    public init(name: String, headers: [String], rows: [[String]], totalRowCount: Int, totalColumnCount: Int) {
        self.name = name
        self.headers = headers
        self.rows = rows
        self.totalRowCount = totalRowCount
        self.totalColumnCount = totalColumnCount
    }

    public func toMarkdownTable() -> String {
        guard !headers.isEmpty else { return "" }
        let cols = max(headers.count, rows.map(\.count).max() ?? 0)
        func pad(_ row: [String]) -> [String] {
            var out = row.map { $0.replacingOccurrences(of: "|", with: "\\|") }
            while out.count < cols { out.append("") }
            return out
        }
        var lines: [String] = []
        lines.append("| " + pad(headers).joined(separator: " | ") + " |")
        lines.append("| " + Array(repeating: "---", count: cols).joined(separator: " | ") + " |")
        for row in rows {
            lines.append("| " + pad(row).joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n")
    }

    public func toCSV() -> String {
        let allRows = [headers] + rows
        return allRows.map { row in
            row.map { cell in
                if cell.contains(",") || cell.contains("\"") || cell.contains("\n") {
                    return "\"\(cell.replacingOccurrences(of: "\"", with: "\"\""))\""
                }
                return cell
            }.joined(separator: ",")
        }.joined(separator: "\n")
    }

    public func toTSV() -> String {
        ([headers] + rows).map { $0.joined(separator: "\t") }.joined(separator: "\n")
    }

    public func toJSONString() -> String? {
        guard !headers.isEmpty else { return nil }
        let objects: [[String: String]] = rows.map { row in
            var dict: [String: String] = [:]
            for (idx, key) in headers.enumerated() {
                let cleanKey = key.isEmpty ? "col_\(idx + 1)" : key
                dict[cleanKey] = idx < row.count ? row[idx] : ""
            }
            return dict
        }
        guard let data = try? JSONSerialization.data(
            withJSONObject: objects,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

public struct OfficeSpreadsheetDocument: Equatable, Sendable {
    public let sheets: [OfficeWorksheet]
    public let plainText: String

    public init(sheets: [OfficeWorksheet], plainText: String) {
        self.sheets = sheets
        self.plainText = plainText
    }
}

public struct OfficeSlide: Equatable, Sendable, Identifiable {
    public var id: Int { index }
    public let index: Int
    public let title: String?
    public let subtitle: String?
    public let bullets: [String]
    public let tables: [[[String]]]
    public let notes: String?

    public init(
        index: Int,
        title: String?,
        subtitle: String?,
        bullets: [String],
        tables: [[[String]]] = [],
        notes: String? = nil
    ) {
        self.index = index
        self.title = title
        self.subtitle = subtitle
        self.bullets = bullets
        self.tables = tables
        self.notes = notes
    }
}

public struct OfficePresentationDocument: Equatable, Sendable {
    public let slides: [OfficeSlide]
    public let plainText: String

    public init(slides: [OfficeSlide], plainText: String) {
        self.slides = slides
        self.plainText = plainText
    }
}

public enum OfficeDocumentPreview: Equatable, Sendable {
    case word(OfficeWordDocument)
    case spreadsheet(OfficeSpreadsheetDocument)
    case presentation(OfficePresentationDocument)

    public var plainText: String {
        switch self {
        case .word(let doc): doc.plainText
        case .spreadsheet(let doc): doc.plainText
        case .presentation(let doc): doc.plainText
        }
    }
}

// MARK: - Pure-Swift OOXML Parser (DOCX / XLSX / PPTX)

public enum OfficeDocumentParser {
    /// Supports large image-heavy DOCX/PPTX/XLSX containers up to 300 MB safely because `ZipReader`
    /// only seeks the tail Central Directory and bounds every extracted XML entry to <= 4 MB compressed / 12 MB uncompressed.
    public static let maxFileBytes: UInt64 = 300_000_000
    private static let maxPlainTextChars = 16_000

    public static func parse(url: URL) -> OfficeDocumentPreview? {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "docx":
            return parseDocx(url: url).map { .word($0) }
        case "xlsx":
            return parseXlsx(url: url).map { .spreadsheet($0) }
        case "pptx":
            return parsePptx(url: url).map { .presentation($0) }
        default:
            return nil
        }
    }

    /// Convenience plain-text extractor for search indexing, OCR fallback, AI transforms, and translation.
    public static func extractPlainText(url: URL) -> String? {
        guard let parsed = parse(url: url) else { return nil }
        let trimmed = parsed.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - 1. DOCX Parser (Headings, Paragraphs, Lists, Tables)

    public static func parseDocx(url: URL) -> OfficeWordDocument? {
        guard let archive = ZipReader(url: url) else { return nil }
        guard let docData = archive.extractEntry(matchingNormalizedPath: "word/document.xml") else {
            return nil
        }
        let delegate = DocxXMLDelegate()
        let parser = XMLParser(data: docData)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        _ = parser.parse()

        let blocks = delegate.blocks
        guard !blocks.isEmpty else { return nil }

        var plainParts: [String] = []
        var paragraphCount = 0
        var tableCount = 0
        var totalChars = 0

        for block in blocks {
            let chunk: String
            switch block {
            case .heading(_, _, let text):
                paragraphCount += 1
                chunk = text
            case .paragraph(_, let text):
                paragraphCount += 1
                chunk = text
            case .bullet(_, let text):
                paragraphCount += 1
                chunk = "• \(text)"
            case .table(_, let headers, let rows):
                tableCount += 1
                let lines = ([headers] + rows).map { $0.joined(separator: "\t") }
                chunk = lines.joined(separator: "\n")
            }
            if !chunk.isEmpty {
                plainParts.append(chunk)
                totalChars += chunk.count
                if totalChars >= maxPlainTextChars { break }
            }
        }

        let plainText = String(plainParts.joined(separator: "\n").prefix(maxPlainTextChars))
        return OfficeWordDocument(
            blocks: blocks,
            plainText: plainText,
            paragraphCount: paragraphCount,
            tableCount: tableCount
        )
    }

    // MARK: - 2. XLSX Parser (Workbook Sheet Names + Shared Strings + Full Cell Matrix & Numbers)

    public static func parseXlsx(url: URL) -> OfficeSpreadsheetDocument? {
        guard let archive = ZipReader(url: url) else { return nil }

        // 1) Shared Strings Table (optional — spreadsheets with only numbers or inline strings omit it)
        let sharedStrings: [String]
        if let sstData = archive.extractEntry(matchingNormalizedPath: "xl/sharedStrings.xml") {
            let sstDelegate = SharedStringsXMLDelegate()
            let parser = XMLParser(data: sstData)
            parser.delegate = sstDelegate
            _ = parser.parse()
            sharedStrings = sstDelegate.strings
        } else {
            sharedStrings = []
        }

        // 2) Map sheet display names from workbook.xml + workbook.xml.rels
        var relTargets: [String: String] = [:]
        if let relsData = archive.extractEntry(matchingNormalizedPath: "xl/_rels/workbook.xml.rels") {
            let relsDelegate = RelationshipsXMLDelegate()
            let parser = XMLParser(data: relsData)
            parser.delegate = relsDelegate
            _ = parser.parse()
            relTargets = relsDelegate.targets
        }

        var orderedSheets: [(name: String, path: String)] = []
        if let wbData = archive.extractEntry(matchingNormalizedPath: "xl/workbook.xml") {
            let wbDelegate = WorkbookXMLDelegate()
            let parser = XMLParser(data: wbData)
            parser.delegate = wbDelegate
            _ = parser.parse()
            for (idx, s) in wbDelegate.sheets.enumerated() {
                if let rId = s.relID, let rawTarget = relTargets[rId] {
                    let resolved = resolveOOXMLTarget(baseDirectory: "xl", target: rawTarget)
                    orderedSheets.append((s.name, resolved))
                } else {
                    orderedSheets.append((s.name, "xl/worksheets/sheet\(idx + 1).xml"))
                }
            }
        }

        // Fallback if workbook.xml wasn't present or yielded no paths
        if orderedSheets.isEmpty {
            let discovered = archive.matchingEntries { lower in
                lower.hasPrefix("xl/worksheets/sheet") && lower.hasSuffix(".xml")
            }
            for (idx, entry) in discovered.enumerated() {
                orderedSheets.append(("Sheet\(idx + 1)", entry.name))
            }
        }

        var parsedSheets: [OfficeWorksheet] = []
        var plainSections: [String] = []
        var totalChars = 0

        for sheetSpec in orderedSheets.prefix(8) {
            guard let sheetData = archive.extractEntry(matchingNormalizedPath: sheetSpec.path) else {
                continue
            }
            let wsDelegate = WorksheetXMLDelegate(sharedStrings: sharedStrings, maxRows: 120)
            let parser = XMLParser(data: sheetData)
            parser.delegate = wsDelegate
            _ = parser.parse()

            let matrix = wsDelegate.buildMatrix()
            guard !matrix.isEmpty else { continue }

            let headers = matrix[0]
            let bodyRows = Array(matrix.dropFirst())
            let colCount = headers.count
            let worksheet = OfficeWorksheet(
                name: sheetSpec.name,
                headers: headers,
                rows: bodyRows,
                totalRowCount: wsDelegate.totalRowCount,
                totalColumnCount: colCount
            )
            parsedSheets.append(worksheet)

            var sectionLines: [String] = []
            if orderedSheets.count > 1 {
                sectionLines.append("[\(sheetSpec.name)]")
            }
            sectionLines.append(headers.joined(separator: "\t"))
            for row in bodyRows.prefix(80) {
                sectionLines.append(row.joined(separator: "\t"))
            }
            let section = sectionLines.joined(separator: "\n")
            plainSections.append(section)
            totalChars += section.count
            if totalChars >= maxPlainTextChars { break }
        }

        // Last-resort fallback if worksheets had zero cells but sharedStrings existed
        if parsedSheets.isEmpty && !sharedStrings.isEmpty {
            let fallbackText = sharedStrings.joined(separator: "\n")
            let fallbackSheet = OfficeWorksheet(
                name: "Sheet1",
                headers: [sharedStrings.first ?? ""],
                rows: sharedStrings.dropFirst().map { [$0] },
                totalRowCount: sharedStrings.count,
                totalColumnCount: 1
            )
            return OfficeSpreadsheetDocument(
                sheets: [fallbackSheet],
                plainText: String(fallbackText.prefix(maxPlainTextChars))
            )
        }

        guard !parsedSheets.isEmpty else { return nil }
        return OfficeSpreadsheetDocument(
            sheets: parsedSheets,
            plainText: String(plainSections.joined(separator: "\n\n").prefix(maxPlainTextChars))
        )
    }

    // MARK: - 3. PPTX Parser (Ordered Slides, Titles, Bullets, Tables, Notes)

    public static func parsePptx(url: URL) -> OfficePresentationDocument? {
        guard let archive = ZipReader(url: url) else { return nil }

        // Resolve canonical slide ordering via ppt/presentation.xml + rels when available
        var relTargets: [String: String] = [:]
        if let relsData = archive.extractEntry(matchingNormalizedPath: "ppt/_rels/presentation.xml.rels") {
            let relsDelegate = RelationshipsXMLDelegate()
            let parser = XMLParser(data: relsData)
            parser.delegate = relsDelegate
            _ = parser.parse()
            relTargets = relsDelegate.targets
        }

        var slidePaths: [String] = []
        if let presData = archive.extractEntry(matchingNormalizedPath: "ppt/presentation.xml") {
            let presDelegate = PresentationOrderXMLDelegate()
            let parser = XMLParser(data: presData)
            parser.delegate = presDelegate
            _ = parser.parse()
            for rId in presDelegate.slideRelIDs {
                if let rawTarget = relTargets[rId] {
                    slidePaths.append(resolveOOXMLTarget(baseDirectory: "ppt", target: rawTarget))
                }
            }
        }

        if slidePaths.isEmpty {
            slidePaths = archive.matchingEntries { lower in
                lower.hasPrefix("ppt/slides/slide") && lower.hasSuffix(".xml")
            }
            .sorted { slideNumber(from: $0.name) < slideNumber(from: $1.name) }
            .map(\.name)
        }

        var slides: [OfficeSlide] = []
        var plainSections: [String] = []
        var totalChars = 0

        for (idx, path) in slidePaths.prefix(30).enumerated() {
            guard let slideData = archive.extractEntry(matchingNormalizedPath: path) else { continue }
            let slideDelegate = SlideXMLDelegate()
            let parser = XMLParser(data: slideData)
            parser.delegate = slideDelegate
            _ = parser.parse()

            // Optional speaker notes
            let slideNum = slideNumber(from: path)
            var notesText: String? = nil
            if slideNum != Int.max,
               let notesData = archive.extractEntry(matchingNormalizedPath: "ppt/notesSlides/notesSlide\(slideNum).xml") {
                let notesDelegate = SlideXMLDelegate()
                let nParser = XMLParser(data: notesData)
                nParser.delegate = notesDelegate
                _ = nParser.parse()
                let combinedNotes = ([notesDelegate.title, notesDelegate.subtitle].compactMap { $0 } + notesDelegate.bullets)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && Int($0) == nil }
                    .joined(separator: "\n")
                if !combinedNotes.isEmpty {
                    notesText = combinedNotes
                }
            }

            let slide = OfficeSlide(
                index: idx + 1,
                title: slideDelegate.title,
                subtitle: slideDelegate.subtitle,
                bullets: slideDelegate.bullets,
                tables: slideDelegate.tables,
                notes: notesText
            )
            slides.append(slide)

            var lines: [String] = []
            if let t = slide.title, !t.isEmpty { lines.append(t) }
            if let sub = slide.subtitle, !sub.isEmpty { lines.append(sub) }
            for b in slide.bullets { lines.append("• \(b)") }
            for tbl in slide.tables {
                for row in tbl { lines.append(row.joined(separator: "\t")) }
            }
            if let n = slide.notes, !n.isEmpty { lines.append("Notes: \(n)") }
            if !lines.isEmpty {
                let section = "Slide \(idx + 1)\n" + lines.joined(separator: "\n")
                plainSections.append(section)
                totalChars += section.count
                if totalChars >= maxPlainTextChars { break }
            }
        }

        guard !slides.isEmpty else { return nil }
        return OfficePresentationDocument(
            slides: slides,
            plainText: String(plainSections.joined(separator: "\n\n").prefix(maxPlainTextChars))
        )
    }

    // MARK: - Path & Coordinate Helpers

    private static func resolveOOXMLTarget(baseDirectory: String, target: String) -> String {
        var clean = target.replacingOccurrences(of: "\\", with: "/")
        if clean.hasPrefix("/") {
            clean.removeFirst()
            return clean
        }
        while clean.hasPrefix("./") {
            clean.removeFirst(2)
        }
        if clean.hasPrefix("../") {
            var baseParts = baseDirectory.split(separator: "/").map(String.init)
            var rel = clean
            while rel.hasPrefix("../") {
                rel.removeFirst(3)
                if !baseParts.isEmpty { baseParts.removeLast() }
            }
            return (baseParts + [rel]).joined(separator: "/")
        }
        if clean.lowercased().hasPrefix(baseDirectory.lowercased() + "/") {
            return clean
        }
        return baseDirectory.isEmpty ? clean : "\(baseDirectory)/\(clean)"
    }

    private static func slideNumber(from path: String) -> Int {
        let filename = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let digits = filename.filter(\.isNumber)
        return Int(digits) ?? Int.max
    }

    /// Converts an Excel cell reference like `"B12"` or `"AA3"` to a 0-based column index (`1`, `26`).
    public static func excelColumnIndex(fromCellRef ref: String) -> Int? {
        var col = 0
        var sawLetter = false
        for ch in ref.uppercased() {
            if let ascii = ch.asciiValue, ascii >= 65 && ascii <= 90 {
                sawLetter = true
                col = col * 26 + Int(ascii - 64)
            } else {
                break
            }
        }
        return sawLetter && col > 0 ? (col - 1) : nil
    }

    fileprivate static func localName(_ elementName: String) -> String {
        if let colon = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: colon)...])
        }
        return elementName
    }

    fileprivate static func attribute(_ dict: [String: String], localName target: String) -> String? {
        if let exact = dict[target] { return exact }
        for (k, v) in dict {
            if localName(k) == target {
                return v
            }
        }
        return nil
    }
}

// MARK: - Pure-Swift Streaming ZIP Reader (Supports Stored + Deflate + ZIP64)

private final class ZipReader {
    struct Entry {
        let name: String
        let normalizedLowerName: String
        let compressionMethod: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    private let handle: FileHandle
    private let fileSize: UInt64
    private let entries: [Entry]

    init?(url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        guard let fileSize = try? handle.seekToEnd(),
              fileSize >= 22, fileSize <= OfficeDocumentParser.maxFileBytes else {
            try? handle.close()
            return nil
        }

        let tailReadSize = min(fileSize, UInt64(65_557))
        do { try handle.seek(toOffset: fileSize - tailReadSize) } catch {
            try? handle.close()
            return nil
        }
        guard let tailData = try? handle.read(upToCount: Int(tailReadSize)),
              tailData.count >= 22 else {
            try? handle.close()
            return nil
        }

        var eocdOffset: Int?
        for pos in stride(from: tailData.count - 22, through: 0, by: -1) {
            if tailData[pos] == 0x50 && tailData[pos + 1] == 0x4b
                && tailData[pos + 2] == 0x05 && tailData[pos + 3] == 0x06 {
                eocdOffset = pos
                break
            }
        }
        guard let eocd = eocdOffset else {
            try? handle.close()
            return nil
        }

        let cdSize = UInt64(Self.readUInt32LE(tailData, at: eocd + 12))
        let cdOffset = UInt64(Self.readUInt32LE(tailData, at: eocd + 16))
        guard cdSize > 0, cdSize <= 8_388_608, cdOffset <= fileSize, cdSize <= fileSize - cdOffset else {
            try? handle.close()
            return nil
        }

        do { try handle.seek(toOffset: cdOffset) } catch {
            try? handle.close()
            return nil
        }
        guard let cdData = try? handle.read(upToCount: Int(cdSize)),
              cdData.count >= 46 else {
            try? handle.close()
            return nil
        }

        var parsed: [Entry] = []
        var cursor = 0
        while cursor + 46 <= cdData.count {
            guard cdData[cursor] == 0x50 && cdData[cursor + 1] == 0x4b
                && cdData[cursor + 2] == 0x01 && cdData[cursor + 3] == 0x02 else {
                break
            }
            let method = Self.readUInt16LE(cdData, at: cursor + 10)
            let compSize = UInt64(Self.readUInt32LE(cdData, at: cursor + 20))
            let uncompSize = UInt64(Self.readUInt32LE(cdData, at: cursor + 24))
            let nameLen = Int(Self.readUInt16LE(cdData, at: cursor + 28))
            let extraLen = Int(Self.readUInt16LE(cdData, at: cursor + 30))
            let commentLen = Int(Self.readUInt16LE(cdData, at: cursor + 32))
            let localOffset = UInt64(Self.readUInt32LE(cdData, at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= cdData.count else { break }

            if let rawName = String(data: cdData[nameStart..<nameEnd], encoding: .utf8),
               (method == 0 || method == 8),
               compSize <= 4_194_304,
               uncompSize <= 12_582_912 {
                var normalized = rawName.replacingOccurrences(of: "\\", with: "/")
                while normalized.hasPrefix("./") { normalized.removeFirst(2) }
                if normalized.hasPrefix("/") { normalized.removeFirst() }
                parsed.append(Entry(
                    name: normalized,
                    normalizedLowerName: normalized.lowercased(),
                    compressionMethod: method,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize,
                    localHeaderOffset: localOffset
                ))
            }
            cursor = nameEnd + extraLen + commentLen
        }

        guard !parsed.isEmpty else {
            try? handle.close()
            return nil
        }
        self.handle = handle
        self.fileSize = fileSize
        self.entries = parsed
    }

    deinit {
        try? handle.close()
    }

    func matchingEntries(_ predicate: (String) -> Bool) -> [Entry] {
        entries.filter { predicate($0.normalizedLowerName) }
    }

    func extractEntry(matchingNormalizedPath path: String) -> Data? {
        var clean = path.replacingOccurrences(of: "\\", with: "/")
        while clean.hasPrefix("./") { clean.removeFirst(2) }
        if clean.hasPrefix("/") { clean.removeFirst() }
        let target = clean.lowercased()
        guard let entry = entries.first(where: { $0.normalizedLowerName == target }) else {
            return nil
        }
        return inflate(entry)
    }

    private func inflate(_ entry: Entry) -> Data? {
        guard entry.compressedSize > 0, entry.localHeaderOffset + 30 <= fileSize else { return nil }
        do { try handle.seek(toOffset: entry.localHeaderOffset) } catch { return nil }
        guard let localHeader = try? handle.read(upToCount: 30), localHeader.count == 30,
              localHeader[0] == 0x50, localHeader[1] == 0x4b,
              localHeader[2] == 0x03, localHeader[3] == 0x04 else {
            return nil
        }

        let nameLen = UInt64(Self.readUInt16LE(localHeader, at: 26))
        let extraLen = UInt64(Self.readUInt16LE(localHeader, at: 28))
        let dataOffset = entry.localHeaderOffset + 30 + nameLen + extraLen
        guard dataOffset + entry.compressedSize <= fileSize else { return nil }

        do { try handle.seek(toOffset: dataOffset) } catch { return nil }
        guard let payload = try? handle.read(upToCount: Int(entry.compressedSize)),
              payload.count == Int(entry.compressedSize) else {
            return nil
        }

        if entry.compressionMethod == 0 {
            return payload
        }
        guard entry.compressionMethod == 8 else { return nil }

        // Raw RFC 1951 deflate via Apple Compression framework (COMPRESSION_ZLIB)
        let dstCapacity = min(max(Int(entry.uncompressedSize) + 512, 8192), 12_582_912)
        var output = Data(count: dstCapacity)
        let decodedSize = payload.withUnsafeBytes { srcBuf -> Int in
            guard let srcBase = srcBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return output.withUnsafeMutableBytes { dstBuf in
                guard let dstBase = dstBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstBase,
                    dstCapacity,
                    srcBase,
                    payload.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedSize > 0 else { return nil }
        output.count = decodedSize
        return output
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}

// MARK: - XMLParser Delegates for DOCX / XLSX / PPTX

private final class RelationshipsXMLDelegate: NSObject, XMLParserDelegate {
    var targets: [String: String] = [:]

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard OfficeDocumentParser.localName(elementName) == "Relationship" else { return }
        if let id = attributeDict["Id"], let target = attributeDict["Target"] {
            targets[id] = target
        }
    }
}

private final class DocxXMLDelegate: NSObject, XMLParserDelegate {
    var blocks: [OfficeWordBlock] = []

    private var nextBlockID = 0
    private var inTable = false
    private var currentTableRows: [[String]] = []
    private var currentRowCells: [String] = []
    private var currentCellParagraphs: [String] = []

    private var inParagraph = false
    private var currentParagraphText = ""
    private var currentHeadingLevel: Int? = nil
    private var currentIsListItem = false
    private var inTextRun = false

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = OfficeDocumentParser.localName(elementName)
        switch local {
        case "tbl":
            inTable = true
            currentTableRows = []
        case "tr":
            if inTable { currentRowCells = [] }
        case "tc":
            if inTable { currentCellParagraphs = [] }
        case "p":
            inParagraph = true
            currentParagraphText = ""
            currentHeadingLevel = nil
            currentIsListItem = false
        case "pStyle":
            if inParagraph, let val = OfficeDocumentParser.attribute(attributeDict, localName: "val") {
                currentHeadingLevel = parseHeadingLevel(styleValue: val)
            }
        case "numPr":
            if inParagraph { currentIsListItem = true }
        case "t":
            if inParagraph { inTextRun = true }
        case "tab":
            if inParagraph { currentParagraphText.append("\t") }
        case "br", "cr":
            if inParagraph { currentParagraphText.append("\n") }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inTextRun {
            currentParagraphText.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = OfficeDocumentParser.localName(elementName)
        switch local {
        case "t":
            inTextRun = false
        case "p":
            let cleaned = currentParagraphText.trimmingCharacters(in: .whitespacesAndNewlines)
            if inTable {
                if !cleaned.isEmpty { currentCellParagraphs.append(cleaned) }
            } else if !cleaned.isEmpty && blocks.count < 160 {
                let id = nextBlockID
                nextBlockID += 1
                if let level = currentHeadingLevel {
                    blocks.append(.heading(id: id, level: level, text: cleaned))
                } else if currentIsListItem {
                    blocks.append(.bullet(id: id, text: cleaned))
                } else {
                    blocks.append(.paragraph(id: id, text: cleaned))
                }
            }
            inParagraph = false
            currentParagraphText = ""
            currentHeadingLevel = nil
            currentIsListItem = false
        case "tc":
            if inTable {
                currentRowCells.append(currentCellParagraphs.joined(separator: " "))
                currentCellParagraphs = []
            }
        case "tr":
            if inTable && !currentRowCells.isEmpty && currentTableRows.count < 40 {
                currentTableRows.append(currentRowCells)
            }
            currentRowCells = []
        case "tbl":
            if inTable && !currentTableRows.isEmpty && blocks.count < 160 {
                let headers = currentTableRows[0]
                let rows = Array(currentTableRows.dropFirst())
                let id = nextBlockID
                nextBlockID += 1
                blocks.append(.table(id: id, headers: headers, rows: rows))
            }
            inTable = false
            currentTableRows = []
        default:
            break
        }
    }

    private func parseHeadingLevel(styleValue: String) -> Int? {
        let lower = styleValue.lowercased()
        if lower == "title" { return 1 }
        if lower == "subtitle" { return 2 }
        if lower.hasPrefix("heading") || lower.hasPrefix("标题") {
            let digits = lower.filter(\.isNumber)
            return min(max(Int(digits) ?? 1, 1), 3)
        }
        if lower == "1" || lower == "2" || lower == "3" {
            return Int(lower)
        }
        return nil
    }
}

private final class SharedStringsXMLDelegate: NSObject, XMLParserDelegate {
    var strings: [String] = []
    private var inSI = false
    private var inT = false
    private var current = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = OfficeDocumentParser.localName(elementName)
        if local == "si" {
            inSI = true
            current = ""
        } else if local == "t" && inSI {
            inT = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inT { current.append(string) }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = OfficeDocumentParser.localName(elementName)
        if local == "t" {
            inT = false
        } else if local == "si" {
            strings.append(current)
            inSI = false
            current = ""
        }
    }
}

private final class WorkbookXMLDelegate: NSObject, XMLParserDelegate {
    var sheets: [(name: String, relID: String?)] = []

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard OfficeDocumentParser.localName(elementName) == "sheet" else { return }
        let name = attributeDict["name"] ?? "Sheet\(sheets.count + 1)"
        let relID = OfficeDocumentParser.attribute(attributeDict, localName: "id")
        sheets.append((name, relID))
    }
}

private final class WorksheetXMLDelegate: NSObject, XMLParserDelegate {
    private let sharedStrings: [String]
    private let maxRows: Int
    private var rawRows: [[Int: String]] = []
    private var maxColIndex = -1
    var totalRowCount = 0

    private var inRow = false
    private var currentRowCells: [Int: String] = [:]
    private var nextImplicitCol = 0

    private var inCell = false
    private var currentCellCol = 0
    private var currentCellType = ""
    private var inValue = false
    private var inInlineText = false
    private var currentBuffer = ""

    init(sharedStrings: [String], maxRows: Int) {
        self.sharedStrings = sharedStrings
        self.maxRows = maxRows
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = OfficeDocumentParser.localName(elementName)
        switch local {
        case "row":
            inRow = true
            currentRowCells = [:]
            nextImplicitCol = 0
        case "c":
            guard inRow else { return }
            inCell = true
            currentCellType = attributeDict["t"] ?? ""
            if let ref = attributeDict["r"], let col = OfficeDocumentParser.excelColumnIndex(fromCellRef: ref) {
                currentCellCol = col
                nextImplicitCol = col + 1
            } else {
                currentCellCol = nextImplicitCol
                nextImplicitCol += 1
            }
            currentBuffer = ""
        case "v":
            if inCell {
                inValue = true
                currentBuffer = ""
            }
        case "t":
            if inCell && currentCellType == "inlineStr" {
                inInlineText = true
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inValue || inInlineText {
            currentBuffer.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = OfficeDocumentParser.localName(elementName)
        switch local {
        case "v":
            inValue = false
        case "t":
            inInlineText = false
        case "c":
            if inCell {
                let raw = currentBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolved: String
                switch currentCellType {
                case "s":
                    if let idx = Int(raw), idx >= 0, idx < sharedStrings.count {
                        resolved = sharedStrings[idx]
                    } else {
                        resolved = ""
                    }
                case "b":
                    resolved = (raw == "1" || raw.lowercased() == "true") ? "TRUE" : "FALSE"
                case "inlineStr", "str", "e":
                    resolved = raw
                default:
                    resolved = formatExcelNumeric(raw)
                }
                if !resolved.isEmpty && currentCellCol < 32 {
                    currentRowCells[currentCellCol] = resolved
                    if currentCellCol > maxColIndex {
                        maxColIndex = currentCellCol
                    }
                }
            }
            inCell = false
            currentBuffer = ""
        case "row":
            if inRow && !currentRowCells.isEmpty {
                totalRowCount += 1
                if rawRows.count < maxRows {
                    rawRows.append(currentRowCells)
                }
            }
            inRow = false
            currentRowCells = [:]
        default:
            break
        }
    }

    func buildMatrix() -> [[String]] {
        guard !rawRows.isEmpty, maxColIndex >= 0 else { return [] }
        let colCount = min(maxColIndex + 1, 24)
        return rawRows.map { rowMap in
            (0..<colCount).map { col in rowMap[col] ?? "" }
        }
    }

    private func formatExcelNumeric(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        guard let dbl = Double(raw), dbl.isFinite else { return raw }
        // Clean floating point representation artifacts (e.g. 12.300000000000001 -> 12.3, 12800.0 -> 12800)
        if abs(dbl.rounded() - dbl) < 1e-9 && abs(dbl) < 1e15 {
            return String(Int64(dbl.rounded()))
        }
        let rounded = (dbl * 10_000).rounded() / 10_000
        return String(format: "%g", rounded)
    }
}

private final class PresentationOrderXMLDelegate: NSObject, XMLParserDelegate {
    var slideRelIDs: [String] = []

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard OfficeDocumentParser.localName(elementName) == "sldId" else { return }
        if let relID = OfficeDocumentParser.attribute(attributeDict, localName: "id") {
            slideRelIDs.append(relID)
        }
    }
}

private final class SlideXMLDelegate: NSObject, XMLParserDelegate {
    var title: String? = nil
    var subtitle: String? = nil
    var bullets: [String] = []
    var tables: [[[String]]] = []

    private var inShape = false
    private var shapeRole: ShapeRole = .body
    private var shapeParagraphs: [String] = []

    private var inTable = false
    private var currentTableRows: [[String]] = []
    private var currentRowCells: [String] = []
    private var currentCellParagraphs: [String] = []

    private var inParagraph = false
    private var currentParagraph = ""
    private var inTextRun = false

    private enum ShapeRole {
        case title
        case subtitle
        case body
        case ignored // slideNum, footer, date
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = OfficeDocumentParser.localName(elementName)
        switch local {
        case "sp":
            inShape = true
            shapeRole = .body
            shapeParagraphs = []
        case "ph":
            if inShape, let phType = attributeDict["type"]?.lowercased() {
                if phType == "title" || phType == "ctrtitle" {
                    shapeRole = .title
                } else if phType == "subtitle" {
                    shapeRole = .subtitle
                } else if phType == "sldnum" || phType == "dt" || phType == "ftr" || phType == "hdr" {
                    shapeRole = .ignored
                }
            }
        case "cNvPr":
            if inShape, let name = attributeDict["name"]?.lowercased() {
                if shapeRole == .body && (name.contains("title") || name.contains("标题")) && !name.contains("subtitle") {
                    shapeRole = .title
                } else if shapeRole == .body && name.contains("subtitle") {
                    shapeRole = .subtitle
                }
            }
        case "tbl":
            inTable = true
            currentTableRows = []
        case "tr":
            if inTable { currentRowCells = [] }
        case "tc":
            if inTable { currentCellParagraphs = [] }
        case "p":
            inParagraph = true
            currentParagraph = ""
        case "t":
            if inParagraph { inTextRun = true }
        case "br":
            if inParagraph { currentParagraph.append("\n") }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inTextRun { currentParagraph.append(string) }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = OfficeDocumentParser.localName(elementName)
        switch local {
        case "t":
            inTextRun = false
        case "p":
            let cleaned = currentParagraph.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                if inTable {
                    currentCellParagraphs.append(cleaned)
                } else if inShape {
                    shapeParagraphs.append(cleaned)
                }
            }
            inParagraph = false
            currentParagraph = ""
        case "tc":
            if inTable {
                currentRowCells.append(currentCellParagraphs.joined(separator: " "))
                currentCellParagraphs = []
            }
        case "tr":
            if inTable && !currentRowCells.isEmpty && currentTableRows.count < 30 {
                currentTableRows.append(currentRowCells)
            }
            currentRowCells = []
        case "tbl":
            if inTable && !currentTableRows.isEmpty {
                tables.append(currentTableRows)
            }
            inTable = false
            currentTableRows = []
        case "sp":
            if inShape && !shapeParagraphs.isEmpty && shapeRole != .ignored {
                let joined = shapeParagraphs.joined(separator: " ")
                switch shapeRole {
                case .title:
                    if title == nil {
                        title = joined
                    } else {
                        bullets.append(contentsOf: shapeParagraphs)
                    }
                case .subtitle:
                    if subtitle == nil {
                        subtitle = joined
                    } else {
                        bullets.append(contentsOf: shapeParagraphs)
                    }
                case .body:
                    if title == nil && shapeParagraphs.count == 1 && joined.count <= 90 && bullets.isEmpty {
                        title = joined
                    } else {
                        bullets.append(contentsOf: shapeParagraphs)
                    }
                case .ignored:
                    break
                }
            }
            inShape = false
            shapeParagraphs = []
        default:
            break
        }
    }
}
