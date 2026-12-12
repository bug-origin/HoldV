import Foundation
import HoldVCore
import os

enum MultiTextMergeStyle: String, CaseIterable, Identifiable, Sendable {
    case newline
    case comma
    case bulletList
    case numberedList

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newline: L10n.pick(zh: "换行合并", en: "Newlines")
        case .comma: L10n.pick(zh: "逗号拼接", en: "Comma")
        case .bulletList: L10n.pick(zh: "无序列表", en: "Bullets")
        case .numberedList: L10n.pick(zh: "编号列表", en: "Numbered")
        }
    }
}

enum MultiZipArchiveOutcome: Equatable, Sendable {
    case created(URL)
    case cancelled
    case failed(String)
}

/// Multi-item batch collaboration engine:
/// 1. Merge multiple text/link/code clips with customizable separator or Markdown bullets
/// 2. Stitch multiple images into a horizontal strip, vertical long screenshot, or 2×2 comparison grid
/// 3. Package multiple copied files into a ready-to-paste native UTF-8 ZIP archive via cancellable `/usr/bin/ditto`
///    with disk-space pre-flight guard, live output-size progress, and guaranteed temporary file cleanup.
enum MultiItemActionService {
    private nonisolated static let logger = Logger(subsystem: "com.holdv.app", category: "MultiItemAction")

