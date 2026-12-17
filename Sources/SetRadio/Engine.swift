import Foundation

/// Keeps N hours of sets downloaded ahead, picked from YouTube mixes of your seeds.
@MainActor
final class Engine {
    private(set) var config = Config()
    var state = State()
    /// Human-readable activity line for the menu.
    private(set) var activity = "Idle"
    /// Called after anything visible changes (queue grew, status changed).
    var onChange: (() -> Void)?

    private var busy = false
    /// Sets currently downloading: keep their metadata, don't pick them twice.
    private var inFlight: Set<String> = []
    private var filling = true
    private var lastFetchFailure: Date?
    /// After a 403 (YouTube throttling), pause downloads until this time.
    private var downloadPausedUntil: Date?
    private var failures: [String: Int] = [:]

    init() {
        try? FileManager.default.createDirectory(at: Paths.cache, withIntermediateDirectories: true)
        loadConfig()
        if let d = try? Data(contentsOf: Paths.state) {
            do { state = try JSONDecoder.iso.decode(State.self, from: d) } catch { log("state.json unreadable, starting fresh: \(error)") }
        }
        cleanupCache()
    }

    var yt: YT { YT(exe: config.ytdlpPath, cookiesFromBrowser: config.cookiesFromBrowser) }

    // MARK: persistence

    func loadConfig() {
        if let d = try? Data(contentsOf: Paths.config) {
            do { config = try JSONDecoder.iso.decode(Config.self, from: d) } catch { log("config.json invalid, using defaults: \(error)") }
        } else {
            saveConfig() // write defaults so the user has something to edit
        }
    }

    func setConfigForTesting(_ c: Config) { config = c }

    func saveConfig() {
        if let d = try? JSONEncoder.pretty.encode(config) { try? d.write(to: Paths.config, options: .atomic) }
    }

    func save() {
        pruneTracks()
        if let d = try? JSONEncoder.iso.encode(state) { try? d.write(to: Paths.state, options: .atomic) }
    }

    /// Deletes cached audio that isn't current or queued (played sets, aborted downloads).
    private func cleanupCache() {
        // Drop queue entries whose file or metadata is gone (can't show or count them).
        let tracks = state.tracks
        state.queue.removeAll { !FileManager.default.fileExists(atPath: Paths.audio($0).path) || tracks[$0] == nil }
        let keep = Set(state.queue + [state.current].compactMap { $0 })
        let files = (try? FileManager.default.contentsOfDirectory(at: Paths.cache, includingPropertiesForKeys: nil)) ?? []
        for f in files {
            let id = f.lastPathComponent.components(separatedBy: ".").first ?? ""
            if !keep.contains(id) { try? FileManager.default.removeItem(at: f) }
        }
    }

