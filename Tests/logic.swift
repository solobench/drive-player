import Foundation
import AppKit
nonisolated(unsafe) var bad = 0
func check(_ n: String, _ ok: Bool, _ extra: String = "") { print(ok ? "PASS" : "FAIL", n, extra); if !ok { bad += 1 } }
@main struct T { @MainActor static func main() async {
    precondition(Paths.support.path.contains("scratchpad"), "wrong home")
    // titles
    let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
    let rows = try! d.decode([DriveFile].self, from: Data(contentsOf: Paths.list)).filter { $0.isFolder != true && Kind($0.path) == .video }
    var blank = 0, advert = 0, ghost = 0, eps = 0
    for r in rows { let p = r.path.split(separator: "/").map(String.init), t = displayTitle(file: p.last!, folder: p.dropLast().last)
        if t.title.trimmingCharacters(in: .whitespaces).isEmpty { blank += 1 }; if t.title.range(of: #"(?i)visit\s+\S+\s+for\s+more"#, options: .regularExpression) != nil { advert += 1 }
        if t.title.unicodeScalars.contains(where: { [0x200B, 0xFEFF, 0x2060].contains($0.value) }) { ghost += 1 }; if t.episode != nil { eps += 1 } }
    check("titles", blank == 0 && advert == 0 && ghost == 0, "videos \(rows.count) blank \(blank) adverts \(advert) hidden characters \(ghost) with episode \(eps)")
    check("episode S02E05", displayTitle(file: "Some.Show.S02E05.1080p.mkv", folder: nil).episode == "S02E05"); check("not an episode", displayTitle(file: "Clip 1920x1080.mp4", folder: nil).episode == nil)
    check("only advert uses folder", displayTitle(file: "Visit abc.com FOR MORE 12.mp4", folder: "Trip To Goa").title.contains("Goa"))
    // damaged data never crashes
    var g = SystemRandomNumberGenerator(); let pic = (try! FileManager.default.contentsOfDirectory(at: Paths.thumbs, includingPropertiesForKeys: nil)).first { $0.pathExtension == "jpg" }!
    var exif = [UInt8]([0xFF, 0xD8, 0xFF, 0xE1, 0, 200, 0x45, 0x78, 0x69, 0x66, 0, 0, 0x4D, 0x4D, 0, 42, 0, 0, 0, 8]) + [UInt8](repeating: 7, count: 4000)
    for _ in 0..<20000 { var b = exif; for _ in 0..<12 { b[Int.random(in: 4..<240, using: &g)] = UInt8.random(in: 0...255, using: &g) }; _ = PhotoThumb.inner(Data(b)) }; exif = []; _ = pic
    let mkv = [UInt8](try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))); var opened = 0, pics = 0
    func rd(_ b: [UInt8]) -> (Int64, Int) -> [UInt8]? { { o, n in o < 0 || o >= b.count || n < 0 ? nil : Array(b[Int(o)..<min(b.count, Int(o) + min(n, 1 << 26))]) } }
    let whole = MKVIndex(rd(mkv)); check("mkv index", (whole?.cues.count ?? 0) > 3 && (whole?.duration ?? 0) > 1, "cues \(whole?.cues.count ?? 0) pictures \(whole!.cues.filter { whole!.picture($0, rd(mkv)) != nil }.count)")
    for k in 0..<3000 { var b = mkv; let zone = k % 2 == 0 ? 0..<2000 : max(0, b.count - 2000)..<b.count
        for _ in 0..<Int.random(in: 1...20) { b[Int.random(in: zone)] = UInt8.random(in: 0...255) }
        if let x = MKVIndex(rd(b)) { opened += 1; for c in x.cues.prefix(3) where x.picture(c, rd(b)) != nil { pics += 1 } } }
    check("damaged files survive", true, "3000 broken MKVs (\(opened) still opened), 20000 broken photos")
    // library
    let m = Model.shared; let t0 = Date(); m.start(); while !m.loaded { try? await Task.sleep(for: .milliseconds(20)) }
    print("     list ready in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
    check("empty videos left out", m.items.allSatisfy { $0.size != 0 }, "videos \(m.items.count)")
    m.place = .folder(""); let a = m.subfolders; check("folders shown", !a.isEmpty, "\(a.count)")
    m.sort = .name; let named = m.subfolders.filter { $0.files > 0 && !$0.name.hasPrefix(".") }.map(\.name); check("folders by name", named == named.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    m.sort = .largest; let big = m.subfolders.filter { $0.files > 0 && !$0.name.hasPrefix(".") }.map(\.bytes); check("folders by size", big == big.sorted(by: >))
    m.sort = .newest; let deep = m.subfolders.first { $0.folders > 0 && $0.files > 0 }!
    m.place = .folder(deep.path); let here = m.flat.filter { $0.kind == .video }.count; check("folder number is what opens", here == deep.here, "\(here) = \(deep.here)")
    let kid = m.subfolders.first!; m.place = .folder(kid.path); check("back", { m.goBack(); return m.place == .folder(deep.path) }()); check("back again", { m.goBack(); return m.place == .folder("") }())
    check("forward", { m.goForward(); return m.place == .folder(deep.path) }()); m.goUp(); check("up", m.place == .folder((deep.path as NSString).deletingLastPathComponent)); check("up clears forward", m.ahead.isEmpty)
    m.place = .folder(deep.path); m.query = "mp4"; try? await Task.sleep(for: .milliseconds(400)); let all = m.flat.count; m.searchHere = true; let inside = m.flat.count
    check("search this folder", inside <= all && m.flat.allSatisfy { $0.path.hasPrefix(deep.path + "/") }, "\(all) in all, \(inside) here"); m.query = ""
    m.place = .all; m.lengths = .short; check("says what is unmeasured", m.unmeasured == m.items.filter { !$0.user.hidden && $0.info.duration == 0 }.count, "\(m.unmeasured)"); m.lengths = .any
    check("arrivals", !m.arrivals.isEmpty, "\(m.arrivals.count) folders, \(m.arrivals.reduce(0) { $0 + $1.items.count }) videos")
    // repair of old previews
    let fm = FileManager.default; try? await Task.sleep(for: .seconds(4)); var done = 0, short = 0, wrong = 0
    for f in try! fm.contentsOfDirectory(at: Story.root, includingPropertiesForKeys: nil) { let n = (0..<15).filter { fm.fileExists(atPath: f.appending(path: "\($0).jpg").path) }.count
        if fm.fileExists(atPath: f.appending(path: "done").path) { done += 1; if n < 13 { wrong += 1 } }; if fm.fileExists(atPath: f.appending(path: "short").path) { short += 1 } }
    check("preview repair", wrong == 0 && short > 40, "good \(done), short clips \(short), wrongly finished \(wrong)")
    print(bad == 0 ? "ALL PASS" : "\(bad) FAILED"); exit(bad == 0 ? 0 : 1)
} }
