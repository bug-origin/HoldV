import AppKit
import HoldVCore
import SwiftUI
import UniformTypeIdentifiers

enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case history
    case privacy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "通用"
        case .history: "历史与存储"
        case .privacy: "隐私与权限"
        }
    }

    var subtitle: String {
        switch self {
        case .general: "定制 ⌘V 接替手感、呼出位置与系统交互"
        case .history: "本地 SQLite WAL 持久化，置顶收藏永久保护"
        case .privacy: "100% 本地离线运行，敏感密码自动屏蔽"
        }
    }

    var symbol: String {
        switch self {
        case .general: "command"
        case .history: "internaldrive.fill"
        case .privacy: "lock.shield.fill"
        }
    }

    var badgeTint: Color {
        switch self {
        case .general: .blue
        case .history: .purple
        case .privacy: .green
        }
    }
}

final class SettingsWindowController {
    private let appState: AppState
    private var window: NSWindow?

    init(appState: AppState) {
        self.appState = appState
    }

    func show() {
        appState.refreshAccessibilityStatus()
        appState.reloadFromStore()

        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let settingsView = SettingsRootView(appState: appState)
        let hosting = NSHostingController(rootView: settingsView)
        let window = NSWindow(contentViewController: hosting)
        window.title = "HoldV 偏好设置"
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = .windowBackgroundColor
        window.setContentSize(NSSize(width: 688, height: 508))
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }
}

// MARK: - Sidebar + Content Stage

struct SettingsRootView: View {
    @Bindable var appState: AppState
    @State private var selectedSection: SettingsSection = .general
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 196)
                .background(SidebarVibrancyBackground())

            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07))
                .frame(width: 1)

            contentStage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    colorScheme == .dark
                        ? Color(nsColor: .windowBackgroundColor)
                        : Color(nsColor: .underPageBackgroundColor).opacity(0.65)
                )
        }
        .frame(width: 688, height: 508)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Brand lockup (clears native traffic light buttons cleanly)
            HStack(spacing: 10) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 34, height: 34)
                        .shadow(color: Color.black.opacity(0.16), radius: 4, y: 1.5)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("HoldV")
                        .font(.system(size: 15, weight: .bold))
                    Text("v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0") · 本地离线")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 38)
            .padding(.bottom, 18)

            VStack(spacing: 3) {
                ForEach(SettingsSection.allCases) { section in
                    let isSelected = selectedSection == section
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            selectedSection = section
                        }
                    } label: {
                        HStack(spacing: 9) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(section.badgeTint.opacity(isSelected ? 0.95 : 0.16))
                                    .frame(width: 24, height: 24)
                                Image(systemName: section.symbol)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(isSelected ? Color.white : section.badgeTint)
                            }

                            Text(section.title)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.8))

                            Spacer()

                            if section == .privacy && !appState.isAccessibilityTrusted {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 7, height: 7)
                            } else if section == .general && appState.updateService.availableRelease != nil {
                                Circle()
                                    .fill(Color.accentColor)
                                    .frame(width: 7, height: 7)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(
                                    isSelected
                                        ? (colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.065))
                                        : Color.clear
                                )
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            VStack(alignment: .leading, spacing: 10) {
                Button {
                    appState.openQuickGuide()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "book.pages")
                            .font(.system(size: 11))
                        Text("查看新手使用引导")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                // Calm trust assurance footer
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.green.opacity(0.85))
                    Text("剪贴板仅存本机 · 零上传")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }

    // MARK: - Right Content Stage

    private var contentStage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(selectedSection.title)
                        .font(.system(size: 20, weight: .bold))
                    Text(selectedSection.subtitle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 20)

                ZStack {
                    switch selectedSection {
                    case .general:
                        GeneralSettingsPage(appState: appState)
                            .transition(.opacity)
                    case .history:
                        HistorySettingsPage(appState: appState)
                            .transition(.opacity)
                    case .privacy:
                        PrivacySettingsPage(appState: appState)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.14), value: selectedSection)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 26)
        }
    }
}

