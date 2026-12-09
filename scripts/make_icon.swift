import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let size = 1024
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                          space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { exit(1) }

// Nền tím - hồng
let bg = [CGColor(red: 0.98, green: 0.36, blue: 0.55, alpha: 1),
          CGColor(red: 0.42, green: 0.26, blue: 0.95, alpha: 1)] as CFArray
let grad = CGGradient(colorsSpace: cs, colors: bg, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0), options: [])

func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

// Khung ảnh trắng (gốc toạ độ ở dưới-trái)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
ctx.addPath(rounded(CGRect(x: 212, y: 262, width: 600, height: 500), 70)); ctx.fillPath()

// Bầu trời
ctx.setFillColor(CGColor(red: 0.80, green: 0.90, blue: 1.0, alpha: 1))
ctx.addPath(rounded(CGRect(x: 252, y: 302, width: 520, height: 420), 44)); ctx.fillPath()

// Mặt trời
ctx.setFillColor(CGColor(red: 1.0, green: 0.78, blue: 0.20, alpha: 1))
ctx.fillEllipse(in: CGRect(x: 600, y: 560, width: 110, height: 110))

// Núi
ctx.saveGState()
ctx.addPath(rounded(CGRect(x: 252, y: 302, width: 520, height: 420), 44)); ctx.clip()
ctx.setFillColor(CGColor(red: 0.20, green: 0.70, blue: 0.45, alpha: 1))
ctx.move(to: CGPoint(x: 220, y: 300)); ctx.addLine(to: CGPoint(x: 420, y: 560))
ctx.addLine(to: CGPoint(x: 620, y: 300)); ctx.closePath(); ctx.fillPath()
ctx.setFillColor(CGColor(red: 0.12, green: 0.55, blue: 0.36, alpha: 1))
ctx.move(to: CGPoint(x: 470, y: 300)); ctx.addLine(to: CGPoint(x: 640, y: 480))
ctx.addLine(to: CGPoint(x: 820, y: 300)); ctx.closePath(); ctx.fillPath()
ctx.restoreGState()

// Mũi tên nén (hai tam giác chĩa vào nhau)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
ctx.move(to: CGPoint(x: 512, y: 230)); ctx.addLine(to: CGPoint(x: 432, y: 130)); ctx.addLine(to: CGPoint(x: 592, y: 130)); ctx.closePath(); ctx.fillPath()
ctx.move(to: CGPoint(x: 512, y: 794)); ctx.addLine(to: CGPoint(x: 432, y: 894)); ctx.addLine(to: CGPoint(x: 592, y: 894)); ctx.closePath(); ctx.fillPath()

guard let img = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL,
                                                 UTType.png.identifier as CFString, 1, nil) else { exit(1) }
CGImageDestinationAddImage(dest, img, nil)
CGImageDestinationFinalize(dest)
print("Icon saved to \(out)")
