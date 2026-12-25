import Foundation
import AppKit
import ImageIO

/// Makes and loads the still picture for each video. What is on screen goes first, and nothing new is
/// started while a video is playing, so pictures never slow playback down.
@MainActor final class Pictures {
    static let shared = Pictures()
    private var wanted: [Item] = []            // on screen, most recent last
    private var backlog: [Item] = []
    private var busy = Set<String>()
    private var tried: [String: Int] = [:]
    /// Pressing play stops picture-making at once, so the video gets the whole connection.
    var idle: Bool { busy.isEmpty && !wanted.contains(where: needs) }
    var playing = false { didSet { if playing { Stories.shared.halt(); for p in running where p.isRunning { p.terminate() } } else { pump(); pumpPhotos(); Stories.shared.pump() } } }
    private var running: [Process] = []
    private let limit = 2
    /// A picture in memory, with the longer side it was asked for.
    private final class Held { let image: NSImage, side: Int; init(_ i: NSImage, _ s: Int) { image = i; side = s } }
    /// 120 MB on a Mac with 16 GB; folder covers and backdrops take their own share beside it.
    private static let room = Int(min(240_000_000, max(60_000_000, ProcessInfo.processInfo.physicalMemory / 143)))
    private let cache: NSCache<NSString, Held> = { let c = NSCache<NSString, Held>(); c.totalCostLimit = Pictures.room; return c }()
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
    private init() {
        pressure.setEventHandler { MainActor.assumeIsolated { let p = Pictures.shared
            let fine = p.pressure.data.contains(.normal); p.cache.totalCostLimit = fine ? Pictures.room : Pictures.room / 4; if !fine { p.ahead = []; p.cache.removeAllObjects() } } }
        pressure.activate()
    }

    func fillInBackground() {
        Task {
            // One look at the folder, away from the screen's thread, instead of a question to the disk for every video.
            let made = await Task.detached(priority: .utility) { Set((try? FileManager.default.contentsOfDirectory(atPath: Paths.thumbs.path)) ?? []) }.value
            backlog = Model.shared.items.filter { !made.contains($0.stem + ".jpg") && !$0.info.failed }.sorted { $0.added < $1.added }; pump()
        }
    }
    private func needs(_ i: Item) -> Bool { ((i.kind == .video && (!Story.quick(i) || Stories.shared.gaveUp(i)))) && !i.info.failed && tried[i.id, default: 0] < 2 && !busy.contains(i.id) && !FileManager.default.fileExists(atPath: i.thumbFile.path) }

    // Photos are quick to make, so several are made at once, and only for what is on screen.
    private var photos: [Item] = [], making = Set<String>()
    var photosBusy: Bool { !making.isEmpty }
    private func pumpPhotos() {
        guard !playing, Model.shared.problem == nil, Kept.free > 1_000_000_000 else { return }
        while making.count < 6, let i = photos.popLast() {
            guard i.size > 0, !making.contains(i.id), tried[i.id, default: 0] < 2, !FileManager.default.fileExists(atPath: i.thumbFile.path) else { continue }
            making.insert(i.id); tried[i.id, default: 0] += 1
            Task { if await PhotoThumb.make(i.wire, i.size, to: i.thumbFile) { changed(i) } else if await Server.status(i.live()) == 404 { i.lost = true }; making.remove(i.id); pumpPhotos(); if making.isEmpty { Stories.shared.pump() } }
        }
    }
    func appeared(_ i: Item) { if i.kind == .picture { guard !FileManager.default.fileExists(atPath: i.thumbFile.path) else { return }; Stories.shared.yield(); photos.removeAll { $0 == i }; photos.append(i); pumpPhotos(); return }; if needs(i) { wanted.removeAll { $0 == i }; wanted.append(i); pump() } }
    func disappeared(_ i: Item) { photos.removeAll { $0 == i }; wanted.removeAll { $0 == i } }

