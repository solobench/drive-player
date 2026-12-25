import SwiftUI
import AppKit

/// What to show, one choice at a time.
enum Show: String, CaseIterable {
    case all = "All", unwatched = "Not Watched", short = "Short", medium = "Medium", long = "Long", uhd = "4K"
    @MainActor static var now: Show {
        get { let m = Model.shared; return m.onlyUnwatched ? .unwatched : m.only4K ? .uhd : m.lengths == .short ? .short : m.lengths == .medium ? .medium : m.lengths == .long ? .long : .all }
        set {
            // Each of these arranges the whole list again, so only what differs is touched.
            let m = Model.shared, l: Lengths = newValue == .short ? .short : newValue == .medium ? .medium : newValue == .long ? .long : .any
            if m.onlyUnwatched, newValue != .unwatched { m.onlyUnwatched = false }; if m.only4K, newValue != .uhd { m.only4K = false }
            if m.lengths != l { m.lengths = l }
            if newValue == .unwatched, !m.onlyUnwatched { m.onlyUnwatched = true }; if newValue == .uhd, !m.only4K { m.only4K = true }
        }
    }
    var help: String { switch self { case .all: "Every video"; case .unwatched: "Videos you haven’t started"; case .short: "Under 20 minutes"; case .medium: "20 minutes to an hour"; case .long: "Over an hour"; case .uhd: "The sharpest picture" } }
    func fits(_ i: Item) -> Bool {
        switch self {
        case .all: true
        case .unwatched: !i.user.finished && !i.inProgress
        case .short: i.info.duration > 0 && i.info.duration < 1200
        case .medium: i.info.duration >= 1200 && i.info.duration <= 3600
        case .long: i.info.duration > 3600
        case .uhd: i.is4K
        }
    }
    /// The choices that would change this page. Remembered while one is on, because the list then holds only its own videos.
    @MainActor private static var last: (choices: [Show], of: Int) = ([], 0), lastPlace: Place?
    @MainActor static func offered(_ videos: [Item]) -> (choices: [Show], of: Int) {
        guard now == .all else { return lastPlace == Model.shared.place && last.choices.contains(now) ? last : (allCases, 0) }
        let useful = videos.count < 8 ? [] : allCases.dropFirst().filter { s in videos.contains(where: s.fits) && !videos.allSatisfy(s.fits) }
        last = (useful.isEmpty ? [] : [.all] + useful, videos.count); lastPlace = Model.shared.place; return last
    }
}

/// What a page showed last. When another page opens, SwiftUI draws the page that is leaving once more, and it would then arrange and
/// draw everything on the new page a second time, only to be thrown away. A leaving page therefore keeps what it had.
@MainActor final class Held<T> {
    private struct Key: Equatable { let place: Place, searching: Bool }
    private static var now: Key { Key(place: Model.shared.place, searching: !Model.shared.query.isEmpty) }
    private var mine: Key?, value: T?
    /// Goes up with every new value, so a view can tell without looking that it was given the same one again.
    private(set) var turn = 0
    func callAsFunction(_ make: () -> T) -> T {
        let now = Self.now; if let value, now != mine { return value }
        let v = make(); mine = now; value = v; turn += 1; return v
    }
}

