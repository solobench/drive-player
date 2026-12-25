import SwiftUI
import AppKit
import MediaPlayer

/// Everything about the video that is playing right now.
@MainActor @Observable final class Session {
    let item: Item
    /// The exact position, for saving and jumping. It changes several times a second, so the screen follows
    /// `second` and `spot` instead, which change only when there is something new to see.
    @ObservationIgnored var time: Double { didSet { place() } }
    private(set) var second = 0
    private(set) var spot = 0.0                            // 0 to 1
    var loaded = 0.0                                       // 0 to 1: fetched up to here
    var length: Double
    var playing = false
    var buffering = true
    var started = false
    var ended = false
    var error: String?
    var checking = false                                   // something went wrong, and the app is finding out what by itself
    var late = false                                       // this wait is long enough to explain
    var volume: Double
    var muted = false
    var rate: Float = 1
    var audio: [VLC.Track] = []
    var subs: [VLC.Track] = []
    var curAudio: Int32 = -1
    var curSub: Int32 = -1
    var audioDelay = 0.0
    /// Hidden controls stay built, so they are back in the next frame. Nothing they show changes meanwhile, so nothing is drawn.
    var showControls = true { didSet { if showControls { place() } } }
    var dressed = false                                    // the buttons are built, a moment after the cover is on screen
    var scrub: Double?
    /// The answer to a key: a sign, a level, a word.
    struct Reply { var symbol: String?, text = "", level: Double? }
    var reply = Reply()
    var replying = false                                   // the last one stays built while clear, so the next is there at once
    var filled = false
    var onTop = false
    var previous: Item?
    var next: Item?
    var countdown: Int?
    @ObservationIgnored var speed = 0.0                    // bytes per second from Google Drive
    var story: [Int: CGImage] = [:]
    var overBar = false                                    // the pointer rests on the timeline
    var pointing = false                                   // and a scene is shown there
    var gone = false                                       // the video is no longer on Google Drive, so trying again is no use
    var trying = false                                     // waiting for the connection to come back by itself
    var jumpedFrom = 0.0
    var jumpedAt = Date.distantPast
    var jumping: Double?                                   // where a jump is heading, until its picture arrives
    var covered = true                                     // `still` stands in for the video until a frame arrives
    var still: CGImage?
    var full = false
    /// Nothing has taken over the window: no message, and not the end.
    var calm: Bool { !ended && (error == nil || checking) }
    /// The prepared picture closest to a moment in the video.
    func scene(_ t: Double) -> CGImage? {
        guard !Model.shared.picturesHidden else { return nil }
        return PlayerCover.nearest(t, of: length, in: story.keys).flatMap { story[$0] }
    }
    private func place() {
        guard showControls else { return }
        let a = Int(time), b = length > 0 ? (min(1, time / length) * 1000).rounded() / 1000 : 0
        if second != a { second = a }
        if spot != b { spot = b }
    }
    var tooSlow: Bool { let need = length > 0 ? Double(item.size) / length : 0; return speed > 0 && need > 0 && speed < need * 1.1 }
    /// Roughly how long a full copy would take at the speed seen so far.
    var saveTime: String? { guard speed > 0, item.size > 0 else { return nil }; let m = Double(item.size) / speed / 60; return m < 90 ? "about \(max(1, Int(m.rounded()))) minutes" : "about \(Int((m / 60).rounded())) hours" }
    init(_ i: Item, from: Double) {
        item = i; time = from; length = i.info.duration
        volume = UserDefaults.standard.object(forKey: "volume") as? Double ?? 100
        still = PlayerCover.quick(i, at: from); covered = i.kind == .video; place()
    }
    /// What the first frame can do without: the neighbours of a big folder take a while to sort, the full-size cover to decode.
    func complete(from: Double) async {
        async let large = PlayerCover.fine(item, at: from), scenes = Story.load(item)
        (previous, next) = Model.shared.neighbours(of: item)
        if let m = await large, !started { still = m }
        dressed = true; story = await scenes
    }
}

final class KeyWindow: NSWindow {
    var onKey: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func sendEvent(_ e: NSEvent) {
        if e.type == .keyDown, !e.modifierFlags.contains(.command), onKey?(e) == true { return }
        super.sendEvent(e)
    }
}

