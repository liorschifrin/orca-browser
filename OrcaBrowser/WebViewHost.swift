import SwiftUI
import WebKit

/// Bridges a UIKit view (WKWebView) into SwiftUI.
///
/// SwiftUI can't show a UIKit view directly. `UIViewRepresentable` is the
/// adapter: SwiftUI asks it for a UIView once, then asks it to update that
/// view whenever our SwiftUI state changes.
///
/// Every tab has its own host, and all of them stay in the view tree. Only
/// the active tab is visible. Because no web view is ever removed and re-added,
/// scroll position and page state can't be lost when switching tabs.
struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView
    let isActive: Bool
    /// Keeps a tab that isn't active on screen, while it slides away.
    var keepsVisible = false
    var onPreviewLink: ((URL) -> Void)?
    var onVisible: (() -> Void)?
    /// A finger came down on the page. Nothing about the touch changes.
    var onTouch: ((CGPoint) -> Void)?
    /// The page on screen got a new size, as when a split is resized.
    var onResize: (() -> Void)?

    func makeUIView(context: Context) -> WebViewContainer {
        WebViewContainer()
    }

    func updateUIView(_ container: WebViewContainer, context: Context) {
        // The Tab owns the web view, and replaces it if the tab was unloaded
        // and brought back; show whichever one it has now.
        container.show(webView)
        // Hidden views take no touches and cost almost nothing to render.
        webView.isHidden = !(isActive || keepsVisible)
        container.onPreviewLink = isActive ? onPreviewLink : nil
        container.onTouch = isActive ? onTouch : nil
        container.onResize = isActive ? onResize : nil
        if isActive { onVisible?() }
    }
}

/// Holds a web view on screen.
///
/// Web views belong to tabs, and one can move between places: a held link's
/// page starts in the preview and, when opened as a tab, moves into the main
/// browser. So hosts don't hand SwiftUI the web view itself, but a container,
/// and tell it which web view to show. A container takes a given web view
/// once; if another container takes it after that, it lets it go rather than
/// taking it back.
class WebViewContainer: UIView {
    private weak var given: WKWebView?
    var onPreviewLink: ((URL) -> Void)?
    var onTouch: ((CGPoint) -> Void)? {
        didSet {
            guard onTouch != nil, touchObserver == nil else { return }
            let observer = OutsideTouchCloser.Observer { [weak self] point in self?.onTouch?(point) }
            addGestureRecognizer(observer)
            touchObserver = observer
        }
    }
    var onResize: (() -> Void)?
    private var touchObserver: UIGestureRecognizer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(pageSizeReleased), name: VideoFullscreen.pageSizeReleased, object: nil
        )
    }

    @objc private func pageSizeReleased() {
        setNeedsLayout()
        webView?.safeAreaInsetsDidChange()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The web view, while it's still in this container.
    var webView: WKWebView? {
        given?.superview === self ? given : nil
    }

    /// Shows `view`, unless it's the one already given. Returns true if it
    /// was newly given.
    @discardableResult
    func show(_ view: WKWebView?) -> Bool {
        guard view !== given else { return false }
        webView?.removeFromSuperview()
        given = view
        guard let view else { return true }
        view.frame = bounds
        addSubview(view)
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let webView, webView.frame != bounds else { return }
        // Sideways for a fullscreen video: the page keeps its size. Not a page
        // with no size yet, such as a new tab's, which would stay blank.
        if VideoFullscreen.holdsPageSize(in: window), !webView.frame.isEmpty { return }
        let isResize = webView.frame.size != bounds.size && !webView.frame.isEmpty
        webView.frame = bounds
        if isResize { onResize?() }
    }

    /// Puts back a web view that another container borrowed from this one.
    fileprivate func takeBack(_ view: WKWebView) {
        guard view === given, view.superview !== self else { return }
        view.frame = bounds
        addSubview(view)
    }

    /// Every tab's container stays in the view tree, stacked on top of each
    /// other. One whose page is hidden must let touches through to the tab
    /// beneath it; an empty view still takes them.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let webView, !webView.isHidden else { return nil }
        return super.hitTest(point, with: event)
    }
}

