import Foundation
import Testing
import LelvoCore

@Suite struct SearchMatcherTests {
    var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    @Test func everyQueryWordMustStartAKnownWord() {
        let known = SearchMatcher.words("Beach sunset Kochi Kerala") + ["2023", "june"]
        #expect(SearchMatcher.matches(query: SearchMatcher.words("sun"), known: known))
        #expect(SearchMatcher.matches(query: SearchMatcher.words("June 2023 beach"), known: known))
        #expect(!SearchMatcher.matches(query: SearchMatcher.words("beach dog"), known: known))
        #expect(!SearchMatcher.matches(query: SearchMatcher.words("each"), known: known))
        #expect(!SearchMatcher.matches(query: [], known: known))
    }

    @Test func accentsAndCaseDontMatter() {
        #expect(SearchMatcher.matches(query: SearchMatcher.words("CAFE"), known: SearchMatcher.words("Café de Flore")))
    }

    @Test func datesAreFoundByYearAndMonth() {
        let date = Date(timeIntervalSince1970: 1_686_000_000) // 5 June 2023
        var english = utc
        english.locale = Locale(identifier: "en_US")
        #expect(SearchMatcher.dateWords(date, calendar: english) == ["2023", "june"])
        #expect(SearchMatcher.dateWords(nil).isEmpty)
        var french = utc
        french.locale = Locale(identifier: "fr_FR")
        #expect(SearchMatcher.dateWords(date, calendar: french) == ["2023", "june", "juin"])
    }

    @Test func storedWordsAreCleanUniqueAndCapped() {
        let stored = SearchMatcher.storedWords(text: ["Hello hello WORLD", "a"], things: ["sea_lion", "outdoor"])
        #expect(stored == "sea lion outdoor hello world")
        #expect(SearchMatcher.storedWords(text: (0..<500).map { "w\($0)" }, things: [], limit: 10).split(separator: " ").count == 10)
    }

    @Test func nearbyPlacesShareACell() {
        #expect(SearchMatcher.placeCell(latitude: 9.9312, longitude: 76.2673) == SearchMatcher.placeCell(latitude: 9.9298, longitude: 76.2701))
        #expect(SearchMatcher.placeCell(latitude: 9.93, longitude: 76.26) != SearchMatcher.placeCell(latitude: 9.96, longitude: 76.26))
    }
}

@Suite struct SearchIndexTests {
    let index = SearchIndex(entries: [
        (id: "a", words: SearchMatcher.words("beach sunset Kochi 2023 june")),
        (id: "b", words: SearchMatcher.words("dog beach Goa 2024")),
        (id: "c", words: SearchMatcher.words("receipt cafe Kochi 2023")),
    ])

    @Test func findsByPrefixInTimelineOrder() {
        #expect(index.search("bea") == ["a", "b"])
        #expect(index.search("Kochi 2023") == ["a", "c"])
        #expect(index.search("kochi beach") == ["a"])
        #expect(index.search("café") == ["c"])
    }

    @Test func aWholeWordAlsoFindsWhatVisionCallsIt() {
        let index = SearchIndex(entries: [(id: "a", words: SearchMatcher.words("ocean people")),
                                          (id: "b", words: SearchMatcher.words("hill 2024")),
                                          (id: "c", words: SearchMatcher.words("bench"))])
        #expect(index.search("beach") == ["a"])
        #expect(index.search("sea") == ["a"])
        #expect(index.search("beach people") == ["a"])
        #expect(index.search("beach 2024").isEmpty)
        #expect(index.search("mountains") == ["b"])
        #expect(index.search("be") == ["c"], "A part of a word only finds words starting with it")
        #expect(SearchMatcher.matches(query: ["beach"], known: ["ocean"]))
    }

    @Test func missingWordsFindNothing() {
        #expect(index.search("cat").isEmpty)
        #expect(index.search("beach cat").isEmpty)
        #expect(index.search("  ").isEmpty)
        #expect(SearchIndex.empty.search("beach").isEmpty)
    }

    /// The same answers as checking every entry's words.
    @Test func agreesWithMatcher() {
        let entries = (0..<300).map { i in (id: "e\(i)", words: SearchMatcher.words("w\(i % 7) x\(i % 11) year\(2000 + i % 5)")) }
        let index = SearchIndex(entries: entries)
        for q in ["w3", "x1 w2", "year2003", "w", "x10 year2001"] {
            let slow = entries.filter { SearchMatcher.matches(query: SearchMatcher.words(q), known: $0.words) }.map(\.id)
            #expect(index.search(q) == slow, "\(q)")
        }
    }
}

@Suite struct SearchSuggestionsTests {
    /// Newest first, like the timeline.
    func sample() -> SearchSuggestions {
        var b = SearchSuggestions.Builder()
        b.add(id: "a", place: "Kochi", month: "December 2026", kinds: [.videos])
        b.add(id: "b", place: " Kozhikode ", month: "December 2026", kinds: [.favorites, .livePhotos])
        b.add(id: "c", place: "Kozhikode", month: "November 2026", kinds: [])
        b.add(id: "d", place: nil, month: "November 2026", kinds: [.videos])
        b.add(id: "e", place: "Kozhikode", month: nil, kinds: [])
        b.add(id: "f", place: "", month: "", kinds: [])
        return b.build()
    }

    @Test func countsAndNewestCovers() {
        let s = sample()
        #expect(s.places.map(\.title) == ["Kozhikode", "Kochi"])
        #expect(s.places.map(\.count) == [3, 1])
        #expect(s.places.map(\.coverId) == ["b", "a"])
        #expect(s.months.map(\.title) == ["December 2026", "November 2026"])
        #expect(s.months.map(\.coverId) == ["a", "c"])
        #expect(s.kinds.map(\.kind) == [.videos, .favorites, .livePhotos])
        #expect(s.kinds.first?.count == 2)
        #expect(s.coverIds == ["a", "b", "c"])
        #expect(SearchSuggestions.empty.places.isEmpty && SearchSuggestions.empty.coverIds.isEmpty)
    }

    @Test func placesTieBreakByName() {
        var b = SearchSuggestions.Builder()
        b.add(id: "1", place: "Wayanad", month: nil, kinds: [])
        b.add(id: "2", place: "Kochi", month: nil, kinds: [])
        #expect(b.build().places.map(\.title) == ["Kochi", "Wayanad"])
    }

    @Test func matchingWhileTyping() {
        let s = sample()
        #expect(s.matching("ko").map(\.title) == ["Kozhikode", "Kochi"])
        #expect(s.matching("KÓZ").map(\.title) == ["Kozhikode"])
        #expect(s.matching("2026").map(\.title) == ["December 2026", "November 2026"])
        #expect(s.matching("nov 2026").map(\.title) == ["November 2026"])
        #expect(s.matching("vid").map(\.category) == [.kind])
        #expect(s.matching("live ph").map(\.title) == ["Live Photos"])
        #expect(s.matching("ko", limit: 1).map(\.title) == ["Kozhikode"])
        #expect(s.matching("").isEmpty)
        #expect(s.matching("zzz").isEmpty)
    }

    /// Chosen or typed in full: its photos are showing, so it isn't offered again.
    @Test func exactTextIsLeftOut() {
        let s = sample()
        #expect(s.matching("Kochi").isEmpty)
        #expect(s.matching("kozhikode ").isEmpty)
        #expect(s.matching("december 2026").isEmpty)
    }
}
