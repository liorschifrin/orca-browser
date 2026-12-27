import AVFoundation
import Combine
import SwiftUI
import UIKit
import WebKit

/// Dictation into whatever has the keyboard: the address field, a text box on
/// a web page, a field in Settings.
///
/// The words go in through the same `insertText` the keyboard uses, so it
/// works for any field without that field knowing about it, web pages
/// included. Hold the mic and let go to finish, or tap once to start and tap
/// again to stop. Slide away from the mic before letting go, or tap the x, to
/// cancel.
///
/// If the app is interrupted mid-dictation (it goes to the background, a call
/// comes in) what was said is kept, in memory, and offered back as "Insert".
@MainActor @Observable
final class Dictation {
    static let shared = Dictation()

    /// Held at least this long, letting go stops. Shorter is a tap, and
    /// dictation carries on until the next tap.
    static let holdThreshold: TimeInterval = 0.4
    /// Stops a little before the recording limit so nothing is thrown away.
    private static let stopAfter = VoiceSearchPurpose.dictation.limit - .seconds(5)
    /// Letting go cancels only over a target this far from the mic, toward the
    /// middle of the screen. Anywhere else, however far the finger has wandered,
    /// letting go finishes as usual.
    static let cancelTargetDistance: CGFloat = 170
    static let cancelTargetRadius: CGFloat = 50

    /// Whether a finger that has moved `translation` from the mic is on the
    /// cancel target. The target is to the right of a mic at the left edge, and
    /// to the left of one near the right edge.
    static func cancels(translation: CGSize, towardsRight: Bool) -> Bool {
        let target = towardsRight ? cancelTargetDistance : -cancelTargetDistance
        return hypot(translation.width - target, translation.height) <= cancelTargetRadius
    }

    enum Release { case stop, keepListening }

    static func release(heldFor seconds: TimeInterval) -> Release {
        seconds >= holdThreshold ? .stop : .keepListening
    }

