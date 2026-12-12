import AppKit
import HoldVCore
import SwiftUI

// MARK: - HoldV Unified Visual Design System (Apple Native Glass + HoldV Cobalt)

enum HoldVTheme {
    /// Signature HoldV Cobalt (#2574FF) — unified across App Icon, Panel, Quick Peek, Settings, and Notch.
    static let cobalt = Color(red: 0.145, green: 0.455, blue: 1.0)
    static let cobaltDeep = Color(red: 0.106, green: 0.373, blue: 0.902)
    static let cobaltBright = Color(red: 0.357, green: 0.608, blue: 1.0)
    static let indigo = Color(red: 0.310, green: 0.275, blue: 0.898)
    static let emerald = Color(red: 0.086, green: 0.678, blue: 0.435)
    static let emeraldBright = Color(red: 0.212, green: 0.847, blue: 0.569)
    static let amber = Color(red: 0.949, green: 0.588, blue: 0.125)

    /// Adaptive Cobalt tint with ideal optical legibility in Light & Dark modes.
    static func accent(for scheme: ColorScheme) -> Color {
        scheme == .dark ? cobaltBright : cobalt
    }

    static func trustGreen(for scheme: ColorScheme) -> Color {
        scheme == .dark ? emeraldBright : emerald
    }

    static var cobaltButtonGradient: LinearGradient {
        LinearGradient(
            colors: [Color(red: 0.20, green: 0.50, blue: 1.0), cobaltDeep],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    // Unified Radii
    static let panelRadius: CGFloat = 20
    static let companionRadius: CGFloat = 18
    static let cardRadius: CGFloat = 14
    static let rowRadius: CGFloat = 11
    static let controlRadius: CGFloat = 9

    // Adaptive Surface Tokens
    static func stageBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(nsColor: .windowBackgroundColor)
            : Color(red: 0.962, green: 0.968, blue: 0.982)
    }

    static func cardFill(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.052)
            : Color.white.opacity(0.90)
    }

    static func cardBorder(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.085)
            : Color.black.opacity(0.065)
    }

    static func cardTopHighlight(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.07)
            : Color.white.opacity(0.95)
    }

    static func elevatedFill(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.095)
            : Color.white.opacity(0.96)
    }

    static func controlWellFill(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.075)
            : Color.black.opacity(0.045)
    }

    static func hairlineDivider(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.075)
            : Color.black.opacity(0.06)
    }
}

// MARK: - Unified 120Hz Physics & Motion Curves

enum HoldVMotion {
    /// Silky, tactile Apple fluid spring — responsive with a subtle organic bloom.
    static func fluid(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.30, dampingFraction: 0.80)
    }

    /// Kinetic spring for mode transitions (History ↔ Queue ↔ Vault) and card reveals.
    static func kinetic(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.34, dampingFraction: 0.76)
    }

    /// Snappy spring with crisp elastic punch for badges, counters, and toggles.
    static func snappy(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.10) : .spring(response: 0.24, dampingFraction: 0.72)
    }

    /// Celebratory elastic spring for milestone moments & physical pop impulses.
    static func celebration(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.36, dampingFraction: 0.68)
    }

    /// Instant tactile press/hover springs.
    static let press: Animation = .spring(response: 0.18, dampingFraction: 0.76)
    static let hover: Animation = .spring(response: 0.22, dampingFraction: 0.76)
    static let listSelect: Animation = .spring(response: 0.18, dampingFraction: 0.84)

    /// Silky, interruptible pointer-following glide for list row highlights & hover backdrops.
    static func hoverGlide(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.09) : .spring(response: 0.24, dampingFraction: 0.84)
    }

    /// Critically-damped Apple Fluid spring for Quick Peek item-to-item & stage transitions (120Hz, zero dizzy bounce).
    static func previewSwitch(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.27, dampingFraction: 0.89)
    }

    /// Silky navigation push/pop & horizontal carousel spring for multi-file drill-down and subfile stepping.
    static func previewSubpage(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.29, dampingFraction: 0.86)
    }

    /// Direction-aware GPU-only (transform + opacity) transition for Quick Peek content switches:
    /// - `direction > 0`: moving down the list (incoming glides upward from +15pt)
    /// - `direction < 0`: moving up the list (incoming glides downward from -15pt)
    /// - `direction == 0`: neutral / modal stage switch (subtle optical depth bloom)
    /// Outgoing layer always recedes symmetrically in depth so mid-flight direction reversals never clash.
    static func previewStageTransition(direction: Int, reduceMotion: Bool) -> AnyTransition {
        if reduceMotion {
            return .opacity
        }
        let enterY: CGFloat = direction > 0 ? 15 : (direction < 0 ? -15 : 0)
        let insertion: AnyTransition = .opacity
            .combined(with: .offset(y: enterY))
            .combined(with: .scale(scale: direction == 0 ? 0.976 : 0.985, anchor: .center))
        let removal: AnyTransition = .opacity
            .combined(with: .scale(scale: 0.982, anchor: .center))
        return .asymmetric(insertion: insertion, removal: removal)
    }

    /// Direction-aware horizontal GPU slide+depth transition for multi-file subfile stepping (`‹` / `›`).
    static func previewHorizontalTransition(direction: Int, reduceMotion: Bool) -> AnyTransition {
        if reduceMotion {
            return .opacity
        }
        let enterX: CGFloat = direction >= 0 ? 22 : -22
        let insertion: AnyTransition = .opacity
            .combined(with: .offset(x: enterX))
            .combined(with: .scale(scale: 0.986, anchor: .center))
        let removal: AnyTransition = .opacity
            .combined(with: .scale(scale: 0.982, anchor: .center))
        return .asymmetric(insertion: insertion, removal: removal)
    }
}

