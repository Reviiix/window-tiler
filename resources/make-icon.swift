// Draws Window Tiler's app icon: three tiles (one tall on the left, two stacked on the right) on a dark rounded square.
// Run from this folder: swift make-icon.swift && iconutil -c icns AppIcon.iconset -o AppIcon.icns && rm -r AppIcon.iconset
import AppKit

func draw(_ size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024
    // macOS icon grid: an 824 pt rounded square centred in 1024, with a soft shadow below.
    let body = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shadow = NSShadow(); shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowOffset = NSSize(width: 0, height: -10 * s); shadow.shadowBlurRadius = 24 * s
    NSGraphicsContext.saveGraphicsState(); shadow.set()
    let bodyPath = NSBezierPath(roundedRect: body, xRadius: 185 * s, yRadius: 185 * s)
    NSGradient(starting: NSColor(calibratedRed: 0.16, green: 0.18, blue: 0.22, alpha: 1),
               ending: NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: 1))!.draw(in: bodyPath, angle: -90)
    NSGraphicsContext.restoreGraphicsState()
    // The tiles, with the same gap between them as around them.
    let gap = 44 * s, inner = body.insetBy(dx: 96 * s, dy: 96 * s), radius = 40 * s
    let leftW = (inner.width - gap) * 0.55, rightW = inner.width - gap - leftW, halfH = (inner.height - gap) / 2
    let tiles: [(NSRect, NSColor, NSColor)] = [
        (NSRect(x: inner.minX, y: inner.minY, width: leftW, height: inner.height),
         NSColor(calibratedRed: 0.27, green: 0.80, blue: 0.75, alpha: 1), NSColor(calibratedRed: 0.13, green: 0.60, blue: 0.62, alpha: 1)),
        (NSRect(x: inner.minX + leftW + gap, y: inner.minY + halfH + gap, width: rightW, height: halfH),
         NSColor(calibratedRed: 0.42, green: 0.62, blue: 0.98, alpha: 1), NSColor(calibratedRed: 0.25, green: 0.43, blue: 0.88, alpha: 1)),
        (NSRect(x: inner.minX + leftW + gap, y: inner.minY, width: rightW, height: halfH),
         NSColor(calibratedRed: 0.98, green: 0.70, blue: 0.36, alpha: 1), NSColor(calibratedRed: 0.93, green: 0.48, blue: 0.27, alpha: 1)),
    ]
    for (rect, top, bottom) in tiles {
        NSGradient(starting: top, ending: bottom)!.draw(in: NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius), angle: -90)
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let set = URL(fileURLWithPath: "AppIcon.iconset")
try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! draw(CGFloat(base * scale)).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}
try! draw(512).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "../docs/assets/icon.png"))
