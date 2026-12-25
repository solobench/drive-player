import SwiftUI
import AppKit
import ImageIO
import IOSurface

/// A photo on its way from Google Drive, which can be dropped at any moment.
final class PhotoHold: @unchecked Sendable {
    private let lock = NSLock(); private var line: Connection?, off = false
    var dropped: Bool { lock.withLock { off } }
    func take(_ c: Connection) -> Bool { lock.withLock { if !off { line = c }; return !off } }
    func leave() { lock.withLock { line = nil } }
    func drop() { let l = lock.withLock { off = true; let l = line; line = nil; return l }; l?.cancel() }
}

/// What the camera wrote down about a photo.
struct PhotoFacts: Sendable {
    var width = 0, height = 0, taken: Date?, camera = "", lens = "", exposure = ""
    init(_ s: CGImageSource) {
        guard let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] else { return }
        width = p[kCGImagePropertyPixelWidth] as? Int ?? 0; height = p[kCGImagePropertyPixelHeight] as? Int ?? 0
        if (p[kCGImagePropertyOrientation] as? Int ?? 1) > 4 { swap(&width, &height) }
        let e = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], t = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        if let d = e[kCGImagePropertyExifDateTimeOriginal] as? String { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"; taken = f.date(from: d) }
        let make = t[kCGImagePropertyTIFFMake] as? String ?? "", model = t[kCGImagePropertyTIFFModel] as? String ?? ""
        camera = model.lowercased().hasPrefix(make.lowercased()) ? model : make + " " + model
        lens = e[kCGImagePropertyExifLensModel] as? String ?? ""
        var x: [String] = []
        if let s = e[kCGImagePropertyExifExposureTime] as? Double, s > 0 { x.append(s < 0.4 ? "1/\(Int((1 / s).rounded())) s" : "\(s.formatted(.number.precision(.fractionLength(0...1)))) s") }
        if let f = e[kCGImagePropertyExifFNumber] as? Double { x.append("ƒ/" + f.formatted(.number.precision(.fractionLength(0...1)))) }
        if let i = (e[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first { x.append("ISO \(i)") }
        exposure = x.joined(separator: "  ")
    }
}

/// A photo ready for the screen. In a shared surface it is there at once: handing over a plain picture this size blocks the main thread for 14 ms.
final class PhotoSheet: @unchecked Sendable {
    let face: Any, width: Int, height: Int
    var shape: Double { Double(width) / Double(max(1, height)) }
    init?(_ i: CGImage) {
        width = i.width; height = i.height
        let paint = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let c = CGColorSpace(name: CGColorSpace.displayP3), let s = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA]) else { return nil }
        if let p = c.copyPropertyList() { IOSurfaceSetValue(s, kIOSurfaceColorSpace, p) }
        s.lock(options: [], seed: nil); defer { s.unlock(options: [], seed: nil) }
        guard let g = CGContext(data: s.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: s.bytesPerRow, space: c, bitmapInfo: paint) else { return nil }
        g.setBlendMode(.copy); g.draw(i, in: CGRect(x: 0, y: 0, width: width, height: height)); face = s
    }
}

/// Large photos for the viewer. It fetches the one on screen first and its neighbours after it, and drops whatever was passed.
/// Photos are unpacked at the size of the window. The whole of one is unpacked only when it is zoomed into, and only one at a time.
@MainActor final class PhotoStore {
    static let shared = PhotoStore()
    enum Trouble { case lost, broken, empty, large, away }
    private final class Job { let item: Item, hold = PhotoHold(); var flowing = false; init(_ i: Item) { item = i } }
    private let cache: NSCache<NSString, PhotoSheet> = { let c = NSCache<NSString, PhotoSheet>(); c.countLimit = 4; c.totalCostLimit = 110_000_000; return c }()
    /// The files themselves, so zooming in does not fetch a photo again.
    private let files: NSCache<NSString, NSData> = { let c = NSCache<NSString, NSData>(); c.totalCostLimit = 32_000_000; return c }()
    private var jobs: [String: Job] = [:], wanted: [Item] = [], pixels = CGSize(width: 2560, height: 1700)
    private var troubles: [String: Trouble] = [:], known: [String: PhotoFacts] = [:]
    /// Told when a photo has arrived, when it cannot, and how much of it is here.
    var arrived: (Item) -> Void = { _ in }, moved: (Item, Double) -> Void = { _, _ in }

