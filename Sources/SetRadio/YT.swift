import Foundation

enum YTError: Error, CustomStringConvertible {
    case failed(Int32, String)
    /// The watch page loaded but its shape is not what the parser knows (YouTube changed it, or a consent page).
    case layout(String)
    var description: String {
        switch self {
        case let .failed(code, err): return "yt-dlp exit \(code): \(err)"
        case let .layout(what): return "YouTube page not understood: \(what)"
        }
    }
}

/// What a yt-dlp failure means for the set: only `.permanent` justifies a ban.
enum FailKind { case permanent, botCheck, throttled, transient }

extension YT {
    /// Sorts yt-dlp stderr. Permanent = the video itself is gone or locked for good; everything else
    /// (network, throttling, bot check, a yt-dlp that needs updating, timeouts) is transient.
    static func classify(_ error: Error) -> (kind: FailKind, reason: String) {
        let text = "\(error)"
        let lower = text.lowercased()
        let line = firstLine(text)
        for p in ["video unavailable", "private video", "this video has been removed", "members-only", "members only",
                  "join this channel", "not available in your country", "blocked it in your country", "account associated with this video has been terminated"]
        where lower.contains(p) { return (.permanent, line) }
        if lower.contains("confirm you’re not a bot") || lower.contains("confirm you're not a bot") {
            return (.botCheck, "YouTube wants a bot check (\(line))")
        }
        if text.contains("HTTP Error 403") { return (.throttled, "YouTube is throttling (HTTP Error 403)") }
        if lower.contains("timed out") || lower.contains("timeout") { return (.transient, "timed out (\(line))") }
        return (.transient, line)
    }

    /// The first stderr line that says something ("ERROR: ..." preferred), without the "yt-dlp exit N:" prefix.
    static func firstLine(_ text: String) -> String {
        var body = text
        if let r = text.range(of: #"^yt-dlp exit -?\d+: "#, options: .regularExpression) { body = String(text[r.upperBound...]) }
        let lines = body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let l = lines.first { $0.hasPrefix("ERROR") } ?? lines.first ?? "unknown error"
        return String(l.prefix(160))
    }
}

/// `BROWSER[+KEYRING][:PROFILE][::CONTAINER]`, parsed exactly like yt-dlp's `--cookies-from-browser`
/// (same grammar), so the Up Next cookie reader and `--mark-watched` always read the same profile.
struct CookieSpec {
    var name: String, keyring: String?, profile: String?, container: String?

    static func parse(_ s: String) throws -> CookieSpec {
        let pattern = #"^([^+:]+)(?:\s*\+\s*([^:]+))?(?:\s*:\s*(?!:)(.+?))?(?:\s*::\s*(.+))?$"#
        let spec = s.trimmingCharacters(in: .whitespaces)
        guard let re = try? NSRegularExpression(pattern: pattern), let m = re.firstMatch(in: spec, range: NSRange(spec.startIndex..., in: spec)) else {
            throw YTError.failed(0, "invalid browser spec \"\(s)\"; use BROWSER[+KEYRING][:PROFILE][::CONTAINER]")
        }
        func g(_ i: Int) -> String? { Range(m.range(at: i), in: spec).map { String(spec[$0]) } }
        var profile = g(3)
        if let p = profile, p.hasPrefix("~") { profile = (p as NSString).expandingTildeInPath }
        return CookieSpec(name: g(1)!.lowercased(), keyring: g(2)?.uppercased(), profile: profile, container: g(4))
    }

    /// Canonical form for yt-dlp's CLI.
    var cli: String {
        name + (keyring.map { "+\($0)" } ?? "") + (profile.map { ":\($0)" } ?? "") + (container.map { "::\($0)" } ?? "")
    }
}

/// Thin wrapper around the yt-dlp CLI. Audio only, never video.
struct YT {
    let exe: String

    /// Downloads, listings and searches always run signed out. Your browser cookies are used in two places only:
    /// the Up Next fetch (`browserCookieHeader`) and, if `markWatched` is on, the `--mark-watched` call (`Engine.markWatched`).
    private var common: [String] { ["--no-update", "--no-warnings"] }

