import SwiftUI
import AppKit
import Charts
import GameController

func pyTool(_ script: String, _ args: [String]) -> ProcResult {
    runProcess("/usr/bin/python3", ["-I", cfg.tool(script)] + args)
}

func pyJSON(_ script: String, _ args: [String]) -> ([String: Any]?, String?) {
    let r = pyTool(script, args)
    guard r.status == 0, let j = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any] else {
        let e = r.err.replacingOccurrences(of: script.replacingOccurrences(of: ".py", with: "") + ": ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (nil, e.isEmpty ? "Something went wrong (exit \(r.status))." : e)
    }
    return (j, nil)
}

func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
let isBundledApp = cfg.scripts.hasSuffix(".app/Contents/Resources/scripts")

struct GamePicker: View {
    @EnvironmentObject var lib: Library
    @Binding var id: String

    var body: some View {
        Picker("Game", selection: $id) {
            ForEach(lib.games) { Text($0.name).tag($0.id) }
        }
        .labelsHidden()
        .frame(maxWidth: 260)
        .onAppear { if id.isEmpty { id = lib.featured?.id ?? "" } }
        .onChange(of: lib.selectedID) { _, n in if let n { id = n } }
    }
}

struct PlaySession: Identifiable {
    let id: String
    let start: Date
    let minutes: Int
    let avg: Double?
    let p5: Double?
    let low1: Double?
    let chipMax: Double?
    let hotMinutes: Int
    let thermal: String
    let batteryUsed: Int?
    let onBattery: Bool
    let cap: Int
    let source: String
    let reason: String

    init(_ j: [String: Any]) {
        id = j["id"] as? String ?? UUID().uuidString
        let iso = ISO8601DateFormatter()
        start = iso.date(from: j["start"] as? String ?? "") ?? Date.distantPast
        minutes = Int(num(j["seconds"]) ?? 0) / 60
        let fps = j["fps"] as? [String: Any] ?? [:]
        avg = num(fps["avg"]); p5 = num(fps["p5"]); low1 = num(fps["low1"])
        let chip = j["chip"] as? [String: Any] ?? [:]
        chipMax = num(chip["max"])
        hotMinutes = Int(num(chip["hotSeconds"]) ?? 0) / 60
        thermal = (j["thermal"] as? [String: Any])?["worst"] as? String ?? "nominal"
        let b = j["battery"] as? [String: Any] ?? [:]
        onBattery = b["onBattery"] as? Bool ?? false
        if let s = num(b["start"]), let e = num(b["end"]), onBattery { batteryUsed = Int(s - e) } else { batteryUsed = nil }
        let a = j["applied"] as? [String: Any] ?? [:]
        cap = Int(num(a["fpsCap"]) ?? 0)
        source = a["source"] as? String ?? "user"
        reason = a["reason"] as? String ?? ""
    }

    var label: String { sessionDateFormat.string(from: start) }
    var capText: String {
        let c = cap > 0 ? "\(cap) fps" : "Off"
        return source == "guard" ? "\(c) (guard)" : source == "tune" ? "\(c) (tuning)" : c
    }
}

struct SettingsGroup: Identifiable {
    let id = UUID()
    let label: String
    let sessions: Int
    let fps: Double?
    let p5: Double?
    let vsBest: Double?
    let minutes: Int

    init(_ j: [String: Any]) {
        label = j["label"] as? String ?? ""
        sessions = Int(num(j["sessions"]) ?? 0)
        fps = num(j["fps"]); p5 = num(j["p5"]); vsBest = num(j["vsBest"])
        minutes = Int(num(j["minutes"]) ?? 0)
    }
}

@MainActor
final class SessionStore: ObservableObject {
    @Published var sessions: [PlaySession] = []
    @Published var groups: [SettingsGroup] = []
    @Published var guardText = ""
    @Published var tuneText = ""
    @Published var batteryText = ""
    @Published var error: String?
    @Published var loading = false
    @Published var gameID = ""
    @Published var hover: String?

