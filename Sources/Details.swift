import SwiftUI
import AppKit
import Accelerate

/// The panel on the right: a big picture melting into the page, the title, what to do, the scenes, what comes next and the plain facts.
/// Its pages are built once and stay: choosing something else changes the words and pictures in them, which takes a fraction of the
/// time of a new page. A closed panel keeps what it showed, so it slides away full and is there at once when it comes back.
struct Details: View {
    private let model = Model.shared
    @State private var seen = Seen()
    @Environment(\.accessibilityReduceMotion) private var still
    private struct Seen { var item: Item?, folder: String?, last: String? }
    var body: some View {
        let open = model.details, id = open ? model.selection : seen.last, (item, folder) = look(id)
        ZStack {
            if let i = item ?? seen.item { page(item != nil) { ItemPage(item: i, live: open && item != nil) } }
            if let f = folder ?? seen.folder { page(folder != nil) { FolderPage(path: f, live: open && folder != nil) } }
            if item == nil, folder == nil { Hint().transition(.opacity.animation(Motion.fade)) }
            if !open, seen.last == nil { Ready { show($0) } }
        }
        .onChange(of: id, initial: true) { show(id) }
    }
    /// Not quite clear, because what is fully clear is thrown away and has to be drawn again when it comes back.
    private func page(_ on: Bool, @ViewBuilder _ p: () -> some View) -> some View {
        // Only the fade is a movement. Without this, every line that is higher or lower on the new page would travel there, one layout a frame.
        p().transaction(value: on) { $0.animation = nil }.opacity(on ? 1 : 0.001).animation(Motion.fade, value: on).allowsHitTesting(on).accessibilityHidden(!on)
    }
    /// A folder that is shown everywhere as its one film is that film here too.
    private func look(_ id: String?) -> (Item?, String?) {
        guard let id else { return (nil, nil) }
        guard id.hasPrefix("folder:") else { return (model.byID[id], nil) }
        let path = String(id.dropFirst(7)); if let film = FolderPage.find(path)?.film { return (film, nil) }; return (nil, path)
    }
    private func show(_ id: String?) { let (i, f) = look(id); if let i { seen.item = i }; if let f { seen.folder = f }; seen.last = id }
}

/// Builds the first page a moment after something is chosen while the panel is still closed, so opening it does not have to.
private struct Ready: View {
    let found: (String) -> Void
    var body: some View {
        let s = Model.shared.selection
        Color.clear.task(id: s) { if let s { try? await Task.sleep(for: .milliseconds(700)); if !Task.isCancelled { found(s) } } }
    }
}

/// Fades a page from what it showed into what it shows now. The render server does it from the last frame, so the main thread
/// has nothing to do and the new words are never late. Choosing again half way starts from the newest page.
private struct Dissolve: NSViewRepresentable {
    let key: String, live: Bool
    final class Spot: NSView { var key = "", live = false; override func hitTest(_ p: NSPoint) -> NSView? { nil } }
    func makeNSView(context: Context) -> Spot { let v = Spot(); v.key = key; v.live = live; return v }
    func updateNSView(_ v: Spot, context: Context) {
        let same = v.key == key || !v.live || !live; v.key = key; v.live = live
        guard !same, let l = v.enclosingScrollView?.contentView.layer else { return }
        let t = CATransition(); t.type = .fade; t.duration = 0.14; t.timingFunction = .init(name: .easeOut); l.add(t, forKey: kCATransition)
    }
}

/// Nothing is chosen: one quiet line.
private struct Hint: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "sidebar.right").font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
            Text("Select something to see it here").font(Look.name).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityElement(children: .combine)
    }
}

/// Words that can be marked and copied. Only while the pointer is on them, because getting ready for that lays the text out a second time.
private struct Copyable: View {
    let text: String
    @State private var hover = false
    init(_ t: String) { text = t }
    var body: some View { SwiftUI.Group { if hover { Text(text).textSelection(.enabled) } else { Text(text) } }.onHover { hover = $0 } }
}

/// Tells a change of the thing itself from a change to another thing. Only the first is answered with a movement.
private final class Last { private var id = ""; func same(_ n: String) -> Bool { defer { id = n }; return id == n } }

// MARK: - A video, song, photo or document

