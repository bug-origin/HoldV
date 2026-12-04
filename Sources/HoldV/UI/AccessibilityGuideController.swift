import AppKit
import SwiftUI

/// Native AppKit draggable app-icon view using `NSDraggingSource` with `public.file-url`
/// so macOS System Settings -> Privacy & Security -> Accessibility accepts the drop reliably with a green `+`.
final class DraggableAppIconNSView: NSView, NSDraggingSource {
    private let imageView = NSImageView()
    private var mouseDownEvent: NSEvent?
    private var isHovered = false
    private var isDraggingNow = false

    var onDragStateChanged: ((Bool) -> Void)?
    var onDragEnded: (() -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        imageView.image = NSApp.applicationIconImage
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        addSubview(imageView)

        let tracking = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(tracking)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        imageView.frame = bounds.insetBy(dx: 2, dy: 2)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: isDraggingNow ? .closedHand : .openHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        window?.invalidateCursorRects(for: self)
        animateScale(1.07)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        window?.invalidateCursorRects(for: self)
        if !isDraggingNow {
            animateScale(1.0)
        }
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        isDraggingNow = true
        window?.invalidateCursorRects(for: self)
        animateScale(0.94)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
        isDraggingNow = false
        window?.invalidateCursorRects(for: self)
        animateScale(isHovered ? 1.07 : 1.0)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let downEvent = mouseDownEvent else { return }
        let start = downEvent.locationInWindow
        let now = event.locationInWindow
        guard hypot(now.x - start.x, now.y - start.y) >= 3 else { return }

        mouseDownEvent = nil
        let bundleURL = Bundle.main.bundleURL as NSURL
        let draggingItem = NSDraggingItem(pasteboardWriter: bundleURL)

        let iconImage = NSApp.applicationIconImage ?? NSImage(size: NSSize(width: 64, height: 64))
        let dragFrame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        draggingItem.setDraggingFrame(dragFrame, contents: iconImage)

        onDragStateChanged?(true)
        beginDraggingSession(with: [draggingItem], event: downEvent, source: self)
    }

    // MARK: - NSDraggingSource

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        [.copy, .link, .generic]
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        isDraggingNow = false
        window?.invalidateCursorRects(for: self)
        animateScale(isHovered ? 1.07 : 1.0)
        onDragStateChanged?(false)
        onDragEnded?()
    }

    private func animateScale(_ scale: CGFloat) {
        guard let layer = imageView.layer else { return }
        let centerX = imageView.bounds.midX
        let centerY = imageView.bounds.midY
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, centerX, centerY, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -centerX, -centerY, 0)

        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = layer.presentation()?.transform ?? layer.transform
        anim.toValue = t
        anim.duration = 0.14
        anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
        layer.transform = t
        layer.add(anim, forKey: "hover_scale")
    }
}

private struct DraggableAppIconBridge: NSViewRepresentable {
    var onDragStateChanged: (Bool) -> Void
    var onDragEnded: () -> Void

    func makeNSView(context: Context) -> DraggableAppIconNSView {
        let view = DraggableAppIconNSView()
        view.onDragStateChanged = onDragStateChanged
        view.onDragEnded = onDragEnded
        return view
    }

    func updateNSView(_ nsView: DraggableAppIconNSView, context: Context) {
        nsView.onDragStateChanged = onDragStateChanged
        nsView.onDragEnded = onDragEnded
    }
}

// MARK: - Floating Accessibility Drag Guide Controller

@Observable
final class AccessibilityGuideModel {
    var isGranted: Bool = AccessibilityService.isTrusted
    var isDragging: Bool = false
}

/// Compact, visual-first floating helper docked directly below macOS System Settings -> Accessibility.
/// Automatically detects permission grant via both `com.apple.accessibility.api` distributed notification
/// and active polling, guaranteeing reliable auto-dismiss.
final class AccessibilityGuideController {
    private static let cardSize = NSSize(width: 242, height: 92)
    private static let halo: CGFloat = 16

    private var panel: NSPanel?
    private let model = AccessibilityGuideModel()
    private var pollTimer: Timer?
    private var distributedObserver: NSObjectProtocol?
    private var repositionTask: Task<Void, Never>?
    private var dismissWorkItem: DispatchWorkItem?
    private var onAuthorized: (() -> Void)?
    private var hasHandledGrant = false
    private var sawSystemSettingsWindow = false

