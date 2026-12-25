import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// One line of the list: a folder, a film that lives alone in its folder (shown as the film), or a file. It only points at
/// what it shows. The words are looked up when the row is drawn, so ten thousand lines are made in a moment.
struct Line: Identifiable {
    let folder: FolderCard?, item: Item?, searching: Bool
    init(_ f: FolderCard, searching: Bool = false) { folder = f; item = f.film; self.searching = searching }
    init(_ i: Item, searching: Bool = false) { folder = nil; item = i; self.searching = searching }
    var id: String { item?.id ?? "folder:" + (folder?.path ?? "") }
    var name: String { item?.title ?? folder?.name ?? "" }
    /// Folders come first, and so do films that stand in for one.
    var first: Bool { folder != nil }
    var length: Double { item?.info.duration ?? 0 }
    var size: Int64 { item?.size ?? 0 }
    var added: Date { folder?.newest ?? item?.added ?? .distantPast }
    var badge: String { item?.badge ?? "" }
    /// The one grey line: the year or episode, in a search where the file lives, and what kind of file a document is.
    @MainActor var sub: String {
        guard let i = item else { return folder?.note ?? "" }
        if searching { return i.folder.isEmpty ? "My Drive" : i.folder.replacing("/", with: " › ") }
        return i.kind == .video ? i.detail ?? "" : Kinds.words(i)
    }
}

/// "PDF document", "JPEG image": what Finder would call the file, found once for each ending.
@MainActor private enum Kinds {
    private static var made: [String: String] = [:]
    static func words(_ i: Item) -> String {
        let e = (i.file as NSString).pathExtension.lowercased(); if let w = made[e] { return w }
        let w = UTType(filenameExtension: e)?.localizedDescription.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? (e.isEmpty ? "Document" : e.uppercased() + " file"); made[e] = w; return w
    }
}

/// Today, Yesterday, 12 Dec, and with the year only when it is not this one.
enum Friendly {
    private static let day: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("d MMM"); return f }()
    private static let year: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("d MMM y"); return f }()
    static func text(_ d: Date) -> String {
        guard d > .distantPast else { return "" }
        let c = Calendar.current
        return c.isDateInToday(d) ? "Today" : c.isDateInYesterday(d) ? "Yesterday" : (c.isDate(d, equalTo: .now, toGranularity: .year) ? day : year).string(from: d)
    }
}

/// The row's picture is the same size everywhere, 16 to 9.
enum RowArt { static let height: CGFloat = 44, width = height * 16 / 9 }

enum Col: String { case name, length, size, added, badge }
struct Order: Equatable { var col: Col, up: Bool }

/// Puts the lines in order away from the main thread. Names are compared the way Finder does, with numbers by value.
enum Sorting {
    /// What a line is sorted by, copied out first because a file's facts may change on the main thread meanwhile.
    struct Key { let name: String, length: Double, size: Int64, added: Date, badge: String, first: Bool
        init(_ l: Line) { name = l.name; length = l.length; size = l.size; added = l.added; badge = l.badge; first = l.first } }
    nonisolated private static func natural(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        var i = 0, j = 0
        while i < a.count, j < b.count {
            let x = a[i], y = b[j]
            if (48...57).contains(x), (48...57).contains(y) {
                var p = i, q = j; while p < a.count, a[p] == 48 { p += 1 }; while q < b.count, b[q] == 48 { q += 1 }
                var r = p, s = q; while r < a.count, (48...57).contains(a[r]) { r += 1 }; while s < b.count, (48...57).contains(b[s]) { s += 1 }
                if r - p != s - q { return r - p < s - q }
                for k in 0..<(r - p) where a[p + k] != b[q + k] { return a[p + k] < b[q + k] }
                i = r; j = s
            } else if x != y { return x < y } else { i += 1; j += 1 }
        }
        return a.count - i < b.count - j
    }
    /// The new order as places in the old one. Folders stay above files, as in Finder.
    nonisolated static func order(_ keys: [Key], _ o: Order) -> [Int] {
        let names = keys.map { Array($0.name.lowercased().utf8) }
        return keys.indices.sorted { p, q in
            let a = keys[p], b = keys[q]
            if a.first != b.first { return a.first }
            switch o.col {
            case .length where a.length != b.length: return (a.length < b.length) == o.up
            case .size where a.size != b.size: return (a.size < b.size) == o.up
            case .added where a.added != b.added: return (a.added < b.added) == o.up
            case .badge where a.badge != b.badge: return (a.badge < b.badge) == o.up
            case .name where names[p] != names[q]: return natural(names[p], names[q]) == o.up
            default: return names[p] != names[q] ? natural(names[p], names[q]) : p < q
            }
        }
    }
}

struct ListView: View {
    @Bindable var model = Model.shared
    @State private var order: Order?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHead().padding(.horizontal, Look.edge).padding(.top, 16)
            if model.flat.isEmpty && model.subfolders.isEmpty { NothingHere() } else {
                ListTable(folders: model.subfolders, files: model.flat, searching: !model.query.isEmpty, order: $order, hidden: model.picturesHidden)
                    .onChange(of: model.sort) { order = nil }
            }
        }
    }
}

/// A folder in a row: its outline with its pictures standing in it, or the blue folder with a symbol for what is inside.
struct FolderThumb: View {
    let folder: FolderCard
    var body: some View {
        let covers = Covers.shared, pick = covers.picks[folder.path], items = Model.shared.picturesHidden ? [] : (pick?.items ?? []).filter { !$0.user.hidden && !$0.lost }
        let waiting = !covers.ready && folder.count > 0 && !Model.shared.picturesHidden, kind = FolderKind.of(folder, items)
        let symbol: String? = waiting || !items.isEmpty || folder.files == 0 ? nil : folder.count > 0 ? "film" : (pick?.photos ?? 0) > 0 ? "photo" : (pick?.sounds ?? 0) * 2 >= folder.files ? "music.note" : "doc.text"
        FolderCover(items: items, selected: false, symbol: symbol, kind: kind).opacity(folder.files == 0 ? 0.55 : 1)
            .frame(width: RowArt.height * FolderCover.ratio, height: RowArt.height).frame(width: RowArt.width)
            .id(folder.path)                       // a row that gets another folder must not show the last one's pictures meanwhile
    }
}
