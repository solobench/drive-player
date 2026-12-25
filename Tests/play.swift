// Plays real videos through the app's own fetcher and engine, with no window or sound, and times it.
import Foundation
import AppKit
@main struct T {
    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let t0 = Date(); VLC.shared.warmUp(); VLC.shared.queue.sync {}
        print("engine", String(format: "%.2fs", Date().timeIntervalSince(t0)), VLC.shared.failure ?? "ok")
        for arg in CommandLine.arguments.dropFirst() {
            let bits = arg.split(separator: "|", maxSplits: 2).map(String.init)      // warm seconds | start at | path
            let name = bits[2], view = NSView(frame: .init(x: 0, y: 0, width: 640, height: 360))
            let src = ByteSource(path: Server.path(name), size: Int64(bits[1].split(separator: ":")[1])!), at = Double(bits[1].split(separator: ":")[0])!
            let warm = Double(bits[0])!
            if warm > 0 { src.warm(); pause(warm) }
            let t = Date(); let p = VLCPlayer(); if warm == 0 { src.warm() }
            p.open(.stream(src), startAt: at, in: view, volume: 0) { if let e = $0 { print("  failed:", e) } }
            func upto(_ s: Double, _ c: () -> Bool) -> String { let a = Date(); while Date().timeIntervalSince(a) < s { if c() { return String(format: "%.1fs", Date().timeIntervalSince(a)) }; pause(0.03) }; return "TIMEOUT" }
            let first = upto(45) { p.time > max(0.1, at - 20) }
            let len = p.length; var line = "size \(src.size / 1_000_000) MB, warm \(warm)s, start at \(Int(at)): first picture \(first)"
            for f in [0.5, 0.9, 0.2] { let to = len * f; p.seek(to); pause(0.15); let b = p.time; line += String(format: ", jump to %.0f%% ", f * 100) + upto(45) { let x = p.time; return abs(x - to) < 60 && x != b && x > 0 } }
            pause(2); line += String(format: ", speed %.1f MB/s, ready %.0f MB", src.speed / 1e6, Double(src.readyBytes) / 1e6)
            print(line, Int(Date().timeIntervalSince(t)), "s total")
            p.close(keeping: view); VLC.shared.queue.sync {}
        }
        exit(0)
    }
    static func pause(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
}
