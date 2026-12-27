import Foundation
import AVFoundation
import Testing
@testable import SetRadio

@Suite struct TracklistTests {
    let comment = """
    Tracklist:
    0:00 Booka Shade - Broken Glass (Helsloot Remix)
    7:03 Raul Ojamaa, Ornery, Mick Pedaja & Bondi - Aurora (Bondi Remix)
    9:26 Lipps, Inc. - Funkytown (Long Version)
    11:00 ID - ID
    53:30 Fahlberg & Arodes - If Your Girl Only Knew
    1:00:11 Radiohead - Everything In Its Right Place
    Found with CrateWire
    """

    @Test func parsesACommentTracklist() throws {
        let cues = try #require(Tracklist.parse(comment, duration: 8225))
        #expect(cues.count == 6)
        #expect(cues[2].name == "Lipps, Inc. – Funkytown (Long Version)")
        #expect(cues[3].name == nil) // unnamed ID still ends the track before it
        #expect(cues[5].start == 3611)
        #expect(cues[Tracklist.index(at: 3459, in: cues)!].artist == "Fahlberg & Arodes")
    }

    @Test func acceptsNumberedAndBracketedLines() {
        let text = (1...5).map { "\($0). [\($0):00:00] - Artist \($0) – Title" }.joined(separator: "\n")
        #expect(Tracklist.parse(text, duration: 6 * 3600)?.first?.artist == "Artist 1")
    }

    @Test func rejectsWhatIsNotATracklist() {
        // favourite moments, not songs
        #expect(Tracklist.parse("1:00 wow\n2:00 so good\n3:00 the drop\n4:00 tears\n5:00 again", duration: 3600) == nil)
        // too few songs
        #expect(Tracklist.parse("1:00 A - B\n2:00 C - D", duration: 3600) == nil)
        // times going backwards
        #expect(Tracklist.parse("5:00 A - B\n4:00 C - D\n6:00 E - F\n7:00 G - H\n8:00 I - J", duration: 3600) == nil)
        // longer than the set: it belongs to another video
        #expect(Tracklist.parse(comment, duration: 1800) == nil)
    }

    @Test func descriptionWinsOtherwiseTheFullestComment() {
        let short = comment.components(separatedBy: "\n").dropLast(2).joined(separator: "\n") // 4 named: not enough
        #expect(Tracklist.best(description: "", comments: ["nice", short, comment], duration: 8225)?.source == "comment")
        #expect(Tracklist.best(description: comment, comments: [], duration: 8225)?.source == "description")
    }
}

@Suite struct SongBookTests {
    func book() -> SongBook {
        var b = SongBook()
        let cues = [Cue(start: 0, artist: "A", title: "One"), Cue(start: 300, artist: "B", title: "Two"), Cue(start: 600, artist: nil, title: nil)]
        b.tracklists["s1"] = SetTracklist(setTitle: "Set 1", fetchedAt: Date(), source: "comment", cues: cues)
        b.tracklists["s2"] = SetTracklist(setTitle: "Set 2", fetchedAt: Date(), source: "comment",
                                          cues: [Cue(start: 60, artist: "a", title: "one")])
        return b
    }

    @Test func mergesTheSameSongAcrossSets() {
        var b = book()
        b.plays = [SongPlay(at: Date(), set: "s1", start: 0, heard: 200), SongPlay(at: Date(), set: "s2", start: 60, heard: 90)]
        let songs = b.library()
        #expect(songs.count == 1)
        #expect(songs[0].plays == 2)
        #expect(songs[0].sets.count == 2)
    }

    @Test func aSaveEarlyInATrackMeansTheOneBefore() {
        var b = book()
        b.saved = [SavedMoment(at: Date(), set: "s1", setTitle: "Set 1", position: 310)]
        #expect(b.library(.saved).first?.name == "A – One")
        b.saved[0].position = 400
        #expect(b.library(.saved).first?.name == "B – Two")
    }

    @Test func keepsAMomentWithoutAName() {
        var b = book()
        b.saved = [SavedMoment(at: Date(), set: "zz", setTitle: "No list", position: 3459)]
        let s = b.library(.saved).first
        #expect(s?.name == "Unknown track at 57:39")
        #expect(s?.beatport == nil)
        #expect(s?.listenURL.absoluteString == "https://www.youtube.com/watch?v=zz&t=3459s")
    }

    @Test func exportsAreSafe() {
        var b = book()
        b.tracklists["s1"]!.cues[0] = Cue(start: 0, artist: "=HYPERLINK(\"x\")", title: "[x](javascript:1)")
        b.plays = [SongPlay(at: Date(), set: "s1", start: 0, heard: 100)]
        #expect(SongBook.csv(b.library()).contains("\"'=HYPERLINK(\"\"x\"\")"))
        #expect(!SongBook.markdown(b.library()).contains("](javascript"))
    }
}

@MainActor @Suite struct ListeningTests {
    func songs() throws -> (Songs, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let s = Songs(folder: dir)
        s.add(SetTracklist(setTitle: "Set", fetchedAt: Date(), source: "comment",
                           cues: [Cue(start: 0, artist: "A", title: "One"), Cue(start: 300, artist: "B", title: "Two")]), for: "x")
        return (s, dir)
    }

    @Test func countsATrackOnceAfterAMinute() throws {
        let (s, dir) = try songs()
        s.heard("x", from: 0, to: 30)
        #expect(s.book.plays.isEmpty)
        s.heard("x", from: 30, to: 60)
        s.heard("x", from: 60, to: 90)
        #expect(s.book.plays.count == 1)
        #expect(s.book.plays[0].heard == 90)
        s.heard("x", from: 300, to: 330) // next track, not long enough yet
        #expect(s.book.plays.count == 1)
        s.skipped("x", at: 330)
        #expect(s.book.plays.last?.skipped == true)
        #expect(Songs(folder: dir).book.plays.count == 2) // on disk
    }

    @Test func savingTwiceIsOneSaveAndUnsaveUndoesIt() throws {
        let (s, dir) = try songs()
        #expect(s.saveMoment(set: "x", setTitle: "Set", position: 100) == "A – One")
        s.saveMoment(set: "x", setTitle: "Set", position: 200)
        #expect(s.book.saved.count == 1)
        let md = dir.appendingPathComponent("songs.md")
        #expect(try String(contentsOf: md, encoding: .utf8).contains("A – One"))
        #expect(s.unsave() != nil)
        #expect(s.book.saved.isEmpty)
    }
}

@Suite struct TracklistSafetyTests {
    @Test func stripsControlCharactersFromCommentText() {
        let text = (1...5).map { "\($0):00 Art\u{1B}]8;;x\u{07}ist\($0) - Ti\u{202E}tle" }.joined(separator: "\n")
        let cue = Tracklist.parse(text, duration: 3600)?.first
        #expect(cue?.artist == "Art]8;;xist1")
        #expect(cue?.title == "Title")
    }
}

@Suite struct BrokenFileTests {
    @Test func tellsABrokenFileFromAGoodOne() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let good = dir.appendingPathComponent("good.m4a"), bad = dir.appendingPathComponent("bad.m4a")
        try writeSilence(to: good)
        try Data(repeating: 7, count: 100_000).write(to: bad)
        #expect(Player.decodes(good))
        #expect(!Player.decodes(bad))
        #expect(!Player.decodes(dir.appendingPathComponent("missing.m4a")))
    }

    private func writeSilence(to url: URL) throws {
        let f = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2])
        let buf = try #require(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 44100))
        buf.frameLength = 44100
        try f.write(from: buf)
    } // the file is finished when `f` goes away
}