    /// Your YouTube cookies from a browser ("brave", "chrome", "firefox", "safari", "edge", "arc"...),
    /// read with yt-dlp's own cookie reader (it handles the per-browser encryption; macOS asks
    /// once for keychain access to "<Browser> Safe Storage"). Only youtube.com cookies are
    /// returned, as a Cookie header. Nothing is written to disk.
    static func browserCookieHeader(browser: String, ytdlpPath: String) async throws -> String {
        // yt-dlp from Homebrew is a Python script; its shebang names the Python that has yt_dlp.
        let script = URL(fileURLWithPath: ytdlpPath).resolvingSymlinksInPath()
        guard let head = try? String(contentsOf: script, encoding: .utf8).split(separator: "\n").first,
              head.hasPrefix("#!") else {
            throw YTError.failed(0, "\(ytdlpPath) is not a Python script; can't reach yt-dlp's cookie reader")
        }
        let python = head.dropFirst(2).trimmingCharacters(in: .whitespaces).split(separator: " ").map(String.init)
        let code = """
        import sys
        from yt_dlp.cookies import extract_cookies_from_browser
        class Quiet:
            def debug(self, *a, **k): pass
            info = warning = debug
            def error(self, m, *a, **k): print(m, file=sys.stderr)
            def progress_bar(self): return None
        name, profile, keyring, container = sys.argv[1:5]
        jar = extract_cookies_from_browser(name, profile or None, logger=Quiet(), keyring=keyring or None, container=container or None)
        for c in jar:
            if (c.domain == 'youtube.com' or c.domain.endswith('.youtube.com')) and not c.is_expired():
                print(c.name + '=' + c.value)
        """
        let spec = try CookieSpec.parse(browser)
        let (out, err, status) = try await runProcess(python[0], Array(python.dropFirst()) + ["-c", code, spec.name, spec.profile ?? "", spec.keyring ?? "", spec.container ?? ""])
        guard status == 0 else { throw YTError.failed(status, String(err.suffix(300))) }
        let pairs = String(decoding: out, as: UTF8.self).split(separator: "\n").map(String.init)
        guard pairs.contains(where: { $0.hasPrefix("SID=") || $0.hasPrefix("__Secure-3PSID=") }) else {
            throw YTError.failed(0, "no YouTube login found in \(browser) (signed out, or another profile?)")
        }
        return pairs.joined(separator: "; ")
    }

    /// Country for recommendations (`gl`): the user's region so sets are playable where they live. `hl` stays `en` (the parser needs English labels).
    static var gl: String { Locale.current.region?.identifier ?? "US" }

