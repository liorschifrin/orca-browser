import Testing
@testable import OrcaBrowser

/// When leaving the app, the iOS app switcher's picture is covered only if
/// something private is on screen.
@MainActor
struct AppSwitcherCoverTests {
    @Test func anIncognitoTabIsCovered() {
        #expect(BrowserView.coversAppSwitcher(selectedTabIsIncognito: true, isSearching: false, searchIsIncognito: false))
        #expect(BrowserView.coversAppSwitcher(selectedTabIsIncognito: true, isSearching: true, searchIsIncognito: true))
    }

    @Test func anIncognitoSearchOverANormalTabIsCovered() {
        #expect(BrowserView.coversAppSwitcher(selectedTabIsIncognito: false, isSearching: true, searchIsIncognito: true))
    }

    /// The blurred Incognito page still shows behind a normal search.
    @Test func aNormalSearchOverAnIncognitoTabIsCovered() {
        #expect(BrowserView.coversAppSwitcher(selectedTabIsIncognito: true, isSearching: true, searchIsIncognito: false))
    }

    @Test func normalBrowsingIsNotCovered() {
        #expect(!BrowserView.coversAppSwitcher(selectedTabIsIncognito: false, isSearching: false, searchIsIncognito: false))
        #expect(!BrowserView.coversAppSwitcher(selectedTabIsIncognito: false, isSearching: true, searchIsIncognito: false))
        // The switch only counts while the search is open.
        #expect(!BrowserView.coversAppSwitcher(selectedTabIsIncognito: false, isSearching: false, searchIsIncognito: true))
    }
}
