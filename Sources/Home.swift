import SwiftUI

/// The first page: one large picture to go on with, then shelves made from what this library holds.
struct HomeView: View {
    let model = Model.shared, shelves = HomeShelves.shared, keys = HomeKeys.shared
    @State private var width = HomeView.lastWidth
    @State private var spot = ScrollPosition(edge: .top)
    /// Where the owner left the page. Held until the shelves have their real heights, because until then the page is too short to go there.
    @State private var goal = Model.shared.returning ? Model.shared.depth[.home].flatMap { $0 > 0 ? $0 : nil } : nil
    @State private var front = HeroFront()
    /// The large picture is drawn in one frame and the shelves in the next: the page answers the click sooner, and the
    /// fade between pages covers the moment. A page that opens further down needs its shelves at once.
    @State private var whole = Model.shared.returning && Model.shared.depth[.home] ?? 0 > 0
    /// The shelf the arrow keys want in view, and the one asked for last: the system drops a request made while it is still moving.
    private final class Lane { var want: HomeShelves.Row?, sent: HomeShelves.Row? }
    @State private var lane = Lane()
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    private static var lastWidth: CGFloat?
    var body: some View {
        let page = shelves.page
        // The page's width is known before anything is laid out, so cards get their final size in the first frame.
        GeometryReader { g in
            // Narrower than the window when the Mac is set to always show scroll bars.
            let width = width.flatMap { (0..<30).contains(g.size.width - $0) ? $0 : nil } ?? g.size.width, inner = max(300, width - Look.edge * 2)
            let view = g.size.height + (model.problem == nil ? g.safeAreaInsets.top : 0)
            // Tall enough to lead the page, short enough that the first shelf is seen under it. Alone, it fills the window.
            let high = page.bare ? view : model.picturesHidden ? 300 : min(max(360, width * 0.54), max(340, view * 0.62))
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Look.section) {
                        VStack(alignment: .leading, spacing: 32) {
                            if page.hero.isEmpty { Text("Home").font(Look.title).padding(.horizontal, Look.edge).padding(.top, 8) }
                            else { Hero(items: page.hero, size: .init(width: width, height: high), front: front).background(alignment: .bottom) { HeroGlow(items: page.hero, front: front).offset(y: 300) } }
                            if !whole && !page.hero.isEmpty { }
                            else if page.going.count > 1 { Shelf(title: "Continue Watching", items: page.going, width: inner, ideal: 290, more: { model.place = .continuing }).id(HomeShelves.Row.going) }
                            else { newest(page, inner) }
                        }.id(HomeShelves.Row.top)
                        if whole || page.hero.isEmpty {
                            if page.going.count > 1 { newest(page, inner) }
                            FolderShelf(width: inner).id(HomeShelves.Row.folders)
                            if page.unseen.count > 3 {
                                Shelf(title: page.films ? "Films You Haven’t Watched" : "Not Watched Yet", items: page.unseen, width: inner, shuffle: { shelves.shuffle() }, more: { model.place = .unwatched }).id(HomeShelves.Row.unseen)
                            }
                            if page.old.count > 2 {
                                VStack(alignment: .leading, spacing: 12) {
                                    Heading(text: "Folders You May Have Forgotten") { model.place = .folder("") }.padding(.horizontal, Look.edge)
                                    PagingRow(items: page.old, width: inner, ideal: 190, shape: 1.46, key: { "folder:" + $0.path }) { HomeFolder(folder: $0) }
                                }.id(HomeShelves.Row.old)
                            }
                            if page.loved.count > 2 { Shelf(title: "Favourites", items: page.loved, width: inner, more: { model.place = .favourites }).id(HomeShelves.Row.loved) }
                        }
                    }
                    .padding(.bottom, Look.section).frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { self.width = $0; Self.lastWidth = $0 }
                    .background { ThinScroller() }
                }
                .scrollPosition($spot)
                .onScrollGeometryChange(for: [CGFloat].self) { [$0.contentOffset.y + $0.contentInsets.top, $0.contentSize.height] } action: { _, now in
                    if let goal { if abs(now[0] - goal) > 1 { spot.scrollTo(y: goal) } } else { model.depth[.home] = now[0] }
                }
                .onScrollPhaseChange {
                    if $1 == .interacting { goal = nil; lane.want = nil }
                    if $1 == .idle, let w = lane.want { if w != lane.sent { go(w, reader) } else { lane.want = nil } }
                }
                .task { if let goal { spot.scrollTo(y: goal); try? await Task.sleep(for: .milliseconds(400)); self.goal = nil } }
                .focusable().focused($focused).focusEffectDisabled().onAppear { focused = true }
                .onMoveCommand { move($0, TileGrid.across(inner), reader) }
                .onKeyPress(.return) { open() }
                .onKeyPress(.space) { model.details.toggle(); return .handled }
                .onKeyPress(.escape) { model.selection = nil; return .handled }
            }
            .ignoresSafeArea(edges: !page.hero.isEmpty && model.problem == nil ? .top : [])
        }
        .overlay { if page.hero.isEmpty && model.topFolders.isEmpty { ContentUnavailableView("No Videos Yet", systemImage: "play.rectangle.on.rectangle", description: Text("Videos you add to Google Drive will show up here.")) } }
        // Sorting out the library inside `body` would make this page redraw whenever any one video changed.
        .onChange(of: shelves.key, initial: true) { shelves.refresh() }
        // Without the pause this would still run before the first frame is sent, and everything would be drawn in one go.
        .task { if !whole { try? await Task.sleep(for: .milliseconds(2)); whole = true } }
    }

    @ViewBuilder private func newest(_ page: HomePage, _ inner: CGFloat) -> some View {
        if page.fresh.count > 1 {
            VStack(alignment: .leading, spacing: 12) {
                Heading(text: page.lately ? "New on Your Drive" : "Last Added") { model.sort = .newest; model.place = .all }.padding(.horizontal, Look.edge)
                PagingRow(items: page.fresh, width: inner, key: \.key) { f in
                    switch f { case .one(let i): HomeCard(item: i); case .many(let a): ArrivalCard(arrival: a) }
                }
            }.id(HomeShelves.Row.fresh)
        }
    }

    // MARK: Keys

    /// Arrow keys walk the shelves. With nothing selected, left and right turn the large picture and Return plays it.
    private func move(_ d: MoveCommandDirection, _ across: Int, _ reader: ScrollViewProxy) {
        let rows = shelves.page.rows(across), now = rows.firstIndex { r in model.selection.map(r.ids.contains) ?? false && (keys.row == nil || keys.row == r.id) } ?? rows.firstIndex { r in model.selection.map(r.ids.contains) ?? false }
        guard let now, let id = model.selection, let column = rows[now].ids.firstIndex(of: id) else {
            switch d {
            case .left: keys.hero = max(0, front.at - 1); case .right: keys.hero = min(shelves.page.hero.count - 1, front.at + 1)
            case .down: if let r = rows.first, let i = r.ids.first { keys.row = r.id; model.selection = i; keys.target = i }
            default: break }
            return
        }
        var (r, c) = (now, column)
        switch d { case .left: c -= 1; case .right: c += 1; case .up: r -= 1; case .down: r += 1; @unknown default: return }
        if r < 0 { model.selection = nil; keys.row = nil; lane.want = nil; withAnimation(Motion.or(still, Motion.page)) { spot.scrollTo(edge: .top) }; return }
        guard rows.indices.contains(r), c >= 0, r != now || rows[r].ids.indices.contains(c) else { return }
        let next = rows[r].ids[min(c, rows[r].ids.count - 1)]
        keys.row = rows[r].id; model.selection = next; keys.target = next
        if r != now { lane.want = rows[r].shelf; go(rows[r].shelf, reader) }
    }
    private func go(_ s: HomeShelves.Row, _ reader: ScrollViewProxy) { lane.sent = s; withAnimation(still ? nil : Motion.page) { reader.scrollTo(s, anchor: .center) } }
    private func open() -> KeyPress.Result {
        guard let s = model.selection else { if shelves.page.hero.indices.contains(front.at) { PlayerWindow.play(shelves.page.hero[front.at]) }; return .handled }
        if s.hasPrefix("folder:") { model.place = .folder(String(s.dropFirst(7))) } else if let i = model.byID[s] { PlayerWindow.play(i) }
        return .handled
    }
}

