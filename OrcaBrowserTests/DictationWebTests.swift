import Foundation
import Testing
import UIKit
import WebKit
@testable import OrcaBrowser

/// Dictation into a text box on a web page. A web view says it is the first
/// responder whenever its content view is, and it doesn't take typed text
/// itself, so looking for the focused field has to reach the content view.
/// One at a time: they share the key window and the keyboard.
@MainActor @Suite(.serialized)
struct DictationWebTests {
    @Test func aFocusedWebTextBoxIsFoundAndTakesDictation() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = try #require(scene.windows.first { $0.isKeyWindow } ?? scene.windows.first)
        host.endEditing(true)
        let web = WKWebView(frame: host.bounds)
        host.addSubview(web)
        defer { web.removeFromSuperview() }
        web.loadHTMLString("<html><body><input id=t type=text></body></html>", baseURL: nil)
        // Right after loading starts, the page is still the blank one: wait until
        // the text box exists, focus it, and wait for the page to say it has focus.
        _ = web.becomeFirstResponder()
        var hasFocus = false
        for _ in 0..<80 {
            let active = try? await web.evaluateJavaScript(
                "(function() { var box = document.getElementById('t'); if (box) { box.focus(); } return document.activeElement ? document.activeElement.id : ''; })()"
            ) as? String
            if active == "t" { hasFocus = true; break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(hasFocus)
        var found: UIResponder?
        for _ in 0..<40 {
            found = Dictation.currentFirstResponder()
            if let found, !(found is WKWebView) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let responder = try #require(found)
        #expect(!(responder is WKWebView))
        #expect(Dictation.accepts(responder))
        // WebKit ignores typed text until the page has said which element has
        // focus, which takes a moment: far less than the time a person needs to
        // tap a box and start talking.
        try await Task.sleep(for: .seconds(2))

        let suite = "dictation-web-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dictation = Dictation(settings: AppSettings(defaults: defaults))

        // WebKit applies typed text in the web content process, so wait for it.
        func boxText(becoming expected: String) async throws -> String? {
            var value: String?
            for _ in 0..<40 {
                value = try await web.evaluateJavaScript("document.getElementById('t').value") as? String
                if value == expected { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            return value
        }
        dictation.keep("hello")
        dictation.insertSaved()
        let first = try await boxText(becoming: "hello")
        #expect(first == "hello")
        // A second dictation doesn't run into the first.
        dictation.keep("from dictation")
        dictation.insertSaved()
        #expect(dictation.savedText == nil)
        let second = try await boxText(becoming: "hello from dictation")
        #expect(second == "hello from dictation")
    }

    // MARK: Moving to another text box while the words are transcribed

    /// A page with text boxes `a` and `b`, set up the way a tab's page is.
    private func pageWithTwoBoxes() async throws -> WKWebView {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = try #require(scene.windows.first { $0.isKeyWindow } ?? scene.windows.first)
        host.endEditing(true)
        let configuration = WKWebViewConfiguration()
        DictationWebFocus.install(on: configuration.userContentController)
        let web = WKWebView(frame: host.bounds, configuration: configuration)
        host.addSubview(web)
        web.loadHTMLString("<html><body><input id=a type=text><input id=b type=text></body></html>", baseURL: nil)
        _ = web.becomeFirstResponder()
        return web
    }

    /// Focuses a box and waits until the app has heard about it and WebKit
    /// takes typed text in it.
    private func focus(_ id: String, in web: WKWebView) async throws {
        let before = DictationWebFocus.element
        var hasFocus = false
        for _ in 0..<80 {
            let active = try? await web.evaluateJavaScript(
                "(function() { var box = document.getElementById('\(id)'); if (box) { box.focus(); } return document.activeElement ? document.activeElement.id : ''; })()"
            ) as? String
            if active == id { hasFocus = true; break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(hasFocus)
        for _ in 0..<40 where DictationWebFocus.element == before {
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(DictationWebFocus.element != before)
        try await Task.sleep(for: .seconds(2))
    }

    private func webResponder() async throws -> UIResponder {
        var found: UIResponder?
        for _ in 0..<40 {
            found = Dictation.currentFirstResponder()
            if let found, !(found is WKWebView) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let responder = try #require(found)
        try #require(!(responder is WKWebView))
        return responder
    }

    /// The box's text once it has had time to settle on `expected`.
    private func text(of id: String, in web: WKWebView, becoming expected: String) async throws -> String? {
        var value: String?
        for _ in 0..<40 {
            value = try await web.evaluateJavaScript("document.getElementById('\(id)').value") as? String
            if value == expected { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return value
    }

    private func makeDictation() throws -> Dictation {
        let defaults = try #require(UserDefaults(suiteName: "dictation-web-\(UUID().uuidString)"))
        return Dictation(settings: AppSettings(defaults: defaults))
    }

    @Test func wordsForABoxLeftWhileTranscribingAreOfferedNotTypedIntoTheNextBox() async throws {
        let web = try await pageWithTwoBoxes()
        defer { web.removeFromSuperview() }
        try await focus("a", in: web)
        let started = Dictation.Target(try await webResponder())
        try await focus("b", in: web)
        // Both boxes share one responder, so that alone can't tell them apart.
        #expect(started.responder?.isFirstResponder == true)

        let dictation = try makeDictation()
        dictation.deliver("said into a", into: started)
        #expect(dictation.savedText == "said into a")
        try await Task.sleep(for: .seconds(1))
        #expect(try await text(of: "b", in: web, becoming: "") == "")
        #expect(try await text(of: "a", in: web, becoming: "") == "")
        // Insert puts them where the keyboard is now, which shows typing into
        // b was possible all along.
        dictation.insertSaved()
        #expect(try await text(of: "b", in: web, becoming: "said into a") == "said into a")
        #expect(dictation.savedText == nil)
    }

    @Test func incognitoDropsWordsForABoxLeftWhileTranscribing() async throws {
        let web = try await pageWithTwoBoxes()
        defer { web.removeFromSuperview() }
        try await focus("a", in: web)
        let started = Dictation.Target(try await webResponder())
        try await focus("b", in: web)

        let dictation = try makeDictation()
        dictation.isPrivate = true
        dictation.deliver("private words", into: started)
        #expect(dictation.savedText == nil)
        try await Task.sleep(for: .seconds(1))
        #expect(try await text(of: "b", in: web, becoming: "") == "")
        #expect(try await text(of: "a", in: web, becoming: "") == "")
    }

    @Test func wordsGoIntoTheBoxStillFocused() async throws {
        let web = try await pageWithTwoBoxes()
        defer { web.removeFromSuperview() }
        try await focus("a", in: web)
        let started = Dictation.Target(try await webResponder())

        let dictation = try makeDictation()
        dictation.deliver("said into a", into: started)
        #expect(dictation.savedText == nil)
        #expect(try await text(of: "a", in: web, becoming: "said into a") == "said into a")
        #expect(try await text(of: "b", in: web, becoming: "") == "")
    }
}
