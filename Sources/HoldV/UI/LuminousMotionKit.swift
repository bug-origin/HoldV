import AppKit
import HoldVCore
import SwiftUI

// MARK: - HoldV Unified Luminous Motion Kit
// Consistent, fluid, visibly-happening choreography across every Quick Peek & Magic action.
// All one-shot reveals start on frame 0 without flicker, stop their TimelineView cleanly on settle
// (0% idle GPU), never block pointer input, and respect macOS Reduce Motion.

enum LuminousSweepDirection: Sendable {
    case leftToRight
    case topToBottom
}

enum LuminousSweepCurve {
    /// Silky cubic ease-in-out matching HoldV's signature progress-bar wipe cadence.
    static func cubicInOut(_ raw: Double) -> Double {
        let t = min(max(raw, 0.0), 1.0)
        return t < 0.5
            ? 4.0 * t * t * t
            : 1.0 - pow(-2.0 * t + 2.0, 3.0) / 2.0
    }

    static func easeOut(_ raw: Double) -> Double {
        let t = min(max(raw, 0.0), 1.0)
        return 1.0 - pow(1.0 - t, 2.8)
    }

    /// Exact CSS/Apple `cubic-bezier(x1, y1, x2, y2)` evaluator via Newton-Raphson (6 iterations, <1µs).
    /// Default `(0.18, 1.0, 0.32, 1.0)` delivers Swiper's signature dynamic launch + velvety deceleration.
    static func cubicBezier(
        _ rawX: Double,
        x1: Double = 0.18,
        y1: Double = 1.0,
        x2: Double = 0.32,
        y2: Double = 1.0
    ) -> Double {
        let x = min(max(rawX, 0.0), 1.0)
        if x <= 0.0 { return 0.0 }
        if x >= 1.0 { return 1.0 }

        let cx = 3.0 * x1
        let bx = 3.0 * (x2 - x1) - cx
        let ax = 1.0 - cx - bx

        let cy = 3.0 * y1
        let by = 3.0 * (y2 - y1) - cy
        let ay = 1.0 - cy - by

        var t = x
        for _ in 0..<6 {
            let curX = ((ax * t + bx) * t + cx) * t - x
            if abs(curX) < 1e-6 { break }
            let dx = (3.0 * ax * t + 2.0 * bx) * t + cx
            if abs(dx) < 1e-6 { break }
            t = min(max(t - curX / dx, 0.0), 1.0)
        }
        return ((ay * t + by) * t + cy) * t
    }
}

// MARK: - 1. Luminous Progress Bar (Determinate or Flowing Indeterminate)

/// Sleek translucent rail with a glowing sweeping bar and bright leading cursor.
/// Pass `progress` (`0...1`) for determinate tracking, or `nil` for an alive flowing comet beam.
struct LuminousProgressBar: View {
    var progress: Double? = nil
    var tint: Color = HoldVTheme.cobalt
    var secondaryTint: Color = HoldVTheme.indigo
    var height: CGFloat = 4.5
    var cornerRadius: CGFloat = 3

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var startDate = Date()

    var body: some View {
        let isDark = (colorScheme == .dark)
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0.45 : timeline.date.timeIntervalSince(startDate)

            Canvas { ctx, size in
                let fullRect = CGRect(origin: .zero, size: size)
                let trackPath = Path(roundedRect: fullRect, cornerRadius: cornerRadius)

                // Track background
                ctx.fill(
                    trackPath,
                    with: .color(Color.primary.opacity(isDark ? 0.13 : 0.08))
                )

                ctx.drawLayer { layerCtx in
                    layerCtx.clip(to: trackPath)

                    if let progress {
                        let clamped = min(max(progress, 0.0), 1.0)
                        let fillW = max(clamped > 0.005 ? height : 0, size.width * CGFloat(clamped))
                        let fillRect = CGRect(x: 0, y: 0, width: fillW, height: size.height)

                        let barGrad = GraphicsContext.Shading.linearGradient(
                            Gradient(colors: [
                                tint.opacity(0.72),
                                secondaryTint.opacity(0.95),
                                tint
                            ]),
                            startPoint: CGPoint(x: 0, y: size.height * 0.5),
                            endPoint: CGPoint(x: max(1, fillW), y: size.height * 0.5)
                        )
                        layerCtx.fill(Path(roundedRect: fillRect, cornerRadius: cornerRadius), with: barGrad)

                        // Traveling highlight shimmer inside the active fill
                        if clamped > 0.05 && clamped < 0.995 && !reduceMotion {
                            let shimmerPhase = (t * 1.15).truncatingRemainder(dividingBy: 1.35) - 0.20
                            let shimmerCenter = fillW * CGFloat(shimmerPhase)
                            let shimmerW = max(18, size.width * 0.22)
                            let sRect = CGRect(x: shimmerCenter - shimmerW * 0.5, y: 0, width: shimmerW, height: size.height)
                            let sGrad = GraphicsContext.Shading.linearGradient(
                                Gradient(colors: [.clear, Color.white.opacity(0.55), .clear]),
                                startPoint: CGPoint(x: sRect.minX, y: size.height * 0.5),
                                endPoint: CGPoint(x: sRect.maxX, y: size.height * 0.5)
                            )
                            layerCtx.fill(Path(sRect), with: sGrad)
                        }

                        // Bright glowing head at the progress frontier
                        if clamped > 0.01 && clamped < 0.995 {
                            let headW: CGFloat = 5
                            let headRect = CGRect(x: fillW - headW, y: 0, width: headW, height: size.height)
                            layerCtx.fill(
                                Path(roundedRect: headRect, cornerRadius: cornerRadius),
                                with: .color(Color.white.opacity(0.88))
                            )
                        }
                    } else {
                        // Indeterminate flowing comet beam
                        let cycle = (t * 0.92).truncatingRemainder(dividingBy: 1.0)
                        let eased = LuminousSweepCurve.cubicInOut(cycle)
                        let cometW = max(36, size.width * 0.36)
                        let x = -cometW + (size.width + cometW) * CGFloat(eased)
                        let cometRect = CGRect(x: x, y: 0, width: cometW, height: size.height)
                        let cometGrad = GraphicsContext.Shading.linearGradient(
                            Gradient(colors: [
                                .clear,
                                tint.opacity(0.55),
                                secondaryTint.opacity(0.95),
                                Color.white.opacity(0.92),
                                tint.opacity(0.35),
                                .clear
                            ]),
                            startPoint: CGPoint(x: cometRect.minX, y: size.height * 0.5),
                            endPoint: CGPoint(x: cometRect.maxX, y: size.height * 0.5)
                        )
                        layerCtx.fill(Path(cometRect), with: cometGrad)
                    }
                }
            }
        }
        .frame(height: height)
        .allowsHitTesting(false)
        .onAppear { startDate = Date() }
    }
}

