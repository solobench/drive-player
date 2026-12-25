import SwiftUI
import AppKit

/// Measures that follow the size of the window. The distances from the bottom are fixed, so the line for "please wait" lies on the timeline.
struct PlayRoom {
    let size: CGSize, full: Bool
    var small: Bool { size.width < 620 }
    var roomy: Bool { size.width >= 860 }
    var short: Bool { size.height < 420 }
    var edge: CGFloat { small ? Look.edge / 2 : Look.edge }
    var foot: CGFloat { small ? 10 : 18 }
    static let clocks: CGFloat = 18
    var line: CGFloat { foot + Self.clocks + Timeline.height / 2 }    // middle of the timeline, from the bottom
}

/// Everything drawn over a playing video. Each part reads only what it shows, so a second passing redraws two numbers and a line.
struct Controls: View {
    let s: Session
    let act: PlayerWindow

    var body: some View {
        GeometryReader { g in
            let room = PlayRoom(size: g.size, full: s.full)
            ZStack {
                Color.black.opacity(0.001)
                    .onTapGesture { if NSApp.currentEvent?.clickCount == 2 { act.fullScreen() } else { act.moved() } }
                    .gesture(WindowDragGesture())
                    .contextMenu { PlayMenu(s: s, act: act, all: true) }
                if s.item.kind == .audio { Image(systemName: "music.note").font(.system(size: 96)).opacity(0.5).allowsHitTesting(false) }
                PlayCoverLayer(s: s)
                PlayFace(s: s, act: act, room: room)
                PlayWaiting(s: s, room: room)
                PlayCentre(s: s, act: act, room: room)
                PlayReplies(s: s, act: act, room: room)
            }
        }
        .ignoresSafeArea()
        .onContinuousHover { if case .active = $0 { act.moved() } }
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
    }
}

/// The controls themselves. Building them takes longer than a frame, so hiding only makes them clear; the first movement brings them back at once.
/// They come quickly and leave softly, whatever asked for it.
private struct PlayFace: View {
    let s: Session, act: PlayerWindow, room: PlayRoom
    var body: some View {
        let on = s.showControls && s.calm
        ZStack {
            PlayShade()
            if s.dressed { PlayTransport(s: s, act: act, room: room) }
            PlayFoot(s: s, act: act, room: room).frame(maxHeight: .infinity, alignment: .bottom)
        }
        .transaction(value: on) { $0.animation = nil }     // the time and the line are right at once, only the controls as a whole fade
        .opacity(on ? 1 : 0).allowsHitTesting(on).accessibilityHidden(!on).animation(on ? Motion.press : .easeOut(duration: 0.3), value: on)
    }
}

private extension View {
    /// Glass alone turns pale grey over snow or a white slide, where white symbols disappear, so it gets a dark layer.
    /// The fine edge keeps a button's shape over a black picture.
    func playGlass(_ shape: some InsettableShape) -> some View { background(.black.opacity(0.42), in: shape).glassEffect(.regular, in: shape).overlay { shape.strokeBorder(.white.opacity(0.14)).allowsHitTesting(false) } }
}

/// "Small Hours S02E07" reads better as a name with its season and episode in words above it.
struct PlayName {
    let over: String?, title: String
    init(_ i: Item) {
        guard let d = i.detail, let e = episodeNumbers(d) else { title = i.title; over = i.detail.flatMap { i.title.contains($0) ? nil : $0 }; return }
        let words = "Season \(e.season), Episode \(e.episode)", edge = CharacterSet(charactersIn: " -–:·.")
        guard let r = i.title.range(of: d, options: .caseInsensitive) else { title = i.title; over = words; return }
        let show = i.title[..<r.lowerBound].trimmingCharacters(in: edge), name = i.title[r.upperBound...].trimmingCharacters(in: edge)
        title = !name.isEmpty ? name : show.isEmpty ? words : show
        over = !name.isEmpty ? [show, words].filter { !$0.isEmpty }.joined(separator: " · ") : show.isEmpty ? nil : words
    }
}

