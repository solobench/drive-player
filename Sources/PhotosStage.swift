import SwiftUI
import AppKit

/// What the viewer knows and does: which photo is on screen, what to fetch, when the controls rest.
@MainActor @Observable final class PhotoDesk {
    private(set) var list: [Item] = []
    private(set) var k = 0
    private(set) var trouble: PhotoStore.Trouble?
    private(set) var facts: PhotoFacts?
    private(set) var part: Double?                        // how much of the photo is here, once the wait is long enough to mention
    private(set) var awake = true
    private(set) var leaving = false
    private(set) var alone = false                        // the window's toolbar makes way a moment after the photo has set out
    private(set) var landed = false                       // the controls come once the photo is on its way, so they never hold it up
    var info = false
    @ObservationIgnored let stage = PhotoStage()
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var restAt = ContinuousClock.now
    @ObservationIgnored private var resting: Task<Void, Never>?
    @ObservationIgnored private var soon: Task<Void, Never>?
    @ObservationIgnored private var opened = false
    @ObservationIgnored private var trip = 0
    private var store: PhotoStore { .shared }
    var item: Item? { list.indices.contains(k) ? list[k] : nil }

    private static var ready: PhotoDesk?
    /// The photo is on its way before the viewer is built: its stage goes straight into the window, and the viewer takes it over from there.
    static func lift(_ i: Item, in w: NSWindow?) {
        guard Model.shared.viewing == nil, !Model.shared.picturesHidden, let v = w?.contentView else { return }
        let d = PhotoDesk(); ready = d; d.stage.frame = v.bounds; v.addSubview(d.stage); d.open(i, still: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion); CATransaction.flush()
    }
    static func take() -> PhotoDesk { defer { ready = nil }; return ready ?? PhotoDesk() }
    func open(_ i: Item, still: Bool) {
        guard !opened else { return }; opened = true
        let f = Model.shared.flat.filter { $0.kind == .picture }; list = f.contains(i) ? f : [i]; k = list.firstIndex(of: i) ?? 0
        stage.still = still; stage.step = { [weak self] in self?.go($0) }; stage.leave = { [weak self] in self?.close() }
        stage.deep = { [weak self] in self?.sharpen() }; stage.resized = { [weak self] in self?.fetch() }
        store.arrived = { [weak self] in self?.arrived($0) }
        store.moved = { [weak self] i, p in if let self, i == item, part != nil { part = p } }
        lay(k, by: 0); follow(); stage.enter(from: PhotoPlaces.frame(i.id)); stir(false)
        Task { try? await Task.sleep(for: .milliseconds(30)); alone = true; try? await Task.sleep(for: .milliseconds(110)); if !leaving { withAnimation(Look.quick) { landed = true } } }
    }
    func end() { opened = false; soon?.cancel(); resting?.cancel(); store.arrived = { _ in }; store.moved = { _, _ in }; store.rest() }
    func close() {
        guard !leaving else { return }
        withAnimation(Look.quick) { leaving = true; info = false }
        let i = item; trip += 1; let t = trip; stage.exit(to: i.flatMap { PhotoPlaces.frame($0.id) }); CATransaction.flush()
        Task { try? await Task.sleep(for: .milliseconds(330)); if trip == t, Model.shared.viewing == i { Model.shared.viewing = nil } }
    }
    /// Opened again before it was gone: the same photo turns round, another one grows out of its own tile.
    func back(_ i: Item) {
        trip += 1; withAnimation(Look.quick) { leaving = false }
        guard i != item, let n = list.firstIndex(of: i) else { stage.enter(from: nil, back: true); return }
        k = n; lay(n, by: 0); follow(); stage.enter(from: PhotoPlaces.frame(i.id))
    }
    func go(_ d: Int) { jump(k + d) }
    func jump(_ n: Int) {
        guard !leaving, list.indices.contains(n), n != k else { return }
        let d = n - k; run = abs(d) > 1 ? 0 : run * d > 0 ? run + d : d
        // The photo is on the glass before the controls, the strip and the page behind hear of the step.
        lay(n, by: d); CATransaction.flush(); k = n; follow(); Model.shared.view(list[k])
    }
    /// Another part of the app chose a photo.
    func turn(to i: Item) { if leaving { back(i) } else if i != item, let n = list.firstIndex(of: i) { jump(n) } }

