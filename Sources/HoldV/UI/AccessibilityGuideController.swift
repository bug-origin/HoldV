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

// MARK: - Onboarding & Required-Accessibility Coordinator

enum OnboardingStage: Equatable {
    case accessibilityRequired
    case quickGuide
}

@Observable
final class AccessibilityGuideModel {
    var stage: OnboardingStage = .accessibilityRequired
    var isGranted: Bool = AccessibilityService.isTrusted
    var isDragging: Bool = false
    var didOpenSystemSettings: Bool = false
    var launchAtLogin: Bool = false
    var isRevisitMode: Bool = false
}

/// Unified minimalist Onboarding + Accessibility Authorization controller.
///
/// HoldV requires Accessibility permission to function (no confusing half-working fallback mode):
/// - Stage 1 (`.accessibilityRequired`): Clear 2-step setup window explaining why permission is needed
///   and how to enable it, paired with a compact floating drag pill docked beneath System Settings.
/// - Stage 2 (`.quickGuide`): Crisp 3-step new-user guide shown automatically after first authorization
///   (and always re-accessible from Menu Bar or Settings).
final class AccessibilityGuideController: NSObject, NSWindowDelegate {
    private static let mainWindowSize = NSSize(width: 460, height: 446)
    private static let dragPillSize = NSSize(width: 312, height: 102)
    private static let pillHalo: CGFloat = 16

    private var mainWindow: NSWindow?
    private var dragPillPanel: NSPanel?
    private let model = AccessibilityGuideModel()

    private var pollTimer: Timer?
    private var distributedObserver: NSObjectProtocol?
    private var repositionTask: Task<Void, Never>?
    private var pillDismissWorkItem: DispatchWorkItem?
    private var hasHandledGrant = false
    private var sawSystemSettingsWindow = false

    private var preferencesStore: PreferencesStore?
    private var onAuthorized: (() -> Void)?
    private var onCompleteOnboarding: (() -> Void)?

    /// Opens the required Accessibility setup window. If already trusted, triggers `onAuthorized` directly.
    func presentAccessibilityRequired(
        preferencesStore: PreferencesStore,
        onAuthorized: @escaping () -> Void,
        onCompleteOnboarding: @escaping () -> Void
    ) {
        self.preferencesStore = preferencesStore
        self.onAuthorized = onAuthorized
        self.onCompleteOnboarding = onCompleteOnboarding
        self.hasHandledGrant = false
        self.sawSystemSettingsWindow = false

        model.isGranted = AccessibilityService.isTrusted
        model.isDragging = false
        model.didOpenSystemSettings = false
        model.launchAtLogin = preferencesStore.isLaunchAtLoginEnabled
        model.isRevisitMode = false

        if AccessibilityService.isTrusted {
            onAuthorized()
            if !preferencesStore.hasCompletedOnboarding {
                presentQuickGuide(
                    preferencesStore: preferencesStore,
                    isRevisit: false,
                    onComplete: onCompleteOnboarding
                )
            }
            return
        }

        model.stage = .accessibilityRequired
        dismissDragPill(immediately: true)
        showMainWindow()
        startWatchingPermission()
    }

    /// Opens the 3-step minimalist quick-start guide (on first launch after authorization, or revisit).
    func presentQuickGuide(
        preferencesStore: PreferencesStore,
        isRevisit: Bool,
        onComplete: @escaping () -> Void
    ) {
        self.preferencesStore = preferencesStore
        self.onCompleteOnboarding = onComplete

        stopWatchingPermission()
        dismissDragPill(immediately: true)

        model.stage = .quickGuide
        model.isGranted = true
        model.isDragging = false
        model.isRevisitMode = isRevisit
        model.launchAtLogin = preferencesStore.isLaunchAtLoginEnabled
        showMainWindow()
    }

    func dismissAll() {
        stopWatchingPermission()
        dismissDragPill(immediately: true)
        mainWindow?.orderOut(nil)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === mainWindow else { return }
        if model.stage == .quickGuide {
            completeQuickGuide(closeWindow: false)
        } else if dragPillPanel?.isVisible != true {
            stopWatchingPermission()
        }
    }

