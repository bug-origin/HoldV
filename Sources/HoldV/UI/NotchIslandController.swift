import AppKit
import HoldVCore
import Observation
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Dynamic Island State Model (Content State Only — Zero Layout Churn During 120Hz Morph!)

enum NotchIslandPhase: Equatable {
    case hidden
    case inhaling
    case dragCatch
    case expanded
}

enum NotchIslandFilter: Int, CaseIterable, Identifiable {
    case all = 0
    case media
    case pinned

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .all: L10n.pick(zh: "全部", en: "All", ja: "すべて", ko: "전체", es: "Todo")
        case .media: L10n.pick(zh: "图片", en: "Media", ja: "画像", ko: "이미지", es: "Fotos")
        case .pinned: L10n.pick(zh: "置顶", en: "Pinned", ja: "固定", ko: "고정", es: "Fijos")
        }
    }

    func matches(_ item: ClipboardItem) -> Bool {
        switch self {
        case .all:
            return true
        case .pinned:
            return item.isPinned
        case .media:
            if item.kind == .image || item.kind == .color { return true }
            if item.kind == .file, item.filePaths.count == 1, let p = item.filePaths.first {
                let ext = URL(fileURLWithPath: p).pathExtension.lowercased()
                return ClipboardItem.imageFileExtensions.contains(ext) || ClipboardItem.videoFileExtensions.contains(ext)
            }
            return item.plainText.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("data:image/")
        }
    }
}

@Observable
final class NotchIslandContentModel {
    var hasPhysicalNotch: Bool = false
    var notchWidth: CGFloat = 196
    var notchHeight: CGFloat = 34

    // Inhale copy confirmation
    var inhaledItem: ClipboardItem? = nil
    var inhaleBadgeLabel: String = ""

    // Drop catch state
    var isDropTargeted: Bool = false
    var didJustCatchDrop: Bool = false

    // Expanded deck filter, hover & inline morphing search
    var activeFilter: NotchIslandFilter = .all
    var hoveredItemID: UUID? = nil
    var isSearchExpanded: Bool = false
    var isSearchFocused: Bool = false
    var searchQuery: String = ""
    var searchFocusRequestID: Int = 0
}

// MARK: - Borderless Non-Activating Top-Edge Dynamic Island Panel

private final class NotchIslandPanel: NSPanel {
    /// Dynamically enabled ONLY while the user is actively typing in the inline Dynamic Island search bar
    /// so hovering/clicking/dragging cards NEVER steals key window focus from the active app!
    var allowKeyFocus: Bool = false
    override var canBecomeKey: Bool { allowKeyFocus }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) {}
}

// MARK: - 120Hz CADisplayLink GPU Dynamic Island Stage (Zero SwiftUI Relayout, Symmetrical Center Bloom!)

private final class NotchPassThroughNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class NotchTransformWrapperNSView: NSView {
    override var isFlipped: Bool { false }
}

private final class NotchIslandStageNSView: NSView {
    static let stageWidth: CGFloat = 660
    static let stageHeight: CGFloat = 224

    // Fixed, pre-laid-out content sizes (never resized during 120Hz spring morph!)
    static let expandedWidth: CGFloat = 592
    static let expandedContentBelowNotch: CGFloat = 122
    static let expandedNonNotchHeight: CGFloat = 148
    static let dragCatchWidth: CGFloat = 348
    static let dragCatchBelowNotch: CGFloat = 66
    static let dragCatchNonNotchHeight: CGFloat = 86

    // Dedicated AppKit view layers guarantee strict deterministic Z-order + Retina contentsScale!
    private let backdropView = NotchPassThroughNSView()
    private let shadowLayer = CAShapeLayer()
    private let bodyFillLayer = CAShapeLayer()
    private let contentContainer = NSView()
    private let contentMaskLayer = CAShapeLayer()
    private let rimOverlayView = NotchPassThroughNSView()
    private let rimStrokeLayer = CAShapeLayer()

    // Unflipped plain wrappers guarantee anchorPoint=(0,0) & prevent NSHostingView from resetting CATransform3D!
    private let inhaleWrapper = NotchTransformWrapperNSView()
    private let dropCatchWrapper = NotchTransformWrapperNSView()
    private let expandedWrapper = NotchTransformWrapperNSView()

    // Pre-hosted fixed-frame SwiftUI content views (zero layout churn!)
    private let inhaleHost: NSHostingView<NotchInhaleContentView>
    private let dropCatchHost: NSHostingView<NotchDropCatchContentView>
    private let expandedHost: NSHostingView<NotchExpandedDeckView>
    private let dropReceiverView = NotchDropCatchNSView(frame: .zero)

    private let contentModel: NotchIslandContentModel

    // 120Hz Independent X/Y/Corner Spring Physics State (true liquid-mercury Dynamic Island!)
    private var phase: NotchIslandPhase = .hidden
    private var isFastClosing: Bool = false
    private var isInhaleSuctionActive: Bool = false
    private var hasPhysicalNotch: Bool = false
    private var notchWidth: Double = 196
    private var notchHeight: Double = 34

    private var curW: Double = 196
    private var curH: Double = 34
    private var curEar: Double = 0
    private var curBotR: Double = 10
    private var curTopGap: Double = 0
    private var curIslandAlpha: Double = 0
    private var curShadowAlpha: Double = 0
    private var curRimAlpha: Double = 0

    private var velW: Double = 0
    private var velH: Double = 0
    private var velEar: Double = 0
    private var velBotR: Double = 0
    private var velTopGap: Double = 0

    // Per-content GPU reveal progress (0...1, morph-coupled to the black OLED silhouette!)
    private var curInhaleAlpha: Double = 0
    private var curInhaleSuction: Double = 0
    private var curDropAlpha: Double = 0
    private var curExpandedAlpha: Double = 0

    private var displayLink: CADisplayLink?
    private var lastFrameTime: CFTimeInterval = 0
    private var onHiddenSettled: (() -> Void)?

    override var isFlipped: Bool { false }

    var currentVisualBoundsInView: CGRect {
        let cx = Double(bounds.width) * 0.5
        let topY = Double(bounds.height) - curTopGap
        return CGRect(
            x: cx - curW * 0.5 - curEar,
            y: topY - curH,
            width: curW + curEar * 2,
            height: curH
        )
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        guard currentVisualBoundsInView.insetBy(dx: -4, dy: -4).contains(localPoint) else {
            return nil
        }
        return super.hitTest(point)
    }

    static func expandedSearchWidth(hasPhysicalNotch: Bool, notchWidth: CGFloat) -> CGFloat {
        if hasPhysicalNotch {
            let rightWingBudget = (expandedWidth - 36 - notchWidth) * 0.5
            return min(176, max(136, floor(rightWingBudget - 2)))
        }
        return 224
    }

    func isWindowPointInsideSearchPill(_ windowPoint: NSPoint) -> Bool {
        let localPoint = convert(windowPoint, from: nil)
        let searchW = Self.expandedSearchWidth(
            hasPhysicalNotch: hasPhysicalNotch,
            notchWidth: CGFloat(notchWidth)
        )
        let headerH: CGFloat = hasPhysicalNotch ? CGFloat(notchHeight) : 32
        let topInset: CGFloat = hasPhysicalNotch ? 2 : 6
        let expFrame = expandedWrapper.frame
        let pillRect = NSRect(
            x: expFrame.maxX - 18 - searchW,
            y: expFrame.maxY - topInset - headerH,
            width: searchW,
            height: headerH
        ).insetBy(dx: -6, dy: -6)
        return pillRect.contains(localPoint)
    }

    init(
        appState: AppState,
        contentModel: NotchIslandContentModel,
        onCommitItem: @escaping (ClipboardItem, PasteMode) -> Void,
        onDragCardBegan: @escaping () -> Void,
        onDragCardFinished: @escaping (RowDragCompletion) -> Void,
        onExpandSearch: @escaping () -> Void,
        onSearchFocusChanged: @escaping (Bool) -> Void,
        onRequestKeyWindow: @escaping () -> Void,
        onSubmitSearch: @escaping (Bool) -> Void,
        onCancelSearch: @escaping () -> Void,
        onTargetingChanged: @escaping (Bool) -> Void,
        onDropPayload: @escaping (CapturedPayload) -> Void
    ) {
        self.contentModel = contentModel
        self.inhaleHost = NSHostingView(rootView: NotchInhaleContentView(appState: appState, model: contentModel))
        self.dropCatchHost = NSHostingView(rootView: NotchDropCatchContentView(model: contentModel))
        self.expandedHost = NSHostingView(
            rootView: NotchExpandedDeckView(
                appState: appState,
                model: contentModel,
                onCommitItem: onCommitItem,
                onDragCardBegan: onDragCardBegan,
                onDragCardFinished: onDragCardFinished,
                onExpandSearch: onExpandSearch,
                onSearchFocusChanged: onSearchFocusChanged,
                onRequestKeyWindow: onRequestKeyWindow,
                onSubmitSearch: onSubmitSearch,
                onCancelSearch: onCancelSearch
            )
        )

        super.init(frame: NSRect(x: 0, y: 0, width: Self.stageWidth, height: Self.stageHeight))
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        // 1. Backdrop view: Soft OLED ambient shadow + pure OLED-black hardware body
        backdropView.frame = bounds
        backdropView.wantsLayer = true
        backdropView.layer?.backgroundColor = NSColor.clear.cgColor
        backdropView.layer?.masksToBounds = false
        addSubview(backdropView)

        shadowLayer.fillColor = NSColor.black.cgColor
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOffset = CGSize(width: 0, height: -9)
        shadowLayer.shadowRadius = 18
        shadowLayer.shadowOpacity = 0
        shadowLayer.opacity = 0
        backdropView.layer?.addSublayer(shadowLayer)

        bodyFillLayer.fillColor = NSColor.black.cgColor
        bodyFillLayer.opacity = 0
        backdropView.layer?.addSublayer(bodyFillLayer)

        // 2. Content container strictly clipped by the live 120Hz symmetrical Bezier silhouette mask!
        contentContainer.frame = bounds
        contentContainer.wantsLayer = true
        contentContainer.layer?.backgroundColor = NSColor.clear.cgColor
        contentMaskLayer.fillColor = NSColor.white.cgColor
        contentContainer.layer?.mask = contentMaskLayer
        addSubview(contentContainer)

        let pairs: [(NotchTransformWrapperNSView, NSView)] = [
            (inhaleWrapper, inhaleHost),
            (dropCatchWrapper, dropCatchHost),
            (expandedWrapper, expandedHost),
        ]
        for (wrapper, host) in pairs {
            wrapper.wantsLayer = true
            wrapper.layer?.backgroundColor = NSColor.clear.cgColor
            wrapper.isHidden = true
            host.wantsLayer = true
            host.layer?.backgroundColor = NSColor.clear.cgColor
            host.autoresizingMask = [.width, .height]
            wrapper.addSubview(host)
            contentContainer.addSubview(wrapper)
        }

        // 3. Native AppKit drop receiver for drag-into-notch
        dropReceiverView.onTargetingChanged = { [weak self] targeted in
            onTargetingChanged(targeted)
            self?.refreshRimAccent(dropTargeted: targeted)
        }
        dropReceiverView.onDropPayload = onDropPayload
        dropReceiverView.isHidden = true
        contentContainer.addSubview(dropReceiverView)

        // 4. Delicate top-level specular glass rim stroke (pass-through hitTest, open top edge on notch!)
        rimOverlayView.frame = bounds
        rimOverlayView.wantsLayer = true
        rimOverlayView.layer?.backgroundColor = NSColor.clear.cgColor
        rimOverlayView.layer?.masksToBounds = false
        addSubview(rimOverlayView)

        rimStrokeLayer.fillColor = NSColor.clear.cgColor
        rimStrokeLayer.strokeColor = NSColor.white.withAlphaComponent(0.15).cgColor
        rimStrokeLayer.lineWidth = 0.85
        rimStrokeLayer.lineCap = .round
        rimStrokeLayer.lineJoin = .round
        rimStrokeLayer.opacity = 0
        rimOverlayView.layer?.addSublayer(rimStrokeLayer)

        updateBackingScale(NSScreen.main?.backingScaleFactor ?? 2.0)
        layoutFixedContentHosts()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            stopDisplayLink()
        } else if let scale = newWindow?.backingScaleFactor {
            updateBackingScale(scale)
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let scale = window?.backingScaleFactor {
            updateBackingScale(scale)
        }
    }