@MainActor final class PlayerWindow: NSObject, NSWindowDelegate {
    static let shared = PlayerWindow()
    private(set) var session: Session?
    private var window: KeyWindow?
    private var player: VLCPlayer?
    private var video: NSView?
    private var source: ByteSource?
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var lastMove = Date(), menuOpen = false, buttonsShown: Bool?, uncoverAt = Date(), lastSave = Date(), pressed = Date(), lastTime = -1.0, stuck = 0.0
    private var wantsPlay = true
    private var replyWork: DispatchWorkItem?, mediaKeys = false
    private var peeking: Task<Void, Never>?
    private var parting: (() -> Void)?, settled = Date.distantPast      // what is left of a closing window; when an opening one has come to rest

    /// Opens anything: videos and sound play here, other files open the way they would from Finder.
    static func play(_ i: Item, fromStart: Bool = false, at: Double? = nil) {
        if i.kind == .picture, i.size > 0 { PhotoDesk.lift(i, in: VideoPlaces.window); Model.shared.view(i); return }
        guard i.plays else { OtherFiles.open(i); return }
        if UserDefaults.standard.bool(forKey: "useVLC") { Model.shared.update(i) { $0.lastPlayed = Date() }; openInVLC(i); return }
        shared.start(i, fromStart: fromStart, at: at)
    }
    static var isOpen: Bool { shared.session != nil }