private struct ItemPage: View {
    let item: Item, live: Bool
    @State private var image: (id: String, it: NSImage)?
    @State private var wash: (id: String, it: CGImage)?
    @State private var around = Around()
    @State private var middle: Item?                       // what the picture and the scenes show, a frame behind the title and the buttons,
    @State private var foot: Item?                         // and the facts, one more behind: no frame has to do it all
    @State private var place = ScrollPosition(edge: .top)
    private struct Key: Equatable { let id: String, version: Int, hidden: Bool }
    var body: some View {
        let hidden = Model.shared.picturesHidden, foot = foot ?? item, middle = middle ?? item, shown = hidden ? nil : image.flatMap { $0.id == middle.id ? $0.it : nil } ?? Pictures.shared.cached(middle)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Cover(item: middle, image: shown, hidden: hidden)
                VStack(alignment: .leading, spacing: 22) {
                    header
                    Actions(item: item, foot: foot, live: live)
                    if middle.kind == .video, !hidden { Scenes(item: middle, live: live) }
                    if !around.related.isEmpty { Related(title: around.episodic ? "Up Next" : "Also in This Folder", items: around.related) }
                    Facts(item: foot)
                }.padding(.horizontal, 20).padding(.top, -26).padding(.bottom, 28)
            }
            .background(alignment: .top) { Wash(image: hidden ? nil : wash.flatMap { $0.id == middle.id ? $0.it : nil } ?? Washer.cached(middle.id), tall: 560) }
            .background { Dissolve(key: item.id, live: live) }.contentTransition(.identity)
        }
        .scrollIndicators(.never).ignoresSafeArea(.container, edges: .top).scrollPosition($place)
        .onChange(of: item.id) { place.scrollTo(edge: .top) }
        .task(id: Key(id: item.id, version: item.picture, hidden: hidden)) {
            guard !hidden else { return }
            let item = item, had = Pictures.shared.cached(item) != nil, i = await Pictures.shared.load(item, side: 800)
            if Task.isCancelled { return }
            withAnimation(had ? nil : Motion.fade) { image = i.map { (item.id, $0) } }
            if let i, Washer.cached(item.id) == nil { let g = await Washer.make(item.id, from: i); if !Task.isCancelled { withAnimation(Motion.fade) { wash = g.map { (item.id, $0) } } } }
        }
        .task(id: item.id) {
            let item = item
            // Both are asked: a quick there and back can have moved only one of them.
            if middle != item || foot != item {
                try? await Task.sleep(for: .milliseconds(6)); if Task.isCancelled { return }; self.middle = item
                try? await Task.sleep(for: .milliseconds(6)); if Task.isCancelled { return }; self.foot = item
            }
            let a = await Around.make(item)
            if !Task.isCancelled { around = a }
        }
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Copyable(item.title).font(Look.title).minimumScaleFactor(0.6).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Text(line).font(Look.name).foregroundStyle(.secondary).lineLimit(2)
            if item.inProgress, item.plays {
                Capsule().fill(.quaternary).frame(height: 4).overlay(alignment: .leading) { Capsule().fill(Color.accentColor).scaleEffect(x: max(0.04, min(1, item.progress)), anchor: .leading) }.padding(.top, 6).accessibilityHidden(true)
            }
        }.accessibilityElement(children: .combine)
    }
    /// Year or episode, length and quality; other files say what they are. Two files with one name also show their size, so they can be told apart.
    private var line: String {
        var parts: [String]
        if item.kind == .video || item.kind == .audio { parts = [item.detail, item.length.isEmpty ? nil : item.length, item.badge].compactMap { $0 } }
        else { parts = [Self.words(item)] + (item.info.height > 0 ? ["\(item.info.width) × \(item.info.height)"] : []) }
        if around.id == item.id && around.twins || item.kind != .video && item.kind != .audio { parts.append(item.sizeText) }
        return parts.joined(separator: " · ")
    }
    static func words(_ i: Item) -> String {
        switch i.kind {
        case .picture: return "Photo"
        case .audio: return "Song"
        case .video: return "Video"
        case .other: let e = (i.file as NSString).pathExtension.uppercased(); return e.isEmpty ? "Document" : e + " document"
        }
    }
}