struct PageHead: View {
    private let model = Model.shared
    private struct Facts { let place: Place, name: String, query: String, here: Bool, line: String, any: Bool, show: Show, offer: (choices: [Show], of: Int), series: ShowPage?, wash: [Item] }
    @State private var held = Held<Facts>()
    private var facts: Facts {
        let searching = !model.query.isEmpty, (real, films) = searching ? (model.subfolders.filter { $0.film == nil }, []) : FolderWall.split(model.subfolders)
        let videos = model.flat.filter { $0.kind == .video } + films, show = Show.now, offer = Show.offered(videos), series = ShowPage.here(model)
        return Facts(place: model.place, name: model.placeName, query: model.query, here: model.searchHere, line: summary(real.count, films.count, videos.count { show.fits($0) }, show, offer.of),
                     any: !model.flat.isEmpty || !model.subfolders.isEmpty, show: show, offer: offer, series: series, wash: wash(series, videos))
    }
    var body: some View { let f = held { facts }; Head(f: f, turn: held.turn).equatable() }
    private struct Head: View, Equatable {
        let f: Facts, turn: Int
        private let model = Model.shared
        nonisolated static func == (a: Head, b: Head) -> Bool { a.turn == b.turn }
        var body: some View {
            let searching = !f.query.isEmpty, show = f.show, offer = f.offer, series = f.series
            VStack(alignment: .leading, spacing: 16) {
                if case .folder(let p) = f.place, !p.isEmpty, !searching { PathBar(path: p, whole: series != nil).padding(.bottom, series == nil ? -12 : 2) }
                // A search that finds nothing says so in the middle of the page, once.
                if let series { ShowHead(show: series) } else if !searching || f.any {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(searching ? "Results for “\(f.query)”" : f.name).font(Look.title).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                        if !f.line.isEmpty { Text(f.line).font(Look.name.weight(.regular)).foregroundStyle(.secondary).monospacedDigit() }
                    }
                }
                let place: String? = if searching, case .folder(let p) = f.place, !p.isEmpty { p } else { nil }
                if place != nil || offer.choices.count > 1 {
                    HStack(spacing: 8) {
                        if let place {
                            Pill(text: "Whole Drive", on: !f.here, plain: true) { model.searchHere = false }
                            Pill(text: "In “\((place as NSString).lastPathComponent)”", on: f.here) { model.searchHere = true }
                            if offer.choices.count > 1 { Divider().frame(height: 18).padding(.horizontal, 4) }
                        }
                        if offer.choices.count > 1 { ForEach(offer.choices, id: \.self) { s in Pill(text: s.rawValue, on: show == s, plain: s == .all) { Show.now = show == s ? .all : s }.help(s.help) } }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .top) { PageWash(items: f.wash).padding(.horizontal, -Look.edge).offset(y: -90) }
        }
    }
    /// The pictures the page takes its colour from: the next episode, what stands for the folder, or what comes first.
    private func wash(_ series: ShowPage?, _ videos: [Item]) -> [Item] {
        if let series { return [series.next ?? series.episodes[0]] }
        if model.query.isEmpty, case .folder(let p) = model.place, let l = Covers.shared.picks[p]?.items, !l.isEmpty { return l.filter { !$0.user.hidden } }
        return Array(videos.prefix(3))
    }
    private func summary(_ folders: Int, _ films: Int, _ v: Int, _ show: Show, _ of: Int) -> String {
        func n(_ k: Int, _ w: String) -> String? { k > 0 ? "\(k.formatted()) \(w)\(k == 1 ? "" : "s")" : nil }
        let unknown = model.unmeasured > 0 ? "\(model.unmeasured.formatted()) \(model.lengths == .any ? "at the end" : "more") have no known length yet" : nil
        if show != .all { return [of >= v && of > 0 ? "\(v.formatted()) of \(of.formatted()) videos" : n(v, "video") ?? "", unknown].compactMap { $0 }.joined(separator: ", ") }
        var photos = 0, sounds = 0, papers = 0
        for i in model.flat { switch i.kind { case .picture: photos += 1; case .audio: sounds += 1; case .other: papers += 1; case .video: break } }
        return [n(folders, "folder"), n(films, "film"), n(v - films, "video"), n(photos, "photo"), n(sounds, "sound file"), n(papers, "document"), unknown].compactMap { $0 }.joined(separator: ", ")
    }
}

/// One choice in a row of choices. The accent colour means something is being left out; `plain` is the choice that leaves nothing out.
struct Pill: View {
    let text: String, on: Bool; var plain = false; let act: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: act) {
            Text(text).font(.system(size: 12.5, weight: on ? .semibold : .medium)).foregroundStyle(on && !plain ? AnyShapeStyle(.white) : on || hover ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)).lineLimit(1).fixedSize()
                .padding(.horizontal, 13).frame(height: 28)
                .background(on ? plain ? AnyShapeStyle(.primary.opacity(0.18)) : AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary.opacity(hover ? 0.1 : 0.06)), in: .capsule).contentShape(.capsule)
        }.buttonStyle(.plain).onHover { hover = $0 }.animation(Motion.hover, value: hover).animation(Motion.select, value: on).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The folders above this one, each a click away. The open folder is the title below, so it is not repeated.
