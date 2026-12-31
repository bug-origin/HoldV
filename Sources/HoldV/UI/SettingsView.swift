import AppKit
import HoldVCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case smartFeatures
    case history
    case privacy

    var id: String { rawValue }

    static var standardSections: [SettingsSection] {
        [.general, .smartFeatures, .history, .privacy]
    }

    var title: String {
        switch self {
        case .general:
            L10n.pick(zh: "通用", en: "General")
        case .smartFeatures:
            L10n.pick(zh: "灵动与识图", en: "Notch & Vision")
        case .history:
            L10n.pick(zh: "历史与存储", en: "History & Storage")
        case .privacy:
            L10n.pick(zh: "隐私与权限", en: "Privacy & Permissions")
        }
    }

    var subtitle: String {
        switch self {
        case .general:
            L10n.pick(
                zh: "定制 ⌘V 手感、浮窗位置、语言与更新",
                en: "⌘V feel, popup placement, language & updates"
            )
        case .smartFeatures:
            L10n.pick(
                zh: "顶部灵动岛、离线抠图打码与 OCR 识图索引",
                en: "Notch Island, offline Vision tools & OCR indexing"
            )
        case .history:
            L10n.pick(
                zh: "管理历史容量、保留周期与本地存储空间",
                en: "History capacity, retention & local storage"
            )
        case .privacy:
            L10n.pick(
                zh: "投屏隐身、敏感内容掩码与系统权限",
                en: "Screen-share stealth, masking & permissions"
            )
        }
    }

    var symbol: String {
        switch self {
        case .general: "command"
        case .smartFeatures: "sparkles"
        case .history: "internaldrive.fill"
        case .privacy: "lock.shield.fill"
        }
    }

    var badgeTint: Color {
        switch self {
        case .general: HoldVTheme.cobalt
        case .smartFeatures: HoldVTheme.indigo
        case .history: .purple
        case .privacy: HoldVTheme.emerald
        }
    }
}

@Observable
final class SettingsNavigationModel {
    var selectedSection: SettingsSection = .general
}

final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let appState: AppState
    private let navModel = SettingsNavigationModel()
    private var window: NSWindow?

    init(appState: AppState) {
        self.appState = appState
        super.init()
    }

    func refreshWindowTitle() {
        window?.title = Self.localizedWindowTitle
    }

    private static var localizedWindowTitle: String {
        L10n.pick(zh: "HoldV 偏好设置", en: "HoldV Settings")
    }

    func show(section: SettingsSection? = nil) {
        appState.refreshAccessibilityStatus()
        appState.refreshStorageStatsAsync()

        if let section {
            navModel.selectedSection = section
        }

        if let existing = window {
            existing.title = Self.localizedWindowTitle
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let settingsView = SettingsRootView(appState: appState, navModel: navModel)
        let hosting = NSHostingController(rootView: settingsView)
        let window = NSWindow(contentViewController: hosting)
        window.title = Self.localizedWindowTitle
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = .windowBackgroundColor
        window.setContentSize(NSSize(width: 772, height: 564))
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        closing.delegate = nil
        closing.contentViewController = nil
        self.window = nil
    }
}

private func presentPanelNonBlocking(_ panel: NSSavePanel, onSuccess: @escaping @MainActor (URL) -> Void) {
    let handler: (NSApplication.ModalResponse) -> Void = { response in
        MainActor.assumeIsolated {
            guard response == .OK, let url = panel.url else { return }
            onSuccess(url)
        }
    }
    if let keyWindow = NSApp.keyWindow ?? NSApp.mainWindow {
        panel.beginSheetModal(for: keyWindow, completionHandler: handler)
    } else {
        panel.begin(completionHandler: handler)
    }
}

// MARK: - Root Split Stage (Translucent Sidebar + Smooth Fluid Stage)

