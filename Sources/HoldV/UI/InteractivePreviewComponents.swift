import AppKit
import AVFoundation
import HoldVCore
import SwiftUI

// MARK: - Interactive Zoom & Pan Viewport for Images, GIFs, Base64/SVG & Live Videos

/// Observable transform state shared between SwiftUI zoom controls, gesture monitors,
/// and GPU-backed AppKit layers (`AVPlayerLayer`, animated `NSImageView`).
@Observable
final class MediaViewportTransform {
    var scale: CGFloat = 1.0
    var offset: CGSize = .zero
    var quarterTurns: Int = 0
    var viewportSize: CGSize = CGSize(width: 364, height: 240)

    static let minScale: CGFloat = 1.0
    static let maxScale: CGFloat = 6.0

    /// Lazily loads high-resolution image data when zoomed in (`> 100%`) so details stay razor-sharp.
    var isZoomed: Bool { scale > 1.01 }
    var isTransformed: Bool { isZoomed || (quarterTurns % 4 != 0) }
    var percentText: String { "\(Int((scale * 100).rounded()))%" }

    private func triggerHomeDetentIfSnapped(wasZoomed: Bool) {
        if wasZoomed && !isZoomed {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }

    func reset(animated: Bool = true) {
        let wasZoomed = isZoomed
        let apply = {
            self.scale = 1.0
            self.offset = .zero
            self.quarterTurns = 0
        }
        if animated {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.86), apply)
        } else {
            apply()
        }
        triggerHomeDetentIfSnapped(wasZoomed: wasZoomed)
    }

    func resetZoomOnly(animated: Bool = true) {
        let wasZoomed = isZoomed
        let apply = {
            self.scale = 1.0
            self.offset = .zero
        }
        if animated {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86), apply)
        } else {
            apply()
        }
        triggerHomeDetentIfSnapped(wasZoomed: wasZoomed)
    }

    func stepZoom(factor: CGFloat) {
        let wasZoomed = isZoomed
        let next = clampedScale(scale * factor)
        withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
            if next <= 1.06 {
                scale = 1.0
                offset = .zero
            } else {
                let ratio = next / max(scale, 0.001)
                scale = next
                offset = clampedOffset(CGSize(width: offset.width * ratio, height: offset.height * ratio), forScale: next)
            }
        }
        triggerHomeDetentIfSnapped(wasZoomed: wasZoomed)
    }

    func toggleDoubleTapZoom(at localPoint: CGPoint? = nil) {
        if isZoomed {
            resetZoomOnly(animated: true)
            return
        }
        let targetScale: CGFloat = 2.25
        var targetOffset = CGSize.zero
        if let pt = localPoint, viewportSize.width > 1, viewportSize.height > 1 {
            let dx = (viewportSize.width * 0.5) - pt.x
            let dy = (viewportSize.height * 0.5) - pt.y
            targetOffset = clampedOffset(
                CGSize(width: dx * (targetScale - 1.0), height: dy * (targetScale - 1.0)),
                forScale: targetScale
            )
        }
        withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
            scale = targetScale
            offset = targetOffset
        }
    }

    func applyContinuousZoom(multiplier: CGFloat, anchorLocalPoint: CGPoint?) {
        let wasZoomed = isZoomed
        let oldScale = scale
        let newScale = clampedScale(oldScale * multiplier)
        guard abs(newScale - oldScale) > 0.0004 else { return }

        if newScale <= 1.015 {
            scale = 1.0
            offset = .zero
            triggerHomeDetentIfSnapped(wasZoomed: wasZoomed)
            return
        }

        let ratio = newScale / max(oldScale, 0.001)
        var nextOffset = CGSize(width: offset.width * ratio, height: offset.height * ratio)
        if let pt = anchorLocalPoint, viewportSize.width > 1, viewportSize.height > 1 {
            let cx = pt.x - viewportSize.width * 0.5
            let cy = pt.y - viewportSize.height * 0.5
            nextOffset.width -= cx * (ratio - 1.0)
            nextOffset.height -= cy * (ratio - 1.0)
        }
        scale = newScale
        offset = clampedOffset(nextOffset, forScale: newScale)
    }

    func applyPanDelta(dx: CGFloat, dy: CGFloat) {
        guard isZoomed else { return }
        offset = clampedOffset(
            CGSize(width: offset.width + dx, height: offset.height + dy),
            forScale: scale
        )
    }

    func setPanOffset(_ proposed: CGSize) {
        guard isZoomed else {
            offset = .zero
            return
        }
        offset = clampedOffset(proposed, forScale: scale)
    }

    func rotateClockwise() {
        withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
            quarterTurns = (quarterTurns + 1) % 4
            offset = clampedOffset(offset, forScale: scale)
        }
    }

    func clampedOffset(_ raw: CGSize, forScale s: CGFloat) -> CGSize {
        guard s > 1.005 else { return .zero }
        let maxX = max(0, viewportSize.width * (s - 1.0) * 0.52)
        let maxY = max(0, viewportSize.height * (s - 1.0) * 0.52)
        return CGSize(
            width: min(max(raw.width, -maxX), maxX),
            height: min(max(raw.height, -maxY), maxY)
        )
    }

    private func clampedScale(_ raw: CGFloat) -> CGFloat {
        min(max(raw, Self.minScale), Self.maxScale)
    }
}

