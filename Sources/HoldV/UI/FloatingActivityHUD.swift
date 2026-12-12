import AppKit
import HoldVCore
import Observation
import SwiftUI

// MARK: - Non-Activating Interactive Floating Activity Panel (Non-Notch Mode)

private final class FloatingActivityPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// First-class non-Notch live status & progress HUD rendered in native macOS misty frosted glass
/// at the bottom-right corner whenever Notch Island is turned off.
///
/// Surfaces async large-file background tasks (archive extract/zip, heavy image/file operations).
/// Strictly dormant (ordered out, 0% CPU/GPU) whenever Notch Island is active OR no live activity exists.
final class FloatingActivityHUDController {
    private let appState: AppState
    private var panel: FloatingActivityPanel?
    private var screenObserver: NSObjectProtocol?
    private var isVisible: Bool = false
    private var generation: Int = 0
    private var lastLayoutSignature: String = ""

    var onRequestOpenMainPanel: (() -> Void)?

    private static let cardWidth: CGFloat = 324
    private static let haloInset: CGFloat = 30

    init(appState: AppState) {
        self.appState = appState
    }

    private var shouldDisplay: Bool {
        guard appState.isAccessibilityTrusted else { return false }
        guard LiveActivitySurfaceMode.resolve(isNotchIslandEnabled: appState.isNotchIslandEffectivelyEnabled) == .floatingHUD else {
            return false
        }
        return appState.backgroundTasks.hasPromotedTasks
    }

    func syncVisibility() {
        if shouldDisplay {
            presentOrUpdate()
        } else {
            hideIfNeeded(immediately: false)
        }
    }

    func stop() {
        removeScreenObserver()
        appState.backgroundTasks.isHoverPaused = false
        hideIfNeeded(immediately: true)
    }

    // MARK: - Panel Lifecycle & Bottom-Right Positioning

    private var currentLayoutSignature: String {
        let tasks = appState.backgroundTasks.promotedTasks.prefix(3)
        let taskSig = tasks.map { "\($0.id.uuidString):\($0.phase.isRunning ? 1 : 0):\($0.phase.revealPath != nil ? 1 : 0)" }.joined(separator: ",")
        let lang = appState.languageRevision
        return "\(lang)|\(taskSig)"
    }

