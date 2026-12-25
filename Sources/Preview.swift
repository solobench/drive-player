import SwiftUI
import AppKit
import ImageIO


/// Gathers preview pictures: the pointed-at video first, then those on screen, then the whole library.
/// Nothing is gathered while a video plays.
@MainActor @Observable final class Stories {
    static let shared = Stories()
    private(set) var left = 0                              // videos still to prepare, shown in the sidebar
    @ObservationIgnored private var visible: [Item] = []
    @ObservationIgnored private var backlog: [Item]?
    @ObservationIgnored private var looks = 0                // so only the newest look through the library counts
    @ObservationIgnored private var running: [String: Kept.Flag] = [:]
    @ObservationIgnored private var listener: (id: String, got: (Int, CGImage) -> Void)?
    @ObservationIgnored private var tried: [String: Int] = [:]
    @ObservationIgnored private var slow = Set<String>()       // videos the quick way cannot read, done one at a time
    @ObservationIgnored private var slowOne: String?
    @ObservationIgnored private var done = Set<String>()       // known to be finished, so the disk is asked about each only once
    private let lanes = 8, quiet = 4                            // for what is on screen, and for the rest of the library
    @ObservationIgnored private var holdUntil = Date.distantPast

    /// Steps aside so a video the user is about to open gets the whole connection.
    func hold(_ seconds: Double) {
        holdUntil = max(holdUntil, Date().addingTimeInterval(seconds))
        for (k, f) in running where k != listener?.id { f.set(); running[k] = nil; tried[k, default: 1] -= 1 }
        Task { try? await Task.sleep(for: .seconds(seconds + 0.2)); pump() }
    }
    private var vlcOpen: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: "org.videolan.vlc").isEmpty }

    /// Stops work on videos that are not on screen. What they already have is kept, so nothing is lost.
    func yield() {
        guard running.count > 0 else { return }; let seen = Set(visible.map(\.id))
        for (k, f) in running where k != listener?.id && !seen.contains(k) { f.set(); running[k] = nil; if slowOne == k { slowOne = nil }; tried[k, default: 1] -= 1; if let i = Model.shared.byID[k] { backlog?.append(i) } }
    }

    private func isDone(_ i: Item) -> Bool {
        if done.contains(i.id) { return true }
        // A video that is only left alone for some days is not finished, so that is asked again.
        if Story.has(i, "done") || Story.has(i, "short") { done.insert(i.id); return true }; return Story.tired(i)
    }
    /// The quick way could not read this video, so its still has to come from the slower tool.
    func gaveUp(_ i: Item) -> Bool { tried[i.id, default: 0] >= 1 && running[i.id] == nil }
    func appeared(_ i: Item) { guard i.kind == .video else { return }; visible.removeAll { $0 == i }; visible.append(i); if !isDone(i), running[i.id] == nil { yield() }; pump() }
    func disappeared(_ i: Item) { visible.removeAll { $0 == i } }
    func listChanged() { backlog = nil; done = []; repair { self.pump() } }
    /// Runs once. Older versions marked previews as finished when they were empty, or showed one picture fifteen times.
    private func repair(_ then: @escaping @MainActor () -> Void) {
        guard !UserDefaults.standard.bool(forKey: "previewsRepaired") else { then(); return }
        UserDefaults.standard.set(true, forKey: "previewsRepaired")
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            for d in (try? fm.contentsOfDirectory(at: Story.root, includingPropertiesForKeys: nil)) ?? [] where fm.fileExists(atPath: d.appending(path: "done").path) {
                let have = (0..<Story.count).filter { fm.fileExists(atPath: d.appending(path: "\($0).jpg").path) }
                let same = [0, 7, 14].compactMap { try? Data(contentsOf: d.appending(path: "\($0).jpg")) }
                if have.count < Story.count - 2 { try? fm.removeItem(at: d.appending(path: "done")) }
                else if same.count == 3, same[0] == same[1], same[1] == same[2] {
                    try? fm.removeItem(at: d.appending(path: "done")); fm.createFile(atPath: d.appending(path: "short").path, contents: nil)
                    for n in have where n != 3 { try? fm.removeItem(at: d.appending(path: "\(n).jpg")) }
                } else { _ = Story.improveStill(d, Paths.thumbs.appending(path: d.lastPathComponent + ".jpg")) }
            }
            await MainActor.run { then() }
        }
    }

    func show(_ i: Item, got: @escaping (Int, CGImage) -> Void) async {
        listener = (i.id, got)
        for (n, m) in await Story.load(i) { got(n, m) }
        // The pointer may have moved on while the saved pictures were being read.
        guard !Task.isCancelled, listener?.id == i.id, !Story.complete(i), !Story.tired(i), running[i.id] == nil, !vlcOpen, Model.shared.problem == nil else { return }
        for (k, f) in running where k != i.id { f.set(); running[k] = nil; tried[k, default: 1] -= 1 }     // give it the whole connection
        start(i, slow: true, deep: Story.has(i, "short"))
    }
    func left(_ i: Item) { if listener?.id == i.id { listener = nil; pump() } }
    func halt() { for (k, f) in running { f.set(); tried[k, default: 1] -= 1 }; running = [:] }

    func pump() {
        guard UserDefaults.standard.bool(forKey: "hoverPreview"), !Pictures.shared.playing, Model.shared.loaded, Model.shared.problem == nil, Kept.free > 1_000_000_000 else { return }
        func wants(_ i: Item) -> Bool { running[i.id] == nil && tried[i.id, default: 0] < 2 && !isDone(i) }
        if backlog == nil {
            backlog = []; looks += 1; let turn = looks, all = Model.shared.items
            Task {
                let todo = await Task.detached(priority: .utility) { all.filter { !Story.isDone($0) }.sorted { $0.added < $1.added } }.value
                guard turn == looks else { return }; backlog = todo + (backlog ?? []); pump()
            }
        }
        if Date() < holdUntil { return }
        if vlcOpen { hold(30); return }
        // The video under the pointer gets the whole connection.
        if let l = listener?.id, running[l] != nil { return }
        func easy(_ i: Item) -> Bool { Story.quick(i) && !slow.contains(i.id) }
        while running.count < lanes {
            if let i = visible.last(where: { wants($0) && easy($0) }) { start(i); continue }
            guard running.count < quiet, !Pictures.shared.photosBusy, !visible.contains(where: { running[$0.id] != nil }), !ProcessInfo.processInfo.isLowPowerModeEnabled else { break }
            var next: Item?; while let b = backlog?.popLast() { if wants(b) { if easy(b) { next = b; break }; slow.insert(b.id) } }
            guard let next else { break }; start(next)
        }
        if slowOne == nil, running.count < lanes {
            let i = visible.last(where: { wants($0) && !easy($0) }) ?? (ProcessInfo.processInfo.isLowPowerModeEnabled || !(backlog?.isEmpty ?? true) ? nil : slow.lazy.compactMap { Model.shared.byID[$0] }.first(where: wants))
            if let i { slowOne = i.id; start(i, slow: true) }
        }
        left = (backlog?.count ?? 0) + slow.filter { Model.shared.byID[$0].map(wants) ?? false }.count + running.count
    }
    private func start(_ i: Item, slow useSlow: Bool = false, deep: Bool = false) {
        guard !Pictures.shared.playing else { return }
        let stop = Kept.Flag(); running[i.id] = stop; tried[i.id, default: 0] += 1
        let path = i.wire, url = i.url, local = Kept.shared.file(i), size = i.size, dir = Story.folder(i), ext = (i.file as NSString).pathExtension.lowercased(), long = i.info.duration, id = i.id
        Task.detached(priority: .utility) {
            let r = await Story.gather(path: path, url: url, local: local, size: size, ext: ext, duration: long, into: dir, slow: useSlow, deep: deep, stop: stop, info: { d, s in
                Task { @MainActor in if i.info.duration == 0 || i.info.height == 0 { var f = i.info; f.duration = d; f.width = Int(abs(s.width)); f.height = Int(abs(s.height)); Model.shared.learned(i, f) } }
            }) { n, img in
                if n == 3, !FileManager.default.fileExists(atPath: i.thumbFile.path) { try? FileManager.default.copyItem(at: dir.appending(path: "3.jpg"), to: i.thumbFile); Task { @MainActor in i.picture += 1 } }
                Task { @MainActor in if Stories.shared.listener?.id == id { Stories.shared.listener?.got(n, img) } }
            }
            let better = r == .finished && Story.improveStill(dir, i.thumbFile)
            await MainActor.run {
                let s = Stories.shared; if s.running[id] === stop { s.running[id] = nil }
                if s.slowOne == id, useSlow { s.slowOne = nil }
                if r == .needsSlow { s.slow.insert(id); s.tried[id, default: 1] -= 1 }
                if better { Pictures.shared.changed(i) }
                if !FileManager.default.fileExists(atPath: i.thumbFile.path) { Pictures.shared.appeared(i) }
                s.pump()
            }
        }
    }
}

