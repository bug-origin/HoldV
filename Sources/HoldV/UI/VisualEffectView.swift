import AppKit
import SwiftUI

/// Renders a borderless, softly feathered misty frosted-glass surface with zero hard edges.
/// Uses `NSVisualEffectView` (`.hudWindow`, adaptive Light/Dark) masked by a Gaussian-feathered
/// alpha silhouette plus an ultra-soft diffuse ambient shadow underneath.
final class MistyGlassContainerView: NSView {
    let haloInset: CGFloat
    let cornerRadius: CGFloat
    let featherBlur: CGFloat

    private let shadowLayer = CALayer()
    private let effectView = NSVisualEffectView()
    private let hostingView: NSView
    private var lastShadowSize: CGSize = .zero
    private var lastExactMaskSize: CGSize = .zero
    private var isUsingNineSliceMask: Bool = false
    private var isAnimatingExit: Bool = false
    private var motionToken: Int = 0

    private struct MaskCacheKey: Hashable {
        let halo: Int
        let radius: Int
        let blur: Int
    }
    private static var maskCache: [MaskCacheKey: NSImage] = [:]

    init<Content: View>(
        rootView: Content,
        haloInset: CGFloat = 16,
        cornerRadius: CGFloat = 20,
        featherBlur: CGFloat = 7
    ) {
        self.haloInset = haloInset
        self.cornerRadius = cornerRadius
        self.featherBlur = featherBlur

        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        self.hostingView = hosting

        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        // Subtle diffuse ambient haze behind the glass (no crisp box shadow)
        shadowLayer.backgroundColor = NSColor.clear.cgColor
        shadowLayer.shadowOffset = CGSize(width: 0, height: -5)
        shadowLayer.shadowRadius = 18
        layer?.addSublayer(shadowLayer)

        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        addSubview(effectView)
        addSubview(hostingView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        guard bounds.width > haloInset * 2, bounds.height > haloInset * 2 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectView.frame = bounds
        let contentRect = bounds.insetBy(dx: haloInset, dy: haloInset)
        hostingView.frame = contentRect

        if bounds.size != lastShadowSize {
            lastShadowSize = bounds.size
            updateAmbientShadow(contentRect: contentRect)
        }

        // Use cached 9-slice mask for all panels large enough to hold the caps (0ms resize cost!);
        // fall back to exact-size mask only for tiny full-capsule pills like ToastHUD.
        let minNineSliceSide = Self.nineSliceCap(haloInset: haloInset, cornerRadius: cornerRadius, featherBlur: featherBlur) * 2 + 6
        if bounds.width >= minNineSliceSide && bounds.height >= minNineSliceSide {
            if !isUsingNineSliceMask {
                isUsingNineSliceMask = true
                effectView.maskImage = Self.cachedNineSliceMask(
                    haloInset: haloInset,
                    cornerRadius: cornerRadius,
                    featherBlur: featherBlur
                )
            }
        } else if bounds.size != lastExactMaskSize || isUsingNineSliceMask {
            isUsingNineSliceMask = false
            lastExactMaskSize = bounds.size
            effectView.maskImage = Self.renderFeatheredMask(
                size: bounds.size,
                contentRect: contentRect,
                cornerRadius: cornerRadius,
                featherBlur: featherBlur
            )
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let contentRect = bounds.insetBy(dx: haloInset, dy: haloInset)
        if contentRect.width > 0, contentRect.height > 0 {
            updateAmbientShadow(contentRect: contentRect)
        }
    }

    private func updateAmbientShadow(contentRect: CGRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        shadowLayer.frame = bounds
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = isDark ? 0.28 : 0.08
        shadowLayer.shadowPath = CGPath(
            roundedRect: contentRect.insetBy(dx: 2, dy: 2),
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
    }

    private static func nineSliceCap(haloInset: CGFloat, cornerRadius: CGFloat, featherBlur: CGFloat) -> CGFloat {
        ceil(haloInset + cornerRadius + ceil(featherBlur) + 2)
    }

    /// Creates a tiny Retina 9-slice (`capInsets`) feathered alpha mask cached once per configuration.
    /// Stretching the straight center strip gives pixel-identical Gaussian-feathered edges at ANY
    /// window size with ZERO CPU bitmap rasterization during open or resize animations.
    private static func cachedNineSliceMask(
        haloInset: CGFloat,
        cornerRadius: CGFloat,
        featherBlur: CGFloat
    ) -> NSImage? {
        let key = MaskCacheKey(
            halo: Int(haloInset.rounded()),
            radius: Int(cornerRadius.rounded()),
            blur: Int(featherBlur.rounded())
        )
        if let cached = maskCache[key] {
            return cached
        }

        let cap = nineSliceCap(haloInset: haloInset, cornerRadius: cornerRadius, featherBlur: featherBlur)
        let centerSpan: CGFloat = 6
        let side = cap * 2 + centerSpan
        let size = CGSize(width: side, height: side)
        let contentRect = CGRect(
            x: haloInset,
            y: haloInset,
            width: side - haloInset * 2,
            height: side - haloInset * 2
        )

        guard let image = renderFeatheredMask(
            size: size,
            contentRect: contentRect,
            cornerRadius: cornerRadius,
            featherBlur: featherBlur
        ) else {
            return nil
        }
        image.capInsets = NSEdgeInsets(top: cap, left: cap, bottom: cap, right: cap)
        image.resizingMode = .stretch
        maskCache[key] = image
        return image
    }

    private static func renderFeatheredMask(
        size: CGSize,
        contentRect: CGRect,
        cornerRadius: CGFloat,
        featherBlur: CGFloat
    ) -> NSImage? {
        let scale: CGFloat = 2.0
        let pixelW = max(1, Int((size.width * scale).rounded()))
        let pixelH = max(1, Int((size.height * scale).rounded()))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: pixelW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.scaleBy(x: scale, y: scale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let clampedRadius = min(cornerRadius, min(contentRect.width, contentRect.height) / 2)
        let path = CGPath(
            roundedRect: contentRect,
            cornerWidth: clampedRadius,
            cornerHeight: clampedRadius,
            transform: nil
        )

        ctx.saveGState()
        ctx.setShadow(
            offset: .zero,
            blur: featherBlur,
            color: CGColor(gray: 0, alpha: 0.92)
        )
        ctx.addPath(path)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1.0))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.addPath(path)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1.0))
        ctx.fillPath()

        guard let cgImage = ctx.makeImage() else { return nil }
        let image = NSImage(cgImage: cgImage, size: size)
        image.isTemplate = false
        return image
    }

