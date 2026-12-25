import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Small pictures of photos. Most camera photos carry a tiny copy of themselves near the start of the file,
/// so a short read is enough; the rest are fetched whole, which is quick because they are small.
enum PhotoThumb {
    /// `heard` is told how much has come, about twenty times in all.
    static func fetch(_ path: String, _ size: Int64, _ count: Int, hold: PhotoHold? = nil, heard: (@Sendable (Int) -> Void)? = nil) async -> Data? {
        await withCheckedContinuation { c in onOwnThread {
            let k = Connection(path: path, from: 0, port: Connection.answers(LeanServer.port) ? LeanServer.port : Server.port, wait: 20, to: Int64(count) - 1)
            guard hold?.take(k) ?? true else { c.resume(returning: nil); return }
            defer { hold?.leave() }
            guard k.open(), k.status == 206 || k.status == 200 else { c.resume(returning: nil); return }
            var d = Data(count: count), n = 0, told = 0
            d.withUnsafeMutableBytes { b in let p = b.bindMemory(to: UInt8.self).baseAddress!; while n < count { let r = k.read(p + n, count - n); if r <= 0 { break }; n += r; if n > told { told = n + count / 20; heard?(n) } } }
            c.resume(returning: n == count || Int64(n) >= size ? d.prefix(n) : nil)
        } }
    }
    static func make(_ path: String, _ size: Int64, to: URL) async -> Bool {
        guard size > 0 else { return false }
        if size > 1_500_000, let head = await fetch(path, size, Int(min(size, 65536))), let (small, turn, shape) = inner(head), save(small, to, turn: turn, shape: shape) { return true }
        guard size < 60_000_000, let all = await fetch(path, size, Int(size)) else { return false }
        return save(all, to, turn: nil, shape: nil)
    }
    private static func save(_ d: Data, _ to: URL, turn: Int?, shape: Double?) -> Bool {
        guard let s = CGImageSourceCreateWithData(Data(d) as CFData, nil),
              var i = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: turn == nil, kCGImageSourceThumbnailMaxPixelSize: 512] as CFDictionary) else { return false }
        // Cameras put black bars around the small copy when the photo is not 4:3. They are cut away here.
        let w = Double(i.width), h = Double(i.height)
        if let shape, abs(shape / (w / h) - 1) > 0.03 {
            let size = shape > w / h ? CGSize(width: w, height: (w / shape).rounded(.down) - 2) : CGSize(width: (h * shape).rounded(.down) - 2, height: h)
            if size.width > 8, size.height > 8, let c = i.cropping(to: CGRect(x: ((w - size.width) / 2).rounded(), y: ((h - size.height) / 2).rounded(), width: size.width, height: size.height)) { i = c }
        }
        return write(i, to, turn: turn ?? 1)
    }
    private static func write(_ i: CGImage, _ to: URL, turn: Int) -> Bool {
        let d = NSMutableData(); guard let o = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        var p: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.7]; if turn > 1 { p[kCGImagePropertyOrientation] = turn }
        CGImageDestinationAddImage(o, i, p as CFDictionary); return CGImageDestinationFinalize(o) && (try? (d as Data).write(to: to, options: .atomic)) != nil
    }
    /// Once a photo is here in full, its small picture is made again from it, unless that one is already good.
    static func improve(_ to: URL, with i: CGImage) -> Bool {
        if let s = CGImageSourceCreateWithURL(to as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any], max(p[kCGImagePropertyPixelWidth] as? Int ?? 0, p[kCGImagePropertyPixelHeight] as? Int ?? 0) >= 480 { return false }
        let k = min(1, 640 / Double(max(i.width, i.height))), w = max(1, Int(Double(i.width) * k)), h = max(1, Int(Double(i.height) * k))
        guard let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
        g.interpolationQuality = .high; g.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
        return g.makeImage().map { write($0, to, turn: 1) } ?? false
    }
    /// The small copy inside a camera photo, which way up the photo is, and its true width over height. Every position is checked before it is read.
    static func inner(_ d: Data) -> (Data, Int, Double?)? {
        let b = [UInt8](d); guard b.count > 32, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
        var p = 2
        while p + 10 < b.count, b[p] == 0xFF {
            let len = Int(b[p + 2]) << 8 | Int(b[p + 3]); guard len >= 2 else { return nil }
            if b[p + 1] == 0xE1, b[p + 4] == 0x45, b[p + 5] == 0x78, b[p + 6] == 0x69, b[p + 7] == 0x66 {
                let t = p + 10; guard t + 8 < b.count else { return nil }; let little = b[t] == 0x49
                func n16(_ o: Int) -> Int { guard o >= 0, o + 1 < b.count else { return 0 }; return little ? Int(b[o]) | Int(b[o + 1]) << 8 : Int(b[o]) << 8 | Int(b[o + 1]) }
                func n32(_ o: Int) -> Int { little ? n16(o) | n16(o + 2) << 16 : n16(o) << 16 | n16(o + 2) }
                func tags(_ at: Int) -> ([Int: Int], Int) { var out: [Int: Int] = [:]; let n = min(n16(at), 200); for k in 0..<n { let e = at + 2 + k * 12; out[n16(e)] = n16(e + 2) == 3 ? n16(e + 8) : n32(e + 8) }; return (out, n32(at + 2 + n * 12)) }
                let (main, next) = tags(t + n32(t + 4)); guard next > 0 else { return nil }
                let (small, _) = tags(t + next); guard let o = small[0x201], let n = small[0x202], n > 500, o >= 0, t + o + n <= b.count, b[t + o] == 0xFF, b[t + o + 1] == 0xD8 else { return nil }
                let more = main[0x8769].map { tags(t + $0).0 } ?? [:], w = more[0xA002] ?? 0, h = more[0xA003] ?? 0
                return (Data(b[(t + o)..<(t + o + n)]), (1...8).contains(main[0x112] ?? 1) ? main[0x112] ?? 1 : 1, w > 0 && h > 0 ? Double(w) / Double(h) : nil)
            }
            p += 2 + len
        }
        return nil
    }
}

