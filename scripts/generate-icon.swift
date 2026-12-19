#!/usr/bin/env swift

import AppKit
import CoreGraphics
import Foundation
import SwiftUI

private func rgba(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, g, b, alpha])!
}

private func makeGradient(colors: [CGColor], locations: [CGFloat]) -> CGGradient {
    CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: colors as CFArray,
        locations: locations
    )!
}

private func drawCapsuleGlowAndFill(
    in ctx: CGContext,
    rect: CGRect,
    colors: [CGColor],
    glowColor: CGColor
) {
    let path = CGPath(
        roundedRect: rect,
        cornerWidth: rect.height / 2.0,
        cornerHeight: rect.height / 2.0,
        transform: nil
    )

    // Soft outer colored glow
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 18, color: glowColor)
    ctx.addPath(path)
    ctx.setFillColor(colors[1])
    ctx.fillPath()
    ctx.restoreGState()

    // Crisp horizontal bar gradient
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let barGrad = makeGradient(colors: colors, locations: [0.0, 0.52, 1.0])
    ctx.drawLinearGradient(
        barGrad,
        start: CGPoint(x: rect.minX, y: rect.midY),
        end: CGPoint(x: rect.maxX, y: rect.midY),
        options: []
    )

    // Delicate top gloss highlight
    let glossGrad = makeGradient(
        colors: [rgba(0xFFFFFF, alpha: 0.20), rgba(0xFFFFFF, alpha: 0.0)],
        locations: [0.0, 1.0]
    )
    ctx.drawLinearGradient(
        glossGrad,
        start: CGPoint(x: rect.midX, y: rect.minY),
        end: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.45),
        options: []
    )
    ctx.restoreGState()
}

