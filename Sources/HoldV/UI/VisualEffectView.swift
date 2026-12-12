import AppKit
import SwiftUI

private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@available(macOS 26.0, *)
private final class FirstMouseGlassEffectView: NSGlassEffectView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Renders a borderless frosted-glass surface with zero hard shadow-cut edges.
/// Uses native `NSGlassEffectView` on macOS 26+ (hosting content cleanly inside `glass.contentView`)
/// or Gaussian-feathered `NSVisualEffectView` (`.hudWindow`) on macOS 14–15, backed by a pure GPU
/// hollowed `CALayer.shadowPath` ambient shadow (`contents == nil`) that fades to exact 0/255 well
/// before window bounds, softly suppresses sibling-facing edges across twin-panel gaps, and remains
/// 100% click-through in macOS WindowServer so adjacent floating panels never steal pointer events.
final class MistyGlassContainerView: NSView {
    struct ShadowSuppressedEdges: OptionSet, Hashable {
        let rawValue: Int
        static let left = ShadowSuppressedEdges(rawValue: 1 << 0)
        static let right = ShadowSuppressedEdges(rawValue: 1 << 1)
        static let top = ShadowSuppressedEdges(rawValue: 1 << 2)
        static let bottom = ShadowSuppressedEdges(rawValue: 1 << 3)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    let haloInset: CGFloat
    let cornerRadius: CGFloat
    let featherBlur: CGFloat

    /// Edges facing an adjacent sibling floating panel (e.g. Main List ↔ Quick Peek 8pt apart).
    /// Shadow smoothly fades to exact 0/255 inside the gap so sibling windows never paint shadow
    /// bands onto each other or steal pointer events.
    var shadowSuppressedEdges: ShadowSuppressedEdges = [] {
        didSet {
            guard oldValue != shadowSuppressedEdges else { return }
            let contentRect = bounds.insetBy(dx: haloInset, dy: haloInset)
            if contentRect.width > 0, contentRect.height > 0 {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                updateAmbientShadow(contentRect: contentRect)
                CATransaction.commit()
            }
        }
    }

    // Pure GPU hollowed shadow stack (`contents == nil` everywhere -> 100% WindowServer click-through!)
    private let shadowOuterContainer = CALayer()
    private let shadowPunchoutMask = CAShapeLayer()
    private let shadowHFadeContainer = CALayer()
    private let shadowHFadeMask = CAGradientLayer()
    private let shadowVFadeContainer = CALayer()
    private let shadowVFadeMask = CAGradientLayer()
    private let diffuseShadowLayer = CALayer()
    private let contactShadowLayer = CALayer()

    private let effectView = NSVisualEffectView()
    private var nativeLiquidGlassView: NSView?
    private let hostingView: NSView
    private var lastShadowSignature: ShadowRenderSignature?
    private var lastExactMaskSize: CGSize = .zero
    private var activeMaskMode: MaskMode = .none
    private var isAnimatingExit: Bool = false
    private var motionToken: Int = 0

    private enum MaskMode: Equatable {
        case none
        case nineSlice
        case horizontalThreeSlice(height: Int)
        case exact
    }

    private struct ShadowRenderSignature: Equatable {
        let width: Int
        let height: Int
        let isDark: Bool
        let suppressed: ShadowSuppressedEdges
    }

    private struct MaskCacheKey: Hashable {
        let halo: Int
        let radius: Int
        let blur: Int
    }
    private struct HorizontalMaskCacheKey: Hashable {
        let height: Int
        let halo: Int
        let radius: Int
        let blur: Int
    }
    private static var maskCache: [MaskCacheKey: NSImage] = [:]
    private static var horizontalMaskCache: [HorizontalMaskCacheKey: NSImage] = [:]

