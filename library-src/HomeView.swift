import SwiftUI

enum Page: String, Hashable, Identifiable {
    case search, home, store, downloads, recent, steam, epic
    case performance, sessions, saves, storage, snapshots, engine, controller

    var id: String { rawValue }
    var title: String {
        switch self {
        case .search: return "Search"
        case .home: return "Home"
        case .store: return "Get Games"
        case .downloads: return "Downloads"
        case .recent: return "Recently Played"
        case .steam: return "Steam"
        case .epic: return "Epic Games"
        case .performance: return "Performance"
        case .sessions: return "Play Sessions"
        case .saves: return "Save Backups"
        case .storage: return "Storage"
        case .snapshots: return "Snapshots"
        case .engine: return "Wine Engine"
        case .controller: return "Controller"
        }
    }
    var icon: String {
        switch self {
        case .search: return "magnifyingglass"
        case .home: return "house"
        case .store: return "bag"
        case .downloads: return "arrow.down.circle"
        case .recent: return "clock"
        case .steam: return "gamecontroller"
        case .epic: return "square.stack.3d.up"
        case .performance: return "gauge.with.needle"
        case .sessions: return "chart.bar"
        case .saves: return "externaldrive.badge.timemachine"
        case .storage: return "internaldrive"
        case .snapshots: return "camera.viewfinder"
        case .engine: return "cpu"
        case .controller: return "gamecontroller.fill"
        }
    }
}

@MainActor
final class Nav: ObservableObject {
    @Published var page: Page? = Page(rawValue: ProcessInfo.processInfo.environment["GL_PAGE"] ?? "") ?? .home
    @Published var search = ProcessInfo.processInfo.environment["GL_SEARCH"] ?? ""
    @Published var filter = "All"
}

@MainActor
final class FullScreenWatch: ObservableObject {
    @Published var on = false
    private var observers: [NSObjectProtocol] = []

    init() {
        for (name, value) in [(NSWindow.willEnterFullScreenNotification, true), (NSWindow.willExitFullScreenNotification, false)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.on = value }
            })
        }
    }
}

@MainActor
final class HeroStats: ObservableObject {
    @Published var fps: [String: Double] = [:]
    private var loading: Set<String> = []

    func load(_ id: String) {
        guard fps[id] == nil, !loading.contains(id) else { return }
        loading.insert(id)
        Task.detached(priority: .utility) {
            let (s, _) = pyJSON("sessionctl.py", ["list", id])
            let avgs = (s?["sessions"] as? [[String: Any]] ?? []).compactMap { num(($0["fps"] as? [String: Any])?["avg"]) }
            await MainActor.run {
                self.loading.remove(id)
                if !avgs.isEmpty { self.fps[id] = avgs.reduce(0, +) / Double(avgs.count) }
            }
        }
    }
}

struct GameStatus {
    let text: String
    let icon: String
    let color: Color

    @MainActor static func of(_ g: Game, _ lib: Library) -> GameStatus {
        if !g.isReady { return GameStatus(text: g.notReadyText, icon: "arrow.down.circle", color: .secondary) }
        if lib.isBlocked(g) { return GameStatus(text: "Won't Run", icon: "xmark.octagon.fill", color: .red) }
        if lib.runStats[g.id]?.worked == true { return GameStatus(text: "Works", icon: "checkmark.circle.fill", color: .green) }
        return GameStatus(text: "Not Checked", icon: "circle.dashed", color: .secondary)
    }
}

