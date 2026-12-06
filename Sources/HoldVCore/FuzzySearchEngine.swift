import Foundation

public enum SearchMatchSource: Equatable, Sendable {
    case standard
    case ocrText(String)
    case visualTag(String)
}

public struct SearchMatch: Identifiable, Equatable, Sendable {
    public var id: UUID { item.id }
    public let item: ClipboardItem
    public let score: Int
    public let titleHighlightRanges: [Range<String.Index>]
    public let matchSource: SearchMatchSource

    public init(
        item: ClipboardItem,
        score: Int,
        titleHighlightRanges: [Range<String.Index>],
        matchSource: SearchMatchSource = .standard
    ) {
        self.item = item
        self.score = score
        self.titleHighlightRanges = titleHighlightRanges
        self.matchSource = matchSource
    }
}

/// Fast, zero-jank search engine combining prefix, substring, multi-token,
/// source-app/type alias matching, and ordered fuzzy subsequence scoring.
public enum FuzzySearchEngine {

    public static func search(
        items: [ClipboardItem],
        query: String,
        category: CategoryFilter
    ) -> [SearchMatch] {
        let filteredByCategory = items.filter { category.matches($0) }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else {
            return filteredByCategory.map {
                SearchMatch(item: $0, score: 0, titleHighlightRanges: [])
            }
        }

        let tokens = trimmed
            .split(whereSeparator: \.isWhitespace)
            .map { String($0).lowercased() }

        // Pre-compute once per search whether each token could possibly match a semantic language or file-format alias.
        // Eliminates O(N) semantic analysis on normal queries like "xcode 986", keeping 1,000-item search under 20ms.
        let tokenMayMatchSemantic = tokens.map { token in
            allKnownSemanticKeywords.contains { $0.contains(token) }
        }

        var results: [SearchMatch] = []
        results.reserveCapacity(min(filteredByCategory.count, 64))

        for item in filteredByCategory {
            if let match = evaluate(
                item: item,
                fullQuery: trimmed.lowercased(),
                tokens: tokens,
                tokenMayMatchSemantic: tokenMayMatchSemantic
            ) {
                results.append(match)
            }
        }

        results.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            if lhs.item.isPinned != rhs.item.isPinned {
                return lhs.item.isPinned && !rhs.item.isPinned
            }
            return lhs.item.updatedAt > rhs.item.updatedAt
        }

