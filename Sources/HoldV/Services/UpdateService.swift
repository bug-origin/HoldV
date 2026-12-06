import AppKit
import CryptoKit
import Foundation
import HoldVCore
import Observation
import os
import Security

enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate(currentVersion: String)
    case available(GitHubReleaseInfo)
    case downloading(release: GitHubReleaseInfo, progress: Double, receivedBytes: Int64, totalBytes: Int64)
    case verifying(GitHubReleaseInfo)
    case installing(GitHubReleaseInfo)
    case manualInstallNeeded(release: GitHubReleaseInfo, stagedAppURL: URL, reason: String)
    case failed(message: String, releaseURL: URL?)

    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .verifying, .installing:
            return true
        default:
            return false
        }
    }
}

/// Zero-dependency, pure-Swift GitHub Releases updater with strict HTTPS allowlist,
/// CryptoKit SHA-256 verification, Security.framework code signature + Team ID enforcement,
/// and atomic same-directory app replacement with rollback.
@Observable
final class UpdateService {
    static let githubOwner = "bug-origin"
    static let githubRepo = "HoldV"
    static let releasesPageURL = URL(string: "https://github.com/\(githubOwner)/\(githubRepo)/releases")!
    private static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/\(githubOwner)/\(githubRepo)/releases/latest")!
    private static let maxDownloadBytes: Int64 = 150 * 1024 * 1024 // 150 MB safety cap

    private let logger = Logger(subsystem: "com.holdv.app", category: "UpdateService")
    private let preferencesStore: PreferencesStore

    private(set) var state: UpdateState = .idle
    private(set) var availableRelease: GitHubReleaseInfo?
    var languageRevision: Int = 0

    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var activeDownloadDelegate: GitHubDownloadDelegate?
    @ObservationIgnored private var activeStagingDir: URL?

