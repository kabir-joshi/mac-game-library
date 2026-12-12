import AppKit

@MainActor
final class FocusHandoff {
    static let shared = FocusHandoff()
    nonisolated static let prefix = AppConfig.shared.prefix
    nonisolated static let steamDir = AppConfig.shared.steamDir
    nonisolated static let logPath = AppConfig.shared.logs + "/focus.log"

    var source = "Game Library"
    var onHandoff: ((pid_t) -> Void)?
    var onOutcome: ((String, Bool) -> Void)?

    private struct Pending {
        let fragment: String
        let until: Date
        let seconds: Int
        var seen: Set<pid_t> = []
        var handedTo: [pid_t] = []
    }
    private var pending: [String: Pending] = [:]
    private var receiver: Receiver?
    private var expiry: Timer?

    private init() {}

    func expect(appID: String, installDir: String, seconds: TimeInterval = 300) {
        guard !installDir.isEmpty else { return }
        expect(appID: appID, fragment: "steamapps\\common\\\(installDir)\\", what: "Play \(appID) (\(installDir))", seconds: seconds)
    }

    func expect(appID: String, fragment: String, what: String, seconds: TimeInterval) {
        guard !fragment.isEmpty else { return }
        startObserving()
        pending[appID] = Pending(fragment: Self.normPath(fragment), until: Date().addingTimeInterval(seconds), seconds: Int(seconds))
        log("\(what): waiting up to \(Int(seconds)) s for it to ask for focus")
        scheduleExpiry()
    }

