#!/usr/bin/env swift
// Renders the WS Commander app icon into the AppIcon asset catalog.
// swift Scripts/generate-app-icon.swift [output directory [finish]]
// The sign artwork and palette accents come from https://design.ws.agency/.

import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Palette {
    let rim: [UInt32]
    let face: [UInt32]
    let reflection: UInt32
    let lightSurface: Bool
}

enum Finish: String, CaseIterable {
    case metal
    case glassWhite = "glass-white"
    case glassDark = "glass-dark"
    case glassRed = "glass-red"
    case glassBlue = "glass-blue"

    var palette: Palette {
        switch self {
        case .metal:
            Palette(rim: [0xFFFFFF, 0x9AA5B1, 0x697581, 0xD2DBE3, 0x727F8D],
                    face: [0xF1F5F8, 0xD0D8E0, 0xF9FBFC, 0xCDD4DB, 0x96A3AF],
                    reflection: 0xFFFFFF, lightSurface: true)
        case .glassWhite:
            Palette(rim: [0xFFFFFF, 0xE2EDF5, 0xA3B8CA, 0xF4FAFF, 0xA4B0BE],
                    face: [0xFFFFFF, 0xFAF8F3, 0xEDF4FB, 0xC1D2E0],
                    reflection: 0xC1DFFF, lightSurface: true)
        case .glassDark:
            Palette(rim: [0xA4B4C6, 0x5D6C7B, 0x1E2830, 0x6C7D8F, 0x111A21],
                    face: [0x3F4E5B, 0x273238, 0x182126, 0x111B24],
                    reflection: 0x829FBD, lightSurface: false)
        case .glassRed:
            Palette(rim: [0xFFC3B0, 0xFF6038, 0x782417, 0xDB523B, 0x48130D],
                    face: [0xCB4A2B, 0xB73718, 0x8D281C, 0x4E1511],
                    reflection: 0xFF6038, lightSurface: false)
        case .glassBlue:
            Palette(rim: [0xB7CDFF, 0x3864FF, 0x1E3796, 0x597FFF, 0x102153],
                    face: [0x3864FF, 0x2454D8, 0x183AA4, 0x11204E],
                    reflection: 0x3864FF, lightSurface: false)
        }
    }
}

let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let arguments = Array(CommandLine.arguments.dropFirst())
let embedVariants = arguments == ["--embed-variants"]
let selectedFinish: Finish
let outputDirectory: URL?
if embedVariants {
    selectedFinish = .metal
    outputDirectory = nil
} else {
    guard arguments.count <= 2, let parsed = Finish(rawValue: arguments.dropFirst().first ?? Finish.metal.rawValue) else {
        let finishes = Finish.allCases.map(\.rawValue).joined(separator: " | ")
        fputs("swift Scripts/generate-app-icon.swift [--embed-variants | [output directory [\(finishes)]]]\n", stderr)
        exit(64)
    }
    selectedFinish = parsed
    outputDirectory = arguments.first.map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? repoRoot.appendingPathComponent("Sources/WscommanderApp/Assets.xcassets/AppIcon.appiconset")
}