    var currentVersionString: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
    }

    var currentVersion: SemanticVersion {
        SemanticVersion(parsing: currentVersionString) ?? SemanticVersion(major: 1, minor: 0, patch: 0)
    }

    init(preferencesStore: PreferencesStore) {
        self.preferencesStore = preferencesStore
    }

    // MARK: - Check for Updates

    /// Performs a quiet automatic check at most once every 24 hours when enabled in preferences.
    func checkAutomaticallyIfNeeded(enabled: Bool, onFoundUpdate: @escaping (GitHubReleaseInfo) -> Void) {
        guard !state.isBusy else { return }
        guard UpdateCheckPolicy.shouldAutoCheck(
            enabled: enabled,
            lastCheckAt: preferencesStore.lastUpdateCheckAt
        ) else {
            return
        }

        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let release = try await self.fetchLatestRelease()
                guard !Task.isCancelled else { return }
                self.preferencesStore.lastUpdateCheckAt = Date()

                if UpdateCheckPolicy.shouldOfferUpdate(
                    releaseVersion: release.version,
                    currentVersion: self.currentVersion,
                    skippedVersion: self.preferencesStore.skippedUpdateVersion,
                    ignoreSkipped: false
                ) {
                    self.availableRelease = release
                    self.state = .available(release)
                    onFoundUpdate(release)
                } else if release.version <= self.currentVersion {
                    self.availableRelease = nil
                }
            } catch {
                self.logger.debug("Background update check skipped/failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Performs a user-initiated check, ignoring skipped versions and surfacing clear status in the Update window.
    func checkNow() {
        guard !state.isBusy else { return }
        state = .checking

        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let release = try await self.fetchLatestRelease()
                guard !Task.isCancelled else { return }
                self.preferencesStore.lastUpdateCheckAt = Date()

                if UpdateCheckPolicy.shouldOfferUpdate(
                    releaseVersion: release.version,
                    currentVersion: self.currentVersion,
                    skippedVersion: self.preferencesStore.skippedUpdateVersion,
                    ignoreSkipped: true
                ) {
                    self.availableRelease = release
                    self.state = .available(release)
                } else {
                    self.availableRelease = nil
                    self.state = .upToDate(currentVersion: self.currentVersion.normalizedString)
                }
            } catch is CancellationError {
                self.state = .idle
            } catch {
                self.logger.error("Manual update check failed: \(error.localizedDescription, privacy: .public)")
                self.state = .failed(
                    message: Self.friendlyErrorMessage(for: error),
                    releaseURL: Self.releasesPageURL
                )
            }
        }
    }

    func skipRelease(_ release: GitHubReleaseInfo) {
        preferencesStore.skippedUpdateVersion = release.version.normalizedString
        if availableRelease?.version == release.version {
            availableRelease = nil
        }
        state = .idle
    }

    func cancelActiveDownload() {
        activeDownloadDelegate?.cancel()
        activeDownloadDelegate = nil
        activeTask?.cancel()
        activeTask = nil
        cleanupStagingDirectory()
        if let release = availableRelease {
            state = .available(release)
        } else {
            state = .idle
        }
    }

    // MARK: - Download, Verify & Atomic Install

    func downloadAndInstall(_ release: GitHubReleaseInfo) {
        guard !state.isBusy else { return }
        cleanupStagingDirectory()

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HoldV-Update-\(UUID().uuidString)", isDirectory: true)
        activeStagingDir = stagingDir

        state = .downloading(release: release, progress: 0, receivedBytes: 0, totalBytes: release.zipAssetSize)

        let expectedMinVersion = currentVersion
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

                // 1. Download verified GitHub ZIP asset with strict HTTPS redirect guard & live progress
                let zipDestURL = stagingDir.appendingPathComponent(release.zipAssetName)
                let downloadedSize = try await self.downloadFile(
                    from: release.zipAssetURL,
                    to: zipDestURL,
                    expectedBytes: release.zipAssetSize
                ) { [weak self] received, total in
                    guard let self else { return }
                    let denom = total > 0 ? total : max(release.zipAssetSize, 1)
                    let fraction = min(max(Double(received) / Double(denom), 0), 1)
                    self.state = .downloading(
                        release: release,
                        progress: fraction,
                        receivedBytes: received,
                        totalBytes: total > 0 ? total : release.zipAssetSize
                    )
                }

                guard !Task.isCancelled else { return }
                guard downloadedSize > 0, downloadedSize <= Self.maxDownloadBytes else {
                    throw UpdateServiceError.downloadSizeInvalid
                }

                // 2. Verify SHA-256 checksum (if SHA256SUMS.txt exists on release) + extract + code-sign check
                self.state = .verifying(release)

                var expectedSHA256: String?
                if let checksumURL = release.checksumAssetURL {
                    let checksumData = try await self.fetchData(from: checksumURL)
                    guard !Task.isCancelled else { return }
                    guard let text = String(data: checksumData, encoding: .utf8),
                          let parsedHash = GitHubUpdateParser.parseExpectedSHA256(
                              from: text,
                              forFilename: release.zipAssetName
                          ) else {
                        throw UpdateServiceError.checksumEntryMissing(release.zipAssetName)
                    }
                    expectedSHA256 = parsedHash
                }

                let currentAppURL = Bundle.main.bundleURL.standardizedFileURL
                let verifiedAppURL = try await UpdateVerifier.verifyAndExtract(
                    zipURL: zipDestURL,
                    stagingDir: stagingDir,
                    expectedSHA256: expectedSHA256,
                    currentAppURL: currentAppURL,
                    currentVersion: expectedMinVersion,
                    expectedReleaseVersion: release.version
                )

                guard !Task.isCancelled else { return }

                // 3. Check whether current HoldV.app location supports atomic in-place replacement
                if let blockerReason = Self.inPlaceReplacementBlocker(for: currentAppURL) {
                    // Keep stagingDir alive so user can drag verified HoldV.app straight to /Applications
                    self.activeStagingDir = nil
                    self.state = .manualInstallNeeded(
                        release: release,
                        stagedAppURL: verifiedAppURL,
                        reason: blockerReason
                    )
                    return
                }

                // 4. Launch detached atomic swap script and exit cleanly so HoldV flushes SQLite WAL
                self.state = .installing(release)
                try Self.launchAtomicSwapAndRelaunch(
                    targetAppURL: currentAppURL,
                    candidateAppURL: verifiedAppURL,
                    stagingDir: stagingDir
                )

                // Script takes ownership of cleaning up `stagingDir`
                self.activeStagingDir = nil
                self.preferencesStore.skippedUpdateVersion = nil
                try? await Task.sleep(for: .milliseconds(120))
                NSApp.terminate(nil)
            } catch is CancellationError {
                self.cleanupStagingDirectory()
                self.state = .available(release)
            } catch {
                self.logger.error("Update installation failed: \(error.localizedDescription, privacy: .public)")
                self.cleanupStagingDirectory()
                self.state = .failed(
                    message: Self.friendlyErrorMessage(for: error),
                    releaseURL: release.htmlURL
                )
            }
        }
    }

    // MARK: - Networking (Redirect-Guarded HTTPS Only)

    private func fetchLatestRelease() async throws -> GitHubReleaseInfo {
        let data = try await fetchData(from: Self.latestReleaseAPIURL, acceptHeader: "application/vnd.github+json")
        return try GitHubUpdateParser.parseLatestRelease(from: data, preferredArch: "arm64")
    }

    private func fetchData(from url: URL, acceptHeader: String? = nil) async throws -> Data {
        guard GitHubUpdateParser.isAllowedDownloadURL(url) else {
            throw GitHubUpdateParserError.untrustedDownloadURL(url.absoluteString)
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        let delegate = GitHubRedirectGuardDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.setValue("HoldV/\(currentVersionString) (macOS)", forHTTPHeaderField: "User-Agent")
        if let acceptHeader {
            request.setValue(acceptHeader, forHTTPHeaderField: "Accept")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw UpdateServiceError.networkResponseInvalid
            }
            guard (200...299).contains(http.statusCode) else {
                if http.statusCode == 403 || http.statusCode == 429 {
                    throw UpdateServiceError.rateLimited
                }
                throw UpdateServiceError.httpStatus(http.statusCode)
            }
            return data
        } catch {
            if let rejected = delegate.rejectedRedirectURL {
                throw GitHubUpdateParserError.untrustedDownloadURL(rejected)
            }
            throw error
        }
    }

    private func downloadFile(
        from url: URL,
        to destinationURL: URL,
        expectedBytes: Int64,
        onProgress: @escaping @MainActor (Int64, Int64) -> Void
    ) async throws -> Int64 {
        guard GitHubUpdateParser.isAllowedDownloadURL(url) else {
            throw GitHubUpdateParserError.untrustedDownloadURL(url.absoluteString)
        }

        let cancelBox = DownloadCancelBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let delegate = GitHubDownloadDelegate(
                    destinationURL: destinationURL,
                    maxBytes: Self.maxDownloadBytes,
                    onProgress: { received, total in
                        Task { @MainActor in
                            onProgress(received, total)
                        }
                    },
                    onCompletion: { [weak self] result in
                        Task { @MainActor in
                            self?.activeDownloadDelegate = nil
                            continuation.resume(with: result)
                        }
                    }
                )
                self.activeDownloadDelegate = delegate
                cancelBox.setDelegate(delegate)

                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 30
                config.timeoutIntervalForResource = 300
                let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)

                var request = URLRequest(url: url)
                request.setValue("HoldV/\(currentVersionString) (macOS)", forHTTPHeaderField: "User-Agent")
                let task = session.downloadTask(with: request)
                delegate.attach(session: session, task: task)
                task.resume()
            }
        } onCancel: {
            cancelBox.cancel()
        }
    }

    // MARK: - In-Place Replaceability & Atomic Swap Script

    private static func inPlaceReplacementBlocker(for bundleURL: URL) -> String? {
        guard bundleURL.pathExtension == "app" else {
            return L10n.pick(
                zh: "当前非标准 .app 应用包运行环境，请手动使用已验证的新版 HoldV.app。",
                en: "HoldV is not running from a standard .app bundle. Please move the verified HoldV.app manually.",
                ja: "標準の .app バンドル外で実行中のため、検証済みの新しい HoldV.app を手動で置き換えてください。",
                ko: "표준 .app 번들에서 실행 중이 아니므로 검증된 새 HoldV.app을 수동으로 설치해 주세요.",
                es: "HoldV no se ejecuta desde un paquete .app estándar. Instala manualmente la nueva HoldV.app verificada."
            )
        }
        if bundleURL.path.contains("/AppTranslocation/") {
            return L10n.pick(
                zh: "当前应用运行在 macOS 临时隔离目录中，请先将新版 HoldV.app 拖入「应用程序」文件夹。",
                en: "HoldV is running from a macOS App Translocation folder. Drag the verified HoldV.app into Applications.",
                ja: "macOS の一時隔離フォルダから実行中です。検証済みの新しい HoldV.app を「アプリケーション」へドラッグしてください。",
                ko: "macOS 임시 격리 폴더에서 실행 중입니다. 검증된 새 HoldV.app을 '응용 프로그램' 폴더로 드래그하세요.",
                es: "HoldV se ejecuta desde una carpeta temporal de macOS. Arrastra la nueva HoldV.app a Aplicaciones."
            )
        }
        if let values = try? bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
           values.volumeIsReadOnly == true {
            return L10n.pick(
                zh: "当前应用正从只读磁盘（如 DMG）运行，请将已验证的新版 HoldV.app 拖入「应用程序」文件夹。",
                en: "HoldV is running from a read-only volume (such as a DMG). Drag the verified HoldV.app into Applications.",
                ja: "読み取り専用ボリューム（DMG 等）から実行中です。検証済みの新しい HoldV.app を「アプリケーション」へドラッグしてください。",
                ko: "읽기 전용 디스크(DMG 등)에서 실행 중입니다. 검증된 새 HoldV.app을 '응용 프로그램' 폴더로 드래그하세요.",
                es: "HoldV se ejecuta desde un volumen de solo lectura (como un DMG). Arrastra la nueva HoldV.app a Aplicaciones."
            )
        }
        let parentDir = bundleURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path),
              FileManager.default.isWritableFile(atPath: bundleURL.path) else {
            return L10n.pick(
                zh: "当前安装目录没有写入权限，已为你校验好新版 HoldV.app，请手动拖入替换。",
                en: "The current install folder is not writable. The verified HoldV.app is ready to replace manually.",
                ja: "現在のインストール先に書き込み権限がありません。検証済みの HoldV.app を手動で置き換えてください。",
                ko: "현재 설치 폴더에 쓰기 권한이 없습니다. 검증된 HoldV.app을 수동으로 드래그해 교체하세요.",
                es: "La carpeta de instalación no tiene permiso de escritura. La nueva HoldV.app verificada está lista para reemplazarse manualmente."
            )
        }
        return nil
    }

    private static func launchAtomicSwapAndRelaunch(
        targetAppURL: URL,
        candidateAppURL: URL,
        stagingDir: URL
    ) throws {
        let scriptURL = stagingDir.appendingPathComponent("apply_update.sh")
        // Positional arguments prevent any shell metacharacter injection in file paths.
        // Stage into target's parent directory via `ditto` first so the final swap is two
        // microsecond same-volume atomic renames with guaranteed rollback on error.
        let script = """
        #!/bin/sh
        OLD_PID="$1"
        TARGET="$2"
        CANDIDATE="$3"
        STAGING="$4"
        NEW_STAGE="${TARGET}.new-$$"
        BACKUP="${TARGET}.backup-$$"

        COUNT=0
        while kill -0 "$OLD_PID" 2>/dev/null; do
            COUNT=$((COUNT + 1))
            if [ "$COUNT" -ge 150 ]; then
                rm -rf "$STAGING" 2>/dev/null || true
                exit 1
            fi
            sleep 0.1
        done

        if ! /usr/bin/ditto "$CANDIDATE" "$NEW_STAGE"; then
            rm -rf "$NEW_STAGE" "$STAGING" 2>/dev/null || true
            /usr/bin/open -n "$TARGET" 2>/dev/null || true
            exit 1
        fi

        if ! /bin/mv "$TARGET" "$BACKUP"; then
            rm -rf "$NEW_STAGE" "$STAGING" 2>/dev/null || true
            /usr/bin/open -n "$TARGET" 2>/dev/null || true
            exit 1
        fi

        if ! /bin/mv "$NEW_STAGE" "$TARGET"; then
            /bin/mv "$BACKUP" "$TARGET" 2>/dev/null || true
            rm -rf "$NEW_STAGE" "$STAGING" 2>/dev/null || true
            /usr/bin/open -n "$TARGET" 2>/dev/null || true
            exit 1
        fi

        /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
        rm -rf "$BACKUP" 2>/dev/null || true
        /usr/bin/open -n "$TARGET"
        rm -rf "$STAGING" 2>/dev/null || true
        """

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            scriptURL.path,
            String(ProcessInfo.processInfo.processIdentifier),
            targetAppURL.path,
            candidateAppURL.path,
            stagingDir.path
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    private func cleanupStagingDirectory() {
        if let dir = activeStagingDir {
            try? FileManager.default.removeItem(at: dir)
            activeStagingDir = nil
        }
    }

    private static func friendlyErrorMessage(for error: Error) -> String {
        if let localized = error as? LocalizedError, let desc = localized.errorDescription {
            return desc
        }
        return L10n.pick(
            zh: "网络或校验失败：\(error.localizedDescription)",
            en: "Network or verification failed: \(error.localizedDescription)",
            ja: "通信または検証に失敗しました：\(error.localizedDescription)",
            ko: "네트워크 또는 검증 실패: \(error.localizedDescription)",
            es: "Error de red o verificación: \(error.localizedDescription)"
        )
    }
}