extension View {
    @ViewBuilder func glassCapsule() -> some View {
        if #available(macOS 26.0, *) { self.glassEffect(.regular, in: Capsule()) }
        else { self.background(Capsule().fill(.black.opacity(0.55))) }
    }
    @ViewBuilder func glassField() -> some View {
        if #available(macOS 26.0, *) { self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
        else { self.background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary)) }
    }
    @ViewBuilder func glassCircle() -> some View {
        if #available(macOS 26.0, *) { self.glassEffect(.regular.interactive(), in: Circle()) }
        else { self.background(Circle().fill(.black.opacity(0.45))) }
    }
    @ViewBuilder func prominentGlassButton() -> some View {
        if #available(macOS 26.0, *) { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.borderedProminent) }
    }
    @ViewBuilder func glassButton() -> some View {
        if #available(macOS 26.0, *) { self.buttonStyle(.glass) } else { self.buttonStyle(.bordered) }
    }
    @ViewBuilder func extendsUnderSidebar() -> some View {
        if #available(macOS 26.0, *) { self.backgroundExtensionEffect() } else { self }
    }
    @ViewBuilder func clearWindowToolbar() -> some View {
        if #available(macOS 15.0, *) { self.toolbarBackgroundVisibility(.hidden, for: .windowToolbar) } else { self }
    }
    @ViewBuilder func softTopEdge() -> some View {
        if #available(macOS 26.0, *) { self.scrollEdgeEffectStyle(.soft, for: .top) } else { self }
    }
}

struct StatusBadge: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .glassCapsule()
    }
}

struct GameMenuItems: View {
    let game: Game
    @EnvironmentObject var lib: Library
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Game Settings…") { lib.settingsGame = game }
        Divider()
        Button("Play and Record Performance") { lib.play(game, record: true) }.disabled(!lib.canPlay(game))
        Button("Performance History…") { lib.selectedID = game.id; openWindow(id: "performance") }
        Button("Play Sessions…") { lib.selectedID = game.id; openWindow(id: "sessions") }
        Button("Save Backups…") { lib.selectedID = game.id; openWindow(id: "saves") }
        Divider()
        Button("Add Launcher to Desktop") { lib.makeLauncher(game) }
        Button("Show Game Files in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: game.installPath) }
        if game.isEpic {
            Button("Manage in Epic Games…") { lib.showEpic = true }
        } else {
            Button("Open Store Page") { NSWorkspace.shared.open(URL(string: "https://store.steampowered.com/app/\(game.id)/")!) }
        }
        Divider()
        Button("Show Launcher Log") { NSWorkspace.shared.open(URL(fileURLWithPath: launcherLog)) }
    }
}

struct HeroActions: View {
    let game: Game
    @EnvironmentObject var lib: Library

    var body: some View {
        HStack(spacing: 12) {
            primary
            Button { lib.settingsGame = game } label: { circleIcon("slider.horizontal.3") }
                .glassButton().buttonBorderShape(.circle).help("Game Settings")
            Menu { GameMenuItems(game: game) } label: { circleIcon("ellipsis").padding(5).glassCircle() }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("More")
        }
        .animation(.easeInOut(duration: 0.15), value: lib.phase(game))
    }

    @ViewBuilder var primary: some View {
        if !game.isReady {
            if game.isEpic {
                Button { lib.showEpic = true } label: { StatusBadge(text: game.notReadyText) }.buttonStyle(.plain)
            } else {
                StatusBadge(text: game.notReadyText)
            }
        } else if lib.isBlocked(game) && lib.phase(game) != .running {
            StatusBadge(text: "Won't run on Mac").help(lib.verdicts[game.id]?.reason ?? "")
        } else {
            switch lib.phase(game) {
            case .running:
                HStack(spacing: 8) { StatusDot(); Text(lib.recordingAppID == game.id ? "Playing · Recording" : "Playing") }
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 9).glassCapsule()
            case .startingSteam, .launching:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(lib.phase(game) == .launching ? "Launching…" : game.isEpic ? "Starting…" : "Starting Steam…")
                }
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 9).glassCapsule()
            case .failed:
                playButton("Try Again", icon: "arrow.clockwise")
            case nil:
                playButton("Play", icon: "play.fill")
            }
        }
    }

    func circleIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 17, weight: .medium)).foregroundStyle(.white).frame(width: 34, height: 34)
    }

    func playButton(_ title: String, icon: String) -> some View {
        Button { lib.play(game) } label: {
            Label(title, systemImage: icon).font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.black).padding(.horizontal, 20).padding(.vertical, 5)
        }
        .prominentGlassButton().tint(.white).controlSize(.large)
        .keyboardShortcut(.defaultAction)
    }
}

struct HomeHero: View {
    let game: Game
    let carousel: [Game]
    let detail: String?
    @EnvironmentObject var lib: Library

