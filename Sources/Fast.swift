import Foundation
import VideoToolbox
import CoreMedia
import AppKit

/// A second, lean copy of the video server used only for preview pictures. The main one reads far ahead, which is
/// right for watching and very wasteful for picking out single pictures.
enum LeanServer {
    static let port: UInt16 = ProcessInfo.processInfo.environment["DP_LEAN"].flatMap(UInt16.init) ?? 8766
    nonisolated(unsafe) private static var child: Process?
    private static let one = DispatchQueue(label: "lean", qos: .utility)
    nonisolated(unsafe) private static var last = Date.distantPast
    /// Starts it, or starts it again if it has stopped. Cheap to call often.
    static func start() {
        guard !Setup.needed, let r = Paths.tool("rclone") else { return }
        one.async {
            if Connection.answers(port) || Date().timeIntervalSince(last) < 15 { return }
            last = Date(); if let c = child, c.isRunning { c.terminate() }
            let p = Process(); p.executableURL = URL(fileURLWithPath: r); p.qualityOfService = .utility
            p.arguments = ["serve", "http", "gdrive:", "--addr", "127.0.0.1:\(port)", "--read-only", "--vfs-cache-mode", "off", "--buffer-size", "0", "--vfs-read-chunk-size", "1M", "--drive-pacer-min-sleep", "10ms", "--drive-pacer-burst", "200", "--dir-cache-time", "1h", "--log-level", "ERROR"]
            // The private address goes in the environment, because every program can read another's arguments.
            p.environment = Setup.environment.merging(["RCLONE_BASEURL": Server.base.isEmpty ? "/" : Server.base]) { $1 }
            p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run(); child = p
        }
    }
    static func stop() { child?.terminate() }
}

/// Runs work that waits on the network on a thread of its own. The system's shared pool stops at 64 threads, and
/// background previews could fill it, leaving whatever the user is looking at waiting behind them.
func onOwnThread(_ f: @escaping () -> Void) { let t = Thread(block: f); t.stackSize = 1 << 20; t.qualityOfService = .userInitiated; t.start() }

extension Connection {
    static func answers(_ port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0); defer { close(fd) }
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
    }
}

/// Picks full pictures straight out of an MP4: reads the index once, then downloads only the bytes of the
/// pictures wanted, all at the same time.
final class FastFrames: @unchecked Sendable {
    let path: String, stop: Kept.Flag
    private(set) var size: Int64
    private(set) var bytes = 0; private let lock = NSLock()
    init(path: String, size: Int64, stop: Kept.Flag) { self.path = path; self.size = size; self.stop = stop }

    /// Blocking. Exactly `count` bytes from `from`, or nil.
    private func fetch(_ from: Int64, _ count: Int) -> Data? {
        for _ in 0..<2 {
            if stop.on { return nil }
            let c = Connection(path: path, from: from, port: LeanServer.port, wait: 20, to: from + Int64(count) - 1); stop.onSet { [weak c] in c?.cancel() }
            guard c.open(), c.status == 206 || c.status == 200 else { if c.status == 404 { return nil }; continue }
            if c.total > 0 { lock.withLock { size = c.total } }
            var d = Data(count: count); var n = 0
            d.withUnsafeMutableBytes { b in let p = b.bindMemory(to: UInt8.self).baseAddress!; while n < count { let k = c.read(p + n, count - n); if k <= 0 { break }; n += k } }
            lock.withLock { bytes += n }
            if n == count || from + Int64(n) >= size { return d.prefix(n) }
        }
        return nil
    }
    private func many<T>(_ jobs: [() -> T?]) async -> [T?] {
        await withTaskGroup(of: (Int, T?).self) { g in
            for (k, j) in jobs.enumerated() { g.addTask { await withCheckedContinuation { c in onOwnThread { c.resume(returning: (k, j())) } } } }
            var out = [T?](repeating: nil, count: jobs.count); for await (k, v) in g { out[k] = v }; return out
        }
    }

    // MARK: Reading the index