/// The web view behind every tab. A switcher card can ask it to report no safe
/// area: the card lays the page out at a smaller scale, so the page would
/// otherwise think the status bar overlaps it and push its sticky headers down
/// (CSS `env(safe-area-inset-top)`), only to snap back once the page returns.
final class PageWebView: WKWebView {
    var ignoresSafeArea = false {
        didSet {
            guard ignoresSafeArea != oldValue else { return }
            safeAreaInsetsDidChange()
        }
    }

    /// The insets from before a video went fullscreen, which the page keeps
    /// while the app is sideways (`VideoFullscreen.holdsPageSize`).
    private var uprightSafeArea: UIEdgeInsets?

    override var safeAreaInsets: UIEdgeInsets {
        if ignoresSafeArea { return .zero }
        if VideoFullscreen.holdsPageSize(in: window), let uprightSafeArea { return uprightSafeArea }
        let insets = super.safeAreaInsets
        uprightSafeArea = insets
        return insets
    }
}

/// Shows a tab's own, running web view inside its switcher card, so a playing
/// video keeps playing while the tabs are browsed. It borrows the web view
/// from the browser's page and hands it back when the card lets go of it.
/// Takes no touches: the card is tapped and dragged as a whole.
struct LiveCardPage: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> LiveCardViewport {
        LiveCardViewport()
    }

    func updateUIView(_ viewport: LiveCardViewport, context: Context) {
        viewport.borrow(webView)
    }

    static func dismantleUIView(_ viewport: LiveCardViewport, coordinator: ()) {
        viewport.giveBack()
    }

    final class LiveCardViewport: WebViewContainer {
        private weak var home: WebViewContainer?
        private var savedInsetBehavior: UIScrollView.ContentInsetAdjustmentBehavior?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func borrow(_ view: WKWebView) {
            let lender = view.superview as? WebViewContainer
            guard show(view) else { return }
            if let previous = lender as? LiveCardViewport {
                // A card rebuilt in place: the page's container is still the home.
                home = previous.home
                savedInsetBehavior = previous.savedInsetBehavior
                previous.home = nil
                previous.savedInsetBehavior = nil
            } else {
                home = lender
                savedInsetBehavior = view.scrollView.contentInsetAdjustmentBehavior
            }
            // The card sits at an odd place and size on screen, which would
            // otherwise make the page re-lay itself out around phantom insets.
            view.scrollView.contentInsetAdjustmentBehavior = .never
            (view as? PageWebView)?.ignoresSafeArea = true
        }

        func giveBack() {
            guard let view = webView else { return }
            (view as? PageWebView)?.ignoresSafeArea = false
            if let savedInsetBehavior {
                view.scrollView.contentInsetAdjustmentBehavior = savedInsetBehavior
            }
            home?.takeBack(view)
        }
    }
}

/// Detect the hold inside the page rather than competing with WebKit's
/// built-in drag recognizers. Injected into every frame, including iframes.
enum LinkPress {
    static let messageName = "orcaLinkPreview"
    static var userScript: WKUserScript {
        WKUserScript(source: source, injectionTime: .atDocumentStart,
                     forMainFrameOnly: false, in: .defaultClient)
    }