    func present(onAuthorized: @escaping () -> Void) {
        self.onAuthorized = onAuthorized
        self.hasHandledGrant = false
        self.sawSystemSettingsWindow = false
        model.isGranted = AccessibilityService.isTrusted
        model.isDragging = false

        // If already trusted, activate immediately and don't show guide
        if AccessibilityService.isTrusted {
            onAuthorized()
            return
        }

        // Open macOS System Settings -> Privacy & Security -> Accessibility
        AccessibilityService.openSystemSettings()

        let guidePanel = ensurePanel()
        let initialFrame = computeWindowFrameBelowSystemSettings()
        guidePanel.alphaValue = 1.0
        guidePanel.setFrame(initialFrame, display: true)
        guidePanel.orderFrontRegardless()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let misty = guidePanel.contentView as? MistyGlassContainerView {
            misty.resetMotionState()
            misty.animateEnter(fromTop: false, reduceMotion: reduceMotion)
        }

        // Re-align smoothly beneath System Settings once macOS finishes launching/positioning its window
        repositionTask?.cancel()
        repositionTask = Task { [weak self] in
            for delay in [350, 850, 1500] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self, let activePanel = self.panel, activePanel.isVisible else { return }
                if let targetFrame = self.findWindowFrameDirectlyBelowSystemSettings() {
                    self.sawSystemSettingsWindow = true
                    if abs(activePanel.frame.origin.x - targetFrame.origin.x) > 8
                        || abs(activePanel.frame.origin.y - targetFrame.origin.y) > 8 {
                        await NSAnimationContext.runAnimationGroup { ctx in
                            ctx.duration = 0.24
                            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
                            activePanel.animator().setFrame(targetFrame, display: true)
                        }
                    }
                    break
                }
            }
        }

        startWatchingPermission()
    }

    func dismiss() {
        stopWatchingPermission()
        repositionTask?.cancel()
        repositionTask = nil
        dismissWorkItem?.cancel()
        dismissWorkItem = nil

        guard let panel, panel.isVisible else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if let misty = panel.contentView as? MistyGlassContainerView {
            misty.animateExit(toTop: false, reduceMotion: reduceMotion) { [weak panel, weak misty] in
                panel?.orderOut(nil)
                misty?.resetMotionState()
            }
            // Failsafe timer guarantees orderOut executes even if CoreAnimation coalesces completion on an inactive panel
            let failsafe = DispatchWorkItem { [weak panel, weak misty] in
                if panel?.isVisible == true {
                    panel?.orderOut(nil)
                    misty?.resetMotionState()
                }
            }
            dismissWorkItem = failsafe
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: failsafe)
        } else {
            panel.orderOut(nil)
        }
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }

        let windowSize = NSSize(
            width: Self.cardSize.width + Self.halo * 2,
            height: Self.cardSize.height + Self.halo * 2
        )
        let p = NSPanel(
            contentRect: NSRect(origin: .zero, size: windowSize),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true

        let view = AccessibilityDragGuideView(
            model: model,
            onDragEnded: { [weak self] in
                self?.checkPermissionBurstAfterDrop()
            },
            onClose: { [weak self] in
                self?.dismiss()
            }
        )
        p.contentView = GlassSurfaceFactory.makePanelContentView(
            rootView: view,
            haloInset: Self.halo,
            cornerRadius: 20,
            featherBlur: 9
        )
        self.panel = p
        return p
    }

    // MARK: - Instant Permission Detection & Guaranteed Auto-Dismiss

    private func startWatchingPermission() {
        stopWatchingPermission()

        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = self?.evaluatePermissionAndAutoDismiss()
            }
        }

        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tickPermissionWatch()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.pollTimer = timer
    }

    private func stopWatchingPermission() {
        pollTimer?.invalidate()
        pollTimer = nil
        if let distributedObserver {
            DistributedNotificationCenter.default().removeObserver(distributedObserver)
            self.distributedObserver = nil
        }
    }

    private func checkPermissionBurstAfterDrop() {
        for delay in [0.15, 0.45, 0.9, 1.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.evaluatePermissionAndAutoDismiss()
            }
        }
    }

    private func tickPermissionWatch() {
        if evaluatePermissionAndAutoDismiss() {
            return
        }

        // If System Settings was opened and then closed by the user, tidy up the guide automatically
        let settingsVisible = findWindowFrameDirectlyBelowSystemSettings() != nil
        if settingsVisible {
            sawSystemSettingsWindow = true
        } else if sawSystemSettingsWindow && !model.isDragging {
            dismiss()
        }
    }

    @discardableResult
    private func evaluatePermissionAndAutoDismiss() -> Bool {
        guard !hasHandledGrant else { return true }
        guard AccessibilityService.isTrusted else { return false }

        hasHandledGrant = true
        stopWatchingPermission()
        model.isGranted = true
        Haptics.commit(enabled: true)
        onAuthorized?()

        let work = DispatchWorkItem { [weak self] in
            self?.dismiss()
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: work)
        return true
    }

    // MARK: - Locate macOS System Settings Window Frame

    private func computeWindowFrameBelowSystemSettings() -> NSRect {
        if let docked = findWindowFrameDirectlyBelowSystemSettings() {
            sawSystemSettingsWindow = true
            return docked
        }
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let cardFrame = NSRect(
            x: visible.midX - Self.cardSize.width / 2,
            y: visible.minY + 92,
            width: Self.cardSize.width,
            height: Self.cardSize.height
        )
        return cardFrame.insetBy(dx: -Self.halo, dy: -Self.halo)
    }

    private func findWindowFrameDirectlyBelowSystemSettings() -> NSRect? {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }

        guard let primaryScreen = NSScreen.screens.first(where: { $0.frame.origin == .zero })
            ?? NSScreen.screens.first else {
            return nil
        }
        let primaryHeight = primaryScreen.frame.height
        let settingsOwners: Set<String> = ["System Settings", "系统设置", "System Preferences", "系统偏好设置"]

        for windowInfo in list {
            guard let owner = windowInfo[kCGWindowOwnerName as String] as? String,
                  settingsOwners.contains(owner),
                  let layer = windowInfo[kCGWindowLayer as String] as? Int, layer == 0,
                  let boundsDict = windowInfo[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = boundsDict["X"],
                  let y = boundsDict["Y"],
                  let w = boundsDict["Width"],
                  let h = boundsDict["Height"],
                  w >= 480, h >= 300 else {
                continue
            }

            let appKitY = primaryHeight - y - h
            let settingsRect = NSRect(x: x, y: appKitY, width: w, height: h)
            let screen = NSScreen.screens.first(where: { $0.frame.intersects(settingsRect) }) ?? primaryScreen
            let visible = screen.visibleFrame
            let margin: CGFloat = 14

            let desiredX = settingsRect.midX - Self.cardSize.width / 2
            var desiredY = settingsRect.minY - Self.cardSize.height - 14
            if desiredY < visible.minY + margin {
                desiredY = max(visible.minY + margin, settingsRect.minY + 12)
            }

            let clampedX = min(max(desiredX, visible.minX + margin), visible.maxX - Self.cardSize.width - margin)
            let clampedY = min(max(desiredY, visible.minY + margin), visible.maxY - Self.cardSize.height - margin)

            let cardRect = NSRect(
                x: clampedX,
                y: clampedY,
                width: Self.cardSize.width,
                height: Self.cardSize.height
            )
            return cardRect.insetBy(dx: -Self.halo, dy: -Self.halo)
        }

        return nil
    }
}

