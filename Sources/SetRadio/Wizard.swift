import AppKit
import SwiftUI

// MARK: taste map

/// A name on a small hand-made taste map. x: deep/organic → hard/electronic, y: warm/melodic → dark.
/// Close names sound alike; far names are a different avenue. `query` finds a first set on YouTube.
struct TasteItem: Equatable {
    let name: String
    let x: Double
    let y: Double
    let query: String
}

enum TasteMap {
    static let items: [TasteItem] = raw.map { TasteItem(name: $0.0, x: $0.1, y: $0.2, query: $0.3 ?? "\($0.0) live set") }
    static let byName: [String: TasteItem] = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })

    private static let raw: [(String, Double, Double, String?)] = [
        ("Bonobo", 0.10, 0.20, nil), ("Tycho", 0.08, 0.14, nil), ("Nils Frahm", 0.05, 0.30, nil),
        ("Parra for Cuva", 0.15, 0.25, nil), ("Four Tet", 0.24, 0.26, "Four Tet dj set"), ("Caribou", 0.23, 0.18, "Caribou dj set"),
        ("Floating Points", 0.30, 0.36, "Floating Points dj set"), ("Jamie xx", 0.36, 0.20, "Jamie xx dj set"),
        ("Sunrise sets", 0.24, 0.24, "sunrise dj set deep house"), ("Lane 8", 0.30, 0.15, nil), ("Ben Böhmer", 0.31, 0.21, nil),
        ("Yotto", 0.35, 0.26, nil), ("RÜFÜS DU SOL", 0.26, 0.19, "RÜFÜS DU SOL dj set"), ("Bob Moses", 0.22, 0.31, nil),
        ("Monolink", 0.31, 0.42, nil), ("Satori", 0.20, 0.37, nil), ("Rodriguez Jr.", 0.29, 0.32, nil),
        ("Cercle", 0.34, 0.35, "Cercle dj set"), ("Folamour", 0.36, 0.13, "Folamour dj set"),
        ("Purple Disco Machine", 0.45, 0.09, "Purple Disco Machine dj set"), ("Kerri Chandler", 0.44, 0.25, "Kerri Chandler dj set"),
        ("Deep house", 0.36, 0.29, "deep house dj set"), ("Keinemusik", 0.41, 0.35, nil), ("&ME", 0.43, 0.40, "&ME dj set"),
        ("Rampa", 0.46, 0.45, "Rampa dj set"), ("Adam Port", 0.42, 0.31, "Adam Port dj set"), ("Black Coffee", 0.45, 0.30, "Black Coffee dj set"),
        ("Afro house", 0.40, 0.30, "afro house dj set"), ("Mayan Warrior", 0.46, 0.46, "Mayan Warrior Burning Man"),
        ("Fred again..", 0.46, 0.14, nil), ("Disclosure", 0.51, 0.16, "Disclosure dj set"), ("Peggy Gou", 0.50, 0.26, "Peggy Gou dj set"),
        ("Bicep", 0.46, 0.36, "Bicep dj set"), ("Boiler Room", 0.52, 0.48, "Boiler Room house dj set"), ("Solomun", 0.50, 0.40, "Solomun dj set"),
        ("Hot Since 82", 0.55, 0.44, "Hot Since 82 dj set"), ("Dixon", 0.51, 0.51, "Dixon dj set"), ("Âme", 0.53, 0.56, "Âme dj set"),
        ("Adriatique", 0.56, 0.55, "Adriatique dj set"), ("Tale Of Us", 0.56, 0.66, "Tale Of Us dj set"),
        ("Afterlife", 0.59, 0.68, "Afterlife live set"), ("Anyma", 0.62, 0.65, nil), ("Mathame", 0.61, 0.71, nil),
        ("Stephan Bodzin", 0.61, 0.60, nil), ("Melodic techno", 0.60, 0.62, "melodic techno dj set"),
        ("Overmono", 0.61, 0.50, "Overmono dj set"), ("Mau P", 0.66, 0.30, "Mau P dj set"), ("Fisher", 0.70, 0.25, "Fisher dj set"),
        ("John Summit", 0.68, 0.21, "John Summit dj set"), ("Chris Lake", 0.65, 0.31, "Chris Lake dj set"),
        ("Michael Bibi", 0.66, 0.36, "Michael Bibi dj set"), ("Tech house", 0.66, 0.34, "tech house dj set"),
        ("Boris Brejcha", 0.71, 0.60, nil), ("Ann Clue", 0.73, 0.61, "Ann Clue dj set"), ("Carl Cox", 0.76, 0.46, "Carl Cox dj set"),
        ("Nina Kraviz", 0.82, 0.80, "Nina Kraviz dj set"), ("Amelie Lens", 0.86, 0.80, "Amelie Lens dj set"),
        ("Charlotte de Witte", 0.88, 0.85, "Charlotte de Witte dj set"), ("I Hate Models", 0.92, 0.84, nil),
        ("Berlin techno", 0.90, 0.88, "berlin techno dj set"), ("Ben Klock", 0.90, 0.90, "Ben Klock dj set"),
        ("Marcel Dettmann", 0.91, 0.92, "Marcel Dettmann dj set"), ("Kobosil", 0.94, 0.90, "Kobosil dj set"),
        ("Hard techno", 0.96, 0.84, "hard techno dj set"),
    ]

    static func dist(_ a: String, _ b: String) -> Double {
        guard let p = byName[a], let q = byName[b] else { return 1 }
        return hypot(p.x - q.x, p.y - q.y)
    }

    struct Section: Identifiable, Equatable {
        var id: String { title }
        let title: String
        let names: [String]
        let isPicks: Bool
    }

    /// Picks become avenues (a pick far from every avenue opens a new one). Each avenue gets its nearest
    /// names; "Something different" gets the names farthest from everything picked (farthest-point sampling).
    /// `hidden`: names the person passed on ("None of these"); they are not suggested again.
    static func suggest(picks: [String], hidden: Set<String> = []) -> (sections: [Section], avenues: Int) {
        var used = Set(picks).union(hidden)
        var avenues: [[String]] = []
        for p in picks {
            if let i = avenues.firstIndex(where: { dist($0[0], p) < 0.2 }) { avenues[i].append(p) } else { avenues.append([p]) }
        }
        func far(_ k: Int, from: [String]) -> [String] {
            var out: [String] = []
            for _ in 0..<k {
                let ref = from + out
                let best = items.map(\.name).filter { !used.contains($0) }
                    .max { a, b in ref.map { dist(a, $0) }.min() ?? 0 < ref.map { dist(b, $0) }.min() ?? 0 }
                guard let best else { break }
                out.append(best); used.insert(best)
            }
            return out
        }
        func near(_ av: [String], _ k: Int) -> [String] {
            let score = { (n: String) in av.map { dist($0, n) }.min() ?? 1 }
            let c = Array(items.map(\.name).filter { !used.contains($0) }.sorted { score($0) < score($1) }.prefix(k))
            used.formUnion(c)
            return c
        }
        if picks.isEmpty {
            let anchor = items.map(\.name).first { !used.contains($0) && $0 == "Keinemusik" }
                ?? items.map(\.name).first { !used.contains($0) } ?? "Keinemusik"
            used.insert(anchor)
            return ([Section(title: "Start anywhere", names: [anchor] + far(13, from: [anchor]), isPicks: false)], 0)
        }
        var out = [Section(title: "Your picks", names: picks, isPicks: true)]
        let per = avenues.count > 2 ? 3 : 4
        for av in avenues { out.append(Section(title: "More like \(av[0])", names: near(av, per), isPicks: false)) }
        out.append(Section(title: "Something different", names: far(4, from: picks), isPicks: false))
        return (out, avenues.count)
    }
}

