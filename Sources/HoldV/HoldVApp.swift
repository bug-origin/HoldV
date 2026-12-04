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
    private var hotkeyManager: GlobalHotkeyManager?
    private var commandVInterceptor: CommandVInterceptor?
    private var panelController: FloatingPanelController?
    private var menuBarController: MenuBarController?
    private var settingsController: SettingsWindowController?
    private let accessibilityGuide = AccessibilityGuideController()
    private let toastHUD = ToastHUDController()
    private var accessibilityObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let baseDir = ClipboardRepository.defaultBaseDirectory()
            let repository = try ClipboardRepository(baseDirectoryURL: baseDir)
            try repository.collectGarbage()

            let state = AppState(repository: repository)
            self.appState = state

            let panel = FloatingPanelController(appState: state)
            self.panelController = panel

            let settings = SettingsWindowController(appState: state)
            self.settingsController = settings

            let menuBar = MenuBarController(
                appState: state,
                onToggleAtRect: { [weak panel] rect in panel?.toggle(anchoredTo: rect) },
                onOpenSettings: { [weak settings] in settings?.show() }
            )
            self.menuBarController = menuBar

            let pasteMonitor = PasteboardMonitor(
                preferencesProvider: { [weak state] in state?.preferences ?? AppPreferences() },
                onCapture: { [weak state] event in state?.handleCapturedEvent(event) }
            )
            self.monitor = pasteMonitor

            let hotkeys = GlobalHotkeyManager()
            self.hotkeyManager = hotkeys

            let cmdV = CommandVInterceptor(
                preferencesProvider: { [weak state] in state?.preferences ?? AppPreferences() },
                panelContextProvider: { [weak panel] in panel?.commandVContext ?? .closed },
                onTriggerOpenPopup: { [weak panel] in panel?.handleCommandVOpenPopup() },
                onCycleNextItem: { [weak panel] in panel?.handleCommandVCycleNext() }
            )
            self.commandVInterceptor = cmdV

            // Wire callbacks
            state.onDismissPanel = { [weak panel] immediately in
                panel?.dismiss(immediately: immediately)
            }
            state.onAcknowledgeSelfWrite = { [weak pasteMonitor] in
                pasteMonitor?.acknowledgeSelfWrite()
            }
            state.onHotkeyChanged = { [weak hotkeys, weak panel, weak menuBar] newSpec in
                hotkeys?.register(newSpec) {
                    panel?.handleGlobalHotkeyTriggered()
                }
                menuBar?.updateIcon(pulsing: false)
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
            state.onOpenSettings = { [weak settings] in
                settings?.show()
            }
            state.onPresentAccessibilityGuide = { [weak self, weak state] in
                self?.accessibilityGuide.present {
                    state?.handleAccessibilityGranted()
                }
            }
            state.onShowToast = { [weak self] message, symbol in
                self?.toastHUD.show(message: message, symbol: symbol)
            }

            // Start monitoring, register global hotkey, and activate Cmd+V takeover if authorized
            pasteMonitor.start()
            hotkeys.register(state.preferences.toggleHotKey) { [weak panel] in
                panel?.handleGlobalHotkeyTriggered()
            }
            let cmdVActive = cmdV.syncWithEnvironment()
            state.isCommandVInterceptorActive = cmdVActive

            // Listen system-wide for Accessibility permission changes so toggling HoldV in System Settings
            // activates Cmd+V takeover & auto-paste immediately without restarting.
            accessibilityObserver = DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name("com.apple.accessibility.api"),
                object: nil,
                queue: .main
            ) { [weak state] _ in
                MainActor.assumeIsolated {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        state?.refreshAccessibilityStatus()
                    }
                }
            }

            let readyMsg: String
            if cmdVActive {
                switch state.preferences.commandVMode {
                case .longPress:
                    readyMsg = "HoldV 已就绪 · 短按 ⌘V 秒贴，长按 ⌘V 呼出历史"
                case .alwaysOpen:
                    readyMsg = "HoldV 已就绪 · 按 ⌘V 即可呼出剪贴板"
                case .disabled:
                    readyMsg = "HoldV 已就绪 · 按 \(state.preferences.toggleHotKey.displayString) 呼出"
                }
            } else {
                readyMsg = "HoldV 已就绪 · 按 \(state.preferences.toggleHotKey.displayString) 呼出（开启辅助功能可长按 ⌘V）"
            }

            toastHUD.show(message: readyMsg, symbol: "doc.on.clipboard")
            logger.info("HoldV launched cleanly (cmdVActive=\(cmdVActive))")
        } catch {
            logger.fault("Fatal startup failure: \(error.localizedDescription, privacy: .public)")
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "HoldV 启动失败"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let accessibilityObserver {
            DistributedNotificationCenter.default().removeObserver(accessibilityObserver)
        }
        accessibilityGuide.dismiss()
        commandVInterceptor?.stop()
        monitor?.stop()
        hotkeyManager?.teardown()
        try? appState?.repository.collectGarbage()
    }
}