    // MARK: - Interruptible GPU Spring Enter / Smooth Exit Motion
    // Uses `window.animator().alphaValue` for fade (preserving live NSVisualEffectView behind-window blur
    // with zero frame-0 glass snap) paired with GPU-composited `CALayer.transform` motion.

    private static let appleEaseOut = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
    private static let appleExit = CAMediaTimingFunction(controlPoints: 0.32, 0.0, 0.18, 1.0)

    /// Origin-aware spring materialize transition for Window 1 (Main History Panel) & floating pills.
    /// Always starts cleanly from hidden state unless actively interrupting an in-flight exit animation.
    func animateEnter(fromTop: Bool, reduceMotion: Bool) {
        guard let layer else { return }
        let wasExiting = isAnimatingExit
        isAnimatingExit = false
        motionToken &+= 1

        let liveTransform = wasExiting ? layer.presentation()?.transform : nil

        layer.removeAnimation(forKey: "ep_exit")
        layer.removeAnimation(forKey: "ep_enter_transform")
        layer.removeAnimation(forKey: "ep_enter")
        layer.opacity = 1.0

        let fadeDuration: CFTimeInterval = reduceMotion ? 0.11 : 0.14
        if let window {
            if !wasExiting {
                window.alphaValue = 0.0
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = fadeDuration
                ctx.timingFunction = Self.appleEaseOut
                window.animator().alphaValue = 1.0
            }
        }

        if reduceMotion {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = CATransform3DIdentity
            CATransaction.commit()
            return
        }

        let w = max(bounds.width, 160)
        let h = max(bounds.height, 64)
        let dy: CGFloat = fromTop ? 10 : -10
        // AppKit layer anchorPoint is (0, 0) bottom-left, so top-center is (w*0.5, h*0.88)
        let pivotX: CGFloat = w * 0.5
        let pivotY: CGFloat = fromTop ? (h * 0.88) : (h * 0.12)
        let startTransform = liveTransform ?? Self.pivotScaleTranslate(
            scale: 0.942,
            tx: 0,
            ty: dy,
            pivotX: pivotX,
            pivotY: pivotY
        )

        // Critically-near-damped GPU spring (ζ ≈ 0.93): crisp initial acceleration, silky settle, zero sloppy bounce
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = startTransform
        spring.toValue = CATransform3DIdentity
        spring.mass = 1.0
        spring.stiffness = 460
        spring.damping = 40
        spring.initialVelocity = 0
        spring.duration = min(spring.settlingDuration, 0.34)
        spring.isRemovedOnCompletion = true

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DIdentity
        CATransaction.commit()
        layer.add(spring, forKey: "ep_enter_transform")
    }