/// The place for the photo that is open. It looks that up for itself, so opening one does not go through the whole window again.
struct PhotoLayer: View { var body: some View { if let v = Model.shared.viewing { PhotoViewer(item: v).ignoresSafeArea() } } }

/// One photo filling the window. It grows out of its place on the page and goes back there.
struct PhotoViewer: View {
    let item: Item
    private let model = Model.shared
    @State private var desk = PhotoDesk.take()
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let up = desk.landed, shown = desk.awake && !desk.leaving, now = desk.item ?? item
        ZStack {
            PhotoStageView(stage: desk.stage).accessibilityElement().accessibilityAddTraits(.isImage).accessibilityLabel(now.file)
            if let t = desk.trouble, !desk.leaving { PhotoWords(desk: desk, item: now, trouble: t).frame(maxHeight: .infinity, alignment: PhotoTiles.shared.cached(now) == nil ? .center : .bottom).padding(.bottom, 100).padding(.top, 100).transition(.opacity) }
        }
        .overlay(alignment: .top) { if up { PhotoBar(desk: desk, item: now).opacity(shown ? 1 : 0).allowsHitTesting(shown) } }
        .overlay(alignment: .bottom) { if up, desk.list.count > 1, !model.picturesHidden { PhotoFilm(desk: desk).padding(.bottom, 16).opacity(shown ? 1 : 0).allowsHitTesting(shown) } }
        .overlay { if up { HStack { arrow("chevron.left", "Previous", -1, desk.k > 0); Spacer(); arrow("chevron.right", "Next", 1, desk.k + 1 < desk.list.count) }.padding(14).opacity(shown ? 1 : 0) } }
        .overlay(alignment: .topTrailing) { if desk.info { PhotoInfo(item: now, facts: desk.facts).padding(.top, 106).padding(.trailing, 14).transition(.opacity) } }
        .onContinuousHover { p in if case .active(let q) = p { desk.stir(q.y < 108 || q.y > desk.stage.bounds.height - 90) } }
        .background { if desk.alone, !desk.leaving { NoToolbar() } }
        .background { Keys { code in
            // Half way out, Space and Return bring the photo back; everything else is for the page again.
            if desk.leaving { if [49, 36, 76].contains(code) { desk.back(now); return true }; return code == 53 }
            switch code {
            case 53, 49, 36, 76: desk.close()                // Esc, Space, Return
            case 123, 126: desk.go(-1)                       // left, up
            case 124, 125: desk.go(1)                        // right, down
            case 115: desk.jump(0)                           // Home
            case 119: desk.jump(desk.list.count - 1)         // End
            case 24, 69: desk.stage.nudge(1.4)               // plus
            case 27, 78: desk.stage.nudge(1 / 1.4)           // minus
            case 34: withAnimation(Look.quick) { desk.info.toggle() }   // I
            default: return false
            }
            return true
        } }
        .allowsHitTesting(!desk.leaving)
        .onAppear { desk.open(item, still: still) }.onDisappear { desk.end() }
        .onChange(of: item.id) { desk.turn(to: item) }
        .onChange(of: model.picturesHidden) { _, h in if h { model.viewing = nil } }
    }
    @ViewBuilder private func arrow(_ n: String, _ t: String, _ d: Int, _ on: Bool) -> some View {
        if on { Button { desk.go(d) } label: { Image(systemName: n).font(.system(size: 17, weight: .semibold)).frame(width: 40, height: 40).contentShape(.circle) }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle).help(t).accessibilityLabel(t) }
    }
}