/// Files that do not play: documents and pictures open in their usual Mac app, the rest on Google Drive's site.
@MainActor enum OtherFiles {
    private static let local: Set<String> = ["pdf", "txt", "md", "csv", "rtf", "docx", "doc", "xlsx", "xls", "pptx", "ppt", "srt", "json"]
    /// Documents opened in other apps leave a copy behind; copies older than a day are cleared.
    static func tidy() {
        let d = FileManager.default.temporaryDirectory.appending(path: "DrivePlayer")
        for u in (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let m = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, Date().timeIntervalSince(m) > 86400 { try? FileManager.default.removeItem(at: u) }
        }
    }
    static func web(_ i: Item) { if let u = URL(string: "https://drive.google.com/open?id=" + i.id) { NSWorkspace.shared.open(u) } }
    static func open(_ i: Item) {
        if i.size == 0 { Kept.shared.note = "“\(i.file)” is an empty file on Google Drive, so there is nothing to open."; return }
        guard i.kind == .picture || local.contains((i.file as NSString).pathExtension.lowercased()), i.size >= 0, i.size < 200_000_000 else { web(i); return }
        Task {
            let dir = FileManager.default.temporaryDirectory.appending(path: "DrivePlayer/" + i.id); let to = dir.appending(path: i.file)
            do {
                if !FileManager.default.fileExists(atPath: to.path) {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    guard let u = URL(string: await i.live()) else { throw URLError(.badURL) }
                    let (tmp, r) = try await Server.session.download(from: u)
                    guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                    try FileManager.default.moveItem(at: tmp, to: to)
                }
                NSWorkspace.shared.open(to)
            } catch { Kept.shared.note = "“\(i.file)” could not be opened. Check your internet connection and try again." }
        }
    }
}
