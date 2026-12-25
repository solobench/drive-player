import SwiftUI
import AppKit

/// The small pictures of photos, in the form the screen uses. A plain picture is copied once more for the screen, which on a long wall
/// took as much memory as the pictures themselves.
@MainActor final class PhotoTiles {
    static let shared = PhotoTiles()
    struct Tile: Sendable { let sheet: PhotoSheet, tone: SIMD3<Double>? }
    private final class Read { let item: Item, key: String; var asked: [ObjectIdentifier: (PhotoSheet?) -> Void] = [:], started = false; init(_ i: Item, _ k: String) { item = i; key = k } }
    private let cache: NSCache<NSString, PhotoSheet> = { let c = NSCache<NSString, PhotoSheet>(); c.totalCostLimit = 64_000_000; return c }()
    private var reads: [String: Read] = [:], queue: [Read] = [], ahead: [Item] = [], active = 0, last = 0
    private static let readers = 4
    /// A picture made again is another picture, so an old one can never stand in for it.
    private static func key(_ i: Item) -> String { "\(i.id) \(i.picture)" }
    func cached(_ i: Item) -> PhotoSheet? { cache.object(forKey: Self.key(i) as NSString) }
    /// Read away from the main thread, what was asked for last first. `who` can take the question back.
    func load(_ i: Item, for who: AnyObject, _ done: @escaping (PhotoSheet?) -> Void) {
        let k = Self.key(i), r = reads[k] ?? Read(i, k); r.asked[ObjectIdentifier(who)] = done; reads[k] = r
        if !r.started { queue.removeAll { $0 === r }; queue.append(r) }; next()
    }
    func load(_ i: Item) async -> PhotoSheet? { if let m = cached(i) { return m }; let who = NSObject(); return await withCheckedContinuation { c in load(i, for: who) { _ = who; c.resume(returning: $0) } } }
    func drop(_ i: Item, for who: AnyObject) {
        guard let r = reads[Self.key(i)] else { return }; r.asked[ObjectIdentifier(who)] = nil
        if r.asked.isEmpty, !r.started { queue.removeAll { $0 === r }; reads[r.key] = nil }
    }
    /// The photos that follow in the direction of scrolling are read before they come into view.
    func look(past row: [Item]) {
        let all = Model.shared.flat; guard let i = row.first, !all.isEmpty else { return }
        let near = max(0, min(last, all.count) - 120)..<min(all.count, last + 120)
        guard let at = all[near].firstIndex(where: { $0 === i }) ?? all.firstIndex(where: { $0 === i }) else { return }
        let down = at >= last, from = down ? at + row.count : at - 1; last = at
        ahead = (0..<18).compactMap { let k = down ? from + $0 : from - $0; return all.indices.contains(k) && all[k].kind == .picture ? all[k] : nil }.reversed(); next()
    }
    private func next() {
        while active < Self.readers {
            if let r = queue.popLast() { read(r); continue }
            // One reader stays free for what the next turn of the wheel brings.
            guard active < Self.readers - 1, let i = ahead.popLast() else { return }
            let k = Self.key(i); if cached(i) == nil, reads[k] == nil { let r = Read(i, k); reads[k] = r; read(r) }
        }
    }
    private func read(_ r: Read) {
        r.started = true; active += 1; let u = r.item.thumbFile
        Task {
            let t = await Task.detached(priority: .userInitiated) { () -> Tile? in
                guard let s = CGImageSourceCreateWithURL(u as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), let i = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 640] as CFDictionary) else { return nil }
                return PhotoSheet(i).map { Tile(sheet: $0, tone: PhotoTones.mean(i)) }
            }.value
            if let t { cache.setObject(t.sheet, forKey: r.key as NSString, cost: t.sheet.width * t.sheet.height * 4); if let c = t.tone { PhotoTones.shared.learn(r.item, c) } }
            active -= 1; reads[r.key] = nil; r.asked.values.forEach { $0(t?.sheet) }; next()
        }
    }
}

