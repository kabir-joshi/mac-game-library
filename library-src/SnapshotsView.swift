import SwiftUI
import AppKit
import Combine

let snapctlPath = cfg.tool("snapctl.py")
let snapshotsDir = cfg.snapshots

func snapctl(_ args: [String]) -> ProcResult {
    runProcess("/usr/bin/python3", ["-I", snapctlPath] + args)
}

private func cleanError(_ r: ProcResult) -> String {
    let e = r.err.replacingOccurrences(of: "snapctl: ", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    return e.isEmpty ? "Something went wrong (exit \(r.status))." : e
}

struct PrefixSnapshot: Identifiable, Equatable {
    let id: String
    let date: Date
    let isAuto: Bool
    let reason: String
    let engine: String
    let takenWhileRunning: Bool
    var path: String { "\(snapshotsDir)/\(id)" }
    var dateText: String { sessionDateFormat.string(from: date) }
}

@MainActor
final class SnapshotStore: ObservableObject {
    @Published var items: [PrefixSnapshot] = []
    @Published var selected: String?
    @Published var loaded = false
    @Published var wineRunning: String?
    @Published var liveMatches: String?
    @Published var keepAuto = 10
    @Published var working: String?
    @Published var message: String?
    @Published var error: String?
    @Published var restoreTarget: PrefixSnapshot?
    @Published var withSaves = false
    private var loading = false

    var selectedItem: PrefixSnapshot? { items.first { $0.id == selected } }

    func load() {
        guard !loading else { return }
        loading = true
        Task.detached(priority: .utility) {
            let r = snapctl(["list"])
            await self.applyList(r)
        }
    }

    private func applyList(_ r: ProcResult) {
        loading = false
        loaded = true
        guard r.status == 0, let o = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any] else {
            error = "Couldn't list snapshots. " + cleanError(r)
            return
        }
        let list: [PrefixSnapshot] = (o["snapshots"] as? [[String: Any]] ?? []).compactMap { m in
            guard let id = m["id"] as? String, let epoch = (m["epoch"] as? NSNumber)?.doubleValue else { return nil }
            return PrefixSnapshot(id: id, date: Date(timeIntervalSince1970: epoch),
                                  isAuto: m["kind"] as? String == "auto",
                                  reason: m["reason"] as? String ?? "Snapshot",
                                  engine: (m["engine"] as? [String: Any])?["label"] as? String ?? "",
                                  takenWhileRunning: m["wineRunning"] is String)
        }
        if list != items { items = list }
        let running = o["wineRunning"] as? String
        if running != wineRunning { wineRunning = running }
        let live = o["liveMatches"] as? String
        if live != liveMatches { liveMatches = live }
        keepAuto = (o["keepAuto"] as? NSNumber)?.intValue ?? 10
        if let s = selected, !list.contains(where: { $0.id == s }) { selected = nil }
    }

    func take() {
        working = "Taking a snapshot…"
        message = nil; error = nil
        Task.detached(priority: .userInitiated) {
            let r = snapctl(["take", "--reason", "Snapshot you took"])
            await self.finishTake(r)
        }
    }

    private func finishTake(_ r: ProcResult) {
        working = nil
        if r.status == 0, let o = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any] {
            selected = o["id"] as? String
            message = "Snapshot taken."
        } else {
            error = "Couldn't take a snapshot. " + cleanError(r)
        }
        load()
    }

    func restore(_ s: PrefixSnapshot, withSaves: Bool, then done: @escaping () -> Void) {
        working = "Restoring…"
        message = nil; error = nil
        let args = ["restore", s.id] + (withSaves ? ["--with-saves"] : [])
        Task.detached(priority: .userInitiated) {
            let r = snapctl(args)
            await self.finishRestore(r, s, done)
        }
    }

    private func finishRestore(_ r: ProcResult, _ s: PrefixSnapshot, _ done: () -> Void) {
        working = nil
        if r.status == 0, let o = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any] {
            selected = o["undo"] as? String
            message = "Restored the setup from \(s.dateText). To undo, restore the snapshot selected below."
            restoreTarget = nil
            done()
        } else {
            error = cleanError(r)
        }
        load()
    }

    func moveToTrash(_ ids: Set<String>) {
        for id in ids {
            try? FileManager.default.trashItem(at: URL(fileURLWithPath: "\(snapshotsDir)/\(id)"), resultingItemURL: nil)
        }
        load()
    }
}