struct PathBar: View {
    let path: String
    /// Also names the open folder, when the title below says something else.
    var whole = false
    var body: some View {
        let parts = path.split(separator: "/").map(String.init)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 1) {
                Crumb(name: "My Drive", path: "")
                ForEach(whole ? parts.indices.dropLast(0) : parts.indices.dropLast(), id: \.self) { k in
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                    Crumb(name: parts[k], path: parts[0...k].joined(separator: "/"))
                }
            }
        }.scrollBounceBehavior(.basedOnSize, axes: .horizontal).defaultScrollAnchor(.trailing).defaultScrollAnchor(.leading, for: .alignment).padding(.leading, -7)
    }
}
private struct Crumb: View {
    let name: String, path: String
    @State private var hover = false
    var body: some View {
        Button { Model.shared.place = .folder(path) } label: {
            Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(hover ? .primary : .secondary).lineLimit(1).padding(.horizontal, 7).padding(.vertical, 3)
                .background(hover ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .capsule).contentShape(.capsule)
        }.buttonStyle(.plain).onHover { hover = $0 }.animation(Motion.hover, value: hover).help("Go to \(name)")
    }
}

extension EnvironmentValues {
    /// True on a page of search results, where a card's grey line says which folder the thing is in.
    @Entry var inSearch = false
}

// MARK: Pictures page

/// How many of each thing fit side by side. Wide windows get bigger pictures as well as more of them.
struct Fit: Equatable {
    let cards: Int, photos: Int, tiles: Int, papers: Int
    static let photoGap: CGFloat = 3
    init(_ width: CGFloat, card: Double) {
        let w = max(200, width - Look.edge * 2), grow = min(1.2, max(1, 0.8 + 0.2 * w / 1100))
        func n(_ least: CGFloat, _ gap: CGFloat) -> Int { max(1, Int((w + gap) / (least + gap))) }
        cards = max(1, Int(((w + Look.gap) / (card * 0.82 * grow + Look.gap)).rounded())); photos = max(3, n(card * 0.5 * grow, Self.photoGap)); tiles = max(2, TileGrid.across(w / grow)); papers = max(1, n(290, Look.gap))
    }
}

/// One row of the page. The page is a single list of rows, so only the rows in view exist and the scroll bar stays true.
struct Strip: Identifiable {
    enum Kind { case heading(String, Int), folders([FolderCard]), items([Item], Cell.Style), best(Item?, FolderCard?), photos(PhotoRow) }
    let id: String, kind: Kind, across: Int, gap: CGFloat, above: CGFloat
    var stops: [String] { switch kind { case .heading: []; case .folders(let l): l.map(\.key); case .items(let l, _): l.map(\.id); case .best(let i, let f): [i?.id ?? f?.key ?? ""]; case .photos(let r): r.items.map(\.id) } }
    /// The same by lines, for the arrow keys: a strip of photos may be two lines high.
    var lines: [[String]] { if case .photos(let r) = kind { r.lines } else { stops.isEmpty ? [] : [stops] } }
}
extension FolderCard { var key: String { "folder:" + path } }