/// The name and date in the middle, close on the left, everything else on the right.
private struct PhotoBar: View {
    let desk: PhotoDesk, item: Item
    var body: some View {
        ZStack {
            HStack(spacing: 10) {
                VStack(spacing: 1) {
                    Text(item.file).font(Look.name).lineLimit(1).truncationMode(.middle)
                    Text(line).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
                if let p = desk.part { Ring(part: p).transition(.opacity) }
            }.frame(maxWidth: 380).fixedSize(horizontal: true, vertical: false).padding(.horizontal, 18).frame(height: 42).glassEffect(.regular, in: .capsule)
            HStack {
                button("xmark", "Close") { desk.close() }.glassEffect(.regular.interactive(), in: .circle)
                Spacer()
                HStack(spacing: 0) {
                    button(item.user.favourite ? "heart.fill" : "heart", item.user.favourite ? "Remove from Favourites" : "Add to Favourites") { Model.shared.change(item, "Favourite") { $0.favourite.toggle() } }
                    button("info.circle", "About This Photo") { withAnimation(Look.quick) { desk.info.toggle() } }
                    button("arrow.up.forward.square", "Open the Original") { OtherFiles.open(item) }
                }.padding(.horizontal, 4).glassEffect(.regular.interactive(), in: .capsule)
            }.padding(.horizontal, 14)
        }.padding(.top, 54)   // under the window's title bar, which keeps every click that lands on it
    }
    private var line: String {
        let date = (desk.facts?.taken ?? item.added).formatted(.dateTime.day().month(.wide).year().hour().minute())
        return desk.list.count > 1 ? "\(date)  ·  \(desk.k + 1) of \(desk.list.count)" : date
    }
    private func button(_ n: String, _ t: String, _ f: @escaping () -> Void) -> some View { Button(action: f) { Image(systemName: n).font(.system(size: 15, weight: .medium)).frame(width: 42, height: 42).contentShape(.rect) }.buttonStyle(.plain).help(t).accessibilityLabel(t) }
}
/// How much of the photo is here. It turns slowly on the spot until the first of it arrives.
private struct Ring: View {
    let part: Double
    var body: some View {
        Circle().stroke(.primary.opacity(0.15), lineWidth: 2.5).overlay { Circle().trim(from: 0, to: max(0.06, part)).stroke(.primary.opacity(0.7), style: .init(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90)) }
            .frame(width: 16, height: 16).animation(Look.quick, value: part).accessibilityLabel("Loading")
    }
}

/// The photos before and after this one. Click one, or scroll along the strip.
private struct PhotoFilm: View {
    let desk: PhotoDesk
    private static let side: CGFloat = 46, gap: CGFloat = 3, reach = 8
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let l = desk.list, k = desk.k, all = l.count <= Self.reach * 2 + 1
        // The photo stays in the middle, except near either end, where the strip stops so that no glass is empty.
        let c = all ? k : min(l.count - 1 - Self.reach, max(Self.reach, k)), from = all ? 0 : max(0, c - Self.reach - 1), to = all ? l.count - 1 : min(l.count - 1, c + Self.reach + 1)
        let pitch = Self.side + Self.gap, width = pitch * CGFloat(all ? l.count : Self.reach * 2 + 1) - Self.gap
        HStack(spacing: Self.gap) {
            ForEach(l[from...to]) { i in
                PhotoArt(item: i).frame(width: Self.side, height: Self.side).clipShape(.rect(cornerRadius: 5))
                    .overlay { if i == l[k] { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 3) } }
                    .contentShape(.rect).onTapGesture { if let n = l.firstIndex(of: i) { desk.jump(n) } }.transition(.identity)
            }
        }
        .offset(x: all ? 0 : CGFloat((to - c) - (c - from)) * pitch / 2).frame(width: width, height: Self.side).clipShape(.rect(cornerRadius: 5))
        .animation(still ? nil : Look.quick, value: k)
        .padding(6).glassEffect(.regular, in: .rect(cornerRadius: Look.radius)).background { Wheel { desk.go($0) } }
        .accessibilityElement(children: .ignore).accessibilityLabel("Photo \(k + 1) of \(l.count)").accessibilityAdjustableAction { desk.go($0 == .increment ? 1 : -1) }
    }
}
/// Turns scrolling over a view into steps.
private struct Wheel: NSViewRepresentable {
    let step: (Int) -> Void
    final class Spot: NSView {
        var step: (Int) -> Void = { _ in }; private var monitor: Any?, sum: CGFloat = 0
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                guard let self, e.window === self.window, bounds.contains(convert(e.locationInWindow, from: nil)) else { return e }
                if e.phase == .began { sum = 0 }
                let d = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? e.scrollingDeltaX : e.scrollingDeltaY
                sum -= e.hasPreciseScrollingDeltas ? d / 40 : d > 0 ? 1 : d < 0 ? -1 : 0
                let n = Int(sum); if n != 0 { sum -= CGFloat(n); step(n) }; return nil
            }
        }
    }
    func makeNSView(context: Context) -> Spot { Spot() }
    func updateNSView(_ v: Spot, context: Context) { v.step = step }
    static func dismantleNSView(_ v: Spot, coordinator: ()) { v.removeFromSuperview() }
}