    func wake() { pump(); pumpPhotos() }
    private func pump() {
        guard !playing, Model.shared.problem == nil, Kept.free > 2_000_000_000 else { return }
        while busy.count < limit {
            let next: Item
            if let w = wanted.popLast() { next = w } else if busy.isEmpty, let b = backlog.popLast() { next = b } else { return }
            guard needs(next) else { continue }
            busy.insert(next.id); tried[next.id, default: 0] += 1
            Task { await make(next); busy.remove(next.id); pump() }
        }
    }

    private func make(_ i: Item) async {
        guard let ff = Paths.tool("ffmpeg") else { return }
        let tmp = i.thumbFile.deletingPathExtension().appendingPathExtension("part.jpg")
        var info = i.info; let from = if let k = Kept.shared.file(i) { k.path } else { await i.live() }
        let first = info.duration > 0 ? info.duration * 0.2 : (i.size > 400_000_000 ? 240 : i.size > 60_000_000 ? 45 : 3)
        for at in [first, 2] {
            try? FileManager.default.removeItem(at: tmp)
            let r = await run(ff, ["-hide_banner", "-nostdin", "-rw_timeout", "25000000", "-ss", String(format: "%.0f", at), "-skip_frame", "nokey", "-probesize", "1M", "-analyzeduration", "1M", "-i", from, "-an", "-sn", "-dn",
                                   "-frames:v", "1", "-vf", "scale=640:-2", "-q:v", "5", "-f", "image2", "-y", tmp.path], timeout: 75, started: { p in Task { @MainActor in let me = Pictures.shared; me.running.removeAll { !$0.isRunning }; me.running.append(p); if me.playing { p.terminate() } } })
            if playing { tried[i.id, default: 1] -= 1; try? FileManager.default.removeItem(at: tmp); return }
            Pictures.read(r.err, into: &info)
            if let a = try? FileManager.default.attributesOfItem(atPath: tmp.path), (a[.size] as? Int ?? 0) > 800 {
                try? FileManager.default.removeItem(at: i.thumbFile); try? FileManager.default.moveItem(at: tmp, to: i.thumbFile)
                Model.shared.learned(i, info); i.picture += 1; return
            }
            if info.duration == 0 { break }
        }
        if info.duration > 0 { Model.shared.learned(i, info) }
    }