/// What the page needs from the whole library, worked out away from the main thread: the files next to this one, and a file of the same name.
private struct Around {
    var id = "", related: [Item] = [], episodic = false, twins = false
    private struct Box: @unchecked Sendable { let items: [Item], files: [Item] }
    @MainActor static func make(_ item: Item) async -> Around {
        let box = Box(items: Model.shared.items, files: Model.shared.files)
        return await Task.detached(priority: .userInitiated) {
            var a = Around(id: item.id)
            let folder = item.folder
            a.twins = box.files.contains { $0.folder == folder && $0.file == item.file && $0.id != item.id }
            guard item.kind == .video else { return a }
            let all = box.items.filter { $0.folder == folder }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            guard all.count > 1, let at = all.firstIndex(where: { $0.id == item.id }) else { return a }
            a.episodic = item.detail.map { $0.first == "S" && $0.contains("E") } ?? false
            let rest = Array(all[(at + 1)...]) + Array(all[..<at])
            a.related = Array(rest.prefix(6))
            return a
        }.value
    }
}

// MARK: - The picture at the top

/// Edge to edge, and melting into the page at the bottom. A video with no picture sits on its calm tint.
private struct Cover: View {
    let item: Item, image: NSImage?, hidden: Bool
    var body: some View {
        let ratio: CGFloat = item.kind == .picture ? 4.0 / 3 : item.kind == .video ? 16.0 / 9 : 2.0
        Color.clear.aspectRatio(ratio, contentMode: .fit).frame(maxWidth: .infinity)
            .overlay {
                Tint.plate(item).overlay {
                    if let image { Still(image: image, crop: item.kind == .video).transition(.opacity) }
                    else { symbol }
                }
            }
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.55), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .accessibilityHidden(true)
    }
    @ViewBuilder private var symbol: some View {
        if item.kind == .other || hidden && item.kind != .video { Image(nsImage: Look.icon(item.file)).resizable().scaledToFit().frame(height: 84) }
        else {
            let ink = Tint.ink(item)
            Image(systemName: item.lost ? "exclamationmark.triangle" : item.kind == .audio ? "music.note" : item.kind == .picture ? "photo" : "film").font(.system(size: 34, weight: .light)).foregroundStyle(ink.opacity(0.6))
        }
    }
}