/// A scroll bar that is always there would cut the large picture off before the window's edge. On this page it lies on
/// top and shows while scrolling, whatever the Mac is set to.
private struct ThinScroller: NSViewRepresentable {
    final class Finder: NSView {
        private var watch: NSKeyValueObservation?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow(); guard window != nil, let s = enclosingScrollView else { watch = nil; return }
            // The system puts its own choice back at times, for example when a mouse is connected.
            watch = s.observe(\.scrollerStyle, options: .initial) { s, _ in MainActor.assumeIsolated { if s.scrollerStyle != .overlay { s.scrollerStyle = .overlay } } }
        }
    }
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ v: Finder, context: Context) {}
}

/// What the arrow keys ask of the page. Apart from the page, so a key press redraws only what follows it.
@MainActor @Observable final class HomeKeys {
    static let shared = HomeKeys()
    var hero: Int?                                         // turn to this large picture
    var target: String?                                    // bring this card into view
    @ObservationIgnored var row: String?
}

/// The large picture's colours run on softly behind the first shelf, and pass into the next one's as it turns.
private struct HeroGlow: View {
    let items: [Item], front: HeroFront
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let item = items[min(front.at, items.count - 1)]
        ZStack {
            if HeroArt.Painted.shared.count > 0, !Model.shared.picturesHidden, let wash = HeroArt.cached(item)?.wash {
                Image(decorative: wash, scale: 1).resizable().interpolation(.high).scaleEffect(y: -1).frame(height: 300).opacity(scheme == .dark ? 0.2 : 0.24)
                    .overlay { LinearGradient(colors: [Color(nsColor: .windowBackgroundColor).opacity(0), Color(nsColor: .windowBackgroundColor)], startPoint: .top, endPoint: .bottom) }
                    .id(item.id).transition(.opacity)
            }
        }.frame(height: 300).animation(Motion.or(still, Motion.page), value: item.id).allowsHitTesting(false).accessibilityHidden(true)
    }
}