// MARK: - 2. One-Shot Luminous Surface Sweep (Code Format / Translation / AI Seal / QR / Archive)

/// Sweeps a crisp directional luminous progress bar across any surface, then unmounts its
/// `TimelineView` completely (0% idle GPU).
struct LuminousSurfaceSweepOverlay: View {
    let triggerToken: Int
    var direction: LuminousSweepDirection = .leftToRight
    var tint: Color = HoldVTheme.cobalt
    var secondaryTint: Color = Color(red: 0.36, green: 0.78, blue: 1.0)
    var cornerRadius: CGFloat = 10
    var duration: TimeInterval = 0.46
    var playOnAppear: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date()
    @State private var isSweeping: Bool
    @State private var stopTask: Task<Void, Never>?

    init(
        triggerToken: Int,
        direction: LuminousSweepDirection = .leftToRight,
        tint: Color = HoldVTheme.cobalt,
        secondaryTint: Color = Color(red: 0.36, green: 0.78, blue: 1.0),
        cornerRadius: CGFloat = 10,
        duration: TimeInterval = 0.46,
        playOnAppear: Bool = true
    ) {
        self.triggerToken = triggerToken
        self.direction = direction
        self.tint = tint
        self.secondaryTint = secondaryTint
        self.cornerRadius = cornerRadius
        self.duration = duration
        self.playOnAppear = playOnAppear
        self._isSweeping = State(initialValue: playOnAppear && triggerToken > 0)
    }

    var body: some View {
        Group {
            if isSweeping && !reduceMotion {
                TimelineView(.animation) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(startDate))
                    let raw = elapsed / max(0.1, duration)
                    let p = LuminousSweepCurve.cubicInOut(raw)
                    let envelope: Double = if raw < 0.14 {
                        raw / 0.14
                    } else if raw > 0.78 {
                        max(0.0, 1.0 - (raw - 0.78) / 0.22)
                    } else {
                        1.0
                    }

                    Canvas { ctx, size in
                        let clipPath = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: cornerRadius)
                        ctx.drawLayer { layerCtx in
                            layerCtx.clip(to: clipPath)

                            switch direction {
                            case .leftToRight:
                                let cursorX = size.width * CGFloat(p)
                                let trailW = min(cursorX, max(28, size.width * 0.28))
                                let trailRect = CGRect(x: cursorX - trailW, y: 0, width: trailW, height: size.height)
                                let trailGrad = GraphicsContext.Shading.linearGradient(
                                    Gradient(colors: [
                                        .clear,
                                        tint.opacity(0.10 * envelope),
                                        secondaryTint.opacity(0.24 * envelope),
                                        Color.white.opacity(0.32 * envelope)
                                    ]),
                                    startPoint: CGPoint(x: trailRect.minX, y: size.height * 0.5),
                                    endPoint: CGPoint(x: trailRect.maxX, y: size.height * 0.5)
                                )
                                layerCtx.fill(Path(trailRect), with: trailGrad)

                                let beamRect = CGRect(x: cursorX - 1.4, y: 0, width: 2.6, height: size.height)
                                layerCtx.fill(
                                    Path(roundedRect: beamRect, cornerRadius: 1.3),
                                    with: .color(Color.white.opacity(0.86 * envelope))
                                )

                            case .topToBottom:
                                let cursorY = size.height * CGFloat(p)
                                let trailH = min(cursorY, max(26, size.height * 0.28))
                                let trailRect = CGRect(x: 0, y: cursorY - trailH, width: size.width, height: trailH)
                                let trailGrad = GraphicsContext.Shading.linearGradient(
                                    Gradient(colors: [
                                        .clear,
                                        tint.opacity(0.11 * envelope),
                                        secondaryTint.opacity(0.25 * envelope),
                                        Color.white.opacity(0.32 * envelope)
                                    ]),
                                    startPoint: CGPoint(x: size.width * 0.5, y: trailRect.minY),
                                    endPoint: CGPoint(x: size.width * 0.5, y: trailRect.maxY)
                                )
                                layerCtx.fill(Path(trailRect), with: trailGrad)

                                let beamRect = CGRect(x: 0, y: cursorY - 1.4, width: size.width, height: 2.6)
                                layerCtx.fill(
                                    Path(roundedRect: beamRect, cornerRadius: 1.3),
                                    with: .color(Color.white.opacity(0.88 * envelope))
                                )
                            }
                        }

                        // Subtle perimeter lock-in glint as the sweep finishes
                        if raw > 0.72 && raw < 1.05 {
                            let ringAlpha = sin(min(1.0, (raw - 0.72) / 0.33) * .pi)
                            ctx.stroke(
                                clipPath,
                                with: .color(secondaryTint.opacity(0.45 * ringAlpha)),
                                lineWidth: 1.2
                            )
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            if playOnAppear && triggerToken > 0 {
                startSweep()
            } else {
                isSweeping = false
            }
        }
        .onChange(of: triggerToken) { _, newValue in
            if newValue > 0 {
                startSweep()
            }
        }
        .onDisappear { stopTask?.cancel() }
    }

    private func startSweep() {
        stopTask?.cancel()
        guard !reduceMotion else {
            isSweeping = false
            return
        }
        startDate = Date()
        isSweeping = true
        let finishMs = Int((duration + 0.06) * 1000)
        stopTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(finishMs))
            guard !Task.isCancelled else { return }
            isSweeping = false
        }
    }
}

