import CoreGraphics
import ImageIO
import Foundation

let space = CGColorSpaceCreateDeviceRGB()
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let ratio = CGFloat(pixels) / 1024
        ctx.scaleBy(x: ratio, y: ratio)
        let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                          cornerWidth: 185, cornerHeight: 185, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10 * ratio), blur: 22 * ratio)
        ctx.addPath(tile)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(tile)
        ctx.clip()
        let colors = [CGColor(red: 0.03, green: 0.66, blue: 0.58, alpha: 1),
                      CGColor(red: 0.015, green: 0.21, blue: 0.26, alpha: 1)]
        let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 120,y: 920), end: CGPoint(x: 850,y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        let top = CGPoint(x: 512, y: 716), left = CGPoint(x: 302, y: 334), right = CGPoint(x: 722, y: 334)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.94))
        ctx.setLineWidth(68)
        ctx.setLineCap(.round)
        ctx.addLines(between: [left, top, right])
        ctx.move(to: left)
        ctx.addLine(to: CGPoint(x: 614, y: 334))
        ctx.strokePath()
        for point in [left, top, right] {
            ctx.setFillColor(point == top ? CGColor(red: 0.78, green: 1, blue: 0.51, alpha: 1) : CGColor(gray: 1, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: point.x - 99, y: point.y - 99, width: 198, height: 198))
            ctx.setFillColor(CGColor(red: 0.02, green: 0.36, blue: 0.35, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: point.x - 39, y: point.y - 39, width: 78, height: 78))
        }
        let path = folder.appendingPathComponent("icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png")
        let writer = CGImageDestinationCreateWithURL(path as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, ctx.makeImage()!, nil)
        if !CGImageDestinationFinalize(writer) { exit(1) }
    }
}
