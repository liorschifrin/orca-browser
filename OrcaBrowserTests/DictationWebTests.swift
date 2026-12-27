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

    // MARK: Moving to another text box while the words are transcribed

    private static let twoBoxes = "<html><body><input id=a type=text><input id=b type=text></body></html>"
    private static let a = "document.getElementById('a')"
    private static let b = "document.getElementById('b')"

    /// A page set up the way a tab's page is.
    private func page(_ html: String = twoBoxes, takesKeyboard: Bool = true) async throws -> WKWebView {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = try #require(scene.windows.first { $0.isKeyWindow } ?? scene.windows.first)
        if takesKeyboard { host.endEditing(true) }
        let configuration = WKWebViewConfiguration()
        DictationWebFocus.install(on: configuration.userContentController)
        let web = WKWebView(frame: host.bounds, configuration: configuration)
        host.addSubview(web)
        web.loadHTMLString(html, baseURL: nil)
        if takesKeyboard { _ = web.becomeFirstResponder() }
        return web
    }

    /// Focuses `element` (a script naming it) and waits until the app has
    /// heard about it and WebKit takes typed text in it.
    private func focus(_ element: String, in web: WKWebView) async throws {
        let before = DictationWebFocus.element(in: web)
        var hasFocus = false
        for _ in 0..<80 {
            let focused = try? await web.evaluateJavaScript("""
                (function() {
                  var box = \(element);
                  if (!box) { return false; }
                  box.focus();
                  var active = document.activeElement;
                  while (active && active.shadowRoot && active.shadowRoot.activeElement) { active = active.shadowRoot.activeElement; }
                  return active === box;
                })()
                """) as? Bool
            if focused == true { hasFocus = true; break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(hasFocus)
        for _ in 0..<40 where DictationWebFocus.element(in: web) == before {
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(DictationWebFocus.element(in: web) != before)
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
    private func text(of element: String, in web: WKWebView, becoming expected: String) async throws -> String? {
        var value: String?
        for _ in 0..<40 {
            value = try await web.evaluateJavaScript("\(element).value") as? String
            if value == expected { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return value
    }

    private func makeDictation() throws -> Dictation {
        let defaults = try #require(UserDefaults(suiteName: "dictation-web-\(UUID().uuidString)"))
        return Dictation(settings: AppSettings(defaults: defaults))
    }

    /// Words said into `a` arrive after focus moved to `b`: they're offered,
    /// not typed into either.
    private func expectOffered(from a: String, to b: String, in web: WKWebView) async throws {
        try await focus(a, in: web)
        let started = Dictation.Target(try await webResponder())
        try await focus(b, in: web)
        // Both boxes share one responder, so that alone can't tell them apart.
        #expect(started.responder?.isFirstResponder == true)

        let dictation = try makeDictation()
        dictation.deliver("said into a", into: started)
        #expect(dictation.savedText == "said into a")
        try await Task.sleep(for: .seconds(1))
        #expect(try await text(of: b, in: web, becoming: "") == "")
        #expect(try await text(of: a, in: web, becoming: "") == "")
        // Insert puts them where the keyboard is now, which shows typing into
        // b was possible all along.
        dictation.insertSaved()
        #expect(try await text(of: b, in: web, becoming: "said into a") == "said into a")
        #expect(dictation.savedText == nil)
    }

    @Test func wordsForABoxLeftWhileTranscribingAreOfferedNotTypedIntoTheNextBox() async throws {
        let web = try await page()
        defer { web.removeFromSuperview() }
        try await expectOffered(from: Self.a, to: Self.b, in: web)
    }

    @Test func movingBetweenBoxesInsideAShadowRootIsNoticed() async throws {
        let web = try await page("""
            <html><body><div id=host></div><script>
            document.getElementById('host').attachShadow({ mode: 'open' }).innerHTML = '<input id=a type=text><input id=b type=text>';
            </script></body></html>
            """)
        defer { web.removeFromSuperview() }
        let root = "document.getElementById('host').shadowRoot"
        try await expectOffered(from: "\(root).getElementById('a')", to: "\(root).getElementById('b')", in: web)
    }

    @Test func aPageStoppingFocusEventsCannotHideTheMove() async throws {
        let web = try await page("""
            <html><body><input id=a type=text><input id=b type=text><script>
            window.addEventListener('focusin', function(event) { event.stopPropagation(); }, true);
            </script></body></html>
            """)
        defer { web.removeFromSuperview() }
        try await expectOffered(from: Self.a, to: Self.b, in: web)
    }

    @Test func incognitoDropsWordsForABoxLeftWhileTranscribing() async throws {
        let web = try await page()
        defer { web.removeFromSuperview() }
        try await focus(Self.a, in: web)
        let started = Dictation.Target(try await webResponder())
        try await focus(Self.b, in: web)

        let dictation = try makeDictation()
        dictation.isPrivate = true
        dictation.deliver("private words", into: started)
        #expect(dictation.savedText == nil)
        try await Task.sleep(for: .seconds(1))
        #expect(try await text(of: Self.b, in: web, becoming: "") == "")
        #expect(try await text(of: Self.a, in: web, becoming: "") == "")
    }

    @Test func wordsGoIntoTheBoxStillFocused() async throws {
        let web = try await page()
        defer { web.removeFromSuperview() }
        try await focus(Self.a, in: web)
        let started = Dictation.Target(try await webResponder())

        let dictation = try makeDictation()
        dictation.deliver("said into a", into: started)
        #expect(dictation.savedText == nil)
        #expect(try await text(of: Self.a, in: web, becoming: "said into a") == "said into a")
        #expect(try await text(of: Self.b, in: web, becoming: "") == "")
    }

    @Test func anotherPageMovingFocusDoesNotStopWordsGoingIntoTheBox() async throws {
        let web = try await page()
        defer { web.removeFromSuperview() }
        try await focus(Self.a, in: web)
        let started = Dictation.Target(try await webResponder())
        // A page in the background, without the keyboard, focuses a box of its own.
        let other = try await page("<html><body><input id=c type=text></body></html>", takesKeyboard: false)
        defer { other.removeFromSuperview() }
        try await focus("document.getElementById('c')", in: other)
        #expect(started.responder?.isFirstResponder == true)

        let dictation = try makeDictation()
        dictation.deliver("said into a", into: started)
        #expect(dictation.savedText == nil)
        #expect(try await text(of: Self.a, in: web, becoming: "said into a") == "said into a")
    }

    @Test func madeUpFocusEventsAreIgnored() async throws {
        let web = try await page()
        defer { web.removeFromSuperview() }
        func pretendFocus(_ element: String) async throws {
            _ = try await web.evaluateJavaScript(
                "\(element).dispatchEvent(new FocusEvent('focusin', { bubbles: true, composed: true })); true"
            )
            try await Task.sleep(for: .seconds(1))
        }
        let dictation = try makeDictation()

        // The page pretends b took focus while a still has it: the words go into a.
        try await focus(Self.a, in: web)
        let intoA = Dictation.Target(try await webResponder())
        try await pretendFocus(Self.b)
        dictation.deliver("said into a", into: intoA)
        #expect(dictation.savedText == nil)
        #expect(try await text(of: Self.a, in: web, becoming: "said into a") == "said into a")

        // The page pretends a took focus back after the user moved to b: the
        // words are offered, not typed into b.
        let again = Dictation.Target(try await webResponder())
        try await focus(Self.b, in: web)
        try await pretendFocus(Self.a)
        dictation.deliver(" again", into: again)
        #expect(dictation.savedText == " again")
        try await Task.sleep(for: .seconds(1))
        #expect(try await text(of: Self.b, in: web, becoming: "") == "")
        dictation.discardSaved()
    }
}
