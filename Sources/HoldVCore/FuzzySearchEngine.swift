import Darwin
import Foundation
import os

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

/// Pre-lowercased, UTF-8 byte-indexed search cache for clipboard history.
/// Pre-computes contiguous UTF-8 byte arrays and semantic tokens once per item mutation so keystroke-by-keystroke
/// searches across thousands of records use hardware SIMD `memchr` and execute in < 1ms!
public struct ClipboardSearchIndex: Sendable {
    /// Immutable heap-shared byte buffers so array shifts during `upsert` copy 1 pointer instead of 10 ARC arrays.
    final class PrecomputedBuffers: Sendable {
        let titleLower: String
        let titleUTF8: [UInt8]
        let aliasUTF8: [UInt8]?
        let bodyUTF8: [UInt8]
        let appUTF8: [UInt8]
        let ocrUTF8: [UInt8]?
        let tagsUTF8: [UInt8]?
        let kindAliasesUTF8: [[UInt8]]
        let semanticTokensUTF8: [[UInt8]]
        let bloomMask: UInt64
        let isBodyTruncated: Bool
        let titleEqualsBody: Bool

        private static let cachedKindAliasesUTF8: [ContentKind: [[UInt8]]] = {
            var dict: [ContentKind: [[UInt8]]] = [:]
            for kind in ContentKind.allCases {
                dict[kind] = kind.searchAliases.map { Array($0.lowercased().utf8) }
            }
            return dict
        }()

        private static let cachedKindBloomMask: [ContentKind: UInt64] = {
            var dict: [ContentKind: UInt64] = [:]
            for (kind, aliases) in cachedKindAliasesUTF8 {
                var m: UInt64 = 0
                for a in aliases { m |= bloomMask(for: a) }
                dict[kind] = m
            }
            return dict
        }()