    static let source = """
    (() => {
        let timer = null;
        let start = null;
        let activeLink = null;
        let opened = false;
        let suppressClickUntil = 0;
        const linkFor = event => {
            for (const node of event.composedPath()) {
                if (!(node instanceof Element)) continue;
                const link = node.closest('a[href]');
                if (link && /^https?:$/.test(link.protocol)) return link;
            }
            return null;
        };
        // X opens a post from a tap anywhere on it, but the post itself isn't
        // a link. A quoted post is a role="link" card whose data-href is its
        // address; otherwise the post's address is the first status link
        // (the timestamp) in its article that isn't inside a quoted card.
        const isX = /(^|\\.)(x|twitter)\\.com$/.test(location.hostname);
        const statusPath = /^\\/[^/]+\\/status\\/\\d+\\/?$/;
        const quoteCard = '[role="link"][data-href]';
        const controls = 'button, [role="button"], input, textarea, select, label, video, [contenteditable=""], [contenteditable="true"]';
        const postFor = event => {
            if (!isX) return null;
            for (const node of event.composedPath()) {
                if (!(node instanceof Element)) continue;
                if (node.matches(controls)) return null;
                if (node.matches(quoteCard)) {
                    let url = null;
                    try { url = new URL(node.getAttribute('data-href'), location.href); } catch {}
                    if (url && /^https?:$/.test(url.protocol) && statusPath.test(url.pathname)) {
                        return { area: node, href: url.href };
                    }
                }
                if (node.tagName !== 'ARTICLE') continue;
                for (const link of node.querySelectorAll('a[href]')) {
                    if (link.closest(`article, ${quoteCard}`) !== node) continue;
                    if (statusPath.test(link.pathname)) return { area: node, href: link.href };
                }
                // A quoted post's text can sit in an article of its own inside
                // the card; keep walking up to the card.
            }
            return null;
        };
        const targetFor = event => {
            const link = linkFor(event);
            return link ? { area: link, href: link.href } : postFor(event);
        };
        const clearSelectionIn = area => {
            const selection = window.getSelection();
            if (area && selection && (area.contains(selection.anchorNode) ||
                area.contains(selection.focusNode))) selection.removeAllRanges();
        };
        const cancel = () => {
            clearTimeout(timer);
            timer = null;
            start = null;
            activeLink = null;
            document.documentElement?.classList.remove('orca-link-held');
        };
        const installStyle = () => {
            const style = document.createElement('style');
            style.textContent = `a[href], a[href] * {
                -webkit-touch-callout: none !important;
                -webkit-user-drag: none !important;
                -webkit-user-select: none !important;
                user-select: none !important;
                -webkit-tap-highlight-color: transparent !important;
            }
            html.orca-link-held, html.orca-link-held * {
                -webkit-touch-callout: none !important;
                -webkit-user-select: none !important;
                user-select: none !important;
            }`;
            (document.head || document.documentElement).appendChild(style);
        };
        if (document.documentElement) installStyle();
        else document.addEventListener('DOMContentLoaded', installStyle, { once: true });

        document.addEventListener('touchstart', event => {
            cancel();
            opened = false;
            if (event.touches.length !== 1) return;
            const target = targetFor(event);
            if (!target) return;
            activeLink = target.area;
            const touch = event.touches[0];
            start = { x: touch.clientX, y: touch.clientY };
            const address = target.href;
            timer = setTimeout(() => {
                timer = null;
                if (!activeLink?.isConnected) return;
                opened = true;
                // Text under a held post isn't a link, so keep WebKit's own
                // long-press text selection from starting behind the peek.
                document.documentElement.classList.add('orca-link-held');
                clearSelectionIn(activeLink);
                suppressClickUntil = Date.now() + 1500;
                window.webkit.messageHandlers.orcaLinkPreview.postMessage(address);
            }, 250);
        }, { capture: true, passive: true });
        document.addEventListener('touchmove', event => {
            if (!start) return;
            const touch = event.touches[0];
            if (event.touches.length !== 1 ||
                Math.hypot(touch.clientX - start.x, touch.clientY - start.y) > 10) cancel();
        }, { capture: true, passive: true });
        document.addEventListener('touchend', event => {
            if (opened) {
                event.preventDefault();
                suppressClickUntil = Date.now() + 750;
                clearSelectionIn(activeLink);
            }
            cancel();
            opened = false;
        }, { capture: true, passive: false });
        document.addEventListener('touchcancel', () => {
            if (opened) clearSelectionIn(activeLink);
            cancel();
            opened = false;
        }, { capture: true, passive: true });
        document.addEventListener('selectstart', event => {
            if (opened) event.preventDefault();
        }, true);
        document.addEventListener('click', event => {
            if (Date.now() < suppressClickUntil && targetFor(event)) {
                event.preventDefault();
                event.stopImmediatePropagation();
            }
        }, true);
        for (const type of ['dragstart', 'contextmenu']) {
            document.addEventListener(type, event => {
                if (targetFor(event)) event.preventDefault();
            }, true);
        }
        window.addEventListener('pagehide', cancel);
    })();
    """
}

