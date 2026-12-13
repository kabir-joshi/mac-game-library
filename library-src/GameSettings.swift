import SwiftUI
import AppKit

let profilectlPath = cfg.tool("profilectl.py")

struct ProcResult { let status: Int32; let out: String; let err: String }

func runProcess(_ exe: String, _ args: [String]) -> ProcResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    do { try p.run() } catch { return ProcResult(status: -1, out: "", err: error.localizedDescription) }
    let o = out.fileHandleForReading.readDataToEndOfFile()
    let e = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return ProcResult(status: p.terminationStatus, out: String(decoding: o, as: UTF8.self),
                      err: String(decoding: e, as: UTF8.self))
}

func profilectl(_ args: String...) -> ProcResult {
    runProcess("/usr/bin/python3", ["-I", profilectlPath] + args)
}

enum SettingValue: Hashable {
    case number(Double), bool(Bool), text(String)

    init?(json: Any) {
        if let n = json as? NSNumber {
            self = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
        } else if let s = json as? String {
            self = .text(s)
        } else { return nil }
    }
    var argument: String {
        switch self {
        case .number(let d): return d == d.rounded() ? String(Int(d)) : String(d)
        case .bool(let b): return b ? "true" : "false"
        case .text(let s): return s
        }
    }
    var double: Double { if case .number(let d) = self { return d }; return 0 }
    var bool: Bool { if case .bool(let b) = self { return b }; return false }
}

struct SettingOption: Hashable { let value: SettingValue; let label: String }

struct SettingSpec: Identifiable {
    let key: String
    let label: String
    let type: String
    let group: String
    let options: [SettingOption]
    let min: Double, max: Double
    let help: String?
    let cost: String?
    var id: String { key }

    init?(json: [String: Any]) {
        guard let key = json["key"] as? String, let type = json["type"] as? String else { return nil }
        self.key = key
        self.type = type
        label = json["label"] as? String ?? key
        group = json["group"] as? String ?? "game"
        help = json["help"] as? String
        cost = json["cost"] as? String
        min = (json["min"] as? NSNumber)?.doubleValue ?? 0
        max = (json["max"] as? NSNumber)?.doubleValue ?? 100
        options = (json["options"] as? [[Any]] ?? []).compactMap { pair in
            guard pair.count == 2, let v = SettingValue(json: pair[0]), let l = pair[1] as? String else { return nil }
            return SettingOption(value: v, label: l)
        }
    }
}

struct LayerChoice {
    let name: String
    let renders: String?
    let ok: Bool
    let d3dmetalSettings: Bool
    let note: String

    init?(json: Any?) {
        guard let j = json as? [String: Any], let name = j["name"] as? String else { return nil }
        self.name = name
        renders = j["renders"] as? String
        ok = j["ok"] as? Bool ?? true
        d3dmetalSettings = j["d3dmetalSettings"] as? Bool ?? true
        note = j["note"] as? String ?? ""
    }
}

@MainActor
final class ProfileModel: ObservableObject {
    let appid: String
    @Published var specs: [SettingSpec] = []
    @Published var values: [String: SettingValue] = [:]
    @Published private(set) var saved: [String: SettingValue] = [:]
    @Published private(set) var defaults: [String: SettingValue] = [:]
    @Published private(set) var fixes: [String] = []
    @Published private(set) var bottleneck: (resource: String, evidence: String)?
    @Published private(set) var detected: [(label: String, value: String, detail: String?)] = []
    @Published private(set) var detectedFooter: String?
    @Published private(set) var layerChoices: [String: LayerChoice] = [:]
    @Published private(set) var hasProfile = false
    @Published private(set) var loaded = false
    @Published var error: String?
    @Published private(set) var saving = false
    @Published private(set) var undoChanges: [String] = []

    init(appid: String) { self.appid = appid }

    var isDirty: Bool { values != saved }
    var isAtDefaults: Bool { specs.allSatisfy { values[$0.key] == defaults[$0.key] } }