    let speech = VoiceSearch()
    let settings: AppSettings
    /// The text field belongs to an incognito tab or window, so audio stays
    /// on the device.
    var isPrivate = false {
        // Whatever was saved, or is being said, belongs to the other side.
        didSet {
            guard isPrivate != oldValue else { return }
            savedText = nil
            if speech.isBusy { cancel() }
        }
    }
    /// What was said when the app was interrupted, waiting for "Insert".
    private(set) var savedText: String?
    /// The search field has a mic of its own, so the floating one steps aside.
    var hidesFloatingButton = false
    /// How tall the keyboard is, measured from the bottom of the screen; 0 while
    /// it's down.
    private(set) var keyboardHeight: CGFloat = 0
    /// A field that takes text has the keyboard (not a password field).
    private(set) var canDictate = true
    private(set) var keepsListening = false
    /// The app is in front. Incognito words aren't shown otherwise, so they
    /// can't end up in the app switcher.
    private(set) var isAppActive = true
    @ObservationIgnored private var pressStarted: Date?
    @ObservationIgnored private var stopsOnRelease = false
    @ObservationIgnored private var target: Target?
    @ObservationIgnored private var autoStop: Task<Void, Never>?
    @ObservationIgnored private var wasInterrupted = false
    @ObservationIgnored private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    init(settings: AppSettings? = nil) {
        self.settings = settings ?? .shared
        let center = NotificationCenter.default
        center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
            let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            MainActor.assumeIsolated { self?.keyboardMoved(to: frame) }
        }
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isAppActive = false }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isAppActive = true }
        }
        for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshTarget() }
            }
        }
    }

    var isEnabled: Bool { settings.showsDictationMic }
    /// Stays up while it is listening, even if the keyboard flickers.
    var showsFloatingButton: Bool {
        isEnabled && !hidesFloatingButton && keyboardHeight > 0 && (canDictate || speech.isBusy)
    }

    // MARK: Keyboard

    private func keyboardMoved(to frame: CGRect?) {
        // A keyboard means there is a scene to draw the mic in.
        DictationWindow.install()
        guard let frame else { return }
        let screenHeight = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first?.screen.bounds.height ?? frame.maxY
        keyboardHeight = max(0, screenHeight - frame.minY)
        refreshTarget()
    }

    /// Looks again at what has the keyboard, once UIKit has settled on it. The
    /// mic is offered unless it is known to be a field that must not be dictated
    /// into (a password field): not being able to tell isn't a reason to hide it.
    private func refreshTarget() {
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            canDictate = Self.currentFirstResponder().map(Self.accepts) ?? true
        }
    }

    // MARK: Gesture

    func pressBegan() {
        if speech.isBusy {
            // Already listening from an earlier tap: this press stops it.
            if keepsListening { stopsOnRelease = true }
            return
        }
        guard let responder = Self.currentFirstResponder() else {
            speech.errorMessage = "Tap a text field first, then dictate."
            return
        }
        guard Self.accepts(responder) else {
            canDictate = false
            speech.errorMessage = "Dictation isn't available in password fields."
            return
        }
        target = Target(responder)
        keepsListening = false
        stopsOnRelease = false
        wasInterrupted = false
        savedText = nil
        pressStarted = .now
        speech.begin(
            provider: settings.textDictationProvider, dictation: settings.textDictation,
            isPrivate: isPrivate, purpose: .dictation
        )
        guard speech.isBusy else { return }
        autoStop?.cancel()
        autoStop = Task {
            try? await Task.sleep(for: Self.stopAfter)
            if !Task.isCancelled, speech.state == .recording { stop() }
        }
    }

    func pressEnded(cancelled: Bool = false) {
        if cancelled {
            cancel()
            return
        }
        if stopsOnRelease {
            stopsOnRelease = false
            stop()
            return
        }
        guard speech.isBusy, let started = pressStarted else { return }
        pressStarted = nil
        switch Self.release(heldFor: Date().timeIntervalSince(started)) {
        case .stop: stop()
        case .keepListening: keepsListening = true
        }
    }

    /// The system took the touch away, or the mic disappeared under the
    /// finger. However short the press, nothing should go on listening unseen.
    func pressAbandoned() {
        stopsOnRelease = false
        pressStarted = nil
        if speech.isBusy { stop() }
    }

    /// For VoiceOver and anyone who can't hold: one action each way.
    func toggle() {
        if speech.isBusy {
            stop()
        } else {
            pressBegan()
            keepsListening = speech.isBusy
        }
    }

    private func stop() {
        keepsListening = false
        autoStop?.cancel()
        let target = target
        speech.finish { [weak self] text in self?.deliver(text, into: target) }
    }

    /// Throws away what was said so far, including words kept from it when
    /// the app was interrupted.
    func cancel() {
        if wasInterrupted, speech.isBusy { savedText = nil }
        autoStop?.cancel()
        keepsListening = false
        stopsOnRelease = false
        pressStarted = nil
        speech.cancel()
    }

    // MARK: Interruptions

    /// The app went to the background or the system took the microphone. A
    /// brief look away (the notification shade) doesn't come here.
    func interrupt() {
        guard speech.isBusy else { return }
        autoStop?.cancel()
        keepsListening = false
        stopsOnRelease = false
        pressStarted = nil
        let words = speech.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        switch speech.state {
        case _ where isPrivate:
            // Incognito keeps nothing, not even for Insert.
            speech.cancel()
        case .idle, .preparing, .downloading:
            // Nothing has been said yet.
            speech.cancel()
        case .recording where speech.hasLivePreview && !words.isEmpty && !speech.hasFallbackRecording:
            // The words are already on hand.
            speech.cancel()
            keep(words)
        case .recording:
            // Words so far are kept in case finishing fails; the full text
            // replaces them when it arrives.
            if !words.isEmpty { keep(words) }
            // A recording is only transcribed after it ends: end it now and
            // let that finish in the background.
            wasInterrupted = true
            holdInBackground()
            speech.finish { [weak self] text in self?.deliver(text, into: nil) }
        case .transcribing:
            wasInterrupted = true
            holdInBackground()
        }
    }

    /// Keeps the app running long enough to get the text back.
    private func holdInBackground() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Dictation") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
        Task {
            while speech.isBusy { try? await Task.sleep(for: .milliseconds(250)) }
            endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: Inserting

    /// Text that arrives after an interruption is offered rather than typed
    /// into whatever field happens to be around.
    /// So does text whose field has lost the keyboard while it was being
    /// transcribed: it's offered, not typed into the field tapped since.
    /// On a web page, that includes moving to another text box on the same page.
    func deliver(_ text: String, into target: Target?) {
        guard !wasInterrupted, let target, target.hasFocus, let responder = target.responder else {
            if !isPrivate { keep(text) }
            return
        }
        if !insert(text, into: responder) {
            speech.errorMessage = "Tap a text field first, then dictate."
        }
    }

    @discardableResult
    private func insert(_ text: String, into responder: UIResponder?) -> Bool {
        guard let responder, Self.accepts(responder) else { return false }
        let words = (Self.needsLeadingSpace(in: responder) ? " " : "") + text
        if let input = responder as? UIKeyInput {
            input.insertText(words)
        } else {
            // Web pages take typed text through the same method without being
            // declared as taking it.
            responder.perform(#selector(UIKeyInput.insertText(_:)), with: words)
        }
        return true
    }

    func insertSaved() {
        insertSaved(into: Self.currentFirstResponder())
    }

    func insertSaved(into responder: UIResponder?) {
        guard let text = savedText else { return }
        if insert(text, into: responder) {
            savedText = nil
        } else {
            speech.errorMessage = "Tap a text field first, then tap Insert."
        }
    }

    func discardSaved() {
        savedText = nil
    }

    /// Holds what was said for "Insert".
    func keep(_ text: String) {
        savedText = text
    }

    /// Dictating twice in a row shouldn't run the words together.
    static func needsLeadingSpace(in responder: UIResponder) -> Bool {
        guard let input = responder as? UITextInput,
              let selection = input.selectedTextRange, selection.isEmpty,
              let before = input.position(from: selection.start, offset: -1),
              let range = input.textRange(from: before, to: selection.start),
              let previous = input.text(in: range)?.last else { return false }
        return !previous.isWhitespace
    }

    /// Anything that takes typed text, except a password field.
    static func accepts(_ responder: UIResponder) -> Bool {
        guard responder is UIKeyInput || responder.responds(to: #selector(UIKeyInput.insertText(_:))) else {
            return false
        }
        let traits = responder as? UITextInputTraits
        return traits?.isSecureTextEntry != true
    }

    /// Whatever has the keyboard right now. It is looked for in the views first:
    /// asking the responder chain instead gets the wrong answer for a web page,
    /// whose content view refuses the unfamiliar action and so hands it up to the
    /// web view around it.
    static func currentFirstResponder() -> UIResponder? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        for window in windows.sorted(by: { $0.isKeyWindow && !$1.isKeyWindow }) {
            if let responder = firstResponder(in: window) { return responder }
        }
        // Not in any view (a responder that isn't one): ask the chain.
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.orcaReportAsFirstResponder), to: nil, from: nil, for: nil)
        return found
    }

    /// The innermost view that has the keyboard. A web view says it is the first
    /// responder whenever its content view is, so a view is only taken when none
    /// of its subviews is.
    private static func firstResponder(in view: UIView) -> UIResponder? {
        for subview in view.subviews {
            if let responder = firstResponder(in: subview) { return responder }
        }
        return view.isFirstResponder ? view : nil
    }

    fileprivate static weak var found: UIResponder?

    /// What dictation types into: the responder that had the keyboard and, on a
    /// web page, the element that had focus. Every text box on a page shares
    /// one responder, WebKit's content view, so it alone can't tell them apart.
    struct Target {
        private(set) weak var responder: UIResponder?
        private let isWebPage: Bool
        private weak var webView: WKWebView?
        private let webElement: String?

        init(_ responder: UIResponder) {
            self.responder = responder
            let webView = (responder as? UIView).flatMap { view in
                sequence(first: view, next: \.superview).first { $0 is WKWebView } as? WKWebView
            }
            isWebPage = webView != nil
            self.webView = webView
            webElement = webView.flatMap(DictationWebFocus.element(in:))
        }

        /// The keyboard is still in the same field.
        var hasFocus: Bool {
            guard let responder, responder.isFirstResponder else { return false }
            guard isWebPage else { return true }
            guard let webView else { return false }
            return DictationWebFocus.element(in: webView) == webElement
        }
    }
}