// MARK: What is on the page

/// New videos: one alone, or several that came into one folder together.
enum Fresh: Identifiable {
    case one(Item), many(Arrival)
    /// The video whose picture is on the card.
    var face: Item? { switch self { case .one(let i): i; case .many(let a): a.items.first } }
    var id: String { key }
    var key: String { switch self { case .one(let i): i.id; case .many(let a): "folder:" + a.folder } }
}

struct HomePage {
    var hero: [Item] = [], going: [Item] = [], fresh: [Fresh] = [], unseen: [Item] = [], old: [FolderCard] = [], loved: [Item] = []
    var films = false, lately = true, folders: [String] = []
    /// A single video and nothing else.
    var bare: Bool { hero.count == 1 && going.count < 2 && fresh.count < 2 && folders.isEmpty }
    func rows(_ across: Int) -> [(id: String, shelf: HomeShelves.Row, ids: [String])] {
        let tiles = Array(folders.prefix(across * FolderShelf.lines))
        var out: [(id: String, shelf: HomeShelves.Row, ids: [String])] = [("going", .going, going.count > 1 ? going.map(\.id) : []), ("fresh", .fresh, fresh.count > 1 ? fresh.map(\.key) : [])]
        out += stride(from: 0, to: tiles.count, by: across).map { ("folders\($0)", .folders, tiles[$0..<min(tiles.count, $0 + across)].map { "folder:" + $0 }) }
        out += [("unseen", .unseen, unseen.count > 3 ? unseen.map(\.id) : []), ("old", .old, old.count > 2 ? old.map { "folder:" + $0.path } : []), ("loved", .loved, loved.count > 2 ? loved.map(\.id) : [])]
        return out.filter { !$0.ids.isEmpty }
    }
}

/// Works out the page once each time the library changes, away from the main thread, and keeps it: coming back to Home,
/// pointing at a card or selecting one computes nothing.
@MainActor @Observable final class HomeShelves {
    enum Row: Hashable { case top, going, fresh, folders, unseen, old, loved }
    static let shared = HomeShelves()
    private(set) var page = HomePage()
    @ObservationIgnored private var done: Key?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var on: Set<String> = []       // the large pictures that are there because they are being watched

    /// What the page depends on. Every page change makes these lists anew, so they are compared by the videos in them.
    struct Key: Equatable {
        let newest: [Item], top: [FolderCard], counts: [Place: Int]; var played: [Date?]; let day: Int
        static func == (a: Key, b: Key) -> Bool {
            a.day == b.day && a.played == b.played && a.counts == b.counts && a.newest.count == b.newest.count && zip(a.newest, b.newest).allSatisfy { $0 === $1 } && a.top == b.top
        }
    }
    var key: Key {
        let m = Model.shared
        return Key(newest: m.newest, top: m.topFolders, counts: m.counts, played: played, day: Int(Date().timeIntervalSince1970 / 86400))
    }
    private var played: [Date?] { (page.hero + page.going).map(\.user.lastPlayed) }
    func refresh() {
        let now = key; if now == done { return }
        done = now; make(now)
    }
    func shuffle() { turn += 1; make(key) }

