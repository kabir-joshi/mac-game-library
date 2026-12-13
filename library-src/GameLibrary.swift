import SwiftUI
import AppKit
import Combine

let home = FileManager.default.homeDirectoryForCurrentUser.path
let cfg = AppConfig.shared
let launcherPath = cfg.steamSh
let steamDir = cfg.steamDir
let launcherLog = cfg.logs + "/launcher.log"
let hiddenAppIDs = cfg.hiddenAppIDs

enum Theme {
    static let bg = Color(red: 0.06, green: 0.07, blue: 0.09)
    static let card = Color(red: 0.12, green: 0.13, blue: 0.16)
    static let accent = Color(red: 0.40, green: 0.62, blue: 1.0)
}

struct GameVerdict: Equatable {
    let blocked: Bool
    let reason: String
    let names: [String]

    static func parse(_ json: String) -> [String: GameVerdict] {
        guard let o = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]] else { return [:] }
        return o.mapValues { v in
            let b = v["blocked"] as? [[String: Any]] ?? [], w = v["warnings"] as? [[String: Any]] ?? []
            let list = b.isEmpty ? w : b
            return GameVerdict(blocked: !b.isEmpty,
                               reason: list.compactMap { $0["reason"] as? String }.joined(separator: " "),
                               names: list.compactMap { $0["name"] as? String })
        }
    }
}

enum GameSource: Equatable { case steam, epic }

struct Game: Identifiable, Equatable {
    let id: String
    let name: String
    let installDir: String
    let sizeOnDisk: Int64
    let stateFlags: Int
    let lastPlayed: Date?
    let playtimeMinutes: Int?
    let bytesToDownload: Int64
    let bytesDownloaded: Int64
    let coverPath: String?
    let headerPath: String?
    let heroPath: String?
    let logoPath: String?
    var source: GameSource = .steam
    var match: String? = nil
    var customPath: String? = nil
    var epicState: String? = nil

    var isEpic: Bool { source == .epic }
    var isReady: Bool { stateFlags == 4 }
    var installPath: String { customPath ?? "\(steamDir)/steamapps/common/\(installDir)" }
    var progress: Double { bytesToDownload > 0 ? Double(bytesDownloaded) / Double(bytesToDownload) : 0 }
    var notReadyText: String {
        let pct = "\(Int(progress * 100))%"
        switch epicState {
        case "paused": return "Paused at \(pct)"
        case "queued": return "Queued"
        case "failed": return "Install failed"
        case "starting": return "Starting download…"
        case "verifying": return "Verifying files…"
        case .some: return "Downloading \(pct)"
        case nil: return bytesToDownload > 0 ? "Downloading \(pct)" : "Not ready"
        }
    }
    var badgeText: String {
        switch epicState {
        case "paused": return "Paused"
        case "queued": return "Queued"
        case "failed": return "Failed"
        case "starting", "verifying": return "…"
        default: return bytesToDownload > 0 ? "\(Int(progress * 100))%" : "Not ready"
        }
    }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: sizeOnDisk, countStyle: .file) }
    var playtimeText: String? {
        guard let m = playtimeMinutes, m > 0 else { return nil }
        return m < 60 ? "\(m) min played" : "\(m / 60) h played"
    }
    var lastPlayedText: String? {
        guard let d = lastPlayed else { return nil }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return "Played \(f.localizedString(for: d, relativeTo: Date()))"
    }
}

enum SteamLibrary {
    static func parseManifest(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        let re = try! NSRegularExpression(pattern: #"^\s*"([^"]+)"\s+"((?:[^"\\]|\\.)*)"\s*$"#,
                                          options: [.anchorsMatchLines])
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let k = ns.substring(with: m.range(at: 1))
            if out[k] == nil { out[k] = ns.substring(with: m.range(at: 2)) }
        }
        return out
    }

    static func artwork(_ appid: String, _ file: String) -> String? {
        let cache = "\(steamDir)/appcache/librarycache"
        let fm = FileManager.default
        let flat = "\(cache)/\(appid)_\(file)"
        if fm.fileExists(atPath: flat) { return flat }
        let dir = "\(cache)/\(appid)"
        if fm.fileExists(atPath: "\(dir)/\(file)") { return "\(dir)/\(file)" }
        guard let subs = try? fm.contentsOfDirectory(atPath: dir) else { return nil }
        for s in subs where fm.fileExists(atPath: "\(dir)/\(s)/\(file)") { return "\(dir)/\(s)/\(file)" }
        return nil
    }

    static func playtimes() -> [String: Int] {
        var out: [String: Int] = [:]
        let users = (try? FileManager.default.contentsOfDirectory(atPath: "\(steamDir)/userdata")) ?? []
        let re = try! NSRegularExpression(pattern: #""(\d+)"\s*\{[^{}]*?"Playtime"\s*"(\d+)""#)
        for u in users {
            guard let text = try? String(contentsOfFile: "\(steamDir)/userdata/\(u)/config/localconfig.vdf",
                                         encoding: .utf8) else { continue }
            let ns = text as NSString
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let id = ns.substring(with: m.range(at: 1))
                let mins = Int(ns.substring(with: m.range(at: 2))) ?? 0
                out[id] = max(out[id] ?? 0, mins)
            }
        }
        return out
    }

    static func load() -> [Game] {
        let apps = "\(steamDir)/steamapps"
        let files = (try? FileManager.default.contentsOfDirectory(atPath: apps)) ?? []
        let play = playtimes()
        var games: [Game] = []
        for f in files where f.hasPrefix("appmanifest_") && f.hasSuffix(".acf") {
            guard let text = try? String(contentsOfFile: "\(apps)/\(f)", encoding: .utf8) else { continue }
            let kv = parseManifest(text)
            guard let id = kv["appid"], !hiddenAppIDs.contains(id) else { continue }
            let lp = Double(kv["LastPlayed"] ?? "0") ?? 0
            games.append(Game(
                id: id,
                name: kv["name"] ?? "App \(id)",
                installDir: kv["installdir"] ?? "",
                sizeOnDisk: Int64(kv["SizeOnDisk"] ?? "0") ?? 0,
                stateFlags: Int(kv["StateFlags"] ?? "0") ?? 0,
                lastPlayed: lp > 0 ? Date(timeIntervalSince1970: lp) : nil,
                playtimeMinutes: play[id],
                bytesToDownload: Int64(kv["BytesToDownload"] ?? "0") ?? 0,
                bytesDownloaded: Int64(kv["BytesDownloaded"] ?? "0") ?? 0,
                coverPath: artwork(id, "library_600x900.jpg"),
                headerPath: artwork(id, "library_header.jpg") ?? artwork(id, "header.jpg"),
                heroPath: artwork(id, "library_hero.jpg"),
                logoPath: artwork(id, "logo.png")))
        }
        return sorted(games)
    }

    static func sorted(_ games: [Game]) -> [Game] {
        games.sorted {
            switch ($0.lastPlayed, $1.lastPlayed) {
            case let (a?, b?): return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        }
    }
}