// MARK: model

@MainActor
final class WizardModel: ObservableObject {
    enum Step { case taste, login, loading }

    @Published var step = Step.taste
    @Published var picks: [String] = []
    @Published var link = ""
    @Published var sections: [TasteMap.Section] = TasteMap.suggest(picks: []).sections
    @Published var avenues = 0
    @Published var fresh: Set<String> = []
    /// Names passed on with "None of these".
    private var hidden: Set<String> = []
    @Published var browser = "brave"
    @Published var checking = false
    @Published var loginMessage: String?
    @Published var headline = "Finding your first set…"
    @Published var status = "This takes a few seconds."
    @Published var ready = false
    /// The set to start with: plays from YouTube right away while it downloads.
    @Published private(set) var first: YT.Stream?
    /// The pick the first set came from, shown under its title.
    @Published private(set) var firstFrom: String?

    let browsers: [(id: String, name: String)]
    private let engine: Engine
    private let onDone: () -> Void
    private var resolveTask: Task<[String], Never>?
    /// Started on the very first pick, so the first set is ready by the time the person gets to step 3.
    private var earlyTask: Task<YT.Stream?, Never>?
    private var earlyPick: String?
    private(set) var applied = false

    init(engine: Engine, onDone: @escaping () -> Void) {
        self.engine = engine
        self.onDone = onDone
        let ws = NSWorkspace.shared
        browsers = [("brave", "Brave", "com.brave.Browser"), ("chrome", "Chrome", "com.google.Chrome"),
                    ("edge", "Edge", "com.microsoft.edgemac"), ("firefox", "Firefox", "org.mozilla.firefox")]
            .filter { ws.urlForApplication(withBundleIdentifier: $0.2) != nil }
            .map { ($0.0, $0.1) }
        browser = engine.config.cookiesFromBrowser ?? browsers.first?.id ?? "brave"
    }

