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
    .init(name: "status", args: "", help: "Playing state, current set with position, cache hours, activity."),
    .init(name: "queue", args: "[limit=20]", help: "Downloaded sets in play order."),
    .init(name: "history", args: "[limit=20]", help: "Recently played, newest first, with finished/loved/banned flags."),
    .init(name: "candidates", args: "[limit=20]", help: "Not-yet-downloaded candidates with scores (higher = more seeds agree)."),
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
    .init(name: "config", args: "[key [json-value]]", help: "Show config, one key, or set a key live (value parsed as JSON, else string)."),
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
            log("cli: \(cmd) \(args.joined(separator: " "))")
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

    func status() -> [String: Any] {
        var s: [String: Any] = [
            "playing": player.isPlaying,
            "waiting_for_download": player.waitingToPlay,
            "cached_hours": (engine.cachedHours * 10).rounded() / 10,
            "queue_count": engine.state.queue.count,
            "activity": engine.activity,
            "data_dir": Paths.home.path,
        ]
        if let id = player.currentID {
            var cur = trackDict(id)
            cur["position_s"] = Int(player.elapsed)
            cur["loved"] = engine.isLoved(id)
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
            return engine.state.pool.sorted { $0.value > $1.value }.prefix(limit(a)).map { id, score in
                trackDict(id).merging(["score": (score * 100).rounded() / 100]) { $1 }
            }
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
        case "love":
            let v = try id(a, defaultCurrent: true)
            engine.love(v)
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
        case "config":
            return try config(a)
        case "refill":
            engine.kick(); return status()
        case "log":
            let lines = (try? String(contentsOf: Paths.log, encoding: .utf8))?.split(separator: "\n") ?? []
            return lines.suffix(limit(a, 0, 50)).map(String.init)
        case "quit":
            player.savePosition(); engine.save()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { unlink(ControlPaths.socket) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp?.terminate(nil); exit(0) }
            return ["quitting": true]
        default:
            throw Failure(message: "unknown command '\(cmd)'. Run `setradio help`.")
        }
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
        let raw = a[1...].joined(separator: " ")
        let value: Any = (try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed)) ?? raw
        dict[key] = value
        let newData = try JSONSerialization.data(withJSONObject: dict)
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
    static func isCommand(_ s: String) -> Bool { commandSpecs.contains { $0.name == s } || s == "--help" || s == "-h" }

    /// Sends the command to the running app (launching it if needed), prints JSON, exits.
    static func run(_ argv: [String]) -> Never {
        var cmd = argv[0]
        if cmd == "--help" || cmd == "-h" { cmd = "help" }
        if cmd == "help" { // answer locally: no need to start the app
            let list = commandSpecs.map { ["cmd": $0.name, "args": $0.args, "help": $0.help] }
            let out = try! JSONSerialization.data(withJSONObject: ["ok": true, "result": list], options: [.prettyPrinted, .sortedKeys])
            FileHandle.standardOutput.write(out + Data([10]))
            exit(0)
        }
        let req = try! JSONSerialization.data(withJSONObject: ["cmd": cmd, "args": Array(argv.dropFirst())])
        var reply = send(req)
        if reply == nil, cmd != "quit" {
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
            FileHandle.standardError.write("{\"ok\": false, \"error\": \"SetRadio app is not running and could not be started\"}\n".data(using: .utf8)!)
            exit(2)
        }
        FileHandle.standardOutput.write(reply)
        let ok = ((try? JSONSerialization.jsonObject(with: reply)) as? [String: Any])?["ok"] as? Bool ?? false
        exit(ok ? 0 : 1)
    }

    private static func send(_ req: Data) -> Data? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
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