// MARK: - Error Types

enum UpdateServiceError: Error, LocalizedError, Sendable {
    case networkResponseInvalid
    case rateLimited
    case httpStatus(Int)
    case downloadSizeInvalid
    case checksumEntryMissing(String)
    case checksumMismatch
    case extractionFailed
    case appBundleMissingInArchive
    case invalidCodeSignature
    case bundleIdentifierMismatch
    case currentBuildUnsigned
    case teamIdentifierMismatch
    case versionDowngradeRejected

    var errorDescription: String? {
        switch self {
        case .networkResponseInvalid:
            L10n.pick(
                zh: "GitHub 返回了无效响应",
                en: "GitHub returned an invalid response",
                ja: "GitHub から無効な応答が返されました",
                ko: "GitHub에서 잘못된 응답을 반환했습니다",
                es: "GitHub devolvió una respuesta no válida"
            )
        case .rateLimited:
            L10n.pick(
                zh: "GitHub API 访问频率受限，请稍后再试或前往发布页下载",
                en: "GitHub API rate limit reached. Try again later or download from Releases.",
                ja: "GitHub API のレート制限に達しました。しばらくしてから再試行するかリリースページからダウンロードしてください。",
                ko: "GitHub API 요청 한도에 도달했습니다. 잠시 후 다시 시도하거나 릴리스 페이지에서 다운로드하세요.",
                es: "Se alcanzó el límite de la API de GitHub. Inténtalo más tarde o descarga desde Releases."
            )
        case .httpStatus(let code):
            L10n.pick(
                zh: "GitHub 返回状态码 HTTP \(code)",
                en: "GitHub returned HTTP \(code)",
                ja: "GitHub が HTTP \(code) を返しました",
                ko: "GitHub에서 HTTP \(code) 상태를 반환했습니다",
                es: "GitHub devolvió el código HTTP \(code)"
            )
        case .downloadSizeInvalid:
            L10n.pick(
                zh: "下载的安装包体积异常，已中止安装",
                en: "Downloaded package size is invalid. Installation aborted.",
                ja: "ダウンロードしたパッケージのサイズが異常なため中断しました",
                ko: "다운로드한 패키지 크기가 비정상적이어서 설치를 중단했습니다",
                es: "El tamaño del paquete descargado no es válido. Instalación cancelada."
            )
        case .checksumEntryMissing(let name):
            L10n.pick(
                zh: "校验清单中缺少 \(name) 的 SHA-256 记录，已中止安装",
                en: "SHA-256 entry for \(name) is missing from checksum manifest. Installation aborted.",
                ja: "チェックサム一覧に \(name) の SHA-256 記録がないため中断しました",
                ko: "체크섬 목록에 \(name)의 SHA-256 항목이 없어 설치를 중단했습니다",
                es: "Falta la entrada SHA-256 de \(name) en el manifiesto. Instalación cancelada."
            )
        case .checksumMismatch:
            L10n.pick(
                zh: "安装包 SHA-256 校验失败，文件可能已损坏或被篡改",
                en: "SHA-256 verification failed. The file may be corrupted or tampered with.",
                ja: "SHA-256 検証に失敗しました。ファイルが破損または改ざんされている可能性があります。",
                ko: "SHA-256 검증에 실패했습니다. 파일이 손상되었거나 변조되었을 수 있습니다.",
                es: "Error en la verificación SHA-256. El archivo podría estar dañado o alterado."
            )
        case .extractionFailed:
            L10n.pick(
                zh: "解压更新包失败",
                en: "Failed to extract update archive",
                ja: "アップデートパッケージの展開に失敗しました",
                ko: "업데이트 압축 해제에 실패했습니다",
                es: "No se pudo extraer el paquete de actualización"
            )
        case .appBundleMissingInArchive:
            L10n.pick(
                zh: "更新包内未找到有效的 HoldV.app",
                en: "Valid HoldV.app not found inside update archive",
                ja: "アップデート内に有効な HoldV.app が見つかりませんでした",
                ko: "업데이트 패키지에서 유효한 HoldV.app을 찾지 못했습니다",
                es: "No se encontró una HoldV.app válida en el paquete"
            )
        case .invalidCodeSignature:
            L10n.pick(
                zh: "新版本 Apple 代码签名校验未通过，已拒绝安装",
                en: "Apple code signature verification failed. Installation rejected.",
                ja: "新しいバージョンの Apple コード署名の検証に失敗したため中止しました",
                ko: "새 버전의 Apple 코드 서명 검증에 실패하여 설치를 거부했습니다",
                es: "Falló la verificación de firma de código de Apple. Instalación rechazada."
            )
        case .bundleIdentifierMismatch:
            L10n.pick(
                zh: "新版本 Bundle ID 不匹配，已拒绝安装",
                en: "Bundle identifier mismatch. Installation rejected.",
                ja: "Bundle ID が一致しないためインストールを拒否しました",
                ko: "Bundle ID가 일치하지 않아 설치를 거부했습니다",
                es: "El identificador del paquete no coincide. Instalación rechazada."
            )
        case .currentBuildUnsigned:
            L10n.pick(
                zh: "当前为本地未签名开发版本，请手动下载官方签名版安装",
                en: "This is an unsigned local build. Please download the official signed release manually.",
                ja: "現在は未署名のローカル開発ビルドです。公式署名版を手動でダウンロードしてください。",
                ko: "서명되지 않은 로컬 개발 빌드입니다. 공식 서명 버전을 수동으로 다운로드해 설치하세요.",
                es: "Esta es una compilación local sin firmar. Descarga manualmente la versión oficial firmada."
            )
        case .teamIdentifierMismatch:
            L10n.pick(
                zh: "新版本开发者签名团队与当前应用不一致，已拒绝安装",
                en: "Developer Team ID does not match the current app. Installation rejected.",
                ja: "開発者署名チームが現在のアプリと一致しないためインストールを拒否しました",
                ko: "개발자 서명 팀 ID가 현재 앱과 일치하지 않아 설치를 거부했습니다",
                es: "El identificador del equipo desarrollador no coincide. Instalación rechazada."
            )
        case .versionDowngradeRejected:
            L10n.pick(
                zh: "新安装包版本号未高于当前版本，已阻止降级",
                en: "Package version is not newer than the current build. Downgrade blocked.",
                ja: "パッケージのバージョンが現在のバージョンより新しくないためブロックしました",
                ko: "패키지 버전이 현재 버전보다 높지 않아 다운그레이드를 차단했습니다",
                es: "La versión del paquete no es superior a la actual. Se bloqueó la degradación."
            )
        }
    }
}

