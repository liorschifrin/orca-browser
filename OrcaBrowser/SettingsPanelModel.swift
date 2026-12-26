import SwiftUI

/// The pages of the settings panel, in the order they sit along its bottom.
enum SettingsPage: String, CaseIterable, Identifiable {
    case search, voice, blocking, youtube, instagram, x, data

    var id: Self { self }

    var title: String {
        switch self {
        case .search: "Search"
        case .voice: "Voice"
        case .blocking: "Blocking"
        case .youtube: "YouTube"
        case .instagram: "Instagram"
        case .x: "X"
        case .data: "Tabs & data"
        }
    }

    /// Fits under an icon in the strip.
    var shortTitle: String { self == .data ? "Data" : title }

    var symbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .voice: "mic"
        case .blocking: "shield"
        case .youtube: "play.rectangle"
        case .instagram: "camera"
        case .x: "text.bubble"
        case .data: "square.stack.3d.up"
        }
    }

    /// The page under a finger sliding along a row of them `width` wide.
    /// Past either end it stays on the outermost page.
    static func at(x: CGFloat, width: CGFloat) -> SettingsPage {
        guard width > 0 else { return allCases[0] }
        let index = Int((x / width * CGFloat(allCases.count)).rounded(.down))
        return allCases[min(max(index, 0), allCases.count - 1)]
    }
}

/// A page one level down, shown inside the same panel.
enum SettingsSubpage: Equatable {
    case searchSites, siteEditor, countdowns, openAI, languages(textFields: Bool), requests, request(OpenAIRequest.ID), debug

    var title: String {
        switch self {
        case .searchSites: "Search sites"
        case .siteEditor: "Edit site"
        case .countdowns: "Countdowns"
        case .openAI: "OpenAI options"
        case .languages: "Languages"
        case .requests: "Request history"
        case .request: "Request"
        case .debug: "Debug"
        }
    }
}

/// A search site being added or edited. Kept by the panel, not the editor, so
/// closing Settings midway doesn't lose what was typed.
@MainActor
@Observable
final class SearchSiteDraft {
    var site: SearchSite
    var shortcuts: String
    var error: String?
    let isNew: Bool
    /// The host the edit started from. Only it is fetched on appear, so
    /// reopening on an unsaved edit doesn't fetch an icon for a typed host.
    let startHost: String

    init(_ site: SearchSite, isNew: Bool) {
        self.site = site
        self.isNew = isNew
        startHost = site.host
        shortcuts = site.shortcuts.joined(separator: ", ")
    }
}

/// Whether the settings panel is open, and where in it you are.
@MainActor
@Observable
final class SettingsPanelModel {
    private static let pageKey = "settingsPage"
    @ObservationIgnored private let defaults: UserDefaults

    private(set) var isOpen = false
    private(set) var page: SettingsPage
    private(set) var path: [SettingsSubpage] = []
    private(set) var siteDraft: SearchSiteDraft?
    /// Every row explains itself.
    var showsHelp = false
    /// Which dictation the OpenAI page is editing, once one was picked.
    var editsTextFieldDictation: Bool?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        page = SettingsPage(rawValue: defaults.string(forKey: Self.pageKey) ?? "") ?? .search
    }

    var isEditingSite: Bool { path.last == .siteEditor && siteDraft != nil }

    var title: String {
        if isEditingSite, siteDraft?.isNew == true { return "Add site" }
        return path.last?.title ?? page.title
    }

    /// Opens where it was left, unfinished site included.
    func open() {
        isOpen = true
    }

    /// An unfinished site is kept, and is what shows on the next open.
    func close() {
        isOpen = false
        if !isEditingSite { path = [] }
    }

    /// Goes to a page's top level.
    func show(_ page: SettingsPage) {
        self.page = page
        path = []
        siteDraft = nil
        defaults.set(page.rawValue, forKey: Self.pageKey)
    }

    func push(_ subpage: SettingsSubpage) { path.append(subpage) }

    func edit(_ site: SearchSite, isNew: Bool) {
        siteDraft = SearchSiteDraft(site, isNew: isNew)
        path.append(.siteEditor)
    }

    func back() {
        guard !path.isEmpty else { return }
        if path.removeLast() == .siteEditor { siteDraft = nil }
    }
}
