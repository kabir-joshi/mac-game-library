import AppKit

@main
@MainActor
final class PlayLauncher: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let d = PlayLauncher()
        app.delegate = d
        app.setActivationPolicy(.regular)
        app.run()
    }

    let appID = (Bundle.main.object(forInfoDictionaryKey: "GameAppID") as? String ?? "")
        .trimmingCharacters(in: .whitespaces)
    let gameName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "The game"
    let testSeconds = Double(ProcessInfo.processInfo.environment["LAUNCHER_TEST"] ?? "")
    let cfg = AppConfig.shared
    var launcherLog: String { cfg.logs + "/launcher.log" }
    var logOffset: UInt64 = 0
    var timer: Timer?

    func applicationDidFinishLaunching(_ n: Notification) {
        buildMenu()
        let h = FocusHandoff.shared
        h.source = "Desktop launcher"
        h.onHandoff = { _ in NSApp.terminate(nil) }
        guard FocusHandoff.isGameID(appID) else {
            fail("This launcher has no game set (Info.plist GameAppID). Rebuild it with build.sh --launcher ID.")
            return
        }
        guard cfg.problems.isEmpty || FileManager.default.fileExists(atPath: cfg.steamSh) else {
            fail(cfg.problems.joined(separator: "\n"))
            return
        }
        let frag = FocusHandoff.processFragment(appID: appID, scripts: cfg.scripts)
        logOffset = ((try? FileManager.default.attributesOfItem(atPath: launcherLog))?[.size] as? NSNumber)?.uint64Value ?? 0

        if frag.isEmpty {
            h.log("Play \(appID): install folder not found, so no focus handover")
        } else if FocusHandoff.isRunning(fragment: frag) {
            h.log("Play \(appID): the game is already running, so no focus handover")
        } else {
            h.expect(appID: appID, fragment: frag, what: "Play \(appID)", seconds: testSeconds ?? 300)
        }
        if testSeconds == nil {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-c", "nohup \(shq(cfg.steamSh)) play \(shq(appID)) >/dev/null 2>&1 &"]
            try? p.run()
        }
        guard h.isWaiting else { quitSoon(); return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { self.check(frag) }
        }
    }

    private func fail(_ why: String) {
        FocusHandoff.shared.log("Play \(appID.isEmpty ? "(no game)" : appID): not started: \(why)")
        let a = NSAlert()
        a.messageText = "\(gameName) wasn't started"
        a.informativeText = why
        a.runModal()
        NSApp.terminate(nil)
    }

    private func check(_ frag: String) {
        let h = FocusHandoff.shared
        if !h.isWaiting { NSApp.terminate(nil); return }
        if !NSApp.isActive && FocusHandoff.isRunning(fragment: frag) {
            h.cancel(appID, "the game is running and you're in another app, so there is nothing to hand over")
            NSApp.terminate(nil); return
        }
        let log = Self.readLog(launcherLog, from: logOffset)
        if log.contains("did not start within 3 min") {
            h.cancel(appID, "steam.sh reports the game did not start")
            NSApp.terminate(nil)
        } else if let why = Self.refusal(in: log) {
            h.cancel(appID, "steam.sh did not launch the game")
            timer?.invalidate()
            let a = NSAlert()
            a.messageText = "\(gameName) wasn't started"
            a.informativeText = why
            a.runModal()
            NSApp.terminate(nil)
        }
    }

    nonisolated static func refusal(in log: String) -> String? {
        for key in ["NOT starting Steam: ", "NOT launching: "] {
            if let r = log.range(of: key) { return String(log[r.upperBound...].prefix { $0 != "\n" }) }
        }
        return nil
    }

    func applicationWillTerminate(_ n: Notification) {
        FocusHandoff.shared.cancelAll("the Desktop launcher quit")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }

    private func quitSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.terminate(nil) }
    }

    private func buildMenu() {
        let main = NSMenu()
        let item = NSMenuItem()
        main.addItem(item)
        let sub = NSMenu()
        sub.addItem(withTitle: "Quit Launcher", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = sub
        NSApp.mainMenu = main
    }

    nonisolated static func readLog(_ path: String, from offset: UInt64) -> String {
        guard let fh = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? fh.close() }
        try? fh.seek(toOffset: offset)
        return String(decoding: fh.readDataToEndOfFile(), as: UTF8.self)
    }
}