    private func presentOrUpdate(forceRelayout: Bool = false) {
        generation &+= 1

        let rootView = FloatingActivityHUDRootView(
            appState: appState,
            onRequestOpenMainPanel: { [weak self] in
                self?.onRequestOpenMainPanel?()
            }
        )

        ensurePanel(rootView: rootView)
        guard let panel else { return }

        let sig = currentLayoutSignature
        let needsFrameUpdate = forceRelayout || !isVisible || sig != lastLayoutSignature
        if needsFrameUpdate {
            lastLayoutSignature = sig
        }
        ScreenSharingStealthCoordinator.shared.apply(to: panel)

        if !isVisible {
            let targetFrame = computeTargetFrame(for: rootView)
            isVisible = true
            panel.setFrame(targetFrame, display: true)
            panel.alphaValue = 1.0
            panel.orderFrontRegardless()
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if let misty = panel.contentView as? MistyGlassContainerView {
                misty.animateEnter(fromTop: false, reduceMotion: reduceMotion)
            }
            installScreenObserverIfNeeded()
        } else {
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
            if needsFrameUpdate {
                let targetFrame = computeTargetFrame(for: rootView)
                if panel.frame != targetFrame {
                    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                        panel.setFrame(targetFrame, display: true)
                    } else {
                        NSAnimationContext.runAnimationGroup { ctx in
                            ctx.duration = 0.20
                            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                            panel.animator().setFrame(targetFrame, display: true)
                        }
                    }
                }
            }
        }
    }

    private func hideIfNeeded(immediately: Bool) {
        guard isVisible || panel?.isVisible == true else { return }
        generation &+= 1
        let gen = generation
        isVisible = false
        lastLayoutSignature = ""
        appState.backgroundTasks.isHoverPaused = false
        removeScreenObserver()

        guard let panel else { return }
        if immediately || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.orderOut(nil)
            (panel.contentView as? MistyGlassContainerView)?.resetMotionState()
            return
        }

        if let misty = panel.contentView as? MistyGlassContainerView {
            misty.animateExit(toTop: false, reduceMotion: false) { [weak self, weak panel, weak misty] in
                guard let self, self.generation == gen else { return }
                panel?.orderOut(nil)
                misty?.resetMotionState()
            }
        } else {
            panel.orderOut(nil)
        }
    }

    private func ensurePanel(rootView: FloatingActivityHUDRootView) {
        if panel != nil {
            return
        }

        let initialFrame = computeTargetFrame(for: rootView)
        let p = FloatingActivityPanel(
            contentRect: initialFrame,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isMovable = false
        p.ignoresMouseEvents = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ScreenSharingStealthCoordinator.shared.apply(to: p)

        let container = GlassSurfaceFactory.makePanelContentView(
            rootView: rootView,
            haloInset: Self.haloInset,
            cornerRadius: 16,
            featherBlur: 8
        )
        p.contentView = container
        self.panel = p
    }

    private func computeTargetFrame(for rootView: FloatingActivityHUDRootView) -> NSRect {
        let measurer = NSHostingView(rootView: rootView)
        measurer.frame = NSRect(x: 0, y: 0, width: Self.cardWidth, height: 600)
        measurer.layoutSubtreeIfNeeded()
        let fitH = min(360, max(54, ceil(measurer.fittingSize.height)))

        let halo = Self.haloInset
        let winW = Self.cardWidth + halo * 2
        let winH = fitH + halo * 2

        let screen = targetScreen()
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let x = (visible.maxX - Self.cardWidth - 18 - halo).rounded()
        let y = (visible.minY + 18 - halo).rounded()
        return NSRect(x: x, y: y, width: winW, height: winH)
    }

    private func targetScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        if let underMouse = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return underMouse
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func installScreenObserverIfNeeded() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                self.presentOrUpdate(forceRelayout: true)
            }
        }
    }

    private func removeScreenObserver() {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
    }
}

// MARK: - Unified Non-Notch Frosted Activity Card View

private struct FloatingActivityHUDRootView: View {
    @Bindable var appState: AppState
    let onRequestOpenMainPanel: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = appState.languageRevision
        let _ = appState.backgroundTasks.revision
        let isDark = (colorScheme == .dark)
        let tasks = appState.backgroundTasks.promotedTasks

