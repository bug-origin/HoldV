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
    private var floatingActivityHUD: FloatingActivityHUDController?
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

            let activityHUD = FloatingActivityHUDController(appState: state)
            activityHUD.onRequestOpenMainPanel = { [weak panel] in
                panel?.toggle(anchoredTo: nil)
            }
            self.floatingActivityHUD = activityHUD

            panel.onWillShow = { [weak notchIsland] in
                notchIsland?.collapseImmediatelyIfOpen()
            }
            panel.onDidDismiss = { [weak notchIsland] in
                notchIsland?.restoreRestingPhaseIfNeeded()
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
                onCheckForUpdates: { [weak state] in
                    state?.openUpdateChecker()
                },
                onOpenSettings: { [weak settings] in settings?.show(section: nil) }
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
                onCopyKeystrokeObserved: { [weak pasteMonitor] in pasteMonitor?.nudgeFastCheck() },
                onTriggerOpenPopup: { [weak panel] in panel?.handleCommandVOpenPopup() },
                onOpenPopupAndCycleNext: { [weak panel] in panel?.handleCommandVOpenAndCycleNext() },
                onCycleNextItem: { [weak panel] in panel?.handleCommandVCycleNext() },
                onCyclePreviousItem: { [weak panel] in panel?.handleCommandVCyclePrevious() },
                onCommitCycle: { [weak panel] in panel?.handleCommandVCommitCycle() },
                onCancelCycle: { [weak panel] in panel?.handleCommandVCancelCycle() }
            )
            panel.onCommandVContextChanged = { [weak cmdV] ctx in
                cmdV?.updatePanelContext(ctx)
            }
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
            state.onNotchIslandPreferenceChanged = { [weak notchIsland, weak activityHUD] enabled in
                let allowed = enabled && AccessibilityService.isTrusted
                notchIsland?.setEnabled(allowed)
                activityHUD?.syncVisibility()
            }
            state.backgroundTasks.onTasksChanged = { [weak notchIsland, weak activityHUD, weak menuBar] in
                notchIsland?.updateBackgroundTasks()
                activityHUD?.syncVisibility()
                menuBar?.updateIcon(pulsing: false)
            }
            HoldVAppIconRenderer.syncApplicationIcon()
            state.onOpenSettings = { [weak settings] in
                settings?.show(section: nil)
            }
            state.onOpenSettingsSection = { [weak settings] section in
                settings?.show(section: section)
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
            state.onLanguageChanged = { [weak self, weak menuBar, weak settings, weak updateWindow, weak activityHUD] in
                menuBar?.updateIcon(pulsing: false)
                settings?.refreshWindowTitle()
                updateWindow?.refreshWindowTitle()
                activityHUD?.syncVisibility()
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
                en: "HoldV Failed to Launch"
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
        floatingActivityHUD?.stop()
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
            notchIslandController?.setEnabled(state.isNotchIslandEffectivelyEnabled)
            floatingActivityHUD?.syncVisibility()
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
                                en: "New version v\(release.version.normalizedString) available · Update from Menu Bar or Settings"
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
        floatingActivityHUD?.stop()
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
                en: "HoldV is ready · Tap ⌘V to paste, hold ⌘V for history"
            )
        case .alwaysOpen:
            readyMsg = L10n.pick(
                zh: "HoldV 已就绪 · 单按 ⌘V 正常粘贴，按住 ⌘ 连按 V 循环切换",
                en: "HoldV is ready · Tap ⌘V to paste, hold ⌘ + tap V to cycle"
            )
        case .disabled:
            readyMsg = L10n.pick(
                zh: "HoldV 已就绪 · 点击菜单栏图标即可打开历史",
                en: "HoldV is ready · Click the menu bar icon to open history"
            )
        }
        toastHUD.show(message: readyMsg, symbol: "doc.on.clipboard")
    }
}