struct SettingsRootView: View {
    @Bindable var appState: AppState
    @Bindable var navModel: SettingsNavigationModel
    @Namespace private var sidebarNamespace
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = appState.languageRevision
        HStack(spacing: 0) {
            sidebar
                .frame(width: 222)
                .background(SidebarVibrancyBackground())

            Rectangle()
                .fill(HoldVTheme.hairlineDivider(for: colorScheme))
                .frame(width: 1)

            contentStage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    ZStack(alignment: .top) {
                        HoldVTheme.stageBackground(for: colorScheme)
                        RadialGradient(
                            colors: [
                                HoldVTheme.cobalt.opacity(colorScheme == .dark ? 0.085 : 0.045),
                                Color.clear
                            ],
                            center: .top,
                            startRadius: 12,
                            endRadius: 340
                        )
                        .allowsHitTesting(false)
                    }
                }
        }
        .frame(width: 772, height: 564)
        .tint(HoldVTheme.accent(for: colorScheme))
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Brand lockup (clears native traffic light buttons cleanly)
            HStack(spacing: 10) {
                HoldVBrandMark(size: 34)

                VStack(alignment: .leading, spacing: 2) {
                    Text("HoldV")
                        .font(.system(size: 15, weight: .bold))
                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.0"
                    Text("v\(version) · MIT")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 38)
            .padding(.bottom, 16)

            // Navigation Items
            VStack(spacing: 3) {
                ForEach(SettingsSection.standardSections) { section in
                    sidebarRow(section)
                }
            }
            .padding(.horizontal, 10)

            Spacer(minLength: 10)

            Button {
                if let url = URL(string: "https://github.com/bug-origin/HoldV") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 10.5, weight: .medium))
                    Text(L10n.pick(
                        zh: "GitHub 开源仓库",
                        en: "Open Source on GitHub"
                    ))
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(HoldVTactileButtonStyle())
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            Button {
                appState.openQuickGuide()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "book.pages")
                        .font(.system(size: 11, weight: .medium))
                    Text(L10n.pick(
                        zh: "新手引导与快捷键",
                        en: "Quick Guide & Shortcuts"
                    ))
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(HoldVTactileButtonStyle())
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .animation(HoldVMotion.fluid(reduceMotion: reduceMotion), value: navModel.selectedSection)
    }

    private func sidebarRow(_ section: SettingsSection) -> some View {
        let isSelected = navModel.selectedSection == section
        return Button {
            withAnimation(HoldVMotion.snappy(reduceMotion: reduceMotion)) {
                navModel.selectedSection = section
            }
            Haptics.tap(enabled: appState.preferences.playHapticFeedback)
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(section.badgeTint.opacity(isSelected ? 0.96 : 0.16))
                        .frame(width: 24, height: 24)
                    Image(systemName: section.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.white : section.badgeTint)
                }

                Text(section.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.78))
                    .lineLimit(1)
                    .minimumScaleFactor(0.86)

                Spacer(minLength: 4)

                if section == .privacy && !appState.isAccessibilityTrusted {
                    Circle()
                        .fill(HoldVTheme.amber)
                        .frame(width: 7, height: 7)
                } else if section == .general && appState.updateService.availableRelease != nil {
                    Circle()
                        .fill(HoldVTheme.cobalt)
                        .frame(width: 7, height: 7)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.11) : Color.white.opacity(0.86))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                                .strokeBorder(
                                    colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                                    lineWidth: 0.65
                                )
                        }
                        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.045), radius: 3, y: 1)
                        .matchedGeometryEffect(id: "sidebarActivePill", in: sidebarNamespace)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 9.5, style: .continuous))
        }
        .buttonStyle(HoldVTactileButtonStyle(pressedScale: 0.98))
    }

    // MARK: - Right Content Stage

    private var contentStage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(navModel.selectedSection.title)
                            .font(.system(size: 21, weight: .bold))
                            .tracking(-0.3)
                        Text(navModel.selectedSection.subtitle)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.top, 22)

                Group {
                    switch navModel.selectedSection {
                    case .general:
                        GeneralSettingsPage(appState: appState)
                    case .smartFeatures:
                        SmartFeaturesSettingsPage(appState: appState)
                    case .history:
                        HistorySettingsPage(appState: appState)
                    case .privacy:
                        PrivacySettingsPage(appState: appState)
                    }
                }
                .id(navModel.selectedSection)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 28)
            .animation(HoldVMotion.fluid(reduceMotion: reduceMotion), value: navModel.selectedSection)
        }
    }
}

// MARK: - Page 1: General & ⌘V Flow

private struct GeneralSettingsPage: View {
    @Bindable var appState: AppState
    @State private var launchAtLogin: Bool = false
    @Namespace private var sensitivityNS
    @Namespace private var positionNS
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var longPressOptions: [(String, Int)] {
        [
            (L10n.pick(zh: "灵敏", en: "Fast"), 180),
            (L10n.pick(zh: "标准", en: "Default"), 220),
            (L10n.pick(zh: "稳重", en: "Steady"), 280)
        ]
    }

