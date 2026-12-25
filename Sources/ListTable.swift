import SwiftUI
import AppKit

/// The list itself: a table of reused rows of one fixed height, so opening it, sorting it and scrolling it cost the same for ten rows and ten thousand.
struct ListTable: NSViewRepresentable {
    let folders: [FolderCard], files: [Item], searching: Bool
    @Binding var order: Order?
    let hidden: Bool

    func makeCoordinator() -> ListCoordinator { ListCoordinator() }
    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator, t = KeyTable(), s = ListScroll()
        t.style = .inset; t.rowHeight = 52; t.intercellSpacing = NSSize(width: 10, height: 0); t.backgroundColor = .clear; t.allowsMultipleSelection = false
        t.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle; t.allowsColumnReordering = false; t.usesAlternatingRowBackgroundColors = false
        for (col, title, w, lo) in [(Col.name, "Name", 520.0, 220.0), (.length, "Length", 66, 56), (.size, "Size", 80, 64), (.added, "Added", 96, 76), (.badge, "Quality", 56, 48)] {
            let k = NSTableColumn(identifier: .init(col.rawValue)); k.title = title; k.width = w; k.minWidth = lo; k.maxWidth = col == .name ? 4000 : w * 1.6
            k.sortDescriptorPrototype = NSSortDescriptor(key: col.rawValue, ascending: true); k.resizingMask = col == .name ? .autoresizingMask : .userResizingMask; t.addTableColumn(k)
        }
        t.dataSource = c; t.delegate = c; t.target = c; t.doubleAction = #selector(ListCoordinator.open); t.setAccessibilityLabel("Files")
        t.onKey = { [unowned c] in c.key($0) }; t.menuFor = { [unowned c] in c.menu(row: $0) }; t.onPoint = { [unowned c] in c.point($0) }
        s.documentView = t; s.hasVerticalScroller = true; s.drawsBackground = false
        c.table = t; c.scroll = s; c.watch()
        NotificationCenter.default.addObserver(c, selector: #selector(ListCoordinator.resized), name: NSView.frameDidChangeNotification, object: s); s.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(c, selector: #selector(ListCoordinator.scrolled), name: NSView.boundsDidChangeNotification, object: s.contentView); s.contentView.postsBoundsChangedNotifications = true
        return s
    }
    func updateNSView(_ s: NSScrollView, context: Context) { let c = context.coordinator; c.setOrder = { order = $0 }; c.update(folders, files, searching, order, hidden) }
}

/// The rows end where the column headings begin. Left to itself the system runs them on behind the headings, and nothing there hides them.
final class ListScroll: NSScrollView {
    private let edge = CALayer()
    override func tile() {
        super.tile()
        guard let t = documentView as? NSTableView, let h = t.headerView?.frame.height, h > 0 else { return }
        automaticallyAdjustsContentInsets = false; contentView.automaticallyAdjustsContentInsets = false; contentView.contentInsets = .init()
        contentView.frame = NSRect(x: 0, y: h, width: bounds.width, height: max(0, bounds.height - h))
        if edge.superlayer == nil, let layer { edge.opacity = 0; edge.zPosition = 1; layer.addSublayer(edge) }
        CATransaction.begin(); CATransaction.setDisableActions(true); edge.frame = CGRect(x: 0, y: h - 1, width: bounds.width, height: 1); CATransaction.commit()
        effectiveAppearance.performAsCurrentDrawingAppearance { edge.backgroundColor = NSColor.separatorColor.cgColor }
    }
    /// A thin line under the headings, only while there are rows above the first one shown.
    override func reflectScrolledClipView(_ c: NSClipView) { super.reflectScrolledClipView(c); let on: Float = c.bounds.minY > 1 ? 1 : 0; if edge.opacity != on { edge.opacity = on } }
}