/// Tells dictation which element on a web page has focus, so words said into
/// one text box don't go into another one tapped while they were being
/// transcribed. Each element gets a name of its own the first time it takes
/// focus; nothing about it leaves the page but that name.
enum DictationWebFocus {
    static let world = WKContentWorld.world(name: "OrcaDictation")
    static let messageName = "dictationFocus"
    /// The element that took focus last in each web view. A page in the
    /// background (another tab, the other side of a split) can move focus
    /// without the keyboard, so each page keeps its own.
    private static let elements = NSMapTable<WKWebView, NSString>.weakToStrongObjects()

    static func element(in webView: WKWebView) -> String? {
        elements.object(forKey: webView) as String?
    }

    static let userScript = WKUserScript(
        source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world
    )

    static func install(on controller: WKUserContentController) {
        controller.addUserScript(userScript)
        controller.add(Handler(), contentWorld: world, name: messageName)
    }

    /// Holds nothing, so the web view holding it keeps nothing else alive.
    private final class Handler: NSObject, WKScriptMessageHandler {
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let name = message.body as? String, let webView = message.webView else { return }
            DictationWebFocus.elements.setObject(name as NSString, forKey: webView)
        }
    }

    /// Only focus the browser moved counts, not events a page makes up. The
    /// element named is the one that really has focus, found down through
    /// shadow roots. Focus moving inside a shadow root isn't heard outside
    /// it, so each open root on the way is listened to as well. A closed
    /// root shows only its host, so its fields are all one to this.
    /// Listening on the window, before any page script, means a page that
    /// stops focus events on their way down can't hide them.
    /// Names are told apart across frames by a random part each frame picks.
    private static let source = """
    (function() {
      var frame = Math.random().toString(36).slice(2);
      var names = new WeakMap(), count = 0, heard = new WeakSet();
      function listen(target) {
        if (heard.has(target)) { return; }
        heard.add(target);
        target.addEventListener('focusin', report, true);
      }
      function report(event) {
        if (!event.isTrusted) { return; }
        var element = document.activeElement;
        while (element && element.shadowRoot && element.shadowRoot.activeElement) {
          listen(element.shadowRoot);
          element = element.shadowRoot.activeElement;
        }
        element = element || event.target;
        var name = names.get(element);
        if (!name) { name = frame + ':' + (++count); names.set(element, name); }
        window.webkit.messageHandlers.\(messageName).postMessage(name);
      }
      listen(window);
    })();
    """
}

