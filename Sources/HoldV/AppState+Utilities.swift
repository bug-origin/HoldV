import AppKit
import Foundation
import HoldVCore

/// Offline local utility orchestrators separated from core `AppState`:
/// - Multi-Select Batch Operations (Text Merge, Native UTF-8 ZIP, PDF Merge)
/// - Bidirectional Markdown <-> Rich Text & File SHA-256 Verification
/// - Offline PDF Toolkit (Merge, Compress, Diagonal Watermark, High-Res PNG)
/// - Image & Video Optimization (Strip EXIF, Compact JPG, Compact MP4, Animated GIF)
/// - Archive Single-File Direct Extraction
extension AppState {

    // MARK: - 1. Multi-Select Batch Operations

    var multiSelectedItemsOrdered: [ClipboardItem] {
        guard !multiSelectedIDs.isEmpty else { return [] }
        return cachedMatches.map(\.item).filter { multiSelectedIDs.contains($0.id) }
    }

    func toggleMultiSelect(_ item: ClipboardItem) {
        if multiSelectedIDs.contains(item.id) {
            multiSelectedIDs.remove(item.id)
        } else {
            multiSelectedIDs.insert(item.id)
        }
        Haptics.tap(enabled: preferences.playHapticFeedback)
    }

    func clearMultiSelect() {
        guard !multiSelectedIDs.isEmpty else { return }
        multiSelectedIDs.removeAll()
        Haptics.tap(enabled: preferences.playHapticFeedback)
    }

    func multiSelectMergeText(style: MultiTextMergeStyle) {
        let items = multiSelectedItemsOrdered
            .filter {
                $0.kind == .text || $0.kind == .richText || $0.kind == .code || $0.kind == .link || $0.kind == .color
            }
            .map { hydratedItem(for: $0) }
        guard items.count >= 2 else { return }
        let merged = MultiItemActionService.mergeText(items: items, style: style)
        multiSelectedIDs.removeAll()
        pasteCustomText(
            merged,
            label: L10n.pick(zh: "合并文本（\(items.count) 条）", en: "Merged (\(items.count) items)")
        )
    }

    func multiSelectZipFiles() {
        let paths = MultiItemActionService.existingFilePaths(from: multiSelectedItemsOrdered)
        guard !paths.isEmpty else { return }
        multiSelectedIDs.removeAll()
        zipFilePathsInBackground(paths)
    }

    func zipFilePathsInBackground(_ rawPaths: [String]) {
        let paths = rawPaths.filter { FileManager.default.fileExists(atPath: $0) }
        guard !paths.isEmpty else { return }

        let totalBytes = MultiItemActionService.estimateTotalBytes(forPaths: paths)
        let dedupeKey = "archive-zip:\(paths.sorted().joined(separator: "|"))"
        guard let registration = backgroundTasks.beginTask(
            dedupeKey: dedupeKey,
            kind: .archiveCompress,
            title: L10n.pick(zh: "打包 \(paths.count) 个文件", en: "Archive \(paths.count) Files"),
            fileSizeBytes: totalBytes,
            initialStatus: L10n.pick(zh: "准备打包 ZIP…", en: "Preparing ZIP archive…"),
            initialProgress: 0.04,
            canCancel: true
        ) else {
            return
        }
        let taskID = registration.id
        let token = registration.token
        let startedAt = Date()
        let manager = backgroundTasks

        let swiftTask = Task { @MainActor [weak self] in
            let outcome = await MultiItemActionService.createZipArchive(
                fromFilePaths: paths,
                cancelToken: token,
                onProgress: { progress, status in
                    Task { @MainActor in
                        manager.updateProgress(id: taskID, progress: progress, statusText: status)
                    }
                }
            )
            guard let self else { return }

            switch outcome {
            case .created(let zipURL):
                guard self.autoPasteService.writeFileURLs([zipURL]) else {
                    manager.fail(id: taskID, reason: L10n.pick(zh: "写入剪贴板失败", en: "Failed to copy ZIP"), promoteIfHidden: true)
                    return
                }
                self.onAcknowledgeSelfWrite?()
                Haptics.commit(enabled: self.preferences.playHapticFeedback)

                let elapsed = Date().timeIntervalSince(startedAt)
                let safeToAutoPaste = self.isPanelOpen
                    && self.preferences.autoPasteOnSelect
                    && elapsed <= BackgroundTaskPolicy.safeAutoPasteMaxElapsedSeconds

                if safeToAutoPaste {
                    manager.complete(
                        id: taskID,
                        summary: L10n.pick(zh: "已打包并粘贴 \(paths.count) 个文件", en: "Zipped & pasted \(paths.count) files"),
                        revealPath: zipURL.path,
                        promoteIfHidden: false
                    )
                    self.requestDismissPanel(.fastCommit) { [weak self] in
                        self?.autoPasteService.sendCommandV(afterDelayMilliseconds: 25)
                    }
                    self.onShowToast?(
                        L10n.pick(
                            zh: "已将 \(paths.count) 个文件打包为 ZIP 并粘贴",
                            en: "Zipped \(paths.count) files & pasted"
                        ),
                        "doc.zipper"
                    )
                } else {
                    let summary = L10n.pick(
                        zh: "已打包 \(paths.count) 项并复制到剪贴板",
                        en: "Zipped \(paths.count) item(s) & copied"
                    )
                    manager.complete(
                        id: taskID,
                        summary: summary,
                        revealPath: zipURL.path,
                        promoteIfHidden: true
                    )
                }

            case .cancelled:
                manager.cancel(id: taskID)

            case .failed(let reason):
                manager.fail(id: taskID, reason: reason, promoteIfHidden: true)
                if self.isPanelOpen {
                    self.onShowToast?(reason, "exclamationmark.triangle")
                }
            }
        }
        backgroundTasks.attachSwiftTask(swiftTask, to: taskID)
    }

