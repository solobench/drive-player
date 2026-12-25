import SwiftUI
import AppKit
import Accelerate

/// A file's picture, or a calm tinted plate while it loads and when there is none.
struct Picture: View {
    let item: Item; var fills = false; var small = false
    @State private var image: NSImage?
    @State private var missing = false
    private struct Key: Equatable { let id: String, version: Int }
    var body: some View {
        // Looking in the cache here puts a picture seen before in the very first frame.
        let hidden = Model.shared.picturesHidden, shown = hidden ? nil : image ?? Pictures.shared.cached(item)
        let plate = Tint.plate(item).overlay {
            // A better picture for the same file melts into the old one.
            if let shown { Still(image: shown, crop: fills).id(ObjectIdentifier(shown)).transition(.opacity) }
            else if hidden || missing { Blank(item: item, fills: fills, small: small).transition(.opacity) }
        }
        SwiftUI.Group { if fills { plate } else { plate.aspectRatio(16 / 9, contentMode: .fit) } }
            .clipped()
            .task(id: Key(id: item.id, version: item.picture)) {
                // A card that is scrolled past in a blink starts nothing: the first wait is for the eye, the second for the schedulers.
                let late = Pictures.shared.cached(item) == nil; if late { try? await Task.sleep(for: .milliseconds(40)) }
                guard !Task.isCancelled else { return }
                let i = await Pictures.shared.load(item); if Task.isCancelled { return }
                // On a page that stands still the picture fades in over its plate, where a cut would be a flash. On one that moves it
                // is simply there: fading every one costs frames.
                withAnimation(late && !Lift.scrolling ? Look.quick : nil) { image = i; missing = i == nil }
                try? await Task.sleep(for: .milliseconds(150)); guard !Task.isCancelled else { return }
                if i == nil { Pictures.shared.appeared(item) }; Stories.shared.appeared(item)
            }
            // The cache keeps what was seen; letting go of it here keeps a long scroll from holding every picture in memory.
            .onDisappear { image = nil; Pictures.shared.disappeared(item); Stories.shared.disappeared(item) }
    }
}

/// Wide pictures fill the space. Upright and square ones are shown whole, over a blurred copy of `behind`.
struct Still: View {
    let image: NSImage; var crop = false; var behind: NSImage?
    var body: some View {
        if crop || image.size.width > image.size.height * 1.3 { Image(nsImage: image).resizable().scaledToFill() }
        else { Image(nsImage: Backdrop.of(behind ?? image)).resizable().overlay { Image(nsImage: image).resizable().scaledToFit() } }
    }
}

