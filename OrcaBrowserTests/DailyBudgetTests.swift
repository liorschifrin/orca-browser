import Foundation
import Testing
@testable import OrcaBrowser

struct DailyBudgetTests {
    private let calendar = Calendar(identifier: .gregorian)

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    private func makeBudget() -> (DailyBudget, UserDefaults) {
        let defaults = UserDefaults(suiteName: "DailyBudgetTests-\(UUID())")!
        return (DailyBudget(key: "test", defaults: defaults), defaults)
    }

    @Test func dayStartsAtSixInTheMorning() {
        #expect(DailyBudget.day(for: date(19, 5, 59), calendar: calendar) == "2026-11-18")
        #expect(DailyBudget.day(for: date(19, 6), calendar: calendar) == "2026-11-19")
        #expect(DailyBudget.day(for: date(19, 23, 59), calendar: calendar) == "2026-11-19")
        #expect(DailyBudget.day(for: date(1, 2), calendar: calendar) == "2026-10-31")
    }

    @Test func nextResetIsTheComingSixOClock() {
        #expect(DailyBudget.nextReset(after: date(19, 5), calendar: calendar) == date(19, 6))
        #expect(DailyBudget.nextReset(after: date(19, 6), calendar: calendar) == date(20, 6))
        #expect(DailyBudget.nextReset(after: date(19, 22), calendar: calendar) == date(20, 6))
    }

    @Test func countsEachOneOnce() {
        let (budget, _) = makeBudget()
        let now = Date()
        budget.record("a", at: now)
        budget.record("b", at: now)
        budget.record("a", at: now)
        #expect(budget.seen(at: now) == ["a", "b"])
    }

    @Test func incognitoOnesCountWithoutSavingTheirIDs() {
        let (budget, defaults) = makeBudget()
        budget.record("secret", isPrivate: true)
        budget.record("secret", isPrivate: true)
        #expect(budget.seen(showingPrivate: true) == ["secret"])
        let relaunched = DailyBudget(key: "test", defaults: defaults).seen(showingPrivate: true)
        #expect(relaunched.count == 1)
        #expect(!relaunched.contains("secret"))
    }

    @Test func onlyIncognitoPagesLearnWhatIncognitoCounted() {
        let (budget, _) = makeBudget()
        budget.record("open")
        budget.record("secret", isPrivate: true)
        #expect(budget.seen(showingPrivate: true) == ["open", "secret"])
        let normal = budget.seen()
        #expect(normal.count == 2)
        #expect(normal.first == "open")
        #expect(!normal.contains("secret"))
        // Seen in the open as well: counted once, and no longer a secret.
        budget.record("secret", limit: 2)
        #expect(budget.seen() == ["open", "secret"])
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
        #expect(DailyBudget(key: "test", defaults: defaults).seen() == ["a"])
        budget.reset()
        #expect(DailyBudget(key: "test", defaults: defaults).seen().isEmpty)
    }

    @Test func reelsAndPostsAreCountedApart() {
        let (reels, defaults) = makeBudget()
        let posts = DailyBudget(key: "posts", defaults: defaults)
        reels.record("a")
        #expect(posts.seen().isEmpty)
        #expect(DailyBudget(key: "posts", defaults: defaults).seen().isEmpty)
    }
}
