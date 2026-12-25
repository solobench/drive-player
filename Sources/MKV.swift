import Foundation
import CoreMedia

/// Finds complete pictures in an MKV without opening it in a player: reads the short lists at its start and end,
/// then only the bytes of the pictures wanted. Never trusts a length it has not checked against what was read.
struct MKVIndex {
    struct Cue { let seconds: Double, cluster: Int64, inside: Int64? }
    var cues: [Cue] = []
    var track: UInt64 = 1, codec = "", setup = Data(), width = 0, height = 0, duration = 0.0, packed = false

    /// `read` returns up to `count` bytes at `offset`, or nil when the connection failed.
    init?(_ read: (_ offset: Int64, _ count: Int) -> [UInt8]?) {
        guard let head = read(0, 1 << 17), let e = Self.header(head, 0), e.id == 0x1A45_DFA3, let n = e.size,
              let seg = Self.header(head, e.body + n), seg.id == 0x1853_8067 else { return nil }
        let base = Int64(seg.body); var at: [UInt64: Int64] = [:], p = base
        for _ in 0..<64 {
            guard let h = read(p, 32), let d = Self.header(h, 0), d.id != 0x1F43_B675, let size = d.size else { break }
            if at[d.id] == nil { at[d.id] = p }
            p += Int64(d.body + size)
        }
        func body(_ id: UInt64) -> [UInt8]? {
            guard let o = at[id], let h = read(o, 32), let d = Self.header(h, 0), d.id == id, let size = d.size, size < 16 << 20 else { return nil }
            return read(o + Int64(d.body), size)
        }
        if let s = body(0x114D_9B74) {
            for k in Self.children(s, 0..<s.count) where k.id == 0x4DBB {
                var id: UInt64?, pos: UInt64?
                for f in Self.children(s, k.body) { if f.id == 0x53AB { id = Self.uint(s, f.body) }; if f.id == 0x53AC { pos = Self.uint(s, f.body) } }
                if let id, let pos, pos < 1 << 50, at[id] == nil { at[id] = base + Int64(pos) }
            }
        }
        var scale = 1_000_000.0
        if let i = body(0x1549_A966) {
            let k = Self.children(i, 0..<i.count)
            if let s = k.first(where: { $0.id == 0x2A_D7B1 }) { scale = Double(Self.uint(i, s.body)) }
            if let d = k.first(where: { $0.id == 0x4489 }), let v = Self.float(i, d.body), v.isFinite, v > 0 { duration = v * scale / 1e9 }
        }
        guard let t = body(0x1654_AE6B) else { return nil }
        for k in Self.children(t, 0..<t.count) where k.id == 0xAE {
            let f = Self.children(t, k.body); guard let type = f.first(where: { $0.id == 0x83 }), Self.uint(t, type.body) == 1 else { continue }
            for x in f {
                switch x.id {
                case 0xD7: track = Self.uint(t, x.body)
                case 0x86: codec = String(decoding: t[x.body], as: UTF8.self)
                case 0x63A2: setup = Data(t[x.body])
                case 0x6D80: packed = true
                case 0xE0: for v in Self.children(t, x.body) { if v.id == 0xB0 { width = Int(clamping: Self.uint(t, v.body)) }; if v.id == 0xBA { height = Int(clamping: Self.uint(t, v.body)) } }
                default: break
                }
            }
            break
        }
        guard let c = body(0x1C53_BB6B) else { return }           // still worth it for the length
        for q in Self.children(c, 0..<c.count) where q.id == 0xBB {
            let f = Self.children(c, q.body); guard let time = f.first(where: { $0.id == 0xB3 }) else { continue }
            for g in f where g.id == 0xB7 {
                var tr: UInt64?, cl: UInt64?, rel: UInt64?
                for h in Self.children(c, g.body) { if h.id == 0xF7 { tr = Self.uint(c, h.body) }; if h.id == 0xF1 { cl = Self.uint(c, h.body) }; if h.id == 0xF0 { rel = Self.uint(c, h.body) } }
                if tr == track, let cl, cl < 1 << 50 { cues.append(Cue(seconds: Double(Self.uint(c, time.body)) * scale / 1e9, cluster: base + Int64(cl), inside: rel.flatMap { $0 < 1 << 40 ? Int64($0) : nil })); break }
            }
        }
        cues.sort { $0.seconds < $1.seconds }
    }
    func cue(_ t: Double) -> Cue? { cues.last { $0.seconds <= t } ?? cues.first }

