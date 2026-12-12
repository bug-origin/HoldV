import Foundation

/// Raw entry parsed from a ZIP / JAR / IPA / APK Central Directory.
public struct RawArchiveItem: Equatable, Sendable {
    public let path: String
    public let isDirectory: Bool
    public let uncompressedSize: UInt64
    public let compressedSize: UInt64

    public init(path: String, isDirectory: Bool, uncompressedSize: UInt64, compressedSize: UInt64 = 0) {
        self.path = path
        self.isDirectory = isDirectory
        self.uncompressedSize = uncompressedSize
        self.compressedSize = compressedSize
    }
}

/// One flattened hierarchical tree row ready for SwiftUI rendering with connector lines & folder counts.
public struct ArchiveTreeRow: Identifiable, Equatable, Sendable {
    public var id: String { fullPath }
    public let name: String
    public let fullPath: String
    public let parentPath: String?
    public let isDirectory: Bool
    public let depth: Int
    public let uncompressedSize: UInt64
    public let compressedSize: UInt64
    public let childFileCount: Int
    public let isLastSibling: Bool
    public let ancestorHasMoreSiblings: [Bool]

    public init(
        name: String,
        fullPath: String,
        parentPath: String?,
        isDirectory: Bool,
        depth: Int,
        uncompressedSize: UInt64,
        compressedSize: UInt64,
        childFileCount: Int,
        isLastSibling: Bool,
        ancestorHasMoreSiblings: [Bool]
    ) {
        self.name = name
        self.fullPath = fullPath
        self.parentPath = parentPath
        self.isDirectory = isDirectory
        self.depth = depth
        self.uncompressedSize = uncompressedSize
        self.compressedSize = compressedSize
        self.childFileCount = childFileCount
        self.isLastSibling = isLastSibling
        self.ancestorHasMoreSiblings = ancestorHasMoreSiblings
    }
}

public struct ArchiveTreeSummary: Equatable, Sendable {
    public let rows: [ArchiveTreeRow]
    public let fileCount: Int
    public let folderCount: Int
    public let totalUncompressedBytes: UInt64
    public let totalCompressedBytes: UInt64

    public init(
        rows: [ArchiveTreeRow],
        fileCount: Int,
        folderCount: Int,
        totalUncompressedBytes: UInt64,
        totalCompressedBytes: UInt64
    ) {
        self.rows = rows
        self.fileCount = fileCount
        self.folderCount = folderCount
        self.totalUncompressedBytes = totalUncompressedBytes
        self.totalCompressedBytes = totalCompressedBytes
    }

    public var compressionSavingsPercent: Int? {
        guard totalUncompressedBytes >= 256,
              totalCompressedBytes > 0,
              totalUncompressedBytes > totalCompressedBytes else {
            return nil
        }
        let saved = Double(totalUncompressedBytes - totalCompressedBytes) / Double(totalUncompressedBytes)
        let pct = Int((saved * 100.0).rounded())
        return pct > 0 ? min(pct, 99) : nil
    }

    /// Clean Unicode directory tree ready to paste into Markdown docs, PRs, or chat.
    public func formattedASCIITree() -> String {
        rows.map { row in
            var prefix = ""
            if row.depth > 0 {
                for hasMore in row.ancestorHasMoreSiblings {
                    prefix += hasMore ? "│   " : "    "
                }
                prefix += row.isLastSibling ? "└── " : "├── "
            }
            return "\(prefix)\(row.name)\(row.isDirectory ? "/" : "")"
        }.joined(separator: "\n")
    }
}

/// Pure-Swift hierarchical tree builder for ZIP archives.
/// Automatically synthesizes missing parent directories, rolls up folder sizes & file counts,
/// and sorts directories before files in natural macOS Finder order.
public enum ArchiveTreeBuilder {
    private final class MutableNode {
        let name: String
        let fullPath: String
        var isDirectory: Bool
        var uncompressedSize: UInt64
        var compressedSize: UInt64
        var children: [String: MutableNode] = [:]

