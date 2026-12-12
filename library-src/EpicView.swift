import SwiftUI
import AppKit

let epicRoot = cfg.epic
let epicctlPath = cfg.tool("epicctl.py")
let legendaryPath = cfg.tools + "/legendary"
let epicSignInURL = URL(string: "https://legendary.gl/epiclogin")!

func epicctl(_ args: [String], stdin: String? = nil) -> ProcResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    p.arguments = ["-I", epicctlPath] + args
    let out = Pipe(), err = Pipe(), inp = Pipe()
    p.standardOutput = out
    p.standardError = err
    p.standardInput = inp
    do { try p.run() } catch { return ProcResult(status: -1, out: "", err: error.localizedDescription) }
    if let s = stdin { inp.fileHandleForWriting.write(Data(s.utf8)) }
    try? inp.fileHandleForWriting.close()
    let o = out.fileHandleForReading.readDataToEndOfFile()
    let e = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return ProcResult(status: p.terminationStatus, out: String(decoding: o, as: UTF8.self),
                      err: String(decoding: e, as: UTF8.self))
}

func epicctlDetached(_ args: [String]) {
    Shell.run("nohup /usr/bin/python3 -I \(shq(epicctlPath)) \(args.map(shq).joined(separator: " ")) >/dev/null 2>&1 &")
}

func jsonObject(_ s: String) -> [String: Any]? {
    guard let d = s.data(using: .utf8) else { return nil }
    return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
}

func readJSONFile(_ path: String) -> Any? {
    guard let d = FileManager.default.contents(atPath: path) else { return nil }
    return try? JSONSerialization.jsonObject(with: d)
}

struct EpicProgress: Equatable {
    var state: String
    var percent: Double
    var etaSec: Int?
    var downloadedMiB: Double
    var totalMiB: Double?
    var speedMiB: Double?
    var error: String?
    var alive: Bool

    static let activeStates = ["queued", "starting", "downloading", "verifying"]
    var active: Bool { alive && Self.activeStates.contains(state) }

    static func read(_ app: String) -> EpicProgress? {
        guard let j = readJSONFile("\(epicRoot)/progress/\(app).json") as? [String: Any] else { return nil }
        let pid = (j["pid"] as? NSNumber)?.int32Value ?? 0
        let state = j["state"] as? String ?? "failed"
        let alive = pid > 0 && kill(pid, 0) == 0
        return EpicProgress(state: alive || !activeStates.contains(state) ? state : "paused",
                            percent: (j["percent"] as? NSNumber)?.doubleValue ?? 0,
                            etaSec: (j["etaSec"] as? NSNumber)?.intValue,
                            downloadedMiB: (j["downloadedMiB"] as? NSNumber)?.doubleValue ?? 0,
                            totalMiB: (j["totalMiB"] as? NSNumber)?.doubleValue,
                            speedMiB: (j["speedMiB"] as? NSNumber)?.doubleValue,
                            error: j["error"] as? String, alive: alive)
    }

    var summary: String {
        switch state {
        case "queued": return "Queued: starts when the other download finishes (Legendary installs one game at a time)"
        case "starting": return "Starting…"
        case "verifying": return "Verifying files…"
        case "paused": return "Paused at \(Int(percent))%"
        case "failed": return "Install failed" + (error.map { ": \($0)" } ?? "")
        case "installed": return "Installed"
        default:
            var parts = ["\(Int(percent))%"]
            if let t = totalMiB, t > 0 {
                let f = ByteCountFormatter()
                f.countStyle = .file
                parts.append("\(f.string(fromByteCount: Int64(t * percent / 100 * 1_048_576))) of \(f.string(fromByteCount: Int64(t * 1_048_576)))")
            }
            if let e = etaSec, e > 0 { parts.append(e >= 3600 ? "\(e / 3600) h \(e % 3600 / 60) min left" : e >= 60 ? "\(e / 60) min left" : "\(e) s left") }
            return parts.joined(separator: " · ")
        }
    }
}

struct EpicGame: Identifiable, Equatable {
    let app: String
    let title: String
    let developer: String?
    var installed: Bool
    var installPath: String?
    var installSize: Int64
    let thirdPartyStore: String?
    let cover: String?
    let hero: String?
    let logo: String?
    let match: String?
    var id: String { "epic-\(app)" }

