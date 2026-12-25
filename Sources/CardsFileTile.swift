import SwiftUI
import AppKit

/// Any other file, with the icon Finder would give it.
struct FileTile: View {
    let item: Item; let selected: Bool
    var body: some View {
        TileBody(name: item.file, note: item.sizeText, selected: selected, plain: true) { Image(nsImage: Look.icon(item.file)).resizable().scaledToFit().frame(maxHeight: 86) }
            .gesture(TapGesture().onEnded { Model.shared.selection = item.id; if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { PlayerWindow.play(item) } })
            .contextMenu { ItemMenu(item: item) }.accessibilityElement(children: .combine).accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton).accessibilityAction { PlayerWindow.play(item) }
    }
}