extension UIResponder {
    @objc fileprivate func orcaReportAsFirstResponder() {
        Dictation.found = self
    }
}

// MARK: - Views

/// The mic. Hold to talk and let go to finish, or tap to start and tap to
/// stop. Slide away before letting go to cancel.
struct DictationMicButton: View {
    enum Style { case floating, inline }

    let dictation: Dictation
    var style = Style.floating
    @State private var isPressed: Bool
    @State private var translation = CGSize.zero
    /// True while a finger is down. Unlike `onEnded`, it also resets when the
    /// system takes the touch away.
    @GestureState private var isTouching = false
    private let forcesCancelGuide: Bool

    /// `cancelGuidePreview` draws the slide-to-cancel guide as if a finger had
    /// moved that far from the button, for previews and screenshots.
    init(dictation: Dictation, style: Style = .floating, cancelGuidePreview: CGSize? = nil) {
        self.dictation = dictation
        self.style = style
        forcesCancelGuide = cancelGuidePreview != nil
        _isPressed = State(initialValue: cancelGuidePreview != nil)
        _translation = State(initialValue: cancelGuidePreview ?? .zero)
    }

    private var towardsRight: Bool { style == .floating }
    private var willCancel: Bool {
        isPressed && Dictation.cancels(translation: translation, towardsRight: towardsRight)
    }