    init?(_ j: [String: Any]) {
        guard let app = j["app"] as? String else { return nil }
        self.app = app
        title = j["title"] as? String ?? app
        developer = j["developer"] as? String
        installed = j["installed"] as? Bool ?? false
        installPath = j["installPath"] as? String
        installSize = (j["installSize"] as? NSNumber)?.int64Value ?? 0
        thirdPartyStore = j["thirdPartyStore"] as? String
        cover = Self.art(j["cover"])
        hero = Self.art(j["hero"])
        logo = Self.art(j["logo"])
        match = j["match"] as? String
    }

    private static func art(_ v: Any?) -> String? {
        guard let p = v as? String, !p.isEmpty else { return nil }
        let here = epicRoot + "/art/" + (p as NSString).lastPathComponent
        return FileManager.default.fileExists(atPath: here) ? here : p
    }
}

enum EpicLibrary {
    nonisolated static func cached() -> [EpicGame] {
        guard let lib = readJSONFile("\(epicRoot)/library.json") as? [String: Any],
              let arr = lib["games"] as? [[String: Any]] else { return [] }
        let inst = (readJSONFile("\(epicRoot)/legendary/installed.json") as? [String: Any]) ?? [:]
        return arr.compactMap { j -> EpicGame? in
            guard var g = EpicGame(j) else { return nil }
            if let i = inst[g.app] as? [String: Any] {
                g.installed = true
                g.installPath = i["install_path"] as? String
                g.installSize = (i["install_size"] as? NSNumber)?.int64Value ?? g.installSize
            } else {
                g.installed = false
            }
            return g
        }
    }

    nonisolated static func matchFor(_ installPath: String) -> String {
        let real = URL(fileURLWithPath: installPath).resolvingSymlinksInPath().path
        let drive = URL(fileURLWithPath: cfg.driveC)
            .resolvingSymlinksInPath().path
        let win = real.hasPrefix(drive + "/") ? "C:" + real.dropFirst(drive.count) : "Z:" + real
        return win.lowercased().replacingOccurrences(of: "/", with: "\\") + "\\"
    }

    nonisolated static func load() -> [Game] {
        let play = (readJSONFile("\(epicRoot)/playtime.json") as? [String: Any]) ?? [:]
        var out: [Game] = []
        for g in cached() {
            let p = EpicProgress.read(g.app)
            let installing = p.map { EpicProgress.activeStates.contains($0.state) || ["paused", "failed"].contains($0.state) } ?? false
            guard g.installed || installing else { continue }
            let pt = play[g.app] as? [String: Any]
            let last = (pt?["lastPlayed"] as? NSNumber)?.doubleValue ?? 0
            let secs = (pt?["seconds"] as? NSNumber)?.intValue
            let total = Int64((p?.totalMiB ?? 0) * 1_048_576)
            let ready = g.installed && !(p?.active ?? false)
            out.append(Game(
                id: g.id, name: g.title, installDir: "",
                sizeOnDisk: g.installSize, stateFlags: ready ? 4 : 0,
                lastPlayed: last > 0 ? Date(timeIntervalSince1970: last) : nil,
                playtimeMinutes: secs.map { $0 / 60 },
                bytesToDownload: ready ? 0 : max(total, 1),
                bytesDownloaded: ready ? 0 : Int64(Double(max(total, 1)) * (p?.percent ?? 0) / 100),
                coverPath: g.cover, headerPath: g.hero, heroPath: g.hero, logoPath: g.logo,
                source: .epic, match: g.installPath.map(matchFor), customPath: g.installPath,
                epicState: ready ? nil : p?.state))
        }
        return out
    }
}

@MainActor
final class EpicStore: ObservableObject {
    @Published var signedIn = false
    @Published var account: String?
    @Published var games: [EpicGame] = []
    @Published var progress: [String: EpicProgress] = [:]
    @Published var loadingLibrary = false
    @Published var libraryError: String?
    @Published var code = ""
    @Published var signingIn = false
    @Published var signInError: String?
    @Published var openedSignIn = false
    @Published var confirmUninstall: EpicGame?
    @Published var notice: String?
    private var timer: Timer?

