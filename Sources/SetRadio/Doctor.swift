import AppKit
import Foundation
import Security

/// Fallback when there is no bundle Info.plist (a bare `swift build` binary).
let appVersion = "0.2.3"

/// `setradio version` and `setradio doctor`: both run inside the CLI process, so they work when the app is not running.
enum Doctor {
    struct Check {
        enum Level: String { case ok, warn, fail }
        let name: String, level: Level, detail: String, fix: String?
        var dict: [String: Any] {
            var d: [String: Any] = ["check": name, "status": level.rawValue, "detail": detail]
            if let fix { d["fix"] = fix }
            return d
        }
    }

    /// Version and build from the bundle (also through the Homebrew symlink), else the compiled constant.
    static func versionInfo() -> (version: String, build: String?) {
        func read(_ d: [String: Any]?) -> (String, String?)? {
            guard let v = d?["CFBundleShortVersionString"] as? String else { return nil }
            return (v, d?["CFBundleVersion"] as? String)
        }
        // .../SetRadio.app/Contents/MacOS/SetRadio -> .../Contents/Info.plist, also when reached through a symlink
        // argv[0] is just "setradio" when found through PATH, so ask the system for the real executable path.
        var size: UInt32 = 4096
        var buf = [CChar](repeating: 0, count: Int(size))
        let path = _NSGetExecutablePath(&buf, &size) == 0 ? String(cString: buf) : CommandLine.arguments[0]
        let exe = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let plist = exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        // Before Bundle.main: through PATH it can only see the stale Info.plist linked into the binary.
        if let r = read(NSDictionary(contentsOf: plist) as? [String: Any]) { return r }
        if let r = read(Bundle.main.infoDictionary) { return r }
        return (appVersion, nil)
    }

    static func versionLine() -> String {
        let v = versionInfo()
        return "SetRadio \(v.version)" + (v.build.map { " (build \($0))" } ?? "")
    }

    static func printJSON(_ obj: [String: Any]) {
        let out = try! JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        FileHandle.standardOutput.write(out + Data([10]))
    }

    static func version(json: Bool) -> Never {
        let v = versionInfo()
        if json { printJSON(["ok": true, "result": ["version": v.version, "build": v.build as Any? ?? NSNull()]]) }
        else { print(versionLine()) }
        exit(0)
    }

    // MARK: helpers

