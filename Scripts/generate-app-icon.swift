#!/usr/bin/env swift
// Renders the WS Commander app icon into the AppIcon asset catalog.
// Usage: swift Scripts/generate-app-icon.swift [output .appiconset directory]
// Uses the original color sign from https://design.ws.agency/assets/logos/original/sign-color-1024.png.

import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let outputDirectory = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : repoRoot.appendingPathComponent("Sources/WscommanderApp/Assets.xcassets/AppIcon.appiconset")

let signURL = repoRoot.appendingPathComponent("Scripts/ws-agency-sign.png")
guard let source = CGImageSourceCreateWithURL(signURL as CFURL, nil),
      let sign = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: signURL])
}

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

/// Draws the icon on a 1024-unit canvas scaled to the asset's pixel size.
func render(pixels: Int) -> CGImage {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = roundedRect(body, 185)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x182126, alpha: 0.24))
    context.addPath(bodyPath)
    context.setFillColor(color(0xFAF8F3))
    context.fillPath()
    context.restoreGState()
    fillGradient(context, path: bodyPath, top: color(0xFFFFFF), bottom: color(0xFAF8F3), rect: body)
    context.addPath(bodyPath)
    context.setStrokeColor(color(0x273238, alpha: 0.16))
    context.setLineWidth(3)
    context.strokePath()

    let signWidth: CGFloat = 624
    let signHeight = signWidth * CGFloat(sign.height) / CGFloat(sign.width)
    let signRect = CGRect(x: body.midX - signWidth / 2, y: 528, width: signWidth, height: signHeight)
    context.draw(sign, in: signRect)

    let labelSize: CGFloat = pixels == 16 ? 280 : 220
    let label = CTLineCreateWithAttributedString(NSAttributedString(string: "CMD", attributes: [
        .font: NSFont.monospacedSystemFont(ofSize: labelSize, weight: .bold),
        .foregroundColor: NSColor(cgColor: color(0x273238))!
    ]))
    let labelBounds = CTLineGetBoundsWithOptions(label, .useGlyphPathBounds)
    context.textPosition = CGPoint(x: body.midX - labelBounds.midX, y: 343 - labelBounds.midY)
    CTLineDraw(label, context)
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