// MARK: - Minimal Visual-First Floating Drag Card

private struct AccessibilityDragGuideView: View {
    @Bindable var model: AccessibilityGuideModel
    let onDragEnded: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var floatUp = false
    @State private var isHoveringCard = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if model.isGranted {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.green)
                        .symbolEffect(.bounce, value: model.isGranted)
                    Text("已授权")
                        .font(.system(size: 14, weight: .semibold))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            } else {
                HStack(spacing: 14) {
                    DraggableAppIconBridge(
                        onDragStateChanged: { dragging in
                            model.isDragging = dragging
                        },
                        onDragEnded: onDragEnded
                    )
                    .frame(width: 58, height: 58)

                    VStack(alignment: .leading, spacing: 5) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .offset(y: floatUp && !model.isDragging ? -4 : 2)
                            .opacity(model.isDragging ? 0.35 : 0.95)

                        Text(model.isDragging ? "松手添加" : "拖入上方列表")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.9))
                    }
                }
                .padding(.horizontal, 22)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            }

            if !model.isGranted {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.secondary.opacity(0.8))
                        .frame(width: 20, height: 20)
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .opacity(isHoveringCard ? 1 : 0.35)
                .animation(.easeOut(duration: 0.14), value: isHoveringCard)
                .padding(9)
                .help("关闭")
            }
        }
        .frame(width: 242, height: 92)
        .background {
            RadialGradient(
                colors: colorScheme == .dark
                    ? [Color.white.opacity(0.04), Color.clear]
                    : [Color.white.opacity(0.24), Color.clear],
                center: .center,
                startRadius: 10,
                endRadius: 140
            )
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onHover { hovering in
            isHoveringCard = hovering
        }
        .animation(.easeOut(duration: 0.18), value: model.isGranted)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) {
                floatUp = true
            }
        }
    }
}
