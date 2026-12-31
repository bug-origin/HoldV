import AppKit
import Carbon.HIToolbox
import HoldVCore
import PDFKit
import Quartz
import SwiftUI
import WebKit

/// Custom non-activating NSPanel that accepts keyboard input without stealing active application focus.
final class FloatingClipboardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) {}
}

/// Companion non-activating panel used automatically when pausing on items,
/// and supports inline key focus for the PDF watermark bar and interactive Quick Look / PDF selection.
final class QuickPeekPanel: NSPanel {
    /// Enabled ONLY while an inline prompt or interactive native preview (Quick Look / PDF) needs key focus
    /// so normal hover previews never steal key window focus from the search bar or active app!
    var allowKeyFocus: Bool = false
    override var canBecomeKey: Bool { allowKeyFocus }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) {}

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard allowKeyFocus, event.type == .keyDown else {
            return super.performKeyEquivalent(with: event)
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        if mods == .command {
            switch key {
            case "a": return NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: self)
            case "c": return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
            case "v": return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
            case "x": return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
            case "z": return NSApp.sendAction(Selector(("undo:")), to: nil, from: self)
            default: break
            }
        } else if mods == [.command, .shift], key == "z" {
            return NSApp.sendAction(Selector(("redo:")), to: nil, from: self)
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Companion non-activating panel docked directly below Quick Peek for Repeat Paste counts.
/// Accepts key focus cleanly so the user can type custom numbers without activating the app.
final class RepeatCountPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) {}
}

@Observable
private final class QuickPeekRenderGate {
    var isActive: Bool = false
}

private struct QuickPeekHostView: View {
    @Bindable var appState: AppState
    @Bindable var renderGate: QuickPeekRenderGate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hostTransitionID: String {
        guard renderGate.isActive else { return "inactive" }
        if appState.quickPeekMatch != nil {
            return "clip-peek"
        }
        return "empty"
    }

    var body: some View {
        ZStack {
            if !renderGate.isActive {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let item = appState.quickPeekMatch?.item {
                QuickPeekView(appState: appState, item: appState.hydratedItem(for: item))
                    .id("clip-peek")
                    .transition(HoldVMotion.previewStageTransition(direction: 0, reduceMotion: reduceMotion))
            } else {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: HoldVTheme.panelRadius, style: .continuous))
        .animation(HoldVMotion.previewSwitch(reduceMotion: reduceMotion), value: hostTransitionID)
    }
}

final class FloatingPanelController: NSObject, NSWindowDelegate {
    static let panelWidth: CGFloat = 320
    static let fixedPanelHeight: CGFloat = AppState.fixedPanelHeight
    private static let mainHalo = GlassSurfaceFactory.mainHaloInset
    static let peekWidth: CGFloat = 392
    static let peekSize = NSSize(width: peekWidth, height: AppState.fixedPanelHeight)
    private static let peekHalo = GlassSurfaceFactory.peekHaloInset
    static let repeatSize = NSSize(width: peekWidth, height: 82)
    private static let repeatHalo = GlassSurfaceFactory.peekHaloInset

    private struct WeakPopover {
        weak var popover: NSPopover?
    }

    private let appState: AppState
    private let peekRenderGate = QuickPeekRenderGate()
    private var panel: FloatingClipboardPanel?
    private var peekPanel: QuickPeekPanel?
    private var repeatPanel: RepeatCountPanel?

    private var localKeyMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalFlagsMonitor: Any?
    private var localMouseMoveMonitor: Any?
    private var globalMouseMoveMonitor: Any?
    private var localMouseDownMonitor: Any?
    private var localScrollWheelMonitor: Any?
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

    // Auxiliary system overlays (VisionKit Data Detectors popovers like Calendar/Maps/Contacts,
    // Look Up, Translate, and context menus) spawned from Quick Peek or the main panel.
    private var activePopovers: [WeakPopover] = []
    private var isTrackingAppMenu: Bool = false
    private var lastAuxiliaryActivityAt: Date = .distantPast
    private var lastGlobalOutsideClickAt: Date = .distantPast
    private var auxiliaryReconcileTask: Task<Void, Never>?
    private var didBecomeActiveDuringAuxiliaryOverlay: Bool = false
    private var isObservingAuxiliaryNotifications: Bool = false

    // Hold-Command cycling state (Cmd+Tab-like muscle memory for Cmd+V)
    private var isCommandHeldForCycling = false {
        didSet {
            if oldValue != isCommandHeldForCycling {
                onCommandVContextChanged?(commandVContext)
            }
        }
    }
    private var didCycleWhileHoldingCommand = false
    private var lastDismissedAt: Date = .distantPast
    private var lastCommandVTapAt: Date?

    var onWillShow: (() -> Void)?
    var onDidDismiss: (() -> Void)?
    var onCommandVContextChanged: ((CommandVPanelContext) -> Void)?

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

        appState.onQuickPeekChanged = { [weak self] visible in
            guard let self, !self.isSuppressingChildVisibilityHooks else { return }
            self.setQuickPeekVisible(visible)
        }
        appState.onPDFWatermarkPromptChanged = { [weak self] path in
            self?.handlePDFWatermarkPromptChanged(path)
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
        NativeSharingService.onShareSessionEnded = { [weak self] in
            self?.handleAuxiliaryOverlayDidClose()
        }
    }