/// A soft glow of the picture's own colours behind the top of the page: one small picture that already fades out downwards, stretched.
private struct Wash: View {
    let image: CGImage?, tall: CGFloat
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        if let image {
            Image(decorative: image, scale: 1).resizable().frame(height: tall).opacity(scheme == .dark ? 0.9 : 0.5).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// The glow is made once per video as a 64-pixel picture, away from the main thread, and kept for the next time.
@MainActor private enum Washer {
    private final class Box { let image: CGImage; init(_ i: CGImage) { image = i } }
    private static let cache: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.countLimit = 400; return c }()
    static func cached(_ id: String) -> CGImage? { cache.object(forKey: id as NSString)?.image }
    static func make(_ id: String, from image: NSImage) async -> CGImage? {
        guard let c = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let g = await Task.detached(priority: .utility) { blur(c) }.value
        if let g { cache.setObject(Box(g), forKey: id as NSString) }
        return g
    }
    nonisolated private static func blur(_ c: CGImage) -> CGImage? {
        let w = 64, h = 36
        guard let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = g.data else { return nil }
        let s = max(CGFloat(w) / CGFloat(c.width), CGFloat(h) / CGFloat(c.height)), size = CGSize(width: CGFloat(c.width) * s, height: CGFloat(c.height) * s)
        g.interpolationQuality = .low
        g.draw(c, in: CGRect(x: (CGFloat(w) - size.width) / 2, y: (CGFloat(h) - size.height) / 2, width: size.width, height: size.height))
        var from = vImage_Buffer(data: data, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
        let spare = UnsafeMutableRawPointer.allocate(byteCount: w * h * 4, alignment: 16); defer { spare.deallocate() }
        var to = vImage_Buffer(data: spare, height: from.height, width: from.width, rowBytes: w * 4)
        vImageTentConvolve_ARGB8888(&from, &to, nil, 0, 0, 13, 13, nil, vImage_Flags(kvImageEdgeExtend))
        vImageTentConvolve_ARGB8888(&to, &from, nil, 0, 0, 13, 13, nil, vImage_Flags(kvImageEdgeExtend))
        // A little stronger in colour, and clear at the foot. In the picture itself, because a live filter and a mask cost time in every page.
        let p = data.assumingMemoryBound(to: UInt8.self)
        for y in 0..<h { let a = 1 - (Double(y) + 0.5) / Double(h); for x in 0..<w {
            let q = p + (y * w + x) * 4, r = Double(q[0]), g = Double(q[1]), b = Double(q[2]), l = 0.213 * r + 0.715 * g + 0.072 * b
            for (k, c) in [r, g, b].enumerated() { q[k] = UInt8(min(255, max(0, l + (c - l) * 1.25)) * a) }; q[3] = UInt8(255 * a)
        } }
        return g.makeImage()
    }
}

// MARK: - Play and the round buttons

private struct Actions: View {
    let item: Item, foot: Item, live: Bool
    var body: some View {
        VStack(spacing: 16) {
            Button { PlayerWindow.play(item) } label: { Label(title, systemImage: item.plays ? "play.fill" : "arrow.up.forward.square").font(Look.name).frame(maxWidth: .infinity, minHeight: 28) }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large).keyboardShortcut(live ? KeyboardShortcut(.return, modifiers: []) : nil)
            HStack(alignment: .top, spacing: 0) {
                Round(id: item.id, symbol: item.user.favourite ? "heart.fill" : "heart", label: "Favourite", on: item.user.favourite, tip: item.user.favourite ? "Remove from Favourites" : "Add to Favourites") { Model.shared.change(item, "Favourite") { $0.favourite.toggle() } }
                if item.plays { Round(id: item.id, symbol: item.user.finished ? "checkmark.circle.fill" : "checkmark.circle", label: "Watched", on: item.user.finished, tip: item.user.finished ? "Mark as Not Watched" : "Mark as Watched") { Model.shared.change(item, "Mark") { $0.finished.toggle(); $0.position = 0 } }
                    Keep(item: item) }
                More(item: foot)
            }
        }
    }
    private var title: String {
        guard item.plays else { return "Open" }
        guard item.inProgress else { return "Play" }
        let d = item.info.duration
        return d > item.user.position + 60 ? "Resume · \(Int((d - item.user.position) / 60)) min left" : "Resume at \(clock(item.user.position))"
    }
}

/// Keeping a copy on this Mac, with the real progress drawn round the button.
private struct Keep: View {
    let item: Item
    var body: some View {
        let k = Kept.shared, p = k.progress[item.id], ready = k.isReady(item)
        Round(id: item.id, symbol: p != nil ? "xmark" : ready ? "checkmark.circle.fill" : "arrow.down.circle", label: p != nil ? "\(Int((p ?? 0) * 100))%" : ready ? "On This Mac" : "Keep", on: ready, ring: p,
              tip: p != nil ? "Stop Saving to This Mac" : ready ? "Remove from This Mac" : "Saves a copy, so it plays smoothly even when Google Drive is slow") {
            if p != nil { k.cancel(item) } else if ready { k.remove(item) } else { k.keep(item) }
        }
    }
}

/// The menu is built a moment after the page, so choosing another video does not wait for it.
private struct More: View {
    let item: Item
    @State private var ready = false
    var body: some View {
        SwiftUI.Group {
            if ready { Menu { ItemMenu(item: item) } label: { RoundFace(id: "", symbol: "ellipsis", label: "More", on: false, ring: nil) }.menuStyle(.button).buttonStyle(Push()).menuIndicator(.hidden).fixedSize() }
            else { RoundFace(id: "", symbol: "ellipsis", label: "More", on: false, ring: nil) }
        }.frame(maxWidth: .infinity).help("More").accessibilityLabel("More").task { try? await Task.sleep(for: .milliseconds(30)); ready = true }
    }
}

private struct Round: View {
    let id: String, symbol: String, label: String, on: Bool; var ring: Double?; let tip: String; let action: () -> Void
    init(id: String, symbol: String, label: String, on: Bool, ring: Double? = nil, tip: String, action: @escaping () -> Void) { self.id = id; self.symbol = symbol; self.label = label; self.on = on; self.ring = ring; self.tip = tip; self.action = action }
    var body: some View {
        Button(action: action) { RoundFace(id: id, symbol: symbol, label: label, on: on, ring: ring) }.buttonStyle(Push()).frame(maxWidth: .infinity).help(tip).accessibilityLabel(tip)
    }
}

private struct Push: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View { c.label.scaleEffect(c.isPressed ? 0.94 : 1).animation(Motion.press, value: c.isPressed) }
}

