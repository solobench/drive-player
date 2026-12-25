import Foundation
import AppKit
import Observation

enum Place: Hashable { case home, all, continuing, unwatched, favourites, hidden, folder(String) }
enum SortBy: String, CaseIterable { case newest = "Newest first", oldest = "Oldest first", name = "Name", longest = "Longest", shortest = "Shortest", largest = "Largest" }
enum Lengths: String, CaseIterable { case any = "Any length", short = "Under 20 minutes", medium = "20 to 60 minutes", long = "Over an hour" }

/// One folder of the Google Drive tree, exactly as Google shows it.
final class FolderNode: Identifiable { let path: String, name: String, key: String; var kids: [FolderNode] = []; var videos = 0, files = 0, here = 0; var bytes: Int64 = 0; var newest = Date.distantPast
    /// Its place among all folders when they are in order of name; the top one is before them all.
    var at = -1
    /// The one video of a folder that holds just that (a film in a folder of its own); such a folder can be shown as the film itself.
    var single: Item?; var film: Item? { videos == 1 ? single : nil }
    init(_ p: String, key k: String? = nil) { path = p; name = (p as NSString).lastPathComponent; key = k ?? plain(name) }
    /// Empty folders and hidden dot-folders go last.
    var rank = 0
    var id: String { path }; var children: [FolderNode]? { kids.isEmpty ? nil : kids }
    var card: FolderCard { FolderCard(path: path, name: name, count: videos, files: files, here: here, folders: kids.count, bytes: bytes, newest: newest, film: film) } }
struct FolderCard: Identifiable, Hashable { let path: String, name: String, count: Int, files: Int, here: Int, folders: Int, bytes: Int64, newest: Date; var film: Item? = nil; var id: String { path }
    /// What opening it shows, so the number under a folder matches what is inside.
    var note: String {
        func n(_ k: Int, _ w: String) -> String { "\(k) \(w)\(k == 1 ? "" : "s")" }
        if here > 0 { return folders > 0 ? n(here, "video") + ", " + n(folders, "folder") : n(here, "video") }
        if folders > 0 { return count > 0 ? n(folders, "folder") + ", " + n(count, "video") + " inside" : n(folders, "folder") }
        return files == 0 ? "Empty" : n(files, "item")
    } }
/// A folder that received new videos lately.
struct Arrival: Identifiable { let folder: String; let items: [Item]; var id: String { folder } }
struct Batch: Identifiable, Equatable { let id: String; let title: String?; let items: [Item]
    /// The very same videos, so a page that did not change is not drawn again.
    static func == (a: Batch, b: Batch) -> Bool { a.id == b.id && a.title == b.title && a.items.count == b.items.count && zip(a.items, b.items).allSatisfy { $0 === $1 } }
    /// Documents and sound have no picture, so they get small tiles instead of cards.
    var compact: Bool { id == "Music and sound" || id == "Other files" }
    var photos: Bool { id == "Pictures" } }

@MainActor @Observable final class Model {
    static let shared = Model()
    private(set) var items: [Item] = []                   // videos
    private(set) var files: [Item] = []                   // every file on the Drive
    @ObservationIgnored private var shelf = Catalog()
    private(set) var byID: [String: Item] = [:]
    private(set) var loaded = false
    private(set) var folders: [FolderNode] = []           // the top of the folder tree
    /// Nothing on the Drive, or nothing read yet. A view that asks this is not drawn again when one file more arrives.
    private(set) var empty = true

