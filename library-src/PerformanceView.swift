import SwiftUI
import AppKit
import Charts
import Combine

let perfrecPath = cfg.tool("perfrec.py")
let perfActiveMarker = cfg.perf + "/.recording.json"
let perfSeries = Color(red: 0x33 / 255, green: 0x8c / 255, blue: 0xed / 255)
let thermalNames = ["Nominal", "Moderate", "Heavy", "Trapping", "Sleeping"]

func perfrec(_ args: String...) -> ProcResult {
    runProcess("/usr/bin/python3", ["-I", perfrecPath] + args)
}

func activeRecordingAppID() -> String? {
    guard let d = FileManager.default.contents(atPath: perfActiveMarker),
          let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
          let pid = (o["pid"] as? NSNumber)?.int32Value, kill(pid, 0) == 0 else { return nil }
    return o["appid"] as? String
}

struct PerfSession: Identifiable, Equatable {
    let id: String
    let start: Date
    let duration: Double?
    let status: String
    let avgFps: Double?
    let lowFps: Double?
    let fpsCap: String?

    var isRecording: Bool { status == "recording" || status == "finalizing" }
}

struct PerfPoint: Identifiable {
    let t: Double
    let v: Double
    var segment = 0
    var id: Double { t }
}

func segmented(_ pts: [PerfPoint], gap: Double = 2.5) -> [PerfPoint] {
    var out: [PerfPoint] = []
    var seg = 0
    for (i, p) in pts.enumerated() {
        if i > 0 && p.t - pts[i - 1].t > gap { seg += 1 }
        out.append(PerfPoint(t: p.t, v: p.v, segment: seg))
    }
    return out
}

struct PerfDetail {
    var fps: [PerfPoint] = []
    var slowest: [PerfPoint] = []
    var gpu: [PerfPoint] = []
    var cpu: [PerfPoint] = []
    var thermal: [PerfPoint] = []
    var summary: [String: Any] = [:]
    var duration: Double = 0
    var env: [String: String] = [:]

    func num(_ k: String) -> Double? { (summary[k] as? NSNumber)?.doubleValue }
    func off(_ k: String) -> Double? { ((summary["offScreen"] as? [String: Any])?[k] as? NSNumber)?.doubleValue }
}

private func dbl(_ any: Any?) -> Double? { (any as? NSNumber)?.doubleValue }

@MainActor
final class PerfStore: ObservableObject {
    @Published var appid: String?
    @Published var sessions: [PerfSession] = []
    @Published var selected: String?
    @Published var detail: PerfDetail?
    @Published var loaded = false
    private var loading = false

    func load(appid: String?) {
        if appid != self.appid { self.appid = appid; sessions = []; selected = nil; detail = nil; loaded = false }
        guard let appid, !loading else { return }
        loading = true
        Task.detached(priority: .utility) {
            let r = perfrec("list", appid)
            let list = PerfStore.parseList(r.out)
            await self.applyList(list)
        }
    }

    nonisolated static func parseList(_ json: String) -> [PerfSession] {
        guard let arr = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else { return [] }
        return arr.compactMap { o in
            guard let dir = o["dir"] as? String, let meta = o["meta"] as? [String: Any],
                  let startEpoch = dbl(meta["startEpoch"]) else { return nil }
            let sum = o["summary"] as? [String: Any]
            let end = dbl(meta["endEpoch"])
            return PerfSession(id: dir, start: Date(timeIntervalSince1970: startEpoch),
                               duration: end.map { $0 - startEpoch },
                               status: meta["status"] as? String ?? "?",
                               avgFps: dbl(sum?["avgFps"]), lowFps: dbl(sum?["onePercentLowFps"]),
                               fpsCap: sum?["fpsCap"] as? String)
        }
    }

    private func applyList(_ list: [PerfSession]) {
        loading = false
        loaded = true
        let changed = list != sessions
        if changed { sessions = list }
        if selected == nil || !list.contains(where: { $0.id == selected }) { selected = list.first?.id }
        if changed || list.first(where: { $0.id == selected })?.isRecording == true { loadDetail() }
    }

