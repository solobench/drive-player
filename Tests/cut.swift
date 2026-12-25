// Plays a video, restarts the streaming server underneath it, and checks that playback carries on.
import Foundation
import AppKit
@main struct T { static func main() {
    setvbuf(stdout, nil, _IOLBF, 0); VLC.shared.warmUp()
    let f = CommandLine.arguments[1].split(separator: "|", maxSplits: 1).map(String.init), v = NSView(frame: .init(x: 0, y: 0, width: 64, height: 36))
    func pause(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    let s = ByteSource(path: Server.path(f[1]), size: Int64(f[0])!), p = VLCPlayer(); s.warm()
    p.open(.stream(s), startAt: 0, in: v, volume: 0) { _ in }
    let t = Date(); while p.time < 3000/1000, Date().timeIntervalSince(t) < 30 { pause(0.1) }
    print("playing at", Int(p.time), "s; restarting the server")
    let k = Process(); k.executableURL = URL(fileURLWithPath: "/bin/launchctl"); k.arguments = ["kickstart", "-k", "gui/\(getuid())/\(Server.label)"]; try! k.run(); k.waitUntilExit()
    var last = p.time, still = 0.0, worst = 0.0
    for _ in 0..<250 { pause(0.1); let n = p.time; if n == last { still += 0.1; worst = max(worst, still) } else { still = 0; last = n } }
    print(String(format: "25 s later: at %d s, longest freeze %.1f s, state %@", Int(p.time), worst, "\(p.state)")); s.stop(); p.close(keeping: v); VLC.shared.queue.sync {}; exit(0)
} }