    // What is on screen
    var place: Place = .home { didSet { if place != oldValue {
        if !travelling { back.append(oldValue); if back.count > 60 { back.removeFirst() }; ahead = [] }
        settingUp = true; searchHere = false; query = ""; selection = nil; only4K = false; lengths = .any; onlyUnwatched = false; settingUp = false; rebuild() } } }
    /// One new page is arranged once, not again for every choice that is put back.
    @ObservationIgnored private var settingUp = false
    private(set) var back: [Place] = []
    private(set) var ahead: [Place] = []
    @ObservationIgnored private var travelling = false
    /// How far down each page was, so going back lands where the user left.
    @ObservationIgnored var depth: [Place: CGFloat] = [:]
    /// Search only inside the open folder.
    var searchHere = false { didSet { if searchHere != oldValue { rebuild() } } }
    /// Videos whose length is not known yet, so the length choices leave them out.
    private(set) var unmeasured = 0
    var query = "" { didSet { if query != oldValue { scheduleRebuild() } } }
    var sort: SortBy { didSet { defaults.set(sort.rawValue, forKey: "sort"); rebuild() } }
    var lengths: Lengths = .any { didSet { rebuild() } }
    var onlyUnwatched = false { didSet { rebuild() } }
    var only4K = false { didSet { rebuild() } }
    var asList: Bool { didSet { defaults.set(asList, forKey: "asList") } }
    var cardWidth: Double { didSet { defaults.set(cardWidth, forKey: "cardWidth") } }
    var picturesHidden: Bool { didSet { defaults.set(picturesHidden, forKey: "picturesHidden") } }
    var selection: String? { didSet { if selection != oldValue { Warm.shared.selected(selection.flatMap { byID[$0] }); if let s = selection, s.hasPrefix("folder:") { prepare(.folder(String(s.dropFirst(7)))) } } } }
    private(set) var groups: [Batch] = []
    private(set) var flat: [Item] = []
    private(set) var subfolders: [FolderCard] = []
    private(set) var counts: [Place: Int] = [:]

    private(set) var refreshing = false
    private(set) var lastRefresh: Date?
    private(set) var newSince: Date
    var problem: Problem?
    var signingIn = false
    /// The welcome page is up, because this Mac is not connected to Google Drive yet.
    private(set) var welcome = Setup.needed
    @ObservationIgnored private(set) var signInStopped = false
    @ObservationIgnored private var asking: Process?
    var details = false
    private(set) var newest: [Item] = []
    private(set) var topFolders: [FolderCard] = []
    var hasVideos: Bool { onlyUnwatched || only4K || lengths != .any || flat.prefix(400).filter { $0.kind == .video }.count > 6 }
    var placeName: String {
        switch place { case .home: "Home"; case .all: "All Videos"; case .continuing: "Continue Watching"; case .unwatched: "Not Watched"; case .favourites: "Favourites"; case .hidden: "Hidden"
        case .folder(let p): p.isEmpty ? "My Drive" : (p as NSString).lastPathComponent }
    }
    /// Back to where the user was, like Finder's back button.
    func goBack() {
        if !query.isEmpty { query = ""; return }
        guard let p = back.popLast() else { return }; ahead.append(place); travel(p)
    }
    func goForward() { guard let p = ahead.popLast() else { return }; back.append(place); travel(p) }
    private(set) var returning = false
    private func travel(_ p: Place) { travelling = true; returning = true; place = p; travelling = false; Task { try? await Task.sleep(for: .milliseconds(400)); returning = false } }
    func goUp() { if case .folder(let p) = place, !p.isEmpty { place = .folder((p as NSString).deletingLastPathComponent) } }
    var canGoUp: Bool { if case .folder(let p) = place { return !p.isEmpty }; return false }
    func reveal(_ i: Item) { query = ""; place = .folder(i.folder); selection = i.id }
    func resize(_ d: Double) { cardWidth = min(460, max(160, cardWidth + d)) }
    func solved() { if problem != .signIn { problem = nil } }
    var viewing: Item?                                    // the photo filling the window
    func view(_ i: Item) { viewing = i; selection = i.id }
    var watching = false                                  // the player window is open

    @ObservationIgnored private var lastSeen: Set<Mark>?
    @ObservationIgnored private var saved: Task<Saved, Never>!
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var states: [String: UserState] = [:]
    @ObservationIgnored private var infos: [String: MediaInfo] = [:]
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var saveState: DispatchWorkItem?
    @ObservationIgnored private var saveInfo: DispatchWorkItem?
    @ObservationIgnored private let disk = DispatchQueue(label: "disk", qos: .utility)

    init() {
        sort = SortBy(rawValue: defaults.string(forKey: "sort") ?? "") ?? .newest
        asList = defaults.bool(forKey: "asList")
        let w = defaults.double(forKey: "cardWidth"); cardWidth = w == 0 ? 290 : w
        picturesHidden = defaults.bool(forKey: "picturesHidden")
        newSince = defaults.object(forKey: "lastVisit") as? Date ?? Date().addingTimeInterval(-7 * 86400)
        // Reading starts here, before there is a window, so the list is usually ready for the first picture of it.
        saved = Task.detached(priority: .userInitiated) { Saved() }
    }