/// The buttons on a message or the end card. White for the one that matters, readable over any picture.
private struct PlayMain: ButtonStyle {
    var first = true, low = false
    func makeBody(configuration c: Configuration) -> some View { Face(c: c, first: first, low: low) }
    private struct Face: View {
        let c: Configuration, first: Bool, low: Bool
        @State private var hover = false
        var body: some View {
            let face = c.label.font(Look.name.weight(.semibold)).padding(.horizontal, low ? 14 : 22).frame(height: low ? 28 : 40).contentShape(.capsule)
            Group { if first { face.foregroundStyle(.black).background(.white.opacity(c.isPressed ? 0.7 : hover ? 1 : 0.92), in: .capsule) } else { face.background(.white.opacity(c.isPressed ? 0.34 : hover ? 0.2 : 0.06), in: .capsule).playGlass(.capsule) } }
                .scaleEffect(c.isPressed ? 0.96 : 1).onHover { hover = $0 }.animation(Motion.hover, value: hover).animation(Motion.press, value: c.isPressed)
        }
    }
}

/// Darkens the lower part just enough for white words over a white picture, and a little at the top for the window's buttons.
/// The steps follow a curve, so no edge shows where it begins.
private struct PlayShade: View {
    var body: some View {
        GeometryReader { g in
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.4), .clear], startPoint: .top, endPoint: .bottom).frame(height: 72)
                Spacer(minLength: 0)
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.1), location: 0.2), .init(color: .black.opacity(0.32), location: 0.42),
                                       .init(color: .black.opacity(0.58), location: 0.66), .init(color: .black.opacity(0.78), location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: min(280, g.size.height * 0.62))
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Play, ten seconds either way, and the neighbours in the folder: round glass in the middle, where a hand finds them without looking.
private struct PlayTransport: View {
    let s: Session, act: PlayerWindow, room: PlayRoom
    var body: some View {
        let k: CGFloat = room.small || room.short ? 0.74 : room.size.width >= 1500 ? 1.2 : 1
        GlassEffectContainer(spacing: 0) {
            HStack(spacing: 20 * k) {
                if s.previous != nil || s.next != nil { round("backward.end.fill", s.previous.map { "Previous: \($0.title) (P)" } ?? "Previous", 44 * k) { act.go(s.previous) }.disabled(s.previous == nil) }
                round("gobackward.10", "Back 10 seconds (←)", 58 * k, turns: true) { act.jump(-10) }.disabled(!s.started)
                PlayPause(s: s, act: act, size: 84 * k)
                round("goforward.10", "Forward 10 seconds (→)", 58 * k, turns: true) { act.jump(10) }.disabled(!s.started)
                if s.previous != nil || s.next != nil { round("forward.end.fill", s.next.map { "Next: \($0.title) (N)" } ?? "Next", 44 * k) { act.go(s.next) }.disabled(s.next == nil) }
            }
        }
        // Out of the way of the scene under the pointer. There is nothing to hold until the video moves either, but one that was
        // paused before that needs its way back. On the outside, because glass in a container does not follow a button's own opacity.
        .opacity(away ? 0 : 1).animation(Motion.fade, value: away)
    }
    private var away: Bool { s.pointing || !s.started && s.playing }
    private func round(_ n: String, _ help: String, _ size: CGFloat, turns: Bool = false, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Image(systemName: n).font(.system(size: size * 0.42, weight: .semibold)).modifier(JumpTurn(s: turns ? s : nil, forward: n.hasPrefix("gof"))).frame(width: size, height: size) }
            .buttonStyle(PlayButton(glass: true)).help(help).accessibilityLabel(help)
    }
}

