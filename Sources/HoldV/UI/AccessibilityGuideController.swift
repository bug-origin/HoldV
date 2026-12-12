import AppKit
import HoldVCore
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

enum PillDockSide: Equatable {
    case below
    case above
    case right
    case floating
}

@Observable
final class AccessibilityGuideModel {
    var stage: OnboardingStage = .accessibilityRequired
    var guidePage: Int = 0
    var goingForward: Bool = true
    var isGranted: Bool = AccessibilityService.isTrusted
    var isDragging: Bool = false
    var didOpenSystemSettings: Bool = false
    var launchAtLogin: Bool = false
    var isRevisitMode: Bool = false
    var languageRevision: Int = 0

    // Smart floating helper pill state
    var pillDockSide: PillDockSide = .below
    var showSlowGrantRescueLink: Bool = false
    var isRescueTipExpanded: Bool = false

    // Hands-on interactive practice progress (Pages 0, 1)
    var didPracticeHoldV: Bool = false
    var didPracticeDragDrop: Bool = false

    func isPracticeCompleted(forPage page: Int) -> Bool {
        switch page {
        case 0: return didPracticeHoldV
        case 1: return didPracticeDragDrop
        default: return false
        }
    }

    func resetPracticeProgress() {
        didPracticeHoldV = false
        didPracticeDragDrop = false
    }
}

/// Minimalist, visual-first Onboarding & Accessibility Authorization controller.
///
/// - Stage 1 (`.accessibilityRequired`): Dead-simple 1-button Accessibility setup that auto-registers HoldV
///   into macOS System Settings (`AXIsProcessTrustedWithOptions`), pairs with a live-tracking non-overlapping
///   floating drag helper pill with directional pointers and Touch ID reassurance, and reveals stale-TCC rescue
///   only progressively after 12s so first-time users see zero technical clutter.
/// - Stage 2 (`.quickGuide`): 3-card interactive onboarding — 2 hands-on trials for core gestures
///   (real ⌘V hold, 1:1 drag-to-paste from Notch) + 1 concise shortcuts overview card.
final class AccessibilityGuideController: NSObject, NSWindowDelegate {
    private static let mainWindowSize = NSSize(width: 456, height: 478)
    private static let dragPillCompactSize = NSSize(width: 356, height: 106)
    private static let dragPillExpandedSize = NSSize(width: 356, height: 152)
    private static let pillHalo: CGFloat = 34

    private var mainWindow: NSWindow?
    private var dragPillPanel: NSPanel?
    private let model = AccessibilityGuideModel()

    private var pollTimer: Timer?
    private var distributedObserver: NSObjectProtocol?
    private var repositionTask: Task<Void, Never>?
    private var pillDismissWorkItem: DispatchWorkItem?
    private var hasHandledGrant = false
    private var hasTriggeredSystemPromptThisSession = false
    private var sawSystemSettingsWindow = false
    private var userManuallyMovedPill = false
    private var isProgrammaticallyMovingPill = false
    private var pillShownAt: Date?

    private var preferencesStore: PreferencesStore?
    private var onAuthorized: (() -> Void)?
    private var onCompleteOnboarding: (() -> Void)?