    private func pruneTracks() {
        if state.history.count > 2000 { state.history.removeFirst(state.history.count - 2000) }
        if state.finished.count > 200 { state.finished.removeFirst(state.finished.count - 200) }
        if state.pool.count > 400 {
            let keep = state.pool.sorted { $0.value > $1.value }.prefix(400)
            state.pool = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        var keep = Set(state.queue + state.loved + state.finished + state.pool.keys + state.history.suffix(200))
        if let c = state.current { keep.insert(c) }
        keep.formUnion(inFlight)
        state.tracks = state.tracks.filter { keep.contains($0.key) }
    }

    // MARK: queue

    var cachedSeconds: Double {
        let queued = state.queue.reduce(0.0) { $0 + (state.tracks[$1]?.duration ?? 0) }
        let cur = state.current.flatMap { state.tracks[$0] }.map { max(0, $0.duration - state.position) } ?? 0
        return queued + cur
    }

    var cachedHours: Double { cachedSeconds / 3600 }

    /// Next downloaded set to play, removed from the queue.
    func popNext() -> String? {
        while !state.queue.isEmpty {
            let id = state.queue.removeFirst()
            if FileManager.default.fileExists(atPath: Paths.audio(id).path) { return id }
        }
        return nil
    }

    func markPlayed(_ id: String, finished: Bool, ban: Bool) {
        state.history.append(id)
        if ban {
            state.banned.insert(id)
            state.loved.removeAll { $0 == id }
            state.finished.removeAll { $0 == id }
            log("banned \(title(id))")
        } else if finished {
            state.finished.append(id)
        }
        try? FileManager.default.removeItem(at: Paths.audio(id))
        save()
        kick()
    }

    func love(_ id: String) {
        guard !state.loved.contains(id) else { return }
        state.loved.append(id)
        log("loved \(title(id))")
        save()
        steer(id)
    }

    func isLoved(_ id: String) -> Bool { state.loved.contains(id) }

    /// Steer: a pasted video becomes a loved seed; a pasted playlist becomes a seed playlist.
    func addSeed(fromText text: String) -> String? {
        if let pl = playlistID(from: text) {
            let url = "https://www.youtube.com/playlist?list=\(pl)"
            if !config.seedPlaylists.contains(url) { config.seedPlaylists.append(url); saveConfig() }
            state.playlistsFetchedAt = nil
            Task {
                await refreshPlaylistsIfNeeded()
                for seed in state.playlistSeeds.shuffled().prefix(2) { await steerNow(seed, count: 1) }
            }
            return "Added seed playlist"
        }
        if let id = videoID(from: text) {
            if !state.loved.contains(id) { state.loved.append(id) }
            state.banned.remove(id)
            save()
            steer(id)
            return "Steering toward \(id)"
        }
        return nil
    }

    /// A set you picked or someone sent you: download it now, put it first in the queue,
    /// and seed from it. Ignores the length/genre filters (you chose it).
    func enqueueNext(fromText text: String) async -> String {
        guard let id = videoID(from: text) else { return "Clipboard has no YouTube video link" }
        state.banned.remove(id)
        state.history.removeAll { $0 == id }
        if !state.loved.contains(id) { state.loved.append(id) }
        state.seedFetchedAt[id] = nil
        if state.current == id { return "Already playing" }
        if state.queue.contains(id) {
            state.queue.removeAll { $0 == id }
            state.queue.insert(id, at: 0)
            save(); onChange?()
            return "Up next: \(title(id))"
        }
        inFlight.insert(id)
        defer { inFlight.remove(id) }
        do {
            if let meta = try await yt.list("https://www.youtube.com/watch?v=\(id)", limit: 1).first {
                state.tracks[id] = meta
            }
            setActivity("Fetching your pick: \(title(id).prefix(40))…")
            _ = try await yt.downloadAudio(id)
            if state.tracks[id] == nil { state.tracks[id] = Track(id: id, title: id, duration: 0, channel: nil) }
            state.queue.removeAll { $0 == id }
            state.queue.insert(id, at: 0)
            log("picked: \(title(id)) is up next")
            save(); onChange?()
            steer(id)
            return "Up next: \(title(id))"
        } catch {
            log("pick failed \(id): \(error)")
            return "Couldn't fetch that video"
        }
    }

    /// Make a new seed audible soon: fetch its mix now (bypassing the refill gates) and put
    /// its best sets right after your explicit picks, instead of behind 20h of queue.
    func steer(_ seed: String, count: Int = 2) {
        Task { await steerNow(seed, count: count) }
    }

    func steerNow(_ seed: String, count: Int, attempt: Int = 1) async {
        do {
            setActivity("Steering toward \(title(seed).prefix(30))…")
            let items = try await yt.mix(for: seed)
            state.seedFetchedAt[seed] = Date()
            let ex = excluded()
            var picks: [Track] = []
            var accepted = 0
            for (idx, t) in items.enumerated() where t.id != seed && acceptable(t) {
                accepted += 1
                state.tracks[t.id] = t
                state.pool[t.id, default: 0] += 3 * (1 + 1 / (1 + Double(idx) / 25))
                if picks.count < count, !ex.contains(t.id) { picks.append(t) }
            }
            log("steer \(title(seed)): \(items.count) items, \(accepted) sets, \(ex.count) excluded, promoting \(picks.map { $0.title.prefix(40) })")
            // YouTube serves a different mix per request; some are all short tracks. Try once more.
            if picks.isEmpty && attempt < 2 {
                try? await Task.sleep(for: .seconds(2))
                await steerNow(seed, count: count, attempt: attempt + 1)
                return
            }
            for t in picks {
                state.pool[t.id] = nil
                inFlight.insert(t.id)
                do {
                    _ = try await yt.downloadAudio(t.id)
                    if !state.banned.contains(t.id) { insertAfterPicks(t.id) }
                } catch {
                    log("steer download failed \(t.id): \(error)")
                }
                inFlight.remove(t.id)
                save(); onChange?()
            }
        } catch {
            log("steer failed for \(seed): \(error)")
        }
        setActivity("Idle")
    }

    /// Insert after any loved sets at the head of the queue (your explicit "play next" picks).
    private func insertAfterPicks(_ id: String) {
        state.queue.removeAll { $0 == id }
        var i = 0
        while i < state.queue.count, state.loved.contains(state.queue[i]) { i += 1 }
        state.queue.insert(id, at: i)
    }

    func title(_ id: String) -> String { state.tracks[id]?.title ?? id }

    // MARK: the loop

    func start() {
        Task { [weak self] in
            while let self {
                await self.tick()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// Run a tick now (e.g. after a skip), unless one is already running.
    func kick() { Task { await tick() } }

    func tick() async {
        guard !busy else { return }
        busy = true
        defer { busy = false; setActivity(cachedHours >= config.minCachedHours ? "Idle" : activity) }

        await refreshPlaylistsIfNeeded()

        if !filling && cachedHours < config.minCachedHours { filling = true }
        while filling && cachedHours < config.maxCachedHours {
            if let until = downloadPausedUntil, Date() < until {
                setActivity("YouTube is throttling; resuming downloads soon")
                return
            }
            if eligiblePool().count < 10 { await refillPool() }
            guard let next = bestCandidate() else {
                setActivity("No candidates. Add seeds?")
                return
            }
            state.pool[next] = nil
            inFlight.insert(next)
            defer { inFlight.remove(next) }
            let t = state.tracks[next]
            setActivity("Downloading \(t?.title.prefix(40) ?? Substring(next))…")
            do {
                _ = try await yt.downloadAudio(next)
                if state.banned.contains(next) {
                    try? FileManager.default.removeItem(at: Paths.audio(next))
                } else {
                    state.queue.append(next)
                    log(String(format: "cached %@ (%.1fh ready)", t?.title ?? next, cachedHours))
                }
            } catch {
                let n = (failures[next] ?? 0) + 1
                failures[next] = n
                log("download failed (\(n)/3) \(next): \(error)")
                if n >= 3 {
                    state.banned.insert(next) // dead, private or region-blocked: stop trying
                } else {
                    state.pool[next] = (t.map { _ in 0.5 }) ?? 0.5 // retry later, low priority
                }
                if "\(error)".contains("403") {
                    downloadPausedUntil = Date().addingTimeInterval(600)
                    log("got 403, pausing downloads for 10 min")
                }
            }
            save()
            onChange?()
            try? await Task.sleep(for: .seconds(3))
        }
        if cachedHours >= config.maxCachedHours { filling = false }
    }

    private func setActivity(_ s: String) {
        guard s != activity else { return }
        activity = s
        onChange?()
    }

    // MARK: candidates

    private func excluded() -> Set<String> {
        // Playlist sets are ones you already know: use them to steer, not to replay.
        var s = state.banned.union(state.history).union(state.queue).union(state.playlistSeeds).union(inFlight)
        if let c = state.current { s.insert(c) }
        return s
    }

    private func eligiblePool() -> [String] {
        let ex = excluded()
        return state.pool.keys.filter { !ex.contains($0) }
    }

    private func bestCandidate() -> String? {
        let ex = excluded()
        return state.pool.filter { !ex.contains($0.key) }.max { $0.value < $1.value }?.key
    }

    func acceptable(_ t: Track) -> Bool {
        guard t.duration >= config.minSetMinutes * 60, t.duration <= config.maxSetMinutes * 60 else { return false }
        let title = t.title.lowercased()
        for w in config.denyWords {
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: w.lowercased()) + "\\b"
            if title.range(of: pattern, options: .regularExpression) != nil { return false }
        }
        return true
    }

    /// Seeds, weighted: loved 3, finished 2, config/playlist 1. Least-recently-fetched first.
    private func pickSeeds(_ n: Int) -> [(String, Double)] {
        var w: [String: Double] = [:]
        for s in config.seeds { if let id = videoID(from: s) { w[id] = max(w[id] ?? 0, 1) } }
        for id in state.playlistSeeds { w[id] = max(w[id] ?? 0, 1) }
        for id in state.finished.suffix(40) { w[id] = max(w[id] ?? 0, 2) }
        for id in state.loved { w[id] = 3 }
        for id in state.banned { w[id] = nil }
        let now = Date()
        func staleness(_ id: String) -> Double {
            guard let t = state.seedFetchedAt[id] else { return 1e9 }
            return now.timeIntervalSince(t) / 3600
        }
        let fresh = w.filter { staleness($0.key) > 6 } // don't re-fetch the same mix within 6h
        return fresh.sorted { (staleness($0.key) * $0.value) > (staleness($1.key) * $1.value) }
            .prefix(n).map { ($0.key, $0.value) }
    }

    private func refillPool() async {
        if let f = lastFetchFailure, Date().timeIntervalSince(f) < 120 { return }
        var seeds = pickSeeds(3)
        if seeds.isEmpty {
            // Everything fetched recently: allow re-fetching the oldest (mixes change over time).
            state.seedFetchedAt = [:]
            seeds = pickSeeds(3)
        }
        for (seed, weight) in seeds {
            setActivity("Asking YouTube for sets like \(title(seed).prefix(30))…")
            do {
                let items = try await yt.mix(for: seed)
                state.seedFetchedAt[seed] = Date()
                var added = 0
                for (idx, t) in items.enumerated() {
                    if idx == 0, t.id == seed {
                        if state.tracks[seed] == nil { state.tracks[seed] = t }
                        // Config seeds are fair game to play too (you may not have heard them).
                        if acceptable(t), state.pool[seed] == nil { state.pool[seed] = weight }
                        continue
                    }
                    guard acceptable(t) else { continue }
                    state.tracks[t.id] = t
                    // Consensus: items recommended from several seeds accumulate score.
                    state.pool[t.id, default: 0] += weight * (1 + 1 / (1 + Double(idx) / 25))
                    added += 1
                }
                log("mix of \(title(seed)): \(items.count) items, \(added) sets accepted")
            } catch {
                log("mix fetch failed for \(seed): \(error)")
                lastFetchFailure = Date()
            }
        }
        save()
    }

    private func refreshPlaylistsIfNeeded() async {
        guard !config.seedPlaylists.isEmpty else { return }
        if let t = state.playlistsFetchedAt, Date().timeIntervalSince(t) < 12 * 3600 { return }
        var ids: [String] = []
        for url in config.seedPlaylists {
            setActivity("Reading your playlist…")
            do {
                let items = try await yt.list(url, limit: 500)
                for t in items where t.duration >= config.minSetMinutes * 60 {
                    state.tracks[t.id] = t
                    ids.append(t.id)
                }
                log("playlist \(url): \(items.count) items, \(ids.count) sets as seeds")
            } catch {
                log("playlist fetch failed \(url): \(error)")
            }
        }
        if !ids.isEmpty { state.playlistSeeds = ids; state.playlistsFetchedAt = Date(); save() }
    }
}

extension JSONDecoder {
    static let iso: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}

extension JSONEncoder {
    static let iso: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
    static let pretty: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601; return e
    }()
}
