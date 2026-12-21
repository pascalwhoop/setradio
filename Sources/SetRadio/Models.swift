import Foundation

/// One YouTube video we know about (a DJ set, usually).
struct Track: Codable, Hashable {
    let id: String
    var title: String
    var duration: Double
    var channel: String?
    /// Only known for sets found via Up Next (the watch page shows them); nil = unknown.
    var verified: Bool? = nil
    var views: Int? = nil
    var ageDays: Int? = nil

    var url: URL { URL(string: "https://www.youtube.com/watch?v=\(id)")! }
}

/// User-editable settings: ~/Library/Application Support/SetRadio/config.json
struct Config: Codable {
    /// Video IDs or URLs that define "your sound". Their YouTube mixes feed the queue.
    var seeds: [String] = Config.defaultSeeds
    /// Playlist URLs (public or unlisted). Every set in them becomes a seed.
    var seedPlaylists: [String] = []
    /// e.g. "brave", "chrome", "safari". Personalises YouTube mixes with your account. nil = anonymous.
    var cookiesFromBrowser: String? = nil
    /// Start downloading when less than this many hours are cached ...
    var minCachedHours: Double = 10
    /// ... and keep going until this many hours are cached.
    var maxCachedHours: Double = 20
    /// Only queue videos in this length range (minutes). Filters out single tracks and 10h loops.
    var minSetMinutes: Double = 40
    var maxSetMinutes: Double = 240
    /// Whole-word title filters (case-insensitive) that keep drift out.
    var denyWords: [String] = Config.defaultDenyWords
    /// Ambiguous words (90s, jazz, piano...) that only drop a set from an untrusted channel whose title names no
    /// house/techno/DJ-set context. Not for jazz listeners: "jazz" and "piano" stay, but "Jazz House Session" passes.
    var softDenyWords: [String] = Config.defaultSoftDenyWords
    var ytdlpPath: String = "/opt/homebrew/bin/yt-dlp"
    /// Sets scoring below this are never queued (see `setradio why <id>`). Default 2 favours
    /// precision: some real sets are missed, almost no filler gets through. 1 = looser.
    var minQuality: Double = 2
    /// Channels whose sets always count as real (added to the built-in list of series like Cercle).
    var trustedChannels: [String] = []
    /// Tell YouTube you watched sets you listened to (adds them to your watch history, so they
    /// shape your recommendations). Needs cookiesFromBrowser. Off by default: it writes to your account.
    var markWatched: Bool = false
    /// Channels never to play from. Banning two sets from one channel blocks it too.
    var blockedChannels: [String] = []
    /// Bumped when defaults change in a way existing config files should pick up.
    var version: Int = Config.currentVersion
    static let currentVersion = 4
    /// Deny words added in version 2 (merged into older config files once).
    static let v2DenyWords = ["trance", "psytrance", "bounce", "hard techno", "schranz", "hardgroove"]
    /// Version 3: artists far from deep/tech house that YouTube keeps recommending next to it.
    static let v3DenyWords = ["cosmic gate", "above & beyond", "armin van buuren", "astrix", "diplo", "odesza",
                              "chase & status", "tame impala", "james hype", "calvin harris", "martin garrix",
                              "tiesto", "tiësto", "hardwell", "alok", "steve aoki", "alan walker"]

    static let defaultSeeds = [
        "K6XiDub2Wc4", // Kerri Chandler | Boiler Room New York
        "IC5EOU0vZjw", // Folamour | Boiler Room x Sugar Mountain
        "bk6Xst6euQk", // Solomun | Boiler Room Tulum
        "w3nH0uEHh7Y", // Hot Since 82 - Live From A Pirate Ship in Ibiza
        "SGqg_ZzThDU", // Black Coffee for Cercle
        "m_qewI-1cEs", // Honey Dijon | Boiler Room
        "OsXh7bvZFF4", // Maceo Plex | Boiler Room Ibiza
    ]

    /// Version 4: these moved from `denyWords` to `softDenyWords`.
    static let defaultSoftDenyWords = ["90s", "80s", "jazz", "piano", "podcast"]