private struct RoundFace: View {
    let id: String, symbol: String, label: String, on: Bool, ring: Double?
    @State private var hover = false
    @State private var last = Last()
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let same = last.same(id)
        VStack(spacing: 7) {
            Circle().fill(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary.opacity(hover ? 1.6 : 1))).frame(width: 46, height: 46)
                .overlay { if let ring { Circle().trim(from: 0, to: max(0.03, ring)).stroke(Color.accentColor, style: .init(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90)).padding(1.25).animation(same ? .linear(duration: 0.3) : nil, value: ring).transition(.opacity) } }
                .overlay { Image(systemName: symbol).font(.system(size: 18, weight: .medium)).contentTransition(!same ? .identity : still ? .opacity : .symbolEffect(.replace, options: .speed(2.2))).foregroundStyle(on ? Color.white : Color.primary) }
                .animation(same ? Motion.select : nil, value: symbol)
            Text(label).font(Look.small).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .contentShape(.rect).onHover { hover = $0 }.animation(Motion.hover, value: hover)
    }
}

// MARK: - Scenes

/// Fifteen moments from the video, from the same pictures the hover preview uses. Clicking one plays from there.
private struct Scenes: View {
    let item: Item, live: Bool
    @State private var arrived = 0
    @State private var looked = ""                         // the video whose saved pictures are all here
    @State private var place = ScrollPosition(edge: .leading)
    private struct Key: Equatable { let item: Item, live: Bool }
    var body: some View {
        let _ = arrived
        let have = looked != item.id || (0..<Story.count).contains { Frames.shared.has(item, $0) }
        VStack(alignment: .leading, spacing: 10) {
            if have {
                Text("Scenes").font(Look.heading)
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) { ForEach(0..<Story.count, id: \.self) { n in SceneTile(item: item, n: n, picture: Frames.shared.has(item, n) ? Frames.shared.nearest(item, n) : nil) } }
                        .padding(.horizontal, 20)
                }.scrollIndicators(.hidden).scrollPosition($place).frame(height: 88).padding(.horizontal, -20)
            } else {
                Label(item.info.duration > 0 ? "Scenes from this video appear here once they are ready." : "There are no scenes from this video yet.", systemImage: "photo.on.rectangle").font(Look.name).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
            }
        }
        .onChange(of: Key(item: item, live: live)) { was, now in if was.item != now.item { place.scrollTo(edge: .leading) }; Stories.shared.left(was.item) }
        .task(id: Key(item: item, live: live)) {
            guard live else { return }
            let it = item, saved = await Task.detached(priority: .userInitiated) { Story.saved(it) }.value
            for n in saved where !Frames.shared.has(it, n) { if Task.isCancelled { return }; await Frames.shared.load(it, n); arrived += 1 }
            if Task.isCancelled { return }
            looked = it.id
            let done = await Task.detached { Story.complete(it) }.value
            if !done, !Task.isCancelled { await Stories.shared.show(it) { n, _ in Task { await Frames.shared.load(it, n); arrived += 1 } } }
        }
        .onDisappear { Stories.shared.left(item) }
    }
}

private struct SceneTile: View {
    let item: Item, n: Int, picture: NSImage?
    @State private var hover = false
    @State private var last = Last()
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let at = item.info.duration * (Double(n) + 0.5) / Double(Story.count)
        Button { PlayerWindow.play(item, at: at) } label: {
            Rectangle().fill(Color.primary.opacity(0.07)).frame(width: 156, height: 88)
                .overlay {
                    ZStack(alignment: .bottom) {
                        if let picture { Image(nsImage: picture).resizable().scaledToFill().frame(width: 156, height: 88)
                            .overlay(alignment: .bottom) { LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom).frame(height: 44) }.transition(.asymmetric(insertion: .opacity, removal: .identity)) }
                    }.animation(last.same(item.id) ? Motion.fade : nil, value: picture != nil)
                }
                .overlay(alignment: .bottomLeading) {
                    if item.info.duration > 0 { Text(clock(at)).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(picture == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.white)).padding(8) }
                }
                .clipShape(.rect(cornerRadius: Look.radius - 4))
                .overlay { RoundedRectangle(cornerRadius: Look.radius - 4).strokeBorder(hover ? Color.primary.opacity(0.3) : Look.hairline, lineWidth: 1) }
                .scaleEffect(hover && !still ? 1.03 : 1).animation(Motion.hover, value: hover)
        }
        .buttonStyle(.plain).disabled(item.info.duration == 0).onHover { hover = $0 }
        .help("Play from here").accessibilityLabel(item.info.duration > 0 ? "Play from \(clock(at))" : "Scene \(n + 1)")
    }
}