        VStack(alignment: .leading, spacing: 8) {
            if !tasks.isEmpty {
                backgroundTasksSection(tasks: tasks, isDark: isDark)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 324, alignment: .leading)
        .overlay {
            if !GlassSurfaceFactory.usesNativeLiquidGlass {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.07),
                        lineWidth: 0.7
                    )
            }
        }
        .onHover { hovering in
            appState.backgroundTasks.isHoverPaused = hovering
        }
    }

    // MARK: - Unified Background Tasks Section

    private func backgroundTasksSection(tasks: [BackgroundTaskSnapshot], isDark: Bool) -> some View {
        let manager = appState.backgroundTasks
        return VStack(alignment: .leading, spacing: 8) {
            if tasks.count > 1 {
                HStack(spacing: 6) {
                    Text(L10n.pick(zh: "后台任务 (\(tasks.count))", en: "Background Tasks (\(tasks.count))"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if manager.activeRunningCount > 1 {
                        Button(L10n.pick(zh: "全部取消", en: "Cancel All")) {
                            manager.cancelAllRunning()
                        }
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .buttonStyle(.plain)
                    }
                }
            }

            ForEach(tasks.prefix(3)) { task in
                taskRow(task: task, manager: manager, isDark: isDark)
            }
        }
    }

    private func taskRow(task: BackgroundTaskSnapshot, manager: BackgroundTaskManager, isDark: Bool) -> some View {
        let colors = accentColors(for: task)
        let sizeText: String? = task.fileSizeBytes.flatMap { bytes in
            bytes > 0 ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : nil
        }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                taskGlyph(task: task, accent: colors.primary, isDark: isDark)

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 4.5) {
                        Text(task.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary.opacity(0.95))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if let sizeText {
                            Text(sizeText)
                                .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary.opacity(0.72))
                                .fixedSize()
                        }
                    }

                    Text(task.phase.statusLine)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(
                            task.phase.isFailed
                                ? HoldVTheme.amber
                                : (task.phase.isCompleted ? HoldVTheme.emerald : Color.secondary)
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    switch task.phase {
                    case .running(let progress, _):
                        if let pct = task.formattedPercentage {
                            Text(pct)
                                .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(colors.primary)
                                .contentTransition(.numericText())
                                .animation(HoldVMotion.snappy(reduceMotion: reduceMotion), value: progress)
                        }
                        if task.canCancel {
                            Button {
                                manager.cancel(id: task.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 21, height: 21)
                                    .background(Color.primary.opacity(isDark ? 0.11 : 0.06), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .help(L10n.pick(zh: "取消任务并清理临时文件", en: "Cancel task and clean up temporary files"))
                        }

                    case .completed(_, let revealPath, let copyTitle):
                        if revealPath != nil {
                            Button {
                                manager.triggerReveal(id: task.id)
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "folder.fill")
                                        .font(.system(size: 8.5, weight: .semibold))
                                    Text(L10n.pick(zh: "访达", en: "Finder"))
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8.5)
                                .frame(height: 21)
                                .background(HoldVTheme.emerald, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        } else if let copyTitle {
                            Button {
                                manager.triggerCopyAction(id: task.id)
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 8.5, weight: .semibold))
                                    Text(copyTitle)
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8.5)
                                .frame(height: 21)
                                .background(HoldVTheme.cobalt, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            manager.dismiss(id: task.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.secondary.opacity(0.8))
                                .frame(width: 20, height: 20)
                                .background(Color.primary.opacity(isDark ? 0.09 : 0.05), in: Circle())
                        }
                        .buttonStyle(.plain)

                    case .failed(_, let fallbackPath):
                        if fallbackPath != nil {
                            Button {
                                manager.triggerFallbackOpen(id: task.id)
                            } label: {
                                Text(L10n.pick(zh: "系统打开", en: "Open"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(HoldVTheme.amber)
                                    .padding(.horizontal, 8)
                                    .frame(height: 21)
                                    .background(HoldVTheme.amber.opacity(isDark ? 0.18 : 0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            manager.dismiss(id: task.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.secondary.opacity(0.8))
                                .frame(width: 20, height: 20)
                                .background(Color.primary.opacity(isDark ? 0.09 : 0.05), in: Circle())
                        }
                        .buttonStyle(.plain)

                    case .cancelled:
                        EmptyView()
                    }
                }
            }

            if case .running(let progress, _) = task.phase {
                LuminousProgressBar(
                    progress: progress,
                    tint: colors.primary,
                    secondaryTint: colors.secondary,
                    height: 3.5,
                    cornerRadius: 2
                )
            }
        }
    }

    private func taskGlyph(task: BackgroundTaskSnapshot, accent: Color, isDark: Bool) -> some View {
        ZStack {
            Circle()
                .fill(accent.opacity(isDark ? 0.18 : 0.12))
                .frame(width: 24, height: 24)
            switch task.phase {
            case .completed:
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(accent)
            case .failed:
                Image(systemName: "exclamationmark")
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(accent)
            case .cancelled:
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            case .running:
                Image(systemName: task.kind.sfSymbolName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(accent)
                    .symbolEffect(.pulse, isActive: !reduceMotion)
            }
        }
    }

    private func accentColors(for task: BackgroundTaskSnapshot) -> (primary: Color, secondary: Color) {
        switch task.phase {
        case .completed:
            return (HoldVTheme.emerald, Color(red: 0.16, green: 0.78, blue: 0.62))
        case .failed:
            return (HoldVTheme.amber, Color(red: 0.96, green: 0.54, blue: 0.22))
        case .cancelled:
            return (.secondary, .secondary.opacity(0.6))
        case .running:
            switch task.kind {
            case .archiveExtract:
                return (HoldVTheme.emerald, Color(red: 0.14, green: 0.72, blue: 0.88))
            case .archiveCompress, .imageProcess, .fileOperation:
                return (HoldVTheme.accent(for: colorScheme), HoldVTheme.indigo)
            }
        }
    }
}