// MARK: - Tactile Button Styles

struct HoldVTactileButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.97
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(HoldVMotion.press, value: configuration.isPressed)
    }
}

struct HoldVPrimaryButtonStyle: ButtonStyle {
    var fullWidth: Bool = false
    var verticalPadding: CGFloat = 9
    var cornerRadius: CGFloat = 10
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(HoldVTheme.cobaltButtonGradient)
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                    }
                    .shadow(
                        color: HoldVTheme.cobalt.opacity(configuration.isPressed ? 0.18 : 0.30),
                        radius: configuration.isPressed ? 4 : 10,
                        y: configuration.isPressed ? 1 : 3
                    )
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.92 : 1.0) : 0.45)
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.975 : 1.0)
            .animation(HoldVMotion.press, value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct HoldVSecondaryButtonStyle: ButtonStyle {
    var fullWidth: Bool = false
    var verticalPadding: CGFloat = 7.5
    var cornerRadius: CGFloat = 9
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.primary.opacity(0.90))
            .padding(.horizontal, 13)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        configuration.isPressed
                            ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08)
                            : HoldVTheme.elevatedFill(for: colorScheme)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(HoldVTheme.cardBorder(for: colorScheme), lineWidth: 0.75)
                    }
            }
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.975 : 1.0)
            .animation(HoldVMotion.press, value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

// MARK: - Unified Keycaps & Brand Emblem

struct HoldVKeycap: View {
    let text: String
    var accented: Bool = false
    var fontSize: CGFloat = 10.5
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(text)
            .font(.system(size: fontSize, weight: .semibold, design: .monospaced))
            .foregroundStyle(accented ? HoldVTheme.accent(for: colorScheme) : .primary.opacity(0.84))
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        accented
                            ? HoldVTheme.cobalt.opacity(colorScheme == .dark ? 0.20 : 0.11)
                            : (colorScheme == .dark ? Color.white.opacity(0.09) : Color.white.opacity(0.92))
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                accented
                                    ? HoldVTheme.cobalt.opacity(colorScheme == .dark ? 0.36 : 0.24)
                                    : HoldVTheme.cardBorder(for: colorScheme),
                                lineWidth: 0.7
                            )
                    }
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.05), radius: 1, y: 0.8)
            }
            .fixedSize()
    }
}

/// Crisp Twin-Card V emblem backed by cached Retina `NSImage` (zero per-frame Canvas/transparency redraws).
struct HoldVBrandMark: View {
    var size: CGFloat = 36

    var body: some View {
        Image(nsImage: HoldVAppIconRenderer.compactTileImage())
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .shadow(color: Color.black.opacity(0.20), radius: size * 0.14, y: size * 0.06)
    }
}

/// Renders and synchronizes HoldV's macOS application icon (`NSApp.applicationIconImage`).
@MainActor
enum HoldVAppIconRenderer {
    private static let appIcon: NSImage = renderAppIcon(pixelSize: 512)
    private static let compactTile: NSImage = renderCompactTile(pixelSize: 256)

    static func image() -> NSImage {
        appIcon
    }

    static func compactTileImage() -> NSImage {
        compactTile
    }

    static func syncApplicationIcon() {
        NSApp.applicationIconImage = image()
    }