    func load(_ id: String) {
        guard !id.isEmpty else { return }
        loading = true
        Task.detached {
            let (j, e) = pyJSON("sessionctl.py", ["list", id])
            await MainActor.run {
                self.loading = false
                self.error = e
                guard let j else { return }
                self.sessions = (j["sessions"] as? [[String: Any]] ?? []).map(PlaySession.init)
                self.groups = (j["settings"] as? [[String: Any]] ?? []).map(SettingsGroup.init)
                if !(j["thermalGuard"] as? Bool ?? true) {
                    self.guardText = "Thermal guard is off for this game."
                } else if let g = j["guard"] as? [String: Any], let r = g["reason"] as? String {
                    self.guardText = "Thermal guard: \(r)."
                } else {
                    self.guardText = "Thermal guard: on. Nothing to change; the last session stayed cool enough."
                }
                let t = j["tune"] as? [String: Any] ?? [:]
                if j["autoTune"] as? Bool ?? false {
                    let done = (t["results"] as? [String: Any])?.count ?? 0
                    let total = (t["candidates"] as? [Any])?.count ?? 0
                    self.tuneText = total > 0 ? "Auto-tune: \(done) of \(total) trials done. Each needs a session of at least \(Int(cfg.minSessionMinutes)) minutes."
                                              : "Auto-tune starts with your next session."
                } else if let w = num(t["winner"]) {
                    self.tuneText = "Auto-tune picked \(Int(w)) fps."
                } else {
                    self.tuneText = ""
                }
                let bcap = (j["batteryCapEnabled"] as? Bool ?? false) ? ((j["batteryCap"] as? Int) ?? 0) : 0
                let capText = bcap > 0 ? " On battery it starts capped at \(bcap) fps." : ""
                if let b = j["battery"] as? [String: Any], let per = num(b["percentPerHour"]) {
                    let full = num(b["hoursFromFull"]).map { h in
                        let m = Int((h * 60).rounded())
                        return ", about \(m / 60) h \(m % 60) min from full"
                    } ?? ""
                    self.batteryText = "On battery this game uses about \(Int(per.rounded()))% an hour\(full).\(capText)"
                } else {
                    self.batteryText = bcap > 0 ? "On battery it starts capped at \(bcap) fps." : ""
                }
            }
        }
    }
}

struct SessionsWindow: View {
    @EnvironmentObject var lib: Library
    @StateObject private var store = SessionStore()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Play sessions").font(.headline)
                    Text("Every time you play, with Session history on. Frame rates are per second; the 5% low is the slowest 5% of seconds.")
                        .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                GamePicker(id: $store.gameID)
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            Divider()
            if store.sessions.isEmpty {
                Text(store.loading ? "Loading…" : store.error ?? "No sessions yet. Play for a minute or more and it shows up here.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                chart.padding(20).frame(height: 230)
                Divider()
                table
                if store.groups.count > 1 {
                    Divider()
                    comparison
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 3) {
                Text(store.guardText)
                if !store.tuneText.isEmpty { Text(store.tuneText) }
                if !store.batteryText.isEmpty { Text(store.batteryText) }
            }
            .font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(minWidth: 820, minHeight: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("Play Sessions")
        .onChange(of: store.gameID) { _, id in store.load(id) }
        .onAppear { store.load(store.gameID) }
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Compared by settings").font(.subheadline.weight(.semibold))
            ForEach(store.groups) { g in
                HStack(spacing: 12) {
                    Text(g.label).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 8)
                    Text("\(g.sessions) \(g.sessions == 1 ? "session" : "sessions")").foregroundStyle(.secondary)
                    Text("\(g.fps.map { String(format: "%.0f", $0) } ?? "–") fps").monospacedDigit().frame(width: 64, alignment: .trailing)
                    Text("\(g.p5.map { String(format: "%.0f", $0) } ?? "–") low").monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 64, alignment: .trailing)
                    Text(g.vsBest.map { $0 == 0 ? "best" : String(format: "%+.0f", $0) } ?? "").monospacedDigit()
                        .foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                }
                .font(.callout)
            }
            Text("Sessions of \(Int(cfg.minSessionMinutes)) minutes or more. This is not a fixed benchmark: the scene differs between sessions, so only big gaps mean much.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    private var recent: [PlaySession] { Array(store.sessions.prefix(30).reversed()) }

    private var chart: some View {
        Chart {
            ForEach(recent) { s in
                BarMark(x: .value("Session", s.label), y: .value("Average fps", s.avg ?? 0), width: .ratio(0.55))
                    .foregroundStyle(Color(red: 0.36, green: 0.58, blue: 0.92))
                    .cornerRadius(4)
                    .opacity(store.hover == nil || store.hover == s.label ? 1 : 0.45)
            }
            if let h = store.hover, let s = recent.first(where: { $0.label == h }) {
                RuleMark(x: .value("Session", h))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.label).font(.caption.weight(.semibold))
                            Text("\(s.avg.map { String(format: "%.0f", $0) } ?? "–") fps average, \(s.p5.map { String(format: "%.0f", $0) } ?? "–") at the 5% low")
                            Text("\(s.minutes) min · chip up to \(s.chipMax.map { String(format: "%.0f °C", $0) } ?? "–") · cap \(s.capText)")
                        }
                        .font(.caption).padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
                    }
            }
        }
        .chartXSelection(value: $store.hover)
        .chartXAxis(.hidden)
        .chartYAxis { AxisMarks(position: .leading) { AxisGridLine().foregroundStyle(.primary.opacity(0.08)); AxisValueLabel() } }
        .chartYAxisLabel("Average fps")
    }

    private var table: some View {
        Table(store.sessions) {
            TableColumn("Played") { Text($0.label).monospacedDigit() }.width(min: 140, ideal: 160)
            TableColumn("Length") { Text("\($0.minutes) min").monospacedDigit() }.width(70)
            TableColumn("Average") { s in Text(s.avg.map { String(format: "%.0f fps", $0) } ?? "–").monospacedDigit() }.width(75)
            TableColumn("5% low") { s in Text(s.p5.map { String(format: "%.0f fps", $0) } ?? "–").monospacedDigit() }.width(70)
            TableColumn("Chip peak") { s in
                Text(s.chipMax.map { String(format: "%.0f °C", $0) } ?? "–").monospacedDigit()
                    .foregroundStyle((s.chipMax ?? 0) >= cfg.hotChipC ? Color(red: 1, green: 0.45, blue: 0.4) : .primary)
            }.width(75)
            TableColumn("Hot") { s in Text(s.hotMinutes > 0 ? "\(s.hotMinutes) min" : "–").monospacedDigit() }.width(55)
            TableColumn("Battery") { s in Text(s.batteryUsed.map { "\($0)%" } ?? (s.onBattery ? "–" : "Plugged in")) }.width(80)
            TableColumn("Cap") { s in Text(s.capText).help(s.reason) }.width(min: 90, ideal: 110)
        }
    }
}

