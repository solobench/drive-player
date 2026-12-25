import SwiftUI
import AppKit

/// A page with nothing on it: what it is for, what to do, one button.
struct NothingHere: View {
    @Bindable var model = Model.shared
    var body: some View { if Show.now == .all, !model.query.isEmpty, !model.searchHere { NothingFound(query: model.query) } else { let w = words; EmptyPage(head: w.head, text: w.text, icon: w.icon, button: w.button).frame(minHeight: 440) } }
    private var words: (head: String, text: String, icon: String, button: (String, () -> Void)?) {
        let show = Show.now
        if show != .all { return ("No “\(show.rawValue)” videos here", "Everything else on this page is still there.", "line.3.horizontal.decrease", ("Show All", { Show.now = .all })) }
        if !model.query.isEmpty { return ("Not in this folder", "It may be somewhere else on your Drive.", "magnifyingglass", ("Search the Whole Drive", { model.searchHere = false })) }
        let all = ("See All Videos", { model.place = .all })
        switch model.place {
        case .continuing: return ("Nothing half-watched", "Stop a video partway and it waits for you here.", "play.circle", all)
        case .favourites: return ("No favourites yet", "Click the heart on any video or photo to keep it here.", "heart", all)
        case .unwatched: return ("You’ve seen everything", "New videos show up here when they reach your Drive.", "checkmark.circle", all)
        case .hidden: return ("Nothing hidden", "To put something out of sight, right-click it and choose Hide.", "eye.slash", all)
        case .folder(let p) where !p.isEmpty:
            let up = ((p as NSString).deletingLastPathComponent as NSString).lastPathComponent
            return ("This folder is empty", "Anything you add to it on Google Drive appears here.", "folder", ("Go to “\(up.isEmpty ? "My Drive" : up)”", { model.goUp() }))
        default: return ("Nothing here yet", "Anything you add to Google Drive appears here.", "folder", ("Look Again", { Task { await Model.shared.refresh() } }))
        }
    }
}

struct EmptyPage: View {
    let head: String, text: String, icon: String; let button: (String, () -> Void)?
    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: icon).font(.system(size: 38, weight: .regular)).foregroundStyle(Color.accentColor).symbolRenderingMode(.hierarchical)
                .frame(width: 96, height: 96).background(Color.accentColor.opacity(0.13), in: .circle).accessibilityHidden(true)
            Text(head).font(.system(size: 26, weight: .bold)).multilineTextAlignment(.center).padding(.top, 22).accessibilityAddTraits(.isHeader)
            Text(text).font(Look.name.weight(.regular)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380).padding(.top, 8)
            if let button { Button(button.0, action: button.1).font(Look.name.weight(.semibold)).buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large).padding(.top, 22) }
        }.padding(.vertical, 30).frame(maxWidth: .infinity)
    }
}

/// A search that finds nothing offers the nearest word there is, and what was opened or added last, which is often what was meant.
private struct NothingFound: View {
    let query: String
    @State private var near: (for: String, word: String?)?
    var body: some View {
        let m = Model.shared, word = near?.for == query ? near?.word : nil
        VStack(alignment: .leading, spacing: 0) {
            EmptyPage(head: "Nothing called “\(query)”", text: word == nil ? "Try one word, or only its first few letters." : "The nearest name on your Drive is “\(word!)”.", icon: "magnifyingglass",
                      button: word.map { w in ("Search for “\(w)”", { m.query = w }) } ?? ("Look in My Drive", { m.query = ""; m.place = .folder("") }))
            let recent = Self.recent(m)
            if !recent.isEmpty {
                Heading(text: "Perhaps One of These").padding(.top, 20)
                HStack(alignment: .top, spacing: Look.gap) { ForEach(recent) { Cell(item: $0, style: .card).frame(maxWidth: .infinity) } }.padding(.top, 14)
            }
        }
        .task(id: query) {
            // Waits for a pause in the typing; the word before stays until then.
            try? await Task.sleep(for: .milliseconds(120)); guard !Task.isCancelled else { return }
            let q = query, names = m.files.map(\.title) + m.subfolders.map(\.name), w = await Task.detached(priority: .userInitiated) { Nearest.to(q, in: names) }.value
            if !Task.isCancelled { withAnimation(Motion.fade) { near = (q, w) } }
        }
    }
    /// Two opened last, then the newest.
    private static func recent(_ m: Model) -> [Item] {
        let opened = m.newest.filter { $0.user.lastPlayed != nil }.sorted { $0.user.lastPlayed! > $1.user.lastPlayed! }.prefix(2)
        return Array(opened) + m.newest.lazy.filter { i in !opened.contains(i) }.prefix(4 - opened.count)
    }
}
