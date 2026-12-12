import AppKit
import HoldVCore
import Foundation

/// Manages the native macOS menu bar icon:
/// - Left click opens the exact same compact frosted-glass list right below the icon.
/// - Right click opens an ultra-clean global quick menu (Open / Pause / Stealth / Settings / Quit).
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let appState: AppState
    private let onToggleAtRect: (NSRect?) -> Void
    private let onCheckForUpdates: () -> Void
    private let onOpenSettings: () -> Void
    private var pulseResetTask: Task<Void, Never>?

    init(
        appState: AppState,
        onToggleAtRect: @escaping (NSRect?) -> Void,
        onCheckForUpdates: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.appState = appState
        self.onToggleAtRect = onToggleAtRect
        self.onCheckForUpdates = onCheckForUpdates
        self.onOpenSettings = onOpenSettings
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        updateIcon(pulsing: false)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
    }

    func updateIcon(pulsing: Bool) {
        guard let button = statusItem.button else { return }
        if !appState.isAccessibilityTrusted {
            button.image = HoldVMenuBarIcon.image(for: .normal)
            button.appearsDisabled = true
            button.toolTip = L10n.pick(
                zh: "HoldV（需先开启辅助功能权限 · 点击查看指引）",
                en: "HoldV (Accessibility required · Click to set up)"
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
        if let primaryTask = appState.backgroundTasks.primaryNotchTask, primaryTask.phase.isRunning {
            let pct = primaryTask.formattedPercentage.map { " (\($0))" } ?? ""
            button.toolTip = L10n.pick(
                zh: "HoldV · \(primaryTask.kind.activeVerb)\(pct)：\(primaryTask.title)",
                en: "HoldV · \(primaryTask.kind.activeVerb)\(pct): \(primaryTask.title)"
            )
        } else {
            button.toolTip = appState.isPaused
                ? L10n.pick(
                    zh: "HoldV · 已暂停记录",
                    en: "HoldV · Paused"
                )
                : L10n.pick(
                    zh: "HoldV · 长按 ⌘V 唤出历史",
                    en: "HoldV · Hold ⌘V for history"
                )
        }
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

        let isRightClick = event.type == .rightMouseDown
            || event.type == .rightMouseUp
            || event.modifierFlags.contains(.control)

        if isRightClick {
            showContextMenu(from: sender)
        } else {
            onToggleAtRect(sender.window?.frame)
        }
    }

    private func makeMenuItem(
        title: String,
        symbol: String,
        action: Selector,
        keyEquivalent: String = "",
        state: NSControl.StateValue = .off
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.state = state
        item.target = self
        return item
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()

        // No degraded mode: when Accessibility isn't granted, only offer setup + quit.
        if !AccessibilityService.isTrusted {
            menu.addItem(makeMenuItem(
                title: L10n.pick(zh: "开启辅助功能权限…", en: "Enable Accessibility Permission…"),
                symbol: "hand.raised",
                action: #selector(handleOpenAccessibility)
            ))
            menu.addItem(.separator())
            menu.addItem(makeMenuItem(
                title: L10n.pick(zh: "退出 HoldV", en: "Quit HoldV"),
                symbol: "power",
                action: #selector(handleQuit),
                keyEquivalent: "q"
            ))

            presentContextMenu(menu, from: button)
            return
        }

        // Group 1 — Open (& active task/queue cleanup only when relevant)
        menu.addItem(makeMenuItem(
            title: L10n.pick(zh: "打开剪贴板历史", en: "Open Clipboard History"),
            symbol: "doc.on.clipboard",
            action: #selector(handleOpenFromMenu)
        ))

        if appState.backgroundTasks.hasRunningTasks {
            let running = appState.backgroundTasks.activeRunningCount
            menu.addItem(makeMenuItem(
                title: L10n.pick(
                    zh: "取消后台任务（\(running) 项）",
                    en: "Cancel Background Tasks (\(running))"
                ),
                symbol: "xmark.circle",
                action: #selector(handleCancelBackgroundTasks)
            ))
        }

        // Group 2 — Global Quick Switches
        menu.addItem(.separator())

        menu.addItem(makeMenuItem(
            title: appState.isPaused
                ? L10n.pick(zh: "恢复自动记录", en: "Resume Recording")
                : L10n.pick(zh: "暂停自动记录", en: "Pause Recording"),
            symbol: appState.isPaused ? "play.circle" : "pause.circle",
            action: #selector(handleTogglePause)
        ))

        menu.addItem(makeMenuItem(
            title: L10n.pick(zh: "投屏隐身", en: "Hide from Screen Sharing"),
            symbol: "eye.slash",
            action: #selector(handleToggleScreenSharingStealth),
            state: appState.preferences.hideFromScreenSharing ? .on : .off
        ))

        // Group 3 — App & Quit (update / upgrade surfaced strictly when actionable)
        menu.addItem(.separator())

        if let release = appState.updateService.availableRelease {
            menu.addItem(makeMenuItem(
                title: L10n.pick(
                    zh: "发现新版本 v\(release.version.normalizedString)…",
                    en: "Update Available (v\(release.version.normalizedString))…"
                ),
                symbol: "arrow.down.circle",
                action: #selector(handleCheckForUpdates)
            ))
        }

        menu.addItem(makeMenuItem(
            title: L10n.pick(zh: "偏好设置…", en: "Settings…"),
            symbol: "gearshape",
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        ))

        menu.addItem(makeMenuItem(
            title: L10n.pick(zh: "退出 HoldV", en: "Quit HoldV"),
            symbol: "power",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        ))

        presentContextMenu(menu, from: button)
    }

    private func presentContextMenu(_ menu: NSMenu, from button: NSStatusBarButton) {
        button.highlight(true)
        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: button.bounds.height + 5),
            in: button
        )
        button.highlight(false)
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

    @objc private func handleToggleScreenSharingStealth() {
        appState.toggleScreenSharingStealth()
    }

    @objc private func handleCancelBackgroundTasks() {
        appState.backgroundTasks.cancelAllRunning()
    }

    @objc private func handleOpenAccessibility() {
        appState.beginAccessibilityOnboarding()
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

    private static let normalImage = makeImage(state: .normal)
    private static let pulsingImage = makeImage(state: .pulsing)
    private static let pausedImage = makeImage(state: .paused)

    static func image(for state: State) -> NSImage {
        switch state {
        case .normal: return normalImage
        case .pulsing: return pulsingImage
        case .paused: return pausedImage
        }
    }

    private static func makeImage(state: State) -> NSImage {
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

        // 1. Right rear card
        ctx.saveGState()
        ctx.translateBy(x: pivot.x, y: pivot.y)
        ctx.rotate(by: -angle)
        ctx.setAlpha(rearAlpha)
        ctx.addPath(CGPath(roundedRect: local, cornerWidth: cardR, cornerHeight: cardR, transform: nil))
        ctx.setFillColor(ink)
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

        // 3. Left front card
        ctx.saveGState()
        ctx.translateBy(x: pivot.x, y: pivot.y)
        ctx.rotate(by: angle)
        ctx.addPath(CGPath(roundedRect: local, cornerWidth: cardR, cornerHeight: cardR, transform: nil))
        ctx.setFillColor(ink)
        ctx.fillPath()
        ctx.restoreGState()

        // 4. State-specific micro accent
        switch state {
        case .normal:
            break

        case .pulsing:
            let dotD: CGFloat = 2.2
            let dotRect = CGRect(x: 9.0 - dotD / 2, y: 14.5 - dotD / 2, width: dotD, height: dotD)
            ctx.setFillColor(ink)
            ctx.addEllipse(in: dotRect)
            ctx.fillPath()

        case .paused:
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