    private var currentDragPillCardSize: NSSize {
        model.isRescueTipExpanded ? Self.dragPillExpandedSize : Self.dragPillCompactSize
    }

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
        mainWindow?.isMovableByWindowBackground = true
        startWatchingPermission()
    }

    /// Opens the 3-card hands-on quick-start guide (on first launch after authorization, or revisit).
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
        model.guidePage = 0
        model.goingForward = true
        model.isGranted = true
        model.isDragging = false
        model.isRevisitMode = isRevisit
        model.launchAtLogin = preferencesStore.isLaunchAtLoginEnabled
        model.resetPracticeProgress()
        showMainWindow()
        mainWindow?.isMovableByWindowBackground = false
    }

    func refreshLanguage() {
        model.languageRevision &+= 1
    }

    func dismissAll() {
        stopWatchingPermission()
        dismissDragPill(immediately: true)
        releaseMainWindow()
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === mainWindow else { return }
        if model.stage == .quickGuide {
            completeQuickGuide(closeWindow: false)
        } else if dragPillPanel?.isVisible != true {
            stopWatchingPermission()
        }
        releaseMainWindow()
    }

    func windowDidMove(_ notification: Notification) {
        guard (notification.object as? NSWindow) === dragPillPanel,
              !isProgrammaticallyMovingPill,
              dragPillPanel?.isVisible == true else {
            return
        }
        userManuallyMovedPill = true
    }

    // MARK: - User Actions

    private func openSystemSettingsAndDockDragPill() {
        model.didOpenSystemSettings = true
        model.showSlowGrantRescueLink = false
        model.isRescueTipExpanded = false
        sawSystemSettingsWindow = false
        userManuallyMovedPill = false
        pillShownAt = Date()

        // First time in this session, register HoldV directly into macOS Accessibility TCC table
        // so brand-new users see HoldV already sitting in the list ready to toggle ON!
        if !hasTriggeredSystemPromptThisSession {
            hasTriggeredSystemPromptThisSession = true
            _ = AccessibilityService.requestPromptIfNeeded()
        }

        // Open System Settings → Privacy & Security → Accessibility straight to the front
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            AccessibilityService.openSystemSettings()
        }

        releaseMainWindow()
        showDockedDragPill()
        startWatchingPermission()
    }

    private func toggleRescueTipExpanded() {
        model.isRescueTipExpanded.toggle()
        guard let pill = dragPillPanel, pill.isVisible else { return }
        let targetCardSize = currentDragPillCardSize
        let newHeight = targetCardSize.height + Self.pillHalo * 2
        let newWidth = targetCardSize.width + Self.pillHalo * 2
        let oldFrame = pill.frame
        let deltaH = newHeight - oldFrame.height
        let updatedFrame = NSRect(
            x: oldFrame.origin.x,
            y: oldFrame.origin.y - deltaH,
            width: newWidth,
            height: newHeight
        )
        movePillProgrammatically(pill, to: updatedFrame, animated: true)
    }

    private func movePillProgrammatically(_ pill: NSPanel, to frame: NSRect, animated: Bool) {
        isProgrammaticallyMovingPill = true
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.24
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
                pill.animator().setFrame(frame, display: true)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    self?.isProgrammaticallyMovingPill = false
                }
            }
        } else {
            pill.setFrame(frame, display: true)
            isProgrammaticallyMovingPill = false
        }
    }

    private func returnFromDragPillToSetupWindow() {
        dismissDragPill(immediately: false)
        guard !AccessibilityService.isTrusted else { return }
        model.stage = .accessibilityRequired
        showMainWindow()
        mainWindow?.isMovableByWindowBackground = true
    }

    private func toggleLaunchAtLogin(_ enabled: Bool) {
        guard let preferencesStore else { return }
        let ok = preferencesStore.setLaunchAtLogin(enabled)
        model.launchAtLogin = ok ? enabled : preferencesStore.isLaunchAtLoginEnabled
    }

    private func completeQuickGuide(closeWindow: Bool = true) {
        preferencesStore?.hasCompletedOnboarding = true
        if closeWindow {
            releaseMainWindow()
        }
        let callback = onCompleteOnboarding
        onCompleteOnboarding = nil
        callback?()
    }

    private func releaseMainWindow() {
        guard let window = mainWindow else { return }
        window.delegate = nil
        window.orderOut(nil)
        window.contentViewController = nil
        mainWindow = nil
    }

    private func releaseDragPillPanel() {
        guard let pill = dragPillPanel else { return }
        pill.delegate = nil
        (pill.contentView as? MistyGlassContainerView)?.resetMotionState()
        pill.orderOut(nil)
        pill.contentView = nil
        dragPillPanel = nil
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
            windowProvider: { [weak self] in
                self?.mainWindow
            },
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

    // MARK: - Docked Floating Drag Pill Beside / Beneath System Settings

    private func showDockedDragPill() {
        let pill = ensureDragPillPanel()
        let placement = computeBestPillPlacement()
        model.pillDockSide = placement.side
        pill.alphaValue = 1.0
        movePillProgrammatically(pill, to: placement.frame, animated: false)
        pill.orderFrontRegardless()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let misty = pill.contentView as? MistyGlassContainerView {
            misty.resetMotionState()
            misty.animateEnter(fromTop: placement.side == .above, reduceMotion: reduceMotion)
        }

        repositionTask?.cancel()
        repositionTask = Task { [weak self] in
            for delay in [300, 750, 1400, 2400] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self,
                      !self.userManuallyMovedPill,
                      let activePill = self.dragPillPanel, activePill.isVisible else {
                    return
                }
                if let docked = self.findSmartDockPlacementNearSystemSettings() {
                    self.sawSystemSettingsWindow = true
                    self.model.pillDockSide = docked.side
                    if abs(activePill.frame.origin.x - docked.frame.origin.x) > 8
                        || abs(activePill.frame.origin.y - docked.frame.origin.y) > 8 {
                        self.movePillProgrammatically(activePill, to: docked.frame, animated: true)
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

        guard let pill = dragPillPanel, pill.isVisible else {
            releaseDragPillPanel()
            return
        }
        if immediately {
            releaseDragPillPanel()
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let misty = pill.contentView as? MistyGlassContainerView {
            misty.animateExit(toTop: false, reduceMotion: reduceMotion) { [weak self] in
                self?.releaseDragPillPanel()
            }
            let failsafe = DispatchWorkItem { [weak self] in
                self?.releaseDragPillPanel()
            }
            pillDismissWorkItem = failsafe
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: failsafe)
        } else {
            releaseDragPillPanel()
        }
    }

    private func ensureDragPillPanel() -> NSPanel {
        if let existing = dragPillPanel {
            return existing
        }

        let cardSize = currentDragPillCardSize
        let windowSize = NSSize(
            width: cardSize.width + Self.pillHalo * 2,
            height: cardSize.height + Self.pillHalo * 2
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
        p.delegate = self

        let view = AccessibilityDragPillView(
            model: model,
            onDragEnded: { [weak self] in
                self?.checkPermissionBurstAfterDrop()
            },
            onToggleRescueTip: { [weak self] in
                self?.toggleRescueTipExpanded()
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

        guard let pill = dragPillPanel, pill.isVisible else { return }

        // Progressive disclosure: only show the subtle "Already ON?" stale-TCC rescue after 12s of waiting
        if !model.showSlowGrantRescueLink, let shownAt = pillShownAt, Date().timeIntervalSince(shownAt) >= 12 {
            withAnimation(.easeOut(duration: 0.25)) {
                model.showSlowGrantRescueLink = true
            }
        }

        if let docked = findSmartDockPlacementNearSystemSettings() {
            sawSystemSettingsWindow = true
            if !userManuallyMovedPill && !model.isDragging && !isProgrammaticallyMovingPill {
                model.pillDockSide = docked.side
                if abs(pill.frame.origin.x - docked.frame.origin.x) > 10
                    || abs(pill.frame.origin.y - docked.frame.origin.y) > 10 {
                    movePillProgrammatically(pill, to: docked.frame, animated: true)
                }
            }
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
        let delay: TimeInterval = (dragPillPanel?.isVisible == true) ? 0.55 : 0.35

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.dismissDragPill(immediately: false)
            if shouldShowWelcome, let store = self.preferencesStore {
                self.model.stage = .quickGuide
                self.model.guidePage = 0
                self.model.goingForward = true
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

    // MARK: - Smart Non-Overlapping Multi-Side Docking Around System Settings

    private func computeBestPillPlacement() -> (frame: NSRect, side: PillDockSide) {
        if let docked = findSmartDockPlacementNearSystemSettings() {
            sawSystemSettingsWindow = true
            return docked
        }
        let cardSize = currentDragPillCardSize
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let cardFrame = NSRect(
            x: visible.midX - cardSize.width / 2,
            y: visible.minY + 96,
            width: cardSize.width,
            height: cardSize.height
        )
        return (cardFrame.insetBy(dx: -Self.pillHalo, dy: -Self.pillHalo), .floating)
    }

    private func findSmartDockPlacementNearSystemSettings() -> (frame: NSRect, side: PillDockSide)? {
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
        let settingsPIDs = Set(
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
                .map(\.processIdentifier)
        )
        let settingsOwners: Set<String> = [
            "System Settings", "System Preferences",
            "系统设置", "系统偏好设置", "系統設定", "系統偏好設定",
            "システム設定", "システム環境設定",
            "시스템 설정", "시스템 환경설정",
            "Ajustes del Sistema", "Preferencias del Sistema"
        ]

        let cardSize = currentDragPillCardSize

        for windowInfo in list {
            let owner = windowInfo[kCGWindowOwnerName as String] as? String
            let pid = (windowInfo[kCGWindowOwnerPID as String] as? Int32) ?? -1
            let isSettingsWindow = settingsPIDs.contains(pid) || (owner.map { settingsOwners.contains($0) } ?? false)
            guard isSettingsWindow,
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
            let margin: CGFloat = 12
            let gap: CGFloat = 12

            let cardRect: NSRect
            let side: PillDockSide

            // Priority 1: Directly BELOW System Settings (most intuitive upward drag/look!)
            let belowY = settingsRect.minY - cardSize.height - gap
            if belowY >= visible.minY + margin {
                let desiredX = settingsRect.midX - cardSize.width * 0.5
                let clampedX = min(max(desiredX, visible.minX + margin), visible.maxX - cardSize.width - margin)
                cardRect = NSRect(x: clampedX, y: belowY, width: cardSize.width, height: cardSize.height)
                side = .below
            }
            // Priority 2: Directly to the RIGHT of System Settings (ideal on 13"/14" MacBook Air/Pro, never covers +/−!)
            else if settingsRect.maxX + gap + cardSize.width <= visible.maxX - margin {
                let desiredY = settingsRect.midY - cardSize.height * 0.5
                let clampedY = min(max(desiredY, visible.minY + margin), visible.maxY - cardSize.height - margin)
                cardRect = NSRect(x: settingsRect.maxX + gap, y: clampedY, width: cardSize.width, height: cardSize.height)
                side = .right
            }
            // Priority 3: Directly ABOVE System Settings
            else if settingsRect.maxY + gap + cardSize.height <= visible.maxY - margin {
                let desiredX = settingsRect.midX - cardSize.width * 0.5
                let clampedX = min(max(desiredX, visible.minX + margin), visible.maxX - cardSize.width - margin)
                cardRect = NSRect(x: clampedX, y: settingsRect.maxY + gap, width: cardSize.width, height: cardSize.height)
                side = .above
            }
            // Priority 4: Clean bottom-right corner (never blocks bottom-left +/− controls!)
            else {
                let safeX = visible.maxX - cardSize.width - margin
                let safeY = visible.minY + margin
                cardRect = NSRect(x: safeX, y: safeY, width: cardSize.width, height: cardSize.height)
                side = .floating
            }

            return (cardRect.insetBy(dx: -Self.pillHalo, dy: -Self.pillHalo), side)
        }

        return nil
    }
}

// MARK: - Centered Ultra-Minimalist Onboarding Window Root

private struct OnboardingWindowRootView: View {
    @Bindable var model: AccessibilityGuideModel
    let windowProvider: () -> NSWindow?
    let onOpenSystemSettings: () -> Void
    let onRevealInFinder: () -> Void
    let onDragEnded: () -> Void
    let onToggleLaunchAtLogin: (Bool) -> Void
    let onFinishQuickGuide: () -> Void
    let onQuit: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = model.languageRevision
        ZStack {
            OnboardingVibrancyBackdrop()
                .ignoresSafeArea()

            let glowTint: Color = (colorScheme == .dark ? Color.white : Color.black)
            let glowOpacity: Double = (colorScheme == .dark ? 0.055 : 0.028)

            RadialGradient(
                colors: [glowTint.opacity(glowOpacity), Color.clear],
                center: .top,
                startRadius: 8,
                endRadius: 270
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            Group {
                switch model.stage {
                case .accessibilityRequired:
                    accessibilityStage
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                case .quickGuide:
                    quickGuideStage
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }
            }
            .animation(
                reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.42, bounce: 0.08),
                value: model.stage
            )
        }
        .frame(width: 456, height: 478)
        .tint(HoldVTheme.accent(for: colorScheme))
    }

    // MARK: - Stage 1: Dead-Simple 1-Button Accessibility Setup

    private var accessibilityStage: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: 44)

            DraggableAppIconBridge(
                onDragStateChanged: { model.isDragging = $0 },
                onDragEnded: onDragEnded
            )
            .frame(width: 68, height: 68)
            .shadow(color: Color.black.opacity(0.16), radius: 12, y: 5)

            Spacer().frame(height: 16)

            Text(L10n.pick(
                zh: "只需一步，开启粘贴权限",
                en: "One Quick Step to Start"
            ))
            .font(.system(size: 20, weight: .bold))
            .multilineTextAlignment(.center)

            Spacer().frame(height: 6)

            Text(L10n.pick(
                zh: "让长按 ⌘V 唤出历史与自动粘贴即刻生效",
                en: "Enables Hold ⌘V history and seamless auto-paste"
            ))
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)

            Spacer().frame(height: 28)

            // Instant visual hint: miniature macOS Accessibility toggle switching ON (zero reading needed!)
            OnboardingAccessibilitySwitchDemo(isGranted: model.isGranted)
                .padding(.horizontal, 36)

            Spacer()

            VStack(spacing: 12) {
                Button(action: onOpenSystemSettings) {
                    HStack(spacing: 6) {
                        if model.didOpenSystemSettings && !model.isGranted {
                            ProgressView()
                                .controlSize(.small)
                                .tint(colorScheme == .dark ? Color.black.opacity(0.75) : Color.white)
                        }
                        Text(
                            model.didOpenSystemSettings
                                ? L10n.pick(zh: "再次打开系统设置", en: "Reopen System Settings")
                                : L10n.pick(zh: "打开系统设置", en: "Open System Settings")
                        )
                    }
                }
                .buttonStyle(OnboardingMonochromeButtonStyle(fullWidth: true, verticalPadding: 10, cornerRadius: 10))
                .keyboardShortcut(.defaultAction)

                HStack(spacing: 14) {
                    Button(L10n.pick(zh: "退出", en: "Quit")) {
                        onQuit()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary.opacity(0.75))

                    if model.didOpenSystemSettings {
                        Text("·")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary.opacity(0.4))

                        Button(L10n.pick(zh: "访达定位应用", en: "Show App in Finder")) {
                            onRevealInFinder()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary.opacity(0.85))
                    }
                }
                .frame(height: 16)
            }
            .padding(.horizontal, 36)
            .padding(.bottom, 26)
        }
    }

    // MARK: - Stage 2: 2 Hands-On Practice Steps + Shortcuts Overview

    private static let totalGuidePages = 3
    private static let finalPageIndex = 2

    private func navigateToPage(_ target: Int, springAnim: Animation) {
        let clamped = min(max(target, 0), Self.totalGuidePages - 1)
        guard clamped != model.guidePage else { return }
        model.goingForward = clamped > model.guidePage
        withAnimation(springAnim) {
            model.guidePage = clamped
        }
    }

    private var quickGuideStage: some View {
        let totalPages = Self.totalGuidePages
        let lastPage = Self.finalPageIndex
        let page = min(max(model.guidePage, 0), totalPages - 1)
        let isFinalPage = (page == lastPage)
        let currentPagePracticed = model.isPracticeCompleted(forPage: page)
        let isDark = (colorScheme == .dark)
        let activeMonochromeDot = isDark ? Color.white.opacity(0.92) : Color.black.opacity(0.82)
        let springAnim: Animation = reduceMotion
            ? .easeOut(duration: 0.16)
            : .spring(duration: 0.44, bounce: 0.08)

        let cardTransition: AnyTransition = reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .move(edge: model.goingForward ? .trailing : .leading)
                    .combined(with: .opacity)
                    .combined(with: .scale(scale: 0.96)),
                removal: .move(edge: model.goingForward ? .leading : .trailing)
                    .combined(with: .opacity)
                    .combined(with: .scale(scale: 0.96))
            )

        return VStack(spacing: 0) {
            Spacer().frame(height: 24)

            // Refined monochrome / emerald progress capsules
            HStack(spacing: 6) {
                ForEach(0..<totalPages, id: \.self) { idx in
                    let active = (idx == page)
                    let done = model.isPracticeCompleted(forPage: idx)
                    let dotColor: Color = {
                        if active {
                            return done ? HoldVTheme.emerald : activeMonochromeDot
                        }
                        if done {
                            return HoldVTheme.emerald.opacity(0.68)
                        }
                        return Color.primary.opacity(isDark ? 0.20 : 0.14)
                    }()

                    Button {
                        navigateToPage(idx, springAnim: springAnim)
                    } label: {
                        Capsule()
                            .fill(dotColor)
                            .frame(width: active ? 24 : (done ? 8 : 6.5), height: 6.5)
                            .contentShape(Rectangle().inset(by: -6))
                    }
                    .buttonStyle(.plain)
                }
            }
            .animation(springAnim, value: page)
            .animation(.spring(duration: 0.30, bounce: 0.2), value: model.didPracticeHoldV)
            .animation(.spring(duration: 0.30, bounce: 0.2), value: model.didPracticeDragDrop)

            // Interactive visual hero + 1-line title + 1-line subtitle
            ZStack {
                Group {
                    switch page {
                    case 0:
                        onboardingCard(
                            hero: OnboardingHoldVHero(
                                isActive: page == 0,
                                isCompleted: model.didPracticeHoldV,
                                windowProvider: windowProvider,
                                onComplete: {
                                    withAnimation(.spring(duration: 0.34, bounce: 0.22)) {
                                        model.didPracticeHoldV = true
                                    }
                                }
                            ),
                            title: L10n.pick(
                                zh: "长按 ⌘V，历史随手即现",
                                en: "Hold ⌘V for Instant History"
                            ),
                            subtitle: L10n.pick(
                                zh: "短按照常粘贴，长按片刻就在光标旁展开剪贴板",
                                en: "Tap to paste as usual, or hold briefly to summon your history"
                            )
                        )
                        .id("page-0")
                        .transition(cardTransition)

                    case 1:
                        onboardingCard(
                            hero: OnboardingNotchDragHero(
                                isCompleted: model.didPracticeDragDrop,
                                onComplete: {
                                    withAnimation(.spring(duration: 0.34, bounce: 0.22)) {
                                        model.didPracticeDragDrop = true
                                    }
                                }
                            ),
                            title: L10n.pick(
                                zh: "卡片一拖即贴，顶部随时暂存",
                                en: "Drag to Paste · Stash in the Notch"
                            ),
                            subtitle: L10n.pick(
                                zh: "把卡片拖进下方框试试，平时滑到屏幕顶部即可随时存取",
                                en: "Drag any card below to try — hover the top notch anytime to stash or grab"
                            )
                        )
                        .id("page-1")
                        .transition(cardTransition)

                    default:
                        onboardingCard(
                            hero: OnboardingShortcutsCheatsheetHero(),
                            title: L10n.pick(
                                zh: "更多顺手小技能，用着自然就会",
                                en: "More Little Superpowers"
                            ),
                            subtitle: L10n.pick(
                                zh: "随时可从菜单栏重新打开此引导",
                                en: "Reopen this guide anytime from the menu bar"
                            )
                        )
                        .id("page-2")
                        .transition(cardTransition)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            // Hidden keyboard navigation
            HStack(spacing: 0) {
                Button("") {
                    guard page > 0 else { return }
                    navigateToPage(page - 1, springAnim: springAnim)
                }
                .keyboardShortcut(.leftArrow, modifiers: [])

                Button("") {
                    guard page < totalPages - 1 else { return }
                    navigateToPage(page + 1, springAnim: springAnim)
                }
                .keyboardShortcut(.rightArrow, modifiers: [])

                Button("") {
                    onFinishQuickGuide()
                }
                .keyboardShortcut(.cancelAction)
            }
            .opacity(0)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            // Refined monochrome & frosted-glass footer
            HStack(spacing: 10) {
                if page == 0 {
                    Button(L10n.pick(zh: "跳过", en: "Skip")) {
                        onFinishQuickGuide()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                } else if isFinalPage {
                    OnboardingCheckboxToggle(
                        title: L10n.pick(zh: "开机自启", en: "Launch at login"),
                        isOn: Binding(
                            get: { model.launchAtLogin },
                            set: { onToggleLaunchAtLogin($0) }
                        )
                    )
                } else {
                    Button(L10n.pick(zh: "上一步", en: "Back")) {
                        navigateToPage(page - 1, springAnim: springAnim)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if isFinalPage {
                    Button(action: onFinishQuickGuide) {
                        Text(
                            model.isRevisitMode
                                ? L10n.pick(zh: "知道了", en: "Got It")
                                : L10n.pick(zh: "开始使用", en: "Get Started")
                        )
                        .padding(.horizontal, 6)
                    }
                    .buttonStyle(OnboardingMonochromeButtonStyle(verticalPadding: 7.5, cornerRadius: 9))
                    .keyboardShortcut(.defaultAction)
                } else if currentPagePracticed {
                    Button {
                        navigateToPage(page + 1, springAnim: springAnim)
                    } label: {
                        HStack(spacing: 4.5) {
                            Text(L10n.pick(zh: "下一步", en: "Next"))
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .padding(.horizontal, 4)
                    }
                    .buttonStyle(OnboardingMonochromeButtonStyle(variant: .emerald, verticalPadding: 7.5, cornerRadius: 9))
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button {
                        navigateToPage(page + 1, springAnim: springAnim)
                    } label: {
                        HStack(spacing: 4.5) {
                            Text(L10n.pick(zh: "先跳过", en: "Skip Step"))
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .padding(.horizontal, 2)
                    }
                    .buttonStyle(HoldVSecondaryButtonStyle(verticalPadding: 7, cornerRadius: 9))
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 22)
        }
    }

    private func onboardingCard<Hero: View>(hero: Hero, title: String, subtitle: String) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 10)

            hero
                .frame(width: 364, height: 226)

            Spacer().frame(height: 16)

            Text(title)
                .font(.system(size: 19.5, weight: .bold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 22)

            Spacer().frame(height: 6)

            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .padding(.horizontal, 28)

            Spacer(minLength: 12)
        }
    }
}

// MARK: - Animated Self-Explanatory Visual Hero Stages

/// Stage 1 Visual: Miniature macOS Accessibility toggle row smoothly flicking ON so users get it in 0.5s.
private struct OnboardingAccessibilitySwitchDemo: View {
    let isGranted: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var toggleOn = false

    var body: some View {
        let shownOn = isGranted || toggleOn
        VStack(spacing: 12) {
            HStack(spacing: 11) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                Text("HoldV")
                    .font(.system(size: 13.5, weight: .semibold))

                Spacer()

                // Authentic macOS pill toggle animation
                ZStack(alignment: shownOn ? .trailing : .leading) {
                    Capsule()
                        .fill(shownOn ? Color.green : Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.14))
                        .frame(width: 38, height: 22)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 18, height: 18)
                        .shadow(color: Color.black.opacity(0.18), radius: 2, y: 1)
                        .padding(2)
                }
                .animation(.spring(duration: 0.36, bounce: 0.18), value: shownOn)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.75))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                isGranted
                                    ? Color.green.opacity(0.45)
                                    : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08),
                                lineWidth: 0.8
                            )
                    }
            }

            HStack(spacing: 5) {
                if !isGranted {
                    Image(systemName: "touchid")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary.opacity(0.8))
                }
                Text(
                    isGranted
                        ? L10n.pick(zh: "已开启，马上进入引导…", en: "Enabled! Almost ready…")
                        : L10n.pick(zh: "打开 HoldV 开关，按提示用指纹或密码确认即可", en: "Flip HoldV on, then confirm with Touch ID or password")
                )
                .font(.system(size: 11.5))
                .foregroundStyle(isGranted ? Color.green : Color.secondary.opacity(0.88))
            }
        }
        .task(id: isGranted) {
            guard !isGranted else { return }
            if reduceMotion {
                toggleOn = true
                return
            }
            while !Task.isCancelled {
                toggleOn = false
                try? await Task.sleep(for: .milliseconds(750))
                guard !Task.isCancelled else { return }
                toggleOn = true
                try? await Task.sleep(for: .milliseconds(1600))
            }
        }
    }
}