    /// The name macOS shows under Files & Folders.
    var browserFullName: String {
        ["brave": "Brave Browser", "chrome": "Google Chrome", "edge": "Microsoft Edge", "firefox": "Firefox"][browser] ?? browserName
    }
    var browserName: String { browsers.first { $0.id == browser }?.name ?? browser.capitalized }
    var linkIsValid: Bool { videoID(from: link) != nil || playlistID(from: link) != nil }
    var canContinue: Bool { picks.count >= 3 || linkIsValid }
    var countText: String {
        if picks.isEmpty { return linkIsValid ? "Starting from your link" : "Pick at least 3" }
        let sounds = "\(avenues) \(avenues == 1 ? "sound" : "sounds")"
        return "\(picks.count) picked · \(sounds)" + (canContinue ? "" : " · \(3 - picks.count) more")
    }

    func toggle(_ name: String) {
        if picks.contains(name) { picks.removeAll { $0 == name } } else { picks.append(name); hidden.remove(name) }
        if earlyTask == nil, picks.count == 1 { startEarly(picks[0]) }
        recompute()
    }

    /// "None of these": hide that row's names and suggest others. When nearly everything was passed on, start over.
    func passOn(_ section: TasteMap.Section) {
        hidden.formUnion(section.names)
        if TasteMap.items.count - hidden.count - picks.count < 12 { hidden = Set(section.names) }
        recompute()
    }

    private func recompute() {
        let before = Set(sections.flatMap(\.names))
        let s = TasteMap.suggest(picks: picks, hidden: hidden)
        sections = s.sections
        avenues = s.avenues
        fresh = Set(s.sections.filter { !$0.isPicks }.flatMap(\.names)).subtracting(before)
    }

    /// Finds a set for the first pick and starts downloading it while the person keeps picking.
    private func startEarly(_ name: String) {
        guard let q = TasteMap.byName[name]?.query else { return }
        earlyPick = name
        earlyTask = Task { [engine] in
            // One of the top 3 at random, so the same pick doesn't always give the same set.
            guard let id = try? await engine.searchSets(q, limit: 3).randomElement()?.id else { return nil }
            return try? await engine.stream(id)
        }
    }

