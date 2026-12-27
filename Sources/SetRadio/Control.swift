import AppKit
import Foundation

// Agent interface: the running app listens on a Unix socket (owner-only, no network port).
// The same binary run with a subcommand is the client:  setradio status | queue | next <url> | ...
// Protocol: one JSON line in {"cmd": "...", "args": [...]}, one JSON document out
// {"ok": true, "result": ...} or {"ok": false, "error": "..."}.

enum ControlPaths {
    static var socket: String { Paths.home.appendingPathComponent("control.sock").path }
}

struct CommandSpec {
    let name: String
    let args: String
    let help: String
}

/// Single source of truth for the command list (help output, CLI routing, docs).
let commandSpecs: [CommandSpec] = [
    .init(name: "help", args: "", help: "This list, as JSON."),
    .init(name: "version", args: "", help: "App version and build (answered locally)."),
    .init(name: "doctor", args: "", help: "Check tools, data folder, config, login and Up Next; prints a fix per problem. Works without the app; never starts it. Paste the output into bug reports."),
    .init(name: "status", args: "", help: "Playing state, current set with position, cache hours, activity."),
    .init(name: "queue", args: "[limit=20]", help: "Downloaded sets in play order."),
    .init(name: "history", args: "[limit=20]", help: "Recently played, newest first, with finished/loved/banned flags."),
    .init(name: "candidates", args: "[limit=20]", help: "Next sets to download, best first: rank (recommendation x quality) and quality score."),
    .init(name: "filtered", args: "[limit=20]", help: "Recommendations the filters dropped, with the reason. Use to tune minQuality/trustedChannels."),
    .init(name: "upnext", args: "[id|url]", help: "What YouTube plays after a set (default: current), after filters, and whether the fetch was signed in. Changes nothing."),
    .init(name: "why", args: "<id|url>", help: "Quality score of a set, rule by rule, and whether it would be queued."),
    .init(name: "seeds", args: "", help: "What steers recommendations: config seeds, playlists, loved, finished."),
    .init(name: "play", args: "", help: "Start or resume playback."),
    .init(name: "pause", args: "", help: "Pause (position is saved)."),
    .init(name: "toggle", args: "", help: "Play/pause."),
    .init(name: "skip", args: "", help: "Next set, no penalty."),
    .init(name: "ban", args: "[id|url]", help: "Never play or seed from this set. Default: current set (also skips)."),
    .init(name: "unban", args: "<id|url>", help: "Undo a ban."),
    .init(name: "love", args: "[id|url]", help: "Strong seed; fetches its mix now and queues its best match next. Default: current set."),
    .init(name: "unlove", args: "<id|url>", help: "Remove from loved seeds."),
    .init(name: "next", args: "<url|id>", help: "Download this set now and play it after the current one (waits for the download)."),
    .init(name: "playnow", args: "<url|id>", help: "Like next, then skip to it immediately."),
    .init(name: "seed", args: "<url>", help: "Steer: a video becomes a loved seed (its best matches queued next); a playlist adds all its sets as seeds."),
    .init(name: "search", args: "<query...>", help: "Search YouTube for sets (length/deny filters applied). Does not queue; pipe ids into `next`."),
    .init(name: "remove", args: "<id>", help: "Drop a set from the queue without banning it."),
    .init(name: "move", args: "<id> <index>", help: "Reorder the queue (0 = next up)."),
    .init(name: "seek", args: "<seconds>", help: "Seek to an absolute position in the current set."),
    .init(name: "jump", args: "<±seconds>", help: "Seek relative to the current position."),
    .init(name: "login", args: "[browser[+keyring][:profile][::container]] [--check]", help: "Personal recommendations: read your YouTube login from a browser (brave, chrome, edge, firefox, safari, ...). Switching asks you in a dialog first. --check tests without switching."),
    .init(name: "logout", args: "", help: "Back to anonymous recommendations (stops reading browser cookies)."),
    .init(name: "config", args: "[key [json-value]]", help: "Show config, one key, or set a key live (value parsed as JSON, else string). Not settable here: cookiesFromBrowser (use login/logout), ytdlpPath, markWatched (edit config.json)."),
    .init(name: "save", args: "", help: "Save the song playing now (the moment is kept even if no tracklist names it)."),
    .init(name: "unsave", args: "", help: "Undo the latest save."),
    .init(name: "songs", args: "[recent|heard|saved] [limit=30]", help: "Your song library from the tracklists of sets you played: what you heard and saved, with links."),
    .init(name: "tracklist", args: "[id|url]", help: "Tracklist of a set (default: current), from its description or comments."),
    .init(name: "export", args: "[csv|md]", help: "Write the song library to a file in the data folder and print its path."),
    .init(name: "refill", args: "", help: "Run the cache/refill loop now."),
    .init(name: "log", args: "[lines=50]", help: "Tail of the app log."),
    .init(name: "quit", args: "", help: "Save state and quit the app."),
]

