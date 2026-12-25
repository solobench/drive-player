import Foundation

/// Google Drive allows two folders, or two files, with the same name in the same place. The streaming server finds
/// files by name, so it can only ever hand out one of them. For the others the app runs a small read-only server of
/// its own that looks inside one exact folder (by its ID) and, where even that is not enough, at one exact size.
/// Nothing on Google Drive is changed.
enum Exact {
    struct Place: Codable, Hashable { var root = ""; var path: String; var size: Int64 = 0 }     // root "" is My Drive; size 0 is any size
    struct Row: Sendable { let id: String, path: String, size: Int64, isFolder: Bool }

    // MARK: Which files need it

    private static let file = Paths.support.appending(path: "exact.json")
    private static let lock = NSLock()
    nonisolated(unsafe) private static var places: [String: Place] = (try? JSONDecoder().decode([String: Place].self, from: Data(contentsOf: file))) ?? [:]
    /// The list changed, or the places were never worked out. Stays set until Google Drive has answered.
    @MainActor static var due = !FileManager.default.fileExists(atPath: file.path)
    static func place(_ id: String) -> Place? { lock.lock(); defer { lock.unlock() }; return places[id] }

    /// The topmost folders that share their name and place with another one: path, and the ID of each.
    static func doubles(_ files: [DriveFile]) -> [String: [String]] {
        var ids: [String: Set<String>] = [:]
        for f in files where f.isFolder == true && plain(f.id) { ids[f.path, default: []].insert(f.id) }
        let many = ids.filter { $0.value.count > 1 }
        return many.filter { p in !many.keys.contains { p.key.hasPrefix($0 + "/") } }.mapValues { $0.sorted() }
    }
    /// Works out every place. `inside` holds the contents of each folder from `doubles`, by the folder's ID.
    static func work(_ files: [DriveFile], inside: [String: [Row]]) -> [String: Place] {
        var at: [String: Place] = [:], folder: [String: String] = [:]
        for (root, rows) in inside { for r in rows where !r.isFolder { at[r.id] = Place(root: root, path: r.path) } }
        for f in files where f.isFolder == true && plain(f.id) { folder[f.path] = f.id }
        var same: [String: [DriveFile]] = [:]
        for f in files where f.isFolder != true { same[(at[f.id]?.root ?? "") + "\n" + (at[f.id]?.path ?? f.path), default: []].append(f) }
        for g in same.values where g.count > 1 && Set(g.map(\.size)).count > 1 {
            for f in g where f.size > 0 {
                var p = at[f.id] ?? Place(path: f.path)
                if p.root.isEmpty, let cut = f.path.lastIndex(of: "/"), let id = folder[String(f.path[..<cut])] { p = Place(root: id, path: String(f.path[f.path.index(after: cut)...])) }
                p.size = f.size; at[f.id] = p
            }
        }
        return at
    }
    /// Brings the places up to date with a new list. Returns the files whose place changed: their pictures came from another copy.
    static func update(_ files: [DriveFile], rclone: String) async -> Set<String> {
        var inside: [String: [Row]] = [:]
        for id in doubles(files).values.joined() {
            let r = await run(rclone, ["lsjson", remote(id), "-R", "--fast-list", "--no-mimetype", "--no-modtime", "--contimeout", "15s", "--timeout", "60s", "--retries", "2"], timeout: 200)
            struct Line: Decodable { var Path: String; var Size: Int64; var ID: String?; var IsDir: Bool }
            // Without an answer the places known from last time are kept.
            guard r.code == 0, let rows = try? JSONDecoder().decode([Line].self, from: r.out) else { return [] }
            inside[id] = rows.compactMap { l in l.ID.map { Row(id: $0, path: l.Path, size: l.Size, isFolder: l.IsDir) } }
        }
        await MainActor.run { due = false }
        return put(work(files, inside: inside))
    }
    private static func put(_ new: [String: Place]) -> Set<String> {
        lock.lock(); let old = places; places = new; lock.unlock()
        let first = !FileManager.default.fileExists(atPath: file.path); guard first || new != old else { return [] }
        if let d = try? JSONEncoder().encode(new) { try? d.write(to: file, options: .atomic); try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        return Set(new.filter { old[$0.key] != $0.value }.keys)
    }
    private static func plain(_ id: String) -> Bool { !id.isEmpty && id.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0 | 32) || $0 == 45 || $0 == 95 } }
    private static func remote(_ root: String) -> String { root.isEmpty ? "gdrive:" : "gdrive,root_folder_id=\(root):" }

    // MARK: Addresses

    /// Stands for "this exact copy" wherever the app passes a file's address around. `Connection` turns it into a real one.
    private static let mark = "/~exact/"
    static func path(_ i: Item) -> String {
        guard let p = place(i.id) else { return Server.path(i.path) }
        return mark + p.root + "." + String(p.size) + "/" + Server.escape(p.path)
    }
    static func isMarked(_ path: String) -> Bool { path.hasPrefix(mark) }
    /// The real address and port, starting the small server when needed. Blocks, so never call it on the main thread.
    static func real(_ path: String, lean: Bool) -> (path: String, port: UInt16)? {
        let rest = path.dropFirst(mark.count); guard let a = rest.firstIndex(of: "/"), let b = rest[..<a].lastIndex(of: "."), let size = Int64(rest[rest.index(after: b)..<a]) else { return nil }
        let root = String(rest[..<b]); guard root.isEmpty || plain(root), let port = Helpers.port(Helpers.Key(root: root, size: size, lean: lean)) else { return nil }
        return (Server.base + rest[a...], port)
    }
    /// A full web address, for tools that fetch by themselves.
    static func url(_ path: String, lean: Bool = false) async -> String? {
        await withCheckedContinuation { done in onOwnThread { done.resume(returning: real(path, lean: lean).map { "http://127.0.0.1:\($0.port)\($0.path)" }) } }
    }

    // MARK: The small servers

    enum Helpers {
        struct Key: Hashable { let root: String, size: Int64, lean: Bool }
        private final class One { let process: Process, port: UInt16, life: Pipe; var used = Date(), ready = false
            init(_ p: Process, _ n: UInt16, _ l: Pipe) { process = p; port = n; life = l } }
        private static let gate = NSCondition()
        nonisolated(unsafe) private static var all: [Key: One] = [:]
        nonisolated(unsafe) private static var over = false
        private static let most = 5, ports: ClosedRange<UInt16> = 8767...8790
        static var count: Int { gate.lock(); defer { gate.unlock() }; return all.count }

        static func port(_ k: Key) -> UInt16? {
            gate.lock(); defer { gate.unlock() }
            let end = Date().addingTimeInterval(12)
            while !over {
                if let o = all[k], o.process.isRunning {
                    o.used = Date(); if o.ready { return o.port }
                    if !gate.wait(until: end) { return nil }        // someone else is starting it
                    continue
                }
                all[k] = nil
                // The one unused for longest goes. If something was still reading from it, that connection simply starts it again.
                while all.count >= most, let old = all.min(by: { $0.value.used < $1.value.used }) { stop(old.value); all[old.key] = nil }
                guard let o = launch(k) else { return nil }
                all[k] = o; gate.unlock()
                var up = false; while !up, Date() < end, o.process.isRunning { up = Connection.answers(o.port); if !up { usleep(30_000) } }
                gate.lock(); o.ready = up; if !up { stop(o); if all[k] === o { all[k] = nil } }
                gate.broadcast(); if !up { return nil }
            }
            return nil
        }
        private static func launch(_ k: Key) -> One? {
            let taken = Set(all.values.map(\.port))
            guard let r = Paths.tool("rclone"), let port = ports.first(where: { !taken.contains($0) && !Connection.answers($0) }) else { return nil }
            var a = [r, "serve", "http", remote(k.root), "--addr", "127.0.0.1:\(port)", "--read-only", "--vfs-cache-mode", "off", "--dir-cache-time", "1h", "--log-level", "ERROR"]
            a += k.lean ? ["--buffer-size", "0", "--vfs-read-chunk-size", "1M"] : ["--buffer-size", "16M", "--vfs-read-chunk-size", "64M"]
            if k.size > 0 { a += ["--min-size", "\(k.size)B", "--max-size", "\(k.size)B"] }
            // The shell waits on a pipe the app holds open, so the server ends with the app even if the app is forced to quit.
            let p = Process(), life = Pipe(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.qualityOfService = k.lean ? .utility : .userInitiated
            p.arguments = ["-c", "\"$@\" </dev/null & c=$!; trap 'kill $c; exit' TERM; read x; kill $c", "drive-player"] + a
            p.environment = Setup.environment.merging(["RCLONE_BASEURL": Server.base.isEmpty ? "/" : Server.base]) { $1 }
            p.standardInput = life; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return nil }
            return One(p, port, life)
        }
        private static func stop(_ o: One) { try? o.life.fileHandleForWriting.close() }
        static func stopAll() { gate.lock(); over = true; all.values.forEach(stop); all = [:]; gate.broadcast(); gate.unlock() }
    }
}

extension Item {
    /// What to give `Connection` and `ByteSource` to read this file, and not another one with the same name.
    var wire: String { Exact.path(self) }
    func live(lean: Bool = false) async -> String { let w = wire; return Exact.isMarked(w) ? await Exact.url(w, lean: lean) ?? url : url }
}