    init<Content: View>(
        rootView: Content,
        haloInset: CGFloat = GlassSurfaceFactory.mainHaloInset,
        cornerRadius: CGFloat = 20,
        featherBlur: CGFloat = 7
    ) {
        self.haloInset = haloInset
        self.cornerRadius = cornerRadius
        self.featherBlur = featherBlur

        let hosting = FirstMouseHostingView(rootView: rootView)
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        self.hostingView = hosting

        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        // Pure GPU hollowed `CALayer.shadowPath` ambient drop shadow (0 CPU bitmaps, 0 interior bleed,
        // and `contents == nil` across the entire 36pt halo so WindowServer passes all halo clicks through!)
        shadowOuterContainer.backgroundColor = nil
        shadowOuterContainer.masksToBounds = false
        shadowPunchoutMask.fillRule = .evenOdd
        shadowPunchoutMask.fillColor = NSColor.white.cgColor
        shadowOuterContainer.mask = shadowPunchoutMask

        shadowHFadeContainer.backgroundColor = nil
        shadowHFadeContainer.masksToBounds = false
        shadowHFadeMask.startPoint = CGPoint(x: 0.0, y: 0.5)
        shadowHFadeMask.endPoint = CGPoint(x: 1.0, y: 0.5)

        shadowVFadeContainer.backgroundColor = nil
        shadowVFadeContainer.masksToBounds = false
        shadowVFadeMask.startPoint = CGPoint(x: 0.5, y: 0.0)
        shadowVFadeMask.endPoint = CGPoint(x: 0.5, y: 1.0)

        diffuseShadowLayer.backgroundColor = nil
        diffuseShadowLayer.shadowColor = NSColor.black.cgColor
        contactShadowLayer.backgroundColor = nil
        contactShadowLayer.shadowColor = NSColor.black.cgColor

        shadowVFadeContainer.addSublayer(diffuseShadowLayer)
        shadowVFadeContainer.addSublayer(contactShadowLayer)
        shadowHFadeContainer.addSublayer(shadowVFadeContainer)
        shadowOuterContainer.addSublayer(shadowHFadeContainer)
        layer?.addSublayer(shadowOuterContainer)

        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true

        if #available(macOS 26.0, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let glass = FirstMouseGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.style = .regular
            glass.wantsLayer = true
            glass.contentView = hostingView
            self.nativeLiquidGlassView = glass
            addSubview(glass)
        } else {
            addSubview(effectView)
            addSubview(hostingView)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = superview.map { convert(point, from: $0) } ?? point
        let contentRect = bounds.insetBy(dx: haloInset, dy: haloInset)
        guard contentRect.contains(localPoint) else { return nil }
        return super.hitTest(point)
    }

    override func layout() {
        super.layout()
        guard bounds.width > haloInset * 2, bounds.height > haloInset * 2 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let contentRect = bounds.insetBy(dx: haloInset, dy: haloInset)

        if let glass = nativeLiquidGlassView {
            glass.frame = contentRect
            updateAmbientShadow(contentRect: contentRect)
            CATransaction.commit()
            return
        }

        hostingView.frame = contentRect
        effectView.frame = bounds
        updateAmbientShadow(contentRect: contentRect)

        // Use cached 9-slice mask for panels large enough to hold caps (0ms resize cost!),
        // or cached horizontal 3-slice mask for compact pills like ToastHUD (zero CPU Gaussian blur on width changes!).
        let cap = Self.nineSliceCap(haloInset: haloInset, cornerRadius: cornerRadius, featherBlur: featherBlur)
        let minNineSliceSide = cap * 2 + 6
        if bounds.width >= minNineSliceSide && bounds.height >= minNineSliceSide {
            if activeMaskMode != .nineSlice {
                activeMaskMode = .nineSlice
                effectView.maskImage = Self.cachedNineSliceMask(
                    haloInset: haloInset,
                    cornerRadius: cornerRadius,
                    featherBlur: featherBlur
                )
            }
        } else if bounds.width >= minNineSliceSide && bounds.height < 96 {
            let roundedH = Int(bounds.height.rounded())
            let mode: MaskMode = .horizontalThreeSlice(height: roundedH)
            if activeMaskMode != mode {
                activeMaskMode = mode
                effectView.maskImage = Self.cachedHorizontalThreeSliceMask(
                    height: CGFloat(roundedH),
                    haloInset: haloInset,
                    cornerRadius: cornerRadius,
                    featherBlur: featherBlur
                )
            }
        } else if bounds.size != lastExactMaskSize || activeMaskMode != .exact {
            activeMaskMode = .exact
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
        lastShadowSignature = nil
        let contentRect = bounds.insetBy(dx: haloInset, dy: haloInset)
        if contentRect.width > 0, contentRect.height > 0 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updateAmbientShadow(contentRect: contentRect)
            CATransaction.commit()
        }
    }