    func updateBackingScale(_ scale: CGFloat) {
        let s = max(scale, 1.0)
        shadowLayer.contentsScale = s
        bodyFillLayer.contentsScale = s
        contentMaskLayer.contentsScale = s
        rimStrokeLayer.contentsScale = s
    }

    func updateHardwareGeometry(hasPhysicalNotch: Bool, notchWidth: CGFloat, notchHeight: CGFloat, backingScale: CGFloat) {
        self.hasPhysicalNotch = hasPhysicalNotch
        self.notchWidth = Double(notchWidth)
        self.notchHeight = Double(notchHeight)
        contentModel.hasPhysicalNotch = hasPhysicalNotch
        contentModel.notchWidth = notchWidth
        contentModel.notchHeight = notchHeight
        updateBackingScale(backingScale)

        layoutFixedContentHosts()

        // If currently resting hidden, snap resting coordinates cleanly to the new display's exact notch
        if phase == .hidden && displayLink == nil {
            snapToPhase(.hidden)
        }
    }

    /// Pre-positions each mode's SwiftUI content at its EXACT final centered frame ONCE
    /// so zero SwiftUI relayout ever happens during 120Hz spring opening or closing!
    private func layoutFixedContentHosts() {
        let cx = bounds.width * 0.5
        let topY = bounds.height - (hasPhysicalNotch ? 0 : 8)

        let inhaleW: CGFloat = hasPhysicalNotch ? CGFloat(notchWidth + 136) : 244
        let inhaleH: CGFloat = hasPhysicalNotch ? CGFloat(max(notchHeight + 4, 38)) : 38
        setWrapperFrameIfNeeded(inhaleWrapper, host: inhaleHost, frame: NSRect(x: cx - inhaleW * 0.5, y: topY - inhaleH, width: inhaleW, height: inhaleH))

        let dropW = Self.dragCatchWidth
        let dropH = hasPhysicalNotch ? (CGFloat(notchHeight) + Self.dragCatchBelowNotch) : Self.dragCatchNonNotchHeight
        let dropFrame = NSRect(x: cx - dropW * 0.5, y: topY - dropH, width: dropW, height: dropH)
        setWrapperFrameIfNeeded(dropCatchWrapper, host: dropCatchHost, frame: dropFrame)
        if dropReceiverView.frame != dropFrame {
            dropReceiverView.frame = dropFrame
        }

        let expW = Self.expandedWidth
        let expH = hasPhysicalNotch ? (CGFloat(notchHeight) + Self.expandedContentBelowNotch) : Self.expandedNonNotchHeight
        setWrapperFrameIfNeeded(expandedWrapper, host: expandedHost, frame: NSRect(x: cx - expW * 0.5, y: topY - expH, width: expW, height: expH))
    }

    private func setWrapperFrameIfNeeded(_ wrapper: NotchTransformWrapperNSView, host: NSView, frame: NSRect) {
        guard wrapper.frame != frame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wrapper.layer?.transform = CATransform3DIdentity
        wrapper.frame = frame
        host.frame = wrapper.bounds
        host.layoutSubtreeIfNeeded()
        CATransaction.commit()
    }

    func snapToPhase(_ targetPhase: NotchIslandPhase) {
        phase = targetPhase
        isFastClosing = false
        isInhaleSuctionActive = false
        onHiddenSettled = nil
        let target = targetGeometry(for: targetPhase)
        curW = target.w
        curH = target.h
        curEar = target.ear
        curBotR = target.botR
        curTopGap = target.topGap
        curIslandAlpha = target.islandAlpha
        curShadowAlpha = target.shadowAlpha
        curRimAlpha = target.rimAlpha
        velW = 0; velH = 0; velEar = 0; velBotR = 0; velTopGap = 0

        curInhaleAlpha = (targetPhase == .inhaling) ? 1 : 0
        curInhaleSuction = 0
        curDropAlpha = (targetPhase == .dragCatch) ? 1 : 0
        curExpandedAlpha = (targetPhase == .expanded) ? 1 : 0

        applyCurrentLayers()
        stopDisplayLink()
    }

    func animateTo(phase nextPhase: NotchIslandPhase, fastClose: Bool = false, onHiddenSettled: (() -> Void)? = nil) {
        let wasHidden = (phase == .hidden && displayLink == nil)
        self.phase = nextPhase
        self.isFastClosing = (nextPhase == .hidden) && fastClose
        self.onHiddenSettled = (nextPhase == .hidden) ? onHiddenSettled : nil
        if nextPhase != .inhaling {
            isInhaleSuctionActive = false
        }

        // If waking from idle hidden state, guarantee Frame 0 starts EXACTLY at the hardware notch center!
        if wasHidden && nextPhase != .hidden {
            let rest = targetGeometry(for: .hidden)
            curW = rest.w
            curH = rest.h
            curEar = rest.ear
            curBotR = rest.botR
            curTopGap = rest.topGap
            curIslandAlpha = hasPhysicalNotch ? 1.0 : 0.0
            curShadowAlpha = 0
            curRimAlpha = 0
            velW = 0; velH = 0; velEar = 0; velBotR = 0; velTopGap = 0
            curInhaleAlpha = 0
            curInhaleSuction = 0
            curDropAlpha = 0
            curExpandedAlpha = 0
            applyCurrentLayers()
        }

        // Crisp initial impulse so the liquid rubber bloom starts smoothly on Frame 1
        if nextPhase == .expanded {
            velW = max(velW, 210)
            velH = max(velH, 90)
        } else if nextPhase == .inhaling {
            velW = max(velW, 175)
        }

        dropReceiverView.isHidden = (nextPhase != .dragCatch)
        refreshRimAccent(dropTargeted: contentModel.isDropTargeted && nextPhase == .dragCatch)

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            snapToPhase(nextPhase)
            if nextPhase == .hidden {
                onHiddenSettled?()
            }
            return
        }

