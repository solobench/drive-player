import SwiftUI
import AppKit

/// Something worth the top of a page: a large picture on the left, words and buttons on the right.
struct Feature<Art: View, Words: View>: View {
    @ViewBuilder let art: Art; @ViewBuilder let words: Words
    var body: some View {
        HStack(alignment: .center, spacing: 32) {
            art.frame(minWidth: 200, maxWidth: 430)
            VStack(alignment: .leading, spacing: 0) { words }.frame(minWidth: 230, maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A folder of episodes: one season, or a show with its seasons in folders. Knows where the owner is in it.
struct ShowPage {
    let name: String, part: String, episodes: [Item], next: Item?, seen: Int
    /// Season and episode from the tidied "S01E02".
    static func number(_ i: Item) -> (season: Int, episode: Int)? {
        guard let d = i.detail, d.first == "S", let e = d.firstIndex(of: "E"), let s = Int(d[d.index(after: d.startIndex)..<e]), let n = Int(d[d.index(after: e)...].prefix { $0.isNumber }) else { return nil }
        return (s, n)
    }
    static func inOrder(_ l: [Item]) -> [Item] { l.map { (number($0) ?? (999, 999), $0) }.sorted { $0.0 < $1.0 }.map(\.1) }

    /// The show's name: what stands before the number in "Small Hours S01E02 Pilot".
    private static func show(_ i: Item) -> String {
        let t = i.title; guard let d = i.detail, let r = t.range(of: d) else { return t }
        return t[..<r.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " -–·:"))
    }

    @MainActor static func here(_ m: Model) -> ShowPage? {
        guard case .folder(let p) = m.place, !p.isEmpty, m.query.isEmpty else { return nil }
        let direct = m.items.filter { $0.folder == p }, all = direct.isEmpty && !m.subfolders.isEmpty && m.subfolders.count < 40 ? m.items.filter { $0.path.hasPrefix(p + "/") } : direct
        let list = all.filter { !$0.user.hidden }, eps = list.filter { number($0) != nil }
        guard eps.count > 1, eps.count * 5 >= list.count * 4, let title = eps.first.map(show), eps.allSatisfy({ show($0) == title }) else { return nil }
        let order = inOrder(eps), seasons = Set(order.map { number($0)!.season }).sorted()
        // The one half watched last, else the first not seen after the last one seen, else the first not seen at all.
        let after = order.lastIndex { $0.user.finished }.map { order[($0 + 1)...] } ?? order[...]
        let next = order.filter(\.inProgress).max { ($0.user.lastPlayed ?? .distantPast) < ($1.user.lastPlayed ?? .distantPast) } ?? after.first { !$0.user.finished } ?? order.first { !$0.user.finished }
        return ShowPage(name: title.isEmpty ? m.placeName : title, part: seasons.count == 1 ? "Season \(seasons[0])" : "\(seasons.count) seasons", episodes: order, next: next, seen: order.count { $0.user.finished })
    }
}

/// The top of a folder of episodes: what comes next, with one button that plays it.
struct ShowHead: View {
    let show: ShowPage
    var body: some View {
        let next = show.next ?? show.episodes[0], n = ShowPage.number(next)!, many = Set(show.episodes.map { ShowPage.number($0)!.season }).count > 1
        let which = many ? "Season \(n.season), Episode \(n.episode)" : "Episode \(n.episode)"
        Feature { Thumb(item: next, selected: false).gesture(TapGesture(count: 2).onEnded { PlayerWindow.play(next) }).contextMenu { ItemMenu(item: next) }.accessibilityLabel(which) } words: {
            Text(show.name).font(Look.title).lineLimit(2).accessibilityAddTraits(.isHeader)
            Text("\(show.part), \(show.episodes.count) episodes").font(Look.name).foregroundStyle(.secondary).padding(.top, 4)
            HStack(spacing: 10) {
                Capsule().fill(.primary.opacity(0.14)).frame(width: 150, height: 5).overlay(alignment: .leading) { Capsule().fill(Color.accentColor).frame(width: show.seen > 0 ? max(5, 150 * Double(show.seen) / Double(show.episodes.count)) : 0) }
                Text(show.seen == 0 && !next.inProgress ? "None watched yet" : show.next == nil ? "All watched" : "\(show.seen) of \(show.episodes.count) watched").font(Look.small).foregroundStyle(.secondary).monospacedDigit()
            }.padding(.top, 14).accessibilityElement(children: .combine)
            HStack(spacing: 12) {
                BigButton(text: next.inProgress ? "Resume \(which)" : show.next == nil ? "Watch Again" : "Play \(which)") { PlayerWindow.play(next, fromStart: show.next == nil) }
                if next.inProgress, next.info.duration > next.user.position { Text("\(Self.minutes(next.info.duration - next.user.position)) left").font(Look.small).foregroundStyle(.secondary) }
            }.padding(.top, 22)
        }
    }
    static func minutes(_ s: Double) -> String { let m = max(1, Int((s / 60).rounded())); return m < 60 ? "\(m) min" : m % 60 == 0 ? "\(m / 60) hr" : "\(m / 60) hr \(m % 60) min" }
}

/// The one large button of a page.
struct BigButton: View {
    let text: String; var icon = "play.fill"; let act: () -> Void
    var body: some View { Button(action: act) { Label(text, systemImage: icon).font(Look.name.weight(.semibold)).padding(.horizontal, 6) }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large) }
}