    /// Leaving the taste step: find one real set per pick on YouTube while the person looks at the login step.
    func continueFromTaste() {
        let picks = picks
        resolveTask = Task { [engine] in
            var found: [(Int, String)] = []
            await withTaskGroup(of: (Int, String?).self) { group in
                for (i, name) in picks.enumerated() {
                    guard let q = TasteMap.byName[name]?.query else { continue }
                    // One of the top 3 at random, so the same picks don't always give the same set.
                    group.addTask { @MainActor in (i, try? await engine.searchSets(q, limit: 3).randomElement()?.id) }
                }
                for await (i, id) in group { if let id { found.append((i, id)) } }
            }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
        step = .login
    }

    /// Checks the browser's YouTube login. The person chose it here, so no extra confirmation dialog.
    func useBrowser() {
        checking = true
        loginMessage = nil
        Task {
            let r = await engine.checkLogin(browser)
            checking = false
            if r.ok {
                var c = engine.config
                c.cookiesFromBrowser = browser
                engine.updateConfig(c)
                engine.retryCookies()
                startLoading()
            } else {
                loginMessage = r.message
            }
        }
    }

    func startLoading() {
        step = .loading
        guard !applied else { return }
        applied = true
        Task { await apply() }
    }

    private func apply() async {
        let ids = (await resolveTask?.value ?? []).shuffled()
        let pasted = link.trimmingCharacters(in: .whitespacesAndNewlines)
        var pastedVideo: String?
        if playlistID(from: pasted) != nil { _ = engine.addSeed(fromText: pasted) }
        else if let v = videoID(from: pasted) { pastedVideo = v }
        // Every found set is a loved seed (weight 3): the station keeps coming back to each avenue.
        for id in ([pastedVideo].compactMap { $0 } + ids) where !engine.state.loved.contains(id) { engine.state.loved.append(id) }
        engine.save()
        log("wizard: picks \(picks), seeds \(ids)")

        // The first set: the pasted video, else the one found on the first pick, else any pick's.
        var s: YT.Stream?
        if let v = pastedVideo { s = try? await engine.stream(v); firstFrom = s == nil ? nil : "your link" }
        if s == nil, let p = earlyPick, picks.contains(p), let e = await earlyTask?.value { s = e; firstFrom = p }
        if s == nil {
            for id in ids {
                if let x = try? await engine.stream(id) { s = x; firstFrom = nil; break }
            }
        }
        onDone() // the station starts filling the queue now
        guard let s else {
            status = "Couldn't reach YouTube. Waiting for the first download instead…"
            await waitForQueue()
            return
        }
        if !engine.state.loved.contains(s.track.id) { engine.state.loved.append(s.track.id) }
        engine.steer(s.track.id) // its Up Next mix comes soon after it
        engine.save()
        first = s
        headline = "Your first set is ready"
        status = "It plays right away while it downloads. Sets from your other picks are downloading in the background."
        ready = true
    }

    private func waitForQueue() async {
        while engine.state.queue.isEmpty { try? await Task.sleep(for: .seconds(1)) }
        headline = "Your first set is ready"
        status = "\(engine.title(engine.state.queue[0])). More sets keep downloading in the background."
        ready = true
    }
}

// MARK: views

private enum Palette {
    static let bg = Color(red: 0.08, green: 0.08, blue: 0.085)
    static let field = Color(red: 0.11, green: 0.11, blue: 0.12)
    static let line = Color(red: 0.22, green: 0.22, blue: 0.23)
    static let muted = Color(red: 0.66, green: 0.66, blue: 0.68)
    static let accent = Color(red: 1.0, green: 0.30, blue: 0.24)
    static let onAccent = Color(red: 0.08, green: 0.03, blue: 0.03)
    static let freshFill = Color(red: 0.165, green: 0.09, blue: 0.08)
    static let freshLine = Color(red: 0.54, green: 0.23, blue: 0.2)
}

/// Lays children out left to right and wraps to the next line.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 500
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

private struct PillButton: ButtonStyle {
    var enabled = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .padding(.horizontal, 24)
            .frame(height: 44)
            .background(Capsule().fill(Palette.accent))
            .foregroundStyle(Palette.onAccent)
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.35)
    }
}