@MainActor
final class ImageCache {
    static let shared = ImageCache()
    private var images: [String: NSImage] = [:]
    func image(_ path: String?) -> NSImage? {
        guard let path else { return nil }
        if let img = images[path] { return img }
        guard let img = NSImage(contentsOfFile: path) else { return nil }
        images[path] = img
        return img
    }
}

enum Shell {
    static func launcher(_ args: String...) {
        run("nohup \(shq(launcherPath)) \(args.map(shq).joined(separator: " ")) >/dev/null 2>&1 &")
    }

    @discardableResult
    static func run(_ command: String) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-c", command]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    static func logSize() -> UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: launcherLog))?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    static func readLog(from offset: UInt64) -> String {
        guard let fh = FileHandle(forReadingAtPath: launcherLog) else { return "" }
        defer { try? fh.close() }
        try? fh.seek(toOffset: offset)
        return String(decoding: fh.readDataToEndOfFile(), as: UTF8.self)
    }
}

enum Phase: Equatable {
    case startingSteam, launching, running, failed
}

struct RunStats: Equatable {
    var launches = 0, quickCloses = 0, rescues = 0

    var text: String? {
        var parts: [String] = []
        if quickCloses > 0 { parts.append(quickCloses == 1 ? "1 fast close" : "\(quickCloses) fast closes") }
        if rescues > 0 { parts.append(rescues == 1 ? "fixed a hang once" : "fixed a hang \(rescues) times") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

struct Launch {
    var phase: Phase = .startingSteam
    let started = Date()
    let logOffset: UInt64
    var sawRunning = false
    var runningSince: Date?
    var note: String?
    var rescues = 0
}

struct Snapshot: Sendable {
    let games: [Game]
    let steamRunning: Bool
    let wineRunning: Bool
    let running: Set<String>
    let logs: [String: String]
    let recording: String?
}

extension Game: @unchecked Sendable {}

@MainActor
final class Library: ObservableObject {
    @Published var games: [Game] = []
    @Published var steamRunning = false
    @Published var wineRunning = false
    @Published var running: Set<String> = []
    @Published var launches: [String: Launch] = [:]
    @Published var selectedID: String?
    @Published var steamStarting: Date?
    @Published var settingsGame: Game?
    @Published var recordingAppID: String?
    @Published var focusResult: [String: Bool] = [:]
    @Published var keyboardHint = false
    @Published var showEpic = false
    @Published var showReport = false
    private var refreshing = false
    private var autoProfiled: Set<String> = []
    @Published var verdicts: [String: GameVerdict] = [:]
    @Published var runStats: [String: RunStats] = [:]
    private var verdictsLoaded = false

    var featured: Game? {
        if let id = selectedID, let g = games.first(where: { $0.id == id }) { return g }
        return games.first(where: { running.contains($0.id) }) ?? games.first
    }
    var busy: Bool { !running.isEmpty || launches.values.contains { $0.phase != .failed } }

    func phase(_ g: Game) -> Phase? {
        if running.contains(g.id) { return .running }
        return launches[g.id]?.phase
    }

    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        let offsets = launches.mapValues(\.logOffset)
        Task.detached(priority: .utility) {
            let snap = Library.gather(offsets)
            await self.apply(snap)
        }
    }

    nonisolated static func gather(_ offsets: [String: UInt64]) -> Snapshot {
        let games = SteamLibrary.sorted(SteamLibrary.load() + EpicLibrary.load())
        let ps = Shell.run("/bin/ps -axww -o command=")
        let win = FocusHandoff.windowsCommandLines(ps)
        var r: Set<String> = []
        for g in games {
            if g.isEpic {
                if g.isReady, let m = g.match, win.contains(where: { $0.contains(m) }) { r.insert(g.id) }
            } else if !g.installDir.isEmpty {
                if ps.contains("steamapps\\common\\\(g.installDir)\\") ||
                   ps.contains("steamapps/common/\(g.installDir)/") { r.insert(g.id) }
            }
        }
        let wine = !win.isEmpty || (!cfg.wrapper.isEmpty && ps.contains(cfg.wrapper + "/Contents/"))
        return Snapshot(games: games, steamRunning: ps.contains("Steam\\steam.exe"), wineRunning: wine, running: r,
                        logs: offsets.mapValues { Shell.readLog(from: $0) }, recording: activeRecordingAppID())
    }

    func makeLauncher(_ g: Game) {
        let id = g.id, name = g.name
        Task.detached(priority: .userInitiated) {
            let (j, e) = pyJSON("launcherctl.py", ["create", id])
            await MainActor.run {
                if let path = j?["path"] as? String {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                } else {
                    let a = NSAlert()
                    a.messageText = "Couldn't add a launcher for \(name)"
                    a.informativeText = e ?? "Something went wrong."
                    a.runModal()
                }
            }
        }
    }

    func explain(_ id: String) {
        Task.detached(priority: .utility) {
            let (j, _) = pyJSON("libraryctl.py", ["explain", id])
            let text = j?["text"] as? String ?? ""
            await MainActor.run {
                if !text.isEmpty, self.launches[id]?.phase == .failed { self.launches[id]?.note = text }
                self.loadVerdicts()
            }
        }
    }

    nonisolated static func rescueCount(_ log: String) -> Int {
        log.components(separatedBy: "rescue: restarting ").count - 1
    }

    func loadVerdicts() {
        verdictsLoaded = true
        Task.detached(priority: .utility) {
            let r = profilectl("status")
            let v = r.status == 0 ? GameVerdict.parse(r.out) : [:]
            let (sj, _) = pyJSON("libraryctl.py", ["stats-all"])
            let st = (sj ?? [:]).compactMapValues { x -> RunStats? in
                guard let d = x as? [String: Any] else { return nil }
                return RunStats(launches: Int(num(d["launches"]) ?? 0), quickCloses: Int(num(d["quickCloses"]) ?? 0),
                                rescues: Int(num(d["rescues"]) ?? 0))
            }
            await MainActor.run {
                if v != self.verdicts { self.verdicts = v }
                if st != self.runStats { self.runStats = st }
            }
        }
    }

    func isBlocked(_ g: Game) -> Bool { verdicts[g.id]?.blocked == true }

    private func apply(_ s: Snapshot) {
        refreshing = false
        if s.games != games { games = s.games; loadVerdicts() }
        if !verdictsLoaded { loadVerdicts() }
        for g in s.games where g.isReady && !autoProfiled.contains(g.id)
            && !FileManager.default.fileExists(atPath: "\(cfg.profiles)/\(g.id).json") {
            autoProfiled.insert(g.id)
            let id = g.id
            Task.detached(priority: .utility) {
                _ = profilectl("autoprofile", id)
                await self.loadVerdicts()
            }
        }
        if s.steamRunning != steamRunning { steamRunning = s.steamRunning }
        if s.wineRunning != wineRunning { wineRunning = s.wineRunning }
        if s.running != running { running = s.running }
        if s.recording != recordingAppID { recordingAppID = s.recording }
        let now = Date()
        var updated = launches
        for (id, var l) in launches {
            let log = s.logs[id] ?? ""
            if s.running.contains(id) {
                l.phase = .running; l.sawRunning = true
                if l.runningSince == nil { l.runningSince = now }
            } else if l.sawRunning, Library.rescueCount(log) > l.rescues {
                l.rescues = Library.rescueCount(log)
                l.phase = .launching
                l.sawRunning = false
                l.runningSince = nil
                l.note = "The game stopped responding, so Game Library changed a setting and is starting it again."
            } else if l.sawRunning {
                FocusHandoff.shared.cancel(id, "the game quit")
                let ran = now.timeIntervalSince(l.runningSince ?? now)
                guard ran < cfg.quickExitSeconds else { updated[id] = nil; continue }
                l.phase = .failed
                l.sawRunning = false
                l.note = "The game closed after \(Int(ran)) seconds. Show Launcher Log (in More) has the lines from just before it closed; then try again."
                explain(id)
            } else if l.phase == .failed {
            } else if let r = log.range(of: "NOT starting Steam: ") {
                l.phase = .failed
                l.note = String(log[r.upperBound...].prefix { $0 != "\n" })
                FocusHandoff.shared.cancel(id, "Steam wasn't started: another program is open in Wine")
            } else if let r = log.range(of: "NOT launching: ") {
                l.phase = .failed
                l.note = String(log[r.upperBound...].prefix { $0 != "\n" })
                FocusHandoff.shared.cancel(id, "the launch was refused")
                loadVerdicts()
            } else if log.contains("did not start within 3 min") || now.timeIntervalSince(l.started) > (l.rescues > 0 ? 900 : 300) {
                l.phase = .failed
                explain(id)
                FocusHandoff.shared.cancel(id, "the launch failed")
            } else if log.contains("sending -applaunch \(id)") || log.contains("launching \(id) through the wrapper") {
                l.phase = .launching
            } else {
                l.phase = .startingSteam
            }
            updated[id] = l
        }
        if updated.count != launches.count || updated.contains(where: {
            launches[$0.key]?.phase != $0.value.phase || launches[$0.key]?.runningSince != $0.value.runningSince
        }) {
            launches = updated
        }
        updateKeyboardHint()
        if let st = steamStarting, (s.steamRunning && now.timeIntervalSince(st) > 15) || now.timeIntervalSince(st) > 240 {
            steamStarting = nil
        }
    }

    func updateKeyboardHint() {
        let now = Date()
        let need = launches.contains { id, l in
            guard running.contains(id), let since = l.runningSince else { return false }
            if let ok = focusResult[id] { return !ok }
            return now.timeIntervalSince(since) > 45
        }
        if need != keyboardHint { keyboardHint = need }
    }

    func canPlay(_ g: Game) -> Bool {
        guard g.isReady, !running.contains(g.id), !isBlocked(g) else { return false }
        if let l = launches[g.id], l.phase != .failed { return false }
        return true
    }

    func play(_ g: Game, record: Bool = false) {
        guard canPlay(g) else { return }
        selectedID = g.id
        launches[g.id] = Launch(logOffset: Shell.logSize())
        focusResult[g.id] = nil
        FocusHandoff.shared.onOutcome = { [weak self] id, ok in
            self?.focusResult[id] = ok
            self?.updateKeyboardHint()
        }
        if g.isEpic {
            if let m = g.match { FocusHandoff.shared.expect(appID: g.id, fragment: m, what: "Play \(g.id)", seconds: 300) }
        } else {
            FocusHandoff.shared.expect(appID: g.id, installDir: g.installDir)
        }
        if record { Shell.launcher("play", g.id, "--record") } else { Shell.launcher("play", g.id) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.refresh() }
    }

    func openSteam() {
        steamStarting = Date()
        Shell.launcher("steam")
    }

    static let epicExe = cfg.driveC
        + "/Program Files/Epic Games/Launcher/Portal/Binaries/Win64/EpicGamesLauncher.exe"
    var epicInstalled: Bool { FileManager.default.fileExists(atPath: Self.epicExe) }

    func openEpic() {
        FocusHandoff.shared.expect(appID: "epic", fragment: "Epic Games\\Launcher\\",
                                   what: "Open Epic Games Launcher", seconds: 120)
        Shell.launcher("epic")
    }

    var canQuitAll: Bool {
        steamRunning || wineRunning || !running.isEmpty || recordingAppID != nil || !launches.isEmpty
    }

    func quitAll() {
        launches = [:]
        steamStarting = nil
        FocusHandoff.shared.cancelAll("you quit Steam and the games")
        Shell.launcher("kill")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.refresh() }
    }
}

final class Flag: ObservableObject { @Published var on = false }

@MainActor
final class BatteryCapPref: ObservableObject {
    @Published private(set) var enabled = false
    init() {
        Task.detached {
            let (j, _) = pyJSON("profilectl.py", ["battery-cap"])
            await MainActor.run { self.enabled = j?["enabled"] as? Bool ?? false }
        }
    }
    var binding: Binding<Bool> {
        Binding(get: { self.enabled }, set: { v in
            guard v != self.enabled else { return }
            self.enabled = v
            Task.detached {
                let (j, _) = pyJSON("profilectl.py", ["battery-cap", v ? "on" : "off"])
                await MainActor.run { self.enabled = j?["enabled"] as? Bool ?? false }
            }
        })
    }
}

@MainActor
final class ICloudPref: ObservableObject {
    @Published private(set) var enabled = false
    @Published var error: String?
    init() {
        Task.detached {
            let (j, _) = pyJSON("savectl.py", ["icloud"])
            await MainActor.run { self.enabled = j?["enabled"] as? Bool ?? false }
        }
    }
    var binding: Binding<Bool> {
        Binding(get: { self.enabled }, set: { v in
            guard v != self.enabled else { return }
            self.enabled = v
            Task.detached {
                let (j, e) = pyJSON("savectl.py", ["icloud", v ? "on" : "off"])
                await MainActor.run {
                    self.enabled = j?["enabled"] as? Bool ?? false
                    self.error = e
                }
            }
        })
    }
}

final class Prefs: ObservableObject {
    @Published private(set) var showMenuBar: Bool
    init() { showMenuBar = UserDefaults.standard.object(forKey: "showMenuBar") as? Bool ?? true }
    var menuBarBinding: Binding<Bool> {
        Binding(get: { self.showMenuBar }, set: { v in
            guard v != self.showMenuBar else { return }
            UserDefaults.standard.set(v, forKey: "showMenuBar")
            self.showMenuBar = v
        })
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 28).frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(configuration.isPressed ? 0.75 : 1)))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct ChipStyle: ViewModifier {
    var pressed = false
    func body(content: Content) -> some View {
        content
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 18).frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(pressed ? 0.24 : 0.16)))
    }
}

struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 40, height: 40)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(configuration.isPressed ? 0.24 : 0.16)))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct FooterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { FooterButtonLabel(configuration: configuration) }
}
struct FooterButtonLabel: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @StateObject private var hover = Flag()
    var body: some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(!isEnabled ? 0.25 : configuration.isPressed ? 0.45 : hover.on ? 0.95 : 0.6))
            .contentShape(Rectangle())
            .onHover { hover.on = $0 }
    }
}

struct StatusDot: View {
    var color: Color = .green
    var body: some View { Circle().fill(color).frame(width: 7, height: 7) }
}

struct PlayControl: View {
    let game: Game
    @EnvironmentObject var lib: Library

    var body: some View {
        Group {
            if !game.isReady {
                if game.isEpic {
                    Button { lib.showEpic = true } label: { Text(game.notReadyText).modifier(ChipStyle()) }
                        .buttonStyle(.plain)
                        .help("Open Epic Games to pause, resume or check this install")
                } else {
                    Text(game.notReadyText).modifier(ChipStyle())
                }
            } else if lib.isBlocked(game) && lib.phase(game) != .running {
                HStack(spacing: 7) { Image(systemName: "nosign").font(.system(size: 13)); Text("Won't run on Mac") }
                    .modifier(ChipStyle())
                    .help(lib.verdicts[game.id]?.reason ?? "")
            } else {
                switch lib.phase(game) {
                case .running:
                    HStack(spacing: 8) {
                        StatusDot()
                        Text(lib.recordingAppID == game.id ? "Playing · Recording" : "Playing")
                    }.modifier(ChipStyle())
                case .startingSteam:
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text(game.isEpic ? "Starting…" : "Starting Steam…") }.modifier(ChipStyle())
                case .launching:
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Launching…") }.modifier(ChipStyle())
                case .failed:
                    Button("Try Again") { lib.play(game) }.buttonStyle(PrimaryButtonStyle())
                case nil:
                    Button { lib.play(game) } label: {
                        HStack(spacing: 7) { Image(systemName: "play.fill").font(.system(size: 12)); Text("Play") }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
            }
        }
        .animation(.easeInOut(duration: 0.15), value: lib.phase(game))
    }
}

let heroHeight: CGFloat = 400

struct HeroView: View {
    let game: Game
    @EnvironmentObject var lib: Library
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
            VStack(alignment: .leading, spacing: 14) {
                if let logo = ImageCache.shared.image(game.logoPath) {
                    Image(nsImage: logo).resizable().aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 380, maxHeight: 130, alignment: .bottomLeading)
                        .shadow(color: .black.opacity(0.6), radius: 12)
                } else {
                    Text(game.name).font(.system(size: 42, weight: .heavy)).foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 10)
                }
                Text([game.lastPlayedText, game.playtimeText, game.sizeText, lib.runStats[game.id]?.text].compactMap { $0 }.joined(separator: "  ·  "))
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.7))

                HStack(spacing: 10) {
                    PlayControl(game: game)
                        .keyboardShortcut(.defaultAction)
                    Button { lib.settingsGame = game } label: { Image(systemName: "slider.horizontal.3") }
                        .buttonStyle(IconButtonStyle())
                        .help("Game Settings")
                    Menu {
                        Button("Game Settings…") { lib.settingsGame = game }
                        Divider()
                        Button("Play and Record Performance") { lib.play(game, record: true) }
                            .disabled(!lib.canPlay(game))
                        Button("Performance History…") { lib.selectedID = game.id; openWindow(id: "performance") }
                        Button("Play Sessions…") { lib.selectedID = game.id; openWindow(id: "sessions") }
                        Button("Save Backups…") { lib.selectedID = game.id; openWindow(id: "saves") }
                        Button("Snapshots…") { openWindow(id: "snapshots") }
                        Divider()
                        Button("Add Launcher to Desktop") { lib.makeLauncher(game) }
                        Button("Show Game Files in Finder") {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: game.installPath)
                        }
                        if game.isEpic {
                            Button("Manage in Epic Games…") { lib.showEpic = true }
                        } else {
                            Button("Open Store Page") {
                                NSWorkspace.shared.open(URL(string: "https://store.steampowered.com/app/\(game.id)/")!)
                            }
                        }
                        Divider()
                        Button("Show Launcher Log") { NSWorkspace.shared.open(URL(fileURLWithPath: launcherLog)) }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.button).menuIndicator(.hidden)
                    .buttonStyle(IconButtonStyle())
                    .fixedSize()
                    .help("More")
                }
                if let v = lib.verdicts[game.id], v.blocked {
                    Text(v.reason + " Play is turned off; nothing is worked around.")
                        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                        .frame(maxWidth: 560, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                } else if lib.phase(game) == .launching, let note = lib.launches[game.id]?.note {
                    Text(note)
                        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                } else if lib.phase(game) == .failed {
                    Text(lib.launches[game.id]?.note ?? (game.isEpic
                        ? "The game didn't start. Show Launcher Log (in More) has the details; then try again."
                        : "The game didn't start. Open Steam to check for an update or prompt, then try again."))
                        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                }
            }
            .padding(.horizontal, 40).padding(.bottom, 28)
        }
        .frame(height: heroHeight)
        .frame(maxWidth: .infinity)
    }
}