    // MARK: Loading

    /// Shows the saved list straight away; the refresh happens behind it.
    func start() {
        Task {
            let old = await saved.value
            if old.states == nil, FileManager.default.fileExists(atPath: Paths.state.path) {
                // Never overwrite a history file we could not read.
                try? FileManager.default.moveItem(at: Paths.state, to: Paths.support.appending(path: "state-damaged-\(Int(Date().timeIntervalSince1970)).json"))
            }
            states = old.states ?? [:]; infos = old.infos
            show(old.shelf); loaded = true; saved = nil
            await refresh()
        }
    }

    private func show(_ new: Catalog) {
        for o in new.replaced { Pictures.shared.drop(o); infos[o.id] = nil }
        // The user may have pressed something while the new list was being arranged.
        for i in new.made { if let u = states[i.id] { i.user = u }; if let n = infos[i.id] { i.info = n } }
        // A changed file keeps its ID, and lists of the same IDs count as equal, so these are emptied to make sure everyone looks again.
        if !new.replaced.isEmpty { files = []; items = []; newest = []; flat = []; groups = []; subfolders = []; topFolders = [] }
        let videos = items.count != new.items.count || new.made.contains { $0.kind == .video }, tree = shelf.tree
        shelf = new; changed(); files = new.files; items = new.items; byID = new.byID; if topFolders != new.top { topFolders = new.top }
        // The sidebar shows names only, so it stays as it is while the folders are the same.
        if tree != new.tree || folders.isEmpty { folders = new.nodes[""]!.kids }
        if empty != files.isEmpty { empty = files.isEmpty }
        rebuild(); if videos { Stories.shared.listChanged() }
    }

    func refreshIfOld(_ minutes: Double = 5) {
        if loaded, !refreshing, Date().timeIntervalSince(lastRefresh ?? .distantPast) > minutes * 60 { Task { await refresh() } }
    }

    func refresh() async {
        if demo { problem = nil; return }
        if welcome { return }
        if refreshing { return }
        refreshing = true; defer { refreshing = false }
        guard let rclone = Paths.tool("rclone") else { problem = .noRclone; return }
        let r = await run(rclone, ["lsjson", "gdrive:", "-R", "--fast-list", "-M", "--no-mimetype", "--contimeout", "15s", "--timeout", "60s", "--retries", "2"], timeout: 400)
        lastRefresh = Date()
        guard r.code == 0 else { problem = .from(r.err); return }
        let had = lastSeen
        let (files, seen, before) = await Task.detached(priority: .utility) { () -> ([DriveFile]?, Set<Mark>, Set<Mark>) in
            let f = Model.parse(r.out); return (f, Set((f ?? []).map(Mark.init)), had ?? Set((Saved.read(Paths.list, [DriveFile].self) ?? []).map(Mark.init)))
        }.value
        // An empty answer after a full list is far more likely a hiccup than a deleted library.
        guard let files, !(files.isEmpty && self.files.count > 5) else { problem = .other("Google Drive returned an empty list, so the saved one is still shown."); return }
        if problem == .offline || problem == .signIn { problem = nil }
        if case .other = problem { problem = nil }
        if problem == .noServer, await Server.isUp() { problem = nil }
        Pictures.shared.wake(); Stories.shared.pump()
        lastSeen = before
        if seen != before {
            let (old, st, inf) = (byID, states, infos)
            let new = await Task.detached(priority: .userInitiated) { let c = Catalog(files, old: old, states: st, infos: inf); c.replaced.forEach(Story.forget); return c }.value
            show(new); lastSeen = seen; tidyPictures(files)
            Exact.due = true
            disk.async { Model.write(files, Paths.list); if let d = try? Data(contentsOf: Paths.list) { Snapshot.write(new, of: d) } }
        }
        if Exact.due {
            // Files that share a name: from now on each one opens its own copy. Pictures that may show the other copy are made again.
            let moved = await Exact.update(files, rclone: rclone).compactMap { byID[$0] }
            for i in moved { i.lost = false; if i.kind == .video || Exact.place(i.id)?.size ?? 0 > 0 { Story.forget(i); Pictures.shared.forget(i) } else { Pictures.shared.again(i) } }
            if !moved.isEmpty { Stories.shared.listChanged() }
        }
        FinderFolder.update(files)
    }

