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
}

/// Minimalist, visual-first Onboarding & Accessibility Authorization controller.
///
/// - Stage 1 (`.accessibilityRequired`): Dead-simple 1-button Accessibility setup that auto-registers HoldV
///   into macOS System Settings (`AXIsProcessTrustedWithOptions`), pairs with a live-tracking non-overlapping
///   floating drag helper pill with directional pointers and Touch ID reassurance, and reveals stale-TCC rescue
///   only progressively after 12s so first-time users see zero technical clutter.
/// - Stage 2 (`.quickGuide`): Ultra-smooth 3-card interactive visual walkthrough (zero walls of text).
final class AccessibilityGuideController: NSObject, NSWindowDelegate {
    private static let mainWindowSize = NSSize(width: 444, height: 456)
    private static let dragPillCompactSize = NSSize(width: 356, height: 106)
    private static let dragPillExpandedSize = NSSize(width: 356, height: 152)
    private static let pillHalo: CGFloat = 16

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
        startWatchingPermission()
    }

    /// Opens the 3-card minimalist quick-start guide (on first launch after authorization, or revisit).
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
        showMainWindow()
    }

    func refreshLanguage() {
        model.languageRevision &+= 1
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

        mainWindow?.orderOut(nil)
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
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: failsafe)
        } else {
            pill.orderOut(nil)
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

            RadialGradient(
                colors: colorScheme == .dark
                    ? [Color.accentColor.opacity(0.09), Color.clear]
                    : [Color.accentColor.opacity(0.06), Color.clear],
                center: .top,
                startRadius: 8,
                endRadius: 260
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
        .frame(width: 444, height: 456)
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
                en: "One Quick Step to Start",
                ja: "あと一歩で準備完了",
                ko: "딱 한 번만 허용하면 시작",
                es: "Un solo paso para empezar"
            ))
            .font(.system(size: 20, weight: .bold))
            .multilineTextAlignment(.center)

            Spacer().frame(height: 6)

            Text(L10n.pick(
                zh: "让 HoldV 响应长按 ⌘V 并自动粘贴 · 100% 本地不联网",
                en: "Lets HoldV detect Hold ⌘V & auto-paste · 100% offline",
                ja: "⌘V 長押しと自動ペーストに必要 · 完全オフライン",
                ko: "⌘V 길게 누르기와 자동 붙여넣기에 필요 · 100% 오프라인",
                es: "Permite detectar ⌘V prolongado y pegar · 100% sin conexión"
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
                                .tint(.white)
                        }
                        Text(
                            model.didOpenSystemSettings
                                ? L10n.pick(zh: "再次打开系统设置", en: "Reopen System Settings", ja: "システム設定をもう一度開く", ko: "시스템 설정 다시 열기", es: "Reabrir Ajustes")
                                : L10n.pick(zh: "打开系统设置", en: "Open System Settings", ja: "システム設定を開く", ko: "시스템 설정 열기", es: "Abrir Ajustes del Sistema")
                        )
                        .font(.system(size: 13.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)

                HStack(spacing: 14) {
                    Button(L10n.pick(zh: "退出", en: "Quit", ja: "終了", ko: "종료", es: "Salir")) {
                        onQuit()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary.opacity(0.75))

                    if model.didOpenSystemSettings {
                        Text("·")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary.opacity(0.4))

                        Button(L10n.pick(zh: "访达定位应用", en: "Show App in Finder", ja: "Finder で表示", ko: "Finder에서 앱 보기", es: "Mostrar en Finder")) {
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

    // MARK: - Stage 2: 3 Ultra-Smooth Visual Cards (Zero Bloat, 5-Second Mastery!)

    private var quickGuideStage: some View {
        let totalPages = 3
        let page = min(max(model.guidePage, 0), totalPages - 1)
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
            Spacer().frame(height: 28)

            // Minimal Apple-style animated progress dots (clickable to jump smoothly)
            HStack(spacing: 6) {
                ForEach(0..<totalPages, id: \.self) { idx in
                    let active = (idx == page)
                    Button {
                        guard idx != page else { return }
                        model.goingForward = idx > page
                        withAnimation(springAnim) {
                            model.guidePage = idx
                        }
                    } label: {
                        Capsule()
                            .fill(
                                active
                                    ? Color.accentColor
                                    : Color.primary.opacity(colorScheme == .dark ? 0.22 : 0.14)
                            )
                            .frame(width: active ? 22 : 6.5, height: 6.5)
                            .contentShape(Rectangle().inset(by: -6))
                    }
                    .buttonStyle(.plain)
                }
            }
            .animation(springAnim, value: page)

            // Animated visual hero + 1-line title + 1-line subtitle
            ZStack {
                Group {
                    switch page {
                    case 0:
                        onboardingCard(
                            hero: OnboardingHoldVHero(),
                            title: L10n.pick(
                                zh: "长按 ⌘V，历史就出来",
                                en: "Hold ⌘V for History",
                                ja: "⌘V 長押しで履歴を表示",
                                ko: "⌘V 길게 눌러 기록 열기",
                                es: "Mantén ⌘V para el historial"
                            ),
                            subtitle: L10n.pick(
                                zh: "短按照常粘贴 · 长按 0.2 秒在光标旁浮出历史",
                                en: "Tap to paste as usual · Hold 0.2s right at your cursor",
                                ja: "短押しは通常貼付 · 0.2秒長押しでカーソル横に表示",
                                ko: "짧게 누르면 일반 붙여넣기 · 0.2초 길게 누르면 바로 열림",
                                es: "Toque para pegar normal · Mantén 0.2s junto al cursor"
                            )
                        )
                        .id("page-0")
                        .transition(cardTransition)

                    case 1:
                        onboardingCard(
                            hero: OnboardingNotchDragHero(),
                            title: L10n.pick(
                                zh: "点选、拖出，或划向刘海",
                                en: "Click, Drag, or Hover Notch",
                                ja: "クリック・ドラッグ・ノッチから",
                                ko: "클릭, 드래그, 또는 노치로",
                                es: "Clic, arrastra o pasa por el notch"
                            ),
                            subtitle: L10n.pick(
                                zh: "点击或拖到任意窗口即粘贴，划到顶部刘海随时存取",
                                en: "Click or drag into any app, or hover the top notch anytime",
                                ja: "クリックやドラッグで即貼付、上部ノッチからも自在に操作",
                                ko: "클릭·드래그로 바로 붙여넣고, 상단 노치에서도 꺼내 쓰세요",
                                es: "Haz clic o arrastra a cualquier app, o abre desde el notch"
                            )
                        )
                        .id("page-1")
                        .transition(cardTransition)

                    default:
                        onboardingCard(
                            hero: OnboardingMagicPreviewHero(),
                            title: L10n.pick(
                                zh: "悬停预览，顺手处理",
                                en: "Hover for Instant Magic",
                                ja: "ホバーしてそのまま加工",
                                ko: "미리보기에서 바로 편집",
                                es: "Vista previa con magia al instante"
                            ),
                            subtitle: L10n.pick(
                                zh: "一键抠图、隐私打码、离线翻译，全程本地零联网",
                                en: "Cutout stickers, privacy blur & offline translate — 100% local",
                                ja: "切り抜き・プライバシー保護・オフライン翻訳も完全ローカル",
                                ko: "누끼 스티커·자동 모자이크·오프라인 번역 모두 100% 로컬",
                                es: "Recorte, censura inteligente y traducción — 100% sin conexión"
                            )
                        )
                        .id("page-2")
                        .transition(cardTransition)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            // Hidden keyboard navigation (← / → switch pages, Esc closes)
            HStack(spacing: 0) {
                Button("") {
                    guard page > 0 else { return }
                    model.goingForward = false
                    withAnimation(springAnim) { model.guidePage = page - 1 }
                }
                .keyboardShortcut(.leftArrow, modifiers: [])

                Button("") {
                    guard page < totalPages - 1 else { return }
                    model.goingForward = true
                    withAnimation(springAnim) { model.guidePage = page + 1 }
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

            // Clean uncluttered footer
            HStack(spacing: 10) {
                if page == 0 {
                    Button(L10n.pick(zh: "跳过", en: "Skip", ja: "スキップ", ko: "건너뛰기", es: "Omitir")) {
                        onFinishQuickGuide()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                } else if page == totalPages - 1 {
                    Toggle(isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { onToggleLaunchAtLogin($0) }
                    )) {
                        Text(L10n.pick(zh: "开机自启", en: "Launch at login", ja: "ログイン時に起動", ko: "로그인 시 실행", es: "Abrir al iniciar"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .toggleStyle(.checkbox)
                } else {
                    Button(L10n.pick(zh: "上一步", en: "Back", ja: "戻る", ko: "이전", es: "Atrás")) {
                        model.goingForward = false
                        withAnimation(springAnim) { model.guidePage = max(0, page - 1) }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if page == totalPages - 1 {
                    Button(L10n.pick(zh: "上一步", en: "Back", ja: "戻る", ko: "이전", es: "Atrás")) {
                        model.goingForward = false
                        withAnimation(springAnim) { model.guidePage = page - 1 }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)

                    Button(action: onFinishQuickGuide) {
                        Text(
                            model.isRevisitMode
                                ? L10n.pick(zh: "知道了", en: "Got It", ja: "完了", ko: "확인", es: "Listo")
                                : L10n.pick(zh: "开始使用", en: "Get Started", ja: "使い始める", ko: "시작하기", es: "Empezar")
                        )
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button {
                        model.goingForward = true
                        withAnimation(springAnim) { model.guidePage = min(totalPages - 1, page + 1) }
                    } label: {
                        HStack(spacing: 4) {
                            Text(L10n.pick(zh: "继续", en: "Continue", ja: "次へ", ko: "계속", es: "Continuar"))
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 24)
        }
    }

    private func onboardingCard<Hero: View>(hero: Hero, title: String, subtitle: String) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 12)

            hero
                .frame(width: 344, height: 214)

            Spacer().frame(height: 18)

            Text(title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Spacer().frame(height: 7)

            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .padding(.horizontal, 30)

            Spacer(minLength: 14)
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
                        ? L10n.pick(zh: "已开启，马上进入引导…", en: "Enabled! Almost ready…", ja: "オンになりました…", ko: "활성화됨! 바로 시작합니다…", es: "¡Activado! Un momento…")
                        : L10n.pick(zh: "打开 HoldV 开关，按提示用指纹或密码确认即可", en: "Flip HoldV on, then confirm with Touch ID or password", ja: "HoldV をオンにし、Touch ID またはパスワードで承認", ko: "HoldV 스위치를 켜고 지문이나 암호로 확인하세요", es: "Activa HoldV y confirma con Touch ID o contraseña")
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

/// Page 1 Hero: Animated & interactive tactile `[ ⌘ ] [ V ]` hold-to-summon floating clipboard card.
/// Users can simply watch OR press & hold `[ ⌘ ][ V ]` right inside the card to feel the muscle memory!
private struct OnboardingHoldVHero: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var demoKeysPressed = false
    @State private var demoCardVisible = false
    @State private var activeRow = 0
    @State private var userHoldingKeys = false
    @State private var userTriggeredSuccess = false
    @State private var holdTask: Task<Void, Never>?

    private var shownPressed: Bool {
        userHoldingKeys || (!userTriggeredSuccess && demoKeysPressed)
    }

    private var shownCardVisible: Bool {
        userTriggeredSuccess || demoCardVisible
    }

    var body: some View {
        let isDark = (colorScheme == .dark)

        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(isDark ? Color.white.opacity(0.045) : Color.white.opacity(0.55))
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(
                            userTriggeredSuccess ? Color.green.opacity(0.35) : Color.primary.opacity(isDark ? 0.09 : 0.06),
                            lineWidth: 0.85
                        )
                }

            VStack(spacing: 14) {
                // Miniature frosted-glass HoldV popup springing right above ⌘V!
                VStack(spacing: 5) {
                    miniClipRow(
                        highlighted: activeRow == 0,
                        icon: AnyView(
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .fill(LinearGradient(colors: [.blue, .purple.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 22, height: 16)
                        ),
                        title: L10n.pick(zh: "屏幕截图 1440×900", en: "Screenshot 1440×900", ja: "スクリーンショット", ko: "스크린샷 1440×900", es: "Captura 1440×900")
                    )
                    miniClipRow(
                        highlighted: activeRow == 1,
                        icon: AnyView(
                            Circle()
                                .fill(Color(red: 1.0, green: 0.42, blue: 0.30))
                                .frame(width: 14, height: 14)
                                .frame(width: 22, height: 16)
                        ),
                        title: "#FF6B4A"
                    )
                    miniClipRow(
                        highlighted: activeRow == 2,
                        icon: AnyView(
                            Image(systemName: "doc.text.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 16)
                        ),
                        title: "https://holdv.app"
                    )
                }
                .padding(8)
                .frame(width: 214)
                .background {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(isDark ? Color(white: 0.16).opacity(0.95) : Color.white.opacity(0.96))
                        .shadow(color: Color.black.opacity(isDark ? 0.35 : 0.11), radius: 14, y: 6)
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.primary.opacity(isDark ? 0.14 : 0.08), lineWidth: 0.7)
                        }
                }
                .opacity(shownCardVisible ? 1 : 0)
                .scaleEffect(shownCardVisible ? 1.0 : 0.86, anchor: .bottom)
                .offset(y: shownCardVisible ? 0 : 14)
                .animation(.spring(duration: 0.42, bounce: 0.22), value: shownCardVisible)
                .animation(.easeOut(duration: 0.18), value: activeRow)

                // Interactive tactile macOS [ ⌘ ] + [ V ] keycaps (press & hold to try!)
                VStack(spacing: 4) {
                    HStack(spacing: 8) {
                        tactileKeycap("⌘", pressed: shownPressed, isDark: isDark)
                        tactileKeycap("V", pressed: shownPressed, isDark: isDark)
                    }
                    .contentShape(Rectangle().inset(by: -6))
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in
                                guard !userHoldingKeys else { return }
                                userHoldingKeys = true
                                holdTask?.cancel()
                                holdTask = Task { @MainActor in
                                    try? await Task.sleep(for: .milliseconds(200))
                                    guard !Task.isCancelled, userHoldingKeys else { return }
                                    Haptics.commit(enabled: true)
                                    withAnimation(.spring(duration: 0.36, bounce: 0.20)) {
                                        userTriggeredSuccess = true
                                        activeRow = 0
                                    }
                                }
                            }
                            .onEnded { _ in
                                holdTask?.cancel()
                                holdTask = nil
                                userHoldingKeys = false
                            }
                    )

                    Text(
                        userTriggeredSuccess
                            ? L10n.pick(zh: "✓ 就是这样！", en: "✓ Just like that!", ja: "✓ その調子です！", ko: "✓ 바로 그거예요!", es: "✓ ¡Así de fácil!")
                            : L10n.pick(zh: "也可以按住试试", en: "Press & hold to try", ja: "長押しして試せます", ko: "길게 눌러 체험해 보세요", es: "Mantén pulsado para probar")
                    )
                    .font(.system(size: 10, weight: userTriggeredSuccess ? .semibold : .regular))
                    .foregroundStyle(userTriggeredSuccess ? Color.green : Color.secondary.opacity(0.62))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, 10)
        }
        .task {
            if reduceMotion {
                demoKeysPressed = true
                demoCardVisible = true
                activeRow = 0
                return
            }
            while !Task.isCancelled {
                if userHoldingKeys || userTriggeredSuccess {
                    try? await Task.sleep(for: .milliseconds(450))
                    continue
                }
                demoKeysPressed = false
                demoCardVisible = false
                activeRow = 0
                try? await Task.sleep(for: .milliseconds(550))
                guard !Task.isCancelled else { return }
                if userHoldingKeys || userTriggeredSuccess { continue }

                demoKeysPressed = true
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled else { return }
                if userHoldingKeys || userTriggeredSuccess { continue }

                demoCardVisible = true
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                if userHoldingKeys || userTriggeredSuccess { continue }

                activeRow = 1
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled else { return }

                demoKeysPressed = false
                try? await Task.sleep(for: .milliseconds(550))
            }
        }
        .onDisappear {
            holdTask?.cancel()
        }
    }

    private func miniClipRow(highlighted: Bool, icon: AnyView, title: String) -> some View {
        HStack(spacing: 7) {
            icon
            Text(title)
                .font(.system(size: 10.5, weight: highlighted ? .semibold : .regular))
                .foregroundStyle(highlighted ? Color.white : Color.primary.opacity(0.84))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4.5)
        .background(
            highlighted ? Color.accentColor : Color.clear,
            in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
        )
    }

    private func tactileKeycap(_ symbol: String, pressed: Bool, isDark: Bool) -> some View {
        Text(symbol)
            .font(.system(size: 16, weight: .semibold, design: .rounded))
            .foregroundStyle(pressed ? Color.white : Color.primary.opacity(0.88))
            .frame(width: 42, height: 36)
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
                                pressed ? Color.accentColor : Color.primary.opacity(isDark ? 0.18 : 0.14),
                                lineWidth: 0.8
                            )
                    }
                    .shadow(
                        color: pressed ? Color.accentColor.opacity(0.35) : Color.black.opacity(isDark ? 0.30 : 0.08),
                        radius: pressed ? 10 : 3,
                        y: pressed ? 2 : 2
                    )
            }
            .scaleEffect(pressed ? 0.93 : 1.0)
            .animation(.spring(duration: 0.24, bounce: 0.25), value: pressed)
    }
}

/// Page 2 Hero: Miniature MacBook Notch Dynamic Island blooming symmetrically + silky drag-out card!
private struct OnboardingNotchDragHero: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var islandOpen = false
    @State private var cardFlying = false
    @State private var dropSettled = false

    var body: some View {
        let isDark = (colorScheme == .dark)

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
                        .strokeBorder(Color.primary.opacity(isDark ? 0.10 : 0.08), lineWidth: 0.8)
                }

            // Miniature Dynamic Island anchored dead top-center!
            ZStack(alignment: .top) {
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: islandOpen ? 16 : 8,
                    bottomTrailingRadius: islandOpen ? 16 : 8,
                    topTrailingRadius: 0,
                    style: .continuous
                )
                .fill(Color.black)
                .frame(width: islandOpen ? 236 : 84, height: islandOpen ? 82 : 17)
                .shadow(color: Color.black.opacity(islandOpen ? 0.34 : 0), radius: 14, y: 6)

                if islandOpen {
                    HStack(spacing: 8) {
                        miniIslandCard(gradient: [.cyan, .blue], label: "IMG")
                        miniIslandCard(gradient: [.orange, .pink], label: "#FF6B")
                            .opacity(cardFlying || dropSettled ? 0.22 : 1.0)
                        miniIslandCard(gradient: [.mint, .teal], label: "TXT")
                    }
                    .padding(.top, 24)
                    .transition(.opacity.combined(with: .scale(scale: 0.86, anchor: .top)))
                }
            }
            .animation(.spring(duration: 0.44, bounce: 0.18), value: islandOpen)

            // Drop zone below the notch
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.15, dash: [4, 3]))
                    .foregroundStyle(dropSettled ? Color.green.opacity(0.68) : (cardFlying ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.14)))
                    .frame(width: 158, height: 50)
                    .background(
                        (dropSettled ? Color.green.opacity(0.09) : (cardFlying ? Color.accentColor.opacity(0.05) : Color.clear)),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )

                if dropSettled {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.green)
                        Text(L10n.pick(zh: "松手即粘贴", en: "Dropped & Pasted", ja: "ドロップで貼付", ko: "놓아서 붙여넣기", es: "Pegado al soltar"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary.opacity(0.88))
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.86)))
                }
            }
            .offset(y: 136)
            .animation(.spring(duration: 0.34, bounce: 0.16), value: dropSettled)
            .animation(.easeOut(duration: 0.2), value: cardFlying)

            // Visible gliding card smoothly dragged from the notch straight into the drop zone!
            miniIslandCard(gradient: [.orange, .pink], label: "#FF6B")
                .shadow(color: Color.pink.opacity(0.35), radius: 12, y: 6)
                .rotationEffect(.degrees(cardFlying && !dropSettled ? -4 : 0))
                .scaleEffect(cardFlying && !dropSettled ? 1.06 : 0.90)
                .opacity(cardFlying && !dropSettled ? 1.0 : 0.0)
                .offset(y: cardFlying ? 138 : 24)
                .animation(.spring(duration: 0.56, bounce: 0.14), value: cardFlying)
                .animation(.easeOut(duration: 0.18), value: dropSettled)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .task {
            if reduceMotion {
                islandOpen = true
                cardFlying = false
                dropSettled = true
                return
            }
            while !Task.isCancelled {
                islandOpen = false
                cardFlying = false
                dropSettled = false
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }

                islandOpen = true
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled else { return }

                cardFlying = true
                try? await Task.sleep(for: .milliseconds(560))
                guard !Task.isCancelled else { return }

                dropSettled = true
                try? await Task.sleep(for: .milliseconds(1150))
            }
        }
    }

    private func miniIslandCard(gradient: [Color], label: String) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 58, height: 46)
            Text(label)
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.95))
        }
    }
}

