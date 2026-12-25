import Foundation
func hits() -> String { let c = Connection(path: "/count", from: 0, port: 8874); _ = c.open(); let b = UnsafeMutablePointer<UInt8>.allocate(capacity: 64); let n = c.read(b, 64); return String(decoding: UnsafeBufferPointer(start: b, count: max(0, n)), as: UTF8.self) }
@main struct T { static func main() {
    let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 1 << 16); _ = hits()
    // 1. The list says 1500 MB, the file is really 20 MB.
    var s = ByteSource(path: "/shrunk", size: 1500 << 20, port: 8874), t = Date(); s.warm(); s.confirmSize(); s.play(); var at: Int64 = 0
    while true { let n = s.read(at: at, into: buf, count: 65536); if n <= 0 { print("shrunk file: ended with \(n) at \(at >> 20) MB, \(String(format: "%.0f", Date().timeIntervalSince(t))) s, requests \(hits())"); break }; at += Int64(n) }; s.stop()
    s = ByteSource(path: "/gone416", size: 1500 << 20, port: 8874); t = Date(); s.warm(); s.confirmSize(); print("refused file: read \(s.read(at: 0, into: buf, count: 1000)) after \(String(format: "%.1f", Date().timeIntervalSince(t))) s, requests \(hits())"); s.stop()
    // 2. Sound and picture 640 MB apart for 75 seconds.
    s = ByteSource(path: "/two", size: 1500 << 20, port: 8874); s.warm(); s.confirmSize(); s.play(); t = Date(); var a: Int64 = 100 << 20, b: Int64 = 740 << 20, stalls = 0, worst = 0.0, last = 0.0
    while Date().timeIntervalSince(t) < 75 { let e = Date().timeIntervalSince(t)
        for (which, rate) in [(0, 0.2e6), (1, 1.3e6)] { var p = which == 0 ? a : b; let goal = (which == 0 ? 100 << 20 : 740 << 20) + Int64(e * rate)
            while p < goal { let q = Date(), n = s.read(at: p, into: buf, count: 65536), w = Date().timeIntervalSince(q); if n <= 0 { print("read failed"); return }; p += Int64(n); if e > 12, w > 0.5 { stalls += 1; worst = max(worst, w); last = e } }
            if which == 0 { a = p } else { b = p } }
        usleep(20000) }
    print("sound and picture far apart: freezes \(stalls), longest \(String(format: "%.1f", worst)) s, last at \(Int(last)) s, requests \(hits())"); s.stop()
    // 3. The internet goes silent for 80 seconds.
    s = ByteSource(path: "/stall", size: 1500 << 20, port: 8874); s.warm(); s.confirmSize(); s.play(); t = Date(); at = 0; worst = 0
    while Date().timeIntervalSince(t) < 110 { let q = Date(), n = s.read(at: at, into: buf, count: 65536); worst = max(worst, Date().timeIntervalSince(q)); if n <= 0 { print("silent internet: GAVE UP after \(Int(Date().timeIntervalSince(t))) s"); exit(1) }; at += Int64(n); usleep(40000) }
    print("silent internet for 80 s: carried on by itself, longest wait \(Int(worst)) s, at \(at >> 20) MB"); s.stop()
} }