/// Compact top-right status pill showing whether a core onboarding step is ready to try or mastered.
private struct OnboardingPracticeBadge: View {
    let stepIndex: Int
    let totalSteps: Int
    let isCompleted: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        let isDark = (colorScheme == .dark)
        HStack(spacing: 4.5) {
            if isCompleted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(HoldVTheme.emerald)
            } else {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 5.5, height: 5.5)
                    .scaleEffect(pulse ? 1.28 : 0.85)
                    .opacity(pulse ? 1.0 : 0.55)
            }

            Text(
                isCompleted
                    ? L10n.pick(zh: "已掌握", en: "Done")
                    : L10n.pick(
                        zh: "动手试试 \(stepIndex)/\(totalSteps)",
                        en: "Try \(stepIndex)/\(totalSteps)"
                    )
            )
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(isCompleted ? HoldVTheme.emerald : Color.accentColor)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            (isCompleted ? HoldVTheme.emerald : Color.accentColor).opacity(isDark ? 0.17 : 0.11),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .strokeBorder(
                    (isCompleted ? HoldVTheme.emerald : Color.accentColor).opacity(isDark ? 0.28 : 0.20),
                    lineWidth: 0.6
                )
        }
        .animation(.spring(duration: 0.30, bounce: 0.22), value: isCompleted)
        .onAppear {
            guard !reduceMotion, !isCompleted else { return }
            withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

/// Step 1/3 Hands-On Practice: Press & hold real physical `⌘V` (0.22s) — or the on-screen keycaps —
/// to feel the exact tap-vs-hold threshold and summon the miniature frosted HoldV popup, then pick with `↑ ↓`.
private struct OnboardingHoldVHero: View {
    let isActive: Bool
    let isCompleted: Bool
    let windowProvider: () -> NSWindow?
    let onComplete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isCommandDown = false
    @State private var isHoldingCombo = false
    @State private var holdProgress: CGFloat = 0
    @State private var popupVisible = false
    @State private var hasUnlocked = false
    @State private var activeRow = 0
    @State private var currentHoldSucceeded = false
    @State private var shortTapHintVisible = false
    @State private var retriggerBounce = false
    @State private var hintPulse = false
    @State private var holdTask: Task<Void, Never>?
    @State private var shortTapResetTask: Task<Void, Never>?
    @State private var localEventMonitor: Any?

    private static let holdThresholdMs = 220

    var body: some View {
        let isDark = (colorScheme == .dark)
        let showPopup = popupVisible || hasUnlocked || isCompleted

        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(isDark ? Color.white.opacity(0.045) : Color.white.opacity(0.55))
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(
                            showPopup
                                ? HoldVTheme.emerald.opacity(isDark ? 0.38 : 0.34)
                                : Color.primary.opacity(isDark ? 0.09 : 0.06),
                            lineWidth: 0.9
                        )
                }

            VStack(spacing: 12) {
                // Top area: silhouette awaiting real ⌘V hold -> springs into real frosted HoldV popup!
                ZStack {
                    if !showPopup {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                style: StrokeStyle(lineWidth: 1.1, dash: [4.5, 3.5])
                            )
                            .foregroundStyle(
                                isHoldingCombo
                                    ? Color.accentColor.opacity(0.58)
                                    : Color.primary.opacity(isDark ? 0.14 : 0.12)
                            )
                            .frame(width: 222, height: 86)
                            .background(
                                (isHoldingCombo ? Color.accentColor.opacity(0.06) : Color.clear),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .overlay {
                                VStack(spacing: 4) {
                                    Image(systemName: isHoldingCombo ? "sparkle" : "keyboard")
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(isHoldingCombo ? Color.accentColor : Color.secondary.opacity(0.65))
                                    Text(
                                        isHoldingCombo
                                            ? L10n.pick(zh: "保持按住…", en: "Keep holding…")
                                            : L10n.pick(zh: "按住键盘 ⌘ + V 唤出这里", en: "Hold ⌘ + V on your keyboard")
                                    )
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(isHoldingCombo ? Color.accentColor : Color.secondary.opacity(0.75))
                                }
                            }
                            .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    } else {
                        VStack(spacing: 4.5) {
                            miniClipRow(
                                index: 0,
                                highlighted: activeRow == 0,
                                icon: AnyView(
                                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                        .fill(LinearGradient(colors: [.blue, .purple.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                        .frame(width: 22, height: 15)
                                ),
                                title: L10n.pick(zh: "屏幕截图 1440×900", en: "Screenshot 1440×900")
                            )
                            miniClipRow(
                                index: 1,
                                highlighted: activeRow == 1,
                                icon: AnyView(
                                    Circle()
                                        .fill(Color(red: 1.0, green: 0.42, blue: 0.30))
                                        .frame(width: 13, height: 13)
                                        .frame(width: 22, height: 15)
                                ),
                                title: "#FF6B4A"
                            )
                            miniClipRow(
                                index: 2,
                                highlighted: activeRow == 2,
                                icon: AnyView(
                                    Image(systemName: "doc.text.fill")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(activeRow == 2 ? Color.white.opacity(0.9) : Color.secondary)
                                        .frame(width: 22, height: 15)
                                ),
                                title: "https://holdv.app"
                            )
                        }
                        .padding(7)
                        .frame(width: 222)
                        .background {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(isDark ? Color(white: 0.16).opacity(0.96) : Color.white.opacity(0.97))
                                .shadow(color: Color.black.opacity(isDark ? 0.36 : 0.11), radius: 14, y: 6)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(HoldVTheme.emerald.opacity(isDark ? 0.30 : 0.22), lineWidth: 0.8)
                                }
                        }
                        .scaleEffect(retriggerBounce ? 1.04 : 1.0)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.86, anchor: .bottom)).combined(with: .offset(y: 12)),
                            removal: .opacity
                        ))
                    }
                }
                .frame(height: 92)
                .animation(.spring(duration: 0.38, bounce: 0.22), value: showPopup)
                .animation(.easeOut(duration: 0.14), value: activeRow)
                .animation(.spring(duration: 0.22, bounce: 0.28), value: retriggerBounce)

                // Tactile [ ⌘ ] + [ V ] keycaps + linear 0.22s hold gauge
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        tactileKeycap(
                            "⌘",
                            pressed: isHoldingCombo || isCommandDown,
                            subtlePulse: !showPopup && !isHoldingCombo && hintPulse,
                            isDark: isDark
                        )
                        tactileKeycap(
                            "V",
                            pressed: isHoldingCombo,
                            subtlePulse: !showPopup && !isHoldingCombo && hintPulse,
                            isDark: isDark
                        )
                    }
                    .contentShape(Rectangle().inset(by: -6))
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in
                                beginHoldAttempt()
                            }
                            .onEnded { _ in
                                endHoldAttempt()
                            }
                    )

                    // Linear 0.22s hold fill bar (per gesture guidelines: linear progress during hold)
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(isDark ? 0.10 : 0.08))
                            .frame(width: 92, height: 3.5)

                        Capsule()
                            .fill(showPopup ? HoldVTheme.emerald : Color.accentColor)
                            .frame(width: 92 * (showPopup && !isHoldingCombo ? 1.0 : holdProgress), height: 3.5)
                    }

                    // Live coaching feedback line
                    Text(statusPrompt(showPopup: showPopup))
                        .font(.system(size: 10.5, weight: (showPopup || shortTapHintVisible) ? .semibold : .regular))
                        .foregroundStyle(
                            showPopup
                                ? HoldVTheme.emerald
                                : (shortTapHintVisible ? HoldVTheme.amber : Color.secondary.opacity(0.72))
                        )
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, 12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 16)
            .padding(.bottom, 10)

            OnboardingPracticeBadge(stepIndex: 1, totalSteps: 2, isCompleted: showPopup)
                .padding(10)
        }
        .onAppear {
            hasUnlocked = isCompleted
            popupVisible = isCompleted
            syncKeyboardMonitor(active: isActive)
            if !reduceMotion && !isCompleted {
                withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) {
                    hintPulse = true
                }
            }
        }
        .onChange(of: isActive) { _, active in
            syncKeyboardMonitor(active: active)
            if !active {
                cancelPendingHold()
            }
        }
        .onChange(of: isCompleted) { _, done in
            if done {
                hasUnlocked = true
                popupVisible = true
            }
        }
        .onDisappear {
            removeKeyboardMonitor()
            cancelPendingHold()
        }
    }

    private func statusPrompt(showPopup: Bool) -> String {
        if showPopup {
            return L10n.pick(
                zh: "✓ 唤出成功！按 ↑ ↓ 选一条试试，或直接下一步",
                en: "✓ Summoned! Try ↑ ↓ to highlight a row, or tap Next"
            )
        }
        if shortTapHintVisible {
            return L10n.pick(
                zh: "短按是普通粘贴 · 再多按住 0.2 秒即可唤出",
                en: "Quick tap pastes normally · Hold 0.2s longer to summon"
            )
        }
        return L10n.pick(
            zh: "按住键盘 ⌘V（或鼠标按住上方按键）0.2 秒",
            en: "Hold ⌘V on keyboard (or press keys above) for 0.2s"
        )
    }

    private func syncKeyboardMonitor(active: Bool) {
        if active {
            installKeyboardMonitorIfNeeded()
        } else {
            removeKeyboardMonitor()
        }
    }

    private func installKeyboardMonitorIfNeeded() {
        guard localEventMonitor == nil else { return }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
            guard windowProvider()?.isKeyWindow == true else { return event }

            switch event.type {
            case .flagsChanged:
                let cmdDown = event.modifierFlags.contains(.command)
                isCommandDown = cmdDown
                if !cmdDown && isHoldingCombo {
                    endHoldAttempt()
                }
                return event

            case .keyDown:
                let code = Int(event.keyCode)
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

                // Real physical ⌘V (ANSI V = keyCode 9)
                if code == 9 && flags == .command {
                    isCommandDown = true
                    if !event.isARepeat {
                        beginHoldAttempt()
                    }
                    return nil
                }

                // Once popup is visible, real ↑ / ↓ move the highlighted row smoothly!
                if (popupVisible || hasUnlocked) && flags.isEmpty && (code == 126 || code == 125) {
                    let delta = (code == 125) ? 1 : 2
                    withAnimation(.easeOut(duration: 0.14)) {
                        activeRow = (activeRow + delta) % 3
                    }
                    Haptics.tap(enabled: true)
                    return nil
                }
                return event

            case .keyUp:
                if Int(event.keyCode) == 9 && isHoldingCombo {
                    endHoldAttempt()
                    return nil
                }
                return event

            default:
                return event
            }
        }
    }

    private func removeKeyboardMonitor() {
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
        isCommandDown = false
    }

    private func beginHoldAttempt() {
        guard !isHoldingCombo else { return }
        isHoldingCombo = true
        currentHoldSucceeded = false
        shortTapHintVisible = false
        shortTapResetTask?.cancel()
        holdProgress = 0

        withAnimation(.linear(duration: Double(Self.holdThresholdMs) / 1000.0)) {
            holdProgress = 1.0
        }

        holdTask?.cancel()
        holdTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Self.holdThresholdMs))
            guard !Task.isCancelled, isHoldingCombo else { return }
            currentHoldSucceeded = true
            Haptics.commit(enabled: true)

            if popupVisible || hasUnlocked {
                retriggerBounce = true
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled else { return }
                retriggerBounce = false
            } else {
                withAnimation(.spring(duration: 0.38, bounce: 0.22)) {
                    popupVisible = true
                    hasUnlocked = true
                    activeRow = 0
                }
                onComplete()
            }
        }
    }

    private func endHoldAttempt() {
        guard isHoldingCombo else { return }
        holdTask?.cancel()
        holdTask = nil
        isHoldingCombo = false

        withAnimation(.easeOut(duration: 0.14)) {
            holdProgress = 0
        }

        if !currentHoldSucceeded && !popupVisible && !hasUnlocked {
            Haptics.tap(enabled: true)
            withAnimation(.easeOut(duration: 0.18)) {
                shortTapHintVisible = true
            }
            shortTapResetTask?.cancel()
            shortTapResetTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(2600))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.22)) {
                    shortTapHintVisible = false
                }
            }
        }
    }

    private func cancelPendingHold() {
        holdTask?.cancel()
        holdTask = nil
        shortTapResetTask?.cancel()
        shortTapResetTask = nil
        isHoldingCombo = false
        holdProgress = 0
    }

    private func miniClipRow(index: Int, highlighted: Bool, icon: AnyView, title: String) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.14)) {
                activeRow = index
            }
            Haptics.tap(enabled: true)
        } label: {
            HStack(spacing: 7) {
                icon
                Text(title)
                    .font(.system(size: 10.5, weight: highlighted ? .semibold : .regular))
                    .foregroundStyle(highlighted ? Color.white : Color.primary.opacity(0.84))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                highlighted ? Color.accentColor : Color.clear,
                in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func tactileKeycap(_ symbol: String, pressed: Bool, subtlePulse: Bool, isDark: Bool) -> some View {
        Text(symbol)
            .font(.system(size: 16, weight: .semibold, design: .rounded))
            .foregroundStyle(pressed ? Color.white : Color.primary.opacity(0.88))
            .frame(width: 44, height: 36)
            .background {
                RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                    .fill(
                        pressed
                            ? Color.accentColor
                            : (isDark ? Color.white.opacity(0.11) : Color.white)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                            .strokeBorder(
                                pressed
                                    ? Color.accentColor
                                    : (subtlePulse
                                        ? Color.accentColor.opacity(0.55)
                                        : Color.primary.opacity(isDark ? 0.18 : 0.14)),
                                lineWidth: subtlePulse ? 1.15 : 0.8
                            )
                    }
                    .shadow(
                        color: pressed ? Color.accentColor.opacity(0.36) : Color.black.opacity(isDark ? 0.30 : 0.08),
                        radius: pressed ? 10 : 3,
                        y: pressed ? 2 : 2
                    )
            }
            .scaleEffect(pressed ? 0.92 : 1.0)
            .animation(.spring(duration: 0.20, bounce: 0.25), value: pressed)
    }
}

/// Step 2/2 Hands-On Practice: Real 1:1 direct-manipulation card drag from the miniature Notch
/// straight into the drop target below, with magnetic snap & commit haptics.
private struct OnboardingNotchDragHero: View {
    let isCompleted: Bool
    let onComplete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct PracticeCard: Identifiable {
        let id: Int
        let label: String
        let gradient: [Color]
        let shadowColor: Color
    }

    private static let cards: [PracticeCard] = [
        PracticeCard(id: 0, label: "IMG", gradient: [.cyan, .blue], shadowColor: .blue),
        PracticeCard(id: 1, label: "#FF6B", gradient: [.orange, .pink], shadowColor: .pink),
        PracticeCard(id: 2, label: "TXT", gradient: [.mint, .teal], shadowColor: .teal)
    ]

    @State private var draggingIndex: Int? = nil
    @State private var dragTranslation: CGSize = .zero
    @State private var isOverDropZone = false
    @State private var droppedCardIndex: Int? = nil
    @State private var missedHintVisible = false
    @State private var guideArrowBob = false

    private func cardBaseX(for index: Int) -> CGFloat {
        CGFloat(index - 1) * 66
    }

    var body: some View {
        let isDark = (colorScheme == .dark)
        let mastered = isCompleted || droppedCardIndex != nil

        ZStack(alignment: .top) {
            // Miniature sleek MacBook display top edge
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [Color(white: 0.12), Color(white: 0.08)]
                            : [Color(red: 0.93, green: 0.95, blue: 0.99), Color(red: 0.96, green: 0.97, blue: 1.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(
                            mastered
                                ? HoldVTheme.emerald.opacity(isDark ? 0.38 : 0.34)
                                : Color.primary.opacity(isDark ? 0.10 : 0.08),
                            lineWidth: 0.9
                        )
                }

            // Miniature Dynamic Island anchored dead top-center with 3 genuinely draggable cards!
            ZStack(alignment: .top) {
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 16,
                    bottomTrailingRadius: 16,
                    topTrailingRadius: 0,
                    style: .continuous
                )
                .fill(Color.black)
                .frame(width: 242, height: 82)
                .shadow(color: Color.black.opacity(0.32), radius: 14, y: 6)

                HStack(spacing: 8) {
                    ForEach(Self.cards) { card in
                        let isBeingDragged = (draggingIndex == card.id)
                        miniIslandCard(gradient: card.gradient, label: card.label)
                            .opacity(isBeingDragged ? 0.18 : 1.0)
                            .overlay {
                                if !mastered && card.id == 1 && draggingIndex == nil {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color.white.opacity(guideArrowBob ? 0.85 : 0.35), lineWidth: 1.2)
                                }
                            }
                            .contentShape(Rectangle().inset(by: -4))
                            .gesture(
                                DragGesture(minimumDistance: 1)
                                    .onChanged { value in
                                        if draggingIndex != card.id {
                                            draggingIndex = card.id
                                            missedHintVisible = false
                                        }
                                        dragTranslation = value.translation
                                        let inside = isPointInDropZone(cardIndex: card.id, translation: value.translation)
                                        if inside != isOverDropZone {
                                            isOverDropZone = inside
                                            if inside {
                                                Haptics.tap(enabled: true)
                                            }
                                        }
                                    }
                                    .onEnded { value in
                                        let inside = isPointInDropZone(cardIndex: card.id, translation: value.translation)
                                        if inside {
                                            Haptics.commit(enabled: true)
                                            withAnimation(.spring(duration: 0.34, bounce: 0.22)) {
                                                droppedCardIndex = card.id
                                                draggingIndex = nil
                                                dragTranslation = .zero
                                                isOverDropZone = false
                                                missedHintVisible = false
                                            }
                                            if !isCompleted {
                                                onComplete()
                                            }
                                        } else {
                                            withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                                                draggingIndex = nil
                                                dragTranslation = .zero
                                                isOverDropZone = false
                                            }
                                            if !mastered && value.translation.height > 10 {
                                                withAnimation(.easeOut(duration: 0.18)) {
                                                    missedHintVisible = true
                                                }
                                            }
                                        }
                                    }
                            )
                    }
                }
                .padding(.top, 24)
            }

            // Gentle downward pull cue between notch and drop zone until mastered
            if !mastered && draggingIndex == nil {
                Image(systemName: "arrow.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor.opacity(0.65))
                    .offset(y: guideArrowBob ? 102 : 95)
                    .allowsHitTesting(false)
            }

            // Interactive drop target zone below the notch
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        style: StrokeStyle(lineWidth: isOverDropZone ? 1.6 : 1.15, dash: isOverDropZone ? [] : [4.5, 3.5])
                    )
                    .foregroundStyle(
                        isOverDropZone
                            ? Color.accentColor
                            : (mastered ? HoldVTheme.emerald.opacity(0.70) : Color.primary.opacity(isDark ? 0.18 : 0.16))
                    )
                    .frame(width: 210, height: 58)
                    .background(
                        (isOverDropZone
                            ? Color.accentColor.opacity(isDark ? 0.16 : 0.10)
                            : (mastered ? HoldVTheme.emerald.opacity(isDark ? 0.12 : 0.08) : Color.clear)),
                        in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                    )
                    .scaleEffect(isOverDropZone ? 1.03 : 1.0)

                if isOverDropZone {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        Text(L10n.pick(zh: "松手立即粘贴", en: "Release to Paste"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                } else if let idx = droppedCardIndex ?? (isCompleted ? 1 : nil) {
                    let card = Self.cards[idx]
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(LinearGradient(colors: card.gradient, startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 28, height: 22)
                            .overlay {
                                Text(card.label)
                                    .font(.system(size: 6.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                            }

                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(HoldVTheme.emerald)
                                Text(L10n.pick(zh: "松手即粘贴！", en: "Dropped & Pasted!"))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.primary.opacity(0.90))
                            }
                            Text(L10n.pick(zh: "还可以继续拖其他卡片试试", en: "Try dragging another card too"))
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.90)))
                } else {
                    Text(
                        missedHintVisible
                            ? L10n.pick(zh: "再往下拖进虚线框里松手", en: "Drag further into this box & release")
                            : L10n.pick(zh: "按住上方任意卡片拖到这里", en: "Drag any card above into here")
                    )
                    .font(.system(size: 10.5, weight: missedHintVisible ? .semibold : .medium))
                    .foregroundStyle(missedHintVisible ? HoldVTheme.amber : Color.secondary.opacity(0.75))
                }
            }
            .offset(y: 134)
            .animation(.spring(duration: 0.24, bounce: 0.20), value: isOverDropZone)
            .animation(.spring(duration: 0.30, bounce: 0.20), value: droppedCardIndex)

            // Top-right practice badge
            HStack {
                Spacer()
                OnboardingPracticeBadge(stepIndex: 2, totalSteps: 2, isCompleted: mastered)
            }
            .padding(10)
            .allowsHitTesting(false)

            // Live 1:1 dragged floating card (zero spring lag while finger moves!)
            if let idx = draggingIndex {
                let card = Self.cards[idx]
                let clampedTilt = min(max(Double(dragTranslation.width) * 0.08, -11), 11)
                miniIslandCard(gradient: card.gradient, label: card.label)
                    .shadow(color: card.shadowColor.opacity(0.42), radius: 14, y: 7)
                    .scaleEffect(isOverDropZone ? 1.04 : 1.09)
                    .rotationEffect(.degrees(clampedTilt))
                    .offset(
                        x: cardBaseX(for: idx) + dragTranslation.width,
                        y: 24 + dragTranslation.height
                    )
                    .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) {
                guideArrowBob = true
            }
        }
    }

    private func isPointInDropZone(cardIndex: Int, translation: CGSize) -> Bool {
        let centerX = cardBaseX(for: cardIndex) + translation.width
        let centerY = 47 + translation.height
        return abs(centerX) <= 118 && centerY >= 112 && centerY <= 212
    }

    private func miniIslandCard(gradient: [Color], label: String) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 58, height: 46)
            Text(label)
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.96))
        }
    }
}