struct SnapshotsWindow: View {
    @EnvironmentObject var lib: Library
    @StateObject private var store = SnapshotStore()
    let tick = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    private var blocked: String? {
        if store.working != nil { return store.working }
        if !lib.running.isEmpty { return "Quit the game to restore." }
        if lib.steamRunning { return "Quit Steam to restore." }
        if let w = store.wineRunning { return "\(w) is still running. Restore is available when it has closed." }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            table
            Divider()
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 760, minHeight: 440)
        .navigationTitle("Snapshots")
        .preferredColorScheme(.dark)
        .onAppear { store.load() }
        .onReceive(tick) { _ in store.load() }
        .sheet(item: $store.restoreTarget) { s in
            RestoreSheet(store: store, snapshot: s, blocked: blocked)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Wine setup snapshots").font(.headline)
                Text("Registry, Windows files, game settings and saved games. Steam and installed games aren't included; Steam keeps those up to date.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("Restore…") { store.restoreTarget = store.selectedItem }
                .disabled(store.selectedItem == nil || store.working != nil)
            Button("Take Snapshot") { store.take() }
                .disabled(store.working != nil)
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
    }

    private var table: some View {
        Table(store.items, selection: $store.selected) {
            TableColumn("Taken") { s in
                HStack(spacing: 6) {
                    Text(s.dateText).monospacedDigit()
                    if s.id == store.liveMatches {
                        Text("Current").font(.caption).foregroundStyle(.secondary)
                            .help("Nothing has run in Wine since this snapshot, so the setup is still exactly like this.")
                    }
                }
            }
            .width(min: 150, ideal: 175)
            TableColumn("Description") { s in
                (Text(s.reason)
                    + Text(s.takenWhileRunning ? "  ·  taken while Wine was running" : "").foregroundStyle(.secondary))
                    .help(s.reason + (s.takenWhileRunning ? " (taken while Wine was running)" : ""))
            }
            .width(min: 220, ideal: 330)
            TableColumn("Engine") { s in Text(s.engine).foregroundStyle(.secondary) }
                .width(min: 150, ideal: 180)
            TableColumn("Kind") { s in Text(s.isAuto ? "Automatic" : "Yours").foregroundStyle(.secondary) }
                .width(min: 70, ideal: 80)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if ids.count == 1, let s = store.items.first(where: { ids.contains($0.id) }) {
                Button("Restore…") { store.selected = s.id; store.restoreTarget = s }
                    .disabled(store.working != nil)
                Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: s.path) }
                Divider()
            }
            Button("Move to Trash") { store.moveToTrash(ids) }.disabled(ids.isEmpty || store.working != nil)
        } primaryAction: { ids in
            if ids.count == 1, let s = store.items.first(where: { ids.contains($0.id) }) { store.restoreTarget = s }
        }
        .overlay {
            if store.loaded && store.items.isEmpty {
                VStack(spacing: 6) {
                    Text("No snapshots yet").font(.title3.weight(.semibold))
                    Text("One is taken automatically before you change a game's settings,\nand before the first launch with a different Wine or D3DMetal.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let w = store.working {
                ProgressView().controlSize(.small)
                Text(w).foregroundStyle(.secondary)
            } else if let e = store.error {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                Text(e).foregroundStyle(.secondary)
            } else if let m = store.message {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(m).foregroundStyle(.secondary)
            } else {
                Text("Snapshots are APFS clones: they only take up space for files that change later. The newest \(store.keepAuto) automatic snapshots are kept; yours stay until you delete them.")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .lineLimit(2)
        .padding(.horizontal, 20).padding(.vertical, 12)
    }
}

struct RestoreSheet: View {
    @ObservedObject var store: SnapshotStore
    let snapshot: PrefixSnapshot
    let blocked: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Restore the setup from \(snapshot.dateText)?").font(.headline)
            Text(snapshot.reason).foregroundStyle(.secondary)
            Text("The registry, Windows files and game settings go back to how they were then. Steam and installed games don't change. Your current setup is saved as a snapshot first, so you can undo this.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3) {
                Toggle("Also roll back saved games", isOn: $store.withSaves)
                Text(store.withSaves ? "Saves and careers go back to this snapshot too. Your current ones stay in the undo snapshot."
                                     : "Your current saves and careers stay as they are.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.leading, 20)
            }
            if let b = blocked, store.working == nil {
                Label(b, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow).font(.callout)
            }
            if let e = store.error {
                Text(e).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if store.working != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { store.restoreTarget = nil }
                    .keyboardShortcut(.cancelAction)
                    .disabled(store.working != nil)
                Button("Restore") { store.restore(snapshot, withSaves: store.withSaves) {} }
                    .keyboardShortcut(.defaultAction)
                    .disabled(blocked != nil)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { store.withSaves = false; store.error = nil }
    }
}

struct SnapshotsMenuItem: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Snapshots…") { openWindow(id: "snapshots") }.keyboardShortcut("s", modifiers: [.command, .shift])
    }
}
