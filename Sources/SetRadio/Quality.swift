import Foundation

/// Tells real DJ sets (an artist playing somewhere) from filler: faceless "Black Coffee Style
/// Vol. 31" compilations, focus/coffee/work playlists, fan concert edits, reuploads.
///
/// Every rule adds or subtracts points and leaves a reason, so `setradio why <id>` and
/// `candidates` can show exactly why something was kept or dropped. Sets below
/// `config.minQuality` are never queued. Above it, the score boosts the set's rank.
struct QualityVerdict {
    let score: Double
    let reasons: [String]
}

struct QualityContext {
    /// Channels you named in config: their format is accepted as-is (mood words included).
    var explicit: Set<String> = []
    /// Lowercased channel names (built-in series + your config + channels of sets you loved
    /// or put in your playlist). Finished sets don't count: filler sometimes just runs on.
    var trusted: Set<String>
    /// Lowercased channel names you blocked, or whose sets you banned twice.
    var blocked: Set<String>
}

enum Quality {
    /// Series and labels that only post real sets.
    static let defaultTrustedChannels = [
        "Cercle", "Boiler Room", "Mixmag", "DJ Mag", "Resident Advisor", "HÖR BERLIN", "Anjunadeep",
        "Defected Records", "Glitterbox", "Tomorrowland", "MayanWarrior", "keinemusik", "EXIT Festival",
        "Dekmantel", "ARTE Concert", "Beatport", "Ritter Butzke", "TIME : LESS", "This Never Happened",
        "Club Space", "The Lot Radio", "Rinse FM", "NTS Radio", "Kiosk Radio", "Fault Radio",
        "Elevator Music", "Time Warp", "Music On Festival", "Robot Heart", "Diynamic", "Afterlife",
        "Solid Grooves", "Hot Creations", "Circoloco", "Awakenings", "Movement", "Lab LDN",
        "Black House Radio", "Be-At.TV", "Worldwide FM", "Cafe Mambo Ibiza", "Hï Ibiza", "Ushuaïa Ibiza",
    ]