    /// Ensures every vertical NSScrollView inside the persistent panel snaps cleanly to top (y = 0)
    /// before frame 0 of panel open, eliminating any stale scroll offset from the prior session.
    private func resetVerticalScrollViewsToTop(in root: NSView?) {
        guard let root else { return }
        if let scrollView = root as? NSScrollView, let docView = scrollView.documentView {
            let clipBounds = scrollView.contentView.bounds
            let docBounds = docView.bounds
            if docBounds.height > clipBounds.height + 1 {
                let topOrigin = docView.isFlipped
                    ? NSPoint(x: clipBounds.origin.x, y: 0)
                    : NSPoint(x: clipBounds.origin.x, y: max(0, docBounds.height - clipBounds.height))
                scrollView.contentView.scroll(to: topOrigin)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }
        for child in root.subviews {
            resetVerticalScrollViewsToTop(in: child)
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

    /// Triggered by CommandVInterceptor in `.alwaysOpen` (Hold-⌘ + Tap-V) mode on the 2nd `V` tap while holding `⌘`.
    func handleCommandVOpenAndCycleNext() {
        if !isVisible {
            show(anchoredTo: nil, holdingCommand: true)
        } else {
            isCommandHeldForCycling = true
        }
        didCycleWhileHoldingCommand = true
        appState.isCyclingWithModifier = true
        appState.moveSelection(delta: 1, wrap: true)
    }

    /// Triggered when user keeps holding Cmd after popup opened and taps V again.
    func handleCommandVCycleNext() {
        guard isVisible, isCommandHeldForCycling else { return }
        didCycleWhileHoldingCommand = true
        appState.isCyclingWithModifier = true
        appState.moveSelection(delta: 1, wrap: true)
    }

    /// Triggered when user keeps holding Cmd after popup opened and taps Shift+V to cycle backward.
    func handleCommandVCyclePrevious() {
        guard isVisible, isCommandHeldForCycling else { return }
        didCycleWhileHoldingCommand = true
        appState.isCyclingWithModifier = true
        appState.moveSelection(delta: -1, wrap: true)
    }

    /// Triggered directly from the dedicated tap thread when `⌘` is released during a Hold-⌘ cycling session.
    func handleCommandVCommitCycle() {
        guard isVisible, isCommandHeldForCycling else { return }
        isCommandHeldForCycling = false
        didCycleWhileHoldingCommand = false
        appState.isCyclingWithModifier = false
        appState.commitSelection(mode: .original)
    }

    /// Triggered when `Esc` cancels an active Hold-⌘ cycling session.
    func handleCommandVCancelCycle() {
        guard isVisible else { return }
        isCommandHeldForCycling = false
        didCycleWhileHoldingCommand = false
        appState.isCyclingWithModifier = false
        dismiss(immediately: false)
    }

    /// Toggle anchored cleanly under a specific rect (e.g. menu bar icon left-click) or cursor.
    func toggle(anchoredTo anchorRect: NSRect? = nil) {
        if isVisible {
            dismiss(immediately: false)
        } else {
            // Avoid immediate reopen when mouseDown on the menu bar icon just dismissed the popover
            guard Date().timeIntervalSince(lastDismissedAt) > 0.30 else { return }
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
        resetVerticalScrollViewsToTop(in: panel.contentView)

        isCommandHeldForCycling = holdingCommand
        didCycleWhileHoldingCommand = false
        lastCommandVTapAt = nil

        let cardSize = NSSize(width: Self.panelWidth, height: Self.fixedPanelHeight)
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
        activePopovers.removeAll()
        isTrackingAppMenu = false
        lastAuxiliaryActivityAt = .distantPast
        lastGlobalOutsideClickAt = .distantPast
        didBecomeActiveDuringAuxiliaryOverlay = false
        auxiliaryReconcileTask?.cancel()
        auxiliaryReconcileTask = nil
        LiveTextSelectionBridge.shared.resetTransientInteractionState()
        NativeSharingService.resetTransientState()
        installEventMonitors()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !interruptingDismiss {
            panel.alphaValue = 0.0
        }
        panel.setFrame(windowFrame, display: false)
        panel.contentView?.layoutSubtreeIfNeeded()
        syncSiblingShadowSuppression()
        panel.makeKeyAndOrderFront(nil)
        onCommandVContextChanged?(commandVContext)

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
        auxiliaryReconcileTask?.cancel()
        auxiliaryReconcileTask = nil
        removeEventMonitors()
        closeActiveAuxiliaryPopovers()
        isTrackingAppMenu = false
        lastAuxiliaryActivityAt = .distantPast
        lastGlobalOutsideClickAt = .distantPast
        LiveTextSelectionBridge.shared.resetTransientInteractionState()
        NativeSharingService.resetTransientState()
        let shouldDeactivateApp = didBecomeActiveDuringAuxiliaryOverlay
        didBecomeActiveDuringAuxiliaryOverlay = false
        isCommandHeldForCycling = false
        didCycleWhileHoldingCommand = false
        lastCommandVTapAt = nil

        let hadCompanionVisible = (peekPanel?.isVisible == true) || (repeatPanel?.isVisible == true)
        let immediately = (style == .immediate)
        let companionDuration: CFTimeInterval = (style == .fastCommit) ? 0.06 : 0.19

        hideRepeatPanel(immediately: immediately, duration: companionDuration, restoreMainFocus: false)
        hideQuickPeek(immediately: immediately, duration: companionDuration)

        // Reset AppState without firing redundant hideRepeatPanel/hideQuickPeek callbacks
        isSuppressingChildVisibilityHooks = true
        appState.handlePanelDidClose()
        isSuppressingChildVisibilityHooks = false

        guard let panel, panel.isVisible else {
            isDismissing = false
            onCommandVContextChanged?(.closed)
            if shouldDeactivateApp {
                deactivateAppIfNoForegroundWindowVisible()
            }
            onDidDismiss?()
            completion?()
            return
        }

        isDismissing = true
        onCommandVContextChanged?(.closed)
        lastDismissedAt = Date()
        panelAnimationGeneration &+= 1
        let gen = panelAnimationGeneration

        if immediately {
            (panel.contentView as? MistyGlassContainerView)?.resetMotionState()
            panel.orderOut(nil)
            isDismissing = false
            if shouldDeactivateApp {
                deactivateAppIfNoForegroundWindowVisible()
            }
            onDidDismiss?()
            completion?()
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let mainDuration: CFTimeInterval = (style == .fastCommit) ? 0.065 : 0.20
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
                    if shouldDeactivateApp {
                        self.deactivateAppIfNoForegroundWindowVisible()
                    }
                    self.onDidDismiss?()
                    completion?()
                }
            } else {
                panel.orderOut(nil)
                self.isDismissing = false
                if shouldDeactivateApp {
                    self.deactivateAppIfNoForegroundWindowVisible()
                }
                self.onDidDismiss?()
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
        // VisionKit Data Detector popover (e.g. Calendar/Maps/Contacts), or focus handoff
        // between Window 1 (List) and Window 3 (Repeat Count card) is active.
        guard RunLoop.current.currentMode != .eventTracking, !appState.isDraggingRow else { return }
        if hasActiveAuxiliaryOverlay() {
            if NSApp.isActive {
                didBecomeActiveDuringAuxiliaryOverlay = true
            }
            return
        }
        if isWithinAuxiliaryLaunchGraceWindow() {
            scheduleAuxiliaryFocusReconcile(delayMilliseconds: 450)
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible, !self.appState.isDraggingRow else { return }
            if self.hasActiveAuxiliaryOverlay() {
                if NSApp.isActive {
                    self.didBecomeActiveDuringAuxiliaryOverlay = true
                }
                return
            }
            if self.isWithinAuxiliaryLaunchGraceWindow() {
                self.scheduleAuxiliaryFocusReconcile(delayMilliseconds: 450)
                return
            }
            let panelKey = self.panel?.isKeyWindow == true
            let repeatKey = self.repeatPanel?.isKeyWindow == true
            let peekKey = self.peekPanel?.isKeyWindow == true
            if !panelKey && !repeatKey && !peekKey {
                self.dismiss(immediately: false)
            }
        }
    }

    // MARK: - Auxiliary System Popover / Data Detector Lifecycle

    private func auxiliaryAttachedWindows() -> [NSWindow] {
        let owned: Set<ObjectIdentifier> = Set(
            [panel as NSWindow?, peekPanel as NSWindow?, repeatPanel as NSWindow?]
                .compactMap { $0 }
                .map(ObjectIdentifier.init)
        )
        var result: [NSWindow] = []
        var seen: Set<ObjectIdentifier> = owned

        func collectChildren(of window: NSWindow?) {
            guard let children = window?.childWindows else { return }
            for child in children {
                let id = ObjectIdentifier(child)
                guard seen.insert(id).inserted else { continue }
                if child.isVisible {
                    result.append(child)
                }
                collectChildren(of: child)
            }
        }

        collectChildren(of: panel)
        collectChildren(of: peekPanel)
        collectChildren(of: repeatPanel)

        for window in NSApp.windows where window.isVisible {
            let id = ObjectIdentifier(window)
            guard !seen.contains(id) else { continue }
            if let parent = window.parent, owned.contains(ObjectIdentifier(parent)) {
                seen.insert(id)
                result.append(window)
                continue
            }
            if let sheetParent = window.sheetParent, owned.contains(ObjectIdentifier(sheetParent)) {
                seen.insert(id)
                result.append(window)
                continue
            }
            let className = NSStringFromClass(type(of: window))
            if className.contains("Popover")
                || className.contains("DataDetector")
                || className.contains("DDAction")
                || className.contains("DDPreview")
                || className.contains("PopupMenu")
                || className.contains("ContextMenu")
                || className.contains("Lookup")
                || className.contains("RVPopover")
                || className.contains("Sharing")
                || className.contains("SHK")
                || className.contains("AirDrop")
                || className.contains("RemoteView") {
                seen.insert(id)
                result.append(window)
            }
        }
        return result
    }

    private func hasActiveAuxiliaryOverlay() -> Bool {
        if NativeSharingService.isShareInteractionActive { return true }
        activePopovers.removeAll { $0.popover == nil || $0.popover?.isShown == false }
        if !activePopovers.isEmpty { return true }
        if isTrackingAppMenu { return true }
        if LiveTextSelectionBridge.shared.isOverlayMenuOpen { return true }
        return !auxiliaryAttachedWindows().isEmpty
    }

    private func isWithinAuxiliaryLaunchGraceWindow() -> Bool {
        let latest = max(
            max(lastAuxiliaryActivityAt, LiveTextSelectionBridge.shared.lastDataDetectorInteractionAt),
            NativeSharingService.lastShareActivityAt
        )
        return Date().timeIntervalSince(latest) < 0.75
    }

    private func isPointInsidePanelFamily(_ mouse: NSPoint) -> Bool {
        if let p = panel, NSMouseInRect(mouse, p.frame.insetBy(dx: Self.mainHalo, dy: Self.mainHalo), false) {
            return true
        }
        if let q = peekPanel, q.isVisible, NSMouseInRect(mouse, q.frame.insetBy(dx: Self.peekHalo, dy: Self.peekHalo), false) {
            return true
        }
        if let r = repeatPanel, r.isVisible, NSMouseInRect(mouse, r.frame.insetBy(dx: Self.repeatHalo, dy: Self.repeatHalo), false) {
            return true
        }
        for aux in auxiliaryAttachedWindows() {
            if NSMouseInRect(mouse, aux.frame.insetBy(dx: -4, dy: -4), false) {
                return true
            }
        }
        return false
    }

    private func elevateAuxiliaryWindowIfNeeded(_ window: NSWindow?) {
        guard let window, let panel else { return }
        let minLevel = panel.level.rawValue + 1
        if window.level.rawValue < minLevel {
            window.level = NSWindow.Level(rawValue: minLevel)
        }
    }

    private func closeActiveAuxiliaryPopovers() {
        let popovers = activePopovers.compactMap(\.popover)
        activePopovers.removeAll()
        for popover in popovers where popover.isShown {
            popover.performClose(nil)
        }
    }

    private func deactivateAppIfNoForegroundWindowVisible() {
        guard NSApp.isActive else { return }
        let ownedPanels: Set<ObjectIdentifier> = Set(
            [panel as NSWindow?, peekPanel as NSWindow?, repeatPanel as NSWindow?]
                .compactMap { $0 }
                .map(ObjectIdentifier.init)
        )
        let hasRegularForegroundWindow = NSApp.windows.contains { window in
            guard window.isVisible, !ownedPanels.contains(ObjectIdentifier(window)) else { return false }
            // Ignore non-activating panels, status bar windows, and HUD overlays
            if window is NSPanel { return false }
            let className = NSStringFromClass(type(of: window))
            if className.contains("StatusBar") || className.contains("Popover") { return false }
            return window.canBecomeMain
        }
        if !hasRegularForegroundWindow {
            NSApp.deactivate()
        }
    }

    private func scheduleAuxiliaryFocusReconcile(delayMilliseconds: Int) {
        auxiliaryReconcileTask?.cancel()
        auxiliaryReconcileTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            guard let self, !Task.isCancelled, self.isVisible, !self.appState.isDraggingRow else { return }
            if self.hasActiveAuxiliaryOverlay() {
                // Click was consumed by the popover's own remote XPC UI (e.g. Calendar picker menu).
                self.lastGlobalOutsideClickAt = .distantPast
                if NSApp.isActive {
                    self.didBecomeActiveDuringAuxiliaryOverlay = true
                }
                return
            }
            let panelKey = self.panel?.isKeyWindow == true
            let repeatKey = self.repeatPanel?.isKeyWindow == true
            let peekKey = self.peekPanel?.isKeyWindow == true
            if !panelKey && !repeatKey && !peekKey {
                self.dismiss(immediately: false)
            }
        }
    }

    private func handleAuxiliaryOverlayDidClose() {
        auxiliaryReconcileTask?.cancel()
        auxiliaryReconcileTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard let self, !Task.isCancelled, self.isVisible, !self.appState.isDraggingRow else { return }
            if self.hasActiveAuxiliaryOverlay() {
                return
            }
            if Date().timeIntervalSince(self.lastGlobalOutsideClickAt) < 0.40 {
                self.dismiss(immediately: false)
                return
            }
            if let repeatWin = self.repeatPanel, repeatWin.isVisible {
                if !repeatWin.isKeyWindow {
                    repeatWin.makeKey()
                }
            } else if let mainPanel = self.panel, !mainPanel.isKeyWindow {
                mainPanel.makeKey()
            }
        }
    }

    @objc private func handlePopoverWillShow(_ notification: Notification) {
        guard isVisible else { return }
        lastAuxiliaryActivityAt = Date()
        appState.isPointerHoverArmed = false
        if let popover = notification.object as? NSPopover {
            activePopovers.removeAll { $0.popover == nil || $0.popover === popover }
            activePopovers.append(WeakPopover(popover: popover))
            elevateAuxiliaryWindowIfNeeded(popover.contentViewController?.view.window)
        }
    }

    @objc private func handlePopoverDidShow(_ notification: Notification) {
        guard isVisible else { return }
        lastAuxiliaryActivityAt = Date()
        appState.isPointerHoverArmed = false
        if let popover = notification.object as? NSPopover {
            elevateAuxiliaryWindowIfNeeded(popover.contentViewController?.view.window)
        }
        if NSApp.isActive {
            didBecomeActiveDuringAuxiliaryOverlay = true
        }
    }

    @objc private func handlePopoverDidClose(_ notification: Notification) {
        if let popover = notification.object as? NSPopover {
            activePopovers.removeAll { $0.popover == nil || $0.popover === popover }
        }
        guard isVisible else { return }
        handleAuxiliaryOverlayDidClose()
    }

    @objc private func handleMenuDidBeginTracking(_ notification: Notification) {
        guard isVisible else { return }
        isTrackingAppMenu = true
        lastAuxiliaryActivityAt = Date()
        appState.isPointerHoverArmed = false
    }

    @objc private func handleMenuDidEndTracking(_ notification: Notification) {
        isTrackingAppMenu = false
        guard isVisible else { return }
        lastAuxiliaryActivityAt = Date()
        scheduleAuxiliaryFocusReconcile(delayMilliseconds: 420)
    }

    @objc private func handleAuxiliaryWindowDidBecomeKey(_ notification: Notification) {
        guard isVisible, let window = notification.object as? NSWindow else { return }
        if window === panel || window === peekPanel || window === repeatPanel { return }
        if auxiliaryAttachedWindows().contains(where: { $0 === window }) {
            lastAuxiliaryActivityAt = Date()
            appState.isPointerHoverArmed = false
            elevateAuxiliaryWindowIfNeeded(window)
            if NSApp.isActive {
                didBecomeActiveDuringAuxiliaryOverlay = true
            }
        }
    }

    @objc private func handleAuxiliaryWindowWillClose(_ notification: Notification) {
        guard isVisible, let window = notification.object as? NSWindow else { return }
        if window === panel || window === peekPanel || window === repeatPanel { return }
        let className = NSStringFromClass(type(of: window))
        let isRelevantAuxiliary = window.parent === panel
            || window.parent === peekPanel
            || window.parent === repeatPanel
            || className.contains("Popover")
            || className.contains("DataDetector")
            || className.contains("DDAction")
            || className.contains("DDPreview")
            || className.contains("Lookup")
            || className.contains("Sharing")
            || className.contains("SHK")
            || className.contains("AirDrop")
            || className.contains("RemoteView")
        if isRelevantAuxiliary {
            handleAuxiliaryOverlayDidClose()
        }
    }

    @objc private func handleWorkspaceDidActivateApplication(_ notification: Notification) {
        guard isVisible else { return }
        if NativeSharingService.isShareInteractionActive {
            return
        }
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if app.bundleIdentifier == Bundle.main.bundleIdentifier {
            if hasActiveAuxiliaryOverlay() || isWithinAuxiliaryLaunchGraceWindow() {
                didBecomeActiveDuringAuxiliaryOverlay = true
            }
            return
        }
        // User explicitly switched to another app (e.g. Calendar via "Show in Calendar", Safari, or Cmd+Tab)
        dismiss(immediately: false)
    }

    // MARK: - Panel Construction & Fixed-Height Placement

    private func ensurePanel() -> FloatingClipboardPanel {
        if let existing = panel {
            return existing
        }

        let initialWindowSize = NSSize(
            width: Self.panelWidth + Self.mainHalo * 2,
            height: Self.fixedPanelHeight + Self.mainHalo * 2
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
        ScreenSharingStealthCoordinator.shared.apply(to: panel)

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

    private func resolvedFixedCardHeight(within visible: NSRect, margin: CGFloat) -> CGFloat {
        max(240, min(Self.fixedPanelHeight, visible.height - margin * 2))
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
            let height = resolvedFixedCardHeight(within: visible, margin: margin)
            let x = visible.midX - size.width / 2
            let topOffset = max(84, visible.height * 0.18)
            let y = visible.maxY - topOffset - height
            let frame = clampFrame(NSRect(x: x, y: y, width: size.width, height: height), within: visible, margin: margin)
            return (frame, false)
        }
    }

    private func anchorNearRect(_ anchor: NSRect, cardSize size: NSSize, margin: CGFloat) -> (frame: NSRect, flippedAbove: Bool) {
        let screen = screenContaining(point: NSPoint(x: anchor.midX, y: anchor.midY))
        let visible = screen.visibleFrame
        let height = resolvedFixedCardHeight(within: visible, margin: margin)

        let x = anchor.minX - 6
        var y = anchor.minY - height - 6
        var flippedAbove = false

        if y < visible.minY + margin {
            let aboveY = anchor.maxY + 6
            if aboveY + height <= visible.maxY - margin {
                y = aboveY
                flippedAbove = true
            }
        }

        let frame = clampFrame(NSRect(x: x, y: y, width: size.width, height: height), within: visible, margin: margin)
        return (frame, flippedAbove)
    }

    private func anchorNearMouse(cardSize size: NSSize, margin: CGFloat) -> (frame: NSRect, flippedAbove: Bool) {
        let mouse = NSEvent.mouseLocation
        let screen = screenContaining(point: mouse)
        let visible = screen.visibleFrame
        let height = resolvedFixedCardHeight(within: visible, margin: margin)

        var x = mouse.x + 8
        if x + size.width > visible.maxX - margin {
            x = mouse.x - size.width - 8
        }

        var y = mouse.y - height - 8
        var flippedAbove = false
        if y < visible.minY + margin {
            let aboveY = mouse.y + 12
            if aboveY + height <= visible.maxY - margin {
                y = aboveY
                flippedAbove = true
            }
        }

        let frame = clampFrame(NSRect(x: x, y: y, width: size.width, height: height), within: visible, margin: margin)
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
            width: Self.peekWidth + Self.peekHalo * 2,
            height: Self.fixedPanelHeight + Self.peekHalo * 2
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
        p.delegate = self
        ScreenSharingStealthCoordinator.shared.apply(to: p)
        p.contentView = GlassSurfaceFactory.makePanelContentView(
            rootView: QuickPeekHostView(appState: appState, renderGate: peekRenderGate),
            haloInset: Self.peekHalo,
            cornerRadius: HoldVTheme.panelRadius,
            featherBlur: 8
        )
        p.contentView?.pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryDeepClick)
        self.peekPanel = p
        return p
    }

    private func handlePDFWatermarkPromptChanged(_ path: String?) {
        if path != nil {
            guard isVisible else { return }
            let peek = ensurePeekPanel()
            peek.allowKeyFocus = true
            if !peek.isVisible {
                showQuickPeek()
            }
            peek.makeKey()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.appState.pendingPDFWatermarkPath != nil else { return }
                self.peekPanel?.allowKeyFocus = true
                self.peekPanel?.makeKey()
            }
        } else {
            peekPanel?.allowKeyFocus = false
            peekPanel?.makeFirstResponder(nil)
            if isVisible {
                panel?.makeKey()
            }
        }
    }

    private func showQuickPeek() {
        guard let mainPanel = panel, isVisible,
              appState.selectedMatch != nil else {
            return
        }

        let peek = ensurePeekPanel()
        peekRenderGate.isActive = true
        MediaGestureRouter.shared.setQuickPeekVisible(true)

        peekAnimationGeneration &+= 1
        let placedOnRight = repositionQuickPeek(peek, beside: mainPanel)
        lastPeekPlacedOnRight = placedOnRight

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !peek.isVisible {
            peek.alphaValue = 0.0
        }
        peek.contentView?.layoutSubtreeIfNeeded()
        syncSiblingShadowSuppression(peekVisibleOverride: true)
        // Order directly behind Window 1 so Window 2 glides smoothly out from behind Window 1's frosted edge
        peek.order(.below, relativeTo: mainPanel.windowNumber)
        if let misty = peek.contentView as? MistyGlassContainerView {
            misty.animateSideEnter(fromLeft: placedOnRight, reduceMotion: reduceMotion)
        } else {
            peek.alphaValue = 1.0
        }
    }

    private func hideQuickPeek(immediately: Bool = false, duration: CFTimeInterval = 0.19) {
        MediaGestureRouter.shared.setQuickPeekVisible(false)
        guard let peek = peekPanel, peek.isVisible else {
            peekRenderGate.isActive = false
            return
        }
        peek.allowKeyFocus = false
        peek.makeFirstResponder(nil)
        peekAnimationGeneration &+= 1
        let gen = peekAnimationGeneration

        if immediately {
            (peek.contentView as? MistyGlassContainerView)?.resetMotionState()
            peek.orderOut(nil)
            peekRenderGate.isActive = false
            syncSiblingShadowSuppression(peekVisibleOverride: false)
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
                self.peekRenderGate.isActive = false
                self.syncSiblingShadowSuppression(peekVisibleOverride: false)
            }
        } else {
            peek.orderOut(nil)
            peekRenderGate.isActive = false
            syncSiblingShadowSuppression(peekVisibleOverride: false)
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
        let computed = computePeekWindowFrame(besideVisibleMain: visibleMain)
        peek.setFrame(computed.frame, display: true)
        lastPeekPlacedOnRight = computed.placedOnRight
        syncSiblingShadowSuppression()
        return computed.placedOnRight
    }

    /// Computes Quick Peek's exact outer window frame so its card height matches the Main List Panel
    /// pixel-for-pixel (aligned top-to-top and bottom-to-bottom), forming a symmetrical twin-pane console.
    private func computePeekWindowFrame(besideVisibleMain visibleMain: NSRect) -> (frame: NSRect, placedOnRight: Bool) {
        let screen = screenContaining(point: NSPoint(x: visibleMain.midX, y: visibleMain.midY))
        let visible = screen.visibleFrame
        let gap: CGFloat = 8
        let margin: CGFloat = 10

        var placedOnRight = true
        var x = visibleMain.maxX + gap
        if x + Self.peekWidth > visible.maxX - margin {
            x = visibleMain.minX - Self.peekWidth - gap
            placedOnRight = false
        }

        // Both the Main List Panel and Quick Peek Preview Panel share the exact same fixed height
        // and stay aligned top-to-top and bottom-to-bottom pixel-for-pixel.
        let cardHeight = visibleMain.height
        let minX = visible.minX + margin
        let maxX = max(minX, visible.maxX - Self.peekWidth - margin)
        let clampedX = min(max(x, minX), maxX)
        let clampedY = min(max(visibleMain.minY, visible.minY), max(visible.minY, visible.maxY - cardHeight))

        let clampedCard = NSRect(x: clampedX, y: clampedY, width: Self.peekWidth, height: cardHeight)
        let windowFrame = clampedCard.insetBy(dx: -Self.peekHalo, dy: -Self.peekHalo)
        return (windowFrame, placedOnRight)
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
        ScreenSharingStealthCoordinator.shared.apply(to: r)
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
        syncSiblingShadowSuppression(repeatVisibleOverride: true)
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
            syncSiblingShadowSuppression(repeatVisibleOverride: false)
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
                self.syncSiblingShadowSuppression(repeatVisibleOverride: false)
            }
        } else {
            repeatWin.orderOut(nil)
            syncSiblingShadowSuppression(repeatVisibleOverride: false)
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
        let visibleMain = mainPanel.frame.insetBy(dx: Self.mainHalo, dy: Self.mainHalo)
        let peekFrame = (peek?.isVisible == true) ? peek?.frame : nil
        let computed = computeRepeatWindowFrame(relativeToPeekWindowFrame: peekFrame, visibleMain: visibleMain)
        repeatWin.setFrame(computed.frame, display: true)
        lastRepeatPlacedBelow = computed.placedBelow
        syncSiblingShadowSuppression()
        return computed.placedBelow
    }