// MARK: - 3. Optical Scanner Beam Before→After Reveal (Document Deskew & Scan Enhance)

/// Sweeps a crisp flatbed optical scanner beam top-to-bottom across the document:
/// below the glowing cyan-white beam is the original photo; above it the newly straightened,
/// high-contrast scanned document materializes cleanly in real time before settling to 0% idle GPU.
struct ScannerSweepRevealView: View {
    let originalImage: NSImage
    let scannedImage: NSImage
    let triggerToken: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date()
    @State private var isSweeping = true
    @State private var stopTask: Task<Void, Never>?

    private let leadIn: TimeInterval = 0.05
    private let sweepDuration: TimeInterval = 0.56
    private let settleTail: TimeInterval = 0.16

    private var totalDuration: TimeInterval {
        leadIn + sweepDuration + settleTail
    }

    var body: some View {
        Group {
            if isSweeping && !reduceMotion {
                TimelineView(.animation) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(startDate))
                    let rawT = (elapsed - leadIn) / sweepDuration
                    let p = LuminousSweepCurve.cubicInOut(rawT)
                    let tailT = min(max((elapsed - (leadIn + sweepDuration)) / settleTail, 0.0), 1.0)
                    let beamAlpha: Double = if rawT < 0.08 {
                        max(0, rawT / 0.08)
                    } else {
                        max(0, 1.0 - tailT)
                    }

                    ZStack {
                        // Original photo below the scanner frontier (gently fades out during tail)
                        Image(nsImage: originalImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .opacity(1.0 - tailT)

                        // Freshly deskewed / enhanced scan revealed top-to-bottom behind the laser bar
                        Image(nsImage: scannedImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .mask {
                                Canvas { ctx, size in
                                    let revealH = size.height * CGFloat(p)
                                    guard revealH > 0.5 else { return }
                                    ctx.fill(
                                        Path(CGRect(x: 0, y: 0, width: size.width, height: revealH)),
                                        with: .color(.white)
                                    )
                                }
                            }
                            .overlay {
                                Canvas { ctx, size in
                                    let beamY = size.height * CGFloat(p)
                                    let frameRect = CGRect(origin: .zero, size: size)
                                    let framePath = Path(roundedRect: frameRect, cornerRadius: 6)

                                    ctx.drawLayer { layerCtx in
                                        layerCtx.clip(to: framePath)
                                        if p > 0.005 && p < 0.995 {
                                            let trailH = min(beamY, max(24, size.height * 0.18))
                                            let glowRect = CGRect(x: 0, y: beamY - trailH, width: size.width, height: trailH)
                                            let grad = GraphicsContext.Shading.linearGradient(
                                                Gradient(colors: [
                                                    .clear,
                                                    Color(red: 0.16, green: 0.72, blue: 1.0).opacity(0.22 * beamAlpha),
                                                    Color.white.opacity(0.45 * beamAlpha)
                                                ]),
                                                startPoint: CGPoint(x: size.width * 0.5, y: glowRect.minY),
                                                endPoint: CGPoint(x: size.width * 0.5, y: glowRect.maxY)
                                            )
                                            layerCtx.fill(Path(glowRect), with: grad)

                                            let barRect = CGRect(x: 0, y: beamY - 1.5, width: size.width, height: 3.0)
                                            layerCtx.fill(
                                                Path(roundedRect: barRect, cornerRadius: 1.5),
                                                with: .color(Color.white.opacity(0.95 * beamAlpha))
                                            )
                                        }
                                    }

                                    // Emerald scan completion seal at bottom
                                    if tailT > 0.01 && tailT < 0.99 {
                                        let sealAlpha = (1.0 - tailT) * 0.55
                                        ctx.stroke(
                                            framePath,
                                            with: .color(HoldVTheme.emerald.opacity(sealAlpha)),
                                            lineWidth: 1.5
                                        )
                                    }
                                }
                                .allowsHitTesting(false)
                            }
                    }
                }
            } else {
                Image(nsImage: scannedImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            }
        }
        .onAppear { startSweep() }
        .onChange(of: triggerToken) { _, _ in startSweep() }
        .onDisappear { stopTask?.cancel() }
    }

    private func startSweep() {
        stopTask?.cancel()
        guard !reduceMotion else {
            isSweeping = false
            return
        }
        startDate = Date()
        isSweeping = true
        stopTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int((totalDuration + 0.05) * 1000)))
            guard !Task.isCancelled else { return }
            isSweeping = false
        }
    }
}