    private static func renderAppIcon(pixelSize: Int) -> NSImage {
        let size = CGFloat(pixelSize)
        let s = size / 1024.0
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: pixelSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return NSApp.applicationIconImage ?? NSImage(size: NSSize(width: 256, height: 256))
        }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        let inkBg = CGColor(red: 0.086, green: 0.090, blue: 0.106, alpha: 1.0)
        let accentBlue = CGColor(red: 0.145, green: 0.455, blue: 1.0, alpha: 1.0)
        let pureWhite = CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)

        let inset: CGFloat = 100 * s
        let tileRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
        let tileRadius: CGFloat = 185.4 * s
        let tilePath = RoundedRectangle(cornerRadius: tileRadius, style: .continuous).path(in: tileRect).cgPath

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -12 * s),
            blur: 24 * s,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.24)
        )
        ctx.addPath(tilePath)
        ctx.setFillColor(inkBg)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        let borderPath = RoundedRectangle(cornerRadius: max(1, tileRadius - s), style: .continuous)
            .path(in: tileRect.insetBy(dx: s, dy: s))
            .cgPath
        ctx.addPath(borderPath)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.08))
        ctx.setLineWidth(max(1, 2 * s))
        ctx.strokePath()
        ctx.restoreGState()

        let cardW: CGFloat = 158 * s
        let cardH: CGFloat = 430 * s
        let cardR: CGFloat = cardW / 2
        let angle: CGFloat = 0.375
        let pivot = CGPoint(x: tileRect.midX, y: tileRect.midY - 126 * s)
        let cardLocal = CGRect(x: -cardW / 2, y: -cardW / 2, width: cardW, height: cardH)

        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)

        ctx.saveGState()
        ctx.translateBy(x: pivot.x, y: pivot.y)
        ctx.rotate(by: -angle)
        ctx.addPath(CGPath(roundedRect: cardLocal, cornerWidth: cardR, cornerHeight: cardR, transform: nil))
        ctx.setFillColor(accentBlue)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.translateBy(x: pivot.x, y: pivot.y)
        ctx.rotate(by: angle)
        ctx.setBlendMode(.clear)
        let seam: CGFloat = 16 * s
        let seamRect = cardLocal.insetBy(dx: -seam, dy: -seam)
        ctx.addPath(CGPath(roundedRect: seamRect, cornerWidth: cardR + seam, cornerHeight: cardR + seam, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.translateBy(x: pivot.x, y: pivot.y)
        ctx.rotate(by: angle)
        ctx.addPath(CGPath(roundedRect: cardLocal, cornerWidth: cardR, cornerHeight: cardR, transform: nil))
        ctx.setFillColor(pureWhite)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.endTransparencyLayer()
        ctx.restoreGState()

        guard let cgImage = ctx.makeImage() else {
            return NSApp.applicationIconImage ?? NSImage(size: NSSize(width: 256, height: 256))
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: 256, height: 256))
    }

    private static func renderCompactTile(pixelSize: Int) -> NSImage {
        let size = CGFloat(pixelSize)
        let s = size / 824.0
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: pixelSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image()
        }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        let tileRect = CGRect(x: 0, y: 0, width: size, height: size)
        let tileRadius: CGFloat = size * 0.225
        let tilePath = RoundedRectangle(cornerRadius: tileRadius, style: .continuous).path(in: tileRect).cgPath

        ctx.saveGState()
        ctx.addPath(tilePath)
        ctx.clip()

        ctx.setFillColor(CGColor(red: 0.095, green: 0.100, blue: 0.118, alpha: 1.0))
        ctx.fill(tileRect)

        let accentBlue = CGColor(red: 0.145, green: 0.455, blue: 1.0, alpha: 1.0)
        let pureWhite = CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)

        let cardW: CGFloat = 166 * s
        let cardH: CGFloat = 452 * s
        let cardR: CGFloat = cardW / 2
        let angle: CGFloat = 0.375
        let pivot = CGPoint(x: tileRect.midX, y: tileRect.midY - 166 * s)
        let cardLocal = CGRect(x: -cardW / 2, y: -cardW / 2, width: cardW, height: cardH)

        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)

        ctx.saveGState()
        ctx.translateBy(x: pivot.x, y: pivot.y)
        ctx.rotate(by: -angle)
        ctx.addPath(CGPath(roundedRect: cardLocal, cornerWidth: cardR, cornerHeight: cardR, transform: nil))
        ctx.setFillColor(accentBlue)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.translateBy(x: pivot.x, y: pivot.y)
        ctx.rotate(by: angle)
        ctx.setBlendMode(.clear)
        let seam: CGFloat = 20 * s
        let seamRect = cardLocal.insetBy(dx: -seam, dy: -seam)
        ctx.addPath(CGPath(roundedRect: seamRect, cornerWidth: cardR + seam, cornerHeight: cardR + seam, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.translateBy(x: pivot.x, y: pivot.y)
        ctx.rotate(by: angle)
        ctx.addPath(CGPath(roundedRect: cardLocal, cornerWidth: cardR, cornerHeight: cardR, transform: nil))
        ctx.setFillColor(pureWhite)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.endTransparencyLayer()
        ctx.restoreGState()

        let insetStroke = max(1.0, size / 64.0)
        let borderPath = RoundedRectangle(cornerRadius: max(1, tileRadius - insetStroke * 0.5), style: .continuous)
            .path(in: tileRect.insetBy(dx: insetStroke * 0.5, dy: insetStroke * 0.5))
            .cgPath
        ctx.addPath(borderPath)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.12))
        ctx.setLineWidth(insetStroke)
        ctx.strokePath()

        ctx.restoreGState()

        guard let cgImage = ctx.makeImage() else {
            return image()
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: 64, height: 64))
    }
}

