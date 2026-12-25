import Foundation
import CryptoKit

/// What decides whether Google's list is different from the one on screen.
struct Mark: Hashable { let id, path: String, size: Int64, second: Int
    init(_ f: DriveFile) { id = f.id; path = f.path; size = f.size; second = Int(f.modified.timeIntervalSince1970) } }

/// The whole library, sorted and grouped. Made away from the main thread, so the window never waits for it.
struct Catalog: @unchecked Sendable {
    var files: [Item] = [], items: [Item] = []             // everything, and the videos, in Google's order
    var byID: [String: Item] = [:]
    var newest: [Item] = [], rest: [Item] = []             // videos newest first; other files by kind and name
    var rank: [String: Int] = [:]                          // where each video comes when they are in order of name
    var videos: [String: [Item]] = [:], others: [String: [Item]] = [:]     // the same two orders, for each folder
    var nodes = ["": FolderNode("")], top: [FolderCard] = []
    var folders: [FolderNode] = []                         // every folder but the top one, in order of name
    var tree = 0                                           // the same number means the same folders in the same order
    var index = Index([], [])
    var made: [Item] = [], replaced: [Item] = []           // new here, and older versions of files that changed

    init() {}
    /// Files that did not change keep their old Item, so what is on screen stays as it is.
    init(_ rows: [DriveFile], old: [String: Item] = [:], states: [String: UserState], infos: [String: MediaInfo]) {
        var seen = Set<String>(minimumCapacity: rows.count), dirs: [String] = [], wanted: [(DriveFile, MediaInfo)] = [], slots: [Item?] = []
        // Google Drive allows several files with one name in one place. Copies of different sizes are all shown, because one
        // may be good and the other broken (`Exact` opens the right one); equal copies and empty twins are shown once.
        let real = Set(rows.lazy.filter { $0.size > 0 }.map(\.path))
        for f in rows.reversed() where (f.size != 0 || !real.contains(f.path)) && seen.insert(f.isFolder == true ? f.path : f.path + "\n\(f.size)").inserted {
            if f.isFolder == true { dirs.append(f.path); continue }
            let o = old[f.id], same = o.map { $0.size == f.size && abs($0.modified.timeIntervalSince(f.modified)) < 0.01 } ?? true
            if let o, same, o.path == f.path { slots.append(o); continue }
            // A new version of the same file: its old pictures and length no longer fit.
            if let o, !same { replaced.append(o) }
            slots.append(nil); wanted.append((f, same ? infos[f.id] ?? MediaInfo() : MediaInfo()))
        }
        made = Self.spread(wanted) { Item($0.0, user: states[$0.0.id] ?? UserState(), info: $0.1) }
        var next = made.makeIterator(); files = slots.map { $0 ?? next.next()! }
        let names = Self.sorted(files.filter { $0.kind == .video }) { (a: Item, b: Item) in
            let t = a.title.localizedStandardCompare(b.title); if t != .orderedSame { return t == .orderedAscending }
            // Episodes of one show share a title, so their numbers decide.
            let d = (a.detail ?? "").localizedStandardCompare(b.detail ?? ""); return d != .orderedSame ? d == .orderedAscending : a.file.localizedStandardCompare(b.file) == .orderedAscending
        }
        for k in [Kind.audio, .picture, .other] { rest += Self.sorted(files.filter { $0.kind == k }) { $0.file.localizedStandardCompare($1.file) == .orderedAscending } }
        var paths = Set<String>()
        for d in Set(files.lazy.map(\.folder)).union(dirs) { var p = d; while !p.isEmpty, paths.insert(p).inserted { p = (p as NSString).deletingLastPathComponent } }
        let full = files.reduce(into: Set<String>()) { $0.insert($1.folder) }.reduce(into: Set<String>()) { var p = $1; while $0.insert(p).inserted, !p.isEmpty { p = (p as NSString).deletingLastPathComponent } }
        folders = Self.sorted(Self.spread(Array(paths)) { p in let n = FolderNode(p); n.rank = n.name.hasPrefix(".") ? 2 : full.contains(p) ? 0 : 1; return n }) {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            let c = $0.name.localizedStandardCompare($1.name); return c != .orderedSame ? c == .orderedAscending : $0.path < $1.path
        }
        arrange(names, hidden: Set(states.lazy.filter(\.value.hidden).map(\.key)))
    }

