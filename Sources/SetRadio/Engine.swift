import Foundation
import Network

/// Keeps N hours of sets downloaded ahead, picked from YouTube mixes of your seeds.
@MainActor
final class Engine {
    private(set) var config = Config()
    var state = State()
    let songs = Songs()
    private var backfilling = false
    private var rawActivity = "Idle"
    /// A broken config.json or state.json, shown instead of the activity until it is fixed.
    private var configError: String?
    private var stateWarning: String?
    /// Human-readable activity line for the menu.
    var activity: String {
        if let e = configError { return "WARNING config.json not applied, using defaults and not saving: \(e)" }
        if let w = stateWarning { return "WARNING \(w)" }
        return rawActivity
    }
    private var configSnapshot: [String: Any] = [:]
    private var configMtime: Date?
    private var configLoadedOnce = false
    /// Called after anything visible changes (queue grew, status changed).
    var onChange: (() -> Void)?

    private var busy = false
    /// Sets currently downloading: keep their metadata, don't pick them twice.
    private var inFlight: Set<String> = []
    private var filling = true
    private var lastFetchFailure: Date?
    /// After repeated failures (or a 403 / bot check), pause downloads until this time.
    private var downloadPausedUntil: Date?
    private var pauseReason = ""
    /// Transient failures in a row across any videos; 3 trigger a pause. Reset by any success.
    private var consecutiveFailures = 0
    /// Number of pauses since the last success: 2, 4, 8... min, capped at 30.
    private var backoffStep = 0
    private let pathMonitor = NWPathMonitor()
    private var online = true
    /// Artists already searched for sets, so the fallback doesn't repeat itself.
    private var searchedArtists: [String: Date] = [:]

