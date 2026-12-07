import AppKit
import HoldVCore
import Foundation
import os

@main
enum HoldVMain {
    static func main() {
        let app = NSApplication.shared
        // Run cleanly as a menu-bar accessory with zero Dock clutter.
        app.setActivationPolicy(.accessory)

        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "com.holdv.app", category: "Lifecycle")

    private var appState: AppState?
    private var monitor: PasteboardMonitor?
    private var commandVInterceptor: CommandVInterceptor?
    private var panelController: FloatingPanelController?
    private var notchIslandController: NotchIslandController?
    private var menuBarController: MenuBarController?
    private var settingsController: SettingsWindowController?
    private var updateWindowController: UpdateWindowController?
    private let accessibilityGuide = AccessibilityGuideController()
    private let toastHUD = ToastHUDController()
    private var accessibilityObserver: NSObjectProtocol?
    private var hasStartedCoreServices = false
    private var hasScheduledAutoUpdateCheck = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let baseDir = ClipboardRepository.defaultBaseDirectory()
            let repository = try ClipboardRepository(baseDirectoryURL: baseDir)
            try repository.collectGarbage()

            let state = AppState(repository: repository)
            self.appState = state

            let panel = FloatingPanelController(appState: state)
            self.panelController = panel

            let notchIsland = NotchIslandController(appState: state)
            notchIsland.onRequestOpenFullPanel = { [weak panel] in
                panel?.toggle(anchoredTo: nil)
            }
            notchIsland.isPopupOpenProvider = { [weak panel] in
                panel?.isVisible ?? false
            }
            self.notchIslandController = notchIsland

            panel.onWillShow = { [weak notchIsland] in
                notchIsland?.collapseImmediatelyIfOpen()
            }

            let settings = SettingsWindowController(appState: state)
            self.settingsController = settings

            let updateWindow = UpdateWindowController(updateService: state.updateService)
            self.updateWindowController = updateWindow

            let menuBar = MenuBarController(
                appState: state,
                onToggleAtRect: { [weak self, weak panel] rect in
                    guard AccessibilityService.isTrusted else {
                        self?.presentAccessibilitySetup()
                        return
                    }
                    panel?.toggle(anchoredTo: rect)
                },
                onShowQuickGuide: { [weak self] in
                    self?.presentQuickGuide(isRevisit: true)
                },
                onCheckForUpdates: { [weak state] in
                    state?.openUpdateChecker()
                },
                onOpenSettings: { [weak settings] in settings?.show() }
            )
            self.menuBarController = menuBar

            let pasteMonitor = PasteboardMonitor(
                preferencesProvider: { [weak state] in state?.preferences ?? AppPreferences() },
                onCapture: { [weak state] event in state?.handleCapturedEvent(event) }
            )
            self.monitor = pasteMonitor

            let cmdV = CommandVInterceptor(
                preferencesProvider: { [weak state] in state?.preferences ?? AppPreferences() },
                panelContextProvider: { [weak panel] in panel?.commandVContext ?? .closed },
                onTriggerOpenPopup: { [weak panel] in panel?.handleCommandVOpenPopup() },
                onCycleNextItem: { [weak panel] in panel?.handleCommandVCycleNext() }
            )
            self.commandVInterceptor = cmdV

            // Wire callbacks
            state.onDismissPanel = { [weak panel] style, completion in
                panel?.dismiss(style: style, completion: completion)
            }
            state.onAcknowledgeSelfWrite = { [weak pasteMonitor] in
                pasteMonitor?.acknowledgeSelfWrite()
            }
            state.onCommandVConfigOrTrustChanged = { [weak cmdV, weak state] in
                let active = cmdV?.syncWithEnvironment() ?? false
                state?.isCommandVInterceptorActive = active
            }
            state.onPauseStateChanged = { [weak pasteMonitor, weak menuBar] paused in
                pasteMonitor?.isPaused = paused
                menuBar?.updateIcon(pulsing: false)
            }
            state.onNewCapturePulse = { [weak menuBar] in
                menuBar?.triggerCapturePulse()
            }
            state.onItemCaptured = { [weak notchIsland] item in
                notchIsland?.showInhaleConfirmation(for: item)
            }
            state.onNotchIslandPreferenceChanged = { [weak notchIsland] enabled in
                notchIsland?.setEnabled(enabled && AccessibilityService.isTrusted)
            }
            state.onOpenSettings = { [weak settings] in
                settings?.show()
            }
            state.onOpenUpdateWindow = { [weak updateWindow] in
                updateWindow?.show()
            }
            state.onPresentAccessibilityGuide = { [weak self] in
                self?.presentAccessibilitySetup()
            }
            state.onPresentQuickGuide = { [weak self] in
                self?.presentQuickGuide(isRevisit: true)
            }
            state.onAccessibilityRevoked = { [weak self] in
                self?.suspendCoreServicesAndRequireAccessibility()
            }
            state.onLanguageChanged = { [weak self, weak menuBar, weak settings, weak updateWindow] in
                menuBar?.updateIcon(pulsing: false)
                settings?.refreshWindowTitle()
                updateWindow?.refreshWindowTitle()
                self?.accessibilityGuide.refreshLanguage()
            }
            state.onShowToast = { [weak self] message, symbol in
                self?.toastHUD.show(message: message, symbol: symbol)
            }

