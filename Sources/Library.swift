import Foundation
import AppKit
import Observation

enum Paths {
    static let support: URL = {
        let u = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/DrivePlayer")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return u
    }()
    static let list = support.appending(path: "drive.json")
    static let state = support.appending(path: "state.json")
    static let info = support.appending(path: "info.json")
    static let thumbs: URL = {
        let u = support.appending(path: "Pictures")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: u.appending(path: ".metadata_never_index").path, contents: nil)
        return u
    }()
    static func tool(_ name: String) -> String? {
        [Bundle.main.bundlePath + "/Contents/Helpers/", "/opt/homebrew/bin/", "/usr/local/bin/", "/usr/bin/"].map { $0 + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// What Google Drive tells us about one file.
struct DriveFile: Codable { var id: String; var path: String; var size: Int64; var modified: Date; var added: Date; var isFolder: Bool? }
enum Kind: UInt8 { case video, audio, picture, other
    static let videos: Set<String> = ["mp4","mkv","mov","avi","webm","m4v","ts","m2ts","mts","wmv","flv","mpg","mpeg","vob","3gp","ogv","divx"]
    static let audios: Set<String> = ["mp3","m4a","wav","flac","aac","ogg","opus","wma","aiff","aif","m4b"]
    static let pictures: Set<String> = ["jpg","jpeg","png","gif","webp","bmp","tif","tiff","heic"]
    init(_ file: String) { let e = (file as NSString).pathExtension.lowercased(); self = Kind.videos.contains(e) ? .video : Kind.audios.contains(e) ? .audio : Kind.pictures.contains(e) ? .picture : .other }
}
/// What the user has done with a video. Keyed by Drive's file ID, so renames and moves keep it.
struct UserState: Codable { var position: Double = 0; var finished = false; var lastPlayed: Date?; var favourite = false; var hidden = false; var byte: Int64? }
/// What we learned by looking inside the file.
struct MediaInfo: Codable { var duration: Double = 0; var width = 0; var height = 0; var failed = false }

@Observable final class Item: Identifiable, Hashable {
    let id: String
    let path: String, file: String, folder: String      // folder: "" at the top level
    let title: String, detail: String?, quality: String?
    let size: Int64, added: Date, modified: Date
    let kind: Kind
    var plays: Bool { kind == .video || kind == .audio }
    let searchKey: String
    /// The name its picture and previews have on this Mac.
    let stem: String
    var user: UserState
    var info: MediaInfo
    var picture = 0                                      // bumped when a picture arrives
    /// Drive answered "not found" for this file, although it is in the list.
    var lost = false

    init(_ f: DriveFile, user: UserState, info: MediaInfo, kind known: Kind? = nil) {
        id = f.id; path = f.path; size = f.size; added = f.added; modified = f.modified
        let parts = f.path.split(separator: "/").map(String.init)
        file = parts.last ?? f.path
        folder = parts.dropLast().joined(separator: "/")
        kind = known ?? (f.size == 0 ? .other : Kind(file))        // an empty file has nothing to play
        // Only videos get a tidied title; everything else keeps the name it has on Google Drive.
        let c = kind == .video ? displayTitle(file: file, folder: parts.dropLast().last) : (title: file, year: nil, episode: nil, quality: nil)
        title = c.title; quality = c.quality
        detail = c.episode ?? c.year.map(String.init)
        searchKey = plain(f.path + " " + c.title)
        stem = Item.stem(f.id)
        self.user = user; self.info = info
    }
    /// A file whose title and search words were worked out before.
    init(id: String, path: String, file: String, folder: String, title: String, detail: String?, quality: String?, size: Int64, added: Date, modified: Date, kind: Kind, searchKey: String, user: UserState, info: MediaInfo) {
        self.id = id; self.path = path; self.file = file; self.folder = folder; self.title = title; self.detail = detail; self.quality = quality
        self.size = size; self.added = added; self.modified = modified; self.kind = kind; self.searchKey = searchKey; stem = Item.stem(id); self.user = user; self.info = info
    }
    static func stem(_ id: String) -> String {
        func safe(_ c: UInt8) -> Bool { (48...57).contains(c) || (97...122).contains(c | 32) || c == 45 || c == 95 }
        return id.utf8.allSatisfy(safe) ? id : id.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }
    static func == (a: Item, b: Item) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    // Phones film upright, so the shorter and longer sides are compared, not height and width.
    var is4K: Bool { min(info.width, info.height) >= 1700 || max(info.width, info.height) >= 3000 || (info.height == 0 && quality == "4K") }
    var badge: String? {
        if is4K { return "4K" }
        if min(info.width, info.height) >= 1000 || max(info.width, info.height) >= 1900 { return "HD" }
        return info.height > 0 ? nil : quality
    }
    var progress: Double { info.duration > 0 ? min(1, user.position / info.duration) : 0 }
    var inProgress: Bool { !user.finished && user.position >= 30 }
    var length: String { info.duration > 0 ? clock(info.duration) : "" }
    var sizeText: String { size < 0 ? "Google file" : size == 0 ? "Empty file" : ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
    var url: String { Server.url(path) }
    var thumbFile: URL { Paths.thumbs.appending(path: stem + ".jpg") }
}

func clock(_ s: Double) -> String {
    let t = Int(max(0, s)); let h = t / 3600, m = t % 3600 / 60, x = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, x) : String(format: "%d:%02d", m, x)
}

enum Server {
    static let port: UInt16 = ProcessInfo.processInfo.environment["DP_PORT"].flatMap(UInt16.init) ?? 8765
    /// The server answers only under this private address, so web pages and other programs cannot browse it.
    static let base: String = Setup.address()
    static let root = "http://127.0.0.1:\(port)" + base + "/"
    static let label = "local.gdrive-stream"
    static func path(_ p: String) -> String { String(url(p).dropFirst("http://127.0.0.1:\(port)".count)) }
    static func url(_ path: String) -> String { root + escape(path) }
    static func escape(_ path: String) -> String {
        let ok = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/")
        return path.addingPercentEncoding(withAllowedCharacters: ok) ?? ""
    }
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 20; c.connectionProxyDictionary = [:]
        return URLSession(configuration: c)
    }()
    static func isUp() async -> Bool {
        var r = URLRequest(url: URL(string: root)!); r.httpMethod = "HEAD"; r.timeoutInterval = 4
        return ((try? await session.data(for: r))?.1 as? HTTPURLResponse) != nil
    }
    /// Starts the streaming server if it is not answering.
    static func ensure() async -> Bool {
        if await isUp() { return true }
        if Setup.needed { return false }
        if Setup.byHand { _ = await run("/bin/launchctl", ["kickstart", "gui/\(getuid())/\(label)"], timeout: 10) } else { MainServer.start() }
        for _ in 0..<8 { try? await Task.sleep(for: .seconds(1)); if await isUp() { return true } }
        return false
    }
    /// Why the server will not start. rclone knows: an expired sign-in and a missing connection both stop it.
    static func why() async -> Problem {
        guard let r = Paths.tool("rclone") else { return .noRclone }
        let a = await run(r, ["lsjson", "gdrive:", "--max-depth", "1", "--files-only", "--retries", "1", "--low-level-retries", "1", "--contimeout", "8s", "--timeout", "15s"], timeout: 30)
        return a.code == 0 ? .noServer : .from(a.err)
    }
    /// HTTP status for the first byte of a file; 0 means no answer.
    static func status(_ url: String) async -> Int {
        guard let u = URL(string: url) else { return 0 }
        var r = URLRequest(url: u); r.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        return ((try? await session.data(for: r))?.1 as? HTTPURLResponse)?.statusCode ?? 0
    }
}

struct RunResult { var code: Int32; var out: Data; var err: String }
/// Runs a tool without blocking the interface.
func run(_ tool: String, _ args: [String], timeout: Double, quality: QualityOfService = .utility, discard: Bool = false, started: (@Sendable (Process) -> Void)? = nil) async -> RunResult {
    await withCheckedContinuation { cont in
        DispatchQueue.global(qos: quality == .userInitiated ? .userInitiated : .utility).async {
            let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; p.qualityOfService = quality
            p.environment = Setup.environment.merging(["LC_ALL": "en_US.UTF-8"]) { $1 }
            let o = Pipe(), e = Pipe()
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = discard ? FileHandle.nullDevice : o; p.standardError = discard ? FileHandle.nullDevice : e
            do { try p.run() } catch { cont.resume(returning: .init(code: -1, out: Data(), err: error.localizedDescription)); return }
            started?(p)
            let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
            var errData = Data(); let g = DispatchGroup()
            if !discard { g.enter(); DispatchQueue.global().async { errData = e.fileHandleForReading.readDataToEndOfFile(); g.leave() } }
            let out = discard ? Data() : o.fileHandleForReading.readDataToEndOfFile()
            g.wait(); p.waitUntilExit(); killer.cancel()
            cont.resume(returning: .init(code: p.terminationStatus, out: out, err: String(decoding: errData, as: UTF8.self)))
        }
    }
}

enum Problem: Equatable {
    case signIn, offline, noServer, noRclone, noVLC(String), other(String)
    var text: String {
        switch self {
        case .signIn: "Google needs you to sign in again before videos can play."
        case .offline: "Can't reach Google Drive. Check your internet connection."
        case .noServer: "The part of this app that fetches videos isn't running."
        case .noRclone: "A helper this app needs (rclone) is missing from this Mac."
        case .noVLC(let s): s
        case .other(let s): s
        }
    }
    var button: String? {
        switch self { case .signIn: "Sign In"; case .offline, .noServer, .other: "Try Again"; case .noVLC: "Get VLC"; case .noRclone: nil }
    }
    /// Turns rclone's error text into something a person can act on. Offline is checked first,
    /// because a sign-in refresh that fails while offline also mentions the sign-in.
    static func from(_ err: String) -> Problem {
        let e = err.lowercased()
        if ["no such host", "network is unreachable", "no route to host", "dial tcp", "i/o timeout", "connection reset"].contains(where: e.contains) { return .offline }
        if ["accessnotconfigured", "has not been used in project"].contains(where: e.contains) { return .other("The Google Drive API is switched off for your Google key. Turn it on in the Google Cloud console, wait a minute, then try again.") }
        if ["insufficient authentication scopes", "insufficientpermissions", "access_token_scope_insufficient", "invalid_grant", "expired or revoked", "token expired", "invalid credentials", "empty token", "invalid_client", "unauthorized_client", "couldn't fetch token"].contains(where: e.contains) { return .signIn }
        return .other("Google Drive didn't answer properly. This usually clears up in a minute.")
    }
}

/// Names and what is typed are compared in the same form: no capitals or accents, and "_" and "." count as spaces.
func plain(_ s: String) -> String {
    s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
}