    var index: Int? { carousel.firstIndex { $0.id == game.id } }

    func step(_ d: Int) {
        guard !carousel.isEmpty else { return }
        let i = ((index ?? 0) + d + carousel.count) % carousel.count
        withAnimation(.easeInOut(duration: 0.25)) { lib.selectedID = carousel[i].id }
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black
                .overlay {
                    if let img = ImageCache.shared.image(game.heroPath ?? game.headerPath) {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                    }
                }
                .clipped()
                .extendsUnderSidebar()
            LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .leading, endPoint: UnitPoint(x: 0.6, y: 0.5))
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 14) {
                StatusBadge(text: GameStatus.of(game, lib).text)
                if let logo = ImageCache.shared.image(game.logoPath) {
                    Image(nsImage: logo).resizable().aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 360, maxHeight: 130, alignment: .bottomLeading)
                } else {
                    Text(game.name).font(.system(size: 42, weight: .heavy)).foregroundStyle(.white)
                }
                Text([game.isEpic ? "Epic Games" : "Steam", game.playtimeText, game.lastPlayedText].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                if let detail {
                    Text(detail).font(.system(size: 14)).foregroundStyle(.white.opacity(0.75)).lineLimit(2)
                        .frame(maxWidth: 460, alignment: .leading)
                }
                HeroActions(game: game).padding(.top, 4)
            }
            .padding(.leading, 48).padding(.bottom, 46)
            if carousel.count > 1 {
                HStack(spacing: 8) {
                    ForEach(carousel) { g in
                        Circle().fill(.white.opacity(g.id == game.id ? 1 : 0.4)).frame(width: 7, height: 7)
                            .onTapGesture { withAnimation(.easeInOut(duration: 0.25)) { lib.selectedID = g.id } }
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 7).glassCapsule()
                .frame(maxWidth: .infinity).padding(.bottom, 18)
            }
        }
        .frame(height: 540)
        .overlay(alignment: .leading) { if carousel.count > 1 { chevron("chevron.left") { step(-1) }.padding(.leading, 14) } }
        .overlay(alignment: .trailing) { if carousel.count > 1 { chevron("chevron.right") { step(1) }.padding(.trailing, 14) } }
        .id(game.id)
        .transition(.opacity)
    }

    func chevron(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 22, weight: .medium)).frame(width: 30, height: 60).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.white.opacity(0.85))
    }
}

struct ShelfCard: View {
    let game: Game
    @EnvironmentObject var lib: Library

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.black
                .overlay {
                    if let img = ImageCache.shared.image(game.headerPath ?? game.heroPath) {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                    }
                }
                .frame(width: 320, height: 180).clipped()
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(alignment: .topLeading) { StatusBadge(text: GameStatus.of(game, lib).text).padding(12) }
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: lib.featured?.id == game.id ? 3 : 0))
            Text(game.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            Text([game.playtimeText, game.sizeText].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: 320)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { lib.play(game) }
        .onTapGesture { withAnimation(.easeInOut(duration: 0.25)) { lib.selectedID = game.id } }
        .contextMenu {
            Button("Play") { lib.play(game) }.disabled(!lib.canPlay(game))
            Divider()
            GameMenuItems(game: game)
        }
    }
}

struct CoverTile: View {
    let game: Game
    var select: () -> Void = {}
    @EnvironmentObject var lib: Library

    var body: some View {
        let s = GameStatus.of(game, lib)
        VStack(alignment: .leading, spacing: 7) {
            Color.black
                .overlay {
                    if let img = ImageCache.shared.image(game.coverPath ?? game.headerPath) {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                    }
                }
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if lib.phase(game) == .running { StatusBadge(text: "Playing").padding(8) }
                }
            Text(game.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
            HStack(spacing: 4) {
                Image(systemName: s.icon).foregroundStyle(s.color)
                Text(s.text).foregroundStyle(.secondary)
            }
            .font(.system(size: 11))
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { lib.play(game) }
        .onTapGesture { lib.selectedID = game.id; select() }
        .contextMenu {
            Button("Play") { lib.play(game) }.disabled(!lib.canPlay(game))
            Divider()
            GameMenuItems(game: game)
        }
    }
}

struct ShelfHeader: View {
    let title: String
    var body: some View {
        Text(title).font(.system(size: 22, weight: .bold))
    }
}

struct HomePage: View {
    @EnvironmentObject var lib: Library
    @StateObject private var stats = HeroStats()