    /// Symmetric smooth dismiss transition returning gently toward the trigger origin.
    func animateExit(
        toTop: Bool,
        duration: CFTimeInterval = 0.20,
        reduceMotion: Bool,
        completion: @escaping @MainActor () -> Void
    ) {
        let w = max(bounds.width, 160)
        let h = max(bounds.height, 64)
        let dy: CGFloat = toTop ? 10 : -10
        let endTransform = Self.pivotScaleTranslate(
            scale: 0.945,
            tx: 0,
            ty: dy,
            pivotX: w * 0.5,
            pivotY: toTop ? (h * 0.88) : (h * 0.12)
        )
        runSmoothExit(
            endTransform: endTransform,
            duration: reduceMotion ? min(duration, 0.10) : duration,
            reduceMotion: reduceMotion,
            animKey: "ep_exit",
            completion: completion
        )
    }

    /// Horizontal directional spring emerge for Window 2 (Side Quick Peek card),
    /// gliding smoothly out from behind Window 1's adjacent frosted edge.
    func animateSideEnter(fromLeft: Bool, reduceMotion: Bool) {
        guard let layer else { return }
        let wasExiting = isAnimatingExit
        isAnimatingExit = false
        motionToken &+= 1

        let liveTransform = wasExiting ? layer.presentation()?.transform : nil

        layer.removeAnimation(forKey: "ep_side_exit")
        layer.removeAnimation(forKey: "ep_side_enter_transform")
        layer.removeAnimation(forKey: "ep_side_enter")
        layer.opacity = 1.0

        let fadeDuration: CFTimeInterval = reduceMotion ? 0.11 : 0.15
        if let window {
            if !wasExiting {
                window.alphaValue = 0.0
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = fadeDuration
                ctx.timingFunction = Self.appleEaseOut
                window.animator().alphaValue = 1.0
            }
        }

        if reduceMotion {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = CATransform3DIdentity
            CATransaction.commit()
            return
        }

        let w = max(bounds.width, 240)
        let h = max(bounds.height, 160)
        let dx: CGFloat = fromLeft ? -18 : 18
        // Anchor horizontally on the edge touching Window 1, vertically centered
        let pivotX: CGFloat = fromLeft ? (w * 0.08) : (w * 0.92)
        let pivotY: CGFloat = h * 0.5
        let startTransform = liveTransform ?? Self.pivotScaleTranslate(
            scale: 0.946,
            tx: dx,
            ty: 0,
            pivotX: pivotX,
            pivotY: pivotY
        )

        // Slightly softer spring than Window 1 (ζ ≈ 0.92) for natural trailing follow-through
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = startTransform
        spring.toValue = CATransform3DIdentity
        spring.mass = 1.0
        spring.stiffness = 380
        spring.damping = 36
        spring.initialVelocity = 0
        spring.duration = min(spring.settlingDuration, 0.36)
        spring.isRemovedOnCompletion = true

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DIdentity
        CATransaction.commit()
        layer.add(spring, forKey: "ep_side_enter_transform")
    }

