import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: swift generate_icon.swift <root_dir>\n", stderr)
    exit(1)
}

let rootDir = URL(fileURLWithPath: CommandLine.arguments[1])
let resourcesDir = rootDir.appendingPathComponent("Resources", isDirectory: true)
let iconsetDir = resourcesDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
let icnsURL = resourcesDir.appendingPathComponent("AppIcon.icns")

try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> NSImage {
    let s = CGFloat(pixelSize)
    let img = NSImage(size: NSSize(width: s, height: s))
    img.lockFocus()
    defer { img.unlockFocus() }

    guard let ctx = NSGraphicsContext.current?.cgContext else { return img }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS squircle inset
    let inset = s * 0.085
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = rect.width * 0.225
    let bgPath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Background gradient: deep obsidian to matte charcoal
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()
    let bgColors = [
        NSColor(calibratedRed: 0.12, green: 0.12, blue: 0.13, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.03, green: 0.03, blue: 0.035, alpha: 1.0).cgColor
    ] as CFArray
    if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: bgColors, locations: [0, 1]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: s / 2, y: rect.maxY),
            end: CGPoint(x: s / 2, y: rect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // Subtle hairline outer rim
    ctx.addPath(bgPath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.strokePath()

    // Vinyl disc
    let center = CGPoint(x: s / 2, y: s / 2)
    let discR = rect.width * 0.34

    // Outer vinyl ring
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
    ctx.setLineWidth(max(1.5, s * 0.036))
    ctx.addArc(center: center, radius: discR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()

    // Subtle concentric groove arcs
    let grooveRadii: [CGFloat] = [discR * 0.72, discR * 0.52]
    for (idx, r) in grooveRadii.enumerated() {
        let alpha: CGFloat = idx == 0 ? 0.52 : 0.32
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(alpha).cgColor)
        ctx.setLineWidth(max(1.0, s * 0.018))
        ctx.setLineCap(.round)

        ctx.addArc(center: center, radius: r, startAngle: .pi * 0.12, endAngle: .pi * 0.55, clockwise: false)
        ctx.strokePath()

        ctx.addArc(center: center, radius: r, startAngle: .pi * 1.12, endAngle: .pi * 1.55, clockwise: false)
        ctx.strokePath()
    }

    // Center spindle ring
    let spindleR = discR * 0.24
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
    ctx.setLineWidth(max(1.2, s * 0.028))
    ctx.addArc(center: center, radius: spindleR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()

    return img
}

let entries: [(String, Int)] = [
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

for (filename, px) in entries {
    let img = renderIcon(pixelSize: px)
    guard let tiff = img.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        fputs("Failed to encode \(filename)\n", stderr)
        exit(1)
    }
    try png.write(to: iconsetDir.appendingPathComponent(filename))
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsURL.path]
try proc.run()
proc.waitUntilExit()

if proc.terminationStatus != 0 {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}

try? FileManager.default.removeItem(at: iconsetDir)
print("Generated \(icnsURL.path)")