/// Central router managing an on-demand CGEventTap for trackpad gestures (`kCGEventGesture`, type 29)
/// ONLY while a zoomable Quick Peek media view is actually mounted and visible on screen.
/// When Quick Peek is closed, ZERO system trackpad gestures are intercepted by HoldV.
final class MediaGestureRouter {
    static let shared = MediaGestureRouter()

    fileprivate weak var activeView: NativeMediaInteractionNSView?
    private var isQuickPeekVisible: Bool = false
    private var gestureTap: CFMachPort?
    private var gestureSource: CFRunLoopSource?

    /// True while the on-demand gesture `CGEventTap` is actively intercepting `kCGEventGesture` (type 29),
    /// avoiding duplicate handling by the AppKit global fallback monitor.
    private(set) var isCGEventTapHandlingGestures: Bool = false

    private init() {}

    var hasActiveTarget: Bool {
        guard isQuickPeekVisible, let view = activeView, let window = view.window, window.isVisible else { return false }
        return true
    }

    func setQuickPeekVisible(_ visible: Bool) {
        isQuickPeekVisible = visible
        reconcileOnDemandGestureTap()
    }

    fileprivate func register(_ view: NativeMediaInteractionNSView) {
        activeView = view
        reconcileOnDemandGestureTap()
    }

    fileprivate func unregister(_ view: NativeMediaInteractionNSView) {
        if activeView === view {
            activeView = nil
            reconcileOnDemandGestureTap()
        }
    }

    private func reconcileOnDemandGestureTap() {
        let shouldRun = isQuickPeekVisible
            && activeView != nil
            && AccessibilityService.isTrusted

        if shouldRun {
            if let tap = gestureTap {
                CGEvent.tapEnable(tap: tap, enable: true)
                isCGEventTapHandlingGestures = true
                return
            }
            let mask: CGEventMask = (1 << 29)
            let callback: CGEventTapCallBack = { _, type, event, _ in
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    MainActor.assumeIsolated {
                        if let tap = MediaGestureRouter.shared.gestureTap {
                            CGEvent.tapEnable(tap: tap, enable: true)
                        }
                    }
                    return Unmanaged.passUnretained(event)
                }
                guard type.rawValue == 29 else {
                    return Unmanaged.passUnretained(event)
                }
                let consumed = MainActor.assumeIsolated {
                    MediaGestureRouter.shared.handleCGEventGesture(event)
                }
                return consumed ? nil : Unmanaged.passUnretained(event)
            }
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: callback,
                userInfo: nil
            ),
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
                isCGEventTapHandlingGestures = false
                return
            }
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            gestureTap = tap
            gestureSource = source
            isCGEventTapHandlingGestures = true
        } else {
            if let source = gestureSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
                gestureSource = nil
            }
            if let tap = gestureTap {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFMachPortInvalidate(tap)
                gestureTap = nil
            }
            isCGEventTapHandlingGestures = false
        }
    }

    /// Invoked from `CommandVInterceptor`'s `CGEventTap` for raw `kCGEventGesture` (type 29).
    /// Returns `true` when the gesture occurred over HoldV's media preview and was consumed (swallowed).
    func handleCGEventGesture(_ cgEvent: CGEvent) -> Bool {
        guard let view = activeView,
              let window = view.window,
              window.isVisible,
              let screenRect = view.viewportScreenRect() else {
            return false
        }

        let screenPoint = NSEvent.mouseLocation
        guard NSMouseInRect(screenPoint, screenRect, false) else {
            return false
        }

        guard let nsEvent = NSEvent(cgEvent: cgEvent) else {
            return false
        }

        switch nsEvent.type {
        case .magnify:
            let localPoint = view.localSwiftUIPoint(fromScreen: screenPoint)
            let factor = max(0.5, 1.0 + nsEvent.magnification)
            view.transformModel?.applyContinuousZoom(multiplier: factor, anchorLocalPoint: localPoint)
            view.refreshCursorIfNeeded()
            return true

        case .smartMagnify:
            let localPoint = view.localSwiftUIPoint(fromScreen: screenPoint)
            view.transformModel?.toggleDoubleTapZoom(at: localPoint)
            view.refreshCursorIfNeeded()
            return true

        default:
            return false
        }
    }
}

