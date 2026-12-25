import AppKit
let dir = "build/AppIcon.iconset"; try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let s = CGFloat(px) / 1024, box = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shape = NSBezierPath(roundedRect: box, xRadius: 186 * s, yRadius: 186 * s)
    NSGradient(colors: [NSColor(red: 0.16, green: 0.17, blue: 0.30, alpha: 1), NSColor(red: 0.42, green: 0.22, blue: 0.62, alpha: 1)])!.draw(in: shape, angle: 60)
    // A stack of pictures with a play mark: "my videos".
    for (i, a) in [(2, 0.22), (1, 0.45)] { NSColor.white.withAlphaComponent(a).setFill(); let k = CGFloat(i); NSBezierPath(roundedRect: NSRect(x: (252 + k * 34) * s, y: (330 + k * 74) * s, width: (520 - k * 68) * s, height: 320 * s), xRadius: 44 * s, yRadius: 44 * s).fill() }
    NSColor.white.setFill(); NSBezierPath(roundedRect: NSRect(x: 232 * s, y: 280 * s, width: 560 * s, height: 350 * s), xRadius: 50 * s, yRadius: 50 * s).fill()
    NSColor(red: 0.36, green: 0.20, blue: 0.58, alpha: 1).setFill()
    let t = NSBezierPath(); t.move(to: NSPoint(x: 452 * s, y: 352 * s)); t.line(to: NSPoint(x: 452 * s, y: 558 * s)); t.line(to: NSPoint(x: 624 * s, y: 455 * s)); t.close(); t.lineJoinStyle = .round; t.fill()
    NSGraphicsContext.restoreGraphicsState(); return r.representation(using: .png, properties: [:])!
}
for p in [16, 32, 128, 256, 512] { for k in [1, 2] { try! draw(p * k).write(to: URL(fileURLWithPath: "\(dir)/icon_\(p)x\(p)\(k == 2 ? "@2x" : "").png")) } }