// MARK: - What comes next

private struct Related: View {
    let title: String, items: [Item]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Look.heading)
            VStack(spacing: 2) { ForEach(items) { Row(item: $0) } }.padding(.horizontal, -8)
        }
    }
}

private struct Row: View {
    let item: Item
    @State private var hover = false
    var body: some View {
        HStack(spacing: 12) {
            Picture(item: item, small: true).frame(width: 96, height: 54).clipShape(.rect(cornerRadius: 8)).overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Look.hairline, lineWidth: 1) }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(Look.name).lineLimit(2).multilineTextAlignment(.leading)
                Text([item.detail, item.length.isEmpty ? nil : item.length].compactMap { $0 }.joined(separator: " · ")).font(Look.small).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if item.user.finished { Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary).font(.system(size: 14)) }
        }
        .padding(8).background(hover ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 12)).contentShape(.rect)
        .onHover { hover = $0 }.animation(Motion.hover, value: hover)
        .gesture(TapGesture().onEnded { if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { PlayerWindow.play(item) } else { Model.shared.selection = item.id } })
        .contextMenu { ItemMenu(item: item) }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction { Model.shared.selection = item.id }
    }
}

// MARK: - The facts

private struct Facts: View {
    let item: Item
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().padding(.bottom, 2)
            row("Added") { Text(item.added.formatted(date: .long, time: .omitted)) }
            row("Folder") { Button { Model.shared.reveal(item) } label: { Text(item.folder.isEmpty ? "My Drive" : item.folder).foregroundStyle(Color.accentColor).multilineTextAlignment(.leading) }.buttonStyle(.plain).help("Show this folder") }
            row("Size") { Text(item.sizeText) }
            if item.info.height > 0 { row("Picture") { Text("\(item.info.width) × \(item.info.height)") } }
            row("File name") { Copyable(item.file) }
        }.font(Look.name)
    }
    private func row<V: View>(_ a: String, @ViewBuilder _ b: () -> V) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) { Text(a).foregroundStyle(.secondary).frame(width: 82, alignment: .leading); b().fixedSize(horizontal: false, vertical: true); Spacer(minLength: 0) }
    }
}

// MARK: - A folder

private struct FolderStats {
    var videos = 0, watched = 0, seconds = 0.0
    var next: Item?, resuming = false, path: String?
}

