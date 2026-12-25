import SwiftUI
import AppKit

/// One choice of a right-click menu.
struct Choice { let title: String, symbol: String, run: @MainActor () -> Void }

/// What a right click offers, the most used first, in groups: playing, remembering, keeping, finding. The page's grid and its list share it.
@MainActor func choices(for item: Item) -> [[Choice]] {
    let m = Model.shared, kept = Kept.shared
    var play = [Choice(title: item.inProgress ? "Continue from \(clock(item.user.position))" : item.plays ? "Play" : "Open", symbol: item.plays ? "play.fill" : "arrow.up.forward.square") { PlayerWindow.play(item) }]
    if item.inProgress { play.append(Choice(title: "Play from the Beginning", symbol: "arrow.counterclockwise") { PlayerWindow.play(item, fromStart: true) }) }
    if item.plays { play.append(Choice(title: "Open in VLC", symbol: "arrow.up.forward.app") { openInVLC(item) }) }
    var mine = [Choice(title: item.user.favourite ? "Remove from Favourites" : "Add to Favourites", symbol: item.user.favourite ? "heart.slash" : "heart") { m.change(item, "Favourite") { $0.favourite.toggle() } }]
    if item.plays { mine.append(Choice(title: item.user.finished ? "Mark as Not Watched" : "Mark as Watched", symbol: item.user.finished ? "circle" : "checkmark.circle") { m.change(item, "Mark") { $0.finished.toggle(); $0.position = 0 } }) }
    if item.inProgress { mine.append(Choice(title: "Remove from Continue Watching", symbol: "xmark.circle") { m.change(item, "Remove") { $0.position = 0 } }) }
    mine.append(Choice(title: item.user.hidden ? "Show Again" : "Hide", symbol: item.user.hidden ? "eye" : "eye.slash") { m.change(item, "Hide") { $0.hidden.toggle() } })
    var keep: [Choice] = []
    if item.plays {
        if kept.isReady(item) { keep.append(Choice(title: "Remove from This Mac", symbol: "trash") { kept.remove(item) }) }
        else if kept.progress[item.id] != nil { keep.append(Choice(title: "Stop Saving to This Mac", symbol: "xmark.circle") { kept.cancel(item) }) }
        else { keep.append(Choice(title: "Keep on This Mac (\(item.sizeText))", symbol: "arrow.down.circle") { kept.keep(item) }) }
    }
    // Its folder is already open when the page is that folder, so the choice would do nothing.
    var find: [Choice] = []
    if !m.query.isEmpty || m.place != .folder(item.folder) { find.append(Choice(title: "Show Its Folder", symbol: "folder") { m.reveal(item) }) }
    find.append(Choice(title: "Show on Google Drive", symbol: "safari") { OtherFiles.web(item) })
    return [play, mine, keep, find].filter { !$0.isEmpty }
}

struct ItemMenu: View {
    let item: Item
    var body: some View {
        let groups = choices(for: item)
        ForEach(groups.indices, id: \.self) { g in
            if g > 0 { Divider() }
            ForEach(groups[g], id: \.title) { c in Button { c.run() } label: { Label(c.title, systemImage: c.symbol) } }
        }
    }
}

/// A folder has one thing to do.
struct FolderMenu: View {
    let path: String
    var body: some View { Button { Model.shared.query = ""; Model.shared.place = .folder(path) } label: { Label("Open", systemImage: "folder") } }
}

@MainActor func openInVLC(_ i: Item) {
    guard let app = VLC.appPath else { Model.shared.problem = .noVLC("VLC is not installed. Get it from videolan.org, then open this app again."); return }
    Stories.shared.hold(30)
    Task {
        guard let u = URL(string: await i.live()) else { return }
        _ = try? await NSWorkspace.shared.open([u], withApplicationAt: URL(fileURLWithPath: app), configuration: NSWorkspace.OpenConfiguration())
    }
}

// MARK: List page
