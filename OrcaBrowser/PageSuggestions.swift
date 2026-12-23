import SwiftUI

extension BrowserStore {
    /// Your pages that search can offer: open tabs other than the one on
    /// screen, then (outside the incognito window) the archive and History.
    /// Search results pages are left out of the archive and History.
    func searchablePages(providers: [SearchProvider]) async -> [PageSearch.Page] {
        let onScreen = Set(visibleTabs.map(\.id))
        let here = Set(visibleTabs.compactMap { $0.url.map(PageSearch.dedupeKey) })
        @Sendable nonisolated func isOffered(_ url: URL) -> Bool {
            PageSearch.isOffered(url) && !here.contains(PageSearch.dedupeKey(for: url))
        }
        var pages = tabs.compactMap { tab -> PageSearch.Page? in
            // An incognito tab among the normal ones stays out of normal search.
            guard !onScreen.contains(tab.id), space == .incognito || !tab.isIncognito,
                  let url = tab.url, isOffered(url) else { return nil }
            return PageSearch.Page(source: .open, tabID: tab.id, url: url, title: tab.title, date: tab.lastOpenedAt)
        }
        guard space == .normal else { return pages }
        let searchPages = Set(providers.compactMap { PageSearch.searchPageKey(forSample: $0.url(for: "query")) })
        @Sendable nonisolated func isWanted(_ url: URL) -> Bool {
            isOffered(url) && !PageSearch.isSearchResultsPage(url, searchPages: searchPages)
        }
        pages += archivedTabs.compactMap { entry in
            guard let url = entry.tab.url, isWanted(url) else { return nil }
            return PageSearch.Page(source: .closed, tabID: entry.id, url: url, title: entry.tab.title,
                                   date: entry.archivedAt, wasArchived: entry.reason == .inactive)
        }
        return await pages + HistoryStore.shared.pages(where: isWanted)
    }
}

/// One of your pages offered while typing: its icon, its title, and
/// whether it's open, was closed, or comes from History. Its greys are plain
/// colors: `.secondary` blends with the blur behind, and vanishes while scrolling.
struct PageSuggestionRow: View {
    let match: PageSearch.Match
    var now = Date.now

    var body: some View {
        HStack(spacing: 0) {
            PageIcon(host: match.site)
                .frame(width: 20, height: 20)
                .padding(.trailing, 20)
            Text(match.title)
                .lineLimit(1)
            Spacer(minLength: 12)
            Text(Self.label(for: match, now: now))
                .font(.footnote.weight(match.source == .open ? .semibold : .regular))
                .foregroundStyle(Color(match.source == .open ? .label : .secondaryLabel))
                .lineLimit(1)
                .fixedSize()
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
    }

    static func label(for match: PageSearch.Match, now: Date = .now) -> String {
        switch match.source {
        case .open: "Open"
        case .closed: (match.wasArchived ? "Archived " : "Closed ") + ago(match.date, now: now)
        case .history: "History"
        }
    }

    static func accessibilityLabel(for match: PageSearch.Match) -> String {
        switch match.source {
        case .open: "Switch to tab: \(match.title)"
        case .closed: "Reopen \(match.wasArchived ? "archived" : "closed") tab: \(match.title)"
        case .history: "Open from History: \(match.title)"
        }
    }

    /// "just now", "5m ago", "2h ago", "yesterday", "3d ago", then the date.
    static func ago(_ date: Date, now: Date = .now) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3_600 { return "\(Int(seconds / 60))m ago" }
        if seconds < 86_400, Calendar.current.isDate(date, inSameDayAs: now) { return "\(Int(seconds / 3_600))h ago" }
        if let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now),
           Calendar.current.isDate(date, inSameDayAs: yesterday) { return "yesterday" }
        if seconds < 7 * 86_400 { return "\(max(2, Int(seconds / 86_400)))d ago" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// The site's icon saved with History, or a globe.
private struct PageIcon: View {
    let host: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: 4))
            } else {
                Image(systemName: "globe")
                    .font(.footnote)
                    .foregroundStyle(Color(.tertiaryLabel))
            }
        }
        .task(id: host) { image = PageIcons.image(forHost: host) }
    }
}

/// Icons read once per site while search is open.
@MainActor
enum PageIcons {
    private static var cache: [String: UIImage?] = [:]

    static func image(forHost host: String) -> UIImage? {
        if let cached = cache[host] { return cached }
        let image = HistoryStore.shared.iconData(forHost: host).flatMap { UIImage(data: $0) }
        if cache.count > 200 { cache.removeAll() }
        cache[host] = image
        return image
    }

    static func forget() { cache.removeAll() }
}