final class KeyTable: NSTableView {
    var onKey: ((NSEvent) -> Bool)?, menuFor: ((Int) -> NSMenu?)?, onPoint: ((NSPoint?) -> Void)?
    private var area: NSTrackingArea?
    override func keyDown(with e: NSEvent) { if onKey?(e) != true { super.keyDown(with: e) } }
    override func menu(for e: NSEvent) -> NSMenu? {
        let r = row(at: convert(e.locationInWindow, from: nil)); guard r >= 0 else { return nil }
        selectRowIndexes([r], byExtendingSelection: false); return menuFor?(r)
    }
    /// The system builds several screens of rows ahead while nothing happens, and every one is done again at the next sort. A few are enough.
    override func prepareContent(in r: NSRect) { super.prepareContent(in: r.intersection(visibleRect.insetBy(dx: 0, dy: -4 * rowHeight))) }
    // One tracking area for the whole table, not one for each row.
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); guard area == nil else { return }
        area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self); addTrackingArea(area!)
    }
    override func mouseMoved(with e: NSEvent) { super.mouseMoved(with: e); onPoint?(convert(e.locationInWindow, from: nil)) }
    override func mouseEntered(with e: NSEvent) { onPoint?(convert(e.locationInWindow, from: nil)) }
    override func mouseExited(with e: NSEvent) { onPoint?(nil) }
}

/// A row that lights up a little under the pointer.
final class ListRow: NSTableRowView {
    private let glow = CALayer()
    var lit = false { didSet { if lit != oldValue { CATransaction.begin(); CATransaction.setAnimationDuration(0.15); glow.opacity = lit ? 1 : 0; CATransaction.commit() } } }
    override func layout() {
        super.layout(); if glow.superlayer == nil, let layer { glow.opacity = lit ? 1 : 0; glow.cornerRadius = 8; layer.insertSublayer(glow, at: 0); paint() }
        CATransaction.begin(); CATransaction.setDisableActions(true); glow.frame = bounds.insetBy(dx: 10, dy: 0); CATransaction.commit()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); paint() }
    private func paint() { effectiveAppearance.performAsCurrentDrawingAppearance { glow.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor } }
}