// MARK: - 4. Studio Backdrop Curtain Reveal (Screenshot Polish Card)

/// Materializes the polished gradient screenshot card left-to-right with a smooth studio sheen
/// and gentle physical settle while the raw screenshot recedes underneath.
struct PolishCardRevealView: View {
    let originalImage: NSImage
    let polishedImage: NSImage
    let triggerToken: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date()
    @State private var isSweeping = true
    @State private var stopTask: Task<Void, Never>?

    private let leadIn: TimeInterval = 0.04
    private let sweepDuration: TimeInterval = 0.50
    private let settleTail: TimeInterval = 0.14

    private var totalDuration: TimeInterval {
        leadIn + sweepDuration + settleTail
    }

    var body: some View {
        Group {
            if isSweeping && !reduceMotion {
                TimelineView(.animation) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(startDate))
                    let rawT = (elapsed - leadIn) / sweepDuration
                    let p = LuminousSweepCurve.cubicInOut(rawT)
                    let tailT = min(max((elapsed - (leadIn + sweepDuration)) / settleTail, 0.0), 1.0)
                    let settleScale = 0.962 + 0.038 * LuminousSweepCurve.easeOut(min(1.0, max(0.0, rawT * 1.15)))

                    ZStack {
                        // Raw screenshot smoothly recedes as the studio card unfurls over it
                        Image(nsImage: originalImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .scaleEffect(1.0 - 0.08 * p)
                            .opacity(max(0.0, 1.0 - p * 1.35))

                        Image(nsImage: polishedImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .scaleEffect(settleScale)
                            .mask {
                                Canvas { ctx, size in
                                    let revealW = size.width * CGFloat(p)
                                    guard revealW > 0.5 else { return }
                                    ctx.fill(
                                        Path(roundedRect: CGRect(x: 0, y: 0, width: revealW, height: size.height), cornerRadius: 8),
                                        with: .color(.white)
                                    )
                                }
                            }
                            .overlay {
                                Canvas { ctx, size in
                                    guard p > 0.01 && p < 0.995 else { return }
                                    let alpha = 1.0 - tailT
                                    let cursorX = size.width * CGFloat(p)
                                    let trailW = min(cursorX, max(24, size.width * 0.22))
                                    let sheenRect = CGRect(x: cursorX - trailW, y: 0, width: trailW, height: size.height)
                                    let grad = GraphicsContext.Shading.linearGradient(
                                        Gradient(colors: [
                                            .clear,
                                            Color(red: 0.58, green: 0.62, blue: 1.0).opacity(0.22 * alpha),
                                            Color.white.opacity(0.46 * alpha)
                                        ]),
                                        startPoint: CGPoint(x: sheenRect.minX, y: size.height * 0.5),
                                        endPoint: CGPoint(x: sheenRect.maxX, y: size.height * 0.5)
                                    )
                                    ctx.fill(Path(sheenRect), with: grad)

                                    let barRect = CGRect(x: cursorX - 1.4, y: 0, width: 2.6, height: size.height)
                                    ctx.fill(
                                        Path(roundedRect: barRect, cornerRadius: 1.3),
                                        with: .color(Color.white.opacity(0.92 * alpha))
                                    )
                                }
                                .allowsHitTesting(false)
                            }
                    }
                }
            } else {
                Image(nsImage: polishedImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            }
        }
        .onAppear { startSweep() }
        .onChange(of: triggerToken) { _, _ in startSweep() }
        .onDisappear { stopTask?.cancel() }
    }

    private func startSweep() {
        stopTask?.cancel()
        guard !reduceMotion else {
            isSweeping = false
            return
        }
        startDate = Date()
        isSweeping = true
        stopTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int((totalDuration + 0.05) * 1000)))
            guard !Task.isCancelled else { return }
            isSweeping = false
        }
    }
}

// MARK: - 5. Diagonal Background-Peel & Iridescent Subject Lift Reveal (Cutout / Sticker)

