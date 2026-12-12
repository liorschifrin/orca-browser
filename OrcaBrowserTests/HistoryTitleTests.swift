import Foundation
import Testing
@testable import OrcaBrowser

struct HistoryTitleTests {
    private let post = URL(string: "https://x.com/NASA/status/123?s=46&t=abc")!
    private let clean = URL(string: "https://x.com/NASA/status/123")!
    private let start = Date(timeIntervalSince1970: 1_000)

    @Test(arguments: [
        ("X", "https://x.com/NASA/status/1", true),
        ("(3) X", "https://x.com/NASA/status/1", true),
        ("  ", "https://x.com/home", true),
        ("Twitter", "https://mobile.twitter.com/NASA", true),
        ("NASA on X: \"Liftoff\" / X", "https://x.com/NASA/status/1", false),
        ("Home / X", "https://x.com/home", false),
        ("X", "https://example.com/x", false),
    ])
    func standInTitles(title: String, address: String, expected: Bool) {
        #expect(HistoryTitleTracker.isStandIn(title, for: URL(string: address)!) == expected)
    }

    @Test func titleReachesAddressPassedThroughBeforeNaming() {
        var tracker = HistoryTitleTracker()
        tracker.arrive(at: post, title: nil, now: start)
        #expect(tracker.named("X") == [post])
        tracker.arrive(at: clean, title: nil, now: start.addingTimeInterval(2))
        #expect(tracker.named("X") == [clean])
        #expect(tracker.named("NASA on X: \"Liftoff\" / X") == [post, clean])
        // Later titles belong to this page only.
        #expect(tracker.named("(1) NASA on X: \"Liftoff\" / X") == [clean])
    }

    @Test func namedPageKeepsItsOwnTitle() {
        var tracker = HistoryTitleTracker()
        let home = URL(string: "https://x.com/home")!
        tracker.arrive(at: home, title: nil, now: start)
        _ = tracker.named("Home / X")
        tracker.arrive(at: clean, title: nil, now: start.addingTimeInterval(1))
        #expect(tracker.named("NASA on X: \"Liftoff\" / X") == [clean])
    }

    @Test func pageReadForAWhileIsNotPassedThrough() {
        var tracker = HistoryTitleTracker()
        tracker.arrive(at: post, title: nil, now: start)
        tracker.arrive(at: clean, title: nil, now: start.addingTimeInterval(HistoryTitleTracker.passThroughWindow + 1))
        #expect(tracker.named("NASA on X: \"Liftoff\" / X") == [clean])
    }

    @Test func restoredPageShowingItsTitleIsNamed() {
        var tracker = HistoryTitleTracker()
        tracker.arrive(at: post, title: "NASA on X: \"Liftoff\" / X", now: start)
        tracker.arrive(at: clean, title: nil, now: start.addingTimeInterval(1))
        #expect(tracker.named("Other on X: \"Hi\" / X") == [clean])
    }
}
