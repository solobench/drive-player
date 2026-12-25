// Shows the hover preview off-screen for one video and checks that the picture really changes.
import SwiftUI
import AppKit
@main struct T { @MainActor static func main() {
    setvbuf(stdout, nil, _IOLBF, 0); _ = NSApplication.shared; UserDefaults.standard.register(defaults: ["hoverPreview": true])
    let b = try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8).split(separator: "\n").last!.split(separator: "|", maxSplits: 2).map(String.init)
    let i = Item(DriveFile(id: b[1], path: b[2], size: Int64(b[0])!, modified: .now, added: .now), user: .init(), info: .init())
    func show(_ label: String, _ limit: Double) {
        let h = NSHostingView(rootView: HoverPreview(item: i).frame(width: 320, height: 180)); h.frame = .init(x: 0, y: 0, width: 320, height: 180)
        let w = NSWindow(contentRect: h.frame, styleMask: [.borderless], backing: .buffered, defer: false); w.contentView = h
        var seen = Set<Int>(), t = Date(), first: Double?
        while Date().timeIntervalSince(t) < limit { RunLoop.main.run(until: Date() + 0.2); h.layoutSubtreeIfNeeded()
            let r = h.bitmapImageRepForCachingDisplay(in: h.bounds)!; h.cacheDisplay(in: h.bounds, to: r)
            // Ignore the bar along the bottom and hash the picture itself.
            var hash = Hasher(); for y in stride(from: 10, to: 140, by: 9) { for x in stride(from: 10, to: 310, by: 11) { hash.combine(r.colorAt(x: x * r.pixelsWide / 320, y: y * r.pixelsHigh / 180)?.redComponent) } }
            if Story.saved(i).count > 1 { if seen.insert(hash.finalize()).inserted, seen.count == 2 { first = Date().timeIntervalSince(t) } } }
        print("\(label): \(seen.count) different pictures in \(Int(limit)) s; flipping after \(first.map { String(format: "%.1f s", $0) } ?? "-"); saved \(Story.saved(i).count)/15, done \(Story.isDone(i))"); _ = t; t = Date(); w.contentView = nil
    }
    show("first hover", 22); show("second hover", 10); exit(0)
} }
