#!/usr/bin/env swift
// Renders the WS Commander app icon into the AppIcon asset catalog.
// Usage: swift Scripts/generate-app-icon.swift [output .appiconset directory]
// The artwork is drawn from scratch with CoreGraphics: a blue rounded square holding
// two side-by-side file panels, the left one active with an amber selection row.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let outputDirectory = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : repoRoot.appendingPathComponent("Sources/WscommanderApp/Assets.xcassets/AppIcon.appiconset")

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func roundedRect(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func fillGradient(_ context: CGContext, path: CGPath, top: CGColor, bottom: CGColor, rect: CGRect) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])
    context.restoreGState()
}

/// Draws the icon on a 1024-unit canvas scaled to `pixels`. Fine detail is dropped at small sizes.
func render(pixels: Int) -> CGImage {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let detailed = pixels >= 64

    // macOS icon grid: 824-unit body centred on the 1024 canvas, with a soft drop shadow.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = roundedRect(body, 185)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, alpha: 0.35))
    context.addPath(bodyPath)
    context.setFillColor(color(0x1D4ED8))
    context.fillPath()
    context.restoreGState()
    fillGradient(context, path: bodyPath, top: color(0x3B82F6), bottom: color(0x1E3A8A), rect: body)
    context.addPath(bodyPath)
    context.setStrokeColor(color(0xFFFFFF, alpha: 0.18))
    context.setLineWidth(4)
    context.strokePath()

    // Two panels side by side.
    let gap: CGFloat = detailed ? 36 : 48
    let panelTop: CGFloat = detailed ? 820 : 830
    let panelBottom: CGFloat = detailed ? 280 : 260
    let panelWidth = (body.width - 2 * 92 - gap) / 2
    let panels = [
        CGRect(x: body.minX + 92, y: panelBottom, width: panelWidth, height: panelTop - panelBottom),
        CGRect(x: body.minX + 92 + panelWidth + gap, y: panelBottom, width: panelWidth, height: panelTop - panelBottom),
    ]
    for (index, panel) in panels.enumerated() {
        let active = index == 0
        let path = roundedRect(panel, 44)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -6), blur: 16, color: color(0x0B1A40, alpha: 0.45))
        context.addPath(path)
        context.setFillColor(color(active ? 0xF8FAFC : 0xDCE6F5))
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(path)
        context.clip()
        // Header strip.
        context.setFillColor(color(active ? 0xC7D7EE : 0xB8C8E0))
        context.fill(CGRect(x: panel.minX, y: panel.maxY - 70, width: panel.width, height: 70))
        // File rows on a fixed grid; row 1 is the cursor row (amber on the active panel).
        let rowPitch: CGFloat = 66
        let firstRowY = panel.maxY - 70 - 40 - 30
        let selectedRowY = firstRowY - rowPitch
        let bandHeight: CGFloat = detailed ? 56 : 84
        context.setFillColor(active ? color(0xF59E0B) : color(0x94A3B8, alpha: 0.55))
        context.fill(CGRect(x: panel.minX, y: selectedRowY + 15 - bandHeight / 2, width: panel.width, height: bandHeight))
        if detailed {
            let lengths: [CGFloat] = [0.62, 0.70, 0.40, 0.76, 0.48, 0.58]
            var row = 0
            var rowY = firstRowY
            while rowY > panel.minY + 24 {
                let selected = row == 1
                context.setFillColor(selected ? color(0xFFFFFF, alpha: active ? 0.95 : 0.75) : color(active ? 0x64748B : 0x7C8BA3, alpha: 0.7))
                context.fill(CGRect(x: panel.minX + 28, y: rowY, width: 30, height: 30))
                context.fill(CGRect(x: panel.minX + 74, y: rowY + 6, width: (panel.width - 102) * lengths[row % lengths.count], height: 18))
                row += 1
                rowY -= rowPitch
            }
        }
        context.restoreGState()
    }

    // Function-key bar under the panels.
    let keyCount = detailed ? 6 : 3
    let barInset: CGFloat = 92
    let keyGap: CGFloat = detailed ? 18 : 30
    let keyWidth = (body.width - 2 * barInset - CGFloat(keyCount - 1) * keyGap) / CGFloat(keyCount)
    for index in 0..<keyCount {
        let key = CGRect(x: body.minX + barInset + CGFloat(index) * (keyWidth + keyGap), y: detailed ? 190 : 170,
                         width: keyWidth, height: detailed ? 44 : 50)
        context.addPath(roundedRect(key, detailed ? 12 : 18))
        context.setFillColor(color(0xFFFFFF, alpha: index == 0 ? 0.85 : 0.35))
        context.fillPath()
    }
    return context.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let filename = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try writePNG(render(pixels: pixels), to: outputDirectory.appendingPathComponent(filename))
        images.append(["filename": filename, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try json.write(to: outputDirectory.appendingPathComponent("Contents.json"))
let catalogContents = outputDirectory.deletingLastPathComponent().appendingPathComponent("Contents.json")
if !FileManager.default.fileExists(atPath: catalogContents.path) {
    try #"{"info":{"author":"xcode","version":1}}"#.write(to: catalogContents, atomically: true, encoding: .utf8)
}
print("Wrote \(images.count) icon images to \(outputDirectory.path)")
