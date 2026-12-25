import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The first start on a new Mac: everything the app needs to reach Google Drive, without the Terminal.
/// The sign-in is kept in a settings file of the app's own, so an rclone somebody already uses is never touched.
enum Setup {
    static let config = Paths.support.appending(path: "google.conf")
    /// Set up by hand, with a login item that runs the video server. Such a Mac goes on as it is.
    static let byHand = FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Library/LaunchAgents/\(Server.label).plist")
    static var demo: Bool { ProcessInfo.processInfo.environment["DP_DEMO"] != nil }
    static var hasKey: Bool { text.contains("client_id = ") }
    static var signedIn: Bool { text.contains("token = {") }
    static var needed: Bool { !demo && !byHand && !signedIn }
    private static var text: String { (try? String(contentsOf: config, encoding: .utf8)) ?? "" }

    /// What rclone is told besides its arguments.
    static var environment: [String: String] {
        var e = ["HOME": NSHomeDirectory(), "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
        if !byHand { e["RCLONE_CONFIG"] = config.path }
        return e
    }

    /// The private address of the video server. Made once, on the first start.
    static func address() -> String {
        let file = Paths.support.appending(path: "server.txt")
        if let s = try? String(contentsOf: file, encoding: .utf8) { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if byHand || demo { return "" }
        var r = SystemRandomNumberGenerator(); let new = "/" + (0..<3).map { _ in String(format: "%016llx", r.next() as UInt64) }.joined()
        return write(new, file) ? new : ""
    }

    enum Bad: Error { case unreadable, web, unsaved
        var text: String {
            switch self {
            case .unreadable: "That isn't the key file. Its name usually starts with “client_secret” and ends with “.json”."
            case .web: "That key is for a website. On Google's page, choose “Desktop app” when you make the key."
            case .unsaved: "The key could not be saved on this Mac. Check that the disk isn't full."
            }
        }
    }
    /// The key file Google hands out: {"installed": {"client_id": …, "client_secret": …}}
    static func key(_ d: Data) throws -> (id: String, secret: String) {
        guard let all = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { throw Bad.unreadable }
        guard let k = all["installed"] as? [String: Any] else { throw all["web"] == nil ? Bad.unreadable : Bad.web }
        guard let id = k["client_id"] as? String, let secret = k["client_secret"] as? String, id.hasSuffix(".apps.googleusercontent.com"), !secret.isEmpty,
              !(id + secret).contains(where: { $0.isWhitespace || $0.isNewline }) else { throw Bad.unreadable }
        return (id, secret)
    }
    static func use(_ d: Data) throws {
        let k = try key(d)
        guard write("[gdrive]\ntype = drive\nclient_id = \(k.id)\nclient_secret = \(k.secret)\nscope = drive.readonly\n", config) else { throw Bad.unsaved }
    }
    /// A key that came with the app. With it, signing in is one button.
    static func useOwnKey() {
        guard needed, !hasKey, let u = Bundle.main.url(forResource: "google", withExtension: "json"), let d = try? Data(contentsOf: u) else { return }
        try? use(d)
    }
    /// Only this user can read it, from the first moment on.
    private static func write(_ s: String, _ u: URL) -> Bool {
        let new = u.path + ".new"; unlink(new)
        guard FileManager.default.createFile(atPath: new, contents: Data(s.utf8), attributes: [.posixPermissions: 0o600]) else { return false }
        return rename(new, u.path) == 0
    }
}

/// The video server, run by the app itself. It ends with the app, even when the app is forced to quit.
enum MainServer {
    nonisolated(unsafe) private static var child: Process?
    nonisolated(unsafe) private static var life: Pipe?
    private static let one = DispatchQueue(label: "main-server", qos: .userInitiated)
    static func start() {
        guard !Setup.byHand, !Setup.needed, let r = Paths.tool("rclone") else { return }
        one.sync {
            if let c = child, c.isRunning { return }
            let p = Process(), pipe = Pipe(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.qualityOfService = .userInitiated
            p.arguments = ["-c", "\"$@\" </dev/null & c=$!; trap 'kill $c; exit' TERM; read x; kill $c", "drive-player", r, "serve", "http", "gdrive:", "--addr", "127.0.0.1:\(Server.port)", "--read-only",
                           "--vfs-cache-mode", "off", "--vfs-read-chunk-size", "64M", "--buffer-size", "16M", "--dir-cache-time", "1h", "--log-level", "ERROR"]
            p.environment = Setup.environment.merging(["RCLONE_BASEURL": Server.base.isEmpty ? "/" : Server.base]) { $1 }
            p.standardInput = pipe; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            do { try p.run(); child = p; life = pipe } catch {}
        }
    }
    static func stop() { one.sync { try? life?.fileHandleForWriting.close(); child?.waitUntilExit(); child = nil; life = nil } }
}

/// The first page a new user sees.
struct Welcome: View {
    @Bindable var model = Model.shared
    @State private var vlc = VLC.appPath != nil
    @State private var key = Setup.hasKey
    @State private var choosing = false
    @State private var note: String?
    static let guide = URL(string: "https://rclone.org/drive/#making-your-own-client-id")!
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 104, height: 104).accessibilityHidden(true)
                Text("Welcome to Drive Player").font(Look.title).multilineTextAlignment(.center).padding(.top, 14).accessibilityAddTraits(.isHeader)
                Text("Browse your Google Drive and watch its videos without downloading them.").font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 6)
                VStack(spacing: 12) {
                    Step(done: vlc, number: 1, head: "Get VLC", text: vlc ? "VLC is installed." : "Drive Player uses the free VLC app to play videos. Install it in Applications, then come back here.") {
                        if !vlc { Button("Get VLC") { NSWorkspace.shared.open(URL(string: "https://www.videolan.org/vlc/")!) } }
                    }
                    if Bundle.main.url(forResource: "google", withExtension: "json") == nil {
                        Step(done: key, number: 2, head: "Add your Google key", text: key ? "Your key is saved on this Mac." : "A free key from Google lets this app ask for access to your Drive. You make it once.") {
                            if !key { Button("Show Me How") { NSWorkspace.shared.open(Self.guide) }; Button("Choose Key File…") { choosing = true } }
                            else if !model.signingIn { Button("Change…") { choosing = true } }
                        }
                    }
                    Step(done: false, number: Bundle.main.url(forResource: "google", withExtension: "json") == nil ? 3 : 2, head: "Connect your Drive",
                         text: model.signingIn ? "Finish on the Google page that opened in your browser." : "You sign in on Google's own page. Drive Player can look at your files, but never change or delete them.") {
                        if model.signingIn { ProgressView().controlSize(.small); Button("Cancel") { model.cancelSignIn() } }
                        else { Button("Sign In with Google") { note = nil; Task { if await !model.connect() { note = model.signInStopped ? nil : "Google sign-in didn't finish. Please try again." } } }.buttonStyle(.borderedProminent).disabled(!key || !vlc) }
                    }
                }.controlSize(.large).padding(.top, 30)
                if let note { Label(note, systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange).padding(.top, 18).fixedSize(horizontal: false, vertical: true) }
            }.frame(maxWidth: 600).padding(40).frame(maxWidth: .infinity)
        }
        .frame(minWidth: 820, minHeight: 520).defaultScrollAnchor(.center).onAppear { key = Setup.hasKey }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.json]) { if case .success(let u) = $0 { take(u) } }
        .dropDestination(for: URL.self) { u, _ in guard let f = u.first, !model.signingIn else { return false }; take(f); return true }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in vlc = VLC.appPath != nil; if vlc { VLC.shared.warmUp() } }
    }
    private func take(_ u: URL) {
        let open = u.startAccessingSecurityScopedResource(); defer { if open { u.stopAccessingSecurityScopedResource() } }
        do { guard let n = try u.resourceValues(forKeys: [.fileSizeKey]).fileSize, n < 100_000 else { throw Setup.Bad.unreadable }; try Setup.use(Data(contentsOf: u)); key = true; note = nil }
        catch { note = ((error as? Setup.Bad) ?? .unreadable).text }
    }
    private struct Step<Buttons: View>: View {
        let done: Bool, number: Int, head: String, text: String; @ViewBuilder let buttons: Buttons
        var body: some View {
            HStack(spacing: 16) {
                Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle.fill").font(.system(size: 28)).foregroundStyle(done ? Color.green : Color.accentColor).symbolRenderingMode(.hierarchical).accessibilityLabel(done ? "Done" : "Step \(number)")
                VStack(alignment: .leading, spacing: 3) { Text(head).font(.headline); Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }.frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) { buttons }.fixedSize()
            }.padding(18).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Look.radius))
        }
    }
}