    var body: some View {
        let state = dictation.speech.state
        let active = state == .preparing || state == .recording || state == .downloading
        Group {
            switch style {
            case .floating:
                icon(active: active, transcribing: state == .transcribing)
                    .frame(width: 40, height: 40)
                    .background(background(active: active), in: .circle)
                    .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
            case .inline:
                icon(active: active, transcribing: state == .transcribing)
                    .frame(minWidth: 36, minHeight: 44)
            }
        }
        .contentShape(Rectangle())
        .scaleEffect(active ? 1.08 : 1)
        .animation(.easeOut(duration: 0.15), value: active)
        .background {
            // While the finger is down: where to slide to cancel, behind the mic.
            if isPressed && (dictation.speech.isBusy || forcesCancelGuide) {
                cancelGuide
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($isTouching) { _, touching, _ in touching = true }
                .onChanged { value in
                    if !isPressed {
                        isPressed = true
                        dictation.pressBegan()
                    }
                    translation = value.translation
                }
                .onEnded { value in
                    let cancelled = Dictation.cancels(translation: value.translation, towardsRight: towardsRight)
                    isPressed = false
                    translation = .zero
                    dictation.pressEnded(cancelled: cancelled)
                }
        )
        .onChange(of: isTouching) {
            guard !isTouching else { return }
            // `onEnded` runs around the same time when the finger lifts; if it
            // hasn't by the next turn, the touch was taken away instead.
            Task { @MainActor in
                if isPressed { abandonPress() }
            }
        }
        // The keyboard went away under the finger and took the mic with it.
        .onDisappear { if isPressed { abandonPress() } }
        .accessibilityElement()
        .accessibilityLabel("Dictate")
        .accessibilityValue(active ? "Listening" : "")
        .accessibilityHint("Hold to talk, or tap to start and tap again to stop")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { dictation.toggle() }
        .accessibilityAction(named: "Cancel dictation") { dictation.cancel() }
    }

    /// The press ended without the finger lifting: finish as if it had.
    private func abandonPress() {
        guard !forcesCancelGuide else { return }
        isPressed = false
        translation = .zero
        dictation.pressAbandoned()
    }

    /// A track from the mic to a target: slide onto the target and let go to
    /// cancel. Letting go anywhere else finishes. Drawn behind the mic.
    private var cancelGuide: some View {
        let direction: CGFloat = towardsRight ? 1 : -1
        let reach = Dictation.cancelTargetDistance
        let height: CGFloat = 44
        let target: CGFloat = 56
        let width = reach + height / 2 + target / 2 + 4
        return ZStack {
            Capsule()
                .fill(.regularMaterial)
                .frame(width: width, height: height)
                .offset(x: direction * (width / 2 - height / 2))
                .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
            Text("Slide to cancel")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .offset(x: direction * ((20 + reach - target / 2) / 2))
            Image(systemName: "xmark")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(willCancel ? Color.white : Color.red)
                .frame(width: target, height: target)
                .background(willCancel ? Color.red : Color.red.opacity(0.14), in: .circle)
                .scaleEffect(willCancel ? 1.12 : 1)
                .offset(x: direction * reach)
                .animation(.easeOut(duration: 0.12), value: willCancel)
        }
    }

    private func background(active: Bool) -> AnyShapeStyle {
        active ? AnyShapeStyle(Color.red) : AnyShapeStyle(.regularMaterial)
    }

    @ViewBuilder
    private func icon(active: Bool, transcribing: Bool) -> some View {
        if transcribing {
            ProgressView()
        } else {
            Image(systemName: active ? "mic.fill" : "mic")
                .font(.system(size: style == .floating ? 17 : 18, weight: .medium))
                .foregroundStyle(active ? (style == .floating ? Color.white : Color.red) : (style == .floating ? Color.primary : Color.secondary))
        }
    }
}

/// Everything dictation draws: the floating mic above the keyboard, a note at
/// the top of the screen with the words as they come in (and a way to cancel),
/// and what was saved when the app was interrupted.
struct DictationOverlay: View {
    let dictation: Dictation
    /// Where the window must take touches: nowhere else, so the page below
    /// keeps working.
    let onHitRegionsChange: ([CGRect]) -> Void
    /// Draws the slide-to-cancel guide on the mic as if a finger had moved this
    /// far from it, for screenshots.
    var cancelGuidePreview: CGSize?

