import SwiftUI
import AppKit

struct RuntimeItem: Identifiable {
    let id: String
    let name: String
    let installed: Bool
}

struct BundledInstaller: Identifiable {
    var id: String { rel }
    let rel: String
    let label: String
    let sizeMB: Double
}

@MainActor
final class RuntimeModel: ObservableObject {
    @Published var loaded = false
    @Published var runtimes: [RuntimeItem] = []
    @Published var bundled: [BundledInstaller] = []
    @Published var missing: [(dll: String, runtime: String)] = []
    @Published var wineOwn: [String] = []
    @Published var gameRunning = false
    @Published var working: String?
    @Published var message: String?
    @Published var failed = false

    func load(_ id: String) {
        Task.detached {
            let (j, e) = pyJSON("runtimectl.py", ["status", id])
            await MainActor.run { self.apply(j, e) }
        }
    }

    private func apply(_ j: [String: Any]?, _ e: String?) {
        loaded = true
        guard let j else { message = e; failed = true; return }
        runtimes = (j["runtimes"] as? [[String: Any]] ?? []).map {
            RuntimeItem(id: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "", installed: $0["installed"] as? Bool ?? false)
        }
        bundled = (j["bundled"] as? [[String: Any]] ?? []).map {
            BundledInstaller(rel: $0["rel"] as? String ?? "", label: $0["label"] as? String ?? "", sizeMB: num($0["sizeMB"]) ?? 0)
        }
        missing = (j["missing"] as? [[String: Any]] ?? []).map { ($0["dll"] as? String ?? "", $0["runtime"] as? String ?? "") }
        wineOwn = Array(Set((j["wineBuiltins"] as? [[String: Any]] ?? []).compactMap { $0["runtime"] as? String })).sorted()
        gameRunning = j["gameRunning"] as? Bool ?? false
    }

    func install(_ id: String, args: [String], label: String) {
        working = label
        message = nil
        failed = false
        Task.detached {
            let (j, e) = pyJSON("runtimectl.py", ["install", id] + args)
            await MainActor.run {
                self.working = nil
                if let j {
                    self.message = "\(j["installed"] as? String ?? label) installed."
                    self.apply(j["status"] as? [String: Any], nil)
                } else {
                    self.message = e
                    self.failed = true
                }
            }
        }
    }
}

struct RuntimeSection: View {
    let gameID: String
    @StateObject private var model = RuntimeModel()

