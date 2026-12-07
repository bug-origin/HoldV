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
        case .general: L10n.pick(zh: "通用", en: "General", ja: "一般", ko: "일반", es: "General")
        case .history: L10n.pick(zh: "历史与存储", en: "History & Storage", ja: "履歴とストレージ", ko: "기록 및 저장 공간", es: "Historial y almacenamiento")
        case .privacy: L10n.pick(zh: "隐私与权限", en: "Privacy & Permissions", ja: "プライバシーと権限", ko: "개인정보 및 권한", es: "Privacidad y permisos")
        }
    }

    var subtitle: String {
        switch self {
        case .general:
            L10n.pick(
                zh: "定制语言、⌘V 接替手感、呼出位置与系统交互",
                en: "Language, ⌘V behavior, popup position, and updates",
                ja: "言語・⌘V 操作感・表示位置・システム連携を設定",
                ko: "언어, ⌘V 동작, 창 위치 및 시스템 동작 설정",
                es: "Idioma, comportamiento de ⌘V, posición y actualizaciones"
            )
        case .history:
            L10n.pick(
                zh: "本地 SQLite WAL 持久化，置顶收藏永久保护",
                en: "Local SQLite WAL storage; pinned items are always protected",
                ja: "ローカル SQLite WAL 保存・ピン留め項目は常に保護",
                ko: "로컬 SQLite WAL 저장 · 고정 항목 영구 보호",
                es: "Almacenamiento local SQLite WAL; los fijados siempre se conservan"
            )
        case .privacy:
            L10n.pick(
                zh: "100% 本地离线运行，敏感密码自动屏蔽",
                en: "100% offline on your Mac; passwords and secrets auto-protected",
                ja: "100% オフライン動作・パスワードや機密情報を自動保護",
                ko: "100% 오프라인 로컬 실행 · 암호 및 민감 정보 자동 보호",
                es: "100% sin conexión en tu Mac; contraseñas y claves protegidas"
            )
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

    func refreshWindowTitle() {
        window?.title = Self.localizedWindowTitle
    }

    private static var localizedWindowTitle: String {
        L10n.pick(zh: "HoldV 偏好设置", en: "HoldV Settings", ja: "HoldV 設定", ko: "HoldV 설정", es: "Ajustes de HoldV")
    }

    func show() {
        appState.refreshAccessibilityStatus()
        appState.reloadFromStore()

        if let existing = window {
            existing.title = Self.localizedWindowTitle
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let settingsView = SettingsRootView(appState: appState)
        let hosting = NSHostingController(rootView: settingsView)
        let window = NSWindow(contentViewController: hosting)
        window.title = Self.localizedWindowTitle
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = .windowBackgroundColor
        window.setContentSize(NSSize(width: 716, height: 526))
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
        let _ = appState.languageRevision
        HStack(spacing: 0) {
            sidebar
                .frame(width: 214)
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
        .frame(width: 716, height: 526)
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
                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
                    let offlineTag = L10n.pick(zh: "本地离线", en: "Offline", ja: "オフライン", ko: "오프라인", es: "Sin conexión")
                    Text("v\(version) · \(offlineTag)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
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
                                .lineLimit(1)
                                .minimumScaleFactor(0.86)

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
                        Text(L10n.pick(
                            zh: "新手引导与快捷键",
                            en: "Quick Guide & Shortcuts",
                            ja: "ガイドとショートカット",
                            ko: "가이드 및 단축키",
                            es: "Guía y atajos"
                        ))
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                // Calm trust assurance footer
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.green.opacity(0.85))
                    Text(L10n.pick(zh: "剪贴板仅存本机 · 零上传", en: "Local only · Zero cloud sync", ja: "端末内保存のみ・送信なし", ko: "로컬 전용 · 클라우드 업로드 없음", es: "Solo local · Sin envíos a la nube"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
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

    private var longPressOptions: [(String, Int)] {
        [
            (L10n.pick(zh: "快 · 0.18s", en: "Fast · 0.18s", ja: "速い · 0.18s", ko: "빠름 · 0.18s", es: "Rápido · 0.18s"), 180),
            (L10n.pick(zh: "标准 · 0.22s", en: "Default · 0.22s", ja: "標準 · 0.22s", ko: "표준 · 0.22s", es: "Normal · 0.22s"), 220),
            (L10n.pick(zh: "稳 · 0.28s", en: "Steady · 0.28s", ja: "安定 · 0.28s", ko: "안정 · 0.28s", es: "Suave · 0.28s"), 280)
        ]
    }

    var body: some View {
        let _ = appState.languageRevision
        VStack(spacing: 14) {
            // Card 0: Language
            SettingsCard(title: L10n.pick(zh: "语言", en: "Language", ja: "言語", ko: "언어", es: "Idioma")) {
                HStack {
                    Text(L10n.pick(zh: "界面语言", en: "App Language", ja: "表示言語", ko: "표시 언어", es: "Idioma de la app"))
                        .font(.system(size: 13))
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
                    .frame(width: 240)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }

            // Card 1: Command+V Takeover
            SettingsCard(title: L10n.pick(zh: "接替系统 ⌘V", en: "⌘V Shortcut Behavior", ja: "⌘V ショートカット動作", ko: "⌘V 단축키 동작", es: "Comportamiento de ⌘V")) {
                VStack(spacing: 0) {
                    commandVModeOption(
                        mode: .longPress,
                        title: L10n.pick(zh: "长按 ⌘V 弹出历史小窗", en: "Hold ⌘V to open clipboard history", ja: "⌘V 長押しで履歴ポップアップを表示", ko: "⌘V 길게 눌러 기록 창 열기", es: "Mantén ⌘V para abrir el historial"),
                        detail: L10n.pick(
                            zh: "短按 ⌘V 照常秒贴最新一条，长按约 0.22 秒在光标处浮出历史",
                            en: "Tap ⌘V for instant native paste; hold ~0.22s to open history near your cursor",
                            ja: "短押しで通常どおり即ペースト、約 0.22 秒長押しでカーソル横に履歴を表示",
                            ko: "짧게 누르면 즉시 붙여넣고, 약 0.22초 길게 누르면 커서 옆에 기록 표시",
                            es: "Toca ⌘V para pegar al instante; mantén ~0.22 s para mostrar el historial junto al cursor"
                        ),
                        recommended: true
                    )
                    cardDivider
                    commandVModeOption(
                        mode: .alwaysOpen,
                        title: L10n.pick(zh: "每次按 ⌘V 直接弹出小窗", en: "Open history on every ⌘V", ja: "⌘V を押すたびに履歴を表示", ko: "⌘V를 누를 때마다 기록 창 열기", es: "Abrir el historial con cada ⌘V"),
                        detail: L10n.pick(
                            zh: "每次粘贴前都能确认内容或连按 V 切换，松手即贴",
                            en: "Preview before pasting or keep holding ⌘ and tap V to cycle items",
                            ja: "ペースト前に内容を確認でき、⌘ を押したまま V 連打で切替・離してペースト",
                            ko: "붙여넣기 전 내용 확인 또는 ⌘ 유지 후 V를 눌러 전환하고 놓으면 붙여넣기",
                            es: "Previsualiza antes de pegar o mantén ⌘ y pulsa V para cambiar de elemento"
                        )
                    )
                    cardDivider
                    commandVModeOption(
                        mode: .disabled,
                        title: L10n.pick(zh: "关闭接替（仅点击菜单栏图标打开）", en: "Off (Menu bar icon only)", ja: "オフ（メニューバーアイコンからのみ開く）", ko: "끔 (메뉴 막대 아이콘으로만 열기)", es: "Desactivado (solo desde la barra de menús)"),
                        detail: L10n.pick(
                            zh: "完全保留系统原生 ⌘V 行为，仅通过点击顶部菜单栏图标打开",
                            en: "Keep macOS native ⌘V untouched and open HoldV from the menu bar icon",
                            ja: "macOS 標準の ⌘V をそのまま維持し、メニューバーから開きます",
                            ko: "macOS 기본 ⌘V 동작을 유지하고 상단 메뉴 막대 아이콘으로만 엽니다",
                            es: "Mantiene intacto el ⌘V nativo y abre HoldV solo desde la barra de menús"
                        )
                    )

                    if appState.preferences.commandVMode == .longPress {
                        cardDivider
                        HStack {
                            Text(L10n.pick(zh: "长按触发灵敏度", en: "Hold Sensitivity", ja: "長押し感度", ko: "길게 누르기 민감도", es: "Sensibilidad al mantener"))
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
                                    ? L10n.pick(
                                        zh: "⌘V 接替已生效（密码框安全输入下自动退回原生 ⌘V）",
                                        en: "⌘V active (automatically falls back to native ⌘V in password fields)",
                                        ja: "⌘V 連携は有効です（パスワード欄では自動的に標準 ⌘V に切替）",
                                        ko: "⌘V 연동 활성화됨 (암호 입력란에서는 기본 ⌘V로 자동 전환)",
                                        es: "⌘V activo (vuelve al ⌘V nativo en campos de contraseña)"
                                    )
                                    : L10n.pick(
                                        zh: "需开启「辅助功能」权限后生效",
                                        en: "Requires Accessibility permission to activate",
                                        ja: "有効にするには「アクセシビリティ」権限が必要です",
                                        ko: "활성화하려면 '손쉬운 사용' 권한이 필요합니다",
                                        es: "Requiere el permiso de Accesibilidad para funcionar"
                                    )
                            )
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)

                            Spacer()

                            if !appState.isCommandVInterceptorActive {
                                Button(L10n.pick(zh: "前往开启 →", en: "Enable →", ja: "設定を開く →", ko: "권한 켜기 →", es: "Activar →")) {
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
            SettingsCard(title: L10n.pick(zh: "呼出与交互手感", en: "Popup & Interaction", ja: "表示位置と操作感", ko: "팝업 및 동작", es: "Ventana e interacción")) {
                VStack(spacing: 0) {
                    HStack {
                        Text(L10n.pick(zh: "小窗弹出位置", en: "Popup Position", ja: "ポップアップ表示位置", ko: "팝업 표시 위치", es: "Posición de la ventana"))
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
                        .frame(width: 240)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    cardDivider
                    settingsToggleRow(
                        title: L10n.pick(zh: "选中条目后自动执行 ⌘V 上屏", en: "Auto-paste into active app on select", ja: "選択時にアクティブなアプリへ自動ペースト", ko: "항목 선택 시 활성 앱에 자동 붙여넣기", es: "Pegar automáticamente al seleccionar"),
                        isOn: Binding(
                            get: { appState.preferences.autoPasteOnSelect },
                            set: { val in appState.updatePreferences { $0.autoPasteOnSelect = val } }
                        )
                    )
                    cardDivider
                    settingsToggleRow(
                        title: L10n.pick(zh: "使用历史条目后自动移至最前", en: "Move used item to top of history", ja: "使用した項目を履歴の先頭へ移動", ko: "사용한 항목을 기록 맨 위로 이동", es: "Mover el elemento usado al principio"),
                        isOn: Binding(
                            get: { appState.preferences.moveUsedItemToTop },
                            set: { val in appState.updatePreferences { $0.moveUsedItemToTop = val } }
                        )
                    )
                    cardDivider
                    settingsToggleRow(
                        title: L10n.pick(zh: "触控板轻触觉反馈 (Haptics)", en: "Trackpad haptic feedback", ja: "トラックパッドの触覚フィードバック", ko: "트랙패드 햅틱 피드백", es: "Respuesta háptica en el trackpad"),
                        isOn: Binding(
                            get: { appState.preferences.playHapticFeedback },
                            set: { val in appState.updatePreferences { $0.playHapticFeedback = val } }
                        )
                    )
                    cardDivider
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(L10n.pick(
                                zh: "开启 MacBook 刘海灵动岛剪贴板",
                                en: "Enable MacBook Notch Clipboard Island",
                                ja: "MacBook ノッチ・ダイナミックアイランドを有効にする",
                                ko: "MacBook 노치 다이나믹 아일랜드 클립보드 켜기",
                                es: "Activar Isla de portapapeles en el notch"
                            ))
                            .font(.system(size: 13))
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
                            zh: "复制 ⌘C 时刘海丝滑吸入确认；鼠标移至刘海展开卡片栏随手拖取，也可将文件/图片直接拖进刘海存入（非刘海屏自动切换为顶部悬浮胶囊）",
                            en: "Smooth inhale confirmation on ⌘C; hover the notch to open the card deck, or drop files/images into the notch to save (adapts to a top pill on external displays)",
                            ja: "⌘C コピー時にノッチへ滑らかに吸入確認。ホバーで履歴カードを展開し、ファイルや画像のドロップ保存にも対応（外部ディスプレイでは上部ピル表示）",
                            ko: "⌘C 복사 시 노치 흡입 확인, 노치 호버 시 카드 데크가 펼쳐지며 파일·이미지 드롭 저장 지원 (외장 모니터에서는 상단 캡슐로 자동 전환)",
                            es: "Confirmación fluida al copiar con ⌘C; pasa el cursor por el notch para desplegar tarjetas o suelta archivos en él (cápsula superior en pantallas externas)"
                        ))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    cardDivider
                    settingsToggleRow(
                        title: L10n.pick(zh: "复制新内容时菜单栏轻闪烁确认", en: "Subtle menu bar pulse on new copy", ja: "コピー時にメニューバーアイコンを軽く点滅", ko: "새 항목 복사 시 메뉴 막대 아이콘 깜빡임", es: "Destello sutil en la barra al copiar"),
                        isOn: Binding(
                            get: { appState.preferences.showMenuBarCapturePulse },
                            set: { val in appState.updatePreferences { $0.showMenuBarCapturePulse = val } }
                        )
                    )
                    cardDivider
                    settingsToggleRow(
                        title: L10n.pick(zh: "开机自动启动 HoldV", en: "Launch HoldV at login", ja: "ログイン時に HoldV を自動起動", ko: "로그인 시 HoldV 자동 실행", es: "Iniciar HoldV al encender el Mac"),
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
            SettingsCard(title: L10n.pick(zh: "软件更新", en: "Software Updates", ja: "ソフトウェアアップデート", ko: "소프트웨어 업데이트", es: "Actualizaciones")) {
                VStack(spacing: 0) {
                    settingsToggleRow(
                        title: L10n.pick(zh: "自动检查 GitHub 新版本（每 24 小时）", en: "Automatically check GitHub Releases (every 24h)", ja: "GitHub Releases を自動確認（24時間ごと）", ko: "GitHub 릴리스 자동 확인 (24시간마다)", es: "Buscar actualizaciones en GitHub cada 24 h"),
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
                            Text(L10n.pick(
                                zh: "发现新版本 v\(release.version.normalizedString)（当前 v\(appState.updateService.currentVersionString)）",
                                en: "New version v\(release.version.normalizedString) available (current v\(appState.updateService.currentVersionString))",
                                ja: "新バージョン v\(release.version.normalizedString) あり（現在 v\(appState.updateService.currentVersionString)）",
                                ko: "새 버전 v\(release.version.normalizedString) 사용 가능 (현재 v\(appState.updateService.currentVersionString))",
                                es: "Nueva versión v\(release.version.normalizedString) disponible (actual v\(appState.updateService.currentVersionString))"
                            ))
                                .font(.system(size: 12))
                                .foregroundStyle(.primary)
                        } else {
                            Text(L10n.pick(
                                zh: "当前版本 v\(appState.updateService.currentVersionString) · 通过 GitHub Releases 校验签名更新",
                                en: "Version v\(appState.updateService.currentVersionString) · Verified signed updates via GitHub Releases",
                                ja: "現在のバージョン v\(appState.updateService.currentVersionString) · GitHub Releases で署名検証済み更新",
                                ko: "현재 버전 v\(appState.updateService.currentVersionString) · GitHub 릴리스 서명 검증 업데이트",
                                es: "Versión v\(appState.updateService.currentVersionString) · Actualizaciones firmadas desde GitHub Releases"
                            ))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(
                            appState.updateService.availableRelease != nil
                                ? L10n.pick(zh: "查看更新…", en: "View Update…", ja: "詳細を見る…", ko: "업데이트 보기…", es: "Ver actualización…")
                                : L10n.pick(zh: "检查更新", en: "Check Now", ja: "今すぐ確認", ko: "업데이트 확인", es: "Buscar ahora")
                        ) {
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
                            Text(L10n.pick(zh: "推荐", en: "Recommended", ja: "推奨", ko: "권장", es: "Recomendado"))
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
                        .fixedSize(horizontal: false, vertical: true)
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

    private var maxCountOptions: [(String, Int)] {
        [
            (L10n.pick(zh: "200 条", en: "200 items", ja: "200 件", ko: "200개", es: "200 elementos"), 200),
            (L10n.pick(zh: "500 条", en: "500 items", ja: "500 件", ko: "500개", es: "500 elementos"), 500),
            (L10n.pick(zh: "1,000 条（推荐）", en: "1,000 items (Recommended)", ja: "1,000 件（推奨）", ko: "1,000개 (권장)", es: "1,000 (Recomendado)"), 1000),
            (L10n.pick(zh: "5,000 条", en: "5,000 items", ja: "5,000 件", ko: "5,000개", es: "5,000 elementos"), 5000),
            (L10n.pick(zh: "无限制", en: "Unlimited", ja: "無制限", ko: "무제한", es: "Sin límite"), 0)
        ]
    }

    private var retentionOptions: [(String, Int)] {
        [
            (L10n.pick(zh: "永不自动过期", en: "Keep forever", ja: "自動削除しない", ko: "자동 만료 안 함", es: "Conservar siempre"), 0),
            (L10n.pick(zh: "保留最近 7 天", en: "Keep last 7 days", ja: "直近 7 日間を保持", ko: "최근 7일 유지", es: "Últimos 7 días"), 7),
            (L10n.pick(zh: "保留最近 30 天", en: "Keep last 30 days", ja: "直近 30 日間を保持", ko: "최근 30일 유지", es: "Últimos 30 días"), 30),
            (L10n.pick(zh: "保留最近 90 天", en: "Keep last 90 days", ja: "直近 90 日間を保持", ko: "최근 90일 유지", es: "Últimos 90 días"), 90)
        ]
    }

    var body: some View {
        let _ = appState.languageRevision
        let countUnit = L10n.pick(zh: "条", en: "", ja: "件", ko: "개", es: "")
        VStack(spacing: 14) {
            // 3 Metric Stat Cards
            HStack(spacing: 10) {
                statTile(
                    title: L10n.pick(zh: "总记录条数", en: "Total Items", ja: "総履歴数", ko: "전체 항목", es: "Total de elementos"),
                    value: "\(appState.storageStats.totalCount)",
                    unit: countUnit,
                    tint: .blue
                )
                statTile(
                    title: L10n.pick(zh: "置顶收藏", en: "Pinned", ja: "ピン留め", ko: "고정됨", es: "Fijados"),
                    value: "\(appState.storageStats.pinnedCount)",
                    unit: countUnit,
                    tint: .orange
                )
                statTile(
                    title: L10n.pick(zh: "磁盘占用", en: "Disk Usage", ja: "ディスク使用量", ko: "디스크 사용량", es: "Uso de disco"),
                    value: ByteCountFormatter.string(fromByteCount: appState.storageStats.totalDiskBytes, countStyle: .file),
                    unit: "",
                    tint: .purple
                )
            }

            SettingsCard(title: L10n.pick(zh: "保留策略", en: "Retention", ja: "保存ポリシー", ko: "보관 정책", es: "Retención")) {
                VStack(spacing: 0) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.pick(zh: "最大历史条数", en: "Maximum History Size", ja: "履歴の最大保存数", ko: "최대 기록 수", es: "Límite del historial"))
                                .font(.system(size: 13))
                            Text(L10n.pick(zh: "置顶收藏永久保留，不计入上限", en: "Pinned items are never pruned and don't count toward the limit", ja: "ピン留め項目は常に保持され、上限にカウントされません", ko: "고정 항목은 영구 보관되며 한도에 포함되지 않습니다", es: "Los elementos fijados nunca se eliminan ni cuentan para el límite"))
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
                        .frame(width: 178)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    cardDivider

                    HStack {
                        Text(L10n.pick(zh: "自动清理过期未置顶记录", en: "Auto-clean expired unpinned items", ja: "期限切れの未ピン留め項目を自動削除", ko: "만료된 미고정 기록 자동 정리", es: "Limpiar elementos expirados sin fijar"))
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
                        .frame(width: 178)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }

            SettingsCard(title: L10n.pick(zh: "离线内容搜索（图片 / 视频 / 文档）", en: "Offline Content Search (Images / Videos / Docs)", ja: "オフライン内容検索（画像・動画・書類）", ko: "오프라인 콘텐츠 검색 (이미지 / 비디오 / 문서)", es: "Búsqueda sin conexión (Imágenes / Videos / Docs)")) {
                VStack(alignment: .leading, spacing: 0) {
                    settingsToggleRow(
                        title: L10n.pick(zh: "自动识别图片文字、物体场景与视频关键帧", en: "Automatically index image OCR, visual scenes & video frames", ja: "画像内テキスト・シーン・動画フレームを自動認識", ko: "이미지 텍스트, 장면 및 비디오 프레임 자동 인덱싱", es: "Indexar automáticamente OCR de imágenes, escenas y videos"),
                        isOn: Binding(
                            get: { appState.preferences.enableMediaContentIndexing },
                            set: { val in appState.updatePreferences { $0.enableMediaContentIndexing = val } }
                        )
                    )
                    Text(L10n.pick(
                        zh: "基于 Apple Vision 原生 Neural Engine 后台离线运行，支持中英文 OCR、二维码、常见物体场景及 Word/Excel/PPT/PDF 正文直搜，绝不联网。",
                        en: "Runs completely offline using Apple Vision on your Mac's Neural Engine — search text inside images, QR codes, scenes, and Word/Excel/PPT/PDF files.",
                        ja: "Apple Vision と Neural Engine で完全オフライン動作。画像内テキスト・QR・シーン・Word/Excel/PPT/PDF 本文を検索できます。",
                        ko: "Apple Vision과 Neural Engine으로 완전 오프라인 실행. 이미지 텍스트, QR 코드, 장면 및 Word/Excel/PPT/PDF 내용을 검색합니다.",
                        es: "Funciona 100% sin conexión con Apple Vision y Neural Engine para buscar OCR, códigos QR, escenas y documentos Word/Excel/PPT/PDF."
                    ))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)

                    cardDivider

                    HStack(spacing: 10) {
                        if let indexer = appState.contentIndexer, indexer.isIndexing {
                            ProgressView()
                                .controlSize(.small)
                            let remaining = indexer.pendingCount + 1
                            Text(L10n.pick(
                                zh: "后台静默索引中（剩余 \(remaining) 项）…",
                                en: "Indexing in background (\(remaining) remaining)…",
                                ja: "バックグラウンドでインデックス中（残り \(remaining) 件）…",
                                ko: "백그라운드 인덱싱 중 (\(remaining)개 남음)…",
                                es: "Indexando en segundo plano (\(remaining) restantes)…"
                            ))
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            let indexed = appState.indexedMediaCount
                            Text(L10n.pick(
                                zh: "已为 \(indexed) 条图片 / 视频 / 文档建立本地内容索引",
                                en: "\(indexed) images, videos, and documents indexed locally",
                                ja: "\(indexed) 件の画像・動画・書類をローカルインデックス済み",
                                ko: "\(indexed)개의 이미지/비디오/문서가 로컬 인덱싱됨",
                                es: "\(indexed) imágenes, videos y documentos indexados localmente"
                            ))
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button(L10n.pick(zh: "重新索引", en: "Re-index", ja: "再インデックス", ko: "다시 인덱싱", es: "Reindexar")) {
                            appState.reindexAllMediaContent()
                        }
                        .controlSize(.small)
                        .disabled(!appState.preferences.enableMediaContentIndexing)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }

            SettingsCard(title: L10n.pick(zh: "本地数据管理", en: "Local Data", ja: "ローカルデータ管理", ko: "로컬 데이터 관리", es: "Datos locales")) {
                HStack(spacing: 10) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([appState.repository.baseDirectoryURL])
                    } label: {
                        Label(L10n.pick(zh: "在访达中打开数据目录", en: "Reveal Data Folder in Finder", ja: "Finder でデータフォルダを開く", ko: "Finder에서 데이터 폴더 열기", es: "Mostrar carpeta de datos en Finder"), systemImage: "folder")
                            .font(.system(size: 12.5))
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button(role: .destructive) {
                        confirmClear = true
                    } label: {
                        Label(L10n.pick(zh: "清空未置顶历史", en: "Clear Unpinned History", ja: "未ピン留め履歴を削除", ko: "미고정 기록 지우기", es: "Borrar historial sin fijar"), systemImage: "trash")
                            .font(.system(size: 12.5))
                    }
                    .buttonStyle(.bordered)
                    .disabled(appState.allItems.allSatisfy(\.isPinned))
                }
                .padding(14)
            }
        }
        .confirmationDialog(
            L10n.pick(
                zh: "确定清空未置顶的剪贴板历史？",
                en: "Clear all unpinned clipboard history?",
                ja: "ピン留め以外のクリップボード履歴を削除しますか？",
                ko: "고정되지 않은 클립보드 기록을 모두 지울까요?",
                es: "¿Borrar todo el historial sin fijar?"
            ),
            isPresented: $confirmClear
        ) {
            Button(L10n.pick(zh: "清空未置顶历史", en: "Clear Unpinned History", ja: "未ピン留め履歴を削除", ko: "미고정 기록 지우기", es: "Borrar historial sin fijar"), role: .destructive) {
                appState.clearUnpinnedHistory()
            }
            Button(L10n.pick(zh: "取消", en: "Cancel", ja: "キャンセル", ko: "취소", es: "Cancelar"), role: .cancel) {}
        } message: {
            Text(L10n.pick(
                zh: "你置顶收藏的 \(appState.pinnedCount) 条常用内容将被完好保留。",
                en: "Your \(appState.pinnedCount) pinned items will remain untouched.",
                ja: "ピン留めされた \(appState.pinnedCount) 件の項目はそのまま保持されます。",
                ko: "고정된 \(appState.pinnedCount)개 항목은 안전하게 유지됩니다.",
                es: "Tus \(appState.pinnedCount) elementos fijados permanecerán intactos."
            ))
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
        let _ = appState.languageRevision
        VStack(spacing: 14) {
            // Hero Accessibility Permission Card
            SettingsCard(title: L10n.pick(zh: "辅助功能权限", en: "Accessibility Permission", ja: "アクセシビリティ権限", ko: "손쉬운 사용 권한", es: "Permiso de Accesibilidad")) {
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
                        Text(
                            appState.isAccessibilityTrusted
                                ? L10n.pick(zh: "已授权 · 辅助功能运行正常", en: "Granted · Accessibility Active", ja: "許可済み・アクセシビリティ正常動作", ko: "허용됨 · 손쉬운 사용 정상 작동", es: "Concedido · Accesibilidad activa")
                                : L10n.pick(zh: "需要开启辅助功能权限", en: "Accessibility Permission Required", ja: "アクセシビリティ権限が必要です", ko: "손쉬운 사용 권한이 필요합니다", es: "Se requiere permiso de Accesibilidad")
                        )
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(
                            appState.isAccessibilityTrusted
                                ? L10n.pick(
                                    zh: "HoldV 已启用长按 ⌘V 接替、光标定位与自动粘贴功能。",
                                    en: "Hold ⌘V takeover, caret positioning, and auto-paste are active.",
                                    ja: "⌘V 長押し連携・カーソル位置検出・自動ペーストが有効です。",
                                    ko: "⌘V 길게 누르기, 커서 위치 감지, 자동 붙여넣기가 활성화되어 있습니다.",
                                    es: "El atajo ⌘V, la posición del cursor y el pegado automático están activos."
                                )
                                : L10n.pick(
                                    zh: "HoldV 依赖辅助功能才能正常运行，点击右侧前往开启权限。",
                                    en: "HoldV requires Accessibility permission to work. Click Enable to set it up.",
                                    ja: "HoldV の動作にはアクセシビリティ権限が必要です。右のボタンから有効にしてください。",
                                    ko: "HoldV는 손쉬운 사용 권한이 필요합니다. 오른쪽 버튼을 눌러 권한을 켜세요.",
                                    es: "HoldV necesita Accesibilidad para funcionar. Haz clic en Activar para configurarlo."
                                )
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 6) {
                        if !appState.isAccessibilityTrusted {
                            Button(L10n.pick(zh: "前往开启", en: "Enable", ja: "設定を開く", ko: "권한 켜기", es: "Activar")) {
                                appState.beginAccessibilityOnboarding()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        Button(L10n.pick(zh: "刷新状态", en: "Refresh", ja: "再確認", ko: "새로고침", es: "Actualizar")) {
                            appState.refreshAccessibilityStatus()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(14)
            }

            // Sensitive Content Shield
            SettingsCard(title: L10n.pick(zh: "敏感内容自动屏蔽", en: "Sensitive Content Protection", ja: "機密情報の自動保護", ko: "민감한 정보 자동 보호", es: "Protección de contenido sensible")) {
                VStack(alignment: .leading, spacing: 6) {
                    settingsToggleRow(
                        title: L10n.pick(zh: "自动跳过密码与临时标记内容", en: "Ignore concealed & transient pasteboard items", ja: "パスワードや一時的なコピーを自動でスキップ", ko: "암호 및 임시 표시 항목 자동 건너뛰기", es: "Ignorar contraseñas y elementos temporales"),
                        isOn: Binding(
                            get: { appState.preferences.ignoreConcealedPasteboard },
                            set: { val in appState.updatePreferences { $0.ignoreConcealedPasteboard = val } }
                        )
                    )
                    Text(L10n.pick(
                        zh: "自动识别并跳过包含 org.nspasteboard.ConcealedType、TransientType 等行业隐私标准的剪贴板数据。",
                        en: "Automatically skips clipboard entries marked with org.nspasteboard.ConcealedType or TransientType.",
                        ja: "org.nspasteboard.ConcealedType や TransientType が付与された機密データを自動的に除外します。",
                        ko: "org.nspasteboard.ConcealedType, TransientType 등 표준 개인정보 마커가 있는 항목을 자동으로 건너뜁니다.",
                        es: "Omite automáticamente los elementos marcados con org.nspasteboard.ConcealedType o TransientType."
                    ))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)

                    cardDivider

                    settingsToggleRow(
                        title: L10n.pick(zh: "敏感凭证自动打码显示（API Key / Token / 验证码）", en: "Mask API keys, tokens & verification codes", ja: "API キー・トークン・認証コードを自動マスク表示", ko: "API 키 / 토큰 / 인증번호 자동 가리기", es: "Ocultar claves API, tokens y códigos de verificación"),
                        isOn: Binding(
                            get: { appState.preferences.maskSensitiveTokens },
                            set: { val in appState.updatePreferences { $0.maskSensitiveTokens = val } }
                        )
                    )
                    Text(L10n.pick(
                        zh: "在历史列表与侧边预览中默认遮罩显示密钥和验证码，点击粘贴时仍自动还原为完整原文。",
                        en: "Hides secrets and OTP codes in the list and Quick Peek, while still pasting the exact original text.",
                        ja: "リストやプレビューでは機密情報や認証コードを伏せ字表示し、ペースト時は元のテキストをそのまま入力します。",
                        ko: "목록과 미리보기에서는 키와 인증번호를 가려 표시하며, 붙여넣을 때는 원본 텍스트를 그대로 입력합니다.",
                        es: "Oculta claves y códigos en la lista y vista rápida, pero pega el texto original completo al confirmar."
                    ))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                }
            }

            // Ignored Applications
            SettingsCard(title: L10n.pick(zh: "忽略以下应用的复制内容", en: "Ignored Applications", ja: "記録しないアプリ", ko: "무시할 앱", es: "Aplicaciones ignoradas")) {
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
                            .buttonStyle(.plain)
                            .help(L10n.pick(zh: "移除此应用", en: "Remove app", ja: "このアプリを削除", ko: "이 앱 제거", es: "Quitar aplicación"))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }

                    cardDivider

                    HStack {
                        Button {
                            pickIgnoredApplication()
                        } label: {
                            Label(L10n.pick(zh: "添加忽略应用…", en: "Add App…", ja: "アプリを追加…", ko: "무시할 앱 추가…", es: "Añadir aplicación…"), systemImage: "plus")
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
        panel.title = L10n.pick(
            zh: "选择要忽略的应用程序",
            en: "Choose an Application to Ignore",
            ja: "除外するアプリケーションを選択",
            ko: "무시할 앱 선택",
            es: "Selecciona una aplicación para ignorar"
        )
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