    var recent: [Game] { lib.games.sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) } }

    func detail(_ g: Game) -> String? {
        var parts: [String] = []
        if let f = stats.fps[g.id] { parts.append("Your sessions averaged \(Int(f.rounded())) fps.") }
        if let t = lib.runStats[g.id]?.text { parts.append("Game Library \(t).") }
        if lib.isBlocked(g), let r = lib.verdicts[g.id]?.reason { parts = [r] }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let g = lib.featured {
                    HomeHero(game: g, carousel: Array(recent.prefix(6)), detail: detail(g))
                        .onAppear { stats.load(g.id) }
                        .onChange(of: g.id) { _, id in stats.load(id) }
                    VStack(alignment: .leading, spacing: 30) {
                        VStack(alignment: .leading, spacing: 14) {
                            ShelfHeader(title: "Continue Playing")
                            ScrollView(.horizontal) {
                                HStack(alignment: .top, spacing: 20) { ForEach(recent) { ShelfCard(game: $0) } }
                                    .padding(.vertical, 2)
                            }
                            .scrollIndicators(.never)
                        }
                        VStack(alignment: .leading, spacing: 14) {
                            ShelfHeader(title: "Your Library")
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 180), spacing: 20)], alignment: .leading, spacing: 24) {
                                ForEach(lib.games.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
                                    CoverTile(game: $0)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 48).padding(.top, 28).padding(.bottom, 44)
                } else {
                    EmptyLibrary().padding(.top, 160)
                }
            }
        }
        .defaultScrollAnchor(.top)
        .ignoresSafeArea(edges: .top)
        .softTopEdge()
        .animation(.easeInOut(duration: 0.25), value: lib.featured?.id)
    }
}

struct EmptyLibrary: View {
    @EnvironmentObject var lib: Library
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "gamecontroller").font(.system(size: 52)).foregroundStyle(.secondary)
            Text("No games installed yet").font(.title2.bold())
            Text("Install a game from Steam or Epic Games, and it will show up here.").foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("Open Steam") { lib.openSteam() }.prominentGlassButton().controlSize(.large)
                Button("Epic Games…") { lib.showEpic = true }.glassButton().controlSize(.large)
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
    }
}