    func loadDetail() {
        guard let dir = selected else { detail = nil; return }
        Task.detached(priority: .utility) {
            let r = perfrec("show", dir)
            let d = PerfStore.parseDetail(r.out)
            await self.applyDetail(dir, d)
        }
    }

    private func applyDetail(_ dir: String, _ d: PerfDetail?) {
        if dir == selected { detail = d }
    }

    nonisolated static func parseDetail(_ json: String) -> PerfDetail? {
        guard let o = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        var d = PerfDetail()
        let meta = o["meta"] as? [String: Any] ?? [:]
        d.summary = o["summary"] as? [String: Any] ?? [:]
        d.env = meta["env"] as? [String: String] ?? [:]
        for f in o["frames"] as? [[String: Any]] ?? [] {
            guard let t = dbl(f["t"]), (dbl(f["ft_n"]) ?? 0) > 0 else { continue }
            if let v = dbl(f["fps"]) { d.fps.append(PerfPoint(t: t, v: v)) }
            if let v = dbl(f["ft_max"]) { d.slowest.append(PerfPoint(t: t, v: v)) }
        }
        d.fps = segmented(d.fps)
        d.slowest = segmented(d.slowest)
        for s in o["samples"] as? [[String: Any]] ?? [] {
            guard let t = dbl(s["t"]), (dbl(s["procs"]) ?? 0) > 0 else { continue }
            if let v = dbl(s["gpu"]) { d.gpu.append(PerfPoint(t: t, v: v)) }
            if let v = dbl(s["cpu"]) { d.cpu.append(PerfPoint(t: t, v: v)) }
            if let v = dbl(s["thermal"]) { d.thermal.append(PerfPoint(t: t, v: v)) }
        }
        let lastT = [d.fps.last?.t, d.gpu.last?.t, d.cpu.last?.t].compactMap { $0 }.max() ?? 0
        if let s = dbl(meta["startEpoch"]) {
            d.duration = max(lastT, (dbl(meta["endEpoch"]) ?? Date().timeIntervalSince1970) - s)
        } else { d.duration = lastT }
        return d
    }

    func moveToTrash(_ id: String) {
        try? FileManager.default.trashItem(at: URL(fileURLWithPath: id), resultingItemURL: nil)
        if selected == id { selected = nil; detail = nil }
        load(appid: appid)
    }
}

final class HoverTime: ObservableObject { @Published var t: Double? }

func clock(_ seconds: Double) -> String {
    let s = Int(seconds.rounded())
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                     : String(format: "%d:%02d", s / 60, s % 60)
}

func longDuration(_ seconds: Double) -> String {
    let s = Int(seconds.rounded())
    if s < 60 { return "\(s) s" }
    if s < 3600 { return "\(s / 60) min \(s % 60) s" }
    return "\(s / 3600) h \(s / 60 % 60) min"
}

let sessionDateFormat: DateFormatter = {
    let f = DateFormatter()
    f.dateStyle = .medium
    f.timeStyle = .short
    f.doesRelativeDateFormatting = true
    return f
}()

struct PerformanceWindow: View {
    @EnvironmentObject var lib: Library
    @StateObject private var store = PerfStore()
    @StateObject private var hover = HoverTime()
    @StateObject private var showTable = Flag()
    let tick = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    private var game: Game? { lib.featured }

    var body: some View {
        NavigationSplitView {
            List(selection: $store.selected) {
                ForEach(store.sessions) { s in
                    SessionRow(session: s).tag(s.id)
                        .contextMenu {
                            Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: s.id) }
                            Button("Move to Trash") { store.moveToTrash(s.id) }.disabled(s.isRecording)
                        }
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
            .overlay {
                if store.loaded && store.sessions.isEmpty {
                    Text("No recordings yet").foregroundStyle(.secondary)
                }
            }
        } detail: {
            detail
        }
        .navigationTitle(game.map { "\($0.name) Performance" } ?? "Performance")
        .frame(minWidth: 820, minHeight: 560)
        .onAppear { store.load(appid: game?.id) }
        .onChange(of: game?.id) { _, id in store.load(appid: id) }
        .onChange(of: store.selected) { _, _ in hover.t = nil; store.loadDetail() }
        .onReceive(tick) { _ in store.load(appid: game?.id) }
    }

