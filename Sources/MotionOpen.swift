import SwiftUI
import AppKit

/// Moves a layer on springs that do not overshoot, and always knows where it is and how fast it goes, so a change of mind half way
/// carries on from there without a jump. The window server does the moving: it stays smooth while the app is busy.
@MainActor final class Glide {
    struct Run {
        let from, to, speed: CGFloat, start, pull: Double
        func at(_ time: Double) -> (place: CGFloat, speed: CGFloat) {
            let t = max(0, time - start), a = from - to, c = speed + pull * a, e = exp(-pull * t)
            return (to + (a + c * t) * e, (c - pull * (a + c * t)) * e)
        }
    }
    private static let keys = ["position.x", "position.y", "bounds.size.width", "bounds.size.height"]
    let layer: CALayer
    private var runs: [Run] = []
    init(_ l: CALayer) { layer = l }
    /// Where the layer is on the glass at this moment.
    var frame: CGRect {
        guard !runs.isEmpty else { return layer.frame }
        let t = CACurrentMediaTime(), v = runs.map { $0.at(t).place }; return CGRect(x: v[0] - v[2] / 2, y: v[1] - v[3] / 2, width: v[2], height: v[3])
    }
    /// How fast it goes sideways, in points a second.
    var speed: CGFloat { runs.first?.at(CACurrentMediaTime()).speed ?? 0 }
    func set(_ r: CGRect) {
        if !runs.isEmpty { runs = []; Self.keys.forEach(layer.removeAnimation) }
        guard layer.frame != r else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true); layer.frame = r; CATransaction.commit()
    }
    /// `from` starts somewhere else than where it is; `push` is the speed of the fingers that let go, in points a second.
    func go(to r: CGRect, from: CGRect? = nil, push: CGFloat? = nil, time: Double = 0.28) {
        func parts(_ r: CGRect) -> [CGFloat] { [r.midX, r.midY, r.width, r.height] }
        let now = CACurrentMediaTime(), was = parts(from ?? frame), to = parts(r), pull = 2 * Double.pi / time
        var speed: [CGFloat] = from != nil || runs.isEmpty ? [0, 0, 0, 0] : runs.map { $0.at(now).speed }; if let push { speed[0] = push }
        set(r); guard zip(was, to).contains(where: { abs($0 - $1) > 0.01 }) || speed.contains(where: { abs($0) > 1 }) else { return }
        runs = (0..<4).map { Run(from: was[$0], to: to[$0], speed: speed[$0], start: now, pull: pull) }
        for (k, key) in Self.keys.enumerated() where abs(was[k] - to[k]) > 0.01 {
            let a = CASpringAnimation(keyPath: key); a.fromValue = was[k]; a.toValue = to[k]
            a.mass = 1; a.stiffness = pull * pull; a.damping = 2 * pull; a.initialVelocity = speed[k] / (to[k] - was[k])
            a.beginTime = layer.convertTime(now, from: nil); a.fillMode = .backwards      // so that what is worked out here is what is on the glass
            a.duration = 10 / pull; a.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)   // to its true end: a spring cut short lands with a small jump
            layer.add(a, forKey: key)
        }
    }
}
extension CALayer {
    /// Opacity from where it is on the glass.
    func fade(to b: Float, _ time: Double = 0.2, from a: Float? = nil) {
        let f = CABasicAnimation(keyPath: "opacity"); f.fromValue = a ?? presentation()?.opacity ?? opacity; f.toValue = b; f.duration = time; f.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin(); CATransaction.setDisableActions(true); opacity = b; CATransaction.commit(); add(f, forKey: "fade")
    }
}

