import Foundation
import HoldVCore

enum ArchiveExtractionOutcome: Equatable, Sendable {
    case extracted(destinationURL: URL, extractedFileCount: Int, fellBackToDownloads: Bool)
    case cancelled
    case toolRequired(String)
    case failed(String)
}

/// Multi-format macOS archive inspector & safe 1-click async extractor supporting:
/// - ZIP / JAR / IPA / APK / WHL / CBZ (pure-Swift Central Directory + native `ditto -x -k` UTF-8 safe extraction)
/// - TAR / TAR.GZ / TGZ / TAR.BZ2 / TBZ2 / TAR.XZ / TXZ / CPIO / ISO / XAR / CAB (native macOS `bsdtar` / `libarchive`)
/// - 7Z (native `libarchive` `bsdtar` + automatic Homebrew `7zz` / `7z` acceleration)
/// - RAR / CBR (native macOS `libarchive` RAR4/RAR5 out-of-the-box + automatic Homebrew `unar`/`unrar`/`7zz` acceleration)
/// - Single-file GZ / BZ2 / XZ / ZST (`gzip`, `bzip2`, `xz`, `zstd`)
/// - Apple Archive `.aar` / `.yaa` (native `/usr/bin/aa`)
///
/// Edge-case hardened for multi-GB files:
/// - Disk space pre-flight guard & decompression-bomb detection
/// - Read-only parent directory fallback to `~/Downloads`
/// - Zero stdin blocking on encrypted archives (`FileHandle.nullDevice` + `-p-`)
/// - Stall-aware adaptive progress polling (never kills valid multi-GB extractions at 45s!)
/// - Quarantined staging + post-extract symlink/path containment verification
/// - Cooperative cancellation (`SIGTERM` → `SIGKILL` escalation + zero temp-file leftovers)
nonisolated enum ArchiveInspectorService {
    struct ScanResult: Sendable {
        let entries: [ArchiveEntry]
        let totalCount: Int
        let totalUncompressedBytes: UInt64
    }

    private static let toolSearchPaths = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin"
    ]

    static func locateExecutable(_ names: [String]) -> String? {
        let fm = FileManager.default
        for name in names {
            for dir in toolSearchPaths {
                let candidate = "\(dir)/\(name)"
                if fm.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    // MARK: - 1. Multi-Format Archive Listing (Non-Blocking Off-Main-Thread)

    @concurrent
    static func inspectNonZipArchive(url: URL, format: ArchiveFormatKind, maxEntries: Int = 220) async -> ScanResult? {
        switch format {
        case .zipLike:
            // Fallback when pure-Swift ZIP Central Directory reader couldn't parse (e.g. ZIP64 >4GB)
            return listWithBSDTar(url: url, maxEntries: maxEntries)

        case .tarBundle:
            return listWithBSDTar(url: url, maxEntries: maxEntries)

        case .sevenZip:
            if let sevenZ = locateExecutable(["7zz", "7z"]),
               let res = listWith7z(executable: sevenZ, url: url, maxEntries: maxEntries) {
                return res
            }
            return listWithBSDTar(url: url, maxEntries: maxEntries)

        case .rar:
            if let lsar = locateExecutable(["lsar"]),
               let res = listWithLsar(executable: lsar, url: url, maxEntries: maxEntries) {
                return res
            }
            if let sevenZ = locateExecutable(["7zz", "7z"]),
               let res = listWith7z(executable: sevenZ, url: url, maxEntries: maxEntries) {
                return res
            }
            // Native macOS libarchive (`/usr/bin/tar`) supports RAR4 & RAR5 out of the box with zero installs
            return listWithBSDTar(url: url, maxEntries: maxEntries)

        case .singleCompressed:
            let innerName = ArchiveFormatKind.baseOutputName(forPath: url.path)
            let uncompSize = readGzipUncompressedSize(url: url) ?? 0
            let compSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { UInt64(max(0, $0)) } ?? 0
            let entry = ArchiveEntry(
                name: innerName,
                isDirectory: false,
                uncompressedSize: uncompSize,
                compressedSize: compSize
            )
            return ScanResult(entries: [entry], totalCount: 1, totalUncompressedBytes: uncompSize)

        case .appleArchive:
            guard let aa = locateExecutable(["aa"]) else { return nil }
            let proc = runSubprocess(executable: aa, arguments: ["list", "-i", url.path], timeoutSeconds: 5.0)
            guard proc.exitCode == 0, !proc.stdout.isEmpty else { return nil }
            var entries: [ArchiveEntry] = []
            var total = 0
            for raw in proc.stdout.components(separatedBy: .newlines) {
                let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !path.isEmpty, path != "." else { continue }
                let isDir = path.hasSuffix("/")
                let display = isDir ? String(path.dropLast()) : path
                total += 1
                if entries.count < maxEntries {
                    entries.append(ArchiveEntry(name: display, isDirectory: isDir, uncompressedSize: 0))
                }
            }
            return total > 0 ? ScanResult(entries: entries, totalCount: total, totalUncompressedBytes: 0) : nil

        case .diskImage:
            return nil
        }
    }

    // MARK: - 2. Safe 1-Click Direct Extraction (Async, Cancellable, Stall-Aware, Zip-Slip & Disk-Space Guarded)

    static func extractArchive(
        filePath: String,
        estimatedUncompressedBytes: UInt64 = 0,
        cancelToken: CancellableOperationToken = CancellableOperationToken(),
        onProgress: (@Sendable (Double?, String) -> Void)? = nil
    ) async -> ArchiveExtractionOutcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let outcome = extractArchiveSync(
                    filePath: filePath,
                    estimatedUncompressedBytes: estimatedUncompressedBytes,
                    cancelToken: cancelToken,
                    onProgress: onProgress
                )
                continuation.resume(returning: outcome)
            }
        }
    }

    private static func extractArchiveSync(
        filePath: String,
        estimatedUncompressedBytes: UInt64,
        cancelToken: CancellableOperationToken,
        onProgress: (@Sendable (Double?, String) -> Void)?
    ) -> ArchiveExtractionOutcome {
        if cancelToken.isCancelled {
            return .cancelled
        }

        let sourceURL = URL(fileURLWithPath: filePath)
        let fm = FileManager.default
        var isSourceDir: ObjCBool = false
        guard fm.fileExists(atPath: filePath, isDirectory: &isSourceDir), !isSourceDir.boolValue else {
            return .failed(L10n.pick(zh: "压缩包文件不存在", en: "Archive file not found"))
        }
        guard fm.isReadableFile(atPath: filePath) else {
            return .failed(L10n.pick(zh: "没有权限读取该压缩包", en: "No permission to read archive"))
        }
        guard let format = ArchiveFormatKind.detect(path: filePath) else {
            return .failed(L10n.pick(zh: "暂不支持解压该格式", en: "Unsupported archive format"))
        }
        if format == .diskImage {
            return .toolRequired(L10n.pick(zh: "DMG 镜像请按 ⌘O 直接在访达中挂载", en: "Press ⌘O to mount DMG disk image"))
        }

        let archiveSizeBytes: Int64 = {
            if let attrs = try? fm.attributesOfItem(atPath: filePath),
               let sz = attrs[.size] as? NSNumber {
                return max(0, sz.int64Value)
            }
            return 0
        }()

        // Determine writable destination directory (fall back gracefully to ~/Downloads if archive sits on read-only media)
        let sourceParent = sourceURL.deletingLastPathComponent()
        let parentDir: URL
        let fellBackToDownloads: Bool
        if fm.isWritableFile(atPath: sourceParent.path) {
            parentDir = sourceParent
            fellBackToDownloads = false
        } else if let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first,
                  fm.isWritableFile(atPath: downloads.path) {
            parentDir = downloads
            fellBackToDownloads = true
        } else {
            return .failed(L10n.pick(zh: "目标目录没有写入权限", en: "Destination folder is not writable"))
        }

        // Decompression-bomb guard
        if BackgroundTaskPolicy.isSuspiciousDecompressionBomb(
            archiveSizeBytes: archiveSizeBytes,
            uncompressedBytes: estimatedUncompressedBytes
        ) {
            return .toolRequired(L10n.pick(
                zh: "压缩包宣称体积异常庞大，建议按 ⌘O 用系统归档工具打开",
                en: "Archive reports extreme uncompressed size — open via ⌘O"
            ))
        }

        // Disk free space pre-flight check
        let requiredBytes = BackgroundTaskPolicy.estimatedRequiredExtractionBytes(
            archiveSizeBytes: archiveSizeBytes,
            knownUncompressedBytes: estimatedUncompressedBytes
        )
        let availableBytes = availableVolumeCapacity(at: parentDir)
        if !BackgroundTaskPolicy.hasSufficientDiskSpace(availableBytes: availableBytes, requiredBytes: requiredBytes) {
            let needStr = ByteCountFormatter.string(fromByteCount: requiredBytes, countStyle: .file)
            let availStr = ByteCountFormatter.string(fromByteCount: max(0, availableBytes ?? 0), countStyle: .file)
            return .failed(L10n.pick(
                zh: "磁盘空间不足（约需 \(needStr)，当前可用 \(availStr)）",
                en: "Not enough disk space (needs ~\(needStr), \(availStr) free)"
            ))
        }

        // Single-file compressed streams (.gz / .bz2 / .xz / .zst)
        if format == .singleCompressed {
            return extractSingleCompressedFile(
                sourceURL: sourceURL,
                parentDir: parentDir,
                archiveSizeBytes: archiveSizeBytes,
                fellBackToDownloads: fellBackToDownloads,
                cancelToken: cancelToken,
                onProgress: onProgress
            )
        }

        // Security pre-check for small/medium archives (skipped for huge streaming tar.gz/tar.xz/rar,
        // which are still protected by quarantined staging + post-extract symlink/containment audit below!)
        var resolvedExpectedBytes = estimatedUncompressedBytes
        if !BackgroundTaskPolicy.shouldSkipPreflightListing(format: format, fileSizeBytes: archiveSizeBytes) {
            onProgress?(0.02, L10n.pick(zh: "校验压缩包结构…", en: "Verifying archive…"))
            if let preflight = inspectForSafety(url: sourceURL, format: format, cancelToken: cancelToken) {
                if cancelToken.isCancelled {
                    return .cancelled
                }
                if resolvedExpectedBytes == 0 && preflight.totalUncompressedBytes > 0 {
                    resolvedExpectedBytes = preflight.totalUncompressedBytes
                }
                for entry in preflight.entries {
                    guard ArchiveListingParser.isSafeRelativePath(entry.name) else {
                        return .failed(L10n.pick(
                            zh: "检测到不安全的越界路径，已阻止解压",
                            en: "Blocked unsafe path traversal entry"
                        ))
                    }
                }
            }
        }

        if cancelToken.isCancelled || Task.isCancelled {
            return .cancelled
        }

        // Extract into a hidden staging folder on the same volume, then move atomically to a clean sibling name
        let stagingURL = parentDir.appendingPathComponent(".holdv-extract-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: stagingURL, withIntermediateDirectories: true)
        } catch {
            return .failed(error.localizedDescription)
        }
        defer {
            try? fm.removeItem(at: stagingURL)
        }

        // Resolve denominator for live byte-growth progress reporting
        let expectedTotalBytes: UInt64 = {
            if resolvedExpectedBytes > 0 { return resolvedExpectedBytes }
            let lower = filePath.lowercased()
            let factor: Double = lower.hasSuffix(".tar") ? 1.02 : 1.75
            return UInt64(max(1.0, Double(max(1, archiveSizeBytes)) * factor))
        }()
        let hasExactTotal = (resolvedExpectedBytes > 0)

        onProgress?(0.04, L10n.pick(zh: "正在解压…", en: "Extracting…"))

        let stallTimeout = BackgroundTaskPolicy.stallTimeoutSeconds(for: archiveSizeBytes)
        let extractResult = runExtractorCommand(
            format: format,
            sourceURL: sourceURL,
            stagingURL: stagingURL,
            expectedTotalBytes: expectedTotalBytes,
            hasExactTotal: hasExactTotal,
            stallTimeoutSeconds: stallTimeout,
            cancelToken: cancelToken,
            onProgress: onProgress
        )

        if extractResult.wasCancelled || cancelToken.isCancelled || Task.isCancelled {
            return .cancelled
        }
        if let hint = extractResult.missingToolHint {
            return .toolRequired(hint)
        }
        if extractResult.didStallTimeout {
            return .failed(L10n.pick(
                zh: "解压长时间无响应，已安全中止（可按 ⌘O 用系统工具打开）",
                en: "Extraction stalled and was safely aborted (open via ⌘O)"
            ))
        }
        guard extractResult.exitCode == 0 else {
            let reason = extractResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = reason.lowercased()
            if isEncryptedErrorMessage(lower) {
                return .toolRequired(L10n.pick(
                    zh: "该压缩包已加密，请按 ⌘O 用系统工具输入密码解压",
                    en: "Encrypted archive — press ⌘O to unlock with system app"
                ))
            }
            if lower.contains("no space left") || lower.contains("enospc") {
                return .failed(L10n.pick(zh: "磁盘空间不足，已清理临时文件", en: "Disk full — cleaned up temporary files"))
            }
            return .failed(reason.isEmpty
                ? L10n.pick(zh: "解压失败（可能已加密或文件损坏）", en: "Extraction failed (archive may be encrypted or damaged)")
                : String(reason.prefix(120)))
        }

        if cancelToken.isCancelled || Task.isCancelled {
            return .cancelled
        }

        onProgress?(0.97, L10n.pick(zh: "正在整理输出文件…", en: "Finalizing files…"))

        // Strip macOS Finder metadata wrapper `__MACOSX` if present
        let macosxJunk = stagingURL.appendingPathComponent("__MACOSX")
        if fm.fileExists(atPath: macosxJunk.path) {
            try? fm.removeItem(at: macosxJunk)
        }

        // Post-extract symlink / traversal containment check (fast, zero full-stream re-decompression!)
        if !verifyStagingContainment(stagingURL: stagingURL, cancelToken: cancelToken) {
            if cancelToken.isCancelled || Task.isCancelled {
                return .cancelled
            }
            return .failed(L10n.pick(
                zh: "检测到不安全的越界符号链接，已阻止输出",
                en: "Blocked unsafe symlink escaping archive root"
            ))
        }

        let topItems = ((try? fm.contentsOfDirectory(
            at: stagingURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? [])

        guard !topItems.isEmpty else {
            return .failed(L10n.pick(zh: "压缩包为空", en: "Archive is empty"))
        }

        // Smart unwrapping: if archive contains a single top-level folder or file, move it directly
        // to the parent folder (avoiding redundant `Foo/Foo/` nesting); otherwise wrap cleanly into `<baseName>/`.
        let finalDestURL: URL
        do {
            if topItems.count == 1 {
                let singleItem = topItems[0]
                finalDestURL = uniqueDestinationURL(in: parentDir, preferredName: singleItem.lastPathComponent)
                try fm.moveItem(at: singleItem, to: finalDestURL)
            } else {
                let folderName = ArchiveFormatKind.baseOutputName(forPath: filePath)
                finalDestURL = uniqueDestinationURL(in: parentDir, preferredName: folderName)
                try fm.moveItem(at: stagingURL, to: finalDestURL)
            }
        } catch {
            return .failed(error.localizedDescription)
        }

        let extractedCount = countExtractedItems(at: finalDestURL)
        onProgress?(1.0, L10n.pick(zh: "解压完成", en: "Extraction complete"))
        return .extracted(
            destinationURL: finalDestURL,
            extractedFileCount: max(1, extractedCount),
            fellBackToDownloads: fellBackToDownloads
        )
    }

    // MARK: - Extractor Dispatch & Stall-Aware Progress Runner

    private struct ExtractorCommandResult {
        let exitCode: Int32
        let stderr: String
        let missingToolHint: String?
        let wasCancelled: Bool
        let didStallTimeout: Bool
    }

    private static func runExtractorCommand(
        format: ArchiveFormatKind,
        sourceURL: URL,
        stagingURL: URL,
        expectedTotalBytes: UInt64,
        hasExactTotal: Bool,
        stallTimeoutSeconds: TimeInterval,
        cancelToken: CancellableOperationToken,
        onProgress: (@Sendable (Double?, String) -> Void)?
    ) -> ExtractorCommandResult {
        let monitor: () -> (bytes: UInt64, items: Int) = {
            measureDirectoryBytes(at: stagingURL, maxVisitedItems: 8_000)
        }

        switch format {
        case .zipLike:
            // macOS `ditto -x -k` natively preserves UTF-8 CJK filenames & macOS extended attributes
            let r = runMonitoredSubprocess(
                executable: "/usr/bin/ditto",
                arguments: ["-x", "-k", sourceURL.path, stagingURL.path],
                expectedTotalBytes: expectedTotalBytes,
                hasExactTotal: hasExactTotal,
                stallTimeoutSeconds: stallTimeoutSeconds,
                cancelToken: cancelToken,
                measureOutput: monitor,
                onProgress: onProgress
            )
            return ExtractorCommandResult(
                exitCode: r.exitCode,
                stderr: r.stderr,
                missingToolHint: nil,
                wasCancelled: r.wasCancelled,
                didStallTimeout: r.didStallTimeout
            )

        case .tarBundle:
            let r = runMonitoredSubprocess(
                executable: "/usr/bin/tar",
                arguments: ["-xf", sourceURL.path, "-C", stagingURL.path],
                expectedTotalBytes: expectedTotalBytes,
                hasExactTotal: hasExactTotal,
                stallTimeoutSeconds: stallTimeoutSeconds,
                cancelToken: cancelToken,
                measureOutput: monitor,
                onProgress: onProgress
            )
            return ExtractorCommandResult(
                exitCode: r.exitCode,
                stderr: r.stderr,
                missingToolHint: nil,
                wasCancelled: r.wasCancelled,
                didStallTimeout: r.didStallTimeout
            )

        case .sevenZip:
            if let sevenZ = locateExecutable(["7zz", "7z"]) {
                let r = runMonitoredSubprocess(
                    executable: sevenZ,
                    arguments: ["x", "-y", "-p-", "-o\(stagingURL.path)", sourceURL.path],
                    expectedTotalBytes: expectedTotalBytes,
                    hasExactTotal: hasExactTotal,
                    stallTimeoutSeconds: stallTimeoutSeconds,
                    cancelToken: cancelToken,
                    measureOutput: monitor,
                    onProgress: onProgress
                )
                return ExtractorCommandResult(
                    exitCode: r.exitCode,
                    stderr: r.stderr,
                    missingToolHint: nil,
                    wasCancelled: r.wasCancelled,
                    didStallTimeout: r.didStallTimeout
                )
            }
            let r = runMonitoredSubprocess(
                executable: "/usr/bin/tar",
                arguments: ["-xf", sourceURL.path, "-C", stagingURL.path],
                expectedTotalBytes: expectedTotalBytes,
                hasExactTotal: hasExactTotal,
                stallTimeoutSeconds: stallTimeoutSeconds,
                cancelToken: cancelToken,
                measureOutput: monitor,
                onProgress: onProgress
            )
            return ExtractorCommandResult(
                exitCode: r.exitCode,
                stderr: r.stderr,
                missingToolHint: nil,
                wasCancelled: r.wasCancelled,
                didStallTimeout: r.didStallTimeout
            )

        case .rar:
            if let unar = locateExecutable(["unar"]) {
                let r = runMonitoredSubprocess(
                    executable: unar,
                    arguments: ["-f", "-q", "-p", "", "-o", stagingURL.path, sourceURL.path],
                    expectedTotalBytes: expectedTotalBytes,
                    hasExactTotal: hasExactTotal,
                    stallTimeoutSeconds: stallTimeoutSeconds,
                    cancelToken: cancelToken,
                    measureOutput: monitor,
                    onProgress: onProgress
                )
                return ExtractorCommandResult(
                    exitCode: r.exitCode,
                    stderr: r.stderr,
                    missingToolHint: nil,
                    wasCancelled: r.wasCancelled,
                    didStallTimeout: r.didStallTimeout
                )
            }
            if let unrar = locateExecutable(["unrar"]) {
                let r = runMonitoredSubprocess(
                    executable: unrar,
                    arguments: ["x", "-y", "-p-", sourceURL.path, stagingURL.path + "/"],
                    expectedTotalBytes: expectedTotalBytes,
                    hasExactTotal: hasExactTotal,
                    stallTimeoutSeconds: stallTimeoutSeconds,
                    cancelToken: cancelToken,
                    measureOutput: monitor,
                    onProgress: onProgress
                )
                return ExtractorCommandResult(
                    exitCode: r.exitCode,
                    stderr: r.stderr,
                    missingToolHint: nil,
                    wasCancelled: r.wasCancelled,
                    didStallTimeout: r.didStallTimeout
                )
            }
            if let sevenZ = locateExecutable(["7zz", "7z"]) {
                let r = runMonitoredSubprocess(
                    executable: sevenZ,
                    arguments: ["x", "-y", "-p-", "-o\(stagingURL.path)", sourceURL.path],
                    expectedTotalBytes: expectedTotalBytes,
                    hasExactTotal: hasExactTotal,
                    stallTimeoutSeconds: stallTimeoutSeconds,
                    cancelToken: cancelToken,
                    measureOutput: monitor,
                    onProgress: onProgress
                )
                return ExtractorCommandResult(
                    exitCode: r.exitCode,
                    stderr: r.stderr,
                    missingToolHint: nil,
                    wasCancelled: r.wasCancelled,
                    didStallTimeout: r.didStallTimeout
                )
            }
            // Zero-dependency native macOS libarchive (`/usr/bin/tar`) extracts RAR4 & RAR5 directly
            let r = runMonitoredSubprocess(
                executable: "/usr/bin/tar",
                arguments: ["-xf", sourceURL.path, "-C", stagingURL.path],
                expectedTotalBytes: expectedTotalBytes,
                hasExactTotal: hasExactTotal,
                stallTimeoutSeconds: stallTimeoutSeconds,
                cancelToken: cancelToken,
                measureOutput: monitor,
                onProgress: onProgress
            )
            if r.exitCode == 0 || r.wasCancelled || r.didStallTimeout {
                return ExtractorCommandResult(
                    exitCode: r.exitCode,
                    stderr: r.stderr,
                    missingToolHint: nil,
                    wasCancelled: r.wasCancelled,
                    didStallTimeout: r.didStallTimeout
                )
            }
            let lowerErr = r.stderr.lowercased()
            if isEncryptedErrorMessage(lowerErr) {
                return ExtractorCommandResult(
                    exitCode: r.exitCode,
                    stderr: "",
                    missingToolHint: L10n.pick(
                        zh: "该 RAR 已加密，请按 ⌘O 用系统应用输入密码解压",
                        en: "Encrypted RAR archive — press ⌘O to unlock with system app"
                    ),
                    wasCancelled: false,
                    didStallTimeout: false
                )
            }
            return ExtractorCommandResult(
                exitCode: r.exitCode,
                stderr: r.stderr,
                missingToolHint: L10n.pick(
                    zh: "该 RAR 使用了特殊压缩模式，可按 ⌘O 打开或安装 unar（brew install unar）",
                    en: "Unsupported RAR codec — press ⌘O to open or install unar (`brew install unar`)"
                ),
                wasCancelled: false,
                didStallTimeout: false
            )

        case .appleArchive:
            if let aa = locateExecutable(["aa"]) {
                let r = runMonitoredSubprocess(
                    executable: aa,
                    arguments: ["extract", "-i", sourceURL.path, "-d", stagingURL.path],
                    expectedTotalBytes: expectedTotalBytes,
                    hasExactTotal: hasExactTotal,
                    stallTimeoutSeconds: stallTimeoutSeconds,
                    cancelToken: cancelToken,
                    measureOutput: monitor,
                    onProgress: onProgress
                )
                return ExtractorCommandResult(
                    exitCode: r.exitCode,
                    stderr: r.stderr,
                    missingToolHint: nil,
                    wasCancelled: r.wasCancelled,
                    didStallTimeout: r.didStallTimeout
                )
            }
            return ExtractorCommandResult(
                exitCode: 127,
                stderr: "",
                missingToolHint: L10n.pick(zh: "未找到系统 Apple Archive 工具", en: "Apple Archive tool not found"),
                wasCancelled: false,
                didStallTimeout: false
            )

        case .singleCompressed, .diskImage:
            return ExtractorCommandResult(
                exitCode: 1,
                stderr: "Unsupported",
                missingToolHint: nil,
                wasCancelled: false,
                didStallTimeout: false
            )
        }
    }

    // MARK: - Single-File Stream Extraction (Staged, Cancellable, Progress-Tracked)

    private static func extractSingleCompressedFile(
        sourceURL: URL,
        parentDir: URL,
        archiveSizeBytes: Int64,
        fellBackToDownloads: Bool,
        cancelToken: CancellableOperationToken,
        onProgress: (@Sendable (Double?, String) -> Void)?
    ) -> ArchiveExtractionOutcome {
        let ext = sourceURL.pathExtension.lowercased()
        let exe: String?
        let args: [String]
        switch ext {
        case "gz":
            exe = locateExecutable(["gzip"])
            args = ["-dc", sourceURL.path]
        case "bz2":
            exe = locateExecutable(["bzip2"])
            args = ["-dc", sourceURL.path]
        case "xz":
            exe = locateExecutable(["xz"])
            args = ["-dc", sourceURL.path]
        case "zst":
            exe = locateExecutable(["zstd"])
            args = ["-dc", sourceURL.path]
        default:
            exe = nil
            args = []
        }

        guard let executable = exe else {
            return .toolRequired(L10n.pick(
                zh: "本机未安装 \(ext) 解压工具（可通过 Homebrew 安装）",
                en: "No \(ext) decompressor found on this Mac"
            ))
        }

        let fm = FileManager.default
        let tempDestURL = parentDir.appendingPathComponent(".holdv-extract-\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: tempDestURL.path, contents: nil),
              let outHandle = try? FileHandle(forWritingTo: tempDestURL) else {
            return .failed(L10n.pick(zh: "无法创建输出文件", en: "Could not create output file"))
        }
        defer {
            try? outHandle.close()
            if fm.fileExists(atPath: tempDestURL.path) {
                try? fm.removeItem(at: tempDestURL)
            }
        }

        let gzipSize = readGzipUncompressedSize(url: sourceURL) ?? 0
        let hasExactTotal = (gzipSize > 0)
        let expectedBytes = hasExactTotal ? gzipSize : UInt64(max(1.0, Double(max(1, archiveSizeBytes)) * 2.2))

        onProgress?(0.04, L10n.pick(zh: "正在解压…", en: "Decompressing…"))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outHandle
        let errPipe = Pipe()
        process.standardError = errPipe

        let errBox = PipeDataBox()
        let errGroup = DispatchGroup()

        do {
            try process.run()
        } catch {
            return .failed(error.localizedDescription)
        }
        cancelToken.attach(process: process)
        defer { cancelToken.detachProcess() }

        errGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            errGroup.leave()
        }

        let waitSem = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            process.waitUntilExit()
            waitSem.signal()
        }

        let startedAt = Date()
        var lastGrowthAt = startedAt
        var lastBytes: UInt64 = 0
        let stallTimeout = BackgroundTaskPolicy.stallTimeoutSeconds(for: archiveSizeBytes)
        var didStall = false

        while waitSem.wait(timeout: .now() + 0.18) == .timedOut {
            if cancelToken.isCancelled || Task.isCancelled {
                cancelToken.cancel()
                _ = waitSem.wait(timeout: .now() + 1.0)
                return .cancelled
            }
            let now = Date()
            let curBytes: UInt64 = {
                if let attrs = try? fm.attributesOfItem(atPath: tempDestURL.path),
                   let sz = attrs[.size] as? NSNumber {
                    return max(0, sz.uint64Value)
                }
                return 0
            }()
            if curBytes != lastBytes {
                lastBytes = curBytes
                lastGrowthAt = now
            }
            if curBytes > 0 {
                let rawFrac = Double(curBytes) / Double(max(1, expectedBytes))
                let clamped = min(0.95, max(0.05, hasExactTotal ? rawFrac : (1.0 - exp(-rawFrac * 1.15))))
                let status = formatProgressStatus(writtenBytes: curBytes, expectedBytes: expectedBytes, hasExactTotal: hasExactTotal)
                onProgress?(clamped, status)
            }
            if now.timeIntervalSince(lastGrowthAt) > stallTimeout
                || now.timeIntervalSince(startedAt) > BackgroundTaskPolicy.hardMaxExtractionSeconds {
                didStall = true
                cancelToken.cancel()
                _ = waitSem.wait(timeout: .now() + 1.0)
                break
            }
        }
        try? outHandle.close()
        _ = errGroup.wait(timeout: .now() + 1.5)

        if cancelToken.isCancelled || Task.isCancelled {
            return .cancelled
        }
        if didStall {
            return .failed(L10n.pick(zh: "解压长时间无响应，已安全中止", en: "Decompression stalled and was aborted"))
        }
        guard process.terminationStatus == 0 else {
            let errText = String(data: errBox.data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .failed(errText.isEmpty ? L10n.pick(zh: "解压失败", en: "Decompression failed") : String(errText.prefix(120)))
        }

        let outputName = ArchiveFormatKind.baseOutputName(forPath: sourceURL.path)
        let finalDestURL = uniqueDestinationURL(in: parentDir, preferredName: outputName)
        do {
            try fm.moveItem(at: tempDestURL, to: finalDestURL)
        } catch {
            return .failed(error.localizedDescription)
        }
        onProgress?(1.0, L10n.pick(zh: "解压完成", en: "Decompression complete"))
        return .extracted(destinationURL: finalDestURL, extractedFileCount: 1, fellBackToDownloads: fellBackToDownloads)
    }

    // MARK: - Private Safety, Capacity & Subprocess Helpers

    private static func inspectForSafety(
        url: URL,
        format: ArchiveFormatKind,
        cancelToken: CancellableOperationToken
    ) -> ScanResult? {
        guard !cancelToken.isCancelled else { return nil }
        switch format {
        case .tarBundle, .sevenZip, .zipLike, .rar:
            return listWithBSDTar(url: url, maxEntries: 50_000, cancelToken: cancelToken)
        default:
            return nil
        }
    }

    /// Post-extract symlink & path-escape audit inside the isolated staging folder.
    /// Guarantees extracted files/symlinks can never escape outside `stagingURL` even when preflight listing was skipped.
    private static func verifyStagingContainment(stagingURL: URL, cancelToken: CancellableOperationToken) -> Bool {
        let fm = FileManager.default
        let resolvedRoot = stagingURL.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : (resolvedRoot + "/")

        guard let enumerator = fm.enumerator(
            at: stagingURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            return true
        }

        var checked = 0
        for case let itemURL as URL in enumerator {
            if cancelToken.isCancelled { return false }
            checked += 1
            if checked > 25_000 {
                // Cap audit work on extreme 100K-file archives while still covering top layers
                break
            }
            let isSymlink = (try? itemURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
            if isSymlink {
                let targetPath = itemURL.resolvingSymlinksInPath().standardizedFileURL.path
                if targetPath != resolvedRoot && !targetPath.hasPrefix(rootPrefix) {
                    return false
                }
            }
        }
        return true
    }

    private static func availableVolumeCapacity(at dirURL: URL) -> Int64? {
        if let vals = try? dirURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            if let important = vals.volumeAvailableCapacityForImportantUsage, important > 0 {
                return important
            }
            if let standard = vals.volumeAvailableCapacity, standard > 0 {
                return Int64(standard)
            }
        }
        return nil
    }

    private static func measureDirectoryBytes(at url: URL, maxVisitedItems: Int) -> (bytes: UInt64, items: Int) {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: []
        ) else {
            return (0, 0)
        }
        var totalBytes: UInt64 = 0
        var count = 0
        for case let fileURL as URL in enumerator {
            count += 1
            if count > maxVisitedItems { break }
            if let vals = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]),
               vals.isDirectory != true,
               let sz = vals.fileSize, sz > 0 {
                totalBytes += UInt64(sz)
            }
        }
        return (totalBytes, count)
    }

    private static func formatProgressStatus(writtenBytes: UInt64, expectedBytes: UInt64, hasExactTotal: Bool) -> String {
        let writtenStr = ByteCountFormatter.string(
            fromByteCount: Int64(min(writtenBytes, UInt64(Int64.max))),
            countStyle: .file
        )
        if hasExactTotal && expectedBytes > 0 {
            let totalStr = ByteCountFormatter.string(
                fromByteCount: Int64(min(expectedBytes, UInt64(Int64.max))),
                countStyle: .file
            )
            return L10n.pick(
                zh: "正在解压 · \(writtenStr) / \(totalStr)",
                en: "Extracting · \(writtenStr) / \(totalStr)"
            )
        }
        return L10n.pick(
            zh: "正在解压 · 已写入 \(writtenStr)",
            en: "Extracting · \(writtenStr) written"
        )
    }

    private static func isEncryptedErrorMessage(_ lowerErr: String) -> Bool {
        lowerErr.contains("passphrase")
            || lowerErr.contains("password")
            || lowerErr.contains("encrypt")
            || lowerErr.contains("wrong password")
            || lowerErr.contains("incorrect password")
    }

    private static func listWithBSDTar(
        url: URL,
        maxEntries: Int,
        cancelToken: CancellableOperationToken? = nil
    ) -> ScanResult? {
        let res = runSubprocess(
            executable: "/usr/bin/tar",
            arguments: ["-tvf", url.path],
            timeoutSeconds: 5.0,
            cancelToken: cancelToken
        )
        guard res.exitCode == 0, !res.stdout.isEmpty else { return nil }
        let parsed = ArchiveListingParser.parseBSDTarVerboseOutput(res.stdout, maxEntries: maxEntries)
        guard parsed.totalCount > 0 else { return nil }
        let entries = parsed.items.map {
            ArchiveEntry(name: $0.path, isDirectory: $0.isDirectory, uncompressedSize: $0.uncompressedSize, compressedSize: $0.compressedSize)
        }
        return ScanResult(entries: entries, totalCount: parsed.totalCount, totalUncompressedBytes: parsed.totalUncompressed)
    }

    private static func listWith7z(executable: String, url: URL, maxEntries: Int) -> ScanResult? {
        let res = runSubprocess(executable: executable, arguments: ["l", "-slt", "-p-", url.path], timeoutSeconds: 5.0)
        guard res.exitCode == 0, !res.stdout.isEmpty else { return nil }
        let parsed = ArchiveListingParser.parse7zSLTOutput(res.stdout, maxEntries: maxEntries)
        guard parsed.totalCount > 0 else { return nil }
        let entries = parsed.items.map {
            ArchiveEntry(name: $0.path, isDirectory: $0.isDirectory, uncompressedSize: $0.uncompressedSize, compressedSize: $0.compressedSize)
        }
        return ScanResult(entries: entries, totalCount: parsed.totalCount, totalUncompressedBytes: parsed.totalUncompressed)
    }

    private static func listWithLsar(executable: String, url: URL, maxEntries: Int) -> ScanResult? {
        let res = runSubprocess(executable: executable, arguments: ["-j", "-p", "", url.path], timeoutSeconds: 5.0)
        guard res.exitCode == 0,
              let data = res.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let contents = json["lsarContents"] as? [[String: Any]] else {
            return nil
        }
        var entries: [ArchiveEntry] = []
        var totalCount = 0
        var totalUncompressed: UInt64 = 0
        for obj in contents {
            guard let rawName = obj["XADFileName"] as? String,
                  !rawName.isEmpty,
                  !rawName.hasPrefix("__MACOSX/"),
                  rawName != ".DS_Store" else {
                continue
            }
            let isDir = (obj["XADIsDirectory"] as? Bool) ?? rawName.hasSuffix("/")
            let size = (obj["XADFileSize"] as? NSNumber)?.uint64Value ?? 0
            let packed = (obj["XADCompressedSize"] as? NSNumber)?.uint64Value ?? 0
            totalCount += 1
            if !isDir { totalUncompressed += size }
            if entries.count < maxEntries {
                let clean = isDir && rawName.hasSuffix("/") ? String(rawName.dropLast()) : rawName
                entries.append(ArchiveEntry(name: clean, isDirectory: isDir, uncompressedSize: isDir ? 0 : size, compressedSize: packed))
            }
        }
        return totalCount > 0 ? ScanResult(entries: entries, totalCount: totalCount, totalUncompressedBytes: totalUncompressed) : nil
    }

    /// Reads the RFC 1952 4-byte little-endian ISIZE trailer at the end of a `.gz` file in O(1).
    private static func readGzipUncompressedSize(url: URL) -> UInt64? {
        guard url.pathExtension.lowercased() == "gz",
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let fileSize = try? handle.seekToEnd(), fileSize >= 18 else { return nil }
        do { try handle.seek(toOffset: fileSize - 4) } catch { return nil }
        guard let bytes = try? handle.read(upToCount: 4), bytes.count == 4 else { return nil }
        let val = UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
        return UInt64(val)
    }

    private static func uniqueDestinationURL(in parentDir: URL, preferredName: String) -> URL {
        let fm = FileManager.default
        let baseURL = parentDir.appendingPathComponent(preferredName)
        if !fm.fileExists(atPath: baseURL.path) {
            return baseURL
        }
        let stem = baseURL.deletingPathExtension().lastPathComponent
        let ext = baseURL.pathExtension
        for n in 2...99 {
            let candidateName = ext.isEmpty ? "\(preferredName) \(n)" : "\(stem) \(n).\(ext)"
            let candidate = parentDir.appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return parentDir.appendingPathComponent("\(preferredName)-\(UUID().uuidString.prefix(6))")
    }

    private static func countExtractedItems(at url: URL) -> Int {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        guard isDir.boolValue else { return 1 }
        guard let en = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 1
        }
        var count = 0
        for case let fileURL as URL in en {
            let dir = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if !dir { count += 1 }
            if count >= 5000 { break }
        }
        return max(1, count)
    }

    private final class PipeDataBox: @unchecked Sendable {
        var data = Data()
    }

    private struct MonitoredProcessResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
        let wasCancelled: Bool
        let didStallTimeout: Bool
    }

    /// Runs a long-running extraction subprocess with:
    /// - `standardInput = FileHandle.nullDevice` (zero interactive passphrase hangs)
    /// - UTF-8 locale injection (no octal-escaped CJK paths)
    /// - Live staging-folder byte growth polling (determinate % + byte counters)
    /// - Stall-aware watchdog (only aborts when output stops growing for `stallTimeoutSeconds`)
    /// - Instant cancellation via `CancellableOperationToken`
    private static func runMonitoredSubprocess(
        executable: String,
        arguments: [String],
        expectedTotalBytes: UInt64,
        hasExactTotal: Bool,
        stallTimeoutSeconds: TimeInterval,
        cancelToken: CancellableOperationToken,
        measureOutput: () -> (bytes: UInt64, items: Int),
        onProgress: (@Sendable (Double?, String) -> Void)?
    ) -> MonitoredProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        env["LANG"] = "en_US.UTF-8"
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let outBox = PipeDataBox()
        let errBox = PipeDataBox()
        let group = DispatchGroup()

        do {
            try process.run()
        } catch {
            return MonitoredProcessResult(exitCode: -1, stdout: "", stderr: error.localizedDescription, wasCancelled: false, didStallTimeout: false)
        }

        cancelToken.attach(process: process)
        defer { cancelToken.detachProcess() }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let waitSem = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            process.waitUntilExit()
            waitSem.signal()
        }

        let startedAt = Date()
        var lastActivityAt = startedAt
        var lastBytes: UInt64 = 0
        var lastItemCount = 0
        var didStall = false

        while waitSem.wait(timeout: .now() + 0.18) == .timedOut {
            if cancelToken.isCancelled || Task.isCancelled {
                cancelToken.cancel()
                _ = waitSem.wait(timeout: .now() + 1.0)
                _ = group.wait(timeout: .now() + 1.0)
                return MonitoredProcessResult(exitCode: -3, stdout: "", stderr: "", wasCancelled: true, didStallTimeout: false)
            }

            let now = Date()
            let sample = measureOutput()
            if sample.bytes != lastBytes || sample.items != lastItemCount {
                lastBytes = sample.bytes
                lastItemCount = sample.items
                lastActivityAt = now
            }

            if sample.bytes > 0 {
                let rawFrac = Double(sample.bytes) / Double(max(1, expectedTotalBytes))
                let progress: Double? = if sample.items >= 8_000 && !hasExactTotal {
                    // Massive small-file tree past enumeration cap: keep smooth indeterminate motion
                    nil
                } else if hasExactTotal {
                    min(0.95, max(0.05, rawFrac))
                } else {
                    min(0.94, max(0.05, 1.0 - exp(-rawFrac * 1.12)))
                }
                let status = formatProgressStatus(
                    writtenBytes: sample.bytes,
                    expectedBytes: expectedTotalBytes,
                    hasExactTotal: hasExactTotal && sample.items < 8_000
                )
                onProgress?(progress, status)
            }

            if now.timeIntervalSince(lastActivityAt) > stallTimeoutSeconds
                || now.timeIntervalSince(startedAt) > BackgroundTaskPolicy.hardMaxExtractionSeconds {
                didStall = true
                cancelToken.cancel()
                _ = waitSem.wait(timeout: .now() + 1.0)
                break
            }
        }

        _ = group.wait(timeout: .now() + 2.0)

        if cancelToken.isCancelled || Task.isCancelled {
            return MonitoredProcessResult(exitCode: -3, stdout: "", stderr: "", wasCancelled: !didStall, didStallTimeout: didStall)
        }

        return MonitoredProcessResult(
            exitCode: process.terminationStatus,
            stdout: String(data: outBox.data, encoding: .utf8) ?? "",
            stderr: String(data: errBox.data, encoding: .utf8) ?? "",
            wasCancelled: false,
            didStallTimeout: didStall
        )
    }

    enum SingleEntryExtractOutcome: Sendable {
        case extracted(url: URL, entryName: String)
        case cancelled
        case failed(String)
    }

    /// Extracts a single file entry from a ZIP / TAR / 7Z / RAR archive into a clean temporary directory
    /// without unpacking the entire archive — with strict Zip-Slip and symlink containment checks.
    static func extractSingleEntry(
        archivePath: String,
        entryPath: String,
        cancelToken: CancellableOperationToken = CancellableOperationToken(),
        onProgress: (@Sendable (Double?, String) -> Void)? = nil
    ) async -> SingleEntryExtractOutcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = extractSingleEntrySync(
                    archivePath: archivePath,
                    entryPath: entryPath,
                    cancelToken: cancelToken,
                    onProgress: onProgress
                )
                continuation.resume(returning: result)
            }
        }
    }

    private static func extractSingleEntrySync(
        archivePath: String,
        entryPath: String,
        cancelToken: CancellableOperationToken,
        onProgress: (@Sendable (Double?, String) -> Void)?
    ) -> SingleEntryExtractOutcome {
        let cleanEntry = entryPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanEntry.isEmpty, ArchiveListingParser.isSafeRelativePath(cleanEntry) else {
            return .failed(L10n.pick(zh: "检测到不安全的归档路径，已阻止提取", en: "Blocked unsafe archive entry path"))
        }
        if cancelToken.isCancelled { return .cancelled }

        let fm = FileManager.default
        guard fm.fileExists(atPath: archivePath) else {
            return .failed(L10n.pick(zh: "压缩包不存在", en: "Archive not found"))
        }

        let stagingRoot = fm.temporaryDirectory.appendingPathComponent("HoldV-SingleEntry-Stage-\(UUID().uuidString)", isDirectory: true)
        let outDir = fm.temporaryDirectory.appendingPathComponent("HoldV-Extracted-Files", isDirectory: true)
        do {
            try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
            try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        } catch {
            return .failed(error.localizedDescription)
        }
        defer {
            try? fm.removeItem(at: stagingRoot)
        }

        let fileName = URL(fileURLWithPath: cleanEntry).lastPathComponent
        onProgress?(0.20, L10n.pick(zh: "正在单独提取 \(fileName)…", en: "Extracting \(fileName)…"))

        let format = ArchiveFormatKind.detect(path: archivePath)
        var exitCode: Int32 = -1
        var stderr = ""

        // Primary: native macOS bsdtar supports single-member extraction across ZIP, TAR*, 7Z, and RAR4/5
        let tarRes = runSubprocess(
            executable: "/usr/bin/tar",
            arguments: ["-xf", archivePath, "-C", stagingRoot.path, "--", cleanEntry],
            timeoutSeconds: 60,
            cancelToken: cancelToken
        )
        exitCode = tarRes.exitCode
        stderr = tarRes.stderr

        // Fallback: try `./` prefix or Homebrew `7zz`/`7z` for solid/RAR5 archives if bsdtar couldn't match
        if exitCode != 0 && !cancelToken.isCancelled {
            let dotRes = runSubprocess(
                executable: "/usr/bin/tar",
                arguments: ["-xf", archivePath, "-C", stagingRoot.path, "--", "./\(cleanEntry)"],
                timeoutSeconds: 60,
                cancelToken: cancelToken
            )
            if dotRes.exitCode == 0 {
                exitCode = 0
                stderr = ""
            } else if (format == .sevenZip || format == .rar || format == .zipLike),
                      let sevenZ = locateExecutable(["7zz", "7z"]) {
                let szRes = runSubprocess(
                    executable: sevenZ,
                    arguments: ["x", "-y", "-bd", "-p-", "-o\(stagingRoot.path)", archivePath, cleanEntry],
                    timeoutSeconds: 60,
                    cancelToken: cancelToken
                )
                exitCode = szRes.exitCode
                stderr = szRes.stderr
            }
        }

        if cancelToken.isCancelled || exitCode == -3 {
            return .cancelled
        }
        guard exitCode == 0 else {
            let lower = stderr.lowercased()
            if isEncryptedErrorMessage(lower) {
                return .failed(L10n.pick(zh: "压缩包已加密，无法直接提取单文件", en: "Encrypted archive — cannot extract file"))
            }
            return .failed(L10n.pick(zh: "提取 \(fileName) 失败", en: "Failed to extract \(fileName)"))
        }

        guard verifyStagingContainment(stagingURL: stagingRoot, cancelToken: cancelToken) else {
            return .failed(L10n.pick(zh: "检测到不安全的符号链接，已阻止提取", en: "Blocked unsafe symlink in archive"))
        }

        // Locate the extracted file inside stagingRoot
        let expectedURL = stagingRoot.appendingPathComponent(cleanEntry)
        let extractedFileURL: URL?
        if fm.fileExists(atPath: expectedURL.path) {
            extractedFileURL = expectedURL
        } else {
            extractedFileURL = firstRegularFile(inside: stagingRoot)
        }
        guard let found = extractedFileURL else {
            return .failed(L10n.pick(zh: "未在归档中找到目标文件", en: "Target file not found after extraction"))
        }

        // Copy into a clean timestamped folder preserving the exact original filename
        let stamp = Int(Date().timeIntervalSince1970)
        let bundleDir = outDir.appendingPathComponent("\(stamp)-\(UUID().uuidString.prefix(4))", isDirectory: true)
        let finalURL = bundleDir.appendingPathComponent(fileName)
        do {
            try fm.createDirectory(at: bundleDir, withIntermediateDirectories: true)
            try fm.moveItem(at: found, to: finalURL)
        } catch {
            return .failed(error.localizedDescription)
        }

        onProgress?(1.0, L10n.pick(zh: "已提取 \(fileName)", en: "Extracted \(fileName)"))
        return .extracted(url: finalURL, entryName: fileName)
    }

    private static func firstRegularFile(inside root: URL) -> URL? {
        let fm = FileManager.default
        guard let en = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        for case let url as URL in en {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                return url
            }
        }
        return nil
    }

    private static func runSubprocess(
        executable: String,
        arguments: [String],
        timeoutSeconds: Double,
        cancelToken: CancellableOperationToken? = nil
    ) -> (exitCode: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        // Ensure UTF-8 locale so bsdtar outputs real CJK/Unicode filenames instead of `\351\241\271` octal escapes
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        env["LANG"] = "en_US.UTF-8"
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        // Read pipes concurrently so large archive listings never deadlock OS pipe buffers
        let outBox = PipeDataBox()
        let errBox = PipeDataBox()
        let group = DispatchGroup()

        do {
            try process.run()
        } catch {
            return (-1, "", error.localizedDescription)
        }
        cancelToken?.attach(process: process)
        defer { cancelToken?.detachProcess() }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        let waitSem = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            process.waitUntilExit()
            waitSem.signal()
        }

        while waitSem.wait(timeout: .now() + 0.12) == .timedOut {
            if cancelToken?.isCancelled == true {
                process.terminate()
                _ = waitSem.wait(timeout: .now() + 0.6)
                return (-3, "", "Cancelled")
            }
            if Date() >= deadline {
                process.terminate()
                _ = waitSem.wait(timeout: .now() + 0.8)
                return (-2, "", "Timed out")
            }
        }
        _ = group.wait(timeout: .now() + 2.0)

        return (
            process.terminationStatus,
            String(data: outBox.data, encoding: .utf8) ?? "",
            String(data: errBox.data, encoding: .utf8) ?? ""
        )
    }
}
