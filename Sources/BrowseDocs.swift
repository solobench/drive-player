import SwiftUI
import AppKit

/// A document or a sound: Finder's icon, the whole name, and what it is. Wide and low, because there is no picture to show.
struct DocTile: View {
    let item: Item; let selected: Bool
    @State private var hover = false
    @Environment(\.found) private var found
    var body: some View {
        HStack(spacing: 14) {
            Image(nsImage: Look.icon(item.file)).resizable().scaledToFit().frame(width: 46, height: 46).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(Found.mark(item.file, found)).font(Look.name).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.leading)
                Text(note).font(Look.small).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14).frame(height: 76)
        .background(.primary.opacity(hover ? 0.09 : 0.05), in: .rect(cornerRadius: Look.radius))
        .overlay { if selected { RoundedRectangle(cornerRadius: Look.radius).strokeBorder(Color.accentColor, lineWidth: 3) } }
        .contentShape(.rect).onHover { hover = $0 }.animation(Motion.hover, value: hover)
        .gesture(TapGesture().onEnded { Model.shared.selection = item.id; if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { PlayerWindow.play(item) } })
        .contextMenu { ItemMenu(item: item) }.help(item.file)
        .accessibilityElement(children: .combine).accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton).accessibilityAction { PlayerWindow.play(item) }
    }
    private var note: String {
        let first = item.kind == .audio && !item.length.isEmpty ? item.length : Self.type(item.file)
        return [first, item.sizeText, item.added.formatted(.dateTime.day().month().year())].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }
    private static func type(_ file: String) -> String {
        let e = (file as NSString).pathExtension.lowercased()
        return switch e { case "": "Document"; case "doc", "docx": "Word"; case "xls", "xlsx": "Excel"; case "ppt", "pptx": "PowerPoint"; case "txt": "Text"; default: e.uppercased() }
    }
}