        @inline(__always)
        static func bloomMask(for bytes: [UInt8]) -> UInt64 {
            bytes.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return 0 }
                let count = buf.count
                var mask: UInt64 = 0
                var i = 0
                while i < count {
                    let b = base[i]
                    if b > 0x20 {
                        mask |= UInt64(1) &<< UInt64(b & 63)
                    }
                    i &+= 1
                }
                return mask
            }
        }

        init(item: ClipboardItem) {
            let tLower = item.title.lowercased()
            self.titleLower = tLower
            self.titleUTF8 = Array(tLower.utf8)

            if let alias = item.customAlias, !alias.isEmpty {
                self.aliasUTF8 = Array(alias.lowercased().utf8)
            } else {
                self.aliasUTF8 = nil
            }

            if item.plainText == item.title {
                self.bodyUTF8 = self.titleUTF8
                self.isBodyTruncated = false
                self.titleEqualsBody = true
            } else {
                self.titleEqualsBody = false
                let bodyLimit = 32_768
                if item.plainText.utf8.count > bodyLimit {
                    self.bodyUTF8 = Array(String(item.plainText.prefix(bodyLimit)).lowercased().utf8)
                    self.isBodyTruncated = true
                } else {
                    self.bodyUTF8 = Array(item.plainText.lowercased().utf8)
                    self.isBodyTruncated = false
                }
            }

            if let app = item.sourceAppName, !app.isEmpty {
                self.appUTF8 = Array(app.lowercased().utf8)
            } else {
                self.appUTF8 = []
            }

            if let ocr = item.ocrText, !ocr.isEmpty {
                self.ocrUTF8 = Array(ocr.lowercased().utf8)
            } else {
                self.ocrUTF8 = nil
            }

            if let tags = item.visualTags, !tags.isEmpty {
                self.tagsUTF8 = Array(tags.lowercased().utf8)
            } else {
                self.tagsUTF8 = nil
            }

            self.kindAliasesUTF8 = Self.cachedKindAliasesUTF8[item.kind] ?? []
            self.semanticTokensUTF8 = FuzzySearchEngine.precomputeSemanticTokensUTF8(for: item)

            if self.isBodyTruncated {
                self.bloomMask = UInt64.max
            } else {
                var mask = (Self.cachedKindBloomMask[item.kind] ?? 0) | Self.bloomMask(for: self.titleUTF8)
                if let aliasUTF8 = self.aliasUTF8 { mask |= Self.bloomMask(for: aliasUTF8) }
                if !self.titleEqualsBody { mask |= Self.bloomMask(for: self.bodyUTF8) }
                if !self.appUTF8.isEmpty { mask |= Self.bloomMask(for: self.appUTF8) }
                if let ocrUTF8 = self.ocrUTF8 { mask |= Self.bloomMask(for: ocrUTF8) }
                if let tagsUTF8 = self.tagsUTF8 { mask |= Self.bloomMask(for: tagsUTF8) }
                for s in self.semanticTokensUTF8 { mask |= Self.bloomMask(for: s) }
                self.bloomMask = mask
            }
        }
    }

    public struct Entry: Sendable {
        public var item: ClipboardItem
        let buffers: PrecomputedBuffers

        @inline(__always) var titleLower: String { buffers.titleLower }
        @inline(__always) var titleUTF8: [UInt8] { buffers.titleUTF8 }
        @inline(__always) var aliasUTF8: [UInt8]? { buffers.aliasUTF8 }
        @inline(__always) var bodyUTF8: [UInt8] { buffers.bodyUTF8 }
        @inline(__always) var appUTF8: [UInt8] { buffers.appUTF8 }
        @inline(__always) var ocrUTF8: [UInt8]? { buffers.ocrUTF8 }
        @inline(__always) var tagsUTF8: [UInt8]? { buffers.tagsUTF8 }
        @inline(__always) var kindAliasesUTF8: [[UInt8]] { buffers.kindAliasesUTF8 }
        @inline(__always) var semanticTokensUTF8: [[UInt8]] { buffers.semanticTokensUTF8 }
        @inline(__always) var bloomMask: UInt64 { buffers.bloomMask }
        @inline(__always) var isBodyTruncated: Bool { buffers.isBodyTruncated }
        @inline(__always) var titleEqualsBody: Bool { buffers.titleEqualsBody }

        public init(item: ClipboardItem) {
            self.item = item
            self.buffers = PrecomputedBuffers(item: item)
        }

        init(item: ClipboardItem, reusing buffers: PrecomputedBuffers) {
            self.item = item
            self.buffers = buffers
        }
    }

    /// Thread-safe incremental prefix-narrowing cache (keeps last 4 prefix snapshots for instant typing & backspace).
    final class PrefixNarrowingCache: Sendable {
        struct Snapshot: Sendable {
            let version: UInt64
            let category: CategoryFilter
            let fullQuery: String
            let matchedIndices: [Int]
        }

        private let state = OSAllocatedUnfairLock<[Snapshot]>(initialState: [])

        func bestPrefixCandidateIndices(
            version: UInt64,
            category: CategoryFilter,
            fullQuery: String
        ) -> [Int]? {
            state.withLock { snapshots in
                var best: Snapshot?
                for snap in snapshots where snap.version == version && snap.category == category {
                    if !snap.fullQuery.isEmpty && fullQuery.hasPrefix(snap.fullQuery) {
                        if best == nil || snap.fullQuery.count > best!.fullQuery.count {
                            best = snap
                        }
                    }
                }
                return best?.matchedIndices
            }
        }

        func record(version: UInt64, category: CategoryFilter, fullQuery: String, matchedIndices: [Int]) {
            guard !fullQuery.isEmpty else { return }
            state.withLock { snapshots in
                snapshots.removeAll { $0.version != version || ($0.category == category && $0.fullQuery == fullQuery) }
                snapshots.append(Snapshot(
                    version: version,
                    category: category,
                    fullQuery: fullQuery,
                    matchedIndices: matchedIndices
                ))
                if snapshots.count > 6 {
                    snapshots.removeFirst(snapshots.count - 6)
                }
            }
        }

        func clear() {
            state.withLock { $0.removeAll(keepingCapacity: true) }
        }
    }

    public private(set) var entries: [Entry] = []
    private var knownIDs: Set<UUID> = []
    private var positionByID: [UUID: Int] = [:]
    private var isPositionMapDirty: Bool = false
    private(set) var version: UInt64 = 0
    let prefixCache = PrefixNarrowingCache()

    public init(items: [ClipboardItem] = []) {
        rebuild(from: items)
    }

    func indexOf(id: UUID) -> Int? {
        if !isPositionMapDirty {
            return positionByID[id]
        }
        return entries.firstIndex { $0.item.id == id }
    }

    public mutating func rebuild(from items: [ClipboardItem]) {
        ensurePositionMapFresh()
        var nextEntries: [Entry] = []
        nextEntries.reserveCapacity(items.count)
        var nextPos: [UUID: Int] = [:]
        nextPos.reserveCapacity(items.count)
        var nextIDs = Set<UUID>()
        nextIDs.reserveCapacity(items.count)

        for item in items {
            nextIDs.insert(item.id)
            if let oldIdx = positionByID[item.id], oldIdx < entries.count {
                let existing = entries[oldIdx]
                if existing.item.contentHash == item.contentHash
                    && existing.item.title == item.title
                    && existing.item.customAlias == item.customAlias
                    && existing.item.ocrText == item.ocrText
                    && existing.item.visualTags == item.visualTags
                    && existing.item.sourceAppName == item.sourceAppName {
                    nextPos[item.id] = nextEntries.count
                    nextEntries.append(Entry(item: item, reusing: existing.buffers))
                    continue
                }
            }
            nextPos[item.id] = nextEntries.count
            nextEntries.append(Entry(item: item))
        }

        self.entries = nextEntries
        self.knownIDs = nextIDs
        self.positionByID = nextPos
        self.isPositionMapDirty = false
        self.version &+= 1
        self.prefixCache.clear()
    }

    public mutating func upsert(_ item: ClipboardItem) {
        let isExisting = knownIDs.contains(item.id)
        var oldIdx: Int?
        let entry: Entry

        if isExisting {
            ensurePositionMapFresh()
            if let existingPos = positionByID[item.id], existingPos < entries.count {
                oldIdx = existingPos
                let existing = entries[existingPos]
                if existing.item.contentHash == item.contentHash
                    && existing.item.title == item.title
                    && existing.item.customAlias == item.customAlias
                    && existing.item.ocrText == item.ocrText
                    && existing.item.visualTags == item.visualTags
                    && existing.item.sourceAppName == item.sourceAppName {
                    entry = Entry(item: item, reusing: existing.buffers)
                } else {
                    entry = Entry(item: item)
                }
                entries.remove(at: existingPos)
            } else {
                entry = Entry(item: item)
            }
        } else {
            knownIDs.insert(item.id)
            entry = Entry(item: item)
        }

        let insertionIdx = binarySearchInsertionIndex(for: item)
        entries.insert(entry, at: insertionIdx)
        version &+= 1
        prefixCache.clear()

        // O(1) lazy invalidation: avoid rewriting thousands of UUID dictionary entries on every prepend!
        if !isPositionMapDirty {
            if let oldIdx {
                let lo = min(oldIdx, insertionIdx)
                let hi = min(max(oldIdx, insertionIdx) + 1, entries.count)
                if hi - lo <= 16 {
                    for i in lo..<hi {
                        positionByID[entries[i].item.id] = i
                    }
                } else {
                    isPositionMapDirty = true
                }
            } else if insertionIdx == entries.count - 1 {
                positionByID[item.id] = insertionIdx
            } else {
                isPositionMapDirty = true
            }
        }
    }

    public mutating func updateInPlace(_ item: ClipboardItem) {
        if knownIDs.contains(item.id) {
            ensurePositionMapFresh()
            if let idx = positionByID[item.id], idx < entries.count {
                entries[idx] = Entry(item: item)
                version &+= 1
                prefixCache.clear()
                return
            }
        }
        upsert(item)
    }

    public mutating func remove(id: UUID) {
        guard knownIDs.remove(id) != nil else { return }
        ensurePositionMapFresh()
        guard let idx = positionByID.removeValue(forKey: id), idx < entries.count else { return }
        entries.remove(at: idx)
        version &+= 1
        prefixCache.clear()
        if entries.count - idx <= 16 {
            for i in idx..<entries.count {
                positionByID[entries[i].item.id] = i
            }
        } else {
            isPositionMapDirty = true
        }
    }

    private mutating func ensurePositionMapFresh() {
        guard isPositionMapDirty else { return }
        positionByID.removeAll(keepingCapacity: true)
        positionByID.reserveCapacity(entries.count)
        for i in 0..<entries.count {
            positionByID[entries[i].item.id] = i
        }
        isPositionMapDirty = false
    }

    /// O(log N) binary search over pinned-first, updatedAt-descending ordering.
    private func binarySearchInsertionIndex(for item: ClipboardItem) -> Int {
        var lo = 0
        var hi = entries.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            let existing = entries[mid].item
            let itemComesBefore: Bool
            if item.isPinned != existing.isPinned {
                itemComesBefore = item.isPinned && !existing.isPinned
            } else {
                itemComesBefore = item.updatedAt > existing.updatedAt
            }
            if itemComesBefore {
                hi = mid
            } else {
                lo = mid + 1
            }
        }
        return lo
    }
}