    /// Symmetric tuck-back for Window 2 (glides cleanly back behind Window 1's side edge).
    func animateSideExit(
        toLeft: Bool,
        duration: CFTimeInterval = 0.19,
        reduceMotion: Bool,
        completion: @escaping @MainActor () -> Void
    ) {
        let w = max(bounds.width, 240)
        let h = max(bounds.height, 160)
        let dx: CGFloat = toLeft ? -18 : 18
        let endTransform = Self.pivotScaleTranslate(
            scale: 0.945,
            tx: dx,
            ty: 0,
            pivotX: toLeft ? (w * 0.08) : (w * 0.92),
            pivotY: h * 0.5
        )
        runSmoothExit(
            endTransform: endTransform,
            duration: reduceMotion ? min(duration, 0.10) : duration,
            reduceMotion: reduceMotion,
            animKey: "ep_side_exit",
            completion: completion
        )
    }

    /// Vertical dock emerge for Window 3 (Repeat Count card),
    /// gliding smoothly out from behind the bottom (or top) edge of the Content Preview Card.
    func animateDockEnter(fromTop: Bool, reduceMotion: Bool) {
        guard let layer else { return }
        let wasExiting = isAnimatingExit
        isAnimatingExit = false
        motionToken &+= 1

        let liveTransform = wasExiting ? layer.presentation()?.transform : nil

        layer.removeAnimation(forKey: "ep_dock_exit")
        layer.removeAnimation(forKey: "ep_dock_enter_transform")
        layer.opacity = 1.0

        let fadeDuration: CFTimeInterval = reduceMotion ? 0.11 : 0.15
        if let window {
            if !wasExiting {
                window.alphaValue = 0.0
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = fadeDuration
                ctx.timingFunction = Self.appleEaseOut
                window.animator().alphaValue = 1.0
            }
        }

        if reduceMotion {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = CATransform3DIdentity
            CATransaction.commit()
            return
        }

        let w = max(bounds.width, 160)
        let h = max(bounds.height, 64)
        let dy: CGFloat = fromTop ? 18 : -18
        let pivotX: CGFloat = w * 0.5
        let pivotY: CGFloat = fromTop ? (h * 0.92) : (h * 0.08)
        let startTransform = liveTransform ?? Self.pivotScaleTranslate(
            scale: 0.935,
            tx: 0,
            ty: dy,
            pivotX: pivotX,
            pivotY: pivotY
        )

        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = startTransform
        spring.toValue = CATransform3DIdentity
        spring.mass = 1.0
        spring.stiffness = 420
        spring.damping = 36
        spring.initialVelocity = 0
        spring.duration = min(spring.settlingDuration, 0.34)
        spring.isRemovedOnCompletion = true

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DIdentity
        CATransaction.commit()
        layer.add(spring, forKey: "ep_dock_enter_transform")
    }

    /// Symmetric vertical tuck-back for Window 3 (glides smoothly back behind the Content Preview Card).
    func animateDockExit(
        toTop: Bool,
        duration: CFTimeInterval = 0.20,
        reduceMotion: Bool,
        completion: @escaping @MainActor () -> Void
    ) {
        let w = max(bounds.width, 160)
        let h = max(bounds.height, 64)
        let dy: CGFloat = toTop ? 18 : -18
        let endTransform = Self.pivotScaleTranslate(
            scale: 0.935,
            tx: 0,
            ty: dy,
            pivotX: w * 0.5,
            pivotY: toTop ? (h * 0.92) : (h * 0.08)
        )
        runSmoothExit(
            endTransform: endTransform,
            duration: reduceMotion ? min(duration, 0.10) : duration,
            reduceMotion: reduceMotion,
            animKey: "ep_dock_exit",
            completion: completion
        )
    }

