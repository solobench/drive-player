import Foundation
import CoreGraphics
import ImageIO
@main struct PV { static func main() async {
    let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
    let rows = try! d.decode([DriveFile].self, from: Data(contentsOf: Paths.list)).filter { $0.isFolder != true && $0.size > 0 }
    let bad = Set((try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))) as! [[Any]]).map { $0[0] as! String })
    let ext = CommandLine.arguments[1], n = Int(CommandLine.arguments[3])!, out = URL(fileURLWithPath: CommandLine.arguments[4])
    let ids = CommandLine.arguments.count > 5 ? Set(try! String(contentsOfFile: CommandLine.arguments[5], encoding: .utf8).split(separator: "\n").map(String.init)) : nil
    LeanServer.start(); for _ in 0..<40 where !Connection.answers(LeanServer.port) { try? await Task.sleep(for: .milliseconds(250)) }
    let all = rows.filter { ($0.path as NSString).pathExtension.lowercased() == ext && !bad.contains($0.id) && (ids?.contains($0.id) ?? true) }.sorted { $0.id < $1.id }
    let step = max(1, all.count / n); var k = 0
    for f in stride(from: 0, to: all.count, by: step).prefix(n).map({ all[$0] }) {
        k += 1; let dir = out.appending(path: "\(ext)-\(k)"); try? FileManager.default.removeItem(at: dir)
        let t = Date(); nonisolated(unsafe) var len = 0.0, size = CGSize.zero
        var r = await Story.gather(path: Server.path(f.path), url: Server.url(f.path), local: nil, size: f.size, ext: ext, duration: 0, into: dir, slow: false, stop: Kept.Flag(), info: { len = $0; size = $1 }) { _, _ in }
        let quick = Date().timeIntervalSince(t); var note = ""
        if FileManager.default.fileExists(atPath: dir.appending(path: "short").path), CommandLine.arguments.contains("deep") { let t2 = Date()
            r = await Story.gather(path: Server.path(f.path), url: Server.url(f.path), local: nil, size: f.size, ext: ext, duration: len, into: dir, slow: true, deep: true, stop: Kept.Flag(), info: { _, _ in }) { _, _ in }
            note = String(format: " deep %.1fs", Date().timeIntervalSince(t2)) }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let pics = files.filter { $0.hasSuffix(".jpg") }, distinct = Set(pics.compactMap { try? Data(contentsOf: dir.appending(path: $0)) }).count
        print("\(ext) \(k): \(f.size / 1_000_000) MB, \(Int(len)) s, \(Int(size.width))x\(Int(size.height)) -> \(r) pictures \(pics.count) different \(distinct) marks \(files.filter { !$0.hasSuffix(".jpg") }) " + String(format: "%.1fs", quick) + note)
    }
    LeanServer.stop()
} }