struct HeroBackdrop: View {
    let game: Game
    let top: CGFloat
    let bottom: CGFloat

    var body: some View {
        ZStack {
            if let img = ImageCache.shared.image(game.heroPath ?? game.headerPath) {
                Color.clear
                    .overlay { Image(nsImage: img).resizable().scaledToFill().scaleEffect(1.12, anchor: .bottom) }
                    .clipped()
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.0),
                                                 .init(color: .black, location: 0.5),
                                                 .init(color: .clear, location: 1.0)],
                                         startPoint: .top, endPoint: .bottom))
            } else {
                LinearGradient(colors: [Theme.accent.opacity(0.4), Theme.bg], startPoint: .top, endPoint: .bottom)
            }
            LinearGradient(colors: [Color.black.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: .clear, location: 0.0),
                                   .init(color: Theme.bg.opacity(0.35), location: 0.45),
                                   .init(color: Theme.bg.opacity(0.85), location: 0.82),
                                   .init(color: Theme.bg, location: 0.97)],
                           startPoint: .top, endPoint: .bottom)
        }
        .frame(maxWidth: .infinity)
        .frame(height: max(0, bottom - top))
        .clipped()
        .offset(y: top)
        .allowsHitTesting(false)
    }
}

struct ContentTopKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

final class ScrollState: ObservableObject {
    @Published var contentTop: CGFloat = 0
    private var rest: CGFloat?
    func update(_ y: CGFloat) {
        if rest == nil { rest = y }
        if abs(y - contentTop) > 0.25 { contentTop = y }
    }
    var backdropTop: CGFloat { min(0, contentTop - (rest ?? contentTop)) }
    var backdropBottom: CGFloat { contentTop + heroHeight }
}