/// One list controls the live peek and its tab card. Adding an action here
/// automatically gives it space in both places.
enum PeekAction {
    case newTab, split, backgroundTab, copyLink, addToPlay

    /// The actions that apply to the page being peeked. A peek that isn't over
    /// a tab (in History) has nothing to split the screen with.
    static func rows(
        for url: URL, allowsSplit: Bool = true, allowsAddToPlay: Bool = AppSettings.shared.showsAddToPlay
    ) -> [[PeekAction]] {
        var rows: [[PeekAction]] = [
            [.newTab],
            [.backgroundTab],
            allowsSplit ? [.copyLink, .split] : [.copyLink]
        ]
        if allowsAddToPlay, Tab.isYouTube(url) { rows.append([.addToPlay]) }
        return rows
    }

    var title: String {
        switch self {
        case .newTab: "New Tab"
        case .split: "Split"
        case .backgroundTab: "Background Tab"
        case .copyLink: "Copy URL"
        case .addToPlay: "Add Video to Play"
        }
    }

    var icon: String {
        switch self {
        case .newTab: "plus.square"
        case .split: "rectangle.split.1x2"
        case .backgroundTab: "plus.square.on.square"
        case .copyLink: "doc.on.doc"
        case .addToPlay: "text.badge.plus"
        }
    }
}

/// The panel uses equal margins above and below the space above the toolbar.
/// Its web page receives whatever height remains after the action list.
struct PeekLayout {
    static let margin: CGFloat = 24
    static let headerHeight: CGFloat = 44
    static let rowHeight: CGFloat = 48
    static let minimumPageHeight: CGFloat = 100

    let size: CGSize
    let bottomInset: CGFloat
    let rows: [[PeekAction]]

    var panelWidth: CGFloat { max(1, min(380, size.width - 2 * Self.margin)) }
    var panelHeight: CGFloat { max(1, size.height - bottomInset - 2 * Self.margin) }
    var panelCenter: CGPoint {
        CGPoint(x: size.width / 2, y: Self.margin + panelHeight / 2)
    }
    var actionsHeight: CGFloat {
        let count = CGFloat(rows.count)
        let natural = count * Self.rowHeight + max(0, count - 1)
        return min(natural, max(0, panelHeight - Self.headerHeight - Self.minimumPageHeight))
    }
}