/// On its own, so that play and pause draw one button again and not the whole row. The one sign turns into the other.
private struct PlayPause: View {
    let s: Session, act: PlayerWindow, size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let help = s.playing ? "Pause (Space)" : "Play (Space)"
        Button { act.toggle() } label: {
            Image(systemName: s.playing ? "pause.fill" : "play.fill").font(.system(size: size * 0.42, weight: .semibold))
                .contentTransition(still ? .opacity : .symbolEffect(.replace, options: .speed(2.6))).animation(Motion.press, value: s.playing).frame(width: size, height: size)
        }.buttonStyle(PlayButton(glass: true)).help(help).accessibilityLabel(help)
    }
}

/// The arrow of a ten-second jump turns a little the way it goes, for the button and for the key alike.
private struct JumpTurn: ViewModifier {
    let s: Session?, forward: Bool
    @State private var count = 0
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 0.0, trigger: count) { v, a in v.rotationEffect(.degrees(a)) } keyframes: { _ in
            CubicKeyframe(forward ? 26 : -26, duration: 0.1); CubicKeyframe(0, duration: 0.22)
        }.onChange(of: s?.jumpedAt) { if !still, let s, case let d = s.time - s.jumpedFrom, abs(d) > 1, abs(d) < 10.5, (d > 0) == forward { count += 1 } }
    }
}

private struct PlayButton: ButtonStyle {
    var glass = false
    func makeBody(configuration c: Configuration) -> some View { Face(c: c, glass: glass) }
    private struct Face: View {
        let c: Configuration, glass: Bool
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            let face = c.label.opacity(enabled ? 1 : 0.35).background(.white.opacity(!enabled ? 0 : c.isPressed ? 0.34 : hover ? 0.18 : 0), in: .capsule).contentShape(.capsule)
            Group { if glass { face.playGlass(.circle) } else { face } }
                .scaleEffect(c.isPressed ? 0.94 : 1).onHover { hover = $0 }.animation(Motion.hover, value: hover).animation(Motion.press, value: c.isPressed)
        }
    }
}

/// The lower edge: what is playing, the quiet buttons, and the timeline from side to side.
private struct PlayFoot: View {
    let s: Session, act: PlayerWindow, room: PlayRoom
    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: Look.gap / 2) {
                PlayTitle(name: PlayName(s.item), room: room).frame(maxWidth: .infinity, alignment: .leading)
                if s.dressed { PlayTools(s: s, act: act, room: room).opacity(s.started ? 1 : 0).animation(Motion.fade, value: s.started) }
            }
            .padding(.bottom, room.small ? 4 : 8)
            // The scene under the pointer takes this place.
            .opacity(s.pointing ? 0 : 1).animation(Motion.fade, value: s.pointing)
            Timeline(s: s, act: act, room: room.size).onHover { s.overBar = $0 }.onDisappear { s.overBar = false }
            HStack { PlayClock(s: s, left: false); Spacer(); PlayClock(s: s, left: true) }.frame(height: PlayRoom.clocks)
        }.padding(.horizontal, room.edge).padding(.bottom, room.foot)
    }
}

private struct PlayTitle: View {
    let name: PlayName, room: PlayRoom
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let o = name.over { Text(o).font(room.small ? Look.small : Look.name).foregroundStyle(.white.opacity(0.85)).lineLimit(1) }
            Text(name.title).font(room.small ? Look.heading : Look.title).lineLimit(room.short ? 1 : 2).minimumScaleFactor(0.7)
        }.shadow(color: .black.opacity(0.45), radius: 6).allowsHitTesting(false).accessibilityElement(children: .combine)
    }
}

