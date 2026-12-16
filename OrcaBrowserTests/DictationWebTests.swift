import Foundation
import Testing
import UIKit
import WebKit
@testable import OrcaBrowser

/// Dictation into a text box on a web page. A web view says it is the first
/// responder whenever its content view is, and it doesn't take typed text
/// itself, so looking for the focused field has to reach the content view.
@MainActor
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
}