/// Page 3 Hero: Miniature Quick Peek card cycling gently across Cutout, Smart Redact & Offline Translate!
private struct OnboardingMagicPreviewHero: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeChip = 0

    var body: some View {
        let isDark = (colorScheme == .dark)

        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(isDark ? Color.white.opacity(0.045) : Color.white.opacity(0.55))
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.primary.opacity(isDark ? 0.09 : 0.06), lineWidth: 0.8)
                }

            VStack(spacing: 14) {
                // Miniature frosted Quick Peek card
                ZStack {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(isDark ? Color(white: 0.15) : Color.white)
                        .shadow(color: Color.black.opacity(isDark ? 0.32 : 0.09), radius: 12, y: 5)
                        .overlay {
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .strokeBorder(activeTint.opacity(0.32), lineWidth: 1.0)
                        }

                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(activeTint.opacity(isDark ? 0.22 : 0.12))
                                .frame(width: 48, height: 48)
                            Image(systemName: activeSymbol)
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(activeTint)
                                .contentTransition(.symbolEffect(.replace))
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(activeTitle)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary)
                            Text(activeCaption)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                }
                .frame(width: 266, height: 78)
                .animation(.spring(duration: 0.38, bounce: 0.14), value: activeChip)

                // 3 clickable/interactive magic pills so users can even tap to preview!
                HStack(spacing: 8) {
                    magicPill(index: 0, symbol: "sparkles", label: L10n.pick(zh: "抠图贴纸", en: "Cutout", ja: "切抜", ko: "누끼", es: "Recorte"), tint: .purple)
                    magicPill(index: 1, symbol: "eye.slash.fill", label: L10n.pick(zh: "隐私打码", en: "Redact", ja: "ぼかし", ko: "가림", es: "Ocultar"), tint: .blue)
                    magicPill(index: 2, symbol: "translate", label: L10n.pick(zh: "离线翻译", en: "Translate", ja: "翻訳", ko: "번역", es: "Traducir"), tint: .teal)
                }
            }
        }
        .task(id: activeChip) {
            guard !reduceMotion else { return }
            try? await Task.sleep(for: .milliseconds(2100))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.36, bounce: 0.12)) {
                activeChip = (activeChip + 1) % 3
            }
        }
    }

    private var activeTint: Color {
        switch activeChip {
        case 0: return .purple
        case 1: return .blue
        default: return .teal
        }
    }

    private var activeSymbol: String {
        switch activeChip {
        case 0: return "sparkles"
        case 1: return "eye.slash.fill"
        default: return "translate"
        }
    }

    private var activeTitle: String {
        switch activeChip {
        case 0: return L10n.pick(zh: "一键抠图 · 加白边贴纸", en: "Subject Cutout & Stickers", ja: "ワンクリック切り抜き", ko: "원클릭 누끼 & 스티커", es: "Recorte y stickers")
        case 1: return L10n.pick(zh: "自动识别打码隐私信息", en: "Auto-Blur Sensitive Info", ja: "プライバシーを自動保護", ko: "민감 정보 자동 모자이크", es: "Censura automática")
        default: return L10n.pick(zh: "断网也能直接离线翻译", en: "On-Device Offline Translate", ja: "オフライン翻訳して貼付", ko: "오프라인 즉시 번역", es: "Traducción sin conexión")
        }
    }

    private var activeCaption: String {
        switch activeChip {
        case 0: return L10n.pick(zh: "透明 PNG 直接贴进聊天或设计稿", en: "Paste transparent PNG anywhere", ja: "透過 PNG をそのままペースト", ko: "투명 PNG 바로 붙여넣기", es: "Pega PNG transparente donde quieras")
        case 1: return L10n.pick(zh: "人脸、手机号、验证码、API Key", en: "Faces, phones, OTPs & API keys", ja: "顔・電話番号・認証コード・APIキー", ko: "얼굴, 전화번호, 인증번호, API 키", es: "Rostros, teléfonos, códigos y claves")
        default: return L10n.pick(zh: "还有汇率、单位、算式实时转换", en: "Plus live math, units & timezones", ja: "数式・単位・時差も自動で変換", ko: "수식·단위·시차도 실시간 변환", es: "También cálculos, unidades y horarios")
        }
    }

    private func magicPill(index: Int, symbol: String, label: String, tint: Color) -> some View {
        let active = (activeChip == index)
        return Button {
            withAnimation(.spring(duration: 0.34, bounce: 0.14)) {
                activeChip = index
            }
        } label: {
            HStack(spacing: 4.5) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(label)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(active ? Color.white : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background(
                active ? tint : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055),
                in: Capsule()
            )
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
            return L10n.pick(zh: "把左图拖上去", en: "drag icon up", ja: "左を上にドラッグ", ko: "왼쪽 아이콘을 위로", es: "arrastra el icono arriba")
        case .above:
            return L10n.pick(zh: "把左图拖下去", en: "drag icon down", ja: "左を下にドラッグ", ko: "왼쪽 아이콘을 아래로", es: "arrastra el icono abajo")
        case .right:
            return L10n.pick(zh: "把左图拖向左侧", en: "drag icon left", ja: "左を左へドラッグ", ko: "왼쪽 아이콘을 왼쪽으로", es: "arrastra a la izquierda")
        case .floating:
            return L10n.pick(zh: "把左图拖进列表", en: "drag icon in", ja: "左をリストへ", ko: "왼쪽 아이콘을 드래그", es: "arrastra a la lista")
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
                    Text(L10n.pick(zh: "太棒了！正在进入 HoldV…", en: "All Set! Starting HoldV…", ja: "準備完了！HoldV を起動中…", ko: "완료! HoldV 시작 중…", es: "¡Listo! Iniciando HoldV…"))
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

                            Text(L10n.pick(zh: "可拖动", en: "Drag me", ja: "ドラッグ可", ko: "드래그", es: "Arrastra"))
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
                                        ? L10n.pick(zh: "松手即可添加 HoldV", en: "Drop inside the list", ja: "リスト内で離してください", ko: "목록 안에 놓으세요", es: "Suelta dentro de la lista")
                                        : L10n.pick(zh: "打开 HoldV 开关", en: "Turn on HoldV", ja: "HoldV をオンにする", ko: "HoldV 스위치 켜기", es: "Activa HoldV")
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
                                    ? L10n.pick(zh: "按提示用指纹或密码确认", en: "Confirm with Touch ID or password", ja: "Touch ID・パスワードで承認", ko: "지문 또는 암호로 확인", es: "Confirma con Touch ID o clave")
                                    : L10n.pick(
                                        zh: "需指纹/密码 · 没看到就\(dragDirectionPhrase)",
                                        en: "Touch ID / password · Missing? \(dragDirectionPhrase)",
                                        ja: "Touch ID 承認 · なければ\(dragDirectionPhrase)",
                                        ko: "지문/암호 확인 · 없으면 \(dragDirectionPhrase)",
                                        es: "Touch ID · ¿No sale? \(dragDirectionPhrase)"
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
                                            en: "Already ON but not working?",
                                            ja: "オンなのに反応しない？",
                                            ko: "이미 켰는데 안 되나요?",
                                            es: "¿Ya activado sin efecto?"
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
                                en: "Select HoldV in the list → click \"−\" to remove it → drag the icon above back into the list.",
                                ja: "リストで HoldV を選択 → 左下の「−」で削除 → 上のアイコンを再度ドラッグしてください。",
                                ko: "목록에서 HoldV 선택 → '−'로 삭제 → 위 아이콘을 목록으로 다시 드래그하세요.",
                                es: "Selecciona HoldV → pulsa «−» para quitarlo → vuelve a arrastrar el icono a la lista."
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
                    .help(L10n.pick(zh: "置顶系统设置", en: "Bring Settings to front", ja: "システム設定を前面へ", ko: "시스템 설정 앞으로", es: "Traer Ajustes al frente"))

                    Button(action: onBackToGuide) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary.opacity(0.85))
                            .frame(width: 20, height: 20)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.pick(zh: "返回引导", en: "Back to guide", ja: "ガイドへ戻る", ko: "가이드로 돌아가기", es: "Volver"))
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
