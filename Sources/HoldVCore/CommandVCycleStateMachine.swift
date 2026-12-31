import Foundation

/// Actions emitted by `CommandVCycleStateMachine` when handling `⌘V` cycling gestures
/// (hold `⌘`, tap `V` once for normal paste on `⌘` release, or tap `V` repeatedly to cycle like `⌘Tab`).
public enum CommandVCycleAction: Equatable, Sendable {
    /// Replay a native `⌘V` to paste the latest clipboard item without opening the popup.
    case pasteLatest
    /// Open the clipboard popup in modifier-cycling mode and advance selection to the next item.
    case openAndCycleNext
    /// Advance selection to the next item while the popup is open in modifier-cycling mode.
    case cycleNext
    /// Move selection to the previous item (`⇧⌘V`) while the popup is open in modifier-cycling mode.
    case cyclePrevious
    /// Commit (paste) the currently highlighted item and close the popup when `⌘` is released.
    case commitSelection
    /// Cancel cycling and dismiss the popup without pasting (e.g. on `Esc`).
    case cancelCycle
}

/// Pure, UI-free state machine for Hold-⌘ + Tap-V cycling (`CommandVMode.alwaysOpen`).
///
/// Gesture contract:
/// - Single tap `⌘V` then release `⌘` -> pastes latest item natively with zero popup flash.
/// - Hold `⌘` and tap `V` a second time -> opens the popup and highlights the 2nd item.
/// - Keep holding `⌘` and tap `V` / `⇧V` -> cycles forward / backward through history.
/// - Release `⌘` -> commits the highlighted item and dismisses the popup.
/// - Press `Esc` -> cancels any pending paste or active cycling session without pasting.
/// - Press another shortcut while armed (e.g. `⌘V` immediately followed by `⌘S`) ->
///   commits the pending paste first and passes the new key through so key ordering stays intact.
public struct CommandVCycleStateMachine: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case armedWaitingVUp
        case armedWaitingNextOrCommandUp
        case cyclingWaitingVUp
        case cyclingIdle
        case swallowingTrailingV
    }

    public struct StepResult: Equatable, Sendable {
        public let passThrough: Bool
        public let actions: [CommandVCycleAction]

        public init(passThrough: Bool, actions: [CommandVCycleAction] = []) {
            self.passThrough = passThrough
            self.actions = actions
        }
    }

    public private(set) var state: State = .idle

    public init(state: State = .idle) {
        self.state = state
    }

    /// True whenever the state machine owns an in-flight armed or cycling gesture.
    public var isActive: Bool {
        state != .idle
    }

    /// True once the 2nd `V` tap has opened the cycling popup and `⌘` has not yet been released.
    public var isCycling: Bool {
        switch state {
        case .cyclingWaitingVUp, .cyclingIdle:
            return true
        case .idle, .armedWaitingVUp, .armedWaitingNextOrCommandUp, .swallowingTrailingV:
            return false
        }
    }

    /// Handles a `V` keyDown event while `⌘` is held (with no `⌥` or `⌃` modifiers).
    public mutating func handleVKeyDown(shiftPressed: Bool, isRepeat: Bool) -> StepResult {
        switch state {
        case .idle:
            // Never intercept native Shift+Cmd+V ("Paste and Match Style") when idle,
            // and never arm on key auto-repeat.
            guard !shiftPressed, !isRepeat else {
                return StepResult(passThrough: true)
            }
            state = .armedWaitingVUp
            return StepResult(passThrough: false)

        case .armedWaitingVUp:
            // Swallow key-repeat while the first V press is still physically held down.
            return StepResult(passThrough: false)

        case .armedWaitingNextOrCommandUp:
            guard !isRepeat else {
                return StepResult(passThrough: false)
            }
            state = .cyclingWaitingVUp
            return StepResult(passThrough: false, actions: [.openAndCycleNext])

        case .cyclingWaitingVUp:
            // Ignore auto-repeat until V is released so each physical tap advances cleanly by 1.
            return StepResult(passThrough: false)

        case .cyclingIdle:
            guard !isRepeat else {
                return StepResult(passThrough: false)
            }
            state = .cyclingWaitingVUp
            let action: CommandVCycleAction = shiftPressed ? .cyclePrevious : .cycleNext
            return StepResult(passThrough: false, actions: [action])

        case .swallowingTrailingV:
            return StepResult(passThrough: false)
        }
    }

    /// Handles a `V` keyUp event.
    public mutating func handleVKeyUp() -> StepResult {
        switch state {
        case .idle:
            return StepResult(passThrough: true)

        case .armedWaitingVUp:
            state = .armedWaitingNextOrCommandUp
            return StepResult(passThrough: false)

        case .cyclingWaitingVUp:
            state = .cyclingIdle
            return StepResult(passThrough: false)

        case .swallowingTrailingV:
            state = .idle
            return StepResult(passThrough: false)

        case .armedWaitingNextOrCommandUp, .cyclingIdle:
            return StepResult(passThrough: false)
        }
    }

    /// Handles `flagsChanged` when the `⌘` modifier is no longer pressed.
    public mutating func handleCommandReleased() -> StepResult {
        switch state {
        case .idle, .swallowingTrailingV:
            return StepResult(passThrough: true)

        case .armedWaitingVUp:
            // User released Cmd slightly before releasing V on a quick tap -> paste latest.
            state = .swallowingTrailingV
            return StepResult(passThrough: true, actions: [.pasteLatest])

        case .armedWaitingNextOrCommandUp:
            // Normal single Cmd+V tap completed -> paste latest without ever showing the popup.
            state = .idle
            return StepResult(passThrough: true, actions: [.pasteLatest])

        case .cyclingWaitingVUp:
            state = .swallowingTrailingV
            return StepResult(passThrough: true, actions: [.commitSelection])

        case .cyclingIdle:
            state = .idle
            return StepResult(passThrough: true, actions: [.commitSelection])
        }
    }

    /// Handles any non-`V` keyDown event while the state machine is active.
    public mutating func handleOtherKeyDown(isEscape: Bool) -> StepResult {
        switch state {
        case .idle:
            return StepResult(passThrough: true)

        case .armedWaitingVUp:
            if isEscape {
                state = .swallowingTrailingV
                return StepResult(passThrough: false)
            }
            // Flush the pending paste first so rapid combos like Cmd+V -> Cmd+S stay in order.
            state = .swallowingTrailingV
            return StepResult(passThrough: true, actions: [.pasteLatest])

        case .armedWaitingNextOrCommandUp:
            if isEscape {
                state = .idle
                return StepResult(passThrough: false)
            }
            state = .idle
            return StepResult(passThrough: true, actions: [.pasteLatest])

        case .cyclingWaitingVUp:
            if isEscape {
                state = .swallowingTrailingV
                return StepResult(passThrough: false, actions: [.cancelCycle])
            }
            // Allow panel keyboard navigation (e.g. arrow keys / quick slots) while cycling.
            return StepResult(passThrough: true)

        case .cyclingIdle:
            if isEscape {
                state = .idle
                return StepResult(passThrough: false, actions: [.cancelCycle])
            }
            return StepResult(passThrough: true)

        case .swallowingTrailingV:
            return StepResult(passThrough: true)
        }
    }

    /// Called if the floating panel closes externally (e.g. clicking an item or clicking outside)
    /// while `⌘` is still held down.
    public mutating func handlePanelDismissedExternally() {
        switch state {
        case .cyclingWaitingVUp:
            state = .swallowingTrailingV
        case .cyclingIdle:
            state = .idle
        case .idle, .armedWaitingVUp, .armedWaitingNextOrCommandUp, .swallowingTrailingV:
            break
        }
    }

    /// Resets all in-flight state (e.g. tap disabled, app activated, or mode switched).
    public mutating func reset() {
        state = .idle
    }
}
