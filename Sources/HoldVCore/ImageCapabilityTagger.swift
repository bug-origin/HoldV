import Foundation

// MARK: - Copy-Time Pre-Detected Image Capability Tags

/// Structured capability tags stamped automatically at copy time by Apple Vision pre-detection
/// (`MediaContentIndexer`) so Quick Peek, Auto-Redaction, and List rows know
/// immediately what an image contains (Table, QR, Privacy/Face, Code, Document, Subject)
/// with zero re-scanning delay.
public enum ImageCapabilityTag: String, CaseIterable, Hashable, Sendable {
    case qr
    case privacy
    case face
    case table
    case code
    case document
    case subject

    /// Machine-readable prefix stored alongside bilingual scene tags inside `visualTags`
    /// (zero SQLite schema migration required; stripped automatically from display tags).
    public static let tokenPrefix = "hv_cap:"

    public var encodedToken: String {
        Self.tokenPrefix + rawValue
    }

    public var displayBadge: String {
        switch self {
        case .qr: L10n.pick(zh: "二维码", en: "QR")
        case .privacy: L10n.pick(zh: "隐私", en: "Privacy")
        case .face: L10n.pick(zh: "人脸", en: "Face")
        case .table: L10n.pick(zh: "表格", en: "Table")
        case .code: L10n.pick(zh: "代码", en: "Code")
        case .document: L10n.pick(zh: "文档", en: "Doc")
        case .subject: L10n.pick(zh: "主体", en: "Subject")
        }
    }

    /// Bilingual searchable aliases appended when this capability is detected so users can search
    /// "表格", "二维码", "隐私", "人脸", "代码" directly in HoldV search.
    public var searchAliases: [String] {
        switch self {
        case .qr: ["二维码", "qr", "qrcode"]
        case .privacy: ["隐私", "脱敏", "privacy"]
        case .face: ["人脸", "人像", "face"]
        case .table: ["表格", "报表", "table"]
        case .code: ["代码", "终端", "报错", "code", "terminal"]
        case .document: ["文档", "扫描", "document"]
        case .subject: ["主体", "抠图", "subject"]
        }
    }

    /// Canonical priority order for the single calm capability tag shown in list subtitles.
    public static let displayPriority: [ImageCapabilityTag] = [
        .qr, .privacy, .table, .code, .document, .subject, .face
    ]

    public static func primaryDisplayTag(from tags: Set<ImageCapabilityTag>) -> ImageCapabilityTag? {
        for candidate in displayPriority where tags.contains(candidate) {
            return candidate
        }
        return nil
    }

    /// Decodes stamped `hv_cap:*` capability tags from an item's `visualTags` string in O(tokens).
    public static func decode(from visualTags: String?) -> Set<ImageCapabilityTag> {
        guard let visualTags, !visualTags.isEmpty else { return [] }
        var result = Set<ImageCapabilityTag>()
        for raw in visualTags.split(whereSeparator: \.isWhitespace) {
            guard raw.hasPrefix(tokenPrefix) else { continue }
            let key = String(raw.dropFirst(tokenPrefix.count)).lowercased()
            if let tag = ImageCapabilityTag(rawValue: key) {
                result.insert(tag)
            }
        }
        return result
    }

    /// Merges structured capability tokens and bilingual search aliases cleanly into `visualTags`,
    /// preserving existing scene tags without duplicating tokens.
    public static func encode(_ tags: Set<ImageCapabilityTag>, into existingVisualTags: String?) -> String? {
        var tokens: [String] = []
        var seen = Set<String>()

        func appendUnique(_ token: String) {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                tokens.append(trimmed)
            }
        }

        if let existingVisualTags {
            for raw in existingVisualTags.split(whereSeparator: \.isWhitespace) {
                let s = String(raw)
                if !s.hasPrefix(tokenPrefix) {
                    appendUnique(s)
                }
            }
        }

        for tag in displayPriority where tags.contains(tag) {
            appendUnique(tag.encodedToken)
            for alias in tag.searchAliases {
                appendUnique(alias)
            }
        }

