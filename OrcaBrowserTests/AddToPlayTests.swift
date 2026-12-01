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

    @Test func addingTrimsSortsAndSkipsDuplicates() {
        var tags = ["Music"]
        #expect(AddToPlay.adding("  cooking ", to: &tags) == "cooking")
        #expect(AddToPlay.adding("MUSIC", to: &tags) == "Music")
        #expect(AddToPlay.adding("   ", to: &tags) == nil)
        #expect(tags == ["cooking", "Music"])
    }
}