struct SaveBackup: Identifiable {
    let id: String
    let date: Date
    let reason: String
    let bytes: Int64
    let folders: [String]
}

@MainActor
final class SaveStore: ObservableObject {
    @Published var backups: [SaveBackup] = []
    @Published var folders: [(path: String, bytes: Int64)] = []
    @Published var keep = 5
    @Published var notes: [String] = []
    @Published var working: String?
    @Published var message: String?
    @Published var selected: String?
    @Published var gameID = ""
    @Published var confirm: SaveBackup?

    func load(_ id: String) {
        guard !id.isEmpty else { return }
        Task.detached {
            let (l, _) = pyJSON("savectl.py", ["list", id])
            let (p, _) = pyJSON("savectl.py", ["paths", id])
            await MainActor.run {
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate]
                self.keep = Int(num(l?["keep"]) ?? 5)
                self.backups = (l?["backups"] as? [[String: Any]] ?? []).map { b in
                    let f = b["folders"] as? [[String: Any]] ?? []
                    let d = (b["date"] as? String).flatMap { DateFormatter.backupDate.date(from: $0) } ?? Date.distantPast
                    return SaveBackup(id: b["id"] as? String ?? "", date: d, reason: b["reason"] as? String ?? "",
                                      bytes: f.reduce(0) { $0 + Int64(num($1["bytes"]) ?? 0) },
                                      folders: f.compactMap { $0["rel"] as? String })
                }
                self.folders = (p?["paths"] as? [[String: Any]] ?? []).map { ($0["rel"] as? String ?? "", Int64(num($0["bytes"]) ?? 0)) }
                self.notes = p?["notes"] as? [String] ?? []
            }
        }
    }

    func run(_ id: String, _ args: [String], doing: String, done: @escaping ([String: Any]) -> String) {
        working = doing
        message = nil
        Task.detached {
            let (j, e) = pyJSON("savectl.py", args)
            await MainActor.run {
                self.working = nil
                self.message = e ?? j.map(done)
                self.load(id)
            }
        }
    }
}

extension DateFormatter {
    static let backupDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        return f
    }()
}

struct SavesWindow: View {
    @EnvironmentObject var lib: Library
    @StateObject private var store = SaveStore()
    private var gameID: String { store.gameID }