    private func make(_ k: Key) {
        // Copied here, because these change on the main thread while the rest is worked out elsewhere.
        let facts = k.newest.map { Fact(item: $0, user: $0.user, length: $0.info.duration) }, roots = Model.shared.folders, turn = turn
        // What is being watched is sorted out at once: at launch so the top of the page does not wait for the rest, later so that
        // a video just watched, or taken off the shelf, moves while the owner looks.
        let watched = Self.watching(facts), first = page.hero.isEmpty; var p = page, lead = Array(watched.prefix(3)); let ids = Set(lead.map(\.id))
        lead += p.hero.filter { !on.contains($0.id) && !ids.contains($0.id) }.prefix(5 - lead.count); p.hero = lead.isEmpty ? Array(k.newest.prefix(1)) : lead; p.going = Self.shelf(watched); on = ids
        if first { p.folders = k.top.filter { $0.files > 0 }.map(\.path) }
        let shelf = !first && (p.going.count > 1) != (page.going.count > 1)
        if first || p.hero != page.hero || p.going != page.going { withAnimation(shelf ? Motion.or(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, Motion.glide) : nil) { page = p } }
        work?.cancel()
        work = Task {
            let p = await Task.detached(priority: .userInitiated) { Self.arrange(facts, k.top, roots, seed: UInt64(k.day * 1000 + turn)) }.value
            if !Task.isCancelled { page = p; done?.played = played }
        }
    }

    // MARK: Choosing

    struct Fact { let item: Item, user: UserState, length: Double
        var watching: Bool { !user.finished && user.position >= 30 }
        var untouched: Bool { !user.finished && user.position < 30 }
        /// A year in the name, or an hour long and not an episode.
        var film: Bool { item.detail.map { Int($0) != nil } ?? (length >= 3600) }
    }
    nonisolated private static func watching(_ f: [Fact]) -> [Item] { f.filter(\.watching).sorted { ($0.user.lastPlayed ?? .distantPast) > ($1.user.lastPlayed ?? .distantPast) }.map(\.item) }
    /// The large picture already stands for the first one, unless that would leave a single card on the shelf.
    nonisolated private static func shelf(_ on: [Item]) -> [Item] { Array((on.count > 2 ? on.dropFirst() : on[...]).prefix(12)) }

