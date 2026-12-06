import AppKit
import Carbon.HIToolbox
import HoldVCore
import Foundation
import os

enum CommandVPanelContext {
    case closed
    case openHoldingCommand
    case openFreeBrowsing
}

private struct TapEventSnapshot: Sendable {
    let typeRawValue: UInt32
    let keyCode: Int64
    let isRepeat: Bool
    let flagsRawValue: UInt64
    let userData: Int64

    var type: CGEventType? { CGEventType(rawValue: typeRawValue) }
    var flags: CGEventFlags { CGEventFlags(rawValue: flagsRawValue) }
}

/// Intercepts system `⌘V` via CGEventTap (requiring Accessibility permission) to support:
/// - `.longPress`: short tap `⌘V` replays native paste instantaneously; holding `⌘V` (~220ms) pops open HoldV at the cursor.
/// - `.alwaysOpen`: every `⌘V` pops open HoldV immediately (and holding `⌘` + tapping `V` cycles items like `⌘Tab`).
/// Automatically passes through HoldV's own synthetic `⌘V`, `⇧⌘V`, password fields (Secure Event Input), and Settings window.
final class CommandVInterceptor {
    private enum HoldState {
        case idle
        case pendingLongPress(timer: Timer)
        case triggeredPopupWaitingVUp
        case swallowingTrailingV
    }

    private let logger = Logger(subsystem: "com.holdv.app", category: "CommandVInterceptor")

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var state: HoldState = .idle

    var preferencesProvider: () -> AppPreferences
    var panelContextProvider: () -> CommandVPanelContext
    var onTriggerOpenPopup: () -> Void
    var onCycleNextItem: () -> Void

    private(set) var isRunning: Bool = false

    init(
        preferencesProvider: @escaping () -> AppPreferences,
        panelContextProvider: @escaping () -> CommandVPanelContext,
        onTriggerOpenPopup: @escaping () -> Void,
        onCycleNextItem: @escaping () -> Void
    ) {
        self.preferencesProvider = preferencesProvider
        self.panelContextProvider = panelContextProvider
        self.onTriggerOpenPopup = onTriggerOpenPopup
        self.onCycleNextItem = onCycleNextItem
    }

    /// Starts or stops the CGEventTap based on current preferences and Accessibility trust.
    @discardableResult
    func syncWithEnvironment() -> Bool {
        let prefs = preferencesProvider()
        guard prefs.commandVMode != .disabled, AccessibilityService.isTrusted else {
            stop()
            return false
        }

        if isRunning, let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: true)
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