private struct PhotoInfo: View {
    let item: Item, facts: PhotoFacts?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.file).font(Look.name).lineLimit(2).truncationMode(.middle)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                if let t = facts?.taken { row("Taken", t.formatted(date: .long, time: .shortened)) }
                if let f = facts, f.width > 0 { row("Picture", "\(f.width) × \(f.height)") }
                row("File", item.sizeText)
                if let f = facts { if !f.camera.trimmingCharacters(in: .whitespaces).isEmpty { row("Camera", f.camera) }; if !f.lens.isEmpty { row("Lens", f.lens) }; if !f.exposure.isEmpty { row("Exposure", f.exposure) } }
                row("Added", item.added.formatted(date: .long, time: .omitted)); row("Folder", item.folder.isEmpty ? "My Drive" : item.folder)
            }.font(Look.small)
        }.textSelection(.enabled).padding(16).frame(width: 300, alignment: .leading).background(.regularMaterial, in: .rect(cornerRadius: Look.radius))
    }
    private func row(_ a: String, _ b: String) -> some View { GridRow { Text(a).foregroundStyle(.secondary); Text(b).lineLimit(3) } }
}

/// One calm sentence when a photo cannot be shown, and a way on.
private struct PhotoWords: View {
    let desk: PhotoDesk, item: Item, trouble: PhotoStore.Trouble
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: say.icon).font(.system(size: 26, weight: .medium)).foregroundStyle(.secondary)
            Text(say.text).font(Look.name).multilineTextAlignment(.center).frame(maxWidth: 360).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if trouble == .away { Button("Try Again") { desk.again() }.buttonStyle(.borderedProminent) }
                else { Button("Show on Google Drive") { OtherFiles.web(item) }; if desk.k + 1 < desk.list.count { Button("Next Photo") { desk.go(1) }.buttonStyle(.borderedProminent) } }
            }.buttonBorderShape(.capsule).controlSize(.large)
        }.padding(24).background(.regularMaterial, in: .rect(cornerRadius: Look.radius))
    }
    private var say: (icon: String, text: String) {
        switch trouble {
        case .lost: ("icloud.slash", "Google Drive can’t find this photo, usually because two folders in the same place share a name.")
        case .broken: ("photo.badge.exclamationmark", "This file is damaged, or it is a kind of photo this Mac can’t show.")
        case .empty: ("photo", "This file is empty on Google Drive, so there is nothing to show.")
        case .large: ("photo", "This photo is too big to show here (\(item.sizeText)).")
        case .away: ("wifi.slash", "Google Drive isn’t answering right now.")
        }
    }
}