/// Sweeps a luminous diagonal extraction wave across the original photo:
/// behind the glowing frontier, the original background visibly dissolves away to reveal the
/// transparency grid while the lifted subject stays crisp, gleams along its exact GPU contour,
/// and gently floats forward before settling to 0% idle GPU.
struct CutoutPeelRevealView: View {
    let originalImage: NSImage
    let cutoutImage: NSImage
    let contourImage: NSImage?
    let stickerBorder: Bool
    let isBouncing: Bool
    let triggerToken: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date()
    @State private var isSweeping = true
    @State private var stopTask: Task<Void, Never>?

    private let leadIn: TimeInterval = 0.04
    private let peelDuration: TimeInterval = 0.56
    private let tailDuration: TimeInterval = 0.22

    private var totalDuration: TimeInterval {
        leadIn + peelDuration + tailDuration
    }

    var body: some View {
        Group {
            if isSweeping && !reduceMotion {
                TimelineView(.animation) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(startDate))
                    let rawP = (elapsed - leadIn) / peelDuration
                    let p = LuminousSweepCurve.cubicInOut(rawP)
                    let tailT = min(max((elapsed - (leadIn + peelDuration)) / tailDuration, 0.0), 1.0)
                    let liftPop = sin(min(1.0, max(0.0, (elapsed - leadIn) / (peelDuration + tailDuration))) * .pi)
                    let dynamicScale = 1.0 + 0.034 * liftPop
                    let contourEnvelope: Double = if rawP < 0.14 {
                        max(0, rawP / 0.14)
                    } else {
                        max(0, 1.0 - pow(min(1.0, (elapsed - (leadIn + peelDuration * 0.2)) / (peelDuration * 0.8 + tailDuration)), 1.6))
                    }

                    ZStack {
                        // 1. Original background layer progressively peeled away behind the sweeping frontier
                        Image(nsImage: originalImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .padding(8)
                            .mask {
                                Canvas { ctx, size in
                                    let peelX = size.width * CGFloat(p)
                                    let remainingW = max(0, size.width - peelX)
                                    guard remainingW > 0.5 else { return }
                                    ctx.fill(
                                        Path(CGRect(x: peelX, y: 0, width: remainingW, height: size.height)),
                                        with: .color(.white)
                                    )
                                }
                            }
                            .opacity(1.0 - tailT)

                        // 2. Extracted foreground subject gently lifting off the canvas
                        Image(nsImage: cutoutImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .overlay {
                                if let contourImage {
                                    let waveCenter = -0.25 + p * 1.55
                                    LinearGradient(
                                        stops: [
                                            .init(color: Color.white.opacity(0.12), location: min(1, max(0, waveCenter - 0.45))),
                                            .init(color: Color(red: 0.74, green: 0.54, blue: 1.0).opacity(0.55), location: min(1, max(0, waveCenter - 0.18))),
                                            .init(color: Color(red: 0.46, green: 0.85, blue: 1.0).opacity(0.75), location: min(1, max(0, waveCenter - 0.06))),
                                            .init(color: Color.white.opacity(0.95), location: min(1, max(0, waveCenter))),
                                            .init(color: Color(red: 1.0, green: 0.52, blue: 0.72).opacity(0.58), location: min(1, max(0, waveCenter + 0.10))),
                                            .init(color: Color.white.opacity(0.10), location: min(1, max(0, waveCenter + 0.40)))
                                        ],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                    .mask(
                                        Image(nsImage: contourImage)
                                            .resizable()
                                            .interpolation(.high)
                                            .aspectRatio(contentMode: .fit)
                                    )
                                    .blur(radius: 1.2)
                                    .opacity(contourEnvelope * 0.92)
                                    .blendMode(.plusLighter)
                                }
                            }
                            .padding(8)
                            .shadow(
                                color: Color.black.opacity((stickerBorder ? 0.14 : 0.28) * p),
                                radius: 9 + 6 * liftPop,
                                y: 3 + 4 * liftPop
                            )
                            .scaleEffect(dynamicScale)

                        // 3. Glowing extraction frontier bar sweeping left -> right
                        Canvas { ctx, size in
                            guard p > 0.01 && p < 0.995 else { return }
                            let cursorX = size.width * CGFloat(p)
                            let trailW = min(cursorX, max(22, size.width * 0.18))
                            let glowRect = CGRect(x: cursorX - trailW, y: 0, width: trailW, height: size.height)
                            let grad = GraphicsContext.Shading.linearGradient(
                                Gradient(colors: [
                                    .clear,
                                    Color(red: 0.74, green: 0.54, blue: 1.0).opacity(0.18),
                                    Color(red: 0.46, green: 0.85, blue: 1.0).opacity(0.32),
                                    Color.white.opacity(0.50)
                                ]),
                                startPoint: CGPoint(x: glowRect.minX, y: size.height * 0.5),
                                endPoint: CGPoint(x: glowRect.maxX, y: size.height * 0.5)
                            )
                            ctx.fill(Path(glowRect), with: grad)

                            let barRect = CGRect(x: cursorX - 1.3, y: 0, width: 2.4, height: size.height)
                            ctx.fill(
                                Path(roundedRect: barRect, cornerRadius: 1.2),
                                with: .color(Color.white.opacity(0.90))
                            )
                        }
                        .allowsHitTesting(false)
                    }
                }
            } else {
                Image(nsImage: cutoutImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(8)
                    .shadow(
                        color: Color.black.opacity(stickerBorder ? 0.14 : 0.28),
                        radius: isBouncing ? 14 : 9,
                        y: isBouncing ? 6 : 3
                    )
                    .scaleEffect(isBouncing && !reduceMotion ? 1.04 : 1.0)
            }
        }
        .onAppear { startSweep() }
        .onChange(of: triggerToken) { _, _ in startSweep() }
        .onDisappear { stopTask?.cancel() }
    }

    private func startSweep() {
        stopTask?.cancel()
        guard !reduceMotion else {
            isSweeping = false
            return
        }
        startDate = Date()
        isSweeping = true
        stopTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int((totalDuration + 0.05) * 1000)))
            guard !Task.isCancelled else { return }
            isSweeping = false
        }
    }
}