struct WizardView: View {
    @ObservedObject var model: WizardModel
    let close: (_ play: Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch model.step {
            case .taste: taste
            case .login: login
            case .loading: loading
            }
        }
        .padding(.horizontal, 40)
        .padding(.top, 8)
        .padding(.bottom, 28)
        .frame(width: 600, height: 660)
        .background(Palette.bg)
        .foregroundStyle(Color(white: 0.95))
        .preferredColorScheme(.dark)
    }

    private func eyebrow(_ n: Int) -> some View {
        Text("SETRADIO · \(n) OF 3").font(.system(size: 12, weight: .semibold)).kerning(1).foregroundStyle(Palette.accent)
    }

    private func title(_ s: String) -> some View {
        Text(s).font(.system(size: 30, weight: .bold)).padding(.top, 8).padding(.bottom, 6)
    }

    private func sub(_ s: String) -> some View {
        Text(s).font(.system(size: 14)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
    }

    // Step 1

    private var taste: some View {
        VStack(alignment: .leading, spacing: 0) {
            eyebrow(1)
            title("What do you like?")
            sub("Pick a few. Like more than one kind of sound? Pick from each, we'll keep them apart.")
                .padding(.bottom, 14)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(model.sections) { sec in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(sec.title).font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(sec.isPicks ? Palette.accent : Palette.muted)
                                    Spacer()
                                    if !sec.isPicks {
                                        Button { withAnimation(.easeOut(duration: 0.25)) { model.passOn(sec) } } label: {
                                            Label("None of these", systemImage: "arrow.triangle.2.circlepath")
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(Palette.muted)
                                                .padding(.horizontal, 8).frame(minHeight: 28)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .help("Show other names instead")
                                    }
                                }
                                FlowLayout {
                                    ForEach(sec.names, id: \.self) { chip($0, on: sec.isPicks) }
                                }
                            }
                        }
                        Color.clear.frame(height: 24).id("end")
                    }
                    .padding(.trailing, 6)
                    .animation(.easeOut(duration: 0.25), value: model.sections)
                }
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.88),
                                             .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                .onChange(of: model.picks.count) { [old = model.picks.count] new in
                    guard new > old else { return }
                    withAnimation(.easeOut(duration: 0.35)) { proxy.scrollTo("end", anchor: .bottom) }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Or paste a set or playlist you love").font(.system(size: 12)).foregroundStyle(Palette.muted)
                TextField("https://youtube.com/watch?v=…", text: $model.link)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Palette.field))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.line))
            }
            .padding(.top, 12)
            HStack {
                Text(model.countText).font(.system(size: 13)).foregroundStyle(Palette.muted)
                Spacer()
                Button("Continue") { model.continueFromTaste() }
                    .buttonStyle(PillButton(enabled: model.canContinue))
                    .disabled(!model.canContinue)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 16)
        }
    }

    private func chip(_ name: String, on: Bool) -> some View {
        let fresh = !on && model.fresh.contains(name)
        return Button { model.toggle(name) } label: {
            Text(name)
                .font(.system(size: 14, weight: .medium))
                .padding(.horizontal, 15)
                .frame(height: 36)
                .background(Capsule().fill(on ? Palette.accent : fresh ? Palette.freshFill : Palette.field))
                .overlay(Capsule().stroke(on ? Palette.accent : fresh ? Palette.freshLine : Palette.line))
                .foregroundStyle(on ? Palette.onAccent : Color(white: 0.95))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .transition(.opacity.combined(with: .scale(scale: 0.94)))
    }

    // Step 2

    private var login: some View {
        VStack(alignment: .leading, spacing: 0) {
            eyebrow(2)
            title("Want picks that are really yours?")
            sub("SetRadio can use the YouTube login in your browser, so recommendations follow your history. Your login stays on this Mac. macOS may ask you to allow access once.")
                .padding(.bottom, 20)
            if model.browsers.isEmpty {
                sub("No supported browser found (Brave, Chrome, Edge, Firefox). You can set this up later with `setradio login`.")
            }
            VStack(spacing: 10) {
                ForEach(model.browsers, id: \.id) { b in
                    Button { model.browser = b.id } label: {
                        HStack {
                            Text(b.name).font(.system(size: 15, weight: .medium))
                            Spacer()
                            Circle().strokeBorder(model.browser == b.id ? Palette.accent : Palette.line, lineWidth: 2)
                                .background(Circle().fill(model.browser == b.id ? Palette.accent : .clear))
                                .frame(width: 18, height: 18)
                        }
                        .padding(.horizontal, 18)
                        .frame(height: 48)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.field))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(model.browser == b.id ? Palette.accent : Palette.line))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if let m = model.loginMessage {
                if Engine.isPrivacyBlock(m) {
                    // macOS shows no prompt for this, only a notification: send the person to the switch.
                    VStack(alignment: .leading, spacing: 10) {
                        Text("macOS needs your OK first:").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.accent)
                        Text("1. Click Open Settings. Files & Folders opens.\n2. Scroll to \(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "SetRadio") and click it to expand.\n3. Switch on \(model.browserFullName).\n4. Come back and click Try again. If macOS asks for the \(model.browserFullName) Safe Storage password, click Always Allow.")
                            .font(.system(size: 13)).foregroundStyle(Color(white: 0.85)).lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            Button("Open Settings") { NSWorkspace.shared.open(URL(string: SettingsLink.filesAndFolders)!) }
                            Button("Try again") { model.useBrowser() }.disabled(model.checking)
                        }
                    }
                    .padding(.top, 14)
                } else {
                    Text(m).font(.system(size: 13)).foregroundStyle(Palette.accent).padding(.top, 12)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            HStack {
                Button("Skip for now") { model.startLoading() }
                    .buttonStyle(.plain).foregroundStyle(Palette.muted).font(.system(size: 14, weight: .medium))
                Spacer()
                if model.checking { ProgressView().controlSize(.small).padding(.trailing, 10) }
                if let name = model.browsers.first(where: { $0.id == model.browser })?.name {
                    Button("Use \(name)") { model.useBrowser() }
                        .buttonStyle(PillButton(enabled: !model.checking))
                        .disabled(model.checking)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    // Step 3

    private var loading: some View {
        VStack(alignment: .leading, spacing: 0) {
            eyebrow(3)
            Spacer()
            VStack(alignment: .leading, spacing: 22) {
                Text(model.headline).font(.system(size: 30, weight: .bold))
                HStack(spacing: 18) {
                    Group {
                        if let id = model.first?.track.id {
                            AsyncImage(url: URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg")) { img in
                                img.resizable().scaledToFill()
                            } placeholder: { Palette.line }
                        } else {
                            Palette.line
                        }
                    }
                    .frame(width: 96, height: 96).clipShape(RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 6) {
                        if let t = model.first?.track {
                            Text(t.title).font(.system(size: 17, weight: .semibold)).lineLimit(3)
                            Text(([t.channel, t.duration > 0 ? fmtDuration(t.duration) : nil,
                                   model.firstFrom.map { "from your pick \($0)" }].compactMap { $0 }).joined(separator: " · "))
                                .font(.system(size: 13)).foregroundStyle(Palette.muted).lineLimit(2)
                        } else if model.ready {
                            Text("Up next in SetRadio").font(.system(size: 17, weight: .semibold))
                        } else {
                            ProgressView().controlSize(.small)
                            Text("Searching YouTube…").font(.system(size: 13)).foregroundStyle(Palette.muted)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button { close(true) } label: {
                        Image(systemName: "play.fill").font(.system(size: 24)).foregroundStyle(Palette.onAccent)
                            .offset(x: 2).frame(width: 64, height: 64).background(Circle().fill(Palette.accent))
                    }
                    .buttonStyle(.plain)
                    .opacity(model.ready ? 1 : 0.35)
                    .disabled(!model.ready)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityLabel("Play")
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 16).fill(Palette.field))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Palette.line))
                Text(model.status).font(.system(size: 14)).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 40, alignment: .top)
            }
            Spacer()
            Text("You can close this window. SetRadio keeps playing from the menu bar.")
                .font(.system(size: 13)).foregroundStyle(Palette.muted)
        }
    }
}

// MARK: window

@MainActor
final class WizardWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let model: WizardModel
    private let onClose: (_ play: Bool, _ stream: YT.Stream?) -> Void
    private var play = false

    init(engine: Engine, startEngine: @escaping () -> Void, onClose: @escaping (_ play: Bool, _ stream: YT.Stream?) -> Void) {
        model = WizardModel(engine: engine, onDone: startEngine)
        self.onClose = onClose
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 660),
                          styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(red: 0.08, green: 0.08, blue: 0.085, alpha: 1)
        window.delegate = self
        window.contentView = NSHostingView(rootView: WizardView(model: model) { [weak self] play in
            self?.play = play
            self?.window.close()
        }.padding(.top, 28))
    }

    func show() {
        // A menu-bar app has no Dock icon and no ⌘-Tab entry; while the wizard is open it needs both,
        // or it is lost as soon as the person switches away.
        NSApp.setActivationPolicy(.regular)
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Closed before the picks were applied: start the station from the defaults anyway.
        if !model.applied { onClose(false, nil) } else { onClose(play, play ? model.first : nil) }
    }
}
