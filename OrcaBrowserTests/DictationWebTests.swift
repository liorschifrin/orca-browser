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

        func boxText() async throws -> String? {
            try await web.evaluateJavaScript("document.getElementById('t').value") as? String
        }
        /// What has the keyboard, if that is the page itself: not the web view
        /// around it, and not another test's window.
        func focusedPage() -> UIResponder? {
            guard let view = Dictation.currentFirstResponder() as? UIView,
                  !(view is WKWebView), view.isDescendant(of: web) else { return nil }
            return view
        }
        /// Focuses the emptied box and waits until typing reaches it. Right after
        /// loading starts the page is still the blank one, and WebKit drops typed
        /// text until the page has said which element has focus, so this types
        /// spaces until one arrives. It types them itself: dictation gets one try.
        func readyPage() async throws -> UIResponder? {
            var ready: UIResponder?
            _ = try await eventually {
                if focusedPage() == nil { _ = web.becomeFirstResponder() }
                let active = try? await web.evaluateJavaScript(
                    "(function() { var box = document.getElementById('t'); if (box) { box.focus(); } return document.activeElement ? document.activeElement.id : ''; })()"
                ) as? String
                guard active == "t", let page = focusedPage() else { return false }
                _ = page.perform(#selector(UIKeyInput.insertText(_:)), with: " ")
                guard try await boxText()?.isEmpty == false else { return false }
                _ = try await web.evaluateJavaScript("document.getElementById('t').value = ''")
                guard try await boxText() == "", focusedPage() === page else { return false }
                ready = page
                return true
            }
            return ready
        }

        let suite = "dictation-web-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dictation = Dictation(settings: AppSettings(defaults: defaults))

        // Starts over only when another test's window took the focus away meanwhile.
        // Words that go missing while the page still has it are a failure.
        for _ in 0..<5 {
            let page = try #require(try await readyPage())
            #expect(Dictation.accepts(page))
            dictation.keep("hello")
            dictation.insertSaved()
            #expect(dictation.savedText == nil)
            _ = try await eventually(checks: 100) { try await boxText() == "hello" }
            let first = try await boxText()
            guard focusedPage() === page else { continue }
            #expect(first == "hello")
            // A second dictation doesn't run into the first.
            dictation.keep("from dictation")
            dictation.insertSaved()
            #expect(dictation.savedText == nil)
            _ = try await eventually(checks: 100) { try await boxText() == "hello from dictation" }
            let second = try await boxText()
            guard focusedPage() === page else { continue }
            #expect(second == "hello from dictation")
            return
        }
        Issue.record("Other windows kept taking the focus away from the page")
    }
}
