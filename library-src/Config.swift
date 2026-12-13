import Foundation

struct AppConfig {
    var configPath = ""
    var scripts = ""
    var base = ""
    var wrapper = ""
    var prefix = ""
    var driveC = ""
    var steamDir = ""
    var userDir = ""
    var logs = ""
    var backup = ""
    var perf = ""
    var snapshots = ""
    var profiles = ""
    var epic = ""
    var tools = ""
    var epicGames = ""
    var defaultGame = ""
    var hiddenAppIDs: Set<String> = []
    var problems: [String] = []
    var needsDeveloperTools = false
    var cache = ""
    var saves = ""
    var smart: [String: Any] = [:]
    var project: [String: Any] = [:]
    var compat: [String: Any] = [:]
    var steamStore: [String: Any] = [:]
    var runs: [String: Any] = [:]
    var libraryName = "Game Library"

    var hotChipC: Double { (smart["hotChipC"] as? NSNumber)?.doubleValue ?? 95 }
    var hotMinutes: Double { (smart["hotMinutes"] as? NSNumber)?.doubleValue ?? 5 }
    var minSessionMinutes: Double { (smart["minSessionMinutes"] as? NSNumber)?.doubleValue ?? 10 }
    var repo: String { project["repo"] as? String ?? "" }
    var quickExitSeconds: Double { (runs["quickExitSeconds"] as? NSNumber)?.doubleValue ?? 60 }
    var sessionsDir: String { perf + "/sessions" }

    static let shared = AppConfig.load()

    var steamSh: String { scripts + "/steam.sh" }

    func winPath(_ p: String) -> String {
        if !driveC.isEmpty && (p == driveC || p.hasPrefix(driveC + "/")) {
            let rel = String(p.dropFirst(driveC.count))
            return "C:" + (rel.isEmpty ? "\\" : rel.replacingOccurrences(of: "/", with: "\\"))
        }
        return "Z:" + p.replacingOccurrences(of: "/", with: "\\")
    }
    func tool(_ name: String) -> String { scripts + "/" + name }

    static func configFile() -> String {
        let env = ProcessInfo.processInfo.environment
        if let p = env["GAMELIBRARY_CONFIG"], !p.isEmpty { return (p as NSString).expandingTildeInPath }
        let xdg = env["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/.config"
        return xdg + "/gamelibrary/config.json"
    }

    static func scriptsDir() -> String {
        let fm = FileManager.default
        if let s = Bundle.main.object(forInfoDictionaryKey: "GameLibraryScripts") as? String,
           fm.fileExists(atPath: s + "/gamecfg.py") { return s }
        if let s = bundledScripts() { return s }
        if let d = try? Data(contentsOf: URL(fileURLWithPath: configFile())),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let b = j["base"] as? String, !b.isEmpty {
            let s = (b as NSString).expandingTildeInPath
            if fm.fileExists(atPath: s + "/gamecfg.py") { return s }
        }
        return ""
    }

    static func bundledScripts() -> String? {
        var url = Bundle.main.bundleURL
        for _ in 0..<4 {
            let s = url.appendingPathComponent("Contents/Resources/scripts").path
            if url.pathExtension == "app", FileManager.default.fileExists(atPath: s + "/gamecfg.py") { return s }
            url.deleteLastPathComponent()
            while url.pathExtension != "app" && url.path != "/" { url.deleteLastPathComponent() }
            if url.path == "/" { return nil }
        }
        return nil
    }

    static func hasDeveloperTools() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        p.arguments = ["-p"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    static func load() -> AppConfig {
        var c = AppConfig()
        c.configPath = configFile()
        guard hasDeveloperTools() else {
            c.needsDeveloperTools = true
            c.scripts = scriptsDir()
            c.problems = ["Apple's developer tools aren't installed yet"]
            return c
        }
        let dir = scriptsDir()
        guard !dir.isEmpty else {
            c.problems = ["gamecfg.py not found: rebuild with library-src/build.sh, or set \"base\" in \(c.configPath)"]
            return c
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", dir + "/gamecfg.py", "json"]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch {
            c.scripts = dir
            c.problems = ["couldn't run gamecfg.py: \(error.localizedDescription)"]
            return c
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errText = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            c.scripts = dir
            c.problems = [errText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          ? "gamecfg.py failed" : errText.trimmingCharacters(in: .whitespacesAndNewlines)]
            return c
        }
        func s(_ k: String) -> String { j[k] as? String ?? "" }
        c.configPath = s("config")
        c.scripts = s("scripts").isEmpty ? dir : s("scripts")
        c.base = s("base"); c.wrapper = s("wrapper"); c.prefix = s("prefix"); c.driveC = s("driveC")
        c.steamDir = s("steamDir"); c.userDir = s("userDir")
        c.logs = s("logs"); c.backup = s("backup"); c.perf = s("perf"); c.snapshots = s("snapshots")
        c.profiles = s("profiles"); c.epic = s("epic"); c.tools = s("tools"); c.epicGames = s("epicGames")
        c.defaultGame = s("defaultGame")
        c.hiddenAppIDs = Set(j["hiddenAppIDs"] as? [String] ?? [])
        c.cache = s("cache"); c.saves = s("saves")
        c.smart = j["smart"] as? [String: Any] ?? [:]
        c.project = j["project"] as? [String: Any] ?? [:]
        c.compat = j["compat"] as? [String: Any] ?? [:]
        c.steamStore = j["steamStore"] as? [String: Any] ?? [:]
        c.runs = j["runs"] as? [String: Any] ?? [:]
        c.libraryName = (j["library"] as? [String: Any])?["name"] as? String ?? "Game Library"
        c.problems = j["problems"] as? [String] ?? []
        return c
    }
}

func tildePath(_ p: String) -> String { (p as NSString).abbreviatingWithTildeInPath }

func shq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
