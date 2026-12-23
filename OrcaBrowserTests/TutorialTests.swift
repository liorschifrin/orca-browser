import Foundation
import Testing
@testable import OrcaBrowser

@MainActor
struct TutorialTests {
    private func makeDefaults() -> UserDefaults { UserDefaults(suiteName: "TutorialTests-\(UUID())")! }

    @Test func aNewInstallStartsWithoutThePersonalSettings() {
        let defaults = makeDefaults()
        FirstRun.prepare(defaults, languages: ["fr-FR"])
        let settings = AppSettings(defaults: defaults)
        #expect(!settings.slowsDownYouTube)
        #expect(!settings.limitsReels)
        #expect(!settings.instagramFollowingOnly)
        #expect(!settings.limitsXPosts)
        #expect(!settings.showsAddToPlay)
        #expect(!settings.googleInEnglish)
        #expect(defaults.bool(forKey: FirstRun.needsSetupKey))
    }

    @Test func hidingShortsDoesNotTurnOnOpeningThemLater() {
        let defaults = makeDefaults()
        FirstRun.prepare(defaults)
        AppSettings(defaults: defaults).hideShorts = true
        let relaunched = AppSettings(defaults: defaults)
        #expect(relaunched.hideShorts)
        #expect(!relaunched.opensShortsAsVideos)
    }

    @Test func googleStaysInEnglishOnAnEnglishPhone() {
        let defaults = makeDefaults()
        FirstRun.prepare(defaults, languages: ["en-GB", "fr-FR"])
        #expect(AppSettings(defaults: defaults).googleInEnglish)
    }

    @Test func anInstallInUseKeepsItsSettingsAndSkipsSetup() {
        let defaults = makeDefaults()
        // An older build ran here, with everything as it came.
        _ = AppSettings(defaults: defaults)
        FirstRun.prepare(defaults, languages: ["fr-FR"])
        let settings = AppSettings(defaults: defaults)
        #expect(settings.slowsDownYouTube)
        #expect(settings.limitsReels)
        #expect(settings.instagramFollowingOnly)
        #expect(settings.limitsXPosts)
        #expect(settings.showsAddToPlay)
        #expect(settings.googleInEnglish)
        let tutorial = Tutorial(defaults: defaults)
        tutorial.startIfNeeded()
        #expect(tutorial.stage == nil)
    }

    @Test func laterLaunchesKeepWhatWasChosen() {
        let defaults = makeDefaults()
        FirstRun.prepare(defaults)
        AppSettings(defaults: defaults).slowsDownYouTube = true
        FirstRun.prepare(defaults)
        #expect(AppSettings(defaults: defaults).slowsDownYouTube)
    }

    @Test func setupComesBackOnlyUntilItIsAnswered() {
        let defaults = makeDefaults()
        FirstRun.prepare(defaults)
        let quit = Tutorial(defaults: defaults)
        quit.startIfNeeded()
        #expect(quit.stage == .setup)

        let answered = Tutorial(defaults: defaults)
        answered.startIfNeeded()
        answered.finishSetup(showingSteps: true)
        #expect(answered.stage == .step(.search))

        let later = Tutorial(defaults: defaults)
        later.startIfNeeded()
        #expect(later.stage == nil)
    }

    @Test func stepsFollowInOrderAndIgnoreOtherActions() {
        let tutorial = Tutorial(defaults: makeDefaults())
        tutorial.finishSetup(showingSteps: true)
        tutorial.did(.tabs)
        #expect(tutorial.step == .search)
        tutorial.did(.search)
        #expect(tutorial.step == .quickSearch)
        tutorial.did(.quickSearch)
        tutorial.next()
        #expect(tutorial.step == .tabs)
        tutorial.did(.tabs)
        tutorial.did(.voice)
        #expect(tutorial.stage == .more)
        tutorial.end()
        #expect(tutorial.stage == nil)
    }

    @Test func voiceIsLeftOutWhereItCannotWork() {
        let tutorial = Tutorial(defaults: makeDefaults())
        tutorial.finishSetup(showingSteps: true)
        tutorial.setCanUseVoice(false)
        #expect(tutorial.steps.count == 4)
        for step in tutorial.steps { tutorial.did(step) }
        #expect(tutorial.stage == .more)
    }

    @Test func peekSharesTheLastRowWhenSplitIsAvailable() {
        let url = URL(string: "https://example.com")!
        #expect(PeekAction.rows(for: url) == [[.newTab], [.backgroundTab], [.copyLink, .split]])
        #expect(PeekAction.rows(for: url, allowsSplit: false) == [[.newTab], [.backgroundTab], [.copyLink]])
    }

    @Test func addToPlayIsOfferedOnlyWhenOn() {
        let video = URL(string: "https://m.youtube.com/watch?v=abc")!
        #expect(PeekAction.rows(for: video, allowsAddToPlay: true).contains([.addToPlay]))
        #expect(!PeekAction.rows(for: video, allowsAddToPlay: false).contains([.addToPlay]))
    }
}
