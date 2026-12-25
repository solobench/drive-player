import SwiftUI
import AppKit

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        // Two copies would overwrite each other's watch history, so a second one hands over to the first and leaves.
        if let other = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "local.drive-player").first(where: { $0 != .current && !$0.isTerminated }) { other.activate(); exit(0) }
        UserDefaults.standard.register(defaults: ["autoNext": false, "hoverPreview": true, "useVLC": false])
        // The window draws first. Reading the list starts at once (its work is off the main thread); the rest waits a moment.
        Setup.useOwnKey(); Model.shared.start()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            VLC.shared.warmUp()
            let missing = await Task.detached(priority: .utility) { (VLC.appPath == nil, Paths.tool("rclone") == nil) }.value
            LeanServer.start()
            if Model.shared.welcome { return }
            if missing.0 { Model.shared.problem = .noVLC("VLC is needed to play videos. Get it free from videolan.org, then open this app again.") }
            else if missing.1 { Model.shared.problem = .noRclone }
            if await !Server.ensure() { Model.shared.problem = await Server.why() }
            try? await Task.sleep(for: .seconds(5)); OtherFiles.tidy()
            try? await Task.sleep(for: .seconds(15)); Pictures.shared.fillInBackground()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in try? await Task.sleep(for: .seconds(5)); if Model.shared.welcome { return }; LeanServer.start(); if await !Server.ensure() { Model.shared.problem = await Server.why() }; Model.shared.refreshIfOld() }
        }
        Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { _ in MainActor.assumeIsolated { Model.shared.refreshIfOld() } }
    }
    func applicationWillTerminate(_ n: Notification) { PlayerWindow.shared.close(); Model.shared.saveNow(); Stories.shared.halt(); LeanServer.stop(); MainServer.stop(); Exact.Helpers.stopAll() }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
    /// Shortcuts from the "Drive Videos" folder in Finder.
    func application(_ a: NSApplication, open urls: [URL]) {
        guard let u = urls.first, let line = (try? String(contentsOf: u, encoding: .utf8))?.split(separator: "\n").first else { return }
        let path = String(line)
        Task { @MainActor in
            for _ in 0..<100 where !Model.shared.loaded { try? await Task.sleep(for: .milliseconds(100)) }
            if let i = Model.shared.files.first(where: { $0.path == path }) { PlayerWindow.play(i) }
            else { PlayerWindow.play(Item(DriveFile(id: "path:" + path, path: path, size: 0, modified: .now, added: .now), user: .init(), info: .init(), kind: Kind(path))) }
        }
    }
}