/// The blur is a small picture made once, so scrolling never pays for a live blur.
@MainActor enum Backdrop {
    /// Each blur hangs on its own picture and goes when the picture goes.
    private static var mark: UInt8 = 0
    static func of(_ i: NSImage) -> NSImage {
        if let b = objc_getAssociatedObject(i, &mark) as? NSImage { return b }
        guard let c = i.cgImage(forProposedRect: nil, context: nil, hints: nil), let b = blurred(c) else { return i }
        let n = NSImage(cgImage: b, size: .zero); objc_setAssociatedObject(i, &mark, n, .OBJC_ASSOCIATION_RETAIN); return n
    }
    private static func blurred(_ c: CGImage) -> CGImage? {
        let w = 96, h = 54
        guard let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let data = g.data else { return nil }
        let s = max(CGFloat(w) / CGFloat(c.width), CGFloat(h) / CGFloat(c.height)), size = CGSize(width: CGFloat(c.width) * s, height: CGFloat(c.height) * s)
        g.draw(c, in: CGRect(x: (CGFloat(w) - size.width) / 2, y: (CGFloat(h) - size.height) / 2, width: size.width, height: size.height))
        g.setFillColor(gray: 0, alpha: 0.2); g.fill(CGRect(x: 0, y: 0, width: w, height: h))
        var from = vImage_Buffer(data: data, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
        let spare = UnsafeMutableRawPointer.allocate(byteCount: w * h * 4, alignment: 16); defer { spare.deallocate() }
        var to = vImage_Buffer(data: spare, height: from.height, width: from.width, rowBytes: w * 4)
        vImageTentConvolve_ARGB8888(&from, &to, nil, 0, 0, 25, 25, nil, vImage_Flags(kvImageEdgeExtend))
        vImageTentConvolve_ARGB8888(&to, &from, nil, 0, 0, 25, 25, nil, vImage_Flags(kvImageEdgeExtend))
        return g.makeImage()
    }
}

/// What stands in for a missing picture: a video's title set on its tinted plate like a book cover, or a symbol for other files.
private struct Blank: View {
    let item: Item, fills: Bool, small: Bool
    private var icon: String { switch item.kind { case .video: "film"; case .audio: "music.note"; case .picture: "photo"; case .other: item.file.lowercased().hasSuffix(".pdf") ? "doc.richtext" : "doc" } }
    var body: some View {
        if small || item.kind != .video { Image(systemName: item.lost ? "exclamationmark.triangle" : icon).font(small ? .caption : .title).foregroundStyle(.tertiary) }
        else if !fills {
            let ink = Tint.ink(item)
            VStack(spacing: 10) {
                Image(systemName: item.lost ? "exclamationmark.triangle" : "film").font(.callout).foregroundStyle(ink.opacity(0.55))
                Text(item.title).font(Look.heading).foregroundStyle(ink).minimumScaleFactor(0.6).lineLimit(3).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 26).padding(.vertical, 20).frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { RoundedRectangle(cornerRadius: Look.radius - 6).strokeBorder(ink.opacity(0.3), lineWidth: 1).padding(9) }
            .accessibilityHidden(true)
        }
    }
}

/// How far into the video the owner is, on a soft shade so it reads on any picture, white or black.
private struct WatchBar: View {
    let value: Double
    var body: some View {
        Capsule().fill(.white.opacity(0.3)).frame(height: 4)
            .overlay(alignment: .leading) { Capsule().fill(.white).scaleEffect(x: max(0.03, value), anchor: .leading) }
            .padding(.horizontal, 12).padding(.bottom, 10).padding(.top, 26).frame(maxWidth: .infinity)
            .background(alignment: .bottom) { LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom).allowsHitTesting(false) }
    }
}

/// A small mark on a video that has been watched to the end.
private struct SeenMark: View {
    var body: some View {
        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).frame(width: 24, height: 24)
            .background(.black.opacity(0.5), in: .circle).padding(10).help("Watched").accessibilityLabel("Watched")
    }
}

/// Whether the pointer lifts a card. Only one card in the app is ever up: a card that never hears the pointer leave sinks when
/// the next one rises. A page scrolling under a resting pointer lifts nothing until it stands still.
@MainActor @Observable final class Lift {
    private(set) var on = false
    private static weak var under: Lift?
    private static var scrolled = ContinuousClock.now - .seconds(1), waiting: Task<Void, Never>?
    private static let rest = Duration.milliseconds(120)
    private static let ear = NotificationCenter.default.addObserver(forName: NSScrollView.didLiveScrollNotification, object: nil, queue: nil) { _ in MainActor.assumeIsolated { scrolled = .now } }
    /// The page moved a moment ago.
    static var scrolling: Bool { _ = ear; return .now - scrolled <= rest }
    func set(_ inside: Bool) {
        if Self.under === self || inside { Self.waiting?.cancel(); if Self.under !== self { Self.under?.on = false }; Self.under = inside ? self : nil }
        guard inside else { if on { on = false }; return }
        guard Self.scrolling else { on = true; return }
        Self.waiting = Task { [weak self] in
            while !Task.isCancelled, Self.scrolling { try? await Task.sleep(for: Self.rest - (.now - Self.scrolled) + .milliseconds(1)) }
            if !Task.isCancelled { self?.on = true }
        }
    }
}

/// The slight push in while the button is down. The state lets go by itself, also when the press turns into something else.
struct Press: ViewModifier {
    @GestureState private var down = false
    @Environment(\.accessibilityReduceMotion) private var calm
    func body(content: Content) -> some View {
        content.scaleEffect(down && !calm ? 0.975 : 1).opacity(down && calm ? 0.8 : 1).animation(Look.quick, value: down)
            .simultaneousGesture(DragGesture(minimumDistance: 0).updating($down) { v, s, _ in s = hypot(v.translation.width, v.translation.height) < 8 })
    }
}

