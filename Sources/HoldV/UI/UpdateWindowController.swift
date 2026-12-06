import AppKit
import HoldVCore
import SwiftUI

/// Minimalist native frosted-glass window for checking, downloading, verifying, and installing
/// GitHub Releases updates.
final class UpdateWindowController {
    private static let windowSize = NSSize(width: 462, height: 386)

    private let updateService: UpdateService
    private var window: NSWindow?

    init(updateService: UpdateService) {
        self.updateService = updateService
    }

    func refreshWindowTitle() {
        window?.title = Self.localizedWindowTitle
    }

    private static var localizedWindowTitle: String {
        L10n.pick(zh: "HoldV 软件更新", en: "HoldV Software Update", ja: "HoldV アップデート", ko: "HoldV 소프트웨어 업데이트", es: "Actualización de HoldV")
    }

    func show() {
        if let existing = window {
            existing.title = Self.localizedWindowTitle
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = UpdateWindowRootView(
            updateService: updateService,
            onClose: { [weak self] in
                self?.window?.orderOut(nil)
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hosting)
        window.title = Self.localizedWindowTitle
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = .windowBackgroundColor
        window.setContentSize(Self.windowSize)
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }
}

private struct UpdateWindowRootView: View {
    @Bindable var updateService: UpdateService
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let _ = updateService.languageRevision
        ZStack {
            UpdateWindowVibrancyBackdrop()
                .ignoresSafeArea()

            RadialGradient(
                colors: colorScheme == .dark
                    ? [Color.accentColor.opacity(0.08), Color.clear]
                    : [Color.accentColor.opacity(0.05), Color.clear],
                center: .top,
                startRadius: 10,
                endRadius: 240
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            Group {
                switch updateService.state {
                case .idle, .checking:
                    statusStage(
                        symbol: nil,
                        tint: .accentColor,
                        title: L10n.pick(zh: "正在检查新版本…", en: "Checking for Updates…", ja: "アップデートを確認中…", ko: "업데이트 확인 중…", es: "Buscando actualizaciones…"),
                        detail: L10n.pick(
                            zh: "正在向 GitHub Releases 查询最新正式版本（当前 v\(updateService.currentVersionString)）",
                            en: "Checking GitHub Releases for the latest version (current v\(updateService.currentVersionString))",
                            ja: "GitHub Releases で最新バージョンを確認しています（現在 v\(updateService.currentVersionString)）",
                            ko: "GitHub 릴리스에서 최신 버전을 확인하고 있습니다 (현재 v\(updateService.currentVersionString))",
                            es: "Consultando la versión más reciente en GitHub Releases (actual v\(updateService.currentVersionString))"
                        ),
                        showSpinner: true
                    ) {
                        Button(L10n.pick(zh: "关闭", en: "Close", ja: "閉じる", ko: "닫기", es: "Cerrar"), action: onClose)
                            .buttonStyle(.bordered)
                    }

                case .upToDate(let current):
                    statusStage(
                        symbol: "checkmark.seal.fill",
                        tint: .green,
                        title: L10n.pick(zh: "HoldV 已是最新版本", en: "HoldV Is Up to Date", ja: "HoldV は最新バージョンです", ko: "HoldV가 최신 버전입니다", es: "HoldV está actualizado"),
                        detail: L10n.pick(
                            zh: "当前运行版本为 v\(current)，无需更新。",
                            en: "You're running v\(current), the latest release.",
                            ja: "現在のバージョン v\(current) は最新です。",
                            ko: "현재 최신 버전 v\(current)을(를) 사용 중입니다.",
                            es: "Estás usando v\(current), la versión más reciente."
                        ),
                        showSpinner: false
                    ) {
                        Button(L10n.pick(zh: "前往 GitHub", en: "Open GitHub", ja: "GitHub を開く", ko: "GitHub 열기", es: "Abrir GitHub")) {
                            NSWorkspace.shared.open(UpdateService.releasesPageURL)
                        }
                        .buttonStyle(.bordered)

                        Button(L10n.pick(zh: "好", en: "OK", ja: "OK", ko: "확인", es: "Aceptar"), action: onClose)
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                    }

                case .available(let release):
                    availableReleaseStage(release)

                case .downloading(let release, let progress, let received, let total):
                    downloadingStage(
                        release: release,
                        progress: progress,
                        received: received,
                        total: total
                    )

                case .verifying(let release):
                    statusStage(
                        symbol: nil,
                        tint: .accentColor,
                        title: L10n.pick(
                            zh: "正在校验 v\(release.version.normalizedString)…",
                            en: "Verifying v\(release.version.normalizedString)…",
                            ja: "v\(release.version.normalizedString) を検証中…",
                            ko: "v\(release.version.normalizedString) 검증 중…",
                            es: "Verificando v\(release.version.normalizedString)…"
                        ),
                        detail: L10n.pick(
                            zh: "正在核对 SHA-256 哈希与 Apple 开发者代码签名，确保安装包安全完整。",
                            en: "Checking SHA-256 checksum and Apple Developer code signature.",
                            ja: "SHA-256 チェックサムと Apple 開発者コード署名を検証しています。",
                            ko: "SHA-256 체크섬과 Apple 개발자 코드 서명을 확인하고 있습니다.",
                            es: "Comprobando suma SHA-256 y firma de código de desarrollador de Apple."
                        ),
                        showSpinner: true
                    ) {
                        EmptyView()
                    }

                case .installing(let release):
                    statusStage(
                        symbol: nil,
                        tint: .green,
                        title: L10n.pick(
                            zh: "正在安装 v\(release.version.normalizedString) 并重启…",
                            en: "Installing v\(release.version.normalizedString) & Relaunching…",
                            ja: "v\(release.version.normalizedString) をインストールして再起動中…",
                            ko: "v\(release.version.normalizedString) 설치 및 재시작 중…",
                            es: "Instalando v\(release.version.normalizedString) y reiniciando…"
                        ),
                        detail: L10n.pick(
                            zh: "验签通过，正在安全替换应用包。辅助功能权限将自动保留。",
                            en: "Signature verified. Replacing app bundle safely — your Accessibility permission stays intact.",
                            ja: "署名を検証しました。安全にアプリを置き換えています（アクセシビリティ権限は維持されます）。",
                            ko: "서명이 검증되었습니다. 앱을 안전하게 교체하는 중이며 손쉬운 사용 권한은 유지됩니다.",
                            es: "Firma verificada. Reemplazando la app de forma segura; tu permiso de Accesibilidad se conservará."
                        ),
                        showSpinner: true
                    ) {
                        EmptyView()
                    }

                case .manualInstallNeeded(let release, let stagedAppURL, let reason):
                    statusStage(
                        symbol: "folder.badge.gearshape",
                        tint: .orange,
                        title: L10n.pick(
                            zh: "v\(release.version.normalizedString) 已验签就绪",
                            en: "v\(release.version.normalizedString) Verified & Ready",
                            ja: "v\(release.version.normalizedString) の検証が完了しました",
                            ko: "v\(release.version.normalizedString) 검증 완료",
                            es: "v\(release.version.normalizedString) verificada y lista"
                        ),
                        detail: reason,
                        showSpinner: false
                    ) {
                        Button(L10n.pick(zh: "前往 GitHub", en: "Open GitHub", ja: "GitHub を開く", ko: "GitHub 열기", es: "Abrir GitHub")) {
                            NSWorkspace.shared.open(release.htmlURL)
                        }
                        .buttonStyle(.bordered)

                        Button(L10n.pick(zh: "在访达中显示新版", en: "Reveal in Finder", ja: "Finder で表示", ko: "Finder에서 보기", es: "Mostrar en Finder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([stagedAppURL])
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                    }

                case .failed(let message, let releaseURL):
                    statusStage(
                        symbol: "exclamationmark.triangle.fill",
                        tint: .orange,
                        title: L10n.pick(zh: "更新未能完成", en: "Update Failed", ja: "アップデートに失敗しました", ko: "업데이트 실패", es: "No se pudo actualizar"),
                        detail: message,
                        showSpinner: false
                    ) {
                        Button(L10n.pick(zh: "前往 GitHub 下载", en: "Download on GitHub", ja: "GitHub からダウンロード", ko: "GitHub에서 다운로드", es: "Descargar en GitHub")) {
                            NSWorkspace.shared.open(releaseURL ?? UpdateService.releasesPageURL)
                        }
                        .buttonStyle(.bordered)

                        Button(L10n.pick(zh: "重试", en: "Retry", ja: "再試行", ko: "다시 시도", es: "Reintentar")) {
                            if let release = updateService.availableRelease {
                                updateService.downloadAndInstall(release)
                            } else {
                                updateService.checkNow()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .animation(.easeOut(duration: 0.16), value: updateService.state)
        }
        .frame(width: 462, height: 386)
    }

    // MARK: - Available Release Detail Stage

    private func availableReleaseStage(_ release: GitHubReleaseInfo) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer().frame(height: 28)

            HStack(spacing: 12) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 46, height: 46)
                        .shadow(color: Color.black.opacity(0.15), radius: 6, y: 2)
                }

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(L10n.pick(
                        zh: "发现新版本 v\(release.version.normalizedString)",
                        en: "HoldV v\(release.version.normalizedString) Available",
                        ja: "新バージョン v\(release.version.normalizedString)",
                        ko: "새 버전 v\(release.version.normalizedString) 출시",
                        es: "HoldV v\(release.version.normalizedString) disponible"
                    ))
                        .font(.system(size: 16.5, weight: .bold))
                    let sizeText = release.zipAssetSize > 0
                        ? " · \(ByteCountFormatter.string(fromByteCount: release.zipAssetSize, countStyle: .file))"
                        : ""
                    Text(L10n.pick(
                        zh: "当前 v\(updateService.currentVersionString) → v\(release.version.normalizedString)\(sizeText)",
                        en: "v\(updateService.currentVersionString) → v\(release.version.normalizedString)\(sizeText)",
                        ja: "現在 v\(updateService.currentVersionString) → v\(release.version.normalizedString)\(sizeText)",
                        ko: "현재 v\(updateService.currentVersionString) → v\(release.version.normalizedString)\(sizeText)",
                        es: "Actual v\(updateService.currentVersionString) → v\(release.version.normalizedString)\(sizeText)"
                    ))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    NSWorkspace.shared.open(release.htmlURL)
                } label: {
                    HStack(spacing: 3) {
                        Text("GitHub")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L10n.pick(zh: "在浏览器中查看 GitHub Release 页面", en: "View Release on GitHub", ja: "ブラウザで GitHub Release ページを開く", ko: "브라우저에서 GitHub 릴리스 페이지 보기", es: "Ver versión en GitHub"))
            }
            .padding(.horizontal, 24)

            Spacer().frame(height: 16)

            // Release notes frosted card
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.pick(zh: "更新内容", en: "Release Notes", ja: "更新内容", ko: "업데이트 내용", es: "Novedades"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)

                    let notes = release.releaseNotes.isEmpty
                        ? L10n.pick(
                            zh: "包含性能优化与细节修复。",
                            en: "Includes performance improvements and bug fixes.",
                            ja: "パフォーマンス改善と不具合修正を含みます。",
                            ko: "성능 개선 및 버그 수정이 포함되어 있습니다.",
                            es: "Incluye mejoras de rendimiento y correcciones."
                        )
                        : release.releaseNotes
                    if let attributed = try? AttributedString(
                        markdown: notes,
                        options: AttributedString.MarkdownParsingOptions(
                            interpretedSyntax: .inlineOnlyPreservingWhitespace
                        )
                    ) {
                        Text(attributed)
                            .font(.system(size: 12))
                            .foregroundStyle(.primary.opacity(0.9))
                            .lineSpacing(3.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(notes)
                            .font(.system(size: 12))
                            .foregroundStyle(.primary.opacity(0.9))
                            .lineSpacing(3.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.72))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.07),
                                lineWidth: 0.6
                            )
                    }
            )
            .padding(.horizontal, 24)

            Spacer().frame(height: 16)

            HStack(spacing: 10) {
                Button(L10n.pick(zh: "跳过此版本", en: "Skip Version", ja: "このバージョンをスキップ", ko: "이 버전 건너뛰기", es: "Omitir versión")) {
                    updateService.skipRelease(release)
                    onClose()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

                Spacer()

                Button(L10n.pick(zh: "稍后", en: "Later", ja: "後で", ko: "나중에", es: "Más tarde"), action: onClose)
                    .buttonStyle(.bordered)

                Button {
                    updateService.downloadAndInstall(release)
                } label: {
                    Text(L10n.pick(zh: "立即更新并重启", en: "Update & Relaunch", ja: "今すぐ更新して再起動", ko: "지금 업데이트 및 재시작", es: "Actualizar y reiniciar"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
        }
    }

    // MARK: - Downloading Stage

    private func downloadingStage(
        release: GitHubReleaseInfo,
        progress: Double,
        received: Int64,
        total: Int64
    ) -> some View {
        VStack(spacing: 16) {
            Spacer()

            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 52, height: 52)
                    .shadow(color: Color.black.opacity(0.14), radius: 6, y: 2)
            }

            Text(L10n.pick(
                zh: "正在下载 HoldV v\(release.version.normalizedString)…",
                en: "Downloading HoldV v\(release.version.normalizedString)…",
                ja: "HoldV v\(release.version.normalizedString) をダウンロード中…",
                ko: "HoldV v\(release.version.normalizedString) 다운로드 중…",
                es: "Descargando HoldV v\(release.version.normalizedString)…"
            ))
                .font(.system(size: 15.5, weight: .semibold))

            VStack(spacing: 7) {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .frame(width: 280)

                let recStr = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
                let totStr = total > 0
                    ? ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                    : "…"
                let pct = Int((progress * 100).rounded())
                Text("\(recStr) / \(totStr) (\(pct)%)")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack {
                Spacer()
                Button(L10n.pick(zh: "取消下载", en: "Cancel Download", ja: "ダウンロードを中止", ko: "다운로드 취소", es: "Cancelar descarga")) {
                    updateService.cancelActiveDownload()
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
        }
    }

    // MARK: - Centered Calm Status Stage

    private func statusStage<Actions: View>(
        symbol: String?,
        tint: Color,
        title: String,
        detail: String,
        showSpinner: Bool,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(spacing: 14) {
            Spacer()

            if showSpinner {
                ProgressView()
                    .controlSize(.large)
            } else if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 38, weight: .medium))
                    .foregroundStyle(tint)
            }

            Text(title)
                .font(.system(size: 16, weight: .bold))

            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.horizontal, 36)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()

            HStack(spacing: 10) {
                Spacer()
                actions()
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
        }
    }
}

private struct UpdateWindowVibrancyBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