/// Shared structure for the live peek and its exact tab-card representation.
struct PeekPanel<Page: View>: View {
    let address: URL
    let tab: Tab
    let layout: PeekLayout
    let page: Page
    let onOpen: () -> Void
    let onClose: () -> Void
    let onAction: (PeekAction) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if tab.canGoBack || tab.canGoForward {
                    Button(action: tab.goBack) {
                        Image(systemName: "chevron.backward")
                            .frame(width: 44, height: PeekLayout.headerHeight)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Back in preview")
                    .disabled(!tab.canGoBack)
                    if tab.canGoForward {
                        Button { tab.webView?.goForward() } label: {
                            Image(systemName: "chevron.forward")
                                .frame(width: 44, height: PeekLayout.headerHeight)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Forward in preview")
                    }
                }
                Button(action: onOpen) {
                    HStack(spacing: 8) {
                        Text(address.host() ?? address.absoluteString)
                            .font(.subheadline)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.right")
                            .font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(address.host() ?? address.absoluteString)")

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .frame(width: 44, height: PeekLayout.headerHeight)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close preview")
            }
            .frame(height: PeekLayout.headerHeight)

            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(layout.rows.indices, id: \.self) { index in
                        if index > 0 { Divider() }
                        let row = layout.rows[index]
                        HStack(spacing: 0) {
                            ForEach(row, id: \.self) { action in
                                if action != row.first { Divider() }
                                Button { onAction(action) } label: {
                                    HStack(spacing: 4) {
                                        Text(action.title)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.75)
                                        Spacer(minLength: 0)
                                        Image(systemName: action.icon)
                                    }
                                    .padding(.horizontal, row.count > 1 ? 12 : 16)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(height: PeekLayout.rowHeight)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(height: layout.actionsHeight)
        }
        .frame(width: layout.panelWidth, height: layout.panelHeight)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .shadow(radius: 20)
    }
}

/// A popup with an interactive page. The toolbar remains above the tint and
/// accepts taps while the peek is open.
struct LinkPreview: View {
    let url: URL
    let previewTab: Tab
    let bottomInset: CGFloat
    let animateEntrance: Bool
    let onPresented: () -> Void
    let onOpenNewTab: () -> Void
    /// Nil where the screen can't be split.
    let onOpenSplit: (() -> Void)?
    let onOpenBackground: () -> Void
    let onOpenLink: (URL, _ inBackground: Bool) -> Void
    let onOpen: (URL) -> Void
    let onDismiss: () -> Void
    @State private var isVisible: Bool
    @State private var isClosing = false
    @State private var linkMenu = HoldMenu()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    init(url: URL, previewTab: Tab, bottomInset: CGFloat, animateEntrance: Bool,
         onPresented: @escaping () -> Void, onOpenNewTab: @escaping () -> Void,
         onOpenSplit: (() -> Void)? = nil,
         onOpenBackground: @escaping () -> Void,
         onOpenLink: @escaping (URL, Bool) -> Void, onOpen: @escaping (URL) -> Void,
         onDismiss: @escaping () -> Void) {
        self.url = url
        self.previewTab = previewTab
        self.bottomInset = bottomInset
        self.animateEntrance = animateEntrance
        self.onPresented = onPresented
        self.onOpenNewTab = onOpenNewTab
        self.onOpenSplit = onOpenSplit
        self.onOpenBackground = onOpenBackground
        self.onOpenLink = onOpenLink
        self.onOpen = onOpen
        self.onDismiss = onDismiss
        _isVisible = State(initialValue: !animateEntrance)
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = PeekLayout(size: geometry.size, bottomInset: bottomInset, rows: PeekAction.rows(for: currentURL, allowsSplit: onOpenSplit != nil))
            ZStack {
                Color.black.opacity(isVisible ? 0.35 : 0)
                    .ignoresSafeArea()
                    .padding(.bottom, bottomInset)
                    .allowsHitTesting(false)

                Color.clear
                    .contentShape(Rectangle())
                    .padding(.bottom, bottomInset)
                    .onTapGesture { close(onDismiss) }
                    .accessibilityLabel("Dismiss preview")

                PeekPanel(
                    address: currentURL, tab: previewTab, layout: layout,
                    page: ZStack {
                        Color(uiColor: .systemBackground)
                        PreviewPageHost(tab: previewTab, url: url, onPreviewLink: showLinkMenu)
                        if previewTab.isRestoring, let image = previewTab.snapshot {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .clipped()
                                .allowsHitTesting(false)
                        }
                        ProgressLine(tab: previewTab)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .allowsHitTesting(false)
                        if let error = previewTab.loadError {
                            Text(error.message)
                                .foregroundStyle(.primary)
                                .padding()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(.background)
                        }
                    },
                    onOpen: {
                        let address = currentURL
                        close { onOpen(address) }
                    },
                    onClose: { close(onDismiss) },
                    onAction: handleAction
                )
                .position(layout.panelCenter)
                .scaleEffect(reduceMotion || isVisible ? 1 : 0.92)
                .opacity(isVisible ? 1 : 0)

                HoldMenuOverlay(menu: linkMenu)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            previewTab.activate()
            // Its page may have closed to free memory while it was hidden.
            previewTab.reloadAfterCrashIfVisible()
            onPresented()
            if animateEntrance {
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.82)) {
                    isVisible = true
                }
            }
        }
        .allowsHitTesting(!isClosing)
        // Its page may have been closed to free memory while away.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { previewTab.reloadAfterCrashIfVisible() }
            else { linkMenu.dismiss() }
        }
    }

    private var currentURL: URL { previewTab.url ?? url }

    private func showLinkMenu(_ link: URL, at point: CGPoint) {
        let open = onOpenLink
        linkMenu.open([
            HoldMenuItem(title: "Open in New Tab", icon: PeekAction.newTab.icon) { open(link, false) },
            HoldMenuItem(title: "Open in Background", icon: PeekAction.backgroundTab.icon) { open(link, true) },
            HoldMenuItem(title: "Copy Link", icon: PeekAction.copyLink.icon) {
                ClipboardCache.shared.copy(link, fromPrivateTab: previewTab.isIncognito)
            }
        ], from: CGRect(origin: point, size: .zero).insetBy(dx: 0, dy: -12))
    }

    private func close(_ completion: @escaping () -> Void) {
        guard !isClosing else { return }
        isClosing = true
        withAnimation(.easeOut(duration: 0.16), completionCriteria: .removed) {
            isVisible = false
        } completion: {
            completion()
        }
    }

    private func promote(_ open: @escaping () -> Void) {
        close {
            if previewTab.isBlank { previewTab.load(url) }
            open()
        }
    }

    private func handleAction(_ action: PeekAction) {
        switch action {
        case .newTab: promote(onOpenNewTab)
        case .split: promote(onOpenSplit ?? onOpenNewTab)
        case .backgroundTab: promote(onOpenBackground)
        case .copyLink:
            ClipboardCache.shared.copy(currentURL, fromPrivateTab: previewTab.isIncognito)
            close(onDismiss)
        case .addToPlay:
            // The peek closes first; the tag picker opens over the page.
            let url = currentURL
            close(onDismiss)
            AddToPlay.chooseTags(for: url, isPrivate: previewTab.isIncognito)
        }
    }
}

/// Gives the preview a concrete UIKit viewport before starting navigation.
/// The preview does not use the main tab host or its gesture recognizer.
private struct PreviewPageHost: UIViewRepresentable {
    let tab: Tab
    let url: URL
    let onPreviewLink: (URL, CGPoint) -> Void

