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

@Observable
final class AccessibilityGuideModel {
    var stage: OnboardingStage = .accessibilityRequired
    var guidePage: Int = 0
    var isGranted: Bool = AccessibilityService.isTrusted
    var isDragging: Bool = false
    var didOpenSystemSettings: Bool = false
    var launchAtLogin: Bool = false
    var isRevisitMode: Bool = false
    var languageRevision: Int = 0
}

/// Unified minimalist Onboarding + Accessibility Authorization controller.
///
/// HoldV requires Accessibility permission to function (no confusing half-working fallback mode):
/// - Stage 1 (`.accessibilityRequired`): Clear 2-step setup window explaining why permission is needed
///   and how to enable it, paired with a compact floating drag pill docked beneath System Settings.
/// - Stage 2 (`.quickGuide`): Interactive 3-page new-user guide & visual shortcut cheat sheet shown
///   automatically after first authorization (and always re-accessible from Menu Bar, Panel, or Settings).
final class AccessibilityGuideController: NSObject, NSWindowDelegate {
    private static let mainWindowSize = NSSize(width: 548, height: 576)
    private static let dragPillSize = NSSize(width: 336, height: 104)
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
        model.guidePage = 0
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
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: failsafe)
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
                self.model.guidePage = 0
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
        let _ = model.languageRevision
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
        .frame(width: 548, height: 576)
    }

    // MARK: - Stage 1: Required Accessibility Setup

    private var accessibilityStage: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: 36)

            // Draggable hero icon + concise headline
            VStack(spacing: 10) {
                DraggableAppIconBridge(
                    onDragStateChanged: { model.isDragging = $0 },
                    onDragEnded: onDragEnded
                )
                .frame(width: 58, height: 58)
                .shadow(color: Color.black.opacity(0.16), radius: 8, y: 3)
                .help(L10n.pick(
                    zh: "也可直接拖拽此图标到系统设置「辅助功能」列表",
                    en: "You can also drag this icon directly into System Settings → Accessibility",
                    ja: "このアイコンを「システム設定 → アクセシビリティ」へ直接ドラッグもできます",
                    ko: "이 아이콘을 시스템 설정 '손쉬운 사용' 목록으로 직접 드래그할 수도 있습니다",
                    es: "También puedes arrastrar este icono directamente a Ajustes del Sistema → Accesibilidad"
                ))

                Text(L10n.pick(
                    zh: "开启辅助功能以使用 HoldV",
                    en: "Enable Accessibility to Use HoldV",
                    ja: "HoldV を使うにはアクセシビリティを許可",
                    ko: "HoldV를 사용하려면 손쉬운 사용 권한이 필요합니다",
                    es: "Activa Accesibilidad para usar HoldV"
                ))
                    .font(.system(size: 18, weight: .bold))
                    .multilineTextAlignment(.center)

                Text(L10n.pick(
                    zh: "HoldV 需要辅助功能来接替长按 ⌘V、定位输入光标并自动上屏。\n全程 100% 本地离线，不联网不上传。",
                    en: "HoldV needs Accessibility to handle Hold ⌘V, locate your text caret, and auto-paste.\n100% offline on your Mac — nothing ever leaves your device.",
                    ja: "HoldV は ⌘V 長押し・カーソル位置検出・自動ペーストにアクセシビリティを使用します。\n完全オフライン動作で外部送信は一切ありません。",
                    ko: "HoldV는 ⌘V 길게 누르기, 커서 위치 감지, 자동 붙여넣기를 위해 손쉬운 사용 권한이 필요합니다.\n100% 로컬 오프라인으로 동작하며 외부 전송은 없습니다.",
                    es: "HoldV necesita Accesibilidad para detectar ⌘V prolongado, ubicar el cursor y pegar automáticamente.\n100% local y sin conexión; nada sale de tu Mac."
                ))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 28)

            Spacer().frame(height: 18)

            // Crisp 2-step guide card
            VStack(spacing: 0) {
                setupStepRow(
                    number: "1",
                    title: L10n.pick(
                        zh: "打开「系统设置 → 隐私与安全性 → 辅助功能」",
                        en: "Open System Settings → Privacy & Security → Accessibility",
                        ja: "「システム設定 → プライバシーとセキュリティ → アクセシビリティ」を開く",
                        ko: "'시스템 설정 → 개인정보 보호 및 보안 → 손쉬운 사용' 열기",
                        es: "Abre Ajustes del Sistema → Privacidad y seguridad → Accesibilidad"
                    ),
                    detail: L10n.pick(
                        zh: "点击下方按钮直达设置页，并会在系统设置旁浮出迷你拖放卡",
                        en: "Click the button below to jump straight there — a mini drag helper appears below the window",
                        ja: "下のボタンで設定画面を直接開き、下に小さなドラッグ補助カードを表示します",
                        ko: "아래 버튼을 눌러 바로 이동하면 설정 창 아래에 작은 드래그 도우미가 표시됩니다",
                        es: "Haz clic abajo para ir directo; aparecerá una tarjeta flotante de arrastre debajo"
                    )
                )
                cardDivider
                setupStepRow(
                    number: "2",
                    title: L10n.pick(
                        zh: "开启 HoldV 开关，或把图标直接拖进列表",
                        en: "Turn on HoldV, or drag the icon into the list",
                        ja: "HoldV のスイッチをオンにするか、アイコンをリストへドラッグ",
                        ko: "HoldV 스위치를 켜거나 아이콘을 목록으로 드래그하세요",
                        es: "Activa el interruptor de HoldV o arrastra el icono a la lista"
                    ),
                    detail: L10n.pick(
                        zh: "若列表里没有 HoldV，拖动图标松手即可自动添加；开启后立即生效",
                        en: "If HoldV isn't listed yet, drag & drop the icon to add it — activates immediately",
                        ja: "リストに HoldV がない場合はアイコンをドロップで追加できます。オンにした瞬間に有効になります",
                        ko: "목록에 HoldV가 없다면 아이콘을 끌어다 놓으면 자동 추가되며, 켜는 즉시 적용됩니다",
                        es: "Si HoldV no aparece aún, arrastra el icono para añadirlo; se activará al instante"
                    )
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
                Text(L10n.pick(
                    zh: "若升级版本后开关已开但仍未生效，在列表中选中 HoldV 点「−」移除，再重新拖入即可。",
                    en: "If the toggle is already on after an update but still doesn't activate, select HoldV, click \"−\" to remove it, then drag it back in.",
                    ja: "アップデート後にオンのまま反応しない場合は、リストで HoldV を選んで「−」で削除し、再度ドラッグしてください。",
                    ko: "업데이트 후 스위치가 켜져 있는데도 작동하지 않으면 목록에서 HoldV를 선택해 '−'로 제거한 뒤 다시 드래그하세요.",
                    es: "Si tras actualizar el interruptor sigue activo sin surtir efecto, selecciona HoldV, pulsa «−» y vuelve a arrastrarlo."
                ))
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
                        Text(L10n.pick(zh: "等待授权中…", en: "Waiting for permission…", ja: "許可を待機中…", ko: "권한 허용 대기 중…", es: "Esperando permiso…"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button(L10n.pick(zh: "退出", en: "Quit", ja: "終了", ko: "종료", es: "Salir")) {
                        onQuit()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Button(L10n.pick(zh: "访达定位", en: "Show in Finder", ja: "Finder で表示", ko: "Finder에서 보기", es: "Mostrar en Finder")) {
                    onRevealInFinder()
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help(L10n.pick(
                    zh: "在访达中定位 HoldV.app，方便在系统设置点「+」手动添加",
                    en: "Reveal HoldV.app in Finder if you prefer adding it manually with \"+\"",
                    ja: "Finder で HoldV.app を表示（「+」から手動追加したい場合に便利です）",
                    ko: "Finder에서 HoldV.app 위치를 엽니다 ('+'로 직접 추가할 때 유용)",
                    es: "Muestra HoldV.app en Finder por si prefieres añadirla manualmente con «+»"
                ))

                Button(action: onOpenSystemSettings) {
                    Text(
                        model.didOpenSystemSettings
                            ? L10n.pick(zh: "重新打开系统设置", en: "Reopen Settings", ja: "設定をもう一度開く", ko: "설정 다시 열기", es: "Reabrir Ajustes")
                            : L10n.pick(zh: "前往系统设置开启", en: "Open System Settings", ja: "システム設定を開く", ko: "시스템 설정 열기", es: "Abrir Ajustes del Sistema")
                    )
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

    // MARK: - Stage 2: Interactive 3-Page New-User Guide & Shortcut Cheat Sheet

    private var guideTabTitles: [String] {
        [
            L10n.pick(zh: "呼出与粘贴", en: "Summon & Paste", ja: "呼び出し・貼付", ko: "호출 및 붙여넣기", es: "Abrir y pegar"),
            L10n.pick(zh: "快捷键速查", en: "Shortcuts", ja: "ショートカット", ko: "단축키 모음", es: "Atajos"),
            L10n.pick(zh: "拖拽与预览", en: "Drag & Preview", ja: "ドラッグ・プレビュー", ko: "드래그 및 미리보기", es: "Arrastre y vista")
        ]
    }

    private var quickGuideStage: some View {
        let totalPages = 3
        let page = min(max(model.guidePage, 0), totalPages - 1)

        return VStack(spacing: 0) {
            Spacer().frame(height: 22)

            // Header badge + title + interactive segmented page switcher
            VStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: model.isRevisitMode ? "keyboard" : "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(model.isRevisitMode ? Color.accentColor : Color.green)
                    Text(
                        model.isRevisitMode
                            ? L10n.pick(zh: "新手引导与快捷键", en: "Quick Guide & Shortcuts", ja: "ガイドとショートカット", ko: "가이드 및 단축키", es: "Guía y atajos")
                            : L10n.pick(zh: "辅助功能已就绪", en: "Accessibility Ready", ja: "アクセシビリティ準備完了", ko: "손쉬운 사용 준비 완료", es: "Accesibilidad lista")
                    )
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(model.isRevisitMode ? Color.accentColor : Color.green)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 3.5)
                .background((model.isRevisitMode ? Color.accentColor : Color.green).opacity(0.12), in: Capsule())

                Text(guideHeadline(for: page))
                    .font(.system(size: 18.5, weight: .bold))
                    .multilineTextAlignment(.center)

                // Segmented 3-step selector (clickable to jump directly between tabs)
                HStack(spacing: 3) {
                    ForEach(0..<totalPages, id: \.self) { idx in
                        let selected = (idx == page)
                        Button {
                            withAnimation(.easeOut(duration: 0.18)) {
                                model.guidePage = idx
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text("\(idx + 1)")
                                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(selected ? Color.white : Color.secondary.opacity(0.8))
                                    .frame(width: 15, height: 15)
                                    .background(
                                        selected ? Color.accentColor : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08),
                                        in: Circle()
                                    )
                                Text(guideTabTitles[idx])
                                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                selected
                                    ? (colorScheme == .dark ? Color.white.opacity(0.13) : Color.white.opacity(0.92))
                                    : Color.clear,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055), in: Capsule())
                .padding(.top, 2)
            }
            .padding(.horizontal, 24)

            Spacer().frame(height: 14)

            // Active page content (fits without scrolling in default locales; safely scrollable for verbose locales)
            ScrollView(.vertical, showsIndicators: false) {
                Group {
                    switch page {
                    case 0:
                        summonAndPastePage
                            .transition(.opacity)
                    case 1:
                        shortcutsCheatSheetPage
                            .transition(.opacity)
                    default:
                        dragAndPreviewTipsPage
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 2)
                .animation(.easeOut(duration: 0.16), value: page)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            // Subtle keyboard navigation hints (← / → switch pages, Esc closes)
            HStack(spacing: 0) {
                Button("") {
                    guard page > 0 else { return }
                    withAnimation(.easeOut(duration: 0.16)) {
                        model.guidePage = page - 1
                    }
                }
                .keyboardShortcut(.leftArrow, modifiers: [])

                Button("") {
                    guard page < totalPages - 1 else { return }
                    withAnimation(.easeOut(duration: 0.16)) {
                        model.guidePage = page + 1
                    }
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

            // Footer: Launch at login + Back / Next / Done
            HStack(spacing: 10) {
                Toggle(isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { onToggleLaunchAtLogin($0) }
                )) {
                    Text(L10n.pick(zh: "开机自动启动", en: "Launch at login", ja: "ログイン時に起動", ko: "로그인 시 자동 실행", es: "Abrir al iniciar"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .toggleStyle(.checkbox)

                Spacer()

                if page > 0 {
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            model.guidePage = max(0, page - 1)
                        }
                    } label: {
                        Text(L10n.pick(zh: "上一步", en: "Back", ja: "戻る", ko: "이전", es: "Atrás"))
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }

                if page < totalPages - 1 {
                    if model.isRevisitMode {
                        Button(L10n.pick(zh: "关闭", en: "Close", ja: "閉じる", ko: "닫기", es: "Cerrar")) {
                            onFinishQuickGuide()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                    }
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            model.guidePage = min(totalPages - 1, page + 1)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(L10n.pick(zh: "下一步", en: "Next", ja: "次へ", ko: "다음", es: "Siguiente"))
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button(action: onFinishQuickGuide) {
                        Text(
                            model.isRevisitMode
                                ? L10n.pick(zh: "完成", en: "Done", ja: "完了", ko: "완료", es: "Listo")
                                : L10n.pick(zh: "开始使用 HoldV", en: "Start Using HoldV", ja: "HoldV を使い始める", ko: "HoldV 시작하기", es: "Empezar a usar HoldV")
                        )
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 20)
        }
    }

    private func guideHeadline(for page: Int) -> String {
        switch page {
        case 0:
            return L10n.pick(
                zh: "只记一个动作：长按 ⌘V",
                en: "One Gesture to Remember: Hold ⌘V",
                ja: "覚えるのはひとつ：⌘V を長押し",
                ko: "딱 하나만 기억하세요: ⌘V 길게 누르기",
                es: "Un solo gesto: mantén pulsado ⌘V"
            )
        case 1:
            return L10n.pick(
                zh: "弹窗内常用快捷键一览",
                en: "Keyboard Shortcuts Inside the Popup",
                ja: "ポップアップ内のショートカット一覧",
                ko: "팝업 내 주요 단축키 한눈에 보기",
                es: "Atajos rápidos dentro del panel"
            )
        default:
            return L10n.pick(
                zh: "拖拽投放与智能预览技巧",
                en: "Drag-to-Input & Smart Preview Tips",
                ja: "ドラッグ入力とスマートプレビュー",
                ko: "드래그 입력 및 스마트 미리보기 팁",
                es: "Arrastre directo y vista previa inteligente"
            )
        }
    }

    // MARK: - Guide Page 1: Core Summon & Paste

    private var summonAndPastePage: some View {
        VStack(spacing: 11) {
            // Visual hero comparing Tap ⌘V vs Hold ⌘V
            HStack(spacing: 10) {
                gestureHeroTile(
                    keys: ["⌘", "V"],
                    badge: L10n.pick(zh: "短按", en: "Tap", ja: "短押し", ko: "짧게", es: "Toque"),
                    tint: .secondary,
                    title: L10n.pick(zh: "原样秒贴", en: "Normal Paste", ja: "通常ペースト", ko: "일반 붙여넣기", es: "Pegado normal"),
                    subtitle: L10n.pick(zh: "不打扰原有习惯", en: "Zero delay, as usual", ja: "普段通り即ペースト", ko: "기존 습관 그대로", es: "Sin cambios ni retrasos")
                )

                Image(systemName: "arrow.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(0.45))

                gestureHeroTile(
                    keys: ["⌘", "V"],
                    badge: L10n.pick(zh: "长按 0.2s", en: "Hold 0.2s", ja: "長押し 0.2秒", ko: "0.2초 길게", es: "Mantén 0.2s"),
                    tint: .accentColor,
                    title: L10n.pick(zh: "呼出历史面板", en: "Open History", ja: "履歴パネルを表示", ko: "기록 패널 열기", es: "Abrir historial"),
                    subtitle: L10n.pick(zh: "跟随光标立刻浮出", en: "Pops right at your cursor", ja: "カーソル横に即表示", ko: "커서 옆에 바로 표시", es: "Aparece junto al cursor")
                )
            }

            // 3 core operation rows with crisp keycaps
            VStack(spacing: 0) {
                keycapGuideRow(
                    keys: ["⌘", "+", "V", "V"],
                    tint: .blue,
                    title: L10n.pick(zh: "按住 ⌘ 连按 V 快速切换", en: "Hold ⌘ and tap V to cycle", ja: "⌘ を押したまま V で切替", ko: "⌘ 유지 + V 연타로 빠른 전환", es: "Mantén ⌘ y pulsa V para cambiar"),
                    detail: L10n.pick(zh: "类似系统 ⌘Tab，选到想要的条目松开 ⌘ 立即粘贴", en: "Just like ⌘Tab — release ⌘ on the item you want to paste it instantly", ja: "⌘Tab のように選び、⌘ を離した瞬間にペーストします", ko: "⌘Tab처럼 선택하고 ⌘를 놓으면 즉시 붙여넣어집니다", es: "Como ⌘Tab: suelta ⌘ sobre el elemento para pegarlo al instante")
                )
                keycapCardDivider
                keycapGuideRow(
                    keys: ["↑", "↓"],
                    tint: .indigo,
                    title: L10n.pick(zh: "直接打字秒搜 · 方向键选条目", en: "Type to search · Arrow keys to navigate", ja: "そのまま入力検索 · 矢印キーで選択", ko: "바로 입력 검색 · 방향키로 이동", es: "Escribe para buscar · Flechas para mover"),
                    detail: L10n.pick(zh: "支持搜文字、图片 OCR 文字、二维码内容、视频画面与文件名", en: "Searches text, image OCR, QR codes, video frames, and file names offline", ja: "テキスト・画像 OCR・QR・動画・ファイル名をオフライン検索", ko: "텍스트, 이미지 OCR, QR, 비디오 화면, 파일명을 오프라인 검색", es: "Busca texto, OCR de imágenes, QR, videos y nombres de archivo")
                )
                keycapCardDivider
                keycapGuideRow(
                    keys: ["↩", "/", "⇧↩"],
                    tint: .teal,
                    title: L10n.pick(zh: "回车原样粘贴 · ⇧↩ 纯文本 / 路径", en: "Enter to paste · ⇧↩ for plain text / path", ja: "↩ でそのまま貼付 · ⇧↩ でプレーン/パス", ko: "↩ 원본 붙여넣기 · ⇧↩ 일반 텍스트/경로", es: "↩ pega tal cual · ⇧↩ texto plano / ruta"),
                    detail: L10n.pick(zh: "点击条目或按 ⌘1–⌘9 也可一键秒贴前 9 条（按住 ⌥ 点击同样去格式）", en: "Click any row or press ⌘1–⌘9 for instant paste (Option-click strips formatting)", ja: "クリックや ⌘1–⌘9 でも即貼付（⌥ クリックで書式なし）", ko: "항목 클릭 또는 ⌘1–⌘9로 즉시 붙여넣기 (⌥ 클릭 시 서식 제거)", es: "Haz clic o pulsa ⌘1–⌘9 para pegar al instante (⌥+clic sin formato)")
                )
            }
            .background(cardBackground)
        }
    }

    // MARK: - Guide Page 2: Full Keyboard Shortcuts Cheat Sheet

    private var shortcutsCheatSheetPage: some View {
        let rows: [(keys: [String], title: String, detail: String, tint: Color)] = [
            (
                ["⌘V", "×2"],
                L10n.pick(zh: "连续粘贴次数（开关）", en: "Repeat Paste Count (Toggle)", ja: "連続ペースト回数（開閉）", ko: "연속 붙여넣기 횟수 (열기/닫기)", es: "Pegar repetido (abrir/cerrar)"),
                L10n.pick(zh: "弹窗内连按两次 ⌘V 唤出 5/10/100/自定义次数，再按两次关闭", en: "Double-tap ⌘V inside popup for 5/10/100 or custom count; double-tap again to close", ja: "⌘V を2回押して 5/10/100・任意回数を設定、もう一度2回で閉じる", ko: "팝업 내 ⌘V 두 번으로 5/10/100·직접 입력, 다시 두 번 누르면 닫힘", es: "Pulsa ⌘V dos veces para 5/10/100 o valor propio; repite para cerrar"),
                .accentColor
            ),
            (
                ["⌘+", "⌘−"],
                L10n.pick(zh: "微调连续粘贴次数", en: "Step Repeat Count ±1", ja: "連続ペースト回数を ±1", ko: "연속 붙여넣기 횟수 조절", es: "Ajustar repeticiones ±1"),
                L10n.pick(zh: "快速加减当前粘贴次数", en: "Increment or decrement repeat count directly", ja: "現在の回数を素早く増減", ko: "현재 횟수를 빠르게 증감", es: "Aumenta o reduce el contador al instante"),
                .teal
            ),
            (
                ["⌘1", "–", "⌘9"],
                L10n.pick(zh: "秒贴第 1–9 条", en: "Instant Paste Slot 1–9", ja: "1〜9 件目を即ペースト", ko: "1~9번 항목 즉시 붙여넣기", es: "Pegar elemento 1–9"),
                L10n.pick(zh: "加按 ⇧ 可纯文本秒贴", en: "Add ⇧ for plain text", ja: "⇧ 追加でプレーンテキスト", ko: "⇧ 추가 시 일반 텍스트", es: "Añade ⇧ para texto sin formato"),
                .blue
            ),
            (
                ["⌘P"],
                L10n.pick(zh: "置顶 / 取消置顶", en: "Pin / Unpin Item", ja: "ピン留め / 解除", ko: "고정 / 고정 해제", es: "Fijar / Desfijar"),
                L10n.pick(zh: "常用内容固定顶部且永不被自动清理", en: "Keep favorites pinned at top permanently", ja: "よく使う項目を先頭に固定・自動削除対象外", ko: "자주 쓰는 항목을 상단에 영구 고정", es: "Mantiene favoritos arriba sin expirar"),
                .orange
            ),
            (
                ["⌘⌫", "⌘Z"],
                L10n.pick(zh: "删除条目 / 撤销删除", en: "Delete / Undo Delete", ja: "削除 / 削除を取り消す", ko: "삭제 / 삭제 실행 취소", es: "Eliminar / Deshacer"),
                L10n.pick(zh: "误删图片或文本可按 ⌘Z 无损恢复", en: "Losslessly restore recently deleted items", ja: "誤削除した画像やテキストを ⌘Z で復元", ko: "실수로 삭제한 항목을 ⌘Z로 무손실 복구", es: "Recupera elementos recién eliminados"),
                .red
            ),
            (
                ["⌘C"],
                L10n.pick(zh: "仅复制（或复制图中选中字）", en: "Copy Only / Copy Image Text", ja: "コピーのみ / 画像内選択コピー", ko: "복사만 / 이미지 선택 텍스트 복사", es: "Solo copiar / texto de imagen"),
                L10n.pick(zh: "不触发自动粘贴；划选图片实况文字时仅复制选区", en: "Copies without pasting; copies selected Live Text when highlighted", ja: "ペーストせずコピー（画像の選択文字があればそれをコピー）", ko: "붙여넣기 없이 복사 (이미지에서 선택한 텍스트 우선)", es: "Copia sin pegar; prioriza texto seleccionado en imágenes"),
                .purple
            ),
            (
                ["⌘O"],
                L10n.pick(zh: "打开链接 / 访达显示文件", en: "Open Link / Reveal in Finder", ja: "リンクを開く / Finder で表示", ko: "링크 열기 / Finder에서 보기", es: "Abrir enlace / Ver en Finder"),
                L10n.pick(zh: "链接直达浏览器，文件直接定位所在目录", en: "Opens URLs in browser or reveals files in Finder", ja: "URL はブラウザで、ファイルは Finder で開きます", ko: "URL은 브라우저로, 파일은 Finder로 바로 엽니다", es: "Abre URLs en el navegador o muestra archivos en Finder"),
                .green
            ),
            (
                ["Esc"],
                L10n.pick(zh: "逐级返回 / 关闭弹窗", en: "Step Back / Dismiss", ja: "段階的に戻る / 閉じる", ko: "단계별 닫기 / 팝업 닫기", es: "Volver paso a paso / Cerrar"),
                L10n.pick(zh: "按顺序关闭次数卡 → 清空搜索 → 关闭弹窗（⌘, 打开设置）", en: "Closes repeat card → clears search → dismisses popup (⌘, opens Settings)", ja: "回数カード → 検索クリア → 閉じるの順に動作（⌘, で設定）", ko: "횟수 카드 → 검색 지우기 → 창 닫기 순으로 동작 (⌘, 설정)", es: "Cierra repetición → limpia búsqueda → cierra (⌘, Ajustes)"),
                .secondary
            )
        ]

        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                HStack(spacing: 10) {
                    HStack(spacing: 3.5) {
                        ForEach(Array(row.keys.enumerated()), id: \.offset) { _, key in
                            if key == "–" || key == "/" || key == "+" {
                                Text(key)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary.opacity(0.65))
                            } else if key == "×2" {
                                Text(key)
                                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12), in: Capsule())
                            } else {
                                keycapView(key, accent: row.tint == .accentColor)
                            }
                        }
                    }
                    .frame(width: 96, alignment: .leading)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(row.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(row.detail)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 6.5)

                if idx < rows.count - 1 {
                    Rectangle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.075 : 0.055))
                        .frame(height: 0.6)
                        .padding(.leading, 118)
                }
            }
        }
        .background(cardBackground)
    }

    // MARK: - Guide Page 3: Drag-to-Input & Smart Preview Superpowers

    private var dragAndPreviewTipsPage: some View {
        VStack(spacing: 0) {
            guideFeatureRow(
                symbol: "hand.draw",
                tint: .blue,
                title: L10n.pick(
                    zh: "按住拖到任意输入框，松手即输入",
                    en: "Drag Any Item Straight into Any Input",
                    ja: "項目をそのまま入力欄へドラッグ入力",
                    ko: "항목을 아무 입력창에 끌어다 놓아 바로 입력",
                    es: "Arrastra cualquier elemento a cualquier campo"
                ),
                detail: L10n.pick(
                    zh: "文本、代码、链接拖到任意网页/微信/IDE 输入框松手自动聚焦粘贴（按住 ⌥ 拖为纯文本）；图片与文件拖进访达、聊天窗或上传区即真实文件",
                    en: "Drop text, code, or links onto any browser, chat, or editor input to focus & paste automatically (hold ⌥ for plain text); drag images & files directly into Finder or uploads",
                    ja: "テキストやコードは任意の入力欄へドロップで自動入力（⌥ で書式なし）。画像・ファイルは Finder やアップロード枠へそのまま渡せます",
                    ko: "텍스트·코드를 브라우저/메신저/에디터 입력창에 놓으면 자동 입력(⌥ 시 일반 텍스트), 이미지와 파일은 Finder나 업로드 영역으로 바로 전달됩니다",
                    es: "Suelta texto o código en cualquier campo para enfocar y pegar (⌥ sin formato); arrastra imágenes y archivos a Finder o formularios"
                )
            )
            cardDivider
            guideFeatureRow(
                symbol: "magnifyingglass.circle",
                tint: .purple,
                title: L10n.pick(
                    zh: "图片与视频预览支持捏合/滚轮缩放与拖拽",
                    en: "Pinch, Scroll-Zoom & Drag Images and Videos",
                    ja: "画像・動画プレビューのピンチ/ホイール拡大と移動",
                    ko: "이미지·비디오 미리보기 확대/축소 및 드래그 이동",
                    es: "Zoom con pellizco/rueda y arrastre en imágenes y videos"
                ),
                detail: L10n.pick(
                    zh: "悬停展开预览后，触控板双指捏合、滚轮或双指轻点即可放大（最高 600%），放大后拖拽或双指平移；支持图片 90° 旋转、实况文字划选、视频倍速与截帧",
                    en: "Pinch, scroll, or Smart-Zoom up to 600%, then drag or 2-finger pan; rotate images 90°, select Live Text at 100%, change video speed, or capture a video frame",
                    ja: "ピンチ・ホイール・2本指タップで最大 600% 拡大しドラッグ移動。90°回転、テキスト選択、動画の倍速再生・フレーム抽出にも対応",
                    ko: "핀치·스크롤·두 손가락 탭으로 최대 600% 확대 후 드래그/이동, 90° 회전, 이미지 텍스트 선택, 비디오 배속 및 프레임 캡처를 지원합니다",
                    es: "Pellizca o usa la rueda hasta 600% y arrastra para mover; gira 90°, selecciona texto en imagen, cambia velocidad de video o captura fotogramas"
                )
            )
            cardDivider
            guideFeatureRow(
                symbol: "chevron.left.forwardslash.chevron.right",
                tint: .teal,
                title: L10n.pick(
                    zh: "代码一键格式化与折叠 · Base64 一键转图片",
                    en: "Format & Fold Code · Convert Base64 to Image",
                    ja: "コード整形・折りたたみ · Base64 を画像変換",
                    ko: "코드 정렬·접기 · Base64 이미지 변환",
                    es: "Formatea y pliega código · Convierte Base64 a imagen"
                ),
                detail: L10n.pick(
                    zh: "自动识别 JSON/SQL/HTML/CSS/Swift/JS/cURL，支持预览内格式化、代码块折叠并粘贴；识别 Base64/SVG 图片可直接转为真实图片或存到桌面",
                    en: "Format, fold/unfold, and paste JSON, SQL, HTML, CSS, Swift, JS, and cURL right in Quick Peek; convert Base64/SVG strings into real images or save to Desktop",
                    ja: "JSON/SQL/HTML/CSS/Swift/JS/cURL をプレビュー内で整形・折りたたみ＆貼付。Base64/SVG はワンクリックで画像変換・保存可能",
                    ko: "JSON/SQL/HTML/CSS/Swift/JS/cURL을 미리보기에서 정렬·접기 후 바로 붙여넣고, Base64/SVG 문자열은 실제 이미지로 변환·저장할 수 있습니다",
                    es: "Formatea y pliega JSON, SQL, HTML, CSS, Swift, JS y cURL en la vista previa; convierte Base64/SVG en imagen real o guárdala en el Escritorio"
                )
            )
            cardDivider
            guideFeatureRow(
                symbol: "lock.shield",
                tint: .orange,
                title: L10n.pick(
                    zh: "右键更多变换 · 扫码带走 · 敏感信息自动脱敏",
                    en: "Right-Click Transforms · QR Share · Auto Masking",
                    ja: "右クリック変換 · QR 共有 · 機密情報の自動マスク",
                    ko: "우클릭 변환 · QR 공유 · 민감 정보 자동 가림",
                    es: "Clic derecho · Compartir QR · Ocultación automática"
                ),
                detail: L10n.pick(
                    zh: "右键条目可设别名、去追踪参数、转 Base64 或压缩图片；预览右下角可生成二维码手机扫码，验证码与 API Key 默认自动打码",
                    en: "Right-click to set aliases, strip URL trackers, compress images, or encode Base64; tap QR to scan with your phone; OTP codes & API keys stay masked automatically",
                    ja: "右クリックで別名・追跡除去・画像圧縮・Base64 化。QR ボタンでスマホ転送、認証コードや API キーは自動で伏せ字表示されます",
                    ko: "우클릭으로 별칭·추적 제거·이미지 압축·Base64 변환 가능. QR로 휴대폰 전송하며 인증번호와 API 키는 자동 마스킹됩니다",
                    es: "Clic derecho para alias, limpiar URLs, comprimir o pasar a Base64; botón QR para el móvil y ocultación automática de códigos y claves"
                )
            )
        }
        .background(cardBackground)
    }

    private func gestureHeroTile(
        keys: [String],
        badge: String,
        tint: Color,
        title: String,
        subtitle: String
    ) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, k in
                    keycapView(k, accent: tint == .accentColor, large: true)
                }
                Text(badge)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint == .accentColor ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background((tint == .accentColor ? Color.accentColor : Color.primary).opacity(tint == .accentColor ? 0.14 : 0.07), in: Capsule())
            }
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 11)
        .padding(.horizontal, 10)
        .background(cardBackground)
    }

    private func keycapGuideRow(keys: [String], tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            HStack(spacing: 3) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                    if key == "+" || key == "/" {
                        Text(key)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary.opacity(0.65))
                    } else {
                        keycapView(key, accent: tint == .blue)
                    }
                }
            }
            .frame(width: 96, alignment: .leading)
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func keycapView(_ label: String, accent: Bool = false, large: Bool = false) -> some View {
        Text(label)
            .font(.system(size: large ? 12.5 : 10.5, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(accent ? Color.accentColor : Color.primary.opacity(0.88))
            .padding(.horizontal, large ? 7 : 5.5)
            .padding(.vertical, large ? 3.5 : 2)
            .background {
                RoundedRectangle(cornerRadius: large ? 6.5 : 5, style: .continuous)
                    .fill(
                        accent
                            ? Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12)
                            : (colorScheme == .dark ? Color.white.opacity(0.10) : Color.white.opacity(0.90))
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: large ? 6.5 : 5, style: .continuous)
                            .strokeBorder(
                                accent
                                    ? Color.accentColor.opacity(0.45)
                                    : Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.14),
                                lineWidth: 0.7
                            )
                    }
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06), radius: 1, y: 1)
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
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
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

    private var keycapCardDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
            .frame(height: 0.6)
            .padding(.leading, 121)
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
        let _ = model.languageRevision
        ZStack(alignment: .topTrailing) {
            if model.isGranted {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.green)
                        .symbolEffect(.bounce, value: model.isGranted)
                    Text(L10n.pick(zh: "已授权，正在启动 HoldV…", en: "Granted! Starting HoldV…", ja: "許可されました。HoldV を起動中…", ko: "허용됨! HoldV 시작 중…", es: "Concedido. Iniciando HoldV…"))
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
                            Text(
                                model.isDragging
                                    ? L10n.pick(zh: "松手添加并开启", en: "Drop to add & enable", ja: "ドロップして追加・許可", ko: "놓아서 추가 및 허용", es: "Suelta para añadir y activar")
                                    : L10n.pick(zh: "开开关，或拖入上方列表", en: "Turn on, or drag into list above", ja: "オンにするか上のリストへドラッグ", ko: "켜거나 위 목록으로 드래그", es: "Actívalo o arrastra arriba")
                            )
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary.opacity(0.92))
                                .lineLimit(1)
                                .minimumScaleFactor(0.86)
                        }

                        Text(
                            model.isDragging
                                ? L10n.pick(zh: "拖到「辅助功能」应用列表内松开", en: "Drop inside the Accessibility app list", ja: "「アクセシビリティ」リスト内で離してください", ko: "'손쉬운 사용' 앱 목록 안에 놓으세요", es: "Suelta dentro de la lista de Accesibilidad")
                                : L10n.pick(zh: "开启 HoldV 开关后自动生效", en: "Activates as soon as HoldV is turned on", ja: "HoldV をオンにすると即座に有効になります", ko: "HoldV 스위치를 켜면 즉시 적용됩니다", es: "Se activa en cuanto enciendas HoldV")
                        )
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.86)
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
                    .help(L10n.pick(zh: "重新置顶系统设置", en: "Bring System Settings to front", ja: "システム設定を前面に表示", ko: "시스템 설정 앞으로 가져오기", es: "Traer Ajustes del Sistema al frente"))

                    Button(action: onBackToGuide) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary.opacity(0.85))
                            .frame(width: 20, height: 20)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.pick(zh: "返回引导页", en: "Back to setup guide", ja: "ガイドへ戻る", ko: "설정 가이드로 돌아가기", es: "Volver a la guía"))
                }
                .opacity(isHoveringCard ? 1 : 0.45)
                .animation(.easeOut(duration: 0.14), value: isHoveringCard)
                .padding(8)
            }
        }
        .frame(width: 336, height: 104)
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