func signImage(for finish: Finish) throws -> CGImage {
    let signFilename = finish.palette.lightSurface ? "ws-agency-sign.png" : "ws-agency-sign-white.png"
    let signURL = repoRoot.appendingPathComponent("Scripts").appendingPathComponent(signFilename)
    guard let source = CGImageSourceCreateWithURL(signURL as CFURL, nil),
          let sign = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: signURL])
    }
    return sign
}

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func roundedRect(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func fillGradient(_ context: CGContext, colors: [CGColor], from start: CGPoint, to end: CGPoint) {
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: colors as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: start, end: end,
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func drawBrushedGrain(_ context: CGContext, on face: CGRect) {
    // Deterministic horizontal grain keeps repeated exports identical.
    var grain: UInt32 = 42
    context.setLineWidth(0.9)
    for y in stride(from: face.minY, to: face.maxY, by: 1.65) {
        grain = 1_664_525 &* grain &+ 1_013_904_223
        let luma: UInt32 = grain & 0x10000 == 0 ? 0xFFFFFF : 0x273238
        let opacity = CGFloat((grain >> 24) & 0x1F) / 230
        context.setStrokeColor(color(luma, alpha: opacity))
        context.move(to: CGPoint(x: face.minX, y: y))
        context.addLine(to: CGPoint(x: face.maxX, y: y))
        context.strokePath()
    }
}

func drawGlassReflections(_ context: CGContext, on face: CGRect, tint: UInt32) {
    let reflection = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                colors: [color(tint, alpha: 0.40), color(tint, alpha: 0)] as CFArray,
                                locations: nil)!
    let glowCenter = CGPoint(x: face.maxX - 64, y: face.minY + 28)
    context.drawRadialGradient(reflection, startCenter: glowCenter, startRadius: 0,
                               endCenter: glowCenter, endRadius: face.width * 0.76, options: [])

    // The curved highlight follows the top of the glass and fades before the label.
    let highlight = CGMutablePath()
    highlight.move(to: CGPoint(x: face.minX, y: face.midY + 76))
    highlight.addCurve(to: CGPoint(x: face.maxX, y: face.midY + 180),
                       control1: CGPoint(x: face.midX - 64, y: face.midY + 204),
                       control2: CGPoint(x: face.midX + 192, y: face.midY + 58))
    highlight.addLine(to: CGPoint(x: face.maxX, y: face.maxY))
    highlight.addLine(to: CGPoint(x: face.minX, y: face.maxY))
    highlight.closeSubpath()
    context.saveGState()
    context.addPath(highlight)
    context.clip()
    fillGradient(context, colors: [color(0xFFFFFF, alpha: 0.32), color(0xFFFFFF, alpha: 0)],
                 from: CGPoint(x: face.minX, y: face.maxY),
                 to: CGPoint(x: face.maxX, y: face.midY + 115))
    context.restoreGState()
}

/// Draws the icon on a 1024-unit canvas scaled to the asset's pixel size.
func render(pixels: Int, finish: Finish, sign: CGImage) -> CGImage {
    let palette = finish.palette
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    let scale = CGFloat(pixels) / 1024
    context.scaleBy(x: scale, y: scale)

    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = roundedRect(body, 185)
    let rimWidth: CGFloat = finish == .metal ? 14 : 18
    let face = body.insetBy(dx: rimWidth, dy: rimWidth)
    let facePath = roundedRect(face, 185 - rimWidth)

    // Clip out the tile so the shadow does not fill the translucent glass face.
    context.saveGState()
    context.addRect(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    context.addPath(bodyPath)
    context.clip(using: .evenOdd)
    context.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 30 * scale,
                      color: color(0x182126, alpha: 0.34))
    context.addPath(bodyPath)
    context.setFillColor(color(0x182126))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(bodyPath)
    context.addPath(facePath)
    context.clip(using: .evenOdd)
    fillGradient(context, colors: palette.rim.map { color($0) },
                 from: CGPoint(x: body.minX, y: body.maxY), to: CGPoint(x: body.maxX, y: body.minY))
    context.restoreGState()

    context.saveGState()
    context.addPath(facePath)
    context.clip()
    fillGradient(context, colors: palette.face.map { color($0, alpha: finish == .metal ? 1 : 0.94) },
                 from: CGPoint(x: face.minX, y: face.maxY), to: CGPoint(x: face.maxX, y: face.minY))
    if finish == .metal {
        if pixels >= 128 { drawBrushedGrain(context, on: face) }
    } else {
        drawGlassReflections(context, on: face, tint: palette.reflection)
    }
    context.restoreGState()

    context.addPath(facePath)
    context.setStrokeColor(color(0xFFFFFF, alpha: 0.48))
    context.setLineWidth(4)
    context.strokePath()
    context.addPath(bodyPath)
    context.setStrokeColor(color(0x182126, alpha: 0.28))
    context.setLineWidth(2)
    context.strokePath()

    let signWidth: CGFloat = 624
    let signHeight = signWidth * CGFloat(sign.height) / CGFloat(sign.width)
    let signRect = CGRect(x: body.midX - signWidth / 2, y: 528, width: signWidth, height: signHeight)
    context.draw(sign, in: signRect)

    let labelSize: CGFloat = pixels == 16 ? 280 : 220
    let label = CTLineCreateWithAttributedString(NSAttributedString(string: "CMD", attributes: [
        .font: NSFont.monospacedSystemFont(ofSize: labelSize, weight: .bold),
        .foregroundColor: NSColor(cgColor: color(palette.lightSurface ? 0x273238 : 0xFFFFFF))!
    ]))
    let labelBounds = CTLineGetBoundsWithOptions(label, .useGlyphPathBounds)
    let labelPosition = CGPoint(x: body.midX - labelBounds.midX, y: 343 - labelBounds.midY)
    context.textPosition = labelPosition
    if finish == .metal && pixels >= 128 {
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        CTLineDraw(label, context)
        context.setBlendMode(.sourceAtop)
        fillGradient(context, colors: [color(0x536575), color(0x293744), color(0x1D292F)],
                     from: CGPoint(x: body.midX, y: labelPosition.y + labelBounds.maxY),
                     to: CGPoint(x: body.midX, y: labelPosition.y + labelBounds.minY))
        context.setBlendMode(.normal)
        context.endTransparencyLayer()
    } else {
        CTLineDraw(label, context)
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

func writeCatalogJSON(_ object: [String: Any], to url: URL) throws {
    let json = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    try json.write(to: url)
}

func imageSetName(for finish: Finish) -> String {
    switch finish {
    case .metal: "AppIconMetal.imageset"
    case .glassWhite: "AppIconGlassWhite.imageset"
    case .glassDark: "AppIconGlassDark.imageset"
    case .glassRed: "AppIconGlassRed.imageset"
    case .glassBlue: "AppIconGlassBlue.imageset"
    }
}

if embedVariants {
    let catalogDir = repoRoot.appendingPathComponent("Sources/WscommanderApp/Assets.xcassets", isDirectory: true)
    try FileManager.default.createDirectory(at: catalogDir, withIntermediateDirectories: true)
    for finish in Finish.allCases {
        let sign = try signImage(for: finish)
        let setDir = catalogDir.appendingPathComponent(imageSetName(for: finish), isDirectory: true)
        try FileManager.default.createDirectory(at: setDir, withIntermediateDirectories: true)
        try writePNG(render(pixels: 512, finish: finish, sign: sign), to: setDir.appendingPathComponent("icon_512.png"))
        try writePNG(render(pixels: 1024, finish: finish, sign: sign), to: setDir.appendingPathComponent("icon_1024.png"))
        let images: [[String: String]] = [
            ["filename": "icon_512.png", "idiom": "mac", "scale": "1x"],
            ["filename": "icon_1024.png", "idiom": "mac", "scale": "2x"]
        ]
        try writeCatalogJSON(["images": images, "info": ["author": "xcode", "version": 1]],
                             to: setDir.appendingPathComponent("Contents.json"))
        print("Wrote \(imageSetName(for: finish)) to \(setDir.path)")
    }
} else if let outputDirectory {
    let sign = try signImage(for: selectedFinish)
    try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
    var images: [[String: String]] = []
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let pixels = points * scale
            let filename = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            try writePNG(render(pixels: pixels, finish: selectedFinish, sign: sign),
                         to: outputDirectory.appendingPathComponent(filename))
            images.append(["filename": filename, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
        }
    }
    try writeCatalogJSON(["images": images, "info": ["author": "xcode", "version": 1]],
                         to: outputDirectory.appendingPathComponent("Contents.json"))
    let catalogContents = outputDirectory.deletingLastPathComponent().appendingPathComponent("Contents.json")
    if !FileManager.default.fileExists(atPath: catalogContents.path) {
        try #"{"info":{"author":"xcode","version":1}}"#.write(to: catalogContents, atomically: true, encoding: .utf8)
    }
    print("Wrote \(images.count) \(selectedFinish.rawValue) icon images to \(outputDirectory.path)")
}