    var body: some View {
        let _ = appState.languageRevision
        VStack(spacing: 16) {
            // Card 1: Visual ⌘V Behavior Selector (1-second comprehension!)
            HoldVSurfaceCard(
                title: L10n.pick(zh: "呼出方式", en: "⌘V Behavior")
            ) {
                VStack(spacing: 0) {
                    HStack(alignment: .top, spacing: 9) {
                        commandVVisualTile(
                            mode: .longPress,
                            badge: L10n.pick(zh: "推荐", en: "Best"),
                            keyGlyph: "⌘V",
                            keyHint: L10n.pick(zh: "长按", en: "Hold"),
                            title: L10n.pick(zh: "长按唤出历史", en: "Hold for History"),
                            detail: L10n.pick(zh: "短按秒贴，长按展开历史", en: "Tap pastes, hold opens history")
                        )
                        commandVVisualTile(
                            mode: .alwaysOpen,
                            badge: nil,
                            keyGlyph: "⌘V·V",
                            keyHint: L10n.pick(zh: "连按", en: "Cycle"),
                            title: L10n.pick(zh: "连按 V 循环切换", en: "Hold ⌘ + Tap V"),
                            detail: L10n.pick(zh: "单按正常粘贴，按住 ⌘ 连按 V 切换", en: "Tap pastes, repeat V cycles like ⌘Tab")
                        )
                        commandVVisualTile(
                            mode: .disabled,
                            badge: nil,
                            keyGlyph: "menubar.rectangle",
                            isSystemSymbol: true,
                            keyHint: L10n.pick(zh: "手动", en: "Manual"),
                            title: L10n.pick(zh: "仅菜单栏打开", en: "Menu Bar Only"),
                            detail: L10n.pick(zh: "保留系统原生 ⌘V", en: "Keep native ⌘V untouched")
                        )
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)

                    if appState.preferences.commandVMode == .longPress {
                        settingsDivider(colorScheme)
                        HStack {
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(L10n.pick(zh: "长按灵敏度", en: "Hold Sensitivity"))
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(L10n.pick(zh: "轻按保持秒贴，按住片刻唤出历史", en: "Quick taps paste natively; holding summons history"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            HStack(spacing: 3) {
                                ForEach(longPressOptions, id: \.1) { label, ms in
                                    let active = appState.preferences.commandVLongPressMs == ms
                                    Button {
                                        withAnimation(HoldVMotion.snappy(reduceMotion: reduceMotion)) {
                                            appState.updatePreferences { $0.commandVLongPressMs = ms }
                                        }
                                        Haptics.tap(enabled: appState.preferences.playHapticFeedback)
                                    } label: {
                                        Text(label)
                                            .font(.system(size: 11, weight: active ? .semibold : .medium))
                                            .foregroundStyle(active ? Color.white : Color.secondary)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 4.5)
                                            .background {
                                                if active {
                                                    Capsule(style: .continuous)
                                                        .fill(HoldVTheme.cobalt)
                                                        .matchedGeometryEffect(id: "sensPill", in: sensitivityNS)
                                                }
                                            }
                                            .contentShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(3)
                            .background(HoldVTheme.controlWellFill(for: colorScheme), in: Capsule())
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }

                    if appState.preferences.commandVMode != .disabled {
                        settingsDivider(colorScheme)
                        HStack(spacing: 8) {
                            Image(systemName: appState.isCommandVInterceptorActive ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(appState.isCommandVInterceptorActive ? HoldVTheme.trustGreen(for: colorScheme) : HoldVTheme.amber)

                            Text(
                                appState.isCommandVInterceptorActive
                                    ? (appState.preferences.commandVMode == .alwaysOpen
                                        ? L10n.pick(
                                            zh: "连按 V 循环已就绪 · 单按正常粘贴 · ⇧V 反向切换 · 密码框自动退回原生粘贴",
                                            en: "Hold ⌘ + tap V ready · Single tap pastes normally · ⇧V reverses"
                                        )
                                        : L10n.pick(
                                            zh: "长按 ⌘V 已就绪 · 密码框自动退回系统原生粘贴",
                                            en: "⌘V ready · Native paste automatically used in password fields"
                                        ))
                                    : L10n.pick(
                                        zh: "开启「辅助功能」权限后立即生效",
                                        en: "Requires Accessibility permission to activate"
                                    )
                            )
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                            Spacer()

                            if !appState.isCommandVInterceptorActive {
                                Button(L10n.pick(zh: "前往开启 →", en: "Enable →")) {
                                    appState.beginAccessibilityOnboarding()
                                }
                                .buttonStyle(HoldVPrimaryButtonStyle(verticalPadding: 5, cornerRadius: 7))
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9.5)
                    }
                }
            }

            // Card 2: Popup Position & Tactile Behavior
            HoldVSurfaceCard(
                title: L10n.pick(zh: "浮窗与交互", en: "Popup & Interaction")
            ) {
                VStack(spacing: 0) {
                    // Segmented Position Selector
                    HStack {
                        Text(L10n.pick(zh: "历史浮窗位置", en: "Popup Position"))
                            .font(.system(size: 13, weight: .medium))
                        Spacer(minLength: 10)
                        HStack(spacing: 3) {
                            ForEach(PanelPositionMode.allCases) { mode in
                                let active = appState.preferences.panelPosition == mode
                                Button {
                                    withAnimation(HoldVMotion.snappy(reduceMotion: reduceMotion)) {
                                        appState.updatePreferences { $0.panelPosition = mode }
                                    }
                                    Haptics.tap(enabled: appState.preferences.playHapticFeedback)
                                } label: {
                                    Text(shortPositionLabel(for: mode))
                                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? Color.white : Color.secondary)
                                        .padding(.horizontal, 9.5)
                                        .padding(.vertical, 4.5)
                                        .background {
                                            if active {
                                                Capsule(style: .continuous)
                                                    .fill(HoldVTheme.cobalt)
                                                    .matchedGeometryEffect(id: "posPill", in: positionNS)
                                            }
                                        }
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(3)
                        .background(HoldVTheme.controlWellFill(for: colorScheme), in: Capsule())
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10.5)

                    settingsDivider(colorScheme)
                    settingsSwitchRow(
                        symbol: "bolt.fill",
                        tint: HoldVTheme.cobalt,
                        title: L10n.pick(zh: "选中后自动粘贴", en: "Auto-paste on select"),
                        subtitle: L10n.pick(zh: "回车或点击直接贴入当前应用", en: "Pastes straight into the active app"),
                        isOn: Binding(
                            get: { appState.preferences.autoPasteOnSelect },
                            set: { val in appState.updatePreferences { $0.autoPasteOnSelect = val } }
                        )
                    )
                    settingsDivider(colorScheme)
                    settingsSwitchRow(
                        symbol: "arrow.up.to.line",
                        tint: .indigo,
                        title: L10n.pick(zh: "使用后自动排到最前", en: "Move used item to top"),
                        subtitle: nil,
                        isOn: Binding(
                            get: { appState.preferences.moveUsedItemToTop },
                            set: { val in appState.updatePreferences { $0.moveUsedItemToTop = val } }
                        )
                    )
                    settingsDivider(colorScheme)
                    settingsSwitchRow(
                        symbol: "hand.tap.fill",
                        tint: .teal,
                        title: L10n.pick(zh: "触控板轻振反馈", en: "Trackpad haptic feedback"),
                        subtitle: nil,
                        isOn: Binding(
                            get: { appState.preferences.playHapticFeedback },
                            set: { val in appState.updatePreferences { $0.playHapticFeedback = val } }
                        )
                    )
                    settingsDivider(colorScheme)
                    settingsSwitchRow(
                        symbol: "sparkle",
                        tint: .blue,
                        title: L10n.pick(zh: "复制时菜单栏轻闪提示", en: "Menu bar pulse on copy"),
                        subtitle: nil,
                        isOn: Binding(
                            get: { appState.preferences.showMenuBarCapturePulse },
                            set: { val in appState.updatePreferences { $0.showMenuBarCapturePulse = val } }
                        )
                    )
                    settingsDivider(colorScheme)
                    settingsSwitchRow(
                        symbol: "power",
                        tint: HoldVTheme.emerald,
                        title: L10n.pick(zh: "开机自动启动", en: "Launch at login"),
                        subtitle: nil,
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

            // Card 3: Language & Software Updates (Combined cleanly for zero clutter!)
            HoldVSurfaceCard(
                title: L10n.pick(zh: "语言与更新", en: "Language & Updates")
            ) {
                VStack(spacing: 0) {
                    HStack {
                        settingsIconTile("globe", tint: HoldVTheme.cobalt)
                        Text(L10n.pick(zh: "界面语言", en: "App Language"))
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { appState.preferences.language },
                            set: { lang in appState.updatePreferences { $0.language = lang } }
                        )) {
                            ForEach(AppLanguage.allCases) { lang in
                                Text(lang.pickerDisplayName).tag(lang)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 218)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    settingsDivider(colorScheme)
                    settingsSwitchRow(
                        symbol: "arrow.triangle.2.circlepath",
                        tint: .secondary,
                        title: L10n.pick(zh: "自动检查新版本", en: "Check for updates automatically"),
                        subtitle: nil,
                        isOn: Binding(
                            get: { appState.preferences.autoCheckForUpdates },
                            set: { val in appState.updatePreferences { $0.autoCheckForUpdates = val } }
                        )
                    )

                    settingsDivider(colorScheme)
                    HStack(spacing: 10) {
                        if let release = appState.updateService.availableRelease {
                            Circle()
                                .fill(HoldVTheme.cobalt)
                                .frame(width: 7, height: 7)
                            Text(L10n.pick(
                                zh: "发现新版本 v\(release.version.normalizedString)",
                                en: "New version v\(release.version.normalizedString) available"
                            ))
                            .font(.system(size: 12, weight: .medium))
                        } else {
                            Text(L10n.pick(
                                zh: "当前版本 v\(appState.updateService.currentVersionString)",
                                en: "Version v\(appState.updateService.currentVersionString)"
                            ))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(
                            appState.updateService.availableRelease != nil
                                ? L10n.pick(zh: "查看更新…", en: "View Update…")
                                : L10n.pick(zh: "检查更新", en: "Check Now")
                        ) {
                            appState.openUpdateChecker()
                        }
                        .buttonStyle(HoldVSecondaryButtonStyle(verticalPadding: 5, cornerRadius: 7.5))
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

    private func shortPositionLabel(for mode: PanelPositionMode) -> String {
        switch mode {
        case .atCaretOrCursor:
            L10n.pick(zh: "输入光标", en: "Caret")
        case .nearMouseCursor:
            L10n.pick(zh: "鼠标旁", en: "Pointer")
        case .screenTopCenter:
            L10n.pick(zh: "屏幕居中", en: "Center")
        }
    }

    private func commandVVisualTile(
        mode: CommandVMode,
        badge: String?,
        keyGlyph: String,
        isSystemSymbol: Bool = false,
        keyHint: String,
        title: String,
        detail: String
    ) -> some View {
        let selected = appState.preferences.commandVMode == mode
        return Button {
            withAnimation(HoldVMotion.snappy(reduceMotion: reduceMotion)) {
                appState.updatePreferences { $0.commandVMode = mode }
            }
            Haptics.tap(enabled: appState.preferences.playHapticFeedback)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    if isSystemSymbol {
                        Image(systemName: keyGlyph)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(selected ? HoldVTheme.accent(for: colorScheme) : .secondary)
                            .frame(width: 28, height: 22)
                            .background(
                                selected ? HoldVTheme.cobalt.opacity(0.14) : HoldVTheme.controlWellFill(for: colorScheme),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                    } else {
                        HoldVKeycap(text: keyGlyph, accented: selected, fontSize: 11)
                    }

                    Text(keyHint)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(selected ? HoldVTheme.accent(for: colorScheme) : .secondary)

                    Spacer(minLength: 0)

                    if let badge {
                        Text(badge)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(selected ? .white : HoldVTheme.accent(for: colorScheme))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(
                                selected ? HoldVTheme.cobalt : HoldVTheme.cobalt.opacity(0.14),
                                in: Capsule()
                            )
                    }
                }
                .frame(height: 22)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        selected
                            ? HoldVTheme.cobalt.opacity(colorScheme == .dark ? 0.16 : 0.085)
                            : HoldVTheme.controlWellFill(for: colorScheme)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(
                                selected ? HoldVTheme.cobalt.opacity(0.68) : Color.clear,
                                lineWidth: 1.25
                            )
                    }
            }
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(HoldVTactileButtonStyle())
    }
}

// MARK: - Page 2: Notch Island & Offline Vision Tools

private struct SmartFeaturesSettingsPage: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let _ = appState.languageRevision
        VStack(spacing: 16) {
            // Card 1: MacBook Notch Clipboard Island
            HoldVSurfaceCard(
                title: L10n.pick(zh: "顶部灵动岛", en: "Notch Island")
            ) {
                HStack(spacing: 14) {
                    // Crisp mini visual schematic of Notch Island
                    notchMiniDiagram

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text(L10n.pick(zh: "启用顶部灵动岛", en: "Enable Notch Island"))
                                .font(.system(size: 13.5, weight: .semibold))
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { appState.preferences.enableNotchIsland },
                                set: { val in appState.updatePreferences { $0.enableNotchIsland = val } }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        }

                        Text(L10n.pick(
                            zh: "鼠标滑至屏幕顶部即可展开速览历史、即时搜索、拖入暂存文件与查看解压/导出进度；关闭后后台任务进度会自动切换为右下角轻量悬浮窗显示。",
                            en: "Hover the top screen edge to browse recent clips, search, stash dropped files, and track background tasks. When off, live task progress automatically uses a compact floating HUD."
                        ))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
            }

            // Card 2: Offline Apple Vision Image Tools
            HoldVSurfaceCard(
                title: L10n.pick(zh: "离线视觉工具", en: "Offline Vision Tools")
            ) {
                HStack(alignment: .top, spacing: 10) {
                    visionFeatureMiniCard(
                        symbol: "sparkles",
                        tint: HoldVTheme.cobalt,
                        title: L10n.pick(zh: "一键抠图与贴纸", en: "Cutout & Stickers"),
                        detail: L10n.pick(zh: "基于本地 Apple Vision 秒去背景，或生成白边聊天贴纸", en: "On-device subject lift for transparent PNGs or die-cut stickers")
                    )
                    visionFeatureMiniCard(
                        symbol: "eye.slash.fill",
                        tint: HoldVTheme.indigo,
                        title: L10n.pick(zh: "截图隐私打码", en: "Smart Redact"),
                        detail: L10n.pick(zh: "自动识别人脸、手机号、邮箱与密钥并一键磨砂遮挡", en: "Automatically blurs faces, phone numbers, emails & tokens")
                    )
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
            }

            // Card 3: Offline OCR & Content Indexing
            HoldVSurfaceCard(
                title: L10n.pick(zh: "离线 OCR 识图与文档索引", en: "Offline OCR & Document Indexing")
            ) {
                HStack(spacing: 10) {
                    settingsIconTile("text.viewfinder", tint: .purple)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.pick(zh: "图片、视频与文档正文检索", en: "Search text inside images, videos & documents"))
                            .font(.system(size: 12.5, weight: .medium))
                        let indexed = appState.indexedMediaCount
                        Text(L10n.pick(
                            zh: "已离线索引 \(indexed) 份内容 · 支持搜索截图文字、二维码、PDF 与 Office 文档正文",
                            en: "\(indexed) items indexed locally — search screenshot text, QR codes, PDF & Office docs"
                        ))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 8) {
                        Button(L10n.pick(zh: "重新扫描", en: "Re-scan")) {
                            appState.reindexAllMediaContent()
                        }
                        .buttonStyle(HoldVSecondaryButtonStyle(verticalPadding: 4, cornerRadius: 7))
                        .disabled(!appState.preferences.enableMediaContentIndexing)

                        Toggle("", isOn: Binding(
                            get: { appState.preferences.enableMediaContentIndexing },
                            set: { val in appState.updatePreferences { $0.enableMediaContentIndexing = val } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
        }
    }

    private var notchMiniDiagram: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color(red: 0.13, green: 0.16, blue: 0.24), Color(red: 0.09, green: 0.11, blue: 0.16)]
                            : [Color(red: 0.90, green: 0.94, blue: 1.0), Color(red: 0.95, green: 0.97, blue: 1.0)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(HoldVTheme.cobalt.opacity(colorScheme == .dark ? 0.24 : 0.15), lineWidth: 0.7)
                }

            // OLED Dynamic Island silhouette
            VStack(spacing: 4) {
                HStack(spacing: 4) {
                    Circle().fill(HoldVTheme.cobalt).frame(width: 4, height: 4)
                    Spacer()
                    Circle().fill(Color.white.opacity(0.24)).frame(width: 5, height: 5)
                    Spacer()
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 5.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.65))
                }
                .padding(.horizontal, 7)
                .padding(.top, 5)

                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(HoldVTheme.cobalt.opacity(0.9))
                        .frame(height: 22)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(0.16))
                        .frame(height: 22)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 22)
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
            }
            .frame(width: 82)
            .background(
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 10,
                    bottomTrailingRadius: 10,
                    topTrailingRadius: 0,
                    style: .continuous
                )
                .fill(Color(red: 0.05, green: 0.06, blue: 0.08))
            )
            .shadow(color: Color.black.opacity(0.25), radius: 5, y: 2)
        }
        .frame(width: 106, height: 74)
    }

    private func visionFeatureMiniCard(symbol: String, tint: Color, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                settingsIconTile(symbol, tint: tint)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
            Text(detail)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(HoldVTheme.controlWellFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 10.5, style: .continuous))
    }
}

// MARK: - Page 3: History & Storage

private struct HistorySettingsPage: View {
    @Bindable var appState: AppState
    @State private var confirmClear = false
    @Namespace private var capNS
    @Namespace private var retentionNS
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var maxCountOptions: [(String, Int)] {
        [
            ("200", 200),
            ("500", 500),
            ("1,000", 1000),
            ("5,000", 5000),
            (L10n.pick(zh: "无限", en: "∞"), 0)
        ]
    }

    private var retentionOptions: [(String, Int)] {
        [
            (L10n.pick(zh: "7 天", en: "7 Days"), 7),
            (L10n.pick(zh: "30 天", en: "30 Days"), 30),
            (L10n.pick(zh: "90 天", en: "90 Days"), 90),
            (L10n.pick(zh: "永不过期", en: "Forever"), 0)
        ]
    }

    var body: some View {
        let _ = appState.languageRevision
        let countUnit = L10n.pick(zh: "条", en: "")
        VStack(spacing: 16) {
            // 3 Metric Stat Cards
            HStack(spacing: 10) {
                statTile(
                    symbol: "tray.full.fill",
                    title: L10n.pick(zh: "总记录条数", en: "Total Items"),
                    value: "\(appState.storageStats.totalCount)",
                    unit: countUnit,
                    tint: HoldVTheme.cobalt
                )
                statTile(
                    symbol: "pin.fill",
                    title: L10n.pick(zh: "置顶收藏", en: "Pinned"),
                    value: "\(appState.storageStats.pinnedCount)",
                    unit: countUnit,
                    tint: HoldVTheme.amber
                )
                statTile(
                    symbol: "internaldrive.fill",
                    title: L10n.pick(zh: "存储占用", en: "Storage"),
                    value: ByteCountFormatter.string(fromByteCount: appState.storageStats.totalDiskBytes, countStyle: .file),
                    unit: "",
                    tint: .purple
                )
            }

            HoldVSurfaceCard(title: L10n.pick(zh: "保留策略", en: "Retention Policy")) {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.pick(zh: "最大历史条数", en: "Maximum History Size"))
                                    .font(.system(size: 13, weight: .medium))
                                Text(L10n.pick(zh: "置顶收藏永久保留，绝不计入上限", en: "Pinned items are never pruned and never count toward the limit"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }

                        let effectiveCap = appState.effectiveMaxHistoryCount
                        HStack(spacing: 4) {
                            ForEach(maxCountOptions, id: \.1) { label, count in
                                let active = (effectiveCap == count)
                                Button {
                                    withAnimation(HoldVMotion.snappy(reduceMotion: reduceMotion)) {
                                        appState.updatePreferences { $0.maxHistoryCount = count }
                                    }
                                    Haptics.tap(enabled: appState.preferences.playHapticFeedback)
                                } label: {
                                    Text(label)
                                        .font(.system(size: 11.5, weight: active ? .semibold : .medium).monospacedDigit())
                                        .foregroundStyle(active ? Color.white : Color.primary.opacity(0.84))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background {
                                            if active {
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .fill(HoldVTheme.cobalt)
                                                    .matchedGeometryEffect(id: "capSeg", in: capNS)
                                            }
                                        }
                                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(3.5)
                        .background(HoldVTheme.controlWellFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 10.5, style: .continuous))
                    }
                    .padding(14)

                    settingsDivider(colorScheme)

                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 8) {
                            settingsIconTile("clock.arrow.circlepath", tint: .purple)
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(L10n.pick(zh: "未置顶记录保留时长", en: "Unpinned History Retention"))
                                    .font(.system(size: 13, weight: .medium))
                                Text(L10n.pick(
                                    zh: "按天数自动清理过期未置顶记录，置顶收藏始终永久保留",
                                    en: "Automatically prunes expired unpinned items; pinned favorites stay forever"
                                ))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }

                        let effectiveDays = appState.effectiveRetentionDays
                        HStack(spacing: 4) {
                            ForEach(retentionOptions, id: \.1) { label, days in
                                let active = (effectiveDays == days)
                                Button {
                                    withAnimation(HoldVMotion.snappy(reduceMotion: reduceMotion)) {
                                        appState.updatePreferences { $0.retentionDays = days }
                                    }
                                    Haptics.tap(enabled: appState.preferences.playHapticFeedback)
                                } label: {
                                    Text(label)
                                        .font(.system(size: 11.5, weight: active ? .semibold : .medium).monospacedDigit())
                                        .foregroundStyle(active ? Color.white : Color.primary.opacity(0.84))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background {
                                            if active {
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .fill(HoldVTheme.cobalt)
                                                    .matchedGeometryEffect(id: "retSeg", in: retentionNS)
                                            }
                                        }
                                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(3.5)
                        .background(HoldVTheme.controlWellFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 10.5, style: .continuous))
                    }
                    .padding(14)
                }
            }

            HoldVSurfaceCard(title: L10n.pick(zh: "数据管理", en: "Data Management")) {
                HStack(spacing: 10) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([appState.repository.baseDirectoryURL])
                    } label: {
                        Label(L10n.pick(zh: "打开数据文件夹", en: "Open Data Folder"), systemImage: "folder")
                    }
                    .buttonStyle(HoldVSecondaryButtonStyle())

                    Spacer()

                    Button(role: .destructive) {
                        confirmClear = true
                    } label: {
                        Label(L10n.pick(zh: "清空未置顶历史", en: "Clear Unpinned"), systemImage: "trash")
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(HoldVSecondaryButtonStyle())
                    .disabled(appState.allItems.allSatisfy(\.isPinned))
                }
                .padding(14)
            }
        }
        .onAppear {
            appState.refreshStorageStatsAsync()
        }
        .confirmationDialog(
            L10n.pick(
                zh: "确定清空未置顶的剪贴板历史？",
                en: "Clear all unpinned clipboard history?"
            ),
            isPresented: $confirmClear
        ) {
            Button(L10n.pick(zh: "清空未置顶历史", en: "Clear Unpinned History"), role: .destructive) {
                appState.clearUnpinnedHistory()
            }
            Button(L10n.pick(zh: "取消", en: "Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.pick(
                zh: "你置顶收藏的 \(appState.pinnedCount) 条常用内容将被完好保留。",
                en: "Your \(appState.pinnedCount) pinned items will remain untouched."
            ))
        }
    }

    private func statTile(symbol: String, title: String, value: String, unit: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 21, weight: .bold).monospacedDigit())
                    .contentTransition(.numericText())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: HoldVTheme.cardRadius, style: .continuous)
                .fill(HoldVTheme.cardFill(for: colorScheme))
                .overlay {
                    RoundedRectangle(cornerRadius: HoldVTheme.cardRadius, style: .continuous)
                        .strokeBorder(tint.opacity(colorScheme == .dark ? 0.24 : 0.16), lineWidth: 0.75)
                }
        }
    }
}

// MARK: - Page 4: Privacy & Permissions

private struct PrivacySettingsPage: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let _ = appState.languageRevision
        VStack(spacing: 16) {
            // Hero Accessibility Permission Card
            HoldVSurfaceCard(title: L10n.pick(zh: "辅助功能权限", en: "Accessibility Permission")) {
                HStack(spacing: 14) {
                    let trusted = appState.isAccessibilityTrusted
                    let tint = trusted ? HoldVTheme.trustGreen(for: colorScheme) : HoldVTheme.amber
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(tint.opacity(0.15))
                            .frame(width: 42, height: 42)
                        Image(systemName: trusted ? "checkmark.shield.fill" : "hand.raised.fill")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(tint)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(
                            trusted
                                ? L10n.pick(zh: "已开启 · 运行正常", en: "Enabled · Ready")
                                : L10n.pick(zh: "需要开启辅助功能权限", en: "Accessibility Permission Required")
                        )
                        .font(.system(size: 13.5, weight: .semibold))

                        Text(
                            trusted
                                ? L10n.pick(
                                    zh: "长按 ⌘V、光标定位与自动粘贴均已就绪。",
                                    en: "Hold ⌘V, caret positioning, and auto-paste are ready."
                                )
                                : L10n.pick(
                                    zh: "用于识别长按 ⌘V 与定位光标，绝不记录无关输入。",
                                    en: "Used only to detect Hold ⌘V and position history beside your cursor."
                                )
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()

                    HStack(spacing: 7) {
                        if !trusted {
                            Button(L10n.pick(zh: "前往开启", en: "Enable")) {
                                appState.beginAccessibilityOnboarding()
                            }
                            .buttonStyle(HoldVPrimaryButtonStyle(verticalPadding: 6, cornerRadius: 8))
                        }
                        Button(L10n.pick(zh: "刷新状态", en: "Refresh")) {
                            appState.refreshAccessibilityStatus()
                        }
                        .buttonStyle(HoldVSecondaryButtonStyle(verticalPadding: 6, cornerRadius: 8))
                    }
                }
                .padding(14)
            }

            // Sensitive Content Shield
            HoldVSurfaceCard(title: L10n.pick(zh: "隐私守护", en: "Privacy Guard")) {
                VStack(spacing: 0) {
                    settingsSwitchRow(
                        symbol: "key.slash.fill",
                        tint: HoldVTheme.emerald,
                        title: L10n.pick(zh: "跳过密码管理器内容", en: "Skip passwords from password managers"),
                        subtitle: L10n.pick(
                            zh: "自动避开 1Password、系统密码等敏感复制，不记入历史",
                            en: "Automatically skips secrets copied from 1Password or Apple Passwords"
                        ),
                        isOn: Binding(
                            get: { appState.preferences.ignoreConcealedPasteboard },
                            set: { val in appState.updatePreferences { $0.ignoreConcealedPasteboard = val } }
                        )
                    )

                    settingsDivider(colorScheme)

                    settingsSwitchRow(
                        symbol: "rectangle.inset.filled.and.person.filled",
                        tint: HoldVTheme.cobalt,
                        title: L10n.pick(zh: "投屏与录屏时自动隐身", en: "Hide during screen sharing & recording"),
                        subtitle: L10n.pick(
                            zh: "共享屏幕或录屏时观众看不到 HoldV 浮窗与灵动岛",
                            en: "Keeps HoldV invisible to viewers in Zoom, Meet, OBS & screenshots"
                        ),
                        isOn: Binding(
                            get: { appState.preferences.hideFromScreenSharing },
                            set: { val in appState.updatePreferences { $0.hideFromScreenSharing = val } }
                        )
                    )

                    settingsDivider(colorScheme)

                    settingsSwitchRow(
                        symbol: "eye.slash.circle.fill",
                        tint: HoldVTheme.amber,
                        title: L10n.pick(zh: "列表中隐藏验证码与密钥", en: "Mask verification codes & keys"),
                        subtitle: L10n.pick(
                            zh: "防录屏窥屏，点击粘贴时仍自动填入原文",
                            en: "Masks sensitive items on screen while pasting the exact original value"
                        ),
                        isOn: Binding(
                            get: { appState.preferences.maskSensitiveTokens },
                            set: { val in appState.updatePreferences { $0.maskSensitiveTokens = val } }
                        )
                    )
                }
            }

            // Ignored Applications
            HoldVSurfaceCard(title: L10n.pick(zh: "忽略应用", en: "Ignored Apps")) {
                VStack(spacing: 0) {
                    ForEach(Array(appState.preferences.ignoredApps.enumerated()), id: \.element.id) { idx, app in
                        if idx > 0 { settingsDivider(colorScheme) }
                        HStack(spacing: 10) {
                            AsyncAppIconView(bundleID: app.bundleID, fallbackSymbol: "app.dashed", size: 22, frameSize: 24)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(PrivacyPolicy.localizedDisplayName(for: app))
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
                            .buttonStyle(HoldVTactileButtonStyle())
                            .help(L10n.pick(zh: "移除此应用", en: "Remove app"))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8.5)
                    }

                    settingsDivider(colorScheme)

                    HStack {
                        Button {
                            pickIgnoredApplication()
                        } label: {
                            Label(L10n.pick(zh: "添加忽略应用…", en: "Add App…"), systemImage: "plus")
                        }
                        .buttonStyle(HoldVSecondaryButtonStyle(verticalPadding: 5, cornerRadius: 7.5))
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
        panel.title = L10n.pick(
            zh: "选择要忽略的应用程序",
            en: "Choose an Application to Ignore"
        )
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        presentPanelNonBlocking(panel) { url in
            guard let bundle = Bundle(url: url),
                  let bundleID = bundle.bundleIdentifier else { return }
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

// MARK: - Shared Settings Chrome Helpers

func settingsDivider(_ colorScheme: ColorScheme) -> some View {
    Rectangle()
        .fill(HoldVTheme.hairlineDivider(for: colorScheme))
        .frame(height: 0.6)
        .padding(.horizontal, 14)
}

func settingsIconTile(_ symbol: String, tint: Color) -> some View {
    ZStack {
        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
            .fill(tint.opacity(0.14))
            .frame(width: 24, height: 24)
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint)
    }
}

private func settingsSwitchRow(
    symbol: String,
    tint: Color,
    title: String,
    subtitle: String?,
    isOn: Binding<Bool>
) -> some View {
    HStack(spacing: 10) {
        settingsIconTile(symbol, tint: tint)
        VStack(alignment: .leading, spacing: 1.5) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        Spacer(minLength: 10)
        Toggle("", isOn: isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, subtitle == nil ? 9.5 : 10.5)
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