    // MARK: - 2. Bidirectional Markdown <-> Rich Text & File SHA-256

    /// Pastes Markdown text as cleanly styled rich HTML + RTF directly into WeChat, Lark, Word, Mail, Notes, or Docs.
    func pasteMarkdownAsRichText(_ markdown: String) {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let html = MarkdownRichTextEngine.markdownToCleanHTML(trimmed)
        autoPasteService.writeRichHTML(html, plainFallback: trimmed)
        onAcknowledgeSelfWrite?()
        Haptics.commit(enabled: preferences.playHapticFeedback)

        if preferences.autoPasteOnSelect {
            requestDismissPanel(.fastCommit) { [weak self] in
                self?.autoPasteService.sendCommandV(afterDelayMilliseconds: 22)
            }
            onShowToast?(
                L10n.pick(zh: "已按富文本排版粘贴", en: "Pasted as Rich Text"),
                "doc.richtext"
            )
        } else {
            onShowToast?(
                L10n.pick(zh: "已复制为富文本格式", en: "Copied as Rich Text"),
                "doc.richtext"
            )
        }
    }

    /// Converts a copied rich-text clipboard entry (HTML or RTF) into clean Markdown and pastes it immediately.
    func pasteRichTextAsMarkdown(item rawItem: ClipboardItem) {
        let item = hydratedItem(for: rawItem)
        var htmlSource: String?
        if let htmlKey = item.htmlBlobKey,
           let htmlData = repository.blobs.loadData(forKey: htmlKey),
           let decoded = String(data: htmlData, encoding: .utf8),
           !decoded.isEmpty {
            htmlSource = decoded
        } else if let rtfKey = item.rtfBlobKey,
                  let rtfData = repository.blobs.loadData(forKey: rtfKey),
                  let attr = NSAttributedString(rtf: rtfData, documentAttributes: nil),
                  let htmlData = try? attr.data(
                    from: NSRange(location: 0, length: attr.length),
                    documentAttributes: [.documentType: NSAttributedString.DocumentType.html]
                  ),
                  let decoded = String(data: htmlData, encoding: .utf8) {
            htmlSource = decoded
        }

        let markdown: String
        if let htmlSource {
            let converted = MarkdownRichTextEngine.htmlToMarkdown(htmlSource)
            markdown = converted.isEmpty ? item.plainText : converted
        } else {
            markdown = item.plainText
        }
        pasteCustomText(markdown, label: "Markdown")
    }

    /// Scans the top 16 recent clipboard text entries for SHA-256 digests so file previews auto-verify with zero overhead.
    func recentChecksumCandidates() -> [(title: String, text: String)] {
        var out: [(title: String, text: String)] = []
        for entry in allItems.prefix(16) {
            guard entry.kind == .text || entry.kind == .code || entry.kind == .richText else { continue }
            guard FileChecksumMatcher.extractDigest(from: entry.plainText)?.algorithm == .sha256 else { continue }
            out.append((title: entry.title, text: entry.plainText))
        }
        return out
    }

