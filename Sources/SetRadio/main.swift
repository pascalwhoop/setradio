import AppKit

MainActor.assumeIsolated {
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

    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