/// Step 4 Overview: Clean 2×3 visual reference explaining the remaining handy capabilities
/// (no practice required — glanceable once so daily browsing stays 100% calm and uncluttered).
private struct OnboardingShortcutsCheatsheetHero: View {
    @Environment(\.colorScheme) private var colorScheme

    private struct ShortcutTip: Identifiable {
        let id: String
        let keys: String
        let title: String
        let tint: Color
    }

    private var tips: [ShortcutTip] {
        [
            ShortcutTip(
                id: "notch",
                keys: L10n.pick(zh: "顶部灵动岛", en: "Notch Island"),
                title: L10n.pick(zh: "滑到屏幕顶部随手存取", en: "Hover top edge to stash"),
                tint: HoldVTheme.cobalt
            ),
            ShortcutTip(
                id: "repeat",
                keys: "⌘V ×2",
                title: L10n.pick(zh: "连续粘贴 · 一次粘贴多份", en: "Repeat Paste · Multi-Copy"),
                tint: Color(red: 0.96, green: 0.56, blue: 0.16)
            ),
            ShortcutTip(
                id: "slots",
                keys: "⌘1–9 · ⇧↩",
                title: L10n.pick(zh: "数字瞬贴 / 粘贴纯文本", en: "Quick Slot / Plain Text"),
                tint: HoldVTheme.emerald
            ),
            ShortcutTip(
                id: "manage",
                keys: "⌘P · ⌘D · ⌘Z",
                title: L10n.pick(zh: "置顶 / 删除当前项 / 撤销", en: "Pin / Delete Hovered / Undo"),
                tint: HoldVTheme.amber
            ),
            ShortcutTip(
                id: "multi",
                keys: "⌘ + Click",
                title: L10n.pick(zh: "多选合并文本 / 打包 ZIP", en: "Multi-Select Merge / ZIP"),
                tint: Color(red: 0.14, green: 0.66, blue: 1.0)
            ),
            ShortcutTip(
                id: "stealth",
                keys: L10n.pick(zh: "投屏隐身", en: "Stealth Mode"),
                title: L10n.pick(zh: "录屏与会议共享自动隐藏", en: "Hidden from screen sharing"),
                tint: Color(red: 0.93, green: 0.30, blue: 0.58)
            )
        ]
    }

