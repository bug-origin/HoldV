import AppKit
import Foundation
import HoldVCore
import os
import UniformTypeIdentifiers

// MARK: - 1. Screen Sharing / Recording Stealth Coordinator (NSWindow.sharingType)

/// Coordinates `NSWindow.sharingType` across every HoldV window so users can present,
/// share screens (Zoom, Tencent Meeting, Feishu, Slack, Discord), or record tutorials
/// with HoldV completely invisible to viewers while remaining 100% clear locally.
@MainActor
final class ScreenSharingStealthCoordinator {
    static let shared = ScreenSharingStealthCoordinator()

    private(set) var isGlobalStealthEnabled: Bool = false

    private var observers: [NSObjectProtocol] = []

    private init() {
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didChangeOcclusionStateNotification
        ]
        for name in names {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let win = note.object as? NSWindow
                MainActor.assumeIsolated {
                    if let win {
                        self?.apply(to: win)
                    }
                }
            }
            observers.append(token)
        }
    }

    func setGlobalStealthEnabled(_ enabled: Bool) {
        guard isGlobalStealthEnabled != enabled else {
            syncAllWindows()
            return
        }
        isGlobalStealthEnabled = enabled
        syncAllWindows()
    }

    func apply(to window: NSWindow) {
        let target: NSWindow.SharingType = isGlobalStealthEnabled ? .none : .readOnly
        if window.sharingType != target {
            window.sharingType = target
        }
    }

    func syncAllWindows() {
        for window in NSApp.windows {
            apply(to: window)
        }
    }
}

// MARK: - 2. macOS Global Find Pasteboard (⌘E / ⌘G without touching ⌘V)

/// Writes text directly into macOS's system-wide Find Pasteboard (`NSPasteboard.Name.find`)
/// so the user can jump straight back to Xcode, Safari, Terminal, or Preview and press `⌘G`
/// while leaving their normal `⌘V` clipboard untouched.
enum SystemFindPasteboardService {
    @discardableResult
    @MainActor
    static func write(_ text: String) -> Bool {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        let findPB = NSPasteboard(name: .find)
        findPB.clearContents()
        return findPB.setString(cleaned, forType: .string)
    }
}

// MARK: - 3. Native AirDrop & System Share Service (NSSharingService)

/// Shares any clipboard item (including active Magic Wand cutouts, smart redactions,
/// polished cards, scanned documents, files, URLs, or text) directly via macOS AirDrop
/// or the native system Share Sheet without cluttering the Desktop with manual exports.
@MainActor
enum NativeSharingService {
    private static let logger = Logger(subsystem: "com.holdv.app", category: "NativeSharing")

    private(set) static var isShareInteractionActive: Bool = false
    private(set) static var lastShareActivityAt: Date = .distantPast
    static var onShareSessionEnded: (() -> Void)?

    private static let coordinator = ShareSessionCoordinator()

    private final class ShareSessionCoordinator: NSObject, NSSharingServicePickerDelegate, NSSharingServiceDelegate {
        weak var sourceWindow: NSWindow?
        var activePicker: NSSharingServicePicker?
        var activeService: NSSharingService?
        var watchdogTask: Task<Void, Never>?

        func beginPickerSession(picker: NSSharingServicePicker, sourceWindow: NSWindow?) {
            watchdogTask?.cancel()
            watchdogTask = nil
            self.sourceWindow = sourceWindow
            self.activePicker = picker
            self.activeService = nil
            NativeSharingService.isShareInteractionActive = true
            NativeSharingService.lastShareActivityAt = Date()
            LiveTextSelectionBridge.shared.markDataDetectorInteraction()
        }

        func beginServiceSession(service: NSSharingService, sourceWindow: NSWindow?) {
            watchdogTask?.cancel()
            watchdogTask = nil
            self.sourceWindow = sourceWindow
            self.activePicker = nil
            self.activeService = service
            NativeSharingService.isShareInteractionActive = true
            NativeSharingService.lastShareActivityAt = Date()
            LiveTextSelectionBridge.shared.markDataDetectorInteraction()
            scheduleExternalHandoffSafetyClear(seconds: 12)
        }