/// Sound level, choices and full screen, quiet and in groups. In a small window the less-used ones move into "More".
private struct PlayTools: View {
    let s: Session, act: PlayerWindow, room: PlayRoom
    var body: some View {
        GlassEffectContainer(spacing: 0) {
            HStack(spacing: 10) {
                if room.small { HStack(spacing: 0) { PlayMute(s: s, act: act); more; full }.padding(.horizontal, 3).playGlass(.capsule) } else {
                    HStack(spacing: 2) { PlayMute(s: s, act: act); if room.roomy { PlayLevel(s: s, act: act).padding(.trailing, 14) } }.padding(.horizontal, 3).playGlass(.capsule)
                    HStack(spacing: 0) {
                        menu("captions.bubble", "Subtitles") { SubtitleChoices(s: s, act: act) }
                        if s.audio.count > 1 { menu("waveform", "Sound") { SoundChoices(s: s, act: act) } }
                        PlaySpeed(s: s, act: act)
                        more
                    }.padding(.horizontal, 3).playGlass(.capsule)
                    full.playGlass(.circle)
                }
            }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(PlayButton()).fixedSize()
        }
    }
    private var more: some View { menu("ellipsis", "More") { PlayMenu(s: s, act: act, all: room.small) } }
    private var full: some View {
        let n = s.full ? "Leave full screen (F)" : "Full screen (F)"
        return Button { act.fullScreen() } label: { sign(s.full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") }.help(n).accessibilityLabel(n)
    }
    private func menu(_ n: String, _ help: String, @ViewBuilder _ c: @escaping () -> some View) -> some View { Menu(content: c) { sign(n) }.help(help).accessibilityLabel(help) }
}
private func sign(_ n: String, _ value: Double? = nil) -> some View { Image(systemName: n, variableValue: value).font(.system(size: 15, weight: .semibold)).frame(width: 38, height: 38) }

/// While the controls are hidden their signs keep the last value, so a key then draws only its answer. They are right again in the frame that shows them.
@MainActor private final class Shown<T> {
    private var last: T?
    func now(_ s: Session, _ value: () -> T) -> T { if let last, !s.showControls { return last }; let v = value(); last = v; return v }
}

/// The parts of the tools that change with a key are views of their own: a louder sound must not draw three menus again.
private struct PlayMute: View {
    let s: Session, act: PlayerWindow
    @State private var shown = Shown<Double>()
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let level = shown.now(s) { s.muted ? 0 : min(1, s.volume / 100) }, off = level == 0
        Button { act.mute() } label: { sign(off ? "speaker.slash.fill" : "speaker.wave.3.fill", level).contentTransition(still ? .opacity : .symbolEffect(.replace, options: .speed(2.6))).animation(Motion.press, value: off) }
            .help("Sound on or off (M)").accessibilityLabel(off ? "Turn sound on" : "Turn sound off")
    }
}
private struct PlaySpeed: View {
    let s: Session, act: PlayerWindow
    @State private var shown = Shown<Float>()
    var body: some View {
        let rate = shown.now(s) { s.rate }
        Menu { SpeedChoices(s: s, act: act) } label: { Text("\(rate.formatted())×").font(Look.name.weight(.semibold).monospacedDigit()).contentTransition(.numericText()).animation(Motion.select, value: rate).frame(minWidth: 38, minHeight: 38) }.help("Speed ([ and ])").accessibilityLabel("Speed")
    }
}

private struct PlayLevel: View {
    let s: Session, act: PlayerWindow
    @State private var shown = Shown<Double>()
    var body: some View {
        let level = shown.now(s) { s.muted ? 0 : min(100, s.volume) }
        Slider(value: Binding(get: { level }, set: { act.setVolume($0, quiet: true) }), in: 0...100).tint(.white).controlSize(.mini).frame(width: 84).accessibilityLabel("Volume")
    }
}

private struct PlayClock: View {
    let s: Session, left: Bool
    var body: some View {
        let now = s.scrub ?? Double(s.second)
        Text(left ? "−" + clock(max(0, s.length - now)) : clock(now)).font(Look.name.monospacedDigit()).foregroundStyle(.white.opacity(0.9)).fixedSize()
    }
}

/// Light runs along the timeline while a video opens or catches up, also when the controls are hidden.
private struct PlayWaiting: View {
    let s: Session, room: PlayRoom
    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear
            if s.calm, s.buffering || s.checking {
                PlayLine().frame(height: 4).background { if !s.showControls { Capsule().fill(.black.opacity(0.4)) } }
                    .padding(.horizontal, room.edge).padding(.bottom, room.line - 2)
                    // Most waits in the middle of a video are over before it would show, and then it only flickers.
                    .transition(.asymmetric(insertion: .opacity.animation(Motion.fade.delay(s.started ? 0.35 : 0)), removal: .opacity.animation(Motion.fade)))
            }
        }.zIndex(1).allowsHitTesting(false).animation(Motion.fade, value: s.buffering || s.checking)
    }
}

