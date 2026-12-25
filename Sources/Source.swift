import Foundation

/// A plain HTTP connection to the local streaming server. Reading from it blocks, so when the app
/// stops reading, the server stops fetching: nothing is downloaded that is not needed.
final class Connection {
    private var fd: Int32 = -1
    private(set) var status = 0
    private(set) var total: Int64 = 0            // full size of the file
    private var spare = Data()
    private let lock = NSLock(); private var cancelled = false

    private var path: String, port: UInt16
    private let from: Int64, wait: Int, to: Int64?
    init(path: String, from: Int64, port: UInt16 = Server.port, wait: Int = 40, to: Int64? = nil) { self.to = to; self.path = path; self.from = from; self.port = port; self.wait = wait }

    /// Sends the request and waits for the answer. Can be interrupted from another thread with `cancel`.
    func open() -> Bool {
        if Exact.isMarked(path) { guard let r = Exact.real(path, lean: port == LeanServer.port) else { return false }; (path, port) = r }
        let fd = socket(AF_INET, SOCK_STREAM, 0); guard fd >= 0 else { return false }
        lock.lock(); self.fd = fd; let quit = cancelled; lock.unlock()
        if quit { return false }
        var on: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        var tv = timeval(tv_sec: wait, tv_usec: 0); setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard ok == 0 else { return false }
        let head = Array("GET \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nRange: bytes=\(from)-\(to.map(String.init) ?? "")\r\nConnection: close\r\n\r\n".utf8)
        guard send(fd, head, head.count, 0) == head.count else { return false }
        var got = Data(); var buf = [UInt8](repeating: 0, count: 16384)
        while got.range(of: Data("\r\n\r\n".utf8)) == nil {
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0, got.count < 65536 else { return false }
            got.append(buf, count: n)
        }
        let split = got.range(of: Data("\r\n\r\n".utf8))!
        let lines = String(decoding: got[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        status = Int(lines.first?.split(separator: " ").dropFirst().first ?? "") ?? 0
        for l in lines { if l.lowercased().hasPrefix("content-range:"), let t = l.split(separator: "/").last { total = Int64(t.trimmingCharacters(in: .whitespaces)) ?? 0 } }
        spare = Data(got[split.upperBound...])
        return true
    }
    /// Bytes read, 0 at the end, negative on failure.
    func read(_ p: UnsafeMutablePointer<UInt8>, _ n: Int) -> Int {
        if !spare.isEmpty { let k = min(n, spare.count); spare.copyBytes(to: p, count: k); spare = Data(spare.dropFirst(k)); return k }
        return recv(fd, p, n, 0)
    }
    /// Wakes a blocked read from another thread.
    func cancel() { lock.lock(); cancelled = true; if fd >= 0 { shutdown(fd, SHUT_RDWR) }; lock.unlock() }
    deinit { if fd >= 0 { Darwin.close(fd) } }
}

/// Serves one video's bytes to the player from memory, fetching ahead of it. It keeps the start and end of
/// the file (which players ask for again and again), survives dropped connections, and never touches the disk.
final class ByteSource {
    let path: String
    private(set) var size: Int64
    private let cond = NSCondition()
    private static let block = 256 * 1024
    private var blocks: [Int: Data] = [:]              // a block may be shorter than full while it is being filled
    private var pinned = Set<Int>()
    private var streams: [Stream] = []
    private var ahead: Int64 = 3 << 20                 // how far to fetch past the reader; small until playing
    private weak var active: Stream?                   // the one the player is reading from now
    private var stopped = false
    private var confirmed = false
    private(set) var failure: Int?                     // HTTP status, or 0 when nothing answered
    private(set) var lastRead: Int64 = 0
    private var meterBytes = 0, meterStart = Date(), meterBusy = 0.0
    private(set) var speed = 0.0                       // bytes per second while actually waiting for data

    private final class Stream { var pos: Int64; var need: Int64; var used = Date(); var conn: Connection?; var dead = false
        let end: Int64?                                // set for a piece of the index, which stops there
        var guess = false, left = false                // asked for ahead of a jump; left behind by one
        init(_ p: Int64, _ e: Int64?) { pos = p; need = e ?? p; end = e } }
    private var index: (from: Int64, to: Int64?)?, map: Where?, mapped = false, goal: [Int64] = []

    private let most: Int, port: UInt16
    /// `streams` is how many places may be read at once: 3 for playing, more for collecting preview images.
    init(path: String, size: Int64, streams: Int = 3, port: UInt16 = Server.port) { self.port = port; self.path = path; self.size = size; most = streams; if streams > 3 { ahead = 384 << 10 } }

    /// Fetch what a player needs to open the file, before it asks.
    func warm(resumeAt: Int64 = 0) {
        cond.lock(); defer { cond.unlock() }
        guard streams.isEmpty, !stopped else { return }
        begin(0)
        if size > 8 << 20 {
            let far = align(size - min(6 << 20, max((3 << 20) / 2, size / 400)))
            // One request, not several pieces at once: measured on the real line, Google answers pieces more slowly.
            begin(far)
        }
        if resumeAt > 6 << 20 { begin(align(resumeAt - 4 << 20)) }
    }
    /// Waits briefly for the server to confirm the size, because the engine needs the exact one.
    func confirmSize() {
        cond.lock(); defer { cond.unlock() }
        let end = Date().addingTimeInterval(12)
        while !confirmed, !stopped, failure == nil { if !cond.wait(until: end) { return } }
    }
    func play(ahead far: Int64 = 48 << 20) {
        cond.lock(); ahead = far; let look = !mapped && most <= 3; cond.broadcast(); cond.unlock()
        // The map for quick jumps is made only now: while the video was opening, making it held up the player.
        if look { onOwnThread { [weak self] in guard let self else { return }; cond.lock(); if !mapped, !stopped { learn() }; cond.unlock() } }
    }

    private func align(_ o: Int64) -> Int64 { max(0, o) / Int64(Self.block) * Int64(Self.block) }
    private func begin(_ at: Int64, to end: Int64? = nil) {
        let s = Stream(at, end), long = streams.filter { $0.end == nil }
        if end == nil, long.count >= most, let old = long.min(by: { $0.used < $1.used }) { drop { $0 === old } }
        streams.append(s)
        let t = Thread { [self] in pump(s) }; t.qualityOfService = .userInitiated; t.stackSize = 1 << 20; t.start()
    }

    private func drop(_ which: (Stream) -> Bool) { for s in streams where which(s) { s.dead = true; s.conn?.cancel() }; streams.removeAll { $0.dead } }
    private func covers(_ s: Stream, _ o: Int64) -> Bool { s.pos <= o && o - s.pos < 3 << 20 && o < s.end ?? .max }
    /// Bytes already in memory, or nil when any is missing.
    private func peek(_ at: Int64, _ count: Int) -> [UInt8]? {
        guard at >= 0, count > 0 else { return nil }
        let B = Int64(Self.block); var out: [UInt8] = [], o = at; out.reserveCapacity(count)
        while out.count < count {
            let off = Int(o % B); guard let d = blocks[Int(o / B)], d.count > off else { return nil }
            let n = min(count - out.count, d.count - off); out.append(contentsOf: d[off..<off + n]); o += Int64(n)
        }
        return out
    }
    /// Finds the index in what has arrived, and reads it once all of it is here.
    private func learn() {
        if index?.to == nil {
            let known = index != nil; index = Where.index(size: size, peek)
            if !known, let i = index { let front = i.to != nil && i.from < 1 << 20 && peek(0, 1) != [0x1A];   // an MKV may keep more at its end
                drop { s in s.end.map { $0 <= i.from || front } ?? false } }
        }
        guard let i = index, let to = i.to, contiguous(from: Int(i.from / Int64(Self.block))) >= to else { return }
        mapped = true
        let t = Thread { [self] in
            let m = Where(from: i.from, to: to) { o, n in cond.lock(); defer { cond.unlock() }; return peek(o, n) }
            cond.lock(); map = m; cond.unlock()
        }; t.stackSize = 1 << 20; t.start()
    }
    /// Starts fetching the place a jump will land on. `sure` is a real jump; otherwise the mouse only points there.
    func aim(_ seconds: Double, sure: Bool) {
        cond.lock(); defer { cond.unlock() }
        guard let map, !stopped, ahead > 8 << 20 else { return }
        let B = Int64(Self.block); var starts: [Int64] = []; goal = []
        for p in map.places(seconds).sorted() where p < size && !goal.contains(where: { p - $0 < 3 << 20 }) {
            goal.append(p); starts.append(max(p, blocks[Int(p / B)].map { $0.count > Int(p % B) } == true ? contiguous(from: Int(p / B)) : p))
        }
        guard !goal.isEmpty else { return }
        func wanted(_ s: Stream) -> Bool { starts.contains { covers(s, $0) || abs(s.pos - $0) <= B } }
        drop { $0.guess && !wanted($0) }
        for s in streams { s.left = sure && s.end == nil && !wanted(s) }
        for (p, o) in zip(goal, starts) where o < size && (o - p < 4 << 20) && !streams.contains(where: { covers($0, o) }) { begin(align(o)); streams.last?.need = o; streams.last?.guess = true }
        if !sure { goal = [] }
    }

    private func pump(_ s: Stream) {
        let B = Int64(Self.block); var tries = 0
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 65536); defer { buf.deallocate() }
        while true {
            cond.lock(); let from = s.pos, over = s.dead || stopped || from >= s.end ?? .max || (size > 0 && from >= size); cond.unlock()
            if over { break }
            let c = Connection(path: path, from: from, port: port, wait: 20, to: s.end.map { $0 - 1 })
            cond.lock(); s.conn = c; let quit = s.dead || stopped; cond.unlock()
            if quit { break }
            let answered = c.open()
            if answered, c.status == 206 || (c.status == 200 && from == 0) {
                cond.lock(); if c.total > 0 { size = c.total; confirmed = true }; failure = nil; cond.broadcast(); cond.unlock()
                while true {
                    cond.lock()
                    // Far enough ahead of the player: wait here, which also makes the server wait.
                    // After a jump the old position must not go on using the connection, so only the active one runs far ahead.
                    while !s.dead, !stopped, s.pos - max(s.need, 0) > (active == nil || active === s ? ahead : min(ahead, 1 << 20)) { cond.wait() }
                    let quit = s.dead || stopped; cond.unlock()
                    if quit { break }
                    let t = Date(), room = Int(min(65536, B - s.pos % B)), n = c.read(buf, room), took = Date().timeIntervalSince(t)
                    if n <= 0 { break }
                    tries = 0
                    cond.lock()
                    let i = Int(s.pos / B), off = Int(s.pos % B)
                    // Another request may already have filled part of this block: add only what is missing.
                    if blocks[i] == nil, off == 0 { blocks[i] = Data(capacity: Self.block) }
                    if let have = blocks[i]?.count, off <= have, off + n > have { blocks[i]!.append(buf + (have - off), count: n - (have - off)) }
                    s.pos += Int64(n)
                    if s.pos <= 2 << 20 || (size > 0 && s.pos > size - (3 << 20) / 2) { pinned.insert(i) }
                    meterBytes += n; meterBusy += took
                    if meterBytes > 2 << 20 { speed = Double(meterBytes) / max(0.02, meterBusy); meterBytes = 0; meterBusy = 0 }
                    if !mapped, most <= 3, ahead > 8 << 20, index != nil || s.pos < 4 << 20 { learn() }
                    evict(); cond.broadcast(); cond.unlock()
                }
            } else if answered, c.status == 416 {
                // The file on Google Drive is shorter than the list says. Use its real size, or give up; never ask in a loop.
                cond.lock(); if c.total > 0, c.total < size { size = c.total; confirmed = true } else if s.pos < size { failure = 416 }; cond.broadcast(); cond.unlock(); break
            } else if answered, c.status == 404 || c.status == 403 { cond.lock(); failure = c.status; cond.broadcast(); cond.unlock(); break }
            cond.lock(); let done = s.dead || stopped || s.pos >= s.end ?? .max || (size > 0 && s.pos >= size); cond.unlock()
            if done { break }
            // The connection dropped. Try again from the same place, a little slower each time.
            tries += 1
            if tries > 7 { cond.lock(); failure = answered ? c.status : 0; cond.broadcast(); cond.unlock(); break }
            Thread.sleep(forTimeInterval: min(5, 0.4 * Double(tries)))
        }
        cond.lock(); s.conn = nil; streams.removeAll { $0 === s }; cond.broadcast(); cond.unlock()
    }

    private func evict() {
        guard blocks.count > max(64, (88 << 20) / Self.block) else { return }
        let here = Int(lastRead / Int64(Self.block))
        // Drop what is furthest behind the player first, then what is furthest ahead. Sound and picture can sit far
        // apart in the file, so distance is measured from every place being read, not only the latest one.
        let spots = [here] + streams.map { Int(max(0, $0.need) / Int64(Self.block)) }
        func near(_ i: Int) -> Int { spots.map { cost(i, $0) }.min()! }
        let old = blocks.keys.filter { !pinned.contains($0) }.max { a, b in near(a) < near(b) }
        if let old { blocks[old] = nil }
    }
    private func cost(_ i: Int, _ here: Int) -> Int { i < here ? (here - i) * 4 : i - here }

    /// Called by the player. Blocks until at least one byte is ready. 0 = end of file, -1 = failed.
    func read(at offset: Int64, into p: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        guard offset >= 0 else { return -1 }
        let B = Int64(Self.block)
        cond.lock(); defer { cond.unlock() }
        // While watching, a silent connection is worth waiting for: it often comes back within a few minutes.
        let deadline = Date().addingTimeInterval(ahead > 8 << 20 ? 240 : 45)
        lastRead = offset
        while !stopped {
            if size > 0, offset >= size { return 0 }
            let i = Int(offset / B), off = Int(offset % B)
            // The player has arrived where it jumped to: let go of the places left behind, so this one gets the whole connection.
            if goal.contains(where: { offset > $0 - 1 << 20 && offset < $0 + 8 << 20 }) { goal = []; drop { $0.left } }
            for s in streams where offset >= s.need && offset <= s.pos + 4 << 20 && s.pos >= offset - 4 << 20 { s.need = max(offset, s.end ?? 0); s.guess = false; s.used = Date(); active = s }
            if let d = blocks[i], d.count > off {
                let n = min(count, d.count - off)
                d.withUnsafeBytes { p.update(from: $0.bindMemory(to: UInt8.self).baseAddress! + off, count: n) }
                // Keep the pipe going past what is cached, so reaching its edge does not cost a new request.
                let edge = contiguous(from: i)
                if ahead > 8 << 20, edge < size, edge - offset < 24 << 20, !streams.contains(where: { $0.pos <= edge && $0.pos > edge - 2 * B || ($0.pos >= edge && $0.pos - edge < B) }) { begin(align(edge)); streams.last?.need = offset }
                cond.broadcast(); return n
            }
            if let f = failure, streams.isEmpty { _ = f; return -1 }
            if !streams.contains(where: { covers($0, offset) }) {
                // A jump: let go of the places left behind, so the new one gets the whole connection.
                if ahead > 8 << 20 { drop { $0.end == nil && Date().timeIntervalSince($0.used) > 0.8 } }
                begin(align(offset))
            }
            for s in streams where covers(s, offset) { s.need = max(offset, s.end ?? 0); s.guess = false; s.used = Date(); active = s }
            cond.broadcast()
            if !cond.wait(until: deadline) { failure = 0; return -1 }
        }
        return -1
    }
    private func contiguous(from i: Int) -> Int64 {
        var k = i; while let d = blocks[k], d.count == Self.block { k += 1 }
        return Int64(k) * Int64(Self.block) + Int64(blocks[k]?.count ?? 0)
    }
    /// Bytes ready to play after the current position.
    var readyBytes: Int64 { cond.lock(); defer { cond.unlock() }; return max(0, contiguous(from: Int(lastRead / Int64(Self.block))) - lastRead) }
    var debug: String { cond.lock(); defer { cond.unlock() }; return "blocks \(blocks.count) fail \(failure.map(String.init) ?? "-") " + streams.map { "[\($0.pos / 1000) need \($0.need / 1000)]" }.joined() }
    func retry() { cond.lock(); failure = nil; cond.unlock() }
    func stop() { cond.lock(); stopped = true; for s in streams { s.dead = true; s.conn?.cancel() }; blocks = [:]; cond.broadcast(); cond.unlock() }
}

/// Holds the sources for the last few videos the user clicked, already partly fetched.
@MainActor final class Warm {
    static let shared = Warm()
    private var held: [(id: String, source: ByteSource)] = []
    private var pending: Task<Void, Never>?

    func selected(_ i: Item?) {
        pending?.cancel()
        guard let i, i.plays, Kept.shared.file(i) == nil, !Pictures.shared.playing else { return }
        Stories.shared.hold(10)
        // A short pause, so holding an arrow key does not start a request for every video passed.
        pending = Task { try? await Task.sleep(for: .milliseconds(250)); if !Task.isCancelled { _ = source(for: i, keep: true) } }
    }
    private func source(for i: Item, keep: Bool) -> ByteSource {
        if let k = held.firstIndex(where: { $0.id == i.id }), held[k].source.failure != nil { held.remove(at: k).source.stop() }
        if let k = held.firstIndex(where: { $0.id == i.id }) { let s = held[k].source; if !keep { held.remove(at: k) }; return s }
        let s = ByteSource(path: i.wire, size: i.size); s.warm(resumeAt: i.inProgress ? i.user.byte ?? 0 : 0)
        if keep { held.append((i.id, s)); while held.count > 2 { held.removeFirst().source.stop() } }
        return s
    }
    func take(_ i: Item) -> ByteSource { pending?.cancel(); let s = source(for: i, keep: false); drop(); return s }
    func drop() { for h in held { h.source.stop() }; held = [] }
}