    init() {
        try? FileManager.default.createDirectory(at: Paths.cache, withIntermediateDirectories: true)
        loadConfig()
        let loaded = loadState()
        if loaded { cleanupCache() }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self, self.online != (path.status == .satisfied) else { return }
                self.online = path.status == .satisfied
                log(self.online ? "network is back" : "network is offline")
                if self.online { self.kick() } else { self.setActivity("Offline") }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "setradio.path"))
    }

    /// Reads state.json. A file that fails to decode is moved aside (never overwritten) and the cache is left alone.
    /// A good load refreshes state.json.bak. Returns false when the state is not trustworthy (cache must not be cleaned).
    private func loadState() -> Bool {
        guard let d = try? Data(contentsOf: Paths.state) else { return true }
        do {
            state = try JSONDecoder.iso.decode(State.self, from: d)
            let bak = Paths.state.appendingPathExtension("bak")
            try? FileManager.default.removeItem(at: bak)
            try? FileManager.default.copyItem(at: Paths.state, to: bak)
            return true
        } catch {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let moved = Paths.home.appendingPathComponent("state.broken-\(stamp).json")
            try? FileManager.default.moveItem(at: Paths.state, to: moved)
            stateWarning = "state.json was unreadable and is kept as \(moved.lastPathComponent); starting empty (restore state.json.bak to recover)"
            log("!!! state.json unreadable (\(Engine.describe(error))). Kept as \(moved.path). Cache cleanup skipped. state.json.bak has the last good copy.")
            return false
        }
    }

    /// "minQuality: expected Double" instead of Swift's multi-line DecodingError dump.
    nonisolated static func describe(_ error: Error) -> String {
        guard let e = error as? DecodingError else { return "\(error)" }
        func path(_ c: DecodingError.Context) -> String { c.codingPath.map(\.stringValue).joined(separator: ".") }
        switch e {
        case let .typeMismatch(t, c): return "\(path(c)): expected \(t)"
        case let .valueNotFound(t, c): return "\(path(c)): missing \(t)"
        case let .keyNotFound(k, _): return "missing key \(k.stringValue)"
        case let .dataCorrupted(c): return c.codingPath.isEmpty ? "not valid JSON (\(c.debugDescription))" : "\(path(c)): \(c.debugDescription)"
        @unknown default: return "\(e)"
        }
    }

    var yt: YT { YT(exe: ytdlpExe) }
    /// The configured yt-dlp, or the first one found in the usual Homebrew/user locations.
    var ytdlpExe: String { Engine.findTool("yt-dlp", preferred: config.ytdlpPath) ?? config.ytdlpPath }

    static func findTool(_ name: String, preferred: String? = nil) -> String? {
        let fm = FileManager.default
        var paths = [preferred].compactMap { $0 }
        for d in ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin", "/usr/bin"] { paths.append(d + "/" + name) }
        return paths.first { fm.isExecutableFile(atPath: $0) }
    }

    /// What is missing for downloads to work, with the fix; nil when all is there.
    func dependencyProblem() -> String? {
        let missing = [("yt-dlp", ytdlpExe), ("ffmpeg", ""), ("deno", "")]
            .filter { Engine.findTool($0.0, preferred: $0.1.isEmpty ? nil : $0.1) == nil }.map(\.0)
        return missing.isEmpty ? nil : "missing \(missing.joined(separator: ", ")). Run: brew install \(missing.joined(separator: " "))"
    }

    // MARK: personal recommendations (browser cookies, Up Next only)

    private var cookieHeader: String?
    private var cookieBrowser: String?
    private var cookieFetchedAt: Date?
    /// For `status`: "personal (brave)", "anonymous", or why cookies failed.
    /// Whether the Up Next page still parses. `mixOnly` = YouTube probably changed the page; only the Mix feeds the pool.
    enum UpNextHealth: CustomStringConvertible {
        case ok, mixOnly(String)
        var description: String { if case let .mixOnly(r) = self { return "Mix only (\(r))" } else { return "ok" } }
        var isOK: Bool { if case .ok = self { return true } else { return false } }
    }
    private(set) var upNextHealth = UpNextHealth.ok
    private(set) var recommendationMode = "not checked yet (cookies are read at the next refill; run `setradio upnext` to check now)"

    /// Forget the cached cookies (or the cached failure): the next Up Next fetch reads them again.
    func retryCookies() { cookieFetchedAt = nil }

    /// Cookie header for Up Next, refreshed every 6 h (1 h after a failure). nil = anonymous.
    private func personalCookies() async -> String? {
        guard let browser = config.cookiesFromBrowser?.trimmingCharacters(in: .whitespaces), !browser.isEmpty else {
            cookieHeader = nil; recommendationMode = "anonymous (cookiesFromBrowser not set)"; return nil
        }
        let maxAge: TimeInterval = cookieHeader == nil ? 3600 : 6 * 3600
        if browser == cookieBrowser, let t = cookieFetchedAt, Date().timeIntervalSince(t) < maxAge { return cookieHeader }
        cookieBrowser = browser
        cookieFetchedAt = Date()
        do {
            cookieHeader = try await YT.browserCookieHeader(browser: browser, ytdlpPath: ytdlpExe)
            recommendationMode = "personal (\(browser))"
            log("read YouTube cookies from \(browser): \(cookieHeader!.split(separator: ";").count) cookies")
        } catch {
            cookieHeader = nil
            recommendationMode = "anonymous (\(Engine.cookieHint(browser: browser, error: error)))"
            log("cookies from \(browser) failed: \(error)")
        }
        return cookieHeader
    }

    /// True when the cookie error is macOS privacy blocking the read (fixed in System Settings, not by retrying).
    static func isPrivacyBlock(_ message: String) -> Bool { message.hasPrefix("macOS blocks reading") }

    /// What went wrong reading a browser's cookies, and the fix, in the user's words.
    static func cookieHint(browser: String, error: Error) -> String {
        let e = "\(error)", name = (try? CookieSpec.parse(browser))?.name ?? browser
        let app = ["brave": "Brave Browser", "chrome": "Google Chrome", "chromium": "Chromium", "edge": "Microsoft Edge",
                   "firefox": "Firefox", "opera": "Opera", "safari": "Safari", "vivaldi": "Vivaldi"][name.lowercased()] ?? name
        if e.contains("could not find") || e.contains("Operation not permitted") {
            // os.walk hides permission errors, so a macOS privacy block looks like "not found".
            if name.lowercased() == "safari" {
                return "macOS blocks reading Safari's cookies. Give SetRadio Full Disk Access (System Settings → Privacy & Security → Full Disk Access), then run `setradio login safari` again"
            }
            return "macOS blocks reading \(app)'s data. Open System Settings → Privacy & Security → Files & Folders, expand SetRadio and switch on \(app), then run `setradio login \(browser)` again. If the switch turns itself off: `tccutil reset SystemPolicyAppDataDetailed \(Bundle.main.bundleIdentifier ?? "com.pascalwhoop.setradio")` and switch it on once more"
        }
        if e.contains("no YouTube login") {
            return "no YouTube login in \(browser). Sign in to youtube.com there, or name the profile: `setradio login \(name):\"Profile 1\"` (chrome://version shows the profile folder)"
        }
        if e.contains("Unsupported browser") || e.contains("unknown browser") {
            return "\(name) isn't supported. Use brave, chrome, chromium, edge, firefox, opera, safari or vivaldi"
        }
        return "reading \(browser) cookies failed: \(String(e.suffix(160)))"
    }

    /// Read cookies from a browser and ask YouTube whether they are signed in. Changes nothing.
    func checkLogin(_ browser: String) async -> (ok: Bool, cookies: Int, message: String) {
        do {
            let header = try await YT.browserCookieHeader(browser: browser, ytdlpPath: ytdlpExe)
            let n = header.split(separator: ";").count
            let probe = state.current ?? config.seeds.first ?? "K6XiDub2Wc4"
            let signedIn = (try? await YT.upNext(for: probe, cookieHeader: header).signedIn) ?? false
            return signedIn ? (true, n, "signed in to YouTube with \(browser) (\(n) cookies)")
                            : (false, n, "found \(n) cookies in \(browser), but YouTube says signed out. Sign in to youtube.com in \(browser) and try again")
        } catch {
            return (false, 0, Engine.cookieHint(browser: browser, error: error))
        }
    }

    // MARK: persistence

    private static func mtime(_ u: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date
    }

    private func jsonDict(_ c: Config) -> [String: Any] {
        ((try? JSONEncoder.pretty.encode(c)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
    }

    /// Reads config.json. If it does not decode, the file stays untouched, defaults are used in memory
    /// and saveConfig refuses to write until the file loads again (it is re-checked every tick).
    func loadConfig() {
        guard let d = try? Data(contentsOf: Paths.config) else {
            configError = nil
            saveConfig() // write defaults so the user has something to edit
            return
        }
        configMtime = Engine.mtime(Paths.config)
        let before = config.cookiesFromBrowser
        do {
            config = try JSONDecoder.iso.decode(Config.self, from: d)
            if configError != nil { log("config.json is valid again") }
            configError = nil
            configLoadedOnce = true
            if config.cookiesFromBrowser != before { cookieFetchedAt = nil }
        } catch {
            configError = Engine.describe(error)
            if !configLoadedOnce { config = Config() } // a typo made while running keeps the settings in use
            log("!!! config.json invalid (\(configError!)); \(configLoadedOnce ? "keeping the previous settings" : "using defaults in memory"), not touching the file")
            onChange?()
            return
        }
        configSnapshot = jsonDict(config)
        if config.version < Config.currentVersion {
            config.migrate()
            saveConfig()
            log("config upgraded to v\(Config.currentVersion)")
        }
        onChange?()
    }

    /// Edits made to config.json by hand while the app runs apply at the next tick.
    func reloadConfigIfChanged() {
        if Engine.mtime(Paths.config) != configMtime { loadConfig() }
    }

    /// Quit: stop child yt-dlp processes (they would keep writing after we are gone) and save.
    func shutdown() {
        YT.terminateAll()
        save()
    }

    func setConfigForTesting(_ c: Config) { config = c }
    /// Why config.json can't be saved right now (it doesn't decode), or nil.
    var configProblem: String? { reloadConfigIfChanged(); return configError }

    /// Apply a new config immediately (used by the CLI) and persist it.
    func updateConfig(_ c: Config) {
        if c.cookiesFromBrowser != config.cookiesFromBrowser { cookieFetchedAt = nil }
        config = c
        saveConfig()
        kick()
    }

    // MARK: curation (CLI / agents)

    /// Ban a set that isn't playing: drop it from the queue and pool, delete its file.
    func ban(_ id: String) {
        state.banned.insert(id)
        noteChannelBan(id)
        state.queue.removeAll { $0 == id }
        state.pool[id] = nil
        state.loved.removeAll { $0 == id }
        state.finished.removeAll { $0 == id }
        Paths.drop(id)
        log("banned \(title(id))")
        save(); onChange?(); kick()
    }

    func unban(_ id: String) { state.banned.remove(id); save() }

    func unlove(_ id: String) { state.loved.removeAll { $0 == id }; save() }

    /// Drop from the queue without banning (it may come back later).
    @discardableResult
    func remove(_ id: String) -> Bool {
        guard state.queue.contains(id) else { return false }
        state.queue.removeAll { $0 == id }
        Paths.drop(id)
        save(); onChange?(); kick()
        return true
    }

    @discardableResult
    func move(_ id: String, to index: Int) -> Bool {
        guard let i = state.queue.firstIndex(of: id) else { return false }
        state.queue.remove(at: i)
        state.queue.insert(id, at: max(0, min(index, state.queue.count)))
        save(); onChange?()
        return true
    }

    /// YouTube search, filtered to sets (length + deny words, banned removed). Does not queue anything.
    func searchSets(_ query: String, limit: Int = 15) async throws -> [Track] {
        let results = try await yt.list("ytsearch\(min(50, limit * 2)):\(query)", limit: min(50, limit * 2))
        let ex = state.banned
        let sets = results.filter { acceptable($0) && !ex.contains($0.id) }.prefix(limit)
        for t in sets { state.tracks[t.id] = t }
        return Array(sets)
    }

    func score(_ id: String) -> Double? { state.pool[id] }

    /// Three-way merge: only keys changed in memory since the last load/save are written over what is
    /// on disk now, so hand edits made in between survive. Never writes over a file that does not decode.
    func saveConfig() {
        guard configError == nil else { log("config.json has an error; not saving (\(configError!))"); return }
        let mine = jsonDict(config)
        var merged = mine
        if let d = try? Data(contentsOf: Paths.config) {
            guard let disk = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  (try? JSONDecoder.iso.decode(Config.self, from: d)) != nil else {
                configError = "config.json changed and no longer parses; not overwriting it"
                log("!!! \(configError!)")
                return
            }
            merged = disk
            for k in Set(mine.keys).union(configSnapshot.keys) {
                let m = mine[k] as? NSObject, b = configSnapshot[k] as? NSObject
                if m == b { continue }
                if let m { merged[k] = m } else { merged.removeValue(forKey: k) }
            }
        }
        guard let out = try? JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        do { try out.write(to: Paths.config, options: .atomic) } catch { log("saving config.json failed: \(error)"); return }
        if let c = try? JSONDecoder.iso.decode(Config.self, from: out) { config = c }
        configSnapshot = jsonDict(config)
        configMtime = Engine.mtime(Paths.config)
    }

    func save(prune: Bool = true) {
        if prune { pruneTracks() }
        if let d = try? JSONEncoder.iso.encode(state) { try? d.write(to: Paths.state, options: .atomic) }
    }

    /// Deletes cached audio that isn't current or queued (played sets, aborted downloads).
    private func cleanupCache() {
        // Drop queue entries whose file or metadata is gone (can't show or count them).
        let tracks = state.tracks
        state.queue.removeAll { !FileManager.default.fileExists(atPath: Paths.audio($0).path) || tracks[$0] == nil }
        let keep = Set(state.queue + [state.current, lastPlayed].compactMap { $0 })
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
        var keep = Set(state.queue + state.loved + state.finished + state.playlistSeeds + state.pool.keys + state.history.suffix(200))
        if let c = state.current { keep.insert(c) }
        keep.formUnion(inFlight)
        state.tracks = state.tracks.filter { keep.contains($0.key) }
    }

    // MARK: songs

    /// The tracklist of the set you're listening to.
    func fetchTracklist(_ id: String) {
        guard songs.needsTracklist(id) else { return }
        let name = title(id)
        Task { await songs.fetch(id, title: name, ytdlp: ytdlpExe) }
    }

    /// Fills the song library from sets you already finished: one request every 3 minutes, newest first.
    func backfillTracklists() {
        guard !backfilling else { return }
        backfilling = true
        Task {
            while true {
                try? await Task.sleep(for: .seconds(180), tolerance: .seconds(60))
                if !online || downloadPausedUntil.map({ Date() < $0 }) == true { continue }
                // Only sets never looked at: retries are for the set you're playing.
                if let id = state.finished.reversed().first(where: { songs.book.tracklists[$0] == nil && songs.needsTracklist($0) }) {
                    await songs.fetch(id, title: title(id), ytdlp: ytdlpExe, countAsHeard: true)
                }
            }
        }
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

    /// The most recent finished/skipped set, kept on disk (one file) so the previous-track command can undo a skip.
    private(set) var lastPlayed: String?
    func dropLastPlayed() { if let l = lastPlayed { Paths.drop(l); lastPlayed = nil } }
    func takeLastPlayed() -> String? {
        guard let l = lastPlayed, FileManager.default.fileExists(atPath: Paths.audio(l).path) else { return nil }
        lastPlayed = nil; return l
    }

    func markPlayed(_ id: String, finished: Bool, ban: Bool) {
        state.history.append(id)
        if ban {
            state.banned.insert(id)
            noteChannelBan(id)
            state.loved.removeAll { $0 == id }
            state.finished.removeAll { $0 == id }
            log("banned \(title(id))")
        } else if finished {
            state.finished.append(id)
        }
        if ban { Paths.drop(id) } else { dropLastPlayed(); lastPlayed = id }
        save()
        kick()
    }

    /// Report a set to YouTube's watch history after real listening (10 min) or a love.
    /// Once per set, only with `markWatched` on and personal cookies configured. Skips and bans never count.
    func noteListening(_ id: String, seconds: Double) {
        if seconds >= 600 { markWatched(id) }
    }

    /// A failed report (offline, cookies) is retried after 10 minutes, not on every position save.
    private var markRetryAfter: [String: Date] = [:]

    func markWatched(_ id: String) {
        if let t = markRetryAfter[id], Date() < t { return }
        guard config.markWatched, let browser = config.cookiesFromBrowser, !browser.isEmpty else { return }
        guard !(state.watchedMarked ?? []).contains(id), !state.banned.contains(id) else { return }
        guard let spec = try? CookieSpec.parse(browser) else { log("mark watched skipped: invalid cookiesFromBrowser \"\(browser)\""); return }
        state.watchedMarked = (state.watchedMarked ?? []) + [id]
        let exe = ytdlpExe, name = title(id)
        Task {
            let args = ["--no-update", "--no-warnings", "--skip-download", "--mark-watched",
                        "--cookies-from-browser", spec.cli, "https://www.youtube.com/watch?v=\(id)"]
            do {
                let (_, err, code) = try await YT.runProcess(exe, args)
                if code == 0 { log("marked watched on YouTube: \(name)") }
                else {
                    log("mark watched failed (\(code)): \(err.suffix(200)); retry in 10 min")
                    markRetryAfter[id] = Date().addingTimeInterval(600)
                    state.watchedMarked?.removeAll { $0 == id }
                }
            } catch {
                log("mark watched failed: \(error); retry in 10 min")
                markRetryAfter[id] = Date().addingTimeInterval(600)
                state.watchedMarked?.removeAll { $0 == id }
            }
        }
    }

    func love(_ id: String) {
        guard !state.loved.contains(id) else { return }
        state.loved.append(id)
        markWatched(id)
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

    /// A set to play right away from YouTube (first run). Records its metadata and starts caching it.
    func stream(_ id: String) async throws -> YT.Stream {
        let t0 = Date()
        var s: YT.Stream
        do {
            s = try await yt.streamInfo(id)
            s.playlist = try await HLS.playlist(for: s.url, headers: s.headers)
        } catch {
            log("can't stream \(id): \(error)")
            throw error
        }
        log(String(format: "stream of %@ ready in %.1fs", title(id), Date().timeIntervalSince(t0)))
        state.tracks[id] = s.track
        cacheInBackground(id)
        return s
    }

    /// Downloads a set that plays from its stream, so a restart resumes it from disk. Doesn't queue it.
    func cacheInBackground(_ id: String) {
        guard !inFlight.contains(id), !FileManager.default.fileExists(atPath: Paths.audio(id).path) else { return }
        inFlight.insert(id)
        Task {
            defer { inFlight.remove(id) }
            do { _ = try await yt.downloadAudio(id); log("cached the streamed set \(title(id))") }
            catch { log("caching \(id) failed: \(error)") }
        }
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
            let (kind, reason) = YT.classify(error)
            switch kind {
            case .permanent: return "Can't fetch that video: \(reason)"
            case .botCheck, .throttled: return "YouTube is blocking downloads right now: \(reason)"
            case .transient: return "Couldn't fetch that video: \(reason)"
            }
        }
    }

    /// Make a new seed audible soon: fetch its mix now (bypassing the refill gates) and put
    /// its best sets right after your explicit picks, instead of behind 20h of queue.
    func steer(_ seed: String, count: Int = 2) {
        Task { await steerNow(seed, count: count) }
    }

    @discardableResult
    func steerNow(_ seed: String, count: Int, attempt: Int = 1) async -> [Track] {
        var promoted: [Track] = []
        do {
            setActivity("Steering toward \(title(seed).prefix(30))…")
            let r = await recommendations(for: seed)
            if r.failed { throw YTError.failed(0, "no recommendations for \(seed)") }
            state.seedFetchedAt[seed] = Date()
            let ex = excluded()
            var picks: [Track] = []
            for (idx, t) in r.sets.enumerated() {
                state.pool[t.id, default: 0] += 3 * (1 + 1 / (1 + Double(idx) / 5))
                if picks.count < count, !ex.contains(t.id) { picks.append(t) }
            }
            log("steer \(title(seed)): \(r.sets.count) sets, \(ex.count) excluded, promoting \(picks.map { $0.title.prefix(40) })")
            // The Mix fallback differs per request; some are all short tracks. Try once more.
            if picks.isEmpty && attempt < 2 {
                try? await Task.sleep(for: .seconds(2))
                return await steerNow(seed, count: count, attempt: attempt + 1)
            }
            if picks.isEmpty {
                // Nothing usable: find sets by the artists in the Mix instead.
                let found = await setsByArtists(in: r.mixItems, weight: 3)
                let ex2 = excluded()
                picks = Array(found.filter { !ex2.contains($0.id) }.prefix(count))
                log("steer \(title(seed)) via artists: promoting \(picks.map { $0.title.prefix(40) })")
            }
            // Claim every pick before the first download, or tick() could grab pick 2 while pick 1 downloads.
            for t in picks { state.pool[t.id] = nil; inFlight.insert(t.id) }
            for t in picks {
                do {
                    _ = try await yt.downloadAudio(t.id)
                    if !state.banned.contains(t.id) { insertAfterPicks(t.id); promoted.append(t) }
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
        return promoted
    }

    /// Mixes of melodic sets often contain only single tracks. Take the most frequent artists
    /// in those tracks and search YouTube for their live/DJ sets. Adds results to the pool.
    func setsByArtists(in items: [Track], weight: Double, maxArtists: Int = 3) async -> [Track] {
        var counts: [String: Int] = [:]
        var display: [String: String] = [:]
        for t in items {
            var names: [String] = []
            if let ch = t.channel, ch.hasSuffix(" - Topic") { names.append(String(ch.dropLast(8))) }
            if let r = t.title.range(of: " - ") { names.append(String(t.title[..<r.lowerBound])) }
            for raw in names {
                // "Ben Böhmer & Nils Hoffmann feat. X" -> "Ben Böhmer"
                var a = raw
                for sep in [" & ", ", ", " x ", " X ", " feat", " ft.", " vs", " b2b ", " (", " ["] {
                    if let r = a.range(of: sep) { a = String(a[..<r.lowerBound]) }
                }
                a = a.trimmingCharacters(in: .whitespacesAndNewlines)
                guard a.count >= 2, a.count <= 40 else { continue }
                let key = a.lowercased()
                counts[key, default: 0] += 1
                display[key] = a
            }
        }
        let now = Date()
        let artists = counts
            .filter { searchedArtists[$0.key].map { now.timeIntervalSince($0) > 24 * 3600 } ?? true }
            .sorted { $0.value > $1.value }
            .prefix(maxArtists)
            .compactMap { display[$0.key] }
        var found: [Track] = []
        for a in artists {
            searchedArtists[a.lowercased()] = now
            setActivity("Looking for \(a) sets…")
            do {
                let results = try await yt.list("ytsearch10:\(a) live set", limit: 10)
                // Keep sets that actually feature the artist in the title.
                let hits = results.filter { acceptable($0) && $0.title.lowercased().contains(a.lowercased()) }
                for (i, t) in hits.enumerated() {
                    state.tracks[t.id] = t
                    state.pool[t.id, default: 0] += weight * (1 + 1 / (1 + Double(i) / 5))
                    found.append(t)
                }
                log("artist \(a): \(hits.count) sets")
            } catch {
                log("artist search failed \(a): \(error)")
            }
        }
        save()
        return found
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
        backfillTracklists()
        Task { [weak self] in
            while let self {
                await self.tick()
                // Slack lets macOS bundle this wakeup with others; kick() runs a tick at once when needed.
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(30))
            }
        }
    }

    /// Run a tick now (e.g. after a skip), unless one is already running.
    func kick() { Task { await tick() } }

    func tick() async {
        reloadConfigIfChanged()
        guard !busy else { return }
        busy = true
        defer { busy = false; if online { setActivity(cachedHours >= config.minCachedHours ? "Idle" : rawActivity) } }

        if !online { setActivity("Offline"); return }
        if let problem = dependencyProblem() {
            setActivity("Setup needed: \(problem)")
            return
        }
        await refreshPlaylistsIfNeeded()

        if !filling && cachedHours < config.minCachedHours { filling = true }
        while filling && cachedHours < config.maxCachedHours {
            if !online { setActivity("Offline"); return }
            if let until = downloadPausedUntil, Date() < until {
                setActivity("Downloads paused until \(until.formatted(date: .omitted, time: .shortened)): \(pauseReason)")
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
                consecutiveFailures = 0; backoffStep = 0; downloadPausedUntil = nil
                if state.banned.contains(next) {
                    try? FileManager.default.removeItem(at: Paths.audio(next))
                } else {
                    state.queue.append(next)
                    log(String(format: "cached %@ (%.1fh ready)", t?.title ?? next, cachedHours))
                }
            } catch {
                let (kind, reason) = YT.classify(error)
                log("download failed (\(kind)) \(next): \(error)")
                if kind == .permanent {
                    state.banned.insert(next) // gone for good: stop trying
                    log("banned \(t?.title ?? next): \(reason)")
                } else {
                    state.pool[next] = 0.5 // retry later, low priority; never banned for this
                    consecutiveFailures += 1
                    if kind == .botCheck { pause(60 * 60, reason) }
                    else if kind == .throttled { pause(10 * 60, reason) }
                    else if consecutiveFailures >= 3 {
                        pause(min(30, 2 * pow(2, Double(backoffStep))) * 60, reason)
                        backoffStep += 1
                    }
                }
            }
            save()
            onChange?()
            if downloadPausedUntil.map({ Date() < $0 }) ?? false { continue }
            try? await Task.sleep(for: .seconds(3))
        }
        if cachedHours >= config.maxCachedHours { filling = false }
    }

    private func pause(_ seconds: TimeInterval, _ reason: String) {
        downloadPausedUntil = Date().addingTimeInterval(seconds)
        pauseReason = reason
        consecutiveFailures = 0
        log("pausing downloads for \(Int(seconds / 60)) min: \(reason)")
        setActivity("Downloads paused for \(Int(seconds / 60)) min: \(reason)")
    }

    func setActivity(_ s: String) {
        guard s != rawActivity else { return }
        rawActivity = s
        onChange?()
    }

    // MARK: candidates

    private func excluded() -> Set<String> {
        // Playlist sets are ones you already know: use them to steer, not to replay.
        var s = state.banned.union(state.history).union(state.queue).union(state.playlistSeeds).union(inFlight)
        if let c = state.current { s.insert(c) }
        return s
    }

    /// Pool entries that could be downloaded now. Re-checked against the current rules, so
    /// tightening the filter (or banning a channel) also cleans what was collected before.
    private func eligiblePool() -> [String] {
        let ex = excluded()
        return state.pool.keys.filter { id in
            guard !ex.contains(id), let t = state.tracks[id] else { return false }
            return acceptable(t) && !isDuplicateOfKnown(t)
        }
    }

    private func bestCandidate() -> String? {
        eligiblePool().max { rank($0) < rank($1) }
    }

    /// Candidates in pick order, for `setradio candidates`.
    func rankedCandidates() -> [(Track, Double)] {
        eligiblePool().compactMap { id in state.tracks[id].map { ($0, rank(id)) } }.sorted { $0.1 > $1.1 }
    }

    /// Length, deny words and quality. Your own picks (`next`, `playnow`) skip this.
    func acceptable(_ t: Track) -> Bool {
        rejection(t) == nil
    }

    /// Why a set would not be queued, or nil if it would.
    func rejection(_ t: Track) -> String? {
        guard t.duration >= config.minSetMinutes * 60, t.duration <= config.maxSetMinutes * 60 else {
            return t.duration == 0 ? "unknown length (live stream?)" : "length \(fmtDuration(t.duration)) outside \(Int(config.minSetMinutes))-\(Int(config.maxSetMinutes)) min"
        }
        if let w = Quality.denyHit(t, hard: config.denyWords, soft: config.softDenyWords, ctx: qualityCtx()) { return "deny word \"\(w)\"" }
        let q = quality(t)
        if q.score < config.minQuality {
            return "quality \(Int(q.score)) < \(Int(config.minQuality)): " + (q.reasons.isEmpty ? "nothing marks it as a real set" : q.reasons.joined(separator: ", "))
        }
        return nil
    }

    // MARK: quality

    private var qctxCache: (Date, QualityContext)?

    private func qualityCtx() -> QualityContext {
        if qctxCache == nil || Date().timeIntervalSince(qctxCache!.0) > 10 {
            qctxCache = (Date(), Engine.qualityContext(config: config, state: state))
        }
        return qctxCache!.1
    }

    func quality(_ t: Track) -> QualityVerdict { Quality.rate(t, qualityCtx()) }

    private func noteChannelBan(_ id: String) {
        var counts = state.bannedChannels ?? [:]
        for c in Quality.channelPieces(state.tracks[id]?.channel) { counts[c, default: 0] += 1 }
        state.bannedChannels = counts
        qctxCache = nil
    }

    /// Ranking: recommendation score, boosted up to 2x by quality.
    func rank(_ id: String) -> Double {
        let base = state.pool[id] ?? 0
        guard let t = state.tracks[id] else { return base }
        return base * (1 + 0.15 * min(max(quality(t).score, 0), 7))
    }

    /// Already have this set under another upload (reuploads are common for big sets)?
    private func isDuplicateOfKnown(_ t: Track) -> Bool {
        var known = state.queue + state.history.suffix(300) + state.playlistSeeds
        if let c = state.current { known.append(c) }
        known.append(contentsOf: inFlight)
        return known.contains { k in state.tracks[k].map { Quality.isDuplicate(t, of: $0) } ?? false }
    }

    nonisolated static func denyHit(_ title: String, _ words: [String]) -> String? {
        let title = title.lowercased()
        return words.first { w in
            title.range(of: "\\b" + NSRegularExpression.escapedPattern(for: w.lowercased()) + "\\b", options: .regularExpression) != nil
        }
    }

    nonisolated static func readConfig() -> Config {
        (try? Data(contentsOf: Paths.config)).flatMap { try? JSONDecoder.iso.decode(Config.self, from: $0) } ?? Config()
    }

    nonisolated static func readState() -> State {
        (try? Data(contentsOf: Paths.state)).flatMap { try? JSONDecoder.iso.decode(State.self, from: $0) } ?? State()
    }

    /// Trusted = built-in series + config + channels of sets you loved or playlisted.
    /// Blocked = config + channels with 2+ bans (unless you trusted them in config).
    nonisolated static func qualityContext(config: Config, state: State) -> QualityContext {
        let explicit = Set((Quality.defaultTrustedChannels + config.trustedChannels).map { $0.lowercased() })
        var trusted = explicit
        for id in state.loved + state.playlistSeeds {
            if let t = state.tracks[id] { trusted.formUnion(Quality.channelPieces(t.channel)) }
        }
        var blocked = Set(config.blockedChannels.map { $0.lowercased() })
        for (c, n) in state.bannedChannels ?? [:] where n >= 2 && !explicit.contains(c) { blocked.insert(c) }
        trusted.subtract(blocked)
        return QualityContext(explicit: Set(config.trustedChannels.map { $0.lowercased() }).subtracting(blocked),
                              trusted: trusted, blocked: blocked)
    }

    /// Seeds, weighted: loved 3, finished 2, config/playlist 1. Least-recently-fetched first.
    private func pickSeeds(_ n: Int) -> [(String, Double)] {
        var w: [String: Double] = [:]
        for s in config.seeds { if let id = videoID(from: s) { w[id] = max(w[id] ?? 0, 1) } }
        for id in state.playlistSeeds { w[id] = max(w[id] ?? 0, 1) }
        for id in state.finished.suffix(40) { w[id] = max(w[id] ?? 0, 2) }
        for id in state.loved { w[id] = 3 }
        // What's playing now seeds too: YouTube's autoplay chain continues from it.
        if let c = state.current { w[c] = max(w[c] ?? 0, 2) }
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

    func refillPool() async {
        if let f = lastFetchFailure, Date().timeIntervalSince(f) < 120 { return }
        var seeds = pickSeeds(3)
        if seeds.isEmpty {
            // Everything fetched recently: allow re-fetching the oldest (recommendations change).
            state.seedFetchedAt = [:]
            seeds = pickSeeds(3)
        }
        for (seed, weight) in seeds {
            setActivity("Asking YouTube what plays after \(title(seed).prefix(30))…")
            let r = await recommendations(for: seed)
            if r.failed { lastFetchFailure = Date(); continue }
            state.seedFetchedAt[seed] = Date()
            // Config seeds are fair game to play too (you may not have heard them).
            if let st = state.tracks[seed], acceptable(st), state.pool[seed] == nil, !excluded().contains(seed) {
                state.pool[seed] = weight
            }
            for (idx, t) in r.sets.enumerated() {
                // Consensus: sets recommended after several seeds accumulate score.
                state.pool[t.id, default: 0] += weight * (1 + 1 / (1 + Double(idx) / 5))
            }
            if r.sets.isEmpty { _ = await setsByArtists(in: r.mixItems, weight: weight) }
        }
        save()
    }

    struct Recommendations {
        var sets: [Track] = []      // accepted, best first (autoplay pick first)
        var mixItems: [Track] = []  // raw Mix listing, for the artist fallback
        var failed = false
    }

    /// What YouTube plays after `seed`: its Up Next column (the autoplay chain), falling back to
    /// the seed's Mix when Up Next has fewer than 3 usable sets.
    func recommendations(for seed: String) async -> Recommendations {
        var r = Recommendations()
        var upNextOK = false
        do {
            let cookies = await personalCookies()
            let (auto, items, signedIn) = try await YT.upNext(for: seed, cookieHeader: cookies)
            upNextOK = true
            if !upNextHealth.isOK { log("Up Next parses again") }
            upNextHealth = .ok
            if cookies != nil && !signedIn {
                recommendationMode = "anonymous (cookies sent but YouTube says signed out)"
                cookieFetchedAt = nil // re-read next time
            }
            var ordered = items.filter { $0.id != seed }
            if let a = auto, let i = ordered.firstIndex(where: { $0.id == a }) { ordered.insert(ordered.remove(at: i), at: 0) }
            for t in ordered { consider(t, into: &r) }
            log("up next of \(title(seed))\(signedIn ? " (signed in)" : ""): \(items.count) videos, \(r.sets.count) sets pass")
        } catch {
            log("up next failed for \(seed): \(error)")
            if case .layout = error as? YTError { upNextHealth = .mixOnly("YouTube page changed?") }
        }
        if r.sets.count < 3 {
            do {
                let items = try await yt.mix(for: seed)
                r.mixItems = items
                if let first = items.first, first.id == seed { remember(first) }
                let before = r.sets.count
                for t in items where t.id != seed && !r.sets.contains(where: { $0.id == t.id }) { consider(t, into: &r) }
                log("mix of \(title(seed)): \(items.count) items, \(r.sets.count - before) more sets pass")
            } catch {
                log("mix fetch failed for \(seed): \(error)")
                if !upNextOK { r.failed = true }
            }
        }
        return r
    }

    private func consider(_ t: Track, into r: inout Recommendations) {
        remember(t)
        let merged = state.tracks[t.id] ?? t
        if let why = rejection(merged) {
            // Single tracks are obvious; only keep the interesting rejections for `filtered`.
            guard !why.hasPrefix("length") else { return }
            recentRejected.removeAll { $0.0.id == t.id }
            recentRejected.append((merged, why))
            if recentRejected.count > 150 { recentRejected.removeFirst(recentRejected.count - 150) }
        } else if isDuplicateOfKnown(merged) {
            recentRejected.append((merged, "same set as one you already have (reupload)"))
        } else {
            r.sets.append(merged)
        }
    }

    /// Recently dropped recommendations and why (in memory; `setradio filtered`).
    private(set) var recentRejected: [(Track, String)] = []

    /// Store metadata without losing what Up Next told us (Mix listings lack badge/views/age).
    private func remember(_ t: Track) {
        var t = t
        if let old = state.tracks[t.id] {
            t.verified = t.verified ?? old.verified
            t.views = t.views ?? old.views
            t.ageDays = t.ageDays ?? old.ageDays
            t.channel = t.channel ?? old.channel
            if t.duration == 0 { t.duration = old.duration }
        }
        state.tracks[t.id] = t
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
