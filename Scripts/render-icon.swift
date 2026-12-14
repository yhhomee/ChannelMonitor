// macOS iconset. Draw each size from paths, simplifying the rings at 16 and 32 pixels.
import CoreGraphics
import Foundation
import ImageIO

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    let channels = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
    return CGColor(colorSpace: rgb, components: channels + [alpha])!
}

func render(_ size: Int, name: String) throws {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(size) / 1024
    ctx.scaleBy(x: scale, y: scale)
    let small = size <= 32
    let center = CGPoint(x: 512, y: 512)
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                      cornerWidth: 187, cornerHeight: 187, transform: nil)
    func gradient(_ colors: [CGColor]) -> CGGradient {
        CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: nil)!
    }
    func glow(_ point: CGPoint, _ radius: CGFloat, _ tint: UInt32, _ alpha: CGFloat) {
        ctx.drawRadialGradient(gradient([color(tint, alpha), color(tint, 0)]),
            startCenter: point, startRadius: 0, endCenter: point, endRadius: radius, options: [])
    }
    func disc(_ point: CGPoint, _ radius: CGFloat, _ fill: CGColor) {
        ctx.setFillColor(fill)
        ctx.fillEllipse(in: CGRect(x: point.x-radius, y: point.y-radius, width: 2*radius, height: 2*radius))
    }
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 28 * scale, color: color(0x001032, 0.32))
    ctx.addPath(tile)
    ctx.setFillColor(color(0x193b92))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(tile)
    ctx.clip()
    ctx.drawLinearGradient(gradient([color(0x289ffa),color(0x1648b6),color(0x0b194a)]),
        start: CGPoint(x: 230, y: 930), end: CGPoint(x: 700, y: 80), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    glow(CGPoint(x: 840, y: 880), 670, 0x00ede5, 0.53)
    glow(CGPoint(x: 110, y: 120), 500, 0x503efb, 0.74)
    if !small {
        ctx.addPath(tile)
        ctx.setStrokeColor(color(0xe9ffff, 0.42))
        ctx.setLineWidth(11)
        ctx.strokePath()
    }
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: .pi / 4)
    ctx.setLineCap(.round)
    func ring(_ radius: CGFloat, _ width: CGFloat, _ gap: CGFloat, _ tint: CGColor) {
        ctx.addArc(center: .zero, radius: radius, startAngle: gap, endAngle: 2 * .pi - gap, clockwise: false)
        ctx.setLineWidth(width)
        ctx.setStrokeColor(tint)
        ctx.strokePath()
    }
    if !small {
        ring(280, 9, 0, color(0xbcefff, 0.23))
        ring(163, 8, 0, color(0xbcefff, 0.24))
    }
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6 * scale), blur: 12 * scale, color: color(0x061541, 0.35))
    ring(280, small ? 88 : 72, 0.46, color(0xf8fdff))
    if !small { ring(164, 51, 0.66, color(0x8cdfff)) }
    ctx.restoreGState()
    glow(.zero, 195, 0x00ffe3, 0.36)
    ctx.move(to: .zero)
    ctx.addLine(to: CGPoint(x: 283, y: 0))
    ctx.setLineWidth(small ? 66 : 46)
    ctx.setStrokeColor(color(0x48ffdd))
    ctx.strokePath()
    disc(.zero, small ? 95 : 72, color(0x55ffde))
    disc(CGPoint(x: 283, y: 0), small ? 60 : 54, color(0x70ffe7))
    let file = folder.appendingPathComponent(name + ".png")
    let output = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(output, ctx.makeImage()!, nil)
    guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
}

for base in [16, 32, 128, 256, 512] {
    try render(base, name: "icon_\(base)x\(base)")
    try render(base * 2, name: "icon_\(base)x\(base)@2x")
}
