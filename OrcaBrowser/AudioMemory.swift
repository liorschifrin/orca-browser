import Foundation

/// What the app remembers about audio on web pages: your place in each long
/// track, for when the page reloads or you come back to it, and the speed you
/// picked on each site. Incognito tabs don't use it, and clearing a page or
/// site from the history clears it here too.
final class AudioMemory {
    static let shared = AudioMemory(defaults: .standard)

    private struct Place: Codable {
        var time: Double
        var date: Date
    }

    private struct Saved: Codable {
        /// By page, then by the track's address.
        var places: [String: [String: Place]] = [:]
        /// By host.
        var rates: [String: Double] = [:]
    }

    private static let key = "audioMemory"
    private static let pageLimit = 200
    private static let longest: TimeInterval = 90 * 24 * 3600
    /// Shorter tracks simply start over.
    private static let shortestTrack = 60.0
    /// This close to either end isn't a place worth coming back to.
    private static let margin = 10.0

    private let defaults: UserDefaults
    private var saved: Saved
    private var lastWrite = Date.distantPast
    private var hasChanges = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
        saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    // MARK: - Places

    /// The address as the history has it, so clearing it there finds it here.
    private static func page(_ url: URL) -> String {
        HistoryStore.key(for: url)?.string ?? url.absoluteString
    }

    private static func host(_ url: URL) -> String? { HistoryStore.key(for: url)?.host }

    func place(on url: URL, source: String) -> Double? {
        guard let place = saved.places[Self.page(url)]?[source],
              Date.now.timeIntervalSince(place.date) < Self.longest else { return nil }
        return place.time
    }

    /// Called several times a second while a track plays, so it's written
    /// only now and then.
    func record(_ reading: PlaybackClock.Reading, on url: URL, source: String) {
        guard let duration = reading.duration, duration >= Self.shortestTrack, reading.time >= Self.margin else { return }
        let page = Self.page(url)
        if duration - reading.time < Self.margin {
            guard saved.places[page]?.removeValue(forKey: source) != nil else { return }
            if saved.places[page]?.isEmpty == true { saved.places[page] = nil }
        } else {
            saved.places[page, default: [:]][source] = Place(time: reading.time, date: .now)
        }
        hasChanges = true
        if Date.now.timeIntervalSince(lastWrite) > 5 { write() }
    }

    // MARK: - Speeds

    func rate(for url: URL) -> Double? {
        Self.host(url).flatMap { saved.rates[$0] }
    }

    func setRate(_ rate: Double, for url: URL) {
        guard let host = Self.host(url) else { return }
        saved.rates[host] = abs(rate - 1) < 0.01 ? nil : rate
        hasChanges = true
        write()
    }

    // MARK: - Forgetting

    func forget(page url: URL) {
        guard saved.places.removeValue(forKey: Self.page(url)) != nil else { return }
        hasChanges = true
        write()
    }

    /// Everything saved at or after `date`, and all of it with nil. Speeds
    /// have no date, so they go too.
    func forget(since date: Date?) {
        saved.rates = [:]
        if let date {
            saved.places = saved.places.compactMapValues { tracks in
                let kept = tracks.filter { $0.value.date < date }
                return kept.isEmpty ? nil : kept
            }
        } else {
            saved.places = [:]
        }
        hasChanges = true
        write()
    }

    /// Speeds for sites that aren't in the history any more.
    func forgetRates(exceptFor hosts: Set<String>) {
        let kept = saved.rates.filter { hosts.contains($0.key) }
        guard kept.count != saved.rates.count else { return }
        saved.rates = kept
        hasChanges = true
        write()
    }

    // MARK: - Saving

    func write() {
        guard hasChanges else { return }
        hasChanges = false
        lastWrite = .now
        if saved.places.count > Self.pageLimit {
            let latest = saved.places.mapValues { $0.values.map(\.date).max() ?? .distantPast }
            let kept = Set(latest.sorted { $0.value > $1.value }.prefix(Self.pageLimit).map(\.key))
            saved.places = saved.places.filter { kept.contains($0.key) }
        }
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.key) }
    }
}
