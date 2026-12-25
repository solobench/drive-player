// Closes, switches and pauses videos before they have opened. Must neither crash nor play while paused.
import Foundation
import AppKit
@main struct T { static func main() {
    setvbuf(stdout, nil, _IOLBF, 0); VLC.shared.warmUp()
    let files = CommandLine.arguments.dropFirst().map { $0.split(separator: "|", maxSplits: 1).map(String.init) }
    func pause(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    let v = NSView(frame: .init(x: 0, y: 0, width: 64, height: 36))
    for k in 0..<12 {
        let f = files[k % files.count], s = ByteSource(path: Server.path(f[1]), size: Int64(f[0])!), p = VLCPlayer(); s.warm()
        p.open(.stream(s), startAt: 0, in: v, volume: 0) { _ in }
        pause([0, 0.05, 0.3, 1.2][k % 4]); s.stop(); p.close(keeping: v)
    }
    VLC.shared.queue.sync {}; print("12 quick open-and-close rounds: no crash")
    let f = files[0], s = ByteSource(path: Server.path(f[1]), size: Int64(f[0])!), p = VLCPlayer(); s.warm()
    p.open(.stream(s), startAt: 0, in: v, volume: 0) { _ in }; p.pause(true); pause(7); let a = p.time; pause(2)
    print("paused before opening: \(p.time == a ? "stays paused" : "WRONG, it plays")", p.state)
    p.pause(false); let t = Date(); while p.time <= a, Date().timeIntervalSince(t) < 20 { pause(0.05) }
    print("then plays:", p.time > a); s.stop(); p.close(keeping: v); VLC.shared.queue.sync {}; exit(0)
} }
