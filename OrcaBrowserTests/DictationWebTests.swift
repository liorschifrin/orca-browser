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
        func focusBox() async throws -> Bool {
            let active = try? await web.evaluateJavaScript(
                "(function() { var box = document.getElementById('t'); if (box) { box.focus(); } return document.activeElement ? document.activeElement.id : ''; })()"
            ) as? String
            return active == "t"
        }
        try #require(try await eventually { try await focusBox() })
        try #require(try await eventually {
            guard let found = Dictation.currentFirstResponder() else { return false }
            return !(found is WKWebView)
        })
        let responder = try #require(Dictation.currentFirstResponder())
        #expect(!(responder is WKWebView))
        #expect(Dictation.accepts(responder))

        let suite = "dictation-web-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dictation = Dictation(settings: AppSettings(defaults: defaults))

        func boxText() async throws -> String? {
            try await web.evaluateJavaScript("document.getElementById('t').value") as? String
        }
        // WebKit drops typed text until the page has said which element has focus,
        // and another test's window can take the focus away. So dictate again while
        // the box still holds `before`. Text that arrives wrong isn't retried.
        func dictate(_ words: String, onto before: String) async throws -> String? {
            _ = try await eventually {
                guard try await boxText() == before else { return true }
                _ = web.becomeFirstResponder()
                guard try await focusBox() else { return false }
                dictation.keep(words)
                dictation.insertSaved()
                guard dictation.savedText == nil else { return false }
                return try await eventually(within: .seconds(3)) { try await boxText() != before }
            }
            return try await boxText()
        }
        let first = try await dictate("hello", onto: "")
        #expect(first == "hello")
        // A second dictation doesn't run into the first.
        let second = try await dictate("from dictation", onto: "hello")
        #expect(second == "hello from dictation")
        #expect(dictation.savedText == nil)
    }
}
