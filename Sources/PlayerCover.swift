import SwiftUI
import AppKit
import ImageIO

/// The picture that stands in for a video until its first frame arrives. It is read from this Mac, so it is there at once.
@MainActor enum PlayerCover {
    /// What can be on screen in the very next frame: the scene nearest to `t`, or the small cover, which `fine` then replaces.
    static func quick(_ i: Item, at t: Double) -> CGImage? {
        guard i.kind == .video else { return nil }
        return scene(i, at: t) ?? Pictures.shared.cached(i)?.cgImage(forProposedRect: nil, context: nil, hints: nil) ?? read(i.thumbFile) ?? any(i)
    }
    /// The same cover at full size, decoded away from the main thread. Nothing when `quick` already gave a scene.
    static func fine(_ i: Item, at t: Double) async -> CGImage? {
        guard i.kind == .video, t <= 30 || Story.saved(i).isEmpty else { return nil }
        let u = Story.folder(i).appending(path: "large.jpg")
        return await Task.detached(priority: .userInitiated) { read(u) }.value
    }
    private static func scene(_ i: Item, at t: Double) -> CGImage? {
        guard t > 30, i.info.duration > 0 else { return nil }
        return nearest(t, of: i.info.duration, in: Story.saved(i)).flatMap { read(Story.folder(i).appending(path: "\($0).jpg")) }
    }
    private static func any(_ i: Item) -> CGImage? { Story.saved(i).first.flatMap { read(Story.folder(i).appending(path: "\($0).jpg")) } }
    static func nearest(_ t: Double, of length: Double, in have: some Collection<Int>) -> Int? {
        let want = Int(t / max(1, length) * Double(Story.count)); return have.min { abs($0 - want) < abs($1 - want) }
    }
    /// Decoded here and now, so the first drawing of the window does not wait for it.
    private nonisolated static func read(_ u: URL) -> CGImage? {
        CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1920, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
    }
    /// Where the picture lies in a window of this size. While a video opens, its cover fills the window; an upright one would lose all but a strip
    /// of its middle, so that one stands on a wash of itself. After a jump it must lie exactly where the video will be.
    static func place(_ m: CGImage, in size: CGSize, opening: Bool, filled: Bool) -> (rect: CGRect, fits: Bool) {
        let a = CGFloat(m.width) / CGFloat(max(1, m.height)), b = max(0.1, size.width / max(1, size.height)), fits = !filled && (!opening || a / b < 0.6 || a / b > 1.7)
        let wide = fits ? min(size.width, size.height * a) : max(size.width, size.height * a)
        return (CGRect(x: (size.width - wide) / 2, y: (size.height - wide / a) / 2, width: wide, height: wide / a), fits)
    }
    /// A few pixels of the picture, which become a soft wash when they are stretched. Costs nothing while it is on screen.
    static func wash(_ m: CGImage) -> CGImage? {
        if let l = last, l.of === m { return l.wash }
        guard let c = CGContext(data: nil, width: 12, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = .high; c.draw(m, in: CGRect(x: 0, y: 0, width: 12, height: 8))
        let w = c.makeImage(); last = (m, w); return w
    }
    private static var last: (of: CGImage, wash: CGImage?)?
}

extension PlayerCover {
    /// What the player's controls are made of, one of each kind. The first use of a kind loads its part of the system, which is most of the time a first window takes.
    static var pieces: [() -> Void] {
        func first(_ v: some View) -> () -> Void { { let h = NSHostingView(rootView: v.environment(\.colorScheme, .dark)); h.frame = NSRect(x: 0, y: 0, width: 300, height: 100); h.layoutSubtreeIfNeeded() } }
        return [first(Text("0:00").font(Look.name).monospacedDigit()), first(Image(systemName: "play.fill").font(.system(size: 26, weight: .semibold))),
                first(Color.clear.frame(width: 40, height: 40).glassEffect(.regular, in: .circle)), first(Slider(value: .constant(0.5))), first(Menu("") {}), first(PlayLine())]
    }
}

struct PlayCoverLayer: View {
    let s: Session
    var body: some View {
        ZStack { if s.covered { PlayStill(picture: Model.shared.picturesHidden ? nil : s.still, item: s.item, opening: !s.started, filled: s.filled).transition(.opacity) } }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct PlayStill: View {
    let picture: CGImage?, item: Item, opening: Bool, filled: Bool
    var body: some View {
        GeometryReader { g in
            if let m = picture {
                let fits = PlayerCover.place(m, in: g.size, opening: opening, filled: filled).fits
                ZStack {
                    if opening, fits, let w = PlayerCover.wash(m) { Image(decorative: w, scale: 1).resizable().interpolation(.high).opacity(0.55) }
                    Image(decorative: m, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: fits ? .fit : .fill)
                    if opening { Color.black.opacity(0.22) }
                }.frame(width: g.size.width, height: g.size.height)
            } else { Rectangle().fill(Tint.plate(item)).overlay(.black.opacity(0.25)) }
        }.background(.black).clipped()
    }
}

/// The one sign for "please wait": light running along a fine line. The window server moves it, so it stays smooth and costs the app nothing.
struct PlayLine: NSViewRepresentable {
    func makeNSView(context: Context) -> Line { Line() }
    func updateNSView(_ v: Line, context: Context) {}
    final class Line: NSView {
        private let light = CAGradientLayer()
        init() {
            super.init(frame: .zero); wantsLayer = true; layer?.masksToBounds = true
            light.colors = [NSColor.white.withAlphaComponent(0), .white, .white.withAlphaComponent(0)].map(\.cgColor)
            light.startPoint = CGPoint(x: 0, y: 0.5); light.endPoint = CGPoint(x: 1, y: 0.5); layer?.addSublayer(light)
            setAccessibilityElement(true); setAccessibilityRole(.progressIndicator); setAccessibilityLabel("Loading")
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout(); layer?.cornerRadius = bounds.height / 2
            let w = max(80, bounds.width * 0.35), calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            CATransaction.begin(); CATransaction.setDisableActions(true)
            light.frame = calm ? bounds : CGRect(x: (bounds.width - w) / 2, y: 0, width: w, height: bounds.height); CATransaction.commit()
            let a = CABasicAnimation(keyPath: calm ? "opacity" : "position.x")
            (a.fromValue, a.toValue) = calm ? (0.25, 0.9) : (-w / 2, bounds.width + w / 2)
            a.duration = 1.3; a.autoreverses = calm; a.repeatCount = .infinity; a.isRemovedOnCompletion = false
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut); light.add(a, forKey: "run")
        }
    }
}