        init(name: String, fullPath: String, isDirectory: Bool, uncompressedSize: UInt64 = 0, compressedSize: UInt64 = 0) {
            self.name = name
            self.fullPath = fullPath
            self.isDirectory = isDirectory
            self.uncompressedSize = uncompressedSize
            self.compressedSize = compressedSize
        }

        func rollupStats() -> (files: Int, uncomp: UInt64, comp: UInt64) {
            if !isDirectory {
                return (1, uncompressedSize, compressedSize)
            }
            var totalFiles = 0
            var totalUncomp: UInt64 = 0
            var totalComp: UInt64 = 0
            for child in children.values {
                let s = child.rollupStats()
                totalFiles += s.files
                totalUncomp += s.uncomp
                totalComp += s.comp
            }
            uncompressedSize = totalUncomp
            compressedSize = totalComp
            return (totalFiles, totalUncomp, totalComp)
        }
    }

    public static func build(from items: [RawArchiveItem]) -> ArchiveTreeSummary {
        let root = MutableNode(name: "", fullPath: "", isDirectory: true)

        for item in items {
            let trimmed = item.path
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." }
            guard !parts.isEmpty else { continue }

            var current = root
            var runningPath = ""
            for (idx, part) in parts.enumerated() {
                let isLast = (idx == parts.count - 1)
                runningPath = runningPath.isEmpty ? part : "\(runningPath)/\(part)"

                if let existing = current.children[part] {
                    if !isLast || item.isDirectory {
                        existing.isDirectory = true
                    } else if !existing.isDirectory {
                        existing.uncompressedSize = item.uncompressedSize
                        existing.compressedSize = item.compressedSize
                    }
                    current = existing
                } else {
                    let isDir = !isLast || item.isDirectory
                    let node = MutableNode(
                        name: part,
                        fullPath: runningPath,
                        isDirectory: isDir,
                        uncompressedSize: isDir ? 0 : item.uncompressedSize,
                        compressedSize: isDir ? 0 : item.compressedSize
                    )
                    current.children[part] = node
                    current = node
                }
            }
        }

        let totals = root.rollupStats()
        var flattened: [ArchiveTreeRow] = []
        var folderCount = 0

        func sortedChildren(of node: MutableNode) -> [MutableNode] {
            node.children.values.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory {
                    return lhs.isDirectory && !rhs.isDirectory
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }

        func countDescendantFiles(of node: MutableNode) -> Int {
            if !node.isDirectory { return 1 }
            return node.children.values.reduce(0) { $0 + countDescendantFiles(of: $1) }
        }

        func walk(
            node: MutableNode,
            parentPath: String?,
            depth: Int,
            isLast: Bool,
            ancestors: [Bool]
        ) {
            if node.isDirectory {
                folderCount += 1
            }
            let fileCountForNode = node.isDirectory ? countDescendantFiles(of: node) : 0
            flattened.append(ArchiveTreeRow(
                name: node.name,
                fullPath: node.fullPath,
                parentPath: parentPath,
                isDirectory: node.isDirectory,
                depth: depth,
                uncompressedSize: node.uncompressedSize,
                compressedSize: node.compressedSize,
                childFileCount: fileCountForNode,
                isLastSibling: isLast,
                ancestorHasMoreSiblings: ancestors
            ))

            let kids = sortedChildren(of: node)
            let nextAncestors = depth == 0 ? [] : (ancestors + [!isLast])
            for (idx, child) in kids.enumerated() {
                walk(
                    node: child,
                    parentPath: node.fullPath,
                    depth: depth + 1,
                    isLast: idx == kids.count - 1,
                    ancestors: nextAncestors
                )
            }
        }

        let topLevel = sortedChildren(of: root)
        for (idx, node) in topLevel.enumerated() {
            walk(
                node: node,
                parentPath: nil,
                depth: 0,
                isLast: idx == topLevel.count - 1,
                ancestors: []
            )
        }

        return ArchiveTreeSummary(
            rows: flattened,
            fileCount: totals.files,
            folderCount: folderCount,
            totalUncompressedBytes: totals.uncomp,
            totalCompressedBytes: totals.comp
        )
    }
}

// MARK: - Multi-Format Archive Detection, Listing Parsers & Path Safety

public enum ArchiveFormatKind: String, Equatable, Sendable {
    case zipLike
    case tarBundle
    case sevenZip
    case rar
    case singleCompressed
    case appleArchive
    case diskImage