    private func updateAmbientShadow(contentRect: CGRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let signature = ShadowRenderSignature(
            width: Int(bounds.width.rounded()),
            height: Int(bounds.height.rounded()),
            isDark: isDark,
            suppressed: shadowSuppressedEdges
        )

        shadowOuterContainer.frame = bounds
        shadowPunchoutMask.frame = bounds
        shadowHFadeContainer.frame = bounds
        shadowHFadeMask.frame = bounds
        shadowVFadeContainer.frame = bounds
        shadowVFadeMask.frame = bounds
        diffuseShadowLayer.frame = bounds
        contactShadowLayer.frame = bounds

        guard signature != lastShadowSignature else { return }
        lastShadowSignature = signature

        let innerRect = contentRect.insetBy(dx: 1.0, dy: 1.0)
        guard innerRect.width > 1, innerRect.height > 1 else {
            diffuseShadowLayer.shadowPath = nil
            contactShadowLayer.shadowPath = nil
            return
        }

        let clampedRadius = min(max(0, cornerRadius - 1.0), min(innerRect.width, innerRect.height) * 0.5)
        let cardPath = CGPath(
            roundedRect: innerRect,
            cornerWidth: clampedRadius,
            cornerHeight: clampedRadius,
            transform: nil
        )

        // 1. Punch out the card interior via an even-odd CAShapeLayer mask so ZERO shadow
        //    darkens behind translucent glass while keeping every layer `contents == nil`.
        let punchout = CGMutablePath()
        punchout.addRect(bounds)
        punchout.addPath(cardPath)
        shadowPunchoutMask.path = punchout

        // 2. Pure GPU CALayer.shadowPath ambient + close-contact shadows (0 CPU bitmaps,
        //    zero rectangular halo clipping, and 100% WindowServer click-through across halo!)
        let (offsetY, diffuseRadius, contactRadius) = Self.shadowMetrics(for: haloInset)
        diffuseShadowLayer.shadowPath = cardPath
        diffuseShadowLayer.shadowOffset = CGSize(width: 0, height: offsetY)
        diffuseShadowLayer.shadowRadius = diffuseRadius
        diffuseShadowLayer.shadowOpacity = isDark ? 0.22 : 0.13

        contactShadowLayer.shadowPath = cardPath
        contactShadowLayer.shadowOffset = CGSize(width: 0, height: -1.5)
        contactShadowLayer.shadowRadius = contactRadius
        contactShadowLayer.shadowOpacity = isDark ? 0.12 : 0.065

        // 3. Smoothly fade out sibling-facing shadow edges strictly inside the 8pt gap via
        //    GPU CAGradientLayer masks so twin panels never cast shadow bands onto each other.
        let fadeSpan: CGFloat = 6.5
        let opaque = NSColor.white.cgColor
        let clear = NSColor.clear.cgColor

        let suppressLeft = shadowSuppressedEdges.contains(.left)
        let suppressRight = shadowSuppressedEdges.contains(.right)
        if (suppressLeft || suppressRight), bounds.width > 1 {
            let w = bounds.width
            var colors: [CGColor] = []
            var locations: [NSNumber] = []
            if suppressLeft {
                let x0 = max(0, min(1, (contentRect.minX - fadeSpan) / w))
                let x1 = max(x0, min(1, contentRect.minX / w))
                colors.append(contentsOf: [clear, clear, opaque])
                locations.append(contentsOf: [0.0, NSNumber(value: Double(x0)), NSNumber(value: Double(x1))])
            } else {
                colors.append(opaque)
                locations.append(0.0)
            }
            if suppressRight {
                let x2 = max(0, min(1, contentRect.maxX / w))
                let x3 = max(x2, min(1, (contentRect.maxX + fadeSpan) / w))
                colors.append(contentsOf: [opaque, clear, clear])
                locations.append(contentsOf: [NSNumber(value: Double(x2)), NSNumber(value: Double(x3)), 1.0])
            } else {
                colors.append(opaque)
                locations.append(1.0)
            }
            shadowHFadeMask.colors = colors
            shadowHFadeMask.locations = locations
            shadowHFadeContainer.mask = shadowHFadeMask
        } else {
            shadowHFadeContainer.mask = nil
        }

        let suppressBottom = shadowSuppressedEdges.contains(.bottom)
        let suppressTop = shadowSuppressedEdges.contains(.top)
        if (suppressBottom || suppressTop), bounds.height > 1 {
            let h = bounds.height
            var colors: [CGColor] = []
            var locations: [NSNumber] = []
            if suppressBottom {
                let y0 = max(0, min(1, (contentRect.minY - fadeSpan) / h))
                let y1 = max(y0, min(1, contentRect.minY / h))
                colors.append(contentsOf: [clear, clear, opaque])
                locations.append(contentsOf: [0.0, NSNumber(value: Double(y0)), NSNumber(value: Double(y1))])
            } else {
                colors.append(opaque)
                locations.append(0.0)
            }
            if suppressTop {
                let y2 = max(0, min(1, contentRect.maxY / h))
                let y3 = max(y2, min(1, (contentRect.maxY + fadeSpan) / h))
                colors.append(contentsOf: [opaque, clear, clear])
                locations.append(contentsOf: [NSNumber(value: Double(y2)), NSNumber(value: Double(y3)), 1.0])
            } else {
                colors.append(opaque)
                locations.append(1.0)
            }
            shadowVFadeMask.colors = colors
            shadowVFadeMask.locations = locations
            shadowVFadeContainer.mask = shadowVFadeMask
        } else {
            shadowVFadeContainer.mask = nil
        }
    }