    /// Counts the videos of a folder again after one of them was hidden or shown, and the difference in all folders above.
    @MainActor func recount(_ path: String) {
        guard let at = nodes[path] else { return }
        let seen = (videos[path] ?? []).filter { !$0.user.hidden }, more = seen.count - at.here; at.here = seen.count; at.single = seen.count == 1 ? seen[0] : nil
        var p = path; while true { nodes[p]?.videos += more; if p.isEmpty { break }; p = (p as NSString).deletingLastPathComponent }
    }

    /// Everything that follows from the files, the videos in order of name, the other files and the folders. Nothing here
    /// compares names, which is the slow part, so a snapshot that already holds those orders is ready in a moment.
    mutating func arrange(_ names: [Item], hidden: Set<String>) {
        items = files.filter { $0.kind == .video }
        byID = Dictionary(files.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        rank = Dictionary(names.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        newest = names.enumerated().sorted { $0.element.added != $1.element.added ? $0.element.added > $1.element.added : $0.offset < $1.offset }.map(\.element)
        videos = Dictionary(grouping: newest, by: \.folder); others = Dictionary(grouping: rest, by: \.folder)
        var h = Hasher()
        for (k, n) in folders.enumerated() { n.at = k; nodes[n.path] = n; h.combine(n.path) }
        tree = h.finalize()
        let up = folders.map { n in let u = nodes[(n.path as NSString).deletingLastPathComponent]!; u.kids.append(n); return u }
        for p in Set(videos.keys).union(others.keys) {
            let list = (videos[p] ?? []) + (others[p] ?? []), seen = (videos[p] ?? []).filter { !hidden.contains($0.id) }, at = nodes[p]!
            let newest = list.map(\.added).max() ?? .distantPast, weight = list.reduce(Int64(0)) { $0 + max(0, $1.size) }
            at.here = seen.count; at.single = seen.count == 1 ? seen[0] : nil
            var n = at; while true { n.videos += seen.count; n.files += list.count; n.bytes += weight; n.newest = max(n.newest, newest); if n.at < 0 { break }; n = up[n.at] }
        }
        top = nodes[""]!.kids.map(\.card).sorted { ($0.count > 0 ? 1 : 0, $0.files > 0 ? 1 : 0, $0.newest) > ($1.count > 0 ? 1 : 0, $1.files > 0 ? 1 : 0, $1.newest) }
        index = Index(newest + rest, folders)
    }

    /// The same work for many things, shared between the processor's cores.
    static func spread<A, B>(_ all: [A], step: Int = 64, _ f: @escaping (A) -> B) -> [B] {
        let parts = (all.count + step - 1) / step, lock = NSLock(); var done = [[B]](repeating: [], count: parts)
        DispatchQueue.concurrentPerform(iterations: parts) { k in
            let some = all[(k * step)..<min(all.count, (k + 1) * step)].map(f); lock.withLock { done[k] = some }
        }
        return done.flatMap { $0 }
    }
    /// Comparing names the way Finder does is slow, so the pieces are sorted side by side and then joined.
    private static func sorted<T>(_ all: [T], _ less: @escaping (T, T) -> Bool) -> [T] {
        guard all.count > 400 else { return all.sorted(by: less) }
        let size = (all.count + 7) / 8
        var runs = spread(stride(from: 0, to: all.count, by: size).map { Array(all[$0..<min(all.count, $0 + size)]) }, step: 1) { $0.sorted(by: less) }
        while runs.count > 1 {
            let pairs = stride(from: 0, to: runs.count, by: 2).map { (runs[$0], $0 + 1 < runs.count ? runs[$0 + 1] : []) }
            runs = spread(pairs, step: 1) { a, b in
                var out: [T] = [], i = 0, j = 0; out.reserveCapacity(a.count + b.count)
                while i < a.count, j < b.count { if less(b[j], a[i]) { out.append(b[j]); j += 1 } else { out.append(a[i]); i += 1 } }
                return out + a[i...] + b[j...]
            }
        }
        return runs[0]
    }
}

/// The saved list, history and lengths, read once when the app opens.
struct Saved: @unchecked Sendable {
    let states: [String: UserState]?, infos: [String: MediaInfo], shelf: Catalog
    static func read<T: Decodable>(_ u: URL, _ t: T.Type) -> T? { (try? Data(contentsOf: u)).flatMap { decode($0, t) } }
    private static func decode<T: Decodable>(_ d: Data, _ t: T.Type) -> T? { let j = JSONDecoder(); j.dateDecodingStrategy = .secondsSince1970; return try? j.decode(t, from: d) }
    init() {
        let list = (try? Data(contentsOf: Paths.list)) ?? Data(), had = Self.read(Paths.state, [String: UserState].self)
        states = had; infos = Self.read(Paths.info, [String: MediaInfo].self) ?? [:]
        if let s = Snapshot.read(list, states: had ?? [:], infos: infos) { shelf = s; return }
        let rows = Self.decode(list, [DriveFile].self) ?? []
        var s = Catalog(rows, states: had ?? [:], infos: infos); s.made = []          // they were made with the history already in hand
        if !rows.isEmpty { Snapshot.write(s, of: list) }
        shelf = s
    }
}

/// The search words of the whole library in one long text, so a letter is one pass over memory and no strings are touched.
/// The answer to the last search is kept: "harb" can only be found where "har" was.
final class Index: @unchecked Sendable {
    struct Found { var folders: [FolderNode] = [], items: [Item] = [] }
    /// Many keys, end to end with a zero byte after each.
    private struct Text {
        var bytes: [UInt8] = [], ends: [Int] = []
        init(_ keys: [String]) {
            bytes.reserveCapacity(keys.count * 90); ends.reserveCapacity(keys.count)
            for k in keys { bytes.append(contentsOf: k.utf8); ends.append(bytes.count); bytes.append(0) }
        }
        func with(_ w: [UInt8], among some: [Int]?) -> [Int] {
            bytes.withUnsafeBufferPointer { b in
                guard let base = b.baseAddress else { return [] }
                if let some { return some.filter { k in let from = k == 0 ? 0 : ends[k - 1] + 1; return memmem(base + from, ends[k] - from, w, w.count) != nil } }
                var out: [Int] = [], from = 0, k = 0
                while from < b.count, let hit = memmem(base + from, b.count - from, w, w.count) {
                    let at = base.distance(to: hit.assumingMemoryBound(to: UInt8.self)); while ends[k] <= at { k += 1 }
                    out.append(k); from = ends[k] + 1; k += 1
                }
                return out
            }
        }
    }
    private let items: [Item], folders: [FolderNode], itemText: Text, folderText: Text
    private let lock = NSLock(); private var last: (words: [String], items: [Int], folders: [Int]) = ([], [], [])
    init(_ i: [Item], _ f: [FolderNode]) { items = i; folders = f; itemText = Text(i.map(\.searchKey)); folderText = Text(f.map(\.key)) }

    /// Things that hold every word, in the order they were given. `inside` is a folder's path with a slash after it, or nothing.
    func find(_ words: [String], inside: String = "") -> Found {
        let old = lock.withLock { last }, narrower = !old.words.isEmpty && old.words.allSatisfy { o in o.utf8.allSatisfy { $0 < 128 } && words.contains { $0.contains(o) } }
        var a: [Int]? = narrower ? old.items : nil, b: [Int]? = narrower ? old.folders : nil
        for w in words {
            if w.utf8.allSatisfy({ $0 < 128 && $0 > 0 }) { let u = Array(w.utf8); a = itemText.with(u, among: a); b = folderText.with(u, among: b) }
            else {
                // Letters of other scripts join up, so those words are compared as text.
                func holds<T>(_ some: [Int], _ key: @escaping (T) -> String, _ all: [T]) -> [Int] { zip(some, Catalog.spread(some, step: 256) { key(all[$0]).contains(w) }).filter(\.1).map(\.0) }
                a = holds(a ?? Array(items.indices), \.searchKey, items); b = holds(b ?? Array(folders.indices), \.key, folders)
            }
        }
        lock.withLock { last = (words, a ?? [], b ?? []) }
        let i = (a ?? []).map { items[$0] }, f = (b ?? []).map { folders[$0] }
        return inside.isEmpty ? Found(folders: f, items: i) : Found(folders: f.filter { $0.path.hasPrefix(inside) }, items: i.filter { $0.path.hasPrefix(inside) })
    }
}

/// The arranged library in a form that only has to be read, which takes a fraction of the time that decoding and sorting
/// the list takes. It is never a source of its own: it names the exact list, program and language it was made from, and
/// when any of these differ, or one byte of it is damaged, the list is read instead and a new snapshot is made.
enum Snapshot {
    static let file = Paths.support.appending(path: "shelf.bin")
    private static let version = 1
    private static func seal(_ list: Data) -> [UInt8] {
        let app = Bundle.main.executableURL.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path) }
        var h = SHA256(); h.update(data: list)
        h.update(data: Data("\(version) \(Locale.current.identifier) \((app?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) \(app?[.size] as? Int ?? 0)".utf8)); return Array(h.finalize())
    }