    var body: some View {
        let isDark = (colorScheme == .dark)
        let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(isDark ? Color.white.opacity(0.045) : Color.white.opacity(0.55))
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.primary.opacity(isDark ? 0.09 : 0.06), lineWidth: 0.8)
                }

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(tips) { tip in
                    VStack(alignment: .leading, spacing: 4.5) {
                        Text(tip.keys)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(tip.tint)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(tip.tint.opacity(isDark ? 0.18 : 0.11), in: Capsule())

                        Text(tip.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.88))
                            .lineLimit(1)
                            .minimumScaleFactor(0.86)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
                    .background(
                        isDark ? Color.white.opacity(0.055) : Color.white.opacity(0.84),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(isDark ? 0.08 : 0.05), lineWidth: 0.6)
                    }
                }
            }
            .padding(14)
        }
    }
}

// MARK: - Refined Monochrome / Emerald Button & Custom Checkbox (Zero Muddy System Blue)

private struct OnboardingMonochromeButtonStyle: ButtonStyle {
    enum Variant {
        case monochrome
        case emerald
    }

    var variant: Variant = .monochrome
    var fullWidth: Bool = false
    var verticalPadding: CGFloat = 8
    var cornerRadius: CGFloat = 9

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let isDark = (colorScheme == .dark)

