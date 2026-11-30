import AppKit
import CoreGraphics

let size = 1024
let width = CGFloat(size)
let height = CGFloat(size)

let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fatalError("Failed to create CGContext")
}

// 1. Deep Obsidian Midnight Canvas
let bgColors = [
    CGColor(red: 0.04, green: 0.06, blue: 0.12, alpha: 1.0),
    CGColor(red: 0.07, green: 0.11, blue: 0.21, alpha: 1.0),
    CGColor(red: 0.03, green: 0.05, blue: 0.10, alpha: 1.0)
] as CFArray
let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0])!
ctx.drawLinearGradient(bgGradient, start: CGPoint(x: 0, y: height), end: CGPoint(x: width, y: 0), options: [])

// 2. Ambient Aurora Orbs (Diffused Glow)
func drawOrb(center: CGPoint, radius: CGFloat, r: CGFloat, g: CGFloat, b: CGFloat, alpha: CGFloat) {
    let colors = [
        CGColor(red: r, green: g, blue: b, alpha: alpha),
        CGColor(red: r, green: g, blue: b, alpha: alpha * 0.35),
        CGColor(red: r, green: g, blue: b, alpha: 0.0)
    ] as CFArray
    let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 0.45, 1.0])!
    ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
}

drawOrb(center: CGPoint(x: 260, y: 760), radius: 480, r: 0.20, g: 0.82, b: 0.72, alpha: 0.52) // Celadon Mint
drawOrb(center: CGPoint(x: 780, y: 280), radius: 500, r: 0.48, g: 0.45, b: 0.96, alpha: 0.50) // Iris Periwinkle
drawOrb(center: CGPoint(x: 680, y: 740), radius: 340, r: 0.94, g: 0.74, b: 0.42, alpha: 0.30) // Champagne Gold

// 3. Layered Frosted Glass Cards (iOS 27 Multi-Layer Glass Iconography)
func drawGlassPlate(rect: CGRect, cornerRadius: CGFloat, rotation: CGFloat, fillAlpha: CGFloat, borderAlpha: CGFloat) {
    ctx.saveGState()
    let center = CGPoint(x: rect.midX, y: rect.midY)
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: rotation)
    let localRect = CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height)
    let path = CGPath(roundedRect: localRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    ctx.setShadow(offset: CGSize(width: 0, height: -24), blur: 48, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42))
    ctx.addPath(path)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: fillAlpha))
    ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)

    // Inner glass gradient sheen
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let sheenColors = [
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: fillAlpha * 1.9),
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: fillAlpha * 0.25)
    ] as CFArray
    let sheen = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: localRect.minX, y: localRect.maxY), end: CGPoint(x: localRect.maxX, y: localRect.minY), options: [])
    ctx.restoreGState()

    // Specular rim stroke
    ctx.addPath(path)
    ctx.setLineWidth(4.5)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: borderAlpha))
    ctx.strokePath()
    ctx.restoreGState()
}

// Back rotated frosted glass layer
drawGlassPlate(rect: CGRect(x: 220, y: 230, width: 584, height: 564), cornerRadius: 130, rotation: -0.14, fillAlpha: 0.10, borderAlpha: 0.24)

// Front hero frosted glass lens
drawGlassPlate(rect: CGRect(x: 202, y: 202, width: 620, height: 620), cornerRadius: 148, rotation: 0.0, fillAlpha: 0.16, borderAlpha: 0.48)

// 4. Acoustic Wave Bars (5 Stages of Shang Wenjie Method: Immersion -> Dictation -> Analysis -> Recitation -> Retelling)
let barWidths: CGFloat = 46
let gap: CGFloat = 34
let heights: [CGFloat] = [150, 260, 360, 240, 170]
let totalWidth = CGFloat(heights.count) * barWidths + CGFloat(heights.count - 1) * gap
let startX = (width - totalWidth) / 2.0

for (idx, h) in heights.enumerated() {
    let x = startX + CGFloat(idx) * (barWidths + gap)
    let y = (height - h) / 2.0
    let barRect = CGRect(x: x, y: y, width: barWidths, height: h)
    let barPath = CGPath(roundedRect: barRect, cornerWidth: barWidths / 2, cornerHeight: barWidths / 2, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 24, color: CGColor(red: 0.30, green: 0.88, blue: 0.80, alpha: 0.45))
    ctx.addPath(barPath)
    ctx.clip()

    let cTop: CGColor
    let cBot: CGColor
    if idx == 2 {
        cTop = CGColor(red: 0.98, green: 0.99, blue: 1.0, alpha: 0.98)
        cBot = CGColor(red: 0.45, green: 0.93, blue: 0.84, alpha: 0.95)
    } else {
        cTop = CGColor(red: 0.92, green: 0.96, blue: 1.0, alpha: 0.92)
        cBot = CGColor(red: 0.62, green: 0.68, blue: 0.98, alpha: 0.82)
    }
    let barGrad = CGGradient(colorsSpace: colorSpace, colors: [cTop, cBot] as CFArray, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(barGrad, start: CGPoint(x: x, y: y + h), end: CGPoint(x: x, y: y), options: [])
    ctx.restoreGState()
}

guard let cgImage = ctx.makeImage() else {
    fatalError("Failed to make CGImage")
}

let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
guard let pngData = bitmapRep.representation(using: .png, properties: [:]) else {
    fatalError("Failed to encode PNG")
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try pngData.write(to: outputURL)
print("Generated icon at \(outputURL.path)")
