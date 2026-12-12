import AppKit
import SwiftUI
import IOKit
import IOKit.ps

@_silgen_name("IOHIDEventSystemClientCreate") func IOHIDEventSystemClientCreate(_ a: CFAllocator?) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDEventSystemClientSetMatching") func IOHIDEventSystemClientSetMatching(_ c: AnyObject, _ m: CFDictionary) -> Int32
@_silgen_name("IOHIDEventSystemClientCopyServices") func IOHIDEventSystemClientCopyServices(_ c: AnyObject) -> Unmanaged<CFArray>?
@_silgen_name("IOHIDServiceClientCopyProperty") func IOHIDServiceClientCopyProperty(_ s: AnyObject, _ k: CFString) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDServiceClientCopyEvent") func IOHIDServiceClientCopyEvent(_ s: AnyObject, _ t: Int64, _ a: Int32, _ b: Int64) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDEventGetFloatValue") func IOHIDEventGetFloatValue(_ e: AnyObject, _ f: Int32) -> Double

struct Stats: Equatable {
    var fps: Double?
    var frameMs: Double?
    var worstMs: Double?
    var gameCPU: Double?
    var cpu: Double?
    var gpu: Int?
    var gpuMemMB: Int?
    var chip: Double?
    var battery: Double?
    var batteryPct: Int?
    var minutesLeft: Int?
    var ramUsedMB: Int?
    var ramTotalMB: Int?
    var thermal = ProcessInfo.ThermalState.nominal
}

final class OverlayModel: ObservableObject {
    @Published var stats = Stats()
    @Published var fpsHistory: [Double] = []
    @Published var msHistory: [Double] = []
    @Published var graphs = true
    @Published var scale: CGFloat = 1 { didSet { OSD.s = scale } }
    @Published var note = ""
    var chipName = "Apple"
    var api = "D3D"
    static let historyLength = 90

    func push(_ s: Stats) {
        stats = s
        guard let f = s.fps else { return }
        fpsHistory.append(f)
        msHistory.append(s.worstMs ?? s.frameMs ?? 0)
        if fpsHistory.count > Self.historyLength { fpsHistory.removeFirst(fpsHistory.count - Self.historyLength) }
        if msHistory.count > Self.historyLength { msHistory.removeFirst(msHistory.count - Self.historyLength) }
    }
}

enum OSD {
    static let gpu = Color(red: 0.30, green: 0.80, blue: 0.36)
    static let cpu = Color(red: 0.22, green: 0.60, blue: 0.95)
    static let other = Color(red: 0.36, green: 0.80, blue: 0.90)
    static let api = Color(red: 0.88, green: 0.55, blue: 0.60)
    static let value = Color(red: 1.0, green: 0.56, blue: 0.16)
    static let warn = Color(red: 1.0, green: 0.42, blue: 0.35)
    nonisolated(unsafe) static var s: CGFloat = 1
    static var font: Font { .system(size: 15 * s, weight: .bold, design: .monospaced) }
    static var unitFont: Font { .system(size: 10 * s, weight: .semibold, design: .monospaced) }
}

struct Outlined: ViewModifier {
    func body(content: Content) -> some View {
        content
            .shadow(color: .black, radius: 0, x: 1, y: 1)
            .shadow(color: .black, radius: 0, x: -1, y: -1)
            .shadow(color: .black, radius: 0, x: 1, y: -1)
            .shadow(color: .black, radius: 0, x: -1, y: 1)
    }
}

struct Reading: View {
    let value: String
    let unit: String
    var color: Color = OSD.value

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(value).font(OSD.font).foregroundStyle(color)
            Text(unit).font(OSD.unitFont).foregroundStyle(color == .white ? .white : OSD.value).baselineOffset(6 * OSD.s)
        }
        .frame(minWidth: 86 * OSD.s, alignment: .trailing)
    }
}