        let foreground: Color = {
            switch variant {
            case .monochrome:
                return isDark ? Color(red: 0.08, green: 0.09, blue: 0.11) : Color.white
            case .emerald:
                return Color.white
            }
        }()

        let fill: LinearGradient = {
            switch variant {
            case .monochrome:
                return isDark
                    ? LinearGradient(
                        colors: [Color.white.opacity(0.96), Color.white.opacity(0.88)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    : LinearGradient(
                        colors: [Color(red: 0.15, green: 0.16, blue: 0.19), Color(red: 0.08, green: 0.09, blue: 0.11)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
            case .emerald:
                return LinearGradient(
                    colors: [Color(red: 0.13, green: 0.76, blue: 0.49), HoldVTheme.emerald],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }()

        let shadowColor: Color = {
            switch variant {
            case .monochrome:
                return Color.black.opacity(isDark ? 0.24 : 0.16)
            case .emerald:
                return HoldVTheme.emerald.opacity(0.32)
            }
        }()

        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 16)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill)
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(
                                Color.white.opacity(variant == .monochrome && isDark ? 0.45 : 0.18),
                                lineWidth: 0.7
                            )
                    }
                    .shadow(
                        color: shadowColor,
                        radius: configuration.isPressed ? 3 : 8,
                        y: configuration.isPressed ? 1 : 3
                    )
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.90 : 1.0) : 0.45)
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.975 : 1.0)
            .animation(HoldVMotion.press, value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

private struct OnboardingCheckboxToggle: View {
    let title: String
    @Binding var isOn: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isDark = (colorScheme == .dark)
        Button {
            withAnimation(HoldVMotion.snappy(reduceMotion: reduceMotion)) {
                isOn.toggle()
            }
            Haptics.tap(enabled: true)
        } label: {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(
                            isOn
                                ? (isDark ? Color.white.opacity(0.92) : Color(red: 0.12, green: 0.13, blue: 0.16))
                                : HoldVTheme.controlWellFill(for: colorScheme)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(
                                    isOn
                                        ? Color.clear
                                        : Color.primary.opacity(isDark ? 0.22 : 0.18),
                                    lineWidth: 0.9
                                )
                        }
                        .frame(width: 15.5, height: 15.5)

                    if isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(isDark ? Color(red: 0.08, green: 0.09, blue: 0.11) : Color.white)
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
                    }
                }

                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

// MARK: - Kid-Proof Floating Helper Pill Docked Beside / Beneath System Settings

private struct AccessibilityDragPillView: View {
    @Bindable var model: AccessibilityGuideModel
    let onDragEnded: () -> Void
    let onToggleRescueTip: () -> Void
    let onReopenSettings: () -> Void
    let onBackToGuide: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false
    @State private var miniSwitchOn = false
    @State private var isHoveringCard = false

    private var arrowSymbol: String {
        switch model.pillDockSide {
        case .below: return "arrow.up"
        case .above: return "arrow.down"
        case .right: return "arrow.left"
        case .floating: return "arrow.up.left"
        }
    }

    private var dragDirectionPhrase: String {
        switch model.pillDockSide {
        case .below:
            return L10n.pick(zh: "把左图拖上去", en: "drag icon up")
        case .above:
            return L10n.pick(zh: "把左图拖下去", en: "drag icon down")
        case .right:
            return L10n.pick(zh: "把左图拖向左侧", en: "drag icon left")
        case .floating:
            return L10n.pick(zh: "把左图拖进列表", en: "drag icon in")
        }
    }

    var body: some View {
        let _ = model.languageRevision
        let pillHeight: CGFloat = model.isRescueTipExpanded ? 152 : 106

        ZStack(alignment: .topTrailing) {
            if model.isGranted {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(.green)
                        .symbolEffect(.bounce, value: model.isGranted)
                    Text(L10n.pick(zh: "太棒了！正在进入 HoldV…", en: "All Set! Starting HoldV…"))
                        .font(.system(size: 14, weight: .semibold))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 14) {
                        // Unmistakably draggable glowing HoldV app icon with subtle "Drag" micro-tag
                        VStack(spacing: 3) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(
                                        style: StrokeStyle(lineWidth: 1.2, dash: [3.5, 3])
                                    )
                                    .foregroundStyle(
                                        Color.accentColor.opacity(model.isDragging ? 0.85 : (pulse ? 0.52 : 0.25))
                                    )
                                    .frame(width: 56, height: 56)

                                DraggableAppIconBridge(
                                    onDragStateChanged: { dragging in
                                        model.isDragging = dragging
                                    },
                                    onDragEnded: onDragEnded
                                )
                                .frame(width: 48, height: 48)
                                .offset(y: (!model.isDragging && pulse && model.pillDockSide == .below) ? -1.5 : 0)
                            }

                            Text(L10n.pick(zh: "可拖动", en: "Drag me"))
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Color.accentColor.opacity(0.88))
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            // Line 1: Clear directional cue + primary switch instruction + animated mini green switch!
                            HStack(spacing: 5) {
                                Image(systemName: arrowSymbol)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(Color.accentColor)
                                    .offset(
                                        x: (model.pillDockSide == .right && pulse && !model.isDragging) ? -2.5 : 0,
                                        y: (model.pillDockSide == .below && pulse && !model.isDragging) ? -2.5 :
                                            ((model.pillDockSide == .above && pulse && !model.isDragging) ? 2.5 : 0)
                                    )

                                Text(
                                    model.isDragging
                                        ? L10n.pick(zh: "松手即可添加 HoldV", en: "Drop inside the list")
                                        : L10n.pick(zh: "打开 HoldV 开关", en: "Turn on HoldV")
                                )
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.primary.opacity(0.95))
                                .lineLimit(1)

                                if !model.isDragging {
                                    // Tiny live animated green macOS switch right beside the text
                                    ZStack(alignment: miniSwitchOn ? .trailing : .leading) {
                                        Capsule()
                                            .fill(miniSwitchOn ? Color.green : Color.primary.opacity(colorScheme == .dark ? 0.22 : 0.16))
                                            .frame(width: 24, height: 14)
                                        Circle()
                                            .fill(Color.white)
                                            .frame(width: 11, height: 11)
                                            .padding(1.5)
                                    }
                                    .animation(.spring(duration: 0.32, bounce: 0.18), value: miniSwitchOn)
                                }
                            }

                            // Line 2: Calm Touch ID reassurance + fallback drag hint
                            Text(
                                model.isDragging
                                    ? L10n.pick(zh: "按提示用指纹或密码确认", en: "Confirm with Touch ID or password")
                                    : L10n.pick(
                                        zh: "需指纹/密码 · 没看到就\(dragDirectionPhrase)",
                                        en: "Touch ID / password · Missing? \(dragDirectionPhrase)"
                                    )
                            )
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.84)

                            // Progressive 12s rescue pill (hidden for brand new users who finish quickly!)
                            if model.showSlowGrantRescueLink && !model.isDragging {
                                Button(action: onToggleRescueTip) {
                                    HStack(spacing: 3.5) {
                                        Text(L10n.pick(
                                            zh: "开关已开但没反应？",
                                            en: "Already ON but not working?"
                                        ))
                                        .font(.system(size: 10.5, weight: .medium))
                                        Image(systemName: model.isRescueTipExpanded ? "chevron.up" : "chevron.down")
                                            .font(.system(size: 8.5, weight: .bold))
                                    }
                                    .foregroundStyle(Color.accentColor)
                                }
                                .buttonStyle(.plain)
                                .transition(.opacity)
                            }
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 16)
                    .padding(.trailing, 30)
                    .frame(height: 106)