            // Listen system-wide for Accessibility permission changes so granting activates HoldV instantly
            // and revoking cleanly suspends core services without leaving a broken half-working state.
            accessibilityObserver = DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name("com.apple.accessibility.api"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        self?.syncAccessibilityLifecycle()
                    }
                }
            }

            if AccessibilityService.isTrusted {
                let completedBefore = state.preferencesStore.hasCompletedOnboarding
                activateCoreServicesIfTrusted(showReadyToast: completedBefore)
                if !completedBefore {
                    presentQuickGuide(isRevisit: false)
                }
                logger.info("HoldV launched cleanly (trusted=true, onboarded=\(completedBefore))")
            } else {
                // No degraded fallback mode: guide the user straight through required Accessibility setup.
                state.isAccessibilityTrusted = false
                state.isCommandVInterceptorActive = false
                menuBar.updateIcon(pulsing: false)
                presentAccessibilitySetup()
                logger.info("HoldV awaiting required Accessibility permission")
            }
        } catch {
            logger.fault("Fatal startup failure: \(error.localizedDescription, privacy: .public)")
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = L10n.pick(
                zh: "HoldV 启动失败",
                en: "HoldV Failed to Launch",
                ja: "HoldV を起動できませんでした",
                ko: "HoldV 시작 실패",
                es: "Error al iniciar HoldV"
            )
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let accessibilityObserver {
            DistributedNotificationCenter.default().removeObserver(accessibilityObserver)
        }
        accessibilityGuide.dismissAll()
        notchIslandController?.stop()
        appState?.stopBackgroundServices()
        commandVInterceptor?.stop()
        monitor?.stop()
        try? appState?.repository.collectGarbage()
    }

    // MARK: - Required Accessibility Lifecycle Gate

    private func syncAccessibilityLifecycle() {
        let trusted = AccessibilityService.isTrusted
        if trusted {
            if !hasStartedCoreServices {
                let alreadyOnboarded = appState?.preferencesStore.hasCompletedOnboarding ?? true
                activateCoreServicesIfTrusted(showReadyToast: alreadyOnboarded)
            } else {
                appState?.refreshAccessibilityStatus()
                menuBarController?.updateIcon(pulsing: false)
            }
        } else {
            if hasStartedCoreServices {
                suspendCoreServicesAndRequireAccessibility()
            } else {
                appState?.isAccessibilityTrusted = false
                appState?.isCommandVInterceptorActive = false
                menuBarController?.updateIcon(pulsing: false)
            }
        }
    }

    private func activateCoreServicesIfTrusted(showReadyToast: Bool) {
        guard AccessibilityService.isTrusted, let state = appState else { return }

        state.isAccessibilityTrusted = true
        if !hasStartedCoreServices {
            hasStartedCoreServices = true
            monitor?.start()
            let cmdVActive = commandVInterceptor?.syncWithEnvironment() ?? false
            state.isCommandVInterceptorActive = cmdVActive
            notchIslandController?.setEnabled(state.preferences.enableNotchIsland)
            menuBarController?.updateIcon(pulsing: false)

            // Pre-warm both floating panels & top-page thumbnails silently so the very first Hold ⌘V has zero jank
            Task { @MainActor [weak panelController] in
                try? await Task.sleep(for: .milliseconds(300))
                panelController?.prewarm()
            }

            // Quietly backfill Vision OCR / Scene / Video / Document content indexes after launch settles
            Task { @MainActor [weak state] in
                try? await Task.sleep(for: .milliseconds(1000))
                state?.startBackgroundContentBackfill()
            }

            // Quietly check GitHub Releases once per 24h after startup settles (never interrupts typing)
            if !hasScheduledAutoUpdateCheck {
                hasScheduledAutoUpdateCheck = true
                Task { @MainActor [weak self, weak state] in
                    try? await Task.sleep(for: .seconds(8))
                    guard let self, let state else { return }
                    state.updateService.checkAutomaticallyIfNeeded(enabled: state.preferences.autoCheckForUpdates) { [weak self] release in
                        self?.toastHUD.show(
                            message: L10n.pick(
                                zh: "发现新版本 v\(release.version.normalizedString) · 可在菜单栏或设置中更新",
                                en: "New version v\(release.version.normalizedString) available · Update from Menu Bar or Settings",
                                ja: "新バージョン v\(release.version.normalizedString) があります · メニューバーまたは設定から更新できます",
                                ko: "새 버전 v\(release.version.normalizedString) 사용 가능 · 메뉴 막대 또는 설정에서 업데이트",
                                es: "Nueva versión v\(release.version.normalizedString) disponible · Actualiza desde la barra o Ajustes"
                            ),
                            symbol: "arrow.down.circle.fill"
                        )
                    }
                }
            }
        } else {
            let cmdVActive = commandVInterceptor?.syncWithEnvironment() ?? false
            state.isCommandVInterceptorActive = cmdVActive
            menuBarController?.updateIcon(pulsing: false)
        }

        if showReadyToast {
            showReadyToastForCurrentMode(state: state)
        }
    }

    private func suspendCoreServicesAndRequireAccessibility() {
        hasStartedCoreServices = false
        commandVInterceptor?.stop()
        monitor?.stop()
        notchIslandController?.setEnabled(false)
        appState?.stopBackgroundServices()
        panelController?.dismiss(immediately: true)
        appState?.isAccessibilityTrusted = false
        appState?.isCommandVInterceptorActive = false
        menuBarController?.updateIcon(pulsing: false)
        presentAccessibilitySetup()
    }

    private func presentAccessibilitySetup() {
        guard let state = appState else { return }
        panelController?.dismiss(immediately: true)

        accessibilityGuide.presentAccessibilityRequired(
            preferencesStore: state.preferencesStore,
            onAuthorized: { [weak self, weak state] in
                guard let self, let state else { return }
                let alreadyOnboarded = state.preferencesStore.hasCompletedOnboarding
                self.activateCoreServicesIfTrusted(showReadyToast: alreadyOnboarded)
            },
            onCompleteOnboarding: { [weak self, weak state] in
                guard let self, let state else { return }
                self.showReadyToastForCurrentMode(state: state)
            }
        )
    }

    private func presentQuickGuide(isRevisit: Bool) {
        guard let state = appState else { return }
        panelController?.dismiss(style: .smooth)

        accessibilityGuide.presentQuickGuide(
            preferencesStore: state.preferencesStore,
            isRevisit: isRevisit,
            onComplete: { [weak self, weak state] in
                guard let self, let state, !isRevisit else { return }
                self.showReadyToastForCurrentMode(state: state)
            }
        )
    }

    private func showReadyToastForCurrentMode(state: AppState) {
        let readyMsg: String
        switch state.preferences.commandVMode {
        case .longPress:
            readyMsg = L10n.pick(
                zh: "HoldV 已就绪 · 短按 ⌘V 秒贴，长按 ⌘V 呼出历史",
                en: "HoldV is ready · Tap ⌘V to paste, hold ⌘V for history",
                ja: "HoldV 準備完了 · 短押し ⌘V でペースト、長押しで履歴表示",
                ko: "HoldV 준비 완료 · ⌘V 짧게 눌러 붙여넣기, 길게 눌러 기록 열기",
                es: "HoldV listo · Toca ⌘V para pegar, mantén ⌘V para el historial"
            )
        case .alwaysOpen:
            readyMsg = L10n.pick(
                zh: "HoldV 已就绪 · 按 ⌘V 即可呼出剪贴板",
                en: "HoldV is ready · Press ⌘V to open clipboard history",
                ja: "HoldV 準備完了 · ⌘V でクリップボード履歴を開けます",
                ko: "HoldV 준비 완료 · ⌘V를 눌러 클립보드 열기",
                es: "HoldV listo · Pulsa ⌘V para abrir el portapapeles"
            )
        case .disabled:
            readyMsg = L10n.pick(
                zh: "HoldV 已就绪 · 点击菜单栏图标即可打开历史",
                en: "HoldV is ready · Click the menu bar icon to open history",
                ja: "HoldV 準備完了 · メニューバーアイコンから履歴を開けます",
                ko: "HoldV 준비 완료 · 메뉴 막대 아이콘을 클릭해 기록 열기",
                es: "HoldV listo · Haz clic en el icono de la barra de menús"
            )
        }
        toastHUD.show(message: readyMsg, symbol: "doc.on.clipboard")
    }
}