    /// Computes a file's streaming SHA-256 digest off-main-thread, copies it, and auto-compares against recent hashes.
    func computeAndCopyFileSHA256(filePath: String) {
        let url = URL(fileURLWithPath: filePath)
        let filename = url.lastPathComponent
        let fileSize = fileByteSize(atPath: filePath)
        let dedupeKey = "sha256:\(filePath)"
        guard let registration = backgroundTasks.beginTask(
            dedupeKey: dedupeKey,
            kind: .fileOperation,
            title: "SHA-256 · \(filename)",
            sourcePath: filePath,
            fileSizeBytes: fileSize,
            initialStatus: L10n.pick(zh: "正在计算 SHA-256…", en: "Computing SHA-256…"),
            initialProgress: nil,
            canCancel: false
        ) else {
            return
        }
        let taskID = registration.id
        let manager = backgroundTasks
        let candidates = recentChecksumCandidates()

        let swiftTask = Task { @MainActor [weak self] in
            let digest = await MediaOptimizationService.computeFileSHA256(fileURL: url)
            guard let self else { return }
            guard let digest else {
                let msg = L10n.pick(zh: "计算 SHA-256 失败", en: "Failed to compute SHA-256")
                manager.fail(id: taskID, reason: msg, promoteIfHidden: !self.isPanelOpen)
                if self.isPanelOpen { self.onShowToast?(msg, "exclamationmark.triangle") }
                return
            }

            self.autoPasteService.writeRawString(digest)
            self.onAcknowledgeSelfWrite?()
            Haptics.commit(enabled: self.preferences.playHapticFeedback)

            let verification = FileChecksumMatcher.verify(fileSHA256: digest, againstRecentCandidates: candidates)
            let summary: String
            let symbol: String
            switch verification {
            case .matched:
                summary = L10n.pick(zh: "✓ SHA-256 校验一致，已复制哈希", en: "✓ SHA-256 matched — copied")
                symbol = "checkmark.seal.fill"
            case .mismatched:
                summary = L10n.pick(zh: "✕ SHA-256 与近期校验码不一致（已复制实测值）", en: "✕ SHA-256 mismatch — copied actual digest")
                symbol = "xmark.seal.fill"
            case nil:
                summary = L10n.pick(
                    zh: "已复制 SHA-256：\(digest.prefix(12))…",
                    en: "Copied SHA-256: \(digest.prefix(12))…"
                )
                symbol = "number.square.fill"
            }

            manager.complete(
                id: taskID,
                summary: summary,
                revealPath: nil,
                promoteIfHidden: !self.isPanelOpen
            )
            if self.isPanelOpen {
                self.onShowToast?(summary, symbol)
            }
        }
        backgroundTasks.attachSwiftTask(swiftTask, to: taskID)
    }

    // MARK: - 3. Offline PDF Toolkit (Merge / Compress / Diagonal Watermark / High-Res PNG)

    func multiSelectMergePDF() {
        let sources = PDFToolboxService.mergeableSources(from: multiSelectedItemsOrdered, blobs: repository.blobs)
        guard sources.count >= 2 else { return }
        multiSelectedIDs.removeAll()
        mergePDFSourcesInBackground(sources)
    }

    func mergeFilePathsToPDF(_ rawPaths: [String]) {
        let fm = FileManager.default
        var sources: [PDFMergeSource] = []
        for path in rawPaths where fm.fileExists(atPath: path) {
            let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
            if ext == "pdf" {
                sources.append(.pdf(URL(fileURLWithPath: path)))
            } else if ClipboardItem.imageFileExtensions.contains(ext) {
                sources.append(.image(URL(fileURLWithPath: path)))
            }
        }
        guard sources.count >= 2 else { return }
        mergePDFSourcesInBackground(sources)
    }

