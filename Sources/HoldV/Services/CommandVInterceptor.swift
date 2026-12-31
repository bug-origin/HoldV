import AppKit
import Carbon.HIToolbox
import HoldVCore
import Foundation
import os

nonisolated enum CommandVPanelContext: Sendable {
    case closed
    case openHoldingCommand
    case openFreeBrowsing
}

/// Thread-safe snapshot of MainActor state read by the dedicated CGEventTap thread in ~3ns.
private nonisolated struct TapSharedConfig: Sendable {
    var commandVMode: CommandVMode = .disabled
    var longPressDelaySeconds: TimeInterval = 0.22
    var panelContext: CommandVPanelContext = .closed
    var isAppActive: Bool = false
    var isTrusted: Bool = false
}

/// Dedicated high-priority (`userInteractive`) RunLoop engine for `CGEventTap`.
/// Runs completely off `CFRunLoopGetMain()` so heavy MainActor UI/preview/SQLite work can NEVER
/// stall system keyboard input or trigger macOS `tapDisabledByTimeout`!
private nonisolated final class CommandVTapEngine: @unchecked Sendable {
    enum HoldState {
        case idle
        case pendingLongPress(timer: CFRunLoopTimer)
        case triggeredPopupWaitingVUp
        case swallowingTrailingV
    }

    private let logger = Logger(subsystem: "com.holdv.app", category: "CommandVInterceptor")
    private let configLock = OSAllocatedUnfairLock(initialState: TapSharedConfig())

    // Owned exclusively by the dedicated tap thread once started (and torn down after thread stops).
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?
    private var holdState: HoldState = .idle
    private var cycleMachine = CommandVCycleStateMachine()

    // MainActor callbacks invoked asynchronously only when an actual HoldV action triggers.
    private let onDispatchCopyKeystroke: @Sendable () -> Void
    private let onDispatchTriggerOpenPopup: @Sendable () -> Void
    private let onDispatchOpenPopupAndCycleNext: @Sendable () -> Void
    private let onDispatchCycleNextItem: @Sendable () -> Void
    private let onDispatchCyclePreviousItem: @Sendable () -> Void
    private let onDispatchCommitCycle: @Sendable () -> Void
    private let onDispatchCancelCycle: @Sendable () -> Void

    init(
        onDispatchCopyKeystroke: @escaping @Sendable () -> Void,
        onDispatchTriggerOpenPopup: @escaping @Sendable () -> Void,
        onDispatchOpenPopupAndCycleNext: @escaping @Sendable () -> Void,
        onDispatchCycleNextItem: @escaping @Sendable () -> Void,
        onDispatchCyclePreviousItem: @escaping @Sendable () -> Void,
        onDispatchCommitCycle: @escaping @Sendable () -> Void,
        onDispatchCancelCycle: @escaping @Sendable () -> Void
    ) {
        self.onDispatchCopyKeystroke = onDispatchCopyKeystroke
        self.onDispatchTriggerOpenPopup = onDispatchTriggerOpenPopup
        self.onDispatchOpenPopupAndCycleNext = onDispatchOpenPopupAndCycleNext
        self.onDispatchCycleNextItem = onDispatchCycleNextItem
        self.onDispatchCyclePreviousItem = onDispatchCyclePreviousItem
        self.onDispatchCommitCycle = onDispatchCommitCycle
        self.onDispatchCancelCycle = onDispatchCancelCycle
    }

    func updateConfig(_ mutate: @Sendable (inout TapSharedConfig) -> Void) {
        let exitedHoldingCommand: Bool = configLock.withLock { cfg in
            let prev = cfg.panelContext
            mutate(&cfg)
            return prev == .openHoldingCommand && cfg.panelContext != .openHoldingCommand
        }
        if exitedHoldingCommand, let rl = tapRunLoop {
            CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                self?.cycleMachine.handlePanelDismissedExternally()
            }
            CFRunLoopWakeUp(rl)
        }
    }

    func start() -> Bool {
        stop()

        let keyboardMask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let engine = Unmanaged<CommandVTapEngine>.fromOpaque(userInfo).takeUnretainedValue()
            let passThrough = engine.handleTapEvent(type: type, event: event)
            return passThrough ? Unmanaged.passUnretained(event) : nil
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: keyboardMask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            logger.error("Failed to create keyboard CGEventTap for Command+V")
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }

        self.eventTap = tap
        self.runLoopSource = source

        let readySem = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            guard let self, let activeSource = self.runLoopSource, let activeTap = self.eventTap else {
                readySem.signal()
                return
            }
            let rl = CFRunLoopGetCurrent()
            self.tapRunLoop = rl
            CFRunLoopAddSource(rl, activeSource, .commonModes)
            CGEvent.tapEnable(tap: activeTap, enable: true)
            readySem.signal()

            CFRunLoopRun()

            self.resetHoldStateOnTapThread()
            CFRunLoopRemoveSource(rl, activeSource, .commonModes)
            self.tapRunLoop = nil
        }
        thread.name = "com.holdv.event-tap"
        thread.qualityOfService = .userInteractive
        self.tapThread = thread
        thread.start()

        _ = readySem.wait(timeout: .now() + 1.0)
        logger.info("CommandVInterceptor started on dedicated userInteractive RunLoop thread (keyboard-only)")
        return true
    }

    func ensureEnabled() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: true)
        }
    }

    func stop() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
        }
        if let rl = tapRunLoop {
            CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                self?.resetHoldStateOnTapThread()
                CFRunLoopStop(rl)
            }
            CFRunLoopWakeUp(rl)
        }
        self.runLoopSource = nil
        self.tapThread = nil
    }

    // MARK: - Dedicated Tap Thread Event Handling (Zero MainActor Blocking)

    private func handleTapEvent(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            resetHoldStateOnTapThread()
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            logger.notice("Re-enabled CGEventTap after macOS suspension")
            return true
        }

        // Ultra-fast bypass for HoldV's own synthetic Cmd+V events
        if event.getIntegerValueField(.eventSourceUserData) == AutoPasteService.syntheticEventMarker {
            return true
        }

        let cfg = configLock.withLock { $0 }

        // Never interfere when HoldV itself is foreground (Settings / Onboarding) or mode disabled
        if cfg.isAppActive || cfg.commandVMode == .disabled {
            if case .idle = holdState, !cycleMachine.isActive {} else {
                resetHoldStateOnTapThread()
            }
            return true
        }

        if cfg.commandVMode == .alwaysOpen {
            if case .idle = holdState {} else {
                if case .pendingLongPress(let timer) = holdState {
                    CFRunLoopTimerInvalidate(timer)
                }
                holdState = .idle
            }
            return handleCommandCycleTapEvent(type: type, event: event, cfg: cfg)
        } else if cycleMachine.isActive {
            cycleMachine.reset()
        }

        switch type {
        case .flagsChanged:
            if case .pendingLongPress(let timer) = holdState,
               !event.flags.contains(.maskCommand) {
                CFRunLoopTimerInvalidate(timer)
                holdState = .swallowingTrailingV
                dispatchShortTapCommandV(cfg: cfg)
            }
            return true

        case .keyDown:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            // 99.9% fast-path: normal typing returns in <50ns with zero dispatch!
            if case .idle = holdState,
               keyCode != Int64(kVK_ANSI_V),
               keyCode != Int64(kVK_ANSI_C),
               keyCode != Int64(kVK_ANSI_X) {
                return true
            }
            return handleKeyDown(keyCode: keyCode, event: event, cfg: cfg)

        case .keyUp:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            guard keyCode == Int64(kVK_ANSI_V) else {
                return true
            }
            return handleKeyUp(cfg: cfg)

        default:
            return true
        }
    }

    private func handleCommandCycleTapEvent(type: CGEventType, event: CGEvent, cfg: TapSharedConfig) -> Bool {
        switch type {
        case .flagsChanged:
            guard cycleMachine.isActive, !event.flags.contains(.maskCommand) else {
                return true
            }
            let result = cycleMachine.handleCommandReleased()
            executeCycleActions(result.actions, cfg: cfg)
            return result.passThrough

        case .keyDown:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            // 99.9% fast-path when idle: normal typing returns in <50ns with zero dispatch.
            if !cycleMachine.isActive,
               keyCode != Int64(kVK_ANSI_V),
               keyCode != Int64(kVK_ANSI_C),
               keyCode != Int64(kVK_ANSI_X) {
                return true
            }

            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let flags = event.flags

            // Observe Cmd+C / Cmd+X passively (ALWAYS pass through!) when not in a cycle gesture.
            if (keyCode == Int64(kVK_ANSI_C) || keyCode == Int64(kVK_ANSI_X)),
               !isRepeat,
               !cycleMachine.isActive,
               cfg.panelContext == .closed {
                if flags.contains(.maskCommand)
                    && !flags.contains(.maskShift)
                    && !flags.contains(.maskAlternate)
                    && !flags.contains(.maskControl) {
                    onDispatchCopyKeystroke()
                }
                return true
            }

            // Panel open in free-browsing mode (e.g. menu bar click / typing in search bar) ->
            // let Cmd+V paste naturally into the search box.
            if cfg.panelContext == .openFreeBrowsing && !cycleMachine.isActive {
                return true
            }

            if keyCode == Int64(kVK_ANSI_V) {
                let isCommandWithoutAltCtrl = flags.contains(.maskCommand)
                    && !flags.contains(.maskAlternate)
                    && !flags.contains(.maskControl)
                if isCommandWithoutAltCtrl {
                    let result = cycleMachine.handleVKeyDown(
                        shiftPressed: flags.contains(.maskShift),
                        isRepeat: isRepeat
                    )
                    executeCycleActions(result.actions, cfg: cfg)
                    return result.passThrough
                }
            }

            if cycleMachine.isActive {
                let result = cycleMachine.handleOtherKeyDown(isEscape: keyCode == Int64(kVK_Escape))
                executeCycleActions(result.actions, cfg: cfg)
                return result.passThrough
            }
            return true

        case .keyUp:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            guard keyCode == Int64(kVK_ANSI_V), cycleMachine.isActive else {
                return true
            }
            let result = cycleMachine.handleVKeyUp()
            executeCycleActions(result.actions, cfg: cfg)
            return result.passThrough

        default:
            return true
        }
    }

    private func executeCycleActions(_ actions: [CommandVCycleAction], cfg: TapSharedConfig) {
        for action in actions {
            switch action {
            case .pasteLatest:
                dispatchShortTapCommandV(cfg: cfg)
            case .openAndCycleNext:
                onDispatchOpenPopupAndCycleNext()
            case .cycleNext:
                onDispatchCycleNextItem()
            case .cyclePrevious:
                onDispatchCyclePreviousItem()
            case .commitSelection:
                onDispatchCommitCycle()
            case .cancelCycle:
                onDispatchCancelCycle()
            }
        }
    }

    private func handleKeyDown(keyCode: Int64, event: CGEvent, cfg: TapSharedConfig) -> Bool {
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let flags = event.flags

        // Observe Cmd+C / Cmd+X passively (ALWAYS pass through!) for low-latency clipboard capture.
        if (keyCode == Int64(kVK_ANSI_C) || keyCode == Int64(kVK_ANSI_X)),
           !isRepeat,
           cfg.panelContext == .closed {
            if flags.contains(.maskCommand)
                && !flags.contains(.maskShift)
                && !flags.contains(.maskAlternate)
                && !flags.contains(.maskControl) {
                onDispatchCopyKeystroke()
            }
            return true
        }

        // Another key pressed while still holding Cmd+V -> commit the pending paste first so ordering stays exact.
        if keyCode != Int64(kVK_ANSI_V) {
            if case .pendingLongPress(let timer) = holdState {
                CFRunLoopTimerInvalidate(timer)
                holdState = .swallowingTrailingV
                dispatchShortTapCommandV(cfg: cfg)
            }
            return true
        }

        // Key is V: swallow key repeats while in any active state until V is released.
        switch holdState {
        case .pendingLongPress, .swallowingTrailingV:
            return false
        case .triggeredPopupWaitingVUp:
            if !isRepeat && cfg.panelContext == .openFreeBrowsing {
                holdState = .idle
            } else {
                return false
            }
        case .idle:
            break
        }

        // Only intercept exact Cmd+V when closed (or Cmd+V / Shift+Cmd+V while already cycling).
        let isCommandWithoutAltCtrl = flags.contains(.maskCommand)
            && !flags.contains(.maskAlternate)
            && !flags.contains(.maskControl)
        let isShiftPressed = flags.contains(.maskShift)

        guard isCommandWithoutAltCtrl, !isRepeat else {
            return true
        }

        switch cfg.panelContext {
        case .openFreeBrowsing:
            // Panel is open and user is browsing/searching -> let Cmd+V paste into search field naturally
            return true

        case .openHoldingCommand:
            // Panel was opened via Cmd+V and Cmd is still held -> tap V / Shift+V cycles down / up (Cmd+Tab feel)
            holdState = .triggeredPopupWaitingVUp
            if isShiftPressed {
                onDispatchCyclePreviousItem()
            } else {
                onDispatchCycleNextItem()
            }
            return false

        case .closed:
            guard !isShiftPressed else { return true }
            switch cfg.commandVMode {
            case .disabled, .alwaysOpen:
                return true

            case .longPress:
                beginLongPressWindowOnTapThread(delaySeconds: cfg.longPressDelaySeconds)
                return false
            }
        }
    }

    private func handleKeyUp(cfg: TapSharedConfig) -> Bool {
        switch holdState {
        case .pendingLongPress(let timer):
            CFRunLoopTimerInvalidate(timer)
            holdState = .idle
            dispatchShortTapCommandV(cfg: cfg)
            return false

        case .triggeredPopupWaitingVUp, .swallowingTrailingV:
            holdState = .idle
            return false

        case .idle:
            return true
        }
    }

    private func beginLongPressWindowOnTapThread(delaySeconds: TimeInterval) {
        let clamped = max(0.12, min(0.50, delaySeconds))
        let fireDate = CFAbsoluteTimeGetCurrent() + clamped
        guard let timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, fireDate, 0, 0, 0, { [weak self] _ in
            guard let self else { return }
            guard case .pendingLongPress = self.holdState else { return }
            self.holdState = .triggeredPopupWaitingVUp
            self.onDispatchTriggerOpenPopup()
        }) else {
            return
        }
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
        holdState = .pendingLongPress(timer: timer)
    }

    private func dispatchShortTapCommandV(cfg: TapSharedConfig) {
        // Zero main-thread latency: replay native Cmd+V straight from the dedicated tap thread!
        AutoPasteService.postImmediateCommandV(isTrusted: cfg.isTrusted)
    }

    private func resetHoldStateOnTapThread() {
        if case .pendingLongPress(let timer) = holdState {
            CFRunLoopTimerInvalidate(timer)
        }
        holdState = .idle
        cycleMachine.reset()
    }
}

