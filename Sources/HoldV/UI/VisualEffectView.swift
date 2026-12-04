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
    private var lastRenderedSize: CGSize = .zero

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

        effectView.frame = bounds
        let contentRect = bounds.insetBy(dx: haloInset, dy: haloInset)
        hostingView.frame = contentRect

        updateAmbientShadow(contentRect: contentRect)

        if bounds.size != lastRenderedSize {
            lastRenderedSize = bounds.size
            effectView.maskImage = makeFeatheredMask(size: bounds.size, contentRect: contentRect)
        }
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

    /// Creates a Retina alpha mask with solid core and silky Gaussian-softened perimeter so the
    /// frosted glass dissolves gently into the desktop with no hard edge line.
    private func makeFeatheredMask(size: CGSize, contentRect: CGRect) -> NSImage? {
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

        let path = CGPath(
            roundedRect: contentRect,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )

        // Draw core + soft feathered halo twice for a lush, continuous mist roll-off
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

    // MARK: - Interruptible GPU Enter / Exit Motion (Compositor-Only transform & opacity)

    private static let appleEaseOut = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
    private static let appleSoftOut = CAMediaTimingFunction(controlPoints: 0.25, 0.95, 0.35, 1.0)

    /// Origin-aware materialize transition: grows softly from the cursor/caret direction (scale 0.955 -> 1.0).
    func animateEnter(fromTop: Bool, reduceMotion: Bool) {
        guard let layer else { return }
        layer.removeAnimation(forKey: "ep_exit")
        layer.removeAnimation(forKey: "ep_enter")

        let duration: CFTimeInterval = reduceMotion ? 0.11 : 0.18
        let currentOpacity = layer.presentation()?.opacity ?? 0

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = currentOpacity
        opacityAnim.toValue = Float(1.0)
        opacityAnim.duration = duration
        opacityAnim.timingFunction = Self.appleEaseOut

        layer.opacity = 1.0

        if reduceMotion {
            layer.transform = CATransform3DIdentity
            layer.add(opacityAnim, forKey: "ep_enter")
            return
        }

        let dy: CGFloat = fromTop ? 7 : -7
        let pivotOffsetY: CGFloat = fromTop ? (bounds.height * 0.32) : (-bounds.height * 0.32)
        let startTransform = Self.pivotScaleTranslate(
            scale: 0.955,
            tx: 0,
            ty: dy,
            pivotY: pivotOffsetY
        )

        let transformAnim = CABasicAnimation(keyPath: "transform")
        transformAnim.fromValue = layer.presentation()?.transform ?? startTransform
        transformAnim.toValue = CATransform3DIdentity
        transformAnim.duration = duration
        transformAnim.timingFunction = Self.appleEaseOut

        let group = CAAnimationGroup()
        group.animations = [opacityAnim, transformAnim]
        group.duration = duration
        group.timingFunction = Self.appleEaseOut
        group.isRemovedOnCompletion = true

        layer.transform = CATransform3DIdentity
        layer.add(group, forKey: "ep_enter")
    }

    /// Symmetric dismiss transition returning gently toward the trigger origin.
    func animateExit(toTop: Bool, reduceMotion: Bool, completion: @escaping @MainActor () -> Void) {
        guard let layer else {
            completion()
            return
        }
        layer.removeAnimation(forKey: "ep_enter")
        layer.removeAnimation(forKey: "ep_exit")

        let duration: CFTimeInterval = reduceMotion ? 0.09 : 0.13
        let currentOpacity = layer.presentation()?.opacity ?? layer.opacity

        CATransaction.begin()
        CATransaction.setCompletionBlock {
            Task { @MainActor in
                completion()
            }
        }

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = currentOpacity
        opacityAnim.toValue = Float(0.0)
        opacityAnim.duration = duration
        opacityAnim.timingFunction = Self.appleSoftOut

        layer.opacity = 0.0

        if reduceMotion {
            layer.add(opacityAnim, forKey: "ep_exit")
            CATransaction.commit()
            return
        }

        let dy: CGFloat = toTop ? 5 : -5
        let pivotOffsetY: CGFloat = toTop ? (bounds.height * 0.32) : (-bounds.height * 0.32)
        let endTransform = Self.pivotScaleTranslate(
            scale: 0.968,
            tx: 0,
            ty: dy,
            pivotY: pivotOffsetY
        )

        let transformAnim = CABasicAnimation(keyPath: "transform")
        transformAnim.fromValue = layer.presentation()?.transform ?? layer.transform
        transformAnim.toValue = endTransform
        transformAnim.duration = duration
        transformAnim.timingFunction = Self.appleSoftOut

        let group = CAAnimationGroup()
        group.animations = [opacityAnim, transformAnim]
        group.duration = duration
        group.timingFunction = Self.appleSoftOut
        group.isRemovedOnCompletion = true

        layer.transform = endTransform
        layer.add(group, forKey: "ep_exit")
        CATransaction.commit()
    }

    /// Horizontal directional emerge for the side Quick Peek card (glides out from beside main panel).
    func animateSideEnter(fromLeft: Bool, reduceMotion: Bool) {
        guard let layer else { return }
        layer.removeAnimation(forKey: "ep_side_exit")
        layer.removeAnimation(forKey: "ep_side_enter")

        let duration: CFTimeInterval = reduceMotion ? 0.11 : 0.19
        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = layer.presentation()?.opacity ?? Float(0)
        opacityAnim.toValue = Float(1.0)
        opacityAnim.duration = duration
        opacityAnim.timingFunction = Self.appleEaseOut
        layer.opacity = 1.0

        if reduceMotion {
            layer.transform = CATransform3DIdentity
            layer.add(opacityAnim, forKey: "ep_side_enter")
            return
        }

        let dx: CGFloat = fromLeft ? -11 : 11
        let startTransform = Self.pivotScaleTranslate(scale: 0.962, tx: dx, ty: 0, pivotY: 0)
        let transformAnim = CABasicAnimation(keyPath: "transform")
        transformAnim.fromValue = layer.presentation()?.transform ?? startTransform
        transformAnim.toValue = CATransform3DIdentity
        transformAnim.duration = duration
        transformAnim.timingFunction = Self.appleEaseOut

        let group = CAAnimationGroup()
        group.animations = [opacityAnim, transformAnim]
        group.duration = duration
        group.timingFunction = Self.appleEaseOut
        group.isRemovedOnCompletion = true

        layer.transform = CATransform3DIdentity
        layer.add(group, forKey: "ep_side_enter")
    }

    /// Symmetric tuck-back for the side Quick Peek card.
    func animateSideExit(toLeft: Bool, reduceMotion: Bool, completion: @escaping @MainActor () -> Void) {
        guard let layer else {
            completion()
            return
        }
        layer.removeAnimation(forKey: "ep_side_enter")
        layer.removeAnimation(forKey: "ep_side_exit")

        let duration: CFTimeInterval = reduceMotion ? 0.08 : 0.12
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            Task { @MainActor in
                completion()
            }
        }

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = layer.presentation()?.opacity ?? layer.opacity
        opacityAnim.toValue = Float(0.0)
        opacityAnim.duration = duration
        opacityAnim.timingFunction = Self.appleSoftOut
        layer.opacity = 0.0

        if reduceMotion {
            layer.add(opacityAnim, forKey: "ep_side_exit")
            CATransaction.commit()
            return
        }

        let dx: CGFloat = toLeft ? -8 : 8
        let endTransform = Self.pivotScaleTranslate(scale: 0.972, tx: dx, ty: 0, pivotY: 0)
        let transformAnim = CABasicAnimation(keyPath: "transform")
        transformAnim.fromValue = layer.presentation()?.transform ?? layer.transform
        transformAnim.toValue = endTransform
        transformAnim.duration = duration
        transformAnim.timingFunction = Self.appleSoftOut

        let group = CAAnimationGroup()
        group.animations = [opacityAnim, transformAnim]
        group.duration = duration
        group.timingFunction = Self.appleSoftOut
        group.isRemovedOnCompletion = true

        layer.transform = endTransform
        layer.add(group, forKey: "ep_side_exit")
        CATransaction.commit()
    }

    /// Resets layer transform/opacity instantaneously when hiding before paste.
    func resetMotionState() {
        layer?.removeAllAnimations()
        layer?.transform = CATransform3DIdentity
        layer?.opacity = 1.0
    }

    private static func pivotScaleTranslate(
        scale: CGFloat,
        tx: CGFloat,
        ty: CGFloat,
        pivotY: CGFloat
    ) -> CATransform3D {
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, tx, ty + pivotY, 0)
        t = CATransform3DScale(t, scale, scale, 1.0)
        t = CATransform3DTranslate(t, 0, -pivotY, 0)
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
        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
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
