import SwiftUI
import AppKit

struct MainView: View {
    @Bindable var model = Model.shared
    @Environment(\.controlActiveState) private var active
    @AppStorage("coverWhenInactive") private var cover = false
    @FocusState private var searching: Bool
    /// The view and sort buttons are put in once, a moment after the first page is up, so making the window does not wait for them.
    @State private var barReady = false

    var body: some View {
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 340)
        } detail: {
            Pages()
                .overlay(alignment: .bottom) { Notice() }
                .navigationTitle(model.place == .home && model.query.isEmpty ? "Drive Player" : title)
                .toolbar(removing: .title)   // each page already carries its own large title
                .toolbar { tools }
                .toolbarBackgroundVisibility(model.place == .home && model.query.isEmpty ? .hidden : .automatic, for: .windowToolbar)
                .searchable(text: $model.query, placement: .toolbar, prompt: "Search your Drive").searchFocused($searching)
                .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { _ in searching = true }
                .inspector(isPresented: $model.details) { SwiftUI.Group { if model.details { Details() } else { Color.clear } }.inspectorColumnWidth(min: 290, ideal: 340, max: 480) }
        }
        .overlay { if let v = model.viewing { PhotoViewer(item: v).ignoresSafeArea() } }
        .overlay { if cover && active == .inactive { Rectangle().fill(.regularMaterial).overlay { Image(systemName: "eye.slash").font(.largeTitle).foregroundStyle(.secondary) }.ignoresSafeArea() } }
        .alert("Drive Player", isPresented: Binding(get: { Kept.shared.note != nil }, set: { if !$0 { Kept.shared.note = nil } })) { Button("OK") {} } message: { Text(Kept.shared.note ?? "") }
        .frame(minWidth: 820, minHeight: 520)
        .task { try? await Task.sleep(for: .milliseconds(450)); barReady = true }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshIfOld() }
        .onReceive(NotificationCenter.default.publisher(for: .toggleDetails)) { _ in model.details.toggle() }
    }

    private var atHome: Bool { model.place == .home && model.query.isEmpty }
    private var title: String { model.query.isEmpty ? model.placeName : "Search" }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.stepBack() } label: { Label("Back", systemImage: "chevron.left") }.help("Back").keyboardShortcut("[", modifiers: .command).disabled(model.back.isEmpty && model.query.isEmpty)
            Button { model.stepForward() } label: { Label("Forward", systemImage: "chevron.right") }.help("Forward").keyboardShortcut("]", modifiers: .command).disabled(model.ahead.isEmpty)
        }
        // The set of buttons never changes: adding or removing one makes macOS lay the whole toolbar out again,
        // which was half the wait for the first letter of a search. They work on Home too: hiding them there left them dim and dead on the next page.
        if barReady { ToolbarItemGroup {
            SwiftUI.Group {
                Picker("View", selection: $model.asList) { Label("As Pictures", systemImage: "square.grid.2x2").tag(false); Label("As List", systemImage: "list.bullet").tag(true) }.pickerStyle(.segmented).labelStyle(.iconOnly).help("Pictures or list")
                Menu {
                    Picker("Sort By", selection: $model.sort) { ForEach(SortBy.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.inline)
                    if !model.asList { Section("Picture Size") { Button("Larger") { model.resize(50) }; Button("Smaller") { model.resize(-50) } } }
                } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }.help("Sort and picture size")
            }
        } }
        ToolbarSpacer(.fixed)
        ToolbarItem { Button { model.details.toggle() } label: { Label("Info", systemImage: "info.circle") }.help("Show or hide details  ⌘I") }
    }
}

/// Shown only the very first time, before any list exists: the shape of the real page, resting quietly.
struct Opening: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            RoundedRectangle(cornerRadius: 6).fill(.quaternary).frame(width: 190, height: 28)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 22)], alignment: .leading, spacing: 26) {
                ForEach(0..<8, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 9) {
                        RoundedRectangle(cornerRadius: Look.radius, style: .continuous).fill(.quaternary).aspectRatio(16.0 / 9.0, contentMode: .fit)
                        RoundedRectangle(cornerRadius: 4).fill(.quaternary).frame(width: 150, height: 11)
                        RoundedRectangle(cornerRadius: 4).fill(.quaternary.opacity(0.6)).frame(width: 80, height: 9)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Look.edge).padding(.top, 24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottom) { Text("Opening your Drive. The very first time can take about half a minute.").font(.callout).foregroundStyle(.secondary).padding(.bottom, 28) }
        .accessibilityElement(children: .ignore).accessibilityLabel("Opening your Drive")
    }
}

/// A Drive with nothing in it yet, or one that could not be read.
struct EmptyDrive: View {
    var body: some View {
        let trouble = Model.shared.problem != nil
        ContentUnavailableView {
            Label(trouble ? "Can’t show your Drive yet" : "Nothing here yet", systemImage: trouble ? "icloud.slash" : "film.stack")
        } description: {
            Text(trouble ? "See the message below, then try again." : "Videos you add to Google Drive will show up here.")
        } actions: {
            Button("Check Again") { Task { await Model.shared.refresh() } }.buttonStyle(.borderedProminent).controlSize(.large)
        }
    }
}

extension Notification.Name { static let toggleDetails = Notification.Name("toggleDetails"); static let focusSearch = Notification.Name("focusSearch") }