/// Native AppKit interaction overlay for `ZoomableMediaStage`:
/// - `acceptsFirstMouse == true`: first click & drag pans immediately inside a non-activating `QuickPeekPanel`
/// - Native `NSCursor.openHand` / `NSCursor.closedHand` feedback while zoomed
/// - Smooth 1:1 mouse/trackpad drag-to-pan using screen coordinates (zero drift)
/// - Full mouse wheel zoom (standard wheel, Logitech/Mos smooth wheel, Magic Mouse) + `⌘/⌥+scroll` zoom
/// - Trackpad 2-finger pan when zoomed (with natural momentum) + 2-finger zoom at 100%
/// - Trackpad pinch (`.magnify`) & Smart Magnify (`.smartMagnify`) via `MediaGestureRouter` + local fallback
/// - Double-click toggles `100% ↔ 225%` at cursor without disrupting VisionKit Live Text at 100%
fileprivate final class NativeMediaInteractionNSView: NSView {
    private enum ScrollIntent {
        case zoom
        case pan
    }

    weak var transformModel: MediaViewportTransform?
    var enableDoubleClickZoomAt1x: Bool = true
    var onSingleTapAt1x: (() -> Void)? = nil

    private var localMonitor: Any?
    private var globalGestureFallbackMonitor: Any?
    private var activeScrollIntent: ScrollIntent? = nil
    private var isDraggingPan: Bool = false
    private var dragAnchorScreenPoint: NSPoint = .zero
    private var dragStartOffset: CGSize = .zero
    private var didMoveDuringMouseDown: Bool = false
    private var trackingAreaRef: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(point) else { return nil }
        // When zoomed (>100%), always intercept clicks/drags for immediate 1:1 panning & double-click reset.
        // At 100%, pass clicks straight through when Live Text selection should stay active underneath.
        if transformModel?.isZoomed == true {
            return self
        }
        if enableDoubleClickZoomAt1x || onSingleTapAt1x != nil {
            return self
        }
        return nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if transformModel?.isZoomed == true {
            addCursorRect(bounds, cursor: isDraggingPan ? .closedHand : .openHand)
        }
    }

    func refreshCursorIfNeeded() {
        window?.invalidateCursorRects(for: self)
        guard let screenRect = viewportScreenRect(),
              NSMouseInRect(NSEvent.mouseLocation, screenRect, false) else {
            return
        }
        if transformModel?.isZoomed == true {
            (isDraggingPan ? NSCursor.closedHand : NSCursor.openHand).set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        if transformModel?.isZoomed == true {
            NSCursor.openHand.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        if !isDraggingPan {
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let model = transformModel else { return }
        let localPoint = localSwiftUIPoint(fromWindowPoint: event.locationInWindow)

        if event.clickCount == 2 {
            if model.isZoomed {
                model.resetZoomOnly(animated: true)
                refreshCursorIfNeeded()
                return
            }
            if enableDoubleClickZoomAt1x {
                // If click 1 toggled video play/pause, revert it so double-click zooms smoothly without pausing
                if onSingleTapAt1x != nil {
                    onSingleTapAt1x?()
                }
                model.toggleDoubleTapZoom(at: localPoint)
                refreshCursorIfNeeded()
                return
            }
        }

        didMoveDuringMouseDown = false
        if model.isZoomed {
            isDraggingPan = true
            dragAnchorScreenPoint = NSEvent.mouseLocation
            dragStartOffset = model.offset
            NSCursor.closedHand.set()
        } else if event.clickCount == 1 {
            onSingleTapAt1x?()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDraggingPan, let model = transformModel, model.isZoomed else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - dragAnchorScreenPoint.x
        // macOS screen Y increases upward; SwiftUI offset.height increases downward
        let dy = -(current.y - dragAnchorScreenPoint.y)
        if abs(dx) > 1.5 || abs(dy) > 1.5 {
            didMoveDuringMouseDown = true
        }
        model.setPanOffset(CGSize(
            width: dragStartOffset.width + dx,
            height: dragStartOffset.height + dy
        ))
    }

    override func mouseUp(with event: NSEvent) {
        if isDraggingPan {
            isDraggingPan = false
            refreshCursorIfNeeded()
        }
    }

    override func magnify(with event: NSEvent) {
        guard let model = transformModel else { return }
        let localPoint = localSwiftUIPoint(fromWindowPoint: event.locationInWindow)
        let factor = max(0.5, 1.0 + event.magnification)
        model.applyContinuousZoom(multiplier: factor, anchorLocalPoint: localPoint)
        refreshCursorIfNeeded()
    }

    override func smartMagnify(with event: NSEvent) {
        guard let model = transformModel else { return }
        let localPoint = localSwiftUIPoint(fromWindowPoint: event.locationInWindow)
        model.toggleDoubleTapZoom(at: localPoint)
        refreshCursorIfNeeded()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            MediaGestureRouter.shared.register(self)
            installMonitorsIfNeeded()
        } else {
            MediaGestureRouter.shared.unregister(self)
            removeMonitors()
        }
    }

    deinit {
        MainActor.assumeIsolated {
            MediaGestureRouter.shared.unregister(self)
            removeMonitors()
        }
    }

    func viewportScreenRect() -> NSRect? {
        guard let window, window.isVisible, bounds.width > 1, bounds.height > 1 else { return nil }
        let winRect = convert(bounds, to: nil)
        return window.convertToScreen(winRect)
    }

    func localSwiftUIPoint(fromScreen screenPoint: NSPoint) -> CGPoint {
        guard let window else { return CGPoint(x: bounds.midX, y: bounds.midY) }
        let winPoint = window.convertPoint(fromScreen: screenPoint)
        return localSwiftUIPoint(fromWindowPoint: winPoint)
    }

    private func localSwiftUIPoint(fromWindowPoint winPoint: NSPoint) -> CGPoint {
        let viewPoint = convert(winPoint, from: nil)
        return CGPoint(x: viewPoint.x, y: bounds.height - viewPoint.y)
    }

    private func installMonitorsIfNeeded() {
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .smartMagnify, .scrollWheel]) { [weak self] event in
                guard let self else { return event }
                return self.handleLocalEvent(event)
            }
        }
        // Fallback when CommandVInterceptor CGEventTap is disabled (e.g. Cmd+V mode set to Disabled):
        // still allows trackpad pinch & Smart Magnify when hovering over Quick Peek.
        if globalGestureFallbackMonitor == nil {
            globalGestureFallbackMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.magnify, .smartMagnify]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self,
                          !MediaGestureRouter.shared.isCGEventTapHandlingGestures,
                          let screenRect = self.viewportScreenRect(),
                          NSMouseInRect(NSEvent.mouseLocation, screenRect, false) else {
                        return
                    }
                    let localPoint = self.localSwiftUIPoint(fromScreen: NSEvent.mouseLocation)
                    if event.type == .magnify {
                        let factor = max(0.5, 1.0 + event.magnification)
                        self.transformModel?.applyContinuousZoom(multiplier: factor, anchorLocalPoint: localPoint)
                        self.refreshCursorIfNeeded()
                    } else if event.type == .smartMagnify {
                        self.transformModel?.toggleDoubleTapZoom(at: localPoint)
                        self.refreshCursorIfNeeded()
                    }
                }
            }
        }
    }

    private func removeMonitors() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalGestureFallbackMonitor {
            NSEvent.removeMonitor(globalGestureFallbackMonitor)
            self.globalGestureFallbackMonitor = nil
        }
    }

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        guard let screenRect = viewportScreenRect(),
              let model = transformModel else {
            return event
        }
        let screenPoint = NSEvent.mouseLocation
        guard NSMouseInRect(screenPoint, screenRect, false) else {
            return event
        }

        let localPoint = localSwiftUIPoint(fromScreen: screenPoint)

        switch event.type {
        case .magnify:
            let factor = max(0.5, 1.0 + event.magnification)
            model.applyContinuousZoom(multiplier: factor, anchorLocalPoint: localPoint)
            refreshCursorIfNeeded()
            return nil

        case .smartMagnify:
            model.toggleDoubleTapZoom(at: localPoint)
            refreshCursorIfNeeded()
            return nil

        case .scrollWheel:
            handleScrollWheel(event, localPoint: localPoint, model: model)
            return nil

        default:
            return event
        }
    }

    private func handleScrollWheel(_ event: NSEvent, localPoint: CGPoint, model: MediaViewportTransform) {
        let isModifierZoom = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option)
        let isMouseWheel = !event.hasPreciseScrollingDeltas
            || (event.phase.isEmpty && event.momentumPhase.isEmpty)

        // 1. Direct mouse wheel zoom (standard wheel, Logitech/Mos smooth wheel) OR Cmd/Opt + Trackpad scroll
        if isModifierZoom || isMouseWheel {
            if !event.momentumPhase.isEmpty {
                return
            }
            let rawDelta: CGFloat = event.hasPreciseScrollingDeltas
                ? event.scrollingDeltaY * 0.014
                : event.scrollingDeltaY * 0.085
            // Wheel-up (push forward) always zooms IN regardless of macOS Natural Scrolling direction
            let normalizedDelta = event.isDirectionInvertedFromDevice ? -rawDelta : rawDelta
            guard abs(normalizedDelta) > 0.0004 else { return }
            let clampedStep = min(max(normalizedDelta, -0.35), 0.35)
            let factor = CGFloat(exp(Double(clampedStep)))
            model.applyContinuousZoom(multiplier: factor, anchorLocalPoint: localPoint)
            refreshCursorIfNeeded()
            return
        }

        // 2. Trackpad / Magic Mouse finger scroll:
        // Lock gesture intent on `.began` so zooming from 100% never flickers into panning mid-stroke.
        if event.phase.contains(.began) || (activeScrollIntent == nil && !event.phase.isEmpty) {
            activeScrollIntent = model.isZoomed ? .pan : .zoom
        }

        switch activeScrollIntent ?? (model.isZoomed ? .pan : .zoom) {
        case .pan:
            model.applyPanDelta(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY)

        case .zoom:
            // Ignore post-lift momentum for scroll-zoom so zoom stops cleanly right where you lift
            if event.momentumPhase.isEmpty {
                let rawDelta = event.scrollingDeltaY * 0.012
                let normalizedDelta = event.isDirectionInvertedFromDevice ? -rawDelta : rawDelta
                if abs(normalizedDelta) > 0.0004 {
                    let clampedStep = min(max(normalizedDelta, -0.30), 0.30)
                    let factor = CGFloat(exp(Double(clampedStep)))
                    model.applyContinuousZoom(multiplier: factor, anchorLocalPoint: localPoint)
                    refreshCursorIfNeeded()
                }
            }
        }

        if event.phase.contains(.cancelled)
            || event.momentumPhase.contains(.ended)
            || event.momentumPhase.contains(.cancelled)
            || (event.phase.contains(.ended) && event.momentumPhase.isEmpty && activeScrollIntent == .zoom) {
            activeScrollIntent = nil
        }
    }
}

