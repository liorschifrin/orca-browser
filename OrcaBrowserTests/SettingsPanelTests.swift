import XCTest
@testable import OrcaBrowser

@MainActor
final class SettingsPanelTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "SettingsPanelTests"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    private var site: SearchSite { SearchSite(name: "Site", template: "https://example.com/?q=%s") }

    func testReopensOnTheLastPage() {
        let model = SettingsPanelModel(defaults: defaults)
        model.open(.youtube)
        model.push(.countdowns)
        model.close()
        model.open()
        XCTAssertEqual(model.page, .youtube)
        XCTAssertTrue(model.path.isEmpty)
        XCTAssertEqual(SettingsPanelModel(defaults: defaults).page, .youtube)
    }

    func testClosingKeepsAHalfEditedSite() {
        let model = SettingsPanelModel(defaults: defaults)
        model.open(.search)
        model.push(.searchSites)
        model.edit(site, isNew: true)
        model.siteDraft?.site.name = "Typed"
        model.close()
        model.open(.search)
        XCTAssertTrue(model.isEditingSite)
        XCTAssertEqual(model.siteDraft?.site.name, "Typed")
        XCTAssertEqual(model.title, "Add site")
    }

    func testPickingAnotherPageKeepsAHalfEditedSite() {
        let model = SettingsPanelModel(defaults: defaults)
        model.open(.search)
        model.push(.searchSites)
        model.edit(site, isNew: false)
        model.siteDraft?.site.template = "https://example.com/new?q=%s"
        model.close()
        model.open(.voice)
        XCTAssertTrue(model.isEditingSite)
        XCTAssertEqual(model.siteDraft?.site.template, "https://example.com/new?q=%s")
    }

    func testLeavingTheEditorForgetsTheDraft() {
        let model = SettingsPanelModel(defaults: defaults)
        model.push(.searchSites)
        model.edit(site, isNew: false)
        model.back()
        XCTAssertNil(model.siteDraft)
        XCTAssertEqual(model.path, [.searchSites])
    }

    func testPageUnderAFingerStaysWithinTheStrip() {
        XCTAssertEqual(SettingsPage.at(x: -40, width: 360), .search)
        XCTAssertEqual(SettingsPage.at(x: 59, width: 360), .search)
        XCTAssertEqual(SettingsPage.at(x: 61, width: 360), .voice)
        XCTAssertEqual(SettingsPage.at(x: 500, width: 360), .data)
    }

    func testNightTimesStepInQuarterHoursPastMidnight() {
        XCTAssertEqual(CountdownSettingsRows.stepped(0, by: -1), 23 * 60 + 45)
        XCTAssertEqual(CountdownSettingsRows.stepped(23 * 60 + 45, by: 1), 0)
        // A time saved by the old clock picker lands on the next quarter.
        XCTAssertEqual(CountdownSettingsRows.stepped(22 * 60 + 7, by: 1), 22 * 60 + 15)
        XCTAssertEqual(CountdownSettingsRows.stepped(22 * 60 + 7, by: -1), 22 * 60)
    }
}
