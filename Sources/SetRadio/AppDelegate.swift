import AppKit
import ServiceManagement
import UserNotifications

/// Menu-bar UI: left-click = play/pause, right-click = menu.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    let engine = Engine()
    lazy var player = Player(engine: engine)
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var flash: String?
    private var confirmation: String?
    private var control: Control?
    private var server: ControlServer?
    private var wizard: WizardWindow?
    private var engineStarted = false

    func applicationDidFinishLaunching(_ note: Notification) {
        let firstRun = !FileManager.default.fileExists(atPath: Paths.state.path)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = statusItem.button {
            b.target = self
            b.action = #selector(clicked)
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        menu.delegate = self
        engine.onChange = { [weak self] in self?.player.queueChanged(); self?.refreshIcon() }
        player.onChange = { [weak self] in self?.refreshIcon() }
        refreshIcon()
        let control = Control(engine: engine, player: player)
        self.control = control
        server = ControlServer(path: ControlPaths.socket) { data in await control.handle(data) }
        server?.start()
        // First launch: ask what the person likes before the station starts filling up from the default seeds.
        if firstRun && Bundle.main.bundleIdentifier != nil { showWizard() } else { startEngine() }
        log("SetRadio started. \(engine.state.queue.count) sets cached (\(String(format: "%.1f", engine.cachedHours))h)")
    }

    private func startEngine() {
        guard !engineStarted else { return }
        engineStarted = true
        engine.start()
    }

    /// The first-run wizard: taste picks, optional YouTube login, then the first set downloads.
    @objc private func showWizard() {
        if wizard == nil {
            wizard = WizardWindow(engine: engine, startEngine: { [weak self] in self?.startEngine() }) { [weak self] play, stream in
                guard let self else { return }
                self.startEngine()
                if let stream { self.player.playStream(stream) } else if play { self.player.play() }
                self.wizard = nil
            }
        }
        wizard?.show()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner] }

    /// setradio://toggle | play | pause | skip | ban | love | fwd | back | next?url= | seed?url=  (hotkeys; no quit: any web page can open this)
    func application(_ application: NSApplication, open urls: [URL]) {
        for u in urls where u.scheme == "setradio" {
            switch u.host ?? "" {
            case "toggle": player.toggle()
            case "play": player.play()
            case "pause": player.pause()
            case "skip": player.skip()
            case "ban": player.skip(ban: true)
            case "love": love()
            case "save": saveSong()
            case "fwd": player.jump(300)
            case "back": player.jump(-300)
            case "next":  // setradio://next?url=<youtube link>
                if let link = query(u, "url") { Task { log("next: \(await engine.enqueueNext(fromText: link))") } }
            case "seed":  // setradio://seed?url=<youtube video or playlist link>
                if let link = query(u, "url") { log("seed: \(engine.addSeed(fromText: link) ?? "no YouTube link")") }
            default: log("unknown command \(u)")
            }
            log("command \(u.host ?? "") -> playing=\(player.isPlaying) current=\(player.currentTrack?.title ?? "-") at \(fmtDuration(player.elapsed))")
        }
    }

    private func query(_ u: URL, _ name: String) -> String? {
        URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    func applicationWillTerminate(_ note: Notification) {
        unlink(ControlPaths.socket)
        player.savePosition()
        engine.shutdown()
    }

    @objc private func clicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            log("click: toggle")
            player.toggle()
        }
    }

    static let isDev = Bundle.main.bundleIdentifier?.hasSuffix(".dev") == true

    private func refreshIcon() {
        guard let b = statusItem?.button else { return }
        let name = player.waitingToPlay ? "arrow.down.circle" : player.isPlaying ? "waveform.circle.fill" : "waveform.circle"
        b.image = NSImage(systemSymbolName: name, accessibilityDescription: "SetRadio")
        // Play was pressed but nothing is downloaded yet (first run takes minutes): say so next to the icon.
        let waiting = player.waitingToPlay
        // The dev build (scripts/dev.sh) wears a "DEV" label so it can't be mistaken for the installed app.
        let label = (Self.isDev ? " DEV" : "") + (waiting ? " Getting your first set…" : confirmation ?? "")
        b.title = label
        b.imagePosition = label.isEmpty ? .imageOnly : .imageLeft
        statusItem.length = label.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
        let tip = player.currentTrack.map { "\($0.title)\n\(statusLine())" } ?? statusLine()
        b.toolTip = Self.isDev ? "SetRadio DEV (\(Doctor.versionLine()))\n" + tip : tip
    }

    private func statusLine() -> String {
        let n = engine.state.queue.count
        return String(format: "%.1fh cached · %d set%@ queued · %@", engine.cachedHours, n, n == 1 ? "" : "s", engine.activity)
    }

    // MARK: menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let t = player.currentTrack {
            let head = info(String(t.title.prefix(70)))
            head.image = player.artwork.map(Self.rounded)
            menu.addItem(head)
            menu.addItem(info("\(fmtDuration(player.elapsed)) / \(fmtDuration(t.duration))\(t.channel.map { " · \($0)" } ?? "")"))
            if let name = player.currentCue?.name { menu.addItem(info("♪ " + String(name.prefix(70)))) }
        } else {
            menu.addItem(info(player.waitingToPlay ? "Downloading the first set…" : "Nothing loaded yet"))
        }
        // Top level: what you do several times an hour. Everything else sits one level down.
        menu.addItem(.separator())
        menu.addItem(item(player.isPlaying || player.waitingToPlay ? "Pause" : "Play", #selector(togglePlay), " "))
        menu.addItem(item("Skip", #selector(skip), "n"))
        if let id = player.currentID {
            menu.addItem(item(engine.isLoved(id) ? "♥ Loved" : "♥ Love", #selector(love), "l"))
        }
        if player.currentID != nil { menu.addItem(item("Save this song", #selector(saveSong), "s")) }
        menu.addItem(item("Not for me", #selector(ban), "x"))
        menu.addItem(submenu("This set", [
            item("Jump +5 min", #selector(fwd), "]"),
            item("Jump −5 min", #selector(back), "["),
            item("Open on YouTube", #selector(openYouTube), "o"),
        ]))
        menu.addItem(.separator())

        var queue = [info(statusLine()), .separator()]
        for id in engine.state.queue.prefix(15) {
            let t = engine.state.tracks[id]
            let mi = item("\(t?.title.prefix(60) ?? Substring(id))  (\(fmtDuration(t?.duration ?? 0)))", #selector(playNow(_:)), "")
            mi.representedObject = id
            queue.append(mi)
        }
        if engine.state.queue.isEmpty { queue.append(info("Nothing cached yet")) }
        menu.addItem(submenu("Up next", queue))
        menu.addItem(submenu("Add from clipboard", [
            item("Play copied YouTube link next", #selector(playClipboardNext), "p"),
            item("Steer from copied YouTube link", #selector(seedFromClipboard), "v"),
        ]))
        menu.addItem(submenu("Songs", songItems()))
        if let f = flash { menu.addItem(info(f)); flash = nil }
        menu.addItem(.separator())

        let login = item("Open at login", #selector(toggleLogin), "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(submenu("SetRadio", [
            item("Settings…", #selector(openSettings), ","),
            login,
            item("Set up again…", #selector(showWizard), ""),
            .separator(),
            item("Show cache & log in Finder", #selector(openFolder), ""),
            item("Help & CLI…", #selector(openHelp), ""),
            info(Doctor.versionLine() + (Self.isDev ? " · DEV build" : "")),
        ]))
        menu.addItem(item("Quit SetRadio", #selector(quit), "q"))
    }

    private func songItems() -> [NSMenuItem] {
        let songs = engine.songs.book.library(.saved).prefix(15)
        var items: [NSMenuItem] = songs.map { s in
            var links: [(String, URL?)] = [("Hear it in the set", s.listenURL), ("Find on Beatport", s.beatport),
                                           ("Find on Bandcamp", s.bandcamp), ("Find on Apple Music", s.appleMusic)]
            links.removeAll { $0.1 == nil }
            return submenu(String(s.name.prefix(60)), links.map { title, url in
                let mi = item(title, #selector(openLink(_:)), "")
                mi.representedObject = url
                return mi
            })
        }
        if items.isEmpty { items.append(info("No saved songs yet")) }
        items.append(.separator())
        items.append(item("Export all songs…", #selector(exportSongs), ""))
        return items
    }

    @objc private func openLink(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        if url.host == "www.youtube.com" { player.pause() }
        NSWorkspace.shared.open(url)
    }

    @objc private func exportSongs() {
        let url = Paths.home.appendingPathComponent("library.csv")
        try? SongBook.csv(engine.songs.book.library(.recent)).write(to: url, atomically: true, encoding: .utf8)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// A short note next to the icon: the menu is closed by the time you'd look.
    @objc private func saveSong() {
        let name = player.saveSong()
        confirmation = name.map { " ✓ " + String($0.prefix(40)) } ?? " ✓ Moment saved"
        refreshIcon()
        Task {
            try? await Task.sleep(for: .seconds(4))
            confirmation = nil
            refreshIcon()
        }
    }

    private func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        items.forEach(sub.addItem)
        mi.submenu = sub
        return mi
    }

    /// Small rounded thumbnail for the now-playing line.
    private static func rounded(_ img: NSImage) -> NSImage {
        let size = NSSize(width: 40, height: 30)
        return NSImage(size: size, flipped: false) { r in
            NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).addClip()
            img.draw(in: r)
            return true
        }
    }

    private func info(_ s: String) -> NSMenuItem {
        let mi = NSMenuItem(title: s, action: nil, keyEquivalent: "")
        mi.isEnabled = false
        return mi
    }

    private func item(_ title: String, _ sel: Selector, _ key: String) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        mi.target = self
        return mi
    }

    @objc private func togglePlay() { player.toggle() }
    @objc private func skip() { player.skip() }
    @objc private func ban() { player.skip(ban: true) }
    @objc private func love() { if let id = player.currentID { player.love(id) } }
    @objc private func fwd() { player.jump(300) }
    @objc private func back() { player.jump(-300) }
    @objc private func playNow(_ sender: NSMenuItem) { if let id = sender.representedObject as? String { player.playNow(id) } }
    @objc private func openYouTube() {
        guard let t = player.currentTrack else { return }
        var c = URLComponents(url: t.url, resolvingAgainstBaseURL: false)!
        c.queryItems = (c.queryItems ?? []) + [URLQueryItem(name: "t", value: "\(Int(player.elapsed))s")]
        player.pause()
        NSWorkspace.shared.open(c.url!)
    }

    @objc private func seedFromClipboard() {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        flash = engine.addSeed(fromText: text) ?? "Clipboard has no YouTube link"
        log("steer: \(flash!)")
    }

    @objc private func playClipboardNext() {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        Task { flash = await engine.enqueueNext(fromText: text); refreshIcon() }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            flash = "Login item failed: \(error.localizedDescription)"
            log(flash!)
        }
    }

    @objc private func openSettings() {
        if !FileManager.default.fileExists(atPath: Paths.config.path) { engine.saveConfig() } // never rewrite an existing file
        openInEditor(Paths.config)
        flash = "Settings apply within a minute of saving the file"
    }

    /// Zed, then Cursor, then VS Code, then nvim in Ghostty; else `open -t` (TextEdit or your default text editor).
    private func openInEditor(_ file: URL) {
        let ws = NSWorkspace.shared
        for id in ["dev.zed.Zed", "com.todesktop.230313mzl4w4u92", "com.microsoft.VSCode"] {
            if let app = ws.urlForApplication(withBundleIdentifier: id) {
                ws.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                return
            }
        }
        let nvim = ["/opt/homebrew/bin/nvim", "/usr/local/bin/nvim"].first { FileManager.default.isExecutableFile(atPath: $0) }
        if let nvim, let term = ws.urlForApplication(withBundleIdentifier: "com.mitchellh.ghostty") {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.createsNewApplicationInstance = true
            cfg.arguments = ["-e", nvim, file.path]
            ws.openApplication(at: term, configuration: cfg)
            return
        }
        // Plain text editor (TextEdit unless you changed it); never Xcode, which is what .json can open by default.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-t", file.path]
        try? p.run()
    }

    @objc private func openHelp() { NSWorkspace.shared.open(URL(string: "https://github.com/pascalwhoop/setradio#readme")!) }
    @objc private func openFolder() { NSWorkspace.shared.activateFileViewerSelecting([Paths.log]) }
    @objc private func quit() { NSApp.terminate(nil) }
}