        return tokens.isEmpty ? nil : tokens.joined(separator: " ")
    }

    /// Fast `<0.2ms` heuristic detecting genuine code / terminal / stack-trace screenshots from OCR
    /// without false positives on regular prose, tables, or chat messages.
    public static func looksLikeCodeScreenshot(_ ocr: String) -> Bool {
        let lines = ocr
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard lines.count >= 3, ocr.count >= 36 else { return false }

        var codeSignals = 0
        for line in lines {
            if line.hasPrefix("import ") || line.hasPrefix("func ") || line.hasPrefix("struct ")
                || line.hasPrefix("class ") || line.hasPrefix("enum ") || line.hasPrefix("def ")
                || line.hasPrefix("const ") || line.hasPrefix("let ") || line.hasPrefix("var ")
                || line.hasPrefix("return ") || line.hasPrefix("export ") || line.hasPrefix("async ")
                || line.hasPrefix("public ") || line.hasPrefix("private ") || line.hasPrefix("fn ")
                || line.hasPrefix("$ ") || line.hasPrefix("SELECT ") || line.hasPrefix("Traceback ") {
                codeSignals += 2
                continue
            }
            if line.contains("->") || line.contains("=>") || line.contains("();")
                || line.contains("{") || line.contains("}")
                || line.contains("Error:") || line.contains("Exception:")
                || line.contains("fatalError") || line.contains("nil") {
                codeSignals += 1
            }
        }
        return codeSignals >= 3
    }
}

// MARK: - 2D Spatial OCR Layout & Table Detector (Runs Directly on Apple Vision Bounding Boxes)

/// Normalized Vision OCR observation box (`0...1`, where `Y = 1` is top of image).
public struct SpatialTextBox: Equatable, Sendable {
    public let text: String
    public let minX: Double
    public let maxX: Double
    public let midY: Double
    public let height: Double

    public init(text: String, minX: Double, maxX: Double, midY: Double, height: Double) {
        self.text = text
        self.minX = minX
        self.maxX = maxX
        self.midY = midY
        self.height = height
    }
}

public struct SpatialOCRLayout: Equatable, Sendable {
    /// Clean row-ordered lines where horizontally separated table cells on the same row are tab-joined.
    public let formattedLines: [String]
    /// True when the 2D text boxes exhibit aligned multi-column tabular structure.
    public let isTable: Bool
    /// Number of aligned multi-column rows detected.
    public let alignedRowCount: Int
    /// Number of vertically aligned column anchors detected.
    public let alignedColumnCount: Int
    /// Pre-built 2D table cell grid when `isTable == true`.
    public let extractedTableRows: [[String]]?

    public init(
        formattedLines: [String],
        isTable: Bool,
        alignedRowCount: Int,
        alignedColumnCount: Int,
        extractedTableRows: [[String]]? = nil
    ) {
        self.formattedLines = formattedLines
        self.isTable = isTable
        self.alignedRowCount = alignedRowCount
        self.alignedColumnCount = alignedColumnCount
        self.extractedTableRows = extractedTableRows
    }
}

