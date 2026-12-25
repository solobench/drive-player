import SwiftUI
import AppKit

/// One page of the window: where it is and how it is drawn.
struct Leaf: Identifiable, Hashable {
    enum Kind { case opening, bare, home, list, grid }
    let place: Place, searching: Bool, kind: Kind
    var id: Leaf { self }
    /// Home and the pictures page are each one native scroll view, which can be moved as a whole and may stay a moment while it leaves.
    var whole: Bool { kind == .home || kind == .grid }
}

/// Moves pages. The movement is handed to the Mac's render server in the same frame as the new page and runs there by itself, so it
/// stays smooth while the rest of the page is still being made. Nothing here changes how a page really is: the page in front is
/// always whole and opaque, the one leaving always invisible, and the movement is only laid over that. If it is cut short, or never
/// runs, everything is where it belongs.
@MainActor @Observable final class Passage {
    static let shared = Passage()
    enum Step { case none, back, forward, up }
    private enum Way { case into(CGRect), out(CGRect), slide(CGVector), fade }
    /// How the next page is reached; anything not said here is worked out from the two places.
    @ObservationIgnored var step = Step.none
    /// Where the chosen folder is on the page, in the window: the place its page grows from.
    @ObservationIgnored var spot: (path: String, box: CGRect)?
    /// The part of the window that belongs to the page.
    @ObservationIgnored var area = CGRect.zero
    private struct Origin { let from: Leaf, box: CGRect, area: CGRect }
    @ObservationIgnored private var origins: [String: Origin] = [:]
    /// The page in front is last. Behind it at most two that are leaving, however fast someone goes back and forth.
    @ObservationIgnored private var leaves: [Leaf] = []
    @ObservationIgnored private var stages: [Leaf: Stage] = [:]
    @ObservationIgnored private var plan: (way: Way, from: Leaf)?
    /// Until when a leaving page is still needed.
    @ObservationIgnored private var until: [Leaf: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var seen = false
    private var swept = 0

    // MARK: Which pages there are

    /// Which pages are in the window. A new one is made only in the turn after it was asked for: its movement starts first, with what is
    /// there already, so a click is answered at once however much there is to make.
    func turn(to: Leaf, still: Bool) -> [Leaf] {
        _ = swept; guard let from = leaves.last else { leaves = [to]; return leaves }
        if to == from { self.step = .none; if let p = next { next = nil; recall(from, instead: p.to) }; return leaves }
        if let p = next, p.to == to { if p.ready { next = nil; enter(to, from: from, p.way) }; return leaves }
        let step = step; self.step = .none
        // The first page is simply there. It used to fade in, and while the window was still being made the fade could not even start.
        guard seen, from.kind != .opening else { next = nil; leaves = [to]; return leaves }
        if let p = next, p.to != to { drop(p.to) }
        let way = still ? .fade : way(from, to, step)
        guard to.whole, from.whole, stages[to]?.scroll == nil, let old = stages[from], old.scroll != nil else { next = nil; enter(to, from: from, way); return leaves }
        next = Next(to: to, way: way, ready: false); leave(old, way, to)
        DispatchQueue.main.async { CATransaction.flush(); if self.next?.to == to { self.next?.ready = true; self.swept += 1 } }
        return leaves
    }
    private struct Next { let to: Leaf, way: Way; var ready: Bool }
    @ObservationIgnored private var next: Next?

    private func enter(_ to: Leaf, from: Leaf, _ way: Way) {
        if to.whole && from.whole {
            leaves = leaves.filter { $0 != to }.suffix(2) + [to]; until[from] = .now + .milliseconds(360)
            Task { try? await Task.sleep(for: .milliseconds(365)); if leaves.last != from, leaves.contains(from), let u = until[from], u <= .now { leaves.removeAll { $0 == from }; drop(from); swept += 1 } }
        } else { leaves = [to] }
        for l in stages.keys where !leaves.contains(l) { drop(l) }
        plan = (way, from); rest(to)
        // A page that was still leaving is taken back; it is in the window already.
        if let s = stages[to], s.scroll != nil { if let old = stages[from] { leave(old, way, to) }; run() }
    }
    /// Whatever happened on the way, half a second later the page in front lies there plainly: nothing over it, nothing still moving.
    private func rest(_ l: Leaf) {
        Task {
            try? await Task.sleep(for: .milliseconds(520)); guard leaves.last == l, next == nil, let s = stages[l], s.glide.map({ CACurrentMediaTime() - $0.start > 0.45 }) ?? true else { return }
            plan = nil; s.glide = nil; s.plate.removeFromSuperlayer(); s.plate.removeAllAnimations(); s.scroll?.superview?.alphaValue = 1
            for k in ["opacity", "transform", "above"] { s.ground?.removeAnimation(forKey: k); s.page?.removeAnimation(forKey: k) }
        }
    }
    private func drop(_ l: Leaf) { stages.removeValue(forKey: l)?.plate.removeFromSuperlayer(); until[l] = nil }

    private func way(_ a: Leaf, _ b: Leaf, _ step: Step) -> Way {
        if a.place == b.place { return .fade }
        var old: String?, new: String?; if case .folder(let p) = a.place { old = p }; if case .folder(let p) = b.place { new = p }
        func known(_ p: String?, _ page: Leaf) -> CGRect? { p.flatMap { origins[$0] }.flatMap { $0.from == page && $0.area == area ? $0.box : nil } }
        switch step {
        case .back: if a.whole, b.whole, let r = known(old, b) { return .out(r) }; return .slide(.init(dx: -1, dy: 0))
        case .forward: if a.whole, b.whole, let r = known(new, a) { return .into(r) }; return .slide(.init(dx: 1, dy: 0))
        case .up: return .slide(.init(dx: -1, dy: 0))
        case .none: break
        }
        if let new, !new.isEmpty, a.whole, b.whole, let r = clicked(new) { origins[new] = Origin(from: a, box: r, area: area); return .into(r) }
        if let old, let new { if new.isEmpty || old.hasPrefix(new + "/") { return .slide(.init(dx: -1, dy: 0)) }; if old.isEmpty || new.hasPrefix(old + "/") { return .slide(.init(dx: 1, dy: 0)) } }
        // Between places of the sidebar the page comes from the side the chosen row is on.
        func row(_ p: Place) -> (Int, String) { switch p { case .home: (0, ""); case .continuing: (1, ""); case .favourites: (2, ""); case .all: (3, ""); case .unwatched: (4, ""); case .hidden: (5, ""); case .folder(let s): (6, s.lowercased()) } }
        return .slide(.init(dx: 0, dy: row(b.place) > row(a.place) ? 1 : -1))
    }
    /// The chosen folder, or else the thing under the pointer when a click on the page opened this one.
    private func clicked(_ path: String) -> CGRect? {
        if let spot, spot.path == path, spot.box.intersects(area) { return spot.box }
        guard let e = NSApp.currentEvent, e.type == .leftMouseUp || e.type == .leftMouseDown, e.clickCount > 1, let host = stages.values.first?.host, e.window === host.window else { return nil }
        let p = host.convert(e.locationInWindow, from: nil); return area.contains(p) ? CGRect(x: p.x - 110, y: p.y - 80, width: 220, height: 150) : nil
    }

    // MARK: Moving them

    /// The native views of one page.
    private final class Stage {
        weak var host: NSView?, scroll: NSScrollView?
        /// Something solid under a page that grows or shrinks, so the page behind does not shine through its words.
        let plate = CALayer()
        /// How far the page is out of its folder, 0 to 1, as a spring that can be asked where it is and how fast it goes.
        var glide: (box: CGRect, from: Double, speed: Double, to: Double, start: Double)?
        init(_ h: NSView) { host = h }
        /// The layer that holds the page and nothing else, and the page inside it without the bar's soft edge.
        var ground: CALayer? { scroll?.superview?.layer }; var page: CALayer? { scroll?.contentView.layer }
        static let pull = 2 * Double.pi / Motion.pageTime
        func now() -> (at: Double, speed: Double) {
            guard let g = glide else { return (1, 0) }
            let t = max(0, CACurrentMediaTime() - g.start), a = g.from - g.to, b = g.speed + Self.pull * a, e = exp(-Self.pull * t)
            return (g.to + (a + b * t) * e, (b - Self.pull * (a + b * t)) * e)
        }
    }
    private static func seen(_ l: CALayer?) -> Float { guard let l, l.animation(forKey: "opacity") != nil else { return l?.opacity ?? 1 }; return l.presentation()?.opacity ?? 1 }

    /// Called when a page's views have come into the window, before the frame that shows them.
    fileprivate func landed(_ leaf: Leaf, _ eye: NSView, late: Bool) {
        guard leaves.contains(leaf), stages[leaf]?.scroll == nil || !leaf.whole else { return }
        var v = eye.superview; while let u = v, !String(describing: type(of: u)).hasPrefix("NSHostingView") { v = u.superview }
        guard let host = v else { return }
        let s = stages[leaf] ?? Stage(host), taken = stages.values.compactMap(\.scroll); stages[leaf] = s
        if leaf.whole {
            guard let v = host.subviews.lazy.compactMap({ $0.subviews.first as? NSScrollView }).first(where: { v in !taken.contains { $0 === v } }) else { return }
            // A page that has only just been put in has no layer of its own yet; it gets one with the first layout, still before the frame.
            if v.contentView.layer == nil { if !late { eye.needsLayout = true; return }; v.contentView.wantsLayer = true }
            s.scroll = v
        }
        if !seen, leaf.kind != .opening { DispatchQueue.main.async { DispatchQueue.main.async { self.seen = true } } }
        if leaves.last == leaf { run() }
    }

    /// The page that was in front starts to leave. This comes first, before the new page is made.
    private func leave(_ old: Stage, _ way: Way, _ to: Leaf) {
        switch way {
        case .into(let box):
            guard let host = old.host else { return }
            fade(old.ground, to: 0, 0.2)
            // The new page's plate grows out of the folder, and the page will ride on it.
            if stages[to] == nil { let s = Stage(host); stages[to] = s; glide(s, box, from: 0, to: 1); fade(s.plate, from: 0.35, to: 1, 0.06) }
        case .out(let box):
            glide(old, box, from: nil, to: 0); above(old.ground); melt(old)
        case .slide: fade(old.ground, to: 0, 0.12)
        case .fade: fade(old.ground, to: 0, 0.12)
        }
        // What is true from now on; the movements are only laid over it.
        old.scroll?.superview?.alphaValue = 0
    }
    /// Both the page and its plate melt into the folder at the end of the way back.
    private func melt(_ old: Stage) { let full = Self.seen(old.ground); fade(old.ground, from: full, to: 0, 0.13, after: 0.1); fade(old.plate, from: 1, to: 0, 0.13, after: 0.1) }

    /// The new page is in the window and joins the movement.
    private func run() {
        guard let (way, from) = plan, let leaf = leaves.last, let new = stages[leaf], let host = new.host, let all = host.layer else { return }
        plan = nil
        guard leaf.whole, let old = stages[from], old.scroll != nil else {
            // A list is many native views and draws only what is true now, so the render server fades from the last frame to the new one.
            dissolve(all); if case .slide(let d) = way { for l in all.sublayers ?? [] { push(l, d) } }
            return
        }
        let fresh = new.ground?.animation(forKey: "opacity") == nil, was = Self.seen(new.ground)
        new.scroll?.superview?.alphaValue = 1
        // The weaker the leaving page already is, the stronger the new one starts, so the window never goes pale in between.
        let first = fresh ? max(0.25, 1 - Self.seen(old.ground)) : was
        switch way {
        case .into(let box):
            if new.glide == nil || !fresh { glide(new, box, from: nil, to: 1) } else { ride(new.page, new) }
            above(new.ground); fade(new.ground, from: fresh ? 0 : was, to: 1, 0.1); settle(new)
        case .out: if !fresh { fade(new.ground, from: was, to: 1, 0.12) }
        case .slide(let d): if fresh { push(new.ground, d) }; fade(new.ground, from: first, to: 1, 0.16)
        case .fade: fade(new.ground, from: first, to: 1, 0.12)
        }
        // A page that was on its way into its folder and is wanted again by another road comes back out of it.
        if case .into = way {} else if let g = new.glide, g.to == 0 { glide(new, g.box, from: nil, to: 1); settle(new) }
    }
    /// The page asked for is not wanted any more before it was made: the one in front comes back.
    private func recall(_ leaf: Leaf, instead: Leaf) {
        drop(instead); rest(leaf); guard let s = stages[leaf] else { return }
        let was = Self.seen(s.ground); s.scroll?.superview?.alphaValue = 1; fade(s.ground, from: was, to: 1, 0.12)
        if let g = s.glide, g.to == 0 { glide(s, g.box, from: nil, to: 1); settle(s) }
    }

    /// The page as it would look standing in `box`, as a change to a layer that fills the window: same shape, lying on the folder's picture.
    private func inside(_ box: CGRect, _ l: CALayer, _ at: Double) -> CATransform3D {
        let s = box.width / max(1, area.width), p = l.position, k = 1 - at, z = s + (1 - s) * at
        return CATransform3DConcat(CATransform3DMakeScale(z, z, 1), CATransform3DMakeTranslation((box.minX - s * area.minX - p.x + s * p.x) * k, (box.minY - p.y + s * p.y) * k, 0))
    }
    /// Starts or turns the way between folder and page. The plate goes at once, the page with it if it is there.
    private func glide(_ s: Stage, _ box: CGRect, from: Double?, to: Double) {
        guard let host = s.host, let all = host.layer else { return }
        let now = from.map { ($0, 0) } ?? s.now(), l = s.plate; s.glide = (box, now.0, now.1, to, CACurrentMediaTime())
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if l.superlayer == nil {
            l.opacity = 0; l.zPosition = 0.5; l.cornerRadius = Look.radius; all.addSublayer(l)
            l.shadowColor = CGColor(gray: 0, alpha: 1); l.shadowOpacity = 0.22; l.shadowRadius = 26; l.shadowOffset = CGSize(width: 0, height: 10)
        }
        l.borderWidth = 1; l.frame = CGRect(x: area.minX, y: 0, width: area.width, height: host.bounds.height)
        l.shadowPath = CGPath(roundedRect: l.bounds, cornerWidth: Look.radius, cornerHeight: Look.radius, transform: nil)
        host.effectiveAppearance.performAsCurrentDrawingAppearance { l.backgroundColor = NSColor.windowBackgroundColor.cgColor; l.borderColor = NSColor.separatorColor.cgColor }
        CATransaction.commit()
        ride(l, s); ride(s.page, s)
        let c = Motion.spring("cornerRadius"), small = Look.radius * area.width / max(1, box.width); c.fromValue = to == 1 ? small : Look.radius; c.toValue = to == 1 ? Look.radius : small; c.fillMode = .forwards; c.isRemovedOnCompletion = to == 1; l.add(c, forKey: "cornerRadius")
    }
    /// Lays the way on one layer. Both layers get the same start, so a page that joins late is exactly on its plate.
    private func ride(_ l: CALayer?, _ s: Stage) {
        guard let l, let g = s.glide else { return }
        let far = g.to - g.from, a = Motion.spring("transform", speed: abs(far) > 0.001 ? g.speed / far : 0)
        a.fromValue = inside(g.box, l, g.from); a.toValue = inside(g.box, l, g.to); a.beginTime = l.convertTime(g.start, from: nil); a.fillMode = .both; a.isRemovedOnCompletion = g.to == 1; l.add(a, forKey: "transform")
    }
    /// Once the page stands, the window's own colour is under it again.
    private func settle(_ s: Stage) {
        let a = CAKeyframeAnimation(keyPath: "opacity"); a.values = [max(0.35, Self.seen(s.plate)), 1, 1, 0]; a.keyTimes = [0, 0.12, 0.6, 1]; a.duration = 0.36; a.preferredFrameRateRange = Motion.rate; s.plate.add(a, forKey: "opacity")
    }
    private func above(_ l: CALayer?) { let z = CABasicAnimation(keyPath: "zPosition"); z.fromValue = 1; z.toValue = 1; z.duration = 0.4; l?.add(z, forKey: "above") }

    /// From how it looks at this moment, unless `from` says otherwise.
    private func fade(_ l: CALayer?, from: Float? = nil, to: Float, _ time: Double, after: Double = 0) {
        guard let l else { return }; let now = from ?? Self.seen(l), a = CAKeyframeAnimation(keyPath: "opacity")
        a.values = [now, now, to]; a.duration = time + after; a.keyTimes = [0, NSNumber(value: after / a.duration), 1]
        a.timingFunctions = [.init(name: .linear), .init(name: .easeOut)]; a.fillMode = .forwards; a.isRemovedOnCompletion = to == l.opacity && to == 1; a.preferredFrameRateRange = Motion.rate; l.add(a, forKey: "opacity")
    }
    private func push(_ l: CALayer?, _ d: CGVector) {
        let a = Motion.spring("transform"); a.fromValue = CATransform3DMakeTranslation(d.dx * Motion.nudge, d.dy * Motion.nudge, 0); a.toValue = CATransform3DIdentity; l?.add(a, forKey: "transform")
    }

    /// One quick cross-fade between what the page showed and what it shows after this change, made by the render server from its last frame.
    func dissolve() { if let l = leaves.last.flatMap({ stages[$0]?.scroll?.contentView.layer }) { dissolve(l) } }
    private func dissolve(_ l: CALayer) { let t = CATransition(); t.type = .fade; t.duration = 0.14; t.timingFunction = .init(name: .easeOut); l.add(t, forKey: kCATransition) }

    /// For tests: what is in the window now.
    var state: [(leaf: Leaf, scroll: NSScrollView?, plate: CALayer)] { (leaves + [next?.to].compactMap { $0 }).map { ($0, stages[$0]?.scroll, stages[$0]?.plate ?? CALayer()) } }
}

/// The page of the window, with the one it came from while that is still leaving.
struct Pages: View {
    private let model = Model.shared, passage = Passage.shared
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let searching = !model.query.isEmpty
        let kind: Leaf.Kind = !model.loaded || (model.empty && model.refreshing) ? .opening : model.empty ? .bare : model.place == .home && !searching ? .home : model.asList ? .list : .grid
        let leaves = passage.turn(to: Leaf(place: model.place, searching: searching, kind: kind), still: still)
        ZStack {
            ForEach(leaves) { l in
                // One that leaves can no longer be clicked or read out; only its picture is still moving.
                LeafView(leaf: l).equatable().allowsHitTesting(l == leaves.last).accessibilityHidden(l != leaves.last).transition(.identity)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { passage.area = $0 }
    }
}
private struct LeafView: View, Equatable {
    let leaf: Leaf
    var body: some View {
        SwiftUI.Group {
            switch leaf.kind { case .opening: Opening(); case .bare: EmptyDrive(); case .home: HomeView(); case .list: ListView(); case .grid: GridView() }
        }.overlay(alignment: .topLeading) { Eye(leaf: leaf).frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true) }
    }
}
/// Sees a page's native views come into the window.
private struct Eye: NSViewRepresentable {
    let leaf: Leaf
    final class Lid: NSView {
        var leaf: Leaf?
        override func viewDidMoveToWindow() { look(false) }
        override func layout() { super.layout(); look(true) }
        private func look(_ late: Bool) { if window != nil, let leaf { Passage.shared.landed(leaf, self, late: late) } }
    }
    func makeNSView(context: Context) -> Lid { let l = Lid(); l.leaf = leaf; return l }
    func updateNSView(_ v: Lid, context: Context) {}
}

extension View {
    /// Tells where a chosen folder is, so that its page can grow from there. Only the chosen one is followed.
    func opens(_ path: String, _ chosen: Bool) -> some View {
        background { if chosen { Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { Passage.shared.spot = (path, $0) } } }
    }
}

extension Model {
    func stepBack() { step(.back, goBack) }
    func stepForward() { step(.forward, goForward) }
    func stepUp() { step(.up, goUp) }
    /// Like in Finder, the folder one comes out of is the one chosen.
    private func step(_ s: Passage.Step, _ go: () -> Void) {
        let left = place; Passage.shared.step = s; go()
        guard place != left else { Passage.shared.step = .none; return }
        if case .folder(let p) = left, place == .home || subfolders.contains(where: { $0.path == p }) { selection = "folder:" + p }
    }
}