    /// The best picture in memory goes up at once.
    private func lay(_ n: Int, by d: Int) { stage.show(n > 0 ? shot(list[n - 1]) : nil, shot(list[n]), n + 1 < list.count ? shot(list[n + 1]) : nil, by: d) }
    /// Then what is missing is looked for: the small pictures on this Mac, and the photo itself on Drive.
    private func follow() {
        guard let i = item else { return }
        trouble = store.trouble(i); facts = store.facts(i); part = nil; soon?.cancel()
        soon = Task {
            for n in [k, k + 1, k - 1] where list.indices.contains(n) && PhotoTiles.shared.cached(list[n]) == nil && store.cached(list[n]) == nil {
                let j = list[n]; if let m = await PhotoTiles.shared.load(j), !Task.isCancelled { stage.put(j.id, m, sharp: false) }
            }
            // A short wait, so holding an arrow key does not fetch every photo passed.
            if store.cached(i) == nil { try? await Task.sleep(for: .milliseconds(120)) }
            if Task.isCancelled { return }; fetch()
            if store.cached(i) == nil, trouble == nil { try? await Task.sleep(for: .milliseconds(500)); if !Task.isCancelled, store.cached(i) == nil, trouble == nil { withAnimation(Look.quick) { part = 0 } } }
        }
    }
    private func shot(_ i: Item) -> PhotoStage.Shot {
        let full = store.cached(i); return .init(id: i.id, image: full ?? PhotoTiles.shared.cached(i), sharp: full != nil, plate: store.trouble(i) == nil ? NSColor(PhotoTones.shared.plate(i)) : .clear)
    }
    /// One neighbour each way at first. After two moves the same way, that way is the one that matters.
    private func fetch() {
        guard opened, !leaving else { return }
        let d = run < 0 ? -1 : 1, near = abs(run) > 1 ? [d, 2 * d, 3 * d, -d] : [d, -d, 2 * d]
        store.want(([0] + near).map { k + $0 }.filter(list.indices.contains).map { list[$0] }, pixels: stage.pixels)
    }
    private func arrived(_ i: Item) {
        if let c = store.cached(i) { stage.put(i.id, c, sharp: true) } else { stage.bare(i.id) }
        if i == item { withAnimation(Look.quick) { trouble = store.trouble(i); part = nil; facts = store.facts(i) }; if trouble != nil { stir(false) }; if stage.zoom > 1 { sharpen() } }
    }
    private func sharpen() { guard let i = item else { return }; Task { if let c = await store.whole(i), i == item, stage.zoom > 1 { stage.put(i.id, c, sharp: true) } } }
    func again() { guard let i = item else { return }; store.again(i); trouble = nil; lay(k, by: 0); follow() }

    /// The controls leave when the pointer has rested for a while, unless it rests on them.
    func stir(_ onControls: Bool) {
        restAt = .now + .seconds(onControls ? 3600 : 2.4); if !awake { withAnimation(Look.quick) { awake = true } }
        if resting == nil || resting!.isCancelled { resting = Task { while !Task.isCancelled {
            try? await Task.sleep(until: restAt, clock: .continuous); if Task.isCancelled { return }
            if .now >= restAt { if info || trouble != nil || NSWorkspace.shared.isVoiceOverEnabled { restAt = .now + .seconds(2.4) } else { withAnimation(.easeOut(duration: 0.3)) { awake = false }; NSCursor.setHiddenUntilMouseMoves(true); resting = nil; return } }
        } } }
    }
}