public enum VisionSpatialLayoutAnalyzer {
    /// Clusters 2D Vision OCR text boxes into horizontal rows, detects genuine multi-column tables
    /// by verifying both horizontal cell separation AND vertical column alignment across rows, and
    /// immediately builds the aligned `[[String]]` cell grid for zero-latency table extraction.
    public static func analyze(_ rawBoxes: [SpatialTextBox]) -> SpatialOCRLayout {
        let boxes = rawBoxes.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !boxes.isEmpty else {
            return SpatialOCRLayout(formattedLines: [], isTable: false, alignedRowCount: 0, alignedColumnCount: 0)
        }

        // Sort top-to-bottom (Vision Y=1 is top)
        let sortedByY = boxes.sorted { lhs, rhs in
            if abs(lhs.midY - rhs.midY) > 0.002 {
                return lhs.midY > rhs.midY
            }
            return lhs.minX < rhs.minX
        }

        let heights = sortedByY.map(\.height).sorted()
        let medianH = heights[heights.count / 2]
        let rowTolerance = max(0.012, medianH * 0.65)

        // Group into horizontal rows
        var rows: [[SpatialTextBox]] = []
        for box in sortedByY {
            if let lastIdx = rows.indices.last {
                let avgY = rows[lastIdx].map(\.midY).reduce(0.0, +) / Double(rows[lastIdx].count)
                if abs(box.midY - avgY) <= rowTolerance {
                    rows[lastIdx].append(box)
                    continue
                }
            }
            rows.append([box])
        }

        // Sort each row left-to-right and format into clean row-preserved OCR lines
        var formattedLines: [String] = []
        var candidateTableRows: [[SpatialTextBox]] = []

        for idx in rows.indices {
            rows[idx].sort { $0.minX < $1.minX }
            let row = rows[idx]

            // Merge horizontally adjacent boxes into logical cells (gap < 0.022 = same cell phrase)
            var mergedCells: [SpatialTextBox] = []
            for box in row {
                let trimmed = box.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if let prev = mergedCells.last, (box.minX - prev.maxX) < 0.022 {
                    mergedCells[mergedCells.count - 1] = SpatialTextBox(
                        text: prev.text + " " + trimmed,
                        minX: prev.minX,
                        maxX: max(prev.maxX, box.maxX),
                        midY: (prev.midY + box.midY) * 0.5,
                        height: max(prev.height, box.height)
                    )
                } else {
                    mergedCells.append(SpatialTextBox(
                        text: trimmed,
                        minX: box.minX,
                        maxX: box.maxX,
                        midY: box.midY,
                        height: box.height
                    ))
                }
            }

            guard !mergedCells.isEmpty else { continue }
            if mergedCells.count >= 2 {
                formattedLines.append(mergedCells.map(\.text).joined(separator: "\t"))
                // Exclude classic 2-part key: value rows (e.g. "手机号："  "138-1234-5678") from table voting
                let firstText = mergedCells[0].text
                let looksLikeKeyValuePair = mergedCells.count == 2
                    && (firstText.hasSuffix(":") || firstText.hasSuffix("：") || firstText.hasSuffix("="))
                if !looksLikeKeyValuePair {
                    candidateTableRows.append(mergedCells)
                }
            } else {
                formattedLines.append(mergedCells[0].text)
            }
        }

        // Verify genuine 2D table geometry:
        // At least 3 multi-column rows (or 2 rows with >= 3 columns each),
        // AND at least 2 distinct vertically aligned column anchors shared across >= 2 rows.
        let hasEnoughRows = candidateTableRows.count >= 3
            || candidateTableRows.filter({ $0.count >= 3 }).count >= 2
        guard hasEnoughRows else {
            return SpatialOCRLayout(
                formattedLines: formattedLines,
                isTable: false,
                alignedRowCount: candidateTableRows.count,
                alignedColumnCount: 0
            )
        }

        // Cluster cell minX starts into vertical column anchors
        struct AnchorCluster {
            var centerX: Double
            var rowIndices: Set<Int>
        }

        var clusters: [AnchorCluster] = []
        let anchorTolerance = 0.065

        for (rIdx, row) in candidateTableRows.enumerated() {
            for cell in row {
                if let matchIdx = clusters.indices.min(by: { abs(clusters[$0].centerX - cell.minX) < abs(clusters[$1].centerX - cell.minX) }),
                   abs(clusters[matchIdx].centerX - cell.minX) <= anchorTolerance {
                    let count = Double(clusters[matchIdx].rowIndices.count)
                    clusters[matchIdx].centerX = (clusters[matchIdx].centerX * count + cell.minX) / (count + 1.0)
                    clusters[matchIdx].rowIndices.insert(rIdx)
                } else {
                    clusters.append(AnchorCluster(centerX: cell.minX, rowIndices: [rIdx]))
                }
            }
        }

        let alignedColumns = clusters
            .filter { $0.rowIndices.count >= 2 }
            .sorted { $0.centerX < $1.centerX }
        let alignedRowSet = alignedColumns.reduce(into: Set<Int>()) { acc, col in
            acc.formUnion(col.rowIndices)
        }

        let isTable = alignedColumns.count >= 2
            && (alignedRowSet.count >= 3 || (alignedColumns.count >= 3 && alignedRowSet.count >= 2))

        guard isTable else {
            return SpatialOCRLayout(
                formattedLines: formattedLines,
                isTable: false,
                alignedRowCount: alignedRowSet.count,
                alignedColumnCount: alignedColumns.count
            )
        }

        // Project aligned rows onto sorted column anchors (<0.2ms) for 0ms instant table extraction
        let anchors = Array(alignedColumns.prefix(10)).map(\.centerX)
        var gridRows: [[String]] = []
        for (rIdx, row) in candidateTableRows.enumerated() where alignedRowSet.contains(rIdx) {
            var cells = [String](repeating: "", count: anchors.count)
            for box in row {
                var bestCol = 0
                var bestDist = Double.greatestFiniteMagnitude
                for (cIdx, anchor) in anchors.enumerated() {
                    let d = abs(box.minX - anchor)
                    if d < bestDist {
                        bestDist = d
                        bestCol = cIdx
                    }
                }
                if cells[bestCol].isEmpty {
                    cells[bestCol] = box.text
                } else {
                    cells[bestCol] += " " + box.text
                }
            }
            if cells.contains(where: { !$0.isEmpty }) {
                gridRows.append(cells)
            }
        }

        return SpatialOCRLayout(
            formattedLines: formattedLines,
            isTable: true,
            alignedRowCount: alignedRowSet.count,
            alignedColumnCount: alignedColumns.count,
            extractedTableRows: gridRows.count >= 2 ? gridRows : nil
        )
    }
}