        startDisplayLinkIfNeeded()
    }

    /// Subtle elastic impulse when pressing `⌘C` rapidly while already inhaling.
    func triggerInhaleElasticBump() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        isInhaleSuctionActive = false
        velW += 360
        velH += 95
        startDisplayLinkIfNeeded()
    }

    /// Smoothly begins magnetic suction inward of the inhale wings right before retracting into the notch.
    func beginInhaleSuction() {
        isInhaleSuctionActive = true
        velW = min(velW, -140)
        startDisplayLinkIfNeeded()
    }

    private func refreshRimAccent(dropTargeted: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if dropTargeted {
            rimStrokeLayer.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
            rimStrokeLayer.lineWidth = 1.4
        } else {
            rimStrokeLayer.strokeColor = NSColor.white.withAlphaComponent(0.15).cgColor
            rimStrokeLayer.lineWidth = 0.85
        }
        CATransaction.commit()
    }

    // MARK: - Target Geometry per Phase

    private struct IslandGeometry {
        let w: Double
        let h: Double
        let ear: Double
        let botR: Double
        let topGap: Double
        let islandAlpha: Double
        let shadowAlpha: Double
        let rimAlpha: Double
    }

    private func targetGeometry(for targetPhase: NotchIslandPhase) -> IslandGeometry {
        if hasPhysicalNotch {
            switch targetPhase {
            case .hidden:
                return IslandGeometry(
                    w: notchWidth,
                    h: notchHeight,
                    ear: 0,
                    botR: 10,
                    topGap: 0,
                    islandAlpha: 1.0,
                    shadowAlpha: 0.0,
                    rimAlpha: 0.0
                )
            case .inhaling:
                let extraW: Double = isInhaleSuctionActive ? 104 : 136
                return IslandGeometry(
                    w: notchWidth + extraW,
                    h: max(notchHeight + (isInhaleSuctionActive ? 2 : 4), 38),
                    ear: isInhaleSuctionActive ? 8 : 11,
                    botR: 15,
                    topGap: 0,
                    islandAlpha: 1.0,
                    shadowAlpha: isInhaleSuctionActive ? 0.20 : 0.34,
                    rimAlpha: isInhaleSuctionActive ? 0.45 : 0.78
                )
            case .dragCatch:
                return IslandGeometry(
                    w: Double(Self.dragCatchWidth),
                    h: notchHeight + Double(Self.dragCatchBelowNotch),
                    ear: 14,
                    botR: 22,
                    topGap: 0,
                    islandAlpha: 1.0,
                    shadowAlpha: 0.44,
                    rimAlpha: 1.0
                )
            case .expanded:
                return IslandGeometry(
                    w: Double(Self.expandedWidth),
                    h: notchHeight + Double(Self.expandedContentBelowNotch),
                    ear: 16,
                    botR: 26,
                    topGap: 0,
                    islandAlpha: 1.0,
                    shadowAlpha: 0.50,
                    rimAlpha: 0.90
                )
            }
        } else {
            // Non-Notch / External Monitor: Authentic iPhone Dynamic Island pill emerging right out of top-center bezel!
            switch targetPhase {
            case .hidden:
                return IslandGeometry(
                    w: 92,
                    h: 16,
                    ear: 0,
                    botR: 8,
                    topGap: 2,
                    islandAlpha: 0.0,
                    shadowAlpha: 0.0,
                    rimAlpha: 0.0
                )
            case .inhaling:
                return IslandGeometry(
                    w: isInhaleSuctionActive ? 212 : 244,
                    h: 38,
                    ear: 0,
                    botR: 19,
                    topGap: 8,
                    islandAlpha: 1.0,
                    shadowAlpha: 0.38,
                    rimAlpha: 0.90
                )
            case .dragCatch:
                return IslandGeometry(
                    w: Double(Self.dragCatchWidth),
                    h: Double(Self.dragCatchNonNotchHeight),
                    ear: 0,
                    botR: 22,
                    topGap: 8,
                    islandAlpha: 1.0,
                    shadowAlpha: 0.46,
                    rimAlpha: 1.0
                )
            case .expanded:
                return IslandGeometry(
                    w: Double(Self.expandedWidth),
                    h: Double(Self.expandedNonNotchHeight),
                    ear: 0,
                    botR: 26,
                    topGap: 8,
                    islandAlpha: 1.0,
                    shadowAlpha: 0.52,
                    rimAlpha: 0.95
                )
            }
        }
    }

    // MARK: - 120Hz CADisplayLink Spring Integrator

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil else { return }
        lastFrameTime = CACurrentMediaTime()
        let link = displayLink(target: self, selector: #selector(stepFrame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func stepFrame(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = min(max(now - lastFrameTime, 1.0 / 240.0), 1.0 / 30.0)
        lastFrameTime = now

        let target = targetGeometry(for: phase)
        let isOpening = (phase != .hidden)

        // Independent X/Y damped springs (Apple Dynamic Island secret:
        // Opening: X blooms slightly ahead of Y with a ~3% velvety liquid-mercury overshoot;
        // Closing: Y tucks upward slightly ahead of X with pure critical damping — zero jitter!)
        let kW: Double = isOpening ? 310.0 : (isFastClosing ? 760.0 : 400.0)
        let cW: Double = isOpening ? 25.6 : (isFastClosing ? 55.2 : 40.5)
        let kH: Double = isOpening ? 255.0 : (isFastClosing ? 860.0 : 480.0)
        let cH: Double = isOpening ? 23.4 : (isFastClosing ? 58.8 : 44.2)
        let kCurve: Double = isOpening ? 315.0 : (isFastClosing ? 760.0 : 430.0)
        let cCurve: Double = isOpening ? 28.0 : (isFastClosing ? 55.0 : 42.0)

        stepSpring(pos: &curW, vel: &velW, target: target.w, k: kW, c: cW, dt: dt)
        stepSpring(pos: &curH, vel: &velH, target: target.h, k: kH, c: cH, dt: dt)
        stepSpring(pos: &curEar, vel: &velEar, target: target.ear, k: kCurve, c: cCurve, dt: dt)
        stepSpring(pos: &curBotR, vel: &velBotR, target: target.botR, k: kCurve, c: cCurve, dt: dt)
        stepSpring(pos: &curTopGap, vel: &velTopGap, target: target.topGap, k: 380.0, c: 39.0, dt: dt)

        // Clamp non-negative physical geometry while allowing natural positive spring bounce!
        curW = max(hasPhysicalNotch ? notchWidth : 72.0, curW)
        curH = max(hasPhysicalNotch ? notchHeight : 14.0, curH)
        curEar = max(0.0, curEar)
        curBotR = max(6.0, curBotR)
        curTopGap = max(0.0, curTopGap)

        let alphaRate = 1.0 - exp(-(isOpening ? 24.0 : 30.0) * dt)
        curIslandAlpha += (target.islandAlpha - curIslandAlpha) * alphaRate
        curShadowAlpha += (target.shadowAlpha - curShadowAlpha) * (1.0 - exp(-18.0 * dt))
        curRimAlpha += (target.rimAlpha - curRimAlpha) * (1.0 - exp(-19.0 * dt))

        // Morph-coupled content reveal:
        // - On open: wait until the black OLED shell opens past ~22% before blooming UI crisp inside
        // - On close: fade UI out swiftly (~90ms) so you see pure liquid black retracting cleanly into the notch!
        let rest = targetGeometry(for: .hidden)
        let expTarget = targetGeometry(for: .expanded)
        let expProgress = clamp01((curW - rest.w) / max(expTarget.w - rest.w, 1.0))
        let dropTarget = targetGeometry(for: .dragCatch)
        let dropProgress = clamp01((curH - rest.h) / max(dropTarget.h - rest.h, 1.0))
        let inhTargetW = hasPhysicalNotch ? (notchWidth + 136.0) : 244.0
        let inhProgress = clamp01((curW - rest.w) / max(inhTargetW - rest.w, 1.0))

        let desiredInhaleAlpha: Double = (phase == .inhaling && !isInhaleSuctionActive) ? smoothstep(0.18, 0.85, inhProgress) : 0.0
        let desiredInhaleSuction: Double = (phase == .inhaling && isInhaleSuctionActive) ? 1.0 : 0.0
        let desiredDropAlpha: Double = (phase == .dragCatch) ? smoothstep(0.20, 0.88, dropProgress) : 0.0
        let desiredExpandedAlpha: Double = (phase == .expanded) ? smoothstep(0.22, 0.88, expProgress) : 0.0

        curInhaleAlpha += (desiredInhaleAlpha - curInhaleAlpha) * (1.0 - exp(-(isInhaleSuctionActive ? 28.0 : 22.0) * dt))
        curInhaleSuction += (desiredInhaleSuction - curInhaleSuction) * (1.0 - exp(-18.0 * dt))
        curDropAlpha += (desiredDropAlpha - curDropAlpha) * (1.0 - exp(-(phase == .dragCatch ? 22.0 : 34.0) * dt))
        curExpandedAlpha += (desiredExpandedAlpha - curExpandedAlpha) * (1.0 - exp(-(phase == .expanded ? 20.0 : 36.0) * dt))

        applyCurrentLayers()

        let finalInhaleAlpha: Double = (phase == .inhaling && !isInhaleSuctionActive) ? 1.0 : 0.0
        let finalDropAlpha: Double = (phase == .dragCatch) ? 1.0 : 0.0
        let finalExpandedAlpha: Double = (phase == .expanded) ? 1.0 : 0.0

        let settled =
            abs(curW - target.w) < 0.16 && abs(velW) < 0.7 &&
            abs(curH - target.h) < 0.16 && abs(velH) < 0.7 &&
            abs(curEar - target.ear) < 0.10 && abs(velEar) < 0.5 &&
            abs(curBotR - target.botR) < 0.10 &&
            abs(curTopGap - target.topGap) < 0.10 &&
            abs(curIslandAlpha - target.islandAlpha) < 0.008 &&
            abs(curInhaleAlpha - finalInhaleAlpha) < 0.008 &&
            abs(curDropAlpha - finalDropAlpha) < 0.008 &&
            abs(curExpandedAlpha - finalExpandedAlpha) < 0.008

        if settled {
            curW = target.w
            curH = target.h
            curEar = target.ear
            curBotR = target.botR
            curTopGap = target.topGap
            curIslandAlpha = target.islandAlpha
            curShadowAlpha = target.shadowAlpha
            curRimAlpha = target.rimAlpha
            curInhaleAlpha = finalInhaleAlpha
            curDropAlpha = finalDropAlpha
            curExpandedAlpha = finalExpandedAlpha
            velW = 0; velH = 0; velEar = 0; velBotR = 0; velTopGap = 0
            applyCurrentLayers()
            stopDisplayLink()

            if phase == .hidden {
                let cb = onHiddenSettled
                onHiddenSettled = nil
                cb?()
            }
        }
    }

    private func stepSpring(pos: inout Double, vel: inout Double, target: Double, k: Double, c: Double, dt: Double) {
        let acc = (target - pos) * k - vel * c
        vel += acc * dt
        pos += vel * dt
    }

    private func clamp01(_ v: Double) -> Double {
        min(max(v, 0.0), 1.0)
    }

    private func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = clamp01((x - edge0) / max(edge1 - edge0, 0.0001))
        return t * t * (3.0 - 2.0 * t)
    }

    // MARK: - Single-Transaction Pure-GPU Layer Application

    private func applyCurrentLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let (fillPath, rimPath) = makeSymmetricalIslandPaths()
        bodyFillLayer.frame = backdropView.bounds
        bodyFillLayer.path = fillPath
        bodyFillLayer.opacity = Float(curIslandAlpha)

        shadowLayer.frame = backdropView.bounds
        shadowLayer.path = fillPath
        shadowLayer.shadowPath = fillPath
        shadowLayer.opacity = Float(curIslandAlpha)
        shadowLayer.shadowOpacity = Float(curShadowAlpha)

        rimStrokeLayer.frame = rimOverlayView.bounds
        rimStrokeLayer.path = rimPath
        rimStrokeLayer.opacity = Float(curRimAlpha * curIslandAlpha)

        contentMaskLayer.frame = contentContainer.bounds
        contentMaskLayer.path = fillPath

        // 1. Inhale content (glides symmetrically out from notch center, then sucks magnetically inward!)
        if curInhaleAlpha > 0.01 {
            inhaleWrapper.isHidden = false
            inhaleWrapper.alphaValue = CGFloat(curInhaleAlpha)
            let sx = CGFloat(0.84 + 0.16 * curInhaleAlpha - curInhaleSuction * 0.34)
            let sy = CGFloat(0.88 + 0.12 * curInhaleAlpha - curInhaleSuction * 0.22)
            applyTopCenterTransform(to: inhaleWrapper, scaleX: sx, scaleY: sy, translateY: CGFloat(curInhaleSuction * 5.0))
        } else {
            inhaleWrapper.isHidden = true
        }

        // 2. Drop-Catch content (blooms symmetrically downward from notch center)
        if curDropAlpha > 0.01 {
            dropCatchWrapper.isHidden = false
            dropCatchWrapper.alphaValue = CGFloat(curDropAlpha)
            let s = CGFloat(0.84 + 0.16 * curDropAlpha)
            let dy = CGFloat((1.0 - curDropAlpha) * 14.0)
            applyTopCenterTransform(to: dropCatchWrapper, scaleX: s, scaleY: s, translateY: dy)
        } else {
            dropCatchWrapper.isHidden = true
        }

        // 3. Expanded Clipboard Deck (blooms symmetrically outward & downward straight from notch center!)
        if curExpandedAlpha > 0.01 {
            expandedWrapper.isHidden = false
            expandedWrapper.alphaValue = CGFloat(curExpandedAlpha)
            let expTarget = targetGeometry(for: .expanded)
            // Couple a whisper of live spring elasticity into the cards with zero SwiftUI relayout!
            let elasticW = max(-0.06, min(0.035, (curW - expTarget.w) / expTarget.w * 0.32))
            let elasticH = max(-0.06, min(0.035, (curH - expTarget.h) / expTarget.h * 0.28))
            let sx = CGFloat(0.84 + 0.16 * curExpandedAlpha + elasticW * curExpandedAlpha)
            let sy = CGFloat(0.82 + 0.18 * curExpandedAlpha + elasticH * curExpandedAlpha)
            let dy = CGFloat((1.0 - curExpandedAlpha) * 18.0)
            applyTopCenterTransform(to: expandedWrapper, scaleX: sx, scaleY: sy, translateY: dy)
        } else {
            expandedWrapper.isHidden = true
        }

        CATransaction.commit()
    }

    /// Applies a pure GPU `CATransform3D` pivoted strictly around the unflipped wrapper's **top-center**
    /// so every single pixel blooms symmetrically downward & outward from the MacBook Notch!
    private func applyTopCenterTransform(to wrapper: NotchTransformWrapperNSView, scaleX: CGFloat, scaleY: CGFloat, translateY: CGFloat) {
        guard let layer = wrapper.layer else { return }
        if abs(scaleX - 1.0) < 0.0005 && abs(scaleY - 1.0) < 0.0005 && abs(translateY) < 0.05 {
            layer.transform = CATransform3DIdentity
            return
        }
        let b = wrapper.bounds
        let px = b.width * 0.5
        let py = b.height // Unflipped AppKit top edge!
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, px, py + translateY, 0)
        t = CATransform3DScale(t, scaleX, scaleY, 1.0)
        t = CATransform3DTranslate(t, -px, -py, 0)
        layer.transform = t
    }

    /// Constructs the exact mathematically symmetrical Dynamic Island Bezier silhouette in AppKit coordinates
    /// (origin bottom-left, top edge at `bounds.height - curTopGap`).
    /// Returns `(closedFillPath, rimStrokePath)` where `rimStrokePath` stays cleanly open along `topY`
    /// on physical-notch MacBooks so the OLED island melts invisibly into the black display bezel!
    private func makeSymmetricalIslandPaths() -> (fill: CGPath, rim: CGPath) {
        let cx = bounds.width * 0.5
        let topY = bounds.height - CGFloat(curTopGap)
        let w = CGFloat(curW)
        let h = CGFloat(curH)
        let halfW = w * 0.5
        let left = cx - halfW
        let right = cx + halfW
        let bottom = topY - h

        if !hasPhysicalNotch {
            let r = min(CGFloat(curBotR), min(w, h) * 0.5)
            let pill = CGPath(
                roundedRect: CGRect(x: left, y: bottom, width: w, height: h),
                cornerWidth: r,
                cornerHeight: r,
                transform: nil
            )
            return (pill, pill)
        }

        let ear = min(CGFloat(curEar), h * 0.45)
        let bot = min(CGFloat(curBotR), halfW * 0.92, max(2, h - ear))
        // Apple-style continuous squircle control-point factor (~0.62 feels noticeably silkier than circular arc)
        let k: CGFloat = 0.62

        let openPath = CGMutablePath()
        openPath.move(to: CGPoint(x: left - ear, y: topY))
        if ear > 0.2 {
            openPath.addCurve(
                to: CGPoint(x: left, y: topY - ear),
                control1: CGPoint(x: left - ear * (1 - k), y: topY),
                control2: CGPoint(x: left, y: topY - ear * (1 - k))
            )
        }
        openPath.addLine(to: CGPoint(x: left, y: bottom + bot))
        openPath.addCurve(
            to: CGPoint(x: left + bot, y: bottom),
            control1: CGPoint(x: left, y: bottom + bot * (1 - k)),
            control2: CGPoint(x: left + bot * (1 - k), y: bottom)
        )
        openPath.addLine(to: CGPoint(x: right - bot, y: bottom))
        openPath.addCurve(
            to: CGPoint(x: right, y: bottom + bot),
            control1: CGPoint(x: right - bot * (1 - k), y: bottom),
            control2: CGPoint(x: right, y: bottom + bot * (1 - k))
        )
        openPath.addLine(to: CGPoint(x: right, y: topY - ear))
        if ear > 0.2 {
            openPath.addCurve(
                to: CGPoint(x: right + ear, y: topY),
                control1: CGPoint(x: right, y: topY - ear * (1 - k)),
                control2: CGPoint(x: right + ear * (1 - k), y: topY)
            )
        }

        let fillPath = openPath.mutableCopy() ?? openPath
        fillPath.closeSubpath()
        return (fillPath, openPath)
    }
}

