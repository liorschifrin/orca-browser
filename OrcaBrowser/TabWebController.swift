import WebKit

/// The live page behind a tab: creates and configures its web view, copies
/// what the page is doing into the `Tab`, and answers WebKit's questions
/// (may this navigation go ahead, what about a new window).
///
/// The `Tab` is the record and outlives this: a tab that's unloaded to save
/// memory drops its controller and web view, and gets new ones when it's
/// shown again.
final class TabWebController: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let webView: WKWebView
    private weak var tab: Tab?

    /// KVO (key-value observing) subscriptions. They stop when released.
    private var observations: [NSKeyValueObservation] = []
    private var xUserAgent: String?
    private var recoveredXURL: URL?
    private var userAgentRequest = 0

    init(tab: Tab) {
        self.tab = tab
        let configuration = WKWebViewConfiguration()
        if let store = tab.privateDataStore { configuration.websiteDataStore = store }
        // Play videos inline (in the page) instead of forcing fullscreen.
        configuration.allowsInlineMediaPlayback = true
        ContentBlocker.shared.install(on: configuration.userContentController, privateRules: tab.privateRules)
        ConsentReject.install(on: configuration.userContentController) { [weak tab] message in
            ContentBlocker.shared.rejectsConsent(on: message.webView?.url, privateRules: tab?.privateRules)
        }
        configuration.userContentController.addUserScript(LinkPress.userScript)
        configuration.userContentController.addUserScript(
            ShortsFilter.userScript(enabled: AppSettings.shared.hideShorts)
        )
        configuration.userContentController.addUserScript(
            ShortsFilter.redirectUserScript(enabled: AppSettings.shared.opensShortsAsVideos)
        )
        configuration.userContentController.addUserScript(
            YouTubeSpeedBumps.userScript(AppSettings.shared.speedBumpsInPage)
        )
        configuration.userContentController.addUserScript(InstagramLimits.userScript(
            InstagramLimits.pageSettings(AppSettings.shared, budget: DailyBudget.reels, isPrivate: tab.isIncognito)
        ))
        configuration.userContentController.addUserScript(XPostLimit.userScript(
            XPostLimit.pageSettings(AppSettings.shared, budget: DailyBudget.xPosts, isPrivate: tab.isIncognito)
        ))
        configuration.userContentController.addUserScript(BackgroundPlayback.userScript)
        configuration.userContentController.addUserScript(PlaybackControl.userScript)
        configuration.userContentController.addUserScript(SiteVideoControl.userScript)
        configuration.userContentController.addUserScript(SiteVideoControl.detachedAudioUserScript)
        configuration.userContentController.addUserScript(VideoFullscreen.userScript)
        configuration.userContentController.addUserScript(YouTubeSplitPlayer.userScript)
        configuration.userContentController.addUserScript(YouTubeHeader.userScript(
            hidesOpenApp: AppSettings.shared.hidesOpenApp, showsTools: AppSettings.shared.showsHeaderTools
        ))
        configuration.userContentController.addUserScript(
            RedditPrompt.userScript(enabled: AppSettings.shared.blockRedditPrompt)
        )
        configuration.userContentController.addUserScript(XAppPrompt.userScript)

        webView = PageWebView(frame: .zero, configuration: configuration)
        super.init()
        // The page reports picture in picture changes in its own script world.
        // A weak bridge, so the web view doesn't keep this controller alive.
        for name in Self.messageNames {
            configuration.userContentController.add(
                WeakMessageHandler(self), contentWorld: .page, name: name
            )
        }
        // Other sites' videos are reported from a world of their own.
        for name in Self.siteVideoMessageNames {
            configuration.userContentController.add(
                WeakMessageHandler(self), contentWorld: SiteVideoControl.world, name: name
            )
        }
        configuration.userContentController.add(
            WeakMessageHandler(self), contentWorld: .defaultClient, name: LinkPress.messageName
        )
        // Instagram's reel count and X's post count are reported from their
        // own script worlds.
        configuration.userContentController.add(
            WeakMessageHandler(self), contentWorld: InstagramLimits.world, name: InstagramLimits.messageName
        )
        configuration.userContentController.add(
            WeakMessageHandler(self), contentWorld: XPostLimit.world, name: XPostLimit.messageName
        )

        #if DEBUG
        // Lets Safari's Web Inspector on a Mac attach to pages in debug builds.
        webView.isInspectable = true
        #endif
        // Swiping from the left edge goes back, like Safari.
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsLinkPreview = false

        // Whenever any of these web view properties change, re-copy them all.
        observations = [
            webView.observe(\.estimatedProgress) { [weak self] view, _ in self?.tab?.mirror(view) },
            webView.observe(\.isLoading) { [weak self] view, _ in self?.tab?.mirror(view) },
            webView.observe(\.canGoBack) { [weak self] view, _ in self?.tab?.mirror(view) },
            webView.observe(\.canGoForward) { [weak self] view, _ in self?.tab?.mirror(view) },
            webView.observe(\.url) { [weak self] view, _ in self?.tab?.mirror(view) },
            webView.observe(\.title) { [weak self] view, _ in self?.tab?.mirror(view) },
            // Scrolling makes the tab's picture out of date.
            webView.scrollView.observe(\.contentOffset) { [weak self] _, _ in self?.tab?.pageScrolled() },
        ]
    }

    /// Stops the page and cuts it loose from the tab, which is letting go of it.
    func detach() {
        userAgentRequest += 1
        observations = []
        VideoFullscreen.forget(webView)
        for name in Self.messageNames {
            webView.configuration.userContentController.removeScriptMessageHandler(
                forName: name, contentWorld: .page
            )
        }
        for name in Self.siteVideoMessageNames {
            webView.configuration.userContentController.removeScriptMessageHandler(
                forName: name, contentWorld: SiteVideoControl.world
            )
        }
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: LinkPress.messageName, contentWorld: .defaultClient
        )
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: InstagramLimits.messageName, contentWorld: InstagramLimits.world
        )
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: XPostLimit.messageName, contentWorld: XPostLimit.world
        )
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    // MARK: - WKScriptMessageHandler

    /// What the page's scripts report to the app.
    private static let messageNames = [
        BackgroundPlayback.pictureInPictureMessageName,
        PlaybackControl.messageName,
        YouTubeHeader.chaptersMessageName,
        VideoFullscreen.messageName,
    ]

    private static let siteVideoMessageNames = [
        BackgroundPlayback.pictureInPictureMessageName,
        PlaybackControl.messageName,
    ]

    private func playbackMessage(_ message: WKScriptMessage) {
        let embed = PlaybackControl.Embed(message: message.body)
        let isSite = message.world == SiteVideoControl.world
        // Only YouTube's own pages and players may report from the page's
        // world; any other site could post here.
        guard isSite ? embed != nil : PlaybackControl.isYouTube(host: message.frameInfo.securityOrigin.host),
              embed != nil || message.frameInfo.isMainFrame else { return }
        if let reading = PlaybackControl.clock(message: message.body) {
            tab?.clockReported(reading, from: embed?.id)
        } else if let embed {
            guard let state = isSite ? PlaybackControl.State(siteMessage: message.body)
                : PlaybackControl.State(message: message.body) else { return }
            tab?.embedReported(state, from: embed, frame: PlayerFrame(info: message.frameInfo, world: message.world))
        } else if let state = PlaybackControl.State(message: message.body) {
            tab?.playbackReported(state)
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.name {
        case LinkPress.messageName:
            guard !webView.isHidden, webView.window != nil,
                  let onPreviewLink = (webView.superview as? WebViewContainer)?.onPreviewLink,
                  let address = message.body as? String, let url = URL(string: address),
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return }
            onPreviewLink(url)
        case BackgroundPlayback.pictureInPictureMessageName:
            guard let body = message.body as? [String: Any], let active = body["active"] as? Bool else { return }
            tab?.pictureInPictureChanged(active: active)
        case PlaybackControl.messageName:
            playbackMessage(message)
        case YouTubeHeader.chaptersMessageName:
            tab?.isShowingChapters = true
        case InstagramLimits.messageName:
            guard let body = message.body as? [String: Any], let id = body["id"] as? String else { return }
            // Only the tab you're looking at spends reels, and never past the
            // limit, even if another tab took the last one a moment ago.
            if tab?.isOnScreen == true, AppSettings.shared.limitsReels {
                DailyBudget.reels.record(id, limit: AppSettings.shared.reelLimit, isPrivate: tab?.isIncognito == true)
            }
            // Always answer, so the page drops a reel that wasn't counted.
            tab?.setInstagram(InstagramLimits.pageSettings(
                AppSettings.shared, budget: DailyBudget.reels, isPrivate: tab?.isIncognito == true
            ))
        case XPostLimit.messageName:
            guard let body = message.body as? [String: Any], let id = body["id"] as? String else { return }
            // The same rules as for reels.
            if tab?.isOnScreen == true, AppSettings.shared.limitsXPosts {
                DailyBudget.xPosts.record(id, limit: AppSettings.shared.xPostLimit, isPrivate: tab?.isIncognito == true)
            }
            tab?.setXPostLimit(XPostLimit.pageSettings(
                AppSettings.shared, budget: DailyBudget.xPosts, isPrivate: tab?.isIncognito == true
            ), answering: id)
        case VideoFullscreen.messageName:
            guard let body = message.body as? [String: Any], let active = body["active"] as? Bool else { return }
            VideoFullscreen.changed(webView, active: active)
        default:
            break
        }
    }

    private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
        private weak var target: WKScriptMessageHandler?
        init(_ target: WKScriptMessageHandler) { self.target = target }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(userContentController, didReceive: message)
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        tab?.pageDidFinish()
    }

    /// Turns youtube.com/shorts/ID addresses into the normal watch page when
    /// Shorts are set to open as videos. This covers full page loads; taps
    /// inside YouTube are caught by the page script.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let isMainFrame = action.targetFrame?.isMainFrame ?? true
        if AppSettings.shared.keepsXInBrowser, isMainFrame, let url = action.request.url,
           action.request.httpMethod?.uppercased() ?? "GET" == "GET",
           let webURL = XNavigation.webURL(forSafariURL: url) ?? XNavigation.webURL(forPromotedLink: url) {
            decisionHandler(.cancel)
            if XNavigation.webURL(forSafariURL: url) != nil {
                // X's own redirect, not a tap, hands this page on.
                if action.navigationType != .linkActivated { tab?.historyHandsOn(to: webURL) }
                recoverXNavigation(to: webURL)
            } else {
                // A promo link is the user's own tap, so it can't loop.
                loadXPage(webURL)
            }
            return
        }
        if AppSettings.shared.opensShortsAsVideos,
           isMainFrame,
           let url = action.request.url,
           let watchURL = ShortsFilter.watchURL(forShorts: url) {
            decisionHandler(.cancel)
            tab?.load(watchURL)
            return
        }
        // Which frame asked. WebKit leaves it out for loads the app starts.
        let isFromPage = (action.sourceFrame as WKFrameInfo?)?.isMainFrame ?? true
        // A tap in a frame (an ad) takes back an earlier tap in the page.
        if Self.isUserTap(action) { lastLinkTap = isFromPage ? .now : nil }
        // Reloading or going back isn't a tap, even right after one.
        if action.navigationType == .reload || action.navigationType == .backForward { lastLinkTap = nil }
        // Phone, email, App Store and other app links go to their app. Only
        // the page itself: an ad in a frame mustn't be able to switch apps
        // without asking, even by loading the link into the whole page.
        if isMainFrame, let url = action.request.url, let appURL = AppLink.appURL(for: url) {
            decisionHandler(.cancel)
            openInApp(appURL, isFromPage: isFromPage)
            return
        }
        // Google Search and its home page open in English. Only plain page loads:
        // a form that sends data keeps its request as it is.
        if AppSettings.shared.googleInEnglish,
           isMainFrame,
           action.request.httpMethod?.uppercased() ?? "GET" == "GET",
           let url = action.request.url,
           let english = GoogleLanguage.englishURL(for: url) {
            decisionHandler(.cancel)
            tab?.load(english)
            return
        }
        // Before the page's requests go out, give it the right blocking lists:
        // a site can have ad or tracker blocking switched off.
        if isMainFrame, let url = action.request.url {
            tab?.pageWillNavigate(to: url)
            ContentBlocker.shared.willNavigate(webView.configuration.userContentController, to: url)
            prepareUserAgent(for: url) { ready in decisionHandler(ready ? Self.allowWithoutApps : .cancel) }
            return
        }
        if isMainFrame {
            tab?.mainFrameRequestIsGET = action.request.httpMethod?.uppercased() ?? "GET" == "GET"
        }
        decisionHandler(Self.allowWithoutApps)
    }

    /// Read WebKit's own identifier in an isolated world so the compatibility
    /// suffix keeps the actual device/engine details. Restore it when leaving X.
    private func prepareUserAgent(for url: URL, completion: @escaping (Bool) -> Void) {
        userAgentRequest += 1
        let request = userAgentRequest
        guard AppSettings.shared.keepsXInBrowser, XNavigation.isWebURL(url) else {
            webView.customUserAgent = nil
            completion(true)
            return
        }
        if let xUserAgent {
            webView.customUserAgent = xUserAgent
            completion(true)
            return
        }
        webView.evaluateJavaScript("navigator.userAgent", in: nil, in: .defaultClient) { [weak self] result in
            guard let self, userAgentRequest == request else {
                completion(false)
                return
            }
            if case .success(let value) = result, let agent = value as? String {
                xUserAgent = XNavigation.safariUserAgent(from: agent)
            }
            // The setting may have been turned off while waiting.
            webView.customUserAgent = AppSettings.shared.keepsXInBrowser ? xUserAgent : nil
            completion(true)
        }
    }

    /// WebKit can reject a server's custom-scheme redirect before asking the
    /// navigation policy delegate. Recover there too, once per destination.
    private func recoverXNavigation(to url: URL) {
        // By path: X adds tracking parameters, so the same page can come back
        // with a different address.
        guard recoveredXURL.map(XNavigation.destinationKey) != XNavigation.destinationKey(url) else {
            tab?.pageDidFail(NSError(domain: NSURLErrorDomain, code: NSURLErrorUnsupportedURL,
                userInfo: [NSURLErrorFailingURLErrorKey: url]), beforeCommit: true)
            return
        }
        recoveredXURL = url
        loadXPage(url)
    }

    private func loadXPage(_ url: URL) {
        prepareUserAgent(for: url) { [weak self] ready in
            if ready { self?.tab?.load(url) }
        }
    }

    /// Tells the page script about a setting change, and drops the Safari
    /// identifier straight away when the setting is turned off.
    func setKeepsXInBrowser(_ enabled: Bool) {
        // A pending read for the current page still finishes its load; it
        // checks the setting again before using the Safari identifier.
        if !enabled { webView.customUserAgent = nil }
        webView.evaluateJavaScript(XAppPrompt.setScript(enabled: enabled))
    }

    /// `.allow` lets WebKit hand addresses that an installed app claims
    /// (universal links like apps.apple.com) to that app, even when a page
    /// reloads or redirects there on its own. This value, which WebKit leaves
    /// out of its public headers, loads them in the tab instead, so only
    /// `AppLink` and `openInApp` decide when to leave the browser. Firefox for
    /// iOS uses the same value.
    private static let allowWithoutApps = WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2)!

    /// WebKit tells its delegate whenever a blocking list acts on a request.
    /// This callback isn't part of the public API, which has no way to count
    /// what was blocked, so this is the only place that depends on it. If WebKit
    /// ever drops it, blocking keeps working and the counts stay at zero.
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func webView(_ webView: WKWebView, contentRuleListWithIdentifier identifier: String, performedAction action: NSObject, forURL url: URL) {
        guard (action.value(forKey: "blockedLoad") as? Bool) == true,
              let category = ContentBlocker.shared.category(ofList: identifier) else { return }
        tab?.countBlocked(category, url: url)
    }

    /// Called once the first bytes of a new page arrive, i.e. the old page is
    /// about to be replaced.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // A page that hands off to Safari again after it arrived only gets
        // reloaded once; another page arriving allows a new attempt.
        if webView.url.map(XNavigation.destinationKey) != recoveredXURL.map(XNavigation.destinationKey) { recoveredXURL = nil }
        tab?.pageDidCommit()
        // A new page has no fullscreen video, whatever the old one last said.
        VideoFullscreen.forget(webView)
        // The tap led here; what this page does next is up to the page.
        lastLinkTap = nil
        // The YouTube countdown, Instagram and X settings may have changed since this
        // web view was made, and its user script still has the old ones.
        webView.evaluateJavaScript(
            YouTubeSpeedBumps.setScript(AppSettings.shared.speedBumpsInPage), in: nil, in: YouTubeSpeedBumps.world
        )
        webView.evaluateJavaScript(
            YouTubeSpeedBumps.onScreenScript(tab?.isOnScreen ?? false) + InstagramLimits.setScript(
                InstagramLimits.pageSettings(AppSettings.shared, budget: DailyBudget.reels, isPrivate: tab?.isIncognito == true)
            ),
            in: nil, in: InstagramLimits.world
        )
        webView.evaluateJavaScript(
            YouTubeSpeedBumps.onScreenScript(tab?.isOnScreen ?? false) + XPostLimit.setScript(
                XPostLimit.pageSettings(AppSettings.shared, budget: DailyBudget.xPosts, isPrivate: tab?.isIncognito == true)
            ),
            in: nil, in: XPostLimit.world
        )
        // The X pop-up script only acts once it's told the setting is on.
        webView.evaluateJavaScript(XAppPrompt.setScript(enabled: AppSettings.shared.keepsXInBrowser))
        webView.evaluateJavaScript(Self.pageSettingsScript(AppSettings.shared))
        // Hidden banners often leave the page unable to scroll, or dimmed.
        if ContentBlocker.shared.hidesBanners(on: webView.url, privateRules: tab?.privateRules) {
            webView.evaluateJavaScript(CookieBanners.cleanUpScript)
        }
    }

    /// The YouTube top bar and Reddit pop-up user scripts start with the
    /// settings from when the web view was made, so each new page gets the
    /// current ones right after it starts. Reddit's sweep runs again with them.
    static func pageSettingsScript(_ settings: AppSettings) -> String {
        YouTubeHeader.settingsScript(hidesOpenApp: settings.hidesOpenApp, showsTools: settings.showsHeaderTools)
            + RedditPrompt.setScript(enabled: settings.blockRedditPrompt)
    }

    /// Failure before anything arrived (offline, bad host, ...).
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        // A cancelled or interrupted load was replaced by a newer one, which
        // a recovery here would undo.
        let wasReplaced = (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled)
            || (nsError.domain == "WebKitErrorDomain" && nsError.code == 102)
        if AppSettings.shared.keepsXInBrowser, !wasReplaced,
           let failed = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL,
           let url = XNavigation.webURL(forSafariURL: failed) {
            tab?.historyHandsOn(to: url)
            recoverXNavigation(to: url)
            return
        }
        tab?.pageDidFail(error, beforeCommit: true)
    }

    /// Failure after the page had started arriving.
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        tab?.pageDidFail(error, beforeCommit: false)
    }

    /// The web content process quit, usually because iOS reclaimed its memory.
    /// The page is gone and the view would stay blank.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Nor does a page that crashed, which can't report its fullscreen ending.
        VideoFullscreen.forget(webView)
        tab?.pageProcessDidTerminate()
    }

    // MARK: - App links

    /// When a link was last tapped. A tap leads to an app link through a
    /// redirect or the page's own script, so it counts for a few seconds,
    /// until the next page arrives.
    private var lastLinkTap: Date?
    private static let tapLifetime: TimeInterval = 5

    /// Whether a real touch started this navigation, including a page script
    /// that runs because of the touch. `.linkActivated` alone also covers a
    /// script clicking a link on its own. WebKit keeps this flag out of its
    /// public API; without it nothing counts as a tap, and app links ask first.
    private static func isUserTap(_ action: WKNavigationAction) -> Bool {
        let key = "_isUserInitiated"
        guard action.responds(to: NSSelectorFromString(key)) else { return false }
        return action.value(forKey: key) as? Bool == true
    }

    /// Opens `url` in its app at once after a tap; otherwise the page is
    /// trying to switch apps on its own, so ask first, like Safari.
    private func openInApp(_ url: URL, isFromPage: Bool) {
        // A tab that's off screen, or the app in the background, can't be
        // what the user just tapped, so it can't leave nor ask.
        guard let tab, !webView.isHidden, webView.window != nil, InteractionBudget.shared.isForeground else { return }
        // `webView.url` is already the new address while X is still loading.
        if AppSettings.shared.keepsXInBrowser,
           XNavigation.blocksAppLink(url, onPage: webView.backForwardList.currentItem?.url)
            || XNavigation.blocksAppLink(url, onPage: webView.url) { return }
        if isFromPage, let lastLinkTap, Date.now.timeIntervalSince(lastLinkTap) < Self.tapLifetime {
            self.lastLinkTap = nil
            UIApplication.shared.open(url)
            return
        }
        // The browser asks this, not the page, so it shows even where page
        // dialogs are switched off. Name the page that's showing, not the
        // address being loaded.
        let site = ContentBlocker.site(for: webView.backForwardList.currentItem?.url ?? webView.url)
        tab.present(PageDialog(kind: .openApp, message: "Open this link in another app?", site: site) { response in
            if case .ok = response { UIApplication.shared.open(url) }
        })
    }

    // MARK: - WKUIDelegate

    /// Hands a page's dialog to the tab to show, or answers "Cancel" at once
    /// if it can't be shown: dialogs are switched off (everywhere or for this
    /// site), or the page isn't on screen. WebKit pauses the page until
    /// `respond` is called, and requires it be called exactly once.
    private func present(_ kind: PageDialog.Kind, _ message: String, respond: @escaping (PageDialog.Response) -> Void) {
        let site = ContentBlocker.site(for: webView.url)
        guard let tab, !webView.isHidden, webView.window != nil,
              PageDialogPermissions.shared.mayShow(on: site, privateRules: tab.privateRules) else {
            respond(.cancel)
            return
        }
        tab.present(PageDialog(kind: kind, message: message, site: site, respond: respond))
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        present(.alert, message) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        present(.confirm, message) { response in
            if case .ok = response { completionHandler(true) } else { completionHandler(false) }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        present(.prompt(defaultText: defaultText ?? ""), prompt) { response in
            if case .ok(let text) = response { completionHandler(text ?? "") } else { completionHandler(nil) }
        }
    }

    /// Links with target="_blank" and window.open() ask for a new window.
    /// Without this, WebKit silently ignores them; open them in this tab.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil {
            // Pages can't open windows on their own (WebKit's default), so
            // this always comes from a tap, even when the page's script asks.
            // A tap in a frame (an ad) doesn't count, and takes back an
            // earlier tap in the page.
            let isFromPage = (action.sourceFrame as WKFrameInfo?)?.isMainFrame ?? true
            lastLinkTap = isFromPage ? .now : nil
            // Loading the request here would lose which frame asked.
            if let url = action.request.url {
                if AppSettings.shared.keepsXInBrowser, let webURL = XNavigation.webURL(forSafariURL: url) {
                    recoverXNavigation(to: webURL)
                    return nil
                }
                if let appURL = AppLink.appURL(for: url) {
                    openInApp(appURL, isFromPage: isFromPage)
                    return nil
                }
            }
            webView.load(action.request)
        }
        return nil
    }
}

/// Where a player in the page runs, to send it commands.
struct PlayerFrame {
    /// Nil for the page itself.
    let info: WKFrameInfo?
    let world: WKContentWorld
}
