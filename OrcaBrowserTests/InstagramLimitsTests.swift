import Foundation
import JavaScriptCore
import Testing
@testable import OrcaBrowser

struct ReelBudgetTests {
    private let calendar = Calendar(identifier: .gregorian)

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    private func makeBudget() -> (ReelBudget, UserDefaults) {
        let defaults = UserDefaults(suiteName: "ReelBudgetTests-\(UUID())")!
        return (ReelBudget(defaults: defaults), defaults)
    }

    @Test func dayStartsAtSixInTheMorning() {
        #expect(ReelBudget.day(for: date(19, 5, 59), calendar: calendar) == "2026-11-18")
        #expect(ReelBudget.day(for: date(19, 6), calendar: calendar) == "2026-11-19")
        #expect(ReelBudget.day(for: date(19, 23, 59), calendar: calendar) == "2026-11-19")
        #expect(ReelBudget.day(for: date(1, 2), calendar: calendar) == "2026-10-31")
    }

    @Test func nextResetIsTheComingSixOClock() {
        #expect(ReelBudget.nextReset(after: date(19, 5), calendar: calendar) == date(19, 6))
        #expect(ReelBudget.nextReset(after: date(19, 6), calendar: calendar) == date(20, 6))
        #expect(ReelBudget.nextReset(after: date(19, 22), calendar: calendar) == date(20, 6))
    }

    @Test func countsEachReelOnce() {
        let (budget, _) = makeBudget()
        let now = Date()
        budget.record("a", at: now)
        budget.record("b", at: now)
        budget.record("a", at: now)
        #expect(budget.seen(at: now) == ["a", "b"])
    }

    @Test func incognitoReelsCountWithoutSavingTheirIDs() {
        let (budget, defaults) = makeBudget()
        budget.record("secret", isPrivate: true)
        budget.record("secret", isPrivate: true)
        #expect(budget.seen() == ["secret"])
        let relaunched = ReelBudget(defaults: defaults).seen()
        #expect(relaunched.count == 1)
        #expect(!relaunched.contains("secret"))
    }

    @Test func stopsAtTheLimit() {
        let (budget, _) = makeBudget()
        budget.record("a", limit: 2)
        budget.record("b", limit: 2)
        budget.record("c", limit: 2)
        #expect(budget.seen() == ["a", "b"])
    }

    @Test func startsOverTheNextDay() {
        let (budget, _) = makeBudget()
        let now = Date()
        budget.record("a", at: now)
        let tomorrow = now.addingTimeInterval(24 * 60 * 60)
        #expect(budget.seen(at: tomorrow).isEmpty)
        budget.record("b", at: tomorrow)
        #expect(budget.seen(at: tomorrow) == ["b"])
    }

    @Test func keepsTheCountBetweenLaunches() {
        let (budget, defaults) = makeBudget()
        budget.record("a")
        #expect(ReelBudget(defaults: defaults).seen() == ["a"])
        budget.reset()
        #expect(ReelBudget(defaults: defaults).seen().isEmpty)
    }
}

struct InstagramSettingsTests {
    private func makeSettings() -> AppSettings {
        AppSettings(defaults: UserDefaults(suiteName: "InstagramSettingsTests-\(UUID())")!)
    }

    @Test func onByDefaultWithTwentyReels() {
        let settings = makeSettings()
        #expect(settings.limitsReels)
        #expect(settings.instagramFollowingOnly)
        #expect(settings.reelLimit == 20)
    }

    @Test func pagesGetNothingWhenBothAreOff() {
        let settings = makeSettings()
        let budget = ReelBudget(defaults: UserDefaults(suiteName: "InstagramSettingsTests-\(UUID())")!)
        settings.limitsReels = false
        #expect(InstagramLimits.pageSettings(settings, budget: budget)?.reels == nil)
        settings.instagramFollowingOnly = false
        #expect(InstagramLimits.pageSettings(settings, budget: budget) == nil)
        #expect(InstagramLimits.setScript(nil).contains("window.__orcaInstagram = null;"))
    }
}

