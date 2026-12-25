import Foundation
import AppKit

/// Thin wrapper around the libvlc that ships inside VLC.app. It is loaded at run time, so the
/// app still opens (and explains itself) when VLC is missing.
final class VLC {
    static let shared = VLC()
    typealias P = OpaquePointer?
    struct Track: Identifiable, Hashable { let id: Int32; let name: String }
    enum State: Int32 { case idle = 0, opening, buffering, playing, paused, stopped, ended, error }

    /// Every blocking libvlc call goes through this queue, never the main thread.
    let queue = DispatchQueue(label: "vlc", qos: .userInitiated)
    private(set) var instance: P = nil
    private(set) var failure: String?
    private var lib: UnsafeMutableRawPointer?

    static var appPath: String? {
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.videolan.vlc"),
           FileManager.default.fileExists(atPath: u.path + "/Contents/MacOS/lib/libvlc.dylib") { return u.path }
        let p = "/Applications/VLC.app"
        return FileManager.default.fileExists(atPath: p + "/Contents/MacOS/lib/libvlc.dylib") ? p : nil
    }

    func fn<T>(_ name: String, _ type: T.Type) -> T { unsafeBitCast(dlsym(lib, name)!, to: type) }

    /// Loading the engine takes several seconds, so it happens once, in the background, at launch.
    func warmUp() { queue.async { self.load() } }

    private func load() {
        guard instance == nil else { return }
        guard let app = VLC.appPath else { failure = "VLC is not installed in Applications."; return }
        let base = app + "/Contents/MacOS/lib/"
        guard dlopen(base + "libvlccore.dylib", RTLD_NOW | RTLD_GLOBAL) != nil,
              let h = dlopen(base + "libvlc.dylib", RTLD_NOW | RTLD_GLOBAL) else {
            failure = "The video engine inside VLC could not be loaded."; return
        }
        lib = h
        // VLC scans about 340 plug-in files at every start (around 10 s on this Mac). A folder of links to
        // them plus VLC's own index file cuts that to almost nothing. It is rebuilt when VLC changes.
        let plugins = VLC.preparePlugins(app)
        setenv("VLC_PLUGIN_PATH", plugins.path, 1)
        let args = (plugins.needsIndex ? ["--reset-plugins-cache"] : []) + ["--quiet", "--no-video-title-show", "--no-osd", "--no-stats",
                    "--network-caching=700", "--file-caching=700", "--input-fast-seek", "--prefetch-buffer-size=2048", "--no-sub-autodetect-file", "--no-lua", "--no-metadata-network-access"]
        let c: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) }
        // The next big version of VLC works differently inside; using it as this one would crash.
        let version = fn("libvlc_get_version", (@convention(c) () -> UnsafePointer<CChar>?).self)().map { String(cString: $0) } ?? ""
        guard version.hasPrefix("3.") else { failure = "This app works with VLC 3, but VLC \(version.prefix(6)) is installed. Turn on “Open videos in the VLC app” in Settings to keep watching."; return }
        let new = fn("libvlc_new", (@convention(c) (Int32, UnsafePointer<UnsafePointer<CChar>?>?) -> P).self)
        instance = c.withUnsafeBufferPointer { new(Int32($0.count), $0.baseAddress) }
        if instance == nil { failure = "The video engine inside VLC did not start." } else { failure = nil }
    }

    private static func preparePlugins(_ app: String) -> (path: String, needsIndex: Bool) {
        let fm = FileManager.default, source = app + "/Contents/MacOS/plugins"
        let info = NSDictionary(contentsOfFile: app + "/Contents/Info.plist")
        let stamp = (info?["CFBundleShortVersionString"] as? String ?? "?") + " " + (info?["CFBundleVersion"] as? String ?? "?") + " " + app
        let dir = Paths.support.appending(path: "Engine"), mark = dir.appending(path: "version.txt")
        if (try? String(contentsOf: mark, encoding: .utf8)) == stamp, fm.fileExists(atPath: dir.path + "/plugins.dat") { return (dir.path, false) }
        do {
            try? fm.removeItem(at: dir)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for f in try fm.contentsOfDirectory(atPath: source) where f.hasSuffix(".dylib") {
                try fm.createSymbolicLink(atPath: dir.path + "/" + f, withDestinationPath: source + "/" + f)
            }
            try stamp.write(to: mark, atomically: true, encoding: .utf8)
            return (dir.path, true)
        } catch { return (source, false) }
    }
}