struct Graph: View {
    let title: String
    let values: [Double]
    let current: String
    var width: CGFloat { 330 * OSD.s }
    var height: CGFloat { 34 * OSD.s }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(OSD.unitFont).foregroundStyle(.white)
            ZStack(alignment: .topTrailing) {
                line.stroke(Color.black, lineWidth: 3.5)
                line.stroke(Color.white, lineWidth: 1.5)
                Text(current).font(OSD.unitFont).foregroundStyle(.white)
            }
            .frame(width: width, height: height)
        }
    }

    private var line: Path {
        Path { p in
            guard values.count > 1 else { return }
            let hi = max(values.max() ?? 1, 1) * 1.15
            let step = width / CGFloat(OverlayModel.historyLength - 1)
            let x0 = width - step * CGFloat(values.count - 1)
            for (i, v) in values.enumerated() {
                let pt = CGPoint(x: x0 + step * CGFloat(i), y: height - CGFloat(v / hi) * height)
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
        }
    }
}

struct OverlayView: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        let s = model.stats
        VStack(alignment: .leading, spacing: 1) {
            row("\(model.chipName) GPU", OSD.gpu) {
                Reading(value: num(s.chip), unit: "°C", color: tempColor(s.chip))
                Reading(value: s.gpu.map { "\($0)" } ?? "–", unit: "%")
                Reading(value: s.gpuMemMB.map { "\($0)" } ?? "–", unit: "MB")
            }
            row("\(model.chipName) CPU", OSD.cpu) {
                Reading(value: num(s.chip), unit: "°C", color: tempColor(s.chip))
                Reading(value: num(s.cpu), unit: "%")
                Reading(value: num(s.gameCPU), unit: "% game")
            }
            row("RAM", OSD.cpu) {
                Reading(value: s.ramUsedMB.map { "\($0)" } ?? "–", unit: "MB")
                Reading(value: s.ramTotalMB.map { "\($0)" } ?? "–", unit: "MB")
            }
            row("Battery", OSD.other) {
                Reading(value: num(s.battery), unit: "°C", color: tempColor(s.battery, hot: 40))
                Text(thermal(s.thermal)).font(OSD.font)
                    .foregroundStyle(s.thermal == .nominal || s.thermal == .fair ? OSD.value : OSD.warn)
                    .frame(minWidth: 86 * OSD.s, alignment: .trailing)
            }
            if let pct = s.batteryPct {
                row("On battery", OSD.other) {
                    Reading(value: "\(pct)", unit: "%", color: pct <= 20 ? OSD.warn : OSD.value)
                    Reading(value: s.minutesLeft.map { String(format: "%d:%02d", $0 / 60, $0 % 60) } ?? "–", unit: "left")
                }
            }
            row(model.api, OSD.api) {
                Reading(value: num(s.fps), unit: "FPS", color: .white)
                Reading(value: s.frameMs.map { String(format: "%.1f", $0) } ?? "–", unit: "ms")
            }
            if !model.note.isEmpty {
                Text(model.note).font(OSD.unitFont).foregroundStyle(OSD.warn).padding(.top, 2)
            }
            if model.graphs {
                Graph(title: "Framerate", values: model.fpsHistory, current: s.fps.map { String(format: "%.0f FPS", $0) } ?? "")
                    .padding(.top, 3)
                Graph(title: "Frametime (worst per second)", values: model.msHistory,
                      current: (s.worstMs ?? s.frameMs).map { String(format: "%.1f ms", $0) } ?? "")
            }
        }
        .modifier(Outlined())
        .padding(8)
        .fixedSize()
    }

    private func row<C: View>(_ label: String, _ color: Color, @ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 6) {
            Text(label).font(OSD.font).foregroundStyle(color).frame(width: 96 * OSD.s, alignment: .leading)
            c()
        }
    }

    private func num(_ v: Double?) -> String { v.map { String(format: "%.0f", $0) } ?? "–" }

    private func tempColor(_ v: Double?, hot: Double = 98) -> Color { (v ?? 0) >= hot ? OSD.warn : OSD.value }

    private func thermal(_ t: ProcessInfo.ThermalState) -> String {
        switch t {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "?"
        }
    }
}

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class FrameListener: @unchecked Sendable {
    private var proc: Process?
    private var buffer = Data()
    private let lock = NSLock()
    private var latest: [Int32: (date: Date, fps: Double, avg: Double?, worst: Double?, frames: Int)] = [:]

    var running: Bool { proc?.isRunning == true }

    func start() {
        guard !running else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/metalperftrace")
        p.arguments = ["listen", "--json", "--interval", "1"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.consume(d)
        }
        do { try p.run(); proc = p } catch { proc = nil }
    }

    func stop() {
        proc?.terminate()
        proc = nil
        lock.lock(); buffer.removeAll(); latest.removeAll(); lock.unlock()
    }

    private func consume(_ d: Data) {
        lock.lock()
        buffer.append(d)
        var objects: [Data] = []
        var depth = 0, inString = false, escaped = false, start: Int?
        var consumed = 0
        let bytes = [UInt8](buffer)
        for (i, b) in bytes.enumerated() {
            if inString {
                if escaped { escaped = false } else if b == 0x5C { escaped = true } else if b == 0x22 { inString = false }
                continue
            }
            switch b {
            case 0x22: inString = true
            case 0x7B:
                if depth == 0 { start = i }
                depth += 1
            case 0x7D:
                depth -= 1
                if depth == 0, let s = start {
                    objects.append(Data(bytes[s...i]))
                    consumed = i + 1
                    start = nil
                }
            default: break
            }
        }
        if consumed > 0 { buffer.removeFirst(consumed) }
        if buffer.count > 4_000_000 { buffer.removeAll() }
        for o in objects { record(o) }
        lock.unlock()
    }

    private func record(_ d: Data) {
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let pid = (j["PID"] as? NSNumber)?.int32Value,
              let layers = j["Layers"] as? [[String: Any]] else { return }
        var best: (fps: Double, avg: Double?, worst: Double?, frames: Int)?
        for l in layers {
            guard let ps = l["Performance Stats"] as? [String: Any],
                  let pres = ps["Presented Frame Stats"] as? [String: Any] else { continue }
            let frames = (pres["Frame Count"] as? NSNumber)?.intValue ?? 0
            let fog = ps["Frame-On-Glass Interval Stats"] as? [String: Any]
            let avg = (fog?["Average (ms)"] as? NSNumber)?.doubleValue
            let fps = (pres["FPS"] as? NSNumber)?.doubleValue ?? avg.map { $0 > 0 ? 1000 / $0 : 0 } ?? 0
            let worst = (fog?["Max (ms)"] as? NSNumber)?.doubleValue
            if frames > (best?.frames ?? -1) {
                best = (fps, avg.flatMap { $0 > 0 ? $0 : nil }, worst.flatMap { $0 > 0 ? $0 : nil }, frames)
            }
        }
        if let b = best { latest[pid] = (Date(), b.fps, b.avg, b.worst, b.frames) }
    }

    func reading(for pids: Set<Int32>) -> (fps: Double, avg: Double?, worst: Double?)? {
        lock.lock(); defer { lock.unlock() }
        let fresh = latest.filter { pids.contains($0.key) && Date().timeIntervalSince($0.value.date) < 3 }
        guard let b = fresh.values.max(by: { $0.frames < $1.frames }) else { return nil }
        return (b.fps, b.avg, b.worst)
    }
}