    /// Calibrated CoreAnimation `shadowRadius` metrics guaranteed to decay to exact `0/255`
    /// well inside `haloInset` (zero rectangular window-edge clipping even on pure `#FFFFFF`).
    private static func shadowMetrics(for haloInset: CGFloat) -> (offsetY: CGFloat, diffuseRadius: CGFloat, contactRadius: CGFloat) {
        let offsetY = -min(5.0, max(2.0, floor(haloInset * 0.14)))
        let diffuseRadius = max(5.0, min(14.0, floor((haloInset - abs(offsetY) - 3.0) * 0.44)))
        let contactRadius = min(4.0, max(2.0, diffuseRadius * 0.30))
        return (offsetY, diffuseRadius, contactRadius)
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

    /// Creates a cached Retina horizontal 3-slice feathered mask for compact pills (e.g. ToastHUD height ~68pt),
    /// eliminating per-toast CPU Gaussian shadow rasterization when pill width varies.
    private static func cachedHorizontalThreeSliceMask(
        height: CGFloat,
        haloInset: CGFloat,
        cornerRadius: CGFloat,
        featherBlur: CGFloat
    ) -> NSImage? {
        let roundedH = Int(height.rounded())
        let key = HorizontalMaskCacheKey(
            height: roundedH,
            halo: Int(haloInset.rounded()),
            radius: Int(cornerRadius.rounded()),
            blur: Int(featherBlur.rounded())
        )
        if let cached = horizontalMaskCache[key] {
            return cached
        }

        let effectiveRadius = min(cornerRadius, max(0, (height - haloInset * 2) * 0.5))
        let hCap = ceil(haloInset + effectiveRadius + ceil(featherBlur) + 2)
        let width = hCap * 2 + 6
        let size = CGSize(width: width, height: height)
        let contentRect = CGRect(
            x: haloInset,
            y: haloInset,
            width: max(2, width - haloInset * 2),
            height: max(2, height - haloInset * 2)
        )
        guard let image = renderFeatheredMask(
            size: size,
            contentRect: contentRect,
            cornerRadius: effectiveRadius,
            featherBlur: featherBlur
        ) else {
            return nil
        }
        image.capInsets = NSEdgeInsets(top: 0, left: hCap, bottom: 0, right: hCap)
        image.resizingMode = .stretch
        if horizontalMaskCache.count >= 16 {
            horizontalMaskCache.removeAll(keepingCapacity: true)
        }
        horizontalMaskCache[key] = image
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

        let fadeDuration: CFTimeInterval = reduceMotion ? 0.10 : 0.13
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
        let dy: CGFloat = fromTop ? 16 : -16
        // AppKit layer anchorPoint is (0, 0) bottom-left, so top-center is (w*0.5, h*0.88)
        let pivotX: CGFloat = w * 0.5
        let pivotY: CGFloat = fromTop ? (h * 0.90) : (h * 0.10)
        let startTransform = liveTransform ?? Self.pivotScaleTranslate(
            scale: 0.915,
            tx: 0,
            ty: dy,
            pivotX: pivotX,
            pivotY: pivotY
        )

        // Lively Apple Fluid GPU spring (ζ ≈ 0.73, crisp launch velocity): silky micro-bloom with zero lag
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = startTransform
        spring.toValue = CATransform3DIdentity
        spring.mass = 1.0
        spring.stiffness = 420
        spring.damping = 30
        spring.initialVelocity = 4.5
        spring.duration = min(spring.settlingDuration, 0.38)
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
        duration: CFTimeInterval = 0.19,
        reduceMotion: Bool,
        completion: @escaping @MainActor () -> Void
    ) {
        let w = max(bounds.width, 160)
        let h = max(bounds.height, 64)
        let dy: CGFloat = toTop ? 14 : -14
        let endTransform = Self.pivotScaleTranslate(
            scale: 0.925,
            tx: 0,
            ty: dy,
            pivotX: w * 0.5,
            pivotY: toTop ? (h * 0.90) : (h * 0.10)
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
    /// gliding dynamically out from behind Window 1's adjacent frosted edge like a magnetic sleeve.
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

        let fadeDuration: CFTimeInterval = reduceMotion ? 0.10 : 0.14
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
        let dx: CGFloat = fromLeft ? -26 : 26
        // Anchor horizontally on the edge touching Window 1, vertically centered
        let pivotX: CGFloat = fromLeft ? (w * 0.06) : (w * 0.94)
        let pivotY: CGFloat = h * 0.5
        let startTransform = liveTransform ?? Self.pivotScaleTranslate(
            scale: 0.92,
            tx: dx,
            ty: 0,
            pivotX: pivotX,
            pivotY: pivotY
        )

        // Elastic trailing momentum spring (ζ ≈ 0.70, crisp slide-out impulse)
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = startTransform
        spring.toValue = CATransform3DIdentity
        spring.mass = 1.0
        spring.stiffness = 360
        spring.damping = 26.5
        spring.initialVelocity = 5.0
        spring.duration = min(spring.settlingDuration, 0.40)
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
        duration: CFTimeInterval = 0.18,
        reduceMotion: Bool,
        completion: @escaping @MainActor () -> Void
    ) {
        let w = max(bounds.width, 240)
        let h = max(bounds.height, 160)
        let dx: CGFloat = toLeft ? -24 : 24
        let endTransform = Self.pivotScaleTranslate(
            scale: 0.925,
            tx: dx,
            ty: 0,
            pivotX: toLeft ? (w * 0.06) : (w * 0.94),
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

        let fadeDuration: CFTimeInterval = reduceMotion ? 0.10 : 0.14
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
        let dy: CGFloat = fromTop ? 22 : -22
        let pivotX: CGFloat = w * 0.5
        let pivotY: CGFloat = fromTop ? (h * 0.92) : (h * 0.08)
        let startTransform = liveTransform ?? Self.pivotScaleTranslate(
            scale: 0.91,
            tx: 0,
            ty: dy,
            pivotX: pivotX,
            pivotY: pivotY
        )

        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = startTransform
        spring.toValue = CATransform3DIdentity
        spring.mass = 1.0
        spring.stiffness = 390
        spring.damping = 27.5
        spring.initialVelocity = 4.5
        spring.duration = min(spring.settlingDuration, 0.38)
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
        duration: CFTimeInterval = 0.19,
        reduceMotion: Bool,
        completion: @escaping @MainActor () -> Void
    ) {
        let w = max(bounds.width, 160)
        let h = max(bounds.height, 64)
        let dy: CGFloat = toTop ? 20 : -20
        let endTransform = Self.pivotScaleTranslate(
            scale: 0.92,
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
    static let mainHaloInset: CGFloat = 36
    static let peekHaloInset: CGFloat = 36
    static let toastHaloInset: CGFloat = 28

    /// True on macOS 26+ when `NSGlassEffectView` supplies its own Liquid Glass specular bezel
    /// so SwiftUI views skip redundant neutral double borders.
    static var usesNativeLiquidGlass: Bool {
        if #available(macOS 26.0, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            return true
        }
        return false
    }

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
                    editor.selectedRange = NSRange(location: nsView.stringValue.utf16.count, length: 0)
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
                    editor.selectedRange = NSRange(location: nsView.stringValue.utf16.count, length: 0)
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
        let isDark = nsView.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        textView.textStorage?.setAttributedString(Self.adaptedForAppearance(attributedString, isDark: isDark))
    }

    private static func adaptedForAppearance(_ source: NSAttributedString, isDark: Bool) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: source)
        let fullRange = NSRange(location: 0, length: mutable.length)
        guard fullRange.length > 0 else { return mutable }

        mutable.enumerateAttributes(in: fullRange, options: []) { attrs, range, _ in
            if isDark {
                if let fg = attrs[.foregroundColor] as? NSColor,
                   let rgb = fg.usingColorSpace(.sRGB) {
                    let lum = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
                    let maxC = max(rgb.redComponent, max(rgb.greenComponent, rgb.blueComponent))
                    let minC = min(rgb.redComponent, min(rgb.greenComponent, rgb.blueComponent))
                    let sat = maxC > 0.01 ? (maxC - minC) / maxC : 0
                    if lum < 0.30 && sat < 0.20 {
                        mutable.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
                    }
                } else {
                    mutable.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
                }
                if let bg = attrs[.backgroundColor] as? NSColor,
                   let rgb = bg.usingColorSpace(.sRGB) {
                    let lum = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
                    if lum > 0.85 {
                        mutable.removeAttribute(.backgroundColor, range: range)
                    }
                }
            } else if attrs[.foregroundColor] == nil {
                mutable.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
            }
        }
        return mutable
    }
}

/// Subtle light/dark checkerboard backdrop for inspecting transparent colors & images.
/// Renders via a cached 2×2 tiled `ImagePaint` (1 GPU draw call instead of ~1,700 Canvas Paths/frame).
struct CheckerboardBackdrop: View {
    var tileSize: CGFloat = 7
    @Environment(\.colorScheme) private var colorScheme