    private var blocked: String? {
        if !lib.running.isEmpty { return "Quit the game to restore." }
        if lib.wineRunning { return "Quit Steam and other Windows programs to restore." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Save backups").font(.headline)
                    Text(store.keep > 0 ? "Taken before each launch when your saves changed; the newest \(store.keep) are kept. Unchanged files are shared between backups, so they take no extra space."
                                        : "Backups before launch are off for this game. Turn them on in Game Settings, or back up now.")
                        .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                GamePicker(id: $store.gameID)
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            Divider()
            Table(store.backups, selection: $store.selected) {
                TableColumn("Taken") { Text(sessionDateFormat.string(from: $0.date)).monospacedDigit() }.width(min: 150, ideal: 170)
                TableColumn("Why") { Text($0.reason) }
                TableColumn("Size") { Text(ByteCountFormatter.string(fromByteCount: $0.bytes, countStyle: .file)).monospacedDigit() }.width(80)
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                if store.folders.isEmpty {
                    Text("No save folder found for this game yet. Play it once, then check again.").foregroundStyle(.secondary)
                } else {
                    ForEach(store.folders, id: \.path) { f in
                        Text("\(f.path)  ·  \(ByteCountFormatter.string(fromByteCount: f.bytes, countStyle: .file))")
                            .font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                ForEach(store.notes, id: \.self) { Text($0).font(.callout).foregroundStyle(.orange) }
                if let m = store.message { Text(m).font(.callout) }
                HStack {
                    Button("Show in Finder") {
                        let d = cfg.saves + "/" + gameID
                        NSWorkspace.shared.open(URL(fileURLWithPath: FileManager.default.fileExists(atPath: d) ? d : cfg.saves))
                    }
                    Spacer()
                    if let w = store.working { ProgressView().controlSize(.small); Text(w).foregroundStyle(.secondary) }
                    Button("Back Up Now") {
                        store.run(gameID, ["backup", gameID, "--reason", "Backed up by hand", "--force"], doing: "Backing up…") { j in
                            if let b = j["backup"] as? String { return "Backed up (\(b))." }
                            return j["skipped"] as? String ?? "Done."
                        }
                    }
                    .disabled(store.working != nil || store.folders.isEmpty)
                    Button("Restore…") { store.confirm = store.backups.first { $0.id == store.selected } }
                        .disabled(store.selected == nil || store.working != nil || blocked != nil)
                        .help(blocked ?? "Put the selected backup back.")
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(minWidth: 720, minHeight: 460)
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("Save Backups")
        .onChange(of: store.gameID) { _, id in store.selected = nil; store.message = nil; store.load(id) }
        .onAppear { store.load(store.gameID) }
        .alert("Restore this backup?", isPresented: Binding(get: { store.confirm != nil }, set: { if !$0 { store.confirm = nil } }),
               presenting: store.confirm) { b in
            Button("Restore") {
                store.run(gameID, ["restore", gameID, b.id], doing: "Restoring…") { j in
                    "Restored. Your saves from just before are backed up as \(j["undo"] as? String ?? "a new backup"), so you can undo this."
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { b in
            Text("Your current saves are backed up first, then replaced with the ones from \(sessionDateFormat.string(from: b.date)).")
        }
    }
}

@MainActor
final class ControllerModel: ObservableObject {
    @Published var pads: [GCController] = []
    @Published var pressed: Set<String> = []
    @Published var sticks: [String: CGPoint] = [:]
    private var observers: [NSObjectProtocol] = []

    func start() {
        GCController.shouldMonitorBackgroundEvents = true
        let nc = NotificationCenter.default
        observers = [NSNotification.Name.GCControllerDidConnect, .GCControllerDidDisconnect].map { name in
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        GCController.startWirelessControllerDiscovery {}
        refresh()
    }

    func stop() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        GCController.stopWirelessControllerDiscovery()
    }

    func refresh() {
        pads = GCController.controllers()
        for p in pads {
            p.physicalInputProfile.valueDidChangeHandler = { [weak self] profile, _ in
                let down = Set(profile.buttons.filter { $0.value.isPressed }.map { $0.value.localizedName ?? $0.key })
                var st: [String: CGPoint] = [:]
                for (k, d) in profile.dpads where k.lowercased().contains("thumbstick") {
                    st[d.localizedName ?? k] = CGPoint(x: CGFloat(d.xAxis.value), y: CGFloat(d.yAxis.value))
                }
                DispatchQueue.main.async { self?.pressed = down; self?.sticks = st }
            }
        }
    }
}

struct ControllerWindow: View {
    @StateObject private var model = ControllerModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Controller test").font(.headline)
            Text("Connect a controller by USB or Bluetooth. If it shows up here, Windows games in Wine can use it too; pick controller input in the game's own settings.")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.pads.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "gamecontroller").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text("No controller found").font(.title3.weight(.semibold))
                    Text("Bluetooth controllers: hold the pairing button, then pair in System Settings › Bluetooth.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Open Bluetooth Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ForEach(model.pads, id: \.self) { p in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(p.vendorName ?? "Controller").font(.title3.weight(.semibold))
                            Text(p.productCategory).foregroundStyle(.secondary)
                            Spacer()
                            if let b = p.battery, b.batteryState != .unknown {
                                Text("\(Int(b.batteryLevel * 100))% battery").foregroundStyle(.secondary)
                            }
                        }
                        Text(model.pressed.isEmpty ? "Press any button…" : "Pressed: " + model.pressed.sorted().joined(separator: ", "))
                            .font(.callout.monospaced())
                        HStack(spacing: 24) {
                            ForEach(model.sticks.keys.sorted(), id: \.self) { k in
                                StickView(name: k, point: model.sticks[k] ?? .zero)
                            }
                        }
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
                }
                Spacer()
            }
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 360)
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("Controller Test")
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }
}

struct StickView: View {
    let name: String
    let point: CGPoint

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.25), lineWidth: 1).frame(width: 64, height: 64)
                Circle().fill(Color.primary).frame(width: 10, height: 10)
                    .offset(x: point.x * 27, y: -point.y * 27)
            }
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct StoreItem: Identifiable {
    let id: String
    let name: String
    let image: String
    let verdict: String
    let note: String
    let price: Double
    let currency: String
    let windows: Bool
    let installed: Bool

    init(_ j: [String: Any]) {
        id = j["id"] as? String ?? ""
        name = j["name"] as? String ?? ""
        image = j["image"] as? String ?? ""
        verdict = j["verdict"] as? String ?? "unknown"
        note = j["note"] as? String ?? ""
        price = num(j["price"]) ?? 0
        currency = j["currency"] as? String ?? ""
        windows = j["windows"] as? Bool ?? true
        installed = j["installed"] as? Bool ?? false
    }
}

@MainActor
final class StoreModel: ObservableObject {
    @Published var query = ""
    @Published var results: [StoreItem] = []
    @Published var owned: [StoreItem] = []
    @Published var ownedPending = 0
    @Published var searching = false
    @Published var loadingOwned = false
    @Published var error: String?
    @Published var asked: Set<String> = []
    @Published var confirming: StoreItem?