/// A video's picture with everything that sits on it. While the pointer is away it holds no state but whether it is lifted.
struct Thumb: View {
    let item: Item; var selected = false
    @State private var lift = Lift()
    @Environment(\.accessibilityReduceMotion) private var calm
    var body: some View {
        let up = lift.on, pop = calm ? AnyTransition.opacity : .scale(scale: 0.6).combined(with: .opacity)
        Picture(item: item)
            .overlay(alignment: .bottom) { ZStack { if item.inProgress { WatchBar(value: item.progress).transition(.opacity) } }.animation(Look.quick, value: item.inProgress) }
            .overlay(alignment: .topLeading) { ZStack { if item.user.finished { SeenMark().transition(pop) } }.animation(Look.quick, value: item.user.finished) }
            .overlay { if up { HoverLayer(item: item).transition(.opacity) } }
            .clipShape(.rect(cornerRadius: Look.radius))
            .overlay { RoundedRectangle(cornerRadius: Look.radius).strokeBorder(Look.hairline, lineWidth: 1).allowsHitTesting(false) }
            .overlay { if up { RoundedRectangle(cornerRadius: Look.radius).strokeBorder(Color.primary.opacity(0.3), lineWidth: 1).allowsHitTesting(false).transition(.opacity) } }
            .background { Shadow(image: Shadow.rest) }
            .background { if up { Shadow(image: Shadow.lifted).transition(.opacity) } }
            // The ring is there in the frame of the click; only the one left behind fades.
            .overlay { ZStack { if selected { RoundedRectangle(cornerRadius: Look.radius + 4).strokeBorder(Color.accentColor, lineWidth: 3).padding(-4).allowsHitTesting(false).transition(.asymmetric(insertion: .identity, removal: .opacity)) } }.animation(Look.quick, value: selected) }
            .scaleEffect(up && !calm ? Look.lift : 1)
            .animation(Look.quick, value: up)
            .onHover { lift.set($0) }
            .onDisappear { lift.set(false) }
    }
}

/// What appears while the pointer is on a card. It is a view of its own, so moving the pointer redraws it and nothing else.
private struct HoverLayer: View {
    let item: Item
    @State private var pointer = Pointer()
    @State private var scrubbing = false
    @State private var ready = false
    @Environment(\.accessibilityReduceMotion) private var calm
    @AppStorage("hoverPreview") private var wantsPreview = true
    private var allowed: Bool { wantsPreview && item.kind == .video && !Model.shared.picturesHidden && !PlayerWindow.isOpen }
    var body: some View {
        GeometryReader { g in
            ZStack {
                if scrubbing, !Model.shared.watching { HoverPreview(item: item, pointer: pointer).transition(.opacity) }
                if ready { controls.transition(calm ? .opacity : .scale(scale: 0.85).combined(with: .opacity)) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
            .onContinuousHover { if case .active(let at) = $0 { pointer.move(to: at.x / max(1, g.size.width)) } }
        }
        .task { await settle() }
    }
    /// The card lifts at once; the buttons, whose glass is slow to make, and the preview wait until the pointer stays, so sweeping
    /// across the page pays for neither.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(70)); guard !Task.isCancelled else { return }
        let made = Frames.shared.has(item, pointer.slot) || Story.isDone(item)
        withAnimation(Look.quick) { ready = true }
        // At least one frame apart, so the glass and the first picture never share one.
        try? await Task.sleep(for: .milliseconds(made ? 16 : 130)); if !Task.isCancelled, allowed { withAnimation(Look.quick) { scrubbing = true } }
    }
    private var controls: some View {
        ZStack {
            if item.plays { button("play.fill", "Play \(item.title)", 52, 20) { PlayerWindow.play(item) } }
            if item.kind == .video { button(item.user.favourite ? "heart.fill" : "heart", item.user.favourite ? "Remove from Favourites" : "Add to Favourites", 34, 14) { Model.shared.change(item, "Favourite") { $0.favourite.toggle() } }.padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing) }
        }
    }
    private func button(_ icon: String, _ says: String, _ size: CGFloat, _ glyph: CGFloat, _ go: @escaping () -> Void) -> some View {
        Button(action: go) { Image(systemName: icon).contentTransition(.symbolEffect(.replace)).font(.system(size: glyph, weight: .semibold)).foregroundStyle(.white).frame(width: size, height: size).contentShape(.circle) }
            .buttonStyle(.plain).background(.black.opacity(0.3), in: .circle).glassEffect(.regular.interactive(), in: .circle).environment(\.colorScheme, .dark).animation(Look.quick, value: icon).help(says).accessibilityLabel(says)
    }
}