/// Draws photos and nothing else, one layer for each: a strip of eleven costs one view.
final class PhotoFaces: NSView {
    private final class Spot { let item: Item, layer = CALayer(); var version = -1, asked = 0.0; init(_ i: Item) { item = i } }
    private var spots: [Spot] = [], bare = false, at: (CGSize) -> [CGRect] = { _ in [] }, big: Int?, ring = CALayer(), halo = CALayer(), chosen: Int?
    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); paint() }
    override func viewDidMoveToWindow() { if window == nil { for s in spots { leave(s) } } else { fill() } }
    /// `box` gives every photo its place for a size; `big` is the one worth a better picture.
    func show(_ items: [Item], hidden h: Bool, big b: Int?, chosen c: Int?, box: @escaping (CGSize) -> [CGRect]) {
        wantsLayer = true; at = box; big = b
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if spots.map(\.item.id) != items.map(\.id) {
            for s in spots { leave(s); s.layer.removeFromSuperlayer() }
            spots = items.map(Spot.init); for s in spots { s.layer.contentsGravity = .resizeAspectFill; s.layer.masksToBounds = true; s.layer.minificationFilter = .trilinear; layer?.addSublayer(s.layer) }; needsLayout = true
        }
        if h != bare { bare = h; for s in spots { s.layer.contents = nil; s.version = -1 } }
        CATransaction.commit()
        fill(); if c != chosen { choose(c) }
    }
    private func fill() {
        guard window != nil else { return }; paint(); guard !bare else { return }
        for (k, s) in spots.enumerated() where s.version != s.item.picture {
            let again = s.version >= 0; s.version = s.item.picture; s.asked = CACurrentMediaTime()
            if let m = PhotoTiles.shared.cached(s.item) { put(m, s, k) } else { PhotoTiles.shared.load(s.item, for: s) { [weak self, weak s] m in guard let self, let s, spots.indices.contains(k), spots[k] === s else { return }; if let m { put(m, s, k, soft: again) } else if !s.item.lost { Pictures.shared.appeared(s.item) } } }
        }
    }
    private func put(_ m: PhotoSheet, _ s: Spot, _ k: Int, soft: Bool = false) {
        guard !bare else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true); s.layer.contents = m.face; s.layer.backgroundColor = nil; CATransaction.commit()
        // Only a photo that kept the eye waiting fades in, so scrolling back is quiet.
        if soft || CACurrentMediaTime() - s.asked > 0.06 { let f = CATransition(); f.type = .fade; f.duration = 0.2; s.layer.add(f, forKey: "here") }
        if k == big, max(m.width, m.height) < 320 { PhotoStore.shared.sharpen(s.item) }
    }
    private func leave(_ s: Spot) { PhotoTiles.shared.drop(s.item, for: s); Pictures.shared.disappeared(s.item); PhotoStore.shared.unsharpen(s.item); if s.layer.contents == nil { s.version = -1 } }
    /// Until a photo is here, a flat plate in the colour it is likely to have.
    private func paint() { effectiveAppearance.performAsCurrentDrawingAppearance {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for s in spots where s.layer.contents == nil { s.layer.backgroundColor = NSColor(PhotoTones.shared.plate(s.item)).cgColor }
        ring.borderColor = NSColor.controlAccentColor.cgColor; halo.borderColor = NSColor.windowBackgroundColor.cgColor; CATransaction.commit()
    } }
    /// The ring is drawn inside, because the next photo is only a sliver away.
    private func choose(_ c: Int?) {
        chosen = c
        if c != nil, ring.superlayer == nil { ring.borderWidth = 3.5; halo.borderWidth = 5.5; halo.zPosition = 1; halo.opacity = 0; halo.addSublayer(ring); layer?.addSublayer(halo) }
        if c != nil { place() }; if halo.superlayer != nil { halo.fade(to: c == nil ? 0 : 1, 0.15) }
    }
    override func layout() { super.layout(); place() }
    private func place() {
        guard bounds.width > 1 else { return }; let r = at(bounds.size)
        CATransaction.begin(); CATransaction.setDisableActions(true); for (s, b) in zip(spots, r) where s.layer.frame != b { s.layer.frame = b }
        if let c = chosen, r.indices.contains(c), halo.superlayer != nil { halo.frame = r[c]; ring.frame = halo.bounds }; CATransaction.commit()
    }
}
/// One photo on its own, where it is not part of a wall.
struct PhotoArt: NSViewRepresentable {
    let item: Item; var big = false
    func makeNSView(context: Context) -> PhotoFaces { PhotoFaces() }
    func updateNSView(_ v: PhotoFaces, context: Context) { _ = item.picture; v.show([item], hidden: Model.shared.picturesHidden, big: big ? 0 : nil, chosen: nil) { [CGRect(origin: .zero, size: $0)] } }
}

/// Where each photo stands in the window, so the viewer can grow out of it and shrink back into it.
@MainActor enum PhotoPlaces {
    /// Held by a strip of the wall and only looked at from here, so a strip that leaves cannot wipe out the one that has just taken its place.
    final class Mark { var g: GeometryProxy?, row: PhotoRow? }
    private static let at = NSMapTable<NSString, Mark>.strongToWeakObjects()
    static func put(_ r: PhotoRow, _ m: Mark, _ g: GeometryProxy) { m.g = g; m.row = r; for i in r.items { at.setObject(m, forKey: i.id as NSString) } }
    static func frame(_ id: String) -> CGRect? {
        guard let m = at.object(forKey: id as NSString), let r = m.row, let k = r.items.firstIndex(where: { $0.id == id }), let all = m.g?.frame(in: .global), all.width > 1 else { return nil }
        return Mosaic(shape: r.shape, across: r.across).box(k, all.width).offsetBy(dx: all.minX, dy: all.minY)
    }
}