struct GameCard: View {
    let game: Game
    @EnvironmentObject var lib: Library
    @StateObject private var hover = Flag()

    var selected: Bool { lib.featured?.id == game.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                cover
                if hover.on && game.isReady && lib.phase(game) == nil && !lib.isBlocked(game) {
                    Color.black.opacity(0.3)
                    Button { lib.play(game) } label: {
                        Image(systemName: "play.fill").font(.system(size: 17)).foregroundStyle(.black)
                            .offset(x: 1)
                            .frame(width: 46, height: 46).background(Circle().fill(.white))
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .topTrailing) { badge.padding(8) }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(selected ? 3 : 0)
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(.white.opacity(selected ? 0.9 : 0), lineWidth: 2))
            .animation(.easeOut(duration: 0.15), value: hover.on)

            VStack(alignment: .leading, spacing: 3) {
                Text(game.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text([game.playtimeText, game.sizeText].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover.on = $0 }
        .onTapGesture(count: 2) { lib.play(game) }
        .onTapGesture { withAnimation(.easeInOut(duration: 0.25)) { lib.selectedID = game.id } }
        .contextMenu {
            Button("Play") { lib.play(game) }.disabled(!lib.canPlay(game) || lib.phase(game) != nil)
            Divider()
            Button("Show Game Files in Finder") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: game.installPath)
            }
            if game.isEpic {
                Button("Manage in Epic Games…") { lib.showEpic = true }
            } else {
                Button("Open Store Page") {
                    NSWorkspace.shared.open(URL(string: "https://store.steampowered.com/app/\(game.id)/")!)
                }
            }
        }
    }