    func requestInstall(_ item: StoreItem) {
        if item.verdict == "blocked" || item.verdict == "warn" { confirming = item } else { install(item) }
    }

    func search() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { results = []; return }
        searching = true
        Task.detached {
            let (j, e) = pyJSON("libraryctl.py", ["search", q])
            await MainActor.run {
                self.searching = false
                self.error = e
                self.results = (j?["items"] as? [[String: Any]] ?? []).map(StoreItem.init)
            }
        }
    }

    func loadOwned() {
        guard !loadingOwned, !cfg.steamDir.isEmpty else { return }
        loadingOwned = true
        Task.detached {
            let (j, e) = pyJSON("libraryctl.py", ["owned"])
            await MainActor.run {
                self.loadingOwned = false
                if let e { self.error = e }
                self.owned = (j?["games"] as? [[String: Any]] ?? []).map(StoreItem.init)
                self.ownedPending = Int(num(j?["pending"]) ?? 0)
            }
        }
    }

    func install(_ item: StoreItem) {
        asked.insert(item.id)
        Shell.launcher("get", item.id)
    }
}

struct VerdictLabel: View {
    let verdict: String
    let note: String

    var body: some View {
        let (text, color): (String, Color) = switch verdict {
        case "blocked": ("Won't run online", Color(red: 1, green: 0.45, blue: 0.4))
        case "warn": ("Anti-cheat", .orange)
        case "ok": ("Should run", Color(red: 0.4, green: 0.8, blue: 0.5))
        case "works": ("Works", Color(red: 0.4, green: 0.8, blue: 0.5))
        case "broken": ("Doesn't work", Color(red: 1, green: 0.45, blue: 0.4))
        default: ("No known blockers", .secondary)
        }
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(color).help(note)
    }
}

