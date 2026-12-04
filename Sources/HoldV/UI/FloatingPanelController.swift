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

private struct QuickPeekHostView: View {
    @Bindable var appState: AppState

    var body: some View {
        Group {
            if let item = appState.selectedMatch?.item {
                QuickPeekView(appState: appState, item: item)
            } else {
                Color.clear.frame(width: 340, height: 264)
            }
        }
    }
}

final class FloatingPanelController: NSObject, NSWindowDelegate {
    static let panelWidth: CGFloat = 320
    private static let mainHalo = GlassSurfaceFactory.mainHaloInset
    private static let peekSize = NSSize(width: 340, height: 264)
    private static let peekHalo = GlassSurfaceFactory.peekHaloInset

    private let appState: AppState
    private var panel: FloatingClipboardPanel?
    private var peekPanel: QuickPeekPanel?

    private var localKeyMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalFlagsMonitor: Any?
    private var localMouseMoveMonitor: Any?
    private var globalMouseDownMonitor: Any?
    private var lastMousePositionWhenOpened: NSPoint?
    private var lastOpenedFlippedAbove = false
    private var lastPeekPlacedOnRight = true
    private var panelAnimationGeneration: Int = 0
    private var peekAnimationGeneration: Int = 0

    // Hold-modifier cycling state (Cmd+Tab-like muscle memory for Cmd+V / Option+V)
    private var isInitialHotkeyModifierHeld = false
    private var heldTriggerModifiers: HotKeyModifiers = []
    private var didCycleWhileHoldingModifier = false
    private var lastDismissedAt: Date = .distantPast

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    var commandVContext: CommandVPanelContext {
        guard isVisible else { return .closed }
        if isInitialHotkeyModifierHeld && heldTriggerModifiers == [.command] {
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
            self?.setQuickPeekVisible(visible)
        }
    }

    /// Triggered by CommandVInterceptor (long-press or always-open Cmd+V).
    func handleCommandVOpenPopup() {
        Haptics.tap(enabled: appState.preferences.playHapticFeedback)
        let cmdHeld = NSEvent.modifierFlags.contains(.command)
        show(
            anchoredTo: nil,
            heldModifiers: cmdHeld ? [.command] : []
        )
    }

    /// Triggered when user keeps holding Cmd after popup opened and taps V again.
    func handleCommandVCycleNext() {
        guard isVisible, isInitialHotkeyModifierHeld, heldTriggerModifiers == [.command] else { return }
        didCycleWhileHoldingModifier = true
        appState.isCyclingWithModifier = true
        appState.isQuickPeekVisible = false
        appState.moveSelection(delta: 1, wrap: true)
    }

    /// Dual-mode global hotkey handler (e.g. Option+V):
    /// - Quick tap `⌥V`: opens calmly so you can click, search, or arrow-select.
    /// - Hold `⌥` + tap `V` repeatedly, then release `⌥`: cycles through items and pastes on release (like `⌘Tab`)!
    func handleGlobalHotkeyTriggered() {
        if isVisible {
            if isInitialHotkeyModifierHeld && heldTriggerModifiers == appState.preferences.toggleHotKey.modifiers {
                didCycleWhileHoldingModifier = true
                appState.isCyclingWithModifier = true
                appState.isQuickPeekVisible = false
                appState.moveSelection(delta: 1, wrap: true)
            } else {
                dismiss(immediately: false)
            }
        } else {
            let hotkeyMods = appState.preferences.toggleHotKey.modifiers
            let pressed = !hotkeyMods.isEmpty && areModifiersPressed(hotkeyMods)
            show(
                anchoredTo: nil,
                heldModifiers: pressed ? hotkeyMods : []
            )
        }
    }

    /// Toggle anchored cleanly under a specific rect (e.g. menu bar icon left-click) or cursor.
    func toggle(anchoredTo anchorRect: NSRect? = nil) {
        if isVisible {
            dismiss(immediately: false)
        } else {
            // Avoid immediate reopen when mouseDown on the menu bar icon just dismissed the popover
            guard Date().timeIntervalSince(lastDismissedAt) > 0.22 else { return }
            show(anchoredTo: anchorRect, heldModifiers: [])
        }
    }

    func show(anchoredTo explicitAnchorRect: NSRect?, heldModifiers: HotKeyModifiers) {
        let panel = ensurePanel()
        appState.prepareForDisplay()

        heldTriggerModifiers = heldModifiers
        isInitialHotkeyModifierHeld = !heldModifiers.isEmpty
        didCycleWhileHoldingModifier = false

        let cardSize = NSSize(width: Self.panelWidth, height: appState.preferredPanelHeight)
        let placement: (frame: NSRect, flippedAbove: Bool)
        if let explicitAnchorRect {
            placement = anchorNearRect(explicitAnchorRect, cardSize: cardSize, margin: 8)
        } else {
            placement = computeTargetFrame(cardSize: cardSize)
        }

        let windowFrame = placement.frame.insetBy(dx: -Self.mainHalo, dy: -Self.mainHalo)
        lastOpenedFlippedAbove = placement.flippedAbove
        panelAnimationGeneration &+= 1

        lastMousePositionWhenOpened = NSEvent.mouseLocation
        installEventMonitors()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = 1.0
        panel.setFrame(windowFrame, display: true)
        panel.makeKeyAndOrderFront(nil)

        if let misty = panel.contentView as? MistyGlassContainerView {
            misty.animateEnter(fromTop: !placement.flippedAbove, reduceMotion: reduceMotion)
        }
    }

