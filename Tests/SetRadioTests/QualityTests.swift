import Foundation
import Testing
@testable import SetRadio

struct Case: Decodable {
    let title: String
    let channel: String?
    let real: Bool
    let duration: Double
    let verified: Bool?
    let views: Int?
    let ageDays: Int?
    let note: String?

    var track: Track {
        Track(id: String(abs(title.hashValue) % 100_000_000_000), title: title, duration: duration, channel: channel,
              verified: verified, views: views, ageDays: ageDays)
    }
}

enum Fixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }
    static let cases: [Case] = try! JSONDecoder().decode([Case].self, from: data("titles.json"))
    /// Default config as a new install gets it, with the built-in trusted channels.
    static let config = Config()
    static let ctx = QualityContext(explicit: [], trusted: Set(Quality.defaultTrustedChannels.map { $0.lowercased() }), blocked: [])

    /// Same decision the engine makes after the length filter: deny words, then minQuality.
    static func passes(_ c: Case) -> (Bool, String) {
        let t = c.track
        if let w = Quality.denyHit(t, hard: config.denyWords, soft: config.softDenyWords, ctx: ctx) { return (false, "deny \(w)") }
        let v = Quality.rate(t, ctx)
        return (v.score >= config.minQuality, "q\(Int(v.score)): " + v.reasons.joined(separator: ", "))
    }
}

@Suite struct TasteFixture {
    @Test func fixtureIsBigEnough() {
        #expect(Fixture.cases.count >= 60)
        #expect(Fixture.cases.contains { $0.real } && Fixture.cases.contains { !$0.real })
    }

    @Test func noFillerPasses() {
        let leaks = Fixture.cases.filter { !$0.real && Fixture.passes($0).0 }
        #expect(leaks.isEmpty, "filler passed: \(leaks.map { "\($0.title) [\(Fixture.passes($0).1)]" })")
    }

    @Test func realSetsPass() {
        let lost = Fixture.cases.filter { $0.real && !Fixture.passes($0).0 }
        #expect(lost.isEmpty, "real sets dropped: \(lost.map { "\($0.title) [\(Fixture.passes($0).1)]" })")
    }

    @Test func measuredCases() {
        func c(_ title: String) -> Case { Fixture.cases.first { $0.title == title }! }
        for t in ["Kerri Chandler 90s House Classics Set", "Jazz House Session at Ronnie Scotts", "Hernan Cattaneo - Resident Podcast 650"] {
            #expect(Fixture.passes(c(t)).0, "\(t)")
        }
        #expect(!Fixture.passes(c("Deep House Mix in Berlin")).0)
        #expect(!Fixture.passes(c("Knee Deep In Louisiana - Deep House Mix")).0)
    }
}

@Suite struct DenyWords {
    let hard = Config().denyWords, soft = Config().softDenyWords

    func hit(_ title: String, _ channel: String?, trusted: Set<String> = []) -> String? {
        let ctx = QualityContext(explicit: [], trusted: trusted, blocked: [])
        return Quality.denyHit(Track(id: "x", title: title, duration: 5400, channel: channel), hard: hard, soft: soft, ctx: ctx)
    }

    @Test func softWordsAreSoft() {
        #expect(!hard.contains("jazz") && !hard.contains("90s") && !hard.contains("podcast"))
        #expect(soft.contains("jazz") && soft.contains("piano"))
    }
    @Test func hardWordsAlwaysDrop() {
        #expect(hit("Trance Mix", "Mixmag", trusted: ["mixmag"]) == "trance")
        #expect(hit("Deep House lofi set", nil) == "lofi")
    }
    @Test func softWordsDropOnlyUntrustedNoContext() {
        #expect(hit("Smooth Jazz for Work", "Cafe") == "jazz")
        #expect(hit("Jazz House Session", "Cafe") == nil)           // house context
        #expect(hit("Jazz Piano Night", "Mixmag", trusted: ["mixmag"]) == nil)
        #expect(hit("Kerri Chandler 90s Classics", "Someone") == nil) // known artist
    }
}

