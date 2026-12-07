import AppKit
import Carbon.HIToolbox
import HoldVCore
import SwiftUI

/// Custom non-activating NSPanel that accepts keyboard input without stealing active application focus.
final class FloatingClipboardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) {}
}

/// Companion non-activating panel used automatically when pausing on long text/images/colors.
final class QuickPeekPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Companion non-activating panel docked directly below Quick Peek for Repeat Paste counts.
/// Accepts key focus cleanly so the user can type custom numbers without activating the app.
final class RepeatCountPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) {}
}

private struct QuickPeekHostView: View {
    @Bindable var appState: AppState

    var body: some View {
        Group {
            if let item = appState.selectedMatch?.item {
                QuickPeekView(appState: appState, item: item)
            } else {
                Color.clear.frame(width: 392, height: 316)
            }
        }
    }
}

final class FloatingPanelController: NSObject, NSWindowDelegate {
    static let panelWidth: CGFloat = 320
    private static let mainHalo = GlassSurfaceFactory.mainHaloInset
    static let peekSize = NSSize(width: 392, height: 316)
    private static let peekHalo = GlassSurfaceFactory.peekHaloInset
    static let repeatSize = NSSize(width: 392, height: 82)
    private static let repeatHalo = GlassSurfaceFactory.peekHaloInset

    private let appState: AppState
    private var panel: FloatingClipboardPanel?
    private var peekPanel: QuickPeekPanel?
    private var repeatPanel: RepeatCountPanel?

    private var localKeyMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalFlagsMonitor: Any?
    private var localMouseMoveMonitor: Any?
    private var globalMouseDownMonitor: Any?
    private var lastMousePositionWhenOpened: NSPoint?
    private var lastOpenedFlippedAbove = false
    private var lastPeekPlacedOnRight = true
    private var lastRepeatPlacedBelow = true
    private var panelAnimationGeneration: Int = 0
    private var peekAnimationGeneration: Int = 0
    private var repeatAnimationGeneration: Int = 0
    private var isDismissing: Bool = false
    private var isSuppressingChildVisibilityHooks: Bool = false

    // Hold-Command cycling state (Cmd+Tab-like muscle memory for Cmd+V)
    private var isCommandHeldForCycling = false
    private var didCycleWhileHoldingCommand = false
    private var lastDismissedAt: Date = .distantPast
    private var lastCommandVTapAt: Date?

    var onWillShow: (() -> Void)?

    var isVisible: Bool {
        (panel?.isVisible ?? false) && !isDismissing
    }

    var commandVContext: CommandVPanelContext {
        guard isVisible else { return .closed }
        if isCommandHeldForCycling {
            return .openHoldingCommand
        }
        return .openFreeBrowsing
    }

    init(appState: AppState) {
        self.appState = appState
        super.init()

        appState.onLayoutHeightMightChange = { [weak self] in
            self?.syncPanelHeight()
        }
        appState.onQuickPeekChanged = { [weak self] visible in
            guard let self, !self.isSuppressingChildVisibilityHooks else { return }
            self.setQuickPeekVisible(visible)
        }
        appState.onRepeatPanelChanged = { [weak self] visible in
            guard let self, !self.isSuppressingChildVisibilityHooks else { return }
            self.setRepeatPanelVisible(visible)
        }
        appState.onClassifyDropPoint = { [weak self] screenPoint in
            self?.classifyDropPoint(screenPoint) ?? .outside
        }
        appState.onDragOutsideChanged = { [weak self] isOutside in
            self?.setDragDimmed(isOutside)
        }
    }

