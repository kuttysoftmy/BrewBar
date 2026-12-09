import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output.iconset>\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> Data? {
    let size = CGFloat(pixelSize)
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

    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext

    let inset = size * 0.08
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = rect.width * 0.225
    let bgPath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    cg.saveGState()
    cg.addPath(bgPath)
    cg.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let colors = [
        CGColor(colorSpace: colorSpace, components: [0.18, 0.13, 0.07, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.58, 0.34, 0.08, 1.0])!
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
        cg.drawLinearGradient(
            gradient,
            start: CGPoint(x: rect.minX, y: rect.minY),
            end: CGPoint(x: rect.maxX, y: rect.maxY),
            options: []
        )
    }

    let glowColors = [
        CGColor(colorSpace: colorSpace, components: [0.98, 0.76, 0.25, 0.34])!,
        CGColor(colorSpace: colorSpace, components: [0.98, 0.76, 0.25, 0.0])!
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        cg.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: size * 0.5, y: size * 0.64),
            startRadius: 0,
            endCenter: CGPoint(x: size * 0.5, y: size * 0.64),
            endRadius: size * 0.45,
            options: []
        )
    }
    cg.restoreGState()

    cg.saveGState()
    cg.addPath(bgPath)
    cg.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 0.86, 0.55, 0.28])!)
    cg.setLineWidth(max(1.0, size * 0.015))
    cg.strokePath()
    cg.restoreGState()

    if let symbol = NSImage(systemSymbolName: "shippingbox.fill", accessibilityDescription: nil) {
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: size * 0.42, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor(calibratedRed: 1.0, green: 0.93, blue: 0.76, alpha: 1.0)]))
        let configured = symbol.withSymbolConfiguration(symbolConfig) ?? symbol
        let imgSize = configured.size
        let drawRect = CGRect(
            x: (size - imgSize.width) / 2.0,
            y: (size - imgSize.height) / 2.0,
            width: imgSize.width,
            height: imgSize.height
        )
        configured.draw(in: drawRect)
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(name: String, px: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for spec in specs {
    if let data = renderIcon(pixelSize: spec.px) {
        try data.write(to: iconsetURL.appendingPathComponent(spec.name))
    }
}