/// Non-blocking App Icon view that hits NSCache synchronously (~50ns) and loads misses off-main
/// so fast scrolling through history from unfamiliar apps never stalls LaunchServices on @MainActor.
struct AsyncAppIconView: View {
    let bundleID: String?
    let fallbackSymbol: String
    var size: CGFloat = 22
    var frameSize: CGFloat = 26

    @State private var loadedIcon: NSImage?

    var body: some View {
        let resolved = loadedIcon ?? AssetCache.shared.cachedAppIcon(forBundleID: bundleID)
        Group {
            if let resolved {
                Image(nsImage: resolved)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.62, weight: .regular))
                    .foregroundStyle(.secondary.opacity(0.85))
            }
        }
        .frame(width: frameSize, height: frameSize)
        .task(id: bundleID) {
            guard let bundleID, !bundleID.isEmpty else {
                if loadedIcon != nil { loadedIcon = nil }
                return
            }
            // Fast path: body already rendered the synchronous NSCache hit — skip redundant @State mutation!
            if AssetCache.shared.cachedAppIcon(forBundleID: bundleID) != nil {
                return
            }
            loadedIcon = await AssetCache.shared.loadAppIconAsync(forBundleID: bundleID)
        }
    }
}

/// Unified elevated Settings / Dialog card with crisp hairline stroke and subtle surface contrast.
struct HoldVSurfaceCard<HeaderAccessory: View, Content: View>: View {
    let title: String?
    @ViewBuilder let headerAccessory: () -> HeaderAccessory
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    init(
        title: String? = nil,
        @ViewBuilder headerAccessory: @escaping () -> HeaderAccessory = { EmptyView() },
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.headerAccessory = headerAccessory
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    headerAccessory()
                }
                .padding(.horizontal, 4)
            }

            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: HoldVTheme.cardRadius, style: .continuous)
                        .fill(HoldVTheme.cardFill(for: colorScheme))
                        .overlay {
                            RoundedRectangle(cornerRadius: HoldVTheme.cardRadius, style: .continuous)
                                .strokeBorder(HoldVTheme.cardBorder(for: colorScheme), lineWidth: 0.75)
                        }
                        .shadow(
                            color: Color.black.opacity(colorScheme == .dark ? 0.16 : 0.035),
                            radius: colorScheme == .dark ? 6 : 8,
                            y: 2
                        )
                }
        }
    }
}

/// Unified HoldV input well with pixel-exact height, smooth HoldV Cobalt focus glow,
/// and optional trailing accessory — matches neighboring buttons cleanly with zero AppKit `.roundedBorder` mismatch.
struct HoldVInputWell<Content: View, Trailing: View>: View {
    var height: CGFloat = 30
    var cornerRadius: CGFloat = 8
    var isFocused: Bool = false
    @ViewBuilder let content: () -> Content
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.colorScheme) private var colorScheme

    init(
        height: CGFloat = 30,
        cornerRadius: CGFloat = 8,
        isFocused: Bool = false,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.height = height
        self.cornerRadius = cornerRadius
        self.isFocused = isFocused
        self.content = content
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 6) {
            content()
                .textFieldStyle(.plain)
                .focusEffectDisabled()
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.horizontal, 10)
        .frame(height: height)
        .background {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(colorScheme == .dark ? Color.black.opacity(0.24) : Color.white.opacity(0.95))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            isFocused
                                ? HoldVTheme.cobalt.opacity(colorScheme == .dark ? 0.85 : 0.78)
                                : HoldVTheme.cardBorder(for: colorScheme),
                            lineWidth: isFocused ? 1.25 : 0.8
                        )
                }
                .shadow(
                    color: isFocused ? HoldVTheme.cobalt.opacity(colorScheme == .dark ? 0.28 : 0.16) : .clear,
                    radius: isFocused ? 4 : 0
                )
        }
        .animation(.easeOut(duration: 0.14), value: isFocused)
    }
}