/// A photo standing alone among other results.
struct PhotoTile: View {
    let item: Item; let selected: Bool; var big = false
    var body: some View { PhotoStrip(row: PhotoRow(id: item.id, items: [item], shape: .plain, across: 1), alone: selected) }
}

/// One strip of the wall: a row of squares, or two rows with one photo four times the size at one end.
struct PhotoRow: Identifiable {
    enum Shape { case plain, left, right }
    let id: String, items: [Item], shape: Shape, across: Int
    /// What stands where, for the arrow keys. The big photo is in four of the places.
    var lines: [[String]] {
        let ids = items.map(\.id); if shape == .plain { return [ids] }
        let n = across - 2, big = shape == .left ? ids[0] : ids[n], small = shape == .left ? Array(ids.dropFirst()) : ids.enumerated().filter { $0.offset != n }.map(\.element)
        return [Array(small[..<n]), Array(small[n...])].map { shape == .left ? [big, big] + $0 : $0 + [big, big] }
    }
}

/// The wall itself: `PhotoWall.rows` cuts a list into strips for a lazy page, and `PhotoStrip` draws one of them.
@MainActor enum PhotoWall {
    nonisolated static let gap: CGFloat = 2
    /// Nothing here depends on the shapes of the photos, which are not known until they arrive, so the wall never moves while it fills.
    static func rows(_ l: [Item], across n: Int) -> [PhotoRow] {
        var out: [PhotoRow] = [], k = 0
        while k < l.count {
            let block = 2 * n - 3, big = out.count % 2 == 0 && n > 3 && l.count - k >= block, count = big ? block : min(n, l.count - k)
            out.append(PhotoRow(id: "photos \(k)", items: Array(l[k..<k + count]), shape: !big ? .plain : out.count % 4 == 0 ? .left : .right, across: n)); k += count
        }
        return out
    }
}
/// The whole strip is one drawing. The pointer is looked up in it, so a page of photos carries a handful of views and not seven for each photo.
struct PhotoStrip: View {
    let row: PhotoRow; var alone: Bool?
    @State private var mark = PhotoPlaces.Mark()
    @State private var near: Int?
    @State private var late = false                       // only after a long wait does a plate say that there may be no picture
    private var shape: Mosaic { Mosaic(shape: row.shape, across: row.across) }
    /// The photo under the pointer at this moment. The last one it moved over can be another, when the page was scrolled under it.
    private var pointed: Int? {
        guard let g = mark.g, let w = NSApp.mainWindow, let v = w.contentView else { return nil }
        let all = g.frame(in: .global), p = w.mouseLocationOutsideOfEventStream; return shape.at(CGPoint(x: p.x - all.minX, y: v.bounds.height - p.y - all.minY), all.width, row.items.count)
    }
    var body: some View {
        let l = row.items, m = Model.shared, on = alone.map { $0 ? 0 : nil } ?? m.selection.flatMap { s in l.firstIndex { $0.id == s } }, hidden = m.picturesHidden, over = near.flatMap { l.indices.contains($0) ? $0 : nil }
        shape {
            PhotoWallArt(row: row, shape: shape, hidden: hidden, chosen: on)
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .topLeading) {
                    Color.clear.onAppear { PhotoPlaces.put(row, mark, g) }.onDisappear { mark.g = nil }.onChange(of: l.map(\.id)) { PhotoPlaces.put(row, mark, g) }
                    if let k = over, k != on { let b = shape.box(k, w); Rectangle().strokeBorder(.white.opacity(0.45), lineWidth: 1.5).frame(width: b.width, height: b.height).offset(x: b.minX, y: b.minY).id(k).transition(.opacity) }
                    ForEach(Array(l.enumerated()).filter { $0.element.lost || hidden || (late && $0.element.picture == 0 && PhotoTiles.shared.cached($0.element) == nil) }, id: \.element.id) { k, i in
                        let b = shape.box(k, w); Image(systemName: i.lost ? "icloud.slash" : "photo").font(.system(size: 15)).foregroundStyle(.secondary).frame(width: b.width, height: b.height).offset(x: b.minX, y: b.minY).allowsHitTesting(false)
                    }
                }.contentShape(.rect)
                .gesture(SpatialTapGesture().onEnded { t in guard let k = shape.at(t.location, w, l.count) else { return }; m.selection = l[k].id; if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { PlayerWindow.play(l[k]) } })
                .overlay(alignment: .topLeading) { ForEach(Array(l.enumerated()).filter { $0.element.user.favourite || $0.offset == over }, id: \.element.id) { k, i in let b = shape.box(k, w); PhotoHeart(item: i).offset(x: b.minX, y: b.maxY - 34).transition(.opacity) } }
                .onContinuousHover { p in var k: Int?; if case .active(let q) = p { k = shape.at(q, w, l.count) }; if k != near { withAnimation(.easeOut(duration: 0.15)) { near = k } } }
            }
        }
        .contextMenu { if let k = pointed ?? over { ItemMenu(item: l[k]) } }.help(over.map { l[$0].lost ? "Google Drive can’t find this photo" : l[$0].file } ?? "")
        .task { try? await Task.sleep(for: .seconds(20)); if !Task.isCancelled { late = true } }
        .accessibilityElement(children: .contain).accessibilityChildren {
            ForEach(Array(l.enumerated()), id: \.element.id) { k, i in
                Rectangle().accessibilityElement().accessibilityLabel(i.file + (i.user.favourite ? ", favourite" : "") + (i.lost ? ", can’t be reached" : ""))
                    .accessibilityAddTraits(k == on ? [.isButton, .isSelected] : .isButton).accessibilityAction { PlayerWindow.play(i) }.accessibilityAction(named: "Favourite") { PhotoHeart.like(i) }
            }
        }
    }
}
private struct PhotoWallArt: NSViewRepresentable {
    let row: PhotoRow, shape: Mosaic, hidden: Bool, chosen: Int?
    func makeNSView(context: Context) -> PhotoFaces { PhotoTiles.shared.look(past: row.items); return PhotoFaces() }
    func updateNSView(_ v: PhotoFaces, context: Context) {
        for i in row.items { _ = i.picture }; let n = row.items.count, s = shape
        v.show(row.items, hidden: hidden, big: row.shape == .left ? 0 : row.shape == .right ? row.across - 2 : nil, chosen: chosen) { z in (0..<n).map { s.box($0, z.width) } }
    }
}
private struct PhotoHeart: View {
    let item: Item
    var body: some View {
        Button { Self.like(item) } label: { Image(systemName: item.user.favourite ? "heart.fill" : "heart").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).shadow(color: .black.opacity(0.55), radius: 2.5).padding(9).contentShape(.rect) }
            .buttonStyle(.plain).help(item.user.favourite ? "Remove from Favourites" : "Add to Favourites").accessibilityHidden(true)
    }
    static func like(_ i: Item) { Model.shared.change(i, "Favourite") { $0.favourite.toggle() } }
}