    var body: some View {
        Section {
            if !model.loaded {
                ProgressView().controlSize(.small)
            } else {
                if !model.missing.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Missing from Windows").font(.callout.weight(.semibold)).foregroundStyle(.orange)
                        ForEach(model.missing, id: \.dll) { m in
                            Text("\(m.dll): part of \(m.runtime)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                ForEach(model.runtimes) { r in
                    LabeledContent(r.name) {
                        if r.installed {
                            Text("Installed").foregroundStyle(.secondary)
                        } else {
                            Button("Install") { model.install(gameID, args: [r.id], label: r.name) }
                                .disabled(model.working != nil || model.gameRunning)
                        }
                    }
                }
                ForEach(model.bundled) { b in
                    LabeledContent {
                        Button("Run") { model.install(gameID, args: ["--bundled", b.rel], label: b.label) }
                            .disabled(model.working != nil || model.gameRunning)
                            .help(b.rel)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(b.label)
                            Text("Came with the game · \(String(format: "%.0f", b.sizeMB)) MB").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let w = model.working {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Installing \(w)… this can take a few minutes.").font(.caption)
                    }
                } else if let m = model.message {
                    Text(m).font(.caption).foregroundStyle(model.failed ? .orange : .secondary)
                }
            }
        } header: {
            Text("Windows runtimes")
        } footer: {
            VStack(alignment: .leading, spacing: 3) {
                if !model.wineOwn.isEmpty {
                    Text("This game uses Wine's own \(model.wineOwn.joined(separator: " and ")). If it crashes at start, install Microsoft's version above.")
                }
                if model.gameRunning { Text("Quit the game to install runtimes.") }
                Text("Microsoft's installers are downloaded from microsoft.com and must carry Microsoft's signing certificate; then they run silently.")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { model.load(gameID) }
    }
}

struct EngineInfo: Identifiable {
    var id: String { name }
    let name: String
    let sizeMB: Int
    let published: String
    let current: Bool
    let newer: Bool
}

struct EngineCompareRow: Identifiable {
    let id: String
    let game: String
    let cap: Int?
    let sameCap: Bool
    let before: [String: Any]?
    let after: [String: Any]?
}

@MainActor
final class EngineModel: ObservableObject {
    @Published var current = ""
    @Published var version = ""
    @Published var published: [EngineInfo] = []
    @Published var kept: [String] = []
    @Published var trial: [String: Any]?
    @Published var rows: [EngineCompareRow] = []
    @Published var enough = false
    @Published var minSessions = 2
    @Published var wineRunning = false
    @Published var offline = false
    @Published var loading = false
    @Published var working: String?
    @Published var message: String?
    @Published var failed = false
    @Published var confirmTry: EngineInfo?
    @Published var confirmBack = false
    @Published var restoreWindows = false

    func load(refresh: Bool = false) {
        loading = true
        Task.detached {
            let (s, e) = pyJSON("enginectl.py", ["status"] + (refresh ? ["--refresh"] : []))
            let (c, _) = pyJSON("enginectl.py", ["compare"])
            await MainActor.run {
                self.loading = false
                guard let s else { self.message = e; self.failed = true; return }
                self.current = s["current"] as? String ?? ""
                self.version = s["version"] as? String ?? ""
                self.offline = s["offline"] as? Bool ?? false
                self.wineRunning = s["wineRunning"] as? Bool ?? false
                self.trial = s["trial"] as? [String: Any]
                self.kept = (s["kept"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
                self.published = (s["published"] as? [[String: Any]] ?? []).map {
                    EngineInfo(name: $0["name"] as? String ?? "", sizeMB: Int((num($0["size"]) ?? 0) / 1_000_000),
                               published: String(($0["published"] as? String ?? "").prefix(10)),
                               current: $0["current"] as? Bool ?? false, newer: $0["newer"] as? Bool ?? false)
                }
                self.enough = c?["enough"] as? Bool ?? false
                self.minSessions = c?["minSessions"] as? Int ?? 2
                self.rows = (c?["games"] as? [[String: Any]] ?? []).map {
                    let g = $0["game"] as? String ?? ""
                    return EngineCompareRow(id: g, game: g, cap: $0["cap"] as? Int, sameCap: $0["sameCap"] as? Bool ?? false,
                                            before: $0["before"] as? [String: Any], after: $0["after"] as? [String: Any])
                }
            }
        }
    }

    func run(_ args: [String], label: String, done: String) {
        working = label
        message = nil
        failed = false
        Task.detached {
            let (_, e) = pyJSON("enginectl.py", args)
            await MainActor.run {
                self.working = nil
                self.message = e ?? done
                self.failed = e != nil
                self.load()
            }
        }
    }
}

func engineTitle(_ name: String) -> String {
    let n = name.replacingOccurrences(of: "WS12WineSikarugir", with: "")
    let parts = n.split(separator: "_")
    return parts.count == 2 ? "Wine \(parts[0]) revision \(parts[1])" : "Wine \(n)"
}

struct EngineWindow: View {
    @EnvironmentObject var lib: Library
    @StateObject private var model = EngineModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Wine engine").font(.headline)
                Text("The Wine build that runs every game. Try a newer one: Windows is snapshotted first, your play sessions show whether it's better, and you can switch back.")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("In use: \(engineTitle(model.current))").font(.callout).padding(.top, 4)
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            Divider()
            if let t = model.trial { trialView(t) } else { listView }
            Divider()
            HStack(spacing: 10) {
                if let w = model.working {
                    ProgressView().controlSize(.small)
                    Text(w).font(.callout)
                } else if let m = model.message {
                    Text(m).font(.callout).foregroundStyle(model.failed ? .orange : .secondary)
                } else if model.wineRunning {
                    Text("Quit Steam and your games to change the engine.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Refresh") { model.load(refresh: true) }.disabled(model.loading || model.working != nil)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(minWidth: 640, minHeight: 480)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { model.load() }
        .alert("Try \(engineTitle(model.confirmTry?.name ?? ""))?", isPresented: Binding(get: { model.confirmTry != nil }, set: { if !$0 { model.confirmTry = nil } })) {
            Button("Try It") {
                if let e = model.confirmTry {
                    model.run(["try", e.name], label: "Snapshotting Windows and downloading \(engineTitle(e.name))…", done: "Switched. Play as usual; come back here to compare.")
                }
                model.confirmTry = nil
            }
            Button("Cancel", role: .cancel) { model.confirmTry = nil }
        } message: {
            Text("Windows is snapshotted first, then about \(model.confirmTry?.sizeMB ?? 0) MB is downloaded from Sikarugir's GitHub and checked against its published checksum. The engine you use now is kept, so you can switch back.")
        }
        .sheet(isPresented: $model.confirmBack) { backSheet }
    }

    private var listView: some View {
        List {
            Section("Published by Sikarugir") {
                if model.published.isEmpty {
                    Text(model.loading ? "Loading…" : model.offline ? "Couldn't reach GitHub." : "None found.").foregroundStyle(.secondary)
                }
                ForEach(model.published) { e in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(engineTitle(e.name))
                            Text("\(e.published) · \(e.sizeMB) MB").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if e.current {
                            Text("In use").foregroundStyle(.secondary)
                        } else {
                            if e.newer { Text("Newer").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                            Button("Try…") { model.confirmTry = e }
                                .disabled(model.wineRunning || model.working != nil)
                        }
                    }
                }
            }
            if !model.kept.isEmpty {
                Section("Kept on this Mac") {
                    ForEach(model.kept, id: \.self) { k in
                        HStack {
                            Text(engineTitle(k))
                            Spacer()
                            Button("Move to Trash") { model.run(["remove", k], label: "Moving to the Trash…", done: "\(engineTitle(k)) moved to the Trash.") }
                                .disabled(model.working != nil)
                        }
                    }
                }
            }
        }
    }

    private func trialView(_ t: [String: Any]) -> some View {
        let to = t["to"] as? String ?? "", from = t["from"] as? String ?? ""
        return VStack(alignment: .leading, spacing: 12) {
            Text("Trying \(engineTitle(to)) instead of \(engineTitle(from)) since \(String((t["started"] as? String ?? "").prefix(10))).")
                .font(.callout)
            if model.rows.isEmpty {
                Text("No sessions yet. Play as usual; sessions of \(Int(cfg.minSessionMinutes)) minutes or more count.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(model.rows) {
                    TableColumn("Game") { r in Text(lib.games.first { $0.id == r.game }?.name ?? r.game) }
                    TableColumn("Before") { r in Text(stat(r.before)) }
                    TableColumn("With trial engine") { r in Text(stat(r.after)) }
                    TableColumn("Change") { r in change(r) }
                }
            }
            Text(model.enough ? "Compared at the same frame rate cap where possible. Average fps / 5% low / chip peak."
                              : "For a fair comparison, play at least \(model.minSessions) sessions on the trial engine.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Go Back…") { model.confirmBack = true }.disabled(model.wineRunning || model.working != nil)
                Button("Keep \(engineTitle(to))") { model.run(["keep"], label: "Saving…", done: "Kept \(engineTitle(to)). The old engine stays on this Mac until you remove it.") }
                    .disabled(model.working != nil)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var backSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Switch back to \(engineTitle(model.trial?["from"] as? String ?? ""))?").font(.headline)
            Text("The trial engine stays on this Mac so you can try it again later.").foregroundStyle(.secondary)
            Toggle("Also put Windows back as it was before the trial", isOn: $model.restoreWindows)
            Text("Uses the snapshot taken when the trial started. Saved games and installed games are kept either way.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { model.confirmBack = false }
                Button("Switch Back") {
                    model.confirmBack = false
                    model.run(["back"] + (model.restoreWindows ? ["--restore-windows"] : []), label: "Switching back…", done: "Switched back.")
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 440)
    }

    private func stat(_ d: [String: Any]?) -> String {
        guard let d, let f = num(d["fps"]) else { return "–" }
        let p5 = num(d["p5"]).map { String(format: "%.0f", $0) } ?? "–"
        let c = num(d["chipMax"]).map { String(format: "%.0f °C", $0) } ?? "–"
        return "\(String(format: "%.0f", f)) / \(p5) / \(c) · \(d["sessions"] as? Int ?? 0)×"
    }

    @ViewBuilder private func change(_ r: EngineCompareRow) -> some View {
        if let b = num(r.before?["fps"]), let a = num(r.after?["fps"]), b > 0 {
            let pct = (a - b) / b * 100
            Text(String(format: "%+.0f%%", pct) + (r.sameCap ? "" : " (different caps)"))
                .foregroundStyle(pct >= 3 ? Color(red: 0.4, green: 0.8, blue: 0.5) : pct <= -3 ? Color(red: 1, green: 0.45, blue: 0.4) : .secondary)
        } else {
            Text("–").foregroundStyle(.secondary)
        }
    }
}
