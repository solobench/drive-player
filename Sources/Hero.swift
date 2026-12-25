import SwiftUI
import Accelerate
import os

/// Which large picture is in front. A thing of its own, so turning to another redraws the picture and its glow and not the page.
@MainActor @Observable final class HeroFront { var at = 0 }

/// The top of the first page: what the owner was watching, then the newest, one large picture at a time.
/// It turns only when the owner turns it, with the fingers, the arrows, the dots or the keys.
struct Hero: View {
    let items: [Item], size: CGSize, front: HeroFront
    let model = Model.shared
    /// Which picture was asked for. A second click half way counts from there, not from the picture passing by.
    @MainActor private final class Aim { var n: Int?; let glider = Glider() }
    @State private var aim = Aim()
    @State private var position = ScrollPosition(edge: .leading)
    @State private var moving = false
    @State private var hover = false
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var still
    private var at: Int { min(front.at, max(0, items.count - 1)) }
    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) { ForEach(items) { HeroPage(item: $0, size: size).transition(.asymmetric(insertion: .identity, removal: .opacity)) } }
                // A video that was just watched lies at the front at once, and the one before it slides away from over it.
                .animation(Motion.or(still, Motion.page), value: items.map(\.id)).background { GliderHook(glider: aim.glider) }
        }
        .scrollIndicators(.never).scrollTargetBehavior(.paging).scrollPosition($position).scrollDisabled(items.count < 2).opacity(dim ? 0 : 1).background(Color(white: 0.1))
        // Only a real turn of the page counts. While the window or the sidebar changes size the row stands between two pages for a moment.
        .onScrollPhaseChange { moving = $1 != .idle; if $1 == .tracking || $1 == .interacting { aim.glider.stop(); aim.n = nil } }
        .onScrollGeometryChange(for: Int.self) { Int((($0.contentOffset.x + $0.contentInsets.leading) / max(1, size.width)).rounded()) } action: { if moving, aim.n == nil { front.at = min(items.count - 1, max(0, $1)) } }
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .bottom) { if items.count > 1 { dots.padding(.bottom, 14) } }
        .overlay(alignment: .leading) { if hover, at > 0 { RowArrow(back: true) { go((aim.n ?? at) - 1) }.padding(.leading, 12) } }
        .overlay(alignment: .trailing) { if hover, at < items.count - 1 { RowArrow(back: false) { go((aim.n ?? at) + 1) }.padding(.trailing, 12) } }
        .onHover { hover = $0 }.animation(Motion.or(still, Motion.hover), value: hover).animation(Motion.or(still, Motion.hover), value: at)
        .onChange(of: size.width) { stay() }
        .onChange(of: items.map(\.id)) { old, new in changed(old, new) }
        .onChange(of: HomeKeys.shared.hero) { _, n in if let n { go(n); HomeKeys.shared.hero = nil } }
        .task(id: items.indices.contains(at) ? items[at].id : "") {
            guard items.indices.contains(at) else { return }
            // Resume is the likeliest click on this page, so the start of the video is fetched before it is asked for.
            if items[at].inProgress { Warm.shared.selected(items[at]) }
            // Its neighbours are painted while nothing else is going on, so paging never shows an empty picture.
            try? await Task.sleep(for: .milliseconds(600))
            for n in [at + 1, at - 1] where items.indices.contains(n) && !Task.isCancelled && !model.picturesHidden { _ = await HeroArt.load(items[n]) }
        }
    }
    /// The dots and the glow answer at once; the pictures follow.
    private func go(_ n: Int) {
        guard items.indices.contains(n) else { return }; front.at = n
        aim.n = n; aim.glider.go(CGFloat(n) * size.width, still: still)
        if still { dim = true; Task { withAnimation(Motion.fade) { dim = false } } }
    }
    private func stay() { aim.n = nil; position.scrollTo(x: CGFloat(at) * size.width); aim.glider.settle(CGFloat(at) * size.width) }
    /// The first place shows whatever is first now. An owner who had turned to another picture keeps it.
    private func changed(_ old: [String], _ new: [String]) {
        aim.glider.stop(); aim.n = nil; guard at > 0 || front.at > 0 else { return }
        front.at = old.indices.contains(front.at) ? new.firstIndex(of: old[front.at]) ?? 0 : 0; stay()
    }

    private var dots: some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { n in
                Circle().fill(.white).opacity(n == at ? 1 : 0.4).frame(width: 7, height: 7).padding(.horizontal, 5).padding(.vertical, 8).contentShape(.rect).onTapGesture { go(n) }
            }
        }
        .animation(Motion.or(still, Motion.select), value: at)
        .padding(.horizontal, 6).background(.black.opacity(0.28), in: .capsule)
        .accessibilityElement().accessibilityLabel("Featured videos").accessibilityValue("\(at + 1) of \(items.count)")
        .accessibilityAdjustableAction { go(min(items.count - 1, max(0, at + ($0 == .increment ? 1 : -1)))) }
    }
}