    /// Removes prepared pictures of videos that are no longer on Google Drive. Watch history is never touched.
    private func tidyPictures(_ files: [DriveFile]) {
        guard files.count > 5 else { return }
        disk.async {
            let names = Set(files.map { Item.stem($0.id) })
            let fm = FileManager.default
            for d in (try? fm.contentsOfDirectory(at: Story.root, includingPropertiesForKeys: nil)) ?? [] where !d.lastPathComponent.hasPrefix(".") && !names.contains(d.lastPathComponent) { try? fm.removeItem(at: d) }
            for p in (try? fm.contentsOfDirectory(at: Paths.thumbs, includingPropertiesForKeys: nil)) ?? [] where p.pathExtension == "jpg" && !p.lastPathComponent.hasPrefix(".") && !names.contains(p.deletingPathExtension().lastPathComponent) && !p.lastPathComponent.contains(".part") { try? fm.removeItem(at: p) }
        }
    }
    /// Folders follow the chosen order too.
    private func arranged(_ k: [FolderNode]) -> [FolderCard] {
        k.sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            switch sort {
            case .newest where a.newest != b.newest: return a.newest > b.newest
            case .oldest where a.newest != b.newest: return a.newest < b.newest
            case .largest where a.bytes != b.bytes: return a.bytes > b.bytes
            default: return a.at < b.at
            }
        }.map(\.card)
    }
    /// Folders that got new videos in the last two weeks, newest first.
    var arrivals: [Arrival] {
        let since = Date().addingTimeInterval(-14 * 86400); var order: [String] = [], map: [String: [Item]] = [:]
        for i in newest { if i.added < since { break }; if map[i.folder] == nil { order.append(i.folder) }; map[i.folder, default: []].append(i) }
        return order.map { Arrival(folder: $0, items: map[$0]!) }
    }

    /// "2024-05-01T12:34:56.789Z", which is how Google writes every time. The general reader takes a hundred times as long.
    nonisolated static func quick(_ s: String) -> Date? {
        let b = Array(s.utf8); guard b.count == 24, b[4] == 45, b[7] == 45, b[10] == 84, b[13] == 58, b[16] == 58, b[19] == 46, b[23] == 90 else { return nil }
        func n(_ from: Int, _ k: Int) -> Int? { var v = 0; for c in b[from..<from + k] { guard (48...57).contains(c) else { return nil }; v = v * 10 + Int(c - 48) }; return v }
        guard let y = n(0, 4), let m = n(5, 2), let d = n(8, 2), let h = n(11, 2), let i = n(14, 2), let x = n(17, 2), let ms = n(20, 3), y > 1970, (1...12).contains(m), d >= 1, d <= 28 || (m != 2 && d <= 30), h < 24, i < 60, x < 60 else { return nil }
        // Days since 1 January 1970, counting years from March so that a leap day comes last.
        let a = m > 2 ? y : y - 1, e = a / 400, c = a - e * 400, days = e * 146097 + c * 365 + c / 4 - c / 100 + (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1 - 719468
        return Date(timeIntervalSince1970: Double(days * 86400 + h * 3600 + i * 60 + x) + Double(ms) / 1000)
    }
    nonisolated private static func parse(_ data: Data) -> [DriveFile]? {
        struct Row: Decodable { var Path: String; var Size: Int64; var ModTime: String; var ID: String?; var IsDir: Bool; var Metadata: [String: String]? }
        guard let rows = try? JSONDecoder().decode([Row].self, from: data) else { return nil }
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let g = ISO8601DateFormatter()
        func date(_ s: String?) -> Date? { s.flatMap { quick($0) ?? f.date(from: $0) ?? g.date(from: $0) } }
        let out: [DriveFile] = rows.map {
            let m = date($0.ModTime) ?? .distantPast
            return DriveFile(id: $0.ID ?? "path:" + $0.Path, path: $0.Path, size: $0.Size, modified: m, added: date($0.Metadata?["btime"]) ?? m, isFolder: $0.IsDir ? true : nil)
        }
        return out
    }

    // MARK: Arranging

    @ObservationIgnored private var typed = ContinuousClock.now
    /// Which search is the newest one, so that an older answer arriving late is thrown away.
    @ObservationIgnored private var search = 0
    private final class Answer: @unchecked Sendable { var found = Index.Found() }
    private func scheduleRebuild() {
        if settingUp { return }
        // One letter shows its results at once. Letters that come faster than the page can be drawn share one drawing.
        pending?.cancel(); search += 1; let quick = typed.duration(to: .now) < .milliseconds(60); typed = .now
        if !quick { seek(); return }
        pending = Task { try? await Task.sleep(for: .milliseconds(30)); if !Task.isCancelled { seek() } }
    }
    private var words: [String] { plain(query).split(separator: " ").map(String.init) }
    private var inside: String { if searchHere, case .folder(let p) = place, !p.isEmpty { return p + "/" }; return "" }
    /// Looks through the library away from the main thread. The answer nearly always comes within a millisecond, and waiting that long
    /// saves drawing the page twice; if it takes longer the page shows it when it is there.
    private func seek() {
        let w = words, turn = search; if w.isEmpty { rebuild(); return }
        let index = shelf.index, inside = inside, a = Answer(), work = DispatchWorkItem(qos: .userInteractive) { a.found = index.find(w, inside: inside) }
        DispatchQueue.global(qos: .userInteractive).async(execute: work)
        if work.wait(timeout: .now() + .milliseconds(4)) == .success { rebuild(a.found) }
        else { work.notify(queue: .main) { MainActor.assumeIsolated { if turn == self.search { self.rebuild(a.found) } } } }
    }

    /// The lists that pages are made from, and the pages themselves, kept until the library or something the user did changes them.
    private struct Lists { let all: [Item], going: [Item], unwatched: [Item], favourites: [Item], hidden: [Item] }
    private struct Page { let tiles: [FolderCard], groups: [Batch], flat: [Item], unmeasured: Int, made = Date() }
    @ObservationIgnored private var lists: Lists?
    @ObservationIgnored private var pages: [String: Page] = [:]
    private func changed() { lists = nil; pages = [:] }
    private func sorted() -> Lists {
        if let lists { return lists }
        var all: [Item] = [], going: [Item] = [], unwatched: [Item] = [], favourites: [Item] = [], hidden: [Item] = []; all.reserveCapacity(shelf.newest.count)
        for i in shelf.newest {
            let u = i.user; if u.hidden { hidden.append(i); continue }
            all.append(i); if i.inProgress { going.append(i) } else if !u.finished { unwatched.append(i) }; if u.favourite { favourites.append(i) }
        }
        let l = Lists(all: all, going: going, unwatched: unwatched, favourites: favourites, hidden: hidden); lists = l; return l
    }
    /// Arranges a folder the user is likely to open next, and reads the pictures at its top.
    private func prepare(_ p: Place) {
        Task { if place != p, case .folder(let f) = p, let n = shelf.nodes[f], n.files > 0 { Pictures.shared.soon(Array(arrange(p, [], nil).flat.prefix(24))) } }
    }

    private static let months: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MMMM yyyy"; return f }()
    func rebuild() { rebuild(nil) }
    private func rebuild(_ found: Index.Found?) {
        if settingUp { return }
        search += 1; pending?.cancel(); let l = sorted(), p = arrange(place, words, found)
        // Only what is really different is set, because each of these draws the views that show it again.
        let now: [Place: Int] = [.all: l.all.count, .continuing: l.going.count, .unwatched: l.unwatched.count, .favourites: l.favourites.count, .hidden: l.hidden.count]
        if counts != now { counts = now }; if newest != l.all { newest = l.all }; if unmeasured != p.unmeasured { unmeasured = p.unmeasured }
        if subfolders != p.tiles { subfolders = p.tiles }; if groups != p.groups { groups = p.groups }; if flat != p.flat { flat = p.flat }
    }
    private func arrange(_ place: Place, _ words: [String], _ found: Index.Found?) -> Page {
        let l = sorted(), free = lengths == .any && !onlyUnwatched && !only4K && words.isEmpty && sort != .longest && sort != .shortest, key = "\(sort) \(place)"
        // The headings Today and Yesterday do not stay true for ever.
        if free, let p = pages[key], Date().timeIntervalSince(p.made) < 600, Calendar.current.isDateInToday(p.made) { return p }
        var list: [Item], others: [Item] = [], tiles: [FolderCard] = []
        switch place {
        case .home, .all: list = l.all
        case .continuing: list = l.going
        case .unwatched: list = l.unwatched
        case .favourites: list = l.favourites
        case .hidden: list = l.hidden
        case .folder(let p):
            if words.isEmpty { tiles = arranged(shelf.nodes[p]?.kids ?? []) }
            list = (shelf.videos[p] ?? []).filter { !$0.user.hidden }; others = (shelf.others[p] ?? []).filter { !$0.user.hidden }
        }
        if !words.isEmpty {
            let f = found ?? shelf.index.find(words, inside: inside)
            if place == .hidden { list = f.items.filter { $0.kind == .video && $0.user.hidden } }
            else {
                tiles = arranged(f.folders)
                // The videos come first in every answer, then the other files.
                let shown = f.items.filter { !$0.user.hidden }, cut = shown.firstIndex { $0.kind != .video } ?? shown.count
                list = Array(shown[..<cut]); others = Array(shown[cut...])
            }
        }
        let extras = only4K || onlyUnwatched || lengths != .any ? [] : others
        if onlyUnwatched { list = list.filter { !$0.user.finished && !$0.inProgress } }
        if only4K { list = list.filter(\.is4K) }
        let unmeasured = lengths == .any && sort != .longest && sort != .shortest ? 0 : list.filter { $0.info.duration == 0 }.count
        switch lengths {
        case .any: break
        case .short: list = list.filter { $0.info.duration > 0 && $0.info.duration < 1200 }
        case .medium: list = list.filter { $0.info.duration >= 1200 && $0.info.duration <= 3600 }
        case .long: list = list.filter { $0.info.duration > 3600 }
        }
        // Every list here comes in the order "newest first, then by name", worked out once when the library changed.
        func byName(_ a: Item, _ b: Item) -> Bool { shelf.rank[a.id, default: 0] < shelf.rank[b.id, default: 0] }
        if place == .continuing, words.isEmpty { list.sort { ($0.user.lastPlayed ?? .distantPast) > ($1.user.lastPlayed ?? .distantPast) } }
        else {
            switch sort {
            case .newest: break
            case .oldest: list.sort { $0.added != $1.added ? $0.added < $1.added : byName($0, $1) }
            case .name: list.sort(by: byName)
            case .longest: list.sort { $0.info.duration > $1.info.duration }
            case .shortest: list.sort { ($0.info.duration == 0 ? .infinity : $0.info.duration) < ($1.info.duration == 0 ? .infinity : $1.info.duration) }
            case .largest: list.sort { $0.size > $1.size }
            }
        }
        let byDate = (sort == .newest || sort == .oldest) && (place != .continuing || !words.isEmpty)
        var new: [Batch]
        if byDate {
            let cal = Calendar.current, now = Date(), today = cal.startOfDay(for: now), tomorrow = cal.date(byAdding: .day, value: 1, to: today)!, yesterday = cal.date(byAdding: .day, value: -1, to: today)!, week = now.addingTimeInterval(-7 * 86400)
            var order: [String] = [], map: [String: [Item]] = [:], month = DateInterval(start: .distantPast, duration: 0), name = ""
            for i in list {
                let k: String, t = i.added
                if t >= today && t < tomorrow { k = "Today" } else if t >= yesterday && t < today { k = "Yesterday" } else if t > week { k = "This week" }
                else {
                    // The list is in date order, so the same month is asked for many times in a row.
                    if t < month.start || t >= month.end || name.isEmpty { month = cal.dateInterval(of: .month, for: t) ?? month; name = Self.months.string(from: t) }
                    k = name
                }
                if map[k] == nil { order.append(k) }; map[k, default: []].append(i)
            }
            // Months only help when each holds a few videos; otherwise the page is mostly headings.
            if list.count >= order.count * 4 { new = order.map { Batch(id: $0, title: $0, items: map[$0]!) } }
            else { new = list.isEmpty ? [] : [Batch(id: "all", title: tiles.isEmpty ? nil : "Videos", items: list)] }
        } else { new = list.isEmpty ? [] : [Batch(id: "all", title: nil, items: list)] }
        for (k, t) in [(Kind.audio, "Music and sound"), (.picture, "Pictures"), (.other, "Other files")] {
            let some = extras.filter { $0.kind == k }; if !some.isEmpty { new.append(Batch(id: t, title: t, items: some)) }
        }
        let page = Page(tiles: tiles, groups: new, flat: extras.isEmpty ? list : list + extras, unmeasured: unmeasured)
        if free { if pages.count > 40 { pages = [:] }; pages[key] = page }
        return page
    }

    /// Everything the arrow keys can land on, row by row. Folders use the id "folder:<path>".
    func rows(_ columns: Int, tiles: Int, photos: Int) -> [[String]] {
        func cut(_ ids: [String], _ n: Int) -> [[String]] { stride(from: 0, to: ids.count, by: n).map { Array(ids[$0..<min(ids.count, $0 + n)]) } }
        return cut(subfolders.map { "folder:" + $0.path }, tiles) + groups.flatMap { cut($0.items.map(\.id), $0.photos ? photos : $0.compact ? tiles : columns) }
    }

    func isNew(_ i: Item) -> Bool { i.added > newSince && i.user.lastPlayed == nil && !i.user.finished }

    // MARK: What the user does

    func update(_ i: Item, rebuildList: Bool = true, _ change: (inout UserState) -> Void) {
        let hidden = i.user.hidden; change(&i.user); states[i.id] = i.user; changed()
        // Folders count what can be seen, and one with a single video is that film: hiding changes both.
        if i.user.hidden != hidden, i.kind == .video { shelf.recount(i.folder); topFolders = topFolders.map { shelf.nodes[$0.path]?.card ?? $0 } }
        saveState?.cancel()
        let w = DispatchWorkItem { [self] in let snap = states; disk.async { Model.write(snap, Paths.state) } }
        saveState = w; DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
        if rebuildList { rebuild() }
    }
    /// A change the user made by hand, so ⌘Z can take it back.
    func change(_ i: Item, _ name: String, _ f: (inout UserState) -> Void) {
        let before = i.user; update(i, f); undoable(i, name, before)
    }
    private func undoable(_ i: Item, _ name: String, _ before: UserState) {
        guard let u = NSApp?.mainWindow?.undoManager else { return }
        u.registerUndo(withTarget: self) { m in MainActor.assumeIsolated { let now = i.user; m.update(i) { $0 = before }; m.undoable(i, name, now) } }
        u.setActionName(name)
    }
    func learned(_ i: Item, _ info: MediaInfo) {
        i.info = info; infos[i.id] = info
        saveInfo?.cancel()
        let w = DispatchWorkItem { [self] in let snap = infos; disk.async { Model.write(snap, Paths.info) } }
        saveInfo = w; DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: w)
    }
    nonisolated private static func write<T: Encodable>(_ v: T, _ u: URL) {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970
        try? e.encode(v).write(to: u, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
    }
    func saveNow() {
        guard loaded else { return }        // quitting before the history is read must not overwrite it
        saveState?.cancel(); saveInfo?.cancel()
        let s = states, i = infos
        disk.sync { Model.write(s, Paths.state); Model.write(i, Paths.info) }
        defaults.set(Date(), forKey: "lastVisit")
    }
    func clearHistory() {
        for i in items where i.user.lastPlayed != nil || i.user.position > 0 { i.user.position = 0; i.user.lastPlayed = nil; states[i.id] = i.user }
        changed(); if let any = items.first { update(any) { _ in } } else { rebuild() }
    }
    func surprise() -> Item? {
        let pool = flat.filter { $0.kind == .video && !$0.user.finished }.isEmpty ? items.filter { !$0.user.hidden && !$0.user.finished } : flat.filter { $0.kind == .video && !$0.user.finished }
        guard let i = (pool.isEmpty ? flat : pool).randomElement() else { return nil }
        if !flat.contains(i) { place = .all }; selection = i.id; return i
    }
    func neighbours(of i: Item) -> (Item?, Item?) {
        // Looks for the nearest name on each side instead of sorting the whole folder. Equal names keep the folder's order.
        var before: (Item, Int)?, after: (Item, Int)?; let all = (i.kind == .video ? shelf.videos : shelf.others)[i.folder] ?? []
        guard !i.user.hidden, let mine = all.firstIndex(of: i) else { return (nil, nil) }
        func less(_ a: (Item, Int), _ b: (Item, Int)) -> Bool { let c = a.0.file.localizedStandardCompare(b.0.file); return c == .orderedSame ? a.1 < b.1 : c == .orderedAscending }
        for (k, o) in all.enumerated() where k != mine && o.kind == i.kind && !o.user.hidden {
            let x = (o, k); if less(x, (i, mine)) { if before.map({ less($0, x) }) ?? true { before = x } } else if after.map({ less(x, $0) }) ?? true { after = x }
        }
        return (before?.0, after?.0)
    }

    /// rclone opens Google's sign-in page itself. Its output contains the new sign-in, so all of it is thrown away.
    func signIn() async {
        guard await askGoogle() else { problem = .signIn; return }
        if Setup.byHand { _ = await run("/bin/launchctl", ["kickstart", "-k", "gui/\(getuid())/\(Server.label)"], timeout: 15) }
        else { await Task.detached { MainServer.stop(); MainServer.start() }.value; LeanServer.stop(); LeanServer.start() }
        problem = nil; await refresh()
    }
    private func askGoogle() async -> Bool {
        guard let rclone = Paths.tool("rclone"), !signingIn else { return false }
        signingIn = true; signInStopped = false; defer { signingIn = false; asking = nil }
        let r = await run(rclone, ["config", "update", "gdrive", "scope=drive.readonly"], timeout: 300, quality: .userInitiated, discard: true) { p in
            Task { @MainActor in let m = Model.shared; if m.signInStopped { p.terminate() } else if m.signingIn { m.asking = p } }
        }
        return r.code == 0
    }
    func cancelSignIn() { signInStopped = true; asking?.terminate() }
    /// The first sign-in. True when the library can open.
    func connect() async -> Bool {
        guard await askGoogle(), Setup.signedIn else { return false }
        problem = nil; welcome = false; LeanServer.start()
        if await !Server.ensure() { problem = await Server.why() }
        await refresh(); Pictures.shared.fillInBackground(); return true
    }
    func solve() {
        switch problem {
        case .signIn: Task { await signIn() }
        case .noVLC: NSWorkspace.shared.open(URL(string: "https://www.videolan.org/vlc/")!)
        case .noServer: Task { if await Server.ensure() { problem = nil } else { problem = await Server.why() } }
        default: problem = nil; Task { await refresh() }
        }
    }
}

/// Keeps the "Drive Videos" folder in Finder in step with the app's list.
enum FinderFolder {
    static func update(_ all: [DriveFile]) {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/DrivePlayer")
        guard let script = Bundle.main.url(forResource: "tree", withExtension: "pl") else { return }
        let index = dir.appending(path: "finder-list.tsv")
        let folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Drive Videos")
        guard FileManager.default.fileExists(atPath: script.path), FileManager.default.fileExists(atPath: folder.path) else { return }
        Task.detached(priority: .background) {
            let files = all.filter { $0.isFolder != true && Kind($0.path) == .video }; if files.isEmpty { return }
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
            let rows = files.filter { !$0.path.contains("\t") && !$0.path.contains("\n") }.map { "\($0.size)\t\($0.path)\t\(f.string(from: $0.added))" }
            do { try (rows.joined(separator: "\n") + "\n").write(to: index, atomically: true, encoding: .utf8) } catch { return }
            _ = await run("/usr/bin/perl", [script.path, index.path, folder.path], timeout: 60, quality: .background)
        }
    }
}

/// A make-believe library for looking at the screens: nothing is fetched and no server is started.
let demo = ProcessInfo.processInfo.environment["DP_DEMO"] != nil