    /// Synchronizes sibling-facing shadow fade masks across Window 1 (Main List), Window 2 (Quick Peek),
    /// and Window 3 (Repeat Dock) so their shadows stay lush on outer edges while cleanly fading to 0/255
    /// inside the 8pt twin-panel gap — eliminating any dark shadow band or vertical seam across adjacent glass.
    private func syncSiblingShadowSuppression(
        peekVisibleOverride: Bool? = nil,
        repeatVisibleOverride: Bool? = nil
    ) {
        let isPeekVisible = peekVisibleOverride ?? (peekPanel?.isVisible == true)
        let isRepeatVisible = repeatVisibleOverride ?? (repeatPanel?.isVisible == true)

        var mainEdges: MistyGlassContainerView.ShadowSuppressedEdges = []
        var peekEdges: MistyGlassContainerView.ShadowSuppressedEdges = []
        var repeatEdges: MistyGlassContainerView.ShadowSuppressedEdges = []

        if isPeekVisible {
            if lastPeekPlacedOnRight {
                mainEdges.insert(.right)
                peekEdges.insert(.left)
            } else {
                mainEdges.insert(.left)
                peekEdges.insert(.right)
            }
        }

        if isRepeatVisible {
            if isPeekVisible {
                if lastRepeatPlacedBelow {
                    peekEdges.insert(.bottom)
                    repeatEdges.insert(.top)
                } else {
                    peekEdges.insert(.top)
                    repeatEdges.insert(.bottom)
                }
            } else if let mainPanel = panel, let repeatWin = repeatPanel {
                if repeatWin.frame.midX >= mainPanel.frame.midX {
                    mainEdges.insert(.right)
                    repeatEdges.insert(.left)
                } else {
                    mainEdges.insert(.left)
                    repeatEdges.insert(.right)
                }
            }
        }

        (panel?.contentView as? MistyGlassContainerView)?.shadowSuppressedEdges = mainEdges
        (peekPanel?.contentView as? MistyGlassContainerView)?.shadowSuppressedEdges = peekEdges
        (repeatPanel?.contentView as? MistyGlassContainerView)?.shadowSuppressedEdges = repeatEdges
    }

