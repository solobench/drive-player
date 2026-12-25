import SwiftUI
import AppKit

/// A folder. A folder of exactly one video is that film, as the card the videos use. Others are folders with pictures standing
/// in them, or the blue folder with a symbol for what is inside.
struct FolderTile: View {
    let folder: FolderCard; var selected = false
    var body: some View {
        if let film = folder.film { LoneFilm(film: film, selected: selected) } else { shelf }
    }
    private var shelf: some View {
        let covers = Covers.shared, pick = covers.picks[folder.path], items = Model.shared.picturesHidden ? [] : (pick?.items ?? []).filter { !$0.user.hidden && !$0.lost }
        // The covers are chosen a moment after the list opens; until then a folder with videos keeps its place.
        let waiting = !covers.ready && folder.count > 0 && !Model.shared.picturesHidden, kind = FolderKind.of(folder, items)
        return TileBody(name: folder.name, note: note(pick, kind), selected: selected, plain: false, ratio: FolderCover.ratio, leading: true) {
            FolderCover(items: items, selected: selected, symbol: waiting ? nil : symbol(pick, items), kind: kind).opacity(folder.files == 0 ? 0.55 : 1)
        }
        .gesture(TapGesture().onEnded { Model.shared.selection = folder.key; if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { open() } })
        .modifier(Press())
        .contextMenu { Button("Open") { open() } }
        .accessibilityElement(children: .combine).accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton).accessibilityAction { open() }
    }
    private func open() { Model.shared.query = ""; Model.shared.place = .folder(folder.path) }
    /// What the front shows when no picture does: nothing for an empty folder, which stays quiet.
    private func symbol(_ pick: CoverPick?, _ items: [Item]) -> String? {
        guard items.isEmpty, folder.files > 0 else { return nil }
        return folder.count > 0 ? "film" : (pick?.photos ?? 0) > 0 ? "photo" : (pick?.sounds ?? 0) * 2 >= folder.files ? "music.note" : "doc.text"
    }
    private func note(_ pick: CoverPick?, _ kind: FolderKind) -> String {
        func n(_ k: Int, _ w: String) -> String { "\(k) \(w)\(k == 1 ? "" : "s")" }
        switch kind {
        case .series: return folder.folders > 0 ? n(folder.folders, "season") : n(folder.count, "episode")
        case .season: return n(folder.count, "episode")
        case .plain: return folder.here > 0 ? n(folder.here, "video") : folder.folders > 0 ? n(folder.folders, "folder") : (pick?.photos ?? 0) > 0 ? n(pick!.photos, "photo") : folder.files > 0 ? n(folder.files, "item") : "Empty"
        }
    }
}

/// A film that lives alone in its folder. It looks up for itself whether it is selected, so a click redraws this card and not the page.
private struct LoneFilm: View {
    let film: Item; let selected: Bool
    var body: some View { Card(item: film, selected: selected || Model.shared.selection == film.id) }
}

/// Whether the pointer is over the tile that holds this picture, so a folder's pictures can rise with it.
private struct TileHoverKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues { var tileHover: Bool { get { self[TileHoverKey.self] } set { self[TileHoverKey.self] = newValue } } }

/// The shared frame: a picture of one fixed shape, so names line up along a row, then the name and one grey line.
struct TileBody<Art: View>: View {
    let name: String, note: String, selected: Bool, plain: Bool; var ratio: CGFloat = 1.46, leading = false; @ViewBuilder let art: Art
    @State private var lift = Lift()
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        VStack(alignment: leading ? .leading : .center, spacing: 9) {
            Color.clear.aspectRatio(ratio, contentMode: .fit).overlay { art.environment(\.tileHover, lift.on) }
                .background { if plain && selected { RoundedRectangle(cornerRadius: Look.radius).fill(.quaternary).aspectRatio(1.1, contentMode: .fit) } }
                .scaleEffect(lift.on && !still ? Look.lift : 1)
            VStack(alignment: leading ? .leading : .center, spacing: 3) {
                Text(name).font(Look.name).lineLimit(2).multilineTextAlignment(leading ? .leading : .center).truncationMode(.middle).padding(.horizontal, leading ? 2 : 7).padding(.vertical, 1)
                    .background(selected ? Color.accentColor : .clear, in: .rect(cornerRadius: 6)).foregroundStyle(selected ? .white : .primary)
                Text(note).font(Look.small).foregroundStyle(.secondary).lineLimit(1)
            }
        }.frame(maxWidth: .infinity, alignment: leading ? .leading : .center).contentShape(.rect).onHover { lift.set($0) }.onDisappear { lift.set(false) }
            .animation(Look.quick, value: lift.on).animation(Look.quick, value: selected).help(name)
    }
}
