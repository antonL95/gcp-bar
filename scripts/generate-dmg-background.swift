#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

let canvasWidth: CGFloat = 600
let canvasHeight: CGFloat = 380

func finderY(_ y: CGFloat) -> CGFloat {
    canvasHeight - y
}

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> NSColor {
    NSColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
}

func renderPNG(scale: Int, to url: URL) throws {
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
        throw NSError(domain: "DMGBackground", code: 1)
    }

    rep.size = NSSize(width: canvasWidth, height: canvasHeight)

    guard let graphicsContext = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "DMGBackground", code: 2)
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphicsContext
    graphicsContext.shouldAntialias = true
    graphicsContext.imageInterpolation = .high

    let cg = graphicsContext.cgContext
    let fullRect = NSRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight)

    if let bgGradient = NSGradient(
        starting: color(237, 242, 247),
        ending: color(218, 226, 237)
    ) {
        bgGradient.draw(in: fullRect, angle: -90)
    }

    if let glowGradient = NSGradient(
        starting: color(255, 255, 255, 0.5),
        ending: color(255, 255, 255, 0.0)
    ) {
        glowGradient.draw(in: fullRect, relativeCenterPosition: NSPoint(x: 0, y: 0.05))
    }

    if let accentGradient = NSGradient(
        colorsAndLocations:
            (color(44, 74, 124, 0.85), 0.0),
            (color(56, 169, 244, 0.9), 0.38),
            (color(32, 195, 116, 0.9), 0.68),
            (color(44, 74, 124, 0.85), 1.0)
    ) {
        let accentRect = NSRect(x: 0, y: canvasHeight - 3, width: canvasWidth, height: 3)
        accentGradient.draw(in: accentRect, angle: 0)
    }

    let cardWidth: CGFloat = 148
    let cardHeight: CGFloat = 160
    let cardTopFinderY: CGFloat = 114
    let cardCornerRadius: CGFloat = 24
    let iconCentersX: [CGFloat] = [165, 435]
    let arrowCenterY = finderY(188)

    for centerX in iconCentersX {
        let cardRect = NSRect(
            x: centerX - cardWidth / 2,
            y: finderY(cardTopFinderY + cardHeight),
            width: cardWidth,
            height: cardHeight
        )
        let cardPath = NSBezierPath(
            roundedRect: cardRect,
            xRadius: cardCornerRadius,
            yRadius: cardCornerRadius
        )

        cg.saveGState()
        cg.setShadow(
            offset: CGSize(width: 0, height: -2),
            blur: 10,
            color: color(15, 23, 42, 0.06).cgColor
        )
        color(255, 255, 255, 0.48).setFill()
        cardPath.fill()
        cg.restoreGState()

        color(30, 41, 59, 0.09).setStroke()
        cardPath.lineWidth = 1
        cardPath.stroke()
    }

    let arrowStartX: CGFloat = 268
    let arrowEndX: CGFloat = 332
    let arrowHeadLength: CGFloat = 11
    let arrowHeadHalfHeight: CGFloat = 10

    let arrowPath = NSBezierPath()
    arrowPath.lineCapStyle = .round
    arrowPath.lineJoinStyle = .round
    arrowPath.lineWidth = 2.75
    arrowPath.move(to: NSPoint(x: arrowStartX, y: arrowCenterY))
    arrowPath.line(to: NSPoint(x: arrowEndX, y: arrowCenterY))
    arrowPath.move(to: NSPoint(x: arrowEndX - arrowHeadLength, y: arrowCenterY + arrowHeadHalfHeight))
    arrowPath.line(to: NSPoint(x: arrowEndX, y: arrowCenterY))
    arrowPath.line(to: NSPoint(x: arrowEndX - arrowHeadLength, y: arrowCenterY - arrowHeadHalfHeight))

    cg.saveGState()
    cg.setShadow(
        offset: CGSize(width: 0, height: -1),
        blur: 0,
        color: color(255, 255, 255, 0.7).cgColor
    )
    color(51, 103, 168, 0.92).setStroke()
    arrowPath.stroke()
    cg.restoreGState()

    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center

    let titleAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 20, weight: .semibold),
        .foregroundColor: color(30, 41, 59),
        .paragraphStyle: paragraph,
        .kern: -0.3
    ]
    let title = NSAttributedString(string: "Install GCP Bar", attributes: titleAttributes)
    let titleRect = NSRect(x: 40, y: finderY(66), width: canvasWidth - 80, height: 30)
    title.draw(in: titleRect)

    let captionAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13, weight: .medium),
        .foregroundColor: color(71, 85, 105),
        .paragraphStyle: paragraph
    ]
    let caption = NSAttributedString(string: "Drag GCP Bar to Applications", attributes: captionAttributes)
    let captionRect = NSRect(x: 40, y: finderY(344), width: canvasWidth - 80, height: 22)
    caption.draw(in: captionRect)

    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "DMGBackground", code: 3)
    }
    try pngData.write(to: url)
}

let outputPath: String
if CommandLine.arguments.count > 1 {
    outputPath = CommandLine.arguments[1]
} else {
    outputPath = "Resources/dmg-background.tiff"
}

let outputURL = URL(fileURLWithPath: outputPath)
let tempDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("gcp-bar-dmg-bg-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
defer {
    try? FileManager.default.removeItem(at: tempDir)
}

let png1x = tempDir.appendingPathComponent("background.png")
let png2x = tempDir.appendingPathComponent("background@2x.png")

try renderPNG(scale: 1, to: png1x)
try renderPNG(scale: 2, to: png2x)

try FileManager.default.createDirectory(
    at: outputURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
)

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
process.arguments = ["-cathidpicheck", png1x.path, png2x.path, "-out", outputURL.path]
try process.run()
process.waitUntilExit()

guard process.terminationStatus == 0 else {
    exit(process.terminationStatus)
}

print("Generated \(outputURL.path)")