/// What is on the page, in reading order: folders, videos, photos, sound, documents.
@MainActor enum Page {
    static func strips(_ m: Model, _ fit: Fit) -> [Strip] {
        var videos: [Batch] = [], photos: [Item] = [], sounds: [Item] = [], papers: [Item] = [], out: [Strip] = []
        for g in m.groups { switch g.id { case "Pictures": photos = g.items; case "Music and sound": sounds = g.items; case "Other files": papers = g.items; default: videos.append(g) } }
        var (real, films) = FolderWall.split(m.subfolders); let show = Show.now, searching = !m.query.isEmpty
        var foldersFirst = true
        if searching {
            // A film that lives alone in a folder is already among the videos found.
            films = []
            let fit = Fitness(m.query), piles = real.map { (fit.of(plain($0.name)), $0) }.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element)
            real = piles.map(\.1)
            var best = 5; if m.sort == .newest, !videos.isEmpty { let l = fit.sorted(videos.flatMap(\.items)); best = l.best; videos = [Batch(id: "found", title: nil, items: l.items)] }
            foldersFirst = (piles.first?.0 ?? 9) < best
            if min(best, piles.first?.0 ?? 9) < 4 {
                if foldersFirst { out.append(Strip(id: "best", kind: .best(nil, real.removeFirst()), across: 1, gap: 0, above: 0)) }
                else if let i = videos.first?.items.first { out.append(Strip(id: "best", kind: .best(i, nil), across: 1, gap: 0, above: 0)); videos = [Batch(id: "found", title: nil, items: Array(videos[0].items.dropFirst()))].filter { !$0.items.isEmpty } }
            }
        } else if show != .all { films = films.filter(show.fits) }
        // Episodes are watched in their own order, whatever day they reached the Drive.
        else if m.sort == .newest || m.sort == .name, let s = ShowPage.here(m), let first = videos.first, first.items.first?.folder == s.episodes[0].folder { videos = [Batch(id: "all", title: nil, items: ShowPage.inOrder(videos.flatMap(\.items)))] }
        if !searching { videos = dated(videos, fit.cards) }
        let many = !out.isEmpty || [real.isEmpty, films.isEmpty, videos.isEmpty, photos.isEmpty, sounds.isEmpty, papers.isEmpty].filter { !$0 }.count > 1
        func add<T>(_ name: String, _ title: String?, _ l: [T], _ n: Int, _ gap: CGFloat = Look.gap, rows: CGFloat = TileGrid.rows, _ kind: ([T]) -> Strip.Kind) {
            if l.isEmpty { return }
            let above = out.isEmpty ? 0 : Look.section
            if let title { out.append(Strip(id: name, kind: .heading(title, l.count), across: 1, gap: 0, above: above)) }
            for k in stride(from: 0, to: l.count, by: n) { out.append(Strip(id: "\(name) \(k)", kind: kind(Array(l[k..<min(l.count, k + n)])), across: n, gap: gap, above: k > 0 ? rows : title != nil ? 14 : above)) }
        }
        func folders() { add("folders", many ? "Folders" : nil, real, fit.tiles, TileGrid.spacing) { .folders($0) } }
        if foldersFirst { folders() }
        add("films", many ? "Films" : nil, films, fit.cards) { .items($0, .card) }
        for g in videos { add("videos " + g.id, g.title ?? (many ? "Videos" : nil), g.items, fit.cards) { .items($0, .card) } }
        if !foldersFirst { folders() }
        if many, !photos.isEmpty { out.append(Strip(id: "photos", kind: .heading("Photos", photos.count), across: 1, gap: 0, above: out.isEmpty ? 0 : Look.section)) }
        for (k, r) in PhotoWall.rows(photos, across: fit.photos).enumerated() { out.append(Strip(id: r.id, kind: .photos(r), across: 1, gap: 0, above: k > 0 ? PhotoWall.gap : many ? 14 : 0)) }
        add("sounds", many ? "Music and Sound" : nil, sounds, fit.papers, rows: 12) { .items($0, .file) }
        add("papers", many ? "Documents" : nil, papers, fit.papers, rows: 12) { .items($0, .file) }
        return out
    }
    /// Where an arrow key leads. A short row is entered at its last thing.
    static func step(_ rows: [[String]], from s: String?, _ d: MoveCommandDirection) -> (row: Int, column: Int) {
        guard let s, var r = rows.firstIndex(where: { $0.contains(s) }), var c = rows[r].firstIndex(of: s) else { return (0, 0) }
        switch d {
        case .left: if c > 0 { c -= 1; while c > 0, rows[r][c] == s { c -= 1 } } else if r > 0 { r -= 1; c = rows[r].count - 1 }
        case .right: var n = c + 1; while n < rows[r].count, rows[r][n] == s || r > 0 && rows[r - 1].contains(rows[r][n]) { n += 1 }; if n < rows[r].count { c = n } else if r + 1 < rows.count { r += 1; c = rows[r].firstIndex { !rows[r - 1].contains($0) } ?? 0 }
        case .up: repeat { r -= 1 } while r > 0 && rows[r].indices.contains(c) && rows[r][c] == s; r = max(0, r)
        case .down: repeat { r += 1 } while r < rows.count - 1 && rows[r].indices.contains(c) && rows[r][c] == s; r = min(rows.count - 1, r)
        @unknown default: break
        }
        return (r, min(c, rows[r].count - 1))
    }
    /// Months, else years, else no dates at all: a date is only worth a heading when most of them fill a row.
    private static func dated(_ months: [Batch], _ across: Int) -> [Batch] {
        func good(_ g: [Batch]) -> Bool { g.count > 1 && g.filter { $0.items.count >= across }.count * 3 >= g.count * 2 && g.reduce(0) { $0 + $1.items.count } > across * 3 }
        if months.isEmpty || good(months) { return months }
        var years: [(name: String, items: [Item])] = []
        for g in months {
            let y = String(Calendar.current.component(.year, from: g.items[0].added))
            if years.last?.name == y { years[years.count - 1].items += g.items } else { years.append((y, g.items)) }
        }
        let b = years.map { Batch(id: $0.name, title: $0.name, items: $0.items) }
        return good(b) ? b : [Batch(id: "all", title: nil, items: months.flatMap(\.items))]
    }
}

