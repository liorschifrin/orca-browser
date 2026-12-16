import Foundation
import Testing
@testable import OrcaBrowser

struct HistoryTitleTests {
    private let post = URL(string: "https://x.com/NASA/status/123?s=46&t=abc")!
    private let clean = URL(string: "https://x.com/NASA/status/123")!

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

    @Test func titleReachesAddressXHandedOn() {
        var tracker = HistoryTitleTracker()
        tracker.arrive(at: post)
        #expect(tracker.named("X") == [post])
        tracker.handOn(to: clean)
        tracker.arrive(at: clean)
        #expect(tracker.named("X") == [clean])
        #expect(tracker.named("NASA on X: \"Liftoff\" / X") == [post, clean])
        // Later titles belong to this page only.
        #expect(tracker.named("(1) NASA on X: \"Liftoff\" / X") == [clean])
    }

    @Test func handoffToSameAddressNamesItOnce() {
        var tracker = HistoryTitleTracker()
        tracker.arrive(at: clean)
        tracker.handOn(to: clean)
        #expect(tracker.named("NASA on X: \"Liftoff\" / X") == [clean])
    }

    @Test func leavingWithoutHandoffKeepsTitlesApart() {
        var tracker = HistoryTitleTracker()
        let article = URL(string: "https://en.wikipedia.org/wiki/Moon")!
        tracker.arrive(at: article)
        tracker.arrive(at: URL(string: "https://en.wikipedia.org/wiki/Moon#Orbit")!)
        tracker.arrive(at: clean)
        #expect(tracker.named("NASA on X: \"Liftoff\" / X") == [clean])
    }

    @Test func abandonedHandoffKeepsTitlesApart() {
        var tracker = HistoryTitleTracker()
        let other = URL(string: "https://example.com/news")!
        tracker.arrive(at: post)
        tracker.handOn(to: clean)
        tracker.arrive(at: other)
        #expect(tracker.named("News") == [other])
    }

    @Test func onlyXPagesAreHandedOn() {
        var tracker = HistoryTitleTracker()
        let news = URL(string: "https://example.com/news")!
        tracker.arrive(at: news)
        tracker.handOn(to: clean)
        tracker.arrive(at: clean)
        #expect(tracker.named("NASA on X: \"Liftoff\" / X") == [clean])
    }
}