struct GridPage: View {
    let title: String
    let games: [Game]
    let empty: String
    var showSearch = false
    @ObservedObject var nav: Nav
    @EnvironmentObject var lib: Library

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(title).font(.system(size: 28, weight: .bold))
                if showSearch {
                    TextField("Games in your library", text: $nav.search)
                        .textFieldStyle(.roundedBorder).controlSize(.large).frame(maxWidth: 420)
                }
                if games.isEmpty {
                    Text(empty).foregroundStyle(.secondary).padding(.top, 20)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 180), spacing: 20)], alignment: .leading, spacing: 24) {
                        ForEach(games) { g in CoverTile(game: g) { nav.page = .home } }
                    }
                }
            }
            .padding(.horizontal, 40).padding(.top, 28).padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct SearchPage: View {
    @ObservedObject var nav: Nav
    @EnvironmentObject var lib: Library
    static let filters = ["All", "Works", "Not Checked", "Won't Run"]

    func matches(_ g: Game) -> Bool {
        let q = nav.search.trimmingCharacters(in: .whitespaces)
        if nav.filter != "All" && GameStatus.of(g, lib).text != nav.filter { return false }
        if q.isEmpty { return true }
        return g.name.localizedCaseInsensitiveContains(q) || (g.isEpic ? "Epic Games" : "Steam").localizedCaseInsensitiveContains(q)
    }

    var results: [Game] {
        lib.games.filter(matches).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        let found = results
        let query = nav.search.trimmingCharacters(in: .whitespaces)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Search").font(.system(size: 30, weight: .bold))
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .medium)).foregroundStyle(.secondary)
                    TextField("Games, Steam, Epic Games", text: $nav.search)
                        .textFieldStyle(.plain).font(.system(size: 18))
                        .onSubmit { if found.count == 1 { lib.selectedID = found[0].id; nav.page = .home } }
                    if !nav.search.isEmpty {
                        Button { nav.search = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 16)) }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Clear")
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
                .frame(width: 600)
                .glassField()
                HStack(spacing: 16) {
                    Picker("Show", selection: $nav.filter) { ForEach(Self.filters, id: \.self) { Text($0) } }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Text("\(found.count) \(found.count == 1 ? "game" : "games")").foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 44).padding(.top, 30).padding(.bottom, 18)
            if found.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 40)).foregroundStyle(.tertiary)
                    Text(query.isEmpty ? "No games here" : "No games match \u{201C}\(query)\u{201D}").font(.title3.weight(.semibold))
                    Text("Only installed games are searched. Games on your account that aren't installed are in Downloads.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(width: 380)
                    Button("Open Downloads") { nav.page = .downloads }.glassButton().controlSize(.large).padding(.top, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 180), spacing: 20)], alignment: .leading, spacing: 24) {
                        ForEach(found) { g in CoverTile(game: g) { nav.page = .home } }
                    }
                    .padding(.horizontal, 44).padding(.top, 6).padding(.bottom, 40)
                }
                .defaultScrollAnchor(.top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct DownloadRow: View {
    let game: Game
    @EnvironmentObject var lib: Library

    var sizeText: String? {
        guard game.bytesToDownload > 0 else { return nil }
        let f = ByteCountFormatter()
        return "\(f.string(fromByteCount: game.bytesDownloaded)) of \(f.string(fromByteCount: game.bytesToDownload))"
    }

    var body: some View {
        HStack(spacing: 16) {
            Color.black
                .overlay { if let img = ImageCache.shared.image(game.headerPath ?? game.coverPath) { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) } }
                .frame(width: 176, height: 82).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline) {
                    Text(game.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Spacer()
                    if game.bytesToDownload > 0 {
                        Text("\(Int(game.progress * 100))%").font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                if game.bytesToDownload > 0 {
                    ProgressView(value: game.progress).progressViewStyle(.linear)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                Text([game.isEpic ? "Epic Games" : "Steam", game.notReadyText, sizeText].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Button(game.isEpic ? "Manage" : "Open Steam") { if game.isEpic { lib.showEpic = true } else { lib.openSteam() } }
                .glassButton()
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.quaternary.opacity(0.5)))
    }
}

struct OwnedCard: View {
    let item: StoreItem
    @ObservedObject var model: StoreModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.black
                .overlay {
                    AsyncImage(url: URL(string: item.image)) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: {
                        Color.primary.opacity(0.06)
                    }
                }
                .aspectRatio(460.0 / 215.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    VerdictLabel(verdict: item.verdict, note: item.note)
                }
                Spacer(minLength: 4)
                if model.asked.contains(item.id) {
                    Text("Opening Steam…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Download") { model.requestInstall(item) }
                        .glassButton().controlSize(.small)
                        .help(item.verdict == "blocked" ? item.note : "Steam opens its install dialog.")
                }
            }
        }
    }
}

struct ArtImage: View {
    let source: String?

    var body: some View {
        if let img = ImageCache.shared.image(source) {
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
        } else if let src = source, src.hasPrefix("http"), let url = URL(string: src) {
            AsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { Color.primary.opacity(0.06) }
        } else {
            Color.primary.opacity(0.06)
        }
    }
}

@MainActor
final class EpicVerdicts: ObservableObject {
    @Published var byApp: [String: (verdict: String, note: String)] = [:]
    @Published var confirming: EpicGame?

    func load() {
        Task.detached {
            let (j, _) = pyJSON("libraryctl.py", ["epic-verdicts"])
            let games = j?["games"] as? [String: [String: Any]] ?? [:]
            let map = games.mapValues { (verdict: $0["verdict"] as? String ?? "unknown", note: $0["note"] as? String ?? "") }
            await MainActor.run { self.byApp = map }
        }
    }

    func risky(_ g: EpicGame) -> Bool { ["blocked", "warn"].contains(byApp[g.app]?.verdict ?? "") }
}

