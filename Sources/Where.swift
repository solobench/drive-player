import Foundation

/// Knows where in the file each moment of a video is, from the index the player has already fetched. With it the
/// app can ask for the right place the moment the mouse points at it, instead of after the engine works it out.
struct Where {
    /// Reads bytes that are already in memory, or nil. It never goes to the network.
    typealias Peek = (_ offset: Int64, _ count: Int) -> [UInt8]?
    private struct Track { var scale = 1.0, runs: [(count: Int, each: Int)] = [], groups: [(chunk: Int, per: Int)] = [], sync: [Int] = [], chunks: [Int64] = [] }
    private var tracks: [Track] = [], mkv: MKVIndex?

    /// Where the index is: known from the first bytes of the file. `to` is nil when only its start is known.
    static func index(size: Int64, _ peek: Peek) -> (from: Int64, to: Int64?)? {
        guard let h = peek(0, 4096) else { return nil }
        if h[0] == 0x1A { return cues(size, peek) }
        guard name(h, 4) == "ftyp" else { return nil }
        var at: Int64 = 0
        for _ in 0..<12 {
            // The index of a video whose pictures come first starts right after them.
            guard let b = box(at, size, peek) else { return at > 0 && at < size ? (at, nil) : nil }
            if b.name == "moov" { return (at, at + b.whole) }
            at += b.whole
        }
        return nil
    }
    private static func cues(_ size: Int64, _ peek: Peek) -> (from: Int64, to: Int64?)? {
        guard let h = peek(0, 4096), let e = MKVIndex.header(h, 0), let n = e.size, n < 2048, let s = MKVIndex.header(h, e.body + n), let k = MKVIndex.header(h, s.body), k.id == 0x114D_9B74, let len = k.size, k.body + len <= h.count else { return nil }
        for x in MKVIndex.children(h, k.body..<k.body + len) where x.id == 0x4DBB {
            let f = MKVIndex.children(h, x.body)
            guard let id = f.first(where: { $0.id == 0x53AB }), MKVIndex.uint(h, id.body) == 0x1C53_BB6B, let p = f.first(where: { $0.id == 0x53AC }) else { continue }
            let v = MKVIndex.uint(h, p.body); guard v < 1 << 50 else { return nil }; let at = Int64(s.body) + Int64(v); guard at < size else { return nil }
            if let c = peek(at, 16), let d = MKVIndex.header(c, 0), let n = d.size { return (at, min(size, at + Int64(d.body) + Int64(clamping: n))) }
            return (at, nil)
        }
        return nil
    }
    private static func name(_ b: [UInt8], _ i: Int) -> String { String(decoding: b[i..<i + 4], as: UTF8.self) }
    private static func u32(_ b: UnsafeRawBufferPointer, _ i: Int) -> Int { i >= 0 && i + 4 <= b.count ? Int(UInt32(bigEndian: b.loadUnaligned(fromByteOffset: i, as: UInt32.self))) : 0 }
    private static func box(_ at: Int64, _ size: Int64, _ peek: Peek) -> (name: String, whole: Int64)? {
        guard at + 16 <= size, let h = peek(at, 16) else { return nil }
        let short = h[0..<4].reduce(Int64(0)) { $0 << 8 | Int64($1) }, long = h[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let n = short == 1 ? Int64(clamping: long) : short == 0 ? size - at : short
        return n >= 8 && n <= size - at ? (name(h, 4), n) : nil
    }

    init?(from: Int64, to: Int64, _ peek: Peek) {
        guard let h = peek(0, 16), to - from < 60 << 20 else { return nil }
        if h[0] == 0x1A {
            // The parser reads generously; near the edge of what is in memory a shorter answer is still right.
            guard let m = MKVIndex({ o, n in peek(o, n) ?? peek(o, min(n, 4096)) }), m.cues.count > 3 else { return nil }
            mkv = m; return
        }
        guard let all = peek(from, Int(to - from)) else { return nil }
        all.withUnsafeBytes { b in
            func boxes(_ a: Int, _ z: Int) -> [String: (Int, Int)] {
                var out: [String: (Int, Int)] = [:], i = a
                while i + 8 <= z { let n = Self.u32(b, i); guard n >= 8, n <= z - i else { break }; let k = String(decoding: b[i + 4..<i + 8], as: UTF8.self); if out[k] == nil { out[k] = (i + 8, i + n) }; i += n }
                return out
            }
            var i = Self.u32(b, 0) == 1 ? 16 : 8
            while i + 8 <= b.count {
                let n = Self.u32(b, i); guard n >= 8, n <= b.count - i else { break }
                defer { i += n }
                guard String(decoding: b[i + 4..<i + 8], as: UTF8.self) == "trak", let mdia = boxes(i + 8, i + n)["mdia"] else { continue }
                let m = boxes(mdia.0, mdia.1)
                guard let hd = m["hdlr"], let mh = m["mdhd"], let minf = m["minf"], let st = boxes(minf.0, minf.1)["stbl"], hd.0 + 12 <= hd.1, mh.1 - mh.0 >= 24 else { continue }
                let kind = String(decoding: b[hd.0 + 8..<hd.0 + 12], as: UTF8.self), s = boxes(st.0, st.1)
                guard kind == "vide" || kind == "soun", let stts = s["stts"], let stsc = s["stsc"], let co = s["stco"] ?? s["co64"] else { continue }
                func rows(_ x: (Int, Int), _ each: Int) -> Int { min(Self.u32(b, x.0 + 4), max(0, x.1 - x.0 - 8) / each) }
                var t = Track(); t.scale = Double(Self.u32(b, mh.0 + (b[mh.0] == 1 ? 20 : 12))); guard t.scale > 0 else { continue }
                t.runs = (0..<rows(stts, 8)).map { (Self.u32(b, stts.0 + 8 + $0 * 8), min(1 << 30, Self.u32(b, stts.0 + 12 + $0 * 8))) }
                t.groups = (0..<rows(stsc, 12)).map { (Self.u32(b, stsc.0 + 8 + $0 * 12) - 1, Self.u32(b, stsc.0 + 12 + $0 * 12)) }
                if let y = s["stss"] { t.sync = (0..<rows(y, 4)).map { Self.u32(b, y.0 + 8 + $0 * 4) - 1 } }
                let wide = s["stco"] == nil
                t.chunks = (0..<rows(co, wide ? 8 : 4)).map { wide ? Int64(Self.u32(b, co.0 + 8 + $0 * 8)) << 32 | Int64(Self.u32(b, co.0 + 12 + $0 * 8)) : Int64(Self.u32(b, co.0 + 8 + $0 * 4)) }
                if kind == "vide" { tracks.insert(t, at: 0) } else { tracks.append(t) }
            }
        }
        // One picture and one sound: a video with five languages plays only one of them.
        tracks = Array(tracks.prefix(2)); if tracks.first?.chunks.isEmpty ?? true { return nil }
    }

    /// The places the engine will read to show this moment: usually one, or two when sound and picture are stored apart.
    func places(_ seconds: Double) -> [Int64] {
        if let m = mkv { return m.cue(seconds).map { [$0.cluster] } ?? [] }
        guard let picture = tracks.first, let p = sample(picture, seconds, complete: true) else { return [] }
        // The engine starts the sound where that complete picture is, not at the moment asked for.
        return [chunk(picture, p.number)].compactMap { $0 } + tracks.dropFirst().compactMap { t in sample(t, p.seconds, complete: false).flatMap { chunk(t, $0.number) } }
    }
    private func sample(_ t: Track, _ seconds: Double, complete: Bool) -> (number: Int, seconds: Double)? {
        var left = Int(min(max(0, seconds) * t.scale, 1e15)), n = 0
        for r in t.runs { if r.each > 0, left < r.count * r.each { n += left / r.each; break }; left -= r.count * r.each; n += r.count }
        guard complete, !t.sync.isEmpty else { return (n, seconds) }
        var lo = 0, hi = t.sync.count - 1; while lo < hi { let mid = (lo + hi + 1) / 2; if t.sync[mid] <= n { lo = mid } else { hi = mid - 1 } }
        n = t.sync[lo]; var at = 0, k = n
        for r in t.runs { if k < r.count { at += k * r.each; break }; at += r.count * r.each; k -= r.count }
        return (n, Double(at) / t.scale)
    }
    private func chunk(_ t: Track, _ sample: Int) -> Int64? {
        var first = 0
        for (g, r) in t.groups.enumerated() {
            let next = g + 1 < t.groups.count ? t.groups[g + 1].chunk : t.chunks.count
            guard r.per > 0, r.chunk >= 0, next >= r.chunk else { return nil }
            if sample < first + (next - r.chunk) * r.per { let c = r.chunk + max(0, sample - first) / r.per; return c < t.chunks.count ? t.chunks[c] : nil }
            first += (next - r.chunk) * r.per
        }
        return t.chunks.last
    }
}
