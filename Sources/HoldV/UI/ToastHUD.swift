import AppKit
import SwiftUI

/// Borderless, misty frosted-glass feedback pill (zero focus theft, zero click blocking).
final class ToastHUDController {
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    func show(message: String, symbol: String) {
        hideTask?.cancel()

        let content = ToastPillView(message: message, symbol: symbol)
        let measureHost = NSHostingView(rootView: content)
        let fitting = measureHost.fittingSize
        let cardSize = NSSize(width: max(fitting.width, 152), height: max(fitting.height, 38))
        let halo = GlassSurfaceFactory.toastHaloInset
        let windowSize = NSSize(width: cardSize.width + halo * 2, height: cardSize.height + halo * 2)

        let screen = screenUnderMouse() ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = NSPoint(
            x: visible.midX - windowSize.width / 2,
            y: visible.minY + 64 - halo
        )

        let glassContent = GlassSurfaceFactory.makePanelContentView(
            rootView: content,
            haloInset: halo,
            cornerRadius: cardSize.height / 2,
            featherBlur: 6
        )

        let hudPanel: NSPanel
        if let existing = panel {
            hudPanel = existing
            hudPanel.contentView = glassContent
            hudPanel.setFrame(NSRect(origin: origin, size: windowSize), display: true)
        } else {
            let p = NSPanel(
                contentRect: NSRect(origin: origin, size: windowSize),
                styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered,
                defer: false
            )
            p.level = .statusBar
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            p.contentView = glassContent
            self.panel = p
            hudPanel = p
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        hudPanel.alphaValue = 1.0
        hudPanel.orderFrontRegardless()
        if let misty = hudPanel.contentView as? MistyGlassContainerView {
            misty.animateEnter(fromTop: false, reduceMotion: reduceMotion)
        }

        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1750))
            guard !Task.isCancelled, let self, let activePanel = self.panel else { return }
            let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if let misty = activePanel.contentView as? MistyGlassContainerView {
                misty.animateExit(toTop: false, reduceMotion: reduce) {
                    activePanel.orderOut(nil)
                    misty.resetMotionState()
                }
            } else {
                activePanel.orderOut(nil)
            }
        }
    }

    private func screenUnderMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
    }
}

private struct ToastPillView: View {
    let message: String
    let symbol: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary.opacity(0.92))
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }
}