    static func mergeText(items: [ClipboardItem], style: MultiTextMergeStyle) -> String {
        let chunks = items
            .map { $0.plainText.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        switch style {
        case .newline:
            return chunks.joined(separator: "\n")
        case .comma:
            return chunks.joined(separator: ", ")
        case .bulletList:
            return chunks.map { "- \($0)" }.joined(separator: "\n")
        case .numberedList:
            return chunks.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        }
    }

    static func imageURLs(from items: [ClipboardItem], blobs: BlobStorage) -> [URL] {
        items.compactMap { item in
            if item.kind == .image, let key = item.imageBlobKey {
                let url = blobs.url(forKey: key)
                return FileManager.default.fileExists(atPath: url.path) ? url : nil
            }
            if let path = item.singleImageFilePath {
                return URL(fileURLWithPath: path)
            }
            return nil
        }
    }

    static func existingFilePaths(from items: [ClipboardItem]) -> [String] {
        var seen = Set<String>()
        var paths: [String] = []
        for item in items where item.kind == .file {
            for p in item.filePaths where FileManager.default.fileExists(atPath: p) {
                if seen.insert(p).inserted {
                    paths.append(p)
                }
            }
        }
        return paths
    }

    nonisolated static func estimateTotalBytes(forPaths paths: [String]) -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        var visited = 0
        for p in paths {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: p, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                if let sz = (try? fm.attributesOfItem(atPath: p)[.size] as? NSNumber)?.int64Value {
                    total += max(0, sz)
                }
            } else if let en = fm.enumerator(
                at: URL(fileURLWithPath: p),
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let url as URL in en {
                    visited += 1
                    if visited > 5_000 { break }
                    if let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]),
                       vals.isDirectory != true,
                       let sz = vals.fileSize, sz > 0 {
                        total += Int64(sz)
                    }
                }
            }
        }
        return total
    }

    /// Packages multiple local files into a clean `.zip` inside temp directory using cancellable `/usr/bin/ditto -c -k`
    /// with disk-space pre-flight guard, live output-size progress, and zero leftover staging files on cancel/error.
    nonisolated static func createZipArchive(
        fromFilePaths paths: [String],
        cancelToken: CancellableOperationToken = CancellableOperationToken(),
        onProgress: (@Sendable (Double?, String) -> Void)? = nil
    ) async -> MultiZipArchiveOutcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = createZipArchiveSync(
                    fromFilePaths: paths,
                    cancelToken: cancelToken,
                    onProgress: onProgress
                )
                continuation.resume(returning: result)
            }
        }
    }

    private nonisolated static func createZipArchiveSync(
        fromFilePaths paths: [String],
        cancelToken: CancellableOperationToken,
        onProgress: (@Sendable (Double?, String) -> Void)?
    ) -> MultiZipArchiveOutcome {
        guard !paths.isEmpty else {
            return .failed(L10n.pick(zh: "没有可打包的文件", en: "No files to archive"))
        }
        if cancelToken.isCancelled {
            return .cancelled
        }

        let fm = FileManager.default
        let estimatedInputBytes = estimateTotalBytes(forPaths: paths)

        // Disk free space guard on temporary volume
        if let vals = try? fm.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            let avail = vals.volumeAvailableCapacityForImportantUsage ?? vals.volumeAvailableCapacity.map(Int64.init)
            if !BackgroundTaskPolicy.hasSufficientDiskSpace(availableBytes: avail, requiredBytes: max(1_048_576, estimatedInputBytes)) {
                return .failed(L10n.pick(zh: "磁盘空间不足，无法打包压缩", en: "Not enough disk space to create archive"))
            }
        }

        let stamp = Int(Date().timeIntervalSince1970)
        let uniqueSuffix = UUID().uuidString.prefix(6)
        let stagingRoot = fm.temporaryDirectory.appendingPathComponent("HoldV-Bundle-\(stamp)-\(uniqueSuffix)", isDirectory: true)
        let outDir = fm.temporaryDirectory.appendingPathComponent("HoldV-Zips", isDirectory: true)
        let tempZip = outDir.appendingPathComponent(".HoldV-Files-\(stamp)-\(uniqueSuffix).zip.tmp")
        let finalZip = outDir.appendingPathComponent("HoldV-Files-\(stamp)-\(uniqueSuffix).zip")

        do {
            try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
            try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        } catch {
            return .failed(error.localizedDescription)
        }
        pruneOldTempZips(in: outDir, maxAgeSeconds: 6 * 3600)
        defer {
            try? fm.removeItem(at: stagingRoot)
            if fm.fileExists(atPath: tempZip.path) {
                try? fm.removeItem(at: tempZip)
            }
        }

        onProgress?(0.05, L10n.pick(zh: "准备待打包文件 (\(paths.count) 项)…", en: "Staging \(paths.count) item(s)…"))

        var usedNames = Set<String>()
        for (idx, rawPath) in paths.enumerated() {
            if cancelToken.isCancelled {
                return .cancelled
            }
            let srcURL = URL(fileURLWithPath: rawPath)
            guard fm.fileExists(atPath: srcURL.path) else { continue }
            var name = srcURL.lastPathComponent
            var suffix = 2
            while usedNames.contains(name) {
                let base = srcURL.deletingPathExtension().lastPathComponent
                let ext = srcURL.pathExtension
                name = ext.isEmpty ? "\(base)-\(suffix)" : "\(base)-\(suffix).\(ext)"
                suffix += 1
            }
            usedNames.insert(name)
            let dstURL = stagingRoot.appendingPathComponent(name)
            do {
                try fm.copyItem(at: srcURL, to: dstURL)
            } catch {
                logger.error("Failed to stage item for ZIP: \(error.localizedDescription, privacy: .public)")
                return .failed(error.localizedDescription)
            }
            let stageFrac = Double(idx + 1) / Double(max(1, paths.count))
            onProgress?(0.05 + stageFrac * 0.25, L10n.pick(
                zh: "正在收集文件 (\(idx + 1)/\(paths.count))…",
                en: "Collecting files (\(idx + 1)/\(paths.count))…"
            ))
        }

        if cancelToken.isCancelled {
            return .cancelled
        }

        onProgress?(0.30, L10n.pick(zh: "正在清理系统隐藏文件并打包…", en: "Cleaning metadata & compressing ZIP…"))

        // Strip macOS Finder `.DS_Store` / AppleDouble `._*` junk inside staged directories for Windows-clean ZIPs
        stripMacOSJunkFiles(inside: stagingRoot)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--norsrc", stagingRoot.path, tempZip.path]
        process.standardInput = FileHandle.nullDevice
        let errPipe = Pipe()
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            return .failed(error.localizedDescription)
        }
        cancelToken.attach(process: process)
        defer { cancelToken.detachProcess() }

        let waitSem = DispatchSemaphore(value: 0)
        let errBox = OSAllocatedUnfairLock(initialState: Data())
        let errReader = errPipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            while true {
                let chunk = errReader.availableData
                if chunk.isEmpty { break }
                errBox.withLock { data in
                    if data.count < 16_384 {
                        let room = 16_384 - data.count
                        data.append(chunk.prefix(room))
                    }
                }
            }
        }
        DispatchQueue.global(qos: .utility).async {
            process.waitUntilExit()
            waitSem.signal()
        }

        let startedAt = Date()
        var lastGrowthAt = startedAt
        var lastBytes: Int64 = 0
        let expectedZipBytes = max(65_536.0, Double(max(1, estimatedInputBytes)) * 0.72)
        let stallTimeout = BackgroundTaskPolicy.stallTimeoutSeconds(for: estimatedInputBytes)
        var didStall = false

        while waitSem.wait(timeout: .now() + 0.18) == .timedOut {
            if cancelToken.isCancelled {
                cancelToken.cancel()
                _ = waitSem.wait(timeout: .now() + 1.0)
                return .cancelled
            }
            let now = Date()
            let curBytes: Int64 = (try? fm.attributesOfItem(atPath: tempZip.path)[.size] as? NSNumber)?.int64Value ?? 0
            if curBytes != lastBytes {
                lastBytes = curBytes
                lastGrowthAt = now
            }
            if curBytes > 0 {
                let rawFrac = Double(curBytes) / expectedZipBytes
                let smoothed = 1.0 - exp(-rawFrac * 1.15)
                let overall = min(0.95, max(0.34, 0.32 + smoothed * 0.63))
                let writtenStr = ByteCountFormatter.string(fromByteCount: curBytes, countStyle: .file)
                onProgress?(overall, L10n.pick(
                    zh: "正在打包 · 已生成 \(writtenStr)",
                    en: "Archiving · \(writtenStr)"
                ))
            }
            if now.timeIntervalSince(lastGrowthAt) > stallTimeout
                || now.timeIntervalSince(startedAt) > BackgroundTaskPolicy.hardMaxExtractionSeconds {
                didStall = true
                cancelToken.cancel()
                _ = waitSem.wait(timeout: .now() + 1.0)
                break
            }
        }

        if cancelToken.isCancelled {
            return .cancelled
        }
        if didStall {
            return .failed(L10n.pick(zh: "打包超时，已安全清理临时文件", en: "Archiving stalled — cleaned up temp files"))
        }
        guard process.terminationStatus == 0, fm.fileExists(atPath: tempZip.path) else {
            let errData = errBox.withLock { $0 }
            let errText = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .failed(errText.isEmpty ? L10n.pick(zh: "创建 ZIP 失败", en: "Failed to create ZIP") : String(errText.prefix(120)))
        }

        try? fm.removeItem(at: finalZip)
        do {
            try fm.moveItem(at: tempZip, to: finalZip)
        } catch {
            return .failed(error.localizedDescription)
        }

        onProgress?(1.0, L10n.pick(zh: "打包完成", en: "Archive created"))
        return .created(finalZip)
    }

    private nonisolated static func stripMacOSJunkFiles(inside root: URL) {
        let fm = FileManager.default
        guard let en = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return }

        var toDelete: [URL] = []
        for case let url as URL in en {
            let name = url.lastPathComponent
            if name == ".DS_Store" || name == "__MACOSX" || name.hasPrefix("._") {
                toDelete.append(url)
            }
        }
        for url in toDelete {
            try? fm.removeItem(at: url)
        }
    }

    private nonisolated static func pruneOldTempZips(in dir: URL, maxAgeSeconds: TimeInterval) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-maxAgeSeconds)
        for url in items {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }
}
