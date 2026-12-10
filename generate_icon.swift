import AppKit
import CoreGraphics
import Foundation

// Renders a crisp macOS App Icon (1024x1024 master + full .iconset) for NativeLiveSubtitle
let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/AppIcon.iconset"
try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> Data? {
    let s = CGFloat(pixelSize)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)

    // macOS standard icon inset & rounded squircle
    let inset = s * 0.095
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Subtle outer drop shadow
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.03, color: NSColor.black.withAlphaComponent(0.32).cgColor)
    cg.addPath(squircle)
    cg.setFillColor(NSColor(calibratedRed: 0.07, green: 0.09, blue: 0.16, alpha: 1.0).cgColor)
    cg.fillPath()
    cg.restoreGState()

    // Clip to squircle and paint deep midnight-indigo to ocean-cyan gradient
    cg.saveGState()
    cg.addPath(squircle)
    cg.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.24, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.11, green: 0.24, blue: 0.44, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.06, green: 0.44, blue: 0.56, alpha: 1.0).cgColor
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.58, 1.0]) {
        cg.drawLinearGradient(
            grad,
            start: CGPoint(x: rect.minX, y: rect.maxY),
            end: CGPoint(x: rect.maxX, y: rect.minY),
            options: []
        )
    }

    // Soft glowing aura top-right
    let glowColors = [
        NSColor(calibratedRed: 0.36, green: 0.86, blue: 0.96, alpha: 0.32).cgColor,
        NSColor(calibratedRed: 0.36, green: 0.86, blue: 0.96, alpha: 0.0).cgColor
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        let center = CGPoint(x: rect.maxX - rect.width * 0.22, y: rect.maxY - rect.height * 0.22)
        cg.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: rect.width * 0.65, options: [])
    }

    // Center live audio waveform bars (5 sleek glowing pills)
    let barHeights: [CGFloat] = [0.13, 0.25, 0.34, 0.22, 0.15]
    let barWidth = rect.width * 0.056
    let barSpacing = rect.width * 0.044
    let totalW = CGFloat(barHeights.count) * barWidth + CGFloat(barHeights.count - 1) * barSpacing
    let startX = rect.midX - totalW / 2
    let waveCenterY = rect.minY + rect.height * 0.60

    for (i, hRatio) in barHeights.enumerated() {
        let h = rect.height * hRatio
        let x = startX + CGFloat(i) * (barWidth + barSpacing)
        let barRect = CGRect(x: x, y: waveCenterY - h / 2, width: barWidth, height: h)
        let path = CGPath(roundedRect: barRect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil)
        cg.addPath(path)
        let alpha: CGFloat = (i == 2) ? 0.98 : 0.85
        cg.setFillColor(NSColor(calibratedRed: 0.65, green: 0.95, blue: 1.0, alpha: alpha).cgColor)
        cg.fillPath()
    }

    // Frosted glass cinema subtitle card at bottom
    let cardW = rect.width * 0.74
    let cardH = rect.height * 0.24
    let cardRect = CGRect(
        x: rect.midX - cardW / 2,
        y: rect.minY + rect.height * 0.13,
        width: cardW,
        height: cardH
    )
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cardH * 0.28, cornerHeight: cardH * 0.28, transform: nil)
    cg.addPath(cardPath)
    cg.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
    cg.fillPath()

    cg.addPath(cardPath)
    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.28).cgColor)
    cg.setLineWidth(max(1.0, s * 0.004))
    cg.strokePath()

    // Two clean subtitle lines inside the glass bar
    let line1W = cardW * 0.72
    let line1H = cardH * 0.19
    let line1Rect = CGRect(
        x: cardRect.midX - line1W / 2,
        y: cardRect.midY + cardH * 0.08,
        width: line1W,
        height: line1H
    )
    cg.addPath(CGPath(roundedRect: line1Rect, cornerWidth: line1H / 2, cornerHeight: line1H / 2, transform: nil))
    cg.setFillColor(NSColor.white.withAlphaComponent(0.95).cgColor)
    cg.fillPath()

    let line2W = cardW * 0.46
    let line2H = cardH * 0.17
    let line2Rect = CGRect(
        x: cardRect.midX - line2W / 2,
        y: cardRect.midY - cardH * 0.24,
        width: line2W,
        height: line2H
    )
    cg.addPath(CGPath(roundedRect: line2Rect, cornerWidth: line2H / 2, cornerHeight: line2H / 2, transform: nil))
    cg.setFillColor(NSColor(calibratedRed: 0.56, green: 0.90, blue: 1.0, alpha: 0.92).cgColor)
    cg.fillPath()

    // Subtle inner rim highlight on squircle
    cg.addPath(squircle)
    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
    cg.setLineWidth(max(1.0, s * 0.005))
    cg.strokePath()

    cg.restoreGState()
    NSGraphicsContext.restoreGraphicsState()

    return rep.representation(using: .png, properties: [:])
}

let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, px) in sizes {
    if let data = renderIcon(pixelSize: px) {
        try data.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
    }
}
print("ICONSET_OK: \(outDir)")
