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
    /// How far the floating window has been dragged from its corner.
    @State private var floatDrag = CGSize.zero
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
    @State private var isShowingSettings = false
    @State private var isShowingHistory = false
    @State private var isShowingArchive = false
    /// Tabs were added while History was open; the switcher catches up when it closes.
    @State private var switcherNeedsReload = false
    /// What's typed into a page's text prompt.
    @State private var dialogText = ""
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
    /// Height of the "Incognito" strip under the status bar.
    private static let incognitoBarHeight: CGFloat = 16
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let store = BrowserStore()
        _store = State(initialValue: store)
        _isSearching = State(initialValue: false)
        #if DEBUG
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
                    onFloat: { tab in
                        closeSwitcher()
                        withAnimation(.easeOut(duration: 0.25)) { store.startFloating(tab) }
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
                    onOpenFloating: {
                        guard let page = takePeek(of: tab) else { return }
                        withAnimation(.easeOut(duration: 0.25)) { store.adoptPreviewFloating(page) }
                    },
                    onOpenBackground: {
                        if let page = takePeek(of: tab) { store.adoptPreview(page, inBackground: true) }
                    },
                    onOpen: { url in
                        tab.dismissPeek()
                        tab.load(url)
                    },
                    onDismiss: tab.dismissPeek
                )
                .id(peek.tab.id)
            }

            // Always in the view tree, just invisible when closed. A text
            // field that already exists can take the keyboard instantly;
            // one that has to be built first adds a noticeable delay.
            SearchOverlay(
                isPresented: isSearching,
                initialText: searchInitialText,
                selectInitialText: editingURL == nil,
                initialProviderID: searchInitialProviderID,
                showsIncognitoToggle: editingURL == nil,
                isInIncognitoWindow: store.space == .incognito,
                isIncognito: $searchIsIncognito,
                onAppend: {
                    replaceGoogleSearchOnSubmit = searchOpenedFromGoogle
                },
                onSubmit: { submission in
                    let isIncognito = searchIsIncognito
                    let replacing = editingURL != nil || (replaceGoogleSearchOnSubmit
                        && store.selectedTab?.isIncognito == isIncognito)
                    let splitsWith = searchOpensInSplit ? store.selectedTab : nil
                    closeSearch()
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
                },
                onDismiss: closeSearch
            )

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

            HoldMenuOverlay()

            // Hides the screen in the iOS app switcher, but only when what was
            // last on screen is private.
            if scenePhase != .active, store.tabsInSight.contains(where: \.isIncognito) {
                Color(.systemBackground).ignoresSafeArea()
                Label("Orca", systemImage: "eye.slash.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.purple)
            }

            if voiceQuery.isPresented {
                VoiceQueryOverlay(query: voiceQuery, onSearch: openVoiceQuery)
                    .transition(.opacity)
                    .zIndex(10)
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
                for tab in store.tabsInSight {
                    tab.exitPictureInPicture()
                    // Its page may have been closed to free memory while away.
                    tab.reloadAfterCrashIfVisible()
                }
                ClipboardCache.shared.refresh()
                Translation.forgetChromeAvailability()
            } else {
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
        .onChange(of: InstagramLimits.pageSettings(settings, budget: ReelBudget.shared)) { _, new in
            store.applyInstagramSettings(new)
        }
        .onChange(of: settings.blockRedditPrompt) {
            store.applyRedditPromptSetting(settings.blockRedditPrompt)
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
                        store.open(url.absoluteString)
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
                get: { dialogTab?.dialog != nil },
                set: { if !$0 { dialogTab?.answerDialog(.cancel) } }
            ),
            presenting: dialogTab?.dialog
        ) { dialog in
            dialogButtons(dialog)
        } message: { dialog in
            Text(dialog.message)
        }
        .onChange(of: dialogTab?.dialog?.id) {
            if case .prompt(let defaultText) = dialogTab?.dialog?.kind { dialogText = defaultText }
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsView(settings: settings, onDone: { isShowingSettings = false })
        }
        // Every so often, unload tabs that have sat unused for a while.
        .task {
            PerformanceTrace.signposter.emitEvent("Browser shell mounted")
            VoiceSearch.removeLeftoverRecordingsOnce()
            await store.restoreSession()
            if store.selectedTab?.isBlank == true, !isSearching { openSearch() }
            if isSwitching { switcherReloadTrigger += 1 }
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

    /// The current tab, the one beside it, the floating one, and a held link's
    /// preview.
    private var tabsOnScreen: [Tab.ID?] {
        [store.selectedTabID, store.splitPartner?.id, store.floatingTab?.id, store.selectedTab?.peek?.tab.id]
    }

    /// The app is open and search isn't covering the pages.
    private var pagesAreShowing: Bool { scenePhase == .active && !isSearching && !isSwitching }

    /// An Incognito tab or an Incognito search is what's on screen.
    private var isShowingPrivately: Bool {
        isSearching ? searchIsIncognito : store.tabsInSight.contains(where: \.isIncognito)
    }

    private func archiveInactiveTabs() {
        let previousCount = store.archivedTabs.count
        store.archiveInactiveTabs()
        if isSwitching, store.archivedTabs.count != previousCount {
            switcherReloadTrigger += 1
        }
    }

    /// The tab whose video the playback bar controls: the current one, or the
    /// page beside or floating over it, so the bar stays while you use another.
    private var playbackTab: Tab? { store.tabsInSight.first(where: \.playback.isAvailable) }

    private var chaptersTab: Tab? { store.tabsInSight.first(where: \.isShowingChapters) }

    /// Room the playback bar takes above the bottom bar: none unless there's
    /// a watch page on screen.
    private var playbackBarHeight: CGFloat {
        settings.showsPlaybackBar && playbackTab != nil ? PlaybackBar.height : 0
    }

    /// Seconds the skip button would jump past the sponsored segment
    /// playing now; nil when there's no such segment (or no button).
    private var sponsorSecondsLeft: Int? {
        guard settings.showsSponsorSkip, let playback = playbackTab?.playback,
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
        items.append(HoldMenuItem(title: "Float This Page", icon: "pip") {
            var openedBlank = false
            withAnimation(.spring(duration: 0.35, bounce: 0)) { openedBlank = store.floatCurrent() }
            if openedBlank { openSearch() }
        })
        return items
    }

    /// The same from the tabs button and the divider.
    private var splitMenu: [HoldMenuItem] {
        [
            HoldMenuItem(title: "Swap Pages", icon: "arrow.up.arrow.down", action: swapSplit),
            HoldMenuItem(title: "Float Other Page", icon: "pip") {
                guard let other = store.splitPartner else { return }
                withAnimation(.spring(duration: 0.35, bounce: 0)) { store.startFloating(other) }
            },
            HoldMenuItem(title: "End Split", icon: "rectangle") { endSplit(in: lastArea) }
        ]
    }

    // MARK: - Floating tab

    private func floatingLayout(in area: CGRect) -> FloatingLayout {
        // The keyboard of a page, not of search, which covers the pages.
        let covered = isSearching ? 0 : keyboardFrame.map { max(0, area.maxY - $0.minY) } ?? 0
        return FloatingLayout(area: area.size, covered: covered)
    }

    /// Where the floating window is now, finger included.
    private func floatingFrame(in area: CGRect) -> CGRect {
        floatingLayout(in: area).frame(at: store.float?.place ?? TabFloat.Place())
            .offsetBy(dx: floatDrag.width, dy: floatDrag.height)
    }

    private func floatReleased(_ value: DragGesture.Value, in area: CGRect) {
        guard floatDrag != .zero, let place = store.float?.place else { return }
        let layout = floatingLayout(in: area)
        let rest = layout.frame(at: place)
        let center = CGPoint(x: rest.midX + value.translation.width, y: rest.midY + value.translation.height)
        let predicted = CGPoint(x: rest.midX + value.predictedEndTranslation.width, y: rest.midY + value.predictedEndTranslation.height)
        withAnimation(.spring(duration: 0.35, bounce: 0.15)) {
            store.placeFloating(layout.release(center: center, predicted: predicted))
            floatDrag = .zero
        }
    }

    private func floatTapped() {
        guard !HoldMenu.shared.ownsTouch, var place = store.float?.place else { return }
        withAnimation(.spring(duration: 0.35, bounce: 0)) {
            if place.isTucked {
                place.isTucked = false
                store.placeFloating(place)
            } else {
                store.swapFloating()
            }
        }
    }

    private func stopFloating() {
        withAnimation(.easeOut(duration: 0.2)) { store.stopFloating() }
    }

    private func floatMenu(for tab: Tab) -> [HoldMenuItem] {
        var items: [HoldMenuItem] = []
        if store.canSplit(with: tab) {
            items.append(HoldMenuItem(title: "Open in Split", icon: "rectangle.split.1x2") {
                withAnimation(.spring(duration: 0.35, bounce: 0)) { store.openSplit(with: tab) }
            })
        }
        items.append(HoldMenuItem(title: "Stop Floating", icon: "pip.exit", action: stopFloating))
        items.append(HoldMenuItem(title: "Close Tab", icon: "xmark", isDestructive: true) {
            withAnimation(.easeOut(duration: 0.2)) { _ = store.close(tab) }
        })
        return items
    }

    /// Room to leave at the bottom for a floating window in this corner.
    private func floatClearance(isLeading: Bool, in area: CGRect) -> CGFloat {
        guard store.floatingTab != nil, let place = store.float?.place, !place.isTop, !place.isTucked,
              place.isLeading == isLeading else { return 0 }
        return floatingLayout(in: area).size.height + FloatingLayout.margin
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
            menuItems: { splitMenu },
            onDrag: { dividerDragged($0, in: area) },
            onDragEnd: { dividerReleased($0, in: area) }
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
            let floatingID = store.floatingTab?.id
            // All tabs stay mounted; only the selected one, the one sharing a
            // split with it, and the floating one are visible.
            ForEach(store.tabs.filter(\.isLoaded)) { tab in
                let isFloating = tab.id == floatingID
                let layout = floatingLayout(in: area)
                // The floating page is laid out full width, then scaled down.
                let frame = isFloating ? layout.pageFrame(in: floatingFrame(in: area)) : pageFrame(of: tab.id, in: area)
                let size = isFloating ? layout.pageSize : frame.size
                WebViewHost(
                    webView: tab.webView!,
                    isActive: isFloating || store.sharesScreen(tab.id, with: store.selectedTabID),
                    keepsVisible: store.slide.map { store.sharesScreen(tab.id, with: $0.outgoing) } ?? false,
                    onPreviewLink: { url in
                        store.focusSplitPage(tab)
                        guard tab.id == store.selectedTabID else { return }
                        tab.openPeek(url)
                    },
                    onVisible: {
                        tab.finishRestoringIfVisible()
                        tab.reloadAfterCrashIfVisible()
                    },
                    onTouch: { store.focusSplitPage(tab) },
                    onResize: { tab.pageScrolled() },
                    isFloating: isFloating,
                    cornerRadius: isFloating ? FloatingLayout.cornerRadius / layout.scale : 0
                )
                .modifier(PagePlacement(
                    size: size,
                    scale: isFloating ? layout.scale : 1,
                    center: CGPoint(x: frame.midX + slideOffset(for: tab), y: frame.midY)
                ))
                .zIndex(isFloating ? 3 : store.slide.map { store.sharesScreen(tab.id, with: $0.incoming) } == true ? 1 : 0)
                .accessibilityHidden(isFloating)
            }

            if let tab = store.floatingTab, let place = store.float?.place {
                floatingWindow(tab, place: place, in: area)
            }

            if let partner = store.splitPartner {
                pageStandIn(partner, in: pageFrame(of: partner.id, in: area))
            }

            // Before the bars, so it slides in from under them.
            ZStack {
                if let tab = playbackTab, let seconds = sponsorSecondsLeft {
                    SponsorSkipButton(seconds: seconds) { tab.send(.skipSponsor) }
                        .transition(.move(edge: .bottom))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.bottom, barHeight + playbackBarHeight + floatClearance(isLeading: false, in: area))
            .animation(.easeOut(duration: 0.25), value: sponsorSecondsLeft != nil)

            if let tab = playbackTab, settings.showsPlaybackBar {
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
                    .padding(.bottom, barHeight + playbackBarHeight
                        + max(area.height - frame.maxY, floatClearance(isLeading: true, in: area)) + 12)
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
                    .padding(.bottom, barHeight + playbackBarHeight
                        + max(area.height - frame.maxY, floatClearance(isLeading: false, in: area)) + 12)
                }
            }

            if let split = store.visibleSplit { splitOverlays(split, in: area) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .coordinateSpace(name: "splitPages")
        .onChange(of: area, initial: true) { lastArea = area }
    }

    /// The small window around the floating page, which is drawn between its
    /// background and the rest of it.
    @ViewBuilder
    private func floatingWindow(_ tab: Tab, place: TabFloat.Place, in area: CGRect) -> some View {
        let layout = floatingLayout(in: area)
        let window = floatingFrame(in: area)
        let page = layout.pageFrame(in: window)
        RoundedRectangle(cornerRadius: FloatingLayout.cornerRadius, style: .continuous)
            .fill(Color(.systemBackground))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 4)
            .frame(width: window.width, height: window.height)
            .position(x: window.midX, y: window.midY)
            .zIndex(2)
            .allowsHitTesting(false)
        pageStandIn(tab, in: CGRect(origin: .zero, size: layout.pageSize))
            .frame(width: layout.pageSize.width, height: layout.pageSize.height)
            .clipShape(.rect(
                bottomLeadingRadius: FloatingLayout.cornerRadius / layout.scale,
                bottomTrailingRadius: FloatingLayout.cornerRadius / layout.scale
            ))
            .scaleEffect(layout.scale)
            .position(x: page.midX, y: page.midY)
            .zIndex(4)
            .allowsHitTesting(false)
        FloatingTabChrome(
            tab: tab,
            place: place,
            onTap: floatTapped,
            onClose: stopFloating,
            menuItems: { floatMenu(for: tab) },
            onDrag: { if !HoldMenu.shared.ownsTouch { floatDrag = $0.translation } },
            onDragEnd: { floatReleased($0, in: area) }
        )
        .frame(width: window.width, height: window.height)
        .position(x: window.midX, y: window.midY)
        .zIndex(5)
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
                ErrorView(error: error, retry: tab.retryFailedLoad)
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
                        onToggleIncognito: toggleIncognito,
                        onArchive: { isShowingArchive = true },
                        onHistory: { isShowingHistory = true },
                        onSettings: { isShowingSettings = true }
                    )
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

    // MARK: - Page dialogs

    /// The tab whose page is waiting on a dialog: the held link's page if it
    /// asked, else the current page, else the one beside or floating over it.
    private var dialogTab: Tab? {
        guard let tab = store.selectedTab else { return nil }
        if let peekTab = tab.peek?.tab, peekTab.dialog != nil { return peekTab }
        return store.tabsInSight.first { $0.dialog != nil } ?? tab
    }

    private var dialogTitle: String {
        guard let dialog = dialogTab?.dialog else { return "" }
        return dialog.site.map { "\($0) says" } ?? "This page says"
    }

    @ViewBuilder
    private func dialogButtons(_ dialog: PageDialog) -> some View {
        switch dialog.kind {
        case .alert:
            Button("OK") { dialogTab?.answerDialog(.ok(text: nil)) }
        case .confirm:
            Button("Cancel", role: .cancel) { dialogTab?.answerDialog(.cancel) }
            Button("OK") { dialogTab?.answerDialog(.ok(text: nil)) }
        case .prompt:
            TextField("", text: $dialogText)
            Button("Cancel", role: .cancel) { dialogTab?.answerDialog(.cancel) }
            Button("OK") { dialogTab?.answerDialog(.ok(text: dialogText)) }
        case .openApp:
            Button("Cancel", role: .cancel) { dialogTab?.answerDialog(.cancel) }
            Button("Open") { dialogTab?.answerDialog(.ok(text: nil)) }
        }
        if dialog.isFromPage, let site = dialog.site {
            Button("Block Dialogs from This Site", role: .destructive) {
                if let rules = dialogTab?.privateRules {
                    rules.setAllowsDialogs(false, on: site)
                } else {
                    PageDialogPermissions.shared.setAllowed(false, on: site)
                }
                dialogTab?.answerDialog(.cancel)
            }
        }
    }

    // MARK: - Actions

    /// New tabs start with the previous search or entry selected.
    private func openSearch(editing url: URL? = nil, inSplit: Bool = false) {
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

    private func closeSearch() {
        replaceGoogleSearchOnSubmit = false
        searchOpensInSplit = false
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

    private func closeSwitcher() {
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
