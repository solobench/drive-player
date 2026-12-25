// Times gathering the 15 preview pictures.
import SwiftUI
import AppKit
@main struct T { static func main() async {
    setvbuf(stdout, nil, _IOLBF, 0)
    let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
    let info = (try? d.decode([String: MediaInfo].self, from: Data(contentsOf: Paths.info))) ?? [:]
    for l in try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8).split(separator: "\n") {
        let b = l.split(separator: "|", maxSplits: 2).map(String.init), ext = (b[2] as NSString).pathExtension.lowercased(), t = Date(), lock = NSLock(); nonisolated(unsafe) var at: [Double] = []
        let dir = URL(fileURLWithPath: CommandLine.arguments[2]).appending(path: UUID().uuidString), stop = Kept.Flag()
        DispatchQueue.global().asyncAfter(deadline: .now() + 28) { stop.set() }
        await Story.gather(path: Server.path(b[2]), url: Server.url(b[2]), local: nil, size: Int64(b[0])!, ext: ext, duration: info[b[1]]?.duration ?? 600, into: dir, stop: stop, info: { _, _ in }) { _, _ in lock.withLock { at.append(Date().timeIntervalSince(t)) } }
        print("\(Int(b[0])! / 1_000_000) MB .\(ext): \(at.count) images; first \(String(format: "%.1f", at.first ?? -1)) s, fifth \(String(format: "%.1f", at.count > 4 ? at[4] : -1)) s, last \(String(format: "%.1f", at.last ?? -1)) s")
    }
    exit(0)
} }
