import SwiftUI
import AppKit

/// The grid that folders and documents share, so their names line up and the arrow keys can count columns.
/// Four across in a 1300 pt window, like the video cards.
enum TileGrid {
    static let minimum: CGFloat = 200, maximum: CGFloat = 300, spacing: CGFloat = 24, rows: CGFloat = 28
    static let columns = [GridItem(.adaptive(minimum: minimum, maximum: maximum), spacing: spacing, alignment: .top)]
    static func across(_ width: CGFloat) -> Int { max(1, Int((width + spacing) / (minimum + spacing))) }
}

/// Up to three things inside a folder whose pictures stand for it, how many photos lie directly in it and how many sounds lie anywhere in it.
struct CoverPick { let items: [Item]; let photos: Int; var sounds = 0 }

/// The finished front of a folder and the colour it takes from it, drawn once. `missing` are the pictures still to be made.
final class CoverArt { let image: CGImage?, tint: Color?, missing: [Item]; init(_ i: CGImage?, _ t: Color?, _ m: [Item]) { image = i; tint = t; missing = m } }

/// What a folder holds, told apart at a glance: a series shows a TV, a season its number, a film is not a folder at all.
enum FolderKind: Equatable {
    case plain, series, season(Int)
    private static func season(_ name: String) -> Int? {
        name.firstMatch(of: #/(?i)^\s*(?:season|series|saison|staffel|s)[\s._-]*0*(\d{1,2})\b/#).flatMap { Int($0.1) }
    }
    private static func episodic(_ items: [Item]) -> Bool { !items.isEmpty && items.allSatisfy { $0.detail?.firstMatch(of: #/^S\d+E\d+/#) != nil } }
    @MainActor static func of(_ f: FolderCard, _ items: [Item]) -> FolderKind {
        if let n = season(f.name) { return .season(n) }
        let eps = episodic(items)
        if eps, f.here > 0, f.folders == 0 { return .season(items[0].detail.flatMap { $0.firstMatch(of: #/^S(\d+)/#).flatMap { Int($0.1) } } ?? 1) }
        if eps, f.here == 0, f.folders > 0 { return .series }
        // A folder whose subfolders are all seasons; the tree is walked down the path, so no list is searched twice.
        var list = Model.shared.folders, prefix = "", node: FolderNode?
        for part in f.path.split(separator: "/") {
            prefix += (prefix.isEmpty ? "" : "/") + part
            guard let n = list.first(where: { $0.path == prefix }) else { return .plain }
            node = n; list = n.kids
        }
        guard let kids = node?.kids, !kids.isEmpty, kids.allSatisfy({ season($0.name) != nil || $0.videos == 0 }), kids.contains(where: { season($0.name) != nil }) else { return .plain }
        return .series
    }
}

/// Chooses folder covers for the whole library in one pass, away from the main thread, whenever the library changes.
@MainActor @Observable final class Covers {
    static let shared = Covers()
    private(set) var picks: [String: CoverPick] = [:]
    private(set) var ready = false
    @ObservationIgnored private var seen: [Item] = []
    @ObservationIgnored private var hidden = -1
    @ObservationIgnored private var work: Task<Void, Never>?
    // A cover is about 0.8 MB and counts twice, because the screen keeps a copy of its own as long as this one lives: 64 MB is forty, some three screens.
    @ObservationIgnored private let cache: NSCache<NSString, CoverArt> = { let c = NSCache<NSString, CoverArt>(); c.totalCostLimit = 64_000_000; return c }()

    init() { watch() }
    private func watch() {
        let m = Model.shared
        let (files, h) = withObservationTracking { (m.files, m.counts[.hidden] ?? 0) } onChange: { Task { @MainActor in Covers.shared.watch() } }
        // Every page change touches the counts, so only a new list or a newly hidden video counts as a change. Keeping
        // the old list alive means a new one can never sit at the same address.
        func place(_ a: [Item]) -> UnsafePointer<Item>? { a.withUnsafeBufferPointer(\.baseAddress) }
        guard m.loaded || !files.isEmpty, place(files) != place(seen) || h != hidden else { return }
        seen = files; hidden = h
        work?.cancel()
        work = Task {
            // Nothing that walks the whole library runs on the main thread, not even the list of what is hidden.
            let new = await Task.detached(priority: .userInitiated) {
                Covers.choose(files, skip: Set(files.lazy.filter { $0.user.hidden || $0.lost }.map(\.id)), made: Set(((try? FileManager.default.contentsOfDirectory(atPath: Paths.thumbs.path)) ?? []).lazy.filter { $0.hasSuffix(".jpg") }.map { String($0.dropLast(4)) }))
            }.value
            if !Task.isCancelled { picks = new; ready = true }
        }
    }

    /// Videos stand for a folder before photos do, pictures already on this Mac before ones that must be made, large
    /// before small. Each subfolder gives one before any gives two, so a folder of trips shows different trips.
    nonisolated static func choose(_ files: [Item], skip: Set<String>, made: Set<String>) -> [String: CoverPick] {
        struct Pick { let item: Item, made: Bool; func beats(_ o: Pick) -> Bool { made != o.made ? made : item.size > o.item.size } }
        final class Node { let path: String, depth: Int; var kids: [Node] = [], here = 0, sounds = 0, count = [0, 0], best: [[Pick]] = [[], []]; init(_ p: String, _ d: Int) { path = p; depth = d } }
        let top = Node("", 0); var nodes = ["": top]
        func node(_ p: String) -> Node {
            if let n = nodes[p] { return n }
            let up = node(p.lastIndex(of: "/").map { String(p[..<$0]) } ?? ""), n = Node(p, up.depth + 1); nodes[p] = n; up.kids.append(n); return n
        }
        for i in files where (i.kind == .video || i.kind == .picture || i.kind == .audio) && !skip.contains(i.id) {
            let n = node(i.folder)
            if i.kind == .audio { n.sounds += 1; continue }
            let k = i.kind == .video ? 0 : 1, p = Pick(item: i, made: made.contains(i.id))
            n.count[k] += 1; if k == 1 { n.here += 1 }
            let at = n.best[k].firstIndex { p.beats($0) } ?? n.best[k].count
            if at < 3 { n.best[k].insert(p, at: at); if n.best[k].count > 3 { n.best[k].removeLast() } }
        }
        var out: [String: CoverPick] = [:]; out.reserveCapacity(nodes.count)
        for n in nodes.values.sorted(by: { $0.depth > $1.depth }) {
            for k in 0...1 where !n.kids.isEmpty {
                var list: [Pick] = []
                for turn in 0..<3 where list.count < 3 {
                    list += ((turn == 0 ? n.best[k] : []) + n.kids.compactMap { turn < $0.best[k].count ? $0.best[k][turn] : nil }).sorted { $0.beats($1) }.prefix(3 - list.count)
                }
                n.best[k] = list; n.count[k] += n.kids.reduce(0) { $0 + $1.count[k] }
            }
            n.sounds += n.kids.reduce(0) { $0 + $1.sounds }
            out[n.path] = CoverPick(items: n.best[n.count[0] > 0 ? 0 : 1].map(\.item), photos: n.here, sounds: n.sounds)
        }
        return out
    }

    nonisolated static func key(_ items: [Item]) -> String { items.map { "\($0.id)\($0.picture)" }.joined(separator: "|") }
    func cached(_ key: String) -> CoverArt? { cache.object(forKey: key as NSString) }
    /// One finished picture per folder, so scrolling draws one image per tile and never decodes twice.
    func art(_ items: [Item], _ key: String) async -> CoverArt {
        if let c = cached(key) { return c }
        var found: [CGImage?] = []
        for i in items { found.append(await Pictures.shared.load(i)?.cgImage(forProposedRect: nil, context: nil, hints: nil)) }
        let tints = items.map { Covers.calm($0.title) }, pictures = found
        let (image, tint) = await Task.detached(priority: .userInitiated) { Covers.compose(pictures, tints) }.value
        let a = CoverArt(image, tint.map { Color(nsColor: $0) }, zip(items, found).filter { $1 == nil }.map(\.0))
        cache.setObject(a, forKey: key as NSString, cost: image.map { $0.bytesPerRow * $0.height * 2 } ?? 100); return a
    }

    /// A quiet colour that always belongs to the same name.
    nonisolated static func calm(_ name: String) -> NSColor {
        let hues: [CGFloat] = [0.02, 0.07, 0.4, 0.46, 0.51, 0.55, 0.58, 0.61]
        return NSColor(hue: hues[name.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % hues.count], saturation: 0.42, brightness: 0.42, alpha: 1)
    }

    /// The front of the folder: one picture, two side by side, or a large one with two stacked beside it. 532 x 372 px is the
    /// folder's picture area at 2x. Also returns the picture's own colour, held to the middle, for the folder around it.
    nonisolated private static func compose(_ pictures: [CGImage?], _ tints: [NSColor]) -> (CGImage?, NSColor?) {
        guard pictures.contains(where: { $0 != nil }), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return (nil, nil) }
        let w: CGFloat = 532, h: CGFloat = 372, line: CGFloat = 4, info = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let c = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info) else { return (nil, nil) }
        let wide = (w * 0.64).rounded(), half = (w - line) / 2, low = (h - line) / 2, side = w - wide - line
        let cells: [CGRect] = switch pictures.count {
        case 1: [CGRect(x: 0, y: 0, width: w, height: h)]
        case 2: [CGRect(x: 0, y: 0, width: half, height: h), CGRect(x: half + line, y: 0, width: half, height: h)]
        default: [CGRect(x: 0, y: 0, width: wide, height: h), CGRect(x: wide + line, y: low + line, width: side, height: low), CGRect(x: wide + line, y: 0, width: side, height: low)]
        }
        c.interpolationQuality = .high
        for (n, r) in cells.enumerated() where n < pictures.count {
            c.saveGState(); c.clip(to: r)
            if let p = pictures[n] {
                let s = max(r.width / CGFloat(p.width), r.height / CGFloat(p.height)), pw = CGFloat(p.width) * s, ph = CGFloat(p.height) * s
                c.draw(p, in: CGRect(x: r.midX - pw / 2, y: r.midY - ph / 2, width: pw, height: ph))
            } else { c.setFillColor(tints[n].cgColor); c.fill(r) }
            c.restoreGState()
        }
        guard let image = c.makeImage() else { return (nil, nil) }
        var dot = [UInt8](repeating: 0, count: 4)
        dot.withUnsafeMutableBytes { b in if let one = CGContext(data: b.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space, bitmapInfo: info) { one.interpolationQuality = .medium; one.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1)) } }
        let mean = NSColor(srgbRed: CGFloat(dot[0]) / 255, green: CGFloat(dot[1]) / 255, blue: CGFloat(dot[2]) / 255, alpha: 1)
        return (image, NSColor(hue: mean.hueComponent, saturation: min(0.5, mean.saturationComponent), brightness: min(0.7, max(0.42, mean.brightnessComponent)), alpha: 1))
    }
}

/// The back of a folder: a sheet with a tab at the top left. Everything is in proportion to the width.
struct FolderShape: Shape {
    func path(in r: CGRect) -> Path {
        let t = r.width * 0.055, c = r.width * 0.075, end = r.minX + r.width * 0.4, s = r.width * 0.035
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY - c))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + c * 0.8)); p.addQuadCurve(to: CGPoint(x: r.minX + c * 0.8, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: end - s, y: r.minY)); p.addCurve(to: CGPoint(x: end + s + 2, y: r.minY + t), control1: CGPoint(x: end + s * 0.2, y: r.minY), control2: CGPoint(x: end - s * 0.2, y: r.minY + t))
        p.addLine(to: CGPoint(x: r.maxX - c, y: r.minY + t)); p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + t + c), control: CGPoint(x: r.maxX, y: r.minY + t))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c)); p.addQuadCurve(to: CGPoint(x: r.maxX - c, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + c, y: r.maxY)); p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - c), control: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath(); return p
    }
}