/// Whether a thing is selected, one mark for each, so a click redraws the two cards it changes and no other.
@MainActor final class Chosen {
    @MainActor @Observable final class Mark { var on: Bool; init(_ o: Bool) { on = o } }
    static let shared = Chosen()
    private var marks: [String: Mark] = [:], now = Model.shared.selection, place = Model.shared.place
    func mark(_ id: String) -> Mark { if let m = marks[id] { return m }; let m = Mark(id == now); marks[id] = m; return m }
    func set(_ s: String?) {
        if s == now { return }; let old = now, turned = place != Model.shared.place; now = s; place = Model.shared.place; if let s { marks[s]?.on = true }
        // The page that is leaving keeps its mark until it is gone: the page grows out of a thing that is still marked, and nothing there is drawn again.
        if let old { if turned { Task { try? await Task.sleep(for: .milliseconds(400)); if now != old { marks[old]?.on = false } } } else { marks[old]?.on = false } }
        // The folder is likely to be opened next, and its page should have its colour from the first moment.
        if let s, s.hasPrefix("folder:"), let l = Covers.shared.picks[String(s.dropFirst(7))]?.items { PageWash.warm(l.filter { !$0.user.hidden }) }
    }
}
struct Cell: View {
    enum Style { case card, photo, file }
    let item: Item, style: Style
    var body: some View { let on = Chosen.shared.mark(item.id).on; switch style { case .card: Card(item: item, selected: on); case .photo: PhotoTile(item: item, selected: on); case .file: DocTile(item: item, selected: on) } }
}
private struct FolderCell: View { let folder: FolderCard; var body: some View { let on = Chosen.shared.mark(folder.key).on; FolderTile(folder: folder, selected: on).opens(folder.path, on) } }

/// A section's name with how many things are in it.
private struct SectionHead: View {
    let text: String, count: Int
    var body: some View { HStack(alignment: .firstTextBaseline, spacing: 9) { Heading(text: text); Text(count.formatted()).font(Look.name).foregroundStyle(.secondary).monospacedDigit() }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader) }
}