    @ViewBuilder var cover: some View {
        Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit).frame(maxWidth: .infinity).overlay {
            if let img = ImageCache.shared.image(game.coverPath) {
                Image(nsImage: img).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [Theme.accent.opacity(0.6), Theme.card], startPoint: .top, endPoint: .bottom)
                    if let img = ImageCache.shared.image(game.headerPath) {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Text(game.name).font(.title3.bold()).multilineTextAlignment(.center)
                            .foregroundStyle(.white).padding()
                    }
                }
            }
        }
        .clipped()
    }

    @ViewBuilder var badge: some View {
        switch lib.phase(game) {
        case .running:
            HStack(spacing: 6) { StatusDot(); Text("Playing") }
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.black.opacity(0.7)))
        case .startingSteam, .launching:
            ProgressView().controlSize(.small).padding(6).background(Circle().fill(.black.opacity(0.65)))
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .padding(6).background(Circle().fill(.black.opacity(0.65)))
        case nil:
            if game.isReady && lib.isBlocked(game) {
                Text("Won't run on Mac")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.black.opacity(0.7)))
                    .help(lib.verdicts[game.id]?.reason ?? "")
            } else if !game.isReady {
                Text(game.badgeText)
                    .font(.caption.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4).background(Capsule().fill(.black.opacity(0.65)))
            }
        }
    }
}

struct StatusBar: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var updates: UpdateModel
    @StateObject private var confirmQuit = Flag()

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                if lib.steamStarting != nil && !lib.steamRunning { ProgressView().controlSize(.mini) }
                else { StatusDot(color: lib.steamRunning ? .green : .white.opacity(0.25)) }
                Text(lib.steamRunning ? "Steam running" : lib.steamStarting != nil ? "Starting Steam…" : "Steam off")
                    .foregroundStyle(.white.opacity(0.6))
            }
            if lib.recordingAppID != nil {
                HStack(spacing: 6) { Circle().fill(Color.red).frame(width: 7, height: 7); Text("Recording performance") }
                    .foregroundStyle(.white.opacity(0.6))
            }
            if lib.keyboardHint {
                Text("If keys don't respond in game, press ⌘Tab away and back once.")
                    .foregroundStyle(.white.opacity(0.4)).lineLimit(1).truncationMode(.tail)
            }
            if let problem = cfg.problems.first, !cfg.wrapper.isEmpty {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cfg.configPath)])
                } label: {
                    Label("Config: \(problem)", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow).lineLimit(1).truncationMode(.tail)
                }
                .buttonStyle(.plain)
                .help(cfg.problems.joined(separator: "\n") + "\n\nClick to show \(tildePath(cfg.configPath)) in Finder.")
            }
            Spacer(minLength: 8)
            if let v = updates.latest {
                Button("Update to \(v)…") { updates.showSheet = true }
                    .buttonStyle(FooterButtonStyle())
                    .help("A newer version of \(cfg.libraryName) is out")
            }
            Button("Epic Games…") { lib.showEpic = true }
                .buttonStyle(FooterButtonStyle())
                .help("Sign in to Epic, and install or update your Epic Games Store games")
            Button("Open Steam") { lib.openSteam() }
                .buttonStyle(FooterButtonStyle())
                .help("Open Windows Steam to install, update or manage games")
                .disabled(lib.steamStarting != nil)
            Button("Quit All…") { confirmQuit.on = true }
                .buttonStyle(FooterButtonStyle())
                .help("Force-quit Steam, any running game, and Wine")
                .disabled(!lib.canQuitAll)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 20).frame(height: 34)
        .background(Theme.bg)
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.06)).frame(height: 1) }
        .confirmationDialog("Quit Steam and Wine?", isPresented: $confirmQuit.on) {
            Button("Quit Everything", role: .destructive) { lib.quitAll() }
        } message: {
            Text((lib.running.isEmpty ? "Steam and every Windows program in Wine will be closed."
                  : "A game is running. Unsaved progress will be lost. Quitting from inside the game is safer.")
                 + (lib.recordingAppID != nil ? " The performance recording stops and is saved." : "")
                 + (lib.epicInstalled ? " The Epic Games Launcher closes too, if it is open." : ""))
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var updates: UpdateModel
    @StateObject private var scroll = ScrollState()
    @StateObject private var epic = EpicStore()
    let tick = Timer.publish(every: 2.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Theme.bg
                if let g = lib.featured {
                    HeroBackdrop(game: g, top: scroll.backdropTop, bottom: scroll.backdropBottom)
                        .id(g.id).transition(.opacity)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let g = lib.featured {
                            HeroView(game: g).id(g.id).transition(.opacity)
                            HStack(alignment: .firstTextBaseline) {
                                Text("Library").font(.title2.bold()).foregroundStyle(.white)
                                Text("\(lib.games.count) game\(lib.games.count == 1 ? "" : "s")")
                                    .foregroundStyle(.white.opacity(0.5))
                            }
                            .padding(.horizontal, 40).padding(.top, 8)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 220), spacing: 26)],
                                      alignment: .leading, spacing: 30) {
                                ForEach(lib.games) { GameCard(game: $0) }
                            }
                            .padding(.horizontal, 40).padding(.top, 16).padding(.bottom, 32)
                        } else {
                            empty
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { geo in
                        Color.clear.preference(key: ContentTopKey.self, value: geo.frame(in: .named("root")).minY)
                    })
                }
                .scrollIndicators(.never)
            }
            .coordinateSpace(name: "root")
            .ignoresSafeArea(edges: .top)
            .onPreferenceChange(ContentTopKey.self) { scroll.update($0) }
            StatusBar()
                .sheet(isPresented: $lib.showEpic) {
                    EpicSheet(store: epic) { lib.showEpic = false }.environmentObject(lib)
                }
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .frame(minWidth: 760, minHeight: 600)
        .onAppear { lib.refresh(); if !cfg.wrapper.isEmpty { updates.checkIfDue() } }
        .onReceive(tick) { _ in lib.refresh() }
        .sheet(isPresented: $updates.showSheet) { UpdateSheet(model: updates) { updates.showSheet = false } }
        .sheet(isPresented: $lib.showReport) { ReportSheet(gameID: lib.featured?.id) { lib.showReport = false } }
        .sheet(item: $lib.settingsGame) { g in
            GameSettingsSheet(game: g, isRunning: lib.running.contains(g.id), steamRunning: lib.steamRunning) {
                lib.settingsGame = nil
            }
        }
    }

    @ViewBuilder var empty: some View {
        if cfg.wrapper.isEmpty || cfg.needsDeveloperTools {
            SetupView()
        } else {
            VStack(spacing: 14) {
                Image(systemName: "gamecontroller").font(.system(size: 56)).foregroundStyle(.white.opacity(0.4))
                Text("No games installed yet").font(.title2.bold()).foregroundStyle(.white)
                Text("Install a game from Steam or Epic Games, and it will show up here.").foregroundStyle(.white.opacity(0.6))
                HStack(spacing: 10) {
                    Button("Open Steam") { lib.openSteam() }.buttonStyle(PrimaryButtonStyle())
                    Button { lib.showEpic = true } label: { Text("Epic Games…").modifier(ChipStyle()) }.buttonStyle(.plain)
                }
                .padding(.top, 6)
            }
            .frame(maxWidth: .infinity).padding(.top, 180)
        }
    }
}