struct EpicOwnedCard: View {
    let game: EpicGame
    @ObservedObject var epic: EpicStore
    @ObservedObject var verdicts: EpicVerdicts

    var body: some View {
        let p = epic.progress[game.app]
        VStack(alignment: .leading, spacing: 8) {
            Color.black
                .overlay { ArtImage(source: game.hero ?? game.cover) }
                .aspectRatio(460.0 / 215.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .bottomLeading) {
                    if let logo = game.logo, let img = ImageCache.shared.image(logo) {
                        Image(nsImage: img).resizable().scaledToFit().frame(maxWidth: 120, maxHeight: 40).padding(10)
                    }
                }
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(game.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if let s = game.thirdPartyStore {
                        Text("Installs through \(s)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    } else if let v = verdicts.byApp[game.app] {
                        VerdictLabel(verdict: v.verdict, note: v.note)
                    }
                }
                Spacer(minLength: 4)
                if game.thirdPartyStore != nil {
                    Text("Not available").font(.caption).foregroundStyle(.secondary)
                } else if let p, ["paused", "failed"].contains(p.state) {
                    Button("Resume") { epic.install(game) }.glassButton().controlSize(.small)
                } else {
                    Button("Download") { if verdicts.risky(game) { verdicts.confirming = game } else { epic.install(game) } }
                        .glassButton().controlSize(.small)
                        .help(verdicts.byApp[game.app]?.verdict == "blocked" ? verdicts.byApp[game.app]?.note ?? "" : "Downloads from Epic Games into Game Library.")
                }
            }
        }
    }
}

struct EpicDownloadRow: View {
    let game: EpicGame
    let progress: EpicProgress
    @ObservedObject var epic: EpicStore

    var body: some View {
        HStack(spacing: 16) {
            Color.black
                .overlay { ArtImage(source: game.hero ?? game.cover) }
                .frame(width: 176, height: 82).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline) {
                    Text(game.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Spacer()
                    Text("\(Int(progress.percent))%").font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
                }
                ProgressView(value: min(max(progress.percent / 100, 0), 1)).progressViewStyle(.linear)
                Text("Epic Games · " + progress.summary).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Button(progress.state == "queued" ? "Cancel" : "Pause") { epic.pause(game) }.glassButton()
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.quaternary.opacity(0.5)))
    }
}

struct DownloadsPage: View {
    @ObservedObject var nav: Nav
    @EnvironmentObject var lib: Library
    @StateObject private var store = StoreModel()
    @StateObject private var epic = EpicStore()
    @StateObject private var verdicts = EpicVerdicts()