/// Things side by side in equal columns. The width of each is known beforehand, so each is measured once; an HStack asks every card
/// three times how wide it would like to be.
struct Columns: Layout {
    let across: Int, gap: CGFloat
    private func each(_ w: CGFloat) -> CGFloat { max(1, (w - gap * CGFloat(across - 1)) / CGFloat(across)) }
    func sizeThatFits(proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = p.replacingUnspecifiedDimensions(by: CGSize(width: 1000, height: 0)).width, one = ProposedViewSize(width: each(w), height: nil)
        return CGSize(width: w, height: subviews.reduce(0) { max($0, $1.sizeThatFits(one).height) })
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let w = each(b.width); for (k, s) in subviews.enumerated() { s.place(at: CGPoint(x: b.minX + CGFloat(k) * (w + gap), y: b.minY), proposal: ProposedViewSize(width: w, height: nil)) }
    }
}

private struct StripRow: View {
    let strip: Strip
    var body: some View {
        SwiftUI.Group {
            switch strip.kind {
            case .heading(let t, let n): SectionHead(text: t, count: n)
            case .best(let i, let f): BestMatch(item: i, folder: f)
            case .folders(let l): row { ForEach(l, id: \.key) { FolderCell(folder: $0) } }
            case .items(let l, let s): row { ForEach(l) { Cell(item: $0, style: s) } }
            // Photos run from edge to edge, past the page's margins.
            case .photos(let r): PhotoStrip(row: r).padding(.horizontal, -Look.edge)
            }
        }.padding(.top, strip.above)
    }
    /// A short last row keeps the same column widths as the rows above it.
    private func row(@ViewBuilder _ inside: () -> some View) -> some View {
        Columns(across: strip.across, gap: strip.gap) { inside() }
    }
}

/// A page of few things in one piece: every thing is its own child, whatever row it is in, so it can go to a new place by itself.
/// Rows cannot do that; a thing that changes its row is a new thing there.
private struct Flow: Layout {
    struct Spot: LayoutValueKey { static let defaultValue = (row: 0, column: 0) }
    let strips: [Strip]
    private func rows(_ w: CGFloat, _ subviews: Subviews, _ put: (LayoutSubview, CGPoint, CGFloat) -> Void) -> CGFloat {
        var high = [CGFloat](repeating: 0, count: strips.count), y: CGFloat = 0
        func wide(_ r: Strip) -> CGFloat { max(1, (w - r.gap * CGFloat(r.across - 1)) / CGFloat(r.across)) }
        for s in subviews { let r = s[Spot.self].row; if r < strips.count { high[r] = max(high[r], s.sizeThatFits(.init(width: wide(strips[r]), height: nil)).height) } }
        let tops = strips.indices.map { k in y += strips[k].above; defer { y += high[k] }; return y }
        for s in subviews { let (r, c) = s[Spot.self]; if r < strips.count { let each = wide(strips[r]); put(s, CGPoint(x: CGFloat(c) * (each + strips[r].gap), y: tops[r]), each) } }
        return y
    }
    func sizeThatFits(proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { let w = p.replacingUnspecifiedDimensions(by: CGSize(width: 1000, height: 0)).width; return CGSize(width: w, height: rows(w, subviews) { _, _, _ in }) }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) { _ = rows(b.width, subviews) { $0.place(at: CGPoint(x: b.minX + $1.x, y: b.minY + $1.y), proposal: .init(width: $2, height: nil)) } }
}
/// A heading, the best match and a strip of the photo wall fill their row; the wall fits its photos together itself.
private extension Strip { var single: Bool { switch kind { case .folders, .items: false; default: true } } }
private struct Piece: Identifiable {
    let id: String, row: Int, column: Int, strip: Strip
    static func of(_ l: [Strip]) -> [Piece] { l.enumerated().flatMap { r, s in s.single ? [Piece(id: s.id, row: r, column: 0, strip: s)] : s.stops.enumerated().map { Piece(id: $1, row: r, column: $0, strip: s) } } }
}
private struct PieceView: View {
    let piece: Piece
    var body: some View {
        switch piece.strip.kind {
        case .heading(let t, let n): SectionHead(text: t, count: n)
        case .best(let i, let f): BestMatch(item: i, folder: f)
        case .folders(let l): FolderCell(folder: l[piece.column])
        case .items(let l, let s): Cell(item: l[piece.column], style: s)
        case .photos(let r): PhotoStrip(row: r).padding(.horizontal, -Look.edge)
        }
    }
}