// MARK: - 6. Live Shimmer Thinking Lines (AI Transform & Translation Wait State)

struct LuminousShimmerLines: View {
    let statusText: String
    var tint: Color = HoldVTheme.cobalt
    var secondaryTint: Color = HoldVTheme.indigo

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var startDate = Date()

    var body: some View {
        let isDark = (colorScheme == .dark)
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tint)
                    .symbolEffect(.pulse, isActive: !reduceMotion)
                Text(statusText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            LuminousProgressBar(
                progress: nil,
                tint: tint,
                secondaryTint: secondaryTint,
                height: 3.5,
                cornerRadius: 2
            )

            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
                let t = reduceMotion ? 0.3 : timeline.date.timeIntervalSince(startDate)
                let widths: [CGFloat] = [0.94, 0.78, 0.56]
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(0..<3, id: \.self) { idx in
                        let wave = 0.5 + 0.5 * sin(t * 3.8 - Double(idx) * 0.75)
                        GeometryReader { geo in
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            tint.opacity((isDark ? 0.14 : 0.09) + 0.08 * wave),
                                            secondaryTint.opacity((isDark ? 0.08 : 0.05) + 0.07 * (1 - wave))
                                        ],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(40, geo.size.width * widths[idx]), height: 9)
                        }
                        .frame(height: 9)
                    }
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            tint.opacity(isDark ? 0.09 : 0.045),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tint.opacity(isDark ? 0.22 : 0.14), lineWidth: 0.6)
        }
        .onAppear { startDate = Date() }
    }
}

// MARK: - 7. Live Acoustic Waveform Scanner (Speech-to-Subtitles Transcription)

struct LuminousWaveformScanner: View {
    let statusText: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var startDate = Date()

    private let barCount = 22

    var body: some View {
        let isDark = (colorScheme == .dark)
        VStack(spacing: 12) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
                let t = reduceMotion ? 0.5 : timeline.date.timeIntervalSince(startDate)

                HStack(alignment: .center, spacing: 3.5) {
                    ForEach(0..<barCount, id: \.self) { i in
                        let norm = Double(i) / Double(barCount - 1)
                        let envelope = sin(norm * .pi)
                        let waveA = 0.5 + 0.5 * sin(t * 5.6 + Double(i) * 0.55)
                        let waveB = 0.5 + 0.5 * cos(t * 3.9 - Double(i) * 0.38)
                        let heightFrac = reduceMotion
                            ? (0.28 + 0.52 * envelope)
                            : (0.18 + (0.24 + 0.58 * (waveA * 0.6 + waveB * 0.4)) * (0.35 + 0.65 * envelope))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [HoldVTheme.cobalt, HoldVTheme.indigo],
                                    startPoint: .bottom,
                                    endPoint: .top
                                )
                            )
                            .opacity(0.55 + 0.45 * heightFrac)
                            .frame(width: 3.5, height: max(6, 36 * heightFrac))
                    }
                }
                .frame(height: 38)
            }

            LuminousProgressBar(
                progress: nil,
                tint: HoldVTheme.cobalt,
                secondaryTint: HoldVTheme.indigo,
                height: 3.5,
                cornerRadius: 2
            )
            .frame(maxWidth: 210)

            Text(statusText)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            Color.primary.opacity(isDark ? 0.04 : 0.02),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .onAppear { startDate = Date() }
    }
}

// MARK: - 8. Staggered Cascade Entrance (Subtitle Cues, Table Rows, Palette Swatches)

struct StaggeredCascadeModifier: ViewModifier {
    let index: Int
    var maxAnimatedIndex: Int = 10
    var stepDelay: Double = 0.042
    var slideX: CGFloat = -8
    var slideY: CGFloat = 4

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    func body(content: Content) -> some View {
        let shouldAnimate = !reduceMotion && index < maxAnimatedIndex
        content
            .opacity(shouldAnimate ? (appeared ? 1.0 : 0.0) : 1.0)
            .offset(
                x: shouldAnimate ? (appeared ? 0 : slideX) : 0,
                y: shouldAnimate ? (appeared ? 0 : slideY) : 0
            )
            .onAppear {
                guard shouldAnimate, !appeared else { return }
                let delay = Double(index) * stepDelay
                withAnimation(.spring(response: 0.32, dampingFraction: 0.88).delay(delay)) {
                    appeared = true
                }
            }
    }
}