    func start(_ i: Item, fromStart: Bool, at: Double? = nil) {
        parting?()
        let inside = window?.isVisible == true, last = inside ? session.flatMap { $0.item.kind == .video ? $0.scene($0.time) ?? $0.still : nil } : nil
        // The library behind the window waits until the new cover is on screen.
        if session != nil { endSession(rebuild: false); DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Model.shared.rebuild() } }
        recoveries = 0
        Pictures.shared.playing = true; Model.shared.watching = true
        // Start a few seconds before the point where the user stopped, so the scene makes sense.
        let from = at ?? (fromStart || !i.inProgress ? 0 : max(0, i.user.position - 5))
        let s = Session(i, from: from); session = s; pressed = Date(); lastTime = -1; stuck = 0; wantsPlay = true
        let w = window ?? makeWindow(); window = w
        shape(w, for: s); s.full = w.styleMask.contains(.fullScreen); buttonsShown = nil; lastMove = Date()
        w.title = i.title; w.level = s.onTop ? .floating : .normal
        guard !inside else { fill(w, s, from: from, after: last); return }
        // The picture is on its way before anything else is made; the player is built behind it.
        w.alphaValue = 0; let flies = takeOff(w, s); settled = Date().addingTimeInterval(flies ? Flight.arrives + 0.2 : 0)
        DispatchQueue.main.async { [self] in
            guard session === s else { return }
            fill(w, s, from: from, after: nil)
            guard flies else { NSAnimationContext.runAnimationGroup { $0.duration = 0.14; w.animator().alphaValue = 1 }; return }
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, settled.timeIntervalSinceNow - 0.2)) { [self] in
                guard session === s else { return }
                // The window comes up under the picture, and only then does the picture give way to it.
                NSAnimationContext.runAnimationGroup { $0.duration = 0.1; w.animator().alphaValue = 1 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { if self.session === s { w.alphaValue = 1; Flight.shared.end(0.12) } }
            }
        }
    }
    /// Sends the cover from its card to where the window will be. Without a card in sight, or with Reduce Motion, it appears there softly.
    private func takeOff(_ w: NSWindow, _ s: Session) -> Bool {
        guard s.item.kind == .video, !Model.shared.picturesHidden, !w.styleMask.contains(.fullScreen), !VideoPlaces.fullScreen else { return false }
        let spot = VideoPlaces.find(s.item.id, clicked: true), (area, from) = Self.stage(w, spot)
        Flight.shared.out(s.item, card: Self.art(s.item), still: s.still, from: from, to: w.frame, screen: area, above: w); return true
    }
    private static func art(_ i: Item) -> CGImage? { Pictures.shared.cached(i)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
    /// The screen the window is on, and the card if it is there too and things may move.
    private static func stage(_ w: NSWindow, _ spot: CGRect?) -> (NSRect, CGRect?) {
        let s = NSScreen.screens.first { $0.frame.contains(CGPoint(x: w.frame.midX, y: w.frame.midY)) }?.frame ?? w.frame.union(spot ?? w.frame)
        return (s, NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : spot.flatMap { s.contains(CGPoint(x: $0.midX, y: $0.midY)) ? $0 : nil })
    }
    /// Puts a session into the window. When one video follows another there, the last scene gives way softly.
    private func fill(_ w: NSWindow, _ s: Session, from: Double, after last: CGImage?) {
        if !mediaKeys { mediaKeys = true; setUpMediaKeys() }
        let root = NSView(frame: w.contentLayoutRect); root.wantsLayer = true; root.layer?.backgroundColor = .black
        let v = NSView(frame: root.bounds); v.autoresizingMask = [.width, .height]; v.wantsLayer = true
        let hud = NSHostingView(rootView: Controls(s: s, act: self)); hud.frame = root.bounds; hud.autoresizingMask = [.width, .height]
        root.addSubview(v); root.addSubview(hud, positioned: .above, relativeTo: v)
        if let last, !Model.shared.picturesHidden { root.layer?.contents = last; root.layer?.contentsGravity = .resizeAspect; hud.wantsLayer = true; hud.layer?.fade(to: 1, 0.2, from: 0); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { root.layer?.contents = nil } }
        w.contentView = root; video = v
        w.makeKeyAndOrderFront(nil); NSApp.activate()
        open(s, from: from, view: v)
        Task { await s.complete(from: from) }
        timer?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common); timer = t
    }

    private func open(_ s: Session, from: Double, view: NSView) {
        s.error = nil; s.gone = false; s.buffering = true; s.started = false; s.late = false; s.checking = false; s.playing = true; pressed = Date()
        // Starting over leaves the window black, so the picture comes back until the video does.
        if !s.covered, s.item.kind == .video { s.still = PlayerCover.quick(s.item, at: from); s.covered = true }
        let p = VLCPlayer(); player = p
        let media: VLCPlayer.Media
        if let f = Kept.shared.file(s.item) { source = nil; media = .file(f) } else { let b = Warm.shared.take(s.item); source = b; media = .stream(b) }
        p.open(media, startAt: from, in: view, volume: Int(s.volume)) { [weak self] e in
            guard let self, session === s else { return }
            if let e { fail(e); return }
            if s.rate != 1 { p.rate(s.rate) }
            if s.muted { p.mute(true) }
            if s.audioDelay != 0 { p.audioDelay(s.audioDelay) }
            if s.filled { p.crop("\(Int(view.bounds.width)):\(Int(view.bounds.height))") }
        }
        // Checked alongside, so a problem is explained in words instead of a black screen.
        Task { @MainActor in
            if source != nil, await !Server.ensure() { let p = await Server.why(); if session === s { fail(p.text, waits: p != .signIn); Model.shared.problem = p }; return }
        }
    }

    private func makeWindow() -> KeyWindow {
        let w = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 630), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.animationBehavior = .none; w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.backgroundColor = .black
        w.appearance = NSAppearance(named: .darkAqua); w.minSize = NSSize(width: 380, height: 270); w.collectionBehavior = [.fullScreenPrimary]
        w.isMovableByWindowBackground = false; w.delegate = self; w.acceptsMouseMovedEvents = true
        for (n, on) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.menuOpen = on; self?.lastMove = Date() } }
        }
        w.onKey = { [weak self] in self?.key($0) ?? false }
        return w
    }
    private var readied = false
    /// Makes what the first video needs, a small piece at a time and only while nothing else happens. The first card on a page asks for it.
    /// Nothing depends on it: a video opened before then flies just the same, because its picture is not part of the window.
    func getReady() {
        guard !readied else { return }; readied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            for step in [{ _ = Flight.shared.ready() }, { [self] in if window == nil { window = makeWindow() } }] + PlayerCover.pieces {
                while session != nil || CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .init(rawValue: ~0)!) < 0.4 { try? await Task.sleep(for: .milliseconds(300)) }
                step(); try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    /// Upright and wide videos each keep the size and place the owner last gave them. The first time, the window fits the video.
    private func shape(_ w: KeyWindow, for s: Session) {
        guard !w.styleMask.contains(.fullScreen) else { return }
        let i = s.item.info, film = i.height > 0 ? Double(i.width) / Double(i.height) : 16 / 9, cover = s.still.map { Double($0.width) / Double(max(1, $0.height)) } ?? film
        // A turned phone video can say 1920 × 1080 and show an upright cover, or the other way round: either one is enough.
        let wide = film < 0.9 && cover >= 0.9 ? film : cover
        let upright = wide < 0.9, name = upright ? "Player Upright" : "Player"
        guard w.frameAutosaveName != name else { return }
        w.setFrameAutosaveName("")
        if !w.setFrameUsingName(name) {
            let area = (NSApp.mainWindow?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let ratio = upright ? wide : 16 / 9, width = max(w.minSize.width, min(area.width * 0.72, area.height * 0.86 * ratio)), height = min(area.height, width / ratio)
            w.setFrame(NSRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height), display: false)
        }
        w.setFrameAutosaveName(name)
    }

    // MARK: Watching over playback

    private func tick() {
        guard let s = session, let p = player, s.error == nil else { return }
        let st = p.state, t = p.time, len = p.length
        if len > 1 {
            if s.length != len { s.length = len }
            if s.item.info.duration == 0 { var i = s.item.info; i.duration = len; Model.shared.learned(s.item, i) }
        }
        let moving = t > 0 && t != lastTime
        if moving { if peeking == nil, let j = s.jumping, abs(t - j) < abs(t - s.jumpedFrom) || Date().timeIntervalSince(s.jumpedAt) > 20 { s.jumping = nil; uncoverAt = Date().addingTimeInterval(0.4) }; lastTime = t; stuck = 0; if !s.started { s.started = true; uncoverAt = Date(); lastMove = Date(); loadTracks(); DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in if self?.session === s { self?.loadTracks() } } } } else if wantsPlay { stuck += 0.25 }
        if t > 0, s.scrub == nil { s.time = t }
        // The engine puts its own view in when it has a picture; a video without one must not stay covered.
        // After a jump its clock moves a moment before the new picture is there, and the old one would flash up.
        if s.covered, s.started, !s.ended, s.jumping == nil, settled < Date(), case let past = Date().timeIntervalSince(uncoverAt), past >= 0, video?.subviews.isEmpty == false || past > 1.5 { withAnimation(.easeOut(duration: 0.28)) { s.covered = false } }
        // With the last seconds in memory the engine's clock can stand still while the picture runs on. That is not a wait.
        let ending = s.started && s.length > 1 && s.length - s.time < 12 && source.map { $0.lastRead + $0.readyBytes >= $0.size - (1 << 20) } ?? true
        let waiting = wantsPlay ? !ending && (!s.started || stuck > 0.9) && st != .ended : peeking != nil && Date().timeIntervalSince(s.jumpedAt) > 0.9, late = waiting && (!wantsPlay ? Date().timeIntervalSince(s.jumpedAt) : s.started ? stuck : Date().timeIntervalSince(pressed)) > 7, playing = wantsPlay && st != .paused && st != .ended
        if s.buffering != waiting { s.buffering = waiting }
        if s.late != late { s.late = late }
        if s.playing != playing { s.playing = playing }
        if (st == .playing || st == .buffering) && wantsPlay { stayAwake(true) } else if !wantsPlay { stayAwake(false) }
        if s.showControls { fetched(s) }
        if let b = source { s.speed = b.speed; if b.failure != nil, s.buffering, b.readyBytes == 0 { diagnose() } }
        if st == .error { diagnose() }
        // A dropped connection can look like an early ending, so only a stop near the end counts.
        if st == .ended && !s.ended { if s.length > 0, s.time > s.length - 45 || s.time > s.length * 0.97 { finished() } else { diagnose() } }
        if Date().timeIntervalSince(lastSave) > 5, s.started { save() }
        let idle = Date().timeIntervalSince(lastMove) > 2.4 && s.scrub == nil && !s.overBar && !menuOpen
        // A short wait in the middle of a video must not bring the controls up, and VoiceOver can only reach what is there.
        show(s.showControls ? !(s.playing && s.started && idle) || NSWorkspace.shared.isVoiceOverEnabled : !s.playing || !idle)
    }
    private func fetched(_ s: Session) {
        let loaded = source.map { s.length > 0 && s.item.size > 0 ? (min(1, s.time / s.length + Double($0.readyBytes) / Double(s.item.size)) * 250).rounded() / 250 : 0 } ?? 1
        if s.loaded != loaded { s.loaded = loaded }
    }
    private func show(_ on: Bool) {
        guard let s = session else { return }
        if s.showControls != on {
            if on { fetched(s) }
            withAnimation(on ? Look.quick : .easeInOut(duration: 0.3)) { s.showControls = on }
            if !on, let w = window, w.isKeyWindow, w.frame.contains(NSEvent.mouseLocation) { NSCursor.setHiddenUntilMouseMoves(true) }
        }
        guard let w = window, !w.styleMask.contains(.fullScreen), buttonsShown != on else { return }
        buttonsShown = on
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { w.standardWindowButton(b)?.animator().alphaValue = on ? 1 : 0 }
    }

    private func diagnose() {
        guard let s = session, s.error == nil else { return }
        s.checking = true; s.error = "Checking…"
        Task { @MainActor in
            let up = await Server.ensure()
            let code = up ? await Server.status(s.item.live()) : 0
            guard session === s else { return }
            switch (up, code) {
            case (false, _): let p = await Server.why(); guard session === s else { return }; Model.shared.problem = p; fail(p.text, waits: p != .signIn)
            case (_, 404): fail("This video was moved or deleted on Google Drive."); s.gone = true; Task { await Model.shared.refresh() }
            case (_, 200), (_, 206):
                if Date().timeIntervalSince(recovered) > 120 { recoveries = 0 }; recovered = Date(); recoveries += 1
                // It is answering again, so carry on without asking. Only a video that keeps failing shows a message.
                if recoveries <= 3 { s.error = nil; retry() } else { fail("This video keeps stopping. The file may be damaged, or your internet may be too slow. Your place is saved.") }
            case (_, 0): fail("Google Drive isn't answering.", waits: true)
            default:
                await Model.shared.refresh()
                guard session === s else { return }; let p = Model.shared.problem
                fail(p?.text ?? "Google Drive won't send this video right now. Try again in a few minutes.", waits: p != .signIn)
            }
        }
    }
    private var recoveries = 0, recovered = Date.distantPast
    /// With `waits`, the app keeps checking and carries on from the same place as soon as Google Drive answers.
    private func fail(_ m: String, waits: Bool = false) {
        guard let s = session else { return }
        s.error = m; s.trying = waits; s.checking = false; show(true); stayAwake(false); save()
        guard waits else { return }
        Task { @MainActor in
            for _ in 0..<90 {
                try? await Task.sleep(for: .seconds(7)); guard session === s, s.error != nil, s.trying else { return }
                if await Server.isUp(), [200, 206].contains(await Server.status(s.item.live())), session === s, s.error != nil { Model.shared.solved(); retry(); return }
            }
            s.trying = false
        }
    }
    private func shut(_ v: NSView) { source?.stop(); source = nil; player?.close(keeping: v); player = nil }
    func retry() {
        guard let s = session, let v = video else { return }
        s.trying = false; s.jumping = nil
        // `time` holds the place even when nothing has started yet; the item still has the one from before this session.
        let at = s.started ? max(0, s.time - 5) : s.time
        shut(v); wantsPlay = true
        open(s, from: at, view: v)
    }

    private func save() {
        guard let s = session, s.started else { return }
        lastSave = Date()
        let t = s.time, len = s.length, done = len > 0 && t > max(len * 0.93, len - 480) && t > len * 0.85
        Model.shared.update(s.item, rebuildList: false) {
            if t >= 30 || $0.position > 0 { $0.lastPlayed = Date() }
            if done { $0.finished = true; $0.position = 0 } else if t >= 30 { $0.position = t; $0.finished = false; $0.byte = source?.lastRead }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: "Drive Player", MPMediaItemPropertyPlaybackDuration: len, MPNowPlayingInfoPropertyElapsedPlaybackTime: t, MPNowPlayingInfoPropertyPlaybackRate: s.playing ? Double(s.rate) : 0]
        MPNowPlayingInfoCenter.default().playbackState = s.playing ? .playing : .paused
    }

    private func finished() {
        guard let s = session else { return }
        // The engine leaves a black window behind, so the last scene stays under the end card.
        if s.item.kind == .video { s.still = s.scene(s.length) ?? s.still; s.covered = true }
        withAnimation(Look.quick) { s.ended = true }; wantsPlay = false; s.playing = false; show(true); stayAwake(false)
        Model.shared.update(s.item, rebuildList: false) { $0.finished = true; $0.position = 0; $0.lastPlayed = Date() }
        guard s.next != nil, UserDefaults.standard.bool(forKey: "autoNext") else { return }
        s.countdown = 12
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.session === s, let c = s.countdown else { t.invalidate(); return }
                if c <= 1 { t.invalidate(); if let n = s.next { self.start(n, fromStart: false) } } else { s.countdown = c - 1 }
            }
        }
    }

    /// `soft`: the engine keeps its last picture, in silence, until the window is out of sight.
    private func endSession(rebuild: Bool = true, soft: Bool = false) {
        guard let s = session else { return }
        if !s.ended { save() }
        let p = player, v = video, b = source, stop = { b?.stop(); if let v { p?.close(keeping: v) } }
        if soft { p?.pause(true); parting = stop } else { stop() }
        peeking?.cancel(); peeking = nil; player = nil; session = nil; video = nil; source = nil; timer?.invalidate(); timer = nil; stayAwake(false)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; MPNowPlayingInfoCenter.default().playbackState = .stopped
        if rebuild { Model.shared.rebuild() }
    }
    func windowWillClose(_ n: Notification) { if session != nil { endSession(); rest() }; window?.contentView = NSView() }
    private func rest() { Pictures.shared.playing = false; Model.shared.watching = false }
    func windowShouldClose(_ w: NSWindow) -> Bool { !depart() }
    /// Closing goes the way it came: the place is saved and the sound stops at once, and the picture shrinks back into its card.
    private func depart() -> Bool {
        guard let s = session, let w = window, w.isVisible, !w.isMiniaturized, !w.styleMask.contains(.fullScreen) else { return false }
        let i = s.item, there = VideoPlaces.fullScreen || Model.shared.picturesHidden || i.kind != .video ? nil : VideoPlaces.find(i.id, clicked: false), (area, spot) = Self.stage(w, there), m = Self.art(i) ?? s.still
        endSession(rebuild: false, soft: true)
        if let spot { Flight.shared.home(i, card: m, from: w.frame, to: spot, screen: area, above: w) } else { Flight.shared.end(0.12) }
        let stop = parting; parting = { [weak self] in self?.parting = nil; stop?(); w.close() }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; w.animator().alphaValue = 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in if self?.session == nil { self?.parting?() } }
        // The shelves are put in their new order, and pictures are made again, once nothing moves any more.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in if self?.session == nil { Model.shared.rebuild(); self?.rest() } }
        return true
    }
    func windowWillEnterFullScreen(_ n: Notification) { session?.full = true }
    func windowDidExitFullScreen(_ n: Notification) { session?.full = false; buttonsShown = nil; show(true) }
    func close() { if !depart() { window?.close() } }

    private func stayAwake(_ on: Bool) {
        if on, activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled, .idleSystemSleepDisabled], reason: "Playing a video") }
        else if !on, let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    // MARK: Controls

    func moved() { lastMove = Date(); show(true) }
    func toggle() {
        guard let s = session, s.error == nil else { return }
        if s.ended { s.ended = false; s.countdown = nil; s.covered = false; if let v = video { shut(v); wantsPlay = true; open(s, from: 0, view: v) }; return }
        wantsPlay.toggle(); s.playing = wantsPlay; stuck = 0
        if peeking != nil { peeking?.cancel(); peeking = nil; player?.mute(s.muted) }
        if !wantsPlay, let x = s.jumping { peek(s, at: x) } else { player?.pause(!wantsPlay) }
        if !wantsPlay { save() }; moved()
    }
    func jump(_ d: Double) {
        guard let s = session, !s.ended else { return }
        guard s.started else { reply("Still starting", "hourglass"); return }
        // Several presses in a row read as one jump: 10, 20, 30 seconds.
        jumped = s.replying && jumped * d > 0 && Date().timeIntervalSince(s.jumpedAt) < 1 ? jumped + d : d
        seek((s.scrub ?? s.time) + d); reply("\(Int(abs(jumped))) seconds", d > 0 ? "goforward" : "gobackward")
    }
    /// The keys 0 to 9 go to that tenth of the video.
    private func tenth(_ n: Int) {
        guard let s = session, !s.ended else { return }
        guard s.started, s.length > 1 else { reply("Still starting", "hourglass"); return }
        let t = s.length * Double(n) / 10; seek(t, seen: true); reply(clock(t), "arrow.right")
    }
    private var jumped = 0.0
    /// Fetches the place the mouse rests on, so a click there starts sooner. Near places are in memory already.
    func aim(_ t: Double) { if let s = session, s.started, !s.ended, abs(t - s.time) > 20 { player?.aim(min(t, max(0, s.length - 3))) } }
    /// `seen`: the scene there was just shown under the pointer, so it is what the owner expects now.
    func seek(_ t: Double, seen: Bool = false) {
        guard let s = session, s.started, !s.ended else { return }
        let x = min(max(0, t), max(0, s.length - 3)), far = abs(x - s.time); s.jumpedFrom = s.time; s.jumpedAt = Date()
        // The prepared scenes can be minutes apart. One of them helps only if it is nearer to the new place than the picture on screen.
        let k = PlayerCover.nearest(x, of: s.length, in: s.story.keys), near = k.map { abs((Double($0) + 0.5) * s.length / Double(Story.count) - x) } ?? .infinity
        if source != nil, s.item.kind == .video, far > 15, seen || s.covered || near < far * 0.6, let m = s.scene(x) { s.still = m; s.covered = true }
        s.jumping = s.covered ? x : nil
        s.time = x; lastTime = x; stuck = 1; player?.seek(x); lastMove = Date()
        if !wantsPlay { peek(s, at: x) }
    }
    /// While paused, the engine says at once that it is at the new place and still shows the old one. So it runs there for a moment, in silence,
    /// until its clock moves on from there, which means that pictures flow, and then stands still again. `jumping` stays set until then.
    private func peek(_ s: Session, at x: Double) {
        let p = player; p?.mute(true); p?.pause(false); peeking?.cancel()
        peeking = Task {
            var last = p?.time ?? 0, flows = false
            while !flows, Date().timeIntervalSince(s.jumpedAt) < 60 {
                try? await Task.sleep(for: .milliseconds(30)); guard !Task.isCancelled, session === s, player === p else { return }
                let t = p?.time ?? 0; flows = t > last && abs(t - x) < 8 && abs(t - x) > 0.005; last = t
            }
            try? await Task.sleep(for: .milliseconds(200)); guard !Task.isCancelled, session === s, player === p else { return }
            p?.pause(true); p?.mute(s.muted); peeking = nil; s.jumping = nil; uncoverAt = Date()
        }
    }
    /// `quiet` for the slider, which shows the level itself.
    func setVolume(_ v: Double, quiet: Bool = false) { guard let s = session else { return }; s.volume = min(150, max(0, v)); s.muted = false; player?.mute(peeking != nil); player?.volume(Int(s.volume)); UserDefaults.standard.set(s.volume, forKey: "volume"); lastMove = Date(); if !quiet { reply(s.volume > 100 ? "\(Int(s.volume))%, louder than normal" : "", s.volume == 0 ? "speaker.slash.fill" : "speaker.wave.3.fill", min(1, s.volume / 100)) } }
    func mute() { guard let s = session else { return }; s.muted.toggle(); player?.mute(s.muted || peeking != nil); reply(s.muted ? "Sound off" : "Sound on", s.muted ? "speaker.slash.fill" : "speaker.wave.3.fill") }
    func setRate(_ r: Float) { guard let s = session else { return }; s.rate = min(3, max(0.25, r)); player?.rate(s.rate); reply(s.rate == 1 ? "Normal speed" : "\(s.rate.formatted())× speed", "gauge.with.needle") }
    func fullScreen() { window?.toggleFullScreen(nil) }
    func pin() { guard let s = session else { return }; s.onTop.toggle(); window?.level = s.onTop ? .floating : .normal; reply(s.onTop ? "Stays on top" : "Normal window", s.onTop ? "pin.fill" : "pin.slash") }
    func fill() {
        guard let s = session, let v = video else { return }
        s.filled.toggle(); player?.crop(s.filled ? "\(Int(v.bounds.width)):\(Int(v.bounds.height))" : nil); reply(s.filled ? "Fills the window" : "Whole picture", s.filled ? "arrow.up.left.and.arrow.down.right" : "rectangle.inset.filled")
    }
    func pickAudio(_ t: VLC.Track) { session?.curAudio = t.id; player?.audioTrack(t.id) }
    func pickSub(_ id: Int32) { session?.curSub = id; player?.subtitle(id) }
    func delay(_ d: Double) { guard let s = session else { return }; s.audioDelay = d == 0 ? 0 : s.audioDelay + d; player?.audioDelay(s.audioDelay); reply("Sound delay \(Int((s.audioDelay * 1000).rounded())) ms", "waveform") }
    func loadTracks() {
        guard let s = session else { return }
        player?.loadTracks { a, ca, b, cb in s.audio = a.filter { $0.id >= 0 }; s.curAudio = ca; s.subs = b.filter { $0.id >= 0 }; s.curSub = cb }
    }
    func go(_ i: Item?) { if let i { start(i, fromStart: false) } }
    private func reply(_ text: String, _ symbol: String? = nil, _ level: Double? = nil) {
        guard let s = session else { return }
        s.reply = .init(symbol: symbol, text: text, level: level); s.replying = true; replyWork?.cancel()
        let w = DispatchWorkItem { withAnimation(.easeOut(duration: 0.25)) { s.replying = false } }; replyWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }

    private func key(_ e: NSEvent) -> Bool {
        guard let s = session else { return false }
        let shift = e.modifierFlags.contains(.shift)
        // Held down, a switch would flicker between its two states.
        if e.isARepeat, [49, 3, 46, 45, 35, 17, 6, 36, 76, 53].contains(e.keyCode) { return true }
        switch e.keyCode {
        case 49: let end = s.ended; toggle(); if !end, s.error == nil { reply(s.playing ? "Playing" : "Paused", s.playing ? "play.fill" : "pause.fill") }
        case 123: jump(shift ? -60 : -10)
        case 124: jump(shift ? 60 : 10)
        case 126: setVolume(s.volume + 5)
        case 125: setVolume(s.volume - 5)
        case 53: if window?.styleMask.contains(.fullScreen) == true { fullScreen() } else if s.countdown != nil { s.countdown = nil } else { reply("⌘W closes the video"); moved() }
        // Return belongs to the button while a message or the end card is up.
        case 36, 76: guard s.calm else { return false }; fullScreen()
        default:
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "f": fullScreen()
            case "m": mute()
            case "n": if s.next == nil { reply("This is the last one in the folder") }; go(s.next)
            case "p": if s.previous == nil { reply("This is the first one in the folder") }; go(s.previous)
            case "t": pin()
            case "z": fill()
            case "[": setRate(s.rate - 0.25)
            case "]": setRate(s.rate + 0.25)
            case "=": setRate(1)
            case "g": delay(-0.05)
            case "h": delay(0.05)
            case "s": let all = [Int32(-1)] + s.subs.map(\.id); if all.count > 1 { let k = (all.firstIndex(of: s.curSub) ?? 0) + 1; pickSub(all[k % all.count]); reply(s.curSub < 0 ? "Subtitles off" : s.subs.first { $0.id == s.curSub }?.name ?? "", "captions.bubble") } else { reply("No subtitles in this video", "captions.bubble") }
            case let c?: guard let n = Int(c), (0...9).contains(n) else { return false }; tenth(n)
            default: return false
            }
        }
        return true
    }
    private func setUpMediaKeys() {
        let c = MPRemoteCommandCenter.shared()
        func add(_ cmd: MPRemoteCommand, _ f: @escaping @MainActor () -> Void) { cmd.addTarget { [weak self] _ in MainActor.assumeIsolated { guard self?.session != nil else { return .noActionableNowPlayingItem }; f(); return .success } } }
        add(c.togglePlayPauseCommand) { [weak self] in self?.toggle() }
        add(c.playCommand) { [weak self] in if self?.wantsPlay == false { self?.toggle() } }
        add(c.pauseCommand) { [weak self] in if self?.wantsPlay == true { self?.toggle() } }
        add(c.nextTrackCommand) { [weak self] in self?.go(self?.session?.next) }
        add(c.previousTrackCommand) { [weak self] in self?.go(self?.session?.previous) }
    }
}

