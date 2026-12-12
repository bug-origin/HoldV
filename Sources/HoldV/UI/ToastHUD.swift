import AppKit
import Observation
import SwiftUI

@Observable
private final class ToastHUDModel {
    var message: String = ""
    var symbol: String = "checkmark.circle.fill"
    var revision: Int = 0
}

/// Borderless, misty frosted-glass feedback pill (zero focus theft, zero click blocking).
/// Reuses a single persistent `NSPanel` & `MistyGlassContainerView` so rapid toast bursts
/// retarget instantaneously with zero AppKit view-hierarchy churn.
final class ToastHUDController {
    private let model = ToastHUDModel()
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?
    private var generation: Int = 0

    func show(message: String, symbol: String) {
        hideTask?.cancel()
        generation &+= 1
        let gen = generation

        model.message = message
        model.symbol = symbol
        model.revision &+= 1

        let content = ToastPillView(model: model)
        let textWidth = ceil((message as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium)
        ]).width)
        let cardWidth = min(max(textWidth + 62, 160), 460)
        let cardSize = NSSize(width: cardWidth, height: 40)
        let halo = GlassSurfaceFactory.toastHaloInset
        let windowSize = NSSize(width: cardSize.width + halo * 2, height: cardSize.height + halo * 2)

        let screen = screenUnderMouse() ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = NSPoint(
            x: (visible.midX - windowSize.width / 2).rounded(),
            y: (visible.minY + 64 - halo).rounded()
        )
        let targetFrame = NSRect(origin: origin, size: windowSize)

        let hudPanel: NSPanel
        let wasVisible: Bool
        if let existing = panel {
            hudPanel = existing
            wasVisible = existing.isVisible
            hudPanel.setFrame(targetFrame, display: true)
        } else {
            wasVisible = false
            let p = NSPanel(
                contentRect: targetFrame,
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
            p.contentView = GlassSurfaceFactory.makePanelContentView(
                rootView: content,
                haloInset: halo,
                cornerRadius: 20,
                featherBlur: 6
            )
            self.panel = p
            hudPanel = p
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ScreenSharingStealthCoordinator.shared.apply(to: hudPanel)
        hudPanel.orderFrontRegardless()
        if !wasVisible {
            hudPanel.alphaValue = 1.0
            if let misty = hudPanel.contentView as? MistyGlassContainerView {
                misty.animateEnter(fromTop: false, reduceMotion: reduceMotion)
            }
        } else {
            // If interrupting an in-flight exit, smoothly restore to full opacity
            if let misty = hudPanel.contentView as? MistyGlassContainerView {
                misty.animateEnter(fromTop: false, reduceMotion: reduceMotion)
            } else {
                hudPanel.alphaValue = 1.0
            }
        }

        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1850))
            guard !Task.isCancelled, let self, self.generation == gen, let activePanel = self.panel else { return }
            let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if let misty = activePanel.contentView as? MistyGlassContainerView {
                misty.animateExit(toTop: false, reduceMotion: reduce) { [weak self, weak activePanel, weak misty] in
                    guard let self, self.generation == gen else { return }
                    activePanel?.orderOut(nil)
                    misty?.resetMotionState()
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
    @Bindable var model: ToastHUDModel
    @Environment(\.colorScheme) private var colorScheme

    private var symbolTint: Color {
        if model.symbol.contains("exclamationmark") {
            return HoldVTheme.amber
        }
        if model.symbol.contains("checkmark") || model.symbol.contains("shield") {
            return HoldVTheme.trustGreen(for: colorScheme)
        }
        return HoldVTheme.accent(for: colorScheme)
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: model.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(symbolTint)
                .contentTransition(.symbolEffect(.replace))
            Text(model.message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary.opacity(0.94))
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .overlay {
            if !GlassSurfaceFactory.usesNativeLiquidGlass {
                Capsule(style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.06),
                        lineWidth: 0.65
                    )
            }
        }
        .animation(.easeOut(duration: 0.14), value: model.revision)
    }
}