    private func setDragDimmed(_ dimmed: Bool) {
        guard let panel, isVisible else { return }
        let targetAlpha: CGFloat = dimmed ? 0.34 : 1.0
        guard abs(panel.alphaValue - targetAlpha) > 0.01 else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().alphaValue = targetAlpha
        }
    }

    private func classifyDropPoint(_ screenPoint: NSPoint) -> PanelDropRegion {
        if let p = panel, p.isVisible {
            let cardFrame = p.frame.insetBy(dx: Self.mainHalo, dy: Self.mainHalo)
            if NSMouseInRect(screenPoint, cardFrame, false) {
                let searchBand = NSRect(
                    x: cardFrame.minX,
                    y: cardFrame.maxY - 46,
                    width: cardFrame.width,
                    height: 46
                )
                return NSMouseInRect(screenPoint, searchBand, false) ? .searchField : .insidePanel
            }
        }
        if let q = peekPanel, q.isVisible,
           NSMouseInRect(screenPoint, q.frame.insetBy(dx: Self.peekHalo, dy: Self.peekHalo), false) {
            return .insidePanel
        }
        if let r = repeatPanel, r.isVisible,
           NSMouseInRect(screenPoint, r.frame.insetBy(dx: Self.repeatHalo, dy: Self.repeatHalo), false) {
            return .insidePanel
        }
        return .outside
    }

    /// Silently constructs floating windows off-screen shortly after launch so the very first
    /// Hold `⌘V` and double `⌘V` invocations hit zero view-hierarchy allocation latency.
    func prewarm() {
        let main = ensurePanel()
        main.contentView?.layoutSubtreeIfNeeded()
        let peek = ensurePeekPanel()
        peek.contentView?.layoutSubtreeIfNeeded()
        let repeatWin = ensureRepeatPanel()
        repeatWin.contentView?.layoutSubtreeIfNeeded()
        appState.prewarmInitialAssets()
    }

    /// Triggered by CommandVInterceptor (long-press or always-open Cmd+V).
    func handleCommandVOpenPopup() {
        Haptics.tap(enabled: appState.preferences.playHapticFeedback)
        let cmdHeld = NSEvent.modifierFlags.contains(.command)
        show(anchoredTo: nil, holdingCommand: cmdHeld)
    }

    /// Triggered when user keeps holding Cmd after popup opened and taps V again.
    func handleCommandVCycleNext() {
        guard isVisible, isCommandHeldForCycling else { return }
        didCycleWhileHoldingCommand = true
        appState.isCyclingWithModifier = true
        appState.moveSelection(delta: 1, wrap: true)
    }

    /// Toggle anchored cleanly under a specific rect (e.g. menu bar icon left-click) or cursor.
    func toggle(anchoredTo anchorRect: NSRect? = nil) {
        if isVisible {
            dismiss(immediately: false)
        } else {
            // Avoid immediate reopen when mouseDown on the menu bar icon just dismissed the popover
            guard Date().timeIntervalSince(lastDismissedAt) > 0.22 else { return }
            show(anchoredTo: anchorRect, holdingCommand: false)
        }
    }

    func show(anchoredTo explicitAnchorRect: NSRect?, holdingCommand: Bool) {
        guard AccessibilityService.isTrusted else {
            appState.onAccessibilityRevoked?()
            return
        }
        onWillShow?()
        let panel = ensurePanel()
        appState.prepareForDisplay()

        isCommandHeldForCycling = holdingCommand
        didCycleWhileHoldingCommand = false
        lastCommandVTapAt = nil

        let cardSize = NSSize(width: Self.panelWidth, height: appState.preferredPanelHeight)
        let placement: (frame: NSRect, flippedAbove: Bool)
        if let explicitAnchorRect {
            placement = anchorNearRect(explicitAnchorRect, cardSize: cardSize, margin: 8)
        } else {
            placement = computeTargetFrame(cardSize: cardSize)
        }

        let windowFrame = placement.frame.insetBy(dx: -Self.mainHalo, dy: -Self.mainHalo)
        lastOpenedFlippedAbove = placement.flippedAbove
        let interruptingDismiss = isDismissing && panel.isVisible
        isDismissing = false
        panelAnimationGeneration &+= 1

        lastMousePositionWhenOpened = NSEvent.mouseLocation
        installEventMonitors()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !interruptingDismiss {
            panel.alphaValue = 0.0
        }
        panel.setFrame(windowFrame, display: false)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.makeKeyAndOrderFront(nil)

        if let misty = panel.contentView as? MistyGlassContainerView {
            misty.animateEnter(fromTop: !placement.flippedAbove, reduceMotion: reduceMotion)
        } else {
            panel.alphaValue = 1.0
        }
    }

    func dismiss(immediately: Bool) {
        dismiss(style: immediately ? .immediate : .smooth, completion: nil)
    }

    func dismiss(style: PanelDismissStyle, completion: (() -> Void)? = nil) {
        TextDragGhostController.shared.cancel()
        removeEventMonitors()
        isCommandHeldForCycling = false
        didCycleWhileHoldingCommand = false
        lastCommandVTapAt = nil

        let hadCompanionVisible = (peekPanel?.isVisible == true) || (repeatPanel?.isVisible == true)
        let immediately = (style == .immediate)
        let companionDuration: CFTimeInterval = (style == .fastCommit) ? 0.115 : 0.19

        hideRepeatPanel(immediately: immediately, duration: companionDuration, restoreMainFocus: false)
        hideQuickPeek(immediately: immediately, duration: companionDuration)

        // Reset AppState without firing redundant hideRepeatPanel/hideQuickPeek callbacks
        isSuppressingChildVisibilityHooks = true
        appState.handlePanelDidClose()
        isSuppressingChildVisibilityHooks = false

        guard let panel, panel.isVisible else {
            isDismissing = false
            completion?()
            return
        }

        isDismissing = true
        lastDismissedAt = Date()
        panelAnimationGeneration &+= 1
        let gen = panelAnimationGeneration

        if immediately {
            (panel.contentView as? MistyGlassContainerView)?.resetMotionState()
            panel.orderOut(nil)
            isDismissing = false
            completion?()
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let mainDuration: CFTimeInterval = (style == .fastCommit) ? 0.12 : 0.20
        // Mirror the two-step staggered open: companion card(s) tuck back first, then Window 1 dissolves
        let reverseStaggerMs: Int = (style == .smooth && hadCompanionVisible && !reduceMotion) ? 45 : 0

        let runMainExit: () -> Void = { [weak self, weak panel] in
            guard let self, let panel, self.panelAnimationGeneration == gen else { return }
            if let misty = panel.contentView as? MistyGlassContainerView {
                misty.animateExit(
                    toTop: !self.lastOpenedFlippedAbove,
                    duration: mainDuration,
                    reduceMotion: reduceMotion
                ) { [weak self, weak panel] in
                    guard let self, let panel, self.panelAnimationGeneration == gen else { return }
                    panel.orderOut(nil)
                    (panel.contentView as? MistyGlassContainerView)?.resetMotionState()
                    self.isDismissing = false
                    completion?()
                }
            } else {
                panel.orderOut(nil)
                self.isDismissing = false
                completion?()
            }
        }

        if reverseStaggerMs > 0 {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(reverseStaggerMs))
                runMainExit()
            }
        } else {
            runMainExit()
        }
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        // Never dismiss prematurely while a SwiftUI Menu, contextMenu, native drag session,
        // or focus handoff between Window 1 (List) and Window 3 (Repeat Count card) is active.
        guard RunLoop.current.currentMode != .eventTracking, !appState.isDraggingRow else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible, !self.appState.isDraggingRow else { return }
            let panelKey = self.panel?.isKeyWindow == true
            let repeatKey = self.repeatPanel?.isKeyWindow == true
            if !panelKey && !repeatKey {
                self.dismiss(immediately: false)
            }
        }
    }

    // MARK: - Panel Construction & Dynamic Sizing

    private func ensurePanel() -> FloatingClipboardPanel {
        if let existing = panel {
            return existing
        }

        let initialWindowSize = NSSize(
            width: Self.panelWidth + Self.mainHalo * 2,
            height: appState.preferredPanelHeight + Self.mainHalo * 2
        )
        let rect = NSRect(origin: .zero, size: initialWindowSize)
        let panel = FloatingClipboardPanel(
            contentRect: rect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.acceptsMouseMovedEvents = true
        panel.delegate = self

        let rootView = ClipboardPanelView(appState: appState)
        let glassContainer = GlassSurfaceFactory.makePanelContentView(
            rootView: rootView,
            haloInset: Self.mainHalo,
            cornerRadius: 20,
            featherBlur: 10
        )
        glassContainer.frame = rect
        panel.contentView = glassContainer

        self.panel = panel
        return panel
    }

    private func syncPanelHeight() {
        guard let panel, panel.isVisible else { return }
        let targetWindowHeight = appState.preferredPanelHeight + Self.mainHalo * 2
        guard abs(panel.frame.height - targetWindowHeight) > 0.5 else { return }

        let oldFrame = panel.frame
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(oldFrame) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var newOriginY = oldFrame.maxY - targetWindowHeight
        if newOriginY + Self.mainHalo < visible.minY + 10 {
            newOriginY = visible.minY + 10 - Self.mainHalo
        }
        let newFrame = NSRect(
            x: oldFrame.origin.x,
            y: newOriginY,
            width: Self.panelWidth + Self.mainHalo * 2,
            height: targetWindowHeight
        )
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.setFrame(newFrame, display: true)
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
                panel.animator().setFrame(newFrame, display: true)
            }
        }
        repositionQuickPeekIfVisible()
    }

    private func computeTargetFrame(cardSize size: NSSize) -> (frame: NSRect, flippedAbove: Bool) {
        let margin: CGFloat = 10

        switch appState.preferences.panelPosition {
        case .atCaretOrCursor:
            if let caretRect = CaretLocator.currentCaretScreenRect() {
                return anchorNearRect(caretRect, cardSize: size, margin: margin)
            }
            return anchorNearMouse(cardSize: size, margin: margin)

        case .nearMouseCursor:
            return anchorNearMouse(cardSize: size, margin: margin)

        case .screenTopCenter:
            let mouse = NSEvent.mouseLocation
            let screen = screenContaining(point: mouse)
            let visible = screen.visibleFrame
            let x = visible.midX - size.width / 2
            let topOffset = max(84, visible.height * 0.18)
            let y = visible.maxY - topOffset - size.height
            let frame = clampFrame(NSRect(x: x, y: y, width: size.width, height: size.height), within: visible, margin: margin)
            return (frame, false)
        }
    }

    private func anchorNearRect(_ anchor: NSRect, cardSize size: NSSize, margin: CGFloat) -> (frame: NSRect, flippedAbove: Bool) {
        let screen = screenContaining(point: NSPoint(x: anchor.midX, y: anchor.midY))
        let visible = screen.visibleFrame

        let x = anchor.minX - 6
        var y = anchor.minY - size.height - 6
        var flippedAbove = false

        if y < visible.minY + margin {
            let aboveY = anchor.maxY + 6
            if aboveY + size.height <= visible.maxY - margin {
                y = aboveY
                flippedAbove = true
            }
        }

        let frame = clampFrame(NSRect(x: x, y: y, width: size.width, height: size.height), within: visible, margin: margin)
        return (frame, flippedAbove)
    }

    private func anchorNearMouse(cardSize size: NSSize, margin: CGFloat) -> (frame: NSRect, flippedAbove: Bool) {
        let mouse = NSEvent.mouseLocation
        let screen = screenContaining(point: mouse)
        let visible = screen.visibleFrame

        var x = mouse.x + 8
        if x + size.width > visible.maxX - margin {
            x = mouse.x - size.width - 8
        }

        var y = mouse.y - size.height - 8
        var flippedAbove = false
        if y < visible.minY + margin {
            let aboveY = mouse.y + 12
            if aboveY + size.height <= visible.maxY - margin {
                y = aboveY
                flippedAbove = true
            }
        }

        let frame = clampFrame(NSRect(x: x, y: y, width: size.width, height: size.height), within: visible, margin: margin)
        return (frame, flippedAbove)
    }

    private func screenContaining(point: NSPoint) -> NSScreen {
        NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens[0]
    }

    private func clampFrame(_ frame: NSRect, within visible: NSRect, margin: CGFloat) -> NSRect {
        let minX = visible.minX + margin
        let maxX = max(minX, visible.maxX - frame.width - margin)
        let minY = visible.minY + margin
        let maxY = max(minY, visible.maxY - frame.height - margin)

        return NSRect(
            x: min(max(frame.origin.x, minX), maxX),
            y: min(max(frame.origin.y, minY), maxY),
            width: frame.width,
            height: frame.height
        )
    }

    // MARK: - Auto Quick Peek Panel

    private func setQuickPeekVisible(_ visible: Bool) {
        if visible {
            showQuickPeek()
        } else {
            hideQuickPeek(immediately: false)
        }
    }

    private func ensurePeekPanel() -> QuickPeekPanel {
        if let existing = peekPanel {
            return existing
        }

        let peekWindowSize = NSSize(
            width: Self.peekSize.width + Self.peekHalo * 2,
            height: Self.peekSize.height + Self.peekHalo * 2
        )
        let p = QuickPeekPanel(
            contentRect: NSRect(origin: .zero, size: peekWindowSize),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.acceptsMouseMovedEvents = true
        p.contentView = GlassSurfaceFactory.makePanelContentView(
            rootView: QuickPeekHostView(appState: appState),
            haloInset: Self.peekHalo,
            cornerRadius: 18,
            featherBlur: 7
        )
        self.peekPanel = p
        return p
    }

    private func showQuickPeek() {
        guard let mainPanel = panel, isVisible, appState.selectedMatch != nil else { return }

        let peek = ensurePeekPanel()

        peekAnimationGeneration &+= 1
        let placedOnRight = repositionQuickPeek(peek, beside: mainPanel)
        lastPeekPlacedOnRight = placedOnRight

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !peek.isVisible {
            peek.alphaValue = 0.0
        }
        peek.contentView?.layoutSubtreeIfNeeded()
        // Order directly behind Window 1 so Window 2 glides smoothly out from behind Window 1's frosted edge
        peek.order(.below, relativeTo: mainPanel.windowNumber)
        if let misty = peek.contentView as? MistyGlassContainerView {
            misty.animateSideEnter(fromLeft: placedOnRight, reduceMotion: reduceMotion)
        } else {
            peek.alphaValue = 1.0
        }
    }

    private func hideQuickPeek(immediately: Bool = false, duration: CFTimeInterval = 0.19) {
        guard let peek = peekPanel, peek.isVisible else { return }
        peekAnimationGeneration &+= 1
        let gen = peekAnimationGeneration

        if immediately {
            (peek.contentView as? MistyGlassContainerView)?.resetMotionState()
            peek.orderOut(nil)
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let misty = peek.contentView as? MistyGlassContainerView {
            misty.animateSideExit(
                toLeft: lastPeekPlacedOnRight,
                duration: duration,
                reduceMotion: reduceMotion
            ) { [weak self, weak peek] in
                guard let self, let peek, self.peekAnimationGeneration == gen else { return }
                peek.orderOut(nil)
                (peek.contentView as? MistyGlassContainerView)?.resetMotionState()
            }
        } else {
            peek.orderOut(nil)
        }
    }

    private func repositionQuickPeekIfVisible() {
        guard let mainPanel = panel, let peek = peekPanel, peek.isVisible else { return }
        _ = repositionQuickPeek(peek, beside: mainPanel)
        repositionRepeatPanelIfVisible()
    }

    @discardableResult
    private func repositionQuickPeek(_ peek: QuickPeekPanel, beside mainPanel: NSPanel) -> Bool {
        let visibleMain = mainPanel.frame.insetBy(dx: Self.mainHalo, dy: Self.mainHalo)
        let screen = screenContaining(point: NSPoint(x: visibleMain.midX, y: visibleMain.midY))
        let visible = screen.visibleFrame
        let gap: CGFloat = 8
        let margin: CGFloat = 10

        var placedOnRight = true
        var x = visibleMain.maxX + gap
        if x + Self.peekSize.width > visible.maxX - margin {
            x = visibleMain.minX - Self.peekSize.width - gap
            placedOnRight = false
        }
        let y = visibleMain.maxY - Self.peekSize.height

        let clampedCard = clampFrame(
            NSRect(x: x, y: y, width: Self.peekSize.width, height: Self.peekSize.height),
            within: visible,
            margin: margin
        )
        let windowFrame = clampedCard.insetBy(dx: -Self.peekHalo, dy: -Self.peekHalo)
        peek.setFrame(windowFrame, display: true)
        return placedOnRight
    }

    // MARK: - Docked Repeat Count Panel (Directly Beneath Content Preview Card)

    private func setRepeatPanelVisible(_ visible: Bool) {
        lastCommandVTapAt = nil
        if visible {
            showRepeatPanel()
        } else {
            hideRepeatPanel(immediately: false)
        }
    }

    private func ensureRepeatPanel() -> RepeatCountPanel {
        if let existing = repeatPanel {
            return existing
        }

        let windowSize = NSSize(
            width: Self.repeatSize.width + Self.repeatHalo * 2,
            height: Self.repeatSize.height + Self.repeatHalo * 2
        )
        let r = RepeatCountPanel(
            contentRect: NSRect(origin: .zero, size: windowSize),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        r.isFloatingPanel = true
        r.level = .popUpMenu
        r.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        r.backgroundColor = .clear
        r.isOpaque = false
        r.hasShadow = false
        r.hidesOnDeactivate = false
        r.acceptsMouseMovedEvents = true
        r.delegate = self
        r.contentView = GlassSurfaceFactory.makePanelContentView(
            rootView: RepeatCountDockView(appState: appState),
            haloInset: Self.repeatHalo,
            cornerRadius: 18,
            featherBlur: 7
        )
        self.repeatPanel = r
        return r
    }

    private func showRepeatPanel() {
        guard let mainPanel = panel, isVisible else { return }

        let repeatWin = ensureRepeatPanel()
        repeatAnimationGeneration &+= 1
        let placedBelow = repositionRepeatPanel(repeatWin, relativeToPeek: peekPanel, mainPanel: mainPanel)
        lastRepeatPlacedBelow = placedBelow

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !repeatWin.isVisible {
            repeatWin.alphaValue = 0.0
        }
        repeatWin.contentView?.layoutSubtreeIfNeeded()
        if let peek = peekPanel, peek.isVisible {
            // Order directly behind Content Card so Repeat Count glides smoothly out from underneath it
            repeatWin.order(.below, relativeTo: peek.windowNumber)
        } else {
            repeatWin.order(.below, relativeTo: mainPanel.windowNumber)
        }
        repeatWin.makeKey()
        if let misty = repeatWin.contentView as? MistyGlassContainerView {
            misty.animateDockEnter(fromTop: placedBelow, reduceMotion: reduceMotion)
        } else {
            repeatWin.alphaValue = 1.0
        }
    }

    private func hideRepeatPanel(
        immediately: Bool = false,
        duration: CFTimeInterval = 0.20,
        restoreMainFocus: Bool = true
    ) {
        guard let repeatWin = repeatPanel, repeatWin.isVisible else { return }
        repeatAnimationGeneration &+= 1
        let gen = repeatAnimationGeneration

        // Return key focus cleanly to Window 1 when closing Repeat Count card while main panel stays open
        if restoreMainFocus, let mainPanel = panel, isVisible {
            mainPanel.makeKey()
        }

        if immediately {
            (repeatWin.contentView as? MistyGlassContainerView)?.resetMotionState()
            repeatWin.orderOut(nil)
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let misty = repeatWin.contentView as? MistyGlassContainerView {
            misty.animateDockExit(
                toTop: lastRepeatPlacedBelow,
                duration: duration,
                reduceMotion: reduceMotion
            ) { [weak self, weak repeatWin] in
                guard let self, let repeatWin, self.repeatAnimationGeneration == gen else { return }
                repeatWin.orderOut(nil)
                (repeatWin.contentView as? MistyGlassContainerView)?.resetMotionState()
            }
        } else {
            repeatWin.orderOut(nil)
        }
    }

    private func repositionRepeatPanelIfVisible() {
        guard let mainPanel = panel, let repeatWin = repeatPanel, repeatWin.isVisible else { return }
        _ = repositionRepeatPanel(repeatWin, relativeToPeek: peekPanel, mainPanel: mainPanel)
    }

    @discardableResult
    private func repositionRepeatPanel(
        _ repeatWin: RepeatCountPanel,
        relativeToPeek peek: QuickPeekPanel?,
        mainPanel: NSPanel
    ) -> Bool {
        let gap: CGFloat = 8
        let margin: CGFloat = 10

        let anchorRect: NSRect
        if let peek, peek.isVisible {
            anchorRect = peek.frame.insetBy(dx: Self.peekHalo, dy: Self.peekHalo)
        } else {
            // Fallback beside Window 1 if Quick Peek isn't currently shown
            let visibleMain = mainPanel.frame.insetBy(dx: Self.mainHalo, dy: Self.mainHalo)
            let screen = screenContaining(point: NSPoint(x: visibleMain.midX, y: visibleMain.midY))
            let visible = screen.visibleFrame
            var x = visibleMain.maxX + gap
            if x + Self.repeatSize.width > visible.maxX - margin {
                x = visibleMain.minX - Self.repeatSize.width - gap
            }
            let clampedCard = clampFrame(
                NSRect(
                    x: x,
                    y: visibleMain.maxY - Self.repeatSize.height,
                    width: Self.repeatSize.width,
                    height: Self.repeatSize.height
                ),
                within: visible,
                margin: margin
            )
            repeatWin.setFrame(clampedCard.insetBy(dx: -Self.repeatHalo, dy: -Self.repeatHalo), display: true)
            return true
        }

        let screen = screenContaining(point: NSPoint(x: anchorRect.midX, y: anchorRect.midY))
        let visible = screen.visibleFrame

        var placedBelow = true
        var y = anchorRect.minY - gap - Self.repeatSize.height
        if y < visible.minY + margin {
            let aboveY = anchorRect.maxY + gap
            if aboveY + Self.repeatSize.height <= visible.maxY - margin {
                y = aboveY
                placedBelow = false
            }
        }

        let clampedCard = clampFrame(
            NSRect(x: anchorRect.minX, y: y, width: Self.repeatSize.width, height: Self.repeatSize.height),
            within: visible,
            margin: margin
        )
        let windowFrame = clampedCard.insetBy(dx: -Self.repeatHalo, dy: -Self.repeatHalo)
        repeatWin.setFrame(windowFrame, display: true)
        return placedBelow
    }

    // MARK: - Modifier Hold & Event Interception

    private func handleModifierFlagsChanged(_ flags: NSEvent.ModifierFlags) {
        guard isVisible, isCommandHeldForCycling else { return }
        if !flags.contains(.command) {
            isCommandHeldForCycling = false
            let shouldPasteNow = didCycleWhileHoldingCommand
            didCycleWhileHoldingCommand = false
            appState.isCyclingWithModifier = false

            if shouldPasteNow {
                appState.commitSelection(mode: .original)
            }
        }
    }

    private func installEventMonitors() {
        removeEventMonitors()

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return event }
            return self.handleKeyDown(event) ? nil : event
        }

        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleModifierFlagsChanged(event.modifierFlags)
            return event
        }

        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleModifierFlagsChanged(event.modifierFlags)
            }
        }

        localMouseMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            guard let self, self.isVisible else { return event }
            let current = NSEvent.mouseLocation
            if let anchor = self.lastMousePositionWhenOpened {
                let dist = hypot(current.x - anchor.x, current.y - anchor.y)
                if dist > 2.0 {
                    self.appState.isPointerHoverArmed = true
                    self.lastMousePositionWhenOpened = nil
                }
            } else if !self.appState.isPointerHoverArmed {
                self.appState.isPointerHoverArmed = true
            }
            return event
        }

        globalMouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible, !self.appState.isDraggingRow else { return }
                let mouse = NSEvent.mouseLocation
                if let p = self.panel, NSMouseInRect(mouse, p.frame.insetBy(dx: Self.mainHalo, dy: Self.mainHalo), false) { return }
                if let q = self.peekPanel, q.isVisible, NSMouseInRect(mouse, q.frame.insetBy(dx: Self.peekHalo, dy: Self.peekHalo), false) { return }
                if let r = self.repeatPanel, r.isVisible, NSMouseInRect(mouse, r.frame.insetBy(dx: Self.repeatHalo, dy: Self.repeatHalo), false) { return }
                self.dismiss(immediately: false)
            }
        }
    }

    private func removeEventMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
            self.localFlagsMonitor = nil
        }
        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
            self.globalFlagsMonitor = nil
        }
        if let localMouseMoveMonitor {
            NSEvent.removeMonitor(localMouseMoveMonitor)
            self.localMouseMoveMonitor = nil
        }
        if let globalMouseDownMonitor {
            NSEvent.removeMonitor(globalMouseDownMonitor)
            self.globalMouseDownMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let code = Int(event.keyCode)

        // Reset double-Cmd+V window whenever any other key is pressed
        if !(flags == .command && code == kVK_ANSI_V) {
            lastCommandVTapAt = nil
        }

        // Escape: cancel active drag -> cancel alias edit -> close repeat strip -> clear search -> dismiss smoothly
        if code == kVK_Escape {
            if TextDragGhostController.shared.isActive {
                TextDragGhostController.shared.cancel()
                appState.isDraggingRow = false
                setDragDimmed(false)
                return true
            }
            if appState.editingAliasItem != nil {
                appState.cancelEditingAlias()
            } else if appState.activeImageMagicOverride != nil || appState.activeTextTranslationOverride != nil {
                appState.clearActiveImageMagicOverride()
            } else if appState.isRepeatStripVisible || appState.pendingRepeatCount > 1 {
                appState.dismissRepeatStrip(resetCount: true)
            } else if !appState.searchQuery.isEmpty {
                appState.searchQuery = ""
            } else {
                dismiss(immediately: false)
            }
            return true
        }

        // While typing a custom alias in the bottom whisper strip, only intercept Escape & Return
        if appState.editingAliasItem != nil {
            if code == kVK_Return || code == kVK_ANSI_KeypadEnter {
                appState.saveEditingAlias()
                return true
            }
            return false
        }

        // Double Cmd+V while panel is open -> toggle the Repeat Count dock (open / close)
        if flags == .command && code == kVK_ANSI_V {
            if event.isARepeat {
                return true
            }
            let now = Date()
            if let prev = lastCommandVTapAt, now.timeIntervalSince(prev) <= 0.55 {
                lastCommandVTapAt = nil
                if appState.isRepeatStripVisible {
                    appState.dismissRepeatStrip(resetCount: true)
                } else {
                    appState.openRepeatStrip()
                }
            } else {
                lastCommandVTapAt = now
            }
            return true
        }

        // Cmd + '=' / '+' and Cmd + '-' -> Adjust Repeat Paste count
        if flags == .command || flags == [.command, .shift] {
            if code == kVK_ANSI_Equal || code == kVK_ANSI_KeypadPlus {
                appState.adjustRepeatCount(delta: 1)
                return true
            }
            if code == kVK_ANSI_Minus || code == kVK_ANSI_KeypadMinus {
                appState.adjustRepeatCount(delta: -1)
                return true
            }
        }

        // Up / Down arrows, Ctrl+P / Ctrl+N, Tab / Shift+Tab
        if (code == kVK_UpArrow && flags.isEmpty)
            || (flags == .control && code == kVK_ANSI_P)
            || (code == kVK_Tab && flags == .shift) {
            appState.moveSelection(delta: -1)
            return true
        }
        if (code == kVK_DownArrow && flags.isEmpty)
            || (flags == .control && code == kVK_ANSI_N)
            || (code == kVK_Tab && flags.isEmpty) {
            appState.moveSelection(delta: 1)
            return true
        }

        // Enter / Shift+Enter -> Paste original or plain text (honors Repeat Count dock when open)
        if code == kVK_Return || code == kVK_ANSI_KeypadEnter {
            if flags == .shift {
                if appState.isRepeatStripVisible {
                    appState.commitRepeatFromStrip(plainText: true)
                } else {
                    appState.commitSelection(mode: .plainText)
                }
                return true
            }
            if flags.isEmpty {
                if appState.isRepeatStripVisible {
                    appState.commitRepeatFromStrip(plainText: false)
                } else {
                    appState.commitSelection(mode: .original)
                }
                return true
            }
        }

        // Cmd + 1..9 (or Shift+Cmd+1..9) -> Instant paste
        if flags == .command || flags == [.command, .shift] {
            if let slot = Self.numberSlot(forKeyCode: code) {
                appState.pasteQuickSlot(slot, plainText: flags.contains(.shift))
                return true
            }
        }

        // Cmd + P -> Pin / Unpin selected item
        if flags == .command && code == kVK_ANSI_P {
            appState.togglePinSelected()
            return true
        }

        // Cmd + Backspace -> Delete selected item (with Undo)
        if flags == .command && (code == kVK_Delete || code == kVK_ForwardDelete) {
            appState.deleteSelected()
            return true
        }

        // Cmd + Z -> Undo recent clipboard item delete
        if flags == .command && code == kVK_ANSI_Z && appState.lastDeletedItem != nil && appState.searchQuery.isEmpty {
            appState.undoLastDelete()
            return true
        }

        // Cmd + C -> Copy Live Text selection if present, otherwise copy selected item without auto-pasting
        if flags == .command && code == kVK_ANSI_C {
            if !searchFieldHasSelectedText() {
                let liveSelected = LiveTextSelectionBridge.shared.selectedText
                if !liveSelected.isEmpty {
                    appState.copyCustomTextOnly(
                        liveSelected,
                        label: L10n.pick(zh: "选中文字", en: "Selected Text", ja: "選択テキスト", ko: "선택한 텍스트", es: "texto seleccionado")
                    )
                    return true
                }
                appState.commitSelection(mode: .copyOnly)
                return true
            }
        }

        // Cmd + O -> Open URL or Reveal file in Finder
        if flags == .command && code == kVK_ANSI_O {
            appState.openSelectedExternal()
            return true
        }

        // Cmd + , -> Open Preferences
        if flags == .command && code == kVK_ANSI_Comma {
            dismiss(immediately: false)
            appState.onOpenSettings?()
            return true
        }

        return false
    }

    private func searchFieldHasSelectedText() -> Bool {
        if let textView = panel?.firstResponder as? NSTextView, textView.selectedRange().length > 0 {
            return true
        }
        if let textView = repeatPanel?.firstResponder as? NSTextView, textView.selectedRange().length > 0 {
            return true
        }
        return false
    }

    private static func numberSlot(forKeyCode code: Int) -> Int? {
        switch code {
        case kVK_ANSI_1: 1
        case kVK_ANSI_2: 2
        case kVK_ANSI_3: 3
        case kVK_ANSI_4: 4
        case kVK_ANSI_5: 5
        case kVK_ANSI_6: 6
        case kVK_ANSI_7: 7
        case kVK_ANSI_8: 8
        case kVK_ANSI_9: 9
        default: nil
        }
    }
}