private struct NativeMediaInteractionView: NSViewRepresentable {
    let transform: MediaViewportTransform
    let isZoomed: Bool
    let enableDoubleClickZoomAt1x: Bool
    let onSingleTapAt1x: (() -> Void)?

    func makeNSView(context: Context) -> NativeMediaInteractionNSView {
        let v = NativeMediaInteractionNSView()
        v.transformModel = transform
        v.enableDoubleClickZoomAt1x = enableDoubleClickZoomAt1x
        v.onSingleTapAt1x = onSingleTapAt1x
        return v
    }

    func updateNSView(_ nsView: NativeMediaInteractionNSView, context: Context) {
        nsView.transformModel = transform
        nsView.enableDoubleClickZoomAt1x = enableDoubleClickZoomAt1x
        nsView.onSingleTapAt1x = onSingleTapAt1x
        nsView.window?.invalidateCursorRects(for: nsView)
    }
}

/// Reusable zoomable & draggable media container with floating top-left zoom pill (`- 100% +` + optional rotate).
struct ZoomableMediaStage<Content: View>: View {
    let resetID: String
    var allowRotate: Bool = true
    var cornerRadius: CGFloat = 10
    var enableDoubleClickZoomAt1x: Bool = true
    var onSingleTapAt1x: (() -> Void)? = nil
    @ViewBuilder let content: (MediaViewportTransform) -> Content