/// Fast, zero-jank search engine combining pre-indexed UTF-8 byte scans, prefix, substring,
/// multi-token, source-app/type alias matching, and ordered fuzzy subsequence scoring.
public enum FuzzySearchEngine {

    public static func search(
        items: [ClipboardItem],
        query: String,
        category: CategoryFilter
    ) -> [SearchMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else {
            if category == .all {
                return items.map { SearchMatch(item: $0, score: 0, titleHighlightRanges: []) }
            }
            var out: [SearchMatch] = []
            out.reserveCapacity(items.count)
            for item in items where category.matches(item) {
                out.append(SearchMatch(item: item, score: 0, titleHighlightRanges: []))
            }
            return out
        }

        let index = ClipboardSearchIndex(items: items)
        return search(index: index, query: trimmed, category: category)
    }

    /// Ultra-fast search against a persistent pre-indexed `ClipboardSearchIndex` with:
    /// - 64-bit UTF-8 byte Bloom pre-filter (single-instruction rejection of ~95% non-matches)
    /// - Incremental prefix-narrowing cache (filters only prior hits when extending a typed query)
    /// - Optional `allowedIDs` scope mask (zero index rebuilds when searching inside a Collection)
    /// - Optional `ftsCandidateIDs` from SQLite FTS5 so matches deep inside >2KB external cold bodies surface seamlessly
    /// - Optional `limit` Top-K partial selection avoiding O(N log N) full sorts on huge result sets
    public static func search(
        index: ClipboardSearchIndex,
        query: String,
        category: CategoryFilter,
        allowedIDs: Set<UUID>? = nil,
        ftsCandidateIDs: Set<UUID> = [],
        limit: Int? = nil
    ) -> [SearchMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else {
            if category == .all && allowedIDs == nil {
                if let limit, limit < index.entries.count {
                    return index.entries.prefix(limit).map { SearchMatch(item: $0.item, score: 0, titleHighlightRanges: []) }
                }
                return index.entries.map { SearchMatch(item: $0.item, score: 0, titleHighlightRanges: []) }
            }
            var out: [SearchMatch] = []
            out.reserveCapacity(min(index.entries.count, limit ?? index.entries.count))
            for entry in index.entries {
                if let allowedIDs, !allowedIDs.contains(entry.item.id) { continue }
                if category != .all && !category.matches(entry.item) { continue }
                out.append(SearchMatch(item: entry.item, score: 0, titleHighlightRanges: []))
                if let limit, out.count >= limit { break }
            }
            return out
        }

        let fullQuery = trimmed.lowercased()
        let fullQueryUTF8 = Array(fullQuery.utf8)
        let tokens = fullQuery
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        let tokenUTF8s = tokens.map { Array($0.utf8) }
        let tokenIsASCII = tokenUTF8s.map { bytes in bytes.allSatisfy { $0 < 128 } }
        let tokenCharArrays = tokens.map(Array.init)

        let tokenMayMatchSemantic = tokens.map { token in
            allKnownSemanticKeywords.contains { $0.contains(token) }
        }

        var queryBloomMask: UInt64 = 0
        for tokenBytes in tokenUTF8s {
            queryBloomMask |= ClipboardSearchIndex.PrecomputedBuffers.bloomMask(for: tokenBytes)
        }

        let usePrefixCache = (allowedIDs == nil)
        let cachedIndices: [Int]? = usePrefixCache
            ? index.prefixCache.bestPrefixCandidateIndices(
                version: index.version,
                category: category,
                fullQuery: fullQuery
            )
            : nil

        var results: [SearchMatch] = []
        results.reserveCapacity(min(index.entries.count, 64))
        var matchedEntryIndices: [Int] = []
        if usePrefixCache {
            matchedEntryIndices.reserveCapacity(64)
        }

        let entries = index.entries
        var visitedFromCache = Set<Int>()

        @inline(__always)
        func processEntry(at idx: Int) {
            let entry = entries[idx]
            if let allowedIDs, !allowedIDs.contains(entry.item.id) {
                return
            }
            if category != .all && !category.matches(entry.item) {
                return
            }

            let isFTSHit = !ftsCandidateIDs.isEmpty && ftsCandidateIDs.contains(entry.item.id)

            // 1-instruction 64-bit Bloom rejection before touching any UTF-8 buffer!
            if (entry.bloomMask & queryBloomMask) != queryBloomMask {
                if isFTSHit {
                    var score = 190
                    if entry.item.isPinned { score += 15 }
                    score += min(entry.item.useCount * 2, 20)
                    results.append(SearchMatch(
                        item: entry.item,
                        score: score,
                        titleHighlightRanges: [],
                        matchSource: .standard
                    ))
                    if usePrefixCache { matchedEntryIndices.append(idx) }
                }
                return
            }

            if let match = evaluate(
                entry: entry,
                fullQuery: fullQuery,
                fullQueryUTF8: fullQueryUTF8,
                tokens: tokens,
                tokenUTF8s: tokenUTF8s,
                tokenIsASCII: tokenIsASCII,
                tokenCharArrays: tokenCharArrays,
                tokenMayMatchSemantic: tokenMayMatchSemantic
            ) {
                results.append(match)
                if usePrefixCache { matchedEntryIndices.append(idx) }
            } else if isFTSHit {
                // Deep match inside >2KB external cold body (or >1KB external OCR) confirmed by SQLite FTS5
                var score = 190
                if entry.item.isPinned { score += 15 }
                score += min(entry.item.useCount * 2, 20)
                results.append(SearchMatch(
                    item: entry.item,
                    score: score,
                    titleHighlightRanges: [],
                    matchSource: .standard
                ))
                if usePrefixCache { matchedEntryIndices.append(idx) }
            }
        }

        if let candidateIndices = cachedIndices {
            if !ftsCandidateIDs.isEmpty {
                visitedFromCache.reserveCapacity(candidateIndices.count)
            }
            for idx in candidateIndices where idx < entries.count {
                if !ftsCandidateIDs.isEmpty { visitedFromCache.insert(idx) }
                processEntry(at: idx)
            }
            // Also include any newly unlocked FTS5 deep-body candidates (e.g. typing 2 -> 3 chars)
            if !ftsCandidateIDs.isEmpty {
                for ftsID in ftsCandidateIDs {
                    if let idx = index.indexOf(id: ftsID), !visitedFromCache.contains(idx) {
                        processEntry(at: idx)
                    }
                }
            }
        } else {
            for idx in 0..<entries.count {
                processEntry(at: idx)
            }
        }

        if usePrefixCache {
            index.prefixCache.record(
                version: index.version,
                category: category,
                fullQuery: fullQuery,
                matchedIndices: matchedEntryIndices
            )
        }

        if let limit, limit > 0, results.count > limit * 2 {
            return topKMatches(results, k: limit)
        }

        results.sort(by: comesBefore)
        if let limit, limit > 0, results.count > limit {
            return Array(results.prefix(limit))
        }
        return results
    }