        func finishSession() {
            watchdogTask?.cancel()
            watchdogTask = nil
            activePicker = nil
            activeService = nil
            let wasActive = NativeSharingService.isShareInteractionActive
            NativeSharingService.isShareInteractionActive = false
            NativeSharingService.lastShareActivityAt = Date()
            LiveTextSelectionBridge.shared.markDataDetectorInteraction()
            if wasActive {
                NativeSharingService.onShareSessionEnded?()
            }
        }

        func reset() {
            watchdogTask?.cancel()
            watchdogTask = nil
            activePicker = nil
            activeService = nil
            NativeSharingService.isShareInteractionActive = false
        }

        private func scheduleExternalHandoffSafetyClear(seconds: Double) {
            watchdogTask?.cancel()
            watchdogTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled, let self, NativeSharingService.isShareInteractionActive else { return }
                // Only clear if no native sharing sheet/popover is currently visible on screen
                let hasSharingWindow = NSApp.windows.contains { w in
                    guard w.isVisible else { return false }
                    let name = NSStringFromClass(type(of: w))
                    return name.contains("Sharing") || name.contains("SHK") || name.contains("AirDrop") || name.contains("RemoteView")
                }
                if !hasSharingWindow {
                    self.finishSession()
                }
            }
        }

        // MARK: - NSSharingServicePickerDelegate

        func sharingServicePicker(
            _ sharingServicePicker: NSSharingServicePicker,
            delegateFor sharingService: NSSharingService
        ) -> (any NSSharingServiceDelegate)? {
            self
        }

        func sharingServicePicker(
            _ sharingServicePicker: NSSharingServicePicker,
            didChoose service: NSSharingService?
        ) {
            NativeSharingService.lastShareActivityAt = Date()
            LiveTextSelectionBridge.shared.markDataDetectorInteraction()
            guard let service else {
                finishSession()
                return
            }
            activePicker = nil
            activeService = service
            // Keep HoldV open while the chosen native Share sheet (AirDrop/Messages/Notes/etc.) runs;
            // if the service hands off to an external app without firing didShareItems, re-enable normal clicks gently.
            scheduleExternalHandoffSafetyClear(seconds: 2.0)
        }

        // MARK: - NSSharingServiceDelegate

