// Splits preview time into: first byte, index read, first picture, all pictures.
import SwiftUI
import AVFoundation
@main struct T { static func main() async {
    setvbuf(stdout, nil, _IOLBF, 0)
    for l in try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8).split(separator: "\n") where !l.hasSuffix(".mkv") {
        let b = l.split(separator: "|", maxSplits: 2).map(String.init), t = Date(); let el: @Sendable () -> String = { String(format: "%.1f", Date().timeIntervalSince(t)) }
        let s = ByteSource(path: Server.path(b[2]), size: Int64(b[0])!, streams: 20); s.warm(); s.confirmSize(); let first = el()
        let ld = Story.Loader(s); let mk: @Sendable () -> AVURLAsset = { let a = AVURLAsset(url: URL(string: "driveplayer://video/v.mp4")!); a.resourceLoader.setDelegate(ld, queue: ld.queue); return a }
        let d = try! await mk().load(.duration).seconds; let idx = el(); let at = NSMutableArray(), lock = NSLock()
        await withTaskGroup(of: Void.self) { g in for n in 0..<15 { g.addTask { let x = AVAssetImageGenerator(asset: mk()); x.maximumSize = CGSize(width: 240, height: 240); x.requestedTimeToleranceBefore = CMTime.positiveInfinity; x.requestedTimeToleranceAfter = CMTime.positiveInfinity
            if (try? await x.image(at: CMTime(seconds: d * (Double(n) + 0.5) / 15, preferredTimescale: 600))) != nil { lock.withLock { at.add(el()) } } } } }
        print("\(Int(b[0])! / 1_000_000) MB: answer \(first), index \(idx), pictures \(at.componentsJoined(by: " "))"); s.stop()
    }
    exit(0)
} }