/// The upper middle: an answer to every key, and an explanation when a wait gets long.
private struct PlayReplies: View {
    let s: Session, act: PlayerWindow, room: PlayRoom
    @Environment(\.accessibilityReduceMotion) private var still
    private var short: Bool { s.started && s.tooSlow }
    private var canKeep: Bool { short && Kept.shared.file(s.item) == nil && Kept.shared.progress[s.item.id] == nil }
    var body: some View {
        ZStack(alignment: .top) {
            Color.clear.allowsHitTesting(false)
            if s.dressed { PlayReply(s: s, small: room.small) }
            if s.late, s.calm, !s.replying {
                HStack(spacing: 14) {
                    Text(short ? "Your internet is a little slow for this video." : "Google Drive is taking longer than usual.").font(Look.name).fixedSize(horizontal: false, vertical: true)
                    if canKeep { Button("Keep on This Mac\(s.saveTime.map { " (\($0))" } ?? "")") { keepIt(s, act) }.buttonStyle(PlayMain(low: true)).fixedSize() }
                }.padding(.horizontal, 20).padding(.vertical, 9).frame(minHeight: 40).playGlass(.rect(cornerRadius: 20)).transition(still ? .opacity : .offset(y: -10).combined(with: .opacity))
            }
        }.padding(.top, room.short ? 34 : 48).padding(.horizontal, room.edge).animation(Motion.or(still, Motion.panel), value: s.late && s.calm && !s.replying)
    }
}

/// The answer to a key. It is there in the same frame and grows the last little bit; it leaves softly. On a dark plate, not on glass:
/// glass is for what can be pressed, and shaping it anew for every word took longer than a frame.
private struct PlayReply: View {
    let s: Session, small: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let r = s.reply, on = s.replying, leave = Animation.easeOut(duration: 0.25)
        HStack(spacing: 10) {
            if let n = r.symbol { Image(systemName: n, variableValue: r.level).modifier(JumpTurn(s: n.hasPrefix("go") ? s : nil, forward: n == "goforward")) }
            if let v = r.level { ProgressBar(value: v).frame(width: 110).animation(on ? Motion.press : nil, value: v) }
            if !r.text.isEmpty { Text(r.text).monospacedDigit() }
        }
        .font(small ? Look.name.weight(.semibold) : Look.heading).padding(.horizontal, 20).frame(minHeight: small ? 36 : 48)
        .background { Capsule().fill(.black.opacity(0.62)).strokeBorder(.white.opacity(0.14)) }
        .transaction { $0.animation = nil }                // words and plate are there at once, also when they differ from the last ones
        .scaleEffect(on || still ? 1 : 0.94).animation(on ? Motion.press : leave, value: on)
        // Not quite clear when it is away: what is fully clear is thrown away and would have to be drawn again for the next key.
        .opacity(on ? 1 : 0.001).animation(on ? nil : leave, value: on)
        .allowsHitTesting(false).accessibilityHidden(!on)
    }
}