    private func scheduleExpiry() {
        expiry?.invalidate()
        expiry = nil
        guard let next = pending.values.map(\.until).min() else { return }
        let t = Timer(fire: next.addingTimeInterval(0.5), interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated {
                FocusHandoff.shared.prune()
                FocusHandoff.shared.scheduleExpiry()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        expiry = t
    }

    func cancel(_ appID: String, _ why: String) {
        guard pending.removeValue(forKey: appID) != nil else { return }
        log("stopped waiting for \(appID): \(why)")
        if pending.isEmpty { stopObserving(); expiry?.invalidate(); expiry = nil }
    }

    func cancelAll(_ why: String) {
        for id in Array(pending.keys) { cancel(id, why) }
    }

    var isWaiting: Bool { prune(); return !pending.isEmpty }

    private final class Receiver: NSObject {
        @objc func wineAppWillActivate(_ n: Notification) {
            let pid = (n.userInfo?["ActivatingAppPID"] as? NSNumber)?.int32Value ?? 0
            let prefix = n.userInfo?["ActivatingAppPrefix"] as? String ?? ""
            MainActor.assumeIsolated { FocusHandoff.shared.handle(pid: pid, prefix: prefix) }
        }
    }

    private func startObserving() {
        guard receiver == nil else { return }
        let r = Receiver()
        DistributedNotificationCenter.default().addObserver(
            r, selector: #selector(Receiver.wineAppWillActivate(_:)),
            name: Notification.Name("WineAppWillActivateNotification"), object: nil,
            suspensionBehavior: .deliverImmediately)
        receiver = r
    }

    private func stopObserving() {
        if let r = receiver { DistributedNotificationCenter.default().removeObserver(r) }
        receiver = nil
    }

    private func prune() {
        let now = Date()
        for (id, p) in pending where p.until < now {
            cancel(id, !p.handedTo.isEmpty ? "waited \(p.seconds) s"
                   : p.seen.isEmpty ? "no handover within \(p.seconds) s"
                   : "waited \(p.seconds) s; the game asked while you were in another app, so nothing was handed over")
        }
    }

    private func handle(pid: pid_t, prefix: String) {
        prune()
        guard !pending.isEmpty, pid > 0 else { return }
        let cmd = Self.commandLine(pid)
        let name = "\(Self.exeName(cmd)) (pid \(pid))"
        let ncmd = Self.normPath(cmd)
        guard let (appID, p) = pending.first(where: { ncmd.contains($0.value.fragment) }) else {
            log("\(name) asked for focus: not the game being launched (Steam or another program), left alone")
            return
        }
        if !prefix.isEmpty && Self.norm(prefix) != Self.norm(Self.prefix) {
            log("\(name) asked for focus from another Wine prefix (\(prefix)), left alone")
            return
        }
        if p.seen.contains(pid) {
            log("\(name) asked for focus again; it only gets one handover attempt, left to macOS")
            return
        }
        pending[appID]?.seen.insert(pid)
        if let alive = p.handedTo.first(where: { kill($0, 0) == 0 }) {
            log("\(name) asked for focus, but focus already went to game process \(alive), which is still running; left alone")
            return
        }
        guard NSApp.isActive else {
            let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "another app"
            log("\(name) asked for focus while \(front) had it, not \(source): you had switched away, so nothing was handed over")
            onOutcome?(appID, false)
            return
        }
        guard let app = NSRunningApplication(processIdentifier: pid) else {
            log("\(name) asked for focus but has already exited")
            return
        }
        NSApp.yieldActivation(to: app)
        let ok = app.activate(from: NSRunningApplication.current, options: [])
        pending[appID]?.handedTo.append(pid)
        log("\(name) asked for focus while \(source) had it: handed over (activate(from:) returned \(ok))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let f = NSWorkspace.shared.frontmostApplication
            let fp = f?.processIdentifier ?? 0
            self.log("1.5 s later the frontmost app is \(f?.localizedName ?? "?") (pid \(fp))"
                     + (fp == pid ? ": the game has the keyboard" : ": the game did NOT get the keyboard"))
            self.onOutcome?(appID, fp == pid)
            self.onHandoff?(pid)
        }
    }

    func log(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "\(f.string(from: Date())) [\(source)] \(s)\n"
        let url = URL(fileURLWithPath: Self.logPath)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    nonisolated static func commandLine(_ pid: pid_t) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-ww", "-o", "command=", "-p", "\(pid)"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func exeName(_ cmd: String) -> String {
        guard !cmd.isEmpty else { return "unknown process" }
        let upto = cmd.range(of: ".exe", options: .caseInsensitive).map { String(cmd[..<$0.upperBound]) }
            ?? String(cmd.split(separator: " ").first ?? "")
        let name = upto.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? upto
        return String(name.prefix(60))
    }

    nonisolated static func normPath(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "/", with: "\\")
    }

    nonisolated static func isGameID(_ s: String) -> Bool {
        s.range(of: #"^(\d+|epic-[A-Za-z0-9_.-]{1,80})$"#, options: .regularExpression) != nil
    }

    nonisolated static func processFragment(appID: String, scripts: String) -> String {
        if appID.hasPrefix("epic-") {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = ["-I", scripts + "/epicctl.py", "info", String(appID.dropFirst(5))]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return "" }
            let d = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0,
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return "" }
            return j["match"] as? String ?? ""
        }
        guard let dir = installDir(appID: appID), !dir.isEmpty else { return "" }
        return "steamapps\\common\\\(dir)\\"
    }

    nonisolated static func windowsCommandLines(_ ps: String) -> [String] {
        ps.split(separator: "\n").map { normPath(String($0).trimmingCharacters(in: .whitespaces)) }
            .filter { $0.range(of: #"^[a-z]:\\"#, options: .regularExpression) != nil }
    }

    nonisolated static func isRunning(fragment: String) -> Bool {
        let f = normPath(fragment)
        guard !f.isEmpty else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axww", "-o", "command="]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return windowsCommandLines(String(decoding: d, as: UTF8.self)).contains { $0.contains(f) }
    }

    nonisolated static func installDir(appID: String) -> String? {
        guard let s = try? String(contentsOfFile: "\(steamDir)/steamapps/appmanifest_\(appID).acf", encoding: .utf8),
              let re = try? NSRegularExpression(pattern: "\"installdir\"\\s+\"([^\"]+)\"", options: .caseInsensitive),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    nonisolated static func norm(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}
