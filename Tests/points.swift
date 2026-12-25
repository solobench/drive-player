// Jumps to ten places across one big video and times how long each takes to show a picture.
import Foundation
import AppKit
@main struct T { static func main() {
    setvbuf(stdout, nil, _IOLBF, 0); VLC.shared.warmUp(); VLC.shared.queue.sync {}
    let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
    let all = try! d.decode([DriveFile].self, from: Data(contentsOf: Paths.list)).filter { $0.path.lowercased().hasSuffix("." + CommandLine.arguments[1]) }
    let f = all.max { $0.size < $1.size }!, v = NSView(frame: .init(x: 0, y: 0, width: 640, height: 360))
    func pause(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    let s = ByteSource(path: Server.path(f.path), size: f.size), p = VLCPlayer(); var t = Date(); s.warm()
    p.open(.stream(s), startAt: 0, in: v, volume: 0) { if let e = $0 { print("failed", e) } }
    while p.time < 0.1, Date().timeIntervalSince(t) < 25 { pause(0.02) }
    let len = p.length; print(String(format: "%.1f GB %@, %d min, needs %.1f MB/s: opened in %.1f s", Double(f.size) / 1e9, CommandLine.arguments[1], Int(len / 60), Double(f.size) / len / 1e6, Date().timeIntervalSince(t)))
    var times: [Double] = []
    for k in 1...10 {
        let to = len * (Double(k) - 0.5) / 10; pause(1); t = Date(); p.seek(to); pause(0.1); let b = p.time; var ok = false
        while Date().timeIntervalSince(t) < 15 { let x = p.time; if abs(x - to) < 60, x != b, x > 0 { ok = true; break }; pause(0.02) }
        let e = Date().timeIntervalSince(t); times.append(e); print(String(format: "  %2d. minute %d: %@", k, Int(to / 60), ok ? String(format: "%.1f s", e) : "over 15 s"))
    }
    let o = times.sorted(); print(String(format: "fastest %.1f s, middle %.1f s, slowest %.1f s", o[0], (o[4] + o[5]) / 2, o[9])); s.stop(); p.close(keeping: v); VLC.shared.queue.sync {}
    exit(0)
} }