        let keyboardMask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        // Raw type 29 (`kCGEventGesture`) carries trackpad pinch (`.magnify`) and two-finger tap (`.smartMagnify`),
        // allowing HoldV's non-activating Quick Peek media stage to consume trackpad zoom gestures cleanly
        // without accidentally zooming the active app underneath.
        let combinedMask: CGEventMask = keyboardMask | (1 << 29)

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }
            if type.rawValue == 29 {
                let consumed = MainActor.assumeIsolated {
                    MediaGestureRouter.shared.handleCGEventGesture(event)
                }
                return consumed ? nil : Unmanaged.passUnretained(event)
            }
            let snapshot = TapEventSnapshot(
                typeRawValue: type.rawValue,
                keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                flagsRawValue: event.flags.rawValue,
                userData: event.getIntegerValueField(.eventSourceUserData)
            )
            let passThrough = MainActor.assumeIsolated {
                let interceptor = Unmanaged<CommandVInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
                return interceptor.shouldPassThrough(snapshot)
            }
            return passThrough ? Unmanaged.passUnretained(event) : nil
        }

        var capturedGestures = true
        var tapOrNil = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: combinedMask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        )
        if tapOrNil == nil {
            capturedGestures = false
            tapOrNil = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: keyboardMask,
                callback: callback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            )
        }

        guard let tap = tapOrNil else {
            MediaGestureRouter.shared.isCGEventTapHandlingGestures = false
            logger.error("Failed to create CGEventTap for Command+V")
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            MediaGestureRouter.shared.isCGEventTapHandlingGestures = false
            return false
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        self.isRunning = true
        MediaGestureRouter.shared.isCGEventTapHandlingGestures = capturedGestures
        logger.info("CommandVInterceptor started (gestures=\(capturedGestures, privacy: .public))")
        return true
    }

    func stop() {
        resetHoldState()
        MediaGestureRouter.shared.isCGEventTapHandlingGestures = false
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
        }
        isRunning = false
    }

    // MARK: - Event Handling (MainActor via Main CFRunLoop)

    /// Returns `true` to pass the event through untouched, or `false` to swallow it.
    private func shouldPassThrough(_ snapshot: TapEventSnapshot) -> Bool {
        guard let type = snapshot.type else { return true }

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            resetHoldState()
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            logger.notice("Re-enabled CGEventTap after macOS suspension")
            return true
        }

        // Always pass through HoldV's own synthetic Cmd+V events instantaneously
        if snapshot.userData == AutoPasteService.syntheticEventMarker {
            return true
        }

        // Never interfere when user is interacting with HoldV's own Settings window
        if NSApp.isActive {
            resetHoldState()
            return true
        }

        let prefs = preferencesProvider()
        if prefs.commandVMode == .disabled {
            resetHoldState()
            return true
        }

        switch type {
        case .flagsChanged:
            handleFlagsChanged(snapshot.flags)
            return true

        case .keyDown:
            return handleKeyDown(snapshot, prefs: prefs)

        case .keyUp:
            return handleKeyUp(snapshot)

        default:
            return true
        }
    }

    private func handleFlagsChanged(_ flags: CGEventFlags) {
        // Fast typists often release Cmd a few ms before releasing V — replay paste immediately
        // and swallow trailing V repeats so no stray "v" is ever typed.
        if case .pendingLongPress(let timer) = state, !flags.contains(.maskCommand) {
            timer.invalidate()
            state = .swallowingTrailingV
            AutoPasteService.postImmediateCommandV()
        }
    }

    private func handleKeyDown(_ snapshot: TapEventSnapshot, prefs: AppPreferences) -> Bool {
        // Another key pressed while still holding Cmd+V -> commit the pending paste first so ordering stays exact.
        if snapshot.keyCode != Int64(kVK_ANSI_V) {
            if case .pendingLongPress(let timer) = state {
                timer.invalidate()
                state = .swallowingTrailingV
                AutoPasteService.postImmediateCommandV()
            }
            return true
        }

        // Key is V: swallow key repeats while in any active state until V is released.
        // If a fresh non-repeat Cmd+V arrives while panel is already open for free browsing,
        // clear any stale wait state so double-Cmd+V is always recognized cleanly.
        switch state {
        case .pendingLongPress, .swallowingTrailingV:
            return false
        case .triggeredPopupWaitingVUp:
            if !snapshot.isRepeat && panelContextProvider() == .openFreeBrowsing {
                state = .idle
            } else {
                return false
            }
        case .idle:
            break
        }

        // Only intercept exact Cmd+V (never touch Shift+Cmd+V, Option+Cmd+V, Ctrl+Cmd+V)
        let flags = snapshot.flags
        let isExactCommandV = flags.contains(.maskCommand)
            && !flags.contains(.maskShift)
            && !flags.contains(.maskAlternate)
            && !flags.contains(.maskControl)

        guard isExactCommandV, !snapshot.isRepeat else {
            return true
        }

        switch panelContextProvider() {
        case .openFreeBrowsing:
            // Panel is open and user is browsing/searching -> let Cmd+V paste into search field naturally
            return true

        case .openHoldingCommand:
            // Panel was opened via Cmd+V and Cmd is still held -> tap V again cycles down (Cmd+Tab feel)
            state = .triggeredPopupWaitingVUp
            onCycleNextItem()
            return false

        case .closed:
            switch prefs.commandVMode {
            case .disabled:
                return true

            case .alwaysOpen:
                state = .triggeredPopupWaitingVUp
                onTriggerOpenPopup()
                return false

            case .longPress:
                let delaySeconds = max(0.12, min(0.50, Double(prefs.commandVLongPressMs) / 1000.0))
                let timer = Timer(timeInterval: delaySeconds, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.fireLongPressTimer()
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                state = .pendingLongPress(timer: timer)
                return false
            }
        }
    }

    private func handleKeyUp(_ snapshot: TapEventSnapshot) -> Bool {
        guard snapshot.keyCode == Int64(kVK_ANSI_V) else {
            return true
        }

        switch state {
        case .pendingLongPress(let timer):
            // Clean short tap of Cmd+V -> replay native paste immediately!
            timer.invalidate()
            state = .idle
            AutoPasteService.postImmediateCommandV()
            return false

        case .triggeredPopupWaitingVUp, .swallowingTrailingV:
            state = .idle
            return false

        case .idle:
            return true
        }
    }

    private func fireLongPressTimer() {
        guard case .pendingLongPress = state else { return }
        state = .triggeredPopupWaitingVUp
        onTriggerOpenPopup()
    }

    private func resetHoldState() {
        if case .pendingLongPress(let timer) = state {
            timer.invalidate()
        }
        state = .idle
    }
}
