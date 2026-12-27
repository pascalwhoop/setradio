import Foundation

/// One line of a set's tracklist. `artist`/`title` are nil for unnamed IDs, which still mark a boundary.
struct Cue: Codable, Equatable {
    var start: Double
    var artist: String?
    var title: String?

    var name: String? { title.map { t in artist.map { "\($0) – \(t)" } ?? t } }
}

/// Finds tracklists in descriptions and comments. Strict on purpose: a wrong song name is worse than none.
enum Tracklist {
    static let minNamed = 5

    /// `12:34 Artist - Title`, optionally numbered or bracketed (`3. [1:02:03] Artist – Title`).
    private static let line = try! NSRegularExpression(
        pattern: #"^\s*(?:\d{1,3}[.)]\s+|[#•*▶►-]\s*)?[\[(]?((?:\d{1,2}:)?\d{1,3}:\d{2})[\])]?\s*(?:[-–—|:]\s+)?(.+?)\s*$"#)

    /// The cues in `text`, or nil unless it looks like a real tracklist for a set of `duration` seconds:
    /// at least 5 named tracks, most lines named, timestamps rising and inside the set.
    static func parse(_ text: String, duration: Double) -> [Cue]? {
        var cues: [Cue] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let s = String(raw)
            guard let m = line.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                  let t = Range(m.range(at: 1), in: s), let r = Range(m.range(at: 2), in: s) else { continue }
            let start = YT.parseClock(String(s[t]))
            if let last = cues.last, start <= last.start { return nil }
            let (artist, title) = split(String(s[r]))
            cues.append(Cue(start: start, artist: artist, title: title))
        }
        let named = cues.filter { $0.title != nil }.count
        guard named >= minNamed, named * 10 >= cues.count * 6 else { return nil }
        if duration > 0, let last = cues.last, last.start > duration { return nil }
        return cues
    }