                    if model.isRescueTipExpanded {
                        VStack(alignment: .leading, spacing: 0) {
                            Rectangle()
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07))
                                .frame(height: 0.6)
                                .padding(.horizontal, 16)

                            Text(L10n.pick(
                                zh: "在列表中选中 HoldV → 点左下角「−」移除 → 再把上面图标拖进列表即可恢复。",
                                en: "Select HoldV in the list → click \"−\" to remove it → drag the icon above back into the list."
                            ))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineSpacing(2)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                        }
                        .frame(height: 46, alignment: .center)
                        .transition(.opacity)
                    }
                }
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
                    .help(L10n.pick(zh: "置顶系统设置", en: "Bring Settings to front"))

                    Button(action: onBackToGuide) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary.opacity(0.85))
                            .frame(width: 20, height: 20)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.pick(zh: "返回引导", en: "Back to guide"))
                }
                .opacity(isHoveringCard ? 1 : 0.45)
                .animation(.easeOut(duration: 0.14), value: isHoveringCard)
                .padding(8)
            }
        }
        .frame(width: 356, height: pillHeight)
        .background {
            RadialGradient(
                colors: colorScheme == .dark
                    ? [Color.white.opacity(0.04), Color.clear]
                    : [Color.white.opacity(0.24), Color.clear],
                center: .center,
                startRadius: 10,
                endRadius: 175
            )
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onHover { hovering in
            isHoveringCard = hovering
        }
        .animation(.easeOut(duration: 0.20), value: model.isGranted)
        .animation(.spring(duration: 0.30, bounce: 0.08), value: model.isRescueTipExpanded)
        .onAppear {
            guard !reduceMotion else {
                miniSwitchOn = true
                return
            }
            withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .task {
            guard !reduceMotion else {
                miniSwitchOn = true
                return
            }
            while !Task.isCancelled {
                miniSwitchOn = false
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                miniSwitchOn = true
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
    }
}