    /// Up Next requests only: no cookie jar, no URL cache, nothing persisted (URLSession.shared keeps both on disk).
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: c)
    }()

    /// Flat listing of a YouTube mix or playlist (no downloads).
    func list(_ url: String, limit: Int) async throws -> [Track] {
        let args = common + ["--flat-playlist", "--ignore-errors", "--playlist-end", "\(limit)",
                             "--print", "%(id)s\t%(duration)s\t%(channel)s\t%(title)s", url]
        let (out, err, code) = try await run(args, timeout: limit > 100 ? 90 : 30)
        // --ignore-errors can exit non-zero on one bad entry; only fail if we got nothing.
        if code != 0 && out.isEmpty { throw YTError.failed(code, String(err.suffix(400))) }
        return String(decoding: out, as: UTF8.self).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 4, parts[0].count == 11 else { return nil }
            return Track(id: parts[0], title: parts[3], duration: Double(parts[1]) ?? 0,
                         channel: parts[2] == "NA" ? nil : parts[2])
        }
    }

    /// The "Mix" YouTube builds for a video: its recommendation engine, minus the UI.
    func mix(for id: String, limit: Int = 150) async throws -> [Track] {
        try await list("https://www.youtube.com/watch?v=\(id)&list=RD\(id)", limit: limit)
    }

    /// YouTube's "Up next" column for a video: the autoplay pick plus ~20 related videos,
    /// with channel, verified badge, views and age. Read from the watch page (yt-dlp doesn't
    /// expose related videos). Anonymous unless `cookieHeader` is given. Live streams and
    /// anything without a parseable length come back with duration 0 (filtered later).
    static func upNext(for id: String, cookieHeader: String? = nil) async throws -> (autoplay: String?, items: [Track], signedIn: Bool) {
        var req = URLRequest(url: URL(string: "https://www.youtube.com/watch?v=\(id)&hl=en&gl=\(gl)")!, timeoutInterval: 20)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        // SOCS: answers the EU cookie-consent interstitial with "reject all".
        req.setValue(cookieHeader ?? "SOCS=CAI", forHTTPHeaderField: "Cookie")
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw YTError.failed(Int32((resp as? HTTPURLResponse)?.statusCode ?? 0), "watch page for \(id)")
        }
        return try parseUpNext(html: String(decoding: data, as: UTF8.self), id: id)
    }

    /// The parsing half of `upNext`, callable on a saved watch page (used by the tests).
    static func parseUpNext(html: String, id: String) throws -> (autoplay: String?, items: [Track], signedIn: Bool) {
        let signedIn = html.contains("\"LOGGED_IN\":true")
        guard let start = html.range(of: "var ytInitialData = "),
              let end = html.range(of: ";</script>", range: start.upperBound..<html.endIndex),
              let root = try? JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8)) else {
            throw YTError.layout("no ytInitialData for \(id) (consent page or layout change)")
        }
        let watch = ((root as? [String: Any])?["contents"] as? [String: Any])?["twoColumnWatchNextResults"] as? [String: Any]
        let autoplay = (find("autoplayVideo", in: watch ?? [:]).first as? [String: Any])
            .flatMap { ($0["watchEndpoint"] as? [String: Any])?["videoId"] as? String }
        var items: [Track] = []
        for case let l as [String: Any] in find("lockupViewModel", in: watch?["secondaryResults"] ?? [:]) {
            guard l["contentType"] as? String == "LOCKUP_CONTENT_TYPE_VIDEO", let vid = l["contentId"] as? String,
                  let md = (l["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any],
                  let title = (md["title"] as? [String: Any])?["content"] as? String else { continue }
            let badge = find("thumbnailBadgeViewModel", in: l["contentImage"] ?? [:]).first as? [String: Any]
            let rows = find("metadataRows", in: md).first as? [[String: Any]] ?? []
            let parts = rows.map { $0["metadataParts"] as? [[String: Any]] ?? [] }
            var t = Track(id: vid, title: title, duration: parseClock(badge?["text"] as? String ?? ""), channel: nil)
            if let p = parts.first?.first {
                t.channel = (p["text"] as? [String: Any])?["content"] as? String
                t.verified = p["icon"] != nil
            }
            for p in parts.dropFirst().first ?? [] {
                let label = p["accessibilityLabel"] as? String ?? ""
                if label.contains("view") { t.views = parseCount(label) } else if label.contains("ago") { t.ageDays = parseAge(label) }
            }
            items.append(t)
        }
        // A page that parses but has no Up Next items is a parser failure, not an empty recommendation.
        guard !items.isEmpty else { throw YTError.layout("no Up Next items on the watch page of \(id)") }
        return (autoplay, items, signedIn)
    }

    private static func find(_ key: String, in o: Any) -> [Any] {
        var out: [Any] = []
        func walk(_ o: Any) {
            if let d = o as? [String: Any] {
                for (k, v) in d.sorted(by: { $0.key < $1.key }) { if k == key { out.append(v) }; walk(v) } // sorted: same match every run
            } else if let a = o as? [Any] { a.forEach(walk) }
        }
        walk(o)
        return out
    }

    /// "1:11:04" -> 4264. Anything else ("LIVE", "SHORTS") -> 0.
    static func parseClock(_ s: String) -> Double {
        let parts = s.split(separator: ":").map { Int($0) }
        guard !parts.isEmpty, parts.count <= 3, !parts.contains(nil) else { return 0 }
        return Double(parts.reduce(0) { $0 * 60 + $1! })
    }

    /// "69 million views" -> 69000000
    static func parseCount(_ s: String) -> Int? {
        let w = s.lowercased().replacingOccurrences(of: ",", with: "").split(separator: " ")
        guard let n = w.first.flatMap({ Double($0) }) else { return w.first == "no" ? 0 : nil }
        let mult: Double = w.count > 1 ? (["thousand": 1e3, "million": 1e6, "billion": 1e9][String(w[1])] ?? 1) : 1
        return Int(n * mult)
    }

    /// "Streamed 5 years ago" -> 1825
    static func parseAge(_ s: String) -> Int? {
        let w = s.lowercased().split(separator: " ")
        guard let i = w.firstIndex(where: { Int($0) != nil }), i + 1 < w.count, let n = Int(w[i]) else { return nil }
        let unit = w[i + 1]
        let days = unit.hasPrefix("year") ? 365 : unit.hasPrefix("month") ? 30 : unit.hasPrefix("week") ? 7 : unit.hasPrefix("day") ? 1 : 0
        return n * days
    }

    /// A set's direct audio URL, so it can play while it downloads.
    struct Stream: Sendable {
        let track: Track
        let url: URL
        let headers: [String: String]
        /// HLS playlist over the stream's fragments (see `HLS`).
        var playlist = ""
    }

    /// The same m4a format `downloadAudio` fetches, as a URL (with the headers it needs) plus the set's metadata.
    func streamInfo(_ id: String) async throws -> Stream {
        let args = common + ["--no-playlist", "-f", "bestaudio[ext=m4a]/140",
                             "--print", "%(id)s\t%(duration)s\t%(channel)s\t%(title)s",
                             "--print", "%(url)s", "--print", "%(http_headers)j",
                             "https://www.youtube.com/watch?v=\(id)"]
        let (out, err, code) = try await run(args, timeout: 60)
        if code != 0 { throw YTError.failed(code, String(err.suffix(400))) }
        let lines = String(decoding: out, as: UTF8.self).split(separator: "\n").map(String.init)
        guard lines.count >= 3, let url = URL(string: lines[1]), url.scheme == "https" else {
            throw YTError.failed(0, "no stream URL for \(id)")
        }
        let p = lines[0].split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        let track = Track(id: id, title: p.count == 4 ? p[3] : id, duration: p.count == 4 ? Double(p[1]) ?? 0 : 0,
                          channel: p.count == 4 && p[2] != "NA" ? p[2] : nil)
        let headers = (try? JSONSerialization.jsonObject(with: Data(lines[2].utf8)) as? [String: String]) ?? [:]
        return Stream(track: track, url: url, headers: headers)
    }

    /// Downloads the m4a audio stream (AAC, plays natively in AVFoundation) into the cache.
    func downloadAudio(_ id: String) async throws -> URL {
        let tmpl = Paths.cache.appendingPathComponent("%(id)s.%(ext)s").path
        let args = common + ["--no-playlist", "-f", "bestaudio[ext=m4a]/140", "-o", tmpl,
                             "--retries", "5", "--fragment-retries", "5",
                             "--print", "after_move:filepath", "https://www.youtube.com/watch?v=\(id)"]
        let prefix = id
        let probe: @Sendable () -> Int = { // bytes on disk for this set: a download that grows is not stuck
            ((try? FileManager.default.contentsOfDirectory(at: Paths.cache, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
                .filter { $0.lastPathComponent.hasPrefix(prefix) }
                .reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
        let (_, err, code) = try await run(args, timeout: 2 * 3600, idle: 300, probe: probe)
        if code != 0 { throw YTError.failed(code, String(err.suffix(400))) }
        let url = Paths.audio(id)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw YTError.failed(0, "no m4a written for \(id)")
        }
        return url
    }

    private func run(_ args: [String], timeout: TimeInterval = 30, idle: TimeInterval? = nil,
                     probe: (@Sendable () -> Int)? = nil) async throws -> (Data, String, Int32) {
        try await YT.runProcess(exe, args, timeout: timeout, idle: idle, probe: probe)
    }

    /// Child processes that are running, so `terminateAll()` can stop them on quit.
    private final class Running: @unchecked Sendable {
        let lock = NSLock()
        var list: [Process] = []
    }
    private static let running = Running()

    /// SIGTERM every yt-dlp / python child we started, with the ffmpeg they started (called on quit).
    static func terminateAll() {
        running.lock.lock(); defer { running.lock.unlock() }
        for p in running.list where p.isRunning { signalGroup(p, SIGTERM) }
    }

    /// Process puts each child in its own process group (pgid = its pid), and ffmpeg started by yt-dlp
    /// inherits that group. Signalling the group stops the grandchildren too, which also closes the pipes we read.
    static func signalGroup(_ p: Process, _ sig: Int32) {
        let pid = p.processIdentifier
        guard pid > 0 else { return }
        if Foundation.kill(-pid, sig) != 0 { Foundation.kill(pid, sig) }
    }

    private final class Watch: @unchecked Sendable {
        let lock = NSLock()
        var last = Date()
        var reason: String?
        func touch() { lock.lock(); last = Date(); lock.unlock() }
    }

    /// Runs a child process. Killed (SIGTERM, then SIGKILL) after `timeout` seconds in total, or, when `idle`
    /// is set, after that many seconds with no output and no change in `probe` (e.g. the size of the download).
    static func runProcess(_ exe: String, _ args: [String], timeout: TimeInterval = 30, idle: TimeInterval? = nil,
                           probe: (@Sendable () -> Int)? = nil) async throws -> (Data, String, Int32) {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                var env = ProcessInfo.processInfo.environment
                // Login items don't inherit the shell PATH; yt-dlp needs ffmpeg + deno.
                env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
                p.environment = env
                // Downloads are never urgent enough for the performance cores: keeps yt-dlp, deno and
                // ffmpeg mostly on the efficiency cores and lowers their disk priority.
                p.qualityOfService = .utility
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                do { try p.run() } catch { cont.resume(throwing: error); return }
                running.lock.lock(); running.list.append(p); running.lock.unlock()
                defer { running.lock.lock(); running.list.removeAll { $0 === p }; running.lock.unlock() }

                let w = Watch()
                let started = Date()
                DispatchQueue.global().async {
                    var lastProbe = probe?() ?? 0
                    while p.isRunning {
                        // Every 5 s is enough for limits of minutes, and wakes the CPU far less than every second.
                        Thread.sleep(forTimeInterval: 5)
                        guard p.isRunning else { break }
                        if let probe { let v = probe(); if v != lastProbe { lastProbe = v; w.touch() } }
                        w.lock.lock()
                        let quiet = Date().timeIntervalSince(w.last)
                        if w.reason == nil {
                            if Date().timeIntervalSince(started) > timeout { w.reason = "timed out after \(Int(timeout)) s" }
                            else if let idle, quiet > idle { w.reason = "timed out: no output for \(Int(idle)) s" }
                        }
                        let kill = w.reason != nil
                        w.lock.unlock()
                        if kill {
                            signalGroup(p, SIGTERM)
                            Thread.sleep(forTimeInterval: 5)
                            signalGroup(p, SIGKILL) // also when yt-dlp is gone but its ffmpeg is not
                            break
                        }
                    }
                }
                func drain(_ h: FileHandle) -> Data {
                    var all = Data()
                    while case let d = h.availableData, !d.isEmpty { all.append(d); w.touch() }
                    return all
                }
                var errData = Data()
                let g = DispatchGroup()
                g.enter()
                DispatchQueue.global().async { errData = drain(err.fileHandleForReading); g.leave() }
                let outData = drain(out.fileHandleForReading)
                g.wait()
                p.waitUntilExit()
                w.lock.lock(); let reason = w.reason; w.lock.unlock()
                if let reason {
                    cont.resume(throwing: YTError.failed(-1, "\(reason). \(String(decoding: errData.suffix(300), as: UTF8.self))"))
                } else {
                    cont.resume(returning: (outData, String(decoding: errData, as: UTF8.self), p.terminationStatus))
                }
            }
        }
    }
}