@MainActor final class ListCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var table: KeyTable?, scroll: NSScrollView?
    var lines: [Line] = [], setOrder: (Order?) -> Void = { _ in }
    // The lists last shown are kept, so a new one can never sit at the same address and be taken for the old.
    private var folders: [FolderCard] = [], files: [Item] = [], searching = false, order: Order?, hidden = false
    private var all: [Line] = [], sorting: Task<Void, Never>?
    private var silent = false, room = -1, typedAt = Date.distantPast, under = -1

    func update(_ d: [FolderCard], _ f: [Item], _ s: Bool, _ o: Order?, _ h: Bool) {
        func same<T>(_ a: [T], _ b: [T]) -> Bool { a.count == b.count && a.withUnsafeBufferPointer(\.baseAddress) == b.withUnsafeBufferPointer(\.baseAddress) }
        let fresh = !same(d, folders) || !same(f, files) || s != searching, calm = lines.isEmpty || s || searching
        if h != hidden { hidden = h; if !fresh { refill() } }
        orderChanged(o); guard fresh || o != order else { return }
        if fresh {
            // A film that stands in for its folder is not listed twice when a search finds the file itself.
            let films = s && d.contains { $0.film != nil }, here = films ? Set(f.map(\.id)) : []
            folders = d; files = f; searching = s
            all = d.filter { c in !films || c.film.map { !here.contains($0.id) } ?? true }.map { Line($0, searching: s) } + f.map { Line($0, searching: s) }
        }
        order = o; sorting?.cancel(); sorting = nil
        guard let o else { put(all, moving: !calm); return }
        let keys = all.map(Sorting.Key.init), now = all
        sorting = Task { [weak self] in
            let at = await Task.detached(priority: .userInitiated) { Sorting.order(keys, o) }.value
            if !Task.isCancelled { self?.put(at.map { now[$0] }, moving: !calm) }
        }
    }

    // MARK: Changing the rows

    /// Shows other lines, or the same in another order. Rows on screen stay where they are and get new words, which costs a
    /// fraction of building them again. What was and still is on screen glides to its new place; a wholly new screen cross-fades.
    private func put(_ new: [Line], moving: Bool) {
        guard let t = table else { return }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, was = lines, seen = t.rows(in: t.visibleRect)
        var from: [String: CGFloat] = [:]
        if moving { for r in seen.lowerBound..<seen.upperBound where was.indices.contains(r) { if let l = t.rowView(atRow: r, makeIfNecessary: false)?.layer { from[was[r].id] = (l.presentation() ?? l).position.y } } }
        lines = new; silent = true
        if was.isEmpty { t.reloadData() } else { if new.count != was.count { t.noteNumberOfRowsChanged() }; refill() }
        silent = false; syncSelection(scroll: false); scrolled()          // another line may lie under the pointer now
        guard moving, !from.isEmpty else { return }
        let now = t.rows(in: t.visibleRect), rows = (now.lowerBound..<now.upperBound).filter { new.indices.contains($0) }, stay = rows.count { from[new[$0].id] != nil }
        guard !still, stay * 2 >= rows.count else {
            let f = CATransition(); f.type = .fade; f.duration = 0.16; f.timingFunction = .init(name: .easeOut); scroll?.contentView.layer?.add(f, forKey: "order"); return
        }
        for r in rows {
            guard let l = t.rowView(atRow: r, makeIfNecessary: false)?.layer else { continue }; l.removeAnimation(forKey: "order")
            if let y = from[new[r].id] {
                guard abs(y - l.position.y) > 0.5 else { continue }
                let a = Motion.spring("position.y"); a.isAdditive = true; a.fromValue = y - l.position.y; a.toValue = 0; l.add(a, forKey: "order")
            } else { let a = CABasicAnimation(keyPath: "opacity"); a.fromValue = 0; a.toValue = 1; a.duration = 0.2; l.add(a, forKey: "order") }
        }
    }
    /// Gives every row that exists the words of the line now in its place.
    private func refill() {
        guard let t = table else { return }
        t.enumerateAvailableRowViews { v, r in
            guard self.lines.indices.contains(r) else { return }
            for k in 0..<t.numberOfColumns { if let c = v.view(atColumn: k) as? NSView { self.fill(c, self.lines[r], t.tableColumns[k].identifier.rawValue) } }
        }
        NSAccessibility.post(element: t, notification: .layoutChanged)
    }
    private func fill(_ v: NSView, _ l: Line, _ column: String) {
        if let v = v as? NameCell { v.show(l, hidden: hidden); return }
        guard let v = v as? TextCell else { return }
        switch Col(rawValue: column) {
        case .length: v.set(l.item?.length ?? "")
        case .size: v.set(l.item?.sizeText ?? "")
        case .added: v.set(Friendly.text(l.added))
        default: v.set(l.badge)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { lines.count }
    func tableView(_ t: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, lines.indices.contains(row) else { return nil }
        let id = column.identifier, v = t.makeView(withIdentifier: id, owner: nil) ?? (id.rawValue == Col.name.rawValue ? NameCell() : TextCell())
        v.identifier = id; fill(v, lines[row], id.rawValue); return v
    }
    func tableView(_ t: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("row"), v = t.makeView(withIdentifier: id, owner: nil) as? ListRow ?? ListRow(); v.identifier = id; v.lit = false; return v
    }

    // MARK: The pointer

    func point(_ p: NSPoint?) { light(p.flatMap { p in table.map { $0.row(at: p) } } ?? -1) }
    private func light(_ r: Int) {
        guard r != under, let t = table else { return }
        for (n, on) in [(under, false), (r, true)] where n >= 0 && n < t.numberOfRows { if let v = t.rowView(atRow: n, makeIfNecessary: false) as? ListRow { v.lit = on; (v.view(atColumn: 0) as? NameCell)?.hover(on) } }
        under = r
    }
    /// Rows that pass under a resting pointer stay dark; the one that stops there lights up.
    @objc func scrolled() {
        guard under >= 0 || waiting else { return }; light(-1); waiting = true
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(rested), object: nil); perform(#selector(rested), with: nil, afterDelay: 0.1)
    }
    private var waiting = false
    @objc private func rested() {
        waiting = false; guard let t = table, let w = t.window else { return }
        let p = t.convert(w.mouseLocationOutsideOfEventStream, from: nil); point(t.visibleRect.contains(p) ? p : nil)
    }

    // MARK: Choosing

    func tableView(_ t: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int) -> String? { lines.indices.contains(row) ? lines[row].name : nil }
    func tableViewSelectionDidChange(_ n: Notification) {
        guard !silent, let r = table?.selectedRow else { return }
        Model.shared.selection = r >= 0 && lines.indices.contains(r) ? lines[r].id : nil
    }
    func tableView(_ t: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
        guard !silent else { return }
        setOrder(t.sortDescriptors.first.flatMap { d in d.key.flatMap(Col.init).map { Order(col: $0, up: d.ascending) } })
    }
    /// The heading's arrow follows the order, which the toolbar's sort menu can also reset.
    func orderChanged(_ o: Order?) {
        guard let t = table, t.sortDescriptors.first.map({ Order(col: Col(rawValue: $0.key ?? "") ?? .name, up: $0.ascending) }) != o else { return }
        silent = true; t.sortDescriptors = o.map { [NSSortDescriptor(key: $0.col.rawValue, ascending: $0.up)] } ?? []; silent = false
    }
    @objc func open() {
        guard let r = table?.clickedRow ?? table?.selectedRow, r >= 0 else { return }; activate(r)
    }
    private func activate(_ r: Int) {
        guard lines.indices.contains(r) else { return }; let m = Model.shared, l = lines[r]
        if let i = l.item { PlayerWindow.play(i) } else if let f = l.folder { m.query = ""; m.place = .folder(f.path) }
    }
    func key(_ e: NSEvent) -> Bool {
        guard let t = table else { return false }
        switch e.keyCode {
        case 36, 76: if t.selectedRow >= 0 { activate(t.selectedRow); return true }
        case 49 where Date.now.timeIntervalSince(typedAt) > 1: Model.shared.details.toggle(); return true
        case 53: Model.shared.selection = nil; t.deselectAll(nil); return true
        default: if e.charactersIgnoringModifiers?.first?.isLetter == true { typedAt = .now }
        }
        return false
    }
    func menu(row: Int) -> NSMenu? {
        guard lines.indices.contains(row) else { return nil }; let l = lines[row], menu = NSMenu()
        let groups: [[Choice]] = l.item.map(choices(for:)) ?? [[Choice(title: "Open", symbol: "folder") { Model.shared.query = ""; Model.shared.place = .folder(l.folder?.path ?? "") }]]
        for (g, group) in groups.enumerated() {
            if g > 0 { menu.addItem(.separator()) }
            for c in group { let m = NSMenuItem(title: c.title, action: #selector(run(_:)), keyEquivalent: ""); m.target = self; m.representedObject = Box(c.run); m.image = NSImage(systemSymbolName: c.symbol, accessibilityDescription: nil); menu.addItem(m) }
        }
        return menu
    }
    private final class Box: NSObject { let run: @MainActor () -> Void; init(_ r: @escaping @MainActor () -> Void) { run = r } }
    @objc private func run(_ m: NSMenuItem) { (m.representedObject as? Box)?.run() }

    /// The selection can change from outside (a card, the keyboard shortcuts); the table follows it.
    func watch() {
        withObservationTracking { _ = Model.shared.selection } onChange: { Task { @MainActor [weak self] in self?.syncSelection(scroll: true); self?.watch() } }
    }
    func syncSelection(scroll: Bool) {
        guard let t = table else { return }; let id = Model.shared.selection
        let r = id.flatMap { id in lines.firstIndex { $0.id == id } } ?? -1
        guard r != t.selectedRow else { return }
        silent = true; if r >= 0 { t.selectRowIndexes([r], byExtendingSelection: false); if scroll { t.scrollRowToVisible(r) } } else { t.deselectAll(nil) }; silent = false
    }
    /// Columns leave from the right as the window narrows; the name and its picture stay.
    @objc func resized() {
        guard let t = table, let w = scroll?.frame.width else { return }
        let level = w >= 900 ? 4 : w >= 760 ? 3 : w >= 620 ? 2 : w >= 520 ? 1 : 0; guard level != room else { return }; room = level
        for (k, id) in ["badge", "added", "size", "length"].enumerated() { t.tableColumn(withIdentifier: .init(id))?.isHidden = level <= 3 - k }
    }
}

/// A plain text cell for the number and date columns.
final class TextCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular), high = ceil(font.ascender - font.descender + font.leading)
    override init(frame: NSRect) { super.init(frame: frame); label.font = Self.font; label.textColor = .secondaryLabelColor; label.lineBreakMode = .byTruncatingTail; addSubview(label) }
    required init?(coder: NSCoder) { fatalError() }
    func set(_ s: String) { if label.stringValue != s { label.stringValue = s } }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { if backgroundStyle != oldValue { label.textColor = backgroundStyle == .emphasized ? .white.withAlphaComponent(0.8) : .secondaryLabelColor } } }
    override func layout() { super.layout(); label.frame = NSRect(x: 0, y: ((bounds.height - Self.high) / 2).rounded(), width: bounds.width, height: Self.high) }
}

