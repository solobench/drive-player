import SwiftUI
import AppKit
import Accelerate
import ImageIO

/// A soft wash of the page's own pictures behind its top, fading into the window. The pictures are read small, blurred and faded
/// once, away from the main thread, into an image 64 points wide; the screen only ever stretches that.
struct PageWash: View {
    let items: [Item]
    @State private var made: CGImage?
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let key = items.map(\.id).joined(separator: " ")
        ZStack {
            if !Model.shared.picturesHidden, let i = made ?? Self.kept[key] {
                Image(decorative: i, scale: 1).resizable().interpolation(.high).opacity(scheme == .dark ? 0.5 : 0.38).transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity).frame(height: 460).allowsHitTesting(false).accessibilityHidden(true)
        .task(id: key) {
            if let i = Self.kept[key] { made = i; return }
            guard !items.isEmpty else { made = nil; return }
            let start = ContinuousClock.now, i = await Self.make(items, key)
            // Usually it is there while the page is still coming in, and is simply part of it. Only a late one needs a fade of its own.
            if !Task.isCancelled { withAnimation(.now - start > .milliseconds(150) ? Motion.fade : nil) { made = i } }
        }
    }
    @MainActor private static var kept: [String: CGImage] = [:], making: [String: Task<CGImage?, Never>] = [:]
    @MainActor private static func make(_ items: [Item], _ key: String) async -> CGImage? {
        if let i = kept[key] { return i }
        let files = items.map(\.thumbFile), work = making[key] ?? Task.detached(priority: .userInitiated) { paint(files) }; making[key] = work
        let i = await work.value; making[key] = nil; if kept.count > 60 { kept = [:] }; kept[key] = i; return i
    }
    /// Makes the colour of a page that is likely to be opened next.
    @MainActor static func warm(_ items: [Item]) { if !items.isEmpty, !Model.shared.picturesHidden { Task { _ = await make(items, items.map(\.id).joined(separator: " ")) } } }

    nonisolated static func paint(_ files: [URL]) -> CGImage? {
        let w = 64, h = 30, pictures = files.compactMap { u -> CGImage? in
            guard let s = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 96] as CFDictionary)
        }
        guard !pictures.isEmpty, let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = g.data else { return nil }
        let part = CGFloat(w) / CGFloat(pictures.count)
        for (k, p) in pictures.enumerated() {
            let box = CGRect(x: part * CGFloat(k), y: 0, width: part, height: CGFloat(h)), s = max(box.width / CGFloat(p.width), box.height / CGFloat(p.height)), size = CGSize(width: CGFloat(p.width) * s, height: CGFloat(p.height) * s)
            g.saveGState(); g.clip(to: box); g.draw(p, in: CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)); g.restoreGState()
        }
        var a = vImage_Buffer(data: data, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
        let spare = UnsafeMutableRawPointer.allocate(byteCount: w * h * 4, alignment: 16); defer { spare.deallocate() }
        var b = vImage_Buffer(data: spare, height: a.height, width: a.width, rowBytes: w * 4)
        for _ in 0..<2 {
            vImageTentConvolve_ARGB8888(&a, &b, nil, 0, 0, 21, 21, nil, vImage_Flags(kvImageEdgeExtend))
            vImageTentConvolve_ARGB8888(&b, &a, nil, 0, 0, 21, 21, nil, vImage_Flags(kvImageEdgeExtend))
        }
        // The fade is part of the picture, so nothing is masked while scrolling.
        let px = data.assumingMemoryBound(to: UInt8.self)
        for y in 0..<h {
            let t = 1 - Double(y) / Double(h - 1), fade = t * t * (3 - 2 * t)
            // It thins out to the right too, so it never ends in a hard line beside a scroll bar.
            for x in 0..<w * 4 { px[y * w * 4 + x] = UInt8(Double(px[y * w * 4 + x]) * fade * min(1, Double(w - 1 - x / 4) / 14)) }
        }
        return g.makeImage()
    }
}