@main struct DrivePlayerApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @Bindable private var model = Model.shared
    var body: some Scene {
        Window("Drive Player", id: "main") { if model.welcome { Welcome() } else { MainView() } }
            .defaultSize(width: 1300, height: 850)
            .commands {
                CommandGroup(replacing: .newItem) {}
                CommandGroup(after: .textEditing) { Button("Find") { NotificationCenter.default.post(name: .focusSearch, object: nil) }.keyboardShortcut("f") }
                SidebarCommands()
                CommandMenu("Go") {
                    Button("Enclosing Folder") { model.stepUp() }.keyboardShortcut(.upArrow).disabled(!model.canGoUp)
                    Button("Home") { model.query = ""; model.place = .home }.keyboardShortcut("h", modifiers: [.command, .option])
                    Button("My Drive") { model.query = ""; model.place = .folder("") }.keyboardShortcut("g", modifiers: [.command, .shift])
                    Divider()
                    Button("Show Its Folder") { if let i = PlayerWindow.shared.session?.item ?? model.selection.flatMap({ model.byID[$0] }) { PlayerWindow.shared.close(); model.reveal(i) } }.disabled(PlayerWindow.shared.session == nil && model.selection == nil)
                }
                CommandMenu("Video") {
                    let i = model.selection.flatMap { model.byID[$0] }
                    Button("Play") { if let i { PlayerWindow.play(i) } }.keyboardShortcut("o").disabled(i == nil)
                    Button("Play from the Beginning") { if let i { PlayerWindow.play(i, fromStart: true) } }.disabled(i == nil)
                    Divider()
                    Button(i?.user.favourite == true ? "Remove from Favourites" : "Add to Favourites") { if let i { model.change(i, "Favourite") { $0.favourite.toggle() } } }.keyboardShortcut("l").disabled(i == nil)
                    Button(i?.user.finished == true ? "Mark as Not Watched" : "Mark as Watched") { if let i { model.change(i, "Mark") { $0.finished.toggle(); $0.position = 0 } } }.keyboardShortcut("u", modifiers: [.command, .shift]).disabled(i == nil)
                    Button("Show Details") { NotificationCenter.default.post(name: .toggleDetails, object: nil) }.keyboardShortcut("i")
                }
                CommandGroup(after: .toolbar) {
                    Button("Check for New Videos") { Task { await model.refresh() } }.keyboardShortcut("r")
                    Toggle("Hide Pictures", isOn: $model.picturesHidden).keyboardShortcut("h", modifiers: [.command, .shift])
                    Divider()
                    Button("Bigger Pictures") { model.resize(50) }.keyboardShortcut("+")
                    Button("Smaller Pictures") { model.resize(-50) }.keyboardShortcut("-")
                    Divider()
                    Button("As Pictures") { model.asList = false }.keyboardShortcut("1")
                    Button("As List") { model.asList = true }.keyboardShortcut("2")
                    Button("Surprise Me") { _ = model.surprise() }.keyboardShortcut("d")
                }
                CommandGroup(replacing: .help) { Button("Keyboard Shortcuts") { Shortcuts.show() } }
            }
        Settings { SettingsView() }
    }
}

struct SettingsView: View {
    @AppStorage("autoNext") private var autoNext = false
    @AppStorage("hoverPreview") private var hoverPreview = true
    @AppStorage("useVLC") private var useVLC = false
    @AppStorage("coverWhenInactive") private var cover = false
    @Bindable private var model = Model.shared
    @State private var asking = false
    var body: some View {
        Form {
            Section("Watching") {
                Toggle("Play the next video in the folder automatically", isOn: $autoNext)
                Toggle("Open videos in the VLC app instead of this one", isOn: $useVLC)
            }
            Section("Browsing") {
                Toggle("Show a preview when I point at a video", isOn: $hoverPreview)
                Toggle("Hide pictures", isOn: $model.picturesHidden)
            }
            if !Setup.byHand, !model.welcome {
                Section("Google Drive") { LabeledContent("Account") { Button("Sign In Again…") { Task { await model.signIn() } }.disabled(model.signingIn) } }
            }
            Section("Privacy") {
                Toggle("Cover the window when I switch to another app", isOn: $cover)
                LabeledContent("Watch history") { Button("Clear…") { asking = true } }
                    .confirmationDialog("Clear your watch history?", isPresented: $asking) { Button("Clear History", role: .destructive) { model.clearHistory() } } message: { Text("This forgets where you stopped in each video. Favourites and watched marks stay.") }
            }
        }.formStyle(.grouped).frame(width: 460).fixedSize()
    }
}

@MainActor enum Shortcuts {
    static func show() {
        let a = NSAlert(); a.messageText = "Keyboard Shortcuts"
        a.informativeText = """
        In the list
        Arrow keys: move     Return: play     ⌘I: details
        ⌘[ and ⌘]: back and forward     ⌘↑: enclosing folder
        ⌘F: search     ⌘R: check for new videos     ⌘D: surprise me
        ⌘⌥H: home     ⇧⌘G: My Drive     ⌘L: favourite     ⇧⌘U: watched or not     ⇧⌘H: hide pictures
        Slide the pointer across a video to look through it

        While playing
        Space: play or pause     ← →: 10 seconds     ⇧← ⇧→: 1 minute
        ↑ ↓: volume     M: mute     F: full screen     Esc: leave full screen     ⌘W: close
        N, P: next or previous in folder     [ ]: speed     S: subtitles
        Z: fill the window     T: keep on top
        """
        a.runModal()
    }
}