    private func computeRepeatWindowFrame(
        relativeToPeekWindowFrame peekWindowFrame: NSRect?,
        visibleMain: NSRect
    ) -> (frame: NSRect, placedBelow: Bool) {
        let gap: CGFloat = 8
        let margin: CGFloat = 10

        let anchorRect: NSRect
        if let peekWindowFrame {
            anchorRect = peekWindowFrame.insetBy(dx: Self.peekHalo, dy: Self.peekHalo)
        } else {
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
            return (clampedCard.insetBy(dx: -Self.repeatHalo, dy: -Self.repeatHalo), true)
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
        return (windowFrame, placedBelow)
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

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(handlePopoverWillShow(_:)), name: NSPopover.willShowNotification, object: nil)
        nc.addObserver(self, selector: #selector(handlePopoverDidShow(_:)), name: NSPopover.didShowNotification, object: nil)
        nc.addObserver(self, selector: #selector(handlePopoverDidClose(_:)), name: NSPopover.didCloseNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleMenuDidBeginTracking(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleMenuDidEndTracking(_:)), name: NSMenu.didEndTrackingNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleAuxiliaryWindowDidBecomeKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleAuxiliaryWindowWillClose(_:)), name: NSWindow.willCloseNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWorkspaceDidActivateApplication(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        isObservingAuxiliaryNotifications = true

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return event }
            // Let auxiliary popovers (e.g. VisionKit Calendar/Maps/Contacts popover) handle
            // Return, Esc, arrows, and text input without HoldV hijacking them.
            if self.hasActiveAuxiliaryOverlay() {
                return event
            }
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
            self?.handlePointerMovedForHoverArming()
            return event
        }

        // Non-activating panels summoned over another foreground app (`NSApp.isActive == false`)
        // deliver `.mouseMoved` through the global event stream when no active-app responder owns
        // the pointer. Observing both streams (strictly while visible) guarantees hover never stalls.
        globalMouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handlePointerMovedForHoverArming()
            }
        }

        localMouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isVisible else { return event }
            if event.type == .rightMouseDown,
               (event.window === self.panel || event.window === self.peekPanel || event.window === self.repeatPanel) {
                self.lastAuxiliaryActivityAt = Date()
                self.appState.isPointerHoverArmed = false
            }
            if let peek = self.peekPanel, peek.isVisible, event.window === peek {
                if self.appState.pendingPDFWatermarkPath != nil {
                    peek.allowKeyFocus = true
                    if !peek.isKeyWindow {
                        peek.makeKey()
                    }
                    self.appState.isPointerHoverArmed = false
                } else if self.isPointInsideInteractiveNativePreview(in: peek, windowPoint: event.locationInWindow) {
                    // QLPreviewView (WKWebView / QLPDFContainerView) & PDFView require key-window focus
                    // so Excel sheet tabs, links, text drag-selection, and context menus work on the very first click.
                    peek.allowKeyFocus = true
                    if !peek.isKeyWindow {
                        peek.makeKey()
                    }
                    self.appState.isPointerHoverArmed = false
                } else if LiveTextSelectionBridge.shared.markInteractionIfInteractive(in: peek, windowPoint: event.locationInWindow) {
                    self.lastAuxiliaryActivityAt = Date()
                    self.appState.isPointerHoverArmed = false
                }
            } else if let mainPanel = self.panel,
                      event.window === mainPanel,
                      self.appState.pendingPDFWatermarkPath == nil {
                self.peekPanel?.allowKeyFocus = false
            }
            return event
        }

        localScrollWheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.isVisible else { return event }
            if event.window === self.panel {
                self.appState.notifyScrollWheelActivity()
            }
            return event
        }

        globalMouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible, !self.appState.isDraggingRow else { return }
                let mouse = NSEvent.mouseLocation
                if self.isPointInsidePanelFamily(mouse) { return }
                if self.hasActiveAuxiliaryOverlay() {
                    // Remote XPC views inside DataDetectors popovers (e.g. Calendar picker menus)
                    // can receive mouse clicks outside the host popover frame. Defer briefly so
                    // genuine outside clicks still dismiss right after the popover closes, while
                    // clicks inside DataDetectors sub-menus keep everything open.
                    self.lastGlobalOutsideClickAt = Date()
                    self.scheduleAuxiliaryFocusReconcile(delayMilliseconds: 160)
                    return
                }
                self.dismiss(immediately: false)
            }
        }
    }

    private func removeEventMonitors() {
        if isObservingAuxiliaryNotifications {
            NotificationCenter.default.removeObserver(self)
            NSWorkspace.shared.notificationCenter.removeObserver(
                self,
                name: NSWorkspace.didActivateApplicationNotification,
                object: nil
            )
            isObservingAuxiliaryNotifications = false
        }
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
        if let globalMouseMoveMonitor {
            NSEvent.removeMonitor(globalMouseMoveMonitor)
            self.globalMouseMoveMonitor = nil
        }
        if let localMouseDownMonitor {
            NSEvent.removeMonitor(localMouseDownMonitor)
            self.localMouseDownMonitor = nil
        }
        if let localScrollWheelMonitor {
            NSEvent.removeMonitor(localScrollWheelMonitor)
            self.localScrollWheelMonitor = nil
        }
        if let globalMouseDownMonitor {
            NSEvent.removeMonitor(globalMouseDownMonitor)
            self.globalMouseDownMonitor = nil
        }
    }

    private func handlePointerMovedForHoverArming() {
        guard isVisible else { return }
        if hasVisibleBlockingOverlay() {
            appState.isPointerHoverArmed = false
            return
        }
        if let anchor = lastMousePositionWhenOpened {
            let current = NSEvent.mouseLocation
            let dist = hypot(current.x - anchor.x, current.y - anchor.y)
            if dist > 2.5 {
                appState.isPointerHoverArmed = true
                lastMousePositionWhenOpened = nil
                appState.selectHoveredRowIfArmed()
            }
        } else if !appState.isPointerHoverArmed {
            appState.isPointerHoverArmed = true
            appState.selectHoveredRowIfArmed()
        }
    }

    private func hasVisibleBlockingOverlay() -> Bool {
        if isTrackingAppMenu || LiveTextSelectionBridge.shared.isOverlayMenuOpen {
            return true
        }
        if !activePopovers.isEmpty {
            activePopovers.removeAll { $0.popover == nil || $0.popover?.isShown == false }
            if !activePopovers.isEmpty {
                return true
            }
        }
        return Self.hasVisibleNonTooltipChildWindow(on: peekPanel)
            || Self.hasVisibleNonTooltipChildWindow(on: panel)
    }

    private static func hasVisibleNonTooltipChildWindow(on window: NSWindow?) -> Bool {
        guard let children = window?.childWindows, !children.isEmpty else { return false }
        return children.contains { child in
            guard child.isVisible, child.alphaValue > 0.01 else { return false }
            let className = NSStringFromClass(type(of: child))
            return !className.localizedCaseInsensitiveContains("ToolTip")
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let code = Int(event.keyCode)

        // Reset double-Cmd+V window whenever any other key is pressed
        if !(flags == .command && code == kVK_ANSI_V) {
            lastCommandVTapAt = nil
        }

        // Inline PDF Watermark prompt inside Quick Peek:
        // Only intercept Esc (when not composing IME) and Return (apply); pass all typing & ⌘A/C/V straight through!
        if appState.pendingPDFWatermarkPath != nil {
            if code == kVK_Escape {
                if peekFieldHasMarkedIMEText() {
                    return false
                }
                appState.cancelPDFWatermarkPrompt()
                return true
            }
            if code == kVK_Return || code == kVK_ANSI_KeypadEnter {
                if peekFieldHasMarkedIMEText() {
                    return false
                }
                appState.commitPDFWatermarkPrompt()
                return true
            }
            if peekPanel?.isKeyWindow == true {
                return false
            }
        }

        // Escape: cancel active drag -> cancel pending deletions -> cancel alias edit -> clear overrides -> close repeat strip -> clear search -> dismiss smoothly
        if code == kVK_Escape {
            if TextDragGhostController.shared.isActive {
                TextDragGhostController.shared.cancel()
                appState.isDraggingRow = false
                setDragDimmed(false)
                return true
            }
            if !appState.pendingDeletions.isEmpty {
                appState.cancelAllPendingDeletions(haptic: true)
                return true
            }
            if appState.editingAliasItem != nil {
                appState.cancelEditingAlias()
            } else if appState.activeImageMagicOverride != nil || appState.activeTextTranslationOverride != nil {
                appState.clearActiveImageMagicOverride()
            } else if appState.inspectedSubfilePath != nil {
                appState.inspectedSubfilePath = nil
            } else if !appState.multiSelectedIDs.isEmpty {
                appState.clearMultiSelect()
            } else if appState.isRepeatStripVisible || appState.pendingRepeatCount > 1 {
                appState.dismissRepeatStrip(resetCount: true)
            } else if !appState.searchQuery.isEmpty {
                appState.searchQuery = ""
            } else if appState.activeCategory != .all {
                appState.activeCategory = .all
            } else {
                dismiss(immediately: false)
            }
            return true
        }

        if appState.editingAliasItem != nil {
            if code == kVK_Return || code == kVK_ANSI_KeypadEnter {
                appState.saveEditingAlias()
                return true
            }
            return false
        }

        // Space (when search bar is empty and not composing IME) -> Toggle Quick Peek preview card
        if flags.isEmpty && code == kVK_Space
            && appState.searchQuery.isEmpty
            && repeatPanel?.isKeyWindow != true
            && !searchFieldHasMarkedIMEText() {
            if !event.isARepeat {
                appState.toggleQuickPeek()
            }
            return true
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

        // Enter / Shift+Enter -> Paste original or plain text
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

        // Cmd + D -> Inline rose-coral countdown delete on hovered/selected row (click cancel icon or Esc to abort)
        if flags == .command && code == kVK_ANSI_D {
            if !event.isARepeat {
                appState.togglePendingDeleteForHoveredOrSelected()
            }
            return true
        }

        // Cmd + Backspace -> Delete selected item (with Undo)
        if flags == .command && (code == kVK_Delete || code == kVK_ForwardDelete) {
            appState.deleteSelected()
            return true
        }

        // Cmd + Left/Right -> Switch category filter when search is empty
        if flags == .command && appState.searchQuery.isEmpty {
            if code == kVK_LeftArrow {
                appState.cycleCategory(delta: -1)
                return true
            }
            if code == kVK_RightArrow {
                appState.cycleCategory(delta: 1)
                return true
            }
        }

        // Cmd + Z -> Cancel active ⌘D countdown first, otherwise undo recent clipboard item delete
        if flags == .command && code == kVK_ANSI_Z && appState.searchQuery.isEmpty {
            if appState.cancelMostRecentPendingDeletion() {
                return true
            }
            if appState.lastDeletedItem != nil {
                appState.undoLastDelete()
                return true
            }
        }

        // Cmd + C -> Copy active preview selection (PDF / Quick Look / Live Text) if present,
        // otherwise copy selected item without auto-pasting
        if flags == .command && code == kVK_ANSI_C {
            if let peek = peekPanel, peek.isKeyWindow {
                if handleCopyFromInteractiveNativePreview(in: peek) {
                    return true
                }
            }
            if !searchFieldHasSelectedText() {
                let liveSelected = LiveTextSelectionBridge.shared.selectedText
                if !liveSelected.isEmpty {
                    appState.copyCustomTextOnly(
                        liveSelected,
                        label: L10n.pick(zh: "选中文字", en: "Selected Text")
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

        // If user clicked inside Quick Look / PDF preview and now starts typing to search,
        // smoothly hand key focus back to the main list search bar.
        if flags.subtracting([.shift, .capsLock]).isEmpty,
           let chars = event.charactersIgnoringModifiers,
           !chars.isEmpty,
           code != kVK_Space {
            if peekPanel?.isKeyWindow == true {
                peekPanel?.allowKeyFocus = false
                panel?.makeKey()
            }
        }

        return false
    }

    private func isPointInsideInteractiveNativePreview(in window: NSWindow, windowPoint: NSPoint) -> Bool {
        guard let hit = window.contentView?.hitTest(windowPoint) else { return false }
        var cur: NSView? = hit
        while let v = cur {
            if v is QLPreviewView || v is WKWebView || v is PDFView {
                return true
            }
            cur = v.superview
        }
        return false
    }

    private func handleCopyFromInteractiveNativePreview(in peek: QuickPeekPanel) -> Bool {
        guard let content = peek.contentView else { return false }

        if let pdf = findView(ofType: PDFView.self, in: content),
           let selected = pdf.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !selected.isEmpty {
            appState.copyCustomTextOnly(
                selected,
                label: L10n.pick(zh: "选中文字", en: "Selected Text")
            )
            return true
        }

        if let wk = findView(ofType: WKWebView.self, in: content) {
            wk.evaluateJavaScript("window.getSelection ? window.getSelection().toString() : ''") { [weak self] result, _ in
                Task { @MainActor in
                    guard let self else { return }
                    if let selected = (result as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !selected.isEmpty {
                        self.appState.copyCustomTextOnly(
                            selected,
                            label: L10n.pick(zh: "选中文字", en: "Selected Text")
                        )
                    } else {
                        self.appState.commitSelection(mode: .copyOnly)
                    }
                }
            }
            return true
        }

        return false
    }

    private func findView<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
        if let match = root as? T {
            return match
        }
        for sub in root.subviews {
            if let found = findView(ofType: type, in: sub) {
                return found
            }
        }
        return nil
    }

    private func searchFieldHasMarkedIMEText() -> Bool {
        if let textView = panel?.firstResponder as? NSTextView, textView.hasMarkedText() {
            return true
        }
        return false
    }

    private func peekFieldHasMarkedIMEText() -> Bool {
        if let textView = peekPanel?.firstResponder as? NSTextView, textView.hasMarkedText() {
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
