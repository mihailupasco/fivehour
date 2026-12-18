// Renders the 1024px app icon (terracotta rounded square, cream starburst, ~68% usage ring).
// Regenerate the asset catalog:
//   swiftc -O scripts/make-icon.swift -o /tmp/make-icon && /tmp/make-icon /tmp/icon-1024.png
//   for s in 16 32 128 256 512; do
//     sips -z $s $s /tmp/icon-1024.png --out Fivehour/Assets.xcassets/AppIcon.appiconset/icon_${s}x${s}.png
//     sips -z $((s*2)) $((s*2)) /tmp/icon-1024.png --out Fivehour/Assets.xcassets/AppIcon.appiconset/icon_${s}x${s}@2x.png
//   done

import AppKit
import CoreGraphics

let size: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

// macOS icon body: 824pt squircle-ish rounded rect centered in 1024 canvas.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.addPath(shape); ctx.clip()
let grad = CGGradient(colorsSpace: cs, colors: [rgb(0xDB8262), rgb(0xC4664A)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
ctx.restoreGState()

let c = CGPoint(x: 512, y: 512)
let cream = rgb(0xFBF6EE)

// Usage ring: faint full track + ~68% arc from 12 o'clock clockwise.
let ringR: CGFloat = 300, ringW: CGFloat = 30
ctx.setLineCap(.round)
ctx.setLineWidth(ringW)
ctx.setStrokeColor(rgb(0xFBF6EE, 0.22))
ctx.addArc(center: c, radius: ringR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
ctx.strokePath()
ctx.setStrokeColor(cream)
let start = CGFloat.pi / 2
ctx.addArc(center: c, radius: ringR, startAngle: start, endAngle: start - 0.68 * 2 * .pi, clockwise: true)
ctx.strokePath()

// Starburst: tapered rays of uneven length, slightly irregular angles.
let rays: [(angle: CGFloat, length: CGFloat, width: CGFloat)] = [
    (90, 205, 44), (122, 170, 40), (151, 195, 42), (183, 160, 38), (212, 200, 43),
    (244, 175, 40), (273, 210, 44), (305, 165, 39), (334, 198, 42), (2, 172, 40), (33, 188, 41), (62, 158, 38),
]
ctx.setFillColor(cream)
for ray in rays {
    let a = ray.angle * .pi / 180
    let dir = CGPoint(x: cos(a), y: sin(a)), n = CGPoint(x: -sin(a), y: cos(a))
    let inner: CGFloat = 26, w0 = ray.width * 0.66, w1 = ray.width * 0.3
    let tip = CGPoint(x: c.x + dir.x * ray.length, y: c.y + dir.y * ray.length)
    let base = CGPoint(x: c.x + dir.x * inner, y: c.y + dir.y * inner)
    let p = CGMutablePath()
    p.move(to: CGPoint(x: base.x + n.x * w0, y: base.y + n.y * w0))
    p.addLine(to: CGPoint(x: tip.x + n.x * w1, y: tip.y + n.y * w1))
    p.addArc(center: tip, radius: w1, startAngle: a + .pi / 2, endAngle: a - .pi / 2, clockwise: true)
    p.addLine(to: CGPoint(x: base.x - n.x * w0, y: base.y - n.y * w0))
    p.closeSubpath()
    ctx.addPath(p); ctx.fillPath()
}
ctx.addEllipse(in: CGRect(x: c.x - 46, y: c.y - 46, width: 92, height: 92)); ctx.fillPath()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