/// One video across the whole width. White words on a picture darkened just as much as that picture needs.
private struct HeroPage: View {
    let item: Item, size: CGSize
    @State private var art: HeroArt?
    @State private var missing = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let hidden = Model.shared.picturesHidden, art = hidden ? nil : art ?? HeroArt.cached(item), plate = hidden || missing && art == nil
        ZStack(alignment: .bottomLeading) {
            if plate { Tint.plate(item) } else { Color(white: 0.1) }
            if let art {
                Image(decorative: art.image, scale: 1).resizable().scaledToFill().frame(width: size.width, height: size.height).clipped().id(ObjectIdentifier(art)).transition(.opacity).modifier(Leaving(size.width, 0.6))
                scrim(art.shade)
            }
            SwiftUI.Group { if plate { words(Tint.ink(item)) } else { words(.white).environment(\.colorScheme, .dark) } }.modifier(Leaving(size.width, 2.2))
        }
        .frame(width: size.width, height: size.height).clipped().contentShape(.rect)
        .gesture(TapGesture().onEnded { Model.shared.selection = item.id; if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { PlayerWindow.play(item) } })
        .contextMenu { ItemMenu(item: item) }
        .accessibilityElement(children: .contain).accessibilityLabel(item.title)
        .task(id: "\(item.picture)\(hidden)") {
            if hidden { self.art = nil; return }
            if let a = HeroArt.cached(item) { self.art = a; if a.final { return } }
            for await a in HeroArt.steps(item) { withAnimation(self.art == nil ? nil : Motion.or(still, Motion.panel)) { self.art = a } }
            if !Task.isCancelled { missing = self.art == nil }
            // A video without a picture yet asks for one, as any card on the page does.
            if missing { Pictures.shared.appeared(item) }
        }
        .onDisappear { Pictures.shared.disappeared(item) }
    }

    /// Darkest under the words, gone by the far corner.
    private func scrim(_ shade: Double) -> some View {
        let ease = stride(from: 0.0, through: 1, by: 0.125).map { t in Gradient.Stop(color: .black.opacity(shade * (1 - t * t * (3 - 2 * t))), location: 0.55 + 0.45 * t) }
        return ZStack {
            EllipticalGradient(stops: [.init(color: .black.opacity(shade), location: 0)] + ease, center: .bottomLeading, startRadiusFraction: 0, endRadiusFraction: 1.15)
            LinearGradient(colors: [.black.opacity(0.3), .black.opacity(0)], startPoint: .bottom, endPoint: .init(x: 0.5, y: 0.6))
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    private func words(_ ink: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.title).font(Look.title).lineLimit(2).help(item.file).accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) {
                if item.inProgress, item.progress > 0 { Capsule().fill(ink.opacity(0.3)).overlay(alignment: .leading) { Capsule().fill(ink).frame(width: max(4, 120 * item.progress)) }.frame(width: 120, height: 4).accessibilityHidden(true) }
                Text(line).font(Look.name).opacity(0.85)
            }
            HStack(spacing: 10) {
                Button { PlayerWindow.play(item) } label: { Label(item.inProgress ? "Resume" : "Play", systemImage: "play.fill").padding(.horizontal, 24) }.buttonStyle(HeroButton(solid: true))
                Button { Model.shared.selection = item.id; Model.shared.details = true } label: { Text("Details").padding(.horizontal, 20) }.buttonStyle(HeroButton(solid: false))
            }.padding(.top, 8)
        }
        .foregroundStyle(ink).frame(maxWidth: min(620, size.width * 0.62), alignment: .leading)
        .padding(.leading, Look.edge).padding(.bottom, 40)
    }
    private var line: String {
        let s = item.inProgress ? item.info.duration - item.user.position : item.info.duration
        let time = item.info.duration > 0 ? Duration.seconds(max(60, s)).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)).replacingOccurrences(of: ",", with: "") : nil
        let words = [time.map { item.inProgress ? $0 + " left" : $0 }, item.detail].compactMap(\.self)
        return words.isEmpty ? "Added " + item.added.formatted(.relative(presentation: .named)) : words.joined(separator: " · ")
    }
}

