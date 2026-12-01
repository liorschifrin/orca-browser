import Foundation
import Testing
@testable import OrcaBrowser

struct AddToPlayTests {
    @Test func shortcutInputIsADictionaryOfURLAndTags() throws {
        let url = URL(string: "https://m.youtube.com/watch?v=abc&t=10")!
        let text = AddToPlay.input(url: url, tags: ["Cooking", "Watch Later"])
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        #expect(object?["url"] as? String == url.absoluteString)
        #expect(object?["tags"] as? [String] == ["Cooking", "Watch Later"])
    }

    @Test func noTagsSendsAnEmptyList() {
        let url = URL(string: "https://youtu.be/abc")!
        #expect(AddToPlay.input(url: url, tags: []) == #"{"tags":[],"url":"https://youtu.be/abc"}"#)
    }

    @Test func shortcutOutputBecomesTagsInPlaysOrder() {
        #expect(AddToPlay.tags(fromShortcutOutput: "Music\n  Cooking \n\nmusic\r\nWatch Later\n") == ["Music", "Cooking", "Watch Later"])
        #expect(AddToPlay.tags(fromShortcutOutput: "").isEmpty)
    }

    @MainActor @Test func callbackStoresTagsOrReportsProblems() throws {
        let defaults = try #require(UserDefaults(suiteName: "AddToPlayTests"))
        defaults.removePersistentDomain(forName: "AddToPlayTests")
        let settings = AppSettings(defaults: defaults)
        let sync = PlayTagSync.shared
        #expect(!settings.hasFetchedPlayTags)

        #expect(!sync.handle(URL(string: AddToPlay.returnAddress)!, settings: settings))
        #expect(!sync.handle(URL(string: "otherapp://play-tags/success?result=Nope")!, settings: settings))

        #expect(sync.handle(URL(string: AddToPlay.returnAddress + "play-tags/success?result=Music%0ACooking")!, settings: settings))
        #expect(settings.playTags == ["Music", "Cooking"])
        #expect(sync.problem == nil)

        sync.handle(URL(string: AddToPlay.returnAddress + "play-tags/cancel")!, settings: settings)
        #expect(settings.playTags == ["Music", "Cooking"])

        sync.handle(URL(string: AddToPlay.returnAddress + "play-tags/error?errorMessage=Nope")!, settings: settings)
        #expect(sync.problem == "Nope")
        #expect(settings.playTags == ["Music", "Cooking"])

        // Play now has no tags: the old ones go too.
        sync.handle(URL(string: AddToPlay.returnAddress + "play-tags/success")!, settings: settings)
        #expect(settings.playTags.isEmpty)
        // Remembered, so opening the picker won't keep leaving for Shortcuts.
        #expect(settings.hasFetchedPlayTags)
        #expect(AppSettings(defaults: defaults).hasFetchedPlayTags)
        #expect(sync.problem != nil)
        #expect(!sync.isFetching)
    }

    @Test func addErrorsAreReportedButSuccessAndCancelAreSilent() {
        let base = AddToPlay.returnAddress + AddToPlay.addCallbackHost
        #expect(AddToPlay.addProblem(from: URL(string: base + "/success")!) == nil)
        #expect(AddToPlay.addProblem(from: URL(string: base + "/cancel")!) == nil)
        #expect(AddToPlay.addProblem(from: URL(string: base + "/error?errorMessage=Not%20found")!) == "Not found")
        #expect(AddToPlay.addProblem(from: URL(string: base + "/error")!)?.contains(AddToPlay.shortcutName) == true)
    }
}