    public var supportsDirectExtraction: Bool {
        self != .diskImage
    }

    public static func detect(path: String) -> ArchiveFormatKind? {
        let lowerName = URL(fileURLWithPath: path).lastPathComponent.lowercased()
        if lowerName.hasSuffix(".tar.gz") || lowerName.hasSuffix(".tar.bz2")
            || lowerName.hasSuffix(".tar.xz") || lowerName.hasSuffix(".tar.zst") {
            return .tarBundle
        }
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        switch ext {
        case "zip", "jar", "ipa", "apk", "whl", "cbz":
            return .zipLike
        case "tar", "tgz", "tbz2", "tbz", "txz", "tzst", "cpio", "iso", "xar", "cab", "lha", "lzh":
            return .tarBundle
        case "7z":
            return .sevenZip
        case "rar", "cbr":
            return .rar
        case "gz", "bz2", "xz", "zst":
            return .singleCompressed
        case "aar", "yaa":
            return .appleArchive
        case "dmg":
            return .diskImage
        default:
            return nil
        }
    }

    public static func shortFormatBadge(forPath path: String) -> String {
        let lower = URL(fileURLWithPath: path).lastPathComponent.lowercased()
        if lower.hasSuffix(".tar.gz") { return "TAR.GZ" }
        if lower.hasSuffix(".tar.bz2") { return "TAR.BZ2" }
        if lower.hasSuffix(".tar.xz") { return "TAR.XZ" }
        if lower.hasSuffix(".tar.zst") { return "TAR.ZST" }
        return URL(fileURLWithPath: path).pathExtension.uppercased()
    }

    /// Computes a clean folder or output stem stripping compound archive extensions (`foo.tar.gz` -> `foo`).
    public static func baseOutputName(forPath path: String) -> String {
        let filename = URL(fileURLWithPath: path).lastPathComponent
        let lower = filename.lowercased()
        for compound in [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst"] {
            if lower.hasSuffix(compound), filename.count > compound.count {
                return String(filename.dropLast(compound.count))
            }
        }
        let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        return stem.isEmpty ? "Extracted" : stem
    }
}

public enum ArchiveListingParser {
    /// Rejects Zip-Slip / path traversal entries (absolute paths, `..` components, or NUL bytes).
    public static func isSafeRelativePath(_ rawPath: String) -> Bool {
        guard !rawPath.isEmpty, !rawPath.contains("\0") else { return false }
        let normalized = rawPath.replacingOccurrences(of: "\\", with: "/")
        if normalized.hasPrefix("/") { return false }
        let components = normalized.split(separator: "/")
        for comp in components where comp == ".." {
            return false
        }
        return true
    }

    /// Parses macOS `bsdtar -tvf` (`libarchive`) verbose archive listings cleanly,
    /// preserving filenames with spaces and filtering macOS metadata junk.
    public static func parseBSDTarVerboseOutput(_ output: String, maxEntries: Int = 220) -> (items: [RawArchiveItem], totalCount: Int, totalUncompressed: UInt64) {
        var items: [RawArchiveItem] = []
        var totalCount = 0
        var totalUncompressed: UInt64 = 0

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .newlines)
            guard line.count >= 20 else { continue }
            let first = line[line.startIndex]
            // macOS bsdtar (`libarchive`) outputs `?rw-r--r--` for RAR & Windows archives without POSIX type bits
            guard first == "-" || first == "d" || first == "l" || first == "?" else { continue }

