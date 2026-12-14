// Draws Resources/AppIcon.icns: run `swift scripts/make-icon.swift` from the project folder.
import AppKit

func draw(size: Int) -> Data {
    let s = CGFloat(size) / 1024
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let cg = NSGraphicsContext.current!.cgContext
    cg.scaleBy(x: s, y: s)
    let space = CGColorSpaceCreateDeviceRGB()
    func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat(h >> 16 & 0xFF) / 255, green: CGFloat(h >> 8 & 0xFF) / 255, blue: CGFloat(h & 0xFF) / 255, alpha: a)
    }

    // Tile: Apple's 824-point grid, deep indigo to violet.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.35))
    cg.addPath(tilePath); cg.setFillColor(rgb(0x2A1B5E)); cg.fillPath()
    cg.restoreGState()
    cg.saveGState()
    cg.addPath(tilePath); cg.clip()
    let bg = CGGradient(colorsSpace: space, colors: [rgb(0x1B1446), rgb(0x3B2A8C), rgb(0x6A3FC8)] as CFArray, locations: [0, 0.55, 1])!
    cg.drawLinearGradient(bg, start: CGPoint(x: 200, y: 100), end: CGPoint(x: 824, y: 924), options: [])
    // Soft glow behind the print.
    let glow = CGGradient(colorsSpace: space, colors: [rgb(0xFFB0F0, 0.35), rgb(0xFFB0F0, 0)] as CFArray, locations: [0, 1])!
    cg.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 420), startRadius: 0,
                          endCenter: CGPoint(x: 512, y: 420), endRadius: 380, options: [])

    // Bed plate.
    let bed = CGRect(x: 210, y: 228, width: 604, height: 40)
    cg.addPath(CGPath(roundedRect: bed, cornerWidth: 20, cornerHeight: 20, transform: nil))
    cg.setFillColor(rgb(0xD8DCEB)); cg.fillPath()
    cg.addPath(CGPath(roundedRect: bed.insetBy(dx: 6, dy: 0).offsetBy(dx: 0, dy: 12).insetBy(dx: 0, dy: 14),
                      cornerWidth: 8, cornerHeight: 8, transform: nil))
    cg.setFillColor(rgb(0xFFFFFF, 0.55)); cg.fillPath()

    // Rainbow layers: a vase shape, widest in the middle.
    let colours: [UInt32] = [0xFF3B5C, 0xFF7A2E, 0xFFC52E, 0x7BDB3A, 0x22C7A9, 0x2E9BFF, 0x6E6BFF, 0xC055FF]
    let widths: [CGFloat] = [330, 390, 420, 420, 395, 350, 300, 250]
    let layerH: CGFloat = 44, gap: CGFloat = 6
    var y = bed.maxY + 4
    for (i, c) in colours.enumerated() {
        let w = widths[i]
        let r = CGRect(x: 512 - w / 2, y: y, width: w, height: layerH)
        let path = CGPath(roundedRect: r, cornerWidth: layerH / 2, cornerHeight: layerH / 2, transform: nil)
        cg.saveGState()
        cg.addPath(path); cg.clip()
        let g = CGGradient(colorsSpace: space, colors: [rgb(c), rgb(c).copy(alpha: 1)!.blended(white: 0.35)] as CFArray,
                           locations: [0, 1])!
        cg.drawLinearGradient(g, start: CGPoint(x: 0, y: r.minY), end: CGPoint(x: 0, y: r.maxY), options: [])
        // Gloss line.
        cg.setFillColor(rgb(0xFFFFFF, 0.35))
        cg.fill(CGRect(x: r.minX + 18, y: r.maxY - 14, width: w - 36, height: 6))
        cg.restoreGState()
        y += layerH + gap
    }

    // Nozzle over the top layer, laying a fresh line.
    let top = y
    let nozzleX: CGFloat = 600
    cg.addPath(CGPath(roundedRect: CGRect(x: 512 - 125 + 14, y: top - 2, width: nozzleX - (512 - 125) - 14, height: 18),
                      cornerWidth: 9, cornerHeight: 9, transform: nil))
    cg.setFillColor(rgb(0xD98BFF)); cg.fillPath()
    let block = CGRect(x: nozzleX - 70, y: top + 70, width: 140, height: 110)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: rgb(0x000000, 0.4))
    cg.addPath(CGPath(roundedRect: block, cornerWidth: 22, cornerHeight: 22, transform: nil))
    let metal = CGGradient(colorsSpace: space, colors: [rgb(0xF4F5FA), rgb(0xA9AEC2)] as CFArray, locations: [0, 1])!
    cg.clip()
    cg.drawLinearGradient(metal, start: CGPoint(x: block.minX, y: 0), end: CGPoint(x: block.maxX, y: 0), options: [])
    cg.restoreGState()
    // Cone tip.
    let tip = CGMutablePath()
    tip.move(to: CGPoint(x: nozzleX - 44, y: block.minY))
    tip.addLine(to: CGPoint(x: nozzleX + 44, y: block.minY))
    tip.addLine(to: CGPoint(x: nozzleX + 12, y: top + 22))
    tip.addLine(to: CGPoint(x: nozzleX - 12, y: top + 22))
    tip.closeSubpath()
    cg.addPath(tip)
    cg.setFillColor(rgb(0xFFC52E)); cg.fillPath()
    // Hot glow at the tip.
    let hot = CGGradient(colorsSpace: space, colors: [rgb(0xFFF1A8, 0.9), rgb(0xFF7A2E, 0)] as CFArray, locations: [0, 1])!
    cg.drawRadialGradient(hot, startCenter: CGPoint(x: nozzleX, y: top + 18), startRadius: 0,
                          endCenter: CGPoint(x: nozzleX, y: top + 18), endRadius: 46, options: [])
    // Filament feeding in from above.
    cg.setFillColor(rgb(0xC055FF))
    cg.fill(CGRect(x: nozzleX - 11, y: block.maxY - 4, width: 22, height: 930 - block.maxY))
    cg.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

extension CGColor {
    func blended(white: CGFloat) -> CGColor {
        let c = components ?? [0, 0, 0, 1]
        return CGColor(red: c[0] * (1 - white), green: c[1] * (1 - white), blue: c[2] * (1 - white), alpha: c[3])
    }
}

let fm = FileManager.default
let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: set)
try fm.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try draw(size: base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
    try draw(size: base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try fm.createDirectory(atPath: "Resources", withIntermediateDirectories: true)
try draw(size: 1024).write(to: URL(fileURLWithPath: "Resources/AppIcon-1024.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