// MARK: - command handling (inside the app)

@MainActor
final class Control {
    let engine: Engine
    let player: Player

    init(engine: Engine, player: Player) {
        self.engine = engine
        self.player = player
    }

    struct Failure: Error { let message: String }

    func handle(_ data: Data) async -> Data {
        var reply: [String: Any]
        do {
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let cmd = obj["cmd"] as? String else { throw Failure(message: "expected {\"cmd\": ..., \"args\": [...]}") }
            let args = (obj["args"] as? [Any])?.map { "\($0)" } ?? []
            // Widgets read status and queue every minute: logging those would only fill the log.
            if !["status", "queue", "history", "why", "doctor", "version", "songs", "tracklist"].contains(cmd) {
                log("cli: \(cmd) \(args.joined(separator: " "))")
            }
            reply = ["ok": true, "result": try await run(cmd, args)]
        } catch let f as Failure {
            reply = ["ok": false, "error": f.message]
        } catch {
            reply = ["ok": false, "error": "\(error)"]
        }
        return (try? JSONSerialization.data(withJSONObject: reply, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    private func id(_ args: [String], _ i: Int = 0, defaultCurrent: Bool = false) throws -> String {
        if i < args.count {
            guard let v = videoID(from: args[i]) else { throw Failure(message: "not a YouTube video id or URL: \(args[i])") }
            return v
        }
        if defaultCurrent, let c = player.currentID { return c }
        throw Failure(message: defaultCurrent ? "nothing is playing; pass an id" : "missing id/url argument")
    }

    private func limit(_ args: [String], _ i: Int = 0, _ d: Int = 20) -> Int {
        i < args.count ? (Int(args[i]) ?? d) : d
    }

    func trackDict(_ id: String) -> [String: Any] {
        var d: [String: Any] = ["id": id, "url": "https://www.youtube.com/watch?v=\(id)"]
        if let t = engine.state.tracks[id] {
            d["title"] = t.title
            d["duration_s"] = Int(t.duration)
            if let c = t.channel { d["channel"] = c }
        }
        return d
    }

    func songDict(_ s: Song) -> [String: Any] {
        var d: [String: Any] = ["name": s.name, "saved": s.saved, "plays": s.plays, "skips": s.skips,
                                "sets": s.sets.count, "set_id": s.set, "set_title": s.setTitle,
                                "position_s": Int(s.position), "listen": s.listenURL.absoluteString]
        if let u = s.beatport { d["beatport"] = u.absoluteString }
        if let u = s.bandcamp { d["bandcamp"] = u.absoluteString }
        if let u = s.appleMusic { d["apple_music"] = u.absoluteString }
        return d
    }

    func status() -> [String: Any] {
        var s: [String: Any] = [
            "playing": player.isPlaying,
            "waiting_for_download": player.waitingToPlay,
            "cached_hours": (engine.cachedHours * 10).rounded() / 10,
            "queue_count": engine.state.queue.count,
            "activity": engine.activity,
            "recommendations": engine.recommendationMode,
            "up_next": engine.upNextHealth.description,
            "data_dir": Paths.home.path,
        ]
        if let id = player.currentID {
            var cur = trackDict(id)
            cur["position_s"] = Int(player.elapsed)
            cur["loved"] = engine.isLoved(id)
            if let c = player.currentCue, let name = c.name {
                cur["song"] = ["name": name, "start_s": Int(c.start)] as [String: Any]
            }
            s["current"] = cur
        }
        return s
    }

    private func run(_ cmd: String, _ a: [String]) async throws -> Any {
        switch cmd {
        case "help":
            return commandSpecs.map { ["cmd": $0.name, "args": $0.args, "help": $0.help] }
        case "status":
            return status()
        case "queue":
            return engine.state.queue.prefix(limit(a)).enumerated().map { i, id in trackDict(id).merging(["index": i]) { $1 } }
        case "history":
            return engine.state.history.reversed().prefix(limit(a)).map { id in
                trackDict(id).merging([
                    "finished": engine.state.finished.contains(id),
                    "loved": engine.isLoved(id),
                    "banned": engine.state.banned.contains(id),
                ]) { $1 }
            }
        case "candidates":
            return engine.rankedCandidates().prefix(limit(a)).map { t, rank in
                trackDict(t.id).merging(["score": (rank * 100).rounded() / 100, "quality": engine.quality(t).score]) { $1 }
            }
        case "filtered":
            // Pool entries the current rules now reject, then recent recommendations that never got in.
            let ex = engine.state.banned.union(engine.state.history).union(engine.state.queue)
            var dropped: [[String: Any]] = engine.state.pool.sorted { $0.value > $1.value }.compactMap { id, _ in
                guard !ex.contains(id), let t = engine.state.tracks[id], let why = engine.rejection(t) else { return nil }
                return trackDict(id).merging(["reason": why]) { $1 }
            }
            var seen = Set(dropped.compactMap { $0["id"] as? String })
            for (t, why) in engine.recentRejected.reversed() where !seen.contains(t.id) {
                seen.insert(t.id)
                var d: [String: Any] = ["id": t.id, "url": "https://www.youtube.com/watch?v=\(t.id)", "title": t.title,
                                        "duration_s": Int(t.duration), "reason": why]
                if let c = t.channel { d["channel"] = c }
                dropped.append(d)
            }
            return Array(dropped.prefix(limit(a)))
        case "upnext":
            let v = try id(a, defaultCurrent: true)
            let r = await engine.recommendations(for: v)
            if r.failed { throw Failure(message: "couldn't fetch recommendations for \(v)") }
            return ["seed": trackDict(v), "recommendations": engine.recommendationMode,
                    "sets": r.sets.map { t in trackDict(t.id).merging(["quality": engine.quality(t).score]) { $1 } }]
        case "why":
            let v = try id(a)
            if engine.state.tracks[v] == nil, let meta = try? await engine.yt.list("https://www.youtube.com/watch?v=\(v)", limit: 1).first {
                engine.state.tracks[v] = meta
            }
            guard let t = engine.state.tracks[v] else { throw Failure(message: "couldn't load \(v)") }
            let q = engine.quality(t)
            var where_ = "not seen yet"
            if engine.state.banned.contains(v) { where_ = "banned" }
            else if engine.state.current == v { where_ = "playing" }
            else if engine.state.queue.contains(v) { where_ = "queued" }
            else if engine.state.history.contains(v) { where_ = "played" }
            else if engine.state.pool[v] != nil { where_ = "candidate" }
            return trackDict(v).merging([
                "quality": q.score, "min_quality": engine.config.minQuality, "rules": q.reasons,
                "verdict": engine.rejection(t).map { "dropped: \($0)" } ?? "would be queued",
                "state": where_,
            ]) { $1 }
        case "seeds":
            return [
                "config_seeds": engine.config.seeds.compactMap { videoID(from: $0) }.map(trackDict),
                "playlists": engine.config.seedPlaylists,
                "playlist_sets": engine.state.playlistSeeds.map(trackDict),
                "loved": engine.state.loved.map(trackDict),
                "finished_recent": engine.state.finished.suffix(20).reversed().map(trackDict),
            ]
        case "play": player.play(); return status()
        case "pause": player.pause(); return status()
        case "toggle": player.toggle(); return status()
        case "skip": player.skip(); return status()
        case "ban":
            let v = try id(a, defaultCurrent: true)
            let info = trackDict(v) // before banning prunes its metadata
            if v == player.currentID { player.skip(ban: true) } else { engine.ban(v) }
            return ["banned": info]
        case "unban":
            let v = try id(a); engine.unban(v); return ["unbanned": v]
        case "save":
            guard let v = player.currentID else { throw Failure(message: "nothing is playing") }
            let pos = Int(player.elapsed)
            let name = player.saveSong()
            var r: [String: Any] = ["position_s": pos, "set": trackDict(v)]
            if let name { r["song"] = name }
            return r
        case "unsave":
            guard let m = engine.songs.unsave() else { throw Failure(message: "nothing saved yet") }
            return ["removed": engine.songs.book.savedCue(m)?.name ?? "\(m.setTitle) at \(fmtDuration(m.position))"]
        case "songs":
            let sort = a.first.flatMap(SongSort.init)
            if let first = a.first, sort == nil, Int(first) == nil { throw Failure(message: "usage: songs [recent|heard|saved] [limit]") }
            let n = a.last.flatMap(Int.init) ?? 30
            return engine.songs.book.library(sort ?? .recent).prefix(max(0, n)).map(songDict)
        case "tracklist":
            let v = try id(a, defaultCurrent: true)
            if engine.songs.needsTracklist(v) { await engine.songs.fetch(v, title: engine.title(v), ytdlp: engine.yt.exe) }
            guard let l = engine.songs.book.tracklists[v] else { throw Failure(message: "couldn't fetch the tracklist (or it is being fetched); try again shortly") }
            return ["set": trackDict(v), "source": l.source,
                    "tracks": l.cues.map { ["start_s": Int($0.start), "name": $0.name ?? "ID"] as [String: Any] }]
        case "export":
            let format = a.first ?? "csv"
            guard ["csv", "md"].contains(format) else { throw Failure(message: "usage: export [csv|md]") }
            let songs = engine.songs.book.library(.recent)
            let url = Paths.home.appendingPathComponent("library.\(format)")
            try (format == "csv" ? SongBook.csv(songs) : SongBook.markdown(songs)).write(to: url, atomically: true, encoding: .utf8)
            return ["path": url.path, "songs": songs.count]
        case "love":
            let v = try id(a, defaultCurrent: true)
            player.love(v)
            return ["loved": trackDict(v), "note": "its mix is being fetched; best match will be queued next"]
        case "unlove":
            let v = try id(a); engine.unlove(v); return ["unloved": v]
        case "next", "playnow":
            guard let link = a.first else { throw Failure(message: "missing url/id") }
            let msg = await engine.enqueueNext(fromText: link)
            guard let v = videoID(from: link), engine.state.queue.first == v || player.currentID == v else {
                throw Failure(message: msg)
            }
            if cmd == "playnow", player.currentID != v { player.playNow(v) }
            return ["message": msg, "set": trackDict(v)]
        case "seed":
            guard let link = a.first else { throw Failure(message: "missing url") }
            if playlistID(from: link) != nil {
                guard let msg = engine.addSeed(fromText: link) else { throw Failure(message: "not a playlist URL") }
                return ["message": msg]
            }
            let v = try id(a)
            if !engine.state.loved.contains(v) { engine.state.loved.append(v) }
            engine.state.banned.remove(v)
            let promoted = await engine.steerNow(v, count: 2)
            return ["seed": v, "queued_next": promoted.map { trackDict($0.id) }]
        case "search":
            guard !a.isEmpty else { throw Failure(message: "missing query") }
            return try await engine.searchSets(a.joined(separator: " ")).map { trackDict($0.id) }
        case "remove":
            let v = try id(a)
            guard engine.remove(v) else { throw Failure(message: "\(v) is not in the queue") }
            return ["removed": v]
        case "move":
            let v = try id(a)
            guard a.count > 1, let idx = Int(a[1]) else { throw Failure(message: "usage: move <id> <index>") }
            guard engine.move(v, to: idx) else { throw Failure(message: "\(v) is not in the queue") }
            return engine.state.queue.prefix(5).map(trackDict)
        case "seek", "jump":
            guard let x = a.first.flatMap(Double.init) else { throw Failure(message: "usage: \(cmd) <seconds>") }
            guard player.currentID != nil else { throw Failure(message: "nothing loaded") }
            cmd == "seek" ? player.seek(to: x) : player.jump(x)
            try? await Task.sleep(for: .milliseconds(300))
            return status()
        case "login":
            let rest = a.filter { $0 != "--check" }
            guard let browser = rest.first else {
                return ["browser": (engine.config.cookiesFromBrowser as Any?) ?? NSNull(), "recommendations": engine.recommendationMode,
                        "message": "Run `setradio login <browser>`: brave, chrome, chromium, edge, firefox, opera, safari, vivaldi. Add :\"Profile 1\" for another Chrome profile."]
            }
            let r = await engine.checkLogin(browser)
            guard r.ok else { throw Failure(message: r.message) }
            if !a.contains("--check") {
                if let e = engine.configProblem { throw Failure(message: "config.json has an error, so nothing was saved. Fix it first (setradio doctor): \(e)") }
                if engine.config.cookiesFromBrowser != browser, !confirmLogin(browser) {
                    throw Failure(message: "Not switched: Cancel was clicked in SetRadio's dialog. Recommendations stay \(engine.config.cookiesFromBrowser.map { "from \($0)" } ?? "anonymous").")
                }
                var c = engine.config; c.cookiesFromBrowser = browser
                engine.updateConfig(c); engine.retryCookies()
            }
            return ["browser": browser, "cookies": r.cookies, "switched": !a.contains("--check"), "message": r.message]
        case "logout":
            if let e = engine.configProblem { throw Failure(message: "config.json has an error, so nothing was saved. Fix it first (setradio doctor): \(e)") }
            var c = engine.config; c.cookiesFromBrowser = nil
            engine.updateConfig(c); engine.retryCookies()
            return ["message": "Recommendations are anonymous now. Nothing is read from your browser."]
        case "config":
            return try config(a)
        case "refill":
            engine.kick(); return status()
        case "log":
            return logTail(min(max(limit(a, 0, 50), 1), 5000))
        case "quit":
            player.savePosition(); engine.shutdown()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { unlink(ControlPaths.socket) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp?.terminate(nil); exit(0) }
            return ["quitting": true]
        default:
            throw Failure(message: "unknown command '\(cmd)'. Run `setradio help`.")
        }
    }


    /// Switching the cookie source lets SetRadio read another browser's login, so a person has to agree in a dialog.
    /// The CLI may be run by an agent or a script, so a terminal prompt is not enough.
    private func confirmLogin(_ browser: String) -> Bool {
        let alert = NSAlert()
        let name = browser.split(separator: ":").first.map { String($0).split(separator: "+").first.map(String.init) ?? browser } ?? browser
        alert.messageText = "Use your YouTube login from \(name.capitalized)?"
        let from = engine.config.cookiesFromBrowser.map { "It replaces the login from \($0). " } ?? ""
        alert.informativeText = "`setradio login \(browser)` asked for this. SetRadio will read your youtube.com cookies from \(name.capitalized) to get your personal Up Next. \(from)Click Cancel if you did not ask for it."
        alert.addButton(withTitle: "Use \(name.capitalized)")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
    private func config(_ a: [String]) throws -> Any {
        let data = try JSONEncoder.pretty.encode(engine.config)
        var dict = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        if dict["cookiesFromBrowser"] == nil { dict["cookiesFromBrowser"] = NSNull() } // show optional keys too
        guard let key = a.first else { return dict }
        guard dict.keys.contains(key) else {
            throw Failure(message: "unknown key '\(key)'. Keys: \(dict.keys.sorted().joined(separator: ", "))")
        }
        guard a.count > 1 else { return [key: dict[key] ?? NSNull()] }
        // These change what SetRadio executes or which of your accounts it touches. Any process of
        // this user can reach the socket, so they stay out of reach here (reading them is fine).
        if key == "cookiesFromBrowser" {
            throw Failure(message: "cookiesFromBrowser can only be changed with `setradio login <browser>` / `setradio logout`.")
        }
        if key == "ytdlpPath" || key == "markWatched" {
            throw Failure(message: "\(key) can't be set over the control socket. Edit config.json (menu: Edit settings…) and restart SetRadio.")
        }
        let raw = a[1...].joined(separator: " ")
        let value: Any = (try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed)) ?? raw
        dict[key] = value
        let newData = try JSONSerialization.data(withJSONObject: dict)
        if let e = engine.configProblem { throw Failure(message: "config.json has an error, so nothing was saved. Fix it first (setradio doctor): \(e)") }
        do {
            engine.updateConfig(try JSONDecoder.iso.decode(Config.self, from: newData))
        } catch {
            throw Failure(message: "invalid value for \(key): \(error)")
        }
        return [key: value]
    }
}

// MARK: - Unix socket server

final class ControlServer {
    private let path: String
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private let handler: @MainActor (Data) async -> Data

    init(path: String, handler: @escaping @MainActor (Data) async -> Data) {
        self.path = path
        self.handler = handler
    }

    func start() {
        signal(SIGPIPE, SIG_IGN)
        unlink(path)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { log("control: socket() failed"); return }
        var addr = unixAddress(path)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { log("control: bind failed (\(errno)) at \(path)"); close(fd); return }
        chmod(path, 0o600) // only this user can talk to the player
        listen(fd, 16)
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global())
        src.setEventHandler { [weak self] in
            guard let self else { return }
            let c = accept(self.fd, nil, nil)
            if c >= 0 { self.serve(c) }
        }
        src.resume()
        source = src
        log("control: listening on \(path)")
    }

    private func serve(_ c: Int32) {
        DispatchQueue.global().async {
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while data.count < 1_000_000 {
                let n = read(c, &buf, buf.count)
                if n <= 0 { break }
                data.append(buf, count: n)
                if buf[..<n].contains(10) { break }
            }
            Task { @MainActor in
                let out = await self.handler(data)
                DispatchQueue.global().async {
                    writeAll(c, out + Data([10]))
                    close(c)
                }
            }
        }
    }
}

private func unixAddress(_ path: String) -> sockaddr_un {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let bytes = Array(path.utf8)
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        for (i, b) in bytes.enumerated() where i < buf.count - 1 { buf[i] = b }
    }
    return addr
}

private func writeAll(_ fd: Int32, _ data: Data) {
    data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
        var off = 0
        while off < raw.count {
            let n = write(fd, raw.baseAddress! + off, raw.count - off)
            if n <= 0 { break }
            off += n
        }
    }
}