    /// ffmpeg prints the length and picture size while opening the file, so no second request is needed.
    nonisolated static func read(_ log: String, into info: inout MediaInfo) {
        if let m = log.firstMatch(of: #/Duration: (\d+):(\d\d):(\d\d)/#) { info.duration = Double(Int(m.1)! * 3600 + Int(m.2)! * 60 + Int(m.3)!) }
        if let m = log.firstMatch(of: #/Video: .*?[ ,](\d{3,5})x(\d{3,5})/#) { info.width = Int(m.1)!; info.height = Int(m.2)! }
    }

    // MARK: Showing

    /// One picture being read, or waiting for its turn, and everyone who asked for it.
    private final class Read { let item: Item, side: Int, edition: Int; var asked: [Int: CheckedContinuation<NSImage?, Never>] = [:]; var started = false; init(_ i: Item, _ s: Int, _ e: Int) { item = i; side = s; edition = e } }
    private var reads: [String: Read] = [:], queue: [Read] = [], ahead: [Item] = []
    private var active = 0, tickets = 0, last = 0, editions: [String: Int] = [:]
    private let readers = 4

    func cached(_ i: Item) -> NSImage? { cache.object(forKey: i.id as NSString)?.image }
    /// The picture, read away from the main thread and ready to draw. `side` is the longer side in pixels.
    /// What was asked for last is read first. When the one who asked is gone before its turn, the picture is not read and the answer is nil.
    func load(_ i: Item, side: Int = 640) async -> NSImage? {
        lookAhead(i)
        if let h = cache.object(forKey: i.id as NSString), h.side >= side { return h.image }
        if Task.isCancelled { return nil }
        tickets += 1; let ticket = tickets, id = i.id
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                let e = editions[id, default: 0]
                // An older version of the picture, or a smaller one, is no answer to this question.
                if let r = reads[id], r.edition == e, r.side >= side { r.asked[ticket] = c; if !r.started { queue.removeAll { $0 === r }; queue.append(r) } }
                else { let r = Read(i, side, e); r.asked[ticket] = c; reads[id] = r; queue.append(r) }
                next()
            }
        } onCancel: { Task { @MainActor in Pictures.shared.passed(id, ticket) } }
    }
    private func passed(_ id: String, _ ticket: Int) {
        for r in queue where r.item.id == id {
            guard let c = r.asked.removeValue(forKey: ticket) else { continue }
            c.resume(returning: nil); if r.asked.isEmpty { queue.removeAll { $0 === r }; if reads[id] === r { reads[id] = nil } }; return
        }
    }
    /// Pictures that will probably be wanted in a moment, the nearest first. They are read only while nothing on screen is waiting.
    func soon(_ items: [Item]) { ahead = items.reversed(); next() }
    /// Scrolling asks for one picture after another; the ones that follow in the same direction are read before they come into view.
    private func lookAhead(_ i: Item) {
        let m = Model.shared; guard i.kind == .video || i.kind == .picture, m.place != .home || !m.query.isEmpty else { return }
        let all = m.flat; guard !all.isEmpty else { return }
        let near = max(0, min(last, all.count) - 80)..<min(all.count, last + 80)
        guard let at = all[near].firstIndex(where: { $0 === i }) ?? all.firstIndex(where: { $0 === i }) else { return }
        let down = at >= last; last = at
        soon((1...16).compactMap { let k = down ? at + $0 : at - $0; return all.indices.contains(k) && (all[k].kind == .video || all[k].kind == .picture) ? all[k] : nil })
    }
    private func next() {
        while active < readers {
            if let r = queue.popLast() { read(r); continue }
            // One reader stays free for what the next turn of the wheel brings.
            guard active < readers - 1, let i = ahead.popLast() else { return }
            if cached(i) == nil, reads[i.id] == nil { let r = Read(i, 640, editions[i.id, default: 0]); reads[i.id] = r; read(r) }
        }
    }
    private func read(_ r: Read) {
        r.started = true; active += 1; let u = r.item.thumbFile, side = r.side, id = r.item.id
        Task {
            let img = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let s = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceShouldCacheImmediately: true] as CFDictionary).map(Pictures.ready)
            }.value
            let n = img.map { NSImage(cgImage: $0, size: .zero) }
            if let img, let n, r.edition == editions[id, default: 0] { cache.setObject(Held(n, side), forKey: id as NSString, cost: img.bytesPerRow * img.height) }
            active -= 1; if reads[id] === r { reads[id] = nil }
            r.asked.values.forEach { $0.resume(returning: n) }; next()
        }
    }
    /// The same picture with its bytes in the order the screen uses, so nothing is left to convert on the main thread.
    nonisolated private static func ready(_ i: CGImage) -> CGImage {
        let clear = ![.none, .noneSkipFirst, .noneSkipLast].contains(i.alphaInfo), kind = (clear ? CGImageAlphaInfo.premultipliedFirst : .noneSkipFirst).rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let space = i.colorSpace, space.model == .rgb, let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: kind) else { return i }
        c.interpolationQuality = .none; c.setBlendMode(.copy); c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height)); return c.makeImage() ?? i
    }
    private func outdated(_ i: Item) { editions[i.id, default: 0] += 1; cache.removeObject(forKey: i.id as NSString) }
    func drop(_ i: Item) { try? FileManager.default.removeItem(at: i.thumbFile); outdated(i); tried[i.id] = 0 }
    func again(_ i: Item) { tried[i.id] = 0 }
    func changed(_ i: Item) { outdated(i); i.picture += 1 }
    func forget(_ i: Item) { try? FileManager.default.removeItem(at: i.thumbFile); outdated(i); tried[i.id] = 0; i.picture += 1; appeared(i) }
}