/// A shadow drawn once and stretched, so a page of cards has soft shadows without blurring any of them.
struct Shadow: View {
    let image: NSImage
    private static let room: CGFloat = 24
    static let rest = make(blur: 7, drop: 2, dark: 0.22), lifted = make(blur: 18, drop: 8, dark: 0.38)
    var body: some View {
        let cap = Self.room + Look.radius + 2
        Image(nsImage: image).resizable(capInsets: .init(top: cap, leading: cap, bottom: cap, trailing: cap)).padding(-Self.room).allowsHitTesting(false)
    }
    private static func make(blur: CGFloat, drop: CGFloat, dark: CGFloat) -> NSImage {
        let side = (room + Look.radius + 2) * 2 + 2
        return NSImage(size: .init(width: side, height: side), flipped: false) { all in
            let s = NSShadow(); s.shadowBlurRadius = blur; s.shadowOffset = .init(width: 0, height: -drop); s.shadowColor = .black.withAlphaComponent(dark); s.set()
            NSColor.black.setFill(); NSBezierPath(roundedRect: all.insetBy(dx: room + 0.5, dy: room + 0.5), xRadius: Look.radius, yRadius: Look.radius).fill(); return true
        }
    }
}

struct Card: View {
    let item: Item; let selected: Bool
    @Environment(\.found) private var found
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Thumb(item: item, selected: selected)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if Model.shared.isNew(item) { Circle().fill(Color.accentColor).frame(width: 7, height: 7).help("New").accessibilityLabel("New") }
                    Text(Found.mark(item.title, found)).font(Look.name).lineLimit(2).multilineTextAlignment(.leading)
                }
                CardLine(item: item)
            }.padding(.horizontal, 2)
        }
        .contentShape(.rect)
        .gesture(TapGesture().onEnded {
            // Checking the click count keeps a single click instant and still catches the double click.
            Model.shared.selection = item.id
            if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { PlayerWindow.play(item) }
        })
        .modifier(Press())
        .contextMenu { ItemMenu(item: item) }.help(item.file)
        .accessibilityElement(children: .combine).accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton).accessibilityAction { PlayerWindow.play(item) }
    }
}

/// The one grey line under a name. It is a view of its own so a download's progress redraws this and not the card.
private struct CardLine: View {
    let item: Item
    @Environment(\.inSearch) private var inSearch
    private var words: String {
        if inSearch { return item.folder.isEmpty ? "My Drive" : item.folder.replacingOccurrences(of: "/", with: " › ") }
        let time = item.inProgress ? spoken(max(60, item.info.duration - item.user.position)) + " left" : spoken(item.info.duration)
        // An episode number already in the name is not said twice. The blank keeps the line's height, so nothing moves when the length arrives.
        let parts = [item.detail.flatMap { item.title.contains($0) ? nil : $0 }, time.isEmpty ? nil : time].compactMap { $0 }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }
    private func spoken(_ s: Double) -> String {
        let s = Int(s), h = s / 3600, m = s / 60 % 60
        return s <= 0 ? "" : s < 60 ? "\(s) sec" : h == 0 ? "\(m) min" : m == 0 ? "\(h) hr" : "\(h) hr \(m) min"
    }
    var body: some View {
        HStack(spacing: 5) {
            Text(words).lineLimit(1)
            if item.user.favourite { Image(systemName: "heart.fill").help("Favourite").accessibilityLabel("Favourite").transition(.opacity) }
            if let p = Kept.shared.progress[item.id] { ProgressView(value: p).progressViewStyle(.circular).controlSize(.mini).help("Saving to this Mac"); Text("\(Int(p * 100))%").monospacedDigit() }
            else if Kept.shared.isReady(item) { Image(systemName: "arrow.down.circle.fill").help("Kept on this Mac").accessibilityLabel("Kept on this Mac") }
        }.font(Look.small).imageScale(.small).foregroundStyle(.secondary).animation(Look.quick, value: item.user.favourite)
    }
}