private struct FolderPage: View {
    let path: String, live: Bool
    @State private var found = FolderStats()
    @State private var place = ScrollPosition(edge: .top)
    var body: some View {
        let stats = found.path == path ? found : FolderStats(), node = Self.find(path), name = path.isEmpty ? "My Drive" : (path as NSString).lastPathComponent
        let hidden = Model.shared.picturesHidden, items = hidden ? [] : (Covers.shared.picks[path]?.items ?? []).filter { !$0.user.hidden && !$0.lost }
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Top(items: items, folder: node?.card)
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 6) {
                        Copyable(name).font(Look.title).minimumScaleFactor(0.6).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        Text(node?.card.note ?? "").font(Look.name).foregroundStyle(.secondary)
                    }.accessibilityElement(children: .combine)
                    VStack(spacing: 10) {
                        Button { Model.shared.query = ""; Model.shared.place = .folder(path) } label: { Label("Open", systemImage: "folder.fill").font(Look.name).frame(maxWidth: .infinity, minHeight: 28) }
                            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large).keyboardShortcut(live ? KeyboardShortcut(.return, modifiers: []) : nil)
                        if let next = stats.next {
                            Button { PlayerWindow.play(next) } label: { Label(stats.resuming ? "Resume" : "Play Next", systemImage: "play.fill").font(Look.name).frame(maxWidth: .infinity, minHeight: 28) }
                                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
                            Text(next.title).font(Look.small).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: .infinity)
                        }
                    }
                    if stats.videos > 0 {
                        HStack(spacing: 0) {
                            Stat(value: "\(stats.videos)", label: stats.videos == 1 ? "Video" : "Videos")
                            Stat(value: Self.hours(stats.seconds).0, label: Self.hours(stats.seconds).1)
                            Stat(value: "\(stats.watched) of \(stats.videos)", label: "Watched")
                        }
                    }
                    if let c = node?.card {
                        Divider()
                        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 9) {
                            if !path.isEmpty { GridRow { Text("Inside").foregroundStyle(.secondary); Text((path as NSString).deletingLastPathComponent.isEmpty ? "My Drive" : (path as NSString).deletingLastPathComponent) } }
                            GridRow { Text("Size").foregroundStyle(.secondary); Text(ByteCountFormatter.string(fromByteCount: c.bytes, countStyle: .file)) }
                            if c.newest > .distantPast { GridRow { Text("Latest").foregroundStyle(.secondary); Text(c.newest.formatted(date: .long, time: .omitted)) } }
                            GridRow { Text("Folder name").foregroundStyle(.secondary); Copyable(name) }
                        }.font(Look.name)
                    }
                }.padding(.horizontal, 20).padding(.bottom, 28)
            }.background { Dissolve(key: path, live: live) }.contentTransition(.identity)
        }
        .scrollIndicators(.never).ignoresSafeArea(.container, edges: .top).scrollPosition($place)
        .onChange(of: path) { place.scrollTo(edge: .top) }
        .task(id: path) { let s = await Self.gather(path); if !Task.isCancelled { found = s } }
    }
    static func find(_ path: String) -> FolderNode? {
        var list = Model.shared.folders, node: FolderNode?, at = ""
        for part in path.split(separator: "/") {
            at = at.isEmpty ? String(part) : at + "/" + part
            guard let n = list.first(where: { $0.path == at }) else { return nil }
            node = n; list = n.kids
        }
        return node
    }
    /// Finding and sorting the videos of a big folder happens away from the main thread; what the user did with them is read on it.
    private static func gather(_ path: String) async -> FolderStats {
        struct Box: @unchecked Sendable { let items: [Item] }
        let all = Box(items: Model.shared.items), prefix = path + "/"
        let mine = await Task.detached(priority: .userInitiated) {
            Box(items: all.items.filter { path.isEmpty || $0.folder == path || $0.folder.hasPrefix(prefix) }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
        }.value
        var s = FolderStats(path: path), going: Item?, first: Item?
        for i in mine.items where !i.user.hidden {
            s.videos += 1; s.seconds += i.info.duration
            if i.user.finished { s.watched += 1; continue }
            if i.inProgress { if going == nil || (i.user.lastPlayed ?? .distantPast) > (going!.user.lastPlayed ?? .distantPast) { going = i } }
            else if first == nil { first = i }
        }
        s.next = going ?? first; s.resuming = going != nil
        return s
    }
    private static func hours(_ sec: Double) -> (String, String) {
        sec >= 3600 ? (String(format: "%.1f", sec / 3600), "Hours") : (String(Int(sec / 60)), "Minutes")
    }
}

private struct Stat: View {
    let value: String, label: String
    var body: some View {
        VStack(spacing: 3) {
            Text(value).font(.system(size: 20, weight: .semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(Look.small).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }
}

/// The folder with its pictures in front, on a glow made from the first of them.
private struct Top: View {
    let items: [Item]; let folder: FolderCard?
    @State private var lead: (id: String, it: CGImage)?
    var body: some View {
        let shown = items.first.flatMap { f in lead.flatMap { $0.id == f.id ? $0.it : nil } ?? Washer.cached(f.id) }
        FolderCover(items: items, selected: false, symbol: folder.flatMap { $0.files > 0 && items.isEmpty ? ($0.count > 0 ? "film" : "doc.text") : nil }, kind: .plain)
            .frame(width: 190).frame(maxWidth: .infinity).padding(.top, 64).padding(.bottom, 4)
            .background(alignment: .top) { Wash(image: shown, tall: 380) }
            .task(id: items.first?.id) {
                guard let f = items.first, Washer.cached(f.id) == nil else { return }
                var got = Pictures.shared.cached(f); if got == nil { got = await Pictures.shared.load(f) }
                if Task.isCancelled { return }
                guard let i = got else { return }
                let g = await Washer.make(f.id, from: i); if !Task.isCancelled { withAnimation(Motion.fade) { lead = g.map { (f.id, $0) } } }
            }
    }
}
