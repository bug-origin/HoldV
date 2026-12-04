import Carbon.HIToolbox
import HoldVCore
import Foundation
import os

/// Registers a system-wide global hotkey via Carbon RegisterEventHotKey.
/// Requires zero Input Monitoring permissions and works reliably across all macOS apps and spaces.
final class GlobalHotkeyManager {
    private static let signature: OSType = 0x484C4456 // 'HLDV'
    private static let hotKeyIDValue: UInt32 = 1

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private let logger = Logger(subsystem: "com.holdv.app", category: "Hotkey")

    static var activeTriggerHandler: (() -> Void)?

    init() {
        installEventHandler()
    }

    func teardown() {
        unregister()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    @discardableResult
    func register(_ spec: HotKeySpec, onTrigger: @escaping () -> Void) -> Bool {
        unregister()
        Self.activeTriggerHandler = onTrigger

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyIDValue)
        let carbonMods = carbonModifiers(from: spec.modifiers)
        var ref: EventHotKeyRef?

        let status = RegisterEventHotKey(
            spec.keyCode,
            carbonMods,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )

        if status == noErr, let ref {
            self.hotKeyRef = ref
            logger.info("Registered global hotkey \(spec.displayString, privacy: .public)")
            return true
        } else {
            logger.error("Failed to register hotkey \(spec.displayString, privacy: .public), OSStatus=\(status)")
            return false
        }
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }

    private func installEventHandler() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, eventRef, _ in
            guard let eventRef else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let size = MemoryLayout<EventHotKeyID>.size
            let status = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                size,
                nil,
                &hotKeyID
            )
            guard status == noErr,
                  hotKeyID.signature == GlobalHotkeyManager.signature,
                  hotKeyID.id == GlobalHotkeyManager.hotKeyIDValue else {
                return OSStatus(eventNotHandledErr)
            }

            MainActor.assumeIsolated {
                GlobalHotkeyManager.activeTriggerHandler?()
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            nil,
            &eventHandlerRef
        )
    }

    private func carbonModifiers(from modifiers: HotKeyModifiers) -> UInt32 {
        var flags: UInt32 = 0
        if modifiers.contains(.command) { flags |= UInt32(cmdKey) }
        if modifiers.contains(.option)  { flags |= UInt32(optionKey) }
        if modifiers.contains(.control) { flags |= UInt32(controlKey) }
        if modifiers.contains(.shift)   { flags |= UInt32(shiftKey) }
        return flags
    }
}