    nonisolated private static func arrange(_ all: [Fact], _ top: [FolderCard], _ roots: [FolderNode], seed: UInt64) -> HomePage {
        let made = Set((try? FileManager.default.contentsOfDirectory(atPath: Paths.thumbs.path)) ?? []); func pictured(_ i: Item) -> Bool { made.contains(i.stem + ".jpg") }
        var p = HomePage(), dice = Dice(state: seed), on = watching(all)
        p.going = shelf(on); on = Array(on.prefix(3))
        p.folders = top.filter { $0.files > 0 }.map(\.path)

        // New: episodes that came together are one card. Films count together only when there are very many of them.
        var runs: [(folder: String, films: Bool, items: [Item])] = [], open: [String: Int] = [:]
        for f in all.prefix(600) {
            let i = f.item, k = i.folder
            if let r = open[k], runs[r].films == f.film, let last = runs[r].items.last, last.added.timeIntervalSince(i.added) < 86400 { runs[r].items.append(i) }
            else { if runs.count >= 40 { break }; open[k] = runs.count; runs.append((k, f.film, [i])) }
        }
        for r in runs where p.fresh.count < 16 {
            if r.items.count >= (r.films ? 8 : 3) {
                // The folder is one card, so a second run into it would be the same card again.
                if !p.fresh.contains(where: { $0.key == "folder:" + r.folder }) { p.fresh.append(.many(Arrival(folder: r.folder, items: r.items.filter(pictured) + r.items.filter { !pictured($0) }))) }
            } else { p.fresh += r.items.map(Fresh.one) }
        }
        p.lately = (all.first?.item.added ?? .distantPast) > Date().addingTimeInterval(-30 * 86400)

        // The large pictures: up to three being watched, then the newest, those with a picture first and one from each folder.
        var seen = Set(on.map(\.folder)); let next = all.prefix(200).filter { $0.untouched && ($0.film || seen.insert($0.item.folder).inserted) }
        let ranked = next.filter { pictured($0.item) && ($0.length == 0 || $0.length >= 300) } + next.filter { pictured($0.item) && $0.length > 0 && $0.length < 300 } + next.filter { !pictured($0.item) }
        p.hero = on + ranked.map(\.item).prefix(5 - on.count); if p.hero.isEmpty { p.hero = all.prefix(1).map(\.item) }

        // Not watched: another choice every day, films when there are enough.
        let shown = Set(p.hero.map(\.id) + p.fresh.map(\.key)), rest = all.filter { $0.untouched && !shown.contains($0.item.id) && $0.item.size > 40_000_000 }, films = rest.filter(\.film)
        p.films = films.count > 7
        let mixed = (p.films ? films : rest).shuffled(using: &dice).map(\.item)
        p.unseen = Array((mixed.filter(pictured) + mixed.filter { !pictured($0) }).prefix(14))

        // Folders where nothing was added or played for half a year. Those at the top of the Drive are on the page already.
        let since = Date().addingTimeInterval(-182 * 86400), busy = Set(all.filter { ($0.user.lastPlayed ?? .distantPast) > since }.map(\.item.folder))
        var old: [FolderCard] = []
        func look(_ n: FolderNode, _ depth: Int) {
            guard n.rank == 0, n.film == nil else { return }
            if depth > 0, n.newest < since, n.files > 2, !busy.contains(where: { $0 == n.path || $0.hasPrefix(n.path + "/") }) {
                let c = n.card, name = label(n.path)
                old.append(FolderCard(path: c.path, name: name.under.map { name.text + " · " + $0 } ?? name.text, count: c.count, files: c.files, here: c.here, folders: c.folders, bytes: c.bytes, newest: c.newest, film: c.film))
            } else { n.kids.forEach { look($0, depth + 1) } }
        }
        roots.forEach { look($0, 0) }
        // Folders with videos lead, because their pictures bring back what is in them; a name is not shown twice.
        old.shuffle(using: &dice); var names = Set<String>()
        p.old = Array((old.filter { $0.count > 0 } + old.filter { $0.count == 0 }).filter { names.insert($0.name).inserted }.prefix(14))
        p.loved = all.filter(\.user.favourite).sorted { ($0.user.lastPlayed ?? $0.item.added) > ($1.user.lastPlayed ?? $1.item.added) }.prefix(16).map(\.item)
        return p
    }
    /// "Season 1" or "Photos" says little without the name of the folder it is in.
    nonisolated static func label(_ path: String) -> (text: String, under: String?) {
        let parts = path.split(separator: "/").map(String.init); guard let last = parts.last else { return ("My Drive", nil) }
        let words = last.lowercased().split { !$0.isLetter }, plain: Set<String> = ["season", "series", "s", "disc", "disk", "cd", "part", "vol", "volume", "photos", "videos", "pictures", "images", "clips", "episodes", "extras", "new", "untitled", "folder", "files", "camera", "dcim"]
        return parts.count > 1 && words.allSatisfy { plain.contains(String($0)) } ? (parts[parts.count - 2], last) : (last, nil)
    }
    /// Chance that gives the same answer all day, so shelves do not change each time the page is opened.
    private struct Dice: RandomNumberGenerator { var state: UInt64
        mutating func next() -> UInt64 { state &+= 0x9E3779B97F4A7C15; var z = state; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) } }
}

// MARK: Shelves

/// These ask for the selection themselves, so choosing a card redraws cards and never the shelf or the page.
struct HomeCard: View { let item: Item; var body: some View { Card(item: item, selected: Model.shared.selection == item.id) } }
struct HomeFolder: View { let folder: FolderCard; var body: some View { FolderTile(folder: folder, selected: Model.shared.selection == "folder:" + folder.path) } }