// MARK: - Off-Main-Thread Cryptographic & Code-Signature Verifier

nonisolated private enum UpdateVerifier {
    @concurrent
    static func verifyAndExtract(
        zipURL: URL,
        stagingDir: URL,
        expectedSHA256: String?,
        currentAppURL: URL,
        currentVersion: SemanticVersion,
        expectedReleaseVersion: SemanticVersion
    ) async throws -> URL {
        // 1. Stream-hash ZIP with CryptoKit SHA-256 if manifest provided
        if let expectedSHA256 {
            let actualHash = try computeFileSHA256Hex(at: zipURL)
            guard actualHash == expectedSHA256.lowercased() else {
                throw UpdateServiceError.checksumMismatch
            }
        }

        // 2. Extract ZIP cleanly using macOS native ditto (preserves code-sign seals & symlinks)
        let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zipURL.path, extractDir.path]
        ditto.standardOutput = FileHandle.nullDevice
        ditto.standardError = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else {
            throw UpdateServiceError.extractionFailed
        }

        // 3. Locate extracted HoldV.app (reject symlinks)
        let candidateAppURL = extractDir.appendingPathComponent("HoldV.app", isDirectory: true)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: candidateAppURL.path),
              (attrs[.type] as? FileAttributeType) == .typeDirectory else {
            throw UpdateServiceError.appBundleMissingInArchive
        }

        // 4. Verify Info.plist Bundle ID and strictly newer version (anti-downgrade)
        guard let candidateBundle = Bundle(url: candidateAppURL),
              candidateBundle.bundleIdentifier == "com.holdv.app",
              let rawVersion = candidateBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let candidateVersion = SemanticVersion(parsing: rawVersion) else {
            throw UpdateServiceError.bundleIdentifierMismatch
        }
        guard candidateVersion > currentVersion, candidateVersion >= expectedReleaseVersion else {
            throw UpdateServiceError.versionDowngradeRejected
        }

        // 5. Strict Apple Security.framework signature + Developer ID Team ID verification
        let candidateSigning = try validateStaticCodeSignature(at: candidateAppURL)
        guard candidateSigning.identifier == "com.holdv.app" else {
            throw UpdateServiceError.bundleIdentifierMismatch
        }
        guard let candidateTeam = candidateSigning.teamIdentifier, !candidateTeam.isEmpty else {
            throw UpdateServiceError.invalidCodeSignature
        }

        let currentSigning = try? validateStaticCodeSignature(at: currentAppURL)
        guard let currentTeam = currentSigning?.teamIdentifier, !currentTeam.isEmpty else {
            throw UpdateServiceError.currentBuildUnsigned
        }
        guard candidateTeam == currentTeam else {
            throw UpdateServiceError.teamIdentifierMismatch
        }

        return candidateAppURL
    }

    private struct SigningIdentityInfo {
        let identifier: String?
        let teamIdentifier: String?
    }

    private static func validateStaticCodeSignature(at appURL: URL) throws -> SigningIdentityInfo {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else {
            throw UpdateServiceError.invalidCodeSignature
        }

        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        guard SecStaticCodeCheckValidityWithErrors(code, flags, nil, nil) == errSecSuccess else {
            throw UpdateServiceError.invalidCodeSignature
        }

        var infoCF: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any] else {
            throw UpdateServiceError.invalidCodeSignature
        }

        let identifier = info[kSecCodeInfoIdentifier as String] as? String
        let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
        return SigningIdentityInfo(identifier: identifier, teamIdentifier: teamID)
    }

    private static func computeFileSHA256Hex(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Redirect-Guarded URLSession Delegates

nonisolated private final class DownloadCancelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var delegate: GitHubDownloadDelegate?
    private var cancelled = false

    func setDelegate(_ delegate: GitHubDownloadDelegate) {
        let shouldCancel = lock.withLock { () -> Bool in
            self.delegate = delegate
            return cancelled
        }
        if shouldCancel {
            delegate.cancel()
        }
    }

    func cancel() {
        let target = lock.withLock { () -> GitHubDownloadDelegate? in
            cancelled = true
            return delegate
        }
        target?.cancel()
    }
}

