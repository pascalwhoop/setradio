import Foundation

enum YTError: Error, CustomStringConvertible {
    case failed(Int32, String)
    var description: String {
        switch self { case let .failed(code, err): return "yt-dlp exit \(code): \(err)" }
    }
}

/// Thin wrapper around the yt-dlp CLI. Audio only, never video.
struct YT {
    let exe: String
    let cookiesFromBrowser: String?

    private var common: [String] {
        var a = ["--no-update", "--no-warnings"]
        if let b = cookiesFromBrowser, !b.isEmpty { a += ["--cookies-from-browser", b] }
        return a
    }

    /// Flat listing of a YouTube mix or playlist (no downloads).
    func list(_ url: String, limit: Int) async throws -> [Track] {
        let args = common + ["--flat-playlist", "--ignore-errors", "--playlist-end", "\(limit)",
                             "--print", "%(id)s\t%(duration)s\t%(channel)s\t%(title)s", url]
        let (out, err, code) = try await run(args)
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
    static func upNext(for id: String, cookieHeader: String? = nil) async throws -> (autoplay: String?, items: [Track]) {
        var req = URLRequest(url: URL(string: "https://www.youtube.com/watch?v=\(id)&hl=en&gl=US")!, timeoutInterval: 20)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        // SOCS: answers the EU cookie-consent interstitial with "reject all".
        req.setValue(cookieHeader ?? "SOCS=CAI", forHTTPHeaderField: "Cookie")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw YTError.failed(Int32((resp as? HTTPURLResponse)?.statusCode ?? 0), "watch page for \(id)")
        }
        let html = String(decoding: data, as: UTF8.self)
        guard let start = html.range(of: "var ytInitialData = "),
              let end = html.range(of: ";</script>", range: start.upperBound..<html.endIndex),
              let root = try? JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8)) else {
            throw YTError.failed(0, "no ytInitialData for \(id) (consent page or layout change)")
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
        return (autoplay, items)
    }

    private static func find(_ key: String, in o: Any) -> [Any] {
        var out: [Any] = []
        func walk(_ o: Any) {
            if let d = o as? [String: Any] {
                for (k, v) in d { if k == key { out.append(v) }; walk(v) }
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

    /// Downloads the m4a audio stream (AAC, plays natively in AVFoundation) into the cache.
    func downloadAudio(_ id: String) async throws -> URL {
        let tmpl = Paths.cache.appendingPathComponent("%(id)s.%(ext)s").path
        let args = common + ["--no-playlist", "-f", "bestaudio[ext=m4a]/140", "-o", tmpl,
                             "--retries", "5", "--fragment-retries", "5",
                             "--print", "after_move:filepath", "https://www.youtube.com/watch?v=\(id)"]
        let (_, err, code) = try await run(args)
        if code != 0 { throw YTError.failed(code, String(err.suffix(400))) }
        let url = Paths.audio(id)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw YTError.failed(0, "no m4a written for \(id)")
        }
        return url
    }

    private func run(_ args: [String]) async throws -> (Data, String, Int32) {
        let exe = self.exe
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                var env = ProcessInfo.processInfo.environment
                // Login items don't inherit the shell PATH; yt-dlp needs ffmpeg + deno.
                env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
                p.environment = env
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                do { try p.run() } catch { cont.resume(throwing: error); return }
                var errData = Data()
                let g = DispatchGroup()
                g.enter()
                DispatchQueue.global().async {
                    errData = err.fileHandleForReading.readDataToEndOfFile(); g.leave()
                }
                let outData = out.fileHandleForReading.readDataToEndOfFile()
                g.wait()
                p.waitUntilExit()
                cont.resume(returning: (outData, String(decoding: errData, as: UTF8.self), p.terminationStatus))
            }
        }
    }
}
