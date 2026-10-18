// Draws the Pinecone Gallery app icon: a pinecone whose scales are photo tiles.
// Usage: make-icon <output.iconset>   (then: iconutil -c icns <output.iconset>)
import AppKit
import CoreGraphics

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func drawIcon(size: Int) -> CGImage {
    let s = CGFloat(size)
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s / 1024, y: s / 1024)

    // Body: macOS icon grid, 824pt rounded square centred on a 1024 canvas.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.35))
    ctx.addPath(bodyPath)
    ctx.setFillColor(rgb(0x1B4733))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    let background = CGGradient(colorsSpace: nil, colors: [rgb(0x3F8A62), rgb(0x1E5139), rgb(0x123323)] as CFArray,
                                locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(background, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // Soft light from the top.
    let glow = CGGradient(colorsSpace: nil, colors: [rgb(0xFFFFFF, 0.18), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 860), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 860), endRadius: 520, options: [])

    // Pinecone: rows of tiles, widest near the top, tapering to a point.
    let rows: [(count: Int, y: CGFloat)] = [
        (3, 690), (4, 616), (5, 542), (4, 468), (5, 394), (4, 320), (3, 252), (2, 192), (1, 140),
    ]
    let tile: CGFloat = 76
    let gap: CGFloat = 8
    let palette: [UInt32] = [0xF2B66B, 0xE79A4B, 0xD9823A, 0xF0C27E, 0xC96F30, 0xE8A65C, 0xB95F27, 0xF6CB8C]
    var n = 0
    for (r, row) in rows.enumerated() {
        let shrink = 1 - CGFloat(r) * 0.035
        let t = tile * shrink
        let width = CGFloat(row.count) * t + CGFloat(row.count - 1) * gap
        var x = 512 - width / 2
        for _ in 0..<row.count {
            let rect = CGRect(x: x, y: row.y, width: t, height: t * 0.92)
            let path = CGPath(roundedRect: rect, cornerWidth: t * 0.2, cornerHeight: t * 0.2, transform: nil)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 8, color: rgb(0x000000, 0.35))
            ctx.addPath(path)
            ctx.setFillColor(rgb(palette[n % palette.count]))
            ctx.fillPath()
            ctx.restoreGState()
            // Each tile gets a highlight, like light on a glossy print.
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            let shine = CGGradient(colorsSpace: nil, colors: [rgb(0xFFFFFF, 0.38), rgb(0xFFFFFF, 0), rgb(0x000000, 0.18)] as CFArray,
                                   locations: [0, 0.5, 1])!
            ctx.drawLinearGradient(shine, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
            ctx.restoreGState()
            x += t + gap
            n += 3
        }
    }
    // Stem.
    let stem = CGPath(roundedRect: CGRect(x: 497, y: 760, width: 30, height: 64), cornerWidth: 13, cornerHeight: 13, transform: nil)
    ctx.addPath(stem)
    ctx.setFillColor(rgb(0x8A4B22))
    ctx.fillPath()
    ctx.restoreGState()
    return ctx.makeImage()!
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let pixels = points * scale
    let rep = NSBitmapImageRep(cgImage: drawIcon(size: pixels))
    let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
    try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
}
print("Wrote \(out.path)")
