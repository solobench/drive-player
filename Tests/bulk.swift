// Prepares many random videos side by side, the way the app does in the background.
import Foundation
@main struct T { static func main() async {
    setvbuf(stdout, nil, _IOLBF, 0); let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; var g = SystemRandomNumberGenerator()
    let all = try! d.decode([DriveFile].self, from: Data(contentsOf: Paths.list)).filter { $0.path.lowercased().hasSuffix(".mp4") && $0.size > 20_000_000 }.shuffled(using: &g).prefix(48)
    let t = Date(), lock = NSLock(), dir = URL(fileURLWithPath: CommandLine.arguments[1]); nonisolated(unsafe) var ok = 0, bad = 0, bytes = 0, times: [Double] = [], firsts: [Double] = []
    await withTaskGroup(of: Void.self) { group in
        var it = all.makeIterator()
        @Sendable func one(_ f: DriveFile) async {
            let s = Date(), x = FastFrames(path: Server.path(f.path), size: f.size, stop: .init()); nonisolated(unsafe) var first: Double?
            let r = await x.gather(Story.order, found: { _, _ in }) { n, _ in lock.withLock { if first == nil { first = Date().timeIntervalSince(s) } } }
            lock.withLock { if r { ok += 1; times.append(Date().timeIntervalSince(s)); firsts.append(first ?? 0) } else { bad += 1 }; bytes += x.bytes; print(String(format: "%.0fs  #%d %@ %.1fs %.1f MB", Date().timeIntervalSince(t), ok + bad, r ? "ok" : "slow way", Date().timeIntervalSince(s), Double(x.bytes) / 1e6)) }
        }
        for _ in 0..<8 { if let f = it.next() { group.addTask { await one(f) } } }
        while await group.next() != nil { if Date().timeIntervalSince(t) < 60, let f = it.next() { group.addTask { await one(f) } } }
    }
    let s = Date().timeIntervalSince(t); _ = dir
    print(String(format: "%d done, %d need the slow way, %.0f s: %.1f per second, %.1f MB each; first picture median %.1f s, all median %.1f s", ok, bad, s, Double(ok) / s, Double(bytes) / 1e6 / Double(max(1, ok)), firsts.sorted()[firsts.count / 2], times.sorted()[times.count / 2])); exit(0)
} }
