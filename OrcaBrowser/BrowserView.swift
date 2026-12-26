import OSLog
import SwiftUI

/// The one and only screen. The page fills the whole display, the bottom
/// bar floats on top of it, and the tab switcher and search overlay float
/// on top of both.
struct BrowserView: View {
    @State private var store: BrowserStore

    @State private var voiceQuery = VoiceQuery()
    @State private var barHeight: CGFloat = 0
    /// The top page's height while the split's divider is being dragged.
    @State private var draggedTopHeight: CGFloat?
    @State private var dragStartTopHeight: CGFloat = 0
    @State private var isDraggingDivider = false
    /// The room for pages (see `pagesArea`), for actions outside the page.
    @State private var lastArea = CGRect.zero
    /// The keyboard's frame on screen, while it's up.
    @State private var keyboardFrame: CGRect?
    /// Set when search was opened to fill the other half of the screen.
    @State private var searchOpensInSplit = false
    /// How far the slide between tabs has gone, from 0 to 1.
    @State private var slideProgress: CGFloat = 0
    @State private var isSliding = false
    // Search starts open only when there's no page to go back to (a blank tab).
    @State private var isSearching: Bool
    // Set when search was opened by tapping the address: the URL to show,
    // and the submitted text then replaces the current page.
    @State private var editingURL: URL?
    @State private var searchInitialText = ""
    @State private var searchInitialProviderID: String?
    @State private var searchIsIncognito = false
    @State private var searchOpenedFromGoogle = false
    @State private var replaceGoogleSearchOnSubmit = false
    @State private var isSwitching = false
    /// A new value for every time the switcher opens, so SwiftUI never reuses
    /// a switcher that was mid-exit (it would still think it was "leaving").
    @State private var switcherID = UUID()
    /// The switcher is animating away (a card was picked).
    @State private var isExitingSwitcher = false
    /// The tabs button was tapped during that exit: open it again afterwards.
    @State private var reopenAfterExit = false
    /// 0 = browser bar, 1 = switcher bar. Driven by the switcher's animation.
    @State private var barMix: Double = 0
    #if DEBUG
    @State private var debugStatsHome = CGRect.zero
    #endif
    @State private var switcherReloadTrigger = 0
    @State private var settingsPanel = SettingsPanelModel()
    @State private var isShowingHistory = false
    @State private var isShowingArchive = false
    /// Tabs were added while History was open; the switcher catches up when it closes.
    @State private var switcherNeedsReload = false
    /// What's typed into a page's text prompt.
    @State private var dialogText = ""
    @State private var shownDialog: ShownDialog?
    /// The last one is still going away. One asked for now would never show.
    @State private var isDialogClosing = false
    @State private var siteMenu: SiteMenuTarget?
    /// Face ID is being asked for, so the incognito toggle ignores more taps.
    @State private var isUnlockingIncognito = false
    /// Face ID passed and incognito tabs are waiting: continue or start over.
    @State private var isChoosingIncognito = false
    @State private var incognitoMessage: String?
    @State private var isConfirmingCloseIncognito = false
    /// The notes for a test build, shown the first time it opens and when its
    /// stamp is held.
    @State private var isShowingBuildNotes = BuildStamp.current?.hasUnseenNotes ?? false
    private let settings = AppSettings.shared
    private let tutorial = Tutorial.shared
    /// Height of the "Incognito" strip under the status bar.
    private static let incognitoBarHeight: CGFloat = 16
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let store = BrowserStore()
        _store = State(initialValue: store)
        _isSearching = State(initialValue: false)
        // Before the first frame, so a new install opens on the setup screen.
        Tutorial.shared.startIfNeeded()
        #if DEBUG
        Tutorial.shared.jumpForDebugging()
        // Simulator screenshots: `-debugSearchText "…"` opens search already typed into.
        if UserDefaults.standard.string(forKey: "debugSearchText") != nil {
            _isSearching = State(initialValue: true)
        }
        #endif
        _searchIsIncognito = State(initialValue: store.selectedTab?.isIncognito ?? false)
    }

    var body: some View {
        ZStack {
            page
                // The keyboard must not push the page or bar around.
                .ignoresSafeArea(.keyboard)

            if isSwitching {
                TabSwitcher(
                    store: store,
                    barHeight: barHeight,
                    barMix: $barMix,
                    reloadTrigger: switcherReloadTrigger,
                    onSelect: { tab in
                        // Undo may have replaced this (blank) card meanwhile.
                        guard let tab = store.tabs.first(where: { $0.id == tab.id }) ?? store.selectedTab else { return }
                        store.select(tab)
                        closeSwitcher()
                        // Opening the window's empty tab goes on to a new search.
                        if store.space == .incognito, tab.isBlank { openSearch() }
                    },
                    onClose: closeTab,
                    onSplit: { tab in
                        store.openSplit(with: tab)
                        closeSwitcher()
                    },
                    onEndSplit: { tab in
                        store.endSplit(keeping: tab)
                        switcherReloadTrigger += 1
                    },
                    onToggleIncognito: toggleIncognito,
                    onCloseIncognito: { isConfirmingCloseIncognito = true },
                    onLeaveStart: { isExitingSwitcher = true }
                )
                .ignoresSafeArea(.keyboard)
                .id(switcherID)
                // It animates its own entrance, so appear instantly; on the
                // way out, cross-fade from the card to the live page.
                .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }

            bars
                // Same rule as the page: the keyboard doesn't push the bar up.
                .ignoresSafeArea(.keyboard)
                #if DEBUG
                .onPreferenceChange(DebugStatsHomeKey.self) { debugStatsHome = $0 }
                #endif

            #if DEBUG
            DebugStatsTracker(home: debugStatsHome, mix: barMix)
            #endif

            if let tab = store.selectedTab, let peek = tab.peek, !isSwitching {
                LinkPreview(
                    url: peek.url,
                    previewTab: peek.tab,
                    bottomInset: barHeight,
                    animateEntrance: !tab.peekWasPresented,
                    onPresented: tab.markPeekPresented,
                    onOpenNewTab: {
                        if let page = takePeek(of: tab) { store.adoptPreview(page, inBackground: false) }
                    },
                    onOpenSplit: {
                        guard let page = takePeek(of: tab) else { return }
                        withAnimation(.easeOut(duration: 0.25)) { store.adoptPreviewInSplit(page) }
                    },
                    onOpenBackground: {
                        if let page = takePeek(of: tab) { store.adoptPreview(page, inBackground: true) }
                    },
                    onOpenLink: { link, inBackground in
                        if inBackground {
                            store.openInBackground(link)
                        } else {
                            store.open(SearchSubmission(text: link.absoluteString, url: link))
                        }
                    },
                    onOpen: { url in
                        tab.dismissPeek()
                        tab.load(url)
                    },
                    onDismiss: tab.dismissPeek
                )
                .id(peek.tab.id)
            }

            DailyLimitSync(store: store, settings: settings)

            // Opened from the switcher's gear, which stays usable below it.
            SettingsPanel(model: settingsPanel, settings: settings, bottomInset: barHeight)

            // Always in the view tree, just invisible when closed. A text
            // field that already exists can take the keyboard instantly;
            // one that has to be built first adds a noticeable delay.
            SearchOverlay(
                isPresented: isSearching,
                initialText: searchInitialText,
                selectInitialText: editingURL == nil,
                initialProviderID: searchInitialProviderID,
                // Both pages of a split are private, or neither is.
                showsIncognitoToggle: editingURL == nil && !searchOpensInSplit,
                isInIncognitoWindow: store.space == .incognito,
                isIncognito: $searchIsIncognito,
                pageSource: { await store.searchablePages(providers: AppSettings.shared.searchProviders) },
                isLoadingPages: store.isRestoringSession,
                onAppend: {
                    replaceGoogleSearchOnSubmit = searchOpenedFromGoogle
                },
                onSubmit: submitSearch,
                onOpenPage: { openPage($0) },
                pageMenu: pageMenu,
                onDismiss: closeSearch
            )

            tutorialCard

            if isShowingBuildNotes, let stamp = BuildStamp.current, let notes = stamp.notes {
                BuildNotesPeek(
                    stamp: stamp,
                    notes: notes,
                    bottomInset: barHeight,
                    onDismiss: {
                        stamp.markNotesSeen()
                        isShowingBuildNotes = false
                    }
                )
            }

            if tutorial.stage == .setup {
                SetupScreen(settings: settings, onFinish: finishSetup)
                    .transition(.opacity)
            }

            HoldMenuOverlay()

            if voiceQuery.isPresented {
                VoiceQueryOverlay(query: voiceQuery, onSearch: openVoiceQuery)
                    .transition(.opacity)
                    .zIndex(10)
            }

            // Hides the screen in the iOS app switcher, but only when what was
            // last on screen is private. Above everything, the voice query too.
            if scenePhase != .active, Self.coversAppSwitcher(
                selectedTabIsIncognito: store.selectedTab?.isIncognito == true,
                isSearching: isSearching,
                searchIsIncognito: searchIsIncognito
            ) {
                Color(.systemBackground).ignoresSafeArea()
                    .zIndex(11)
                Label("Orca", systemImage: "eye.slash.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.purple)
                    .zIndex(11)
            }
        }
        .coordinateSpace(name: "voiceQueryScreen")
        .onGeometryChange(for: CGSize.self) { $0.size } action: { voiceQuery.screenSize = $0 }
        .cancelsVoiceSearchWhenInterrupted(voiceQuery.speech)
        .keepsDictationWhenInterrupted(Dictation.shared)
        // What is typed in the search field is private too once its Incognito
        // switch is on, even before the tab exists.
        .onChange(of: isSearching, initial: true) { Dictation.shared.hidesFloatingButton = isSearching }
        .onChange(of: voiceQuery.isPrivate || (isSearching && searchIsIncognito), initial: true) { _, isPrivate in
            Dictation.shared.isPrivate = isPrivate
        }
        // Same rule as `BrowserStore.open`: a search opens privately in the
        // incognito window, or from an incognito tab.
        .onChange(of: store.space == .incognito || store.selectedTab?.isIncognito == true, initial: true) { _, isPrivate in
            voiceQuery.isPrivate = isPrivate
        }
        .onChange(of: voiceQuery.speech.state) {
            if voiceQuery.speech.state == .idle { voiceQuery.isPresented = false }
        }
        .alert("Voice search", isPresented: Binding(
            get: { voiceQuery.speech.errorMessage != nil },
            set: { if !$0 { voiceQuery.speech.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { voiceQuery.speech.errorMessage = nil }
        } message: {
            Text(voiceQuery.speech.errorMessage ?? "")
        }
        // Save when leaving the app: iOS may close it without further notice.
        .onChange(of: isShowingPrivately, initial: true) {
            ClipboardCache.shared.isPrivate = isShowingPrivately
        }
        .onChange(of: isSearching, initial: true) {
            InteractionBudget.shared.isSearching = isSearching
            ClipboardOverlay.shared.isSuppressed = isSearching
            store.updatePagesOnScreen(pagesAreShowing: pagesAreShowing)
        }
        .onChange(of: isSwitching) {
            InteractionBudget.shared.isSwitching = isSwitching
            store.updatePagesOnScreen(pagesAreShowing: pagesAreShowing)
            if !isSwitching { tutorial.did(.tabs) }
        }
        // Started again from Settings: back to a normal page to practise on.
        .onChange(of: tutorial.stage) {
            guard tutorial.stage == .setup else { return }
            if store.space == .incognito { toggleIncognito() }
            closeSwitcher()
        }
        .onChange(of: store.selectedTab?.peek == nil) { _, isClosed in
            if isClosed { tutorial.did(.links) }
        }
        .onChange(of: tabsOnScreen) { store.updatePagesOnScreen(pagesAreShowing: pagesAreShowing) }
        .onChange(of: scenePhase) {
            store.updatePagesOnScreen(pagesAreShowing: pagesAreShowing)
            // The switch can be decided while the app is still coming forward
            // from the picture in picture window; slide once it's on screen.
            startSlideIfVisible()
            InteractionBudget.shared.isForeground = scenePhase == .active
            if scenePhase == .active {
                Task {
                    try? await InteractionBudget.shared.waitForIdle()
                    guard !Task.isCancelled else { return }
                    archiveInactiveTabs()
                }
                // Opening the app with this tab's video in picture in picture
                // brings the video back into the page.
                for tab in store.visibleTabs {
                    tab.exitPictureInPicture()
                    // Its page may have been closed to free memory while away.
                    tab.reloadAfterCrashIfVisible()
                }
                ClipboardCache.shared.refresh()
                Translation.forgetChromeAvailability()
            } else {
                HoldMenu.shared.dismiss()
                // Already on the way out: by the time the app is in the
                // background its pages are hidden, and X plays its video again
                // when the page shows.
                for tab in store.visibleTabs { tab.pauseSiteVideos() }
                // The incognito window never survives leaving the app: coming
                // back shows the last normal tab, as if it had never existed.
                if scenePhase == .background { lockIncognito() }
                store.save()
                HistoryStore.flushIfNeeded()
                ClipboardHistory.shared.save()
            }
        }
        .onChange(of: store.slide) { startSlideIfVisible() }
        .onChange(of: settings.hidesOpenApp) { store.applyYouTubeSettings(settings) }
        .onChange(of: settings.showsHeaderTools) { store.applyYouTubeSettings(settings) }
        .onChange(of: settings.showsSponsorSkip) { store.applySponsorSetting() }
        .sheet(isPresented: Binding(
            get: { chaptersTab != nil },
            set: { if !$0 { chaptersTab?.isShowingChapters = false } }
        )) {
            if let tab = chaptersTab { ChaptersSheet(tab: tab) }
        }
        .onChange(of: settings.hideShorts) {
            store.applyShortsSetting(settings.hideShorts)
        }
        .onChange(of: settings.opensShortsAsVideos) {
            store.applyOpensShortsAsVideosSetting(settings.opensShortsAsVideos)
        }
        .onChange(of: settings.speedBumpsInPage) {
            store.applySpeedBumpSettings(settings.speedBumpsInPage)
        }
        .onChange(of: settings.blockRedditPrompt) {
            store.applyRedditPromptSetting(settings.blockRedditPrompt)
        }
        .onChange(of: settings.keepsXInBrowser) {
            store.applyKeepsXInBrowserSetting(settings.keepsXInBrowser)
        }
        .onChange(of: settings.blockAds) { ContentBlocker.shared.settingsChanged() }
        .onChange(of: settings.blockTrackers) { ContentBlocker.shared.settingsChanged() }
        .onChange(of: settings.blockCookieBanners) { ContentBlocker.shared.settingsChanged() }
        .onChange(of: settings.autoArchiveTabs) { archiveInactiveTabs() }
        .onChange(of: store.reopenedCount) { if isSwitching { switcherReloadTrigger += 1 } }
        .onChange(of: settings.autoArchiveDays) { archiveInactiveTabs() }
        .sheet(isPresented: $isShowingArchive, onDismiss: {
            switcherReloadTrigger += 1
        }) {
            ArchiveView(
                store: store,
                onOpen: {
                    isShowingArchive = false
                    closeSwitcher()
                },
                onDone: { isShowingArchive = false }
            )
        }
        .sheet(isPresented: $isChoosingIncognito) {
            IncognitoChoiceSheet(
                onContinue: {
                    isChoosingIncognito = false
                    unlockIncognito()
                },
                onStartFresh: {
                    isChoosingIncognito = false
                    store.startFreshIncognito()
                    incognitoSpaceChanged()
                }
            )
        }
        .alert("Incognito", isPresented: Binding(
            get: { incognitoMessage != nil },
            set: { if !$0 { incognitoMessage = nil } }
        )) {
            Button("OK", role: .cancel) { incognitoMessage = nil }
        } message: {
            Text(incognitoMessage ?? "")
        }
        .confirmationDialog(
            "Close all incognito tabs and forget what they stored?",
            isPresented: $isConfirmingCloseIncognito,
            titleVisibility: .visible
        ) {
            Button("Close All Incognito Tabs", role: .destructive) {
                store.closeIncognito()
                incognitoSpaceChanged()
            }
        }
        .sheet(item: $siteMenu) { target in
            SiteMenu(target: target, confirmsOpeningChrome: store.space == .incognito || target.tab.isIncognito)
        }
        .sheet(isPresented: $isShowingHistory, onDismiss: {
            if switcherNeedsReload {
                switcherNeedsReload = false
                switcherReloadTrigger += 1
            }
        }) {
            HistoryView(
                onOpen: { url in
                    isShowingHistory = false
                    Task {
                        store.open(SearchSubmission(text: url.absoluteString, url: url))
                        closeSwitcher()
                    }
                },
                onOpenInBackground: { url in
                    store.openInBackground(url)
                    switcherNeedsReload = true
                },
                onAdoptPeek: { tab, inBackground in
                    store.adoptPreview(tab, inBackground: inBackground)
                    if inBackground {
                        switcherNeedsReload = true
                    } else {
                        isShowingHistory = false
                        closeSwitcher()
                    }
                },
                onOpenPeekHere: { url in
                    isShowingHistory = false
                    store.selectedTab?.load(url)
                    closeSwitcher()
                },
                onDone: { isShowingHistory = false }
            )
        }
        .alert(
            dialogTitle,
            isPresented: Binding(
                get: { shownDialog != nil },
                set: {
                    guard !$0 else { return }
                    shownDialog?.answer(.cancel)
                    dismissShownDialog()
                }
            ),
            presenting: shownDialog
        ) { shown in
            dialogButtons(shown)
        } message: { shown in
            Text(shown.dialog.message)
        }
        .onChange(of: [dialogTab?.dialog?.id, shownDialog?.dialog.id, shownDialog?.tab.dialog?.id]) { updateShownDialog() }
        // Every so often, unload tabs that have sat unused for a while.
        .task {
            PerformanceTrace.signposter.emitEvent("Browser shell mounted")
            VoiceSearch.removeLeftoverRecordingsOnce()
            await store.restoreSession()
            if store.selectedTab?.isBlank == true, !isSearching, tutorial.stage == nil { openSearch() }
            if isSwitching { switcherReloadTrigger += 1 }
            #if DEBUG
            if UserDefaults.standard.string(forKey: "debugTutorial") == "switcher" { openSwitcher() }
            #endif
            ContentBlocker.shared.start()
            ClipboardOverlay.shared.install()
            DictationWindow.install()
            ClipboardCache.shared.refresh()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                try? await InteractionBudget.shared.waitForIdle()
                guard !Task.isCancelled else { return }
                if scenePhase == .active { archiveInactiveTabs() }
                store.enforceMemoryPolicy()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
            ClipboardCache.shared.pasteboardChanged()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { keyboardMoved($0) }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.easeOut(duration: 0.25)) { keyboardFrame = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            store.unloadBackgroundTabs()
        }
    }

    /// The current tab, the one beside it, and a held link's preview.
    private var tabsOnScreen: [Tab.ID?] {
        [store.selectedTabID, store.splitPartner?.id, store.selectedTab?.peek?.tab.id]
    }

    /// The app is open and search isn't covering the pages.
    private var pagesAreShowing: Bool { scenePhase == .active && !isSearching && !isSwitching }

    /// An Incognito tab or an Incognito search is what's on screen.
    private var isShowingPrivately: Bool {
        isSearching ? searchIsIncognito : store.selectedTab?.isIncognito == true
    }

    /// Whether the app switcher's picture of the screen is covered: an
    /// Incognito tab is current (even under a normal search, which only blurs
    /// it), or an Incognito search is being typed over a normal tab. The
    /// incognito window always has a current tab, and it is Incognito.
    static func coversAppSwitcher(selectedTabIsIncognito: Bool, isSearching: Bool, searchIsIncognito: Bool) -> Bool {
        selectedTabIsIncognito || (isSearching && searchIsIncognito)
    }

    private func archiveInactiveTabs() {
        let previousCount = store.archivedTabs.count
        store.archiveInactiveTabs()
        if isSwitching, store.archivedTabs.count != previousCount {
            switcherReloadTrigger += 1
        }
    }

    /// The tab with a YouTube video, for the sponsor skip button: the current
    /// one, or the page beside it.
    private var youTubeTab: Tab? { store.visibleTabs.first(where: { $0.playback.isAvailable && !$0.playback.isSite }) }

    private var chaptersTab: Tab? { store.visibleTabs.first(where: \.isShowingChapters) }

    /// The tab whose video the playback bar controls: the current one, or the
    /// page beside it, so the bar stays while you use the other page. Only
    /// videos whose kind of bar (YouTube or other sites) is turned on count.
    private var barTab: Tab? { store.visibleTabs.first(where: { settings.showsBar(for: $0.playback) }) }

    /// Room the playback bar takes above the bottom bar: none unless there's
    /// a video to control on screen.
    private var playbackBarHeight: CGFloat {
        guard let state = barTab?.playback else { return 0 }
        return PlaybackBar.height(for: state)
    }

    /// Seconds the skip button would jump past the sponsored segment
    /// playing now; nil when there's no such segment (or no button).
    private var sponsorSecondsLeft: Int? {
        guard settings.showsSponsorSkip, let playback = youTubeTab?.playback,
              let seconds = playback.sponsorSecondsLeft, seconds > 0 else { return nil }
        return seconds
    }

    /// Runs the slide between tabs, once the app is on screen to show it.
    private func startSlideIfVisible() {
        guard store.slide != nil, scenePhase == .active, !isSliding else { return }
        isSliding = true
        slideProgress = 0
        withAnimation(.easeOut(duration: 0.3)) {
            slideProgress = 1
        } completion: {
            store.slide = nil
            slideProgress = 0
            isSliding = false
        }
    }

    /// The new tab comes in from the right while the old one moves a little
    /// to the left, as when switching apps.
    private func slideOffset(for tab: Tab) -> CGFloat {
        guard let slide = store.slide else { return 0 }
        let width = UIScreen.main.bounds.width
        // Two pages sharing the screen move together.
        if store.sharesScreen(tab.id, with: slide.incoming) { return (1 - slideProgress) * width }
        if store.sharesScreen(tab.id, with: slide.outgoing) { return -slideProgress * width * 0.3 }
        return 0
    }

    // MARK: - Split screen

    /// The keyboard came up or changed height. Typing in the bottom page of a
    /// split moves that page above it (see `SplitLayout`).
    private func keyboardMoved(_ notification: Notification) {
        guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let isUp = frame.minY < UIScreen.main.bounds.maxY
        withAnimation(.easeOut(duration: 0.25)) { keyboardFrame = isUp ? frame : nil }
    }

    /// How a split's pages share `area` (in screen coordinates).
    private func splitLayout(_ split: TabSplit, in area: CGRect) -> SplitLayout {
        if let draggedTopHeight, split == store.visibleSplit {
            return SplitLayout(height: area.height, draggedTo: draggedTopHeight)
        }
        // The keyboard is for a page only when nothing is over the pages.
        let typing = split.bottom == store.selectedTabID && !isSearching && !isSwitching
            && store.selectedTab?.peek == nil
        let covered = typing ? keyboardFrame.map { max(0, area.maxY - $0.minY) } ?? 0 : 0
        return SplitLayout(height: area.height, topShare: split.topShare, covered: covered)
    }

    /// Where a tab's page goes: all of the area, or its part of a split. Tabs
    /// off screen keep their place too, so they needn't lay out again.
    private func pageFrame(of id: Tab.ID, in area: CGRect) -> CGRect {
        guard let split = store.split(of: id) else { return CGRect(origin: .zero, size: area.size) }
        let layout = splitLayout(split, in: area)
        let part = split.top == id ? layout.top : layout.bottom
        return CGRect(x: 0, y: part.y, width: area.width, height: part.height)
    }

    private func dividerDragged(_ value: DragGesture.Value, in area: CGRect) {
        guard let split = store.visibleSplit, !HoldMenu.shared.ownsTouch else { return }
        if !isDraggingDivider {
            isDraggingDivider = true
            dragStartTopHeight = splitLayout(split, in: area).topHeight
            // Dragging uses all the room there is, so the keyboard makes way.
            if keyboardFrame != nil { store.selectedTab?.webView?.endEditing(true) }
        }
        let before = draggedTopHeight.map { SplitLayout.release(topHeight: $0, in: area.height) }
        let top = dragStartTopHeight + value.translation.height
        draggedTopHeight = top
        // A tick where letting go starts to mean something else.
        let after = SplitLayout.release(topHeight: top, in: area.height)
        if let before, before.kind != after.kind {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.6)
        }
    }

    private func dividerReleased(_ value: DragGesture.Value, in area: CGRect) {
        guard isDraggingDivider, let split = store.visibleSplit else { return }
        isDraggingDivider = false
        let top = dragStartTopHeight + value.translation.height
        switch SplitLayout.release(topHeight: top, in: area.height) {
        case .resize(let share):
            withAnimation(.spring(duration: 0.25, bounce: 0)) {
                store.resizeSplit(topShare: share)
                draggedTopHeight = nil
            }
        case .closeTop: endSplit(keeping: split.bottom, draggingTo: 0)
        case .closeBottom: endSplit(keeping: split.top, draggingTo: area.height)
        }
    }

    /// Does nothing after a drag that ended as it should.
    private func dividerCancelled() {
        guard isDraggingDivider else { return }
        isDraggingDivider = false
        withAnimation(.spring(duration: 0.25, bounce: 0)) { draggedTopHeight = nil }
    }

    /// Slides the divider off the side that's closing, then shows one page.
    private func endSplit(keeping id: Tab.ID, draggingTo topHeight: CGFloat) {
        guard let kept = store.tabs.first(where: { $0.id == id }) else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            draggedTopHeight = topHeight
        } completion: {
            store.endSplit(keeping: kept)
            draggedTopHeight = nil
        }
    }

    /// Ends the split from a menu: the current page takes the screen.
    private func endSplit(in area: CGRect) {
        guard let split = store.visibleSplit else { return }
        draggedTopHeight = splitLayout(split, in: area).topHeight
        endSplit(keeping: store.selectedTabID, draggingTo: split.top == store.selectedTabID ? area.height : 0)
    }

    private func swapSplit() {
        withAnimation(.spring(duration: 0.35, bounce: 0)) { store.swapSplit() }
    }

    /// Closes one page of the split for good: the divider slides over it,
    /// then the other page has the screen. Undo, in the tab switcher,
    /// brings it back into the split.
    private func closeSplitPage(_ id: Tab.ID, in area: CGRect) {
        guard let split = store.visibleSplit, split.contains(id),
              let closing = store.tabs.first(where: { $0.id == id }) else { return }
        draggedTopHeight = splitLayout(split, in: area).topHeight
        withAnimation(.easeOut(duration: 0.2)) {
            draggedTopHeight = id == split.top ? 0 : area.height
        } completion: {
            store.close(closing)
            draggedTopHeight = nil
        }
    }

    /// A held link's page, which takes over the tab's search text.
    private func takePeek(of tab: Tab) -> Tab? {
        guard let page = tab.takePeek() else { return nil }
        if page.searchText.isEmpty {
            page.searchText = tab.searchText
            page.searchProviderID = tab.searchProviderID
        }
        return page
    }

    /// What holding the tabs button offers.
    private var tabsMenu: [HoldMenuItem] {
        if store.visibleSplit != nil { return splitMenu }
        guard let tab = store.selectedTab, !tab.isBlank else { return [] }
        var items: [HoldMenuItem] = []
        if let other = store.splitCandidate {
            items.append(HoldMenuItem(title: "Split with \(other.displayName)", icon: "rectangle.split.1x2") {
                withAnimation(.easeOut(duration: 0.25)) { store.openSplit(with: other) }
            })
        }
        items.append(HoldMenuItem(title: "New Tab in Split", icon: "plus.rectangle") { openSearch(inSplit: true) })
        return items
    }

    /// The same from the tabs button and the divider.
    private var splitMenu: [HoldMenuItem] {
        [
            HoldMenuItem(title: "Swap Pages", icon: "arrow.up.arrow.down", action: swapSplit),
            HoldMenuItem(title: "End Split", icon: "rectangle") { endSplit(in: lastArea) }
        ]
    }

    /// The divider's menu also closes either page, each at its own end.
    private var dividerMenu: [HoldMenuItem] {
        guard let split = store.visibleSplit else { return splitMenu }
        return [
            HoldMenuItem(title: "Close Top Tab", icon: "xmark", isDestructive: true) {
                closeSplitPage(split.top, in: lastArea)
            }
        ] + splitMenu + [
            HoldMenuItem(title: "Close Bottom Tab", icon: "xmark", isDestructive: true) {
                closeSplitPage(split.bottom, in: lastArea)
            }
        ]
    }

    /// The divider, the outline of the page the bar is about, and the pages
    /// that can't show themselves yet.
    @ViewBuilder
    private func splitOverlays(_ split: TabSplit, in area: CGRect) -> some View {
        let layout = splitLayout(split, in: area)
        let focused = pageFrame(of: store.selectedTabID, in: area)
        let offset = store.selectedTab.map(slideOffset) ?? 0
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(.tint, lineWidth: 2)
            .frame(width: focused.width, height: focused.height)
            .position(x: focused.midX + offset, y: focused.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        SplitDivider(
            isDragging: isDraggingDivider,
            menuItems: { dividerMenu },
            onDrag: { dividerDragged($0, in: area) },
            onDragEnd: { dividerReleased($0, in: area) },
            onDragCancel: dividerCancelled
        )
        .frame(width: area.width, height: SplitLayout.dividerHeight)
        .position(x: area.width / 2 + offset, y: layout.dividerCenter)
    }

    /// Every tab's web view, then error/start states. (The bars sit above.)
    private var page: some View {
        let isIncognito = store.selectedTab?.isIncognito == true
        let inWindow = store.space == .incognito
        return GeometryReader { geometry in
            pages(in: pagesArea(geometry))
        }
        // The page shrinks a little to leave room for the strip.
        .padding(.top, isIncognito ? Self.incognitoBarHeight : 0)
        .overlay(alignment: .top) {
            if isIncognito {
                Text(inWindow ? "Incognito Window" : "Incognito")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.incognitoBarHeight)
                    .background(Color(.systemBackground).ignoresSafeArea(edges: .top))
                    .allowsHitTesting(false)
                    .accessibilityLabel(inWindow ? "Incognito window" : "Incognito tab")
            }
        }
    }

    /// The room for pages, in screen coordinates: between the status bar and
    /// the floating bar (and the playback bar above it), so nothing on a page
    /// (header buttons, the end of an inner scrolling panel like comments) is
    /// hidden behind them.
    private func pagesArea(_ geometry: GeometryProxy) -> CGRect {
        var area = geometry.frame(in: .global)
        area.size.height = max(0, area.height - barHeight - playbackBarHeight)
        return area
    }

    private func pages(in area: CGRect) -> some View {
        ZStack(alignment: .bottom) {
            // All tabs stay mounted; only the selected one, and the one
            // sharing a split with it, are visible.
            ForEach(store.tabs.filter(\.isLoaded)) { tab in
                let frame = pageFrame(of: tab.id, in: area)
                WebViewHost(
                    webView: tab.webView!,
                    isActive: store.sharesScreen(tab.id, with: store.selectedTabID),
                    keepsVisible: store.slide.map { store.sharesScreen(tab.id, with: $0.outgoing) } ?? false,
                    onPreviewLink: { url in
                        store.focusSplitPage(tab)
                        guard tab.id == store.selectedTabID else { return }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        tab.openPeek(url)
                    },
                    onVisible: {
                        tab.finishRestoringIfVisible()
                        tab.reloadAfterCrashIfVisible()
                    },
                    onTouch: { _ in store.focusSplitPage(tab) },
                    onResize: { tab.pageScrolled() }
                )
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX + slideOffset(for: tab), y: frame.midY)
                .zIndex(store.slide.map { store.sharesScreen(tab.id, with: $0.incoming) } == true ? 1 : 0)
            }

            if let partner = store.splitPartner {
                pageStandIn(partner, in: pageFrame(of: partner.id, in: area))
            }

            // Before the bars, so it slides in from under them.
            ZStack {
                if let tab = youTubeTab, let seconds = sponsorSecondsLeft {
                    SponsorSkipButton(seconds: seconds) { tab.send(.skipSponsor) }
                        .transition(.move(edge: .bottom))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.bottom, barHeight + playbackBarHeight)
            .animation(.easeOut(duration: 0.25), value: sponsorSecondsLeft != nil)

            if let tab = barTab {
                PlaybackBar(tab: tab)
                    .padding(.bottom, barHeight)
            }

            if let tab = store.selectedTab {
                let frame = pageFrame(of: tab.id, in: area)
                pageStandIn(tab, in: frame)

                // Not in the incognito window: it would hand the page's
                // address to Chrome without asking.
                if tab.isForeignLanguage, !isSwitching, store.space == .normal, let url = tab.url,
                   Translation.canOpenInChrome(url) {
                    Button { Translation.openInChrome(url) } label: {
                        Image(systemName: "translate")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .background(.regularMaterial, in: Circle())
                            .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Translate in Chrome")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12)
                    .padding(.bottom, barHeight + playbackBarHeight + area.height - frame.maxY + 12)
                }

                if settings.showsArchiveButton, tab.isArticle, !isSwitching, let url = tab.url,
                   let archived = ArchivePage.url(for: url) {
                    Button { tab.load(archived) } label: {
                        Image(systemName: "building.columns")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .background(.regularMaterial, in: Circle())
                            .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open in archive.ph")
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 12)
                    .padding(.bottom, barHeight + playbackBarHeight + area.height - frame.maxY + 12)
                }
            }

            if let split = store.visibleSplit { splitOverlays(split, in: area) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .coordinateSpace(name: "splitPages")
        .onChange(of: area, initial: true) { lastArea = area }
    }

    /// What covers a tab's page while it has nothing to show.
    private func pageStandIn(_ tab: Tab, in frame: CGRect) -> some View {
        ZStack {
            // A tab that was unloaded takes a moment to come back; show its
            // card picture meanwhile instead of a white page.
            if tab.isRestoring, let image = tab.snapshot {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: frame.width, height: frame.height, alignment: .top)
                    .clipped()
                    .allowsHitTesting(false)
                    // The card is already visible during the switcher exit.
                    // Show this same picture at full opacity on handoff.
                    .transition(.identity)
            }
            // Stop these above the bar so its buttons stay usable.
            if store.isRestoringSession && tab.isBlank {
                Text("Restoring tabs…")
                    .foregroundStyle(.secondary)
            } else if tab.isBlank {
                StartView()
            } else if let error = tab.loadError {
                ErrorView(error: error, retry: tab.retryFailedLoad) { url in
                    store.open(SearchSubmission(text: "", url: url))
                }
            }
        }
        .frame(width: frame.width, height: frame.height)
        .position(x: frame.midX + slideOffset(for: tab), y: frame.midY)
    }

    /// Both bottom bars, stacked above the page and the switcher, fading
    /// into one another as the switcher opens and closes.
    private var bars: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                if let tab = store.selectedTab {
                    BottomBar(
                        tab: tab,
                        tabCount: store.tabs.count,
                        plusButtonWidth: geometry.size.width * 0.19,
                        onNewTab: { openSearch() },
                        voiceQuery: voiceQuery,
                        onEditAddress: { openSearch(editing: store.selectedTab?.url) },
                        onSiteMenu: {
                            // Only web pages have a site to configure.
                            guard let site = ContentBlocker.site(for: tab.url) else { return }
                            siteMenu = SiteMenuTarget(tab: tab, site: site)
                        },
                        onShowTabs: openSwitcher,
                        tabsMenu: { tabsMenu },
                        onShowBuildNotes: { isShowingBuildNotes = true },
                        onNetworkSignIn: { store.open(SearchSubmission(text: "", url: NetworkStatus.signInURL)) },
                        onVoiceSearch: openVoiceQuery
                    )
                    // Put the address strip just above the physical bottom edge.
                    .padding(.bottom, -max(0, geometry.safeAreaInsets.bottom - 3))
                    // Report the bar's height so the page can make room.
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
                    .opacity(1 - barMix)
                    .allowsHitTesting(!isSwitching || isExitingSwitcher)
                }

                if isSwitching {
                    SwitcherBar(
                        height: barHeight,
                        plusButtonWidth: geometry.size.width * 0.19,
                        onNewTab: { openSearch() },
                        voiceQuery: voiceQuery,
                        onVoiceSearch: openVoiceQuery,
                        isInIncognitoWindow: store.space == .incognito,
                        onToggleIncognito: {
                            closeSettings()
                            toggleIncognito()
                        },
                        onArchive: {
                            closeSettings()
                            isShowingArchive = true
                        },
                        onHistory: {
                            closeSettings()
                            isShowingHistory = true
                        },
                        settingsPanel: settingsPanel
                    )
                    // Its list of settings pages opens over the Undo button.
                    .zIndex(1)
                    // `barHeight` was measured after the browser bar's negative
                    // bottom padding, so this lands the button row exactly
                    // where the browser bar's is. No padding of its own.
                    .opacity(barMix)
                    .allowsHitTesting(barMix > 0.5)

                    Group {
                        if store.space == .normal, !store.recentlyClosed.isEmpty {
                            UndoCloseButton(action: undoClose)
                                .padding(.bottom, barHeight + 8)
                                .transition(.scale(scale: 0.8).combined(with: .opacity))
                        }
                    }
                    .animation(.spring(duration: 0.3), value: store.recentlyClosed.isEmpty)
                    .opacity(barMix)
                    .allowsHitTesting(barMix > 0.5)
                }
            }
            // Anchor both bars to the bottom of the available screen.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

    private func openVoiceQuery(_ url: URL) {
        tutorial.did(.voice)
        Task {
            if url.scheme == "com.openai.chat" {
                let opened = await ChatGPTLink.open(url) { link, appOnly in
                    await UIApplication.shared.open(link, options: appOnly ? [.universalLinksOnly: true] : [:])
                }
                if !opened {
                    voiceQuery.speech.errorMessage = "Couldn't open the ChatGPT app. Make sure ChatGPT is installed."
                }
                return
            }
            closeSearch()
            store.open(url.absoluteString)
            closeSwitcher()
        }
    }

    // MARK: - Tutorial

    /// Above the bar on a page. Search and the switcher use the bottom of the
    /// screen themselves, so there it goes at the top.
    @ViewBuilder
    private var tutorialCard: some View {
        let place: TutorialCard.Place = isSearching ? .search : isSwitching ? .switcher : .page
        let isCovered = store.selectedTab?.peek != nil || settingsPanel.isOpen || voiceQuery.isPresented
        ZStack {
            if !isCovered, TutorialCard.shows(tutorial.stage, in: place) {
                TutorialCard(tutorial: tutorial, place: place, isBlank: store.selectedTab?.isBlank ?? true)
                    .padding(.bottom, barHeight + playbackBarHeight + 8)
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: place == .page ? .bottom : .top)
                    .id(place)
                    .transition(.opacity.combined(with: .offset(y: place == .page ? 12 : -12)))
            }
        }
        .ignoresSafeArea(.keyboard)
        .animation(.snappy(duration: 0.25), value: tutorial.stage)
        .animation(.snappy(duration: 0.25), value: place)
        .animation(.snappy(duration: 0.25), value: isCovered)
    }

    private func finishSetup(showingSteps: Bool) {
        withAnimation(.easeOut(duration: 0.25)) { tutorial.finishSetup(showingSteps: showingSteps) }
        // What opening the app on an empty tab does otherwise.
        if !showingSteps, store.selectedTab?.isBlank == true { openSearch() }
    }

    // MARK: - Page dialogs

    /// The tab whose page is waiting on a dialog: the held link's page if it
    /// asked, else the current page, else the one beside it.
    private var dialogTab: Tab? {
        guard let tab = store.selectedTab else { return nil }
        if let peekTab = tab.peek?.tab, peekTab.dialog != nil { return peekTab }
        if tab.dialog == nil, let partner = store.splitPartner, partner.dialog != nil { return partner }
        return tab
    }

    /// The dialog on screen and the page that asked. With two pages showing,
    /// the other one can ask meanwhile; it waits its turn, and an answer only
    /// ever goes to the page it was meant for.
    private struct ShownDialog {
        let tab: Tab
        let dialog: PageDialog

        var isWaiting: Bool { tab.dialog?.id == dialog.id }

        func answer(_ response: PageDialog.Response) {
            if isWaiting { tab.answerDialog(response) }
        }
    }

    private func updateShownDialog() {
        if let shownDialog {
            if !shownDialog.isWaiting { dismissShownDialog() }
        } else if !isDialogClosing, let tab = dialogTab, let dialog = tab.dialog {
            if case .prompt(let defaultText) = dialog.kind { dialogText = defaultText }
            shownDialog = ShownDialog(tab: tab, dialog: dialog)
        }
    }

    private func dismissShownDialog() {
        guard shownDialog != nil else { return }
        shownDialog = nil
        isDialogClosing = true
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            isDialogClosing = false
            updateShownDialog()
        }
    }

    private var dialogTitle: String {
        guard let dialog = shownDialog?.dialog else { return "" }
        return dialog.site.map { "\($0) says" } ?? "This page says"
    }

    @ViewBuilder
    private func dialogButtons(_ shown: ShownDialog) -> some View {
        let dialog = shown.dialog
        switch dialog.kind {
        case .alert:
            Button("OK") { shown.answer(.ok(text: nil)) }
        case .confirm:
            Button("Cancel", role: .cancel) { shown.answer(.cancel) }
            Button("OK") { shown.answer(.ok(text: nil)) }
        case .prompt:
            TextField("", text: $dialogText)
            Button("Cancel", role: .cancel) { shown.answer(.cancel) }
            Button("OK") { shown.answer(.ok(text: dialogText)) }
        case .openApp:
            Button("Cancel", role: .cancel) { shown.answer(.cancel) }
            Button("Open") { shown.answer(.ok(text: nil)) }
        }
        if dialog.isFromPage, let site = dialog.site {
            Button("Block Dialogs from This Site", role: .destructive) {
                if let rules = shown.tab.privateRules {
                    rules.setAllowsDialogs(false, on: site)
                } else {
                    PageDialogPermissions.shared.setAllowed(false, on: site)
                }
                shown.answer(.cancel)
            }
        }
    }

    // MARK: - Actions

    /// New tabs start with the previous search or entry selected.
    private func openSearch(editing url: URL? = nil, inSplit: Bool = false) {
        closeSettings()
        InteractionBudget.shared.interacted()
        searchOpensInSplit = inSplit
        editingURL = url
        searchInitialProviderID = url == nil ? store.selectedTab?.searchProviderID : nil
        searchIsIncognito = store.selectedTab?.isIncognito ?? false
        searchOpenedFromGoogle = url == nil && !inSplit
            && Destination.searchQuery(from: store.selectedTab?.url) != nil
        replaceGoogleSearchOnSubmit = false
        searchInitialText = url?.absoluteString
            ?? store.selectedTab?.searchText
            ?? ""
        withAnimation(.easeOut(duration: 0.2)) { isSearching = true }
    }

    private func submitSearch(_ submission: SearchSubmission) {
        submitSearch(submission, inSplit: searchOpensInSplit)
    }

    private func submitSearch(_ submission: SearchSubmission, inSplit: Bool) {
        let isIncognito = searchIsIncognito
        let replacing = !inSplit && (editingURL != nil || (replaceGoogleSearchOnSubmit
            && store.selectedTab?.isIncognito == isIncognito))
        let splitsWith = inSplit ? store.selectedTab : nil
        closeSearch()
        tutorial.did(.search)
        Task {
            if replacing, let tab = store.selectedTab,
               let url = submission.resolvedURL {
                tab.load(url, input: submission.text, providerID: submission.providerID)
            } else {
                store.open(submission, isIncognito: isIncognito)
                if let splitsWith { store.pairWithCurrent(splitsWith) }
            }
            closeSwitcher()
        }
    }

    /// One of your pages was picked in search. An open tab is switched to
    /// and a closed one reopened, each as it was; a History page opens like
    /// a typed address. Opened beside the current page, each goes there.
    private func openPage(_ match: PageSearch.Match, inSplit: Bool = false) {
        let inSplit = inSplit || searchOpensInSplit
        let splitsWith = inSplit ? store.selectedTab : nil
        switch match.source {
        case .open:
            guard let tab = store.tabs.first(where: { $0.id == match.tabID }) else { break }
            closeSearch()
            if let splitsWith, store.canSplit(with: tab), splitsWith.id == store.selectedTab?.id {
                store.openSplit(with: tab)
            } else {
                store.select(tab)
            }
            closeSwitcher()
            return
        case .closed:
            guard let entry = store.archivedTabs.first(where: { $0.id == match.tabID }) else { break }
            closeSearch()
            try? store.restoreArchived(entry, inBackground: false)
            // It can be back even after an error, when only the archive's own
            // list couldn't be saved.
            if store.selectedTab?.id == entry.id {
                if let splitsWith { store.pairWithCurrent(splitsWith) }
                closeSwitcher()
                return
            }
            // Its saved files are gone: open the address instead.
        case .history:
            break
        }
        // Gone meanwhile, or from History.
        submitSearch(SearchSubmission(text: match.url.absoluteString, url: match.url), inSplit: inSplit)
    }

    /// What holding one of your pages in search offers.
    private func pageMenu(for match: PageSearch.Match, onChange: @escaping () -> Void) -> [HoldMenuItem] {
        var items: [HoldMenuItem] = []
        if !searchOpensInSplit, canOpenInSplit(match) {
            items.append(HoldMenuItem(title: PeekAction.split.title, icon: PeekAction.split.icon) { openPage(match, inSplit: true) })
        }
        items.append(HoldMenuItem(title: PeekAction.copyLink.title, icon: PeekAction.copyLink.icon) {
            ClipboardCache.shared.copy(match.url)
        })
        switch match.source {
        case .open:
            items.append(HoldMenuItem(title: "Close Tab", icon: "xmark", isDestructive: true) {
                guard let tab = store.tabs.first(where: { $0.id == match.tabID }) else { return onChange() }
                store.close(tab)
                // Search may be open over the switcher, which shows a copy.
                if isSwitching { switcherReloadTrigger += 1 }
                onChange()
            })
        case .closed:
            items.append(HoldMenuItem(title: "Remove from Archive", icon: "trash", isDestructive: true) {
                // Closed more than once, it still shows as one row: remove them all.
                let page = PageSearch.dedupeKey(for: match.url)
                for entry in store.archivedTabs where entry.tab.url.map(PageSearch.dedupeKey) == page {
                    try? store.deleteArchived(entry)
                }
                onChange()
            })
        case .history:
            items.append(HoldMenuItem(title: "Remove from History", icon: "trash", isDestructive: true) {
                HistoryStore.shared.hidePage(at: match.url)
                onChange()
            })
        }
        return items
    }

    /// Beside a page, and never a private page beside a normal one.
    private func canOpenInSplit(_ match: PageSearch.Match) -> Bool {
        guard let current = store.selectedTab, !current.isBlank, current.isIncognito == searchIsIncognito else { return false }
        guard match.source == .open else { return true }
        return store.tabs.first { $0.id == match.tabID }.map(store.canSplit) ?? false
    }

    private func closeSearch() {
        replaceGoogleSearchOnSubmit = false
        withAnimation(.easeOut(duration: 0.2)) { isSearching = false }
    }

    private func openSwitcher() {
        // Tapped while the switcher is flying away: reopen once it's gone.
        if isExitingSwitcher {
            reopenAfterExit = true
            return
        }
        guard !isSwitching else { return }
        PerformanceTrace.signposter.emitEvent("Switcher requested")
        InteractionBudget.shared.interacted()
        switcherID = UUID()
        isSwitching = true
    }

    private func closeSettings() {
        guard settingsPanel.isOpen else { return }
        withAnimation(SettingsPanel.motion(opening: false)) { settingsPanel.close() }
    }

    private func closeSwitcher() {
        closeSettings()
        withAnimation(.easeOut(duration: 0.15)) {
            isSwitching = false
            barMix = 0
        }
        isExitingSwitcher = false
        if reopenAfterExit {
            reopenAfterExit = false
            openSwitcher()
        }
    }

    // MARK: - The incognito window

    /// Flips between the normal tabs and the incognito window. Going in asks
    /// for Face ID if tabs are waiting there.
    private func toggleIncognito() {
        if store.space == .incognito {
            store.leaveIncognito()
            incognitoSpaceChanged()
            return
        }
        guard !isUnlockingIncognito else { return }
        switch store.enterIncognito() {
        case .entered: incognitoSpaceChanged()
        case .needsChoice: isChoosingIncognito = true
        }
    }

    /// Continue was chosen: Face ID first, then the tabs.
    private func unlockIncognito() {
        guard !isUnlockingIncognito else { return }
        isUnlockingIncognito = true
        Task {
            let result = await store.continueIncognito(using: FaceIDAuthenticator())
            isUnlockingIncognito = false
            switch result {
            case .entered: incognitoSpaceChanged()
            case .denied(let message): incognitoMessage = message
            }
        }
    }

    /// Leaving the app locks the window and shows the normal tabs again.
    private func lockIncognito() {
        guard store.space == .incognito else { return }
        store.leaveIncognito()
        // Nothing about the locked window stays on screen.
        isChoosingIncognito = false
        isConfirmingCloseIncognito = false
        siteMenu = nil
        if isSearching { closeSearch() }
        incognitoSpaceChanged()
    }

    /// The tabs shown are now the other space's.
    private func incognitoSpaceChanged() {
        searchIsIncognito = store.selectedTab?.isIncognito ?? false
        if isSwitching { switcherReloadTrigger += 1 }
    }

    /// The switcher shows a copy of the tabs; have it pick up the one back.
    private func undoClose() {
        store.undoClose {
            if isSwitching { switcherReloadTrigger += 1 }
        }
    }

    private func closeTab(_ tab: Tab) {
        // The switcher owns the close/reflow animation for both its local
        // card list and the store; avoid a second, longer nested spring.
        let wasInWindow = store.space == .incognito
        let replacedWithBlank = store.closeCard(of: tab)
        // Closing the window's last tab closed the window.
        if wasInWindow, store.space == .normal {
            incognitoSpaceChanged()
            return
        }
        // Closed the very last tab: go back to the "start fresh" state,
        // unless Undo can bring it back. Then the switcher stays, with its
        // Undo button, showing the new blank tab.
        if replacedWithBlank, store.space == .normal, !store.recentlyClosed.isEmpty {
            switcherReloadTrigger += 1
        } else if replacedWithBlank {
            closeSwitcher()
            openSearch()
        }
    }
}

#Preview {
    BrowserView()
}

/// Sends the Instagram and X limits and counts to open pages when they
/// change. A view of its own, so each reel or post counted updates only this,
/// not the browser.
private struct DailyLimitSync: View {
    let store: BrowserStore
    let settings: AppSettings

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            // The Incognito version changes whenever either version does.
            .onChange(of: InstagramLimits.pageSettings(settings, budget: DailyBudget.reels, isPrivate: true)) {
                store.applyInstagramSettings(settings)
            }
            .onChange(of: XPostLimit.pageSettings(settings, budget: DailyBudget.xPosts, isPrivate: true)) {
                store.applyXPostLimit(settings)
            }
    }
}