struct StoreRow: View {
    let item: StoreItem
    @ObservedObject var model: StoreModel

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: item.image)) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: {
                Color.primary.opacity(0.06)
            }
            .frame(width: 92, height: 35).clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1)
                HStack(spacing: 8) {
                    VerdictLabel(verdict: item.verdict, note: item.note)
                    if !item.windows { Text("No Windows version").font(.caption).foregroundStyle(.secondary) }
                    if item.price > 0 {
                        Text(item.price.formatted(.currency(code: item.currency.isEmpty ? "USD" : item.currency)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            if item.installed {
                Text("Installed").foregroundStyle(.secondary)
            } else if model.asked.contains(item.id) {
                Text("Opening Steam…").foregroundStyle(.secondary)
            } else {
                Button("Install") { model.requestInstall(item) }
                    .help(item.verdict == "blocked" ? item.note : "Steam opens its install dialog. You need to own the game on Steam.")
            }
        }
        .padding(.vertical, 3)
    }
}

struct StoreWindow: View {
    @StateObject private var model = StoreModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Get games").font(.headline)
                Text("Search Steam or pick from games on your account. Install asks Steam, which checks you own it. The anti-cheat label comes from the public AreWeAntiCheatYet list.")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    TextField("Search Steam", text: $model.query).textFieldStyle(.roundedBorder).onSubmit { model.search() }
                    Button("Search") { model.search() }.disabled(model.searching)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            Divider()
            List {
                if model.searching || !model.results.isEmpty {
                    Section("Results") {
                        if model.searching { ProgressView().controlSize(.small) }
                        ForEach(model.results) { StoreRow(item: $0, model: model) }
                    }
                }
                Section {
                    if model.loadingOwned && model.owned.isEmpty {
                        HStack { ProgressView().controlSize(.small); Text("Looking up your Steam games…").foregroundStyle(.secondary) }
                    }
                    ForEach(model.owned) { StoreRow(item: $0, model: model) }
                    if model.ownedPending > 0 {
                        Button("Load \(model.ownedPending) more") { model.loadOwned() }
                    }
                } header: {
                    Text("On your Steam account, not installed")
                } footer: {
                    Text("Games you've had in this Steam install. Sign in to Steam first if this is empty.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let e = model.error {
                Text(e).font(.callout).foregroundStyle(.red).padding(.horizontal, 20).padding(.vertical, 8)
            }
        }
        .frame(minWidth: 640, minHeight: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("Get Games")
        .onAppear { model.loadOwned() }
        .alert(model.confirming.map { $0.verdict == "blocked" ? "Anti-cheat will block \($0.name)" : "\($0.name) has anti-cheat" } ?? "",
               isPresented: Binding(get: { model.confirming != nil }, set: { if !$0 { model.confirming = nil } }),
               presenting: model.confirming) { item in
            Button("Install Anyway") { model.install(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(item.note + (item.verdict == "blocked" ? " Game Library will not work around anti-cheat, so this game may not start or play online." : ""))
        }
    }
}

@MainActor
final class CompatModel: ObservableObject {
    @Published var verdict = ""
    @Published var note = ""
    @Published var shared = false
    @Published var sharedNotes: [String] = []
    @Published var offline: String?
    @Published var message: String?
    @Published var loaded = false

    func load(_ id: String, refresh: Bool = false) {
        Task.detached {
            let (j, e) = pyJSON("libraryctl.py", ["compat", id] + (refresh ? ["--refresh"] : []))
            await MainActor.run {
                self.loaded = true
                guard let j else { self.offline = e; return }
                self.verdict = j["verdict"] as? String ?? "unknown"
                self.note = j["note"] as? String ?? ""
                self.offline = j["offline"] as? String
                let c = j["community"] as? [String: Any] ?? [:]
                self.shared = c["available"] as? Bool ?? false
                self.sharedNotes = c["notes"] as? [String] ?? []
            }
        }
    }

    func useShared(_ id: String, then reload: @escaping () -> Void) {
        Task.detached {
            let (_, e) = pyJSON("libraryctl.py", ["use-community", id])
            await MainActor.run {
                self.message = e ?? "Shared profile saved. Your old profile is in the backup folder."
                reload()
            }
        }
    }
}

struct CompatSection: View {
    let gameID: String
    let reload: () -> Void
    @StateObject private var model = CompatModel()

    var body: some View {
        Section {
            if !model.loaded {
                ProgressView().controlSize(.small)
            } else {
                LabeledContent("Anti-cheat") {
                    VStack(alignment: .trailing, spacing: 2) {
                        VerdictLabel(verdict: model.verdict, note: model.note)
                        Text(model.note).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                }
                LabeledContent("Shared profile") {
                    if model.shared {
                        Button("Use Shared Profile") { model.useShared(gameID, then: reload) }
                            .help("Settings and fixes other players found work. Replaces this game's profile; the old one is backed up.")
                    } else {
                        Text("None yet").foregroundStyle(.secondary)
                    }
                }
                if let m = model.message { Text(m).font(.caption) }
            }
        } header: {
            Text("Compatibility")
        } footer: {
            if let o = model.offline { Text("Offline, showing saved info (\(o)).").font(.caption).foregroundStyle(.secondary) }
        }
        .onAppear { model.load(gameID) }
    }
}

struct CreditsWindow: View {
    private let credits: [(String, String, String)] = [
        ("Wine", "Runs Windows programs on macOS. Everything here stands on it.", "https://www.winehq.org"),
        ("CodeWeavers", "Pays for a large share of Wine's development, including much of the Mac work. If CrossOver suits you, buying it funds Wine.", "https://www.codeweavers.com/crossover"),
        ("Sikarugir", "The free Wine wrapper and engine builds Game Library sets up.", "https://github.com/Sikarugir-App"),
        ("Apple D3DMetal", "Apple's Direct3D-to-Metal translation, part of the Game Porting Toolkit, shipped in Sikarugir's wrapper.", "https://developer.apple.com/games/game-porting-toolkit/"),
        ("Legendary", "Open-source Epic Games client (GPL-3.0), downloaded and run as a separate program.", "https://github.com/legendary-gl/legendary"),
        ("AreWeAntiCheatYet", "The public anti-cheat list behind the compatibility labels (MIT).", "https://areweanticheatyet.com"),
        ("DXVK, DXMT and MoltenVK", "The other graphics layers you can pick per game.", "https://github.com/doitsujin/dxvk"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(cfg.libraryName).font(.title2.weight(.semibold))
                    Text("Version \(appVersion). Free and open source (MIT).").foregroundStyle(.secondary)
                }
                Text("Game Library is a launcher. The hard part, running Windows games on a Mac at all, is the work of these projects. Support them if you can.")
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(credits, id: \.0) { c in
                    VStack(alignment: .leading, spacing: 3) {
                        Link(c.0, destination: URL(string: c.2)!).font(.headline)
                        Text(c.1).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !cfg.repo.isEmpty {
                    Divider()
                    HStack(spacing: 14) {
                        Link("Project page", destination: URL(string: "https://github.com/\(cfg.repo)")!)
                        Link("Report a problem", destination: URL(string: "https://github.com/\(cfg.repo)/issues")!)
                        Link("Share a game profile", destination: URL(string: "https://github.com/\(cfg.repo)/tree/main/profiles")!)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 520, minHeight: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("Credits & Support")
    }
}

@MainActor
final class ReportModel: ObservableObject {
    @Published var path: String?
    @Published var error: String?
    @Published var working = false

    func make(gameID: String?) {
        working = true
        Task.detached {
            let r = pyTool("reportctl.py", ["make", "--app-version", appVersion] + (gameID.map { ["--game", $0] } ?? []))
            await MainActor.run {
                self.working = false
                let p = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
                guard r.status == 0, let text = try? String(contentsOfFile: p, encoding: .utf8) else {
                    self.error = r.err.isEmpty ? "Couldn't make the report." : r.err
                    return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                self.path = p
            }
        }
    }
}

struct ReportSheet: View {
    let gameID: String?
    let close: () -> Void
    @StateObject private var model = ReportModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Report a problem").font(.headline)
            if model.working {
                HStack { ProgressView().controlSize(.small); Text("Collecting logs…") }
            } else if let p = model.path {
                Text("The report is copied. It has your Mac model, macOS and app versions, settings for the selected game and the last lines of the logs. Your name, Mac name, Steam and Epic account names and IDs, and email addresses are removed; check it before posting.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Show Report") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
                    Spacer()
                    Button("Cancel", action: close)
                    if !cfg.repo.isEmpty {
                        Button("Open GitHub Issue") {
                            NSWorkspace.shared.open(URL(string: "https://github.com/\(cfg.repo)/issues/new")!)
                            close()
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
                Text("Paste the report into the issue and say what happened.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(model.error ?? "").foregroundStyle(.red)
                HStack { Spacer(); Button("Close", action: close) }
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { model.make(gameID: gameID) }
    }
}

@MainActor
final class UpdateModel: ObservableObject {
    @Published var latest: String?
    @Published var notes = ""
    @Published var page = ""
    @Published var engine: String?
    @Published var state = ""
    @Published var error: String?
    @Published var showSheet = false
    private var lastCheck: Double {
        get { UserDefaults.standard.double(forKey: "lastUpdateCheck") }
        set { UserDefaults.standard.set(newValue, forKey: "lastUpdateCheck") }
    }

    var available: Bool { latest != nil }

    private var checkedThisLaunch = false

    func checkIfDue() {
        guard !cfg.repo.isEmpty, !checkedThisLaunch else { return }
        checkedThisLaunch = true
        check(manual: false)
    }

    func check(manual: Bool) {
        state = manual ? "Checking…" : ""
        error = nil
        Task.detached {
            let (j, e) = pyJSON("updatectl.py", ["check", "--current", appVersion])
            await MainActor.run {
                self.lastCheck = Date().timeIntervalSince1970
                self.state = ""
                if let e { if manual { self.error = e }; return }
                guard let j else { return }
                self.page = j["page"] as? String ?? ""
                self.notes = j["notes"] as? String ?? ""
                if let en = j["engine"] as? [String: Any], let n = en["newest"] as? String {
                    self.engine = n.replacingOccurrences(of: ".tar.xz", with: "")
                }
                self.latest = (j["newer"] as? Bool ?? false) ? j["latest"] as? String : nil
                if manual { self.showSheet = true }
            }
        }
    }

    func install() {
        state = "Downloading…"
        error = nil
        Task.detached {
            let (j, e) = pyJSON("updatectl.py", ["download"])
            guard let app = j?["app"] as? String else {
                await MainActor.run { self.state = ""; self.error = e }
                return
            }
            await MainActor.run { self.state = "Installing…" }
            let old = Bundle.main.bundlePath
            let (_, e2) = pyJSON("updatectl.py", ["install", app, old, String(ProcessInfo.processInfo.processIdentifier)])
            await MainActor.run {
                if let e2 { self.state = ""; self.error = e2; return }
                NSApp.terminate(nil)
            }
        }
    }
}

struct UpdateSheet: View {
    @ObservedObject var model: UpdateModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let v = model.latest {
                Text("Version \(v) is available").font(.headline)
                Text("You have \(appVersion).").foregroundStyle(.secondary)
                if !model.notes.isEmpty {
                    ScrollView { ReleaseNotesText(text: model.notes).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 220)
                }
            } else {
                Text("You're up to date").font(.headline)
                Text("Version \(appVersion) is the newest.").foregroundStyle(.secondary)
            }
            if let en = model.engine {
                Text("Sikarugir has published a newer Wine engine (\(en)). Game Library keeps the tested one; newer engines can break games, so it isn't installed automatically.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let e = model.error { Text(e).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if !model.state.isEmpty { ProgressView().controlSize(.small); Text(model.state).foregroundStyle(.secondary) }
                Spacer()
                Button(model.latest == nil ? "Close" : "Later", action: close).keyboardShortcut(.cancelAction)
                if model.latest != nil {
                    if isBundledApp {
                        Button("Install and Relaunch") { model.install() }
                            .keyboardShortcut(.defaultAction).disabled(!model.state.isEmpty)
                    } else {
                        Button("Open Release Page") { NSWorkspace.shared.open(URL(string: model.page)!); close() }
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var lib: Library
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let recent = lib.games.filter(\.isReady).sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }.prefix(5)
        Text(lib.running.isEmpty ? (lib.steamRunning ? "Steam is open" : "Nothing running")
                                 : "Playing " + lib.games.filter { lib.running.contains($0.id) }.map(\.name).joined(separator: ", "))
        Divider()
        ForEach(Array(recent)) { g in
            Button("Play \(g.name)") { lib.play(g) }.disabled(!lib.canPlay(g))
        }
        Divider()
        Button("Open \(cfg.libraryName)") {
            NSApp.activate(ignoringOtherApps: true)
            if let w = NSApp.windows.first(where: { $0.title == "Game Library" || $0.identifier?.rawValue.contains("Game") == true }) {
                w.makeKeyAndOrderFront(nil)
            }
        }
        Button("Open Steam") { lib.openSteam() }
        Button("Quit Steam and Games") { lib.quitAll() }.disabled(!lib.canQuitAll)
    }
}


struct DiskItem: Identifiable, Equatable {
    let id: String
    let group: String
    let label: String
    let detail: String
    let path: String
    let bytes: Int64
    let shared: Bool
}

@MainActor
final class DiskModel: ObservableObject {
    @Published var items: [DiskItem] = []
    @Published var total: Int64 = 0
    @Published var free: Int64 = 0
    @Published var note = ""
    @Published var loading = false
    @Published var error: String?

    var groups: [String] { items.reduce(into: [String]()) { if !$0.contains($1.group) { $0.append($1.group) } } }
    func rows(_ g: String) -> [DiskItem] { items.filter { $0.group == g }.sorted { $0.bytes > $1.bytes } }
    func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    func load() {
        guard !loading else { return }
        loading = true
        error = nil
        Task.detached {
            let (j, e) = pyJSON("diskctl.py", ["usage"])
            await MainActor.run {
                self.loading = false
                self.error = e
                guard let j else { return }
                self.items = (j["items"] as? [[String: Any]] ?? []).map {
                    DiskItem(id: $0["id"] as? String ?? UUID().uuidString, group: $0["group"] as? String ?? "",
                             label: $0["label"] as? String ?? "", detail: $0["detail"] as? String ?? "",
                             path: $0["path"] as? String ?? "", bytes: Int64(num($0["bytes"]) ?? 0),
                             shared: $0["shared"] as? Bool ?? false)
                }
                self.total = Int64(num(j["total"]) ?? 0)
                self.free = Int64(num(j["free"]) ?? 0)
                self.note = j["note"] as? String ?? ""
            }
        }
    }
}

struct DiskWindow: View {
    @StateObject private var model = DiskModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Disk space").font(.headline)
                    Text(model.loading && model.items.isEmpty ? "Measuring…"
                         : "Game Library and your games use \(model.size(model.total)). \(model.size(model.free)) is free on this Mac.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button("Measure Again") { model.load() }.disabled(model.loading)
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            Divider()
            List {
                ForEach(model.groups, id: \.self) { g in
                    Section(g) {
                        ForEach(model.rows(g)) { item in
                            HStack(alignment: .top, spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.label)
                                    if !item.detail.isEmpty {
                                        Text(item.detail).font(.caption).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer(minLength: 8)
                                Text((item.shared ? "up to " : "") + model.size(item.bytes)).monospacedDigit()
                                Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) }
                                    .buttonStyle(.link)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            if let e = model.error {
                Divider()
                Text(e).font(.callout).foregroundStyle(.red).padding(.horizontal, 20).padding(.vertical, 8)
            } else if !model.note.isEmpty {
                Divider()
                Text(model.note).font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 20).padding(.vertical, 10).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minWidth: 560, minHeight: 480)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { model.load() }
    }
}

struct ReleaseNotesText: View {
    let text: String

    private func inline(_ s: String) -> Text {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let a = try? AttributedString(markdown: s, options: opts) { return Text(a) }
        return Text(s)
    }

    private var blocks: [[String]] {
        var out: [[String]] = []
        var cur: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if !cur.isEmpty { out.append(cur); cur = [] }
            } else {
                cur.append(line)
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    @ViewBuilder
    private func line(_ l: String) -> some View {
        if l.hasPrefix("#") {
            let title = String(l.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
            inline(title).font(.callout.weight(.semibold))
        } else if l.hasPrefix("- ") || l.hasPrefix("* ") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•").font(.callout).foregroundStyle(.secondary)
                inline(String(l.dropFirst(2))).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            inline(l).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(block.enumerated()), id: \.offset) { _, l in line(l) }
                }
            }
        }
        .textSelection(.enabled)
    }
}