    // MARK: - User Actions

    private func openSystemSettingsAndDockDragPill() {
        model.didOpenSystemSettings = true
        sawSystemSettingsWindow = false

        // Trigger macOS System Settings -> Privacy & Security -> Accessibility
        AccessibilityService.openSystemSettings()

        // Hide the centered setup window out of the way and dock the compact drag pill right beneath System Settings
        mainWindow?.orderOut(nil)
        showDockedDragPill()
        startWatchingPermission()
    }

    private func returnFromDragPillToSetupWindow() {
        dismissDragPill(immediately: false)
        guard !AccessibilityService.isTrusted else { return }
        model.stage = .accessibilityRequired
        showMainWindow()
    }

    private func toggleLaunchAtLogin(_ enabled: Bool) {
        guard let preferencesStore else { return }
        let ok = preferencesStore.setLaunchAtLogin(enabled)
        model.launchAtLogin = ok ? enabled : preferencesStore.isLaunchAtLoginEnabled
    }

    private func completeQuickGuide(closeWindow: Bool = true) {
        preferencesStore?.hasCompletedOnboarding = true
        if closeWindow {
            mainWindow?.orderOut(nil)
        }
        let callback = onCompleteOnboarding
        onCompleteOnboarding = nil
        callback?()
    }

    // MARK: - Centered Main Window

    private func showMainWindow() {
        let window = ensureMainWindow()
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func ensureMainWindow() -> NSWindow {
        if let existing = mainWindow {
            return existing
        }

        let rootView = OnboardingWindowRootView(
            model: model,
            onOpenSystemSettings: { [weak self] in
                self?.openSystemSettingsAndDockDragPill()
            },
            onRevealInFinder: {
                AccessibilityService.revealAppInFinder()
            },
            onDragEnded: { [weak self] in
                self?.checkPermissionBurstAfterDrop()
            },
            onToggleLaunchAtLogin: { [weak self] enabled in
                self?.toggleLaunchAtLogin(enabled)
            },
            onFinishQuickGuide: { [weak self] in
                self?.completeQuickGuide(closeWindow: true)
            },
            onQuit: {
                NSApp.terminate(nil)
            }
        )

        let hosting = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hosting)
        window.title = "HoldV"
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = .windowBackgroundColor
        window.setContentSize(Self.mainWindowSize)
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self

        self.mainWindow = window
        return window
    }

    // MARK: - Docked Floating Drag Pill Beneath System Settings