    /// Runs a tool and returns its combined output, or nil when it can't run. Kills it after `timeout` seconds.
    static func sh(_ exe: String, _ args: [String], timeout: Double = 5) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        guard (try? p.run()) != nil else { return nil }
        let kill = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: kill)
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit(); kill.cancel()
        return String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// yt-dlp versions are dates: 2025.11.12 (nightlies add a time).
    static func ytdlpAgeDays(_ v: String) -> Int? {
        let p = v.split(separator: ".").prefix(3).compactMap { Int($0) }
        guard p.count == 3, let d = Calendar(identifier: .gregorian).date(from: DateComponents(year: p[0], month: p[1], day: p[2])) else { return nil }
        return Calendar.current.dateComponents([.day], from: d, to: Date()).day
    }

    /// Same lookup the app uses (Engine is main-actor; the CLI runs on the main thread).
    static func find(_ name: String, preferred: String? = nil) -> String? {
        MainActor.assumeIsolated { Engine.findTool(name, preferred: preferred) }
    }

    static func size(_ bytes: Int64) -> String {
        let f = ByteCountFormatter(); f.countStyle = .file; f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: bytes)
    }

    static func signing(_ url: URL) -> (level: Check.Level, detail: String)? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let d = info as? [String: Any] else { return nil }
        let flags = (d[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let certs = d[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        if flags & 0x2 != 0 || (certs.isEmpty && d[kSecCodeInfoIdentifier as String] != nil) {
            return (.warn, "ad-hoc signed (browser permissions are lost on every build)")
        }
        guard let leaf = certs.first else { return (.warn, "not signed") }
        let name = SecCertificateCopySubjectSummary(leaf) as String? ?? "unknown identity"
        let team = (d[kSecCodeInfoTeamIdentifier as String] as? String).map { " (team \($0))" } ?? ""
        return (.ok, "signed by \(name)\(team)")
    }

    // MARK: doctor

    static func run(json: Bool) -> Never {
        var checks: [Check] = []
        func add(_ n: String, _ l: Check.Level, _ d: String, fix: String? = nil) { checks.append(.init(name: n, level: l, detail: d, fix: fix)) }
        let cfg: Config? = {
            guard let d = try? Data(contentsOf: Paths.config) else { return Config() }
            return try? JSONDecoder.iso.decode(Config.self, from: d)
        }()
        let c = cfg ?? Config()

        let arch = sh("/usr/bin/uname", ["-m"]) ?? "?"
        add("version", .ok, "\(versionLine()), macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(arch)")

        // Tools
        if let y = find("yt-dlp", preferred: c.ytdlpPath) {
            let ver = (sh(y, ["--version"]) ?? "").split(separator: "\n").first.map(String.init) ?? ""
            if ver.isEmpty { add("yt-dlp", .fail, "\(y) does not run", fix: "brew reinstall yt-dlp") }
            else if let age = ytdlpAgeDays(ver), age > 60 {
                add("yt-dlp", .warn, "\(ver), \(age) days old (\(y))", fix: "brew upgrade yt-dlp  (old versions get HTTP 403 from YouTube)")
            } else { add("yt-dlp", .ok, "\(ver) (\(y))") }
        } else { add("yt-dlp", .fail, "not found", fix: "brew install yt-dlp") }
        for (tool, flag) in [("ffmpeg", "-version"), ("deno", "--version")] {
            if let p = find(tool) {
                let first = (sh(p, [flag]) ?? "").split(separator: "\n").first.map { String($0.components(separatedBy: " Copyright")[0]) } ?? "?"
                add(tool, .ok, "\(first) (\(p))")
            } else { add(tool, .fail, "not found", fix: "brew install \(tool)") }
        }

        // Data folder, disk
        let fm = FileManager.default
        var dir = Paths.home
        while !fm.fileExists(atPath: dir.path), dir.path != "/" { dir = dir.deletingLastPathComponent() }
        let probe = dir.appendingPathComponent(".doctor-probe-\(getpid())")
        let writable = (try? Data().write(to: probe)) != nil
        try? fm.removeItem(at: probe)
        let free = (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        let cached = (try? fm.contentsOfDirectory(at: Paths.cache, includingPropertiesForKeys: [.fileSizeKey]))?.filter { $0.pathExtension == "m4a" } ?? []
        let cacheBytes = cached.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let logBytes = (try? fm.attributesOfItem(atPath: Paths.log.path)[.size] as? Int64) ?? 0
        if !writable { add("data folder", .fail, "\(Paths.home.path) is not writable", fix: "check the folder's permissions: ls -ld \"\(Paths.home.path)\"") }
        else { add("data folder", .ok, "\(Paths.home.path): \(cached.count) cached sets (\(size(cacheBytes))), log \(size(logBytes))") }
        if let free {
            if free < 3_000_000_000 { add("disk space", .warn, "\(size(free)) free", fix: "free up space or lower the cache: setradio config maxCachedHours 6") }
            else { add("disk space", .ok, "\(size(free)) free") }
        }

        // Config
        if !fm.fileExists(atPath: Paths.config.path) { add("config.json", .ok, "none yet (defaults)") }
        else if cfg == nil {
            var msg = "does not parse"
            do { _ = try JSONDecoder.iso.decode(Config.self, from: Data(contentsOf: Paths.config)) } catch { msg = String("\(error)".prefix(200)) }
            add("config.json", .fail, msg, fix: "fix the JSON in \(Paths.config.path) (the app uses defaults until you do)")
        } else { add("config.json", .ok, "parses") }

        // The running app
        var status: [String: Any]?
        if let r = CLI.send(try! JSONSerialization.data(withJSONObject: ["cmd": "status", "args": []]), timeout: 3),
           let o = (try? JSONSerialization.jsonObject(with: r)) as? [String: Any], o["ok"] as? Bool == true {
            status = o["result"] as? [String: Any]
        }
        if let status {
            let act = status["activity"] as? String ?? ""
            add("app", .ok, "running: \((status["playing"] as? Bool) == true ? "playing" : "paused"), \(status["queue_count"] ?? 0) sets queued, \(act)")
        } else {
            add("app", .warn, "not running (doctor does not start it)", fix: "open -a SetRadio  (checks below that need the app are skipped)")
        }

        // Cookies and login
        if let b = c.cookiesFromBrowser {
            if let mode = status?["recommendations"] as? String {
                if mode.hasPrefix("personal") { add("login", .ok, "cookies from \(b): \(mode)") }
                else { add("login", .warn, "cookies from \(b): \(mode)", fix: "setradio login \(b) --check  (see README: Browser cookies and macOS privacy)") }
            } else { add("login", .warn, "cookies from \(b); whether the login works needs the running app", fix: "start the app, then run setradio doctor again") }
            if b.lowercased() == "arc" { add("cookie source", .fail, "Arc is not supported by yt-dlp's cookie reader", fix: "setradio login chrome  (or brave, edge, firefox, safari)") }
        } else {
            add("login", .ok, "anonymous recommendations (cookiesFromBrowser is not set)")
            if c.markWatched { add("markWatched", .warn, "on, but it needs cookiesFromBrowser", fix: "setradio login <browser>") }
        }
        if let h = status?["up_next"] as? String { add("up next", h == "ok" ? .ok : .warn, h, fix: h == "ok" ? nil : "YouTube may have changed its page: update yt-dlp/SetRadio, or open a \"YouTube changed\" issue") }

        // Up Next probe
        if status != nil {
            let seed = c.seeds.compactMap { videoID(from: $0) }.first ?? "K6XiDub2Wc4"
            let req = try! JSONSerialization.data(withJSONObject: ["cmd": "upnext", "args": [seed]])
            if let r = CLI.send(req, timeout: 90), let o = (try? JSONSerialization.jsonObject(with: r)) as? [String: Any] {
                if o["ok"] as? Bool == true, let res = o["result"] as? [String: Any] {
                    let n = (res["sets"] as? [Any])?.count ?? 0
                    let mode = res["recommendations"] as? String ?? ""
                    if n == 0 { add("up next probe", .warn, "no set passed the filters for the test seed; \(mode)", fix: "check `setradio upnext \(seed)` and the log: setradio log 40") }
                    else { add("up next probe", .ok, "\(n) sets from a test seed; \(mode)") }
                } else {
                    add("up next probe", .fail, String("\(o["error"] ?? "no answer")".prefix(200)), fix: "brew upgrade yt-dlp, then setradio refill. If it persists, YouTube may have changed: see the pinned issue")
                }
            } else { add("up next probe", .fail, "no answer within 90 s", fix: "check your connection; setradio log 40") }
        } else { add("up next probe", .warn, "skipped: needs the running app") }

        // Signature of the running app (or of this binary when no app is running)
        // With a custom SETRADIO_HOME (tests, daemons) another SetRadio app may be running for a different data folder.
        let running = ProcessInfo.processInfo.environment["SETRADIO_HOME"] != nil ? nil
            : NSRunningApplication.runningApplications(withBundleIdentifier: "com.pascalwhoop.setradio").first?.bundleURL
        // argv[0] is just "setradio" when found through PATH, so ask the system for the real executable path.
        var size: UInt32 = 4096
        var buf = [CChar](repeating: 0, count: Int(size))
        let path = _NSGetExecutablePath(&buf, &size) == 0 ? String(cString: buf) : CommandLine.arguments[0]
        let exe = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let bundle = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let target = running ?? (bundle.pathExtension == "app" ? bundle : exe)
        if let s = signing(target) {
            add("signature", s.level, "\(running == nil ? "this binary" : "running app"): \(s.detail)",
                fix: s.level == .ok ? nil : "use the Homebrew release, or sign your build with a stable identity (README: Browser cookies and macOS privacy)")
        } else { add("signature", .warn, "could not read the signature of \(target.path)") }
        if target.path.contains("/AppTranslocation/") {
            add("app path", .warn, "running from a quarantined location", fix: "move SetRadio.app to /Applications and open it again")
        }

        let failed = checks.contains { $0.level == .fail }
        let home = NSHomeDirectory()
        func redact(_ s: String) -> String { s.replacingOccurrences(of: home, with: "~") }
        if json {
            let list = checks.map { c in c.dict.mapValues { ($0 as? String).map(redact) ?? $0 } }
            printJSON(["ok": !failed, "result": ["checks": list, "app_running": status != nil]])
        } else {
            let w = checks.map(\.name.count).max() ?? 10
            for c in checks {
                let mark = c.level == .ok ? "✓" : c.level == .warn ? "!" : "✗"
                print(redact("\(mark) \(c.name.padding(toLength: w, withPad: " ", startingAt: 0))  \(c.detail)"))
                if let f = c.fix { print(redact("  \(String(repeating: " ", count: w + 2))fix: \(f)")) }
            }
            print(failed ? "\nSomething is broken. Paste this output into the issue (it has no cookies or titles)." : "\nNo blocking problems.")
        }
        exit(failed ? 1 : 0)
    }
}