    struct Track { var offsets: [Int64] = [], sizes: [Int] = []; var seconds = 0.0; var width = 0, height = 0, turn = 0; var format: CMFormatDescription? }
    private struct Bytes {
        let d: Data; init(_ d: Data) { self.d = Data(d) }
        func u8(_ i: Int) -> Int { i < d.count ? Int(d[i]) : 0 }
        func u16(_ i: Int) -> Int { u8(i) << 8 | u8(i + 1) }
        func u32(_ i: Int) -> Int { u16(i) << 16 | u16(i + 2) }
        func u64(_ i: Int) -> Int64 { Int64(u32(i)) << 32 | Int64(u32(i + 4)) }
        func name(_ i: Int) -> String { i + 4 <= d.count ? String(decoding: d[i..<i + 4], as: UTF8.self) : "" }
        /// Boxes between two positions: name -> where its contents start and end.
        func boxes(_ from: Int, _ to: Int) -> [(String, Int, Int)] {
            var out: [(String, Int, Int)] = [], i = from
            while i + 8 <= to { var n = u32(i), h = 8; if n == 1 { n = Int(u64(i + 8)); h = 16 } else if n == 0 { n = to - i }; if n < h || n > to - i { break }; out.append((name(i + 4), i + h, i + n)); i += n }
            return out
        }
        func find(_ p: [String], _ from: Int, _ to: Int) -> (Int, Int)? { var a = from, b = to; for n in p { guard let x = boxes(a, b).first(where: { $0.0 == n }) else { return nil }; a = x.1; b = x.2 }; return (a, b) }
    }

