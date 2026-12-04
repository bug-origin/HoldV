#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation
import SwiftUI

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_png_path>\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]
let size: CGFloat = 1024

let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: Int(size),
    height: Int(size),
    bitsPerComponent: 8,
    bytesPerRow: Int(size) * 4,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("Failed to create CGContext\n", stderr)
    exit(1)
}

ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)
ctx.interpolationQuality = .high

func continuousSquircle(_ rect: CGRect, cornerRadius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        .path(in: rect)
        .cgPath
}

let inkBg = CGColor(red: 0.086, green: 0.090, blue: 0.106, alpha: 1.0)     // #16171B
let accentBlue = CGColor(red: 0.145, green: 0.455, blue: 1.0, alpha: 1.0) // #2574FF
let pureWhite = CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)

// 1. Standard macOS continuous squircle base tile (824x824 centered on 1024x1024 canvas)
let inset: CGFloat = 100
let tileRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let tileRadius: CGFloat = 185.4
let tilePath = continuousSquircle(tileRect, cornerRadius: tileRadius)

// Restrained macOS Dock ambient drop shadow
ctx.saveGState()
ctx.setShadow(
    offset: CGSize(width: 0, height: -12),
    blur: 24,
    color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.24)
)
ctx.addPath(tilePath)
ctx.setFillColor(inkBg)
ctx.fillPath()
ctx.restoreGState()

// Delicate inner hairline edge for crisp separation on dark wallpapers
ctx.saveGState()
ctx.addPath(continuousSquircle(tileRect.insetBy(dx: 1, dy: 1), cornerRadius: tileRadius - 1))
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.08))
ctx.setLineWidth(2)
ctx.strokePath()
ctx.restoreGState()

// 2. HoldV "Twin-Card V" (双页成 V)
// Two identical stadium-rounded sheets converging at a shared bottom apex to form an unmistakable V.
let cardW: CGFloat = 158
let cardH: CGFloat = 430
let cardR: CGFloat = cardW / 2 // Exact semicircular caps guarantee zero stray slivers at the apex
let angle: CGFloat = 0.375     // ~21.5 degrees
let pivot = CGPoint(x: tileRect.midX, y: tileRect.midY - 126)
let cardLocal = CGRect(x: -cardW / 2, y: -cardW / 2, width: cardW, height: cardH)

// Right rear sheet (vibrant cobalt blue)
ctx.saveGState()
ctx.translateBy(x: pivot.x, y: pivot.y)
ctx.rotate(by: -angle)
ctx.addPath(CGPath(roundedRect: cardLocal, cornerWidth: cardR, cornerHeight: cardR, transform: nil))
ctx.setFillColor(accentBlue)
ctx.fillPath()
ctx.restoreGState()

// Crisp negative-space separation seam cleanly parting the two cards
ctx.saveGState()
ctx.translateBy(x: pivot.x, y: pivot.y)
ctx.rotate(by: angle)
let seam: CGFloat = 16
let seamRect = cardLocal.insetBy(dx: -seam, dy: -seam)
ctx.addPath(CGPath(roundedRect: seamRect, cornerWidth: cardR + seam, cornerHeight: cardR + seam, transform: nil))
ctx.setFillColor(inkBg)
ctx.fillPath()
ctx.restoreGState()

// Left front sheet (crisp pure white)
ctx.saveGState()
ctx.translateBy(x: pivot.x, y: pivot.y)
ctx.rotate(by: angle)
ctx.addPath(CGPath(roundedRect: cardLocal, cornerWidth: cardR, cornerHeight: cardR, transform: nil))
ctx.setFillColor(pureWhite)
ctx.fillPath()
ctx.restoreGState()

// 3. Encode PNG
guard let image = ctx.makeImage() else {
    fputs("Failed to finalize image\n", stderr)
    exit(1)
}
let bitmapRep = NSBitmapImageRep(cgImage: image)
guard let pngData = bitmapRep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try pngData.write(to: URL(fileURLWithPath: outputPath))
print("Generated HoldV icon at \(outputPath)")