/// Turns one page into the next: the pictures slide past and dissolve a little, and the words of one are gone before those of the
/// other arrive. It follows the page itself, so the fingers hold it all the way.
private struct Leaving: ViewModifier {
    let width: CGFloat, much: Double
    init(_ w: CGFloat, _ m: Double) { width = w; much = m }
    func body(content: Content) -> some View {
        content.visualEffect { [width, much] c, g in c.opacity(max(0, 1 - much * min(1, abs(g.frame(in: .scrollView(axis: .horizontal)).minX) / max(1, width)))) }
    }
}

/// One solid button that stands out on any picture, and a quiet one of glass.
private struct HeroButton: ButtonStyle {
    let solid: Bool
    func makeBody(configuration: Configuration) -> some View { Face(solid: solid, down: configuration.isPressed, label: configuration.label) }
    private struct Face<Words: View>: View {
        let solid: Bool, down: Bool, label: Words
        @State private var hover = false
        @Environment(\.colorScheme) private var scheme
        var body: some View {
            let dark = scheme == .dark, words = label.font(Look.name.weight(.semibold)).frame(height: 40).contentShape(.capsule), ground: Color = dark ? .white : .black
            SwiftUI.Group {
                if solid { words.foregroundStyle(dark ? .black : .white).background(ground.opacity(hover ? 1 : 0.92), in: .capsule) }
                else { words.background(ground.opacity(hover ? 0.24 : 0.14), in: .capsule).glassEffect(.regular.interactive(), in: .capsule) }
            }
            .scaleEffect(down ? 0.97 : 1).animation(Motion.press, value: down).animation(Motion.hover, value: hover).onHover { hover = $0 }
        }
    }
}

/// The colours of the display the window is on. A picture drawn in them goes to the screen as it is. In any others, sRGB and Display P3
/// included, Core Animation converts it on the main thread when it is first shown: 1.8 ms for one card instead of 0.1.
enum ScreenColour {
    private static let kept = OSAllocatedUnfairLock<CGColorSpace?>(uncheckedState: nil)
    /// The byte order that goes with it, for a picture that fills its frame and for one with clear parts.
    static let solid = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue, clear = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    static var space: CGColorSpace { kept.withLockUnchecked { $0 } ?? CGColorSpace(name: CGColorSpace.sRGB)! }
    /// Asked each time a picture is about to be read, because the window can move to another display. Not `NSScreen.main`: that is the one with the keyboard.
    @MainActor static func look() {
        let w = NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) }
        if let s = w?.colorSpace?.cgColorSpace, s.model == .rgb, s.supportsOutput { kept.withLockUnchecked { $0 = s } }
    }
}

/// The hero's picture, made ready once away from the main thread: black bars cut off, decoded, and measured so the
/// page knows how dark the shade under the words must be. The view only draws one finished picture.
final class HeroArt: Sendable {
    let image: CGImage, wash: CGImage?, shade: Double, final: Bool
    private init(_ i: CGImage, _ w: CGImage?, _ s: Double, _ f: Bool) { image = i; wash = w; shade = s; final = f }