/// Floats over the foot of the page and slides in from there, so the page under it never moves and its title stays in sight.
private struct Notice: View {
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let p = Model.shared.problem
        ZStack { if let p { Banner(problem: p).transition(still ? .opacity : .move(edge: .bottom).combined(with: .opacity)) } }.animation(Motion.or(still, Motion.panel), value: p != nil)
    }
}

struct Banner: View {
    let problem: Problem
    @Bindable var model = Model.shared
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: model.signingIn ? "person.crop.circle.badge.clock" : "exclamationmark.circle.fill").font(.title3).foregroundStyle(model.signingIn ? Color.accentColor : .orange).symbolRenderingMode(.hierarchical)
            Text(model.signingIn ? "Finish signing in on the Google page that opened in your browser." : problem.text).font(.callout)
            Spacer(minLength: 12)
            if model.signingIn { ProgressView().controlSize(.small) } else if let b = problem.button { Button(b) { model.solve() }.buttonStyle(.borderedProminent).controlSize(.regular) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Look.radius, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Look.radius, style: .continuous).strokeBorder(.separator, lineWidth: 1) }
        .shadow(color: .black.opacity(0.16), radius: 14, y: 5).frame(maxWidth: 760)
        .padding(.horizontal, Look.edge).padding(.bottom, 18)
        .accessibilityElement(children: .combine)
    }
}

struct Sidebar: View {
    @Bindable var model = Model.shared
    var body: some View {
        List(selection: Binding<Place?>(get: { model.place }, set: { if let p = $0 { open(p) } })) {
            Section("Library") {
                row("Home", "house", .home)
                row("Continue Watching", "play.circle", .continuing, count: model.counts[.continuing, default: 0])
                row("Favourites", "heart", .favourites)
                row("All Videos", "film.stack", .all)
                if model.counts[.hidden, default: 0] > 0 { row("Hidden", "eye.slash", .hidden, count: model.counts[.hidden, default: 0]) }
            }
            Section("My Drive") {
                row("All Folders", "externaldrive", .folder(""))
                OutlineGroup(model.folders, children: \.children) { f in
                    FolderRow(node: f).tag(Place.folder(f.path))
                        // A row that can unfold would otherwise only unfold on some clicks; a click always opens the folder.
                        .contentShape(Rectangle()).onTapGesture { open(.folder(f.path)) }
                }
            }
        }
        .listStyle(.sidebar)
        .environment(\.sidebarRowSize, .medium)
        .safeAreaInset(edge: .bottom, spacing: 0) { Status() }
    }
    private func open(_ p: Place) { model.query = ""; model.place = p }
    private func row(_ t: String, _ i: String, _ p: Place, count: Int = 0) -> some View {
        SideLabel(t, i).lineLimit(1).truncationMode(.middle).tag(p).badge(count)
    }
}

/// A folder in the sidebar, with a symbol for what is in it. Its own view, so opening a page does not work any of them out again.
private struct FolderRow: View {
    let node: FolderNode
    /// Told from what the covers were chosen by and the numbers the folder tree already carries; no list is searched.
    private var sign: (icon: String, empty: Bool) {
        let p = Covers.shared.picks[node.path], items = p?.items ?? [], n = max(1, node.files)
        if node.files == 0, p == nil { return ("folder", true) }
        if items.first?.kind == .video {
            if FolderKind.of(node.card, items) != .plain { return ("tv", false) }
            return (node.videos * 5 >= n * 2 ? "film" : "folder", false)
        }
        if let p, p.sounds * 2 >= n { return ("music.note", false) }
        if let p, p.photos * 2 >= n || items.count > 2 { return ("photo.on.rectangle", false) }
        return (node.videos > 0 ? "film" : "doc.text", false)
    }
    var body: some View {
        let s = sign, top = !node.path.contains("/") ? Model.shared.topFolders.first { $0.path == node.path } : nil, count = top.map { $0.count > 0 ? $0.count : $0.files } ?? 0
        Label { Text(node.name).opacity(s.empty ? 0.65 : 1) } icon: { Image(systemName: s.icon).foregroundStyle(s.empty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.accentColor)) }
            .lineLimit(1).truncationMode(.middle).help(node.name).badge(count > 0 ? Text(count.formatted()).font(.caption).foregroundStyle(.tertiary).monospacedDigit() : nil)
    }
}

/// Sidebar icons keep the accent colour even when the window is in the background.
struct SideLabel: View {
    let title: String, icon: String
    init(_ t: String, _ i: String) { title = t; icon = i }
    var body: some View { Label { Text(title) } icon: { Image(systemName: icon).foregroundStyle(Color.accentColor) } }
}

/// Quiet background work at the foot of the sidebar. It holds its height always, so it never moves the list above it.
private struct Status: View {
    var body: some View {
        let checking = Model.shared.refreshing && Model.shared.loaded, left = Stories.shared.left
        HStack(spacing: 8) {
            if checking || left > 0 {
                ProgressView().controlSize(.small).scaleEffect(0.8)
                Text(checking ? "Checking for new videos…" : "Preparing previews…").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(.horizontal, 16).frame(height: 34)
        .help(checking ? "Checking Google Drive for changes" : left > 0 ? "\(left) videos left. It pauses while you watch." : "")
        .accessibilityElement(children: .combine)
    }
}
