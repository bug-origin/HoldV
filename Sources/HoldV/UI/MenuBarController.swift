import AppKit
import HoldVCore
import Foundation

/// Manages the native macOS menu bar icon:
/// - Left click opens the exact same compact frosted-glass list right below the icon.
/// - Right click opens the quick utility menu (Pause / Clear / Preferences / Quit).
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let appState: AppState
    private let onToggleAtRect: (NSRect?) -> Void
    private let onShowQuickGuide: () -> Void
    private let onCheckForUpdates: () -> Void
    private let onOpenSettings: () -> Void
    private var pulseResetTask: Task<Void, Never>?

    init(
        appState: AppState,
        onToggleAtRect: @escaping (NSRect?) -> Void,
        onShowQuickGuide: @escaping () -> Void,
        onCheckForUpdates: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.appState = appState
        self.onToggleAtRect = onToggleAtRect
        self.onShowQuickGuide = onShowQuickGuide
        self.onCheckForUpdates = onCheckForUpdates
        self.onOpenSettings = onOpenSettings
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        updateIcon(pulsing: false)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    func updateIcon(pulsing: Bool) {
        guard let button = statusItem.button else { return }
        if !appState.isAccessibilityTrusted {
            button.image = HoldVMenuBarIcon.image(for: .normal)
            button.appearsDisabled = true
            button.toolTip = L10n.pick(
                zh: "HoldV（需先开启辅助功能权限 · 点击查看指引）",
                en: "HoldV (Accessibility required · Click to set up)",
                ja: "HoldV（アクセシビリティ権限が必要・クリックでガイド表示）",
                ko: "HoldV (손쉬운 사용 권한 필요 · 클릭하여 설정)",
                es: "HoldV (requiere Accesibilidad · clic para configurar)"
            )
            return
        }

        let state: HoldVMenuBarIcon.State
        if appState.isPaused {
            state = .paused
        } else if pulsing {
            state = .pulsing
        } else {
            state = .normal
        }

        button.image = HoldVMenuBarIcon.image(for: state)
        button.appearsDisabled = appState.isPaused
        button.toolTip = appState.isPaused
            ? L10n.pick(
                zh: "HoldV（已暂停记录 · 点击查看历史，右键打开菜单）",
                en: "HoldV (Paused · Click for history, right-click for menu)",
                ja: "HoldV（一時停止中・クリックで履歴、右クリックでメニュー）",
                ko: "HoldV (일시 중지됨 · 클릭하여 기록, 오른쪽 클릭으로 메뉴)",
                es: "HoldV (En pausa · clic para historial, clic derecho para menú)"
            )
            : L10n.pick(
                zh: "HoldV（长按 ⌘V 或点击打开 · 右键菜单）",
                en: "HoldV (Hold ⌘V or click to open · Right-click for menu)",
                ja: "HoldV（⌘V 長押しまたはクリックで開く・右クリックでメニュー）",
                ko: "HoldV (⌘V 길게 누르거나 클릭하여 열기 · 오른쪽 클릭 메뉴)",
                es: "HoldV (Mantén ⌘V o haz clic para abrir · clic derecho menú)"
            )
    }

    func triggerCapturePulse() {
        guard !appState.isPaused else { return }
        pulseResetTask?.cancel()
        updateIcon(pulsing: true)
        pulseResetTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self else { return }
            self.updateIcon(pulsing: false)
        }
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            onToggleAtRect(sender.window?.frame)
            return
        }

        let isRightClick = event.type == .rightMouseUp
            || event.modifierFlags.contains(.control)

        if isRightClick {
            showContextMenu(from: sender)
        } else {
            onToggleAtRect(sender.window?.frame)
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()

        // No degraded mode: when Accessibility isn't granted, only offer setup + quit.
        if !AccessibilityService.isTrusted {
            let axItem = NSMenuItem(
                title: L10n.pick(
                    zh: "开启辅助功能权限…",
                    en: "Enable Accessibility Permission…",
                    ja: "アクセシビリティ権限を有効にする…",
                    ko: "손쉬운 사용 권한 켜기…",
                    es: "Activar permiso de Accesibilidad…"
                ),
                action: #selector(handleOpenAccessibility),
                keyEquivalent: ""
            )
            axItem.target = self
            menu.addItem(axItem)

            menu.addItem(.separator())

            let quitItem = NSMenuItem(
                title: L10n.pick(zh: "退出 HoldV", en: "Quit HoldV", ja: "HoldV を終了", ko: "HoldV 종료", es: "Salir de HoldV"),
                action: #selector(handleQuit),
                keyEquivalent: "q"
            )
            quitItem.target = self
            menu.addItem(quitItem)

            statusItem.menu = menu
            button.performClick(nil)
            statusItem.menu = nil
            return
        }

        let openItem = NSMenuItem(
            title: L10n.pick(
                zh: "打开剪贴板历史",
                en: "Open Clipboard History",
                ja: "クリップボード履歴を開く",
                ko: "클립보드 기록 열기",
                es: "Abrir historial del portapapeles"
            ),
            action: #selector(handleOpenFromMenu),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        let pauseItem = NSMenuItem(
            title: appState.isPaused
                ? L10n.pick(zh: "恢复自动记录", en: "Resume Recording", ja: "自動記録を再開", ko: "자동 기록 재개", es: "Reanudar registro")
                : L10n.pick(zh: "暂停自动记录", en: "Pause Recording", ja: "自動記録を一時停止", ko: "자동 기록 일시 중지", es: "Pausar registro"),
            action: #selector(handleTogglePause),
            keyEquivalent: ""
        )
        pauseItem.target = self
        menu.addItem(pauseItem)

        let notchItem = NSMenuItem(
            title: L10n.pick(
                zh: "刘海灵动岛剪贴板",
                en: "Notch Clipboard Island",
                ja: "ノッチ・ダイナミックアイランド",
                ko: "노치 다이나믹 아일랜드",
                es: "Isla de portapapeles (Notch)"
            ),
            action: #selector(handleToggleNotchIsland),
            keyEquivalent: ""
        )
        notchItem.state = appState.preferences.enableNotchIsland ? .on : .off
        notchItem.target = self
        menu.addItem(notchItem)

        menu.addItem(.separator())

        let clearItem = NSMenuItem(
            title: L10n.pick(
                zh: "清空未置顶历史",
                en: "Clear Unpinned History",
                ja: "ピン留め以外の履歴を削除",
                ko: "고정되지 않은 기록 지우기",
                es: "Borrar historial sin fijar"
            ),
            action: #selector(handleClearUnpinned),
            keyEquivalent: ""
        )
        clearItem.target = self
        clearItem.isEnabled = !appState.allItems.allSatisfy(\.isPinned)
        menu.addItem(clearItem)

        let guideItem = NSMenuItem(
            title: L10n.pick(
                zh: "使用引导与快捷键…",
                en: "Quick Guide & Shortcuts…",
                ja: "使い方とショートカット…",
                ko: "사용 가이드 및 단축키…",
                es: "Guía rápida y atajos…"
            ),
            action: #selector(handleShowQuickGuide),
            keyEquivalent: ""
        )
        guideItem.target = self
        menu.addItem(guideItem)

        let updateTitle: String = if let release = appState.updateService.availableRelease {
            L10n.pick(
                zh: "发现新版本 v\(release.version.normalizedString)…",
                en: "Update Available (v\(release.version.normalizedString))…",
                ja: "アップデートあり (v\(release.version.normalizedString))…",
                ko: "새 버전 v\(release.version.normalizedString) 업데이트…",
                es: "Actualización disponible (v\(release.version.normalizedString))…"
            )
        } else {
            L10n.pick(zh: "检查更新…", en: "Check for Updates…", ja: "アップデートを確認…", ko: "업데이트 확인…", es: "Buscar actualizaciones…")
        }
        let updateItem = NSMenuItem(
            title: updateTitle,
            action: #selector(handleCheckForUpdates),
            keyEquivalent: ""
        )
        updateItem.target = self
        menu.addItem(updateItem)

        let prefsItem = NSMenuItem(
            title: L10n.pick(zh: "偏好设置…", en: "Settings…", ja: "設定…", ko: "설정…", es: "Ajustes…"),
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        prefsItem.target = self
        menu.addItem(prefsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: L10n.pick(zh: "退出 HoldV", en: "Quit HoldV", ja: "HoldV を終了", ko: "HoldV 종료", es: "Salir de HoldV"),
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func handleShowQuickGuide() {
        onShowQuickGuide()
    }

    @objc private func handleCheckForUpdates() {
        onCheckForUpdates()
    }

    @objc private func handleOpenFromMenu() {
        onToggleAtRect(statusItem.button?.window?.frame)
    }

    @objc private func handleTogglePause() {
        appState.togglePaused()
    }

    @objc private func handleToggleNotchIsland() {
        appState.toggleNotchIsland()
    }

    @objc private func handleOpenAccessibility() {
        appState.beginAccessibilityOnboarding()
    }

    @objc private func handleClearUnpinned() {
        appState.clearUnpinnedHistory()
    }

    @objc private func handleOpenSettings() {
        onOpenSettings()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}

// MARK: - HoldV Custom Template Menu Bar Icon (Twin-Card V)

private enum HoldVMenuBarIcon {
    nonisolated enum State: Sendable {
        case normal
        case pulsing
        case paused
    }

    private static let normalImage = makeTemplateImage(state: .normal)
    private static let pulsingImage = makeTemplateImage(state: .pulsing)
    private static let pausedImage = makeTemplateImage(state: .paused)

    static func image(for state: State) -> NSImage {
        switch state {
        case .normal: normalImage
        case .pulsing: pulsingImage
        case .paused: pausedImage
        }
    }

    private static func makeTemplateImage(state: State) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            Self.drawMark(state: state, in: ctx, rect: rect)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "HoldV"
        return image
    }

    nonisolated private static func drawMark(state: State, in ctx: CGContext, rect: CGRect) {
        ctx.saveGState()
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let scale = min(rect.width, rect.height) / 18.0
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: scale, y: scale)

        let cardW: CGFloat = 4.5
        let cardH: CGFloat = 12.2
        let cardR: CGFloat = cardW / 2
        let angle: CGFloat = 0.375
        let pivot = CGPoint(x: 9.0, y: 5.15)
        let local = CGRect(x: -cardW / 2, y: -cardW / 2, width: cardW, height: cardH)
        let ink = CGColor(gray: 0, alpha: 1)

        ctx.beginTransparencyLayer(auxiliaryInfo: nil)

        let rearAlpha: CGFloat = switch state {
        case .pulsing: 1.0
        case .normal, .paused: 0.50
        }

        // 1. Right rear card (50% ink in resting/paused state; 100% ink on capture pulse)
        ctx.saveGState()
        ctx.translateBy(x: pivot.x, y: pivot.y)
        ctx.rotate(by: -angle)
        ctx.setFillColor(ink)
        ctx.setAlpha(rearAlpha)
        ctx.addPath(CGPath(roundedRect: local, cornerWidth: cardR, cornerHeight: cardR, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()

        // 2. Crisp transparent seam parting the two overlapping cards
        ctx.saveGState()
        ctx.translateBy(x: pivot.x, y: pivot.y)
        ctx.rotate(by: angle)
        ctx.setBlendMode(.clear)
        let seam: CGFloat = 0.90
        let seamRect = local.insetBy(dx: -seam, dy: -seam)
        ctx.addPath(CGPath(roundedRect: seamRect, cornerWidth: cardR + seam, cornerHeight: cardR + seam, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()

        // 3. Left front card (100% solid template ink)
        ctx.saveGState()
        ctx.translateBy(x: pivot.x, y: pivot.y)
        ctx.rotate(by: angle)
        ctx.setFillColor(ink)
        ctx.addPath(CGPath(roundedRect: local, cornerWidth: cardR, cornerHeight: cardR, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()

        // 4. State-specific micro accent
        switch state {
        case .normal:
            break

        case .pulsing:
            // Subtle capture dot crowning the V valley during the brief 650ms pulse
            let dotD: CGFloat = 2.2
            let dotRect = CGRect(x: 9.0 - dotD / 2, y: 14.5 - dotD / 2, width: dotD, height: dotD)
            ctx.setFillColor(ink)
            ctx.addEllipse(in: dotRect)
            ctx.fillPath()

        case .paused:
            // Clean diagonal pause slash with transparent knockout halo
            let start = CGPoint(x: 3.1, y: 14.7)
            let end = CGPoint(x: 14.9, y: 3.1)

            ctx.saveGState()
            ctx.setBlendMode(.clear)
            ctx.setLineCap(.round)
            ctx.setLineWidth(2.9)
            ctx.move(to: start)
            ctx.addLine(to: end)
            ctx.strokePath()
            ctx.restoreGState()

            ctx.saveGState()
            ctx.setStrokeColor(ink)
            ctx.setLineCap(.round)
            ctx.setLineWidth(1.45)
            ctx.move(to: start)
            ctx.addLine(to: end)
            ctx.strokePath()
            ctx.restoreGState()
        }

        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}