extension View {
    func staggeredCascade(
        index: Int,
        maxAnimatedIndex: Int = 10,
        stepDelay: Double = 0.042,
        slideX: CGFloat = -8,
        slideY: CGFloat = 4
    ) -> some View {
        modifier(StaggeredCascadeModifier(
            index: index,
            maxAnimatedIndex: maxAnimatedIndex,
            stepDelay: stepDelay,
            slideX: slideX,
            slideY: slideY
        ))
    }
}

// MARK: - 9. Inline Row Pending-Delete Liquid Frosted-Glass Countdown (⌘D)

/// Pure 120fps GPU frosted-glass rose-coral wave with silky bloom entrance, diffused ~44pt
/// pearlescent crest (zero hard edge), and seamless exit dissolve. 0% idle GPU when unmounted.
struct RowPendingDeleteBackdrop: View {
    let startedAt: Date
    let duration: TimeInterval
    var cornerRadius: CGFloat = HoldVTheme.rowRadius

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isDark = (colorScheme == .dark)

        TimelineView(.animation(minimumInterval: reduceMotion ? (1.0 / 24.0) : nil)) { timeline in
            let elapsed = max(0.0, timeline.date.timeIntervalSince(startedAt))
            let total = max(duration, 0.2)
            let sweepDuration = total * 0.88
            let sweepProgress = min(max(elapsed / max(sweepDuration, 0.05), 0.0), 1.0)

            // Silky ease-out bloom on entrance (0 → 220ms) so the row never snaps abruptly
            let enterRaw = min(max(elapsed / 0.22, 0.0), 1.0)
            let enterAlpha = reduceMotion ? 1.0 : LuminousSweepCurve.easeOut(enterRaw)

            Canvas { ctx, size in
                let fullRect = CGRect(origin: .zero, size: size)
                let roundedPath = Path(roundedRect: fullRect, cornerRadius: cornerRadius)

                // Clean Apple Coral-Rose (R=1.0 prevents muddy maroon shift on dark glass)
                let coralBase = isDark
                    ? Color(red: 1.00, green: 0.32, blue: 0.38)
                    : Color(red: 0.96, green: 0.26, blue: 0.33)

                // 1. Seamless frosted hover glass base (preserves hover continuity, warms gently)
                ctx.fill(
                    roundedPath,
                    with: .color(Color.white.opacity((isDark ? 0.095 : 0.50) * (0.45 + 0.55 * enterAlpha)))
                )
                ctx.fill(
                    roundedPath,
                    with: .color(coralBase.opacity((isDark ? 0.045 : 0.032) * enterAlpha))
                )

                ctx.drawLayer { layerCtx in
                    layerCtx.clip(to: roundedPath)

                    // Wide ~98pt monotonic frosted-mist feather: completely seamless, zero visible edge
                    let width = max(size.width, 1.0)
                    let featherWidth = min(width * 0.38, 100.0)
                    let featherFrac = Double(featherWidth / width)
                    let head = (0.14 + 0.86 * sweepProgress) * (1.0 + featherFrac)
                    let tail = head - featherFrac

                    let sampleStops: [Double] = {
                        var pts: [Double] = [0.0, 1.0]
                        for step in 0...10 {
                            let u = tail + (Double(step) / 10.0) * featherFrac
                            if u > 0.001 && u < 0.999 {
                                pts.append(u)
                            }
                        }
                        return pts.sorted()
                    }()

                    func mistAlpha(at u: Double) -> Double {
                        if u <= tail { return 1.0 }
                        if u >= head { return 0.0 }
                        let t = (head - u) / max(featherFrac, 0.001)
                        return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
                    }

                    // 2. Pure monotonic frosted coral-rose mist (zero bright edge stripe)
                    let fillOpacity = (isDark ? 0.17 : 0.11) * enterAlpha
                    let tintStops: [Gradient.Stop] = sampleStops.map { u in
                        let a = mistAlpha(at: u)
                        return Gradient.Stop(color: coralBase.opacity(fillOpacity * a), location: u)
                    }
                    layerCtx.fill(
                        Path(fullRect),
                        with: .linearGradient(
                            Gradient(stops: tintStops),
                            startPoint: CGPoint(x: 0, y: size.height * 0.5),
                            endPoint: CGPoint(x: size.width, y: size.height * 0.5)
                        )
                    )

                    // 3. Pure monotonic frosted-glass white sheen riding smoothly behind the same mist
                    let bodySheen = (isDark ? 0.08 : 0.32) * enterAlpha
                    let glassStops: [Gradient.Stop] = sampleStops.map { u in
                        let a = mistAlpha(at: u)
                        return Gradient.Stop(color: Color.white.opacity(bodySheen * a), location: u)
                    }
                    layerCtx.fill(
                        Path(fullRect),
                        with: .linearGradient(
                            Gradient(stops: glassStops),
                            startPoint: CGPoint(x: 0, y: size.height * 0.5),
                            endPoint: CGPoint(x: size.width, y: size.height * 0.5)
                        )
                    )

                    // 4. Vertical frosted-glass top specular reflection
                    layerCtx.fill(
                        Path(fullRect),
                        with: .linearGradient(
                            Gradient(colors: [
                                Color.white.opacity((isDark ? 0.095 : 0.32) * enterAlpha),
                                Color.white.opacity((isDark ? 0.02 : 0.06) * enterAlpha),
                                Color.clear
                            ]),
                            startPoint: CGPoint(x: size.width * 0.5, y: 0),
                            endPoint: CGPoint(x: size.width * 0.5, y: size.height * 0.62)
                        )
                    )
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity((isDark ? 0.14 : 0.48) * enterAlpha),
                                Color.clear
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.65
                    )
            }
        }
    }
}