/// The photo itself. Three layers stand side by side: this photo and its neighbours, already drawn, so a step only moves them.
/// Movement is given to the window server, so nothing here is worked out again for each frame.
final class PhotoStage: NSView {
    struct Shot { let id: String, image: PhotoSheet?, sharp: Bool, plate: NSColor }
    @MainActor private final class Slot {
        let layer = CALayer(); private(set) lazy var glide = Glide(layer); var id = "", image: PhotoSheet?, sharp = false, shape = 1.5
        init() { layer.contentsGravity = .resizeAspectFill; layer.masksToBounds = true; layer.minificationFilter = .trilinear; layer.allowsEdgeAntialiasing = false }
        func set(_ s: Shot?) { id = s?.id ?? ""; layer.isHidden = s == nil; layer.contents = nil; image = nil; sharp = false; shape = 1.5; layer.backgroundColor = s?.plate.cgColor; if let i = s?.image { put(i, s!.sharp) } }
        func put(_ i: PhotoSheet, _ s: Bool) { shape = i.shape; layer.contents = i.face; image = i; sharp = s; layer.backgroundColor = nil }
    }
    private var before = Slot(), now = Slot(), after = Slot()
    private let wall = CALayer(), gap: CGFloat = 40
    private(set) var zoom: CGFloat = 1
    private var at = CGPoint.zero, slide: CGFloat = 0, last = CGSize.zero
    var still = false
    var step: (Int) -> Void = { _ in }, leave: () -> Void = {}, deep: () -> Void = {}, resized: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true; layer?.masksToBounds = true
        for l in [wall, before.layer, after.layer, now.layer] { layer?.addSublayer(l) }
        paint()
    }
    required init?(coder: NSCoder) { nil }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); paint() }
    /// Black in the dark, the window's own colour in the light.
    private func paint() { effectiveAppearance.performAsCurrentDrawingAppearance { quietly { wall.backgroundColor = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .black : NSColor.windowBackgroundColor.cgColor } } }
    private func quietly(_ f: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); f(); CATransaction.commit() }
    /// The window in real pixels, in small steps so that a slight change of size costs nothing. A photo is unpacked to fit into it and no larger.
    var pixels: CGSize { if bounds.width < 2 { return CGSize(width: 2560, height: 1700) }; let k = window?.backingScaleFactor ?? 2; return CGSize(width: ceil(bounds.width * k / 64) * 64, height: ceil(bounds.height * k / 64) * 64) }

    // MARK: Showing

    func show(_ a: Shot?, _ b: Shot, _ c: Shot?, by d: Int) {
        // How far the photo is from its place, and how fast it goes: under the fingers, or still on its way from the last step.
        let off = zoom == 1 && !gone ? now.glide.frame.midX - bounds.midX : 0, speed = push ?? now.glide.speed
        var spare = [before, now, after]
        func slot(_ s: Shot?) -> Slot? { if let s, let n = spare.firstIndex(where: { $0.id == s.id }) { return spare.remove(at: n) }; return nil }
        // The photo itself first, then its neighbours, each in the layer it already has.
        let mine = slot(b), left = slot(a), right = slot(c)
        quietly {
            @MainActor func fill(_ s: Shot?) -> Slot { let x = spare.removeLast(); x.set(s); return x }
            now = mine ?? fill(b); before = left ?? fill(a); after = right ?? fill(c)
            // This also lets go of a photo unpacked whole for zooming.
            for (x, s) in [(now, b as Shot?), (before, a), (after, c)] { if let s, let i = s.image, s.sharp, x.image !== i { x.put(i, true) } }
        }
        zoom = 1; at = .zero; now.layer.zPosition = 1; before.layer.zPosition = 0; after.layer.zPosition = 0
        // A step out of a movement carries on from there with its speed; a step by key is simply there.
        slide = abs(off) > 1 && d != 0 ? off + CGFloat(d) * (bounds.width + gap) : 0; place()
        if slide != 0 { slide = 0; place(moving: true, push: speed) }
        window?.invalidateCursorRects(for: self)
    }
    func put(_ id: String, _ i: PhotoSheet, sharp: Bool) {
        guard let s = [now, before, after].first(where: { $0.id == id }), sharp || !s.sharp else { return }
        if s === now { let f = CATransition(); f.type = .fade; f.duration = 0.14; s.layer.add(f, forKey: "sharper") }
        let was = s.shape; quietly { s.put(i, sharp) }
        // The small picture can be a hair wider or narrower than the photo. The frame follows on the spring it is on, so nothing jumps.
        if abs(was - s.shape) > 0.0005, !gone { place(moving: s === now) }
    }

    /// Nothing will come for this one, so its waiting plate goes.
    func bare(_ id: String) { for s in [now, before, after] where s.id == id && s.image == nil { s.layer.backgroundColor = nil } }

    // MARK: Placing

    private func fit(_ shape: Double) -> CGSize { let w = bounds.width, h = bounds.height; return w / h > shape ? CGSize(width: h * shape, height: h) : CGSize(width: w, height: w / shape) }
    private func box(_ s: Slot, _ x: CGFloat, _ z: CGFloat = 1, _ o: CGPoint = .zero) -> CGRect { let f = fit(s.shape); return CGRect(x: bounds.midX + x + o.x - f.width * z / 2, y: bounds.midY + o.y - f.height * z / 2, width: f.width * z, height: f.height * z) }
    private func place(moving: Bool = false, push: CGFloat? = nil) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let far = bounds.width + gap
        quietly { wall.frame = bounds }
        for (s, r) in [(before, box(before, slide - far)), (after, box(after, slide + far)), (now, box(now, slide, zoom, at))] { if moving, !still { s.glide.go(to: r, push: push, time: 0.27) } else { s.glide.set(r) } }
    }
    override func layout() {
        super.layout(); guard bounds.width > 1, bounds.size != last else { return }
        let first = last == .zero; last = bounds.size
        if first, let g = waiting { waiting = nil; enter(from: g.from) } else { place(); if !first { resized() } }
    }
    private var waiting: (from: CGRect?, Void)?
    /// From the window's top-down measure to this view's bottom-up one. A photo scrolled out of sight has no place to grow from.
    private func seen(_ r: CGRect?) -> CGRect? { r.map { CGRect(x: $0.minX, y: bounds.height - $0.maxY, width: $0.width, height: $0.height) }.flatMap { $0.width > 1 && $0.intersects(bounds.insetBy(dx: 0, dy: 40)) ? $0 : nil } }
    /// The small picture already on the page grows into place. `back`: it was on its way out, and turns round where it is.
    func enter(from r: CGRect?, back: Bool = false) {
        guard bounds.width > 1 else { waiting = (r, ()); return }
        gone = false; last = bounds.size; quietly { for s in [before, after] { s.layer.isHidden = s.id.isEmpty } }
        if back { place(moving: true); wall.fade(to: 1); now.layer.fade(to: 1, 0.14); return }
        place(); wall.fade(to: 1, from: 0)
        if !still, let r = seen(r) { now.glide.go(to: now.layer.frame, from: r, time: 0.3); now.layer.opacity = 1 } else { now.layer.fade(to: 1, 0.14, from: 0) }
    }
    func exit(to r: CGRect?) {
        gone = true; quietly { before.layer.isHidden = true; after.layer.isHidden = true }; wall.fade(to: 0)
        if !still, let r = seen(r) { now.glide.go(to: r, time: 0.27) } else { now.layer.fade(to: 0, 0.14) }
    }
    private(set) var gone = false                         // on its way out: the page behind can be used already
    override func hitTest(_ p: NSPoint) -> NSView? { gone ? nil : super.hitTest(p) }

    // MARK: Zooming and moving

    /// `p` is the point that stays where it is, under the pointer or between the fingers.
    func zoom(to z: CGFloat, about p: CGPoint? = nil, moving: Bool) {
        let p = p ?? CGPoint(x: bounds.midX, y: bounds.midY), k = z / zoom, was = zoom
        at = CGPoint(x: (p.x - bounds.midX) * (1 - k) + at.x * k, y: (p.y - bounds.midY) * (1 - k) + at.y * k); zoom = z
        if z >= 1 { hold() }; place(moving: moving)
        // Pinched small, the photo lets the page behind show through; letting go there takes it back to its tile.
        if z < 1 { quietly { wall.opacity = Float(max(0, 1 - (1 - z) * 1.6)) } } else if wall.opacity < 1 { wall.fade(to: 1) }
        if z > 1, was <= 1 { deep() }; if (z > 1) != (was > 1) { window?.invalidateCursorRects(for: self) }
    }
    /// The photo's edge never comes further in than the window's.
    private func hold() { let f = fit(now.shape), x = max(0, (f.width * zoom - bounds.width) / 2), y = max(0, (f.height * zoom - bounds.height) / 2); at = CGPoint(x: min(x, max(-x, at.x)), y: min(y, max(-y, at.y))) }
    /// Double click goes to the photo's true size, or two and a half times when that is hardly bigger or not known.
    private func toggle(_ p: CGPoint) {
        if zoom > 1 { zoom(to: 1, moving: true); return }
        let real = now.sharp ? CGFloat(PhotoStore.shared.facts(id: now.id)?.width ?? 0) / max(1, fit(now.shape).width * (window?.backingScaleFactor ?? 2)) : 0
        zoom(to: real > 1.6 ? min(real, 5) : 2.5, about: p, moving: true)
    }
    func nudge(_ k: CGFloat) { zoom(to: min(10, max(1, zoom * k)), moving: true) }
    private func pan(_ dx: CGFloat, _ dy: CGFloat) { at.x += dx; at.y += dy; hold(); place() }
    private func drag(_ dx: CGFloat) { if slide == 0 { slide = now.glide.frame.midX - bounds.midX }; slide += (before.id.isEmpty && slide + dx > 0) || (after.id.isEmpty && slide + dx < 0) ? dx * 0.3 : dx; place() }
    /// Letting go: the photo keeps the speed of the fingers, to the next one or back.
    private func drop() {
        push = speed; defer { push = nil; speed = 0 }; let far = slide + speed * 0.1
        if far < -bounds.width * 0.22, !after.id.isEmpty { step(1) } else if far > bounds.width * 0.22, !before.id.isEmpty { step(-1) }
        if slide != 0 { slide = 0; place(moving: true, push: speed) }
    }
    /// Points a second, evened out over the last few events.
    private func moved(_ d: CGFloat, _ e: NSEvent) { let dt = min(0.05, max(0.004, e.timestamp - heard)); heard = e.timestamp; speed = speed * 0.4 + d / dt * 0.6; drag(d) }
    private func spot(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
    override func resetCursorRects() { if zoom > 1 { addCursorRect(bounds, cursor: .openHand) } }
    override func mouseDown(with e: NSEvent) { if e.clickCount == 2 { toggle(spot(e)) } }
    private var speed: CGFloat = 0, push: CGFloat?, heard = 0.0, sideways: Bool?
    override func mouseDragged(with e: NSEvent) { if zoom > 1 { pan(e.deltaX, -e.deltaY) } else { moved(e.deltaX, e) } }
    override func mouseUp(with e: NSEvent) { if e.timestamp - heard > 0.08 { speed = 0 }; if slide != 0 { drop() } }
    override func smartMagnify(with e: NSEvent) { toggle(spot(e)) }
    override func magnify(with e: NSEvent) {
        let z = zoom * (1 + e.magnification)
        if e.phase == .ended || e.phase == .cancelled { if zoom < 0.76 { leave() } else if zoom < 1 { zoom(to: 1, moving: true) } }
        else { zoom(to: min(10, max(0.5, z)), about: spot(e), moving: false) }
    }
    override func scrollWheel(with e: NSEvent) {
        // A wheel, or a trackpad with Command or Option held, zooms where the pointer is.
        if !e.hasPreciseScrollingDeltas || !e.modifierFlags.intersection([.command, .option]).isEmpty {
            let d = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY * 0.01 : e.scrollingDeltaY * 0.12
            if d != 0 { zoom(to: min(10, max(1, zoom * exp(d))), about: spot(e), moving: !e.hasPreciseScrollingDeltas) }; return
        }
        if zoom > 1 { pan(e.scrollingDeltaX, -e.scrollingDeltaY); return }
        // Two fingers sideways move to the next photo. What the trackpad sends after the fingers have left is not for the photo after it.
        if e.phase == .began { sideways = nil; speed = 0 }
        if e.phase == .changed {
            if sideways == nil, abs(e.scrollingDeltaX) + abs(e.scrollingDeltaY) > 1 { sideways = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) }
            if sideways == true { moved(e.scrollingDeltaX, e) }
        }
        if e.phase == .ended || e.phase == .cancelled { if e.timestamp - heard > 0.08 { speed = 0 }; if sideways == true { drop() }; sideways = nil }
    }
}
struct PhotoStageView: NSViewRepresentable {
    let stage: PhotoStage
    func makeNSView(context: Context) -> PhotoStage { stage }
    func updateNSView(_ v: PhotoStage, context: Context) {}
}
