#!/usr/bin/env swift

import AppKit
import CoreGraphics
import Foundation
import SwiftUI

private let canvasWidth: CGFloat = 660
private let canvasHeight: CGFloat = 400

private func rgba(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, g, b, alpha])!
}

private func nsColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return NSColor(deviceRed: r, green: g, blue: b, alpha: alpha)
}

private func makeGradient(colors: [CGColor], locations: [CGFloat]) -> CGGradient {
    CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: colors as CFArray,
        locations: locations
    )!
}

private func continuousRoundedPath(rect: CGRect, cornerRadius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        .path(in: rect)
        .cgPath
}

private func drawCenteredText(
    _ text: String,
    font: NSFont,
    color: NSColor,
    centerX: CGFloat,
    topY: CGFloat
) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center

    let attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color,
        .paragraphStyle: paragraph
    ]
    let attrString = NSAttributedString(string: text, attributes: attributes)
    let measured = attrString.size()
    let drawRect = CGRect(
        x: centerX - measured.width / 2.0,
        y: topY,
        width: ceil(measured.width) + 4,
        height: ceil(measured.height)
    )
    attrString.draw(in: drawRect)
}

private func drawPedestalCard(
    in ctx: CGContext,
    rect: CGRect,
    dashedInnerAccent: Bool
) {
    let cardPath = continuousRoundedPath(rect: rect, cornerRadius: 24)

    // Soft ambient shadow behind card (negative height = downward in flipped NSBitmapImageRep)
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -6),
        blur: 18,
        color: rgba(0x0F172A, alpha: 0.06)
    )
    ctx.addPath(cardPath)
    ctx.setFillColor(rgba(0xFFFFFF, alpha: 0.80))
    ctx.fillPath()
    ctx.restoreGState()

    // Crisp card border
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.setStrokeColor(rgba(0x94A3B8, alpha: 0.25))
    ctx.setLineWidth(1.0)
    ctx.strokePath()
    ctx.restoreGState()

    if dashedInnerAccent {
        let innerRect = rect.insetBy(dx: 6, dy: 6)
        let innerPath = continuousRoundedPath(rect: innerRect, cornerRadius: 19)
        ctx.saveGState()
        ctx.addPath(innerPath)
        ctx.setStrokeColor(rgba(0x10B981, alpha: 0.35))
        ctx.setLineWidth(1.25)
        ctx.setLineDash(phase: 0, lengths: [5, 4])
        ctx.strokePath()
        ctx.restoreGState()
    }
}

