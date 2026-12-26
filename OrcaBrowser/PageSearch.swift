import Foundation

/// Finds your own pages for what's typed in search: tabs that are open,
/// tabs you closed or that were archived, and pages from History. Shown
/// above the search suggestions, and on their own behind the Tabs chip.
nonisolated enum PageSearch {
    /// Where a page was found. The order is also which one wins when the
    /// same address turns up twice: an open tab, then a closed one, then History.
    nonisolated enum Source: Int, Comparable, Hashable, Sendable {
        case open, closed, history

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// One page that could be offered, as found.
    nonisolated struct Page: Sendable {
        let source: Source
        /// The open or archived tab's ID; nil for History.
        var tabID: UUID? = nil
        let url: URL
        let title: String?
        /// When the page was last looked at, closed or visited.
        let date: Date
        /// History's count; 1 for tabs.
        var visits = 1
        /// Archived for being idle rather than closed by hand.
        var wasArchived = false
    }

    /// A page with its words worked out once, ready to match against typing.
    nonisolated struct Candidate: Sendable {
        let page: Page
        let title: String
        let site: String
        fileprivate let titleWords: [String]
        fileprivate let siteWords: [String]
        fileprivate let pathWords: [String]
        /// "github.com/apple/swift", for typing the start of an address.
        fileprivate let address: String

        init(_ page: Page) {
            self.page = page
            site = PageSearch.site(of: page.url)
            let cleanTitle = page.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            title = cleanTitle.isEmpty ? site : cleanTitle
            titleWords = PageSearch.words(in: cleanTitle)
            siteWords = PageSearch.words(in: site)
            address = PageSearch.fold(PageSearch.address(of: page.url))
            var path = page.url.path()
            if let query = page.url.query() { path += " " + query }
            pathWords = PageSearch.words(in: path.removingPercentEncoding ?? path)
        }
    }

    nonisolated struct Match: Identifiable, Equatable, Sendable {
        let source: Source
        let tabID: UUID?
        let url: URL
        let title: String
        let site: String
        let date: Date
        let wasArchived: Bool
        let score: Double

        var id: String { (tabID?.uuidString ?? "") + "|" + url.absoluteString }
    }

    /// Short words like "a" match too many pages to be worth showing on their own.
    static let minimumQueryLength = 2

    /// The pages that match `query`, each address once: best first, or newest
    /// first behind the Tabs chip.
    ///
    /// - Parameters:
    ///   - siteHost: Only pages on this site (a site chip is showing).
    ///   - isTabsList: The Tabs chip is on: newest first, and nothing typed lists everything.
    static func matches(for query: String, in candidates: [Candidate], limit: Int = .max,
                        siteHost: String? = nil, isTabsList: Bool = false,
                        now: Date = .now) -> [Match] {
        let folded = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let tokens = words(in: folded)
        if tokens.isEmpty, !(isTabsList && folded.isEmpty) { return [] }
        if !tokens.isEmpty, !isTabsList, folded.count < minimumQueryLength { return [] }
        let site = siteHost.map { fold(stripWWW($0)) }

        var best: [String: Match] = [:]
        for candidate in candidates {
            if let site, !isOnSite(candidate.site, site) { continue }
            guard let quality = tokens.isEmpty ? 0 : matchQuality(of: candidate, folded: folded, tokens: tokens) else { continue }
            // A page seen once whose address only happens to contain the
            // words is noise; one you keep visiting isn't.
            if candidate.page.source == .history, quality < 0, candidate.page.visits < 2 { continue }
            let page = candidate.page
            let match = Match(
                source: page.source, tabID: page.tabID, url: page.url,
                title: candidate.title, site: candidate.site, date: page.date,
                wasArchived: page.wasArchived,
                score: score(page, quality: quality, now: now)
            )
            let key = dedupeKey(for: page.url)
            if let existing = best[key], !replaces(match, existing) { continue }
            best[key] = match
        }
        return best.values.sorted {
            if !isTabsList, $0.score != $1.score { return $0.score > $1.score }
            return $0.date > $1.date
        }.prefix(limit).map { $0 }
    }

    /// Open beats closed beats History for the same address, whatever the scores.
    private static func replaces(_ new: Match, _ old: Match) -> Bool {
        if new.source != old.source { return new.source < old.source }
        return new.score > old.score
    }

    /// How well the typing fits: nil for no match, below zero when only the
    /// address's path matched, higher when the title or site starts with it.
    private static func matchQuality(of candidate: Candidate, folded: String, tokens: [String]) -> Double? {
        // Typing the start of an address: "github.com/app".
        if folded.contains(where: { $0 == "." || $0 == "/" }), !folded.contains(" ") {
            let typed = stripWWW(folded.replacingOccurrences(of: "https://", with: "")
                .replacingOccurrences(of: "http://", with: ""))
            if candidate.address.hasPrefix(typed) { return 30 }
        }
        var inTitleOrSite = true
        for token in tokens {
            if hasWord(candidate.titleWords, startingWith: token) || hasWord(candidate.siteWords, startingWith: token) { continue }
            if hasWord(candidate.pathWords, startingWith: token) {
                inTitleOrSite = false
                continue
            }
            return nil
        }
        guard inTitleOrSite else { return -1 }
        let first = tokens[0]
        if candidate.titleWords.first?.hasPrefix(first) == true || candidate.siteWords.first?.hasPrefix(first) == true {
            return 20
        }
        return 10
    }

    /// Open tabs come first, closed tabs fade over days, and pages you keep
    /// visiting can climb past an old closed tab.
    private static func score(_ page: Page, quality: Double, now: Date) -> Double {
        let days = max(0, now.timeIntervalSince(page.date)) / 86_400
        let base: Double = switch page.source {
        case .open: 100 + 10 * exp(-days)
        case .closed: 55 + 30 * exp(-days / 3)
        case .history: 20 + min(45, 15 * log2(Double(max(1, page.visits)))) + 20 * exp(-days / 7)
        }
        return base + quality
    }

    private static func hasWord(_ words: [String], startingWith token: String) -> Bool {
        words.contains { $0.hasPrefix(token) }
    }

    private static func isOnSite(_ host: String, _ site: String) -> Bool {
        let host = fold(host)
        return host == site || host.hasSuffix("." + site)
    }

    // MARK: - Text

    /// Lowercased, without accents, so "Café" is found by "cafe".
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func words(in text: String) -> [String] {
        fold(text).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    static func site(of url: URL) -> String {
        stripWWW(url.host()?.lowercased() ?? "")
    }

    static func stripWWW(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// "github.com/apple/swift?tab=readme", without the scheme or "www.".
    private static func address(of url: URL) -> String {
        var text = site(of: url)
        if let port = url.port { text += ":\(port)" }
        let path = url.path()
        if path != "/" { text += path }
        if let query = url.query() { text += "?" + query }
        return text
    }

    /// The same page whether reached over http or https, with or without
    /// "www.", a trailing slash or a #section. Another port is another site.
    static func dedupeKey(for url: URL) -> String {
        var path = url.path()
        while path.hasSuffix("/") { path.removeLast() }
        let port = url.port.flatMap { $0 == 80 || $0 == 443 ? nil : ":\($0)" } ?? ""
        return site(of: url) + port + path + (url.query().map { "?" + $0 } ?? "")
    }

    // MARK: - Which pages to offer

    /// Search results pages are left out of History and the archive: the
    /// search suggestions already cover what you searched for.
    /// `searchPages` holds each search site's results page, from `searchPageKey`.
    static func isSearchResultsPage(_ url: URL, searchPages: Set<String>) -> Bool {
        let host = site(of: url)
        if url.path() == "/search", host == "google.com" || host.hasPrefix("google.") { return true }
        return searchPages.contains(host + url.path())
    }

    /// A search site's results page, "youtube.com/results", or nil when its
    /// query isn't a parameter on a fixed page.
    static func searchPageKey(forSample url: URL?) -> String? {
        // A front page that takes a query (ChatGPT's) is still a page you visit.
        guard let url, url.query()?.contains("query") == true, url.path() != "/", !url.path().isEmpty else { return nil }
        return site(of: url) + url.path()
    }

    /// Only ordinary web pages.
    static func isOffered(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
        return !(url.host() ?? "").isEmpty
    }
}