    private static func split(_ s: String) -> (String?, String?) {
        // Comment text ends up in terminals and Now Playing: no control or format characters, bounded length.
        let s = String(String.UnicodeScalarView(s.unicodeScalars.filter {
            ![.control, .format].contains($0.properties.generalCategory)
        }).prefix(200))
        guard let r = s.range(of: #"\s+[-–—]\s+"#, options: .regularExpression) else { return (nil, nil) }
        let artist = s[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
        let title = s[r.upperBound...].trimmingCharacters(in: .whitespaces)
        let unknown = { (x: String) in x.isEmpty || x.range(of: #"^(id|\?+|unknown)$"#, options: [.regularExpression, .caseInsensitive]) != nil }
        if unknown(title) { return (nil, nil) }
        return (unknown(artist) ? nil : artist, title)
    }

    /// Index of the cue playing at `position`.
    static func index(at position: Double, in cues: [Cue]) -> Int? {
        cues.lastIndex { $0.start <= position }
    }

    /// The description wins; otherwise the comment naming the most tracks (ties: the earlier, i.e. higher ranked).
    static func best(description: String, comments: [String], duration: Double) -> (cues: [Cue], source: String)? {
        if let c = parse(description, duration: duration) { return (c, "description") }
        var best: [Cue]?
        for text in comments {
            if let c = parse(text, duration: duration), c.filter({ $0.title != nil }).count > (best?.filter { $0.title != nil }.count ?? 0) { best = c }
        }
        return best.map { ($0, "comment") }
    }
}

struct SetTracklist: Codable {
    var setTitle: String
    var fetchedAt: Date
    /// "description", "comment" or "none".
    var source: String
    var cues: [Cue] = []
}

/// A song you heard for a while (or skipped the set during).
struct SongPlay: Codable {
    /// nil = from a set finished before SetRadio tracked songs.
    var at: Date?
    var set: String
    var start: Double
    var heard: Double
    var skipped = false
}

/// "Save this song": the moment is kept even when no song name is known (yet).
struct SavedMoment: Codable {
    var at: Date
    var set: String
    var setTitle: String
    var position: Double
}

struct SongBook: Codable {
    var tracklists: [String: SetTracklist] = [:]
    var plays: [SongPlay] = []
    var saved: [SavedMoment] = []

    /// How far into a new track a save still means the one before (timestamps in comments are rough).
    static let saveGrace = 20.0

    func cue(_ set: String, at position: Double) -> Cue? {
        guard let cues = tracklists[set]?.cues, let i = Tracklist.index(at: position, in: cues) else { return nil }
        return cues[i]
    }

    func savedCue(_ m: SavedMoment) -> Cue? {
        guard let cues = tracklists[m.set]?.cues, let i = Tracklist.index(at: m.position, in: cues) else { return nil }
        return i > 0 && m.position - cues[i].start < SongBook.saveGrace ? cues[i - 1] : cues[i]
    }
}

/// One song across all sets (or one saved moment without a name).
struct Song {
    var name: String
    var named: Bool
    var savedAt: Date?
    var plays = 0
    var skips = 0
    var sets: [String] = []
    var lastHeard: Date?
    /// Where to hear it again.
    var set: String
    var position: Double
    var setTitle: String

    var saved: Bool { savedAt != nil }
    var listenURL: URL { URL(string: "https://www.youtube.com/watch?v=\(set)&t=\(Int(position))s")! }

    private func search(_ base: String, _ key: String, _ extra: [URLQueryItem] = []) -> URL? {
        guard named, var c = URLComponents(string: base) else { return nil }
        c.queryItems = [URLQueryItem(name: key, value: name.replacingOccurrences(of: " – ", with: " "))] + extra
        return c.url
    }
    var beatport: URL? { search("https://www.beatport.com/search", "q") }
    var bandcamp: URL? { search("https://bandcamp.com/search", "q", [URLQueryItem(name: "item_type", value: "t")]) }
    var appleMusic: URL? { search("https://music.apple.com/search", "term") }
}

enum SongSort: String { case recent, heard, saved }

extension SongBook {
    /// The library: saves and plays merged per song. Same song = same artist and title, ignoring case and spacing.
    func library(_ sort: SongSort = .recent) -> [Song] {
        func key(_ name: String) -> String { name.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        var songs: [String: Song] = [:]
        func add(_ k: String, name: String, named: Bool, set: String, position: Double, _ change: (inout Song) -> Void) {
            var s = songs[k] ?? Song(name: name, named: named, set: set, position: position,
                                     setTitle: tracklists[set]?.setTitle ?? set)
            if !s.sets.contains(set) { s.sets.append(set) }
            change(&s)
            songs[k] = s
        }
        for p in plays {
            guard let name = cue(p.set, at: p.start)?.name else { continue }
            add(key(name), name: name, named: true, set: p.set, position: p.start) { s in
                if p.skipped { s.skips += 1 } else { s.plays += 1 }
                if let at = p.at { s.lastHeard = max(at, s.lastHeard ?? at) }
            }
        }
        for m in saved {
            let c = savedCue(m)
            let name = c?.name ?? "Unknown track at \(fmtDuration(m.position))"
            let k = c?.name.map(key) ?? "\(m.set)@\(Int(m.position))"
            add(k, name: name, named: c?.name != nil, set: m.set, position: c?.name != nil ? c!.start : m.position) { s in
                s.savedAt = max(m.at, s.savedAt ?? m.at)
                if s.setTitle == s.set { s.setTitle = m.setTitle }
                // "Hear it again" goes to the set you saved it from.
                s.set = m.set; s.position = c?.name != nil ? c!.start : m.position
                s.setTitle = m.setTitle
            }
        }
        let recent: (Song) -> Date = { max($0.savedAt ?? .distantPast, $0.lastHeard ?? .distantPast) }
        let all = songs.values.sorted { (recent($0), $1.name) > (recent($1), $0.name) }
        switch sort {
        case .recent: return all
        case .saved: return all.filter(\.saved).sorted { $0.savedAt! > $1.savedAt! }
        case .heard: return all.sorted { ($0.plays, recent($0)) > ($1.plays, recent($1)) }
        }
    }

    static func csv(_ songs: [Song]) -> String {
        // A leading =+-@ would run as a formula in spreadsheets; the text comes from YouTube comments.
        func q(_ s: String) -> String {
            let safe = s.first.map { "=+-@".contains($0) } == true ? "'" + s : s
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let rows = songs.map { s in
            [q(s.name), s.saved ? "yes" : "", String(s.plays), String(s.sets.count), q(s.setTitle), s.listenURL.absoluteString].joined(separator: ",")
        }
        return (["song,saved,plays,sets,set,listen"] + rows).joined(separator: "\n") + "\n"
    }

    static func markdown(_ songs: [Song]) -> String {
        func clean(_ s: String) -> String { s.filter { !"[]()<>`|".contains($0) } }
        let day = ISO8601DateFormatter()
        day.formatOptions = [.withFullDate]
        day.timeZone = .current
        let lines = songs.map { s -> String in
            var links = ["[hear it in the set](\(s.listenURL.absoluteString))"]
            if let u = s.beatport { links.append("[Beatport](\(u.absoluteString))") }
            if let u = s.bandcamp { links.append("[Bandcamp](\(u.absoluteString))") }
            if let u = s.appleMusic { links.append("[Apple Music](\(u.absoluteString))") }
            return "- \(s.savedAt.map { day.string(from: $0) + " " } ?? "")**\(clean(s.name))** · \(clean(s.setTitle)) · \(links.joined(separator: " · "))"
        }
        return "# Songs\n\n" + lines.joined(separator: "\n") + "\n"
    }
}

/// Keeps songs.json, fetches tracklists and counts what you hear.
@MainActor
final class Songs {
    private(set) var book = SongBook()
    var onChange: (() -> Void)?

    private let file: URL
    /// songs.md: the saved songs as a readable file.
    private let logFile: URL

    private var fetching: Set<String> = []
    private var retryAfter: [String: Date] = [:]
    /// The track being listened to right now and for how long.
    private var session: (set: String, start: Double, heard: Double, play: Int?)?
    private var dirty = false
    /// A track counts once you heard this much of it (or half of a short one).
    private let countsAfter = 60.0

    init(folder: URL = Paths.home) {
        file = folder.appendingPathComponent("songs.json")
        logFile = folder.appendingPathComponent("songs.md")
        guard let data = try? Data(contentsOf: file) else { return }
        if let b = try? JSONDecoder.iso.decode(SongBook.self, from: data) { book = b }
        else {
            // Never overwrite something unreadable: set it aside.
            let bad = file.appendingPathExtension("bad")
            try? FileManager.default.removeItem(at: bad)
            try? FileManager.default.moveItem(at: file, to: bad)
            SetRadio.log("songs.json did not decode; kept as songs.json.bad")
        }
    }

    func save() {
        guard dirty else { return }
        dirty = false
        if let d = try? JSONEncoder.iso.encode(book) { try? d.write(to: file, options: .atomic) }
    }

    private func changed() {
        dirty = true
        save()
        onChange?()
    }

    // MARK: listening

    /// Playback moved from `from` to `to` in `set` (never across a seek).
    func heard(_ set: String, from: Double, to: Double) {
        guard let c = book.cue(set, at: (from + to) / 2), c.title != nil else { return }
        if session?.set != set || session?.start != c.start { save(); session = (set, c.start, 0, nil) }
        session!.heard += to - from
        if let i = session!.play, i < book.plays.count {
            book.plays[i].heard = session!.heard
            dirty = true // written at the next pause, skip or track change
            return
        }
        let cues = book.tracklists[set]!.cues
        let end = cues.first { $0.start > c.start }?.start
        let need = end.map { min(countsAfter, ($0 - c.start) / 2) } ?? countsAfter
        guard session!.heard >= need else { return }
        book.plays.append(SongPlay(at: Date(), set: set, start: c.start, heard: session!.heard))
        if book.plays.count > 20_000 { book.plays.removeFirst(book.plays.count - 20_000) }
        session!.play = book.plays.count - 1
        changed()
    }

    /// The set was skipped while this track played.
    func skipped(_ set: String, at position: Double) {
        guard let c = book.cue(set, at: position), c.title != nil else { return }
        if session?.set == set, session?.start == c.start, let i = session?.play, i < book.plays.count {
            book.plays[i].skipped = true
        } else {
            book.plays.append(SongPlay(at: Date(), set: set, start: c.start, heard: 0, skipped: true))
        }
        session = nil
        changed()
    }

    // MARK: saving

    /// Keeps the moment; returns the song name if the tracklist knows it.
    @discardableResult
    func saveMoment(set: String, setTitle: String, position: Double) -> String? {
        // Pressing twice on the same track is one save.
        let probe = SavedMoment(at: Date(), set: set, setTitle: setTitle, position: position)
        let name = book.savedCue(probe)?.name
        let dup = book.saved.contains { $0.set == set && (name != nil ? book.savedCue($0) == book.savedCue(probe) : abs($0.position - position) < 60) }
        if !dup {
            book.saved.append(probe)
            SetRadio.log("saved \(name ?? "a moment") at \(fmtDuration(position)) of \(setTitle)")
            changed()
            writeLog()
        }
        return name
    }

    /// Removes the latest save.
    func unsave() -> SavedMoment? {
        guard let m = book.saved.popLast() else { return nil }
        changed()
        writeLog()
        return m
    }

    func writeLog() {
        try? SongBook.markdown(book.library(.saved)).write(to: logFile, atomically: true, encoding: .utf8)
    }

    // MARK: tracklists

    func add(_ list: SetTracklist, for set: String) { book.tracklists[set] = list }

    func needsTracklist(_ set: String) -> Bool {
        if fetching.contains(set) { return false }
        if let t = retryAfter[set], Date() < t { return false }
        guard let l = book.tracklists[set] else { return true }
        // Comments arrive over time: look again after 3 days.
        return l.source == "none" && Date().timeIntervalSince(l.fetchedAt) > 3 * 86400
    }

    /// The set's metadata with up to 600 comments.
    private func info(_ set: String, ytdlp: String, sort: String) async throws -> [String: Any] {
        let args = ["--no-update", "--no-warnings", "--no-playlist", "--skip-download", "--write-comments",
                    "--extractor-args", "youtube:max_comments=600,500,100,10;comment_sort=\(sort)",
                    "-J", "https://www.youtube.com/watch?v=\(set)"]
        let (out, err, code) = try await YT.runProcess(ytdlp, args, timeout: 120)
        guard code == 0, let j = try JSONSerialization.jsonObject(with: out) as? [String: Any] else {
            throw YTError.failed(code, String(err.suffix(200)))
        }
        return j
    }

    private func tracklist(in j: [String: Any]) -> (cues: [Cue], source: String)? {
        Tracklist.best(description: j["description"] as? String ?? "",
                       comments: (j["comments"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String },
                       duration: j["duration"] as? Double ?? 0)
    }

    /// Reads the description and comments once. `countAsHeard`: a set finished before tracking began.
    func fetch(_ set: String, title: String, ytdlp: String, countAsHeard: Bool = false) async {
        guard needsTracklist(set) else { return }
        fetching.insert(set)
        defer { fetching.remove(set) }
        do {
            // "top" finds tracklists on popular sets but hides some comments; "new" lists them all.
            var j = try await info(set, ytdlp: ytdlp, sort: "top")
            var found = tracklist(in: j)
            if found == nil, (j["comments"] as? [Any])?.isEmpty == false {
                j = try await info(set, ytdlp: ytdlp, sort: "new")
                found = tracklist(in: j)
            }
            book.tracklists[set] = SetTracklist(setTitle: j["title"] as? String ?? title, fetchedAt: Date(),
                                                source: found?.source ?? "none", cues: found?.cues ?? [])
            if countAsHeard, let cues = found?.cues, !book.plays.contains(where: { $0.set == set }) {
                book.plays += cues.filter { $0.title != nil }.map { SongPlay(at: nil, set: set, start: $0.start, heard: 0) }
            }
            SetRadio.log(found.map { "tracklist: \($0.cues.count) tracks from the \($0.source) of \(title)" } ?? "no tracklist for \(title)")
            changed()
            if !book.saved.isEmpty { writeLog() } // a save made before the tracklist now has its name
        } catch {
            SetRadio.log("tracklist fetch failed for \(set): \(error)")
            retryAfter[set] = Date().addingTimeInterval(600)
        }
    }
}