/// The folders at the top of the Drive: two rows, and a way to the rest.
struct FolderShelf: View {
    static let lines = 2
    let width: CGFloat
    var body: some View {
        let model = Model.shared, all = model.topFolders.filter { $0.files > 0 }, shown = all.prefix(TileGrid.across(width) * Self.lines)
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                Heading(text: "My Drive") { model.place = .folder("") }
                LazyVGrid(columns: TileGrid.columns, spacing: TileGrid.rows) { ForEach(shown) { HomeFolder(folder: $0) } }
                if all.count > shown.count { Button("Show All \(all.count) Folders") { model.place = .folder("") }.buttonStyle(.link).font(Look.name).padding(.top, 4) }
            }.padding(.horizontal, Look.edge)
        }
    }
}

/// One card for a folder that got several videos together, so a new season is one card and not sixteen.
struct ArrivalCard: View {
    let arrival: Arrival
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let key = "folder:" + arrival.folder, selected = Model.shared.selection == key, name = HomeShelves.label(arrival.folder), n = arrival.items.count
        let kind = arrival.items.allSatisfy { $0.detail.map { Int($0) == nil } ?? false } ? "episodes" : "videos"
        VStack(alignment: .leading, spacing: 9) {
            // Two more cards look out from behind the picture. The whole keeps a card's shape, so names line up along the shelf.
            Color.clear.aspectRatio(16 / 9, contentMode: .fit).overlay {
                ZStack(alignment: .top) {
                    sheet(0.16).padding(.horizontal, 22); sheet(0.3).padding(.horizontal, 11).padding(.top, 6)
                    Picture(item: arrival.items[0], fills: true).clipShape(.rect(cornerRadius: Look.radius)).overlay { RoundedRectangle(cornerRadius: Look.radius).strokeBorder(Look.hairline) }.padding(.top, 12)
                }
            }
            .overlay { RoundedRectangle(cornerRadius: Look.radius + 4).strokeBorder(Color.accentColor, lineWidth: 3).padding(-4).opacity(selected ? 1 : 0).animation(Motion.select, value: selected) }
            // The shadows belong to plain shapes behind, which cost far less than one around the pictures. The deeper one fades in: a shadow that grows is drawn anew in every frame.
            .background { shade(0.22, 5, 2); shade(0.45, 14, 7).opacity(hover ? 1 : 0) }
            .scaleEffect(hover && !still ? Look.lift : 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(name.text).font(Look.name).lineLimit(2).multilineTextAlignment(.leading)
                Text([name.under, "\(n) new \(kind)"].compactMap(\.self).joined(separator: " · ")).font(Look.small).foregroundStyle(.secondary).lineLimit(1)
            }.padding(.horizontal, 2)
        }
        .contentShape(.rect).onHover { hover = $0 }.animation(Motion.or(still, Motion.hover), value: hover)
        .gesture(TapGesture().onEnded { Model.shared.selection = key; if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { open() } })
        .contextMenu { Button("Open") { open() } }.help(arrival.folder)
        .accessibilityElement(children: .combine).accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton).accessibilityAction { open() }
    }
    private func open() { Model.shared.place = .folder(arrival.folder) }
    private func shade(_ dark: Double, _ soft: CGFloat, _ down: CGFloat) -> some View { RoundedRectangle(cornerRadius: Look.radius).fill(.black.opacity(0.5)).padding(.top, 14).padding(1).shadow(color: .black.opacity(dark), radius: soft, y: down) }
    private func sheet(_ strength: Double) -> some View { RoundedRectangle(cornerRadius: Look.radius).fill(Color(nsColor: .windowBackgroundColor)).overlay { RoundedRectangle(cornerRadius: Look.radius).fill(.primary.opacity(strength)) } }
}

struct Shelf: View {
    let title: String, items: [Item], width: CGFloat; var ideal: CGFloat = 230; var shuffle: (() -> Void)?; var more: (() -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Heading(text: title, more: more)
                if let shuffle { Button(action: shuffle) { Image(systemName: "shuffle").font(.body.weight(.semibold)).foregroundStyle(.secondary).padding(4).contentShape(.rect) }.buttonStyle(.plain).help("Show Others").accessibilityLabel("Show others") }
            }.padding(.horizontal, Look.edge)
            PagingRow(items: items, width: width, ideal: ideal, key: \.id) { HomeCard(item: $0) }
        }
    }
}