// MARK: - Dynamic Island Window & Interaction Controller

/// Manages the MacBook physical Notch & External-Display Dynamic Island Clipboard experience:
/// - Locked 120Hz `CADisplayLink` GPU spring physics symmetrically anchored at exact notch center
/// - Silky magnetic copy-inhale confirmation on every `⌘C`
/// - Hover over MacBook notch (or top-center on external monitors) to bloom the OLED clipboard deck
/// - Drag files/images/text directly into the notch to save, or drag cards straight out to paste
/// - Controlled cleanly by `preferences.enableNotchIsland` (0% CPU/GPU when disabled).
final class NotchIslandController: NSObject, NSWindowDelegate {
    private let appState: AppState
    private let contentModel = NotchIslandContentModel()

    private var panel: NotchIslandPanel?
    private var stageView: NotchIslandStageNSView?
    private var currentPhase: NotchIslandPhase = .hidden

    private var globalMouseMoveMonitor: Any?
    private var localMouseMoveMonitor: Any?
    private var globalMouseDragMonitor: Any?
    private var globalMouseUpMonitor: Any?
    private var globalMouseDownMonitor: Any?
    private var localMouseDownMonitor: Any?
    private var screenObserver: NSObjectProtocol?

    private var hoverDwellTask: Task<Void, Never>?
    private var retractTask: Task<Void, Never>?
    private var inhalePhaseTask: Task<Void, Never>?
    private var externalDragWatchTask: Task<Void, Never>?
    private var isInternalCardDragging: Bool = false
    private var isEnabled: Bool = false

    var onRequestOpenFullPanel: (() -> Void)?
    var isPopupOpenProvider: () -> Bool = { false }

    init(appState: AppState) {
        self.appState = appState
        super.init()
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled {
            start()
        } else {
            stop()
        }
    }