    @MainActor private static var kept: [(key: String, art: HeroArt)] = []
    @MainActor private static func key(_ i: Item) -> String { "\(i.id)|\(i.picture)" }
    @MainActor static func cached(_ i: Item) -> HeroArt? { let k = key(i); return kept.first { $0.key == k }?.art }
    @MainActor private static func keep(_ i: Item, _ a: HeroArt) { let k = key(i); kept.removeAll { $0.key == k }; kept.append((k, a)); if kept.count > 6 { kept.removeFirst() }; Painted.shared.count += 1 }
    /// Tells the glow under the hero that there is a new picture to take its colours from.
    @MainActor @Observable final class Painted { static let shared = Painted(); fileprivate(set) var count = 0 }

    /// The small cover straight away when there is no large picture yet, then the large one. The small one alone would
    /// look blurred across a window, so a video that never gets a large one is shown smaller, over its own colours.
    @MainActor static func steps(_ i: Item) -> AsyncStream<HeroArt> {
        ScreenColour.look(); let small = i.thumbFile, big = Story.folder(i).appending(path: "large.jpg")
        return AsyncStream { out in
            let work = Task.detached(priority: .userInitiated) {
                func read(_ u: URL) -> CGImage? { CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } }
                let there = FileManager.default.fileExists(atPath: big.path), cover = there ? nil : read(small)
                func send(_ a: HeroArt?) async { if let a { await keep(i, a); out.yield(a) } }
                if let cover, Story.quick(i) { await send(paint(cover, whole: false, final: false)) }
                if let m = await Story.large(i) { await send(paint(m, whole: Double(m.width) < Double(m.height) * 1.3, final: true)) }
                else if let c = cover ?? read(small) { await send(paint(c, whole: true, final: true)) }
                out.finish()
            }
            out.onTermination = { _ in work.cancel() }
        }
    }
    @MainActor static func load(_ i: Item) async -> HeroArt? { if let a = cached(i) { return a }; for await _ in steps(i) {}; return cached(i) }

    /// `whole`: a small or upright picture is shown complete at the right, over a soft copy of itself.
    private static func paint(_ m: CGImage, whole: Bool, final: Bool) -> HeroArt? {
        let m = trimmed(m), wide = whole ? 1600 : m.width, high = whole ? 900 : m.height
        guard let c = canvas(wide, high), let soft = washed(m) else { return nil }
        let all = CGRect(x: 0, y: 0, width: wide, height: high)
        if whole {
            c.draw(soft, in: all); c.setFillColor(gray: 0, alpha: 0.35); c.fill(all)
            guard let p = canvas(wide, high, clear: true) else { return nil }
            let tall = m.height > m.width, s = min(900 / Double(m.height), 1040 / Double(m.width)), w = Double(m.width) * s, h = Double(m.height) * s
            let r = CGRect(x: 1600 - w - (tall ? 160 : 0), y: 900 - h, width: w, height: h)
            p.draw(m, in: r); p.setBlendMode(.destinationIn)
            func fade(_ from: CGPoint, _ to: CGPoint) {
                let stops = (0...8).map { t in let x = Double(t) / 8; return CGColor(gray: 0, alpha: x * x * (3 - 2 * x)) }
                CGGradient(colorsSpace: nil, colors: stops as CFArray, locations: nil).map { p.drawLinearGradient($0, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]) }
            }
            fade(.init(x: r.minX, y: 0), .init(x: r.minX + w * (tall ? 0.2 : 0.4), y: 0)); if tall { fade(.init(x: r.maxX, y: 0), .init(x: r.maxX - w * 0.2, y: 0)) } else { fade(.init(x: 0, y: r.minY), .init(x: 0, y: r.minY + h * 0.4)) }
            if let front = p.makeImage() { c.draw(front, in: all) }
        } else { c.draw(m, in: all) }
        guard let done = c.makeImage() else { return nil }
        return HeroArt(done, bright(soft), shade(done), final)
    }
    private static func canvas(_ w: Int, _ h: Int, clear: Bool = false) -> CGContext? {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: ScreenColour.space, bitmapInfo: clear ? ScreenColour.clear : ScreenColour.solid)
        c?.interpolationQuality = .high; return c
    }
    /// A tiny copy as brightness values, for measuring. Row 0 is the top.
    private static func light(_ m: CGImage, _ w: Int, _ h: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: w * h)
        out.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?.draw(m, in: CGRect(x: 0, y: 0, width: w, height: h)) }
        return out
    }
    /// Cinema films carry black bars. Equal dark bands at both ends are cut off; a dark scene is left alone.
    private static func trimmed(_ m: CGImage) -> CGImage {
        let w = 160, h = 90, p = light(m, w, h)
        func band(_ n: Int, _ dark: (Int) -> Bool) -> Double {
            let a = (0..<n).first { !dark($0) } ?? n, b = (0..<n).first { !dark(n - 1 - $0) } ?? n
            return min(a, b) >= 3 && abs(a - b) <= 2 && max(a, b) * 4 <= n ? Double(max(a, b) + 1) / Double(n) : 0
        }
        let y = band(h) { r in !p[(r * w)..<(r * w + w)].contains { $0 > 26 } }, x = band(w) { c in !(0..<h).contains { p[$0 * w + c] > 26 } }
        guard x > 0 || y > 0 else { return m }
        let s = CGSize(width: Double(m.width), height: Double(m.height))
        return m.cropping(to: CGRect(x: s.width * x, y: s.height * y, width: s.width * (1 - 2 * x), height: s.height * (1 - 2 * y)).integral) ?? m
    }
    /// How dark the shade must be for white words to read easily on the brightest part behind them.
    private static func shade(_ m: CGImage) -> Double {
        let w = 64, h = 36, p = light(m, w, h); var under: [UInt8] = []
        for y in (h / 2)..<h { under += p[(y * w)..<(y * w + w * 6 / 10)] }
        let bright = Double(under.sorted()[under.count * 97 / 100]) / 255
        return min(0.68, max(0.3, 1 - 0.34 / max(0.01, bright)))
    }
    /// The picture's colours only: a small, heavily blurred copy that is stretched where a soft background is wanted.
    private static func washed(_ m: CGImage) -> CGImage? {
        let w = 64, h = 36
        guard let c = canvas(w, h), let d = c.data else { return nil }
        c.draw(m, in: CGRect(x: 0, y: 0, width: w, height: h))
        var from = vImage_Buffer(data: d, height: UInt(h), width: UInt(w), rowBytes: c.bytesPerRow), to = vImage_Buffer()
        guard vImageBuffer_Init(&to, from.height, from.width, 32, 0) == kvImageNoError else { return nil }; defer { free(to.data) }
        vImageTentConvolve_ARGB8888(&from, &to, nil, 0, 0, 15, 15, nil, vImage_Flags(kvImageEdgeExtend)); vImageTentConvolve_ARGB8888(&to, &from, nil, 0, 0, 15, 15, nil, vImage_Flags(kvImageEdgeExtend))
        return c.makeImage()
    }
    /// The same colours, none darker than a clear mid tone: a dark picture then tints the page below it instead of greying it.
    private static func bright(_ m: CGImage) -> CGImage? {
        guard let c = canvas(m.width, m.height), let d = c.data else { return nil }
        c.draw(m, in: CGRect(x: 0, y: 0, width: m.width, height: m.height)); let p = d.assumingMemoryBound(to: UInt8.self)
        for y in 0..<m.height { for x in 0..<m.width {
            let q = p + y * c.bytesPerRow + x * 4, top = Double(max(q[0], q[1], q[2], 24)), up = max(1, 190 / top)
            for k in 0..<3 { q[k] = UInt8(min(255, Double(q[k]) * up)) }
        } }
        return c.makeImage()
    }
}