/// A folder: its outline and tab, with the pictures filling the front and a slim lip below, in a colour taken from them.
/// Without pictures it is the blue folder, with a symbol for what is inside.
struct FolderCover: View {
    /// Folder width to height.
    static let ratio: CGFloat = 1 / 0.78
    let items: [Item], selected: Bool
    var symbol: String?, kind = FolderKind.plain
    @State private var art: CoverArt?
    @State private var asked: [Item] = []
    @Environment(\.colorScheme) private var scheme
    private static let blue = Color(red: 0.25, green: 0.63, blue: 0.98)
    var body: some View {
        let key = Covers.key(items), a = art ?? Covers.shared.cached(key), dark = scheme == .dark, pictured = !items.isEmpty
        // Blue only when there is nothing to show; while the pictures are being made the folder waits in the colour it will have.
        let base = pictured ? a?.tint ?? Color(nsColor: .systemGray) : Self.blue
        let back = base.mix(with: .black, by: dark ? 0.34 : 0.22), top = base.mix(with: .white, by: dark ? 0.14 : 0.26)
        GeometryReader { g in
            let w = g.size.width, h = g.size.height, lip = w * 0.045, r = w * 0.075, rise = w * 0.035
            ZStack(alignment: .top) {
                Lifted(tab: w * 0.055)
                FolderShape().fill(back).shadow(color: .black.opacity(0.22), radius: w * 0.02, y: w * 0.01)
                if pictured {
                    let front = UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: r, bottomTrailingRadius: r, topTrailingRadius: r).fill(LinearGradient(colors: [top, base], startPoint: .top, endPoint: .bottom))
                    front.frame(height: h * 0.8).offset(y: h * 0.2)
                    SwiftUI.Group { if let i = a?.image { Image(decorative: i, scale: 2).resizable().scaledToFill().transition(.opacity) } else { Color(nsColor: .quaternarySystemFill) } }
                        .frame(width: w * 0.95, height: h - w * 0.07 - lip + rise).clipShape(.rect(cornerRadius: w * 0.05))
                        .overlay { RoundedRectangle(cornerRadius: w * 0.05).strokeBorder(.white.opacity(0.28), lineWidth: 1) }
                        .shadow(color: .black.opacity(0.25), radius: w * 0.015, y: w * 0.006).modifier(Rise(by: rise)).offset(y: w * 0.07)
                    // The lip again, in front: the pictures stand behind it and come up out of the folder.
                    front.overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.18)).frame(height: 1).padding(.bottom, lip - 1) }
                        .frame(height: h * 0.8).clipShape(Rectangle().offset(y: h * 0.8 - lip)).offset(y: h * 0.2)
                } else {
                    let panel = w * 0.42, front = UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: r, bottomTrailingRadius: r, topTrailingRadius: r)
                    front.fill(LinearGradient(colors: [top, base], startPoint: .top, endPoint: .bottom)).frame(height: panel).offset(y: h - panel)
                        .overlay { front.strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0)], startPoint: .top, endPoint: .center), lineWidth: 1.2).frame(height: panel).offset(y: h - panel) }
                    if let symbol { Image(systemName: symbol).font(.system(size: w * 0.2, weight: .medium)).foregroundStyle(.white.opacity(0.8)).shadow(color: .black.opacity(0.18), radius: 1, y: 1).offset(y: h - panel / 2 - w * 0.1) }
                }
            }
            .frame(width: w, height: h, alignment: .top)
            .overlay(alignment: .bottomTrailing) { badge(w).padding(.trailing, w * 0.07).padding(.bottom, w * 0.045 + (pictured ? lip : w * 0.02)) }
            .overlay { if selected { FolderShape().stroke(Color.accentColor, style: .init(lineWidth: 3, lineJoin: .round)).padding(-4).transition(.asymmetric(insertion: .identity, removal: .opacity)) } }
        }
        .aspectRatio(Self.ratio, contentMode: .fit)
        .task(id: key) {
            guard !items.isEmpty else { return }
            let had = Covers.shared.cached(key) != nil, new = await Covers.shared.art(items, key); guard !Task.isCancelled else { return }
            if had || Lift.scrolling { art = new } else { withAnimation(Look.quick) { art = new } }
            forget(); asked = new.missing
            for i in asked { Pictures.shared.appeared(i); Stories.shared.appeared(i) }
        }
        // The cache keeps the covers worth keeping; a folder scrolled away holds none.
        .onDisappear { art = nil; forget() }
    }
    /// The TV for a series or the number of a season, small on the corner of the picture.
    @ViewBuilder private func badge(_ w: CGFloat) -> some View {
        if kind != .plain {
            SwiftUI.Group {
                if case .season(let n) = kind { Text("S\(n)").font(.system(size: w * 0.07, weight: .bold, design: .rounded)) } else { Image(systemName: "tv").font(.system(size: w * 0.07, weight: .semibold)) }
            }.foregroundStyle(.white).padding(.horizontal, w * 0.03).padding(.vertical, w * 0.015).background(.black.opacity(0.4), in: .capsule)
        }
    }
    private func forget() { for i in asked { Pictures.shared.disappeared(i); Stories.shared.disappeared(i) }; asked = [] }
}

/// The soft shadow under a folder the pointer is on. It starts below the tab, where the folder is at its full width.
private struct Lifted: View {
    let tab: CGFloat
    @Environment(\.tileHover) private var hover
    var body: some View { if hover { Shadow(image: Shadow.lifted).padding(.top, tab).transition(.opacity) } }
}
/// The pictures of a folder come up a little while the pointer is on it.
private struct Rise: ViewModifier {
    let by: CGFloat
    @Environment(\.tileHover) private var hover
    @Environment(\.accessibilityReduceMotion) private var calm
    func body(content: Content) -> some View { content.offset(y: hover && !calm ? -by : 0) }
}

/// Lone films and real folders of one page, told apart. A folder with exactly one video is that film: it goes on the page
/// as the same large card the videos use, so a page of single films is a wall of cards and not a row of folder tabs.
enum FolderWall {
    static func split(_ cards: [FolderCard]) -> (folders: [FolderCard], films: [Item]) {
        (cards.filter { $0.film == nil }, cards.compactMap(\.film))
    }
}
