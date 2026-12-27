import LibreChatDomain
import Testing

struct SearchWordsTests {
    @Test func everyWordCountsInAnyOrderAndSpelling() {
        let words = SearchWords("  cafe \"Lisbon\" ")
        #expect(words.matches("Lisbon: the best cafés"))
        #expect(!words.matches("The best cafés"))
        #expect(!SearchWords(" ").matches("anything"))
    }

    @Test func sharePointsAtTheWordsInALongText() {
        let text = String(repeating: "word ", count: 300) + "Vienna " + String(repeating: "word ", count: 100)
        #expect(abs(SearchWords("vienna").share(in: text) - 0.75) < 0.01)
        #expect(SearchWords("lisbon").share(in: text) == 0)
        let code = String(repeating: "a = 1\n", count: 50) + "vienna = 2\n" + String(repeating: "x", count: 5_000)
        #expect(SearchWords("vienna").share(in: code, breaksLines: false) > 0.9)
        #expect(SearchWords("lisbon").share(in: "") == 0)
    }

    @Test func excerptShowsThePlaceWithMostWordsInALongText() {
        let text = String(repeating: "Trains leave every hour from the main station. ", count: 60)
            + "The **night train** to [Vienna](https://example.com) has beds. "
            + String(repeating: "More about buses here. ", count: 60)
        let excerpt = SearchWords("vienna train").excerpt(of: text)
        #expect(excerpt.contains("The night train to Vienna has beds."))
        #expect(excerpt.hasPrefix("…") && excerpt.hasSuffix("…"))
        #expect(excerpt.count < 170)
    }

    @Test func excerptOfTextWithoutTheWordsStartsAtItsBeginning() {
        #expect(SearchWords("viena").excerpt(of: "# Trip\n- Vienna\n- Graz") == "Trip Vienna Graz")
        #expect(SearchWords("trip").excerpt(of: "") == "")
    }

    @Test func marksWordBeginningsAndOnlyThenPlacesInsideWords() {
        let art = "Start with art, then smart artists"
        #expect(SearchWords("art").ranges(in: art).map { String(art[$0]) } == ["art", "art"])
        #expect(SearchWords("art").score(in: "An art") > SearchWords("art").score(in: "A start"))
        #expect(SearchWords("art now").score(in: "Start nowhere") > SearchWords("art now").score(in: "An art"))
        let japanese = "東京都の天気"
        #expect(SearchWords("京都").ranges(in: japanese).map { String(japanese[$0]) } == ["京都"])
        let overlap = "sunflower"
        #expect(SearchWords("sun sunflower").ranges(in: overlap).map { String(overlap[$0]) } == ["sunflower"])
    }

    @Test func neighbouringWordsAreMarkedAsOne() {
        let text = "Week 41, in short: a week\n41 days in all"
        #expect(SearchWords("week 41 in short").ranges(in: text).map { String(text[$0]) }
            == ["Week 41, in short", "week", "41", "in"])
    }
}