    /// The first complete picture at a cue, or nil.
    func picture(_ cue: Cue, _ read: (_ offset: Int64, _ count: Int) -> [UInt8]?) -> Data? {
        let first = 384 << 10
        guard var b = read(cue.cluster, first), let cl = Self.header(b, 0), cl.id == 0x1F43_B675 else { return nil }
        var start = cue.cluster, p = cl.body
        if let i = cue.inside, i > 0 {
            let to = cue.cluster + Int64(cl.body) + i
            if Int64(p) + i + 64 < Int64(b.count) { p += Int(i) } else { guard let n = read(to, first) else { return nil }; b = n; start = to; p = 0 }
        }
        for _ in 0..<400 {
            guard let h = Self.header(b, p), let size = h.size else { return nil }
            var block: Range<Int>?, whole = h.body + size
            if h.id == 0xA3 { block = h.body..<whole }
            else if h.id == 0xA0, let k = Self.header(b, h.body), k.id == 0xA1, let s = k.size { block = k.body..<(k.body + s); whole = max(whole, k.body + s) }
            if let r = block, let v = Self.vint(b, r.lowerBound, keep: false), v.value == track {
                let flags = r.lowerBound + v.length + 2; guard flags < b.count else { return nil }
                if h.id == 0xA0 || b[flags] & 0x80 != 0 {
                    guard b[flags] & 0x06 == 0, r.count < 24 << 20, flags + 1 < r.upperBound else { return nil }
                    if r.upperBound > b.count {
                        guard let rest = read(start + Int64(b.count), r.upperBound - b.count), rest.count == r.upperBound - b.count else { return nil }
                        b += rest
                    }
                    return Data(b[(flags + 1)..<r.upperBound])
                }
            }
            p = whole
            if p + 16 > b.count { return nil }
        }
        return nil
    }

    // MARK: Reading numbers
    static func vint(_ b: [UInt8], _ p: Int, keep: Bool) -> (value: UInt64, length: Int, unknown: Bool)? {
        guard p >= 0, p < b.count, b[p] != 0 else { return nil }
        let len = b[p].leadingZeroBitCount + 1; guard p + len <= b.count else { return nil }
        let mask = UInt8(truncatingIfNeeded: 0xFF >> len); var v = UInt64(keep ? b[p] : b[p] & mask), ones = b[p] & mask == mask
        for i in 1..<max(1, len) { v = v << 8 | UInt64(b[p + i]); ones = ones && b[p + i] == 0xFF }
        return (v, len, !keep && ones)
    }
    static func header(_ b: [UInt8], _ p: Int) -> (id: UInt64, size: Int?, body: Int)? {
        guard let i = vint(b, p, keep: true), let s = vint(b, p + i.length, keep: false) else { return nil }
        guard s.unknown || s.value < 1 << 50 else { return nil }
        return (i.value, s.unknown ? nil : Int(s.value), p + i.length + s.length)
    }
    static func children(_ b: [UInt8], _ r: Range<Int>) -> [(id: UInt64, body: Range<Int>)] {
        var out: [(id: UInt64, body: Range<Int>)] = [], p = r.lowerBound
        while p < r.upperBound, let h = header(b, p), let n = h.size, h.body + n <= r.upperBound { out.append((h.id, h.body..<(h.body + n))); p = h.body + n }
        return out
    }
    static func uint(_ b: [UInt8], _ r: Range<Int>) -> UInt64 { r.suffix(8).reduce(UInt64(0)) { $0 << 8 | UInt64(b[$1]) } }
    static func float(_ b: [UInt8], _ r: Range<Int>) -> Double? { r.count == 4 ? Double(Float(bitPattern: UInt32(uint(b, r)))) : r.count == 8 ? Double(bitPattern: uint(b, r)) : nil }
}