private struct Mosaic: Layout {
    let shape: PhotoRow.Shape, across: Int
    private func side(_ w: CGFloat) -> CGFloat { (w - PhotoWall.gap * CGFloat(across - 1)) / CGFloat(across) }
    func sizeThatFits(proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { let w = p.width ?? 600, s = side(w); return CGSize(width: w, height: shape == .plain ? s : s * 2 + PhotoWall.gap) }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for v in subviews { v.place(at: b.origin, proposal: ProposedViewSize(b.size)) }
    }
    /// The photo at a point, if there is one.
    func at(_ p: CGPoint, _ w: CGFloat, _ count: Int) -> Int? { (0..<count).first { box($0, w).contains(p) } }
    /// Where photo `k` stands in a strip this wide.
    func box(_ k: Int, _ w: CGFloat) -> CGRect {
        let s = side(w), step = s + PhotoWall.gap, n = across - 2; var column = k, line = 0, size = s
        if shape == .left { if k == 0 { size = s + step } else { column = 2 + (k - 1) % n; line = (k - 1) / n } }
        if shape == .right { if k == n { size = s + step } else { let j = k > n ? k - 1 : k; column = j % n; line = j / n } }
        return CGRect(x: CGFloat(column) * step, y: CGFloat(line) * step, width: size, height: size)
    }
}

/// Pinching a page of pictures makes them bigger or smaller, a step at a time.
struct PhotoPinch: ViewModifier {
    @State private var last = 1.0
    func body(content: Content) -> some View {
        content.simultaneousGesture(MagnifyGesture(minimumScaleDelta: 0.05).onChanged { g in
            let k = g.magnification / last; guard k > 1.16 || k < 0.86 else { return }
            last = g.magnification; withAnimation(Look.spring) { Model.shared.resize(k > 1 ? 40 : -40) }
        }.onEnded { _ in last = 1 })
    }
}