    var body: some View {
        let pending = lib.games.filter { !$0.isReady }
        let owned = store.owned.filter { !$0.installed }
        let epicActive = epic.games.compactMap { g in epic.progress[g.app].flatMap { $0.active ? (g, $0) : nil } }
        let epicOwned = epic.games
            .filter { !$0.installed && !(epic.progress[$0.app]?.active ?? false) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Text("Downloads").font(.system(size: 30, weight: .bold))
                if !pending.isEmpty || !epicActive.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        ShelfTitle(text: "Downloading", count: pending.count + epicActive.count)
                        ForEach(pending) { DownloadRow(game: $0) }
                        ForEach(epicActive, id: \.0.app) { EpicDownloadRow(game: $0.0, progress: $0.1, epic: epic) }
                        Text("Downloads run in Steam or Epic Games; pause or cancel them there.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                ShelfTitle(text: "Ready to Download", count: owned.count + epicOwned.count)
                Text("Games on your accounts that aren't on this Mac. Steam asks before it downloads anything; Epic games download straight into Game Library.")
                    .font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, -16)
                HStack(alignment: .firstTextBaseline) {
                    Text("Epic Games").font(.system(size: 17, weight: .semibold))
                    Spacer()
                    if epic.loadingLibrary { ProgressView().controlSize(.small) }
                    Button("Manage Epic Games…") { lib.showEpic = true }.buttonStyle(.link)
                }
                .padding(.top, 4)
                if !epic.toolInstalled || !epic.signedIn {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(epic.toolInstalled ? "Sign in to Epic Games to see the games on your account." : "Set up Epic Games support to see the games on your account.")
                            .foregroundStyle(.secondary)
                        Button(epic.toolInstalled ? "Sign In…" : "Set Up…") { lib.showEpic = true }.glassButton()
                    }
                } else if epicOwned.isEmpty {
                    Text(epic.loadingLibrary ? "Loading your Epic library…" : "Every Epic game on your account is installed.")
                        .foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 300), spacing: 20)], alignment: .leading, spacing: 22) {
                        ForEach(epicOwned) { EpicOwnedCard(game: $0, epic: epic, verdicts: verdicts) }
                    }
                }
                if let e = epic.libraryError { Text(e).font(.callout).foregroundStyle(.red) }
                if let n = epic.notice { Text(n).font(.callout).foregroundStyle(.secondary) }
                Text("Steam").font(.system(size: 17, weight: .semibold)).padding(.top, 12)
                    if store.loadingOwned && owned.isEmpty {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking up your Steam games…").foregroundStyle(.secondary) }
                            .padding(.top, 6)
                    } else if owned.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(cfg.steamDir.isEmpty ? "Steam isn't set up yet." : "Nothing to download. Sign in to Steam if you expected games here.")
                                .foregroundStyle(.secondary)
                            HStack(spacing: 10) {
                                Button("Open Steam") { lib.openSteam() }.glassButton().disabled(lib.steamStarting != nil)
                                Button("Get Games") { nav.page = .store }.glassButton()
                            }
                        }
                        .padding(.top, 6)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 300), spacing: 20)], alignment: .leading, spacing: 22) {
                            ForEach(owned) { OwnedCard(item: $0, model: store) }
                        }
                        if store.ownedPending > 0 {
                            Button("Show \(store.ownedPending) More") { store.loadOwned() }.glassButton()
                        }
                    }
                    if let e = store.error { Text(e).font(.callout).foregroundStyle(.red) }
            }
            .padding(.horizontal, 44).padding(.top, 30).padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.top)
        .onAppear { store.loadOwned(); epic.start(); verdicts.load() }
        .onDisappear { epic.stop() }
        .alert(verdicts.confirming.map { verdicts.byApp[$0.app]?.verdict == "blocked" ? "Anti-cheat will block \($0.title)" : "\($0.title) has anti-cheat" } ?? "",
               isPresented: Binding(get: { verdicts.confirming != nil }, set: { if !$0 { verdicts.confirming = nil } }),
               presenting: verdicts.confirming) { g in
            Button("Download Anyway") { epic.install(g) }
            Button("Cancel", role: .cancel) {}
        } message: { g in
            Text((verdicts.byApp[g.app]?.note ?? "") + " Game Library will not work around anti-cheat, so this game may not start or play online.")
        }
        .alert(store.confirming.map { $0.verdict == "blocked" ? "Anti-cheat will block \($0.name)" : "\($0.name) has anti-cheat" } ?? "",
               isPresented: Binding(get: { store.confirming != nil }, set: { if !$0 { store.confirming = nil } }),
               presenting: store.confirming) { item in
            Button("Download Anyway") { store.install(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(item.note + (item.verdict == "blocked" ? " Game Library will not work around anti-cheat, so this game may not start or play online." : ""))
        }
    }
}

struct ShelfTitle: View {
    let text: String
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(text).font(.system(size: 22, weight: .bold))
            if count > 0 { Text("\(count)").foregroundStyle(.secondary) }
        }
    }
}