@Suite struct ConfigMigration {
    @Test func v3ConfigMovesOldDefaultsAndKeepsUserEdits() throws {
        let json = #"{"version":3,"denyWords":["trance","jazz","piano","podcast","90s","my own word"],"trustedChannels":["Foo"],"minCachedHours":7}"#
        var c = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
        c.migrate()
        #expect(c.version == Config.currentVersion)
        #expect(c.denyWords.contains("trance") && c.denyWords.contains("my own word"))
        #expect(!c.denyWords.contains("jazz") && !c.denyWords.contains("podcast"))
        #expect(c.softDenyWords.contains("jazz") && c.softDenyWords.contains("90s") && c.softDenyWords.contains("piano"))
        #expect(c.trustedChannels == ["Foo"] && c.minCachedHours == 7)
    }
    @Test func userWhoRemovedWordsDoesNotGetThemBack() throws {
        let json = #"{"version":3,"denyWords":["trance"],"softDenyWords":[]}"#
        var c = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
        c.migrate()
        #expect(c.denyWords == ["trance"] && c.softDenyWords.isEmpty)
    }
    @Test func currentConfigIsUntouched() {
        var c = Config(); let before = c.denyWords
        c.migrate()
        #expect(c.denyWords == before)
    }
}

@Suite struct Duplicates {
    func t(_ id: String, _ title: String, _ d: Double = 5400) -> Track { Track(id: id, title: title, duration: d, channel: nil) }

    @Test func differentSeriesUploadsAreNotDuplicates() {
        #expect(!Quality.isDuplicate(t("a", "Boiler Room: Kerri Chandler New York"), of: t("b", "Boiler Room: Solomun Tulum", 5401)))
        #expect(!Quality.isDuplicate(t("a", "HÖR - Cassy"), of: t("b", "HÖR - Dixon", 5399)))
        #expect(!Quality.isDuplicate(t("a", "Dixon live at Printworks"), of: t("b", "Dixon live at Fabric", 5400)))
    }
    @Test func reuploadsAreDuplicates() {
        #expect(Quality.isDuplicate(t("a", "Black Coffee for Cercle"), of: t("b", "Black Coffee for Cercle (Full Set)", 5402)))
        #expect(Quality.isDuplicate(t("a", "Solomun | Boiler Room Tulum"), of: t("b", "SOLOMUN - Boiler Room Tulum DJ Set", 5400)))
        #expect(Quality.isDuplicate(t("a", "Same Title"), of: t("b", "same title!", 5400)))
    }
    @Test func lengthStillMatters() {
        #expect(!Quality.isDuplicate(t("a", "Black Coffee for Cercle"), of: t("b", "Black Coffee for Cercle", 6000)))
        #expect(!Quality.isDuplicate(t("a", "Black Coffee for Cercle"), of: t("a", "Black Coffee for Cercle")))
    }
}

@Suite struct ChannelPieces {
    @Test func collabsSplit() {
        #expect(Quality.channelPieces("Ritter Butzke and Maceo Plex") == ["ritter butzke", "maceo plex"])
        #expect(Quality.channelPieces("DJ Mag and 3 more") == ["dj mag"])
        #expect(Quality.channelPieces("Dixon, Ame and 2 more") == ["dixon", "ame"])
        #expect(Quality.channelPieces("Dixon - Topic") == ["dixon"])
    }
    @Test func singleNamesWithAndStayWhole() {
        #expect(Quality.channelPieces("Chill and Groove") == ["chill and groove"])
        #expect(Quality.channelPieces("Deep House and Techno Radio") == ["deep house and techno radio"])
        #expect(Quality.channelPieces(nil) == [])
    }
}

@Suite struct UpNextParser {
    @Test func parsesWatchPage() throws {
        let html = String(decoding: try Fixture.data("watch-page.html"), as: UTF8.self)
        let r = try YT.parseUpNext(html: html, id: "XXXXXXXXXXX")
        #expect(r.autoplay == "AAAAAAAAAA2")
        #expect(r.signedIn == false)
        #expect(r.items.map(\.id) == ["AAAAAAAAAA2", "BBBBBBBBBB3", "CCCCCCCCCC5"]) // playlist lockup skipped
        let a = r.items[0], b = r.items[1], live = r.items[2]
        #expect(a.title == "Honey Dijon | Boiler Room London" && a.channel == "Boiler Room")
        #expect(a.duration == 4264 && a.verified == true && a.views == 1_200_000 && a.ageDays == 1095)
        #expect(b.verified == false && b.views == 523_401 && b.ageDays == 60 && b.duration == 7510)
        #expect(live.duration == 0) // LIVE badge: filtered later by length
    }
    @Test func rejectsPageWithoutData() {
        #expect(throws: (any Error).self) { try YT.parseUpNext(html: "<html>consent</html>", id: "x") }
    }
}