// MARK: - Page 1: General & Hotkeys

private struct GeneralSettingsPage: View {
    @Bindable var appState: AppState
    @State private var launchAtLogin: Bool = false

    private let longPressOptions: [(String, Int)] = [
        ("快 · 0.18s", 180),
        ("标准 · 0.22s", 220),
        ("稳 · 0.28s", 280)
    ]

    var body: some View {
        VStack(spacing: 14) {
            // Card 1: Command+V Takeover
            SettingsCard(title: "接替系统 ⌘V") {
                VStack(spacing: 0) {
                    commandVModeOption(
                        mode: .longPress,
                        title: "长按 ⌘V 弹出历史小窗",
                        detail: "短按 ⌘V 照常秒贴最新一条，长按约 0.22 秒在光标处浮出历史",
                        recommended: true
                    )
                    cardDivider
                    commandVModeOption(
                        mode: .alwaysOpen,
                        title: "每次按 ⌘V 直接弹出小窗",
                        detail: "每次粘贴前都能确认内容或连按 V 切换，松手即贴"
                    )
                    cardDivider
                    commandVModeOption(
                        mode: .disabled,
                        title: "关闭接替（仅点击菜单栏图标打开）",
                        detail: "完全保留系统原生 ⌘V 行为，仅通过点击顶部菜单栏图标打开"
                    )

                    if appState.preferences.commandVMode == .longPress {
                        cardDivider
                        HStack {
                            Text("长按触发灵敏度")
                                .font(.system(size: 12.5))
                            Spacer()
                            HStack(spacing: 4) {
                                ForEach(longPressOptions, id: \.1) { label, ms in
                                    let active = appState.preferences.commandVLongPressMs == ms
                                    Button(label) {
                                        appState.updatePreferences { $0.commandVLongPressMs = ms }
                                    }
                                    .font(.system(size: 11.5, weight: active ? .semibold : .regular).monospacedDigit())
                                    .foregroundStyle(active ? Color.white : Color.secondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(
                                        active ? Color.accentColor : Color.primary.opacity(0.06),
                                        in: Capsule()
                                    )
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }

                    if appState.preferences.commandVMode != .disabled {
                        cardDivider
                        HStack(spacing: 8) {
                            Image(systemName: appState.isCommandVInterceptorActive ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(appState.isCommandVInterceptorActive ? .green : .orange)

                            Text(
                                appState.isCommandVInterceptorActive
                                    ? "⌘V 接替已生效（密码框安全输入下自动退回原生 ⌘V）"
                                    : "需开启「辅助功能」权限后生效"
                            )
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)

                            Spacer()

                            if !appState.isCommandVInterceptorActive {
                                Button("前往开启 →") {
                                    appState.beginAccessibilityOnboarding()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }
            }

            // Card 2: Panel & Feel
            SettingsCard(title: "呼出与交互手感") {
                VStack(spacing: 0) {
                    HStack {
                        Text("小窗弹出位置")
                            .font(.system(size: 13))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { appState.preferences.panelPosition },
                            set: { mode in appState.updatePreferences { $0.panelPosition = mode } }
                        )) {
                            ForEach(PanelPositionMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 220)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    cardDivider
                    settingsToggleRow(
                        title: "选中条目后自动执行 ⌘V 上屏",
                        isOn: Binding(
                            get: { appState.preferences.autoPasteOnSelect },
                            set: { val in appState.updatePreferences { $0.autoPasteOnSelect = val } }
                        )
                    )
                    cardDivider
                    settingsToggleRow(
                        title: "使用历史条目后自动移至最前",
                        isOn: Binding(
                            get: { appState.preferences.moveUsedItemToTop },
                            set: { val in appState.updatePreferences { $0.moveUsedItemToTop = val } }
                        )
                    )
                    cardDivider
                    settingsToggleRow(
                        title: "触控板轻触觉反馈 (Haptics)",
                        isOn: Binding(
                            get: { appState.preferences.playHapticFeedback },
                            set: { val in appState.updatePreferences { $0.playHapticFeedback = val } }
                        )
                    )
                    cardDivider
                    settingsToggleRow(
                        title: "复制新内容时菜单栏轻闪烁确认",
                        isOn: Binding(
                            get: { appState.preferences.showMenuBarCapturePulse },
                            set: { val in appState.updatePreferences { $0.showMenuBarCapturePulse = val } }
                        )
                    )
                    cardDivider
                    settingsToggleRow(
                        title: "开机自动启动 HoldV",
                        isOn: $launchAtLogin
                    )
                    .onChange(of: launchAtLogin) { _, newValue in
                        let ok = appState.preferencesStore.setLaunchAtLogin(newValue)
                        if !ok {
                            launchAtLogin = appState.preferencesStore.isLaunchAtLoginEnabled
                        }
                    }
                }
            }

            // Card 3: GitHub Releases Updates
            SettingsCard(title: "软件更新") {
                VStack(spacing: 0) {
                    settingsToggleRow(
                        title: "自动检查 GitHub 新版本（每 24 小时）",
                        isOn: Binding(
                            get: { appState.preferences.autoCheckForUpdates },
                            set: { val in appState.updatePreferences { $0.autoCheckForUpdates = val } }
                        )
                    )
                    cardDivider
                    HStack(spacing: 10) {
                        if let release = appState.updateService.availableRelease {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 7, height: 7)
                            Text("发现新版本 v\(release.version.normalizedString)（当前 v\(appState.updateService.currentVersionString)）")
                                .font(.system(size: 12))
                                .foregroundStyle(.primary)
                        } else {
                            Text("当前版本 v\(appState.updateService.currentVersionString) · 通过 GitHub Releases 校验签名更新")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(appState.updateService.availableRelease != nil ? "查看更新…" : "检查更新") {
                            appState.openUpdateChecker()
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
        }
        .onAppear {
            launchAtLogin = appState.preferencesStore.isLaunchAtLoginEnabled
        }
    }

    private func commandVModeOption(
        mode: CommandVMode,
        title: String,
        detail: String,
        recommended: Bool = false
    ) -> some View {
        let selected = appState.preferences.commandVMode == mode
        return Button {
            appState.updatePreferences { $0.commandVMode = mode }
        } label: {
            HStack(spacing: 11) {
                ZStack {
                    Circle()
                        .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: 1.5)
                        .frame(width: 16, height: 16)
                    if selected {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 8, height: 8)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.system(size: 13, weight: selected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                        if recommended {
                            Text("推荐")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                    }
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Page 2: History & Storage

private struct HistorySettingsPage: View {
    @Bindable var appState: AppState
    @State private var confirmClear = false

    private let maxCountOptions: [(String, Int)] = [
        ("200 条", 200),
        ("500 条", 500),
        ("1,000 条（推荐）", 1000),
        ("5,000 条", 5000),
        ("无限制", 0)
    ]

    private let retentionOptions: [(String, Int)] = [
        ("永不自动过期", 0),
        ("保留最近 7 天", 7),
        ("保留最近 30 天", 30),
        ("保留最近 90 天", 90)
    ]

    var body: some View {
        VStack(spacing: 14) {
            // 3 Metric Stat Cards
            HStack(spacing: 10) {
                statTile(
                    title: "总记录条数",
                    value: "\(appState.storageStats.totalCount)",
                    unit: "条",
                    tint: .blue
                )
                statTile(
                    title: "置顶收藏",
                    value: "\(appState.storageStats.pinnedCount)",
                    unit: "条",
                    tint: .orange
                )
                statTile(
                    title: "磁盘占用",
                    value: ByteCountFormatter.string(fromByteCount: appState.storageStats.totalDiskBytes, countStyle: .file),
                    unit: "",
                    tint: .purple
                )
            }

            SettingsCard(title: "保留策略") {
                VStack(spacing: 0) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("最大历史条数")
                                .font(.system(size: 13))
                            Text("置顶收藏永久保留，不计入上限")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: Binding(
                            get: { appState.preferences.maxHistoryCount },
                            set: { val in appState.updatePreferences { $0.maxHistoryCount = val } }
                        )) {
                            ForEach(maxCountOptions, id: \.1) { title, value in
                                Text(title).tag(value)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 150)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    cardDivider

                    HStack {
                        Text("自动清理过期未置顶记录")
                            .font(.system(size: 13))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { appState.preferences.retentionDays },
                            set: { val in appState.updatePreferences { $0.retentionDays = val } }
                        )) {
                            ForEach(retentionOptions, id: \.1) { title, value in
                                Text(title).tag(value)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 150)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }

            SettingsCard(title: "离线内容搜索（图片 / 视频 / 文档）") {
                VStack(alignment: .leading, spacing: 0) {
                    settingsToggleRow(
                        title: "自动识别图片文字、物体场景与视频关键帧",
                        isOn: Binding(
                            get: { appState.preferences.enableMediaContentIndexing },
                            set: { val in appState.updatePreferences { $0.enableMediaContentIndexing = val } }
                        )
                    )
                    Text("基于 Apple Vision 原生 Neural Engine 后台离线运行，支持中英文 OCR、二维码、常见物体场景及 Word/Excel/PPT/PDF 正文直搜，绝不联网。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)

                    cardDivider

                    HStack(spacing: 10) {
                        if let indexer = appState.contentIndexer, indexer.isIndexing {
                            ProgressView()
                                .controlSize(.small)
                            Text("后台静默索引中（剩余 \(indexer.pendingCount + 1) 项）…")
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            Text("已为 \(appState.indexedMediaCount) 条图片 / 视频 / 文档建立本地内容索引")
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button("重新索引") {
                            appState.reindexAllMediaContent()
                        }
                        .controlSize(.small)
                        .disabled(!appState.preferences.enableMediaContentIndexing)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }

            SettingsCard(title: "本地数据管理") {
                HStack(spacing: 10) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([appState.repository.baseDirectoryURL])
                    } label: {
                        Label("在访达中打开数据目录", systemImage: "folder")
                            .font(.system(size: 12.5))
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button(role: .destructive) {
                        confirmClear = true
                    } label: {
                        Label("清空未置顶历史", systemImage: "trash")
                            .font(.system(size: 12.5))
                    }
                    .buttonStyle(.bordered)
                    .disabled(appState.allItems.allSatisfy(\.isPinned))
                }
                .padding(14)
            }
        }
        .confirmationDialog("确定清空未置顶的剪贴板历史？", isPresented: $confirmClear) {
            Button("清空未置顶历史", role: .destructive) {
                appState.clearUnpinnedHistory()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("你置顶收藏的 \(appState.pinnedCount) 条常用内容将被完好保留。")
        }
    }

    private func statTile(title: String, value: String, unit: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 20, weight: .bold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tint.opacity(0.08))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(tint.opacity(0.16), lineWidth: 0.5)
                }
        )
    }
}

// MARK: - Page 3: Privacy & Permissions

private struct PrivacySettingsPage: View {
    @Bindable var appState: AppState

    var body: some View {
        VStack(spacing: 14) {
            // Hero Accessibility Permission Card
            SettingsCard(title: "辅助功能权限") {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill((appState.isAccessibilityTrusted ? Color.green : Color.orange).opacity(0.15))
                            .frame(width: 42, height: 42)
                        Image(systemName: appState.isAccessibilityTrusted ? "checkmark.shield.fill" : "hand.raised.fill")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(appState.isAccessibilityTrusted ? .green : .orange)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(appState.isAccessibilityTrusted ? "已授权 · 辅助功能运行正常" : "需要开启辅助功能权限")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(
                            appState.isAccessibilityTrusted
                                ? "HoldV 已启用长按 ⌘V 接替、光标定位与自动粘贴功能。"
                                : "HoldV 依赖辅助功能才能正常运行，点击右侧前往开启权限。"
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 6) {
                        if !appState.isAccessibilityTrusted {
                            Button("前往开启") {
                                appState.beginAccessibilityOnboarding()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        Button("刷新状态") {
                            appState.refreshAccessibilityStatus()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(14)
            }

            // Sensitive Content Shield
            SettingsCard(title: "敏感内容自动屏蔽") {
                VStack(alignment: .leading, spacing: 6) {
                    settingsToggleRow(
                        title: "自动跳过密码与临时标记内容",
                        isOn: Binding(
                            get: { appState.preferences.ignoreConcealedPasteboard },
                            set: { val in appState.updatePreferences { $0.ignoreConcealedPasteboard = val } }
                        )
                    )
                    Text("自动识别并跳过包含 org.nspasteboard.ConcealedType、TransientType 等行业隐私标准的剪贴板数据。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)

                    cardDivider

                    settingsToggleRow(
                        title: "敏感凭证自动打码显示（API Key / Token / 验证码）",
                        isOn: Binding(
                            get: { appState.preferences.maskSensitiveTokens },
                            set: { val in appState.updatePreferences { $0.maskSensitiveTokens = val } }
                        )
                    )
                    Text("在历史列表与侧边预览中默认遮罩显示密钥和验证码，点击粘贴时仍自动还原为完整原文。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                }
            }

            // Ignored Applications
            SettingsCard(title: "忽略以下应用的复制内容") {
                VStack(spacing: 0) {
                    ForEach(Array(appState.preferences.ignoredApps.enumerated()), id: \.element.id) { idx, app in
                        if idx > 0 { cardDivider }
                        HStack(spacing: 10) {
                            if let icon = AssetCache.shared.appIcon(forBundleID: app.bundleID) {
                                Image(nsImage: icon)
                                    .resizable()
                                    .frame(width: 22, height: 22)
                            } else {
                                Image(systemName: "app.dashed")
                                    .frame(width: 22, height: 22)
                                    .foregroundStyle(.secondary)
                            }

                            VStack(alignment: .leading, spacing: 1) {
                                Text(app.displayName)
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(app.bundleID)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button {
                                appState.updatePreferences { prefs in
                                    prefs.ignoredApps.removeAll { $0.bundleID == app.bundleID }
                                }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.secondary.opacity(0.65))
                            }
                            .buttonStyle(.plain)
                            .help("移除此应用")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }

                    cardDivider

                    HStack {
                        Button {
                            pickIgnoredApplication()
                        } label: {
                            Label("添加忽略应用…", systemImage: "plus")
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
        }
        .onAppear {
            appState.refreshAccessibilityStatus()
        }
    }

    private func pickIgnoredApplication() {
        let panel = NSOpenPanel()
        panel.title = "选择要忽略的应用程序"
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        if panel.runModal() == .OK, let url = panel.url,
           let bundle = Bundle(url: url),
           let bundleID = bundle.bundleIdentifier {
            let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent

            appState.updatePreferences { prefs in
                if !prefs.ignoredApps.contains(where: { $0.bundleID.lowercased() == bundleID.lowercased() }) {
                    prefs.ignoredApps.append(IgnoredApp(bundleID: bundleID, displayName: name))
                }
            }
        }
    }
}

// MARK: - Shared Card Chrome & Helpers

private struct SettingsCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.82))
                        .overlay {
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(
                                    colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.055),
                                    lineWidth: 0.75
                                )
                        }
                }
        }
    }
}

private var cardDivider: some View {
    Rectangle()
        .fill(Color.primary.opacity(0.07))
        .frame(height: 0.5)
        .padding(.horizontal, 14)
}

private func settingsToggleRow(title: String, isOn: Binding<Bool>) -> some View {
    HStack {
        Text(title)
            .font(.system(size: 13))
        Spacer()
        Toggle("", isOn: isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
}

private struct SidebarVibrancyBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