/// Takes the window's toolbar off the photo. Only its view is hidden: taking the bar itself away would move the page behind and the window's buttons.
private struct NoToolbar: NSViewRepresentable {
    final class Spot: NSView {
        private weak var held: NSWindow?; private var bars: [NSView] = [], clear = false, bar = false, title = NSWindow.TitleVisibility.visible
        override func viewDidMoveToWindow() {
            if let w = window, held == nil {
                held = w; title = w.titleVisibility; clear = w.titlebarAppearsTransparent; w.titleVisibility = .hidden; w.titlebarAppearsTransparent = true
                bars = w.standardWindowButton(.closeButton)?.superview?.subviews.filter { !$0.isHidden && $0.className.contains("Toolbar") } ?? []
                bars.forEach { b in fade(b, 0) { b.isHidden = true } }
                if bars.isEmpty { bar = w.toolbar?.isVisible ?? false; w.toolbar?.isVisible = false }
            } else if window == nil, let w = held { held = nil; bars.forEach { $0.isHidden = false; fade($0, 1) {} }; if bar { w.toolbar?.isVisible = true }; w.titleVisibility = title; w.titlebarAppearsTransparent = clear }
        }
    }
    func makeNSView(context: Context) -> Spot { Spot() }
    func updateNSView(_ v: Spot, context: Context) {}
}
@MainActor private func fade(_ v: NSView, _ a: CGFloat, then: @escaping @MainActor () -> Void) { NSAnimationContext.runAnimationGroup { $0.duration = 0.16; v.animator().alphaValue = a } completionHandler: { MainActor.assumeIsolated { if v.alphaValue == a { then() } } } }

/// Hears keys for as long as it is on screen, whatever was clicked last, and only in its own window.
struct Keys: NSViewRepresentable {
    let press: (UInt16) -> Bool
    final class Ear: NSView {
        var press: (UInt16) -> Bool = { _ in false }; private var monitor: Any?
        override func viewDidMoveToWindow() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, e.window === self.window, e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return e }
                return self.press(e.keyCode) ? nil : e
            }
        }
    }
    func makeNSView(context: Context) -> Ear { let v = Ear(); v.press = press; return v }
    func updateNSView(_ v: Ear, context: Context) { v.press = press }
    static func dismantleNSView(_ v: Ear, coordinator: ()) { v.removeFromSuperview() }
}