/// The things on a page. Given the same ones again, as a page is that is leaving, it works out none of them.
private struct Rows: View, Equatable {
    let strips: [Strip], few: Bool, mark: Int, turn: Int, whole: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    nonisolated static func == (a: Rows, b: Rows) -> Bool { a.turn == b.turn && a.whole == b.whole }
    var body: some View {
        // Not in a stack of its own: that would measure all the rows several times.
        if strips.isEmpty { NothingHere().transition(.identity) }
        else if few {
            Flow(strips: strips) { ForEach(Piece.of(strips)) { p in PieceView(piece: p).layoutValue(key: Flow.Spot.self, value: (p.row, p.column)).id(p.id).transition(.scale(scale: 0.96).combined(with: .opacity)) } }
                .animation(Motion.or(still, Motion.glide), value: mark).transition(.identity)
        } else { LazyVStack(alignment: .leading, spacing: 0) { ForEach(strips) { StripRow(strip: $0) } }.transition(.identity) }
    }
}

private struct PageBody: View {
    let fit: Fit
    private let model = Model.shared
    /// A new page draws its first two rows in one frame and the rest in the next, so something is there at once. A page that opens
    /// further down, or at a chosen thing, needs all its rows to find the place.
    @State private var whole: Bool
    /// What is on the page and in which order. `few` things go to their new places one by one; more than that change in one quick fade.
    struct Order: Equatable { let mark: Int, few: Bool, wide: Double }
    @State private var held = Held<(strips: [Strip], order: Order)>()
    private final class Last { var order: Order? }
    @State private var last = Last()
    @Environment(\.accessibilityReduceMotion) private var still
    init(fit: Fit, whole: Bool) { self.fit = fit; _whole = State(initialValue: whole) }
    private var made: (strips: [Strip], order: Order) {
        let l = Page.strips(model, fit); var h = Hasher(), n = 0; for s in l { for k in s.stops { h.combine(k); n += 1 } }
        return (l, Order(mark: h.finalize(), few: n <= Self.few, wide: model.cardWidth))
    }
    /// As many as a window shows; every one of them is made and measured, seen or not.
    static let few = 16
    var body: some View {
        let (strips, order) = held { made }
        Rows(strips: whole ? strips : Self.first(strips), few: order.few, mark: order.mark, turn: held.turn, whole: whole).equatable()
        .task { whole = true }
        .onChange(of: order, initial: true) { _, b in
            if let a = last.order, a != b, still || !a.few || !b.few || a.wide != b.wide { Passage.shared.dissolve() }; last.order = b
        }
    }
    private static func first(_ l: [Strip]) -> [Strip] { var n = 0; return Array(l.prefix { s in if !s.stops.isEmpty { n += 1 }; return n <= 2 }) }
}

/// Apart from the page, so typing in the search field does not arrange the page again at every letter.
private struct Searching<Inside: View>: View {
    let inside: Inside
    @State private var held = Held<[String]>()
    var body: some View { let w = held { Found.words(Model.shared.query) }; inside.environment(\.inSearch, !w.isEmpty).environment(\.found, w) }
}

struct GridView: View {
    private let model = Model.shared
    @FocusState private var focused: Bool
    @State private var width = GridView.lastWidth
    @State private var spot: ScrollPosition
    /// Where a page gone back to should open. Held for a moment, because the page's height is a guess until its first rows are made.
    @State private var goal: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var still
    /// Whether the page opens somewhere else than at its top.
    @State private var opened: Bool
    /// The page this is, which it stays while it leaves and another one has taken its place.
    private let place = Model.shared.place, searching = !Model.shared.query.isEmpty
    private var front: Bool { model.place == place && model.query.isEmpty != searching }
    /// Starting from the last known width spares each new page a second layout.
    private static var lastWidth: CGFloat = 1000
    init() { let y = Self.start; _spot = State(initialValue: ScrollPosition(y: y)); _goal = State(initialValue: y > 0 ? y : nil); _opened = State(initialValue: y > 0 || (Model.shared.selection != nil && !Model.shared.returning)) }
    /// Going back lands where the user left; anywhere new starts at the top.
    private static var start: CGFloat { let m = Model.shared; return m.returning && m.query.isEmpty ? m.depth[m.place] ?? 0 : 0 }