nonisolated private final class GitHubRedirectGuardDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _rejectedRedirectURL: String?

    var rejectedRedirectURL: String? {
        lock.withLock { _rejectedRedirectURL }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if GitHubUpdateParser.isAllowedDownloadURL(request.url) {
            completionHandler(request)
        } else {
            lock.withLock {
                _rejectedRedirectURL = request.url?.absoluteString ?? ""
            }
            completionHandler(nil)
            task.cancel()
        }
    }
}

nonisolated private final class GitHubDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let maxBytes: Int64
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let onCompletion: @Sendable (Result<Int64, Error>) -> Void

    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var didComplete = false

    init(
        destinationURL: URL,
        maxBytes: Int64,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        onCompletion: @escaping @Sendable (Result<Int64, Error>) -> Void
    ) {
        self.destinationURL = destinationURL
        self.maxBytes = maxBytes
        self.onProgress = onProgress
        self.onCompletion = onCompletion
    }

    func attach(session: URLSession, task: URLSessionDownloadTask) {
        lock.withLock {
            self.session = session
            self.task = task
        }
    }

    func cancel() {
        let activeTask = lock.withLock { () -> URLSessionDownloadTask? in
            task
        }
        activeTask?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if GitHubUpdateParser.isAllowedDownloadURL(request.url) {
            completionHandler(request)
        } else {
            completionHandler(nil)
            finishOnce(.failure(GitHubUpdateParserError.untrustedDownloadURL(request.url?.absoluteString ?? "")))
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > maxBytes || (totalBytesExpectedToWrite > 0 && totalBytesExpectedToWrite > maxBytes) {
            finishOnce(.failure(UpdateServiceError.downloadSizeInvalid))
            downloadTask.cancel()
            return
        }
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        do {
            if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw UpdateServiceError.httpStatus(http.statusCode)
            }
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: location, to: destinationURL)
            let attrs = try FileManager.default.attributesOfItem(atPath: destinationURL.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            finishOnce(.success(size))
        } catch {
            finishOnce(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            if (error as NSError).code == NSURLErrorCancelled {
                finishOnce(.failure(CancellationError()))
            } else {
                finishOnce(.failure(error))
            }
        }
    }

    private func finishOnce(_ result: Result<Int64, Error>) {
        let sessionToInvalidate: URLSession? = lock.withLock {
            guard !didComplete else { return nil }
            didComplete = true
            let s = session
            session = nil
            task = nil
            return s
        }
        guard let sessionToInvalidate else { return }
        sessionToInvalidate.finishTasksAndInvalidate()
        onCompletion(result)
    }
}