    private func mergePDFSourcesInBackground(_ sources: [PDFMergeSource]) {
        guard sources.count >= 2 else { return }

        let dedupeKey = "pdf-merge:\(sources.count):\(Int(Date().timeIntervalSince1970 / 2))"
        guard let registration = backgroundTasks.beginTask(
            dedupeKey: dedupeKey,
            kind: .fileOperation,
            title: L10n.pick(zh: "合并 \(sources.count) 项为 PDF", en: "Merge \(sources.count) to PDF"),
            fileSizeBytes: nil,
            initialStatus: L10n.pick(zh: "正在离线合并 PDF…", en: "Merging PDF offline…"),
            initialProgress: 0.05,
            canCancel: true
        ) else {
            return
        }
        let taskID = registration.id
        let token = registration.token
        let startedAt = Date()
        let manager = backgroundTasks

        let swiftTask = Task { @MainActor [weak self] in
            let outcome = await PDFToolboxService.mergeToPDF(
                sources: sources,
                cancelToken: token,
                onProgress: { progress, status in
                    Task { @MainActor in
                        manager.updateProgress(id: taskID, progress: progress, statusText: status)
                    }
                }
            )
            guard let self else { return }
            switch outcome {
            case .created(let url, let pageCount, let byteSize):
                let sizeStr = ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file)
                let msg = L10n.pick(
                    zh: "已合并为 \(pageCount) 页 PDF（\(sizeStr)）",
                    en: "Merged \(pageCount)-page PDF (\(sizeStr))"
                )
                self.deliverAsyncFileURL(
                    taskID: taskID,
                    fileURL: url,
                    summary: msg,
                    symbol: "doc.fill.badge.plus",
                    startedAt: startedAt
                )
            case .cancelled:
                manager.cancel(id: taskID)
            case .failed(let reason):
                manager.fail(id: taskID, reason: reason, promoteIfHidden: true)
                if self.isPanelOpen { self.onShowToast?(reason, "exclamationmark.triangle") }
            }
        }
        backgroundTasks.attachSwiftTask(swiftTask, to: taskID)
    }

    func compressPDFInBackground(filePath: String) {
        let url = URL(fileURLWithPath: filePath)
        let filename = url.lastPathComponent
        let fileSize = fileByteSize(atPath: filePath)
        let dedupeKey = "pdf-compress:\(filePath)"
        guard let registration = backgroundTasks.beginTask(
            dedupeKey: dedupeKey,
            kind: .fileOperation,
            title: L10n.pick(zh: "压瘦 \(filename)", en: "Compress \(filename)"),
            sourcePath: filePath,
            fileSizeBytes: fileSize,
            initialStatus: L10n.pick(zh: "正在离线压缩 PDF…", en: "Compressing PDF offline…"),
            initialProgress: 0.05,
            canCancel: true
        ) else {
            return
        }
        let taskID = registration.id
        let token = registration.token
        let startedAt = Date()
        let manager = backgroundTasks

        let swiftTask = Task { @MainActor [weak self] in
            let outcome = await PDFToolboxService.compressPDF(
                sourceURL: url,
                cancelToken: token,
                onProgress: { progress, status in
                    Task { @MainActor in
                        manager.updateProgress(id: taskID, progress: progress, statusText: status)
                    }
                }
            )
            guard let self else { return }
            switch outcome {
            case .compressed(let outURL, let origBytes, let newBytes, _):
                let before = ByteCountFormatter.string(fromByteCount: origBytes, countStyle: .file)
                let after = ByteCountFormatter.string(fromByteCount: newBytes, countStyle: .file)
                let pct = origBytes > 0 ? max(1, Int(((Double(origBytes - newBytes) / Double(origBytes)) * 100).rounded())) : 0
                let msg = L10n.pick(
                    zh: "PDF 压瘦完成：\(before) → \(after)（-\(pct)%）",
                    en: "PDF compressed: \(before) → \(after) (-\(pct)%)"
                )
                self.deliverAsyncFileURL(
                    taskID: taskID,
                    fileURL: outURL,
                    summary: msg,
                    symbol: "arrow.down.right.and.arrow.up.left",
                    startedAt: startedAt
                )
            case .alreadyOptimal(let origBytes):
                let sz = ByteCountFormatter.string(fromByteCount: origBytes, countStyle: .file)
                let msg = L10n.pick(
                    zh: "原 PDF（\(sz)）已足够紧凑，无需压缩",
                    en: "PDF (\(sz)) is already compact"
                )
                manager.complete(id: taskID, summary: msg, revealPath: filePath, promoteIfHidden: false)
                if self.isPanelOpen { self.onShowToast?(msg, "checkmark.circle") }
            case .cancelled:
                manager.cancel(id: taskID)
            case .failed(let reason):
                manager.fail(id: taskID, reason: reason, promoteIfHidden: true)
                if self.isPanelOpen { self.onShowToast?(reason, "exclamationmark.triangle") }
            }
        }
        backgroundTasks.attachSwiftTask(swiftTask, to: taskID)
    }

    func beginPDFWatermarkPrompt(filePath: String) {
        editingAliasItem = nil
        pendingPDFWatermarkPath = filePath
        if pdfWatermarkDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pdfWatermarkDraftText = L10n.pick(zh: "仅限本次办理使用，他用无效", en: "For intended use only")
        }
        pdfWatermarkFocusTrigger &+= 1
        Haptics.tap(enabled: preferences.playHapticFeedback)
    }

    func cancelPDFWatermarkPrompt() {
        pendingPDFWatermarkPath = nil
    }

    func commitPDFWatermarkPrompt() {
        guard let filePath = pendingPDFWatermarkPath else { return }
        let watermarkText = pdfWatermarkDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !watermarkText.isEmpty else { return }
        pendingPDFWatermarkPath = nil

        let url = URL(fileURLWithPath: filePath)
        let filename = url.lastPathComponent
        let fileSize = fileByteSize(atPath: filePath)
        let dedupeKey = "pdf-watermark:\(filePath):\(watermarkText)"
        guard let registration = backgroundTasks.beginTask(
            dedupeKey: dedupeKey,
            kind: .fileOperation,
            title: L10n.pick(zh: "防盗水印 · \(filename)", en: "Watermark · \(filename)"),
            sourcePath: filePath,
            fileSizeBytes: fileSize,
            initialStatus: L10n.pick(zh: "正在添加斜向防盗水印…", en: "Applying diagonal watermark…"),
            initialProgress: 0.06,
            canCancel: true
        ) else {
            return
        }
        let taskID = registration.id
        let token = registration.token
        let startedAt = Date()
        let manager = backgroundTasks

        let swiftTask = Task { @MainActor [weak self] in
            let outcome = await PDFToolboxService.applyDiagonalWatermark(
                sourceURL: url,
                watermarkText: watermarkText,
                cancelToken: token,
                onProgress: { progress, status in
                    Task { @MainActor in
                        manager.updateProgress(id: taskID, progress: progress, statusText: status)
                    }
                }
            )
            guard let self else { return }
            switch outcome {
            case .created(let outURL, let pages, _):
                let msg = L10n.pick(
                    zh: "已为 \(pages) 页 PDF 添加防盗水印",
                    en: "Watermarked \(pages)-page PDF"
                )
                self.deliverAsyncFileURL(
                    taskID: taskID,
                    fileURL: outURL,
                    summary: msg,
                    symbol: "checkmark.shield.fill",
                    startedAt: startedAt
                )
            case .cancelled:
                manager.cancel(id: taskID)
            case .failed(let reason):
                manager.fail(id: taskID, reason: reason, promoteIfHidden: true)
                if self.isPanelOpen { self.onShowToast?(reason, "exclamationmark.triangle") }
            }
        }
        backgroundTasks.attachSwiftTask(swiftTask, to: taskID)
    }

    func exportPDFPageToPNGAndPaste(filePath: String) {
        let url = URL(fileURLWithPath: filePath)
        let filename = url.lastPathComponent
        let dedupeKey = "pdf-png:\(filePath)"
        guard let registration = backgroundTasks.beginTask(
            dedupeKey: dedupeKey,
            kind: .imageProcess,
            title: L10n.pick(zh: "导出高清 PNG · \(filename)", en: "Export PNG · \(filename)"),
            sourcePath: filePath,
            fileSizeBytes: fileByteSize(atPath: filePath),
            initialStatus: L10n.pick(zh: "正在渲染高清 PNG…", en: "Rendering high-res PNG…"),
            initialProgress: nil,
            canCancel: false
        ) else {
            return
        }
        let taskID = registration.id
        let startedAt = Date()
        let manager = backgroundTasks

        let swiftTask = Task { @MainActor [weak self] in
            let outcome = await PDFToolboxService.exportPageToPNG(sourceURL: url, pageIndex: 0)
            guard let self else { return }
            switch outcome {
            case .exported(let pngData, let w, let h, _):
                self.deliverAsyncMagicImage(
                    taskID: taskID,
                    pngData: pngData,
                    label: L10n.pick(zh: "PDF 高清图 (\(w)×\(h))", en: "PDF PNG (\(w)×\(h))"),
                    symbol: "photo.fill",
                    startedAt: startedAt
                )
            case .failed(let reason):
                manager.fail(id: taskID, reason: reason, promoteIfHidden: !self.isPanelOpen)
                if self.isPanelOpen { self.onShowToast?(reason, "exclamationmark.triangle") }
            }
        }
        backgroundTasks.attachSwiftTask(swiftTask, to: taskID)
    }

    // MARK: - 4. Image & Video Optimization (Strip EXIF / Compact JPG / Compact MP4 / Animated GIF)

    func stripImageEXIFAndPaste(_ item: ClipboardItem) {
        let fileURL: URL? = item.singleImageFilePath.map { URL(fileURLWithPath: $0) }
        let blobData: Data? = (fileURL == nil) ? item.imageBlobKey.flatMap { repository.blobs.loadData(forKey: $0) } : nil
        guard fileURL != nil || blobData != nil else { return }

        let dedupeKey = "img-exif:\(item.id.uuidString)"
        guard let registration = backgroundTasks.beginTask(
            dedupeKey: dedupeKey,
            kind: .imageProcess,
            title: L10n.pick(zh: "抹除图片 EXIF 隐私", en: "Strip Image EXIF"),
            sourcePath: fileURL?.path,
            fileSizeBytes: fileURL.flatMap { fileByteSize(atPath: $0.path) } ?? blobData.map { Int64($0.count) },
            initialStatus: L10n.pick(zh: "正在清除 GPS 与拍摄元数据…", en: "Scrubbing GPS & EXIF metadata…"),
            initialProgress: nil,
            canCancel: false
        ) else {
            return
        }
        let taskID = registration.id
        let startedAt = Date()
        let manager = backgroundTasks

        let swiftTask = Task { @MainActor [weak self] in
            let outcome = await MediaOptimizationService.stripImageMetadata(
                sourceURL: fileURL,
                sourceData: blobData,
                suggestedStem: item.title.isEmpty ? "image" : item.title
            )
            guard let self else { return }
            switch outcome {
            case .processed(let outURL, let imgData, _, _, let strippedTags):
                let detail = strippedTags.map {
                    L10n.pick(zh: "已抹除 \($0) 隐私元数据", en: "Stripped \($0) metadata")
                } ?? L10n.pick(zh: "已生成纯净无元数据图片", en: "Clean metadata-free image ready")

                if fileURL != nil {
                    self.deliverAsyncFileURL(
                        taskID: taskID,
                        fileURL: outURL,
                        summary: detail,
                        symbol: "location.slash.fill",
                        startedAt: startedAt
                    )
                } else {
                    self.deliverAsyncMagicImage(
                        taskID: taskID,
                        pngData: imgData,
                        label: detail,
                        symbol: "location.slash.fill",
                        startedAt: startedAt
                    )
                }
            case .failed(let reason):
                manager.fail(id: taskID, reason: reason, promoteIfHidden: !self.isPanelOpen)
                if self.isPanelOpen { self.onShowToast?(reason, "exclamationmark.triangle") }
            }
        }
        backgroundTasks.attachSwiftTask(swiftTask, to: taskID)
    }

    func compressImageToJPGAndPaste(_ item: ClipboardItem) {
        let fileURL: URL? = item.singleImageFilePath.map { URL(fileURLWithPath: $0) }
        let blobData: Data? = (fileURL == nil) ? item.imageBlobKey.flatMap { repository.blobs.loadData(forKey: $0) } : nil
        guard fileURL != nil || blobData != nil else { return }

        let dedupeKey = "img-jpg:\(item.id.uuidString)"
        guard let registration = backgroundTasks.beginTask(
            dedupeKey: dedupeKey,
            kind: .imageProcess,
            title: L10n.pick(zh: "压瘦并转为 JPG", en: "Compact JPG"),
            sourcePath: fileURL?.path,
            fileSizeBytes: fileURL.flatMap { fileByteSize(atPath: $0.path) } ?? blobData.map { Int64($0.count) },
            initialStatus: L10n.pick(zh: "正在优化压缩为 JPG…", en: "Optimizing to compact JPG…"),
            initialProgress: nil,
            canCancel: false
        ) else {
            return
        }
        let taskID = registration.id
        let startedAt = Date()
        let manager = backgroundTasks

        let swiftTask = Task { @MainActor [weak self] in
            let outcome = await MediaOptimizationService.compressToCompactJPG(
                sourceURL: fileURL,
                sourceData: blobData,
                suggestedStem: item.title.isEmpty ? "image" : item.title
            )
            guard let self else { return }
            switch outcome {
            case .processed(let outURL, let jpgData, let origBytes, let outBytes, _):
                let before = ByteCountFormatter.string(fromByteCount: origBytes, countStyle: .file)
                let after = ByteCountFormatter.string(fromByteCount: outBytes, countStyle: .file)
                let label = L10n.pick(zh: "JPG 压瘦：\(before) → \(after)", en: "Compact JPG: \(before) → \(after)")
                if fileURL != nil {
                    self.deliverAsyncFileURL(
                        taskID: taskID,
                        fileURL: outURL,
                        summary: label,
                        symbol: "arrow.down.right.and.arrow.up.left",
                        startedAt: startedAt
                    )
                } else {
                    self.deliverAsyncMagicImage(
                        taskID: taskID,
                        pngData: jpgData,
                        label: label,
                        symbol: "arrow.down.right.and.arrow.up.left",
                        startedAt: startedAt
                    )
                }
            case .failed(let reason):
                manager.fail(id: taskID, reason: reason, promoteIfHidden: !self.isPanelOpen)
                if self.isPanelOpen { self.onShowToast?(reason, "exclamationmark.triangle") }
            }
        }
        backgroundTasks.attachSwiftTask(swiftTask, to: taskID)
    }

    func compressVideoToMP4InBackground(filePath: String) {
        let url = URL(fileURLWithPath: filePath)
        let filename = url.lastPathComponent
        let fileSize = fileByteSize(atPath: filePath)
        let dedupeKey = "video-mp4:\(filePath)"
        guard let registration = backgroundTasks.beginTask(
            dedupeKey: dedupeKey,
            kind: .fileOperation,
            title: L10n.pick(zh: "压小 MP4 · \(filename)", en: "Compact MP4 · \(filename)"),
            sourcePath: filePath,
            fileSizeBytes: fileSize,
            initialStatus: L10n.pick(zh: "正在压瘦视频为 MP4…", en: "Compressing video to MP4…"),
            initialProgress: 0.04,
            canCancel: true
        ) else {
            return
        }
        let taskID = registration.id
        let token = registration.token
        let startedAt = Date()
        let manager = backgroundTasks

        let swiftTask = Task { @MainActor [weak self] in
            let outcome = await MediaOptimizationService.compressVideoToMP4(
                sourceURL: url,
                cancelToken: token,
                onProgress: { progress, status in
                    Task { @MainActor in
                        manager.updateProgress(id: taskID, progress: progress, statusText: status)
                    }
                }
            )
            guard let self else { return }
            switch outcome {
            case .created(let outURL, _, _, let detail):
                let summary = L10n.pick(zh: "MP4 压瘦完成 · \(detail)", en: "MP4 ready · \(detail)")
                self.deliverAsyncFileURL(
                    taskID: taskID,
                    fileURL: outURL,
                    summary: summary,
                    symbol: "film.fill",
                    startedAt: startedAt
                )
            case .cancelled:
                manager.cancel(id: taskID)
            case .failed(let reason):
                manager.fail(id: taskID, reason: reason, promoteIfHidden: true)
                if self.isPanelOpen { self.onShowToast?(reason, "exclamationmark.triangle") }
            }
        }
        backgroundTasks.attachSwiftTask(swiftTask, to: taskID)
    }

    func convertVideoToGIFInBackground(filePath: String) {
        let url = URL(fileURLWithPath: filePath)
        let filename = url.lastPathComponent
        let fileSize = fileByteSize(atPath: filePath)
        let dedupeKey = "video-gif:\(filePath)"
        guard let registration = backgroundTasks.beginTask(
            dedupeKey: dedupeKey,
            kind: .imageProcess,
            title: L10n.pick(zh: "转为 GIF · \(filename)", en: "Convert GIF · \(filename)"),
            sourcePath: filePath,
            fileSizeBytes: fileSize,
            initialStatus: L10n.pick(zh: "正在截取画面生成动态 GIF…", en: "Generating animated GIF…"),
            initialProgress: 0.06,
            canCancel: true
        ) else {
            return
        }
        let taskID = registration.id
        let token = registration.token
        let startedAt = Date()
        let manager = backgroundTasks

        let swiftTask = Task { @MainActor [weak self] in
            let outcome = await MediaOptimizationService.convertVideoToGIF(
                sourceURL: url,
                cancelToken: token,
                onProgress: { progress, status in
                    Task { @MainActor in
                        manager.updateProgress(id: taskID, progress: progress, statusText: status)
                    }
                }
            )
            guard let self else { return }
            switch outcome {
            case .created(let outURL, _, _, let detail):
                let summary = L10n.pick(zh: "动态 GIF 已就绪（\(detail)）", en: "GIF ready (\(detail))")
                self.deliverAsyncFileURL(
                    taskID: taskID,
                    fileURL: outURL,
                    summary: summary,
                    symbol: "photo.on.rectangle.angled",
                    startedAt: startedAt
                )
            case .cancelled:
                manager.cancel(id: taskID)
            case .failed(let reason):
                manager.fail(id: taskID, reason: reason, promoteIfHidden: true)
                if self.isPanelOpen { self.onShowToast?(reason, "exclamationmark.triangle") }
            }
        }
        backgroundTasks.attachSwiftTask(swiftTask, to: taskID)
    }

    // MARK: - 5. Archive Single-File Direct Extraction

    func extractSingleArchiveEntry(
        archivePath: String,
        entryPath: String,
        entryName: String,
        expectedSize: UInt64
    ) {
        let dedupeKey = "archive-entry:\(archivePath)::\(entryPath)"
        let sizeInt = Int64(min(expectedSize, UInt64(Int64.max)))
        guard let registration = backgroundTasks.beginTask(
            dedupeKey: dedupeKey,
            kind: .archiveExtract,
            title: L10n.pick(zh: "提取 \(entryName)", en: "Extract \(entryName)"),
            sourcePath: archivePath,
            fileSizeBytes: sizeInt > 0 ? sizeInt : nil,
            initialStatus: L10n.pick(zh: "正在单独提取 \(entryName)…", en: "Extracting \(entryName)…"),
            initialProgress: 0.15,
            canCancel: true
        ) else {
            return
        }
        let taskID = registration.id
        let token = registration.token
        let startedAt = Date()
        let manager = backgroundTasks

        let swiftTask = Task { @MainActor [weak self] in
            let outcome = await ArchiveInspectorService.extractSingleEntry(
                archivePath: archivePath,
                entryPath: entryPath,
                cancelToken: token,
                onProgress: { progress, status in
                    Task { @MainActor in
                        manager.updateProgress(id: taskID, progress: progress, statusText: status)
                    }
                }
            )
            guard let self else { return }
            switch outcome {
            case .extracted(let outURL, let name):
                let summary = L10n.pick(zh: "已提取「\(name)」", en: "Extracted \"\(name)\"")
                self.deliverAsyncFileURL(
                    taskID: taskID,
                    fileURL: outURL,
                    summary: summary,
                    symbol: "arrow.down.doc.fill",
                    startedAt: startedAt
                )
            case .cancelled:
                manager.cancel(id: taskID)
            case .failed(let reason):
                manager.fail(id: taskID, reason: reason, promoteIfHidden: true)
                if self.isPanelOpen { self.onShowToast?(reason, "exclamationmark.triangle") }
            }
        }
        backgroundTasks.attachSwiftTask(swiftTask, to: taskID)
    }

    /// Shared smart file delivery: writes file URL onto pasteboard and safely auto-pastes if quick & panel open,
    /// or surfaces live completion with Finder reveal in Notch Island / Floating Activity HUD.
    private func deliverAsyncFileURL(
        taskID: UUID,
        fileURL: URL,
        summary: String,
        symbol: String,
        startedAt: Date
    ) {
        guard autoPasteService.writeFileURLs([fileURL]) else {
            backgroundTasks.fail(
                id: taskID,
                reason: L10n.pick(zh: "写入剪贴板失败", en: "Failed to copy output file"),
                promoteIfHidden: true
            )
            return
        }
        onAcknowledgeSelfWrite?()
        Haptics.commit(enabled: preferences.playHapticFeedback)

        let elapsed = Date().timeIntervalSince(startedAt)
        let safeToAutoPaste = isPanelOpen
            && preferences.autoPasteOnSelect
            && elapsed <= BackgroundTaskPolicy.safeAutoPasteMaxElapsedSeconds

        if safeToAutoPaste {
            backgroundTasks.complete(
                id: taskID,
                summary: summary,
                revealPath: fileURL.path,
                promoteIfHidden: false
            )
            requestDismissPanel(.fastCommit) { [weak self] in
                self?.autoPasteService.sendCommandV(afterDelayMilliseconds: 25)
            }
            onShowToast?(summary, symbol)
        } else {
            backgroundTasks.complete(
                id: taskID,
                summary: L10n.pick(zh: "\(summary) · 已复制", en: "\(summary) · Copied"),
                revealPath: fileURL.path,
                promoteIfHidden: true
            )
        }
    }
}