final class CPUMeter: @unchecked Sendable {
    private var last: [UInt32]?

    func usage() -> Double? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        let now = (0..<Int(infoCount)).map { UInt32(bitPattern: info[$0]) }
        defer { last = now }
        guard let prev = last, prev.count == now.count else { return nil }
        var busy = 0.0, total = 0.0
        let n = Int(CPU_STATE_MAX)
        for c in 0..<Int(count) {
            let b = c * n
            let d = (0..<n).map { Double(now[b + $0] &- prev[b + $0]) }
            busy += d[Int(CPU_STATE_USER)] + d[Int(CPU_STATE_SYSTEM)] + d[Int(CPU_STATE_NICE)]
            total += d.reduce(0, +)
        }
        return total > 0 ? busy / total * 100 : nil
    }
}

enum Sensors {
    static let client: AnyObject? = {
        guard let c = IOHIDEventSystemClientCreate(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        _ = IOHIDEventSystemClientSetMatching(c, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        return c
    }()

    static func temperatures() -> (chip: Double?, battery: Double?) {
        guard let c = client, let services = IOHIDEventSystemClientCopyServices(c)?.takeRetainedValue() as? [AnyObject] else {
            return (nil, nil)
        }
        var chip: [Double] = [], battery: [Double] = []
        for s in services {
            let name = (IOHIDServiceClientCopyProperty(s, "Product" as CFString)?.takeRetainedValue() as? String) ?? ""
            guard let e = IOHIDServiceClientCopyEvent(s, 15, 0, 0)?.takeRetainedValue() else { continue }
            let v = IOHIDEventGetFloatValue(e, 15 << 16)
            guard v > 0, v < 150 else { continue }
            if name.hasPrefix("PMU") && name.contains("tdie") { chip.append(v) }
            else if name.lowercased().contains("battery") { battery.append(v) }
        }
        return (chip.max(), battery.max())
    }

    static func batteryLevel() -> (percent: Int?, onBattery: Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return (nil, false) }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int, mx = d[kIOPSMaxCapacityKey] as? Int
            let pct = cur.flatMap { c in mx.map { c * 100 / max($0, 1) } }
            return (pct, d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue)
        }
        return (nil, false)
    }