    private func showDockedDragPill() {
        let pill = ensureDragPillPanel()
        let initialFrame = computeWindowFrameBelowSystemSettings()
        pill.alphaValue = 1.0
        pill.setFrame(initialFrame, display: true)
        pill.orderFrontRegardless()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let misty = pill.contentView as? MistyGlassContainerView {
            misty.resetMotionState()
            misty.animateEnter(fromTop: false, reduceMotion: reduceMotion)
        }

        repositionTask?.cancel()
        repositionTask = Task { [weak self] in
            for delay in [350, 850, 1500] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self, let activePill = self.dragPillPanel, activePill.isVisible else { return }
                if let targetFrame = self.findWindowFrameDirectlyBelowSystemSettings() {
                    self.sawSystemSettingsWindow = true
                    if abs(activePill.frame.origin.x - targetFrame.origin.x) > 8
                        || abs(activePill.frame.origin.y - targetFrame.origin.y) > 8 {
                        await NSAnimationContext.runAnimationGroup { ctx in
                            ctx.duration = 0.24
                            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
                            activePill.animator().setFrame(targetFrame, display: true)
                        }
                    }
                    break
                }
            }
        }
    }

    private func dismissDragPill(immediately: Bool) {
        repositionTask?.cancel()
        repositionTask = nil
        pillDismissWorkItem?.cancel()
        pillDismissWorkItem = nil

        guard let pill = dragPillPanel, pill.isVisible else { return }
        if immediately {
            (pill.contentView as? MistyGlassContainerView)?.resetMotionState()
            pill.orderOut(nil)
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let misty = pill.contentView as? MistyGlassContainerView {
            misty.animateExit(toTop: false, reduceMotion: reduceMotion) { [weak pill, weak misty] in
                pill?.orderOut(nil)
                misty?.resetMotionState()
            }
            let failsafe = DispatchWorkItem { [weak pill, weak misty] in
                if pill?.isVisible == true {
                    pill?.orderOut(nil)
                    misty?.resetMotionState()
                }
            }
            pillDismissWorkItem = failsafe
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: failsafe)
        } else {
            pill.orderOut(nil)
        }
    }

    private func ensureDragPillPanel() -> NSPanel {
        if let existing = dragPillPanel {
            return existing
        }

        let windowSize = NSSize(
            width: Self.dragPillSize.width + Self.pillHalo * 2,
            height: Self.dragPillSize.height + Self.pillHalo * 2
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

        let view = AccessibilityDragPillView(
            model: model,
            onDragEnded: { [weak self] in
                self?.checkPermissionBurstAfterDrop()
            },
            onReopenSettings: {
                AccessibilityService.openSystemSettings()
            },
            onBackToGuide: { [weak self] in
                self?.returnFromDragPillToSetupWindow()
            }
        )
        p.contentView = GlassSurfaceFactory.makePanelContentView(
            rootView: view,
            haloInset: Self.pillHalo,
            cornerRadius: 20,
            featherBlur: 9
        )
        self.dragPillPanel = p
        return p
    }

    // MARK: - Instant Permission Detection & Smooth Transition to Stage 2

    private func startWatchingPermission() {
        stopWatchingPermission()

        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = self?.evaluatePermissionAndAdvance()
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
                _ = self?.evaluatePermissionAndAdvance()
            }
        }
    }

    private func tickPermissionWatch() {
        if evaluatePermissionAndAdvance() {
            return
        }

        // If user closed System Settings without granting, smoothly return to the clear setup window
        // instead of leaving them stranded in an empty state.
        guard dragPillPanel?.isVisible == true else { return }
        let settingsVisible = findWindowFrameDirectlyBelowSystemSettings() != nil
        if settingsVisible {
            sawSystemSettingsWindow = true
        } else if sawSystemSettingsWindow && !model.isDragging {
            returnFromDragPillToSetupWindow()
        }
    }

    @discardableResult
    private func evaluatePermissionAndAdvance() -> Bool {
        guard !hasHandledGrant else { return true }
        guard AccessibilityService.isTrusted else { return false }

        hasHandledGrant = true
        stopWatchingPermission()
        model.isGranted = true
        Haptics.commit(enabled: true)
        onAuthorized?()

        let shouldShowWelcome = !(preferencesStore?.hasCompletedOnboarding ?? true)
        let delay: TimeInterval = (dragPillPanel?.isVisible == true) ? 0.65 : 0.2

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.dismissDragPill(immediately: false)
            if shouldShowWelcome, let store = self.preferencesStore {
                self.model.stage = .quickGuide
                self.model.isRevisitMode = false
                self.model.launchAtLogin = store.isLaunchAtLoginEnabled
                self.showMainWindow()
            } else {
                self.mainWindow?.orderOut(nil)
            }
        }
        pillDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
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
            x: visible.midX - Self.dragPillSize.width / 2,
            y: visible.minY + 96,
            width: Self.dragPillSize.width,
            height: Self.dragPillSize.height
        )
        return cardFrame.insetBy(dx: -Self.pillHalo, dy: -Self.pillHalo)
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

            let desiredX = settingsRect.midX - Self.dragPillSize.width / 2
            var desiredY = settingsRect.minY - Self.dragPillSize.height - 14
            if desiredY < visible.minY + margin {
                desiredY = max(visible.minY + margin, settingsRect.minY + 12)
            }

            let clampedX = min(max(desiredX, visible.minX + margin), visible.maxX - Self.dragPillSize.width - margin)
            let clampedY = min(max(desiredY, visible.minY + margin), visible.maxY - Self.dragPillSize.height - margin)

            let cardRect = NSRect(
                x: clampedX,
                y: clampedY,
                width: Self.dragPillSize.width,
                height: Self.dragPillSize.height
            )
            return cardRect.insetBy(dx: -Self.pillHalo, dy: -Self.pillHalo)
        }

        return nil
    }
}