    @ViewBuilder private var detail: some View {
        if let s = store.sessions.first(where: { $0.id == store.selected }) {
            if let d = store.detail {
                SessionDetail(session: s, detail: d, hover: hover, showTable: showTable)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if store.loaded {
            VStack(spacing: 8) {
                Text("No performance recordings").font(.title3.weight(.semibold))
                Text("Choose Play and Record Performance from the … menu next to Play.\nRecording is off unless you start it, and stops when the game quits.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct SessionRow: View {
    let session: PerfSession
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if session.isRecording { Circle().fill(Color.red).frame(width: 7, height: 7) }
                Text(sessionDateFormat.string(from: session.start)).fontWeight(.medium)
            }
            Text(subtitle).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.vertical, 3)
    }
    private var subtitle: String {
        if session.status == "recording" { return "Recording…" }
        if session.status == "finalizing" { return "Reading frame data…" }
        if session.status == "no-game" { return "Game didn't start" }
        var parts: [String] = []
        if let d = session.duration { parts.append(longDuration(d)) }
        if let a = session.avgFps { parts.append(String(format: "%.0f fps avg", a)) }
        if let l = session.lowFps { parts.append(String(format: "1%% low %.0f", l)) }
        return parts.joined(separator: " · ")
    }
}

struct SessionDetail: View {
    let session: PerfSession
    let detail: PerfDetail
    @ObservedObject var hover: HoverTime
    @ObservedObject var showTable: Flag

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                tiles
                if session.status == "recording" {
                    Text("Frame rate and frame times appear when the game quits. CPU, GPU and thermal update live.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Picker("View", selection: $showTable.on) {
                    Text("Charts").tag(false)
                    Text("Table").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                if showTable.on {
                    SessionTable(detail: detail)
                } else {
                    charts
                }
                footnote
            }
            .padding(24)
        }
        .scrollIndicators(.automatic)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(sessionDateFormat.string(from: session.start)).font(.title2.weight(.semibold))
            let cap = detail.env["D3DM_MAX_FPS"].flatMap { $0.isEmpty ? nil : "\($0) fps cap" } ?? "No fps cap"
            let mtl = ["1": "Metal 4", "0": "Metal 3"][detail.env["D3DM_MTL4"] ?? ""] ?? "Metal: automatic"
            let dxr = detail.env["D3DM_SUPPORT_DXR"] == "1" ? "DXR on" : "DXR off"
            Text([longDuration(detail.duration), cap, mtl, dxr].joined(separator: "  ·  "))
                .foregroundStyle(.secondary)
            if let on = detail.num("onScreenSeconds"), let off = detail.num("offScreenSeconds") {
                let sw = detail.num("transitionSeconds") ?? 0
                let switching: String = sw >= 1 ? ", switching apps \(longDuration(sw))" : ""
                let onLine: String = "On screen \(longDuration(on)), not on screen \(longDuration(off))" + switching + ". The figures below cover on-screen time only."
                Text(onLine)
                    .font(.callout).foregroundStyle(.secondary)
                if off >= 5, let rf = detail.off("renderedFps") {
                    let cpu: String = detail.off("avgCpu").map { String(format: ", used %.2f cores", $0 / 100) } ?? ""
                    let gpu: String = detail.off("avgGpu").map { String(format: " and kept the GPU %.0f%% busy", $0) } ?? ""
                    let rendered: String = "While not on screen it still rendered \(String(format: "%.0f", rf)) fps"
                    Text(rendered + cpu + gpu + ". That time is left out of every figure below.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var tiles: some View {
        let th = detail.num("maxThermal").map { Int($0) }
        return HStack(spacing: 12) {
            StatTile(label: "Average", value: detail.num("avgFps").map { String(format: "%.1f", $0) }, unit: "fps")
            StatTile(label: "1% low", value: detail.num("onePercentLowFps").map { String(format: "%.1f", $0) }, unit: "fps")
            StatTile(label: "Frame time", value: detail.num("avgFrameTimeMs").map { String(format: "%.1f", $0) }, unit: "ms",
                     detail: frameTimeDetail)
            StatTile(label: "GPU busy", value: (detail.num("avgGpu") ?? avg(detail.gpu)).map { String(format: "%.0f", $0) }, unit: "%")
            StatTile(label: "Game CPU", value: (detail.num("avgCpu") ?? avg(detail.cpu)).map { String(format: "%.2f", $0 / 100) }, unit: "cores")
            ThermalTile(level: th ?? detail.thermal.map { Int($0.v) }.max(),
                        seconds: detail.thermal.filter { $0.v > 0 }.count)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var frameTimeDetail: String? {
        let p99 = detail.num("p99FrameTimeMs").map { String(format: "p99 %.1f ms", $0) }
        let sd = detail.num("frameTimeStdDevMs").map { String(format: "spread ±%.1f ms", $0) }
        let parts = [p99, sd].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private func avg(_ p: [PerfPoint]) -> Double? { p.isEmpty ? nil : p.map(\.v).reduce(0, +) / Double(p.count) }

    private var charts: some View {
        VStack(alignment: .leading, spacing: 26) {
            MetricChart(title: "Frame rate", unit: "fps", points: detail.fps, duration: detail.duration, hover: hover,
                        rules: [detail.num("avgFps").map { ("Average", $0) }, detail.num("onePercentLowFps").map { ("1% low", $0) }].compactMap { $0 },
                        format: "%.0f", emptyText: session.status == "recording" ? "Available when the game quits" : "No frame data")
            MetricChart(title: "Slowest frame each second", unit: "ms", points: detail.slowest, duration: detail.duration, hover: hover,
                        rules: [], format: "%.1f", emptyText: session.status == "recording" ? "Available when the game quits" : "No frame data")
            MetricChart(title: "GPU busy", unit: "%", points: detail.gpu, duration: detail.duration, hover: hover,
                        rules: [], format: "%.0f", yMax: 100, emptyText: "No samples")
            MetricChart(title: "Game CPU", unit: "% of one core", points: detail.cpu, duration: detail.duration, hover: hover,
                        rules: [], format: "%.0f", emptyText: "No samples")
        }
    }

    private var footnote: some View {
        Text("A second counts as on screen when at least 95% of the frames rendered in it were shown; seconds spent switching apps count as neither. "
             + "Frame rate is frames shown on screen, from macOS's Metal performance trace; gaps in the charts are times the game wasn't on screen. "
             + "1% low and p99 come from the slowest 1% of shown frames, estimated from per-second frame-interval statistics; spread is the standard deviation of frame times. "
             + "GPU: device utilization. CPU: all of the game's processes (100% = one core). The charts show the whole session.")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct StatTile: View {
    let label: String
    let value: String?
    let unit: String
    var detail: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value ?? "—").font(.system(size: 22, weight: .semibold)).monospacedDigit()
                if value != nil { Text(unit).font(.caption).foregroundStyle(.secondary) }
            }
            if let d = detail { Text(d).font(.caption2).foregroundStyle(.secondary).monospacedDigit().lineLimit(2) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.05)))
    }
}

struct ThermalTile: View {
    let level: Int?
    let seconds: Int
    var body: some View {
        let l = level ?? -1
        let (icon, color): (String, Color) = l <= 0 ? ("checkmark.circle.fill", Color(red: 0.04, green: 0.67, blue: 0.14))
            : l == 1 ? ("exclamationmark.triangle.fill", Color(red: 0.98, green: 0.70, blue: 0.08))
            : l == 2 ? ("exclamationmark.triangle.fill", Color(red: 0.95, green: 0.54, blue: 0.35))
            : ("flame.fill", Color(red: 0.86, green: 0.24, blue: 0.24))
        VStack(alignment: .leading, spacing: 4) {
            Text("Thermal").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                if level != nil { Image(systemName: icon).foregroundStyle(color) }
                Text(level.map { thermalNames[min(max($0, 0), thermalNames.count - 1)] } ?? "—")
                    .font(.system(size: 17, weight: .semibold))
            }
            .frame(height: 26)
            if l > 0 { Text("\(seconds) s above nominal").font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.05)))
    }
}

struct MetricChart: View {
    let title: String
    let unit: String
    let points: [PerfPoint]
    let duration: Double
    @ObservedObject var hover: HoverTime
    var rules: [(String, Double)] = []
    var format = "%.0f"
    var yMax: Double? = nil
    var emptyText = "No data"

    private var nearest: PerfPoint? {
        guard let t = hover.t, !points.isEmpty else { return nil }
        let p = points.min { abs($0.t - t) < abs($1.t - t) }!
        return abs(p.t - t) <= 3 ? p : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Text(unit).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let p = nearest {
                    Text("\(clock(p.t))   \(String(format: format, p.v)) \(unit == "%" ? "%" : unit == "% of one core" ? "%" : unit)")
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if points.isEmpty {
                Text(emptyText).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.03)))
            } else {
                chart.frame(height: 130)
            }
        }
    }

