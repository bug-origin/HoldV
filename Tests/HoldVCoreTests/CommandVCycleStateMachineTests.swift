import Foundation
import HoldVCore
import Testing

@Suite("Command+V Cycle State Machine")
struct CommandVCycleStateMachineTests {
    @Test("Single Cmd+V tap pastes latest on Cmd release without opening popup")
    func singleTapNormalPaste() {
        var sm = CommandVCycleStateMachine()

        let down = sm.handleVKeyDown(shiftPressed: false, isRepeat: false)
        #expect(!down.passThrough)
        #expect(down.actions.isEmpty)
        #expect(sm.state == .armedWaitingVUp)

        // Key auto-repeat while still holding first V is swallowed
        let rep = sm.handleVKeyDown(shiftPressed: false, isRepeat: true)
        #expect(!rep.passThrough)
        #expect(rep.actions.isEmpty)

        let up = sm.handleVKeyUp()
        #expect(!up.passThrough)
        #expect(up.actions.isEmpty)
        #expect(sm.state == .armedWaitingNextOrCommandUp)

        let release = sm.handleCommandReleased()
        #expect(release.passThrough)
        #expect(release.actions == [.pasteLatest])
        #expect(sm.state == .idle)
    }

    @Test("Fast single tap where Cmd releases before V still pastes once and swallows trailing V up")
    func fastSingleTapCmdReleasesBeforeV() {
        var sm = CommandVCycleStateMachine()

        _ = sm.handleVKeyDown(shiftPressed: false, isRepeat: false)
        let release = sm.handleCommandReleased()
        #expect(release.passThrough)
        #expect(release.actions == [.pasteLatest])
        #expect(sm.state == .swallowingTrailingV)

        let vUp = sm.handleVKeyUp()
        #expect(!vUp.passThrough)
        #expect(vUp.actions.isEmpty)
        #expect(sm.state == .idle)
    }

    @Test("Holding Cmd and tapping V repeatedly opens popup on 2nd tap, cycles forward/backward, and commits on release")
    func holdCommandTapVCyclingFlow() {
        var sm = CommandVCycleStateMachine()

        // 1st tap arms silently
        _ = sm.handleVKeyDown(shiftPressed: false, isRepeat: false)
        _ = sm.handleVKeyUp()
        #expect(!sm.isCycling)

        // 2nd tap opens popup and jumps to 2nd item
        let secondDown = sm.handleVKeyDown(shiftPressed: false, isRepeat: false)
        #expect(!secondDown.passThrough)
        #expect(secondDown.actions == [.openAndCycleNext])
        #expect(sm.isCycling)
        _ = sm.handleVKeyUp()

        // 3rd tap cycles forward
        let thirdDown = sm.handleVKeyDown(shiftPressed: false, isRepeat: false)
        #expect(!thirdDown.passThrough)
        #expect(thirdDown.actions == [.cycleNext])
        _ = sm.handleVKeyUp()

        // Shift+V while cycling moves backward
        let reverseDown = sm.handleVKeyDown(shiftPressed: true, isRepeat: false)
        #expect(!reverseDown.passThrough)
        #expect(reverseDown.actions == [.cyclePrevious])
        _ = sm.handleVKeyUp()

        // Releasing Cmd commits the selected item
        let release = sm.handleCommandReleased()
        #expect(release.passThrough)
        #expect(release.actions == [.commitSelection])
        #expect(sm.state == .idle)
    }

    @Test("Native Shift+Cmd+V when idle is never intercepted")
    func nativeShiftCmdVPassesThroughWhenIdle() {
        var sm = CommandVCycleStateMachine()

        let down = sm.handleVKeyDown(shiftPressed: true, isRepeat: false)
        #expect(down.passThrough)
        #expect(down.actions.isEmpty)
        #expect(sm.state == .idle)
    }

    @Test("Pressing another key while armed flushes pending paste first and passes key through")
    func otherKeyFlushesArmedPasteInOrder() {
        var sm = CommandVCycleStateMachine()

        _ = sm.handleVKeyDown(shiftPressed: false, isRepeat: false)
        _ = sm.handleVKeyUp()

        // e.g. rapid Cmd+V immediately followed by Cmd+S without releasing Cmd
        let other = sm.handleOtherKeyDown(isEscape: false)
        #expect(other.passThrough)
        #expect(other.actions == [.pasteLatest])
        #expect(sm.state == .idle)
    }

    @Test("Escape cancels armed paste silently and cancels active cycling with cancelCycle action")
    func escapeCancelsArmedAndCycling() {
        var sm = CommandVCycleStateMachine()

        // Armed -> Escape cancels without pasting
        _ = sm.handleVKeyDown(shiftPressed: false, isRepeat: false)
        _ = sm.handleVKeyUp()
        let cancelArmed = sm.handleOtherKeyDown(isEscape: true)
        #expect(!cancelArmed.passThrough)
        #expect(cancelArmed.actions.isEmpty)
        #expect(sm.state == .idle)

        // Cycling -> Escape emits cancelCycle and returns to idle
        _ = sm.handleVKeyDown(shiftPressed: false, isRepeat: false)
        _ = sm.handleVKeyUp()
        _ = sm.handleVKeyDown(shiftPressed: false, isRepeat: false)
        _ = sm.handleVKeyUp()
        let cancelCycling = sm.handleOtherKeyDown(isEscape: true)
        #expect(!cancelCycling.passThrough)
        #expect(cancelCycling.actions == [.cancelCycle])
        #expect(sm.state == .idle)
    }

    @Test("Non-Escape navigation keys pass through without breaking active cycling")
    func navigationKeysPassThroughDuringCycle() {
        var sm = CommandVCycleStateMachine()

        _ = sm.handleVKeyDown(shiftPressed: false, isRepeat: false)
        _ = sm.handleVKeyUp()
        _ = sm.handleVKeyDown(shiftPressed: false, isRepeat: false)
        _ = sm.handleVKeyUp()

        let arrow = sm.handleOtherKeyDown(isEscape: false)
        #expect(arrow.passThrough)
        #expect(arrow.actions.isEmpty)
        #expect(sm.isCycling)

        let release = sm.handleCommandReleased()
        #expect(release.actions == [.commitSelection])
        #expect(sm.state == .idle)
    }

    @Test("External panel dismissal while cycling safely cleans up state")
    func externalPanelDismissResetsCycling() {
        var sm = CommandVCycleStateMachine()

        _ = sm.handleVKeyDown(shiftPressed: false, isRepeat: false)
        _ = sm.handleVKeyUp()
        _ = sm.handleVKeyDown(shiftPressed: false, isRepeat: false)
        sm.handlePanelDismissedExternally()
        #expect(sm.state == .swallowingTrailingV)

        _ = sm.handleVKeyUp()
        #expect(sm.state == .idle)
    }

    @Test("AppPreferences round-trips CommandVMode.alwaysOpen and provides localized displayName")
    func preferencesRoundTripAlwaysOpenMode() throws {
        var prefs = AppPreferences()
        prefs.commandVMode = .alwaysOpen

        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: data)
        #expect(decoded.commandVMode == .alwaysOpen)

        try L10n.withLanguage(.en) {
            #expect(!CommandVMode.alwaysOpen.displayName.isEmpty)
        }
        try L10n.withLanguage(.zhHans) {
            #expect(!CommandVMode.alwaysOpen.displayName.isEmpty)
        }
    }
}
