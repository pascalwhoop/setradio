import AppKit

let modeFlags: Set<String> = ["--daemon", "--muted", "--selftest", "--playtest", "--steer", "--rate"]
let argv = CommandLine.arguments

// `setradio <command> ...` -> CLI client talking to the running app.
if argv.count > 1, CLI.isCommand(argv[1]) {
    CLI.run(Array(argv.dropFirst()))
}
// Anything else that isn't a mode flag or a macOS launch argument (-psn_..., -NS...) is a typo:
// say so instead of silently starting another menu-bar instance.
if argv.count > 1, !modeFlags.contains(argv[1]), !argv[1].hasPrefix("-") {
    FileHandle.standardError.write("error: unknown command '\(argv[1])'. Run `setradio help`.\n".data(using: .utf8)!)
    exit(1)
}

// Offline rule check: TSV on stdin (id, duration s, channel, verified 0/1, views, age days, title).
// Prints score and reasons per line. Trust comes from the real state/config, read-only.
if argv.count > 1, argv[1] == "--rate" {
    var cfg = Engine.readConfig(); cfg.migrate()
    let ctx = Engine.qualityContext(config: cfg, state: Engine.readState())
    while let line = readLine() {
        let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard f.count >= 7 else { continue }
        let t = Track(id: f[0], title: f[6], duration: Double(f[1]) ?? 0, channel: f[2].isEmpty ? nil : f[2],
                      verified: f[3].isEmpty ? nil : f[3] == "1", views: Int(f[4]), ageDays: Int(f[5]))
        let v = Quality.rate(t, ctx)
        if let w = Quality.denyHit(t, hard: cfg.denyWords, soft: cfg.softDenyWords, ctx: ctx) {
            print("\(t.id)\t-99\tdeny word \"\(w)\"")
        } else {
            print("\(t.id)\t\(Int(v.score))\t\(v.reasons.joined(separator: "; "))")
        }
    }
    exit(0)
}

// One instance per data folder: if something already answers on the control socket, stop here.
if CLI.serverIsRunning() {
    FileHandle.standardError.write("SetRadio is already running for \(Paths.home.path)\n".data(using: .utf8)!)
    exit(0)
}

MainActor.assumeIsolated {
    if CommandLine.arguments.contains("--daemon") {
        // No menu-bar icon: engine + player + control socket. For tests and headless use.
        let engine = Engine()
        let player = Player(engine: engine)
        if CommandLine.arguments.contains("--muted") { player.setMuted(true) }
        engine.onChange = { player.queueChanged() }
        let control = Control(engine: engine, player: player)
        let server = ControlServer(path: ControlPaths.socket) { data in await control.handle(data) }
        server.start()
        engine.start()
        log("SetRadio daemon started")
        withExtendedLifetime(server) { RunLoop.main.run() }
    }

    if CommandLine.arguments.contains("--selftest") {
        // Headless check: fetch mixes, cache ~1.5h, print the queue, exit.
        let engine = Engine()
        Task { @MainActor in
            var c = engine.config
            c.maxCachedHours = 1.5
            c.minCachedHours = 1.5
            engine.setConfigForTesting(c)
            await engine.tick()
            print("queue:")
            for id in engine.state.queue { print("  \(id)  \(fmtDuration(engine.state.tracks[id]?.duration ?? 0))  \(engine.title(id))") }
            print(String(format: "cached: %.2fh, pool: %d candidates", engine.cachedHours, engine.state.pool.count))
            let top = engine.state.pool.sorted { $0.value > $1.value }.prefix(12)
            print("top candidates:")
            for (id, s) in top { print(String(format: "  %.2f  %@", s, engine.title(id))) }
            exit(0)
        }
        RunLoop.main.run()
    }

    if let i = CommandLine.arguments.firstIndex(of: "--steer"), i + 1 < CommandLine.arguments.count {
        let engine = Engine()
        let seed = CommandLine.arguments[i + 1]
        Task { @MainActor in
            await engine.steerNow(seed, count: 1)
            print("queue head:", engine.state.queue.prefix(3).map { engine.title($0) })
            exit(0)
        }
        RunLoop.main.run()
    }

    if CommandLine.arguments.contains("--playtest") {
        // Headless, muted: end-of-set rollover, skip, ban, jump past end, steering.
        let engine = Engine()
        let player = Player(engine: engine)
        player.setMuted(true)
        engine.onChange = { player.queueChanged() }
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if !ok { fails += 1 } }
        func exists(_ id: String?) -> Bool { id.map { FileManager.default.fileExists(atPath: Paths.audio($0).path) } ?? false }
        Task { @MainActor in
            if engine.state.queue.count < 4 {
                var c = engine.config; c.minCachedHours = 6; c.maxCachedHours = 6
                engine.setConfigForTesting(c)
                await engine.tick()
            }
            print("queue: \(engine.state.queue.count) sets")
            player.play(); await wait(2)
            let a = player.currentID
            check(player.isPlaying && a != nil, "plays \(engine.title(a ?? "-"))")

            player.jump(1e7); await wait(6) // past the end -> clamp -> natural end -> next set
            let b = player.currentID
            check(b != nil && b != a && player.isPlaying, "rolls over to next set on end")
            check(engine.state.history.last == a && engine.state.finished.contains(a!) && engine.lastPlayed == a && exists(a), "ended set: in history, counted finished, file kept for undo")

            player.skip(); await wait(2)
            let c = player.currentID
            check(c != nil && c != b && player.isPlaying, "skip plays next")
            check(engine.state.history.last == b && !engine.state.banned.contains(b!) && !engine.state.finished.contains(b!), "skipped set: history, not banned, not finished")

            player.skip(ban: true); await wait(2)
            check(engine.state.banned.contains(c!) && player.currentID != c && player.isPlaying, "ban skips and bans")

            player.pause(); player.jump(1e7); await wait(4)
            check(!player.isPlaying, "jump past end while paused stays paused")

            let before = engine.state.queue.first
            if let seed = engine.state.history.first {
                await engine.steerNow(seed, count: 1)
                check(engine.state.queue.first != before, "steer puts a new set at the front of the queue: \(engine.title(engine.state.queue.first ?? "-"))")
            }
            print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
            exit(fails == 0 ? 0 : 1)
        }
        RunLoop.main.run()
    }

    // One menu-bar app: another copy of the bundle (e.g. a second build) also counts.
    let me = ProcessInfo.processInfo.processIdentifier
    // (The dev build has its own bundle id, so it runs next to the released app.)
    let bundleID = Bundle.main.bundleIdentifier ?? "com.pascalwhoop.setradio"
    if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        .contains(where: { $0.processIdentifier != me }) {
        log("another SetRadio app is running; exiting")
        exit(0)
    }

    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