/// The name column: the picture, the name and the one grey line, with a play button that appears on the picture under the
/// pointer. Marks, the button and the folder's picture are made the first time a row needs them; most never do.
final class NameCell: NSTableCellView {
    private let pic = NSView(), title = NSTextField(labelWithString: ""), sub = NSTextField(labelWithString: "")
    private var glyph: NSImageView?, heart: NSImageView?, tick: NSImageView?, bar: (track: CALayer, fill: CALayer)?, glass: NSGlassEffectView?, folder: NSHostingView<FolderThumb>?
    private var line: Line?, task: Task<Void, Never>?, art = false, turn = 0
    private static let radius = Look.radius / 3
    private static func symbol(_ n: String, _ words: String?) -> NSImage? { NSImage(systemSymbolName: n, accessibilityDescription: words) }
    private static let film = symbol("film", nil), photo = symbol("photo", nil), liked = symbol("heart.fill", "Favourite"), done = symbol("checkmark.circle.fill", "Watched"), go = symbol("play.fill", "Play")
    override init(frame: NSRect) {
        super.init(frame: frame)
        pic.wantsLayer = true; pic.layer?.cornerRadius = Self.radius; pic.layer?.masksToBounds = true; pic.layer?.contentsGravity = .resizeAspectFill; pic.layer?.borderWidth = 1
        title.font = .systemFont(ofSize: 14, weight: .semibold); title.lineBreakMode = .byTruncatingTail; sub.font = .systemFont(ofSize: 12.5); sub.lineBreakMode = .byTruncatingTail
        for v in [pic, title, sub] { addSubview(v) }
        setAccessibilityElement(true); colour()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { if backgroundStyle != oldValue { colour() } } }
    private var chosen: Bool { backgroundStyle == .emphasized }
    private func colour() { title.textColor = chosen ? .white : .labelColor; sub.textColor = chosen ? .white.withAlphaComponent(0.75) : .secondaryLabelColor; heart?.contentTintColor = sub.textColor }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); paint() }
    private func paint() {
        guard let l = line else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            pic.layer?.borderColor = art ? NSColor(Look.hairline).cgColor : nil
            pic.layer?.backgroundColor = art ? l.item.map { NSColor(Tint.plate($0)).cgColor } : nil
        }
    }
    override func prepareForReuse() { super.prepareForReuse(); task?.cancel(); task = nil; line = nil; turn += 1; picture(nil) }
    /// A layer fades to new contents by itself; a row that changes its line must not.
    private func picture(_ i: CGImage?) { CATransaction.begin(); CATransaction.setDisableActions(true); pic.layer?.contents = i; CATransaction.commit() }

    func show(_ l: Line, hidden: Bool) {
        task?.cancel(); line = l; turn += 1; toolTip = l.item?.file ?? l.name; let under = l.sub
        title.stringValue = l.name; sub.stringValue = under; sub.isHidden = under.isEmpty; title.maximumNumberOfLines = under.isEmpty ? 2 : 1
        glass?.isHidden = true; needsLayout = true; setAccessibilityLabel(under.isEmpty ? l.name : l.name + ", " + under)
        guard let i = l.item else {
            art = false; pic.isHidden = true; heart?.isHidden = true; tick?.isHidden = true; setAccessibilityValue(nil); guard let f = l.folder else { return }
            if let folder { folder.rootView = FolderThumb(folder: f) } else { let h = NSHostingView(rootView: FolderThumb(folder: f)); h.sizingOptions = []; addSubview(h); folder = h }
            folder?.isHidden = false; return
        }
        folder?.isHidden = true; pic.isHidden = false; art = i.kind == .video || i.kind == .picture; paint(); watch(i, turn)
        let ready = art && !hidden ? Pictures.shared.cached(i) : nil
        if let ready { set(ready) } else { picture(nil); mark(art ? (i.kind == .video ? Self.film : Self.photo) : Look.icon(i.file), grey: art); if art, !hidden { fetch(i) } }
    }
    /// What the owner did with the file, and its picture, are watched from here, so only this row is drawn again when they change.
    private func watch(_ i: Item, _ now: Int, changed: Bool = false) {
        let was = i.picture
        withObservationTracking { state(i, changed); _ = i.picture } onChange: { [weak self] in
            Task { @MainActor in guard let self, self.turn == now else { return }; if i.picture != was, self.art { self.fetch(i) }; self.watch(i, now, changed: true) }
        }
    }
    private func state(_ i: Item, _ changed: Bool) {
        let doing = i.inProgress && art, value = i.user.finished ? "Watched" : i.inProgress ? "In progress" : nil
        turn(&heart, i.user.favourite, changed) { let v = NSImageView(image: Self.liked ?? NSImage()); v.contentTintColor = self.sub.textColor; return v }
        turn(&tick, i.user.finished && art, changed) { let v = NSImageView(image: Self.done ?? NSImage()); v.symbolConfiguration = .init(paletteColors: [.white, NSColor.black.withAlphaComponent(0.55)]); return v }
        if doing, bar == nil {
            let t = CALayer(), f = CALayer(); t.backgroundColor = NSColor.white.withAlphaComponent(0.35).cgColor; f.backgroundColor = NSColor.white.cgColor
            for l in [t, f] { l.cornerRadius = 1.5; pic.layer?.addSublayer(l) }; bar = (t, f)
        }
        CATransaction.begin(); CATransaction.setDisableActions(true); bar?.track.isHidden = !doing; bar?.fill.isHidden = !doing; CATransaction.commit()
        setAccessibilityValue(value); needsLayout = true
    }
    /// Shows or hides a mark. When the owner has just made or removed it, it grows or fades in its place; a row that is only being filled shows it at once.
    private func turn(_ v: inout NSImageView?, _ on: Bool, _ changed: Bool, _ make: () -> NSImageView) {
        guard on != (v.map { !$0.isHidden } ?? false) else { return }
        if on, v == nil { let new = make(); addSubview(new); v = new }
        guard let v else { return }; v.isHidden = !on
        guard changed, on, let l = v.layer else { return }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, fade = CABasicAnimation(keyPath: "opacity"); fade.fromValue = 0; fade.toValue = 1; fade.duration = 0.14; l.add(fade, forKey: "in")
        if !still {
            // The view's layer grows from its corner, so the middle is brought back to where it belongs.
            let grow = Motion.spring("transform"), m = CGPoint(x: 8, y: 8); var t = CATransform3DMakeTranslation(m.x, m.y, 0); t = CATransform3DScale(t, 0.5, 0.5, 1); t = CATransform3DTranslate(t, -m.x, -m.y, 0)
            grow.fromValue = NSValue(caTransform3D: t); grow.toValue = NSValue(caTransform3D: CATransform3DIdentity); l.add(grow, forKey: "grow")
        }
    }
    private func mark(_ i: NSImage?, grey: Bool) {
        if glyph == nil { let v = NSImageView(); v.imageScaling = .scaleProportionallyUpOrDown; pic.addSubview(v); glyph = v }
        glyph?.image = i; glyph?.contentTintColor = grey ? .tertiaryLabelColor : nil; glyph?.isHidden = false
    }
    private func set(_ img: NSImage) { picture(img.cgImage(forProposedRect: nil, context: nil, hints: nil)); glyph?.isHidden = true }
    private func fetch(_ i: Item) {
        task?.cancel(); task = Task { @MainActor [weak self] in
            // A row that is scrolled past in a blink starts nothing.
            try? await Task.sleep(for: .milliseconds(40)); guard !Task.isCancelled else { return }
            let img = await Pictures.shared.load(i, side: Int(RowArt.width * 2.5)); if Task.isCancelled { return }
            guard let self, self.line?.id == i.id else { return }
            if let img { self.set(img) } else { try? await Task.sleep(for: .milliseconds(150)); guard !Task.isCancelled else { return }; Pictures.shared.appeared(i) }
        }
    }
    override func layout() {
        super.layout(); let h = RowArt.height, y = (bounds.height - h) / 2, frame = NSRect(x: 0, y: y, width: RowArt.width, height: h)
        if folder?.isHidden == false { folder?.frame = frame }
        pic.frame = frame
        if let glyph, !glyph.isHidden { glyph.frame = art ? pic.bounds.insetBy(dx: (RowArt.width - 16) / 2, dy: (h - 16) / 2) : pic.bounds.insetBy(dx: (RowArt.width - (h - 8)) / 2, dy: 4) }
        if let bar, !bar.track.isHidden {
            let w = RowArt.width - 10; CATransaction.begin(); CATransaction.setDisableActions(true)
            bar.track.frame = CGRect(x: 5, y: 4, width: w, height: 3); bar.fill.frame = CGRect(x: 5, y: 4, width: max(3, w * (line?.item?.progress ?? 0)), height: 3); CATransaction.commit()
        }
        tick?.frame = NSRect(x: frame.maxX - 19, y: frame.minY + 3, width: 16, height: 16); glass?.frame = NSRect(x: frame.midX - 13, y: frame.midY - 13, width: 26, height: 26)
        let x = RowArt.width + 12, liked = heart?.isHidden == false, right = liked ? bounds.width - 22 : bounds.width; if liked { heart?.frame = NSRect(x: bounds.width - 16, y: (bounds.height - 14) / 2, width: 14, height: 14) }
        let tw = max(0, right - x), sh: CGFloat = sub.isHidden ? 0 : 16, th = title.maximumNumberOfLines == 2 ? min(36, title.sizeThatFits(NSSize(width: tw, height: 36)).height) : 18
        let top = (bounds.height + th + sh) / 2
        title.frame = NSRect(x: x, y: top - th, width: tw, height: th); sub.frame = NSRect(x: x, y: top - th - sh, width: tw, height: sh)
    }
    /// The play button shows while the pointer is over the row of something that plays.
    func hover(_ on: Bool) {
        guard let i = line?.item, i.plays else { return }
        if on, glass == nil {
            let g = NSGlassEffectView(), play = NSButton(); play.image = Self.go; play.isBordered = false; play.contentTintColor = .labelColor; play.target = self; play.action = #selector(start)
            g.contentView = play; g.cornerRadius = 13; g.alphaValue = 0; g.frame = NSRect(x: pic.frame.midX - 13, y: pic.frame.midY - 13, width: 26, height: 26); addSubview(g); glass = g
        }
        guard let g = glass else { return }; if on, g.isHidden { g.isHidden = false; g.alphaValue = 0 }
        let now = turn
        NSAnimationContext.runAnimationGroup { $0.duration = 0.14; g.animator().alphaValue = on ? 1 : 0 } completionHandler: { [weak self] in MainActor.assumeIsolated { if !on, self?.turn == now, g.alphaValue == 0 { g.isHidden = true } } }
    }
    @objc private func start() { if let i = line?.item { PlayerWindow.play(i) } }
}