/// Runs the page script in JavaScriptCore with just enough of a page around it.
struct InstagramScriptTests {
    private func run(path: String, limit: Int, seen: [String], onScreen: Bool? = true) -> (posted: [String], wall: String?, errors: [String]) {
        let context = JSContext()!
        var problems: [String] = []
        context.exceptionHandler = { _, error in problems.append(error?.toString() ?? "unknown") }
        let settings = InstagramLimits.PageSettings(
            reels: .init(limit: limit, seen: seen, resetsAt: 9_999_999_999_999, resetsAtLabel: "6:00 AM"),
            followingOnly: false
        )
        context.evaluateScript("""
        var window = this;
        \(onScreen.map { "window.__orcaOnScreen = \($0);" } ?? "")
        var posted = [];
        var webkit = { messageHandlers: { \(InstagramLimits.messageName): { postMessage: (body) => posted.push(body.id) } } };
        var location = { hostname: 'www.instagram.com', pathname: '\(path)', search: '' };
        var history = { length: 1 };
        var innerHeight = 800;
        var byID = {};
        var element = () => {
          const node = { children: [], classList: { add() {}, toggle() {} }, textContent: '',
                         addEventListener() {}, remove() { delete byID[node.id]; } };
          node.append = (...items) => node.children.push(...items);
          node.appendChild = (item) => { byID[item.id] = item; item.isConnected = true; };
          return node;
        };
        var body = element();
        var document = { querySelectorAll: () => [], getElementById: (id) => byID[id] || null,
                         createElement: element, addEventListener() {}, visibilityState: 'visible',
                         head: element(), documentElement: element(), body };
        var setInterval = () => 0;
        var requestAnimationFrame = () => 0;
        var MutationObserver = function () { this.observe = () => {}; };
        var HTMLMediaElement = function () {};
        """)
        context.evaluateScript(InstagramLimits.setScript(settings) + InstagramLimits.source)
        let posted = context.evaluateScript("posted")?.toArray() as? [String] ?? []
        let wall = context.evaluateScript("byID['orca-ig-wall'] ? byID['orca-ig-wall'].children[0].textContent : null")
        return (posted, wall?.isNull == false ? wall?.toString() : nil, problems)
    }

    @Test func countsANewReel() {
        let result = run(path: "/reels/abc/", limit: 20, seen: ["x"])
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(result.posted == ["abc"])
        #expect(result.wall == nil)
    }

    @Test func aTabInTheBackgroundDoesntCount() {
        let result = run(path: "/reels/abc/", limit: 20, seen: [], onScreen: false)
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(result.posted.isEmpty)
        #expect(result.wall == nil)
    }

    @Test func aCountedReelIsntCountedAgain() {
        let result = run(path: "/reels/abc/", limit: 1, seen: ["abc"])
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(result.posted.isEmpty)
        #expect(result.wall == nil)
    }

    @Test func coversTheReelPastTheLimit() {
        let result = run(path: "/reels/abc/", limit: 2, seen: ["x", "y"])
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(result.posted.isEmpty)
        #expect(result.wall == "That's your 2 reels for today.")
    }

    /// A page that starts on a reel can't tell a link from a reload, so it
    /// isn't free.
    @Test func aReelOpenedFromALinkCounts() {
        let result = run(path: "/reel/abc/", limit: 2, seen: ["x", "y"])
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(result.wall == "That's your 2 reels for today.")
    }

    @Test func aPageTheAppHasntPlacedDoesntCount() {
        let result = run(path: "/reels/abc/", limit: 20, seen: [], onScreen: nil)
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(result.posted.isEmpty)
    }

    @Test func leavesOtherSitesAlone() {
        let context = JSContext()!
        var problems: [String] = []
        context.exceptionHandler = { _, error in problems.append(error?.toString() ?? "unknown") }
        context.evaluateScript("var window = this; var location = { hostname: 'example.com' };")
        context.evaluateScript(InstagramLimits.source)
        #expect(problems.isEmpty, "\(problems)")
    }
}