struct SidebarFooter: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var updates: UpdateModel
    @StateObject private var confirmQuit = Flag()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let v = updates.latest {
                Button { updates.showSheet = true } label: { Label("Update to \(v)…", systemImage: "arrow.down.app") }
                    .glassButton().controlSize(.small)
            }
            if let problem = cfg.problems.first, !cfg.wrapper.isEmpty {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cfg.configPath)]) } label: {
                    Label("Config: \(problem)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.yellow).lineLimit(2)
                }
                .buttonStyle(.plain).font(.system(size: 11))
                .help(cfg.problems.joined(separator: "\n") + "\n\nClick to show \(tildePath(cfg.configPath)) in Finder.")
            }
            if lib.recordingAppID != nil {
                Label("Recording performance", systemImage: "record.circle").foregroundStyle(.red).font(.system(size: 11))
            }
            if lib.keyboardHint {
                Text("If keys don't respond in game, press ⌘Tab away and back once.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(.quaternary)
                    if lib.steamStarting != nil && !lib.steamRunning { ProgressView().controlSize(.small) }
                    else { Image(systemName: "gamecontroller.fill").font(.system(size: 13)) }
                }
                .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Steam").font(.system(size: 13, weight: .medium))
                    Text(lib.steamRunning ? "Running" : lib.steamStarting != nil ? "Starting…" : "Not running")
                        .font(.system(size: 11)).foregroundStyle(lib.steamRunning ? .green : .secondary)
                }
                Spacer()
                Menu {
                    Button("Open Steam") { lib.openSteam() }.disabled(lib.steamStarting != nil)
                    Button("Epic Games…") { lib.showEpic = true }
                    if lib.epicInstalled { Button("Open Epic Games Launcher") { lib.openEpic() } }
                    Divider()
                    Button("Quit All…") { confirmQuit.on = true }.disabled(!lib.canQuitAll)
                } label: { Image(systemName: "ellipsis.circle").font(.system(size: 15)) }
                    .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .confirmationDialog("Quit Steam and Wine?", isPresented: $confirmQuit.on) {
            Button("Quit Everything", role: .destructive) { lib.quitAll() }
        } message: {
            Text((lib.running.isEmpty ? "Steam and every Windows program in Wine will be closed."
                  : "A game is running. Unsaved progress will be lost. Quitting from inside the game is safer.")
                 + (lib.recordingAppID != nil ? " The performance recording stops and is saved." : "")
                 + (lib.epicInstalled ? " The Epic Games Launcher closes too, if it is open." : ""))
        }
    }
}

struct LibraryShell: View {
    @ObservedObject var nav: Nav
    @EnvironmentObject var lib: Library
    @StateObject private var fullScreen = FullScreenWatch()

    func row(_ p: Page) -> some View { Label(p.title, systemImage: p.icon).tag(p) }

    var body: some View {
        NavigationSplitView {
            List(selection: $nav.page) {
                row(.search); row(.home); row(.store); row(.downloads)
                Section("Library") { row(.recent); row(.steam); row(.epic) }
                Section("Tools") {
                    row(.sessions); row(.saves); row(.storage); row(.snapshots); row(.engine); row(.controller)
                }
            }
            .listStyle(.sidebar)
            .safeAreaPadding(.top, fullScreen.on ? 44 : 0)
            .animation(.easeInOut(duration: 0.2), value: fullScreen.on)
            .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 280)
            .safeAreaInset(edge: .bottom) { SidebarFooter() }
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
        }
        .clearWindowToolbar()
        .onChange(of: lib.games.map(\.id), initial: true) { _, _ in
            if lib.selectedID == nil, let f = lib.featured { lib.selectedID = f.id }
        }
    }

    var byRecent: [Game] { lib.games.sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) } }

    @ViewBuilder var detail: some View {
        switch nav.page ?? .home {
        case .home:
            HomePage()
        case .search:
            SearchPage(nav: nav)
        case .recent:
            GridPage(title: "Recently Played", games: byRecent.filter { $0.lastPlayed != nil }, empty: "You haven't played anything yet.", nav: nav)
        case .steam:
            GridPage(title: "Steam", games: byRecent.filter { !$0.isEpic }, empty: "No Steam games installed.", nav: nav)
        case .epic:
            GridPage(title: "Epic Games", games: byRecent.filter { $0.isEpic }, empty: "No Epic Games installed.", nav: nav)
        case .downloads:
            DownloadsPage(nav: nav)
        case .store:
            StoreWindow()
        case .performance:
            PerformanceWindow()
        case .sessions:
            SessionsWindow()
        case .saves:
            SavesWindow()
        case .storage:
            DiskWindow()
        case .snapshots:
            SnapshotsWindow()
        case .engine:
            EngineWindow()
        case .controller:
            ControllerWindow()
        }
    }
}