    func cached(_ i: Item) -> PhotoSheet? { cache.object(forKey: i.id as NSString) }
    func trouble(_ i: Item) -> Trouble? { i.lost ? .lost : i.size == 0 ? .empty : i.size < 0 || i.size >= 200_000_000 ? .large : troubles[i.id] }
    func facts(_ i: Item) -> PhotoFacts? { known[i.id] }
    func facts(id: String) -> PhotoFacts? { known[id] }
    var busy: Bool { !jobs.isEmpty }

    /// Everything worth having now, the photo on screen first. Anything else on its way is dropped.
    func want(_ l: [Item], pixels p: CGSize) {
        if p.width > pixels.width * 1.15 || p.height > pixels.height * 1.15 { cache.removeAllObjects() }; pixels = p
        cache.countLimit = 4; wanted = l; let ids = Set(l.map(\.id))
        for (id, j) in jobs where !ids.contains(id) { j.hold.drop(); jobs[id] = nil }
        pump()
    }
    func again(_ i: Item) { troubles[i.id] = nil; i.lost = false; pump() }
    /// The viewer is closed: the last photo is kept, and the files, which are small, so opening one again waits for nothing.
    func rest() { want([], pixels: pixels); cache.countLimit = 1; if !Pictures.shared.photosBusy { Stories.shared.pump() } }