    /// Applies version migrations in place. Only moves the old default words, so user edits survive.
    mutating func migrate() {
        if version < 2 { denyWords += Config.v2DenyWords.filter { !denyWords.contains($0) } }
        if version < 3 {
            denyWords += Config.v3DenyWords.filter { !denyWords.contains($0) }
            if minQuality == 1 { minQuality = 2 } // old default -> stricter default
        }
        if version < 4 {
            let moved = denyWords.filter { Config.defaultSoftDenyWords.contains($0.lowercased()) }
            denyWords.removeAll { Config.defaultSoftDenyWords.contains($0.lowercased()) }
            softDenyWords += moved.filter { !softDenyWords.contains($0) }
        }
        version = Config.currentVersion
    }

    static let defaultDenyWords = [
        "hip hop", "hip-hop", "r&b", "rnb", "rap", "trap", "drake", "edm", "mainstage", "big room",
        "hardstyle", "dubstep", "drum and bass", "dnb", "lofi", "lo-fi", "study", "sleep", "sleeping",
        "classical", "christmas", "xmas", "interview",
        "documentary", "reaction", "tutorial", "gta", "ingame", "in-game", "nightcore", "phonk",
        "reggaeton", "guetta", "avicii", "chainsmokers", "kygo", "coldplay", "bieber", "4k uhd",
    ] + v2DenyWords + v3DenyWords

    init() {}

    // Tolerant decoding: any key missing from the file falls back to the default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        seeds = try c.decodeIfPresent([String].self, forKey: .seeds) ?? d.seeds
        seedPlaylists = try c.decodeIfPresent([String].self, forKey: .seedPlaylists) ?? d.seedPlaylists
        cookiesFromBrowser = try c.decodeIfPresent(String.self, forKey: .cookiesFromBrowser)
        minCachedHours = try c.decodeIfPresent(Double.self, forKey: .minCachedHours) ?? d.minCachedHours
        maxCachedHours = try c.decodeIfPresent(Double.self, forKey: .maxCachedHours) ?? d.maxCachedHours
        minSetMinutes = try c.decodeIfPresent(Double.self, forKey: .minSetMinutes) ?? d.minSetMinutes
        maxSetMinutes = try c.decodeIfPresent(Double.self, forKey: .maxSetMinutes) ?? d.maxSetMinutes
        denyWords = try c.decodeIfPresent([String].self, forKey: .denyWords) ?? d.denyWords
        softDenyWords = try c.decodeIfPresent([String].self, forKey: .softDenyWords) ?? d.softDenyWords
        ytdlpPath = try c.decodeIfPresent(String.self, forKey: .ytdlpPath) ?? d.ytdlpPath
        minQuality = try c.decodeIfPresent(Double.self, forKey: .minQuality) ?? d.minQuality
        trustedChannels = try c.decodeIfPresent([String].self, forKey: .trustedChannels) ?? d.trustedChannels
        blockedChannels = try c.decodeIfPresent([String].self, forKey: .blockedChannels) ?? d.blockedChannels
        markWatched = try c.decodeIfPresent(Bool.self, forKey: .markWatched) ?? d.markWatched
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
    }
}

/// Everything the app remembers between launches: ~/Library/Application Support/SetRadio/state.json
struct State: Codable {
    var tracks: [String: Track] = [:]
    /// Downloaded and ready, in play order.
    var queue: [String] = []
    /// What's loaded in the player, and where we are in it.
    var current: String? = nil
    var position: Double = 0
    /// Everything played (finished or skipped), oldest first.
    var history: [String] = []
    /// Played to >= 80%: an implicit "like", used as a seed.
    var finished: [String] = []
    /// Explicit likes: strongest seeds.
    var loved: [String] = []
    /// "Not for me": never play, never seed.
    var banned: Set<String> = []
    /// Candidates from mixes, with a score (higher = more seeds agree).
    var pool: [String: Double] = [:]
    var seedFetchedAt: [String: Date] = [:]
    var playlistSeeds: [String] = []
    var playlistsFetchedAt: Date? = nil
    /// How many sets you banned per channel (lowercased). Two bans block the channel.
    /// Optional so older state.json files still decode.
    var bannedChannels: [String: Int]? = nil
    /// Sets already reported to YouTube as watched (once each).
    var watchedMarked: [String]? = nil
}