    private var chart: some View {
        Chart {
            ForEach(points) { p in
                LineMark(x: .value("Time", p.t), y: .value(title, p.v), series: .value("Segment", p.segment))
                    .foregroundStyle(perfSeries)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            ForEach(rules, id: \.0) { r in
                RuleMark(y: .value(r.0, r.1))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .annotation(position: .top, alignment: .trailing, spacing: 2) {
                        Text("\(r.0) \(String(format: format, r.1))").font(.caption2).foregroundStyle(.secondary)
                    }
            }
            if let p = nearest {
                RuleMark(x: .value("Time", p.t)).foregroundStyle(Color.white.opacity(0.25)).lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(x: .value("Time", p.t), y: .value(title, p.v))
                    .foregroundStyle(perfSeries).symbolSize(70)
            }
        }
        .chartXScale(domain: 0...max(duration, 1))
        .chartYScale(domain: 0...(yMax ?? max((points.map(\.v).max() ?? 1) * 1.1, (rules.map(\.1).max() ?? 0) * 1.1, 1)))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 6)) { v in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.06))
                AxisValueLabel { if let s = v.as(Double.self) { Text(clock(s)) } }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.06))
                AxisValueLabel()
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let loc):
                            guard let frame = proxy.plotFrame else { return }
                            let x = loc.x - geo[frame].origin.x
                            hover.t = proxy.value(atX: x, as: Double.self)
                        case .ended:
                            hover.t = nil
                        }
                    }
            }
        }
    }
}

