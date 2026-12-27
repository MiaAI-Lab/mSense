// Draws the mSense icon and writes every size the apps need.
// Run from the project folder: swift Artwork/make-icons.swift
import AppKit

func color(_ hex: Int) -> CGColor {
    CGColor(
        srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255,
        alpha: 1)
}

/// Four dashboard tiles that form a shield, on a 1024-point canvas.
func tiles(_ c: CGContext, _ colors: [Int]) {
    let left = CGMutablePath()
    let right = CGMutablePath()
    left.move(to: .init(x: 268, y: 554))
    left.addLine(to: .init(x: 466, y: 554))
    left.addLine(to: .init(x: 466, y: 782))
    left.addCurve(to: .init(x: 268, y: 554), control1: .init(x: 346, y: 726), control2: .init(x: 274, y: 654))
    right.addPath(left, transform: .init(a: -1, b: 0, c: 0, d: 1, tx: 1024, ty: 0))
    let shapes = [
        CGPath(rect: .init(x: 268, y: 240, width: 198, height: 222), transform: nil),
        CGPath(rect: .init(x: 558, y: 240, width: 198, height: 222), transform: nil), left, right,
    ]
    c.setLineJoin(.round)
    c.setLineWidth(56)
    for (shape, hex) in zip(shapes, colors) {
        c.setFillColor(color(hex))
        c.setStrokeColor(color(hex))
        c.addPath(shape)
        c.closePath()
        c.drawPath(using: .fillStroke)
    }
}

/// Leaves the margin and rounded corners that Mac icons need.
func icon(_ size: Int, to path: String) throws {
    let c = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    c.translateBy(x: 0, y: CGFloat(size))
    c.scaleBy(x: CGFloat(size) / 1024, y: -CGFloat(size) / 1024)
    c.translateBy(x: 100, y: 100)
    c.scaleBy(x: 824 / 1024, y: 824 / 1024)
    c.addPath(
        CGPath(
            roundedRect: .init(x: 0, y: 0, width: 1024, height: 1024), cornerWidth: 230, cornerHeight: 230,
            transform: nil))
    c.clip()
    let shades = [0x2B2B2E, 0x0B0B0C]
    let gradient = CGGradient(colorsSpace: c.colorSpace, colors: shades.map(color) as CFArray, locations: nil)!
    c.drawLinearGradient(gradient, start: .zero, end: .init(x: 0, y: 1024), options: [])
    tiles(c, [0xF4F4F5, 0x8B8B91, 0x8B8B91, 0xFF7A2F])
    let image = NSBitmapImageRep(cgImage: c.makeImage()!)
    try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let set = NSTemporaryDirectory() + "mSense.iconset"
try? FileManager.default.removeItem(atPath: set)
try FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try icon(size, to: "\(set)/icon_\(size)x\(size).png")
    try icon(size * 2, to: "\(set)/icon_\(size)x\(size)@2x.png")
}
let tool = try Process.run(
    URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set, "-o", "mSense.icns"])
tool.waitUntilExit()
try icon(512, to: "Artwork/icon.png")
exit(tool.terminationStatus)