/// Moves a sideways row to a place. The system's animated scrolling ignores a second request until the first has ended, so a quick second
/// click was lost; this one goes on, or turns round, in full flight and keeps its speed. The fingers can take the row from it at any moment.
@MainActor final class Glider: NSObject {
    fileprivate weak var scroll: NSScrollView?
    private var link: CADisplayLink?, x = 0.0, speed = 0.0, last = 0.0
    private(set) var goal: CGFloat?
    /// `place` is measured from the row's own beginning.
    func go(_ place: CGFloat, still: Bool = false) {
        guard let s = scroll, let d = s.documentView else { return }
        let c = s.contentView, near = -c.contentInsets.left, far = max(near, d.frame.width + c.contentInsets.right - c.bounds.width), to = min(far, near + place)
        if still { stop(); put(to); return }
        if goal == nil { x = c.bounds.minX; speed = 0 }
        goal = to; guard link == nil else { return }
        // The first step is taken now, so the row moves in the very frame of the click.
        last = CACurrentMediaTime(); step(1 / 120)
        link = s.window?.screen == nil ? NSScreen.main?.displayLink(target: self, selector: #selector(tick)) : s.displayLink(target: self, selector: #selector(tick))
        link?.preferredFrameRateRange = Motion.rate; link?.add(to: .main, forMode: .common)
    }
    /// After a change of size: ends any flight, whose goal was measured in the old size, and once the row is laid out makes sure that it stands right.
    func settle(_ place: CGFloat, _ done: @escaping @MainActor () -> Void = {}) {
        stop(); turn += 1; let now = turn
        Task { @MainActor in if now == turn { if goal == nil { go(place, still: true) }; done() } }
    }
    private var turn = 0
    func stop() { link?.invalidate(); link = nil; goal = nil; speed = 0 }
    @objc private func tick(_ l: CADisplayLink) { let t = l.targetTimestamp; step(min(0.05, max(0, t - last))); last = t }
    /// The exact path of the shared page spring, which does not swing past its goal.
    private func step(_ dt: Double) {
        guard let goal, scroll != nil else { stop(); return }
        let w = 2 * Double.pi / Motion.pageTime, d = x - goal, c = speed + w * d, e = exp(-w * dt)
        x = goal + (d + c * dt) * e; speed = (speed - w * c * dt) * e
        if abs(x - goal) < 0.3, abs(speed) < 20 { put(goal); stop() } else { put(x) }
    }
    private func put(_ x: CGFloat) { guard let s = scroll else { return }; s.contentView.scroll(to: .init(x: x, y: s.contentView.bounds.minY)); s.reflectScrolledClipView(s.contentView) }
}
/// Put behind a row's content, it tells the glider which scroller it is in.
struct GliderHook: NSViewRepresentable {
    let glider: Glider
    final class Hook: NSView { var glider: Glider?; override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window != nil { glider?.scroll = enclosingScrollView } } }
    func makeNSView(context: Context) -> Hook { let v = Hook(); v.glider = glider; return v }
    func updateNSView(_ v: Hook, context: Context) {}
}

/// Brings a flick to rest on a card. The system's own version drifts off the edge when the window changes size.
struct CardStops: ScrollTargetBehavior {
    let step: CGFloat
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        target.rect.origin.x = (target.rect.minX / step).rounded() * step }
}

/// The round button that moves a row, or the large picture, by one page.
struct RowArrow: View {
    let back: Bool, act: () -> Void
    var body: some View {
        Button(action: act) { Image(systemName: back ? "chevron.left" : "chevron.right").font(.body.weight(.bold)).foregroundStyle(.white).frame(width: 40, height: 40).contentShape(.circle) }
            .buttonStyle(.plain).background(.black.opacity(0.3), in: .circle).glassEffect(.regular.interactive(), in: .circle).environment(\.colorScheme, .dark).accessibilityLabel(back ? "Back" : "More").transition(.opacity)
    }
}