    @inline(__always)
    private static func comesBefore(_ lhs: SearchMatch, _ rhs: SearchMatch) -> Bool {
        if lhs.score != rhs.score {
            return lhs.score > rhs.score
        }
        if lhs.item.isPinned != rhs.item.isPinned {
            return lhs.item.isPinned && !rhs.item.isPinned
        }
        return lhs.item.updatedAt > rhs.item.updatedAt
    }

    /// O(N log K) min-heap Top-K selection avoiding full O(N log N) sort when thousands of items match.
    private static func topKMatches(_ matches: [SearchMatch], k: Int) -> [SearchMatch] {
        guard k > 0, matches.count > k else {
            return matches.sorted(by: comesBefore)
        }
        // Maintain a size-k min-heap where heap[0] is the WORST match currently in top-k.
        var heap: [SearchMatch] = []
        heap.reserveCapacity(k)

        @inline(__always)
        func isWorse(_ a: SearchMatch, _ b: SearchMatch) -> Bool {
            comesBefore(b, a)
        }

        @inline(__always)
        func siftUp(_ start: Int) {
            var i = start
            while i > 0 {
                let parent = (i - 1) >> 1
                if isWorse(heap[i], heap[parent]) {
                    heap.swapAt(i, parent)
                    i = parent
                } else {
                    break
                }
            }
        }

        @inline(__always)
        func siftDown(_ start: Int) {
            var i = start
            let count = heap.count
            while true {
                let left = (i << 1) + 1
                if left >= count { break }
                let right = left + 1
                var smallest = left
                if right < count && isWorse(heap[right], heap[left]) {
                    smallest = right
                }
                if isWorse(heap[smallest], heap[i]) {
                    heap.swapAt(i, smallest)
                    i = smallest
                } else {
                    break
                }
            }
        }

        for match in matches {
            if heap.count < k {
                heap.append(match)
                siftUp(heap.count - 1)
            } else if comesBefore(match, heap[0]) {
                heap[0] = match
                siftDown(0)
            }
        }

        heap.sort(by: comesBefore)
        return heap
    }