        func sharingService(_ sharingService: NSSharingService, willShareItems items: [Any]) {
            NativeSharingService.isShareInteractionActive = true
            NativeSharingService.lastShareActivityAt = Date()
            LiveTextSelectionBridge.shared.markDataDetectorInteraction()
            // Elevate any native sharing window cleanly above HoldV's .popUpMenu floating panels
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.elevateVisibleSharingWindows()
            }
            scheduleExternalHandoffSafetyClear(seconds: 15)
        }

        func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
            finishSession()
        }

        func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
            finishSession()
        }

        func sharingService(
            _ sharingService: NSSharingService,
            sourceWindowForShareItems items: [Any],
            sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>
        ) -> NSWindow? {
            sourceWindow ?? NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible })
        }

        private func elevateVisibleSharingWindows() {
            let minLevel = NSWindow.Level.popUpMenu.rawValue + 2
            for w in NSApp.windows where w.isVisible {
                let name = NSStringFromClass(type(of: w))
                if name.contains("Sharing") || name.contains("SHK") || name.contains("AirDrop") || name.contains("RemoteView") {
                    if w.level.rawValue < minLevel {
                        w.level = NSWindow.Level(rawValue: minLevel)
                    }
                }
            }
        }
    }

    static func resetTransientState() {
        coordinator.reset()
    }

    static func shareItems(for item: ClipboardItem, appState: AppState) -> [Any] {
        // 1. Prefer active Magic Wand processed image when sharing the currently previewed image
        if let override = appState.activeImageMagicOverride,
           override.itemID == item.id,
           let url = writeShareTempPNG(data: override.pngData, prefix: "HoldV-\(override.desktopPrefix)") {
            return [url]
        }

        // 2. Prefer active translation / On-Device AI text when sharing currently previewed text
        if let textOverride = appState.activeTextTranslationOverride,
           textOverride.itemID == item.id,
           !textOverride.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return [textOverride.translatedText]
        }

        let item = appState.hydratedItem(for: item)
        switch item.kind {
        case .file:
            let existingURLs = item.filePaths
                .filter { FileManager.default.fileExists(atPath: $0) }
                .map { URL(fileURLWithPath: $0) }
            if !existingURLs.isEmpty {
                return existingURLs
            }
            return item.plainText.isEmpty ? [] : [item.plainText]

        case .image:
            if let key = item.imageBlobKey,
               let data = appState.repository.blobs.loadData(forKey: key),
               let url = writeShareTempPNG(data: data, prefix: "HoldV-Image") {
                return [url]
            }
            return []

        case .link:
            if let url = item.parsedURL {
                return [url]
            }
            return item.plainText.isEmpty ? [] : [item.plainText]

        case .text, .richText, .code, .color:
            let trimmed = item.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let detected = Base64Inspector.detectInlineImage(in: trimmed) {
                let prefix = detected.isSVG ? "HoldV-Vector" : "HoldV-Image"
                if let url = writeShareTempFile(data: detected.data, prefix: prefix, ext: detected.fileExtension) {
                    return [url]
                }
            }
            return trimmed.isEmpty ? [] : [item.plainText]
        }
    }

    @discardableResult
    static func sendViaAirDrop(item: ClipboardItem, appState: AppState, sourceWindow: NSWindow? = nil) -> Bool {
        let payload = shareItems(for: item, appState: appState)
        guard !payload.isEmpty else { return false }

        guard let airDrop = NSSharingService(named: .sendViaAirDrop),
              airDrop.canPerform(withItems: payload) else {
            return false
        }

        let hostWin = sourceWindow ?? NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible })
        airDrop.delegate = coordinator
        coordinator.beginServiceSession(service: airDrop, sourceWindow: hostWin)
        airDrop.perform(withItems: payload)
        logger.info("Triggered native AirDrop for item kind=\(item.kind.rawValue, privacy: .public)")
        return true
    }

    static func presentSharePicker(
        for item: ClipboardItem,
        appState: AppState,
        anchorView: NSView? = nil,
        anchorRect: NSRect = .zero,
        preferredEdge: NSRectEdge = .maxY
    ) {
        let payload = shareItems(for: item, appState: appState)
        guard !payload.isEmpty else { return }

        let picker = NSSharingServicePicker(items: payload)
        picker.delegate = coordinator

        if let anchorView, let win = anchorView.window {
            let rect = anchorRect.isEmpty ? anchorView.bounds : anchorRect
            coordinator.beginPickerSession(picker: picker, sourceWindow: win)
            picker.show(relativeTo: rect, of: anchorView, preferredEdge: preferredEdge)
            return
        }

        // Fallback: anchor cleanly to the key/main visible HoldV window at the current pointer location
        if let hostWindow = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }),
           let contentView = hostWindow.contentView {
            let screenPoint = NSEvent.mouseLocation
            let winPoint = hostWindow.convertPoint(fromScreen: screenPoint)
            let localPoint = contentView.convert(winPoint, from: nil)
            let clamped = NSRect(
                x: min(max(localPoint.x, 12), max(12, contentView.bounds.width - 12)),
                y: min(max(localPoint.y, 12), max(12, contentView.bounds.height - 12)),
                width: 2,
                height: 2
            )
            coordinator.beginPickerSession(picker: picker, sourceWindow: hostWindow)
            picker.show(relativeTo: clamped, of: contentView, preferredEdge: preferredEdge)
        } else {
            _ = sendViaAirDrop(item: item, appState: appState)
        }
    }

    private static func writeShareTempPNG(data: Data, prefix: String) -> URL? {
        writeShareTempFile(data: data, prefix: prefix, ext: "png")
    }

    private static func writeShareTempFile(data: Data, prefix: String, ext: String) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HoldV-Share", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safePrefix = prefix
            .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let fileName = "\(safePrefix.isEmpty ? "HoldV" : safePrefix)-\(stamp).\(ext)"
        let url = dir.appendingPathComponent(fileName)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