    func dismiss(immediately: Bool) {
        removeEventMonitors()
        hideQuickPeek(immediately: immediately)
        isInitialHotkeyModifierHeld = false
        heldTriggerModifiers = []
        didCycleWhileHoldingModifier = false
        appState.handlePanelDidClose()

        guard let panel, panel.isVisible else { return }
        lastDismissedAt = Date()
        panelAnimationGeneration &+= 1
        let gen = panelAnimationGeneration

        if immediately {
            (panel.contentView as? MistyGlassContainerView)?.resetMotionState()
            panel.orderOut(nil)
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let misty = panel.contentView as? MistyGlassContainerView {
            misty.animateExit(toTop: !lastOpenedFlippedAbove, reduceMotion: reduceMotion) { [weak self, weak panel] in
                guard let self, let panel, self.panelAnimationGeneration == gen else { return }
                panel.orderOut(nil)
                (panel.contentView as? MistyGlassContainerView)?.resetMotionState()
            }
        } else {
            panel.orderOut(nil)
        }
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        // Never dismiss prematurely while a SwiftUI Menu or contextMenu is tracking inside the panel.
        guard RunLoop.current.currentMode != .eventTracking else { return }
        if isVisible {
            dismiss(immediately: false)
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

    private func showQuickPeek() {
        guard let mainPanel = panel, mainPanel.isVisible, appState.selectedMatch != nil else { return }

        let peek: QuickPeekPanel
        if let existing = peekPanel {
            peek = existing
        } else {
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
            p.contentView = GlassSurfaceFactory.makePanelContentView(
                rootView: QuickPeekHostView(appState: appState),
                haloInset: Self.peekHalo,
                cornerRadius: 18,
                featherBlur: 7
            )
            self.peekPanel = p
            peek = p
        }

        peekAnimationGeneration &+= 1
        let placedOnRight = repositionQuickPeek(peek, beside: mainPanel)
        lastPeekPlacedOnRight = placedOnRight

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        peek.alphaValue = 1.0
        peek.orderFront(nil)
        if let misty = peek.contentView as? MistyGlassContainerView {
            misty.animateSideEnter(fromLeft: placedOnRight, reduceMotion: reduceMotion)
        }
    }

    private func hideQuickPeek(immediately: Bool = false) {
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
            misty.animateSideExit(toLeft: lastPeekPlacedOnRight, reduceMotion: reduceMotion) { [weak self, weak peek] in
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

    // MARK: - Modifier Hold & Event Interception

    private func areModifiersPressed(_ required: HotKeyModifiers, in flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) -> Bool {
        guard !required.isEmpty else { return false }
        if required.contains(.command) && !flags.contains(.command) { return false }
        if required.contains(.option)  && !flags.contains(.option)  { return false }
        if required.contains(.control) && !flags.contains(.control) { return false }
        if required.contains(.shift)   && !flags.contains(.shift)   { return false }
        return true
    }

    private func handleModifierFlagsChanged(_ flags: NSEvent.ModifierFlags) {
        guard isVisible, isInitialHotkeyModifierHeld else { return }
        if !areModifiersPressed(heldTriggerModifiers, in: flags) {
            isInitialHotkeyModifierHeld = false
            heldTriggerModifiers = []
            let shouldPasteNow = didCycleWhileHoldingModifier
            didCycleWhileHoldingModifier = false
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
                guard let self, self.isVisible else { return }
                let mouse = NSEvent.mouseLocation
                if let p = self.panel, NSMouseInRect(mouse, p.frame.insetBy(dx: Self.mainHalo, dy: Self.mainHalo), false) { return }
                if let q = self.peekPanel, q.isVisible, NSMouseInRect(mouse, q.frame.insetBy(dx: Self.peekHalo, dy: Self.peekHalo), false) { return }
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

        // Escape: clear search first if non-empty, otherwise dismiss smoothly
        if code == kVK_Escape {
            if !appState.searchQuery.isEmpty {
                appState.searchQuery = ""
            } else {
                dismiss(immediately: false)
            }
            return true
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
                appState.commitSelection(mode: .plainText)
                return true
            }
            if flags.isEmpty {
                appState.commitSelection(mode: .original)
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

        // Cmd + C -> Copy without auto-pasting (when no text selected in search field)
        if flags == .command && code == kVK_ANSI_C {
            if !searchFieldHasSelectedText() {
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
        if let textView = panel?.firstResponder as? NSTextView {
            return textView.selectedRange().length > 0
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