    static func gpu() -> (util: Int?, memMB: Int?) {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else {
            return (nil, nil)
        }
        defer { IOObjectRelease(it) }
        var util: Int?, mem: Int?
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            guard let p = IORegistryEntryCreateCFProperty(s, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            if let u = (p["Device Utilization %"] as? NSNumber)?.intValue { util = max(util ?? 0, u) }
            if let m = (p["In use system memory"] as? NSNumber)?.int64Value { mem = max(mem ?? 0, Int(m / 1_048_576)) }
        }
        return (util, mem)
    }

    static func memory() -> (used: Int?, total: Int) {
        let total = Int(ProcessInfo.processInfo.physicalMemory / 1_048_576)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return (nil, total) }
        let page = Int(vm_kernel_page_size)
        let used = (Int(stats.active_count) + Int(stats.wire_count) + Int(stats.compressor_page_count)) * page / 1_048_576
        return (used, total)
    }

    static func gameProcesses(fragment: String) -> (pids: Set<Int32>, cpu: Double) {
        let f = FocusHandoff.normPath(fragment)
        guard !f.isEmpty else { return ([], 0) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axww", "-o", "pid=,%cpu=,command="]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return ([], 0) }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        var pids = Set<Int32>(), cpu = 0.0
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = Int32(parts[0]), let c = Double(parts[1]) else { continue }
            let cmd = FocusHandoff.normPath(String(parts[2]))
            guard cmd.range(of: #"^[a-z]:\\"#, options: .regularExpression) != nil, cmd.contains(f) else { continue }
            pids.insert(pid); cpu += c
        }
        return (pids, cpu)
    }

    static func gameWindow(pids: Set<Int32>) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        var best: CGRect?
        for w in list {
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pids.contains(pid),
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary), r.width > 200, r.height > 200 else { continue }
            if let cur = best, cur.width * cur.height >= r.width * r.height { continue }
            best = r
        }
        return best
    }
}

final class SessionRecorder {
    let start = Date()
    var applied: [String: Any] = [:]
    var seconds = 0.0
    var frontSeconds = 0.0
    var fps: [Double] = []
    var frameMs: [Double] = []
    var chip: [Double] = []
    var cpu: [Double] = []
    var gpu: [Double] = []
    var hotSeconds = 0.0
    var seriousSeconds = 0.0
    var worst = ProcessInfo.ThermalState.nominal
    var batteryStart: Int?
    var onBattery = false
    private var last = Date()

    init(applied path: String) {
        if let d = try? Data(contentsOf: URL(fileURLWithPath: path)),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { applied = j }
        let b = Sensors.batteryLevel()
        batteryStart = b.percent
        onBattery = b.onBattery
    }

    func add(_ s: Stats, front: Bool, hotC: Double) {
        let now = Date()
        let dt = min(now.timeIntervalSince(last), 5)
        last = now
        seconds += dt
        if front { frontSeconds += dt }
        if let f = s.fps, f > 0 { fps.append(f) }
        if let m = s.frameMs { frameMs.append(m) }
        if let c = s.chip { chip.append(c); if c >= hotC { hotSeconds += dt } }
        if let c = s.cpu { cpu.append(c) }
        if let g = s.gpu { gpu.append(Double(g)) }
        if s.thermal.rawValue >= ProcessInfo.ThermalState.serious.rawValue { seriousSeconds += dt }
        if s.thermal.rawValue > worst.rawValue { worst = s.thermal }
        if Sensors.batteryLevel().onBattery { onBattery = true }
    }