    var body: some View {
        // The note is the base layer, filling the safe area, so it sits below the
        // status bar and the island. (The inset is never read from the window:
        // that makes the view depend on its own layout, which SwiftUI reports as a
        // cycle and answers by never updating the overlay again.) The mic is an
        // overlay on it: an overlay doesn't change the size of what it covers, so
        // ignoring the safe area there can't pull the note up under the island,
        // which a stack holding both did.
        note
            .padding(.horizontal, 24)
            .padding(.top, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay {
                if dictation.showsFloatingButton {
                    // Placed exactly as the clipboard button is, which sits on the
                    // same line: padding up from the bottom of the screen (where
                    // the keyboard's frame is measured from), aligned bottom left,
                    // and only then ignoring the safe area. Its button takes the
                    // right end and its chip the middle, leaving the left 52 points
                    // (12 + a 40 point button) for this.
                    DictationMicButton(dictation: dictation, cancelGuidePreview: cancelGuidePreview)
                        .dictationHitRegion()
                        .padding(.leading, 12)
                        .padding(.bottom, dictation.keyboardHeight + 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .ignoresSafeArea()
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: dictation.keyboardHeight)
            .animation(.easeOut(duration: 0.2), value: dictation.showsFloatingButton)
            .onPreferenceChange(DictationHitRegions.self, perform: onHitRegionsChange)
            .task(id: dictation.speech.errorMessage) {
                guard dictation.speech.errorMessage != nil else { return }
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { dictation.speech.errorMessage = nil }
            }
            .task(id: dictation.speech.notice) {
                guard dictation.speech.notice != nil else { return }
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { dictation.speech.notice = nil }
            }
    }

    @ViewBuilder
    private var note: some View {
        if let error = dictation.speech.errorMessage {
            card { Text(error).foregroundStyle(.red) }
                .allowsHitTesting(false)
        } else if dictation.speech.isBusy {
            let words = dictation.isPrivate && !dictation.isAppActive ? "" : dictation.speech.transcript
            card {
                HStack(spacing: 8) {
                    Text(words.isEmpty ? dictation.speech.status ?? "" : words)
                    Button {
                        dictation.cancel()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 36, minHeight: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel dictation")
                }
            }
            .dictationHitRegion()
        } else if let notice = dictation.speech.notice {
            card { Text(notice) }
                .allowsHitTesting(false)
        } else if let saved = dictation.savedText {
            card {
                VStack(spacing: 8) {
                    Text("Dictation saved")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(saved).lineLimit(3)
                    HStack(spacing: 10) {
                        Button("Insert") { dictation.insertSaved() }
                            .buttonStyle(.borderedProminent)
                        Button("Discard", role: .destructive) { dictation.discardSaved() }
                            .buttonStyle(.bordered)
                    }
                    .controlSize(.small)
                }
            }
            .dictationHitRegion()
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .font(.subheadline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: .rect(cornerRadius: 18))
    }
}

/// Ends the dictation, keeping what was said, when the app goes to the
/// background or the system takes the microphone. Looking away briefly (the
/// notification shade, Control Center) doesn't.
private struct DictationLifecycle: ViewModifier {
    let dictation: Dictation
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) {
                if scenePhase == .background { dictation.interrupt() }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.didBecomeInactiveNotification).receive(on: DispatchQueue.main)) { notification in
                if let context = notification.userInfo?[AVAudioSession.deactivationContextKey]
                    as? AVAudioSession.DeactivationContext, context.source == .system {
                    dictation.interrupt()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { notification in
                if notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                    == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    dictation.interrupt()
                }
            }
    }
}

extension View {
    func keepsDictationWhenInterrupted(_ dictation: Dictation) -> some View {
        modifier(DictationLifecycle(dictation: dictation))
    }
}

private struct DictationHitRegions: PreferenceKey {
    static let defaultValue: [CGRect] = []

    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

private extension View {
    /// Reports this view's area, a little enlarged, as one the window takes touches in.
    func dictationHitRegion() -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: DictationHitRegions.self,
                    value: [geometry.frame(in: .global).insetBy(dx: -8, dy: -8)]
                )
            }
        }
    }
}

/// A window above everything (sheets included) that only the mic can touch.
@MainActor
enum DictationWindow {
    private static var window: UIWindow?

    static func install() {
        let dictation = Dictation.shared
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let overlay = PassthroughWindow(windowScene: scene)
        overlay.windowLevel = .normal + 1
        overlay.backgroundColor = .clear
        let host = UIHostingController(rootView: DictationOverlay(dictation: dictation, onHitRegionsChange: { [weak overlay] regions in
            overlay?.hitRegions = regions
        }))
        host.view.backgroundColor = .clear
        overlay.rootViewController = host
        // Visible, but never the key window: the keyboard stays with the field.
        overlay.isHidden = false
        window = overlay
    }

    private final class PassthroughWindow: UIWindow {
        var hitRegions: [CGRect] = []

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            // SwiftUI answers with its hosting view even over a button, so the
            // controls' own areas decide, not which view was hit.
            guard hitRegions.contains(where: { $0.contains(point) }) else { return nil }
            return super.hitTest(point, with: event)
        }
    }
}