    private final class TileCache {
        static let shared = TileCache()
        private var cache: [String: NSImage] = [:]

        func tile(size: CGFloat, isDark: Bool) -> NSImage {
            let clamped = max(2, Int(size.rounded()))
            let key = "\(clamped)-\(isDark ? 1 : 0)"
            if let existing = cache[key] {
                return existing
            }
            let dim = CGFloat(clamped * 2)
            let tileW = CGFloat(clamped)
            let img = NSImage(size: NSSize(width: dim, height: dim), flipped: false) { _ in
                let baseColor = isDark ? NSColor.white : NSColor.black
                let light = baseColor.withAlphaComponent(0.03)
                let dark = baseColor.withAlphaComponent(0.08)

                light.setFill()
                NSRect(x: 0, y: 0, width: dim, height: dim).fill()

                dark.setFill()
                NSRect(x: 0, y: 0, width: tileW, height: tileW).fill()
                NSRect(x: tileW, y: tileW, width: tileW, height: tileW).fill()
                return true
            }
            if cache.count >= 16 {
                cache.removeAll(keepingCapacity: true)
            }
            cache[key] = img
            return img
        }
    }

    var body: some View {
        let tile = TileCache.shared.tile(size: tileSize, isDark: colorScheme == .dark)
        Rectangle()
            .fill(ImagePaint(image: Image(nsImage: tile), scale: 1))
    }
}
