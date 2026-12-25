// Keeps the smallest video on this Mac, checks it is complete and plays from disk, then removes it.
import Foundation
import AppKit
@main struct T { @MainActor static func main() {
    let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
    let f = (try! d.decode([DriveFile].self, from: Data(contentsOf: Paths.list))).filter { $0.size > 5_000_000 && $0.path.lowercased().hasSuffix(".mp4") }.min { $0.size < $1.size }!
    let i = Item(f, user: .init(), info: .init()), k = Kept.shared
    func pause(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    print("free \(Kept.free / 1_000_000_000) GB, video \(f.size / 1_000_000) MB"); k.keep(i); if let n = k.note { print("note:", n) }
    let t = Date(); while !k.isReady(i), k.note == nil, Date().timeIntervalSince(t) < 60 { pause(0.2) }
    guard let u = k.file(i) else { print("FAILED", k.note ?? "timeout"); exit(1) }
    let n = (try! FileManager.default.attributesOfItem(atPath: u.path)[.size] as! NSNumber).int64Value
    print(n == f.size ? "complete" : "WRONG SIZE \(n)", String(format: "in %.0f s", Date().timeIntervalSince(t)))
    VLC.shared.warmUp(); let p = VLCPlayer(), v = NSView(frame: .init(x: 0, y: 0, width: 64, height: 36)), q = Date(); p.open(.file(u), startAt: 0, in: v, volume: 0) { _ in }
    while p.time < 0.1, Date().timeIntervalSince(q) < 10 { pause(0.03) }; print(String(format: "plays from this Mac after %.1f s", Date().timeIntervalSince(q)), p.time > 0)
    p.close(keeping: v); VLC.shared.queue.sync {}; k.remove(i); print("removed:", !FileManager.default.fileExists(atPath: u.path)); exit(0)
} }