        return results
    }

    private static func evaluate(
        item: ClipboardItem,
        fullQuery: String,
        tokens: [String],
        tokenMayMatchSemantic: [Bool]
    ) -> SearchMatch? {
        let title = item.title
        let aliasRaw = item.customAlias
        let aliasLower = (aliasRaw?.isEmpty == false) ? aliasRaw!.lowercased() : nil
        let bodyLower = item.plainText.lowercased()
        let appLower = (item.sourceAppName ?? "").lowercased()
        let aliases = item.kind.searchAliases
        let ocrRaw = item.ocrText
        let ocrLower = (ocrRaw?.isEmpty == false) ? ocrRaw!.lowercased() : nil
        let tagsRaw = item.visualTags
        let tagsLower = (tagsRaw?.isEmpty == false) ? tagsRaw!.lowercased() : nil
        var lazySemanticTokens: [String]?

        // Every whitespace-separated token must match somewhere (alias, title, body, app name, OCR/subtitle, visual tags, or semantic alias).
        var totalScore = 0
        var highlightRanges: [Range<String.Index>] = []
        var matchSource: SearchMatchSource = .standard

        // Bonus for full-phrase match (custom alias takes highest priority!)
        if let aliasLower, aliasLower.contains(fullQuery) {
            totalScore += aliasLower.hasPrefix(fullQuery) ? 380 : 280
        } else if let exactRange = title.range(of: fullQuery, options: [.caseInsensitive, .diacriticInsensitive]) {
            totalScore += exactRange.lowerBound == title.startIndex ? 300 : 200
            highlightRanges.append(exactRange)
        } else if bodyLower.contains(fullQuery) {
            totalScore += 140
        } else if let ocrLower, ocrLower.contains(fullQuery), let ocrRaw {
            totalScore += 135
            matchSource = .ocrText(extractSnippet(around: fullQuery, in: ocrRaw))
        } else if let tagsLower, tagsLower.contains(fullQuery) {
            totalScore += 115
            let display = VisionTagDictionary.displayTags(fromSearchableText: tagsRaw, limit: 3).joined(separator: " · ")
            matchSource = .visualTag(display.isEmpty ? fullQuery : display)
        }

        for (tokenIdx, token) in tokens.enumerated() {
            if let aliasLower, aliasLower.contains(token) {
                totalScore += aliasLower.hasPrefix(token) ? 160 : 125
                continue
            }

            if let tokenRange = title.range(of: token, options: [.caseInsensitive, .diacriticInsensitive]) {
                totalScore += tokenRange.lowerBound == title.startIndex ? 120 : 85
                highlightRanges.append(tokenRange)
                continue
            }

            if bodyLower.contains(token) {
                totalScore += 65
                continue
            }

            if !appLower.isEmpty && appLower.contains(token) {
                totalScore += 55
                continue
            }

            if let ocrLower, ocrLower.contains(token), let ocrRaw {
                totalScore += 68
                if case .standard = matchSource {
                    matchSource = .ocrText(extractSnippet(around: token, in: ocrRaw))
                }
                continue
            }

            if let tagsLower, tagsLower.contains(token) {
                totalScore += 58
                if case .standard = matchSource {
                    let display = VisionTagDictionary.displayTags(fromSearchableText: tagsRaw, limit: 3).joined(separator: " · ")
                    matchSource = .visualTag(display.isEmpty ? token : display)
                }
                continue
            }

            if aliases.contains(where: { $0.contains(token) }) {
                totalScore += 45
                continue
            }

            // Only run semantic alias extraction when the query token is a known language / format / insight keyword
            if tokenMayMatchSemantic[tokenIdx] {
                let extraTokens: [String]
                if let cached = lazySemanticTokens {
                    extraTokens = cached
                } else {
                    let computed = semanticSearchTokens(for: item)
                    lazySemanticTokens = computed
                    extraTokens = computed
                }
                if extraTokens.contains(where: { $0.contains(token) }) {
                    totalScore += 48
                    continue
                }
            }

            // Fall back to ordered fuzzy subsequence against title or app name
            if let (fuzzyScore, ranges) = fuzzySubsequenceMatch(query: token, in: title) {
                totalScore += fuzzyScore
                highlightRanges.append(contentsOf: ranges)
                continue
            }

            if !appLower.isEmpty, fuzzySubsequenceMatch(query: token, in: appLower) != nil {
                totalScore += 25
                continue
            }

            // Token didn't match anywhere -> exclude item
            return nil
        }

        // Gentle tie-breaker bonus for pinned & frequently used items
        if item.isPinned {
            totalScore += 15
        }
        totalScore += min(item.useCount * 2, 20)

        let mergedRanges = mergeRanges(highlightRanges, in: title)
        return SearchMatch(
            item: item,
            score: totalScore,
            titleHighlightRanges: mergedRanges,
            matchSource: matchSource
        )
    }

    private static func extractSnippet(around needle: String, in haystack: String, maxChars: Int = 34) -> String {
        let collapsed = haystack
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        guard let range = collapsed.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return String(collapsed.prefix(maxChars)).trimmingCharacters(in: .whitespaces)
        }

        let leadingContext = 10
        var start = range.lowerBound
        for _ in 0..<leadingContext where start > collapsed.startIndex {
            start = collapsed.index(before: start)
        }

        var end = start
        var count = 0
        while end < collapsed.endIndex && count < maxChars {
            end = collapsed.index(after: end)
            count += 1
        }

        let core = String(collapsed[start..<end]).trimmingCharacters(in: .whitespaces)
        let prefix = start > collapsed.startIndex ? "…" : ""
        let suffix = end < collapsed.endIndex ? "…" : ""
        return "\(prefix)\(core)\(suffix)"
    }

    private static let allKnownSemanticKeywords: [String] = {
        var set = Set<String>([
            "word", "doc", "docx", "excel", "xls", "xlsx", "ppt", "pptx", "powerpoint",
            "pages", "numbers", "keynote", "pdf", "文档", "表格", "电子表格", "演示", "幻灯片",
            "video", "视频", "mp4", "mov", "m4v", "mkv", "avi", "webm",
            "audio", "music", "音频", "音乐", "mp3", "m4a", "wav", "flac", "aac", "ogg", "aiff",
            "archive", "zip", "压缩包", "tar", "gz", "tgz", "7z", "rar", "dmg",
            "markdown", "md", "csv", "tsv", "table",
            "jwt", "token", "auth", "timestamp", "时间戳", "epoch", "date",
            "uuid", "guid", "email", "mail", "邮箱", "ip", "ipv4", "网络",
            "phone", "tel", "手机", "电话", "log", "error", "stack", "日志", "报错",
            "env", "config", "header", "配置"
        ])
        for lang in CodeLanguage.allCases {
            for token in lang.searchTokens {
                set.insert(token)
            }
        }
        return Array(set)
    }()

    private static func semanticSearchTokens(for item: ClipboardItem) -> [String] {
        switch item.kind {
        case .file:
            var out: [String] = []
            for path in item.filePaths.prefix(5) {
                out.append(contentsOf: FilePreviewCategory.searchKeywords(forPath: path))
            }
            return out
        case .code, .text:
            return TextSemanticAnalyzer.quickBadgeAndTokens(forText: item.plainText, kind: item.kind).searchTokens
        default:
            return []
        }
    }

    /// Ordered character subsequence matcher with word-boundary & adjacency bonuses.
    private static func fuzzySubsequenceMatch(
        query: String,
        in target: String
    ) -> (score: Int, ranges: [Range<String.Index>])? {
        guard !query.isEmpty, query.count <= 48, !target.isEmpty else { return nil }

        let queryChars = Array(query.lowercased())
        var qIndex = 0
        var ranges: [Range<String.Index>] = []
        var score = 0
        var previousMatchedIndex: String.Index?
        var previousChar: Character?

        var currentIndex = target.startIndex
        while currentIndex < target.endIndex && qIndex < queryChars.count {
            let char = target[currentIndex]
            let lowered = Character(String(char).lowercased())
            let nextIndex = target.index(after: currentIndex)

            if lowered == queryChars[qIndex] {
                ranges.append(currentIndex..<nextIndex)
                score += 8

                if let prev = previousMatchedIndex, target.index(after: prev) == currentIndex {
                    score += 10 // Consecutive match bonus
                }
                if previousChar == nil || previousChar == " " || previousChar == "/" || previousChar == "." || previousChar == "_" || previousChar == "-" {
                    score += 8 // Word boundary bonus
                }

                previousMatchedIndex = currentIndex
                qIndex += 1
            }

            previousChar = char
            currentIndex = nextIndex
        }

        guard qIndex == queryChars.count else { return nil }
        // Require reasonable compactness so very long strings don't produce noisy matches
        let densityPenalty = max(0, (target.count - queryChars.count) / 20)
        return (max(10, score - densityPenalty), ranges)
    }

    private static func mergeRanges(
        _ ranges: [Range<String.Index>],
        in string: String
    ) -> [Range<String.Index>] {
        let valid = ranges
            .filter { $0.lowerBound >= string.startIndex && $0.upperBound <= string.endIndex && $0.lowerBound < $0.upperBound }
            .sorted { $0.lowerBound < $1.lowerBound }

        guard !valid.isEmpty else { return [] }
        var merged: [Range<String.Index>] = [valid[0]]

        for range in valid.dropFirst() {
            let lastIndex = merged.count - 1
            if range.lowerBound <= merged[lastIndex].upperBound {
                let upper = max(merged[lastIndex].upperBound, range.upperBound)
                merged[lastIndex] = merged[lastIndex].lowerBound..<upper
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}