    func start() {
        ensurePanel()
        repositionPanel(on: preferredTargetScreen(for: NSEvent.mouseLocation))
        installMonitors()
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.repositionPanel(on: self.preferredTargetScreen(for: NSEvent.mouseLocation))
                }
            }
        }
    }

    func stop() {
        hoverDwellTask?.cancel()
        retractTask?.cancel()
        inhalePhaseTask?.cancel()
        externalDragWatchTask?.cancel()
        hoverDwellTask = nil
        retractTask = nil
        inhalePhaseTask = nil
        externalDragWatchTask = nil
        removeMonitors()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        currentPhase = .hidden
        contentModel.inhaledItem = nil
        contentModel.isDropTargeted = false
        contentModel.isSearchExpanded = false
        contentModel.isSearchFocused = false
        contentModel.searchQuery = ""
        stageView?.snapToPhase(.hidden)
        panel?.allowKeyFocus = false
        panel?.makeFirstResponder(nil)
        panel?.ignoresMouseEvents = true
        panel?.orderOut(nil)
    }

    /// Retracts any open Notch Island immediately (e.g., when Hold `⌘V` main popup opens).
    func collapseImmediatelyIfOpen() {
        guard isEnabled, currentPhase != .hidden else { return }
        hoverDwellTask?.cancel()
        retractTask?.cancel()
        inhalePhaseTask?.cancel()
        transition(to: .hidden)
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        guard RunLoop.current.currentMode != .eventTracking else { return }
        handleSearchFocusChanged(false)
    }

    // MARK: - Inline Dynamic Island Search Lifecycle

    private func expandSearchInput() {
        guard currentPhase == .expanded else { return }
        retractTask?.cancel()
        retractTask = nil
        panel?.allowKeyFocus = true
        panel?.makeKey()
        contentModel.isSearchExpanded = true
        contentModel.isSearchFocused = true
        contentModel.searchFocusRequestID &+= 1
        Haptics.tap(enabled: appState.preferences.playHapticFeedback)
    }

    private func focusExistingSearchInput() {
        guard currentPhase == .expanded, contentModel.isSearchExpanded else { return }
        retractTask?.cancel()
        retractTask = nil
        panel?.allowKeyFocus = true
        panel?.makeKey()
        contentModel.isSearchFocused = true
        contentModel.searchFocusRequestID &+= 1
    }

    private func handleSearchFocusChanged(_ focused: Bool) {
        if focused {
            retractTask?.cancel()
            retractTask = nil
            contentModel.isSearchFocused = true
            panel?.allowKeyFocus = true
            if panel?.isKeyWindow == false {
                panel?.makeKey()
            }
            return
        }

        contentModel.isSearchFocused = false
        panel?.allowKeyFocus = false

        // Per UX spec: when losing focus with empty input, smoothly morph back into the compact search icon!
        if contentModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            contentModel.searchQuery = ""
            contentModel.isSearchExpanded = false
        }

        if currentPhase == .expanded && !isPointerInsideActiveIsland(NSEvent.mouseLocation, margin: 18) {
            scheduleRetract(delayMs: 260)
        }
    }

    private func handleSearchCancel() {
        contentModel.searchQuery = ""
        contentModel.isSearchFocused = false
        contentModel.isSearchExpanded = false
        panel?.makeFirstResponder(nil)
        panel?.allowKeyFocus = false
        if currentPhase == .expanded && !isPointerInsideActiveIsland(NSEvent.mouseLocation, margin: 18) {
            scheduleRetract(delayMs: 260)
        }
    }

    private func handleSearchSubmit(optionHeld: Bool) {
        let trimmed = contentModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            handleSearchCancel()
            return
        }
        let matches = Self.resolveVisibleItems(
            allItems: appState.allItems,
            filter: contentModel.activeFilter,
            searchQuery: trimmed
        )
        if let topItem = matches.first {
            handleCommitItem(topItem, mode: optionHeld ? .plainText : .original)
        }
    }

    private func handleCommitItem(_ item: ClipboardItem, mode: PasteMode) {
        let wasKey = (panel?.isKeyWindow == true)
        hoverDwellTask?.cancel()
        retractTask?.cancel()
        inhalePhaseTask?.cancel()
        panel?.makeFirstResponder(nil)
        panel?.allowKeyFocus = false
        contentModel.isSearchFocused = false

        if wasKey {
            // When the panel was key (inline search active), zip shut & orderOut FIRST so macOS WindowServer
            // restores key focus cleanly to the target app before synthetic Cmd+V fires!
            transition(to: .hidden, fastClose: true) { [weak self] in
                self?.appState.commit(item: item, mode: mode)
            }
        } else {
            transition(to: .hidden)
            appState.commit(item: item, mode: mode)
        }
    }

    static func resolveVisibleItems(
        allItems: [ClipboardItem],
        filter: NotchIslandFilter,
        searchQuery: String
    ) -> [ClipboardItem] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let matches = FuzzySearchEngine.search(items: allItems, query: trimmed, category: .all)
            return Array(matches.prefix(12).map(\.item))
        }
        let filtered = filter == .all ? allItems : allItems.filter { filter.matches($0) }
        return Array(filtered.prefix(10))
    }

    /// Triggers the signature silky MacBook Notch "Inhale" animation whenever the user copies (`⌘C`).
    func showInhaleConfirmation(for item: ClipboardItem) {
        guard isEnabled, AccessibilityService.isTrusted else { return }
        if isPopupOpenProvider() { return }
        if currentPhase == .expanded {
            stageView?.triggerInhaleElasticBump()
            return
        }

        ensurePanel()
        repositionPanel(on: preferredTargetScreen(for: NSEvent.mouseLocation))

        inhalePhaseTask?.cancel()
        retractTask?.cancel()
        contentModel.inhaledItem = item
        contentModel.inhaleBadgeLabel = Self.compactBadge(for: item)

        if currentPhase == .inhaling {
            stageView?.triggerInhaleElasticBump()
        } else {
            transition(to: .inhaling)
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let holdMs = reduceMotion ? 560 : 640
        let suctionMs = reduceMotion ? 120 : 210

        inhalePhaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(holdMs))
            guard !Task.isCancelled, let self, self.currentPhase == .inhaling else { return }

            self.stageView?.beginInhaleSuction()
            try? await Task.sleep(for: .milliseconds(suctionMs))
            guard !Task.isCancelled, self.currentPhase == .inhaling else { return }

            if self.isPointerInsideNotchSensor(NSEvent.mouseLocation) {
                self.transition(to: .expanded)
            } else {
                self.transition(to: .hidden)
            }
        }
    }

    // MARK: - Panel Creation & Multi-Display Hardware Geometry

    private func ensurePanel() {
        if panel != nil { return }

        let p = NotchIslandPanel(
            contentRect: NSRect(x: 0, y: 0, width: NotchIslandStageNSView.stageWidth, height: NotchIslandStageNSView.stageHeight),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isMovable = false
        p.acceptsMouseMovedEvents = true
        p.ignoresMouseEvents = true
        p.delegate = self

        let stage = NotchIslandStageNSView(
            appState: appState,
            contentModel: contentModel,
            onCommitItem: { [weak self] item, mode in
                self?.handleCommitItem(item, mode: mode)
            },
            onDragCardBegan: { [weak self] in
                guard let self else { return }
                self.isInternalCardDragging = true
                self.retractTask?.cancel()
            },
            onDragCardFinished: { [weak self] completion in
                guard let self else { return }
                self.isInternalCardDragging = false
                if !completion.succeededNatively && self.isPointerInsideActiveIsland(completion.dropScreenPoint, margin: 0) {
                    return
                }
                self.collapseImmediatelyIfOpen()
                self.appState.handleRowDragFinished(completion)
            },
            onExpandSearch: { [weak self] in
                self?.expandSearchInput()
            },
            onSearchFocusChanged: { [weak self] focused in
                self?.handleSearchFocusChanged(focused)
            },
            onRequestKeyWindow: { [weak self] in
                self?.focusExistingSearchInput()
            },
            onSubmitSearch: { [weak self] optionHeld in
                self?.handleSearchSubmit(optionHeld: optionHeld)
            },
            onCancelSearch: { [weak self] in
                self?.handleSearchCancel()
            },
            onTargetingChanged: { [weak self] targeted in
                guard let self else { return }
                self.contentModel.isDropTargeted = targeted
                if targeted {
                    self.retractTask?.cancel()
                    if self.currentPhase != .dragCatch && self.currentPhase != .expanded {
                        self.transition(to: .dragCatch)
                    }
                }
            },
            onDropPayload: { [weak self] payload in
                self?.handleDroppedIntoNotch(payload)
            }
        )

        p.contentView = stage
        self.panel = p
        self.stageView = stage
    }

    /// Picks the screen where the user's cursor currently lives (supporting BOTH built-in MacBook Notch
    /// AND external Studio Display / monitor seamlessly!).
    private func preferredTargetScreen(for point: NSPoint) -> NSScreen? {
        if let underMouse = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) {
            return underMouse
        }
        if let notchScreen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) {
            return notchScreen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func repositionPanel(on screen: NSScreen?) {
        guard let panel, let stageView, let screen else { return }

        let safeTop = screen.safeAreaInsets.top
        let hasNotch = safeTop > 0
        let notchW: CGFloat
        let notchH: CGFloat
        let anchorCenterX: CGFloat
        if hasNotch {
            let leftArea = screen.auxiliaryTopLeftArea ?? .zero
            let rightArea = screen.auxiliaryTopRightArea ?? .zero
            let computedWidth = rightArea.minX - leftArea.maxX
            let validAux = computedWidth > 110 && computedWidth < 340
            notchW = validAux ? computedWidth : 196
            notchH = min(max(safeTop, 30), 42)
            anchorCenterX = validAux ? ((leftArea.maxX + rightArea.minX) * 0.5) : screen.frame.midX
        } else {
            notchW = 176
            notchH = 28
            anchorCenterX = screen.frame.midX
        }

        stageView.updateHardwareGeometry(
            hasPhysicalNotch: hasNotch,
            notchWidth: notchW,
            notchHeight: notchH,
            backingScale: screen.backingScaleFactor
        )

        let x = (anchorCenterX - NotchIslandStageNSView.stageWidth * 0.5).rounded()
        let y = (screen.frame.maxY - NotchIslandStageNSView.stageHeight).rounded()
        let targetFrame = NSRect(x: x, y: y, width: NotchIslandStageNSView.stageWidth, height: NotchIslandStageNSView.stageHeight)
        if panel.frame != targetFrame {
            panel.setFrame(targetFrame, display: false)
        }
    }

    // MARK: - 120Hz Fluid State Transitions

    private func transition(to next: NotchIslandPhase, fastClose: Bool = false, onHidden: (() -> Void)? = nil) {
        guard currentPhase != next else {
            if next == .hidden { onHidden?() }
            return
        }
        currentPhase = next

        if next != .inhaling {
            inhalePhaseTask?.cancel()
        }

        ensurePanel()
        guard let panel, let stageView else {
            onHidden?()
            return
        }

        switch next {
        case .hidden:
            contentModel.hoveredItemID = nil
            contentModel.isDropTargeted = false
            contentModel.didJustCatchDrop = false
            contentModel.isSearchFocused = false
            panel.makeFirstResponder(nil)
            panel.allowKeyFocus = false
            panel.ignoresMouseEvents = true
            stageView.animateTo(phase: .hidden, fastClose: fastClose) { [weak self, weak panel] in
                guard let self, self.currentPhase == .hidden else { return }
                panel?.orderOut(nil)
                self.contentModel.isSearchExpanded = false
                self.contentModel.isSearchFocused = false
                self.contentModel.searchQuery = ""
                onHidden?()
            }

        case .inhaling:
            panel.ignoresMouseEvents = true
            panel.orderFrontRegardless()
            stageView.animateTo(phase: .inhaling)

        case .dragCatch:
            panel.ignoresMouseEvents = false
            panel.orderFrontRegardless()
            stageView.animateTo(phase: .dragCatch)
            Haptics.tap(enabled: appState.preferences.playHapticFeedback)

        case .expanded:
            appState.reloadFromStore()
            panel.ignoresMouseEvents = false
            panel.orderFrontRegardless()
            stageView.animateTo(phase: .expanded)
            Haptics.tap(enabled: appState.preferences.playHapticFeedback)
        }
    }

    // MARK: - Pointer Hover & External Drag Monitors

    private func installMonitors() {
        removeMonitors()

        globalMouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handlePointerActivity(isDragging: false)
            }
        }

        localMouseMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handlePointerActivity(isDragging: false)
            }
            return event
        }

        globalMouseDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handlePointerActivity(isDragging: true)
            }
        }

        globalMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.currentPhase == .dragCatch && !self.contentModel.didJustCatchDrop {
                    self.scheduleRetract(delayMs: 140)
                }
            }
        }

        globalMouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.currentPhase == .expanded {
                    let mouse = NSEvent.mouseLocation
                    if !self.isPointerInsideActiveIsland(mouse, margin: 4) {
                        self.transition(to: .hidden)
                    }
                }
                if event.type == .leftMouseDown {
                    self.startLightweightExternalDragWatcher()
                }
            }
        }

        localMouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.currentPhase == .expanded {
                    let mouse = NSEvent.mouseLocation
                    if !self.isPointerInsideActiveIsland(mouse, margin: 4) {
                        self.transition(to: .hidden)
                    } else if event.window === self.panel {
                        let insideSearch = self.stageView?.isWindowPointInsideSearchPill(event.locationInWindow) ?? false
                        if self.contentModel.isSearchFocused && !insideSearch {
                            // Clicking anywhere else in the island blurs the input (auto-collapses to icon if empty!)
                            self.panel?.makeFirstResponder(nil)
                        } else if self.contentModel.isSearchExpanded && !self.contentModel.isSearchFocused && insideSearch {
                            // Re-clicking an expanded non-empty search box restores key focus on the very first click
                            self.focusExistingSearchInput()
                        }
                    }
                }
            }
            return event
        }
    }

    private func removeMonitors() {
        if let globalMouseMoveMonitor { NSEvent.removeMonitor(globalMouseMoveMonitor); self.globalMouseMoveMonitor = nil }
        if let localMouseMoveMonitor { NSEvent.removeMonitor(localMouseMoveMonitor); self.localMouseMoveMonitor = nil }
        if let globalMouseDragMonitor { NSEvent.removeMonitor(globalMouseDragMonitor); self.globalMouseDragMonitor = nil }
        if let globalMouseUpMonitor { NSEvent.removeMonitor(globalMouseUpMonitor); self.globalMouseUpMonitor = nil }
        if let globalMouseDownMonitor { NSEvent.removeMonitor(globalMouseDownMonitor); self.globalMouseDownMonitor = nil }
        if let localMouseDownMonitor { NSEvent.removeMonitor(localMouseDownMonitor); self.localMouseDownMonitor = nil }
    }

    private func startLightweightExternalDragWatcher() {
        guard isEnabled, !isInternalCardDragging else { return }
        externalDragWatchTask?.cancel()
        let baselineChangeCount = NSPasteboard(name: .drag).changeCount

        externalDragWatchTask = Task { @MainActor [weak self] in
            for _ in 0..<240 {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled, let self, self.isEnabled else { return }
                if self.isInternalCardDragging || TextDragGhostController.shared.isActive {
                    return
                }
                let leftPressed = (NSEvent.pressedMouseButtons & 1) != 0
                if !leftPressed {
                    if self.currentPhase == .dragCatch && !self.contentModel.didJustCatchDrop {
                        self.scheduleRetract(delayMs: 140)
                    }
                    return
                }
                if NSPasteboard(name: .drag).changeCount != baselineChangeCount {
                    self.handlePointerActivity(isDragging: true)
                }
            }
        }
    }

    private func handlePointerActivity(isDragging: Bool) {
        guard isEnabled, AccessibilityService.isTrusted, !isInternalCardDragging else { return }
        if isPopupOpenProvider() { return }
        if TextDragGhostController.shared.isActive { return }

        let mouse = NSEvent.mouseLocation
        let inSensor = isPointerInsideNotchSensor(mouse)

        if isDragging {
            if inSensor || (currentPhase == .dragCatch && isPointerInsideActiveIsland(mouse, margin: 28)) {
                retractTask?.cancel()
                hoverDwellTask?.cancel()
                if currentPhase != .dragCatch && currentPhase != .expanded {
                    ensurePanel()
                    repositionPanel(on: preferredTargetScreen(for: mouse))
                    transition(to: .dragCatch)
                }
            } else if currentPhase == .dragCatch && !contentModel.isDropTargeted {
                scheduleRetract(delayMs: 180)
            }
            return
        }

        switch currentPhase {
        case .hidden:
            if inSensor {
                if hoverDwellTask == nil {
                    hoverDwellTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(105))
                        guard !Task.isCancelled, let self else { return }
                        self.hoverDwellTask = nil
                        let latestMouse = NSEvent.mouseLocation
                        guard self.currentPhase == .hidden,
                              !self.isPopupOpenProvider(),
                              self.isPointerInsideNotchSensor(latestMouse) else {
                            return
                        }
                        self.ensurePanel()
                        self.repositionPanel(on: self.preferredTargetScreen(for: latestMouse))
                        self.transition(to: .expanded)
                    }
                }
            } else {
                hoverDwellTask?.cancel()
                hoverDwellTask = nil
            }

        case .inhaling:
            if inSensor {
                retractTask?.cancel()
                transition(to: .expanded)
            }

        case .dragCatch:
            if !isPointerInsideActiveIsland(mouse, margin: 22) && !contentModel.didJustCatchDrop {
                scheduleRetract(delayMs: 160)
            }

        case .expanded:
            if contentModel.isSearchFocused || isPointerInsideActiveIsland(mouse, margin: 18) {
                retractTask?.cancel()
                retractTask = nil
            } else {
                scheduleRetract(delayMs: 210)
            }
        }
    }

    private func scheduleRetract(delayMs: Int) {
        guard retractTask == nil else { return }
        retractTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self else { return }
            self.retractTask = nil
            guard !self.isInternalCardDragging, !self.contentModel.isSearchFocused else { return }
            let mouse = NSEvent.mouseLocation
            if !self.isPointerInsideActiveIsland(mouse, margin: 16) && !self.isPointerInsideNotchSensor(mouse) {
                self.transition(to: .hidden)
            }
        }
    }

    private func isPointerInsideNotchSensor(_ pt: NSPoint) -> Bool {
        guard let screen = preferredTargetScreen(for: pt) else { return false }
        let hasNotch = screen.safeAreaInsets.top > 0
        let sensorW: CGFloat
        let sensorH: CGFloat
        let anchorCenterX: CGFloat
        if hasNotch {
            let leftArea = screen.auxiliaryTopLeftArea ?? .zero
            let rightArea = screen.auxiliaryTopRightArea ?? .zero
            let computed = rightArea.minX - leftArea.maxX
            let validAux = computed > 110 && computed < 340
            let notchW = validAux ? computed : 196
            anchorCenterX = validAux ? ((leftArea.maxX + rightArea.minX) * 0.5) : screen.frame.midX
            sensorW = notchW + 24
            sensorH = min(max(screen.safeAreaInsets.top, 30), 42) + 6
        } else {
            anchorCenterX = screen.frame.midX
            sensorW = 192
            sensorH = 14
        }
        let rect = NSRect(
            x: anchorCenterX - sensorW * 0.5,
            y: screen.frame.maxY - sensorH,
            width: sensorW,
            height: sensorH + 2
        )
        return NSMouseInRect(pt, rect, false)
    }

    private func isPointerInsideActiveIsland(_ pt: NSPoint, margin: CGFloat) -> Bool {
        guard let panel, let stageView else { return false }
        let localBounds = stageView.currentVisualBoundsInView
        let screenRect = NSRect(
            x: panel.frame.origin.x + localBounds.origin.x - margin,
            y: panel.frame.origin.y + localBounds.origin.y - margin,
            width: localBounds.width + margin * 2,
            height: localBounds.height + margin * 2 + 8
        )
        return NSMouseInRect(pt, screenRect, false)
    }

    // MARK: - Handle Drop Into Notch

    private func handleDroppedIntoNotch(_ payload: CapturedPayload) {
        let event = CapturedClipboardEvent(
            payload: payload,
            sourceAppBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            sourceAppName: NSWorkspace.shared.frontmostApplication?.localizedName
        )
        appState.handleCapturedEvent(event)
        Haptics.commit(enabled: appState.preferences.playHapticFeedback)

        contentModel.isDropTargeted = false
        contentModel.didJustCatchDrop = true

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(480))
            guard let self else { return }
            self.contentModel.didJustCatchDrop = false
            if self.isPointerInsideActiveIsland(NSEvent.mouseLocation, margin: 12) {
                self.transition(to: .expanded)
            } else {
                self.transition(to: .hidden)
            }
        }
    }

    private static func compactBadge(for item: ClipboardItem) -> String {
        switch item.kind {
        case .image:
            if let w = item.imageWidth, let h = item.imageHeight {
                return "\(w)×\(h)"
            }
            return L10n.pick(zh: "已吸入图片", en: "Image Saved", ja: "画像を保存", ko: "이미지 저장", es: "Imagen")
        case .color:
            return item.colorDescriptor?.hexString ?? item.title
        case .file:
            if item.filePaths.count > 1 {
                return L10n.pick(zh: "\(item.filePaths.count) 个文件", en: "\(item.filePaths.count) files", ja: "\(item.filePaths.count) 件", ko: "\(item.filePaths.count)개", es: "\(item.filePaths.count) archivos")
            }
            return URL(fileURLWithPath: item.filePaths.first ?? "").lastPathComponent
        default:
            if SensitiveContentDetector.detect(in: item.plainText) != nil {
                return L10n.pick(zh: "已保护吸入", en: "Protected", ja: "保護保存", ko: "보호 저장", es: "Protegido")
            }
            let single = item.title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return String(single.prefix(12))
        }
    }
}