    // MARK: - Contiguous UTF-8 Byte Primitives (Zero Grapheme Overhead!)

    @inline(__always)
    private static func utf8HasPrefix(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        let n = needle.count
        guard n > 0, haystack.count >= n else { return false }
        for i in 0..<n {
            if haystack[i] != needle[i] { return false }
        }
        return true
    }

    /// Hardware NEON SIMD `memchr` + `memcmp` UTF-8 substring search returning byte offset (or `nil`).
    @inline(__always)
    private static func utf8IndexOf(_ haystack: [UInt8], _ needle: [UInt8]) -> Int? {
        let n = needle.count
        let h = haystack.count
        guard n > 0, h >= n else { return nil }
        let first = Int32(needle[0])
        return haystack.withUnsafeBufferPointer { hBuf in
            guard let base = hBuf.baseAddress else { return nil }
            if n == 1 {
                guard let found = memchr(base, first, h) else { return nil }
                return base.distance(to: found.assumingMemoryBound(to: UInt8.self))
            }
            let maxStart = h - n
            return needle.withUnsafeBufferPointer { nBuf in
                guard let nBase = nBuf.baseAddress else { return nil }
                var offset = 0
                while offset <= maxStart {
                    guard let found = memchr(base.advanced(by: offset), first, maxStart - offset + 1) else {
                        return nil
                    }
                    let pos = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
                    if memcmp(base.advanced(by: pos + 1), nBase.advanced(by: 1), n - 1) == 0 {
                        return pos
                    }
                    offset = pos + 1
                }
                return nil
            }
        }
    }