private func renderAppIconPNG(to outputURL: URL) throws {
    let size = 1024
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        fatalError("Failed to allocate 1024x1024 RGBA bitmap context")
    }

    let ctx = nsCtx.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // Flip to top-left coordinate system (0,0 top-left; 1024,1024 bottom-right)
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: 1, y: -1)

    let iconRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squirclePath = RoundedRectangle(cornerRadius: 185.4, style: .continuous)
        .path(in: iconRect)
        .cgPath

    // 1. Ambient drop shadow behind macOS squircle (device-space -y = downward)
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -20),
        blur: 42,
        color: rgba(0x000000, alpha: 0.50)
    )
    ctx.addPath(squirclePath)
    ctx.setFillColor(rgba(0x0D0F16, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clipped obsidian glass base & ambient lighting
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    let bgGrad = makeGradient(
        colors: [rgba(0x1C202E), rgba(0x12151E), rgba(0x0A0C12)],
        locations: [0.0, 0.55, 1.0]
    )
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: 512, y: iconRect.minY),
        end: CGPoint(x: 512, y: iconRect.maxY),
        options: []
    )

    // Subtle top specular sheen
    let sheenGrad = makeGradient(
        colors: [rgba(0xFFFFFF, alpha: 0.06), rgba(0xFFFFFF, alpha: 0.0)],
        locations: [0.0, 1.0]
    )
    ctx.drawRadialGradient(
        sheenGrad,
        startCenter: CGPoint(x: 512, y: 110),
        startRadius: 0,
        endCenter: CGPoint(x: 512, y: 110),
        endRadius: 520,
        options: []
    )

    // Subtle emerald ambient glow behind NOW line
    let ambientNowGrad = makeGradient(
        colors: [rgba(0x34D399, alpha: 0.11), rgba(0x34D399, alpha: 0.0)],
        locations: [0.0, 1.0]
    )
    ctx.drawRadialGradient(
        ambientNowGrad,
        startCenter: CGPoint(x: 616, y: 480),
        startRadius: 0,
        endCenter: CGPoint(x: 616, y: 480),
        endRadius: 360,
        options: []
    )

    // 3. Recessed track capsules + 3 staggered colored timeline bars
    let trackLeft: CGFloat = 212
    let trackWidth: CGFloat = 600
    let barHeight: CGFloat = 96
    let rowYs: [CGFloat] = [316, 476, 636]

    for rowY in rowYs {
        let trackRect = CGRect(x: trackLeft, y: rowY, width: trackWidth, height: barHeight)
        let trackPath = CGPath(
            roundedRect: trackRect,
            cornerWidth: barHeight / 2.0,
            cornerHeight: barHeight / 2.0,
            transform: nil
        )
        ctx.saveGState()
        ctx.addPath(trackPath)
        ctx.setFillColor(rgba(0xFFFFFF, alpha: 0.055))
        ctx.fillPath()

        ctx.addPath(trackPath)
        ctx.setStrokeColor(rgba(0xFFFFFF, alpha: 0.05))
        ctx.setLineWidth(1.5)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // Row 1: Claude Amber
    drawCapsuleGlowAndFill(
        in: ctx,
        rect: CGRect(x: 212, y: rowYs[0], width: 428, height: barHeight),
        colors: [rgba(0xD97706), rgba(0xF59E0B), rgba(0xFBBF24)],
        glowColor: rgba(0xF59E0B, alpha: 0.24)
    )

    // Row 2: Codex Emerald
    drawCapsuleGlowAndFill(
        in: ctx,
        rect: CGRect(x: 392, y: rowYs[1], width: 380, height: barHeight),
        colors: [rgba(0x059669), rgba(0x10B981), rgba(0x34D399)],
        glowColor: rgba(0x10B981, alpha: 0.24)
    )

    // Row 3: Antigravity Sky
    drawCapsuleGlowAndFill(
        in: ctx,
        rect: CGRect(x: 284, y: rowYs[2], width: 432, height: barHeight),
        colors: [rgba(0x0284C7), rgba(0x0EA5E9), rgba(0x38BDF8)],
        glowColor: rgba(0x38BDF8, alpha: 0.24)
    )

    // 4. Vertical NOW indicator line & top dot
    let nowX: CGFloat = 616
    let dotRadius: CGFloat = 22
    let dotCenter = CGPoint(x: nowX, y: 250)
    let dotRect = CGRect(
        x: dotCenter.x - dotRadius,
        y: dotCenter.y - dotRadius,
        width: dotRadius * 2,
        height: dotRadius * 2
    )
    let dotPath = CGPath(ellipseIn: dotRect, transform: nil)

    let lineRect = CGRect(x: nowX - 8, y: 266, width: 16, height: 510)
    let linePath = CGPath(roundedRect: lineRect, cornerWidth: 8, cornerHeight: 8, transform: nil)

    // Soft dark separation halo so NOW line pops over Row 2 emerald bar
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 12, color: rgba(0x000000, alpha: 0.45))
    ctx.addPath(linePath)
    ctx.addPath(dotPath)
    ctx.setFillColor(rgba(0x0A0C12, alpha: 0.70))
    ctx.fillPath()
    ctx.restoreGState()

    // Emerald glow behind NOW line & dot
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 20, color: rgba(0x34D399, alpha: 0.55))
    ctx.addPath(linePath)
    ctx.addPath(dotPath)
    ctx.setFillColor(rgba(0x34D399, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Luminous mint-emerald vertical gradient on NOW line
    ctx.saveGState()
    ctx.addPath(linePath)
    ctx.clip()
    let lineGrad = makeGradient(
        colors: [rgba(0xD1FAE5), rgba(0x6EE7B7), rgba(0x34D399)],
        locations: [0.0, 0.5, 1.0]
    )
    ctx.drawLinearGradient(
        lineGrad,
        start: CGPoint(x: nowX, y: lineRect.minY),
        end: CGPoint(x: nowX, y: lineRect.maxY),
        options: []
    )
    ctx.restoreGState()

    // Luminous radial fill on NOW dot
    ctx.saveGState()
    ctx.addPath(dotPath)
    ctx.clip()
    let dotGrad = makeGradient(
        colors: [rgba(0xECFDF5), rgba(0x6EE7B7), rgba(0x34D399)],
        locations: [0.0, 0.55, 1.0]
    )
    ctx.drawRadialGradient(
        dotGrad,
        startCenter: CGPoint(x: dotCenter.x, y: dotCenter.y - 6),
        startRadius: 0,
        endCenter: dotCenter,
        endRadius: dotRadius,
        options: []
    )
    ctx.restoreGState()

    // 5. Crisp inner glass rim stroke
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.setLineWidth(5.0) // clipped to squircle -> 2.5pt visible inside
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let rimGrad = makeGradient(
        colors: [rgba(0xFFFFFF, alpha: 0.22), rgba(0xFFFFFF, alpha: 0.06), rgba(0xFFFFFF, alpha: 0.04)],
        locations: [0.0, 0.5, 1.0]
    )
    ctx.drawLinearGradient(
        rimGrad,
        start: CGPoint(x: 512, y: iconRect.minY),
        end: CGPoint(x: 512, y: iconRect.maxY),
        options: []
    )
    ctx.restoreGState()

    ctx.restoreGState() // end squircle clip

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode PNG data")
    }
    try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try pngData.write(to: outputURL, options: .atomic)
}

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let defaultOut = repoRoot.appendingPathComponent("assets/AppIcon.png")
let outputURL = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : defaultOut

try renderAppIconPNG(to: outputURL)
print("Generated icon PNG at: \(outputURL.path)")