    func makeUIView(context: Context) -> PreviewViewport {
        PreviewViewport(tab: tab, url: url)
    }

    func updateUIView(_ uiView: PreviewViewport, context: Context) {
        uiView.onPreviewLink = { [weak uiView] link in
            guard let point = uiView?.pressPoint else { return }
            onPreviewLink(link, point)
        }
        uiView.attachWebView()
    }

    final class PreviewViewport: WebViewContainer {
        private let tab: Tab
        private let url: URL
        private var hasStarted = false
        private(set) var pressPoint: CGPoint?

        init(tab: Tab, url: URL) {
            self.tab = tab
            self.url = url
            super.init(frame: .zero)
            onTouch = { [weak self] point in self?.pressPoint = point }
            backgroundColor = .systemBackground
            attachWebView()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            setNeedsLayout()
        }

        func attachWebView() {
            if let webView = tab.webView, show(webView) {
                webView.isHidden = false
                setNeedsLayout()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // A new preview's tab has no web view until it loads something, so
            // don't wait for one here: loading is what creates it.
            guard !hasStarted, window != nil, bounds.width > 0, bounds.height > 0 else { return }
            hasStarted = true
            // Avoid publishing observable tab changes during SwiftUI layout.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, self.tab.isBlank else { return }
                self.tab.load(self.url)
                self.attachWebView()
            }
        }
    }
}
