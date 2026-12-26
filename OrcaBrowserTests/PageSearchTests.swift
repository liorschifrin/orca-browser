import XCTest
@testable import OrcaBrowser

final class PageSearchTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func page(_ source: PageSearch.Source, _ address: String, _ title: String?,
                      hoursAgo: Double = 1, visits: Int = 1, id: UUID? = UUID()) -> PageSearch.Candidate {
        PageSearch.Candidate(PageSearch.Page(
            source: source, tabID: source == .history ? nil : id, url: URL(string: address)!,
            title: title, date: now.addingTimeInterval(-hoursAgo * 3_600), visits: visits
        ))
    }

    private func titles(_ query: String, _ candidates: [PageSearch.Candidate], limit: Int = 5,
                        siteHost: String? = nil, showsAll: Bool = false) -> [String] {
        PageSearch.matches(for: query, in: candidates, limit: limit, siteHost: siteHost,
                           isTabsList: showsAll, now: now).map(\.title)
    }

    func testWordsMatchInAnyOrderFromTheTitleOrSite() {
        let pages = [
            page(.open, "https://www.seriouseats.com/ramen", "The Best Homemade Ramen"),
            page(.open, "https://example.com/soup", "Chicken Soup"),
        ]
        XCTAssertEqual(titles("ramen serious", pages), ["The Best Homemade Ramen"])
        XCTAssertEqual(titles("HOMEMADE", pages), ["The Best Homemade Ramen"])
        XCTAssertEqual(titles("ramen soup", pages), [])
    }

    func testWordsMatchTheirStartsNotTheMiddle() {
        let pages = [page(.open, "https://example.com/", "Spaghetti carbonara")]
        XCTAssertEqual(titles("carb", pages), ["Spaghetti carbonara"])
        XCTAssertEqual(titles("bonara", pages), [])
    }

    func testAccentsAndCaseAreIgnored() {
        let pages = [page(.open, "https://example.com/", "Café Crème")]
        XCTAssertEqual(titles("cafe creme", pages), ["Café Crème"])
    }

    func testTypingTheStartOfAnAddressFindsIt() {
        let pages = [page(.closed, "https://www.github.com/apple/swift", "Swift")]
        XCTAssertEqual(titles("github.com/apple/sw", pages), ["Swift"])
        XCTAssertEqual(titles("https://github.com/apple", pages), ["Swift"])
    }

    func testOneLetterShowsNothingUnlessSearchingTabs() {
        let pages = [page(.open, "https://example.com/", "Rust book")]
        XCTAssertEqual(titles("r", pages), [])
        XCTAssertEqual(titles("r", pages, showsAll: true), ["Rust book"])
    }

    func testNothingTypedListsEverythingBehindTheTabsChip() {
        let pages = [
            page(.history, "https://a.com/", "Old", hoursAgo: 200),
            page(.open, "https://b.com/", "Open one"),
            page(.closed, "https://c.com/", "Closed one", hoursAgo: 2),
        ]
        XCTAssertEqual(titles("", pages, showsAll: true), ["Open one", "Closed one", "Old"])
        XCTAssertEqual(titles("", pages), [])
    }

    func testEveryMatchIsFoundWithoutALimit() {
        let pages = (1...60).map { page(.open, "https://example.com/\($0)", "Ramen \($0)") }
        XCTAssertEqual(PageSearch.matches(for: "ramen", in: pages, now: now).count, 60)
    }

    func testTheTabsListIsNewestFirstWhateverTheKind() {
        let pages = [
            page(.open, "https://a.com/", "Ramen open", hoursAgo: 50),
            page(.history, "https://b.com/", "Ramen history", hoursAgo: 3),
            page(.closed, "https://c.com/", "Best ramen closed", hoursAgo: 1),
        ]
        XCTAssertEqual(titles("ramen", pages, showsAll: true), ["Best ramen closed", "Ramen history", "Ramen open"])
        XCTAssertEqual(titles("ramen", pages).first, "Ramen open")
    }

    /// "More in Tabs" turns a site's chip into a word of the search.
    func testASitesAddressAsAWordKeepsTheSearchOnThatSite() {
        let pages = [
            page(.open, "https://www.youtube.com/watch?v=1", "Lofi beats"),
            page(.open, "https://music.youtube.com/watch?v=2", "Lofi radio"),
            page(.open, "https://example.com/lofi", "Lofi blog"),
        ]
        XCTAssertEqual(Set(titles("youtube.com lofi", pages, showsAll: true)), ["Lofi beats", "Lofi radio"])
    }

    func testOpenBeatsClosedBeatsHistoryForTheSamePage() {
        let pages = [
            page(.history, "http://example.com/guide#intro", "Guide", visits: 40),
            page(.closed, "https://www.example.com/guide/", "Guide"),
            page(.open, "https://example.com/guide", "Guide", hoursAgo: 500),
        ]
        let matches = PageSearch.matches(for: "guide", in: pages, limit: 5, now: now)
        XCTAssertEqual(matches.map(\.source), [.open])
    }

    func testAnotherPortIsAnotherSite() {
        func key(_ address: String) -> String { PageSearch.dedupeKey(for: URL(string: address)!) }
        XCTAssertNotEqual(key("http://localhost:3000/dashboard"), key("http://localhost:8080/dashboard"))
        XCTAssertEqual(key("https://example.com:443/a"), key("http://example.com/a"))
    }

    func testOpenTabsComeFirstAndRecentClosedTabsBeatOneOffHistory() {
        let pages = [
            page(.history, "https://h.com/", "Ramen history", hoursAgo: 1),
            page(.closed, "https://c.com/", "Ramen closed", hoursAgo: 2),
            page(.open, "https://o.com/", "Ramen open", hoursAgo: 300),
        ]
        XCTAssertEqual(titles("ramen", pages), ["Ramen open", "Ramen closed", "Ramen history"])
    }

    func testAPageYouKeepVisitingBeatsAnOldClosedTab() {
        let pages = [
            page(.closed, "https://c.com/", "Ramen closed", hoursAgo: 24 * 20),
            page(.history, "https://h.com/", "Ramen favourite", hoursAgo: 24, visits: 30),
        ]
        XCTAssertEqual(titles("ramen", pages), ["Ramen favourite", "Ramen closed"])
    }

    func testHistoryMatchedOnlyByItsAddressNeedsRepeatVisits() {
        let once = page(.history, "https://x.com/posts/ramen-night", "Dinner plans", visits: 1)
        let often = page(.history, "https://y.com/ramen-club", "Club", visits: 3)
        XCTAssertEqual(titles("ramen", [once, often]), ["Club"])
        // Tabs are your own either way.
        let closed = page(.closed, "https://x.com/posts/ramen-night", "Dinner plans")
        XCTAssertEqual(titles("ramen", [closed]), ["Dinner plans"])
    }

    func testASiteChipKeepsToThatSite() {
        let pages = [
            page(.open, "https://www.youtube.com/watch?v=1", "Lofi beats"),
            page(.open, "https://m.youtube.com/watch?v=2", "Lofi mix"),
            page(.open, "https://soundcloud.com/lofi", "Lofi set"),
        ]
        XCTAssertEqual(Set(titles("lofi", pages, siteHost: "www.youtube.com")), ["Lofi beats", "Lofi mix"])
    }

    func testAPageWithoutATitleShowsItsSite() {
        let pages = [page(.open, "https://www.news.example.org/today", nil)]
        XCTAssertEqual(titles("news", pages), ["news.example.org"])
    }

    func testLimitKeepsTheBest() {
        let pages = (0..<10).map { page(.closed, "https://e.com/\($0)", "Note \($0)", hoursAgo: Double($0)) }
        XCTAssertEqual(titles("note", pages, limit: 2), ["Note 0", "Note 1"])
    }

    func testSearchResultsPagesAreRecognised() {
        let providers = SearchProvider.builtIns
        let keys = Set(providers.compactMap { PageSearch.searchPageKey(forSample: $0.url(for: "query")) })
        for address in [
            "https://www.google.com/search?q=ramen",
            "https://www.google.co.uk/search?q=ramen",
            "https://www.youtube.com/results?search_query=lofi",
            "https://www.amazon.com/s?k=pans",
        ] {
            XCTAssertTrue(PageSearch.isSearchResultsPage(URL(string: address)!, searchPages: keys), address)
        }
        for address in ["https://www.youtube.com/watch?v=1", "https://www.amazon.com/dp/B0", "https://docs.google.com/document/d/1"] {
            XCTAssertFalse(PageSearch.isSearchResultsPage(URL(string: address)!, searchPages: keys), address)
        }
    }

    func testTheTabsChipIsOfferedAndTakesItsShortcut() {
        let providers = SearchProvider.builtIns + [.tabs]
        XCTAssertEqual(SearchProvider.activation(for: "tabs ramen", in: providers)?.provider.id, SearchProvider.tabs.id)
        XCTAssertEqual(SearchProvider.activation(for: "tabs ramen", in: providers)?.query, "ramen")
        XCTAssertEqual(SearchProvider.bestSuggestion(for: "tab", in: providers)?.id, SearchProvider.tabs.id)
        XCTAssertTrue(SearchProvider.pickerMatches(for: "", in: providers).contains(.tabs))
        // Nothing to search on the web, and no suggestions sent anywhere.
        XCTAssertNil(SearchProvider.tabs.url(for: "ramen"))
        XCTAssertNil(SearchProvider.tabs.homeURL)
        XCTAssertNil(SearchSuggestionRequest.make(
            text: "ramen", provider: .tabs, enabled: true, isPresented: true, isEditing: true,
            isIncognito: false, inEnglish: false))
    }

    func testASiteWithTheSameShortcutWinsOverTheTabsChip() {
        let mine = SearchProvider(name: "Guitar Tabs", shortcuts: ["tabs"], template: "https://tabs.example/?q=%s")
        XCTAssertEqual(SearchProvider.activation(for: "tabs wonderwall", in: [mine, .tabs])?.provider.id, mine.id)
    }

    func testAgoLabels() {
        let calendar = Calendar.current
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now)!
        XCTAssertEqual(PageSuggestionRow.ago(noon.addingTimeInterval(-20), now: noon), "just now")
        XCTAssertEqual(PageSuggestionRow.ago(noon.addingTimeInterval(-5 * 60), now: noon), "5m ago")
        XCTAssertEqual(PageSuggestionRow.ago(noon.addingTimeInterval(-2 * 3_600), now: noon), "2h ago")
        XCTAssertEqual(PageSuggestionRow.ago(noon.addingTimeInterval(-24 * 3_600), now: noon), "yesterday")
        XCTAssertEqual(PageSuggestionRow.ago(noon.addingTimeInterval(-3 * 86_400), now: noon), "3d ago")
    }

    func testSuggestionsForMoreTypingKeepTheLastAnswerUp() throws {
        let make = { (text: String, provider: SearchProvider?) in
            SearchSuggestionRequest.make(text: text, provider: provider, enabled: true, isPresented: true,
                                         isEditing: true, isIncognito: false, inEnglish: false)
        }
        let ra = try XCTUnwrap(make("ra", nil))
        let ram = try XCTUnwrap(make("ram", nil))
        let youtube = SearchProvider.builtIns.first { $0.id == "youtube" }
        let onYouTube = try XCTUnwrap(make("ram", youtube))
        XCTAssertTrue(ram.continues(ra))
        XCTAssertFalse(onYouTube.continues(ra))
    }
}