    @State private var transform = MediaViewportTransform()
    @State private var isHovered: Bool = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                content(transform)
                    .frame(width: geo.size.width, height: geo.size.height)

                // Native AppKit first-mouse drag-pan, cursor (openHand/closedHand), double-click, pinch & scroll-wheel layer
                NativeMediaInteractionView(
                    transform: transform,
                    isZoomed: transform.isZoomed,
                    enableDoubleClickZoomAt1x: enableDoubleClickZoomAt1x,
                    onSingleTapAt1x: onSingleTapAt1x
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(alignment: .topLeading) {
                if isHovered || transform.isTransformed {
                    zoomControlPill
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.14), value: isHovered || transform.isTransformed)
            .onHover { hovering in
                isHovered = hovering
            }
            .onAppear {
                transform.viewportSize = geo.size
            }
            .onChange(of: geo.size) { _, newSize in
                transform.viewportSize = newSize
            }
            .onChange(of: resetID) { _, _ in
                transform.reset(animated: false)
            }
        }
    }

    private var zoomControlPill: some View {
        HStack(spacing: 2) {
            Button {
                transform.stepZoom(factor: 1.0 / 1.35)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white.opacity(transform.isZoomed ? 0.95 : 0.42))
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!transform.isZoomed)
            .help(L10n.pick(zh: "缩小", en: "Zoom Out"))

            Button {
                transform.reset(animated: true)
            } label: {
                Text(transform.percentText)
                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.95))
                    .frame(minWidth: 32)
                    .padding(.horizontal, 2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.pick(
                zh: "点击还原大小（双指捏合 / 滚轮缩放 / 拖拽平移）",
                en: "Reset zoom (pinch, scroll wheel to zoom, drag to pan)"
            ))

            Button {
                transform.stepZoom(factor: 1.35)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white.opacity(transform.scale < MediaViewportTransform.maxScale ? 0.95 : 0.42))
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(transform.scale >= MediaViewportTransform.maxScale)
            .help(L10n.pick(zh: "放大", en: "Zoom In"))

            if allowRotate {
                Rectangle()
                    .fill(Color.white.opacity(0.22))
                    .frame(width: 0.5, height: 11)
                    .padding(.horizontal, 1.5)

                Button {
                    transform.rotateClockwise()
                } label: {
                    Image(systemName: "rotate.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 20, height: 20)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.pick(zh: "顺时针旋转 90°", en: "Rotate 90°"))
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(.ultraThinMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
        .padding(7)
    }
}

// MARK: - Interactive Code View (Format / Minify + Fold / Unfold + Line Numbers)

/// High-craft interactive code inspector for Quick Peek:
/// - Toggle formatting (JSON pretty/minify, SQL, HTML/XML, CSS, JS/TS/Swift/Go/Rust/C++/Java, cURL/Shell, Python)
/// - Clickable per-block fold/unfold disclosure chevrons & Fold-All / Expand-All
/// - One-click "Paste Formatted" action when formatted view is active
/// - Line-numbered syntax highlighting computed off the main thread for locked 120Hz responsiveness
struct InteractiveCodeView: View {
    let appState: AppState
    let itemID: UUID
    let badge: String
    let tint: Color
    let language: CodeLanguage
    let rawSource: String
    var defaultPrettySource: String? = nil
    var metaLabel: String? = nil
    var isLog: Bool = false
    let isDark: Bool

    @State private var useFormatted: Bool = false
    @State private var foldedStartLines: Set<Int> = []
    @State private var highlightedLines: [AttributedString] = []
    @State private var regionsByStartLine: [Int: CodeFoldRegion] = [:]
    @State private var formattedCandidate: String? = nil
    @State private var minifiedJSONCandidate: String? = nil
    @State private var truncatedChars: Int = 0
    @State private var totalLineCount: Int = 1
    @State private var formatSweepToken: Int = 0

    nonisolated private static let maxPreviewChars = 8192

    private var activeSource: String {
        if language == .json {
            if useFormatted {
                return formattedCandidate ?? defaultPrettySource ?? rawSource
            }
            return minifiedJSONCandidate ?? rawSource
        }
        if useFormatted, let formattedCandidate {
            return formattedCandidate
        }
        return rawSource
    }

    private var canToggleFormat: Bool {
        if language == .json {
            let pretty = formattedCandidate ?? defaultPrettySource
            let compact = minifiedJSONCandidate ?? rawSource
            return pretty != nil && pretty != compact
        }
        return formattedCandidate != nil
    }

    private var activeDiffersFromRaw: Bool {
        activeSource != rawSource
    }

    private var hasFoldableRegions: Bool {
        !regionsByStartLine.isEmpty
    }

    private var allTopLevelFolded: Bool {
        let topStarts = topLevelRegionStarts
        return !topStarts.isEmpty && topStarts.isSubset(of: foldedStartLines)
    }

    private var topLevelRegionStarts: Set<Int> {
        let sorted = regionsByStartLine.values.sorted { $0.startLine < $1.startLine }
        var roots: Set<Int> = []
        var coverEnd = -1
        for region in sorted {
            if region.startLine > coverEnd {
                roots.insert(region.startLine)
                coverEnd = region.endLine
            }
        }
        return roots
    }

    var body: some View {
        let _ = appState.languageRevision
        let lineCount = max(highlightedLines.count, 1)
        let visibleIndices = CodeFoldAnalyzer.visibleLines(
            totalLines: highlightedLines.count,
            regionsByStartLine: regionsByStartLine,
            foldedStartLines: foldedStartLines
        )

        VStack(alignment: .leading, spacing: 7) {
            headerToolbar

            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 4) {
                    if !highlightedLines.isEmpty {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(visibleIndices, id: \.self) { lineIdx in
                                codeLineRow(lineIdx: lineIdx, totalLines: lineCount)
                            }
                        }
                    } else {
                        Text(activeSource.prefix(2048))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.primary.opacity(0.9))
                            .lineSpacing(3.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if truncatedChars > 0 {
                        Text(L10n.pick(
                            zh: "… 还有 \(truncatedChars) 字符（粘贴时保持完整内容）",
                            en: "… \(truncatedChars) more chars (full content pasted)"
                        ))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary.opacity(0.68))
                        .padding(.leading, 36)
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .background(
                Color.primary.opacity(isDark ? 0.065 : 0.035),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                LuminousSurfaceSweepOverlay(
                    triggerToken: formatSweepToken,
                    direction: .leftToRight,
                    tint: HoldVTheme.cobalt,
                    secondaryTint: Color(red: 0.22, green: 0.78, blue: 1.0),
                    cornerRadius: 10,
                    duration: 0.44,
                    playOnAppear: false
                )
            }
        }
        .task(id: "\(itemID.uuidString)-\(rawSource.hashValue)-\(language.rawValue)") {
            foldedStartLines = []
            let raw = rawSource
            let lang = language
            let presetPretty = defaultPrettySource
            let computed = await Task.detached(priority: .userInitiated) { () -> (formatted: String?, minified: String?) in
                if lang == .json {
                    let pretty = presetPretty ?? CodeFormatter.format(raw, language: .json)
                    let min = CodeFormatter.minifyJSON(raw)
                    return (pretty, min)
                }
                return (CodeFormatter.format(raw, language: lang), nil)
            }.value
            guard !Task.isCancelled else { return }
            formattedCandidate = computed.formatted
            minifiedJSONCandidate = computed.minified
            // Default JSON to pretty-formatted view; keep other languages raw unless user toggles Format
            useFormatted = (lang == .json && computed.formatted != nil)
        }
        .task(id: "\(itemID.uuidString)-\(useFormatted)-\(isDark)-\(formattedCandidate?.count ?? 0)-\(appState.languageRevision)") {
            foldedStartLines = []
            let source = activeSource
            let lang = language
            let dark = isDark
            let logMode = isLog
            let prepared = await Task.detached(priority: .userInitiated) {
                () -> (lines: [AttributedString], regions: [Int: CodeFoldRegion], truncated: Int, totalLines: Int) in
                let totalLines = max(1, source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count)
                let slice: String
                let rem: Int
                if source.count <= InteractiveCodeView.maxPreviewChars {
                    slice = source
                    rem = 0
                } else {
                    let end = source.index(source.startIndex, offsetBy: InteractiveCodeView.maxPreviewChars)
                    slice = String(source[..<end])
                    rem = source.count - InteractiveCodeView.maxPreviewChars
                }
                let lines = CodeSyntaxHighlighter.highlightLines(slice, language: lang, isDark: dark, isLog: logMode)
                let regions = logMode ? [] : CodeFoldAnalyzer.analyzeRegions(in: slice, language: lang)
                let map = Dictionary(uniqueKeysWithValues: regions.map { ($0.startLine, $0) })
                return (lines, map, rem, totalLines)
            }.value
            guard !Task.isCancelled else { return }
            highlightedLines = prepared.lines
            regionsByStartLine = prepared.regions
            truncatedChars = prepared.truncated
            totalLineCount = prepared.totalLines
        }
    }

    private var headerToolbar: some View {
        HStack(spacing: 5) {
            Text(badge)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint == .secondary ? Color.secondary : tint)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background((tint == .secondary ? Color.primary : tint).opacity(0.12), in: Capsule())

            if canToggleFormat {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        useFormatted.toggle()
                    }
                    formatSweepToken &+= 1
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: useFormatted ? "text.alignleft" : "wand.and.stars")
                            .font(.system(size: 9, weight: .semibold))
                        Text(formatToggleTitle)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(useFormatted ? Color.accentColor : Color.secondary.opacity(0.88))
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(
                        (useFormatted ? Color.accentColor : Color.primary).opacity(useFormatted ? 0.14 : (isDark ? 0.09 : 0.055)),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .help(L10n.pick(
                    zh: "切换格式化 / 原始样式",
                    en: "Toggle formatted / raw view"
                ))
            }

            if activeDiffersFromRaw {
                Button {
                    appState.pasteCustomText(
                        activeSource,
                        label: useFormatted
                            ? L10n.pick(zh: "格式化代码", en: "Formatted Code")
                            : L10n.pick(zh: "压缩 JSON", en: "Minified JSON")
                    )
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 9, weight: .semibold))
                        Text(L10n.pick(zh: "粘贴此版", en: "Paste"))
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }

            Spacer(minLength: 2)

            if hasFoldableRegions {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        if allTopLevelFolded {
                            foldedStartLines.removeAll()
                        } else {
                            foldedStartLines = topLevelRegionStarts
                        }
                    }
                } label: {
                    HStack(spacing: 2.5) {
                        Image(systemName: allTopLevelFolded ? "chevron.down.square" : "chevron.right.square")
                            .font(.system(size: 10, weight: .medium))
                        Text(
                            allTopLevelFolded
                                ? L10n.pick(zh: "展开", en: "Expand")
                                : L10n.pick(zh: "折叠", en: "Fold")
                        )
                        .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(foldedStartLines.isEmpty ? Color.secondary.opacity(0.82) : Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(
                        Color.primary.opacity(isDark ? 0.08 : 0.05),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .help(L10n.pick(
                    zh: "一键折叠或展开代码块",
                    en: "Fold or expand all code blocks"
                ))
            }

            Text(metaLabel ?? L10n.lineCount(totalLineCount))
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary.opacity(0.76))
                .lineLimit(1)
        }
    }

    private var formatToggleTitle: String {
        if language == .json {
            return useFormatted
                ? L10n.pick(zh: "已格式化", en: "Pretty")
                : L10n.pick(zh: "单行", en: "Compact")
        }
        return useFormatted
            ? L10n.pick(zh: "已格式化", en: "Formatted")
            : L10n.pick(zh: "格式化", en: "Format")
    }

    @ViewBuilder
    private func codeLineRow(lineIdx: Int, totalLines: Int) -> some View {
        let region = regionsByStartLine[lineIdx]
        let isFolded = region != nil && foldedStartLines.contains(lineIdx)
        let gutterDigits = totalLines >= 100 ? 26.0 : 20.0

        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("\(lineIdx + 1)")
                .font(.system(size: 9.5, design: .monospaced).monospacedDigit())
                .foregroundStyle(.secondary.opacity(0.40))
                .frame(width: gutterDigits, alignment: .trailing)
                .padding(.trailing, 4)

            if region != nil {
                Button {
                    withAnimation(.easeOut(duration: 0.12)) {
                        if isFolded {
                            foldedStartLines.remove(lineIdx)
                        } else {
                            foldedStartLines.insert(lineIdx)
                        }
                    }
                } label: {
                    Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(isFolded ? Color.accentColor : Color.secondary.opacity(0.62))
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Color.clear
                    .frame(width: 14, height: 1)
            }

            if lineIdx < highlightedLines.count {
                Text(highlightedLines[lineIdx])
                    .font(.system(size: 11.5, design: .monospaced))
                    .fixedSize(horizontal: true, vertical: false)
            }

            if isFolded, let region {
                Button {
                    withAnimation(.easeOut(duration: 0.12)) {
                        _ = foldedStartLines.remove(lineIdx)
                    }
                } label: {
                    Text(region.summary)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 0.5)
                        .background(Color.accentColor.opacity(isDark ? 0.20 : 0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.leading, 5)
            }
        }
    }
}

// MARK: - Base64 / Data-URI / SVG Image Preview Stage (Toggle Image ↔ Source + Convert to Image)

struct Base64ImagePreviewStage: View {
    let appState: AppState
    let itemID: UUID
    let payload: InlineImagePreviewPayload
    let rawText: String
    let isDark: Bool

    @State private var showAsImage: Bool = true

    private var sourceTitle: String {
        switch payload.sourceKind {
        case .inlineSVG:
            return "SVG"
        case .dataURI:
            return "Data-URI · \(payload.formatName)"
        case .rawBase64:
            return "Base64 · \(payload.formatName)"
        }
    }

    private var dimensionMeta: String {
        var parts: [String] = []
        if payload.pixelWidth > 0 && payload.pixelHeight > 0 {
            parts.append("\(payload.pixelWidth)×\(payload.pixelHeight)")
        }
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(payload.rawData.count), countStyle: .file))
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let _ = appState.languageRevision

        VStack(alignment: .leading, spacing: 8) {
            // Header: format pill + dimensions + Image / Text toggle
            HStack(spacing: 6) {
                Text(sourceTitle)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(payload.isSVG ? Color.pink : Color.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background((payload.isSVG ? Color.pink : Color.accentColor).opacity(0.13), in: Capsule())

                Text(dimensionMeta)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary.opacity(0.76))
                    .lineLimit(1)

                Spacer(minLength: 4)

                // Segmented Image ↔ Raw toggle
                HStack(spacing: 1) {
                    modeToggleButton(
                        title: L10n.pick(zh: "图片", en: "Image"),
                        active: showAsImage
                    ) {
                        withAnimation(.easeOut(duration: 0.14)) { showAsImage = true }
                    }
                    modeToggleButton(
                        title: payload.isSVG
                            ? L10n.pick(zh: "源码", en: "SVG")
                            : L10n.pick(zh: "原文", en: "Text"),
                        active: !showAsImage
                    ) {
                        withAnimation(.easeOut(duration: 0.14)) { showAsImage = false }
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
            }

            // Stage: Zoomable/pannable decoded image OR raw Base64 / foldable SVG code
            if showAsImage {
                ZoomableMediaStage(
                    resetID: "b64-\(itemID.uuidString)",
                    allowRotate: true,
                    cornerRadius: 10,
                    enableDoubleClickZoomAt1x: true
                ) { transform in
                    ZStack {
                        CheckerboardBackdrop(tileSize: 8)
                        Image(nsImage: payload.image)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .rotationEffect(.degrees(Double(transform.quarterTurns) * 90.0))
                            .scaleEffect(transform.scale)
                            .offset(transform.offset)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if payload.isSVG {
                InteractiveCodeView(
                    appState: appState,
                    itemID: itemID,
                    badge: "SVG",
                    tint: .pink,
                    language: .xml,
                    rawSource: rawText,
                    isDark: isDark
                )
            } else {
                ScrollView {
                    Text(rawText.prefix(4096))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.86))
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                }
                .background(
                    Color.primary.opacity(isDark ? 0.065 : 0.035),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            }

            // Bottom action bar: Convert to real image / Save PNG / Copy raw text
            HStack(spacing: 6) {
                Button {
                    appState.pasteConvertedImage(
                        data: payload.rawData,
                        isSVG: payload.isSVG,
                        label: payload.formatName
                    )
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "photo.badge.checkmark")
                            .font(.system(size: 10, weight: .semibold))
                        Text(
                            appState.preferences.autoPasteOnSelect
                                ? L10n.pick(zh: "转为图片并粘贴", en: "Convert & Paste Image")
                                : L10n.pick(zh: "转为图片复制", en: "Copy as Image")
                        )
                        .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    appState.saveConvertedImageToDesktop(
                        data: payload.rawData,
                        isSVG: payload.isSVG,
                        fileExtension: payload.fileExtension
                    )
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 9.5, weight: .medium))
                        Text(L10n.pick(zh: "存为图片", en: "Save"))
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.primary.opacity(0.86))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(isDark ? 0.10 : 0.06), in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                Button {
                    appState.pasteCustomText(
                        rawText,
                        label: payload.isSVG ? "SVG" : "Base64"
                    )
                } label: {
                    Text(L10n.pick(zh: "用原文", en: "Use Text"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary.opacity(0.88))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(isDark ? 0.07 : 0.04), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .onChange(of: itemID) { _, _ in
            showAsImage = true
        }
    }

    private func modeToggleButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Color.primary : Color.secondary.opacity(0.8))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    active
                        ? (isDark ? Color.white.opacity(0.16) : Color.white.opacity(0.85))
                        : Color.clear,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }
}