    /// Most videos keep the index at the front, some at the end. Both ends are asked for at once, so the
    /// answer comes in one trip either way, and the unneeded request is dropped as soon as that is known.
    private func index() async -> Data? {
        let guess = Int(min(size, max(1 << 20, min(8 << 20, size / 500)))), endStop = Kept.Flag(); stop.onSet { endStop.set() }
        async let tail: Data? = withCheckedContinuation { c in onOwnThread { [self] in
            guard size > 4 << 20 else { c.resume(returning: nil); return }
            let k = Connection(path: path, from: size - Int64(guess), port: LeanServer.port, wait: 20); endStop.onSet { [weak k] in k?.cancel() }
            guard k.open(), k.status == 206 else { c.resume(returning: nil); return }
            c.resume(returning: drain(k, guess))
        } }
        let front: (index: Data?, next: Int64) = await withCheckedContinuation { c in onOwnThread { [self] in c.resume(returning: fromFront()) } }
        if let m = front.index { endStop.set(); return m }
        guard front.next > 0, !stop.on else { endStop.set(); return nil }
        let end = await tail; var at = front.next; let base = size - Int64(end?.count ?? 0)
        for _ in 0..<12 where at + 8 <= size {
            let x: Bytes
            if let end, at >= base, Int(at - base) + 16 <= end.count { x = Bytes(end.dropFirst(Int(at - base)).prefix(16)) } else { guard let y = fetch(at, 16), y.count == 16 else { return nil }; x = Bytes(y) }
            var n = Int64(x.u32(0)), h: Int64 = 8; if n == 1 { n = x.u64(8); h = 16 } else if n == 0 { n = size - at }
            guard n >= h else { return nil }
            if x.name(4) == "moov" {
                guard n < 60 << 20 else { return nil }
                if let end, at >= base { let o = Int(at - base); return o + Int(n) <= end.count ? end.subdata(in: o + Int(h)..<o + Int(n)) : nil }
                let start = at + h, len = Int(n - h), piece = 1 << 20
                let got = await many(stride(from: 0, to: len, by: piece).map { o in { self.fetch(start + Int64(o), min(piece, len - o)) } })
                var all = Data(capacity: len); for g in got { guard let g else { return nil }; all.append(g) }; return all
            }
            at += n
        }
        return nil
    }
    private func drain(_ c: Connection, _ count: Int) -> Data {
        var d = Data(count: count); var n = 0
        d.withUnsafeMutableBytes { b in let p = b.bindMemory(to: UInt8.self).baseAddress!; while n < count { let k = c.read(p + n, count - n); if k <= 0 { break }; n += k } }
        lock.withLock { bytes += n }; return Data(d.prefix(n))
    }
    /// Reads from the start only as far as needed: to the end of the index, or until the pictures begin.
    private func fromFront() -> (Data?, Int64) {
        let c = Connection(path: path, from: 0, port: LeanServer.port, wait: 20, to: 24 << 20); stop.onSet { [weak c] in c?.cancel() }
        guard c.open(), c.status == 206 || c.status == 200 else { return (nil, 0) }
        if c.total > 0 { lock.withLock { size = c.total } }
        var d = Data(); var at = 0; let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 1 << 16); defer { buf.deallocate() }
        func upTo(_ n: Int) -> Bool { while d.count < n { let k = c.read(buf, 1 << 16); if k <= 0 { return false }; d.append(buf, count: k) }; return true }
        while upTo(at + 16) {
            let b = Bytes(d.subdata(in: at..<at + 16)); var n = Int64(b.u32(0)), h = 8; if n == 1 { n = b.u64(8); h = 16 } else if n == 0 { return (nil, 0) }
            guard n >= Int64(h) else { return (nil, 0) }
            if b.name(4) == "moov" { guard n < 24 << 20, upTo(at + Int(n)) else { return (nil, 0) }; lock.withLock { bytes += d.count }; return (d.subdata(in: at + h..<at + Int(n)), 0) }
            if b.name(4) == "mdat" || n > 1 << 20 { return (nil, Int64(at) + n) }
            at += Int(n)
        }
        return (nil, 0)
    }

    private func parse(_ m: Data) -> Track? {
        let b = Bytes(m), end = b.d.count
        for (n, s, e) in b.boxes(0, end) where n == "trak" {
            guard let hd = b.find(["mdia", "hdlr"], s, e), b.name(hd.0 + 8) == "vide", let mh = b.find(["mdia", "mdhd"], s, e), let st = b.find(["mdia", "minf", "stbl"], s, e) else { continue }
            let v1 = b.u8(mh.0) == 1, scale = Double(b.u32(mh.0 + (v1 ? 20 : 12))), dur = v1 ? Double(b.u64(mh.0 + 24)) : Double(b.u32(mh.0 + 16))
            var t = Track(); guard scale > 0, dur > 0 else { continue }; t.seconds = dur / scale
            let box = Dictionary(b.boxes(st.0, st.1).map { ($0.0, ($0.1, $0.2)) }, uniquingKeysWith: { a, _ in a })
            guard let sd = box["stsd"], let stts = box["stts"], let stsc = box["stsc"], let stsz = box["stsz"], let co = box["stco"] ?? box["co64"] else { continue }
            func rows(_ x: (Int, Int), _ at: Int, _ each: Int) -> Int { min(b.u32(x.0 + at), max(0, (x.1 - x.0 - at - 4) / each)) }
            // Which picture is due at each moment, then the nearest complete picture before it.
            let e0 = sd.0 + 8, found = b.name(e0 + 4), code = found == "hev1" ? "hvc1" : found; t.width = b.u16(e0 + 32); t.height = b.u16(e0 + 34)
            let atoms = b.boxes(e0 + 86, min(sd.1, e0 + b.u32(e0))); var ext: [String: Data] = [:]
            for a in atoms where ["avcC", "hvcC", "av1C", "esds", "vpcC", "colr", "pasp"].contains(a.0) && a.0 != "colr" && a.0 != "pasp" { ext[a.0] = b.d.subdata(in: a.1..<a.2) }
            guard code.utf8.count == 4, !ext.isEmpty else { continue }
            let four = code.utf8.reduce(FourCharCode(0)) { $0 << 8 | FourCharCode($1) }
            var fd: CMFormatDescription?
            CMVideoFormatDescriptionCreate(allocator: nil, codecType: four, width: Int32(t.width), height: Int32(t.height), extensions: [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: ext] as CFDictionary, formatDescriptionOut: &fd)
            guard let fd else { continue }; t.format = fd
            if let tk = b.find(["tkhd"], s, e) { let o = tk.0 + (b.u8(tk.0) == 1 ? 52 : 40); let a = b.u32(o), c = b.u32(o + 4); t.turn = a == 0x10000 ? 0 : a == 0xFFFF0000 ? 180 : c == 0x10000 ? 90 : c == 0xFFFF0000 ? 270 : 0 }
            var runs: [(Int, Int)] = []; for k in 0..<rows(stts, 4, 8) { runs.append((b.u32(stts.0 + 8 + k * 8), b.u32(stts.0 + 12 + k * 8))) }
            let same = b.u32(stsz.0 + 4), count = same > 0 ? b.u32(stsz.0 + 8) : rows(stsz, 8, 4); guard count > 0 else { continue }
            var sync: [Int] = []; if let ss = box["stss"] { let n = rows(ss, 4, 4); sync.reserveCapacity(n); for k in 0..<n { sync.append(b.u32(ss.0 + 8 + k * 4) - 1) } }
            let wide = box["stco"] == nil, chunks = rows(co, 4, wide ? 8 : 4), groups = rows(stsc, 4, 12)
            for n in 0..<Story.count {
                let want = dur * (Double(n) + 0.5) / Double(Story.count); var sample = 0, clock = 0.0
                for (c, d) in runs { let l = Double(c) * Double(d); if clock + l > want, d > 0 { sample += Int((want - clock) / Double(d)); break }; clock += l; sample += c }
                sample = min(sample, count - 1)
                if !sync.isEmpty { var lo = 0, hi = sync.count - 1; while lo < hi { let mid = (lo + hi + 1) / 2; if sync[mid] <= sample { lo = mid } else { hi = mid - 1 } }; sample = sync[lo] }
                // Find the chunk that holds it.
                var first = 0, chunk = 0, inChunk = 0, ok = false
                for g in 0..<groups {
                    let a = b.u32(stsc.0 + 8 + g * 12) - 1, per = b.u32(stsc.0 + 12 + g * 12), next = g + 1 < groups ? b.u32(stsc.0 + 20 + g * 12) - 1 : chunks
                    guard a >= 0, next >= a, next <= chunks, per <= count, sample >= 0 else { return nil }; let total = (next - a) * per; if per > 0, sample < first + total { chunk = a + (sample - first) / per; inChunk = (sample - first) % per; ok = true; break }; first += total
                }
                guard ok, chunk < chunks else { return nil }
                func bytes(_ i: Int) -> Int { same > 0 ? same : b.u32(stsz.0 + 12 + i * 4) }
                var off = wide ? b.u64(co.0 + 8 + chunk * 8) : Int64(b.u32(co.0 + 8 + chunk * 4)); for k in (sample - inChunk)..<sample { off += Int64(bytes(k)) }
                t.offsets.append(off); t.sizes.append(bytes(sample))
            }
            return t
        }
        return nil
    }

    // MARK: Pictures

    /// `few`: a short clip with hardly any complete pictures, so only its still was made. `no`: this file needs the slower way.
    enum Answer { case all, few, no }
    func gather(_ wanted: [Int], side: Double = 480, mkv: Bool = false, found: (Double, CGSize) -> Void, got: @escaping @Sendable (Int, CGImage) -> Void) async -> Answer {
        if mkv { return await gatherMKV(wanted, side: side, found: found, got: got) }
        guard let m = await index(), !stop.on, let t = parse(m), let fmt = t.format, t.sizes.allSatisfy({ $0 > 0 && $0 < 24 << 20 }) else { return .no }
        let few = wanted.count > 1 && t.seconds < 60 && Set(t.offsets).count < 8, wanted = few ? [wanted.contains(3) ? 3 : wanted[0]] : wanted
        let flat = t.turn % 180 == 0; found(t.seconds, flat ? CGSize(width: t.width, height: t.height) : CGSize(width: t.height, height: t.width))
        let good = await decode(wanted, fmt, t.width, t.height, t.turn, side, { n in self.fetch(t.offsets[n], t.sizes[n]).flatMap { $0.count == t.sizes[n] ? $0 : nil } }, got)
        return good <= wanted.count / 2 ? .no : few ? .few : .all
    }
    private func gatherMKV(_ wanted: [Int], side: Double, found: (Double, CGSize) -> Void, got: @escaping @Sendable (Int, CGImage) -> Void) async -> Answer {
        // Small reads close together are answered from what was already fetched.
        let near = NSLock(); var pieces: [(at: Int64, bytes: [UInt8])] = []
        func bytes(_ at: Int64, _ count: Int) -> [UInt8]? {
            guard at >= 0, count >= 0, at < size else { return nil }
            if let p = near.withLock({ pieces.first { at >= $0.at && at + Int64(count) <= $0.at + Int64($0.bytes.count) } }) { let o = Int(at - p.at); return Array(p.bytes[o..<o + count]) }
            let ask = Int(min(size - at, Int64(max(count, 1 << 16)))); guard let d = fetch(at, ask) else { return nil }
            let b = [UInt8](d); near.withLock { pieces.append((at, b)) }; return Array(b.prefix(count))
        }
        let x: MKVIndex? = await withCheckedContinuation { c in onOwnThread { c.resume(returning: MKVIndex(bytes)) } }
        guard let x, x.duration > 1, !stop.on else { return .no }
        found(x.duration, CGSize(width: x.width, height: x.height))
        let kind: (FourCharCode, String)? = x.codec == "V_MPEG4/ISO/AVC" ? (kCMVideoCodecType_H264, "avcC") : x.codec == "V_MPEGH/ISO/HEVC" ? (kCMVideoCodecType_HEVC, "hvcC") : x.codec == "V_AV1" ? (kCMVideoCodecType_AV1, "av1C") : nil
        guard let kind, !x.packed, x.setup.count > 4, x.width > 0, x.height > 0, x.width < 16384, x.height < 16384, x.cues.count > 3 else { return .no }
        var fd: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: kind.0, width: Int32(x.width), height: Int32(x.height), extensions: [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [kind.1: x.setup]] as CFDictionary, formatDescriptionOut: &fd)
        guard let fd else { return .no }
        let good = await decode(wanted, fd, x.width, x.height, 0, side, { n in
            guard let c = x.cue(x.duration * (Double(n) + 0.5) / Double(Story.count)) else { return nil }
            return x.picture(c) { at, n in at < self.size ? self.fetch(at, Int(min(self.size - at, Int64(n)))).map { [UInt8]($0) } : nil }
        }, got)
        return good > wanted.count / 2 ? .all : .no
    }
    /// Turns complete pictures into images, fetching them all at once. Returns how many worked.
    private func decode(_ wanted: [Int], _ fmt: CMFormatDescription, _ width: Int, _ height: Int, _ turn: Int, _ side: Double, _ data: @escaping (Int) -> Data?, _ got: @escaping @Sendable (Int, CGImage) -> Void) async -> Int {
        let k = min(1, side / Double(max(width, height, 1))), w = max(2, Int(Double(width) * k) / 2 * 2), h = max(2, Int(Double(height) * k) / 2 * 2)
        var made: VTDecompressionSession?
        VTDecompressionSessionCreate(allocator: nil, formatDescription: fmt, decoderSpecification: nil, imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h] as CFDictionary, outputCallback: nil, decompressionSessionOut: &made)
        guard let session = made else { return 0 }; defer { VTDecompressionSessionInvalidate(session) }
        let turnstile = NSLock(); let good = NSMutableSet()
        _ = await many(wanted.map { n in { () -> Bool? in
            guard let d = data(n), !d.isEmpty, !self.stop.on else { return nil }
            var block: CMBlockBuffer?, sample: CMSampleBuffer?, size = d.count
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: d.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: d.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            guard let block else { return nil }; _ = d.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: d.count) }
            CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: fmt, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
            guard let sample else { return nil }
            var img: CGImage?
            turnstile.lock()
            VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { _, _, buf, _, _ in if let buf { VTCreateCGImageFromCVPixelBuffer(buf, options: nil, imageOut: &img) } }
            VTDecompressionSessionWaitForAsynchronousFrames(session); turnstile.unlock()
            guard let i = img.map({ turn == 0 ? $0 : FastFrames.turned($0, turn) }), !self.stop.on else { return nil }
            turnstile.withLock { good.add(n) }; got(n, i); return true
        } })
        return good.count
    }
    private static func turned(_ i: CGImage, _ deg: Int) -> CGImage {
        let side = deg % 180 != 0, w = side ? i.height : i.width, h = side ? i.width : i.height
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return i }
        c.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2); c.rotate(by: -CGFloat(deg) * .pi / 180); c.draw(i, in: CGRect(x: -i.width / 2, y: -i.height / 2, width: i.width, height: i.height)); return c.makeImage() ?? i
    }
}