    static func percentile(_ v: [Double], _ p: Double) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted()
        return s[min(s.count - 1, max(0, Int((Double(s.count - 1) * p).rounded())))]
    }

    static func avg(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }

    static func round1(_ v: Double?) -> Any { v.map { ($0 * 10).rounded() / 10 } ?? NSNull() }

    func save(appID: String, dir: String) {
        guard seconds >= 60 else { return }
        let names = ["nominal", "fair", "serious", "critical"]
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = .current
        let end = Date()
        let r1 = Self.round1
        let doc: [String: Any] = [
            "schema": 1, "appid": appID, "start": iso.string(from: start), "end": iso.string(from: end),
            "seconds": Int(seconds), "frontSeconds": Int(frontSeconds),
            "fps": ["samples": fps.count, "avg": r1(Self.avg(fps)), "p5": r1(Self.percentile(fps, 0.05)),
                    "low1": r1(Self.percentile(fps, 0.01)), "max": r1(fps.max())],
            "frameMs": ["avg": r1(Self.avg(frameMs))],
            "chip": ["avg": r1(Self.avg(chip)), "max": r1(chip.max()), "hotSeconds": Int(hotSeconds)],
            "cpu": ["avg": r1(Self.avg(cpu))], "gpu": ["avg": r1(Self.avg(gpu))],
            "thermal": ["worst": names[min(worst.rawValue, 3)], "seriousSeconds": Int(seriousSeconds)],
            "battery": ["start": batteryStart.map { $0 as Any } ?? NSNull(),
                        "end": Sensors.batteryLevel().percent.map { $0 as Any } ?? NSNull(), "onBattery": onBattery],
            "applied": applied,
        ]
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let folder = dir + "/" + appID
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys]) else { return }
        let path = folder + "/" + f.string(from: start) + ".json"
        try? data.write(to: URL(fileURLWithPath: path + ".tmp"))
        try? FileManager.default.moveItem(atPath: path + ".tmp", toPath: path)
    }
}

struct OverlaySettings: Equatable {
    var on = false
    var x = 0.0
    var y = 0.0
    var scale: CGFloat = 1
    var graphs = true
    var api = "D3D"
    var history = true
    var guardOn = true

    static func read(appID: String, profiles: String) -> OverlaySettings {
        func load(_ name: String) -> [String: Any] {
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: profiles + "/" + name)),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
            return j
        }
        let def = load("default.json"), prof = load("\(appID).json")
        let merged = (def["defaults"] as? [String: Any] ?? [:])
            .merging(prof["defaults"] as? [String: Any] ?? [:]) { $1 }
            .merging(prof["settings"] as? [String: Any] ?? [:]) { $1 }
        var s = OverlaySettings()
        s.on = merged["overlay"] as? Bool ?? false
        s.x = min(max((merged["overlayX"] as? NSNumber)?.doubleValue ?? 0, 0), 100) / 100
        s.y = min(max((merged["overlayY"] as? NSNumber)?.doubleValue ?? 0, 0), 100) / 100
        s.scale = ["small": 0.8, "large": 1.25][merged["overlaySize"] as? String ?? ""] ?? 1
        s.graphs = merged["overlayGraphs"] as? Bool ?? true
        s.history = merged["sessionHistory"] as? Bool ?? true
        s.guardOn = merged["thermalGuard"] as? Bool ?? true
        if let dx = ((prof["detected"] as? [String: Any])?["directx"] as? [String: Any])?["primary"] as? String {
            s.api = dx.allSatisfy(\.isNumber) ? "D3D\(dx)" : dx
        }
        return s
    }
}