/// A row that moves sideways and always comes to rest with a card at the page's edge. Part of the next card shows that
/// there is more, and arrows appear while the pointer is on the row.
struct PagingRow<Entry: Identifiable, Cell: View>: View {
    let items: [Entry], width: CGFloat; var ideal: CGFloat = 230; var shape: CGFloat = 16 / 9; var key: ((Entry) -> String)?; @ViewBuilder let cell: (Entry) -> Cell
    /// Where the row stands and where it is going. Not state: only the two ends change what is drawn, so cards pass by without the row being made again.
    @MainActor private final class Stand { var first = 0, aim: Int?, step: CGFloat = 0; let glider = Glider() }
    private struct Ends: Equatable { var back = false, on = true }
    @State private var stand = Stand()
    @State private var ends = Ends()
    @State private var position = ScrollPosition(edge: .leading)
    @State private var hover = false
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var still
    private let air: CGFloat = 28               // room for a lifted card and its shadow
    var body: some View {
        let across = max(2, Int((width + Look.gap) / (ideal + Look.gap))), more = items.count > across
        let card = more ? (width + Look.edge - Look.gap * CGFloat(across)) / (CGFloat(across) + 0.22) : (width - Look.gap * CGFloat(across - 1)) / CGFloat(across)
        let step = card + Look.gap, last = max(0, items.count - across)
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: Look.gap) { ForEach(items) { cell($0).frame(width: card).transition(.opacity.combined(with: .scale(scale: still ? 1 : 0.92))) } }.padding(.vertical, air)
                // A card that moved to the front goes there, and the others close the gap or make room.
                .animation(Motion.or(still, Motion.glide), value: items.map(\.id)).background { GliderHook(glider: stand.glider) }
        }
        .contentMargins(.horizontal, Look.edge, for: .scrollContent)
        .scrollIndicators(.never).scrollTargetBehavior(CardStops(step: step)).scrollPosition($position).opacity(dim ? 0 : 1)
        .onScrollGeometryChange(for: Int.self) { Int((($0.contentOffset.x + $0.contentInsets.leading) / step).rounded()) } action: { guard stand.step == step || stand.step == 0 else { return }; stand.first = $1; if stand.aim == $1 { stand.aim = nil }; let e = Ends(back: $1 > 0, on: $1 < last); if e != ends { ends = e } }
        .onScrollPhaseChange { if $1 == .tracking || $1 == .interacting { stand.glider.stop(); stand.aim = nil } else if $1 == .idle, hover { ready(across) } }
        .overlay(alignment: .topLeading) { if hover, ends.back { arrow(true, card) { go(max(0, (stand.aim ?? stand.first) - across), step) } } }
        .overlay(alignment: .topTrailing) { if hover, more, ends.on { arrow(false, card) { go(min(last, (stand.aim ?? stand.first) + across), step) } } }
        .background { if let key { Follow(ids: items.map(key)) { n in let f = stand.aim ?? stand.first; if n < f || n >= f + across { go(min(last, n < f ? n : n - across + 1), step) } } } }
        .onHover { hover = $0; if $0 { ready(across) } }.animation(Motion.or(still, Motion.hover), value: hover).animation(Motion.or(still, Motion.hover), value: ends)
        // Cards change size with the window, and the row would otherwise be left between two of them.
        // Until it has been moved, its place is still counted in cards of the old size, so what is read then is not believed.
        .onChange(of: step, initial: true) { old, new in
            if old == new { stand.step = new; return }
            let n = min(last, stand.aim ?? stand.first); stand.aim = nil; stand.first = n; ends = Ends(back: n > 0, on: n < last); position.scrollTo(x: CGFloat(n) * new); stand.glider.settle(CGFloat(n) * new) { stand.step = new }
        }
        .onChange(of: items.first?.id) { if stand.first > 0 { go(0, step) } }
        .padding(.vertical, -air)
    }
    /// The next cards' pictures are read while the pointer rests on the row, so they do not pop in as the row moves.
    private func ready(_ across: Int) {
        let f = stand.aim ?? stand.first; guard items.count > across else { return }
        Pictures.shared.soon(items.indices.filter { $0 >= f + across && $0 <= f + across * 2 }.compactMap { (items[$0] as? Item) ?? (items[$0] as? Fresh)?.face })
    }
    private func go(_ n: Int, _ step: CGFloat) {
        stand.aim = n; stand.glider.go(CGFloat(n) * step, still: still)
        if still { dim = true; Task { withAnimation(Motion.fade) { dim = false } } }
    }
    private func arrow(_ back: Bool, _ card: CGFloat, _ act: @escaping () -> Void) -> some View { RowArrow(back: back, act: act).padding(.horizontal, 10).padding(.top, air + card / shape / 2 - 20) }
}

/// Brings the card chosen with the arrow keys into view. A view of its own, so a key press does not redraw every row.
private struct Follow: View {
    let ids: [String], go: (Int) -> Void
    var body: some View { Color.clear.onChange(of: HomeKeys.shared.target) { _, t in if let t, let n = ids.firstIndex(of: t) { go(n) } } }
}