// MARK: - CLI client

enum CLI {
    /// Privacy settings named in an error become a clickable link in terminals that support OSC 8 (iTerm2, Ghostty, Terminal on macOS 15+).
    static func linkify(_ s: String) -> String {
        guard isatty(2) == 1 else { return s }
        var out = s
        for (text, url) in SettingsLink.all where out.contains(text) {
            out = out.replacingOccurrences(of: text, with: "\u{1B}]8;;\(url)\u{1B}\\\(text)\u{1B}]8;;\u{1B}\\")
            break // the longer phrase contains the shorter one
        }
        return out
    }

    static func isCommand(_ s: String) -> Bool { commandSpecs.contains { $0.name == s } || s == "--help" || s == "-h" }

    /// Sends the command to the running app (launching it if needed), prints the result, exits.
    /// Plain text by default; `--json` anywhere in the arguments prints the raw JSON reply.
    static func run(_ argvIn: [String]) -> Never {
        let json = argvIn.contains("--json")
        let argv = argvIn.filter { $0 != "--json" }
        var cmd = argv[0]
        if cmd == "--help" || cmd == "-h" { cmd = "help" }
        if cmd == "help" { // answered locally: no need to start the app
            let list = commandSpecs.map { ["cmd": $0.name, "args": $0.args, "help": $0.help] }
            if json {
                let out = try! JSONSerialization.data(withJSONObject: ["ok": true, "result": list], options: [.prettyPrinted, .sortedKeys])
                FileHandle.standardOutput.write(out + Data([10]))
            } else {
                print(helpText())
            }
            exit(0)
        }
        if cmd == "version" { Doctor.version(json: json) }
        if cmd == "doctor" { Doctor.run(json: json) }
        let req = try! JSONSerialization.data(withJSONObject: ["cmd": cmd, "args": Array(argv.dropFirst())])
        var reply = send(req)
        // Only auto-start the real app; never for a custom SETRADIO_HOME (tests, daemons).
        let customHome = ProcessInfo.processInfo.environment["SETRADIO_HOME"] != nil
        if reply == nil, cmd != "quit", !customHome {
            // App not running: start it (menu-bar app) and retry for a few seconds.
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-g", "-b", "com.pascalwhoop.setradio"]
            try? p.run(); p.waitUntilExit()
            for _ in 0..<40 where reply == nil {
                usleep(250_000)
                reply = send(req)
            }
        }
        guard let reply else {
            FileHandle.standardError.write(json
                ? "{\"ok\": false, \"error\": \"SetRadio app is not running and could not be started\"}\n".data(using: .utf8)!
                : "error: SetRadio app is not running and could not be started\n".data(using: .utf8)!)
            exit(2)
        }
        let obj = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]
        let ok = obj?["ok"] as? Bool ?? false
        if json {
            FileHandle.standardOutput.write(reply)
        } else if !ok {
            FileHandle.standardError.write("error: \(CLI.linkify("\(obj?["error"] ?? "unreadable reply")"))\n".data(using: .utf8)!)
        } else {
            let text = Render.text(cmd, obj?["result"])
            if !text.isEmpty { print(text) }
        }
        exit(ok ? 0 : 1)
    }

    static func helpText() -> String {
        let w = commandSpecs.map { ($0.name + " " + $0.args).count }.max() ?? 20
        var lines = ["setradio: control the SetRadio menu-bar player", "",
                     "usage: setradio <command> [args] [--json]", ""]
        for c in commandSpecs {
            let sig = (c.name + " " + c.args).trimmingCharacters(in: .whitespaces)
            lines.append("  " + sig.padding(toLength: w + 2, withPad: " ", startingAt: 0) + c.help)
        }
        lines += ["", "IDs or YouTube URLs are accepted wherever an id is expected. Quote URLs.",
                  "List lines contain the 11-character video id; pass it to next/ban/move/remove.",
                  "--json prints {\"ok\": ..., \"result\"|\"error\": ...} for scripts."]
        return lines.joined(separator: "\n")
    }

    /// True if some instance (app or daemon) already serves this data dir's control socket.
    static func serverIsRunning() -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = unixAddress(ControlPaths.socket)
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        } == 0
    }

    static func send(_ req: Data, timeout: Int = 0) -> Data? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        if timeout > 0 { // a stuck app should not hang the caller
            var tv = timeval(tv_sec: timeout, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        }
        var addr = unixAddress(ControlPaths.socket)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { return nil }
        writeAll(fd, req + Data([10]))
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            out.append(buf, count: n)
        }
        return out.isEmpty ? nil : out
    }
}