    /// Neighbours start once the first photo is flowing: Drive takes about two seconds to answer, and that wait is shared this way.
    private func pump() {
        guard let first = wanted.first else { return }
        for (n, i) in wanted.enumerated() where jobs[i.id] == nil && cached(i) == nil && trouble(i) == nil {
            if n > 0 { guard jobs.count < 3, i.size < 15_000_000, jobs[first.id]?.flowing ?? true else { continue } }
            start(i)
        }
    }
    private func start(_ i: Item) {
        let j = Job(i), path = i.wire, size = i.size, room = pixels, id = i.id, thumb = i.thumbFile, have = files.object(forKey: id as NSString) as Data?
        jobs[id] = j; Stories.shared.yield()
        Task {
            let d: Data? = if let have { have } else { await PhotoThumb.fetch(path, size, Int(size), hold: j.hold) { n in Task { @MainActor in self.heard(j, Double(n) / Double(size)) } } }
            if j.hold.dropped { return }
            var got: (sheet: PhotoSheet, facts: PhotoFacts)?, better = false
            if let d { (got, better) = await Task.detached(priority: .userInitiated) { Self.alone { guard let g = Self.unpack(d, room: room), let s = PhotoSheet(g.image) else { return (nil, false) }; return ((s, g.facts), PhotoThumb.improve(thumb, with: g.image)) } }.value; files.setObject(d as NSData, forKey: id as NSString, cost: d.count) }
            else if await Server.status(i.live()) == 404 { i.lost = true } else if !j.hold.dropped { troubles[id] = .away }
            if better { Pictures.shared.changed(i) }
            if let got { cache.setObject(got.sheet, forKey: id as NSString, cost: got.sheet.width * got.sheet.height * 4); known[id] = got.facts } else if d != nil { troubles[id] = .broken }
            guard jobs[id] === j else { return }
            jobs[id] = nil; arrived(i); pump(); if jobs.isEmpty, !Pictures.shared.photosBusy { Stories.shared.pump() }
        }
    }
    private func heard(_ j: Job, _ part: Double) {
        guard jobs[j.item.id] === j else { return }
        moved(j.item, part); if !j.flowing { j.flowing = true; pump() }
    }
    /// The photo in all its detail, for zooming. Very large ones are held to 48 million points, about 190 MB.
    func whole(_ i: Item) async -> PhotoSheet? {
        guard let d = files.object(forKey: i.id as NSString) as Data?, let f = known[i.id], let c = cached(i), max(f.width, f.height) > max(c.width, c.height) else { return nil }
        let shape = Double(max(f.width, f.height)) / Double(max(1, min(f.width, f.height)))
        let longest = Int(min(Double(max(f.width, f.height)), (48_000_000 * shape).squareRoot(), 16000))
        return await Task.detached(priority: .userInitiated) { Self.alone { Self.unpack(d, room: CGSize(width: longest, height: longest)).flatMap { PhotoSheet($0.image) } } }.value
    }
    /// One photo is unpacked at a time: each takes several times its final size while that lasts.
    private static let bench = DispatchQueue(label: "photos.unpack", qos: .userInitiated)
    nonisolated private static func alone<T>(_ f: () -> T) -> T { bench.sync { autoreleasepool(invoking: f) } }
    nonisolated private static func unpack(_ d: Data, room: CGSize) -> (image: CGImage, facts: PhotoFacts)? {
        guard let s = CGImageSourceCreateWithData(d as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let f = PhotoFacts(s), w = Double(max(1, f.width)), h = Double(max(1, f.height)), fit = min(room.width / w, room.height / h, 1), longest = f.width > 0 ? min(16000, max(640, Int((max(w, h) * fit).rounded(.up)))) : Int(max(room.width, room.height))
        guard let i = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: longest, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        return (i, f)
    }

    // The big photos on the wall deserve better than the tiny copy inside a camera photo. One at a time, and only when nothing else is being fetched.
    private var dull: [Item] = [], tried = Set<String>(), polishing: (item: Item, hold: PhotoHold)?
    func sharpen(_ i: Item) { guard i.size > 0, i.size < 12_000_000, !tried.contains(i.id), !dull.contains(i) else { return }; dull.append(i); polish() }
    func unsharpen(_ i: Item) { dull.removeAll { $0 == i }; if polishing?.item == i { polishing?.hold.drop() } }
    private func polish() {
        guard polishing == nil, let i = dull.first else { return }
        let hold = PhotoHold(); polishing = (i, hold)
        Task {
            while Pictures.shared.photosBusy || Pictures.shared.playing || busy, !hold.dropped { try? await Task.sleep(for: .milliseconds(400)) }
            if !hold.dropped, Kept.free > 1_000_000_000 {
                let path = i.wire, size = i.size, thumb = i.thumbFile
                if let d = await PhotoThumb.fetch(path, size, Int(size), hold: hold) {
                    tried.insert(i.id)
                    if await Task.detached(priority: .utility, operation: { Self.alone { Self.unpack(d, room: CGSize(width: 640, height: 640)).map { PhotoThumb.improve(thumb, with: $0.image) } ?? false } }).value { Pictures.shared.changed(i) }
                }
            }
            polishing = nil; dull.removeAll { $0 == i }; polish()
        }
    }
}

/// The likely colour of a photo not seen yet: photos in one folder are mostly of one place and one light, so the first few to arrive speak for the rest.
@MainActor @Observable final class PhotoTones {
    static let shared = PhotoTones()
    private var folders: [String: SIMD3<Double>] = [:]
    @ObservationIgnored private var sums: [String: (SIMD3<Double>, Int)] = [:]
    func plate(_ i: Item) -> Color {
        // A little lighter or darker from one to the next, so a wall still loading looks like photos and not like one slab.
        let step = Double(i.id.unicodeScalars.reduce(0) { $0 &+ Int($1.value) &* 7 } % 5) * 0.035
        guard !Model.shared.picturesHidden, let c = folders[i.folder] else { return Color.primary.opacity(0.05 + step / 2) }
        return Color(red: c.x, green: c.y, blue: c.z).opacity(0.34 + step)
    }
    func learn(_ i: Item, _ t: SIMD3<Double>) {
        guard sums[i.folder]?.1 ?? 0 < 5 else { return }
        let old = sums[i.folder] ?? (.zero, 0); sums[i.folder] = (old.0 + t, old.1 + 1)
        // Said twice only, because each time redraws every photo still waiting.
        if old.1 == 0 || old.1 == 4 { withAnimation(Look.quick) { folders[i.folder] = (old.0 + t) / Double(old.1 + 1) } }
    }
    nonisolated static func mean(_ c: CGImage) -> SIMD3<Double>? {
        guard let g = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let b = g.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        g.interpolationQuality = .medium; g.draw(c, in: CGRect(x: 0, y: 0, width: 4, height: 4))
        return stride(from: 0, to: 64, by: 4).reduce(into: SIMD3<Double>.zero) { $0 += SIMD3(Double(b[$1]), Double(b[$1 + 1]), Double(b[$1 + 2])) } / (16 * 255)
    }
}