/// Intercepts system `⌘V` via a dedicated-thread CGEventTap (requiring Accessibility permission) to support:
/// - `.longPress`: short tap `⌘V` replays native paste instantaneously (0ms MainActor wait); holding `⌘V` (~220ms) pops open HoldV at the cursor.
/// - `.alwaysOpen`: single tap `⌘V` pastes natively on `⌘` release with zero popup flash; holding `⌘` and tapping `V` repeatedly pops open HoldV and cycles like `⌘Tab` (`⇧V` reverses, releasing `⌘` pastes).
/// Automatically passes through HoldV's own synthetic `⌘V`, `⇧⌘V`, password fields (Secure Event Input), and Settings window.
final class CommandVInterceptor {
    private let logger = Logger(subsystem: "com.holdv.app", category: "CommandVInterceptor")
    private var engine: CommandVTapEngine?
    nonisolated(unsafe) private var activeObservers: [NSObjectProtocol] = []

    var preferencesProvider: () -> AppPreferences
    var panelContextProvider: () -> CommandVPanelContext
    var onCopyKeystrokeObserved: (() -> Void)?
    var onTriggerOpenPopup: () -> Void
    var onOpenPopupAndCycleNext: () -> Void
    var onCycleNextItem: () -> Void
    var onCyclePreviousItem: () -> Void
    var onCommitCycle: () -> Void
    var onCancelCycle: () -> Void