    var body: some View {
        let fit = Fit(width, card: model.cardWidth)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 26) { PageHead(); Searching(inside: PageBody(fit: fit, whole: opened)) }.padding(.horizontal, Look.edge).padding(.top, 14).padding(.bottom, 48)
            }
            .scrollPosition($spot).modifier(PhotoPinch())
            .onScrollGeometryChange(for: [CGFloat].self) { [$0.contentOffset.y + $0.contentInsets.top, $0.contentSize.height] } action: { _, now in
                if let goal { if abs(now[0] - goal) > 1 { spot.scrollTo(y: goal) } } else if front, !searching { model.depth[place] = now[0] }
            }
            .onScrollPhaseChange { _, p in if p == .interacting || p == .tracking { goal = nil } }
            .task(id: goal) { if goal != nil { try? await Task.sleep(for: .milliseconds(400)); if !Task.isCancelled { goal = nil } } }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0; Self.lastWidth = $0 }
            .focusable().focused($focused).focusEffectDisabled().onAppear { focused = true }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in if model.query.isEmpty { focused = true } }
            .onMoveCommand { move($0, fit, proxy) }
            .background { Typing { if front { goal = nil; spot.scrollTo(edge: .top) } } }
            .onKeyPress(.return) { playSelected() }
            .onKeyPress(.space) { model.details.toggle(); return .handled }
            .onKeyPress(.escape) { model.selection = nil; return .handled }
            .background { Follow { if front { Chosen.shared.set($0) } } to: { s in
                if front, !model.returning, !focused || model.viewing != nil, let r = Page.strips(model, fit).first(where: { $0.stops.contains(s) }) { proxy.scrollTo(r.id, anchor: .center); proxy.scrollTo(s, anchor: .center) }
            } }
        }
    }
    private func playSelected() -> KeyPress.Result {
        guard let s = model.selection else { return .ignored }
        if s.hasPrefix("folder:") { model.place = .folder(String(s.dropFirst(7))); return .handled }
        guard let i = model.byID[s] else { return .ignored }; PlayerWindow.play(i); return .handled
    }
    private func move(_ d: MoveCommandDirection, _ fit: Fit, _ proxy: ScrollViewProxy) {
        let strips = Page.strips(model, fit).flatMap { s in s.lines.map { (id: s.id, stops: $0) } }, rows = strips.map(\.stops); guard !rows.isEmpty else { return }
        let (r, c) = Page.step(rows, from: model.selection, d)
        model.selection = rows[r][c]
        withAnimation(still ? nil : Motion.select) { if r == 0 { spot.scrollTo(edge: .top) } else { proxy.scrollTo(strips[r].id); proxy.scrollTo(rows[r][c]) } }
    }
}

/// Every new letter shows its best match, so the page goes back to its top.
private struct Typing: View { let act: () -> Void; var body: some View { Color.clear.onChange(of: Model.shared.query) { _, q in if !q.isEmpty { act() } } } }

/// Watches the selection by itself, so choosing something does not redraw the page behind it.
private struct Follow: View {
    let mark: (String?) -> Void, to: (String) -> Void
    @State private var soon: Task<Void, Never>?
    var body: some View {
        Color.clear.onChange(of: Model.shared.selection, initial: true) { _, s in
            mark(s); soon?.cancel(); guard let s else { return }
            // Behind an open photo the page follows only once the paging pauses.
            if Model.shared.viewing == nil { to(s) } else { soon = Task { try? await Task.sleep(for: .milliseconds(250)); if !Task.isCancelled { to(s) } } }
        }
    }
}