    var toolInstalled: Bool { FileManager.default.fileExists(atPath: legendaryPath) }

    func start() {
        loadStatus()
        games = EpicLibrary.cached()
        pollProgress()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { self.pollProgress() }
        }
        if signedIn { refreshLibrary() }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func loadStatus() {
        let r = epicctl(["status"])
        let j = jsonObject(r.out) ?? [:]
        signedIn = j["signedIn"] as? Bool ?? false
        account = j["account"] as? String
    }

    func pollProgress() {
        var p: [String: EpicProgress] = [:]
        for g in games { if let x = EpicProgress.read(g.app) { p[g.app] = x } }
        let finished = p.contains { app, x in x.state == "installed" && progress[app]?.state != "installed" && progress[app] != nil }
        if p != progress { progress = p }
        if finished { games = EpicLibrary.cached() }
    }

    func refreshLibrary() {
        guard !loadingLibrary else { return }
        loadingLibrary = true
        libraryError = nil
        Task.detached(priority: .userInitiated) {
            let r = epicctl(["library"])
            await MainActor.run {
                self.loadingLibrary = false
                if r.status == 0 {
                    self.games = EpicLibrary.cached()
                } else {
                    self.libraryError = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
                        .components(separatedBy: "\n").last ?? "Couldn't load your Epic library."
                }
                self.pollProgress()
            }
        }
    }

    func openSignIn() {
        NSWorkspace.shared.open(epicSignInURL)
        openedSignIn = true
    }

    func signIn() {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty, !signingIn else { return }
        signingIn = true
        signInError = nil
        Task.detached(priority: .userInitiated) {
            let r = epicctl(["login"], stdin: c)
            let j = jsonObject(r.out) ?? [:]
            await MainActor.run {
                self.signingIn = false
                self.code = ""
                if j["ok"] as? Bool == true {
                    self.loadStatus()
                    self.refreshLibrary()
                } else {
                    self.signInError = j["error"] as? String ?? "Sign-in failed."
                }
            }
        }
    }

    func signOut() {
        Task.detached {
            _ = epicctl(["logout"])
            await MainActor.run { self.loadStatus(); self.openedSignIn = false }
        }
    }

    func install(_ g: EpicGame) {
        epicctlDetached(["install", g.app])
        notice = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.pollProgress() }
    }

    func pause(_ g: EpicGame) {
        Task.detached { _ = epicctl(["cancel", g.app]) }
    }

    func uninstall(_ g: EpicGame) {
        Task.detached {
            let r = epicctl(["uninstall", g.app])
            let j = jsonObject(r.out) ?? [:]
            await MainActor.run {
                self.games = EpicLibrary.cached()
                self.notice = r.status == 0
                    ? "\(g.title) uninstalled" + ((j["trashed"] as? Bool == true) ? "; its folder is in the Trash." : ".")
                    : "Couldn't uninstall \(g.title): \(r.err.trimmingCharacters(in: .whitespacesAndNewlines))"
            }
        }
    }
}