/// What takes over the window: a problem in plain words, or what to watch next. The last picture stays behind it, darker.
private struct PlayCentre: View {
    let s: Session, act: PlayerWindow, room: PlayRoom
    @Environment(\.accessibilityReduceMotion) private var still
    /// Rises a little into place, and only fades when it goes.
    private var come: AnyTransition { still ? .opacity : .asymmetric(insertion: .offset(y: 16).combined(with: .opacity), removal: .opacity) }
    var body: some View {
        ZStack {
            if !s.calm { Color.black.opacity(0.66).allowsHitTesting(false).transition(.opacity) }
            if let e = s.error, !s.checking { PlayProblem(s: s, act: act, text: e, room: room).transition(come) }
            else if s.ended { EndCard(s: s, act: act, room: room).transition(come) }
        }.animation(Motion.or(still, Motion.panel), value: s.calm)
    }
}

private struct PlayProblem: View {
    let s: Session, act: PlayerWindow, text: String, room: PlayRoom
    var body: some View {
        VStack(spacing: room.short ? 12 : 18) {
            Image(systemName: s.trying ? "wifi.exclamationmark" : "exclamationmark.circle").font(.system(size: room.short ? 28 : 44, weight: .light)).foregroundStyle(.white.opacity(0.8)).accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(text).font(room.short ? Look.name.weight(.semibold) : Look.heading)
                if s.trying { Text("Your place is saved. The video carries on by itself.").font(Look.name).foregroundStyle(.white.opacity(0.8)) }
            }.fixedSize(horizontal: false, vertical: true)
            if s.trying { PlayLine().frame(width: 180, height: 3).background(.white.opacity(0.2), in: .capsule) }
            Button(s.gone ? "Close" : s.trying ? "Try Now" : "Try Again") { if s.gone { act.close() } else { act.retry() } }.buttonStyle(PlayMain()).keyboardShortcut(.defaultAction)
        }.multilineTextAlignment(.center).frame(maxWidth: 460).padding(room.edge)
    }
}