    func load() {
        let appid = self.appid
        Task.detached(priority: .userInitiated) {
            let r = profilectl("get", appid)
            let u = profilectl("undo-preview", appid)
            await self.applyLoaded(r)
            await self.applyUndo(u)
        }
    }

    func applyUndo(_ r: ProcResult) {
        guard r.status == 0,
              let o = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any],
              o["available"] as? Bool == true else { undoChanges = []; return }
        undoChanges = (o["changes"] as? [[String: String]] ?? []).map {
            "\($0["label"] ?? ""): \($0["from"] ?? "") → \($0["to"] ?? "")"
        }
    }

    func undoLast() {
        let appid = self.appid
        error = nil
        Task.detached(priority: .userInitiated) {
            let r = profilectl("undo", appid)
            await self.finishUndo(r)
        }
    }

    func finishUndo(_ r: ProcResult) {
        if r.status == 0 {
            load()
        } else {
            error = r.err.replacingOccurrences(of: "profilectl: ", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func applyLoaded(_ r: ProcResult) {
        loaded = true
        guard r.status == 0,
              let obj = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any] else {
            error = "Couldn't read the profile. " + r.err.trimmingCharacters(in: .whitespacesAndNewlines)
            return
        }
        func dict(_ k: String) -> [String: SettingValue] {
            (obj[k] as? [String: Any] ?? [:]).compactMapValues { SettingValue(json: $0) }
        }
        specs = (obj["schema"] as? [[String: Any]] ?? []).compactMap(SettingSpec.init(json:))
        saved = dict("settings")
        values = saved
        defaults = dict("defaults")
        fixes = obj["fixes"] as? [String] ?? []
        if let b = obj["bottleneck"] as? [String: Any], let r = b["resource"] as? String {
            bottleneck = (r, b["evidence"] as? String ?? "")
        }
        if let d = obj["detected"] as? [String: Any] {
            (detected, detectedFooter) = Self.detectedRows(d, auto: obj["auto"] as? Bool ?? false,
                                                           verdict: obj["verdict"] as? [String: Any] ?? [:])
        }
        layerChoices = ((obj["graphics"] as? [String: Any])?["choices"] as? [String: Any] ?? [:])
            .compactMapValues { LayerChoice(json: $0) }
        if let l = ProcessInfo.processInfo.environment["GL_SHEET_LAYER"] { values["graphicsLayer"] = .text(l) }
        hasProfile = obj["hasProfile"] as? Bool ?? false
    }

    var selectedLayer: LayerChoice? {
        guard case .text(let v)? = values["graphicsLayer"] else { return layerChoices["auto"] }
        return layerChoices[v]
    }

    func optionLabel(_ spec: SettingSpec, _ o: SettingOption) -> String {
        if spec.key == "graphicsLayer", o.value == .text("auto"), let a = layerChoices["auto"] {
            return "Automatic (\(a.name))"
        }
        return o.label
    }

    static func detectedRows(_ d: [String: Any], auto: Bool, verdict: [String: Any] = [:]) -> ([(label: String, value: String, detail: String?)], String) {
        func names(_ k: String) -> [String] { (d[k] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String } }
        func strs(_ k: String) -> [String] { d[k] as? [String] ?? [] }
        func api(_ v: String) -> String {
            v.contains("DirectDraw") ? "DirectDraw" : v.first?.isNumber == true ? "Direct3D \(v)" : v
        }
        var rows: [(label: String, value: String, detail: String?)] = []
        let dx = d["directx"] as? [String: Any] ?? [:]
        if let p = dx["primary"] as? String {
            let others = (dx["found"] as? [String] ?? []).filter { $0 != p }.map(api)
            rows.append(("Graphics", api(p) + ((dx["agilitySdk"] as? Bool ?? false) ? " (Agility SDK)" : ""),
                         others.isEmpty ? nil : "Also references " + others.joined(separator: ", ")))
        } else {
            rows.append(("Graphics", "Not found in the executable", nil))
        }
        let eng = d["engine"] as? [String: Any] ?? [:]
        if let n = eng["name"] as? String {
            let v = (eng["version"] as? String).flatMap { $0.contains("x") ? nil : $0 }
            rows.append(("Engine", n + (v.map { " \($0)" } ?? "") + ((eng["scripting"] as? String).map { " (\($0))" } ?? ""), nil))
        }
        rows.append(("Executable", strs("exes").joined(separator: " → "), d["arch"] as? String))
        rows.append(("Needs", strs("needs").isEmpty ? "Nothing extra found" : strs("needs").joined(separator: ", "), nil))
        let ships = strs("bundledRedists") + strs("appLocalRuntimes").map { "\($0) (next to the game)" }
        if !ships.isEmpty { rows.append(("Ships with", ships.joined(separator: ", "), nil)) }
        func why(_ key: String, _ found: [String]) -> String? {
            let hits = (verdict[key] as? [[String: Any]] ?? []).filter { found.contains($0["name"] as? String ?? "") }
            let text = hits.compactMap { $0["reason"] as? String }.joined(separator: " ")
            return text.isEmpty ? nil : (key == "blocked" ? "Won't run on Mac. " : "") + text
        }
        let ac = names("antiCheat"), drm = names("drm")
        rows.append(("Anti-cheat", ac.isEmpty ? "None found" : ac.joined(separator: ", "), why("blocked", ac) ?? why("warnings", ac)))
        rows.append(("Copy protection", drm.isEmpty ? "None found" : drm.joined(separator: ", "), why("blocked", drm) ?? why("warnings", drm)))
        let when = (d["scannedAt"] as? String).map { " on \($0)" } ?? ""
        return (rows, "Read from the game's files\(when)." + (auto ? " This profile was created automatically and starts from safe defaults." : ""))
    }

    func resetToDefaults() {
        for s in specs { if let d = defaults[s.key] { values[s.key] = d } }
    }

    var saveArguments: [String] {
        ["set", appid] + specs.compactMap { s in values[s.key].map { "\(s.key)=\($0.argument)" } }
    }

    func save(then done: @escaping () -> Void) {
        let args = saveArguments
        saving = true
        error = nil
        Task.detached(priority: .userInitiated) {
            let r = runProcess("/usr/bin/python3", ["-I", profilectlPath] + args)
            await self.finishSave(r, done)
        }
    }

    func finishSave(_ r: ProcResult, _ done: () -> Void) {
        saving = false
        if r.status == 0 {
            saved = values
            done()
        } else {
            error = r.err.replacingOccurrences(of: "profilectl: ", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func binding(_ key: String) -> Binding<SettingValue> {
        Binding(get: { self.values[key] ?? .text("") }, set: { self.values[key] = $0 })
    }
}

struct GameSettingsSheet: View {
    let game: Game
    let isRunning: Bool
    let steamRunning: Bool
    let close: () -> Void
    @StateObject private var model: ProfileModel

    init(game: Game, isRunning: Bool, steamRunning: Bool, close: @escaping () -> Void) {
        self.game = game
        self.isRunning = isRunning
        self.steamRunning = steamRunning
        self.close = close
        _model = StateObject(wrappedValue: ProfileModel(appid: game.id))
    }

    private var rendererDirty: Bool {
        model.specs.contains { !["game", "overlay", "overlayPosition", "smart", "launch"].contains($0.group) && model.values[$0.key] != model.saved[$0.key] }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(game.name).font(.headline)
                Text((isRunning ? "The game is running. Changes apply the next time you start it."
                                : "Changes apply the next time you press Play.")
                     + " The current setup is snapshotted first.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 6)

            if !model.loaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 200)
            } else {
                Form {
                    CompatSection(gameID: game.id) { model.load() }
                    RuntimeSection(gameID: game.id)
                    if let b = model.bottleneck {
                        Section("Performance") {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Limited by the \(b.resource.uppercased())" + (b.evidence.isEmpty ? "." : ": \(b.evidence)."))
                                Text(b.resource == "cpu"
                                     ? "Settings marked CPU change speed the most. Settings marked GPU mostly change how it looks, because the GPU has room to spare."
                                     : "Settings marked GPU change speed the most. Settings marked CPU matter less here.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    let gameSpecs = model.specs.filter { $0.group == "game" }
                    if !gameSpecs.isEmpty {
                        Section("In-game") { ForEach(gameSpecs) { SettingRow(spec: $0, model: model) } }
                    }
                    let graphicsSpecs = model.specs.filter { $0.group == "graphics" }
                    if !graphicsSpecs.isEmpty {
                        Section {
                            ForEach(graphicsSpecs) { SettingRow(spec: $0, model: model) }
                        } header: {
                            Text("Graphics")
                        } footer: {
                            if let l = model.selectedLayer, !l.note.isEmpty {
                                if l.ok {
                                    Text(l.note).font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Label { Text(l.note) } icon: {
                                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                                    }
                                    .font(.caption)
                                }
                            }
                        }
                    }
                    let d3dmetalApplies = model.selectedLayer?.d3dmetalSettings ?? true
                    Section {
                        ForEach(model.specs.filter { $0.group == "renderer" }) { SettingRow(spec: $0, model: model) }
                            .disabled(!d3dmetalApplies)
                    } header: {
                        Text("D3DMetal")
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            if !d3dmetalApplies {
                                Text("These only apply when D3DMetal draws the game. With \(model.selectedLayer?.renders ?? model.selectedLayer?.name ?? "this choice") they're ignored.")
                            }
                            if rendererDirty && steamRunning && !isRunning {
                                Text("Steam is open with the old renderer settings. Play restarts it first.")
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    let overlaySpecs = model.specs.filter { $0.group == "overlay" }
                    if !overlaySpecs.isEmpty {
                        Section {
                            ForEach(overlaySpecs) { SettingRow(spec: $0, model: model) }
                            if model.specs.contains(where: { $0.key == "overlayX" }) {
                                OverlayPlacer(model: model)
                                    .disabled(!(model.values["overlay"]?.bool ?? false))
                            }
                        } header: {
                            Text("Overlay")
                        } footer: {
                            Text("Takes effect a couple of seconds after you save, even while the game runs.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    let launchSpecs = model.specs.filter { $0.group == "launch" }
                    if !launchSpecs.isEmpty {
                        Section("Launch") {
                            ForEach(launchSpecs) { SettingRow(spec: $0, model: model) }
                        }
                    }
                    let smartSpecs = model.specs.filter { $0.group == "smart" }
                    if !smartSpecs.isEmpty {
                        Section {
                            ForEach(smartSpecs) { SettingRow(spec: $0, model: model) }
                        } header: {
                            Text("Smart features")
                        } footer: {
                            Text("Thermal guard and auto-tune use Session history, and change only the frame rate cap. The launcher log says when they do.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !model.detected.isEmpty {
                        Section {
                            ForEach(model.detected, id: \.label) { row in
                                LabeledContent(row.label) {
                                    VStack(alignment: .trailing, spacing: 1) {
                                        Text(row.value).multilineTextAlignment(.trailing)
                                        if let dt = row.detail { Text(dt).font(.caption).foregroundStyle(.secondary) }
                                    }
                                }
                            }
                        } header: {
                            Text("Detected")
                        } footer: {
                            if let f = model.detectedFooter { Text(f).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    if !model.fixes.isEmpty {
                        Section("Fixes applied at launch") {
                            ForEach(model.fixes, id: \.self) { f in
                                Label {
                                    Text(f).fixedSize(horizontal: false, vertical: true)
                                } icon: {
                                    Image(systemName: "checkmark").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            }

            if let e = model.error {
                Text(e).font(.callout).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
            }
            Divider()
            HStack {
                Button("Reset to Defaults") { model.resetToDefaults() }
                    .disabled(!model.loaded || model.isAtDefaults)
                Button("Undo Last Change") { model.undoLast() }
                    .disabled(model.undoChanges.isEmpty || model.isDirty)
                    .help(model.undoChanges.isEmpty ? "No earlier settings to go back to."
                          : "Puts back the settings from before the last change:\n" + model.undoChanges.joined(separator: "\n"))
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Save") { model.save(then: close) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.isDirty || model.saving)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 520, height: CGFloat(Double(ProcessInfo.processInfo.environment["GL_SHEET_HEIGHT"] ?? "") ?? 600))
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { model.load() }
    }
}

struct SettingRow: View {
    let spec: SettingSpec
    @ObservedObject var model: ProfileModel

    private var changedFromDefault: Bool { model.values[spec.key] != model.defaults[spec.key] }

    @ViewBuilder private var costTag: some View {
        if let c = spec.cost, c != "none" {
            let text = ["cpu": "CPU", "gpu": "GPU", "both": "CPU + GPU"][c] ?? c.uppercased()
            let hitsBottleneck = model.bottleneck.map { c == "both" || c == $0.resource } ?? false
            Text(text)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(hitsBottleneck ? .primary : .secondary)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(hitsBottleneck ? 0.9 : 0.4), lineWidth: 1))
                .help(hitsBottleneck ? "Costs \(text), which limits this game: changing it changes speed the most."
                                     : "Costs \(text).")
        }
    }

    @ViewBuilder private var label: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) { Text(spec.label); costTag }
            if let h = spec.help { Text(h).font(.caption).foregroundStyle(.secondary) }
        }
    }

    var body: some View {
        switch spec.type {
        case "bool":
            Toggle(isOn: Binding(get: { model.values[spec.key]?.bool ?? false },
                                 set: { model.values[spec.key] = .bool($0) })) { label }
        case "choice":
            Picker(selection: model.binding(spec.key)) {
                ForEach(spec.options, id: \.self) { Text(model.optionLabel(spec, $0)).tag($0.value) }
            } label: { label }
            .pickerStyle(.menu)
        case "percent", "int":
            let v = model.values[spec.key]?.double ?? spec.min
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    label
                    Spacer()
                    Text(spec.type == "percent" ? "\(Int(v))%" : "\(Int(v))")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { model.values[spec.key]?.double ?? spec.min },
                                      set: { model.values[spec.key] = .number($0.rounded()) }),
                       in: spec.min...spec.max)
                    .labelsHidden()
            }
        default:
            LabeledContent(spec.label, value: model.values[spec.key]?.argument ?? "")
        }
    }
}

@MainActor func runSettingsSelfTest(appid: String) -> Int32 {
    func fresh() -> ProfileModel { let m = ProfileModel(appid: appid); m.applyLoaded(profilectl("get", appid)); return m }
    func save(_ m: ProfileModel) -> Bool {
        var ok = false
        m.finishSave(runProcess("/usr/bin/python3", ["-I", profilectlPath] + m.saveArguments)) { ok = true }
        return ok
    }
    func show(_ v: [String: SettingValue]) -> String {
        v.keys.sorted().map { "\($0)=\(v[$0]!.argument)" }.joined(separator: " ")
    }
    func check(_ cond: Bool, _ what: String) -> Bool { print(cond ? "ok   " : "FAIL ", what); return cond }

    let m = fresh()
    guard check(m.error == nil && !m.specs.isEmpty, "load (\(m.specs.count) settings): \(show(m.values))") else { return 1 }
    let original = m.values
    guard check(!m.isDirty, "not dirty after load") else { return 1 }

    m.binding("fpsCap").wrappedValue = .number(60)
    m.values["dxr"] = .bool(true)
    m.values["resolutionScale"] = .number(80)
    guard check(m.isDirty && !m.isAtDefaults, "dirty after edits"),
          check(save(m), "save: \(m.error ?? "")") else { return 1 }
    let m2 = fresh()
    guard check(m2.values == m.values, "reload matches: \(show(m2.values))") else { return 1 }
    let env = Shell.run("\(shq(launcherPath)) env \(shq(appid))")
    guard check(env.contains("D3DM_MAX_FPS=60") && env.contains("D3DM_SUPPORT_DXR=1"),
                "steam.sh env sees it: \(env.split(separator: "\n").joined(separator: " "))") else { return 1 }

    let m5 = fresh()
    m5.values["graphicsLayer"] = .text("dxvk")
    guard check(m5.selectedLayer?.name == "DXVK" && m5.selectedLayer?.ok == false && m5.selectedLayer?.d3dmetalSettings == false,
                "DXVK on this game shows a warning: \(m5.selectedLayer?.note ?? "-")"),
          check(save(m5), "save graphicsLayer=dxvk") else { return 1 }
    let layer = profilectl("layer", appid).out.trimmingCharacters(in: .whitespacesAndNewlines)
    guard check(layer == "dxvk dxvk", "profilectl layer sees it: \(layer)") else { return 1 }
    m5.values["graphicsLayer"] = .text("auto")
    guard check(save(m5) && fresh().selectedLayer?.name == "D3DMetal", "back to Automatic (D3DMetal)") else { return 1 }

    m2.values["resolutionScale"] = .number(200)
    guard check(!save(m2) && m2.error != nil, "out-of-range value rejected: \(m2.error ?? "")"),
          check(fresh().values["resolutionScale"] == .number(80), "file unchanged after rejected save") else { return 1 }

    let m3 = fresh()
    m3.resetToDefaults()
    guard check(m3.isAtDefaults, "Reset to Defaults stages defaults"),
          check(save(m3), "save defaults"),
          check(fresh().values == m3.defaults, "reload equals defaults") else { return 1 }

    let m4 = fresh()
    m4.values = original
    guard check(save(m4) && fresh().values == original, "original values restored: \(show(original))") else { return 1 }
    return 0
}

struct OverlayPlacer: View {
    @ObservedObject var model: ProfileModel
    private let width: CGFloat = 320

    private var screen: CGSize { NSScreen.main?.frame.size ?? CGSize(width: 16, height: 10) }
    private var height: CGFloat { width * screen.height / screen.width }
    private var box: CGSize {
        let scale: CGFloat = ["small": 0.8, "large": 1.25][model.values["overlaySize"]?.argument ?? ""] ?? 1
        let graphs = model.values["overlayGraphs"]?.bool ?? true
        let pts = CGSize(width: 390 * scale, height: (graphs ? 222 : 120) * scale)
        return CGSize(width: min(pts.width * width / screen.width, width),
                      height: min(pts.height * width / screen.width, height))
    }
    private var x: Double { (model.values["overlayX"]?.double ?? 0) / 100 }
    private var y: Double { (model.values["overlayY"]?.double ?? 0) / 100 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Position")
            Text("Drag the box to where the overlay should sit on the game window.")
                .font(.caption).foregroundStyle(.secondary)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.black.opacity(0.35))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1))
                Text("Game window").font(.caption).foregroundStyle(.secondary)
                    .frame(width: width, height: height)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.accentColor.opacity(0.85))
                    .frame(width: box.width, height: box.height)
                    .overlay(Text("Overlay").font(.caption2.weight(.semibold)).foregroundStyle(.white))
                    .offset(x: (width - box.width) * x, y: (height - box.height) * y)
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let nx = (v.location.x - box.width / 2) / max(width - box.width, 1)
                let ny = (v.location.y - box.height / 2) / max(height - box.height, 1)
                model.values["overlayX"] = .number(Double(min(max(nx, 0), 1) * 100).rounded())
                model.values["overlayY"] = .number(Double(min(max(ny, 0), 1) * 100).rounded())
            })
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 4)
    }
}