struct EpicSheet: View {
    @ObservedObject var store: EpicStore
    @EnvironmentObject var lib: Library
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Epic Games").font(.headline)
                    Text(store.signedIn ? "Signed in as \(store.account ?? "your Epic account")."
                                        : "Install and play your Epic Games Store games here.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if store.signedIn {
                    Button("Refresh") { store.refreshLibrary() }.disabled(store.loadingLibrary)
                    Button("Sign Out") { store.signOut() }
                }
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 10)
            Divider()

            if !store.toolInstalled {
                Text("Legendary isn't installed (expected at \(tildePath(legendaryPath))).")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !store.signedIn {
                signIn
            } else {
                library
            }

            Divider()
            HStack {
                Text("Games install to \(cfg.winPath(cfg.epicGames)) in the wrapper. Downloads use Legendary, an open-source Epic client.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if lib.epicInstalled {
                    Button("Epic Store App") { lib.openEpic() }
                        .help("Open the Epic Games Launcher to browse the store (it can't install games in Wine)")
                }
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(width: 660, height: 580)
        .onAppear { store.start() }
        .onDisappear { store.stop() }
        .confirmationDialog("Uninstall \(store.confirmUninstall?.title ?? "")?",
                            isPresented: Binding(get: { store.confirmUninstall != nil },
                                                 set: { if !$0 { store.confirmUninstall = nil } })) {
            Button("Uninstall", role: .destructive) {
                if let g = store.confirmUninstall { store.uninstall(g) }
                store.confirmUninstall = nil
            }
        } message: {
            Text("The game folder goes to the Trash. Saved games in the Windows user folder stay.")
        }
    }

    var signIn: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sign in to Epic").font(.title3.bold())
            VStack(alignment: .leading, spacing: 6) {
                Text("1. Open Epic's sign-in page and log in there, in your browser.")
                Button("Open Epic Sign-In Page") { store.openSignIn() }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("2. After you log in, the page shows a short block of text. Copy the value after \"authorizationCode\" (or all of it) and paste it here.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    SecureField("authorizationCode", text: $store.code)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { store.signIn() }
                    Button(store.signingIn ? "Connecting…" : "Connect") { store.signIn() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(store.code.trimmingCharacters(in: .whitespaces).isEmpty || store.signingIn)
                }
                if let e = store.signInError {
                    Label(e, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Your password only goes to Epic's own page. The code works once, for a few minutes; the login it creates is kept in \(tildePath(epicRoot)) and Sign Out removes it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    var library: some View {
        Group {
            if store.games.isEmpty {
                VStack(spacing: 8) {
                    if store.loadingLibrary { ProgressView().controlSize(.small); Text("Loading your Epic library…").foregroundStyle(.secondary) }
                    else if let e = store.libraryError { Text(e).foregroundStyle(.secondary) }
                    else { Text("No Windows games in this Epic account.").foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if let n = store.notice { Text(n).font(.callout).foregroundStyle(.secondary) }
                    if let e = store.libraryError { Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.yellow) }
                    ForEach(sorted) { EpicRow(game: $0, store: store) }
                }
                .listStyle(.inset)
            }
        }
    }

    var sorted: [EpicGame] {
        store.games.sorted {
            let a = $0.installed || store.progress[$0.app] != nil, b = $1.installed || store.progress[$1.app] != nil
            if a != b { return a }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }
}

struct EpicRow: View {
    let game: EpicGame
    @ObservedObject var store: EpicStore

    var body: some View {
        let p = store.progress[game.app]
        HStack(spacing: 12) {
            Group {
                if let img = ImageCache.shared.image(game.cover) {
                    Image(nsImage: img).resizable().scaledToFill()
                } else {
                    Color.secondary.opacity(0.2)
                }
            }
            .frame(width: 36, height: 54).clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(game.title).font(.body.weight(.medium)).lineLimit(1)
                if let p, p.state != "installed" || !game.installed {
                    if p.active && p.state != "queued" {
                        ProgressView(value: min(max(p.percent / 100, 0), 1)).frame(maxWidth: 260)
                    }
                    Text(p.summary).font(.caption).foregroundStyle(p.state == "failed" ? .yellow : .secondary).lineLimit(2)
                } else {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            action(p)
        }
        .padding(.vertical, 3)
    }

    var subtitle: String {
        var parts: [String] = []
        if game.installed {
            parts.append("Installed")
            if game.installSize > 0 { parts.append(ByteCountFormatter.string(fromByteCount: game.installSize, countStyle: .file)) }
        } else if let s = game.thirdPartyStore {
            parts.append("Installs through \(s), not Epic")
        }
        if let d = game.developer, !d.isEmpty { parts.append(d) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder func action(_ p: EpicProgress?) -> some View {
        if let p, p.active {
            Button(p.state == "queued" ? "Cancel" : "Pause") { store.pause(game) }
        } else if let p, ["paused", "failed"].contains(p.state) {
            Button("Resume") { store.install(game) }
        } else if game.installed {
            Menu("Installed") {
                Button("Check for Update") { store.install(game) }
                Button("Show in Finder") {
                    if let path = game.installPath { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) }
                }
                Divider()
                Button("Uninstall…") { store.confirmUninstall = game }
            }
            .fixedSize()
        } else if game.thirdPartyStore != nil {
            Text("Not available").foregroundStyle(.secondary).font(.caption)
        } else {
            Button("Install") { store.install(game) }
        }
    }
}