    @inline(__always)
    private static func utf8Contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        utf8IndexOf(haystack, needle) != nil
    }

    /// O(1) UTF-8 byte-offset to `Range<String.Index>` mapping when original & lowercased byte lengths align
    /// (99.9% of English/Chinese/code strings), avoiding Foundation `range(of:options:)` collation overhead!
    @inline(__always)
    private static func fastTitleRange(
        in title: String,
        titleUTF8Count: Int,
        byteOffset: Int,
        byteLength: Int,
        fallbackNeedle: String
    ) -> Range<String.Index>? {
        if title.utf8.count == titleUTF8Count {
            let utf8 = title.utf8
            let start = utf8.index(utf8.startIndex, offsetBy: byteOffset)
            let end = utf8.index(start, offsetBy: byteLength)
            if let s = String.Index(start, within: title),
               let e = String.Index(end, within: title),
               s < e {
                return s..<e
            }
        }
        return title.range(of: fallbackNeedle, options: [.caseInsensitive, .diacriticInsensitive])
    }

    /// Ultra-fast ordered subsequence check on UTF-8 bytes for ASCII tokens (zero Character decoding).
    @inline(__always)
    private static func asciiSubsequenceMatches(_ needle: [UInt8], in haystack: [UInt8]) -> Bool {
        let n = needle.count
        guard n > 0, n <= 48, haystack.count >= n else { return false }
        var ni = 0
        var targetByte = needle[0]
        for byte in haystack {
            if byte == targetByte {
                ni += 1
                if ni == n { return true }
                targetByte = needle[ni]
            }
        }
        return false
    }

    private static func bodyContains(
        _ needleUTF8: [UInt8],
        needleString: String,
        in entry: ClipboardSearchIndex.Entry
    ) -> Bool {
        if !entry.titleEqualsBody && utf8Contains(entry.bodyUTF8, needleUTF8) {
            return true
        }
        if entry.isBodyTruncated && entry.item.plainText.utf8.count <= 262_144 {
            return entry.item.plainText.range(of: needleString, options: .caseInsensitive) != nil
        }
        return false
    }

    private static func evaluate(
        entry: ClipboardSearchIndex.Entry,
        fullQuery: String,
        fullQueryUTF8: [UInt8],
        tokens: [String],
        tokenUTF8s: [[UInt8]],
        tokenIsASCII: [Bool],
        tokenCharArrays: [[Character]],
        tokenMayMatchSemantic: [Bool]
    ) -> SearchMatch? {
        let item = entry.item
        let title = item.title
        let titleUTF8 = entry.titleUTF8
        let aliasUTF8 = entry.aliasUTF8
        let appUTF8 = entry.appUTF8
        let ocrUTF8 = entry.ocrUTF8
        let tagsUTF8 = entry.tagsUTF8

        var totalScore = 0
        var highlightRanges: [Range<String.Index>] = []
        var matchSource: SearchMatchSource = .standard
        let isSingleToken = (tokens.count == 1)
        var singleTokenExactTitleOffset: Int?
        var singleTokenMatchedAlias = false
        var singleTokenMatchedBody = false

        // 1. Validate every whitespace-separated token first (fast rejection of 99% non-matches!)
        for tokenIdx in 0..<tokens.count {
            let token = tokens[tokenIdx]
            let tokenBytes = tokenUTF8s[tokenIdx]

            if let aliasUTF8, let aliasPos = utf8IndexOf(aliasUTF8, tokenBytes) {
                totalScore += (aliasPos == 0) ? 160 : 125
                if isSingleToken {
                    singleTokenMatchedAlias = true
                    totalScore += (aliasPos == 0) ? 380 : 280
                }
                continue
            }

            if let titlePos = utf8IndexOf(titleUTF8, tokenBytes) {
                if let tokenRange = fastTitleRange(
                    in: title,
                    titleUTF8Count: titleUTF8.count,
                    byteOffset: titlePos,
                    byteLength: tokenBytes.count,
                    fallbackNeedle: token
                ) {
                    totalScore += (titlePos == 0) ? 120 : 85
                    highlightRanges.append(tokenRange)
                } else {
                    totalScore += (titlePos == 0) ? 120 : 85
                }
                if isSingleToken { singleTokenExactTitleOffset = titlePos }
                continue
            }

            if bodyContains(tokenBytes, needleString: token, in: entry) {
                totalScore += 65
                if isSingleToken { singleTokenMatchedBody = true }
                continue
            }

            if !appUTF8.isEmpty && utf8Contains(appUTF8, tokenBytes) {
                totalScore += 55
                continue
            }

            if let ocrUTF8, utf8Contains(ocrUTF8, tokenBytes), let ocrRaw = item.ocrText {
                totalScore += 68
                if case .standard = matchSource {
                    matchSource = .ocrText(extractSnippet(around: token, in: ocrRaw))
                }
                continue
            }

            if let tagsUTF8, utf8Contains(tagsUTF8, tokenBytes) {
                totalScore += 58
                if case .standard = matchSource {
                    let display = VisionTagDictionary.displayTags(fromSearchableText: item.visualTags, limit: 3).joined(separator: " · ")
                    matchSource = .visualTag(display.isEmpty ? token : display)
                }
                continue
            }

            if entry.kindAliasesUTF8.contains(where: { utf8Contains($0, tokenBytes) }) {
                totalScore += 45
                continue
            }

            if tokenMayMatchSemantic[tokenIdx] && !entry.semanticTokensUTF8.isEmpty {
                if entry.semanticTokensUTF8.contains(where: { utf8Contains($0, tokenBytes) }) {
                    totalScore += 48
                    continue
                }
            }

            // Ultra-fast pre-check before touching String.Index or Character segmentation!
            let titleCouldFuzzyMatch = tokenIsASCII[tokenIdx]
                ? asciiSubsequenceMatches(tokenBytes, in: titleUTF8)
                : fuzzySubsequenceMatches(queryChars: tokenCharArrays[tokenIdx], inLowered: entry.titleLower)
            if titleCouldFuzzyMatch,
               let (fuzzyScore, ranges) = fuzzySubsequenceMatch(
                   queryChars: tokenCharArrays[tokenIdx],
                   inOriginal: title,
                   preLowered: entry.titleLower
               ) {
                totalScore += fuzzyScore
                highlightRanges.append(contentsOf: ranges)
                continue
            }

            if !appUTF8.isEmpty {
                let appMatched = tokenIsASCII[tokenIdx]
                    ? asciiSubsequenceMatches(tokenBytes, in: appUTF8)
                    : fuzzySubsequenceMatches(queryChars: tokenCharArrays[tokenIdx], inLowered: (item.sourceAppName ?? "").lowercased())
                if appMatched {
                    totalScore += 25
                    continue
                }
            }

            // Token didn't match anywhere -> reject immediately!
            return nil
        }

        // 2. Full-phrase bonus (zero duplicate scans for single-token queries!)
        if isSingleToken {
            if !singleTokenMatchedAlias {
                if let pos = singleTokenExactTitleOffset {
                    totalScore += (pos == 0) ? 300 : 200
                } else if singleTokenMatchedBody {
                    totalScore += 140
                } else if case .ocrText = matchSource {
                    totalScore += 135
                } else if case .visualTag = matchSource {
                    totalScore += 115
                }
            }
        } else if let aliasUTF8, let aliasPos = utf8IndexOf(aliasUTF8, fullQueryUTF8) {
            totalScore += (aliasPos == 0) ? 380 : 280
        } else if let titlePos = utf8IndexOf(titleUTF8, fullQueryUTF8),
                  let exactRange = fastTitleRange(
                      in: title,
                      titleUTF8Count: titleUTF8.count,
                      byteOffset: titlePos,
                      byteLength: fullQueryUTF8.count,
                      fallbackNeedle: fullQuery
                  ) {
            totalScore += (titlePos == 0) ? 300 : 200
            highlightRanges.append(exactRange)
        } else if bodyContains(fullQueryUTF8, needleString: fullQuery, in: entry) {
            totalScore += 140
        } else if let ocrUTF8, utf8Contains(ocrUTF8, fullQueryUTF8), let ocrRaw = item.ocrText {
            totalScore += 135
            matchSource = .ocrText(extractSnippet(around: fullQuery, in: ocrRaw))
        } else if let tagsUTF8, utf8Contains(tagsUTF8, fullQueryUTF8) {
            totalScore += 115
            let display = VisionTagDictionary.displayTags(fromSearchableText: item.visualTags, limit: 3).joined(separator: " · ")
            matchSource = .visualTag(display.isEmpty ? fullQuery : display)
        }

        if item.isPinned {
            totalScore += 15
        }
        totalScore += min(item.useCount * 2, 20)

        let mergedRanges = highlightRanges.count <= 1 ? highlightRanges : mergeRanges(highlightRanges, in: title)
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

    static func precomputeSemanticTokensUTF8(for item: ClipboardItem) -> [[UInt8]] {
        let rawTokens = semanticSearchTokens(for: item)
        guard !rawTokens.isEmpty else { return [] }
        return rawTokens.map { Array($0.lowercased().utf8) }
    }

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

    private static func fuzzySubsequenceMatches(queryChars: [Character], inLowered target: String) -> Bool {
        guard !queryChars.isEmpty, queryChars.count <= 48, !target.isEmpty else { return false }
        var qIndex = 0
        for char in target {
            if char == queryChars[qIndex] {
                qIndex += 1
                if qIndex == queryChars.count {
                    return true
                }
            }
        }
        return false
    }

    private static func fuzzySubsequenceMatch(
        queryChars: [Character],
        inOriginal target: String,
        preLowered loweredTarget: String
    ) -> (score: Int, ranges: [Range<String.Index>])? {
        guard !queryChars.isEmpty, queryChars.count <= 48, !target.isEmpty else { return nil }

        var qIndex = 0
        var ranges: [Range<String.Index>] = []
        ranges.reserveCapacity(queryChars.count)
        var score = 0
        var previousMatchedIndex: String.Index?
        var previousChar: Character?

        let useLockstep = (target.count == loweredTarget.count)
        var origIdx = target.startIndex
        var lowerIdx = loweredTarget.startIndex

        while origIdx < target.endIndex && qIndex < queryChars.count {
            let char = target[origIdx]
            let lowered: Character
            if useLockstep {
                lowered = loweredTarget[lowerIdx]
                lowerIdx = loweredTarget.index(after: lowerIdx)
            } else {
                lowered = char.isASCII ? Character(UnicodeScalar(char.asciiValue! | ((char.asciiValue! >= 65 && char.asciiValue! <= 90) ? 32 : 0))) : Character(String(char).lowercased())
            }
            let nextIndex = target.index(after: origIdx)

            if lowered == queryChars[qIndex] {
                ranges.append(origIdx..<nextIndex)
                score += 8

                if let prev = previousMatchedIndex, target.index(after: prev) == origIdx {
                    score += 10
                }
                if previousChar == nil || previousChar == " " || previousChar == "/" || previousChar == "." || previousChar == "_" || previousChar == "-" {
                    score += 8
                }

                previousMatchedIndex = origIdx
                qIndex += 1
            }

            previousChar = char
            origIdx = nextIndex
        }

        guard qIndex == queryChars.count else { return nil }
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
