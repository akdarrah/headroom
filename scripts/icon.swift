// Draws the app icon. Usage: swift scripts/icon.swift out.iconset
import AppKit

let out = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    func rgb(_ h: Int) -> CGColor { CGColor(red: CGFloat(h >> 16) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
    func fill(_ path: CGPath, _ top: Int, _ bottom: Int, _ box: CGRect) {
        c.saveGState(); c.addPath(path); c.clip()
        c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: [rgb(top), rgb(bottom)] as CFArray, locations: nil)!,
                             start: CGPoint(x: box.midX, y: box.maxY), end: CGPoint(x: box.midX, y: box.minY), options: [])
        c.restoreGState()
    }
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.3))
    c.addPath(shape); c.setFillColor(rgb(0x0A6CFF)); c.fillPath(); c.restoreGState()
    fill(shape, 0x4FB4FF, 0x0A5BEF, tile)
    // Stacked blocks with the top one lifting away: used space, then room.
    for (i, alpha) in [1.0, 0.82, 0.64].enumerated() {
        let y = 236 + CGFloat(2 - i) * 128 + (i == 0 ? 74 : 0)
        let bar = CGRect(x: 262, y: y, width: 500, height: 100)
        c.saveGState()
        if i == 0 { c.setShadow(offset: CGSize(width: 0, height: -22), blur: 34, color: CGColor(red: 0, green: 0.12, blue: 0.4, alpha: 0.45)) }
        c.addPath(CGPath(roundedRect: bar, cornerWidth: 34, cornerHeight: 34, transform: nil))
        c.setFillColor(CGColor(gray: 1, alpha: alpha)); c.fillPath(); c.restoreGState()
    }
    return rep.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] {
    try draw(s).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s).png"))
    try draw(s * 2).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s)@2x.png"))
}