    static func write(_ c: Catalog, of list: Data) {
        var o: [UInt8] = []; o.reserveCapacity(list.count * 2)
        func n<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { o.append(contentsOf: $0) } }
        /// A text that is the same as another one, or missing, is only a mark.
        func s(_ t: String?, like: String? = nil) {
            guard let t else { n(UInt32.max); return }; if t == like { n(UInt32.max - 1); return }
            n(UInt32(t.utf8.count)); o.append(contentsOf: t.utf8)
        }
        n(UInt32(c.folders.count)); for f in c.folders { s(f.path); s(f.key); n(UInt8(f.rank)) }
        n(UInt32(c.files.count))
        for i in c.files {
            s(i.id); s(i.path); s(i.file); n(Int32(c.nodes[i.folder]?.at ?? -1)); s(i.title, like: i.file); s(i.detail); s(i.quality); s(i.searchKey)
            n(i.size); n(i.added.timeIntervalSinceReferenceDate.bitPattern); n(i.modified.timeIntervalSinceReferenceDate.bitPattern); n(i.kind.rawValue)
        }
        let place = Dictionary(c.files.enumerated().map { (ObjectIdentifier($1), UInt32($0)) }, uniquingKeysWith: { a, _ in a })
        for l in [c.items.sorted { c.rank[$0.id, default: 0] < c.rank[$1.id, default: 0] }, c.rest] { n(UInt32(l.count)); for i in l { n(place[ObjectIdentifier(i)] ?? 0) } }
        var all = Data(seal(list)); all.append(contentsOf: SHA256.hash(data: o)); all.append(contentsOf: o)
        try? all.write(to: file, options: .atomic); try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func read(_ list: Data, states: [String: UserState], infos: [String: MediaInfo]) -> Catalog? {
        guard let all = try? Data(contentsOf: file), all.count > 64, all.prefix(32).elementsEqual(seal(list)), all[32..<64].elementsEqual(SHA256.hash(data: all[64...])) else { return nil }
        return all.withUnsafeBytes { b in
            var at = 64, good = true
            func n<T: FixedWidthInteger>(_: T.Type) -> T { guard good, b.count - at >= MemoryLayout<T>.size else { good = false; return 0 }; defer { at += MemoryLayout<T>.size }; return T(littleEndian: b.loadUnaligned(fromByteOffset: at, as: T.self)) }
            func s(like: String? = nil) -> String? {
                let k = n(UInt32.self); if k == .max { return nil }; if k == .max - 1 { return like }
                guard good, b.count - at >= Int(k) else { good = false; return nil }
                defer { at += Int(k) }; return String(decoding: b[at..<at + Int(k)], as: UTF8.self)
            }
            /// How many follow. No more than there are bytes left, so a wrong number cannot ask for all the memory there is.
            func count() -> Int { let k = Int(n(UInt32.self)); if k > b.count - at { good = false }; return good ? k : 0 }
            var c = Catalog()
            for _ in 0..<count() { let p = s() ?? "", f = FolderNode(p, key: s() ?? ""); f.rank = Int(n(UInt8.self)); c.folders.append(f) }
            let many = count(); c.files.reserveCapacity(many)
            for _ in 0..<many {
                guard let id = s(), let path = s(), let file = s() else { return nil }
                let f = Int(n(Int32.self)); guard f < c.folders.count else { return nil }
                let title = s(like: file) ?? file, detail = s(), quality = s(), key = s() ?? "", size = n(Int64.self)
                let added = Date(timeIntervalSinceReferenceDate: Double(bitPattern: n(UInt64.self))), modified = Date(timeIntervalSinceReferenceDate: Double(bitPattern: n(UInt64.self)))
                guard let kind = Kind(rawValue: n(UInt8.self)) else { return nil }
                c.files.append(Item(id: id, path: path, file: file, folder: f < 0 ? "" : c.folders[f].path, title: title, detail: detail, quality: quality, size: size, added: added, modified: modified, kind: kind, searchKey: key, user: states[id] ?? UserState(), info: infos[id] ?? MediaInfo()))
            }
            var lists: [[Item]] = []
            for _ in 0..<2 { let k = (0..<count()).map { _ in Int(n(UInt32.self)) }; guard k.allSatisfy({ $0 < c.files.count }) else { return nil }; lists.append(k.map { c.files[$0] }) }
            guard good, at == b.count, lists[0].count + lists[1].count == c.files.count else { return nil }
            c.rest = lists[1]; c.arrange(lists[0], hidden: Set(states.lazy.filter(\.value.hidden).map(\.key))); return c
        }
    }
}