    private(set) var isRunning: Bool = false

    init(
        preferencesProvider: @escaping () -> AppPreferences,
        panelContextProvider: @escaping () -> CommandVPanelContext,
        onCopyKeystrokeObserved: (() -> Void)? = nil,
        onTriggerOpenPopup: @escaping () -> Void,
        onOpenPopupAndCycleNext: @escaping () -> Void,
        onCycleNextItem: @escaping () -> Void,
        onCyclePreviousItem: @escaping () -> Void,
        onCommitCycle: @escaping () -> Void,
        onCancelCycle: @escaping () -> Void
    ) {
        self.preferencesProvider = preferencesProvider
        self.panelContextProvider = panelContextProvider
        self.onCopyKeystrokeObserved = onCopyKeystrokeObserved
        self.onTriggerOpenPopup = onTriggerOpenPopup
        self.onOpenPopupAndCycleNext = onOpenPopupAndCycleNext
        self.onCycleNextItem = onCycleNextItem
        self.onCyclePreviousItem = onCyclePreviousItem
        self.onCommitCycle = onCommitCycle
        self.onCancelCycle = onCancelCycle

        let nc = NotificationCenter.default
        let obs1 = nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.engine?.updateConfig { $0.isAppActive = true }
            }
        }
        let obs2 = nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.engine?.updateConfig { $0.isAppActive = false }
            }
        }
        self.activeObservers = [obs1, obs2]
    }

    deinit {
        let obs = activeObservers
        for o in obs {
            NotificationCenter.default.removeObserver(o)
        }
    }

    func updatePanelContext(_ context: CommandVPanelContext) {
        engine?.updateConfig { $0.panelContext = context }
    }

    private func pushFullSnapshotToEngine() {
        let prefs = preferencesProvider()
        let panelCtx = panelContextProvider()
        let isActive = NSApp?.isActive ?? false
        let trusted = AccessibilityService.isTrusted
        engine?.updateConfig {
            $0.commandVMode = prefs.commandVMode
            $0.longPressDelaySeconds = max(0.12, min(0.50, Double(prefs.commandVLongPressMs) / 1000.0))
            $0.panelContext = panelCtx
            $0.isAppActive = isActive
            $0.isTrusted = trusted
        }
    }

    /// Starts or stops the CGEventTap based on current preferences and Accessibility trust.
    @discardableResult
    func syncWithEnvironment() -> Bool {
        let prefs = preferencesProvider()
        guard prefs.commandVMode != .disabled, AccessibilityService.isTrusted else {
            stop()
            return false
        }

        if isRunning, let engine {
            pushFullSnapshotToEngine()
            engine.ensureEnabled()
            return true
        }

        return start()
    }

    @discardableResult
    func start() -> Bool {
        stop()
        guard AccessibilityService.isTrusted else {
            logger.debug("Skipping CommandVInterceptor start: Accessibility not trusted")
            return false
        }

        let eng = CommandVTapEngine(
            onDispatchCopyKeystroke: { [weak self] in
                DispatchQueue.main.async {
                    self?.onCopyKeystrokeObserved?()
                }
            },
            onDispatchTriggerOpenPopup: { [weak self] in
                DispatchQueue.main.async {
                    self?.onTriggerOpenPopup()
                }
            },
            onDispatchOpenPopupAndCycleNext: { [weak self] in
                DispatchQueue.main.async {
                    self?.onOpenPopupAndCycleNext()
                }
            },
            onDispatchCycleNextItem: { [weak self] in
                DispatchQueue.main.async {
                    self?.onCycleNextItem()
                }
            },
            onDispatchCyclePreviousItem: { [weak self] in
                DispatchQueue.main.async {
                    self?.onCyclePreviousItem()
                }
            },
            onDispatchCommitCycle: { [weak self] in
                DispatchQueue.main.async {
                    self?.onCommitCycle()
                }
            },
            onDispatchCancelCycle: { [weak self] in
                DispatchQueue.main.async {
                    self?.onCancelCycle()
                }
            }
        )
        self.engine = eng
        pushFullSnapshotToEngine()

        let started = eng.start()
        if !started {
            self.engine = nil
            self.isRunning = false
            return false
        }
        self.isRunning = true
        return true
    }

    func stop() {
        engine?.stop()
        engine = nil
        isRunning = false
    }
}