// MARK: - Pre-Laid-Out Fixed-Size SwiftUI Content Views (Zero Layout Recalculation During 120Hz Morph!)

private struct NotchInhaleContentView: View {
    @Bindable var appState: AppState
    @Bindable var model: NotchIslandContentModel

    var body: some View {
        let _ = appState.languageRevision
        HStack(spacing: 0) {
            // Left Wing: Thumbnail / Color Orb / App Icon
            HStack(spacing: 6) {
                if let item = model.inhaledItem {
                    NotchInhaleThumbnail(item: item, blobs: appState.repository.blobs)
                        .frame(width: 22, height: 22)
                } else {
                    Image(systemName: "doc.on.clipboard.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .frame(width: model.hasPhysicalNotch ? 62 : 40, alignment: .center)

            if model.hasPhysicalNotch {
                Spacer()
                    .frame(width: max(0, model.notchWidth - 4))
            } else {
                Text(model.inhaleBadgeLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Right Wing: Crisp Checkmark + Tag
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.32, green: 0.90, blue: 0.55))
                if model.hasPhysicalNotch {
                    Text(L10n.pick(zh: "已吸", en: "In", ja: "保存", ko: "저장", es: "OK"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                }
            }
            .frame(width: model.hasPhysicalNotch ? 62 : 34, alignment: .center)
        }
        .padding(.horizontal, model.hasPhysicalNotch ? 6 : 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NotchDropCatchContentView: View {
    @Bindable var model: NotchIslandContentModel

    var body: some View {
        VStack(spacing: 0) {
            if model.hasPhysicalNotch {
                Spacer().frame(height: model.notchHeight)
            }
            HStack(spacing: 9) {
                Image(systemName: model.didJustCatchDrop ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(
                        model.didJustCatchDrop
                            ? Color(red: 0.32, green: 0.90, blue: 0.55)
                            : (model.isDropTargeted ? Color.accentColor : Color.white.opacity(0.85))
                    )
                    .symbolEffect(.bounce, value: model.didJustCatchDrop)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(
                        model.didJustCatchDrop
                            ? L10n.pick(zh: "已吸入 HoldV 剪贴板", en: "Saved to HoldV", ja: "HoldV に保存しました", ko: "HoldV에 저장됨", es: "Guardado en HoldV")
                            : L10n.pick(zh: "松手吸入 HoldV 剪贴板", en: "Drop to Save in HoldV", ja: "ドロップして HoldV に保存", ko: "놓아서 HoldV에 저장", es: "Suelta para guardar en HoldV")
                    )
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)

                    Text(L10n.pick(
                        zh: "支持图片、文件、链接与文字",
                        en: "Images, files, links & text",
                        ja: "画像・ファイル・リンク・テキスト対応",
                        ko: "이미지·파일·링크·텍스트 지원",
                        es: "Imágenes, archivos, enlaces y texto"
                    ))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.55))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                    .foregroundStyle(model.isDropTargeted ? Color.accentColor.opacity(0.85) : Color.white.opacity(0.22))
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                    .padding(.top, model.hasPhysicalNotch ? 2 : 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NotchExpandedDeckView: View {
    @Bindable var appState: AppState
    @Bindable var model: NotchIslandContentModel
    let onCommitItem: (ClipboardItem, PasteMode) -> Void
    let onDragCardBegan: () -> Void
    let onDragCardFinished: (RowDragCompletion) -> Void
    let onExpandSearch: () -> Void
    let onSearchFocusChanged: (Bool) -> Void
    let onRequestKeyWindow: () -> Void
    let onSubmitSearch: (Bool) -> Void
    let onCancelSearch: () -> Void

    private var trimmedQuery: String {
        model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleIslandItems: [ClipboardItem] {
        NotchIslandController.resolveVisibleItems(
            allItems: appState.allItems,
            filter: model.activeFilter,
            searchQuery: model.searchQuery
        )
    }

    private var expandedSearchWidth: CGFloat {
        NotchIslandStageNSView.expandedSearchWidth(
            hasPhysicalNotch: model.hasPhysicalNotch,
            notchWidth: model.notchWidth
        )
    }

    var body: some View {
        let _ = appState.languageRevision
        let items = visibleIslandItems
        let isSearchingQuery = !trimmedQuery.isEmpty
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        VStack(spacing: 0) {
            // Top Header Wings flanking the physical MacBook camera notch cleanly
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6.5, height: 6.5)
                    Text("HoldV")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                    Text(isSearchingQuery ? "\(items.count)/\(appState.allItems.count)" : "\(appState.allItems.count)")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(isSearchingQuery ? Color.accentColor.opacity(0.92) : Color.white.opacity(0.45))
                        .contentTransition(.numericText())
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if model.hasPhysicalNotch {
                    Spacer()
                        .frame(width: model.notchWidth)
                }

                // Right Wing: Smooth 120Hz phase-locked morph between [Filter Chips + 🔍] and [Inline Search Pill]
                NotchMorphingSearchRightWing(
                    morphProgress: model.isSearchExpanded ? 1.0 : 0.0,
                    expandedWidth: expandedSearchWidth,
                    isExpanded: model.isSearchExpanded,
                    isFocused: model.isSearchFocused,
                    hasQuery: !model.searchQuery.isEmpty,
                    onTapCollapsed: onExpandSearch,
                    onTapIconWhenExpanded: onRequestKeyWindow,
                    onClear: {
                        model.searchQuery = ""
                        onRequestKeyWindow()
                    },
                    filterChips: {
                        HStack(spacing: 3) {
                            ForEach(NotchIslandFilter.allCases) { filter in
                                let active = (model.activeFilter == filter)
                                Button {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        model.activeFilter = filter
                                    }
                                } label: {
                                    Text(filter.title)
                                        .font(.system(size: 10, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? Color.white : Color.white.opacity(0.55))
                                        .padding(.horizontal, 6.5)
                                        .padding(.vertical, 3)
                                        .background(
                                            active ? Color.white.opacity(0.16) : Color.clear,
                                            in: Capsule()
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    },
                    searchInput: {
                        NotchSearchTextField(
                            text: $model.searchQuery,
                            placeholder: L10n.pick(
                                zh: "搜索剪贴板…",
                                en: "Search clips…",
                                ja: "履歴を検索…",
                                ko: "클립보드 검색…",
                                es: "Buscar…"
                            ),
                            isExpanded: model.isSearchExpanded,
                            focusRequestID: model.searchFocusRequestID,
                            onFocusChanged: onSearchFocusChanged,
                            onRequestKeyWindow: onRequestKeyWindow,
                            onSubmit: onSubmitSearch,
                            onCancel: onCancelSearch
                        )
                    }
                )
                .animation(
                    reduceMotion
                        ? .easeOut(duration: 0.14)
                        : (model.isSearchExpanded
                            ? .spring(duration: 0.38, bounce: 0.13)
                            : .spring(duration: 0.30, bounce: 0.03)),
                    value: model.isSearchExpanded
                )
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 18)
            .frame(height: model.hasPhysicalNotch ? model.notchHeight : 32)
            .padding(.top, model.hasPhysicalNotch ? 2 : 6)

            // Horizontal Card Deck (centered cleanly, click to paste OR drag straight out!)
            if items.isEmpty {
                VStack(spacing: 4) {
                    Text(
                        isSearchingQuery
                            ? L10n.pick(
                                zh: "未找到匹配「\(trimmedQuery)」的剪贴板记录",
                                en: "No clips matching \"\(trimmedQuery)\"",
                                ja: "「\(trimmedQuery)」に一致する履歴がありません",
                                ko: "\"\(trimmedQuery)\"와 일치하는 항목 없음",
                                es: "Sin resultados para \"\(trimmedQuery)\""
                            )
                            : L10n.pick(
                                zh: "暂无匹配剪贴板记录 · 拖入文件或按 ⌘C 试试",
                                en: "No items yet · Copy with ⌘C or drop files here",
                                ja: "履歴がありません · ⌘C またはドロップで追加",
                                ko: "기록이 없습니다 · ⌘C 복사 또는 파일 드롭",
                                es: "Sin elementos · Copia con ⌘C o suelta archivos"
                            )
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 20)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            let isTopSearchMatch = isSearchingQuery && model.isSearchFocused && index == 0
                            NotchClipboardCardView(
                                item: item,
                                blobs: appState.repository.blobs,
                                maskSensitive: appState.preferences.maskSensitiveTokens,
                                isHovered: model.hoveredItemID == item.id || isTopSearchMatch,
                                onHoverChanged: { hovered in
                                    withAnimation(.easeOut(duration: 0.12)) {
                                        if hovered {
                                            model.hoveredItemID = item.id
                                        } else if model.hoveredItemID == item.id {
                                            model.hoveredItemID = nil
                                        }
                                    }
                                },
                                onCommit: { mode in
                                    onCommitItem(item, mode)
                                },
                                onDragBegan: onDragCardBegan,
                                onDragFinished: onDragCardFinished,
                                onTogglePin: { appState.togglePin(item) },
                                onDelete: { appState.delete(item) }
                            )
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 14)
                    .animation(.easeOut(duration: 0.16), value: items.map(\.id))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 120Hz Phase-Locked Morphing Search Pill (Zero NSTextField Frame Churn!)

private struct NotchMorphingSearchRightWing<FilterChips: View, SearchInput: View>: View, Animatable {
    var morphProgress: CGFloat
    let expandedWidth: CGFloat
    let isExpanded: Bool
    let isFocused: Bool
    let hasQuery: Bool
    let onTapCollapsed: () -> Void
    let onTapIconWhenExpanded: () -> Void
    let onClear: () -> Void
    @ViewBuilder let filterChips: () -> FilterChips
    @ViewBuilder let searchInput: () -> SearchInput

    nonisolated var animatableData: CGFloat {
        get { morphProgress }
        set { morphProgress = newValue }
    }

    private func smoothstep(_ edge0: CGFloat, _ edge1: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(max((x - edge0) / max(edge1 - edge0, 0.0001), 0), 1)
        return t * t * (3 - 2 * t)
    }

    var body: some View {
        let pClamped = min(max(morphProgress, 0), 1)
        let pillWidth = max(22, 22 + (expandedWidth - 22) * morphProgress)
        let chipsReveal = 1 - smoothstep(0.0, 0.54, pClamped)
        let inputReveal = smoothstep(0.22, 0.85, pClamped)
        let clearReveal = hasQuery ? smoothstep(0.45, 0.90, pClamped) : 0

        ZStack(alignment: .trailing) {
            // 1. Filter chips dissolve & tuck smoothly leftward without any layout truncation
            filterChips()
                .padding(.trailing, 27)
                .opacity(chipsReveal)
                .scaleEffect(0.88 + 0.12 * chipsReveal, anchor: .trailing)
                .offset(x: -(1 - chipsReveal) * 11)
                .blur(radius: (1 - chipsReveal) * 1.8)
                .allowsHitTesting(!isExpanded)

            // 2. Pure vector glass Capsule + trailing-anchored sweeping width
            ZStack(alignment: .trailing) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.10 + (isFocused ? 0.06 : 0.03) * pClamped))
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(
                                isFocused
                                    ? Color.accentColor.opacity(0.72 * pClamped + 0.14 * (1 - pClamped))
                                    : Color.white.opacity(0.14 + 0.09 * pClamped),
                                lineWidth: isFocused ? 0.95 : 0.7
                            )
                    }
                    .frame(width: pillWidth, height: 22)

                // Stationary pre-mounted NSTextField + clear button, smoothly unveiled by sweeping Capsule mask!
                HStack(alignment: .center, spacing: 0) {
                    Spacer().frame(width: 23)
                    searchInput()
                        .frame(maxWidth: .infinity)
                        .frame(height: 15)
                        .opacity(inputReveal)
                        .allowsHitTesting(isExpanded)

                    Button(action: onClear) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.46))
                            .frame(width: 20, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .opacity(clearReveal)
                    .scaleEffect(0.65 + 0.35 * clearReveal)
                    .allowsHitTesting(isExpanded && hasQuery)
                    .help(L10n.pick(zh: "清空搜索", en: "Clear search", ja: "検索をクリア", ko: "검색 지우기", es: "Borrar búsqueda"))
                }
                .frame(width: expandedWidth, height: 22)
                .mask(alignment: .trailing) {
                    Capsule(style: .continuous)
                        .frame(width: pillWidth, height: 22)
                }

                // Magnifying glass smoothly rides the capsule's leading edge at 120Hz via GPU offset!
                Button {
                    if isExpanded {
                        onTapIconWhenExpanded()
                    } else {
                        onTapCollapsed()
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isFocused ? Color.white.opacity(0.92) : Color.white.opacity(0.78))
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .offset(x: -(pillWidth - 22))
                .help(
                    isExpanded
                        ? L10n.pick(zh: "搜索剪贴板（↩ 粘贴首个结果，Esc 关闭）", en: "Search clips (↩ paste top match, Esc to close)", ja: "履歴を検索（↩ 最上位を貼付・Esc で閉じる）", ko: "클립 검색 (↩ 첫 항목 붙여넣기, Esc 닫기)", es: "Buscar (↩ pegar primero, Esc cerrar)")
                        : L10n.pick(zh: "搜索剪贴板", en: "Search Clipboard", ja: "履歴を検索", ko: "클립보드 검색", es: "Buscar en el portapapeles")
                )
            }
        }
        .frame(width: expandedWidth + 6, height: 22, alignment: .trailing)
    }
}

// MARK: - Dark-OLED Native Inline Search Field (IME-Safe, Zero Stray I-Beam, Full ⌘A/C/V/X/Z)

private final class NotchSearchNSTextField: NSTextField {
    var onRequestKeyWindow: (() -> Void)?

    override func resetCursorRects() {
        guard isEditable else { return }
        super.resetCursorRects()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEditable else { return }
        if window?.isKeyWindow == false {
            onRequestKeyWindow?()
        }
        super.mouseDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isEditable,
              event.type == .keyDown,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "a":
            return NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: self)
        case "c":
            return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
        case "v":
            return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
        case "x":
            return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
        case "z":
            return NSApp.sendAction(Selector(("undo:")), to: nil, from: self)
        default:
            return super.performKeyEquivalent(with: event)
        }
    }
}

private struct NotchSearchTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let isExpanded: Bool
    let focusRequestID: Int
    let onFocusChanged: (Bool) -> Void
    let onRequestKeyWindow: () -> Void
    let onSubmit: (Bool) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NotchSearchNSTextField {
        let field = NotchSearchNSTextField()
        field.appearance = NSAppearance(named: .darkAqua)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        field.textColor = NSColor.white.withAlphaComponent(0.95)
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.onRequestKeyWindow = onRequestKeyWindow
        field.isEditable = isExpanded
        field.isSelectable = isExpanded
        applyPlaceholder(to: field)
        return field
    }

    func updateNSView(_ nsView: NotchSearchNSTextField, context: Context) {
        context.coordinator.parent = self
        nsView.onRequestKeyWindow = onRequestKeyWindow

        if nsView.isEditable != isExpanded {
            nsView.isEditable = isExpanded
            nsView.isSelectable = isExpanded
            nsView.window?.invalidateCursorRects(for: nsView)
        }

        if nsView.placeholderAttributedString?.string != placeholder {
            applyPlaceholder(to: nsView)
        }

        if nsView.stringValue != text {
            nsView.stringValue = text
            if let editor = nsView.currentEditor() as? NSTextView, editor.string != text {
                editor.string = text
            }
        }

        if isExpanded && context.coordinator.lastFocusRequestID != focusRequestID {
            context.coordinator.lastFocusRequestID = focusRequestID
            let focusBlock: @MainActor () -> Void = { [weak nsView] in
                guard let nsView, nsView.isEditable, let window = nsView.window else { return }
                if !window.isKeyWindow {
                    window.makeKey()
                }
                if window.firstResponder !== nsView.currentEditor() {
                    window.makeFirstResponder(nsView)
                }
                if let editor = nsView.currentEditor() as? NSTextView {
                    editor.insertionPointColor = NSColor.white
                    let end = (editor.string as NSString).length
                    editor.selectedRange = NSRange(location: end, length: 0)
                }
            }
            focusBlock()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { focusBlock() }
            }
        }
    }

    private func applyPlaceholder(to field: NSTextField) {
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.white.withAlphaComponent(0.38),
            ]
        )
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NotchSearchTextField
        var lastFocusRequestID: Int = 0

        init(parent: NotchSearchTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            if let field = obj.object as? NSTextField,
               let editor = field.currentEditor() as? NSTextView {
                editor.insertionPointColor = NSColor.white
            }
            parent.onFocusChanged(true)
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            parent.onFocusChanged(false)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() {
                return false
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                let optionHeld = NSEvent.modifierFlags.contains(.option)
                parent.onSubmit(optionHeld)
                return true
            }
            if commandSelector == #selector(NSResponder.insertTab(_:)) {
                control.window?.makeFirstResponder(nil)
                return true
            }
            return false
        }
    }
}

// MARK: - Compact Inhale Wing Thumbnail

private struct NotchInhaleThumbnail: View {
    let item: ClipboardItem
    let blobs: BlobStorage
    @State private var thumb: NSImage?

    var body: some View {
        Group {
            if item.kind == .color, let c = item.colorDescriptor {
                Circle()
                    .fill(Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: max(c.alpha, 0.35)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.45), lineWidth: 1))
            } else if let resolved = thumb ?? AssetCache.shared.cachedBlobImage(forKey: item.thumbnailBlobKey ?? item.imageBlobKey, maxPixels: 80) {
                Image(nsImage: resolved)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            } else if let appIcon = AssetCache.shared.appIcon(forBundleID: item.sourceAppBundleID) {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: item.kind.sfSymbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
            }
        }
        .task(id: item.id) {
            if item.kind == .image, let key = item.thumbnailBlobKey ?? item.imageBlobKey {
                thumb = await AssetCache.shared.loadBlobImageAsync(forKey: key, blobs: blobs, maxPixels: 80)
            } else if item.kind == .file, let p = item.singleImageFilePath {
                thumb = await AssetCache.shared.loadImageFileThumbnailAsync(forPath: p, maxPixels: 80)
            }
        }
    }
}

// MARK: - Draggable & Clickable OLED Dynamic Island Mini-Card

private struct NotchClipboardCardView: View {
    let item: ClipboardItem
    let blobs: BlobStorage
    let maskSensitive: Bool
    let isHovered: Bool
    let onHoverChanged: (Bool) -> Void
    let onCommit: (PasteMode) -> Void
    let onDragBegan: () -> Void
    let onDragFinished: (RowDragCompletion) -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    @State private var thumbnail: NSImage?
    @State private var isPressed: Bool = false

    private var displayTitle: String {
        if let alias = item.customAlias?.trimmingCharacters(in: .whitespacesAndNewlines), !alias.isEmpty {
            return alias
        }
        if maskSensitive && (item.kind == .text || item.kind == .code || item.kind == .richText),
           let sensitive = SensitiveContentDetector.detect(in: item.plainText) {
            return sensitive.maskedDisplay
        }
        if item.kind == .file && item.filePaths.count == 1, let first = item.filePaths.first {
            return URL(fileURLWithPath: first).lastPathComponent
        }
        return item.title
    }

    var body: some View {
        ZStack {
            cardVisual
                .frame(width: 88, height: 92)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(isHovered ? 0.13 : 0.08))
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            isHovered ? Color.accentColor.opacity(0.75) : Color.white.opacity(0.11),
                            lineWidth: isHovered ? 1.1 : 0.6
                        )
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .scaleEffect(isPressed ? 0.95 : (isHovered ? 1.035 : 1.0))

            NotchCardInteractionRepresentable(
                item: item,
                displayTitle: displayTitle,
                blobs: blobs,
                onPressedChanged: { pressed in
                    withAnimation(.easeOut(duration: 0.09)) { isPressed = pressed }
                },
                onClick: { optionHeld in
                    onCommit(optionHeld ? .plainText : .original)
                },
                onDragBegan: onDragBegan,
                onDragFinished: onDragFinished
            )
            .frame(width: 88, height: 92)
        }
        .onHover { hovering in
            onHoverChanged(hovering)
        }
        .contextMenu {
            Button(L10n.pick(zh: "立即粘贴", en: "Paste Now", ja: "今すぐペースト", ko: "지금 붙여넣기", es: "Pegar ahora")) {
                onCommit(.original)
            }
            Button(L10n.pick(zh: "纯文本粘贴", en: "Paste Plain Text", ja: "プレーンテキストで貼付", ko: "일반 텍스트로 붙여넣기", es: "Pegar sin formato")) {
                onCommit(.plainText)
            }
            Divider()
            Button(item.isPinned
                ? L10n.pick(zh: "取消置顶", en: "Unpin", ja: "ピン留め解除", ko: "고정 해제", es: "Desfijar")
                : L10n.pick(zh: "置顶常用", en: "Pin", ja: "ピン留め", ko: "고정", es: "Fijar")
            ) { onTogglePin() }
            Button(L10n.pick(zh: "删除", en: "Delete", ja: "削除", ko: "삭제", es: "Eliminar"), role: .destructive) {
                onDelete()
            }
        }
        .help(L10n.pick(
            zh: "点击立即粘贴 · 按住拖出到任意窗口（⌥ 点击纯文本）",
            en: "Click to paste · Drag out to any app (⌥-click for plain text)",
            ja: "クリックで即貼付 · 任意のアプリへドラッグ可能",
            ko: "클릭하여 붙여넣기 · 원하는 앱으로 드래그 가능",
            es: "Clic para pegar · Arrastra hacia cualquier app"
        ))
        .task(id: item.id) {
            if item.kind == .image, let key = item.thumbnailBlobKey ?? item.imageBlobKey {
                if let cached = AssetCache.shared.cachedBlobImage(forKey: key, maxPixels: 180) {
                    thumbnail = cached
                } else {
                    thumbnail = await AssetCache.shared.loadBlobImageAsync(forKey: key, blobs: blobs, maxPixels: 180)
                }
            } else if item.kind == .file, let p = item.singleImageFilePath {
                if let cached = AssetCache.shared.cachedImageFileThumbnail(forPath: p, maxPixels: 180) {
                    thumbnail = cached
                } else {
                    thumbnail = await AssetCache.shared.loadImageFileThumbnailAsync(forPath: p, maxPixels: 180)
                }
            } else if item.kind == .file, item.filePaths.count == 1, let p = item.filePaths.first {
                if let cached = FilePreviewService.shared.cachedListThumbnail(forPath: p) {
                    thumbnail = cached
                } else {
                    thumbnail = await FilePreviewService.shared.loadListThumbnail(forPath: p)
                }
            }
        }
    }

    @ViewBuilder
    private var cardVisual: some View {
        if item.kind == .color, let c = item.colorDescriptor {
            VStack(spacing: 7) {
                Circle()
                    .fill(Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: max(c.alpha, 0.35)))
                    .frame(width: 40, height: 40)
                    .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                    .shadow(color: Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: 0.45), radius: 7, y: 2)
                Text(c.hexString)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
            }
            .padding(8)
        } else if let img = thumbnail {
            ZStack(alignment: .bottomLeading) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 88, height: 92)
                    .clipped()

                LinearGradient(
                    colors: [.clear, .black.opacity(0.65)],
                    startPoint: .center,
                    endPoint: .bottom
                )

                HStack(spacing: 3) {
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.orange)
                    }
                    Text(
                        item.kind == .image
                            ? (item.imageWidth != nil && item.imageHeight != nil ? "\(item.imageWidth!)×\(item.imageHeight!)" : "PNG")
                            : displayTitle
                    )
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 5)
            }
        } else {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    if let appIcon = AssetCache.shared.appIcon(forBundleID: item.sourceAppBundleID) {
                        Image(nsImage: appIcon)
                            .resizable()
                            .frame(width: 15, height: 15)
                    } else if item.kind == .file, let p = item.filePaths.first {
                        Image(nsImage: AssetCache.shared.fileIcon(forPath: p))
                            .resizable()
                            .frame(width: 15, height: 15)
                    } else {
                        Image(systemName: item.kind.sfSymbolName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    Spacer(minLength: 0)
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8.5))
                            .foregroundStyle(.orange)
                    }
                }

                Text(displayTitle)
                    .font(item.kind == .code ? .system(size: 10, design: .monospaced) : .system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.90))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                Text(RelativeTimeFormatter.shortString(for: item.updatedAt))
                    .font(.system(size: 8.5).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.42))
                    .lineLimit(1)
            }
            .padding(8)
        }
    }
}

