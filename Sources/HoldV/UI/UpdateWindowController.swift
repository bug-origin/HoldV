import AppKit
import HoldVCore
import SwiftUI

/// Minimalist native frosted-glass window for checking, downloading, verifying, and installing
/// GitHub Releases updates.
final class UpdateWindowController {
    private static let windowSize = NSSize(width: 444, height: 372)

    private let updateService: UpdateService
    private var window: NSWindow?

    init(updateService: UpdateService) {
        self.updateService = updateService
    }

    func show() {
        if let existing = window {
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
        window.title = "HoldV 软件更新"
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
                        title: "正在检查新版本…",
                        detail: "正在向 GitHub Releases 查询最新正式版本（当前 v\(updateService.currentVersionString)）",
                        showSpinner: true
                    ) {
                        Button("关闭", action: onClose)
                            .buttonStyle(.bordered)
                    }

                case .upToDate(let current):
                    statusStage(
                        symbol: "checkmark.seal.fill",
                        tint: .green,
                        title: "HoldV 已是最新版本",
                        detail: "当前运行版本为 v\(current)，无需更新。",
                        showSpinner: false
                    ) {
                        Button("前往 GitHub") {
                            NSWorkspace.shared.open(UpdateService.releasesPageURL)
                        }
                        .buttonStyle(.bordered)

                        Button("好", action: onClose)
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
                        title: "正在校验 v\(release.version.normalizedString)…",
                        detail: "正在核对 SHA-256 哈希与 Apple 开发者代码签名，确保安装包安全完整。",
                        showSpinner: true
                    ) {
                        EmptyView()
                    }

                case .installing(let release):
                    statusStage(
                        symbol: nil,
                        tint: .green,
                        title: "正在安装 v\(release.version.normalizedString) 并重启…",
                        detail: "验签通过，正在安全替换应用包。辅助功能权限将自动保留。",
                        showSpinner: true
                    ) {
                        EmptyView()
                    }

                case .manualInstallNeeded(let release, let stagedAppURL, let reason):
                    statusStage(
                        symbol: "folder.badge.gearshape",
                        tint: .orange,
                        title: "v\(release.version.normalizedString) 已验签就绪",
                        detail: reason,
                        showSpinner: false
                    ) {
                        Button("前往 GitHub") {
                            NSWorkspace.shared.open(release.htmlURL)
                        }
                        .buttonStyle(.bordered)

                        Button("在访达中显示新版") {
                            NSWorkspace.shared.activateFileViewerSelecting([stagedAppURL])
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                    }

                case .failed(let message, let releaseURL):
                    statusStage(
                        symbol: "exclamationmark.triangle.fill",
                        tint: .orange,
                        title: "更新未能完成",
                        detail: message,
                        showSpinner: false
                    ) {
                        Button("前往 GitHub 下载") {
                            NSWorkspace.shared.open(releaseURL ?? UpdateService.releasesPageURL)
                        }
                        .buttonStyle(.bordered)

                        Button("重试") {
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
        .frame(width: 444, height: 372)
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
                    Text("发现新版本 v\(release.version.normalizedString)")
                        .font(.system(size: 16.5, weight: .bold))
                    let sizeText = release.zipAssetSize > 0
                        ? " · \(ByteCountFormatter.string(fromByteCount: release.zipAssetSize, countStyle: .file))"
                        : ""
                    Text("当前 v\(updateService.currentVersionString) → v\(release.version.normalizedString)\(sizeText)")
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
                .help("在浏览器中查看 GitHub Release 页面")
            }
            .padding(.horizontal, 24)

            Spacer().frame(height: 16)

            // Release notes frosted card
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text("更新内容")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)

                    let notes = release.releaseNotes.isEmpty ? "包含性能优化与细节修复。" : release.releaseNotes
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
                Button("跳过此版本") {
                    updateService.skipRelease(release)
                    onClose()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

                Spacer()

                Button("稍后", action: onClose)
                    .buttonStyle(.bordered)

                Button {
                    updateService.downloadAndInstall(release)
                } label: {
                    Text("立即更新并重启")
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

            Text("正在下载 HoldV v\(release.version.normalizedString)…")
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
                Text("\(recStr) / \(totStr)（\(pct)%）")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack {
                Spacer()
                Button("取消下载") {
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