            // BSD tar -tvf columns (8 whitespace-separated tokens before path):
            // perm links owner group size month day time_or_year path...
            // e.g.: -rw-r--r--  0 winston wheel 160 Dec 10 19:52 SamplePkg/readme.md
            var idx = line.startIndex
            var fields: [String] = []
            while fields.count < 8 && idx < line.endIndex {
                while idx < line.endIndex && line[idx].isWhitespace {
                    idx = line.index(after: idx)
                }
                let start = idx
                while idx < line.endIndex && !line[idx].isWhitespace {
                    idx = line.index(after: idx)
                }
                if start < idx {
                    fields.append(String(line[start..<idx]))
                }
            }
            guard fields.count == 8 else { continue }
            while idx < line.endIndex && line[idx].isWhitespace {
                idx = line.index(after: idx)
            }
            guard idx < line.endIndex else { continue }

            var rawPath = String(line[idx...]).replacingOccurrences(of: "\\", with: "/")
            // Strip symlink target display ("foo -> bar")
            if first == "l", let arrow = rawPath.range(of: " -> ") {
                rawPath = String(rawPath[..<arrow.lowerBound])
            }
            while rawPath.hasPrefix("./") {
                rawPath.removeFirst(2)
            }
            let isDir = (first == "d") || rawPath.hasSuffix("/")
            let cleanPath = (isDir && rawPath.hasSuffix("/")) ? String(rawPath.dropLast()) : rawPath
            guard !cleanPath.isEmpty,
                  !cleanPath.hasPrefix("__MACOSX"),
                  !cleanPath.hasSuffix("/.DS_Store"),
                  cleanPath != ".DS_Store",
                  !URL(fileURLWithPath: cleanPath).lastPathComponent.hasPrefix("._") else {
                continue
            }

            let size = UInt64(fields[4]) ?? 0
            totalCount += 1
            if !isDir { totalUncompressed += size }
            if items.count < maxEntries {
                items.append(RawArchiveItem(
                    path: cleanPath,
                    isDirectory: isDir,
                    uncompressedSize: isDir ? 0 : size,
                    compressedSize: 0
                ))
            }
        }
        return (items, totalCount, totalUncompressed)
    }

    /// Parses `7zz l -slt` / `7z l -slt` key-value blocks when Homebrew 7-Zip is installed.
    public static func parse7zSLTOutput(_ output: String, maxEntries: Int = 220) -> (items: [RawArchiveItem], totalCount: Int, totalUncompressed: UInt64) {
        var items: [RawArchiveItem] = []
        var totalCount = 0
        var totalUncompressed: UInt64 = 0

        let blocks = output.components(separatedBy: "\n\n")
        var sawSeparator = false
        for block in blocks {
            var path: String?
            var isDir = false
            var size: UInt64 = 0
            var packedSize: UInt64 = 0
            for rawLine in block.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("----------") {
                    sawSeparator = true
                    continue
                }
                guard sawSeparator else { continue }
                if let eq = line.range(of: " = ") {
                    let key = String(line[..<eq.lowerBound])
                    let val = String(line[eq.upperBound...])
                    switch key {
                    case "Path": path = val.replacingOccurrences(of: "\\", with: "/")
                    case "Folder": isDir = (val == "+")
                    case "Size": size = UInt64(val) ?? 0
                    case "Packed Size": packedSize = UInt64(val) ?? 0
                    default: break
                    }
                }
            }
            guard let p = path, !p.isEmpty,
                  !p.hasPrefix("__MACOSX"),
                  !p.hasSuffix("/.DS_Store"),
                  p != ".DS_Store" else {
                continue
            }
            totalCount += 1
            if !isDir { totalUncompressed += size }
            if items.count < maxEntries {
                items.append(RawArchiveItem(
                    path: p,
                    isDirectory: isDir,
                    uncompressedSize: isDir ? 0 : size,
                    compressedSize: isDir ? 0 : packedSize
                ))
            }
        }
        return (items, totalCount, totalUncompressed)
    }
}
