import SwiftUI
import AppKit
import ImageIO

/// Which picture of a card is showing. The preview reads it, so moving the pointer redraws the preview and not the card.
@MainActor @Observable final class Pointer {
    var slot = 3                                           // the picture showing, by its place in the video
    @ObservationIgnored var moved = Date.distantPast
    @ObservationIgnored private(set) var place = 3         // the one the pointer itself is on
    func move(to x: Double) { moved = Date(); place = min(Story.count - 1, max(0, Int(x * Double(Story.count)))); if place != slot { slot = place } }
}

/// The pictures from across a video, decoded away from the screen's thread and kept for the next time the pointer comes back.
@MainActor final class Frames {
    static let shared = Frames()
    /// Two videos' worth. A picture counts twice, because the screen keeps a copy of its own for as long as this one lives.
    private let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.totalCostLimit = 56_000_000; return c }()
    private func key(_ i: Item, _ n: Int) -> NSString { "\(i.id)/\(n)" as NSString }
    func has(_ i: Item, _ n: Int) -> Bool { cache.object(forKey: key(i, n)) != nil }
    /// The picture at `n`, or the closest one there is.
    func nearest(_ i: Item, _ n: Int) -> NSImage? {
        for d in 0..<Story.count { for k in d == 0 ? [n] : [n - d, n + d] { if let m = cache.object(forKey: key(i, k)) { return m } } }
        return nil
    }
    func load(_ i: Item, _ n: Int) async {
        guard !has(i, n) else { return }
        let u = Story.folder(i).appending(path: "\(n).jpg")
        let g = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 640, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
        }.value
        if let g { cache.setObject(NSImage(cgImage: g, size: .zero), forKey: key(i, n), cost: g.width * g.height * 8) }
    }
}

/// Flips through pictures from across the video while the pointer is on it.
struct HoverPreview: View {
    let item: Item; let pointer: Pointer
    @State private var arrived = 0                         // counts pictures the view was waiting for, so it looks again
    @State private var settled = false
    @Environment(\.accessibilityReduceMotion) private var calm
    var body: some View {
        let _ = arrived, at = pointer.slot, shown = Frames.shared.nearest(item, at)
        ZStack(alignment: .bottom) {
            // Until the first one arrives the card's own picture stays visible underneath, so nothing blinks.
            if let shown { Color.clear.overlay { Still(image: shown, behind: Pictures.shared.cached(item)) }.clipped().id(ObjectIdentifier(shown)).transition(.opacity) }
            Track(at: at).padding(.horizontal, 12).padding(.bottom, item.inProgress ? 22 : 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(Look.quick, value: shown != nil)
        .allowsHitTesting(false)
        // The one under the pointer first, then the ones either side. A pointer that only sweeps past waits, and so loads nothing.
        .task(id: at) {
            if !Frames.shared.has(item, at) {
                if !settled { try? await Task.sleep(for: .milliseconds(60)) }
                guard !Task.isCancelled else { return }
                await load(at)
            }
            if !settled { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            settled = true
            for d in 1..<Story.count { for k in [at - d, at + d] where (0..<Story.count).contains(k) {
                guard !Task.isCancelled else { return }
                await load(k)
            } }
        }
        // Pictures still being made for this video arrive one by one.
        .task {
            try? await Task.sleep(for: .milliseconds(250)); guard !Task.isCancelled, !Story.complete(item) else { return }
            await Stories.shared.show(item) { n, _ in Task { await load(n) } }
        }
        // Sliding the pointer chooses the picture, at once. When it rests they melt through one time, and end where the pointer is.
        .task {
            var seen = Date.distantPast, left = 0
            while !Task.isCancelled, !calm {
                try? await Task.sleep(for: .milliseconds(450)); if Task.isCancelled { return }
                if seen != pointer.moved { seen = pointer.moved; left = Story.count }
                guard left > 0, Date().timeIntervalSince(seen) > 1.2 else { continue }
                let r = (0..<Story.count).filter { Frames.shared.has(item, $0) }; guard r.count > 1 else { continue }
                left = min(left, r.count) - 1
                withAnimation(Look.quick) { pointer.slot = left == 0 ? pointer.place : r.first { $0 > pointer.slot } ?? r[0] }
            }
        }
        .onDisappear { Stories.shared.left(item) }
    }
    /// The view looks again only when the picture it wants was not there; the ones either side come in unseen.
    private func load(_ n: Int) async {
        let had = Frames.shared.has(item, pointer.slot); await Frames.shared.load(item, n); if !had { arrived += 1 }
    }
}

/// Where in the video the picture is from: one thin segment for each.
private struct Track: View {
    let at: Int
    var body: some View {
        HStack(spacing: 2) { ForEach(0..<Story.count, id: \.self) { n in Capsule().fill(.white.opacity(n == at ? 1 : 0.4)) } }
            .frame(height: 3).shadow(color: .black.opacity(0.4), radius: 1.5, y: 0.5)
    }
}