// MARK: - plain-text rendering

enum Render {
    static func dur(_ v: Any?) -> String { fmtDuration(Double("\(v ?? 0)") ?? 0) }

    /// One line per set: "<id>  <duration>  <title> · <channel>" (+ extra columns).
    static func line(_ t: [String: Any], prefix: String = "", suffix: String = "") -> String {
        let id = t["id"] as? String ?? "?"
        let title = t["title"] as? String ?? "(unknown title)"
        let ch = (t["channel"] as? String).map { " · \($0)" } ?? ""
        let d = dur(t["duration_s"]).leftPad(7)
        return "\(prefix)\(id)  \(d)  \(title)\(ch)\(suffix)"
    }

    static func list(_ v: Any?, empty: String, prefix: (Int, [String: Any]) -> String = { _, _ in "" },
                     suffix: ([String: Any]) -> String = { _ in "" }) -> String {
        guard let arr = v as? [[String: Any]], !arr.isEmpty else { return empty }
        return arr.enumerated().map { i, t in line(t, prefix: prefix(i, t), suffix: suffix(t)) }.joined(separator: "\n")
    }

    static func status(_ r: [String: Any]) -> String {
        var out: [String] = []
        let playing = r["playing"] as? Bool ?? false
        let waiting = r["waiting_for_download"] as? Bool ?? false
        let state = waiting ? "Waiting for download" : playing ? "Playing" : "Paused"
        if let c = r["current"] as? [String: Any] {
            let ch = (c["channel"] as? String).map { " · \($0)" } ?? ""
            out.append("\(state): \(c["title"] as? String ?? "?")\(ch)")
            let loved = (c["loved"] as? Bool ?? false) ? "  ♥ loved" : ""
            out.append("  \(dur(c["position_s"])) / \(dur(c["duration_s"]))  \(c["id"] as? String ?? "")\(loved)")
            if let s = c["song"] as? [String: Any] { out.append("  ♪ \(s["name"] as? String ?? "")") }
        } else {
            out.append("\(state): nothing loaded")
        }
        let hours = r["cached_hours"].map { "\($0)" } ?? "?"
        out.append("  \(hours)h cached · \(r["queue_count"] ?? 0) sets queued · \(r["activity"] ?? "")")
        if let m = r["recommendations"] as? String { out.append("  recommendations: \(m)") }
        if let u = r["up_next"] as? String, u != "ok" { out.append("  recommendations: \(u)") }
        return out.joined(separator: "\n")
    }