@main
struct GameLibraryApp: App {
    @StateObject private var lib = Library()
    @StateObject private var updates = UpdateModel()
    @StateObject private var prefs = Prefs()
    @StateObject private var batteryCap = BatteryCapPref()
    @StateObject private var icloud = ICloudPref()

    init() {
        if CommandLine.arguments.contains("--list") {
            for g in SteamLibrary.sorted(SteamLibrary.load() + EpicLibrary.load()) {
                print("\(g.id)\t\(g.name)\t\(g.isEpic ? "epic" : "steam")\tready=\(g.isReady)\tsize=\(g.sizeText)\tplaytime=\(g.playtimeMinutes ?? 0)m\t"
                      + (g.isEpic ? "path=\(g.installPath)\tmatch=\(g.match ?? "-")\tstate=\(g.epicState ?? "-")" : "dir=\(g.installDir)"))
                for (k, v) in [("cover", g.coverPath), ("hero", g.heroPath), ("logo", g.logoPath), ("header", g.headerPath)] {
                    print("\t\(k)=\(v ?? "-")")
                }
            }
            exit(0)
        }
        if cfg.scripts.hasSuffix(".app/Contents/Resources/scripts") {
            let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers").path
            Shell.run("/usr/bin/xattr -dr com.apple.quarantine \(shq(helpers)) >/dev/null 2>&1 &")
        }
        if let i = CommandLine.arguments.firstIndex(of: "--test-settings"), i + 1 < CommandLine.arguments.count {
            exit(MainActor.assumeIsolated { runSettingsSelfTest(appid: CommandLine.arguments[i + 1]) })
        }
    }

    var body: some Scene {
        WindowGroup("Game Library") {
            ContentView().environmentObject(lib).environmentObject(updates)
                .onAppear(perform: snapshotIfRequested)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1040, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Library") {
                Button("Play") { if let g = lib.featured { lib.play(g) } }
                    .keyboardShortcut("p", modifiers: .command)
                    .disabled(lib.featured.map { !lib.canPlay($0) } ?? true)
                Button("Play and Record Performance") { if let g = lib.featured { lib.play(g, record: true) } }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(lib.featured.map { !lib.canPlay($0) } ?? true)
                Button("Game Settings…") { lib.settingsGame = lib.featured }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(lib.featured == nil)
                PerformanceMenuItem()
                WindowMenuItem(title: "Play Sessions…", id: "sessions", key: "j")
                WindowMenuItem(title: "Save Backups…", id: "saves", key: nil)
                SnapshotsMenuItem()
                Button("Refresh") { lib.refresh() }.keyboardShortcut("r", modifiers: .command)
                Divider()
                Button("Open Steam") { lib.openSteam() }.keyboardShortcut("o", modifiers: .command)
                Button("Epic Games…") { lib.showEpic = true }.keyboardShortcut("e", modifiers: [.command, .shift])
                if lib.epicInstalled {
                    Button("Open Epic Games Launcher") { lib.openEpic() }
                }
                WindowMenuItem(title: "Get Games…", id: "store", key: "g")
                WindowMenuItem(title: "Controller Test…", id: "controller", key: nil)
                WindowMenuItem(title: "Wine Engine…", id: "engine", key: nil)
                WindowMenuItem(title: "Disk Space…", id: "disk", key: nil)
                Divider()
                Toggle("Battery Mode (frame cap, lighter graphics)", isOn: batteryCap.binding)
                Toggle("Copy Save Backups to iCloud Drive", isOn: icloud.binding)
                Toggle("Show in Menu Bar", isOn: prefs.menuBarBinding)
                Button("Show Launcher Log") { NSWorkspace.shared.open(URL(fileURLWithPath: launcherLog)) }
            }
            CommandGroup(replacing: .help) {
                WindowMenuItem(title: "Credits & Support", id: "credits", key: nil)
                Button("Report a Problem…") { lib.showReport = true }
                Button("Check for Updates…") { updates.check(manual: true) }
            }
        }
        MenuBarExtra(cfg.libraryName, systemImage: "gamecontroller", isInserted: prefs.menuBarBinding) {
            MenuBarContent().environmentObject(lib)
        }
        Window("Play Sessions", id: "sessions") { SessionsWindow().environmentObject(lib) }
            .defaultSize(width: 900, height: 640)
        Window("Save Backups", id: "saves") { SavesWindow().environmentObject(lib) }
            .defaultSize(width: 760, height: 520)
        Window("Get Games", id: "store") { StoreWindow() }
            .defaultSize(width: 700, height: 680)
        Window("Controller Test", id: "controller") { ControllerWindow() }
            .defaultSize(width: 560, height: 420)
        Window("Wine Engine", id: "engine") { EngineWindow().environmentObject(lib) }
            .defaultSize(width: 700, height: 540)
        Window("Disk Space", id: "disk") { DiskWindow() }
            .defaultSize(width: 640, height: 600)

