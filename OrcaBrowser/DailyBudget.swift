import Foundation

/// What has been counted toward a daily limit: reels on Instagram, posts on X.
/// A day runs from `resetHour` to `resetHour` the next morning, in local time.
@Observable
final class DailyBudget {
    static let reels = DailyBudget(key: "reelBudget.v1")
    static let xPosts = DailyBudget(key: "xPostBudget.v1")
    static let resetHour = 6

    @ObservationIgnored private let key: String
    @ObservationIgnored private let defaults: UserDefaults
    /// The day the list belongs to, as `day(for:)` names it.
    private(set) var day: String
    /// The saved list of IDs. One from an Incognito tab is saved as a placeholder,
    /// so it still counts but its ID never reaches the disk.
    private var saved: [String]
    /// The real IDs behind this launch's placeholders.
    private var privateIDs: [String: String] = [:]

    private struct Saved: Codable {
        var day: String
        var seen: [String]
    }

    init(key: String, defaults: UserDefaults = .standard) {
        self.key = key
        self.defaults = defaults
        let saved = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        day = saved?.day ?? ""
        self.saved = saved?.seen ?? []
    }

    /// The IDs counted on the day `now` falls in. Those counted in Incognito
    /// stay placeholders unless `showingPrivate`: they still count toward the
    /// limit everywhere, but only an Incognito page learns which they were.
    func seen(at now: Date = .now, showingPrivate: Bool = false) -> [String] {
        guard day == Self.day(for: now) else { return [] }
        return showingPrivate ? saved.map { privateIDs[$0] ?? $0 } : saved
    }

    /// Counts an ID, unless `limit` of them are already counted today.
    func record(_ id: String, limit: Int = .max, isPrivate: Bool = false, at now: Date = .now) {
        let today = Self.day(for: now)
        if day != today {
            day = today
            saved = []
            privateIDs = [:]
        }
        // Seen in Incognito, now seen in the open: it's no secret any more.
        if !isPrivate, let placeholder = privateIDs.first(where: { $0.value == id })?.key,
           let index = saved.firstIndex(of: placeholder) {
            saved[index] = id
            privateIDs[placeholder] = nil
            save()
            return
        }
        guard !seen(at: now, showingPrivate: true).contains(id), saved.count < limit else { return }
        if isPrivate {
            let placeholder = "private-\(UUID().uuidString)"
            privateIDs[placeholder] = id
            saved.append(placeholder)
        } else {
            saved.append(id)
        }
        save()
    }

    /// Starts today's count over.
    func reset() {
        saved = []
        privateIDs = [:]
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Saved(day: day, seen: saved)) {
            defaults.set(data, forKey: key)
        }
    }

    /// The calendar date a day started on: before the reset hour, it's
    /// still yesterday.
    static func day(for date: Date, calendar: Calendar = .current) -> String {
        let early = calendar.component(.hour, from: date) < resetHour
        let start = early ? calendar.date(byAdding: .day, value: -1, to: date) ?? date : date
        let parts = calendar.dateComponents([.year, .month, .day], from: start)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The next time the count starts over.
    static func nextReset(after date: Date, calendar: Calendar = .current) -> Date {
        calendar.nextDate(
            after: date, matching: DateComponents(hour: resetHour, minute: 0, second: 0),
            matchingPolicy: .nextTime
        ) ?? date.addingTimeInterval(24 * 60 * 60)
    }
}