    private func runSmoothExit(
        endTransform: CATransform3D,
        duration: CFTimeInterval,
        reduceMotion: Bool,
        animKey: String,
        completion: @escaping @MainActor () -> Void
    ) {
        guard let layer else {
            completion()
            return
        }

        isAnimatingExit = true
        motionToken &+= 1
        let token = motionToken

        let liveTransform = layer.presentation()?.transform ?? layer.transform
        layer.removeAllAnimations()
        layer.opacity = 1.0

        if !reduceMotion {
            let transformAnim = CABasicAnimation(keyPath: "transform")
            transformAnim.fromValue = liveTransform
            transformAnim.toValue = endTransform
            transformAnim.duration = duration
            transformAnim.timingFunction = Self.appleExit
            transformAnim.isRemovedOnCompletion = true

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = endTransform
            CATransaction.commit()
            layer.add(transformAnim, forKey: animKey)
        }

        if let window {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = duration
                ctx.timingFunction = Self.appleExit
                window.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, self.motionToken == token else { return }
                    self.isAnimatingExit = false
                    completion()
                }
            })
        } else {
            isAnimatingExit = false
            completion()
        }
    }

    /// Resets layer transform/opacity and window alpha cleanly after orderOut or immediate hide.
    func resetMotionState() {
        motionToken &+= 1
        isAnimatingExit = false
        layer?.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.transform = CATransform3DIdentity
        layer?.opacity = 1.0
        CATransaction.commit()
        window?.alphaValue = 1.0
    }

    private static func pivotScaleTranslate(
        scale: CGFloat,
        tx: CGFloat,
        ty: CGFloat,
        pivotX: CGFloat,
        pivotY: CGFloat
    ) -> CATransform3D {
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, tx + pivotX, ty + pivotY, 0)
        t = CATransform3DScale(t, scale, scale, 1.0)
        t = CATransform3DTranslate(t, -pivotX, -pivotY, 0)
        return t
    }
}

enum GlassSurfaceFactory {
    static let mainHaloInset: CGFloat = 18
    static let peekHaloInset: CGFloat = 16
    static let toastHaloInset: CGFloat = 14

    static func makePanelContentView<Content: View>(
        rootView: Content,
        haloInset: CGFloat = mainHaloInset,
        cornerRadius: CGFloat = 20,
        featherBlur: CGFloat = 7
    ) -> NSView {
        MistyGlassContainerView(
            rootView: rootView,
            haloInset: haloInset,
            cornerRadius: cornerRadius,
            featherBlur: featherBlur
        )
    }
}

/// Deterministic AppKit-backed search field that cleanly grabs first-responder focus
/// inside a non-activating NSPanel without SwiftUI @FocusState flakiness.
struct PanelSearchTextField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var focusTrigger: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13, weight: .regular)
        field.textColor = .labelColor
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: NSColor.secondaryLabelColor.withAlphaComponent(0.62),
                .font: NSFont.systemFont(ofSize: 13, weight: .regular)
            ]
        )
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if nsView.placeholderAttributedString?.string != placeholder {
            nsView.placeholderAttributedString = NSAttributedString(
                string: placeholder,
                attributes: [
                    .foregroundColor: NSColor.secondaryLabelColor.withAlphaComponent(0.62),
                    .font: NSFont.systemFont(ofSize: 13, weight: .regular)
                ]
            )
        }
        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async {
                guard let window = nsView.window, window.isVisible else { return }
                window.makeKey()
                window.makeFirstResponder(nsView)
                if let editor = nsView.currentEditor() {
                    editor.selectedRange = NSRange(location: nsView.stringValue.count, length: 0)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PanelSearchTextField
        var lastFocusTrigger: Int = -1

        init(_ parent: PanelSearchTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.moveUp(_:))
                || commandSelector == #selector(NSResponder.moveDown(_:))
                || commandSelector == #selector(NSResponder.insertNewline(_:))
                || commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                return true
            }
            return false
        }
    }
}