@main
@MainActor
final class PerfOverlay: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let d = PerfOverlay()
        app.delegate = d
        app.setActivationPolicy(.accessory)
        app.run()
    }

    let env = ProcessInfo.processInfo.environment
    lazy var appID = CommandLine.arguments.dropFirst().first ?? ""
    lazy var demoSeconds = Double(env["OVERLAY_DEMO"] ?? "")
    let cfg = AppConfig.shared
    let model = OverlayModel()
    let listener = FrameListener()
    let cpuMeter = CPUMeter()
    lazy var recorder = SessionRecorder(applied: cfg.logs + "/.applied-\(appID).json")
    let queue = DispatchQueue(label: "overlay.sample", qos: .utility)
    var panel: OverlayPanel?
    var fragment = ""
    var settings = OverlaySettings()
    var seenGame = false
    var lastSeen = Date()
    let started = Date()
    var timer: Timer?
    var tick = 0

    func applicationDidFinishLaunching(_ n: Notification) {
        model.chipName = Self.chipName()
        if let path = env["OVERLAY_SNAPSHOT"] { snapshot(path); return }
        guard demoSeconds != nil || FocusHandoff.isGameID(appID) else { NSApp.terminate(nil); return }
        if demoSeconds == nil {
            fragment = FocusHandoff.processFragment(appID: appID, scripts: cfg.scripts)
            guard !fragment.isEmpty else { NSApp.terminate(nil); return }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        step()
    }

    func applicationWillTerminate(_ n: Notification) { listener.stop() }

    static func chipName() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        let s = String(cString: buf).replacingOccurrences(of: "Apple ", with: "")
        return s.isEmpty ? "Apple" : s
    }

    nonisolated private func sample(fragment frag: String, on: Bool, collect: Bool, demo: Bool, listener: FrameListener,
                                    cpuMeter: CPUMeter) -> (Set<Int32>, CGRect?, Stats) {
        let game = demo ? (pids: Set<Int32>(), cpu: 0.0) : Sensors.gameProcesses(fragment: frag)
        var s = Stats()
        var window: CGRect?
        if on || collect {
            let t = Sensors.temperatures()
            s.chip = t.chip; s.battery = t.battery
            let b = Sensors.batteryLevel()
            if b.onBattery {
                s.batteryPct = b.percent
                let left = IOPSGetTimeRemainingEstimate()
                if left > 0 { s.minutesLeft = Int(left / 60) }
            }
            let g = Sensors.gpu()
            s.gpu = g.util; s.gpuMemMB = g.memMB
            let m = Sensors.memory()
            s.ramUsedMB = m.used; s.ramTotalMB = m.total
            s.cpu = cpuMeter.usage()
            s.thermal = ProcessInfo.processInfo.thermalState
            if !demo { s.gameCPU = game.cpu / Double(max(ProcessInfo.processInfo.activeProcessorCount, 1)) }
            if let r = listener.reading(for: game.pids) { s.fps = r.fps; s.frameMs = r.avg; s.worstMs = r.worst }
            if on { window = Sensors.gameWindow(pids: game.pids) }
        }
        return (game.pids, window, s)
    }

    private func step() {
        tick += 1
        if let demo = demoSeconds {
            if Date().timeIntervalSince(started) > demo { NSApp.terminate(nil); return }
            settings = OverlaySettings(on: true, x: Double(env["OVERLAY_X"] ?? "") ?? 0, y: Double(env["OVERLAY_Y"] ?? "") ?? 0,
                                       scale: CGFloat(Double(env["OVERLAY_SCALE"] ?? "") ?? 1),
                                       graphs: env["OVERLAY_GRAPHS"] != "0", api: "D3D12")
            model.graphs = settings.graphs
            model.scale = settings.scale
            model.api = settings.api
        } else if tick == 1 || tick % 2 == 0 {
            let s = OverlaySettings.read(appID: appID, profiles: cfg.profiles)
            if s != settings { settings = s; model.api = s.api; model.graphs = s.graphs; model.scale = s.scale }
        }
        let collect = settings.history && demoSeconds == nil
        if settings.on || collect { listener.start() } else { listener.stop() }
        let frag = fragment, on = settings.on, demo = demoSeconds != nil, l = listener, c = cpuMeter
        queue.async { [weak self] in
            guard let self else { return }
            let (pids, window, s) = self.sample(fragment: frag, on: on, collect: collect, demo: demo, listener: l, cpuMeter: c)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.apply(pids: pids, window: window, stats: s) } }
        }
    }

    private func apply(pids: Set<Int32>, window: CGRect?, stats: Stats) {
        let game = !pids.isEmpty
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        let demo = demoSeconds != nil
        let inFront = demo || pids.contains(front)
        if !demo {
            if game { seenGame = true; lastSeen = Date() }
            let gone = seenGame ? Date().timeIntervalSince(lastSeen) > 15 : Date().timeIntervalSince(started) > 240
            if gone {
                if settings.history { recorder.save(appID: appID, dir: cfg.sessionsDir) }
                NSApp.terminate(nil); return
            }
            if game && settings.history {
                recorder.add(stats, front: inFront, hotC: cfg.hotChipC)
                let hot = recorder.hotSeconds >= cfg.hotMinutes * 60
                model.note = settings.guardOn && hot ? "Running hot: the cap drops a step next launch" : ""
            }
        }
        if let logPath = env["OVERLAY_LOG"] {
            if !FileManager.default.fileExists(atPath: logPath) { FileManager.default.createFile(atPath: logPath, contents: nil) }
            if let h = FileHandle(forWritingAtPath: logPath) {
                h.seekToEndOfFile()
                let w = window.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "none"
                h.write(Data("\(Date()) game=\(game) front=\(inFront) window=\(w) on=\(settings.on) \(stats)\n".utf8))
                try? h.close()
            }
        }
        if settings.on { model.push(stats) }
        let target = demo ? NSScreen.main.map { Self.cgRect(of: $0.frame) } : window
        if settings.on && inFront, let target {
            if panel == nil { makePanel() }
            place(over: target)
            panel?.orderFrontRegardless()
        } else {
            panel?.orderOut(nil)
        }
    }

    static func cgRect(of ns: NSRect) -> CGRect {
        let h = NSScreen.screens.first?.frame.height ?? ns.maxY
        return CGRect(x: ns.minX, y: h - ns.maxY, width: ns.width, height: ns.height)
    }

    private func makePanel() {
        let p = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = true
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
        p.collectionBehavior = [.fullScreenAuxiliary, .stationary, .ignoresCycle, .moveToActiveSpace]
        let host = NSHostingView(rootView: OverlayView(model: model))
        host.sizingOptions = [.intrinsicContentSize]
        p.contentView = host
        panel = p
    }

    private func place(over game: CGRect) {
        guard let p = panel, let host = p.contentView else { return }
        let size = host.fittingSize
        let primaryH = NSScreen.screens.first?.frame.height ?? game.maxY
        var g = NSRect(x: game.minX, y: primaryH - game.maxY, width: game.width, height: game.height)
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(g) }) {
            let i = screen.safeAreaInsets
            let safe = NSRect(x: screen.frame.minX + i.left, y: screen.frame.minY + i.bottom,
                              width: screen.frame.width - i.left - i.right, height: screen.frame.height - i.top - i.bottom)
            let clipped = g.intersection(safe)
            if !clipped.isEmpty { g = clipped }
        }
        let m: CGFloat = 6
        let spanX = max(g.width - 2 * m - size.width, 0), spanY = max(g.height - 2 * m - size.height, 0)
        let origin = NSPoint(x: g.minX + m + spanX * settings.x, y: g.maxY - m - size.height - spanY * settings.y)
        let frame = NSRect(origin: origin, size: size)
        if p.frame != frame { p.setFrame(frame, display: true) }
    }

    private func snapshot(_ path: String) {
        let t = Sensors.temperatures(), g = Sensors.gpu(), m = Sensors.memory()
        model.api = "D3D12"
        model.graphs = env["OVERLAY_GRAPHS"] != "0"
        model.scale = CGFloat(Double(env["OVERLAY_SCALE"] ?? "") ?? 1)
        for i in 0..<60 {
            let f = 60 - Double(i % 9 == 0 ? 14 : i % 4)
            model.push(Stats(fps: f, frameMs: 1000 / f, worstMs: 1000 / f + Double(i % 7)))
        }
        model.push(Stats(fps: 60, frameMs: 16.7, worstMs: 18.2, gameCPU: 16, cpu: 24, gpu: g.util ?? 95,
                         gpuMemMB: g.memMB ?? 4558, chip: t.chip ?? 88, battery: t.battery ?? 35,
                         ramUsedMB: m.used ?? 14043, ramTotalMB: m.total, thermal: ProcessInfo.processInfo.thermalState))
        let r = ImageRenderer(content: OverlayView(model: model).padding(16).background(Color(red: 0.42, green: 0.55, blue: 0.62)))
        r.scale = 2
        if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
        NSApp.terminate(nil)
    }
}