/// Applies the silky final ~260ms fade-and-tuck dissolve at the end of a ⌘D countdown in 120fps lockstep.
/// Zero overhead when `pendingDeletion == nil` (no TimelineView mounted during normal scrolling).
struct RowPendingDeleteEnvelopeModifier: ViewModifier {
    let pendingDeletion: PendingRowDeletion?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if let pendingDeletion {
            TimelineView(.animation(minimumInterval: reduceMotion ? (1.0 / 24.0) : nil)) { timeline in
                let elapsed = max(0.0, timeline.date.timeIntervalSince(pendingDeletion.startedAt))
                let total = max(pendingDeletion.duration, 0.2)
                let dissolveStart = total * 0.88
                let rawExit = min(max((elapsed - dissolveStart) / max(total - dissolveStart, 0.05), 0.0), 1.0)
                let easedExit = LuminousSweepCurve.easeOut(rawExit)

                content
                    .opacity(1.0 - easedExit)
                    .scaleEffect(!reduceMotion ? (1.0 - 0.025 * easedExit) : 1.0)
            }
        } else {
            content
        }
    }
}

extension View {
    func pendingDeleteEnvelope(_ pendingDeletion: PendingRowDeletion?) -> some View {
        modifier(RowPendingDeleteEnvelopeModifier(pendingDeletion: pendingDeletion))
    }
}

/// Calm single-line status whisper with a silky entrance glide replacing the row subtitle (0px height shift).
struct RowPendingDeleteSubtitle: View {
    @State private var appeared = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isDark = (colorScheme == .dark)
        HStack(spacing: 4) {
            Image(systemName: "trash")
                .font(.system(size: 9.5, weight: .medium))
            Text(L10n.pick(zh: "即将删除 · 点右侧取消", en: "Deleting… click to cancel"))
                .font(.system(size: 10.5, weight: .medium))
        }
        .foregroundStyle(
            isDark
                ? Color(red: 1.00, green: 0.68, blue: 0.70).opacity(0.92)
                : Color(red: 0.78, green: 0.22, blue: 0.28).opacity(0.88)
        )
        .lineLimit(1)
        .truncationMode(.tail)
        .opacity(appeared ? 1.0 : 0.0)
        .offset(y: (!reduceMotion && !appeared) ? 3 : 0)
        .onAppear {
            withAnimation(HoldVMotion.fluid(reduceMotion: reduceMotion)) {
                appeared = true
            }
        }
    }
}

/// Refined frosted-glass Undo/Cancel icon button (`↺`) with silky spring entrance and tactile hover lift.
struct RowPendingDeleteCancelButton: View {
    let onCancel: () -> Void

    @State private var appeared = false
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isDark = (colorScheme == .dark)
        Button(action: onCancel) {
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(
                    isDark
                        ? Color.white.opacity(isHovered ? 1.0 : 0.88)
                        : Color(red: 0.76, green: 0.22, blue: 0.28).opacity(isHovered ? 1.0 : 0.86)
                )
                .frame(width: 26, height: 26)
                .background {
                    Circle()
                        .fill(
                            isDark
                                ? Color.white.opacity(isHovered ? 0.22 : 0.12)
                                : Color.white.opacity(isHovered ? 0.96 : 0.78)
                        )
                        .shadow(
                            color: Color.black.opacity(isDark ? 0.16 : 0.07),
                            radius: isHovered ? 4 : 1.5,
                            y: 1
                        )
                }
                .overlay {
                    Circle()
                        .strokeBorder(
                            isDark
                                ? Color.white.opacity(isHovered ? 0.38 : 0.18)
                                : Color.black.opacity(isHovered ? 0.14 : 0.08),
                            lineWidth: 0.65
                        )
                }
                .scaleEffect(!reduceMotion && isHovered ? 1.07 : 1.0)
                .contentShape(Circle())
        }
        .buttonStyle(HoldVTactileButtonStyle(pressedScale: 0.90))
        .opacity(appeared ? 1.0 : 0.0)
        .scaleEffect(!reduceMotion && !appeared ? 0.80 : 1.0)
        .offset(x: (!reduceMotion && !appeared) ? 6 : 0)
        .onAppear {
            withAnimation(HoldVMotion.fluid(reduceMotion: reduceMotion)) {
                appeared = true
            }
        }
        .onHover { hovering in
            withAnimation(HoldVMotion.hover) {
                isHovered = hovering
            }
        }
        .help(L10n.pick(zh: "取消删除 (Esc)", en: "Cancel Delete (Esc)"))
    }
}
