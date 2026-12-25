import SwiftUI
import AppKit

extension EnvironmentValues {
    /// The words looked for, so a name can show where they are in it. Empty outside a search.
    @Entry var found: [String] = []
}

enum Found {
    static func words(_ q: String) -> [String] { q.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "_" }).map(String.init) }
    /// The letters that match stand out; the rest of the name steps back.
    static func mark(_ name: String, _ words: [String]) -> AttributedString {
        var a = AttributedString(name); var hits: [Range<String.Index>] = []
        for w in words { var from = name.startIndex; while let r = name.range(of: w, options: [.caseInsensitive, .diacriticInsensitive], range: from..<name.endIndex) { hits.append(r); from = r.upperBound } }
        if hits.isEmpty { return a }
        a.foregroundColor = .secondary
        for r in hits { if let r = Range(r, in: a) { a[r].foregroundColor = .primary; a[r].inlinePresentationIntent = .stronglyEmphasized } }
        return a
    }
}

/// How well a name fits what was typed: 0 is the very name, 1 starts with it, 2 has a word that starts with each word typed, 3 has the letters somewhere, 4 only its folder does.
struct Fitness {
    let words: [String], whole: String
    init(_ query: String) { words = plain(query).split(separator: " ").map(String.init); whole = words.joined(separator: " ") }
    func of(_ name: String) -> Int {
        if name == whole { return 0 }; if name.hasPrefix(whole) { return 1 }
        if words.allSatisfy({ w in name.hasPrefix(w) || name.contains(" " + w) }) { return 2 }
        return words.allSatisfy { name.contains($0) } ? 3 : 4
    }
    /// Tidied names are asked for at every letter, so each is folded once.
    @MainActor private static var names: [String: String] = [:]
    @MainActor static func name(_ i: Item) -> String { if let n = names[i.id] { return n }; let n = plain(i.title); names[i.id] = n; return n }
    /// Best first; equal ones stay in the order they came, which is newest first.
    @MainActor func sorted(_ l: [Item]) -> (items: [Item], best: Int) {
        var piles = [[Item]](repeating: [], count: 5); for i in l { piles[of(Self.name(i))].append(i) }
        return (piles.flatMap { $0 }, piles.firstIndex { !$0.isEmpty } ?? 5)
    }
}

/// The best match of a search, larger than the rest.
struct BestMatch: View {
    let item: Item?, folder: FolderCard?
    @Environment(\.found) private var found
    var body: some View {
        if let item {
            let on = Chosen.shared.mark(item.id).on
            Feature {
                Thumb(item: item, selected: on).gesture(TapGesture().onEnded { Model.shared.selection = item.id; if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { PlayerWindow.play(item) } }).contextMenu { ItemMenu(item: item) }
                    .accessibilityLabel(item.title).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton).accessibilityAction { PlayerWindow.play(item) }
            } words: {
                words(item.title, [item.detail, item.info.duration > 0 ? ShowHead.minutes(item.info.duration) : nil, item.folder.isEmpty ? nil : item.folder.replacingOccurrences(of: "/", with: " › ")])
                BigButton(text: item.inProgress ? "Resume" : "Play") { PlayerWindow.play(item) }.padding(.top, 20)
            }
        } else if let folder {
            let items = Model.shared.picturesHidden ? [] : (Covers.shared.picks[folder.path]?.items ?? []).filter { !$0.user.hidden && !$0.lost }
            Feature {
                FolderCover(items: items, selected: Chosen.shared.mark(folder.key).on, symbol: items.isEmpty ? "folder" : nil, kind: FolderKind.of(folder, items)).frame(maxWidth: 300).frame(maxWidth: .infinity)
                    .contentShape(.rect).gesture(TapGesture().onEnded { Model.shared.selection = folder.key; if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { open(folder) } })
                    .accessibilityLabel(folder.name).accessibilityAddTraits(.isButton).accessibilityAction { open(folder) }.opens(folder.path, Chosen.shared.mark(folder.key).on)
            } words: {
                words(folder.name, [folder.note]); BigButton(text: "Open Folder", icon: "folder.fill") { open(folder) }.padding(.top, 20)
            }
        }
    }
    @ViewBuilder private func words(_ name: String, _ line: [String?]) -> some View {
        Text("Best Match").font(Look.small.weight(.semibold)).foregroundStyle(.secondary)
        Text(Found.mark(name, found)).font(.system(size: 28, weight: .bold)).lineLimit(2).padding(.top, 5)
        Text(line.compactMap { $0 }.joined(separator: "  ·  ")).font(Look.name.weight(.regular)).foregroundStyle(.secondary).lineLimit(2).padding(.top, 6)
    }
    private func open(_ f: FolderCard) { Model.shared.query = ""; Model.shared.place = .folder(f.path) }
}

/// The nearest word on the Drive to one that finds nothing.
enum Nearest {
    /// How many letters must be added, dropped, changed or swapped to turn one word into the other. Stops counting past `most`.
    static func steps(_ a: [UInt8], _ b: [UInt8], _ most: Int) -> Int {
        if abs(a.count - b.count) > most { return most + 1 }
        var two = [Int](), one = Array(0...b.count)
        for i in 1...max(1, a.count) where i <= a.count {
            var row = [i] + [Int](repeating: 0, count: b.count)
            for j in 1...max(1, b.count) where j <= b.count {
                row[j] = min(one[j] + 1, row[j - 1] + 1, one[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { row[j] = min(row[j], two[j - 2] + 1) }
            }
            if row.min()! > most { return most + 1 }
            two = one; one = row
        }
        return one[b.count]
    }
    /// What to look for instead: every word that is not on the Drive is replaced by the nearest that is.
    static func to(_ query: String, in names: [String]) -> String? {
        var seen: [String: Int] = [:]
        for n in names { for w in plain(n).split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where w.count > 2 { seen[String(w), default: 0] += 1 } }
        let typed = plain(query).split(separator: " ").map(String.init).filter { $0.count > 2 }; if typed.isEmpty { return nil }
        var changed = false, out: [String] = []
        for t in typed {
            if seen.keys.contains(where: { $0.contains(t) }) { out.append(t); continue }
            let a = Array(t.utf8), most = a.count < 5 ? 1 : a.count < 8 ? 2 : 3
            var best: (word: String, off: Int, often: Int)?
            for (w, often) in seen {
                let b = Array(w.utf8), off = min(steps(a, b, most), b.count > a.count ? steps(a, Array(b.prefix(a.count)), most) : .max)
                if off <= most, best == nil || off < best!.off || off == best!.off && (often > best!.often || often == best!.often && w < best!.word) { best = (w, off, often) }
            }
            if let best { out.append(best.word); changed = true }
        }
        let new = out.joined(separator: " "); if !changed || new.isEmpty { return nil }
        // Two good words may still never meet in one name.
        let keys = names.map(plain); if keys.contains(where: { k in out.allSatisfy(k.contains) }) { return new }
        return out.first { w in !typed.contains(w) }
    }
}