        Window("Credits & Support", id: "credits") { CreditsWindow() }
            .defaultSize(width: 560, height: 620)
        Window("Performance", id: "performance") {
            PerformanceWindow().environmentObject(lib)
        }
        .defaultSize(width: 1080, height: 780)
        Window("Snapshots", id: "snapshots") {
            SnapshotsWindow().environmentObject(lib)
        }
        .defaultSize(width: 900, height: 560)
    }

    private func snapshotIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["GL_SNAPSHOT"] else { return }
        NSApp.windows.forEach { $0.alphaValue = 0 }
        if let id = env["GL_GAME"] { lib.selectedID = id }
        if let name = env["GL_WINDOW"] {
            NSApp.appearance = NSAppearance(named: .darkAqua)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let views: [String: (AnyView, NSSize)] = [
                    "sessions": (AnyView(SessionsWindow().environmentObject(lib)), NSSize(width: 900, height: 640)),
                    "saves": (AnyView(SavesWindow().environmentObject(lib)), NSSize(width: 760, height: 520)),
                    "store": (AnyView(StoreWindow()), NSSize(width: 700, height: 680)),
                    "controller": (AnyView(ControllerWindow()), NSSize(width: 560, height: 420)),
                    "credits": (AnyView(CreditsWindow()), NSSize(width: 560, height: 620)),
                    "disk": (AnyView(DiskWindow()), NSSize(width: 640, height: 600)),
                    "engine": (AnyView(EngineWindow().environmentObject(lib)), NSSize(width: 700, height: 540)),
                    "runtimes": (AnyView(Form { RuntimeSection(gameID: env["GL_GAME"] ?? "") }.formStyle(.grouped)), NSSize(width: 560, height: 420)),
                    "report": (AnyView(ReportSheet(gameID: lib.featured?.id, close: {}).background(Color(nsColor: .windowBackgroundColor))), NSSize(width: 460, height: 220)),
                    "update": (AnyView(UpdateSheet(model: { let m = UpdateModel(); m.latest = "1.2"; m.notes = "Sample notes"; m.engine = "WS12WineSikarugir11.0_1"; return m }(), close: {}).background(Color(nsColor: .windowBackgroundColor))), NSSize(width: 480, height: 300)),
                ]
                guard let (view, size) = views[name] else { exit(2) }
                let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
                w.alphaValue = 0
                w.appearance = NSAppearance(named: .darkAqua)
                w.contentView = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
                w.orderFront(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + (Double(env["GL_WAIT"] ?? "") ?? 6)) {
                    guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { exit(1) }
                    (w.appearance ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance { v.cacheDisplay(in: v.bounds, to: rep) }
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                    exit(0)
                }
            }
            return
        }
        if env["GL_PERF"] != nil || env["GL_SNAPS"] != nil || env["GL_EPIC"] != nil {
            NSApp.appearance = NSAppearance(named: .darkAqua)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let snaps = env["GL_SNAPS"] != nil, sheet = env["GL_SNAPS"] == "sheet", epic = env["GL_EPIC"] != nil
                let size = epic ? NSSize(width: 660, height: 580) : sheet ? NSSize(width: 460, height: 330)
                         : snaps ? NSSize(width: 900, height: 560) : NSSize(width: 1080, height: 780)
                let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                 styleMask: [.titled], backing: .buffered, defer: false)
                w.alphaValue = 0
                w.appearance = NSAppearance(named: .darkAqua)
                let sample = PrefixSnapshot(id: "sample", date: Date().addingTimeInterval(-600), isAuto: false,
                                            reason: "Baseline with Steam closed", engine: "", takenWhileRunning: false)
                w.contentView = epic ? NSHostingView(rootView: AnyView(EpicSheet(store: EpicStore(), close: {}).environmentObject(lib)
                                                                          .background(Color(nsColor: .windowBackgroundColor)).preferredColorScheme(.dark)))
                              : sheet ? NSHostingView(rootView: AnyView(RestoreSheet(store: SnapshotStore(), snapshot: sample, blocked: env["GL_BLOCKED"])
                                                                          .background(Color(nsColor: .windowBackgroundColor)).preferredColorScheme(.dark)))
                              : snaps ? NSHostingView(rootView: AnyView(SnapshotsWindow().environmentObject(lib).environment(\.colorScheme, .dark)))
                                      : NSHostingView(rootView: AnyView(PerformanceWindow().environmentObject(lib).environment(\.colorScheme, .dark).background(Color(white: 0.13))))
                w.orderFront(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { exit(1) }
                    (w.appearance ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance {
                        v.cacheDisplay(in: v.bounds, to: rep)
                    }
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                    exit(0)
                }
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if env["GL_SHEET"] != nil { lib.settingsGame = lib.featured }
            if env["GL_BLOCK"] != nil, let g = lib.featured {
                lib.verdicts[g.id] = GameVerdict(blocked: true, reason: "Easy Anti-Cheat needs its Windows kernel driver, or a Linux-only runtime from Proton; Wine on macOS has neither.", names: ["Easy Anti-Cheat"])
            }
            if let fake = env["GL_FAKE"], let g = lib.featured {
                let phase: Phase = ["running": .running, "launching": .launching, "failed": .failed][fake] ?? .startingSteam
                if phase == .running { lib.running.insert(g.id) }
                lib.launches[g.id] = Launch(phase: phase, logOffset: UInt64.max, sawRunning: false,
                                            note: env["GL_FAKE_NOTE"])
                if fake == "running" { lib.steamRunning = true }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
            let main = NSApp.windows.first(where: { $0.contentView != nil && !$0.isSheet })
            let target = env["GL_SHEET"] != nil ? (main?.attachedSheet ?? main) : main
            guard let w = target, let v = w.contentView,
                  let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { exit(1) }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            exit(0)
        }
    }
}

struct WindowMenuItem: View {
    let title: String
    let id: String
    let key: Character?
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        if let key {
            Button(title) { openWindow(id: id) }.keyboardShortcut(KeyEquivalent(key), modifiers: .command)
        } else {
            Button(title) { openWindow(id: id) }
        }
    }
}

struct PerformanceMenuItem: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Performance History…") { openWindow(id: "performance") }.keyboardShortcut("y", modifiers: .command)
    }
}
