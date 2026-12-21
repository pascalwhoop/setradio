import Testing
@testable import SetRadio

@MainActor
struct TasteMapTests {
    @Test func startOffersASpread() {
        let s = TasteMap.suggest(picks: [])
        #expect(s.sections.count == 1)
        #expect(s.sections[0].names.count == 14)
        #expect(Set(s.sections[0].names).count == 14)
    }

    @Test func distantPicksBecomeSeparateAvenues() {
        let s = TasteMap.suggest(picks: ["Bonobo", "Monolink", "Berlin techno"])
        #expect(s.avenues == 3)
        #expect(s.sections.map(\.title) == ["Your picks", "More like Bonobo", "More like Monolink", "More like Berlin techno", "Something different"])
        let shown = s.sections.dropFirst().flatMap(\.names)
        #expect(Set(shown).count == shown.count)               // nothing twice
        #expect(!shown.contains { ["Bonobo", "Monolink", "Berlin techno"].contains($0) }) // picks not suggested again
        #expect(s.sections[3].names.contains("Ben Klock"))
    }

    @Test func closePicksShareAnAvenue() {
        #expect(TasteMap.suggest(picks: ["Bonobo", "Tycho"]).avenues == 1)
    }

    @Test func everyNameHasAQuery() {
        #expect(TasteMap.items.allSatisfy { !$0.query.isEmpty })
        #expect(TasteMap.byName.count == TasteMap.items.count)
    }
}

@MainActor
struct TasteMapHiddenTests {
    @Test func passedOnNamesAreNotSuggestedAgain() {
        let first = TasteMap.suggest(picks: ["Keinemusik"])
        let row = first.sections[1].names
        let again = TasteMap.suggest(picks: ["Keinemusik"], hidden: Set(row))
        #expect(Set(again.sections[1].names).isDisjoint(with: row))
        #expect(again.sections[1].names.count == row.count)
    }
}
