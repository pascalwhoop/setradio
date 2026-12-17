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