struct PerfRow: Identifiable {
    let t: Double
    var fps: Double?, slowest: Double?, gpu: Double?, cpu: Double?, thermal: Double?
    var id: Double { t }
}

struct SessionTable: View {
    let detail: PerfDetail
    private var rows: [PerfRow] {
        var byT: [Int: PerfRow] = [:]
        func put(_ pts: [PerfPoint], _ kp: WritableKeyPath<PerfRow, Double?>) {
            for p in pts { let k = Int(p.t.rounded()); var r = byT[k] ?? PerfRow(t: Double(k)); r[keyPath: kp] = p.v; byT[k] = r }
        }
        put(detail.fps, \.fps); put(detail.slowest, \.slowest); put(detail.gpu, \.gpu)
        put(detail.cpu, \.cpu); put(detail.thermal, \.thermal)
        return byT.values.sorted { $0.t < $1.t }
    }
    private func f(_ v: Double?, _ fmt: String) -> String { v.map { String(format: fmt, $0) } ?? "" }

    var body: some View {
        Table(rows) {
            TableColumn("Time") { Text(clock($0.t)).monospacedDigit() }
            TableColumn("Frame rate (fps)") { Text(f($0.fps, "%.1f")).monospacedDigit() }
            TableColumn("Slowest frame (ms)") { Text(f($0.slowest, "%.1f")).monospacedDigit() }
            TableColumn("GPU busy (%)") { Text(f($0.gpu, "%.0f")).monospacedDigit() }
            TableColumn("Game CPU (%)") { Text(f($0.cpu, "%.0f")).monospacedDigit() }
            TableColumn("Thermal") { r in Text(r.thermal.map { thermalNames[min(Int($0), thermalNames.count - 1)] } ?? "") }
        }
        .frame(minHeight: 420)
    }
}