/// Borderless AppKit cell that vertically centers single-line text, placeholders,
/// and the active field editor (`NSTextView`) pixel-accurately within its full control height.
private final class VerticallyCenteredTextFieldCell: NSTextFieldCell {
    private func centeredRect(for bounds: NSRect) -> NSRect {
        let contentHeight = cellSize(
            forBounds: NSRect(x: 0, y: 0, width: bounds.width, height: .greatestFiniteMagnitude)
        ).height
        let textHeight = min(bounds.height, ceil(contentHeight))
        // Round to half-point (exact physical pixel on Retina 2x displays)
        let yOffset = max(0, ((bounds.height - textHeight) * 0.5 * 2.0).rounded() / 2.0)
        return NSRect(
            x: bounds.origin.x,
            y: bounds.origin.y + yOffset,
            width: bounds.width,
            height: textHeight
        )
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        centeredRect(for: super.titleRect(forBounds: rect))
    }

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        centeredRect(for: super.drawingRect(forBounds: rect))
    }

    override func edit(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        event: NSEvent?
    ) {
        super.edit(withFrame: centeredRect(for: rect), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(
        withFrame rect: NSRect,
        in controlView: NSView,
        editor textObj: NSText,
        delegate: Any?,
        start selStart: Int,
        length selLength: Int
    ) {
        super.select(
            withFrame: centeredRect(for: rect),
            in: controlView,
            editor: textObj,
            delegate: delegate,
            start: selStart,
            length: selLength
        )
    }
}

/// Deterministic AppKit-backed digits-only numeric input for the Repeat Count dock inside a non-activating NSPanel.
struct RepeatCountTextField: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var placeholder: String
    var focusTrigger: Int
    var isActive: Bool = true
    var maxValue: Int = 999

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.cell = VerticallyCenteredTextFieldCell(textCell: "")
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.alignment = .left
        field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        field.textColor = .labelColor
        field.placeholderAttributedString = Self.makePlaceholder(placeholder)
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.lineBreakMode = .byClipping
        field.delegate = context.coordinator
        return field
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width ?? 64,
            height: proposal.height ?? 32
        )
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if nsView.placeholderAttributedString?.string != placeholder {
            nsView.placeholderAttributedString = Self.makePlaceholder(placeholder)
        }
        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async {
                guard context.coordinator.parent.isActive,
                      let window = nsView.window,
                      window.isVisible else { return }
                window.makeKey()
                window.makeFirstResponder(nsView)
                if let editor = nsView.currentEditor() {
                    editor.selectedRange = NSRange(location: nsView.stringValue.count, length: 0)
                }
            }
        }
    }

    private static func makePlaceholder(_ string: String) -> NSAttributedString {
        NSAttributedString(
            string: string,
            attributes: [
                .foregroundColor: NSColor.secondaryLabelColor.withAlphaComponent(0.62),
                .font: NSFont.systemFont(ofSize: 12, weight: .regular)
            ]
        )
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: RepeatCountTextField
        var lastFocusTrigger: Int = -1

        init(_ parent: RepeatCountTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            parent.isFocused = true
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            parent.isFocused = false
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let rawDigits = field.stringValue.filter { $0.isASCII && $0.isNumber }
            let trimmedZeros = String(rawDigits.drop(while: { $0 == "0" }))
            let capped = String(trimmedZeros.prefix(3))
            let sanitized: String
            if let num = Int(capped), num > parent.maxValue {
                sanitized = "\(parent.maxValue)"
            } else {
                sanitized = capped
            }
            if field.stringValue != sanitized {
                field.stringValue = sanitized
            }
            if parent.text != sanitized {
                parent.text = sanitized
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.moveUp(_:))
                || commandSelector == #selector(NSResponder.moveDown(_:))
                || commandSelector == #selector(NSResponder.insertNewline(_:))
                || commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                return true
            }
            return false
        }
    }
}

/// Renders true formatted RTF/HTML NSAttributedString content inside the Quick Peek card.
struct RichTextPreviewView: NSViewRepresentable {
    let attributedString: NSAttributedString

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.autohidesScrollers = true

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 2, height: 4)
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else { return }
        textView.textStorage?.setAttributedString(attributedString)
    }
}

/// Subtle light/dark checkerboard backdrop for inspecting transparent colors & images.
struct CheckerboardBackdrop: View {
    var tileSize: CGFloat = 7

    var body: some View {
        Canvas { context, size in
            let light = Color.primary.opacity(0.03)
            let dark = Color.primary.opacity(0.08)
            let cols = Int(ceil(size.width / tileSize))
            let rows = Int(ceil(size.height / tileSize))
            for row in 0..<rows {
                for col in 0..<cols {
                    let rect = CGRect(
                        x: CGFloat(col) * tileSize,
                        y: CGFloat(row) * tileSize,
                        width: tileSize,
                        height: tileSize
                    )
                    context.fill(Path(rect), with: .color((row + col).isMultiple(of: 2) ? light : dark))
                }
            }
        }
    }
}
