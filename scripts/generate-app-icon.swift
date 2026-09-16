import AppKit
import Foundation
import ImageIO

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let requestedOutput = CommandLine.arguments.dropFirst().first ?? "Resources/AppIcon.iconset"
let outputDirectory = URL(fileURLWithPath: requestedOutput, relativeTo: root).standardizedFileURL

try FileManager.default.createDirectory(
    at: outputDirectory,
    withIntermediateDirectories: true,
    attributes: nil
)

let iconSizes: [(name: String, pixels: Int)] = [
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

for iconSize in iconSizes {
    let image = renderIcon(pixelSize: iconSize.pixels)
    let destinationURL = outputDirectory.appendingPathComponent(iconSize.name)
    try writePNG(image, to: destinationURL)
}

// A deliberately small visual language: a closed abstract panel, with a live
// pulse crossing its seam. It communicates "closed, but still running"
// without depicting a laptop, a moon, or an Apple system symbol.
func renderIcon(pixelSize: Int) -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    let bytesPerRow = pixelSize * 4
    let data = UnsafeMutablePointer<UInt8>.allocate(capacity: pixelSize * bytesPerRow)
    defer { data.deallocate() }

    guard let context = CGContext(
        data: data,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        fatalError("无法创建图标绘制上下文。")
    }

    let scale = CGFloat(pixelSize) / 1024
    context.scaleBy(x: scale, y: scale)

    // Deep slate gives the icon a stable silhouette in both light and dark
    // appearances. The system applies the final macOS mask.
    context.setFillColor(rgb(0x252B3D))
    context.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))

    // The closed panel is intentionally abstract: one quiet, centered mass
    // remains legible at small sizes without looking like Apple hardware.
    let panel = CGPath(
        roundedRect: CGRect(x: 154, y: 302, width: 716, height: 364),
        cornerWidth: 92,
        cornerHeight: 92,
        transform: nil
    )
    context.setFillColor(rgb(0xF3F5F7))
    context.addPath(panel)
    context.fillPath()

    // A restrained seam suggests the lid is closed. It is subordinate to the
    // pulse and disappears cleanly when the icon is rendered at 16 points.
    let seam = CGPath(
        roundedRect: CGRect(x: 238, y: 505, width: 548, height: 18),
        cornerWidth: 9,
        cornerHeight: 9,
        transform: nil
    )
    context.setFillColor(rgb(0xC7CED8))
    context.addPath(seam)
    context.fillPath()

    // The pulse is the identity-bearing layer. Its single rise and fall is a
    // custom vector motif, not a copied SF Symbol.
    let pulse = CGMutablePath()
    pulse.move(to: CGPoint(x: 238, y: 468))
    pulse.addLine(to: CGPoint(x: 392, y: 468))
    pulse.addLine(to: CGPoint(x: 452, y: 468))
    pulse.addLine(to: CGPoint(x: 496, y: 378))
    pulse.addLine(to: CGPoint(x: 548, y: 566))
    pulse.addLine(to: CGPoint(x: 600, y: 468))
    pulse.addLine(to: CGPoint(x: 660, y: 468))
    pulse.addLine(to: CGPoint(x: 786, y: 468))

    context.addPath(pulse)
    context.setStrokeColor(rgb(0x2BC2A0))
    context.setLineWidth(32)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.strokePath()

    guard let image = context.makeImage() else {
        fatalError("无法生成图标图像。")
    }
    return image
}

func rgb(_ hex: UInt32) -> CGColor {
    let red = CGFloat((hex >> 16) & 0xFF) / 255
    let green = CGFloat((hex >> 8) & 0xFF) / 255
    let blue = CGFloat(hex & 0xFF) / 255
    return CGColor(red: red, green: green, blue: blue, alpha: 1)
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        "public.png" as CFString,
        1,
        nil
    ) else {
        throw NSError(domain: "LidKeeperIcon", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "无法创建 PNG 输出。"
        ])
    }

    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw NSError(domain: "LidKeeperIcon", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "无法写入 PNG 输出。"
        ])
    }
}
