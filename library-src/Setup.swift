import SwiftUI
import AppKit

struct SetupStatus {
    var developerTools = false
    var windows = false
    var steam = false
    var base = ""
    var state = ""
    var steps: [String] = []
    var step = 0
    var fraction: Double?
    var detail = ""
    var error: String?
}

final class SetupModel: ObservableObject {
    @Published var status = SetupStatus()
    @Published var starting = false
    private var timer: Timer?

    var running: Bool { status.state == "running" || starting }
    var done: Bool { status.state == "done" && status.windows }

    func begin() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func end() { timer?.invalidate(); timer = nil }

    func refresh() {
        let tools = AppConfig.hasDeveloperTools()
        guard tools, !cfg.scripts.isEmpty else {
            status.developerTools = tools
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let r = runProcess("/usr/bin/python3", ["-I", cfg.tool("wrapperctl.py"), "status"])
            var s = SetupStatus()
            s.developerTools = true
            if let j = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any] {
                s.windows = j["windows"] as? Bool ?? false
                s.steam = j["steam"] as? Bool ?? false
                s.base = j["base"] as? String ?? ""
                if let p = j["setup"] as? [String: Any] {
                    s.state = p["state"] as? String ?? ""
                    s.steps = p["steps"] as? [String] ?? []
                    s.step = p["step"] as? Int ?? 0
                    s.fraction = p["fraction"] as? Double
                    s.detail = p["detail"] as? String ?? ""
                    s.error = p["error"] as? String
                }
            }
            DispatchQueue.main.async {
                self.status = s
                if s.state != "" { self.starting = false }
            }
        }
    }

    func installDeveloperTools() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        p.arguments = ["--install"]
        try? p.run()
    }

    func startSetup() {
        starting = true
        status.state = ""
        status.error = nil
        Shell.run("nohup /usr/bin/python3 -I \(shq(cfg.tool("wrapperctl.py"))) setup >/dev/null 2>&1 &")
    }

    func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-n", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }
}

struct SetupView: View {
    @StateObject private var model = SetupModel()

    var body: some View {
        let s = model.status
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Set up Game Library").font(.title.bold()).foregroundStyle(.white)
                Text("Game Library runs Windows games through Wine and Apple's D3DMetal. It sets those up for you; it only needs a couple of minutes and about 3 GB of disk space.")
                    .foregroundStyle(.white.opacity(0.6)).fixedSize(horizontal: false, vertical: true)
            }
            step(1, "Apple's developer tools", done: s.developerTools,
                 note: "A free download from Apple that Game Library's helper scripts need. macOS asks you to confirm.") {
                if !s.developerTools {
                    HStack(spacing: 10) {
                        Button("Install") { model.installDeveloperTools() }.buttonStyle(PrimaryButtonStyle())
                        Button { model.refresh() } label: { Text("Check Again").modifier(ChipStyle()) }.buttonStyle(.plain)
                    }
                }
            }
            step(2, "Windows, Wine, D3DMetal and Steam", done: s.windows,
                 note: "Downloads about 350 MB: Sikarugir's Wine wrapper (it includes Apple's D3DMetal) and Steam from Valve. Checksums are checked.") {
                if s.developerTools && !s.windows {
                    if model.running {
                        progress(s)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            if let e = s.error {
                                Text(e).foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
                            }
                            Button(s.error == nil ? "Set Up" : "Try Again") { model.startSetup() }
                                .buttonStyle(PrimaryButtonStyle())
                        }
                    }
                }
            }
            step(3, "Your games", done: false,
                 note: "Sign in to Steam when it opens, or to Epic Games from the ⋯ menu next to Steam at the bottom of the sidebar, then install a game you own.") {
                if model.done || s.windows {
                    Button("Open Library") { model.relaunch() }.buttonStyle(PrimaryButtonStyle())
                }
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.top, 110)
        .onAppear { model.begin() }
        .onDisappear { model.end() }
    }

    private func progress(_ s: SetupStatus) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            let name = s.steps.indices.contains(s.step) ? s.steps[s.step] : "Starting"
            Text("\(name)…").foregroundStyle(.white)
            if let f = s.fraction {
                ProgressView(value: f).tint(.white)
            } else {
                ProgressView(value: Double(s.step), total: Double(max(s.steps.count, 1))).tint(.white)
            }
            if !s.detail.isEmpty { Text(s.detail).font(.caption).foregroundStyle(.white.opacity(0.5)) }
        }
        .frame(maxWidth: 420)
    }

    private func step<C: View>(_ n: Int, _ title: String, done: Bool, note: String,
                               @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().fill(done ? Color.white : Color.white.opacity(0.12)).frame(width: 28, height: 28)
                if done {
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.black)
                } else {
                    Text("\(n)").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline).foregroundStyle(.white)
                Text(note).font(.callout).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true)
                content()
            }
        }
    }
}