enum Paths {
    static let home: URL = {
        if let o = ProcessInfo.processInfo.environment["SETRADIO_HOME"] {
            return URL(fileURLWithPath: o, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SetRadio", isDirectory: true)
    }()
    static let cache = home.appendingPathComponent("cache", isDirectory: true)
    static let config = home.appendingPathComponent("config.json")
    static let state = home.appendingPathComponent("state.json")
    static let log = home.appendingPathComponent("log.txt")

    static func audio(_ id: String) -> URL { cache.appendingPathComponent("\(id).m4a") }
    static func art(_ id: String) -> URL { cache.appendingPathComponent("\(id).jpg") }
    /// Removes a set's cached audio and artwork.
    static func drop(_ id: String) {
        try? FileManager.default.removeItem(at: audio(id))
        try? FileManager.default.removeItem(at: art(id))
    }
}

private let logStamp = ISO8601DateFormatter()
private let logLock = NSLock()
private let logMaxBytes = 5_000_000

/// Appends to log.txt. At 5 MB the file moves to log.txt.1 (one old file is kept).
func log(_ msg: String) {
    logLock.lock(); defer { logLock.unlock() }
    let line = "\(logStamp.string(from: Date())) \(msg)\n"
    FileHandle.standardError.write(line.data(using: .utf8)!)
    let fm = FileManager.default
    if let size = (try? fm.attributesOfItem(atPath: Paths.log.path))?[.size] as? Int, size > logMaxBytes {
        let old = URL(fileURLWithPath: Paths.log.path + ".1")
        try? fm.removeItem(at: old)
        try? fm.moveItem(at: Paths.log, to: old)
    }
    if let h = try? FileHandle(forWritingTo: Paths.log) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    } else {
        try? line.data(using: .utf8)!.write(to: Paths.log)
    }
}

/// The last `n` lines of log.txt, reading only the end of the file.
func logTail(_ n: Int) -> [String] {
    guard let h = try? FileHandle(forReadingFrom: Paths.log) else { return [] }
    defer { try? h.close() }
    let size = Int((try? h.seekToEnd()) ?? 0)
    let want = min(size, max(65_536, n * 400))
    try? h.seek(toOffset: UInt64(size - want))
    let text = String(decoding: (try? h.read(upToCount: want)) ?? Data(), as: UTF8.self)
    var lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    if want < size, !lines.isEmpty { lines.removeFirst() } // starts mid-line
    return Array(lines.suffix(n))
}

/// Pulls an 11-char video ID out of a URL or bare ID.
func videoID(from s: String) -> String? {
    let s = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil { return s }
    let pattern = #"(?:v=|youtu\.be/|/live/|/shorts/|/embed/)([A-Za-z0-9_-]{11})"#
    guard let re = try? NSRegularExpression(pattern: pattern),
          let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
          let r = Range(m.range(at: 1), in: s) else { return nil }
    return String(s[r])
}

/// Playlist ID from a URL, ignoring auto-generated mixes (RD...).
func playlistID(from s: String) -> String? {
    guard let re = try? NSRegularExpression(pattern: #"[?&]list=([A-Za-z0-9_-]+)"#),
          let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
          let r = Range(m.range(at: 1), in: s) else { return nil }
    let id = String(s[r])
    return id.hasPrefix("RD") ? nil : id
}

func fmtDuration(_ secs: Double) -> String {
    let s = max(0, Int(secs))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                     : String(format: "%d:%02d", s / 60, s % 60)
}

/// System Settings panes that errors point to.
enum SettingsLink {
    static let privacy = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"
    /// Where the per-app "access data from <Browser>" switches live (under each app, expand it).
    static let filesAndFolders = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders"
    static let fullDisk = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"
    /// Phrases in error messages and the pane each one names (longest first).
    static let all: [(String, String)] = [
        ("System Settings → Privacy & Security → Full Disk Access", fullDisk),
        ("System Settings → Privacy & Security → Files & Folders", filesAndFolders),
        ("System Settings → Privacy & Security", privacy),
    ]
}