private struct EndCard: View {
    let s: Session, act: PlayerWindow, room: PlayRoom
    @State private var picture: CGImage?
    var body: some View {
        let beside = room.size.width >= 760, row = beside ? AnyLayout(HStackLayout(spacing: Look.section * 0.75)) : AnyLayout(VStackLayout(spacing: Look.gap * 0.75))
        row {
            if let n = s.next {
                if !room.short || beside { cover(n).frame(width: min(480, room.size.width * (beside ? 0.42 : 0.72))) }
                let name = PlayName(n)
                words(name.title, name.over, over: s.countdown.map { $0 == 1 ? "Plays in 1 second" : "Plays in \($0) seconds" } ?? "Up Next", beside: beside) {
                    Button { act.go(n) } label: { Label("Play Next", systemImage: "play.fill") }.buttonStyle(PlayMain()).keyboardShortcut(.defaultAction)
                    if s.countdown != nil { Button("Not Now") { s.countdown = nil }.buttonStyle(PlayMain(first: false)) } else { Button("Watch Again") { act.toggle() }.buttonStyle(PlayMain(first: false)) }
                }
            } else {
                words(PlayName(s.item).title, nil, over: "The End", beside: false) {
                    Button { act.toggle() } label: { Label("Watch Again", systemImage: "arrow.counterclockwise") }.buttonStyle(PlayMain())
                    Button("Close") { act.close() }.buttonStyle(PlayMain(first: false))
                }
            }
        }.padding(room.edge).task(id: s.next?.id) {
            guard let n = s.next else { return }
            picture = PlayerCover.quick(n, at: 0); if let m = await PlayerCover.fine(n, at: 0) { picture = m }
        }
    }
    private func cover(_ n: Item) -> some View {
        Button { act.go(n) } label: {
            Rectangle().fill(Tint.plate(n)).aspectRatio(16 / 9, contentMode: .fit)
                .overlay { if let picture, !Model.shared.picturesHidden { Image(decorative: picture, scale: 1).resizable().interpolation(.high).scaledToFill() } }
                .clipShape(.rect(cornerRadius: Look.radius)).overlay { RoundedRectangle(cornerRadius: Look.radius).strokeBorder(.white.opacity(0.18)) }
                .shadow(color: .black.opacity(0.5), radius: 24, y: 10).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityHidden(true)
    }
    private func words(_ title: String, _ detail: String?, over: String, beside: Bool, @ViewBuilder _ buttons: () -> some View) -> some View {
        VStack(alignment: beside ? .leading : .center, spacing: 4) {
            Text(over).font(Look.name).foregroundStyle(.white.opacity(0.8)).monospacedDigit().contentTransition(.numericText(countsDown: true)).animation(Motion.select, value: over)
            Text(title).font(room.small || room.short ? Look.heading : Look.title).lineLimit(3).minimumScaleFactor(0.7)
            if let detail { Text(detail).font(Look.name).foregroundStyle(.white.opacity(0.8)) }
            HStack(spacing: 12) { buttons() }.fixedSize().padding(.top, room.short ? 10 : 18)
        }.multilineTextAlignment(beside ? .leading : .center).frame(maxWidth: 420, alignment: beside ? .leading : .center)
    }
}

private struct PlayChoice: View {
    let name: String, on: Bool, pick: () -> Void
    init(_ n: String, _ o: Bool, _ p: @escaping () -> Void) { name = n; on = o; pick = p }
    var body: some View { Button(action: pick) { if on { Label(name, systemImage: "checkmark") } else { Text(name) } } }
}
private struct SubtitleChoices: View {
    let s: Session, act: PlayerWindow
    var body: some View {
        if s.subs.isEmpty { Text("No subtitles in this video") } else {
            PlayChoice("Off", s.curSub < 0) { act.pickSub(-1) }
            ForEach(s.subs) { t in PlayChoice(t.name, t.id == s.curSub) { act.pickSub(t.id) } }
        }
    }
}
private struct SoundChoices: View {
    let s: Session, act: PlayerWindow
    var body: some View { ForEach(s.audio) { t in PlayChoice(t.name, t.id == s.curAudio) { act.pickAudio(t) } } }
}
private struct SpeedChoices: View {
    let s: Session, act: PlayerWindow
    var body: some View { ForEach([0.5, 0.75, 1, 1.25, 1.5, 2] as [Float], id: \.self) { r in PlayChoice(r == 1 ? "Normal" : "\(r.formatted())×", r == s.rate) { act.setRate(r) } } }
}

/// The "More" menu and the right-click menu. `all` adds what the window itself shows when there is room.
private struct PlayMenu: View {
    let s: Session, act: PlayerWindow, all: Bool
    var body: some View {
        if all {
            Menu("Speed") { SpeedChoices(s: s, act: act) }
            if !s.subs.isEmpty { Menu("Subtitles") { SubtitleChoices(s: s, act: act) } }
            if s.audio.count > 1 { Menu("Sound") { SoundChoices(s: s, act: act) } }
            if let n = s.next { Button("Next: \(n.title)") { act.go(n) } }
            if let p = s.previous { Button("Previous: \(p.title)") { act.go(p) } }
            Divider()
        }
        PlayChoice("Fill the Window", s.filled) { act.fill() }
        PlayChoice("Keep on Top", s.onTop) { act.pin() }
        Divider()
        Button("Show Its Folder") { let i = s.item; act.close(); Model.shared.reveal(i) }
        Button("Open in VLC") { let i = s.item; act.close(); openInVLC(i) }
        if Kept.shared.file(s.item) == nil, Kept.shared.progress[s.item.id] == nil { Button("Keep on This Mac (\(s.item.sizeText))") { keepIt(s, act) } }
    }
}
@MainActor private func keepIt(_ s: Session, _ act: PlayerWindow) { let i = s.item; act.close(); Kept.shared.keep(i) }
