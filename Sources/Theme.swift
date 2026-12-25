import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Shared measures. Colours, materials and controls are the system's own, so the app follows the Mac's
/// light or dark appearance and accent colour like Apple's apps do.
enum Look {
    static let radius: CGFloat = 14             // every picture and card
    static let edge: CGFloat = 32               // page margin, left and right
    static let gap: CGFloat = 24                // between cards
    static let section: CGFloat = 48            // between sections of a page
    static let spring = Animation.spring(response: 0.32, dampingFraction: 0.82)   // hover, selection, page changes
    static let quick = Animation.easeOut(duration: 0.14)
    static let title = Font.system(size: 36, weight: .bold)                        // page title
    static let heading = Font.system(size: 22, weight: .bold)                      // section heading
    static let name = Font.system(size: 14, weight: .medium)                       // card and folder names
    static let small = Font.system(size: 12.5)                                     // the one grey line under a name
    static let lift: CGFloat = 1.04             // how much a card grows under the pointer
    /// The thin inner edge of a picture: light on dark pages, dark on light ones.
    static let hairline = Color(nsColor: NSColor(name: nil) { $0.isDark ? .white.withAlphaComponent(0.14) : .black.withAlphaComponent(0.1) })
    static let folderIcon: NSImage = NSWorkspace.shared.icon(for: .folder)
    @MainActor private static var icons: [String: NSImage] = [:]
    @MainActor static func icon(_ file: String) -> NSImage {
        let e = (file as NSString).pathExtension.lowercased(); if let i = icons[e] { return i }
        let i = NSWorkspace.shared.icon(for: UTType(filenameExtension: e) ?? .data); icons[e] = i; return i
    }
}

private extension NSAppearance { var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua } }

/// Calm colours for videos without a picture. The words of the title choose one, so a series keeps its colour and it never changes.
enum Tint {
    private static let hues: [CGFloat] = [0.02, 0.08, 0.13, 0.3, 0.42, 0.5, 0.56, 0.61]
    private static let plates = hues.map { h in shade(light: (h, 0.12, 0.91), dark: (h, 0.4, 0.27)) }
    private static let inks = hues.map { h in shade(light: (h, 0.6, 0.32), dark: (h, 0.12, 0.92)) }
    private static let plain = Color(nsColor: .quaternarySystemFill)
    private static func shade(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { let c = $0.isDark ? dark : light; return NSColor(hue: c.0, saturation: c.1, brightness: c.2, alpha: 1) })
    }
    // Swift's own hash changes at every launch, so the letters are added up here.
    private static func pick(_ title: String) -> Int { Int(title.unicodeScalars.reduce(UInt32(7)) { CharacterSet.letters.contains($1) ? $0 &* 31 &+ $1.value : $0 } >> 3) % hues.count }
    static func plate(_ i: Item) -> Color { i.kind == .video ? plates[pick(i.title)] : plain }
    static func ink(_ i: Item) -> Color { inks[pick(i.title)] }
}

struct Heading: View {
    let text: String; var more: (() -> Void)?
    @State private var hover = false
    var body: some View {
        if let more {
            Button(action: more) { HStack(spacing: 5) { Text(text).font(Look.heading); Image(systemName: "chevron.right").font(.body.weight(.semibold)).foregroundStyle(.secondary).offset(x: hover ? 2 : 0) } }
                .buttonStyle(.plain).onHover { hover = $0 }.animation(.easeOut(duration: 0.15), value: hover)
        } else { Text(text).font(Look.heading) }
    }
}

/// The small outlined "4K" / "HD" mark.
struct Quality: View {
    let text: String
    var body: some View { Text(text).font(.system(size: 9, weight: .semibold)).padding(.horizontal, 3.5).padding(.vertical, 1).overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary, lineWidth: 1) } }
}

struct ProgressBar: View {
    let value: Double
    var body: some View { GeometryReader { g in ZStack(alignment: .leading) { Capsule().fill(.white.opacity(0.35)); Capsule().fill(.white).frame(width: max(3, g.size.width * value)) } }.frame(height: 3) }
}
