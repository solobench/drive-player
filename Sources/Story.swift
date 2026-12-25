import Foundation
import AVFoundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Fifteen small pictures from across a video, shown one after another when the user points at it.
/// They are kept on this Mac, so the second time is instant.
enum Story {
    static let count = 15
    static let root: URL = {
        let u = Paths.support.appending(path: "Previews"); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: u.appending(path: ".metadata_never_index").path, contents: nil); return u
    }()
    static func folder(_ i: Item) -> URL { root.appending(path: i.thumbFile.deletingPathExtension().lastPathComponent) }
    static func saved(_ i: Item) -> [Int] { (0..<count).filter { FileManager.default.fileExists(atPath: folder(i).appending(path: "\($0).jpg").path) } }
    static func has(_ i: Item, _ mark: String) -> Bool { FileManager.default.fileExists(atPath: folder(i).appending(path: mark).path) }
    /// Nothing more to prepare in the background: finished, a short clip with its still, or tried often enough for now.
    static func isDone(_ i: Item) -> Bool { has(i, "done") || has(i, "short") || tired(i) }
    static func complete(_ i: Item) -> Bool { has(i, "done") }
    /// Three failed goes: leave it for three days, then try again.
    static func tired(_ i: Item) -> Bool {
        let u = folder(i).appending(path: "tries"); guard let n = (try? String(contentsOf: u, encoding: .utf8)).flatMap({ Int($0) }), n >= 3 else { return false }
        let d = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date; return Date().timeIntervalSince(d ?? .distantPast) < 3 * 86400
    }
    static func forget(_ i: Item) { try? FileManager.default.removeItem(at: folder(i)) }
    /// How good a picture is as a video's still: 0 for title cards and near-black, higher for bright, varied pictures.
    static func worth(_ i: CGImage) -> Double {
        var g = [UInt8](repeating: 0, count: 160 * 90)
        guard let c = CGContext(data: &g, width: 160, height: 90, bitsPerComponent: 8, bytesPerRow: 160, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return 0 }
        c.interpolationQuality = .medium; c.draw(i, in: CGRect(x: 0, y: 0, width: 160, height: 90))
        var h = [Double](repeating: 0, count: 256), sum = 0.0; for v in g { h[Int(v)] += 1; sum += Double(v) }
        let n = Double(g.count), mean = sum / n, flat = (0..<256).map { h[max(0, $0 - 6)...min(255, $0 + 6)].reduce(0, +) }.max()! / n
        if flat > 0.8 || mean < 20 || mean > 235 { return 0 }
        let mix = stride(from: 0, to: 256, by: 8).reduce(0.0) { let p = h[$1..<$1 + 8].reduce(0, +) / n; return p > 0 ? $0 - p * log2(p) : $0 }
        return mix * min(1, mean / 60) * (1 - flat)
    }
    static func image(_ u: URL) -> CGImage? { CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } }
    /// Swaps a black or title-card still for the best of the fifteen. True when it changed.
    static func improveStill(_ dir: URL, _ still: URL) -> Bool {
        guard let now = image(still), worth(now) == 0 else { return false }
        let best = (0..<count).compactMap { n in image(dir.appending(path: "\(n).jpg")).map { (n, worth($0)) } }.max { $0.1 < $1.1 }
        guard let best, best.1 > 0 else { return false }
        try? FileManager.default.removeItem(at: still); try? FileManager.default.removeItem(at: dir.appending(path: "large.jpg"))
        try? String(best.0).write(to: dir.appending(path: "best"), atomically: true, encoding: .utf8)
        return (try? FileManager.default.copyItem(at: dir.appending(path: "\(best.0).jpg"), to: still)) != nil
    }
    /// Spread out first, so the first few pictures already cover the whole video.
    /// Picture 3 comes first because it is also the still shown on the card.
    static let order = [3, 11, 7, 13, 5, 9, 1, 0, 2, 4, 6, 8, 10, 12, 14]
    static func quick(_ i: Item) -> Bool { ["mp4", "m4v", "mov", "mkv"].contains((i.file as NSString).pathExtension.lowercased()) }
    /// One sharp picture for the top of the home page.
    static func large(_ i: Item) async -> CGImage? {
        let to = folder(i).appending(path: "large.jpg")
        func read() -> CGImage? { CGImageSourceCreateWithURL(to as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } }
        if let i = read() { return i }
        guard quick(i) else { return nil }
        for _ in 0..<20 where !Connection.answers(LeanServer.port) { try? await Task.sleep(for: .milliseconds(300)) }
        try? FileManager.default.createDirectory(at: folder(i), withIntermediateDirectories: true)
        let n = (try? String(contentsOf: folder(i).appending(path: "best"), encoding: .utf8)).flatMap { Int($0) }.flatMap { (0..<count).contains($0) ? $0 : nil } ?? 3
        _ = await FastFrames(path: i.wire, size: i.size, stop: Kept.Flag()).gather([n], side: 1920, mkv: (i.file as NSString).pathExtension.lowercased() == "mkv", found: { _, _ in }) { _, m in
            if let d = CGImageDestinationCreateWithURL(to as CFURL, UTType.jpeg.identifier as CFString, 1, nil) { CGImageDestinationAddImage(d, m, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary); CGImageDestinationFinalize(d) }
        }
        return read()
    }
    static func load(_ i: Item) async -> [Int: CGImage] {
        let dir = folder(i), have = saved(i)
        return await Task.detached(priority: .userInitiated) { var out: [Int: CGImage] = [:]
            for n in have { if let s = CGImageSourceCreateWithURL(dir.appending(path: "\(n).jpg") as CFURL, nil), let m = CGImageSourceCreateImageAtIndex(s, 0, nil) { out[n] = m } }; return out }.value
    }

    enum Result { case finished, needsSlow, stopped }
    /// Gathers the missing pictures. `got` is called for each as it arrives, on any thread. The slower ways use far more of
    /// the connection, so they only run when `slow` is set. `deep` is for a short clip the user points at.
    static func gather(path: String, url: String, local: URL?, size: Int64, ext: String, duration: Double, into dir: URL, slow: Bool, deep: Bool = false, stop: Kept.Flag, info found: @escaping @Sendable (Double, CGSize) -> Void, got: @escaping @Sendable (Int, CGImage) -> Void) async -> Result {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let missing = order.filter { !FileManager.default.fileExists(atPath: dir.appending(path: "\($0).jpg").path) }
        func mark(_ n: String) { FileManager.default.createFile(atPath: dir.appending(path: n).path, contents: nil) }
        /// Only a full set counts as finished. Anything less is counted as a failed go, so it is tried again later.
        func end() -> Result {
            if stop.on { return .stopped }
            let have = (0..<count).filter { FileManager.default.fileExists(atPath: dir.appending(path: "\($0).jpg").path) }.count
            let tries = dir.appending(path: "tries")
            if have >= count - 2 { mark("done"); try? FileManager.default.removeItem(at: tries) }
            else { try? String(((try? String(contentsOf: tries, encoding: .utf8)).flatMap { Int($0) } ?? 0) + 1).write(to: tries, atomically: true, encoding: .utf8) }
            return .finished
        }
        if missing.isEmpty { return end() }
        let keep: @Sendable (Int, CGImage) -> Void = { n, img in
            if let d = CGImageDestinationCreateWithURL(dir.appending(path: "\(n).jpg") as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.45, kCGImageDestinationImageMaxPixelSize: n == 3 ? 480 : 320] as CFDictionary); CGImageDestinationFinalize(d)
            }
            got(n, img)
        }
        let mp4 = ["mp4", "m4v", "mov"].contains(ext), lean = Connection.answers(LeanServer.port)
        if !lean { LeanServer.start() }
        let long = Length(duration)
        if mp4 || ext == "mkv", local == nil, lean, !deep {
            switch await FastFrames(path: path, size: size, stop: stop).gather(missing, mkv: !mp4, found: { long.set($0); found($0, $1) }, got: keep) {
            case .all: return end()
            case .few: if !stop.on { mark("short") }; return stop.on ? .stopped : .finished
            case .no: break
            }
        }
        if stop.on { return .stopped }
        if !slow, local == nil { return .needsSlow }
        if mp4 {
            let src = local == nil ? ByteSource(path: path, size: size, streams: 6, port: lean ? LeanServer.port : Server.port) : nil; src?.warm()
            stop.onSet { src?.stop() }
            let loader = Loader(src)
            func asset() -> AVURLAsset {
                if let local { return AVURLAsset(url: local) }
                let a = AVURLAsset(url: URL(string: "driveplayer://video/v." + ext)!); a.resourceLoader.setDelegate(loader, queue: loader.queue); return a
            }
            let first = asset(); guard let length = try? await first.load(.duration).seconds, length > 0.3, !stop.on else { src?.stop(); return end() }
            long.set(length)
            if let t = try? await first.loadTracks(withMediaType: .video).first, let s = try? await t.load(.naturalSize) { found(length, s) } else { found(length, .zero) }
            await withTaskGroup(of: Void.self) { g in
                for n in deep ? missing.sorted() : missing {
                    g.addTask {
                        if stop.on { return }
                        let gen = AVAssetImageGenerator(asset: asset()); gen.maximumSize = n == 3 ? CGSize(width: 480, height: 480) : CGSize(width: 320, height: 320); gen.appliesPreferredTrackTransform = true
                        let loose = length < 60 ? CMTime.zero : .positiveInfinity; gen.requestedTimeToleranceBefore = loose; gen.requestedTimeToleranceAfter = loose
                        if let img = try? await gen.image(at: CMTime(seconds: length * (Double(n) + 0.5) / Double(count), preferredTimescale: 600)).image, !stop.on { keep(n, img) }
                    }
                }
            }
            src?.stop(); withExtendedLifetime(loader) {}
        }
        // MKV and the older formats, and anything the quick way could not read.
        let left = order.filter { !FileManager.default.fileExists(atPath: dir.appending(path: "\($0).jpg").path) }
        if !left.isEmpty, !stop.on, let ff = Paths.tool("ffmpeg") {
            let exact = local == nil && Exact.isMarked(path) ? await Exact.url(path, lean: lean) : nil
            let from = local?.path ?? exact ?? (lean ? url.replacingOccurrences(of: ":\(Server.port)/", with: ":\(LeanServer.port)/") : url)
            if long.value <= 1 {
                let r = await run(ff, ["-hide_banner", "-nostdin", "-rw_timeout", "20000000", "-i", from], timeout: 40, started: { p in stop.onSet { if p.isRunning { p.terminate() } } })
                var m = MediaInfo(); Pictures.read(r.err, into: &m); if m.duration > 0 { long.set(m.duration); found(m.duration, CGSize(width: m.width, height: m.height)) }
            }
            let duration = long.value; if duration <= 1 { return end() }
            await withTaskGroup(of: Void.self) { g in
                for lane in 0..<3 {
                    g.addTask {
                        for n in stride(from: lane, to: left.count, by: 3).map({ left[$0] }) where !stop.on {
                            let to = dir.appending(path: "\(n).part.jpg")
                            _ = await run(ff, ["-hide_banner", "-nostdin", "-loglevel", "error", "-rw_timeout", "20000000", "-ss", String(format: "%.1f", duration * (Double(n) + 0.5) / Double(count)), "-skip_frame", "nokey", "-noaccurate_seek", "-probesize", "1M", "-analyzeduration", "500000", "-i", from,
                                               "-an", "-sn", "-dn", "-frames:v", "1", "-vf", "scale=320:-2", "-q:v", "8", "-f", "image2", "-y", to.path], timeout: 40, quality: .userInitiated, started: { p in stop.onSet { if p.isRunning { p.terminate() } } })
                            if let s = CGImageSourceCreateWithURL(to as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(s, 0, nil), !stop.on { keep(n, img) }
                            try? FileManager.default.removeItem(at: to)
                        }
                    }
                }
            }
        }
        return end()
    }
    /// The video's length, learned part-way by whichever step finds it first.
    private final class Length: @unchecked Sendable { private let l = NSLock(); private var v: Double; init(_ d: Double) { v = d }
        var value: Double { l.withLock { v } }; func set(_ d: Double) { l.withLock { if d > 0 { v = d } } } }

    /// Feeds Apple's image maker from the shared in-memory copy of the video.
    final class Loader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
        let src: ByteSource?, queue = DispatchQueue(label: "story"), work = DispatchQueue(label: "story.read", qos: .userInitiated, attributes: .concurrent)
        init(_ s: ByteSource?) { src = s }
        func resourceLoader(_ l: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource q: AVAssetResourceLoadingRequest) -> Bool {
            guard let src else { return false }
            work.async {
                if let c = q.contentInformationRequest { src.confirmSize(); c.contentType = UTType.mpeg4Movie.identifier; c.contentLength = src.size; c.isByteRangeAccessSupported = true }
                if let d = q.dataRequest {
                    let end = d.requestsAllDataToEndOfResource ? src.size : min(src.size, d.requestedOffset + Int64(d.requestedLength)); var at = d.requestedOffset
                    let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 1 << 17); defer { buf.deallocate() }
                    while at < end, !q.isCancelled {
                        let n = src.read(at: at, into: buf, count: Int(min(Int64(1 << 17), end - at)))
                        if n <= 0 { q.finishLoading(with: URLError(.networkConnectionLost)); return }
                        d.respond(with: Data(bytes: buf, count: n)); at += Int64(n)
                    }
                }
                if !q.isCancelled { q.finishLoading() }
            }
            return true
        }
    }
}