// MARK: - Centered Minimalist Onboarding & Setup View

private struct OnboardingWindowRootView: View {
    @Bindable var model: AccessibilityGuideModel
    let onOpenSystemSettings: () -> Void
    let onRevealInFinder: () -> Void
    let onDragEnded: () -> Void
    let onToggleLaunchAtLogin: (Bool) -> Void
    let onFinishQuickGuide: () -> Void
    let onQuit: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            OnboardingVibrancyBackdrop()
                .ignoresSafeArea()

            RadialGradient(
                colors: colorScheme == .dark
                    ? [Color.accentColor.opacity(0.08), Color.clear]
                    : [Color.accentColor.opacity(0.06), Color.clear],
                center: .top,
                startRadius: 10,
                endRadius: 280
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            Group {
                switch model.stage {
                case .accessibilityRequired:
                    accessibilityStage
                        .transition(.opacity)
                case .quickGuide:
                    quickGuideStage
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: model.stage)
        }
        .frame(width: 460, height: 446)
    }

    // MARK: - Stage 1: Required Accessibility Setup

    private var accessibilityStage: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: 30)

            // Draggable hero icon + concise headline
            VStack(spacing: 10) {
                DraggableAppIconBridge(
                    onDragStateChanged: { model.isDragging = $0 },
                    onDragEnded: onDragEnded
                )
                .frame(width: 58, height: 58)
                .shadow(color: Color.black.opacity(0.16), radius: 8, y: 3)
                .help("也可直接拖拽此图标到系统设置「辅助功能」列表")

                Text("开启辅助功能以使用 HoldV")
                    .font(.system(size: 18, weight: .bold))

                Text("HoldV 需要辅助功能来接替长按 ⌘V、定位输入光标并自动上屏。\n全程 100% 本地离线，不联网不上传。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 28)

            Spacer().frame(height: 20)

            // Crisp 2-step guide card
            VStack(spacing: 0) {
                setupStepRow(
                    number: "1",
                    title: "打开「系统设置 → 隐私与安全性 → 辅助功能」",
                    detail: "点击下方按钮直达设置页，并会在系统设置旁浮出迷你拖放卡"
                )
                cardDivider
                setupStepRow(
                    number: "2",
                    title: "开启 HoldV 开关，或把图标直接拖进列表",
                    detail: "若列表里没有 HoldV，拖动图标松手即可自动添加；开启后立即生效"
                )
            }
            .background(cardBackground)
            .padding(.horizontal, 24)

            // Concise troubleshooting note for macOS TCC stale entries after app updates
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary.opacity(0.8))
                    .padding(.top, 1.5)
                Text("若升级版本后开关已开但仍未生效，在列表中选中 HoldV 点「−」移除，再重新拖入即可。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary.opacity(0.85))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.top, 11)

            Spacer(minLength: 14)

            // Primary action bar
            HStack(spacing: 10) {
                if model.didOpenSystemSettings {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("等待授权中…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button("退出") {
                        onQuit()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Button("访达定位") {
                    onRevealInFinder()
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("在访达中定位 HoldV.app，方便在系统设置点「+」手动添加")

                Button(action: onOpenSystemSettings) {
                    Text(model.didOpenSystemSettings ? "重新打开系统设置" : "前往系统设置开启")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 22)
        }
    }

    // MARK: - Stage 2: Minimalist 3-Step New User Guide

    private var quickGuideStage: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: 28)

            VStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.green)
                    Text(model.isRevisitMode ? "快速上手" : "辅助功能已就绪")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.green)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 3.5)
                .background(Color.green.opacity(0.12), in: Capsule())

                Text("3 步掌握 HoldV")
                    .font(.system(size: 19, weight: .bold))

                Text("无需记忆复杂快捷键，顺手即用")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer().frame(height: 18)

            VStack(spacing: 0) {
                guideFeatureRow(
                    symbol: "command",
                    tint: .blue,
                    title: "短按 ⌘V 秒贴，长按 ⌘V 呼出历史",
                    detail: "长按约 0.2 秒在光标旁弹出；按住 ⌘ 连按 V 可像 ⌘Tab 快速切换，松手即贴"
                )
                cardDivider
                guideFeatureRow(
                    symbol: "magnifyingglass",
                    tint: .purple,
                    title: "输入直搜万物，悬停自动预览",
                    detail: "离线检索图片文字 (OCR)、二维码、视频画面与 Office/PDF；按住条目可直接拖出文件"
                )
                cardDivider
                guideFeatureRow(
                    symbol: "repeat",
                    tint: .teal,
                    title: "⌘+/⌘- 连续粘贴多次，⇧↩ 纯文本粘贴",
                    detail: "右键条目可设别名、去追踪参数或存图到桌面；验证码与 API Key 默认自动打码"
                )
            }
            .background(cardBackground)
            .padding(.horizontal, 24)

            Spacer(minLength: 14)

            HStack(spacing: 12) {
                Toggle(isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { onToggleLaunchAtLogin($0) }
                )) {
                    Text("开机自动启动 HoldV")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .toggleStyle(.checkbox)

                Spacer()

                Button(action: onFinishQuickGuide) {
                    Text(model.isRevisitMode ? "完成" : "开始使用 HoldV")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 22)
        }
    }

    // MARK: - Shared Minimalist Components

    private func setupStepRow(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                .foregroundStyle(Color.accentColor)
                .frame(width: 22, height: 22)
                .background(Color.accentColor.opacity(0.14), in: Circle())
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
    }

    private func guideFeatureRow(symbol: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.14))
                    .frame(width: 30, height: 30)
                Image(systemName: symbol)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12.5)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(colorScheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.74))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.07),
                        lineWidth: 0.6
                    )
            }
    }

    private var cardDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
            .frame(height: 0.6)
            .padding(.leading, 52)
    }
}