/// Where the pictures of videos stand on the page, so a video can open out of its card and go back there.
/// They are asked only at that moment: nothing happens while scrolling.
@MainActor enum VideoPlaces {
    final class Mark { var id = "", g: GeometryProxy?; fileprivate var frame: CGRect { g?.frame(in: .global) ?? .zero } }
    private static let all = NSHashTable<Mark>.weakObjects()
    private static weak var last: Mark?, home: NSWindow?
    fileprivate static func add(_ m: Mark) { all.add(m); PlayerWindow.shared.getReady() }
    /// The window with the pages.
    static var window: NSWindow? { if let w = NSApp.mainWindow, !(w is KeyWindow) { home = w }; return home }
    static var fullScreen: Bool { window?.styleMask.contains(.fullScreen) ?? false }
    /// The picture's place on the screen, or nil when it cannot be seen. The same video can stand on a page twice: the one under the pointer, then the one it opened from.
    static func find(_ id: String, clicked: Bool) -> CGRect? {
        guard let w = window, w.isVisible, !w.isMiniaturized, w.isOnActiveSpace, !w.styleMask.contains(.fullScreen), let v = w.contentView, Model.shared.viewing == nil else { return nil }
        let page = CGRect(x: 0, y: 52, width: v.bounds.width, height: v.bounds.height - 52), mouse = w.mouseLocationOutsideOfEventStream, at = CGPoint(x: mouse.x, y: v.bounds.height - mouse.y)
        let here = all.allObjects.filter { $0.id == id && $0.frame.width > 1 && page.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        guard let m = here.first(where: { clicked && $0.frame.contains(at) }) ?? here.first(where: { $0 === last }) ?? here.first else { return nil }
        last = m; let r = m.frame; return w.convertToScreen(CGRect(x: r.minX, y: v.bounds.height - r.maxY, width: r.width, height: r.height))
    }
}
/// Lies behind a card's picture and only remembers where that is.
struct VideoPlace: View {
    let id: String
    @State private var mark = VideoPlaces.Mark()
    var body: some View {
        GeometryReader { g in Color.clear.onAppear { mark.id = id; mark.g = g; VideoPlaces.add(mark) }.onDisappear { mark.g = nil } }.onChange(of: id) { mark.id = id }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The picture of a video on its way between its card and the player. It has a window of its own, made of nothing but layers, so it moves
/// in the very next frame while the player is still being built behind it.
@MainActor final class Flight {
    static let shared = Flight()
    final class Pane: NSPanel { override var canBecomeKey: Bool { false } }
    static let corner: CGFloat = 16, time = 0.34, arrives = 0.36      // the corner of a window; how soft the spring is; when the eye takes it for landed
    private lazy var pane = make()
    private let box = CALayer(), wash = CALayer(), cover = CALayer(), still = CALayer(), shade = CALayer()
    private lazy var glides = [box, wash, cover, still, shade].map(Glide.init)
    private var trip = 0
    private(set) var item: Item?
    /// Where the picture is on the screen now, while there is one.
    var frame: CGRect? { item == nil ? nil : glides[0].frame.offsetBy(dx: pane.frame.minX, dy: pane.frame.minY) }

    /// Made ahead of time, or by the first video.
    @discardableResult func ready() -> NSPanel { pane }
    private func make() -> NSPanel {
        let p = Pane(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.ignoresMouseEvents = true; p.isReleasedWhenClosed = false; p.animationBehavior = .none; p.hidesOnDeactivate = false
        p.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]; p.setAccessibilityElement(false)
        let v = NSView(); v.wantsLayer = true; p.contentView = v; v.layer?.addSublayer(box)
        for l in [wash, cover, still, shade] { box.addSublayer(l) }
        box.masksToBounds = true; box.cornerCurve = .continuous; box.backgroundColor = .black; shade.backgroundColor = .black; wash.opacity = 0.55
        for l in [cover, still] { l.contentsGravity = .resizeAspectFill; l.masksToBounds = true; l.minificationFilter = .trilinear }
        return p
    }
    /// The first frame of a trip is on its way to the screen when this returns.
    private func begin(_ i: Item, in screen: NSRect, above w: NSWindow?) {
        trip += 1; item = i
        if pane.frame != screen { pane.setFrame(screen, display: false) }
        pane.level = NSWindow.Level((w?.level.rawValue ?? 0) + 1); pane.orderFrontRegardless()
    }
    private func pictures(_ a: CGImage?, _ b: CGImage?) { CATransaction.begin(); CATransaction.setDisableActions(true); cover.contents = a; still.contents = b; still.isHidden = a === b; wash.contents = b.flatMap(PlayerCover.wash); box.backgroundColor = b == nil ? item.map { NSColor(Tint.plate($0)).cgColor } : .black; CATransaction.commit() }
    /// Everything inside the box, for a box of this size. In a window the picture lies where the player will show it; in a card it fills the card.
    private func inside(_ size: CGSize, _ m: CGImage?, card: Bool) -> [CGRect] {
        let all = CGRect(origin: .zero, size: size), p = card ? all : m.map { PlayerCover.place($0, in: size, opening: true, filled: false).rect } ?? all; return [all, p, p, all]
    }
    private func round(_ to: CGFloat, from: CGFloat) { let a = CABasicAnimation(keyPath: "cornerRadius"); a.fromValue = from; a.toValue = to; a.duration = 0.25; a.timingFunction = .init(name: .easeOut); CATransaction.begin(); CATransaction.setDisableActions(true); box.cornerRadius = to; CATransaction.commit(); box.add(a, forKey: "round") }

    /// From a card into the window, or softly there when no card is in sight.
    func out(_ i: Item, card art: CGImage?, still m: CGImage?, from r: CGRect?, to w: CGRect, screen: NSRect, above win: NSWindow?) {
        let back = item == i, was = back ? glides.map(\.frame) : []; begin(i, in: screen, above: win); pictures(art ?? m, m)
        let to = w.offsetBy(dx: -screen.minX, dy: -screen.minY), ends = [to] + inside(to.size, m, card: false)
        box.fade(to: 1, 0.14, from: r == nil && !back ? 0 : 1); shade.fade(to: 0.22, 0.25, from: back ? nil : 0)
        if !still.isHidden { still.fade(to: 1, 0.25, from: back ? nil : 0) } else { still.opacity = 1 }
        if let r {
            let a = r.offsetBy(dx: -screen.minX, dy: -screen.minY), starts = back ? was : [a] + inside(a.size, m, card: true)
            for (k, g) in glides.enumerated() { if back { g.go(to: ends[k], time: Self.time) } else { g.go(to: ends[k], from: starts[k], time: Self.time) } }
            round(Self.corner, from: back ? box.presentation()?.cornerRadius ?? Look.radius : Look.radius)
        } else { for (k, g) in glides.enumerated() { g.set(ends[k]) }; box.cornerRadius = Self.corner }
        CATransaction.flush()
    }
    /// From the window back into the card. What the player shows gives way to the card's own picture on the way, so nothing changes on arrival.
    func home(_ i: Item, card art: CGImage?, from w: CGRect, to r: CGRect, screen: NSRect, above win: NSWindow?) {
        let back = item == i; begin(i, in: screen, above: win)
        let a = w.offsetBy(dx: -screen.minX, dy: -screen.minY), to = r.offsetBy(dx: -screen.minX, dy: -screen.minY), ends = [to] + inside(to.size, art, card: true)
        if !back { pictures(art, art); box.fade(to: 1, 0.06, from: 0); shade.opacity = 0; for (g, s) in zip(glides, [a] + inside(a.size, art, card: false)) { g.set(s) } } else { still.fade(to: 0, 0.2); shade.fade(to: 0, 0.2); box.fade(to: 1, 0.1) }
        for (k, g) in glides.enumerated() { g.go(to: ends[k], time: Self.time) }
        round(Look.radius, from: back ? box.presentation()?.cornerRadius ?? Self.corner : Self.corner); CATransaction.flush()
        let t = trip; DispatchQueue.main.asyncAfter(deadline: .now() + Self.arrives) { if self.trip == t { self.end(0.08) } }
    }
    /// Gives way to what lies behind.
    func end(_ time: Double) {
        guard item != nil else { return }; trip += 1; let t = trip; box.fade(to: 0, time)
        DispatchQueue.main.asyncAfter(deadline: .now() + time) { if self.trip == t { self.item = nil; self.pane.orderOut(nil); self.pictures(nil, nil) } }
    }
}