    static func value(_ v: Any) -> String {
        if let s = v as? String { return s }
        if v is NSNull { return "(not set)" }
        if let d = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .withoutEscapingSlashes]) {
            return String(decoding: d, as: UTF8.self)
        }
        return "\(v)"
    }

    static func text(_ cmd: String, _ result: Any?) -> String {
        switch cmd {
        case "status", "play", "pause", "toggle", "skip", "seek", "jump", "refill":
            return (result as? [String: Any]).map(status) ?? ""
        case "save":
            let r = result as? [String: Any] ?? [:]
            let set = r["set"] as? [String: Any] ?? [:]
            if let s = r["song"] as? String { return "Saved: \(s)" }
            return "Saved this moment (\(dur(r["position_s"])) of \(set["title"] as? String ?? "the set")). No song name known."
        case "unsave":
            return "Removed: \((result as? [String: Any])?["removed"] ?? "")"
        case "songs":
            let songs = result as? [[String: Any]] ?? []
            if songs.isEmpty { return "No songs yet. They appear as you listen to sets with tracklists." }
            return songs.map { s in
                let heard = (s["plays"] as? Int ?? 0) > 1 ? "  ×\(s["plays"]!)" : ""
                return "\(s["saved"] as? Bool == true ? "♥" : " ") \(s["name"] ?? "")\(heard)\n      \(s["set_title"] ?? "")  \(s["listen"] ?? "")"
            }.joined(separator: "\n")
        case "tracklist":
            let r = result as? [String: Any] ?? [:]
            let tracks = r["tracks"] as? [[String: Any]] ?? []
            if tracks.isEmpty { return "No tracklist found in the description or comments." }
            return (["From the \(r["source"] ?? "")."] + tracks.map { "\(dur($0["start_s"]).leftPad(8))  \($0["name"] ?? "")" }).joined(separator: "\n")
        case "export":
            let r = result as? [String: Any] ?? [:]
            return "\(r["songs"] ?? 0) songs written to \(r["path"] ?? "")"
        case "queue":
            return list(result, empty: "Queue is empty.", prefix: { i, _ in "\(String(i).leftPad(2))  " })
        case "candidates":
            return list(result, empty: "No candidates yet.", prefix: { _, t in
                String(format: "%6.2f  q%+d  ", (t["score"] as? Double) ?? 0, Int((t["quality"] as? Double) ?? 0))
            })
        case "filtered":
            return list(result, empty: "Nothing filtered.", suffix: { t in "\n      ↳ \(t["reason"] as? String ?? "")" })
        case "upnext":
            guard let r = result as? [String: Any] else { return "" }
            var out = ["After: " + line(r["seed"] as? [String: Any] ?? [:]), "Recommendations: \(r["recommendations"] ?? "")"]
            out.append(list(r["sets"], empty: "  (nothing passed the filters)", prefix: { _, t in String(format: "  q%+d  ", Int((t["quality"] as? Double) ?? 0)) }))
            return out.joined(separator: "\n")
        case "why":
            guard let r = result as? [String: Any] else { return "" }
            var out = [line(r), "  quality \(Int((r["quality"] as? Double) ?? 0)) (min \(Int((r["min_quality"] as? Double) ?? 0))) · \(r["verdict"] ?? "") · \(r["state"] ?? "")"]
            out += (r["rules"] as? [String] ?? []).map { "    \($0)" }
            if (r["rules"] as? [String] ?? []).isEmpty { out.append("    (no rule matched)") }
            return out.joined(separator: "\n")
        case "search":
            return list(result, empty: "No sets found.")
        case "history":
            return list(result, empty: "Nothing played yet.", suffix: { t in
                var f: [String] = []
                if t["finished"] as? Bool == true { f.append("finished") }
                if t["loved"] as? Bool == true { f.append("♥") }
                if t["banned"] as? Bool == true { f.append("banned") }
                return f.isEmpty ? "" : "  [\(f.joined(separator: ", "))]"
            })
        case "seeds":
            guard let r = result as? [String: Any] else { return "" }
            var out: [String] = []
            for (key, label) in [("loved", "Loved (weight 3)"), ("finished_recent", "Finished recently (weight 2)"),
                                 ("playlist_sets", "From your playlists (weight 1)"), ("config_seeds", "Config seeds (weight 1)")] {
                let arr = r[key] as? [[String: Any]] ?? []
                out.append("\(label): \(arr.count)")
                out += arr.map { line($0, prefix: "  ") }
            }
            let pls = r["playlists"] as? [String] ?? []
            out.append("Playlists: \(pls.count)")
            out += pls.map { "  \($0)" }
            return out.joined(separator: "\n")
        case "move":
            return "Queue now starts with:\n" + list(result, empty: "(empty)", prefix: { i, _ in "\(String(i).leftPad(2))  " })
        case "log":
            return (result as? [String])?.joined(separator: "\n") ?? ""
        case "login", "logout":
            guard let r = result as? [String: Any] else { return "" }
            if let rec = r["recommendations"] { return "Recommendations: \(rec)\n\(r["message"] ?? "")" }
            let tail = (r["switched"] as? Bool) == true ? "\nRecommendations now come from your account." : ""
            return "\(r["message"] ?? "")\(tail)"
        case "config":
            guard let r = result as? [String: Any] else { return "" }
            return r.keys.sorted().map { "\($0) = \(value(r[$0]!))" }.joined(separator: "\n")
        case "next", "playnow":
            guard let r = result as? [String: Any] else { return "" }
            let set = (r["set"] as? [String: Any]).map { "\n" + line($0, prefix: "  ") } ?? ""
            return (cmd == "playnow" ? "Playing now." : (r["message"] as? String ?? "Queued.")).components(separatedBy: ":").first! + set
        case "seed":
            guard let r = result as? [String: Any] else { return "" }
            if let m = r["message"] as? String { return m + ". Its sets steer the next refills." }
            let q = r["queued_next"] as? [[String: Any]] ?? []
            return q.isEmpty ? "Seed added. No new sets found right now; it will steer later refills."
                             : "Seed added. Queued next:\n" + q.map { line($0, prefix: "  ") }.joined(separator: "\n")
        case "love":
            let t = (result as? [String: Any])?["loved"] as? [String: Any] ?? [:]
            return "♥ Loved. Its best match will play next.\n" + line(t, prefix: "  ")
        case "ban":
            let t = (result as? [String: Any])?["banned"] as? [String: Any] ?? [:]
            return "Banned. It won't play or steer again.\n" + line(t, prefix: "  ")
        case "unban", "unlove", "remove":
            let r = result as? [String: Any] ?? [:]
            return r.map { "\($0.key.capitalized): \(value($0.value))" }.joined(separator: "\n")
        case "quit":
            return "SetRadio quit (state saved)."
        default:
            return result.map(value) ?? ""
        }
    }
}

private extension String {
    func leftPad(_ n: Int) -> String { count >= n ? self : String(repeating: " ", count: n - count) + self }
}