    // Regexes run on the lowercased title.
    private static let occasion = re(#"(\s@\s?\S|^@|\blive (at|from|in|on|for|above|@)\b|\bfor cercle\b|boiler room|essential mix|\bdj set\b|\blive ?set\b|\bfull set\b|\bb2b\b|\bb4b\b|\(live\)|mayan warrior|burning man|robot heart|festival|open air|closing|opening party|takeover|mixmag|\blab (london|la|ldn|nyc)\b|tomorrowland|kappa|s[oó]nar|dekmantel|time warp|printworks|drumsheds|\bra sessions?\b|resident advisor|lot ?radio|kiosk radio|\bhör\b|\bdc-?10\b|ushua[iï]a|pacha|amnesia|circoloco|awakenings|\bade 20\d\d|radio 1|\bsessions? ?#?\d+\b|\bpres\.)"#)
    private static let style = re(#"\b(style|type beat|type)\b|\bvibes vol"#)
    private static let volume = re(#"\bvol\.?\s*\d+|\bno\.\s*\d+|\bpt\.\s*\d"#)
    private static let activity = re(#"\b(work|working|focus|study|studying|productivity|productive|coding|flow state|(?<!black )coffee|caf[eé]|breakfast|brunch|cooking|pancakes?|crepes?|relax|relaxing|relaxed|cozy|lounge|spa|yoga|overthinking|ambience|ambient|no ads|playlist|background|chillout|good vibes|villa vibes|rainy|ceo|sleep|slumber|day drinking|easy listening|for your|feel like|calming|vibes)\b"#)
    private static let concert = re(#"\b(full concert|concert|multi-?cam|full show|fan made|minecraft|\d+\+? videos|reaction|twitch stream)\b"#)
    private static let genreFirst = re(#"^([\p{L}0-9&'’]+\s){0,4}?(house|techno|afro|disco|grooves?|electronic|melodic|lounge|chill)\b[^|]*\b(mix|mixtape|music|session|beats|set)\b"#)
    private static let artistDash = re(#"^[^|\-–]{2,40}\s[-–|]\s"#)
    private static let genreWord = re(#"\b(house|techno|mix|afro|deep|melodic|chill|sunset|summer|groov\w*|vibes)\b"#)
    private static let compilation = re(#"\b(best of|greatest hits|top \d+|hits 20\d\d|& more|and more|tribute|mixed by|old tracks)\b"#)
    // On the original title: " at <Capitalised place>".
    private static let atPlace = try! NSRegularExpression(pattern: #"\s(at|above|in)\s+\p{Lu}"#)

    static func rate(_ t: Track, _ ctx: QualityContext) -> QualityVerdict {
        var score = 0.0
        var why: [String] = []
        func add(_ pts: Double, _ reason: String) { score += pts; why.append((pts > 0 ? "+" : "") + "\(Int(pts)) \(reason)") }

        let title = t.title.lowercased()
        let pieces = channelPieces(t.channel)

        if let b = pieces.first(where: { ctx.blocked.contains($0) }) { add(-10, "blocked channel (\(b))") }
        if let c = pieces.first(where: { ctx.trusted.contains($0) }) { add(3, "trusted channel (\(c))") }
        if t.verified == true { add(1, "verified channel") }
        if let v = t.views {
            if v >= 1_000_000 { add(1, "\(fmtViews(v)) views") }
            else if v < 1_000, (t.ageDays ?? 0) > 30 { add(-1, "only \(v) views") }
        }

        let hasOccasion = match(occasion, title) || atPlace.firstMatch(in: t.title, range: NSRange(t.title.startIndex..., in: t.title)) != nil
        if hasOccasion { add(2, "names an event, venue or series") }
        else if let r = title.range(of: #"\s[-–|]\s"#, options: .regularExpression), match(artistDash, title),
                !match(genreWord, String(title[..<r.lowerBound])) { add(1, "artist – title format") }

        let titleKey = alnum(title)
        if let c = pieces.first(where: { alnum($0).count >= 3 && titleKey.hasPrefix(alnum($0)) }) {
            add(2, "posted by the artist (\(c))")
        }

        if match(style, title) { add(-4, "\"artist style\" compilation") }
        if match(volume, title) { add(-2, "numbered volume") }
        // Precision over recall: mood wording counts against everyone except channels you named
        // in config.trustedChannels. A channel trusted only via your playlist still pays.
        let trustedChannel = pieces.contains { ctx.trusted.contains($0) }
        let namedChannel = pieces.contains { ctx.explicit.contains($0) }
        if let w = firstMatch(activity, title) {
            if namedChannel { why.append("0 mood wording (\(w)) ignored: in trustedChannels") } else { add(-3, "mood/activity playlist (\(w))") }
        }
        if match(concert, title) { add(-3, "concert or fan edit") }
        if !hasOccasion, !trustedChannel, match(genreFirst, title) { add(-2, "genre title, no artist") }
        if match(compilation, title) { add(-3, "compilation") }
        if t.title.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || (0x1D400...0x1D7FF).contains($0.value) }) {
            add(-2, "emoji or fancy text")
        }
        let commas = title.filter { $0 == "," }.count
        let slashes = title.components(separatedBy: " / ").count - 1
        if (commas >= 2 && title.contains("mix")) || commas >= 3 || slashes >= 2 { add(-2, "lists other artists") }

        return QualityVerdict(score: score, reasons: why)
    }

    /// "Ritter Butzke and Maceo Plex" -> ["ritter butzke", "maceo plex"]; "DJ Mag and 3 more" -> ["dj mag"].
    static func channelPieces(_ channel: String?) -> [String] {
        guard var c = channel?.lowercased().trimmingCharacters(in: .whitespaces), !c.isEmpty else { return [] }
        if c.hasSuffix(" - topic") { c = String(c.dropLast(8)) }
        if let r = c.range(of: #" and \d+ more$"#, options: .regularExpression) { c = String(c[..<r.lowerBound]) }
        return c.components(separatedBy: " and ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Same set uploaded twice (reuploads): equal length within 3 s and the same first word.
    static func isDuplicate(_ t: Track, of other: Track) -> Bool {
        guard t.id != other.id, t.duration > 0, abs(t.duration - other.duration) <= 3 else { return false }
        let a = alnum(t.title.lowercased().split(separator: " ").first.map(String.init) ?? "")
        let b = alnum(other.title.lowercased().split(separator: " ").first.map(String.init) ?? "")
        return !a.isEmpty && a == b
    }

    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    private static func match(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
    private static func firstMatch(_ r: NSRegularExpression, _ s: String) -> String? {
        guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let rr = Range(m.range, in: s) else { return nil }
        return String(s[rr])
    }
    private static func alnum(_ s: String) -> String { String(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init)) }
    private static func fmtViews(_ v: Int) -> String { v >= 1_000_000 ? "\(v / 1_000_000)M" : "\(v / 1000)k" }
}