private func renderBackgroundPNG(scale: Int, to outputURL: URL) throws {
    let pixelWidth = Int(canvasWidth) * scale
    let pixelHeight = Int(canvasHeight) * scale

    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelWidth,
        pixelsHigh: pixelHeight,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fatalError("Failed to allocate \(pixelWidth)x\(pixelHeight) RGBA bitmap")
    }
    rep.size = NSSize(width: canvasWidth, height: canvasHeight)

    guard let rawCtx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else {
        fatalError("Failed to obtain CGContext from bitmap")
    }

    rawCtx.saveGState()
    rawCtx.setAllowsAntialiasing(true)
    rawCtx.setShouldAntialias(true)
    rawCtx.interpolationQuality = .high

    // NSGraphicsContext(bitmapImageRep:) already scales point space (rep.size) to pixelsWide/pixelsHigh.
    // Flip to top-left origin (0,0) -> (660,400) in point coordinates.
    rawCtx.translateBy(x: 0, y: canvasHeight)
    rawCtx.scaleBy(x: 1, y: -1)

    let flippedNSContext = NSGraphicsContext(cgContext: rawCtx, flipped: true)
    let previousContext = NSGraphicsContext.current
    NSGraphicsContext.current = flippedNSContext
    defer {
        NSGraphicsContext.current = previousContext
        rawCtx.restoreGState()
    }

    let ctx = rawCtx

    // 1. Clean cool porcelain background gradient (#F8FAFC -> #EEF2F7)
    let bgGrad = makeGradient(
        colors: [rgba(0xF8FAFC), rgba(0xEEF2F7)],
        locations: [0.0, 1.0]
    )
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: canvasWidth / 2.0, y: 0),
        end: CGPoint(x: canvasWidth / 2.0, y: canvasHeight),
        options: []
    )

    // Subtle top-center emerald ambient glow (4% opacity)
    let topGlow = makeGradient(
        colors: [rgba(0x10B981, alpha: 0.04), rgba(0x10B981, alpha: 0.0)],
        locations: [0.0, 1.0]
    )
    ctx.drawRadialGradient(
        topGlow,
        startCenter: CGPoint(x: canvasWidth / 2.0, y: 20),
        startRadius: 0,
        endCenter: CGPoint(x: canvasWidth / 2.0, y: 20),
        endRadius: 340,
        options: []
    )

    // 2. Top brand accent: 3-pill horizontal motif centered around y = 26
    let pillColors: [CGColor] = [rgba(0xF59E0B), rgba(0x10B981), rgba(0x0EA5E9)]
    let pillWidths: [CGFloat] = [18, 22, 14]
    let pillGap: CGFloat = 5
    let pillHeight: CGFloat = 5
    let totalPillWidth = pillWidths.reduce(0, +) + pillGap * CGFloat(pillWidths.count - 1)
    var currentPillX = (canvasWidth - totalPillWidth) / 2.0
    let pillY: CGFloat = 26 - pillHeight / 2.0

    for (index, width) in pillWidths.enumerated() {
        let pillRect = CGRect(x: currentPillX, y: pillY, width: width, height: pillHeight)
        let pillPath = CGPath(
            roundedRect: pillRect,
            cornerWidth: pillHeight / 2.0,
            cornerHeight: pillHeight / 2.0,
            transform: nil
        )
        ctx.saveGState()
        ctx.addPath(pillPath)
        ctx.setFillColor(pillColors[index])
        ctx.fillPath()
        ctx.restoreGState()
        currentPillX += width + pillGap
    }

    // 3. Header title & subtitle
    drawCenteredText(
        "AgentCalendar",
        font: NSFont.systemFont(ofSize: 22, weight: .semibold),
        color: nsColor(0x0F172A),
        centerX: canvasWidth / 2.0,
        topY: 42
    )

    drawCenteredText(
        "将应用拖入右侧 Applications 文件夹完成安装",
        font: NSFont.systemFont(ofSize: 12.5, weight: .regular),
        color: nsColor(0x64748B),
        centerX: canvasWidth / 2.0,
        topY: 75
    )

    // 4. Two symmetrical pedestal cards enclosing 128pt icons & bottom labels
    drawPedestalCard(
        in: ctx,
        rect: CGRect(x: 92, y: 126, width: 186, height: 196),
        dashedInnerAccent: false
    )
    drawPedestalCard(
        in: ctx,
        rect: CGRect(x: 382, y: 126, width: 186, height: 196),
        dashedInnerAccent: true
    )

    // 5. Center drag-arrow badge aligned with icon centers at (330, 210)
    let badgeRect = CGRect(x: 307, y: 187, width: 46, height: 46)
    let badgePath = CGPath(ellipseIn: badgeRect, transform: nil)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -4),
        blur: 12,
        color: rgba(0x0F172A, alpha: 0.08)
    )
    ctx.addPath(badgePath)
    ctx.setFillColor(rgba(0xFFFFFF, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(badgePath)
    ctx.setStrokeColor(rgba(0x10B981, alpha: 0.25))
    ctx.setLineWidth(1.0)
    ctx.strokePath()
    ctx.restoreGState()

    // Crisp right-pointing arrow inside badge
    ctx.saveGState()
    ctx.setStrokeColor(rgba(0x10B981))
    ctx.setLineWidth(2.4)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    ctx.move(to: CGPoint(x: 320, y: 210))
    ctx.addLine(to: CGPoint(x: 340, y: 210))

    ctx.move(to: CGPoint(x: 333, y: 203))
    ctx.addLine(to: CGPoint(x: 340, y: 210))
    ctx.addLine(to: CGPoint(x: 333, y: 217))
    ctx.strokePath()
    ctx.restoreGState()

    // 6. Subtle footer
    drawCenteredText(
        "macOS 14.0+ · 菜单栏多 Agent 额度时间轴",
        font: NSFont.systemFont(ofSize: 11, weight: .regular),
        color: nsColor(0x94A3B8),
        centerX: canvasWidth / 2.0,
        topY: 356
    )

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode PNG data")
    }
    try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try pngData.write(to: outputURL, options: .atomic)
}

private func buildMultiResTIFF(oneX: URL, twoX: URL, outputURL: URL) throws {
    try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
    process.arguments = ["-cathidpicheck", oneX.path, twoX.path, "-out", outputURL.path]

    let stderrPipe = Pipe()
    process.standardError = stderrPipe

    try process.run()
    process.waitUntilExit()

    if process.terminationStatus != 0 {
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let errText = String(data: errData, encoding: .utf8) ?? "Unknown tiffutil error"
        throw NSError(
            domain: "DMGBackgroundGenerator",
            code: Int(process.terminationStatus),
            userInfo: [NSLocalizedDescriptionKey: "tiffutil failed: \(errText)"]
        )
    }
}

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
var outputURL = repoRoot.appendingPathComponent("assets/dmg-background.tiff")
var previewURL: URL?

var i = 1
while i < CommandLine.arguments.count {
    let arg = CommandLine.arguments[i]
    if arg == "--preview" {
        guard i + 1 < CommandLine.arguments.count else {
            fputs("Error: --preview requires a path argument\n", stderr)
            exit(1)
        }
        previewURL = URL(fileURLWithPath: CommandLine.arguments[i + 1])
        i += 2
    } else if !arg.hasPrefix("--") {
        outputURL = URL(fileURLWithPath: arg)
        i += 1
    } else {
        fputs("Error: Unknown option \(arg)\n", stderr)
        exit(1)
    }
}

let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dmg-bg-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempDir) }

let png1x = tempDir.appendingPathComponent("background.png")
let png2x = tempDir.appendingPathComponent("background@2x.png")

try renderBackgroundPNG(scale: 1, to: png1x)
try renderBackgroundPNG(scale: 2, to: png2x)

if let previewURL {
    try FileManager.default.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: previewURL.path) {
        try FileManager.default.removeItem(at: previewURL)
    }
    try FileManager.default.copyItem(at: png2x, to: previewURL)
    print("Generated 2x preview PNG at: \(previewURL.path)")
}

try buildMultiResTIFF(oneX: png1x, twoX: png2x, outputURL: outputURL)
print("Generated HiDPI DMG background TIFF at: \(outputURL.path)")
