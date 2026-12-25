import SwiftUI

/// The player's position line. Pointing at it shows the scene at that moment; the video only jumps when the
/// mouse is let go, because every jump is a new request to Google Drive.
struct Timeline: View {
    static let height: CGFloat = 28            // the part that answers the mouse; the line itself is much finer
    let s: Session
    let act: PlayerWindow
    let room: CGSize                           // the window, so the picture is as large as fits above the line
    @State private var point: CGFloat?
    @GestureState private var held = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        GeometryReader { g in
            let w = max(1, g.size.width), len = max(1, s.length), on = point != nil || s.scrub != nil
            TimelineTrack(s: s, width: w, thick: on, point: s.scrub == nil ? point : nil)
                .overlay(alignment: .topLeading) {
                    if on, s.length > 1 {
                        let x = s.scrub.map { CGFloat($0 / len) * w } ?? point ?? 0
                        TimelinePeek(picture: s.scene(Double(x / w) * len), time: Double(x / w) * len, x: x, width: w, widest: min(340, w * 0.5), tallest: min(300, room.height - 130)).frame(width: w, alignment: .leading)
                            .transition(still ? .opacity : .modifier(active: PeekGrow(at: x / w, on: false), identity: PeekGrow(at: x / w, on: true)))
                    }
                }
                .contentShape(.rect)
                .onContinuousHover { if case .active(let p) = $0 { point = min(w, max(0, p.x)); act.moved() } else { point = nil } }
                .gesture(DragGesture(minimumDistance: 0).updating($held) { _, on, _ in on = true }.onChanged { s.scrub = Double(min(w, max(0, $0.location.x)) / w) * len }.onEnded { e in
                    if let x = s.scrub { act.seek(x, seen: true); s.scrub = nil }
                    // Let go somewhere else: no message says that the pointer left, so the scene and the controls would stay.
                    if !CGRect(origin: .zero, size: g.size).contains(e.location) { point = nil; s.overBar = false }
                })
                // A drag that is taken away (the video ends, the window goes) has no end of its own. It jumps nowhere.
                .onChange(of: held) { if !held { s.scrub = nil } }
                .animation(Motion.hover, value: on)
                .onChange(of: on) { s.pointing = on }.onDisappear { s.pointing = false }
                .task(id: s.scrub.map { CGFloat($0 / len) * w } ?? point) {
                    guard let x = s.scrub.map({ CGFloat($0 / len) * w }) ?? point else { return }
                    try? await Task.sleep(for: .milliseconds(180)); if !Task.isCancelled { act.aim(Double(x / w) * len) }
                }
        }
        .frame(height: Self.height).disabled(!s.started || s.length < 1)
        .accessibilityElement().accessibilityLabel("Position").accessibilityValue(clock(Double(s.second))).accessibilityAdjustableAction { act.jump($0 == .increment ? 10 : -10) }
    }
}

/// On its own, because it is the only part that moves while a video plays.
private struct TimelineTrack: View {
    let s: Session, width: CGFloat, thick: Bool, point: CGFloat?
    var body: some View {
        let now = width * min(1, max(0, s.scrub.map { $0 / max(1, s.length) } ?? s.spot))
        ZStack(alignment: .leading) {
            ZStack(alignment: .leading) {
                Color.black.opacity(0.25)
                Color.white.opacity(0.3)
                Color.white.opacity(0.28).frame(width: width * s.loaded)
                if let point { Color.white.opacity(0.25).frame(width: point) }
                // Fainter while the video opens, so the light running along the line can be seen over it.
                Color.white.opacity(s.started ? 1 : 0.45).frame(width: now)
            }
            // The line grows softly; what it says is always exact, also when it comes back after a while out of sight.
            .animation(nil, value: now).animation(nil, value: point).animation(nil, value: s.loaded)
            .frame(height: thick ? 10 : 4).clipShape(.capsule)
            if thick { Capsule().fill(.white).frame(width: 6, height: 22).shadow(color: .black.opacity(0.45), radius: 3).transition(.scale(scale: 0.4).combined(with: .opacity)).offset(x: min(width - 6, max(0, now - 3))).animation(nil, value: now) }
        }.frame(maxHeight: .infinity)
    }
}

/// The scene comes up out of the line at the pointer and goes back into it.
private struct PeekGrow: ViewModifier {
    let at: CGFloat, on: Bool
    func body(content: Content) -> some View { content.scaleEffect(on ? 1 : 0.9, anchor: .init(x: at, y: 1)).opacity(on ? 1 : 0) }
}

/// A picture that fades into the next one. The render server does it, so moving along the line costs only the move.
private struct Scene: NSViewRepresentable {
    let picture: CGImage
    final class Spot: NSView { override func hitTest(_ p: NSPoint) -> NSView? { nil } }
    func makeNSView(context: Context) -> Spot { let v = Spot(); v.wantsLayer = true; v.layer?.contentsGravity = .resizeAspectFill; v.layer?.minificationFilter = .trilinear; v.layer?.contents = picture; return v }
    func updateNSView(_ v: Spot, context: Context) {
        guard let l = v.layer, l.contents as! CGImage? !== picture else { return }
        l.contents = picture; let t = CATransition(); t.type = .fade; t.duration = 0.12; l.add(t, forKey: "scene")
    }
}

/// The scene under the pointer, with its time.
private struct TimelinePeek: View {
    let picture: CGImage?, time: Double, x: CGFloat, width: CGFloat, widest: CGFloat, tallest: CGFloat
    var body: some View {
        let shape = picture.map { CGFloat($0.width) / CGFloat(max(1, $0.height)) } ?? 1.78, high = max(40, min(tallest, widest / shape)), wide = picture == nil ? 90 : max(84, high * shape)
        ZStack(alignment: .bottom) {
            if let picture {
                Scene(picture: picture).accessibilityHidden(true).frame(width: high * shape, height: high).clipShape(.rect(cornerRadius: Look.radius))
                    .overlay { RoundedRectangle(cornerRadius: Look.radius).strokeBorder(.white.opacity(0.35)) }.shadow(color: .black.opacity(0.5), radius: 18, y: 6)
            }
            Text(clock(time)).font(Look.name.weight(.semibold).monospacedDigit()).padding(.horizontal, 10).padding(.vertical, 4).background(.black.opacity(0.72), in: .capsule).padding(.bottom, picture == nil ? 0 : 8)
        }
        .frame(width: wide, height: 0, alignment: .bottom).offset(x: min(max(0, x - wide / 2), width - wide), y: -8).allowsHitTesting(false)
    }
}
