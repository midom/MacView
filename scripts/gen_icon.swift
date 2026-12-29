#!/usr/bin/env swift
import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: gen_icon.swift <output.icns>\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]

func renderIcon(size: Int) -> Data? {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: size, height: size)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    guard let ctx = NSGraphicsContext.current?.cgContext else { return nil }

    let s = CGFloat(size)
    let rect = CGRect(x: 0, y: 0, width: s, height: s)
    let inset = s * 0.08
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let corner = s * 0.22

    // Background squircle with deep obsidian-indigo gradient
    let bgPath = CGPath(roundedRect: cardRect, cornerWidth: corner, cornerHeight: corner, transform: nil)
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        CGColor(red: 0.09, green: 0.12, blue: 0.24, alpha: 1.0),
        CGColor(red: 0.04, green: 0.06, blue: 0.13, alpha: 1.0),
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: s * 0.2, y: s), end: CGPoint(x: s * 0.8, y: 0), options: [])
    }

    // Subtle telemetry grid lines
    ctx.setStrokeColor(CGColor(red: 0.35, green: 0.68, blue: 1.0, alpha: 0.15))
    ctx.setLineWidth(max(1.0, s * 0.006))
    for i in 1...4 {
        let y = cardRect.minY + cardRect.height * CGFloat(i) / 5.0
        ctx.move(to: CGPoint(x: cardRect.minX, y: y))
        ctx.addLine(to: CGPoint(x: cardRect.maxX, y: y))
    }
    ctx.strokePath()

    // Glowing cyan activity waveform
    let wavePoints: [(CGFloat, CGFloat)] = [
        (0.14, 0.44), (0.24, 0.44), (0.31, 0.66), (0.38, 0.30),
        (0.47, 0.80), (0.55, 0.36), (0.63, 0.70), (0.71, 0.48),
        (0.78, 0.58), (0.86, 0.48)
    ]

    let wavePath = CGMutablePath()
    for (idx, pt) in wavePoints.enumerated() {
        let p = CGPoint(x: s * pt.0, y: s * pt.1)
        if idx == 0 { wavePath.move(to: p) } else { wavePath.addLine(to: p) }
    }

    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: s * 0.06, color: CGColor(red: 0.1, green: 0.85, blue: 1.0, alpha: 0.9))
    ctx.addPath(wavePath)
    ctx.setStrokeColor(CGColor(red: 0.18, green: 0.88, blue: 1.0, alpha: 1.0))
    ctx.setLineWidth(max(2.0, s * 0.048))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.restoreGState()

    // 4-channel hardware telemetry bars (CPU, Memory, Disk, Network)
    let barY = cardRect.minY + cardRect.height * 0.12
    let barW = cardRect.width * 0.145
    let barH = max(2.0, s * 0.034)
    let barColors: [CGColor] = [
        CGColor(red: 0.25, green: 0.62, blue: 1.0, alpha: 0.95),
        CGColor(red: 0.68, green: 0.40, blue: 1.0, alpha: 0.95),
        CGColor(red: 0.18, green: 0.85, blue: 0.58, alpha: 0.95),
        CGColor(red: 1.0,  green: 0.62, blue: 0.20, alpha: 0.95),
    ]
    let startX = cardRect.minX + cardRect.width * 0.14
    let gap = cardRect.width * 0.045
    for i in 0..<4 {
        let bx = startX + CGFloat(i) * (barW + gap)
        let barRect = CGRect(x: bx, y: barY, width: barW, height: barH)
        let bp = CGPath(roundedRect: barRect, cornerWidth: barH / 2, cornerHeight: barH / 2, transform: nil)
        ctx.addPath(bp)
        ctx.setFillColor(barColors[i])
        ctx.fillPath()
    }

    ctx.restoreGState()

    // Crisp rim highlight
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(red: 0.55, green: 0.82, blue: 1.0, alpha: 0.35))
    ctx.setLineWidth(max(1.0, s * 0.014))
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

func appendUInt32BE(_ data: inout Data, _ val: UInt32) {
    var be = val.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

// Apple ICNS modern PNG-backed icon entries
let icnsEntries: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024),
]

var chunks = Data()
for (fourCC, sz) in icnsEntries {
    guard let png = renderIcon(size: sz) else { continue }
    chunks.append(fourCC.data(using: .ascii)!)
    appendUInt32BE(&chunks, UInt32(8 + png.count))
    chunks.append(png)
}

var icns = Data()
icns.append("icns".data(using: .ascii)!)
appendUInt32BE(&icns, UInt32(8 + chunks.count))
icns.append(chunks)

let outURL = URL(fileURLWithPath: outputPath)
try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try icns.write(to: outURL)