// MARK: - AppKit Bridges: Card Click/Drag-Out & Notch Drop-Catch Receiver

private struct NotchCardInteractionRepresentable: NSViewRepresentable {
    let item: ClipboardItem
    let displayTitle: String
    let blobs: BlobStorage
    let onPressedChanged: (Bool) -> Void
    let onClick: (Bool) -> Void
    let onDragBegan: () -> Void
    let onDragFinished: (RowDragCompletion) -> Void

    func makeNSView(context: Context) -> RowClickAndDragNSView {
        let v = RowClickAndDragNSView()
        update(v)
        return v
    }

    func updateNSView(_ nsView: RowClickAndDragNSView, context: Context) {
        update(nsView)
    }

    private func update(_ v: RowClickAndDragNSView) {
        v.item = item
        v.displayTitle = displayTitle
        v.blobs = blobs
        v.onPressedChanged = onPressedChanged
        v.onClick = onClick
        v.onDragBegan = onDragBegan
        v.onDragOutsideChanged = nil
        v.onDragFinished = onDragFinished
    }
}

private final class NotchDropCatchNSView: NSView {
    var onTargetingChanged: ((Bool) -> Void)?
    var onDropPayload: ((CapturedPayload) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .png, .tiff, .URL, .string])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onTargetingChanged?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onTargetingChanged?(false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard

        // 1. File URLs dropped from Finder / Desktop / Browser
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            let paths = urls.map(\.path)
            let totalBytes: Int64 = urls.reduce(0) { sum, url in
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return sum + Int64(size)
            }
            onDropPayload?(.files(paths: paths, totalByteSize: totalBytes))
            return true
        }

        // 2. Direct PNG / TIFF Image dropped from Browser / Preview / Figma
        if let pngData = pb.data(forType: .png), let dims = imageDimensions(from: pngData) {
            onDropPayload?(.image(pngData: pngData, width: dims.width, height: dims.height))
            return true
        }
        if let tiffData = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiffData),
           let pngData = rep.representation(using: .png, properties: [:]) {
            onDropPayload?(.image(pngData: pngData, width: rep.pixelsWide, height: rep.pixelsHigh))
            return true
        }

        // 3. Web URL or Plain Text dropped into the notch
        if let str = pb.string(forType: .URL) ?? pb.string(forType: .string) {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                onDropPayload?(.text(plainText: trimmed, rtfData: nil, htmlData: nil))
                return true
            }
        }

        onTargetingChanged?(false)
        return false
    }

    private func imageDimensions(from data: Data) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else {
            return nil
        }
        return (w, h)
    }
}