/// One playing video.
final class VLCPlayer {
    typealias P = OpaquePointer?
    private let vlc = VLC.shared
    private var mp: P = nil
    private var dead = false
    private var engine: P = nil          // the real player; touched only on the engine queue
    private var closed = false           // main thread only
    private var io: Unmanaged<IO>?
    private weak var source: ByteSource?
    /// Where the engine is in the file it reads through us.
    final class IO { let source: ByteSource; var at: Int64 = 0; init(_ s: ByteSource) { source = s } }
    enum Media { case stream(ByteSource), file(URL) }

    private lazy var fTime = vlc.fn("libvlc_media_player_get_time", (@convention(c) (P) -> Int64).self)
    private lazy var fLen = vlc.fn("libvlc_media_player_get_length", (@convention(c) (P) -> Int64).self)
    private lazy var fState = vlc.fn("libvlc_media_player_get_state", (@convention(c) (P) -> Int32).self)

    /// Opens a video. `ready` is called on the main thread with an error message, or nil.
    func open(_ media: Media, startAt: Double, in view: NSView, volume: Int, preview: Bool = false, ready: @escaping (String?) -> Void) {
        let handle = Unmanaged.passUnretained(view).toOpaque()
        vlc.queue.async { [self] in
            guard let inst = vlc.instance else {
                let m = vlc.failure ?? "The video engine is not ready."
                DispatchQueue.main.async { ready(m) }; return
            }
            if dead { return }
            let made: P
            switch media {
            case .file(let u): made = vlc.fn("libvlc_media_new_path", (@convention(c) (P, UnsafePointer<CChar>) -> P).self)(inst, u.path)
            case .stream(let src):
                src.play(ahead: preview ? 6 << 20 : 48 << 20); src.confirmSize()
                let box = Unmanaged.passRetained(IO(src)); io = box; source = src
                typealias Open = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>, UnsafeMutablePointer<UInt64>) -> Int32
                typealias Read = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt8>, Int) -> Int
                typealias Seek = @convention(c) (UnsafeMutableRawPointer?, UInt64) -> Int32
                typealias Close = @convention(c) (UnsafeMutableRawPointer?) -> Void
                let o: Open = { d, out, size in out.pointee = d; let i = Unmanaged<IO>.fromOpaque(d!).takeUnretainedValue(); i.at = 0; size.pointee = UInt64(max(0, i.source.size)); return 0 }
                let r: Read = { d, buf, n in let i = Unmanaged<IO>.fromOpaque(d!).takeUnretainedValue(); let k = i.source.read(at: i.at, into: buf, count: n); if k > 0 { i.at += Int64(k) }; return k }
                let k: Seek = { d, to in Unmanaged<IO>.fromOpaque(d!).takeUnretainedValue().at = Int64(to); return 0 }
                let c: Close = { _ in }
                made = vlc.fn("libvlc_media_new_callbacks", (@convention(c) (P, Open, Read, Seek, Close, UnsafeMutableRawPointer?) -> P).self)(inst, o, r, k, c, box.toOpaque())
            }
            guard let media = made else { DispatchQueue.main.async { ready("This video could not be opened.") }; return }
            let opt = vlc.fn("libvlc_media_add_option", (@convention(c) (P, UnsafePointer<CChar>) -> Void).self)
            if preview { opt(media, ":no-audio"); opt(media, ":no-spu"); opt(media, ":input-repeat=100") }
            if startAt > 1 { opt(media, ":start-time=\(Int(startAt))") }
            let player = vlc.fn("libvlc_media_player_new_from_media", (@convention(c) (P) -> P).self)(media)
            vlc.fn("libvlc_media_release", (@convention(c) (P) -> Void).self)(media)
            vlc.fn("libvlc_media_player_set_nsobject", (@convention(c) (P, UnsafeMutableRawPointer) -> Void).self)(player, handle)
            // Keys and clicks belong to our own controls, not to VLC's video view.
            vlc.fn("libvlc_video_set_key_input", (@convention(c) (P, UInt32) -> Void).self)(player, 0)
            vlc.fn("libvlc_video_set_mouse_input", (@convention(c) (P, UInt32) -> Void).self)(player, 0)
            _ = vlc.fn("libvlc_media_player_play", (@convention(c) (P) -> Int32).self)(player)
            _ = vlc.fn("libvlc_audio_set_volume", (@convention(c) (P, Int32) -> Int32).self)(player, Int32(volume))
            engine = player
            DispatchQueue.main.async { if !self.closed { self.mp = player; ready(nil) } }
        }
    }

    var time: Double { mp == nil ? 0 : max(0, Double(fTime(mp)) / 1000) }
    var length: Double { mp == nil ? 0 : max(0, Double(fLen(mp)) / 1000) }
    var state: VLC.State { mp == nil ? .opening : (VLC.State(rawValue: fState(mp)) ?? .idle) }

    private func run(_ body: @escaping (P) -> Void) {
        vlc.queue.async { [self] in if !dead, let p = engine { body(p) } }
    }
    func pause(_ on: Bool) { run { [vlc] in vlc.fn("libvlc_media_player_set_pause", (@convention(c) (P, Int32) -> Void).self)($0, on ? 1 : 0) } }
    /// Fetches the place the mouse points at, so a click there does not have to wait for Google Drive.
    func aim(_ s: Double) { source?.aim(s, sure: false) }
    func seek(_ s: Double) { source?.aim(s, sure: true); run { [vlc] in vlc.fn("libvlc_media_player_set_time", (@convention(c) (P, Int64) -> Void).self)($0, Int64(max(0, s) * 1000)) } }
    func rate(_ r: Float) { run { [vlc] in _ = vlc.fn("libvlc_media_player_set_rate", (@convention(c) (P, Float) -> Int32).self)($0, r) } }
    func volume(_ v: Int) { run { [vlc] in _ = vlc.fn("libvlc_audio_set_volume", (@convention(c) (P, Int32) -> Int32).self)($0, Int32(v)) } }
    func mute(_ on: Bool) { run { [vlc] in vlc.fn("libvlc_audio_set_mute", (@convention(c) (P, Int32) -> Void).self)($0, on ? 1 : 0) } }
    func audioTrack(_ id: Int32) { run { [vlc] in _ = vlc.fn("libvlc_audio_set_track", (@convention(c) (P, Int32) -> Int32).self)($0, id) } }
    func subtitle(_ id: Int32) { run { [vlc] in _ = vlc.fn("libvlc_video_set_spu", (@convention(c) (P, Int32) -> Int32).self)($0, id) } }
    func addSubtitle(url: String) { run { [vlc] in _ = vlc.fn("libvlc_media_player_add_slave", (@convention(c) (P, Int32, UnsafePointer<CChar>, Bool) -> Int32).self)($0, 0, url, false) } }
    func audioDelay(_ s: Double) { run { [vlc] in _ = vlc.fn("libvlc_audio_set_delay", (@convention(c) (P, Int64) -> Int32).self)($0, Int64(s * 1_000_000)) } }
    func crop(_ g: String?) { run { [vlc] p in
        let f = vlc.fn("libvlc_video_set_crop_geometry", (@convention(c) (P, UnsafePointer<CChar>?) -> Void).self)
        if let g { g.withCString { f(p, $0) } } else { f(p, nil) } } }

    private func tracks(_ fn: String, _ p: P) -> [VLC.Track] {
        struct Desc { var id: Int32; var name: UnsafeMutablePointer<CChar>?; var next: UnsafeMutableRawPointer? }
        guard let head = vlc.fn(fn, (@convention(c) (P) -> UnsafeMutableRawPointer?).self)(p) else { return [] }
        var out: [VLC.Track] = []; var cur: UnsafeMutableRawPointer? = head
        while let c = cur {
            let d = c.assumingMemoryBound(to: Desc.self).pointee
            out.append(.init(id: d.id, name: d.name.map { String(cString: $0) } ?? "Track \(d.id)"))
            cur = d.next
        }
        vlc.fn("libvlc_track_description_list_release", (@convention(c) (UnsafeMutableRawPointer) -> Void).self)(head)
        return out
    }
    func loadTracks(_ done: @escaping (_ audio: [VLC.Track], _ curAudio: Int32, _ subs: [VLC.Track], _ curSub: Int32) -> Void) {
        run { [self] p in
            let a = tracks("libvlc_audio_get_track_description", p), s = tracks("libvlc_video_get_spu_description", p)
            let ca = vlc.fn("libvlc_audio_get_track", (@convention(c) (P) -> Int32).self)(p)
            let cs = vlc.fn("libvlc_video_get_spu", (@convention(c) (P) -> Int32).self)(p)
            DispatchQueue.main.async { done(a, ca, s, cs) }
        }
    }
    /// Stopping can wait on the network and on the main thread, so it must never run on the main thread.
    func close(keeping view: NSView) {
        closed = true; mp = nil
        vlc.queue.async { [self] in
            dead = true
            if let p = engine {
                engine = nil
                vlc.fn("libvlc_media_player_stop", (@convention(c) (P) -> Void).self)(p)
                vlc.fn("libvlc_media_player_release", (@convention(c) (P) -> Void).self)(p)
            }
            io?.release(); io = nil
            DispatchQueue.main.async { _ = view }   // the view outlives the engine
        }
    }
}