private struct OnboardingVibrancyBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - Compact Floating Drag Pill Docked Beneath System Settings

private struct AccessibilityDragPillView: View {
    @Bindable var model: AccessibilityGuideModel
    let onDragEnded: () -> Void
    let onReopenSettings: () -> Void
    let onBackToGuide: () -> Void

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
                    Text("已授权，正在启动 HoldV…")
                        .font(.system(size: 13.5, weight: .semibold))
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
                    .frame(width: 56, height: 56)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                                .offset(y: floatUp && !model.isDragging ? -3 : 1.5)
                                .opacity(model.isDragging ? 0.35 : 0.95)
                            Text(model.isDragging ? "松手添加并开启" : "开开关，或拖入上方列表")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary.opacity(0.92))
                        }

                        Text(model.isDragging ? "拖到「辅助功能」应用列表内松开" : "开启 HoldV 开关后自动生效")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.leading, 18)
                .padding(.trailing, 26)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            }

            if !model.isGranted {
                HStack(spacing: 5) {
                    Button(action: onReopenSettings) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary.opacity(0.85))
                            .frame(width: 20, height: 20)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("重新置顶系统设置")

                    Button(action: onBackToGuide) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary.opacity(0.85))
                            .frame(width: 20, height: 20)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("返回引导页")
                }
                .opacity(isHoveringCard ? 1 : 0.45)
                .animation(.easeOut(duration: 0.14), value: isHoveringCard)
                .padding(8)
            }
        }
        .frame(width: 312, height: 102)
        .background {
            RadialGradient(
                colors: colorScheme == .dark
                    ? [Color.white.opacity(0.04), Color.clear]
                    : [Color.white.opacity(0.24), Color.clear],
                center: .center,
                startRadius: 10,
                endRadius: 165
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
