import Foundation
import Observation

/// Videos the user chose to keep on this Mac, for slow evenings or no internet.
@MainActor @Observable final class Kept {
    static let shared = Kept()
    private(set) var progress: [String: Double] = [:]     // being downloaded
    private(set) var ready: Set<String> = []
    var note: String?
    @ObservationIgnored private var queue: [Item] = []
    @ObservationIgnored private var current: (item: Item, stop: Flag)?
    final class Flag: @unchecked Sendable {
        private let l = NSLock(); private var v = false; private weak var c: Connection?
        var on: Bool { l.withLock { v } }
        func set() { let (c, a) = l.withLock { () -> (Connection?, [() -> Void]) in v = true; let a = after; after = []; return (self.c, a) }; c?.cancel(); a.forEach { $0() } }
        private var after: [() -> Void] = []
        /// Runs when stopped, or at once if already stopped.
        func onSet(_ f: @escaping () -> Void) { let now = l.withLock { () -> Bool in if !v { after.append(f) }; return v }; if now { f() } }
        func watch(_ n: Connection) { let stop = l.withLock { c = n; return v }; if stop { n.cancel() } }
    }
    private static let reserve: Int64 = 5_000_000_000

    private let dir: URL = {
        var u = Paths.support.appending(path: "Kept"); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: u.appending(path: ".metadata_never_index").path, contents: nil)
        var r = URLResourceValues(); r.isExcludedFromBackup = true; try? u.setResourceValues(r); return u
    }()
    private func place(_ i: Item) -> URL { dir.appending(path: i.stem + "." + (i.file as NSString).pathExtension) }

    init() { ready = Set(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasSuffix(".part") && !$0.hasSuffix(".size") && !$0.hasPrefix(".") }.map { ($0 as NSString).deletingPathExtension }) }

    func isReady(_ i: Item) -> Bool { ready.contains(i.stem) }
    func file(_ i: Item) -> URL? {
        guard isReady(i) else { return nil }
        if FileManager.default.fileExists(atPath: place(i).path) { return place(i) }
        ready.remove(i.stem); return nil
    }
    static var free: Int64 { (try? Paths.support.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).map(Int64.init) ?? 0 }

    func keep(_ i: Item) {
        guard !isReady(i), progress[i.id] == nil else { return }
        let have = (try? FileManager.default.attributesOfItem(atPath: place(i).path + ".part")[.size] as? Int64) ?? 0
        let promised = (queue + (current.map { [$0.item] } ?? [])).reduce(Int64(0)) { $0 + Int64(Double($1.size) * (1 - (progress[$1.id] ?? 0))) }
        if Kept.free - promised - (i.size - have) < Kept.reserve {
            note = "“\(i.title)” needs \(i.sizeText), but this Mac has only \(ByteCountFormatter.string(fromByteCount: Kept.free, countStyle: .file)) free. Free up some space first; the app always leaves 5 GB alone."
            return
        }
        progress[i.id] = Double(have) / Double(max(1, i.size)); queue.append(i); next()
    }
    func cancel(_ i: Item) {
        if current?.item == i { current?.stop.set(); progress[i.id] = nil } else { queue.removeAll { $0 == i }; progress[i.id] = nil }
        try? FileManager.default.removeItem(atPath: place(i).path + ".part"); try? FileManager.default.removeItem(atPath: place(i).path + ".part.size")
    }
    func remove(_ i: Item) { try? FileManager.default.removeItem(at: place(i)); ready.remove(i.stem) }

    private func next() {
        guard current == nil, !queue.isEmpty else { return }
        let i = queue.removeFirst(), stop = Flag(), to = place(i), path = i.wire, size = i.size
        current = (i, stop)
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Keeping a video on this Mac")
        Task {
            let result = await Task.detached(priority: .utility) { () -> String? in
                Kept.fetch(path: path, size: size, to: to, stop: stop) { p in Task { @MainActor in if Kept.shared.current?.item == i { Kept.shared.progress[i.id] = p } } }
            }.value
            ProcessInfo.processInfo.endActivity(awake)
            progress[i.id] = nil; current = nil
            if result == nil, !stop.on { ready.insert(i.stem) }
            else if let result, !stop.on { note = result }
            next()
        }
    }

    /// Continues a part-finished file, so a dropped connection never starts over. Returns a problem, or nil.
    nonisolated private static func fetch(path: String, size: Int64, to: URL, stop: Flag, tick: @escaping (Double) -> Void) -> String? {
        let part = to.path + ".part", fm = FileManager.default
        if !fm.fileExists(atPath: part) { fm.createFile(atPath: part, contents: nil, attributes: [.posixPermissions: 0o600]) }
        guard let f = FileHandle(forWritingAtPath: part) else { return "The video could not be saved on this Mac." }
        defer { try? f.close() }
        // A part file left from an older version of this video must not be mixed with the new one.
        let mark = part + ".size"
        if (try? String(contentsOfFile: mark, encoding: .utf8)) != String(size) { try? f.truncate(atOffset: 0); try? String(size).write(toFile: mark, atomically: true, encoding: .utf8) }
        var at = Int64((try? f.seekToEnd()) ?? 0), total = size, tries = 0, last = Date()
        var buf = [UInt8](repeating: 0, count: 1 << 18)
        while at < total || total == 0 {
            if stop.on { return nil }
            let c = Connection(path: path, from: at); stop.watch(c)
            let answered = c.open()
            if answered, c.status == 404 { return "This video isn't on Google Drive any more, so it could not be kept." }
            if answered, c.status == 206 || (c.status == 200 && at == 0) {
                if c.total > 0 { total = c.total; if at > total { return "This video changed on Google Drive. Choose Keep on This Mac again." } }
                while true {
                    let n = c.read(&buf, buf.count); if n <= 0 || stop.on { break }
                    do { try f.write(contentsOf: Data(bytes: buf, count: n)) } catch { return "This Mac ran out of space, so the video was not kept." }
                    at += Int64(n); tries = 0
                    if Date().timeIntervalSince(last) > 1 {
                        last = Date(); tick(Double(at) / Double(max(1, total)))
                        if ((try? to.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity) ?? .max) < 3_000_000_000 { return "This Mac is almost out of space, so saving stopped. What was saved so far is kept for next time." }
                    }
                }
            }
            if at >= total && total > 0 { break }
            tries += 1; if tries > 20 { return "The connection to Google Drive kept dropping. Choose Keep on This Mac again to carry on from the same place." }
            for _ in 0..<min(30, tries * 3) { if stop.on { return nil }; Thread.sleep(forTimeInterval: 1) }
        }
        if stop.on { return nil }
        do { try? fm.removeItem(at: to); try fm.moveItem(atPath: part, toPath: to.path); try? fm.removeItem(atPath: mark); return nil } catch { return "The video could not be saved on this Mac." }
    }
}
