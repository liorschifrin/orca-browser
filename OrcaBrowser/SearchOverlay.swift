import SwiftUI

/// The "type a search or address" sheet: a blurred backdrop with the text
/// field at the bottom, riding just above the keyboard (easy for one thumb).
///
/// This view stays in the hierarchy permanently and just fades in and out.
/// That keeps the text field "warm" so the keyboard can appear right away.
struct SearchOverlay: View {
    let isPresented: Bool
    /// Text the field starts with each time the overlay opens.
    var initialText = ""
    var selectInitialText = false
    /// The provider a remembered search was made with; its chip is shown on open.
    var initialProviderID: String?
    var showsIncognitoToggle = false
    /// Everything typed there is private already, so there's nothing to toggle.
    var isInIncognitoWindow = false
    @Binding var isIncognito: Bool
    /// Your open tabs, closed tabs and History, read when first needed.
    var pageSource: () async -> [PageSearch.Page] = { [] }
    /// Right after launch the tabs are still being read from disk.
    var isLoadingPages = false
    let onAppend: () -> Void
    let onSubmit: (SearchSubmission) -> Void
    /// One of your pages was picked: switch to it, reopen it, or open it.
    var onOpenPage: (PageSearch.Match) -> Void = { _ in }
    /// What holding one of your pages offers. The second argument is called
    /// once a choice has changed which pages there are.
    var pageMenu: (PageSearch.Match, @escaping () -> Void) -> [HoldMenuItem] = { _, _ in [] }
    let onDismiss: () -> Void

    /// What's typed after the chip (or all of it when there is no chip).
    @State private var text = ""
    @State private var selection = ChipTextField.Selection()
    /// A non-nil filter temporarily takes over the field, leaving the query and chip intact.
    @State private var providerFilter: String?
    @State private var suggestionService = SearchSuggestionService()
    @State private var remoteSuggestions: [String] = []
    @State private var completedSuggestionRequest: SearchSuggestionRequest?
    @State private var activeProvider: SearchProvider?
    /// The word that became the chip, put back when the chip turns into text.
    @State private var typedShortcut: String?
    // Turning a chip back into text must not immediately reactivate a query like “yt lofi”.
    @State private var suppressActivation = false
    @State private var shouldMatchShortcut = false
    /// The suggestion was held: the other sites that match are shown too.
    @State private var isShowingOtherSuggestions = false
    @State private var suggestionHoldTask: Task<Void, Never>?
    @State private var suggestionDidHold = false
    @State private var suggestionDidMove = false
    @State private var suggestionTouchStart = CGPoint.zero
    /// Where the field's cursor goes next (once).
    @State private var selectionRequest: FieldSelectionRequest?
    @State private var hasEditedText = false
    /// Picking a site should not send the retained query to its suggestions endpoint.
    @State private var waitingForProviderEdit = false
    @State private var isShowingClipboard = false
    /// Your pages, ready to match; read once each time search opens, however
    /// much is typed meanwhile.
    @State private var pageLoad: Task<[PageSearch.Candidate], Never>?
    /// `pageMatches` is the answer to a search, even if it's empty.
    @State private var hasSearchedPages = false
    /// Every match, best first (newest first in the Tabs list); only the first few show above the suggestions.
    @State private var pageMatches: [PageSearch.Match] = []
    /// Counts changes made from a page's menu, so the pages are read again.
    @State private var pageChanges = 0
    /// The Tabs list, which starts at the top.
    @State private var pageScroll = ScrollPosition(edge: .top)
    /// What was typed when the list was last put back at its top.
    @State private var scrolledPageText = ""
    /// A calculation, conversion or time answer for the typed text, if any.
    @State private var answer: SmartSearchAnswer.Answer?
    private let clipboardCache = ClipboardCache.shared
    private let settings = AppSettings.shared
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale

    /// Whether the field has the keyboard; setting it gives or takes it.
    @State private var isFocused = false

    var body: some View {
        ZStack(alignment: .bottom) {
            // Backdrop: tapping anywhere outside the field dismisses.
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay {
                    // Incognito darkens the whole screen, so it's obvious at a glance.
                    Color.black.opacity(isIncognito ? 0.55 : 0)
                }
                .ignoresSafeArea()
                .onTapGesture(perform: dismiss)

            if isIncognito {
                Text("You’re browsing Incognito")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            Group {
                switch settings.suggestionLook {
                case .panel: panelLayout
                case .floating: floatingLayout
                }
            }
                .animation(.snappy(duration: 0.2), value: isShowingClipboard)
                .animation(.snappy(duration: 0.2), value: answer)
                .animation(.snappy(duration: 0.2), value: showsSpeedTest)
                .animation(.snappy(duration: 0.2), value: isShowingOtherSuggestions)
                .animation(.snappy(duration: 0.2), value: settings.suggestionLook)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .offset(y: isPresented ? 0 : 24)
        }
        .environment(\.colorScheme, isIncognito ? .dark : systemColorScheme)
        .animation(.easeOut(duration: 0.2), value: isIncognito)
        .opacity(isPresented ? 1 : 0)
        // While invisible, it must not steal taps or show up for VoiceOver.
        .allowsHitTesting(isPresented)
        .accessibilityHidden(!isPresented)
        // Swiping down also dismisses.
        .gesture(
            DragGesture(minimumDistance: 20)
                .onEnded { value in
                    if value.translation.height > 40 { dismiss() }
                }
        )
        .task(id: remoteSuggestionRequest) {
            let request = remoteSuggestionRequest
            guard let request else {
                remoteSuggestions = []
                completedSuggestionRequest = nil
                await suggestionService.clearCache()
                return
            }
            // The last answer stays up while the next one loads, so the rows
            // (and your pages above them) don't jump at every letter.
            if completedSuggestionRequest.map({ !request.continues($0) }) ?? false {
                remoteSuggestions = []
                completedSuggestionRequest = nil
            }
            do {
                try await Task.sleep(for: .milliseconds(200))
                let values = try await suggestionService.suggestions(for: request)
                try Task.checkCancellation()
                guard remoteSuggestionRequest == request else { return }
                completedSuggestionRequest = request
                remoteSuggestions = values
            } catch is CancellationError {
                // A newer request took over and shows its answer.
            } catch {
                // Offline or a bad answer: typing still works normally.
                guard remoteSuggestionRequest == request else { return }
                remoteSuggestions = []
                completedSuggestionRequest = nil
            }
        }
        .task(id: pageQuery) {
            guard let query = pageQuery else {
                pageMatches = []
                hasSearchedPages = false
                return
            }
            let load = pageLoad ?? Task {
                let pages = await pageSource()
                return await Task.detached(priority: .userInitiated) {
                    pages.map(PageSearch.Candidate.init)
                }.value
            }
            pageLoad = load
            let candidates = await load.value
            guard !Task.isCancelled else { return }
            let matches = await Task.detached(priority: .userInitiated) {
                PageSearch.matches(
                    for: query.text, in: candidates,
                    siteHost: query.siteHost, isTabsList: query.isTabsList
                )
            }.value
            // A newer query took over and shows its own.
            guard !Task.isCancelled else { return }
            pageMatches = matches
            hasSearchedPages = true
        }
        .onChange(of: isLoadingPages) { pagesChanged() }
        // Typing on goes back to the newest match; closing a tab from
        // the list leaves it where it was scrolled to.
        .onChange(of: pageMatches) { _, _ in
            guard scrolledPageText != text else { return }
            scrolledPageText = text
            pageScroll.scrollTo(edge: .top)
        }
        .onAppear {
            // Presented at launch: grab the keyboard right away.
            if isPresented {
                resetInput()
                isFocused = true
                clipboardCache.refresh(userInitiated: true)
            }
            #if DEBUG
            if let typed = UserDefaults.standard.string(forKey: "debugSearchText") {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(600))
                    text = typed
                    hasEditedText = true
                }
            }
            Task { await DebugKeys.replay() }
            #endif
        }
        .onChange(of: isPresented) { _, nowPresented in
            // Tabs and History may have changed since search was last open.
            pageLoad = nil
            pageMatches = []
            hasSearchedPages = false
            PageIcons.forget()
            if nowPresented {
                resetInput()
                isFocused = true
                clipboardCache.refresh(userInitiated: true)
            } else {
                isFocused = false
                isShowingClipboard = false
            }
        }
        // Back from Settings with search still open: pick up a changed choice.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, isPresented { clipboardCache.refresh(userInitiated: true) }
        }
        .onChange(of: text) { _, newText in
            if newText != initialText { hasEditedText = true }
            updateAnswer()
            // Typing on means the other matches are no longer what was held.
            if otherSuggestions.isEmpty { isShowingOtherSuggestions = false }
            guard shouldMatchShortcut else { return }
            shouldMatchShortcut = false
            // Let the field finish its edit before replacing the shortcut with
            // a chip, so UIKit never inserts subsequent characters at a stale cursor.
            activateShortcutIfNeeded()
        }
        .onChange(of: isFocused) { _, focused in
            if focused, selectInitialText, !text.isEmpty || activeProvider != nil {
                // The chip is part of what's selected, so typing starts over without it.
                selectionRequest = .all
            }
        }
        .task(id: isPresented && scenePhase == .active) {
            guard isPresented, scenePhase == .active else { return }
            while !Task.isCancelled {
                updateAnswer()
                let delay = 60 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
                do {
                    try await Task.sleep(for: .seconds(delay))
                } catch {
                    return
                }
            }
        }
        .onChange(of: activeProvider?.id) { _, _ in
            updateAnswer()
        }
    }

    private var showsRemoteSuggestions: Bool {
        !visibleRemoteSuggestions.isEmpty && !isShowingClipboard
    }

    private var isSearchingTabs: Bool { activeProvider?.isTabs == true }

    /// Behind the Tabs chip the rows show even with no match, to say so.
    private var showsPageRows: Bool {
        guard pageQuery != nil, !isShowingClipboard else { return false }
        return !pageMatches.isEmpty || isSearchingTabs
    }

    /// What to look for among your pages, or nil when they're not offered.
    private var pageQuery: PageQuery? {
        guard isPresented, providerFilter == nil else { return nil }
        // Incognito from the normal tabs: your normal pages stay out of it.
        if isIncognito, !isInIncognitoWindow { return nil }
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isSearchingTabs { return PageQuery(text: query, siteHost: nil, isTabsList: true, changes: pageChanges) }
        // Like suggestions, only once you type: not for the address being edited.
        guard hasEditedText, query.count >= PageSearch.minimumQueryLength else { return nil }
        let site = activeProvider.map(\.domain).flatMap { $0.isEmpty ? nil : $0 }
        return PageQuery(text: query, siteHost: site, isTabsList: false, changes: pageChanges)
    }

    nonisolated private struct PageQuery: Equatable {
        let text: String
        let siteHost: String?
        let isTabsList: Bool
        let changes: Int
    }

    /// How many of your pages show above the search suggestions.
    private static let pagesAboveSuggestions = 2
    /// The Tabs list's height before it scrolls. The half shows there's more.
    private static let tabsListRows = 7.5

    /// Best match nearest the field, like the suggestions below them. Behind
    /// the Tabs chip it's every match, newest on top, scrolling down.
    @ViewBuilder private var pageRows: some View {
        if isSearchingTabs, !pageMatches.isEmpty {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(pageMatches, content: pageRow)
                }
            }
            .scrollPosition($pageScroll)
            .onAppear { pageScroll.scrollTo(edge: .top) }
            // A short list doesn't scroll, so swiping down still closes search.
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.never)
            // Less where there's no room for it above the keyboard.
            .frame(maxHeight: min(Double(pageMatches.count), Self.tabsListRows) * 44)
            .padding(.vertical, 4)
            .accessibilityIdentifier("search-tabs-list")
        } else {
            fewPageRows
        }
    }

    private var fewPageRows: some View {
        VStack(spacing: 0) {
            // Said only once your pages are read, so it never flashes up first.
            if pageMatches.isEmpty, hasSearchedPages, !isLoadingPages {
                Text(text.isEmpty ? "No tabs or History yet" : "No matching tabs or History")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.leading, 62)
            }
            if pageMatches.count > Self.pagesAboveSuggestions {
                morePagesRow(count: pageMatches.count - Self.pagesAboveSuggestions)
            }
            ForEach(pageMatches.prefix(Self.pagesAboveSuggestions).reversed(), content: pageRow)
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("search-page-suggestions")
    }

    private func pageRow(_ match: PageSearch.Match) -> some View {
        PageSuggestionRow(match: match)
            .padding(.leading, 22)
            .padding(.trailing, 16)
            .contentShape(.rect)
            // Not a button, which would keep the touch from the menu.
            .onTapGesture { if !HoldMenu.shared.ownsTouch { openPage(match) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(PageSuggestionRow.accessibilityLabel(for: match))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { openPage(match) }
            .holdMenu { pageMenu(match, pagesChanged) }
    }

    private func morePagesRow(count: Int) -> some View {
        Button(action: showAllPages) {
            HStack(spacing: 20) {
                Image(systemName: "square.on.square")
                    .font(.footnote)
                    .frame(width: 20, height: 20)
                Text("\(count) more in Tabs")
                    .font(.subheadline)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows every matching tab and History page")
        .padding(.leading, 22)
        .padding(.trailing, 16)
        .accessibilityIdentifier("search-more-pages")
    }

    /// Turns on the Tabs chip for what's typed. The site a chip stood for
    /// becomes a word of the search, so the list is still about that site.
    private func showAllPages() {
        if let site = activeProvider?.domain, !site.isEmpty {
            text = PageSearch.stripWWW(site) + " " + text
        }
        activeProvider = .tabs
        // No word was typed for this chip, so deleting it leaves just the text.
        typedShortcut = ""
        isShowingOtherSuggestions = false
        isFocused = true
        moveCaretToEnd()
    }

    /// A tab was closed, a page removed, or the saved tabs arrived: read them again.
    private func pagesChanged() {
        pageLoad = nil
        pageChanges += 1
    }

    private func openPage(_ match: PageSearch.Match) {
        isFocused = false
        onOpenPage(match)
    }

    /// Search sites to type into, then the Tabs chip.
    private var typingProviders: [SearchProvider] { settings.searchProviders + [.tabs] }

    /// What sits above every layout: clipboard history, other sites and the
    /// paste permission prompt.
    @ViewBuilder private var extras: some View {
        if settings.savesClipboardHistory, isShowingClipboard {
            ClipboardPanel(onSelect: insertFromHistory, onShowAll: ClipboardOverlay.shared.showAll)
                .transition(.opacity.combined(with: .offset(y: 12)))
        }
        if isShowingOtherSuggestions, !otherSuggestions.isEmpty {
            otherSuggestionsRow
                .transition(.opacity.combined(with: .offset(y: 8)))
        }
        if needsPastePermission {
            pastePermissionChip
        }
    }

    private var showsAnswerCards: Bool {
        providerFilter == nil && (answer != nil || showsSpeedTest)
    }

    /// A calculation's answer or the speed test. These sit below the query
    /// suggestions, right above the field, so they stay put when suggestions
    /// arrive instead of being pushed up.
    @ViewBuilder private var answerCards: some View {
        if let answer {
            SmartAnswerCard(answer: answer, onReplace: replaceText)
                .transition(.opacity.combined(with: .offset(y: 12)))
        }
        if showsSpeedTest {
            SpeedTestCard { onSubmit(SearchSubmission(text: "", url: SpeedTest.url)) }
                .transition(.opacity.combined(with: .offset(y: 12)))
        }
    }

    /// Suggestions, the clipboard and the field share one panel.
    private var panelLayout: some View {
        VStack(spacing: 10) {
            if providerFilter == nil { extras }
            if showsAnswerCards {
                // The answer goes between the suggestions and the field, so the
                // rows above it get a card of their own.
                if showsPageRows || showsRemoteSuggestions {
                    VStack(spacing: 0) {
                        if showsPageRows { pageRows }
                        if showsPageRows, showsRemoteSuggestions { Divider().padding(.horizontal, 16) }
                        if showsRemoteSuggestions { suggestionRows }
                    }
                    .background(.regularMaterial, in: .rect(cornerRadius: 22))
                    .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
                }
                answerCards
            }
            VStack(spacing: 0) {
                if showsPageRows, !showsAnswerCards {
                    pageRows
                    Divider().padding(.horizontal, 16)
                }
                if showsRemoteSuggestions, !showsAnswerCards {
                    suggestionRows
                    Divider().padding(.horizontal, 16)
                }
                if providerFilter != nil {
                    providerList
                    Divider().padding(.horizontal, 16)
                } else if suggestedProvider != nil || !clipboardText.isEmpty || settings.savesClipboardHistory {
                    HStack(spacing: 4) {
                        if let provider = suggestedProvider { suggestionChip(provider, height: 26) }
                        if clipboardText.isEmpty {
                            Spacer(minLength: 0)
                        } else {
                            ClipboardSuggestionRow(text: clipboardText, navigates: shouldNavigateClipboard, action: useClipboard)
                        }
                        if settings.savesClipboardHistory {
                            InlineClipboardButton(isOpen: $isShowingClipboard)
                        }
                    }
                    .padding(.leading, suggestedProvider == nil ? 22 : 12)
                    .padding(.trailing, 6)
                    Divider().padding(.horizontal, 16)
                }
                field(hasBackground: false)
            }
            .background(.regularMaterial, in: .rect(cornerRadius: 26))
            .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        }
    }

    /// No card behind the suggestions; everything lines up with the field's text.
    private var floatingLayout: some View {
        VStack(spacing: 6) {
            if providerFilter == nil { extras }
            if showsPageRows {
                pageRows
            }
            if showsRemoteSuggestions {
                suggestionRows
            }
            if providerFilter == nil { answerCards }
            if providerFilter != nil {
                providerList
                    .background(.regularMaterial, in: .rect(cornerRadius: 22))
            } else {
                floatingClipboardBar
            }
            field(hasBackground: true)
                .padding(.top, 4)
        }
    }

    /// The clipboard chip sits centered, the same gap from the clipboard button
    /// as from the site chip (or, without one, from the edge).
    private var floatingClipboardBar: some View {
        let buttonWidth: CGFloat = settings.savesClipboardHistory ? 40 : 0
        return HStack(spacing: 0) {
            if let provider = suggestedProvider {
                suggestionChip(provider, height: 30)
            } else {
                Color.clear.frame(width: buttonWidth, height: 1)
            }
            if clipboardText.isEmpty {
                // Nothing copied: the site chip stays left, the button right.
                Spacer(minLength: 12)
            } else {
                ClipboardChip(
                    text: clipboardText,
                    accessibilityText: shouldNavigateClipboard ? "Go to copied text" : "Paste copied text",
                    action: useClipboard
                )
                .clipboardHitRegion()
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
            }
            if settings.savesClipboardHistory {
                ClipboardButton(isOpen: $isShowingClipboard)
                    .clipboardHitRegion()
            }
        }
        .frame(minHeight: 40)
    }

    /// One line each, best match nearest the field (the thumb). Never more
    /// than five, so no scrolling (which would also hide grey text on the blur).
    private var suggestionRows: some View {
        let suggestions = Array(visibleRemoteSuggestions.prefix(5).reversed())
        return VStack(spacing: 0) {
                ForEach(suggestions, id: \.self) { suggestion in
                    HStack(spacing: 0) {
                        Button {
                            searchSuggestion(suggestion)
                        } label: {
                            SuggestionRowLabel(suggestion: suggestion, typed: text)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(.rect)
                        }
                        .accessibilityLabel("Search for \(suggestion)")
                        Button {
                            editSuggestion(suggestion)
                        } label: {
                            Image(systemName: "arrow.up.left")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(.rect)
                        }
                        .accessibilityLabel("Edit suggestion: \(suggestion)")
                    }
                    .padding(.leading, 22)
                    .padding(.trailing, 4)
                }
        }
        .padding(.vertical, 4)
        .buttonStyle(.plain)
        .accessibilityIdentifier("search-query-suggestions")
    }

    private func searchSuggestion(_ suggestion: String) {
        // Explicitly search: a completion must never become a URL.
        let url = activeProvider?.url(for: suggestion) ?? Destination.searchURL(for: suggestion)
        onSubmit(SearchSubmission(text: suggestion, url: url, providerID: activeProvider?.id))
    }

    private func editSuggestion(_ suggestion: String) {
        suppressActivation = true
        shouldMatchShortcut = false
        hasEditedText = true
        text = suggestion
        isFocused = true
        moveCaretToEnd()
    }

    private var remoteSuggestionRequest: SearchSuggestionRequest? {
        SearchSuggestionRequest.make(
            text: text, provider: activeProvider, enabled: settings.searchSuggestions,
            isPresented: isPresented && scenePhase == .active,
            isEditing: providerFilter == nil && !waitingForProviderEdit && isFocused && hasEditedText,
            isIncognito: isIncognito || isInIncognitoWindow,
            inEnglish: settings.googleInEnglish
        )
    }

    /// The answer for what's typed, or the last one while the next loads.
    private var visibleRemoteSuggestions: [String] {
        guard let request = remoteSuggestionRequest,
              let completed = completedSuggestionRequest,
              request.continues(completed) else { return [] }
        return remoteSuggestions
    }

    /// The chip is one character in the field, before the text.
    private var shownLength: Int {
        text.utf16.count + (activeProvider == nil ? 0 : 1)
    }

    private func moveCaretToEnd() {
        selectionRequest = .caret(shownLength)
    }

    /// Restores the remembered query and enabled provider without interpreting an ordinary query as a shortcut.
    private func resetInput() {
        providerFilter = nil
        suppressActivation = false
        shouldMatchShortcut = false
        hasEditedText = false
        waitingForProviderEdit = false
        isShowingOtherSuggestions = false
        activeProvider = settings.searchProviders.first { $0.id == initialProviderID && $0.isEnabled }
        typedShortcut = nil
        // Restoring a remembered ordinary query must not reinterpret it as a shortcut.
        text = initialText
    }

    /// Converts a complete shortcut plus whitespace into a chip, retaining the query and original token.
    private func activateShortcutIfNeeded() {
        guard activeProvider == nil, !suppressActivation,
              let match = SearchProvider.activation(for: text, in: typingProviders) else { return }
        activeProvider = match.provider
        typedShortcut = String(text.drop(while: \.isWhitespace).prefix(while: { !$0.isWhitespace }))
        text = match.query
        moveCaretToEnd()
    }

    /// The chip turns back into the word it came from, and the cursor sits
    /// right after it, so one more delete edits the word like any other text.
    private func dissolveProvider(keeping query: String) {
        guard let provider = activeProvider else { return }
        let word = typedShortcut ?? provider.shortcuts.first ?? ""
        activeProvider = nil
        typedShortcut = nil
        shouldMatchShortcut = false
        suppressActivation = !query.isEmpty
        text = query.isEmpty || word.isEmpty ? word + query : word + " " + query
        selectionRequest = .caret(word.utf16.count)
    }

    private var suggestedProvider: SearchProvider? {
        guard activeProvider == nil else { return nil }
        return SearchProvider.bestSuggestion(for: text, in: typingProviders)
    }

    private var needsPastePermission: Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "debugClipboardText") != nil { return false }
        #endif
        return clipboardCache.access == .needsPermission
    }

    private var clipboardText: String {
        #if DEBUG
        // The simulator refuses pastes; screenshots can supply one.
        if let fake = UserDefaults.standard.string(forKey: "debugClipboardText") { return fake }
        #endif
        return clipboardCache.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Every site the first word could mean, best first.
    private var allSuggestions: [SearchProvider] {
        guard activeProvider == nil else { return [] }
        return SearchProvider.suggestions(for: text, in: typingProviders)
    }

    private var otherSuggestions: [SearchProvider] { Array(allSuggestions.dropFirst()) }

    /// Offers the site the first word could mean, at the left of the clipboard
    /// row. Tap to use it; hold to see the other sites that match.
    private func suggestionChip(_ provider: SearchProvider, height: CGFloat = 22) -> some View {
        SearchProviderChip(provider: provider, height: height)
            // Raw touches, like the back button: SwiftUI's long press waits too long.
            .overlay {
                TouchSurface(
                    onBegan: { point in suggestionTouchBegan(at: point) },
                    onMoved: { point in
                        if hypot(point.x - suggestionTouchStart.x, point.y - suggestionTouchStart.y) > 14 {
                            suggestionDidMove = true
                            suggestionHoldTask?.cancel()
                        }
                    },
                    onEnded: { _ in
                        suggestionHoldTask?.cancel()
                        if !suggestionDidHold, !suggestionDidMove { selectProvider(provider) }
                    },
                    onCancelled: { suggestionHoldTask?.cancel() }
                )
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Search \(provider.name)")
            .accessibilityHint("Turns the word you typed into this site's chip")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { selectProvider(provider) }
            .accessibilityAction(named: "Show other sites") {
                if !otherSuggestions.isEmpty { isShowingOtherSuggestions.toggle() }
            }
            .accessibilityIdentifier("search-provider-suggestion")
    }

    /// Holding opens the other matches as quickly as holding the back button.
    private func suggestionTouchBegan(at point: CGPoint) {
        suggestionDidHold = false
        suggestionDidMove = false
        suggestionTouchStart = point
        suggestionHoldTask?.cancel()
        suggestionHoldTask = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, !otherSuggestions.isEmpty else { return }
            suggestionDidHold = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            isShowingOtherSuggestions = true
        }
    }

    private var otherSuggestionsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(otherSuggestions) { provider in
                    SearchProviderChip(provider: provider)
                        .onTapGesture { selectProvider(provider) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Search \(provider.name)")
                        .accessibilityAddTraits(.isButton)
                }
            }
            .padding(.horizontal, 0)
        }
        .scrollClipDisabled()
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("search-provider-others")
    }

    /// Replaces the matched first token with a selected provider chip and focuses the remaining query.
    private func selectProvider(_ provider: SearchProvider) {
        // Replace the shortcut (or matched first word) with the inline chip.
        let trimmed = text.drop(while: \.isWhitespace)
        let end = trimmed.firstIndex(where: \.isWhitespace) ?? trimmed.endIndex
        typedShortcut = String(trimmed[..<end])
        text = String(trimmed[end...].drop(while: \.isWhitespace))
        activeProvider = provider
        isShowingOtherSuggestions = false
        suppressActivation = false
        isFocused = true
        moveCaretToEnd()
    }

    private var shouldNavigateClipboard: Bool {
        Self.shouldNavigateClipboard(text: text, hasEditedText: hasEditedText, hasSite: activeProvider != nil)
    }

    /// A site chip alone is a search waiting for its words, not an empty field.
    static func shouldNavigateClipboard(text: String, hasEditedText: Bool, hasSite: Bool) -> Bool {
        text.isEmpty ? !hasSite : !hasEditedText
    }

    /// Opens clipboard text for an empty or untouched entry, otherwise pastes it into the field.
    private func useClipboard() {
        isShowingClipboard = false
        if shouldNavigateClipboard {
            Tutorial.shared.did(.quickSearch)
            onSubmit(SearchSubmission(text: clipboardText))
        } else if text.isEmpty {
            // Set rather than typed: a chip remembered from the last search
            // starts out selected, and typing would replace it.
            replaceText(with: ChipTextField.oneLine(clipboardText))
        } else {
            ClipboardHistory.typeIntoField(clipboardCache.text)
        }
    }

    /// Shown whenever pasting has been refused or prompted, until a quick read
    /// shows "Paste from Other Apps" is set to Allow.
    private var pastePermissionChip: some View {
        Button(action: clipboardCache.openSettings) {
            HStack(spacing: 8) {
                Image(systemName: "gearshape")
                Text("Always allow paste in Settings")
                    .lineLimit(1)
            }
            .font(.subheadline)
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(.regularMaterial, in: .capsule)
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityHint("Opens Settings so the clipboard can be read without asking each time")
    }

    private func field(hasBackground: Bool) -> some View {
        HStack(spacing: 8) {
            appendButton

            queryField
                .frame(minWidth: 64)

            if Dictation.shared.isEnabled {
                DictationMicButton(dictation: .shared, style: .inline)
            }

            if !isInIncognitoWindow, showsIncognitoToggle || isIncognito {
                incognitoToggle
            }

            clearButton
        }
        .animation(.snappy(duration: 0.18), value: activeProvider?.id)
        .padding(.horizontal, 10)
        .frame(minHeight: 52)
        // Inside the panel there is no layer of its own: even a clear one
        // would stop grey text drawing on the panel's blur.
        .background {
            if hasBackground {
                // A capsule at one line; long text wraps without stretching the ends.
                RoundedRectangle(cornerRadius: 26)
                    .fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
            }
        }
    }

    private var pickerMatches: [SearchProvider] {
        SearchProvider.pickerMatches(for: providerFilter ?? "", in: typingProviders)
    }

    private var providerList: some View {
        let matches = pickerMatches
        return ScrollView {
            VStack(spacing: 0) {
                if matches.isEmpty {
                    Text("No matching providers").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                ForEach(matches) { provider in
                    Button {
                        finishPicking(provider)
                    } label: {
                        HStack {
                            SearchProviderChip(provider: provider)
                            Spacer()
                            Text(provider.shortcuts.joined(separator: ", "))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Search with \(provider.name)")
                }
            }
        }
        .scrollDismissesKeyboard(.never)
        .frame(height: CGFloat(min(5, max(1, matches.count))) * 44)
        .padding(.vertical, 4)
    }

    private func finishPicking(_ provider: SearchProvider? = nil) {
        // Finish IME composition while the field is still bound to the filter.
        selection.field?.unmarkText()
        if let provider {
            activeProvider = provider
            typedShortcut = nil
            suppressActivation = false
            hasEditedText = true
            waitingForProviderEdit = true
        }
        providerFilter = nil
        isFocused = true
        moveCaretToEnd()
    }

    private var appendButton: some View {
        let isEmpty = text.isEmpty && activeProvider == nil
        return Button(action: appendToSearch) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(providerFilter != nil ? "Cancel provider selection"
            : isEmpty ? "Choose a search provider" : "Add to search")
        .accessibilityHint(providerFilter != nil ? "Restores the query"
            : isEmpty ? "Type to filter providers" : "Moves to the end and adds a space. Tap again to choose a search provider.")
    }

    private var chipImage: UIImage? {
        guard providerFilter == nil else { return nil }
        return activeProvider.flatMap { ChipImages.image(for: $0, scale: displayScale) }
    }

    private var queryField: some View {
        let placeholder = providerFilter != nil ? "Filter search providers"
            : activeProvider.map { $0.isTabs ? "Find a tab or page" : "Search \($0.name)" } ?? "Search or enter address"
        // Late keyboard callbacks from the picker must never edit the saved query.
        let input = providerFilter == nil ? $text : Binding<String>(
            get: { providerFilter ?? "" },
            set: { if providerFilter != nil { providerFilter = $0 } }
        )
        return ChipTextField(
            selection: selection,
            placeholder: placeholder,
            text: input,
            chip: chipImage,
            chipID: providerFilter == nil ? activeProvider?.id : nil,
            chipWord: activeProvider.map { typedShortcut ?? $0.shortcuts.first ?? "" } ?? "",
            isFocused: $isFocused,
            selectionRequest: selectionRequest,
            onDeleteChip: { query in dissolveProvider(keeping: query) },
            onReplaceChip: { newText, caret in
                waitingForProviderEdit = false
                // Typed over a selection that included the chip: start over without it.
                activeProvider = nil
                typedShortcut = nil
                suppressActivation = false
                text = newText
                shouldMatchShortcut = true
                selectionRequest = .caret(caret)
            },
            onTapChip: { dissolveProvider(keeping: text) },
            onEdit: {
                guard providerFilter == nil else { return }
                waitingForProviderEdit = false
                if text.isEmpty { suppressActivation = false }
                shouldMatchShortcut = true
            },
            onSubmit: submit
        )
        // The field has no placeholder of its own; this one sits after the chip, if any.
        .overlay(alignment: .topLeading) {
            if input.wrappedValue.isEmpty {
                Text(placeholder)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .padding(.leading, chipImage?.size.width ?? 0)
                    .padding(.top, ChipTextField.verticalInset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var clearButton: some View {
        // Always laid out so the field's width doesn't change when it appears.
        let showsClear = providerFilter.map { !$0.isEmpty } ?? (!text.isEmpty || activeProvider != nil)
        return Button {
            if providerFilter != nil {
                selection.field?.unmarkText()
                providerFilter = ""
                selectionRequest = .caret(0)
                return
            }
            // Everything goes, the chip included.
            text = ""
            activeProvider = nil
            typedShortcut = nil
            suppressActivation = false
            shouldMatchShortcut = false
            isFocused = true
        } label: {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(showsClear ? 1 : 0)
        .disabled(!showsClear)
        .accessibilityHidden(!showsClear)
        .accessibilityLabel("Clear")
    }

    /// Flips between normal and Incognito while the query is being typed;
    /// the field keeps its text and the keyboard stays up.
    private var incognitoToggle: some View {
        Button {
            isIncognito.toggle()
        } label: {
            HStack(spacing: 8) {
                if isIncognito {
                    Text("Incognito")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Image(systemName: isIncognito ? "eye.slash.fill" : "eye.slash")
                    .font(.system(size: 18))
                    .foregroundStyle(isIncognito ? Color.primary : Color.secondary)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!showsIncognitoToggle)
        .accessibilityLabel("Incognito")
        .accessibilityValue(isIncognito ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }

    /// Submits the selected site query, opens its homepage for an empty query, or dismisses an empty entry.
    private func submit() {
        if providerFilter != nil {
            if let provider = pickerMatches.first { finishPicking(provider) }
            return
        }
        // Behind the Tabs chip, Return opens the top one.
        if isSearchingTabs {
            if let top = pageMatches.first { openPage(top) }
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            // A chip with nothing after it opens that site's front page.
            if let provider = activeProvider, let home = SearchSubmission.home(of: provider) {
                onSubmit(home)
            } else {
                dismiss()
            }
        } else {
            guard let submission = SearchSubmission.make(text: text, provider: activeProvider) else { return }
            // With a site chip showing, tapping what was copied only fills it in.
            if trimmed == ChipTextField.oneLine(clipboardText) { Tutorial.shared.did(.quickSearch) }
            onSubmit(submission)
        }
    }

    /// Keeps the current entry open with one trailing space and activates a completed shortcut if present.
    private func appendToSearch() {
        if providerFilter != nil {
            finishPicking()
            return
        }
        onAppend()
        if selection.canPickProvider(for: text) {
            isShowingClipboard = false
            isShowingOtherSuggestions = false
            providerFilter = ""
            selectionRequest = .caret(0)
            isFocused = true
            return
        }
        // Preserve the entry itself; normalize only its trailing whitespace.
        while text.last?.isWhitespace == true { text.removeLast() }
        if !text.isEmpty { text.append(" ") }
        activateShortcutIfNeeded()
        isFocused = true
        moveCaretToEnd()
    }

    /// Searching inside a site (a chip is showing) is never a calculation.
    private func updateAnswer() {
        answer = activeProvider == nil
            ? SmartSearchAnswer.evaluate(text)
            : nil
    }

    /// "speed test", "wifi check" and the like offer the speed test page.
    private var showsSpeedTest: Bool {
        answer == nil && activeProvider == nil && SpeedTest.matches(text)
    }

    /// Swaps what's typed for an answer, with the cursor after it.
    private func replaceText(with newText: String) {
        text = newText
        isFocused = true
        moveCaretToEnd()
    }

    /// Types the item where the cursor is, without submitting, and puts it
    /// back on the clipboard at the top of the history.
    private func insertFromHistory(_ item: ClipboardItem) {
        isShowingClipboard = false
        ClipboardHistory.shared.insert(item)
    }

    private func dismiss() {
        isFocused = false
        onDismiss()
    }
}

/// Offered above the field for "speed test" and the like: opens the speed
/// test page, which starts measuring right away.
private struct SpeedTestCard: View {
    let action: () -> Void
    private let network = NetworkStatus.shared

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "speedometer")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Test Connection Speed")
                        .font(.headline)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .accessibilityHint("Opens the Cloudflare speed test")
    }

    private var detail: String {
        let site = "speed.cloudflare.com"
        if network.state == .offline { return "Offline · \(site)" }
        guard let name = network.connection.name else { return site }
        return "On \(name) · \(site)"
    }
}

/// The answer to a typed calculation, conversion or time question, shown just
/// above the field with a button to copy it.
private struct SmartAnswerCard: View {
    let answer: SmartSearchAnswer.Answer
    let onReplace: (String) -> Void
    @State private var didCopy = false
    /// Counts taps, so each one restarts the confirmation's timer.
    @State private var copyTaps = 0

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "equal")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(answer.result)
                    .font(.headline)
                    .textSelection(.enabled)
                Text(answer.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button {
                onReplace(answer.fieldText)
            } label: {
                Image(systemName: "arrow.up.backward")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Use result in search field")
            Button {
                ClipboardCache.shared.copy(text: answer.copyText)
                didCopy = true
                copyTaps += 1
            } label: {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(didCopy ? "Copied" : "Copy result")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        // A new answer is a new thing to copy.
        .onChange(of: answer) { didCopy = false }
        // The checkmark only confirms the tap, so it fades back after a moment.
        .task(id: copyTaps) {
            guard copyTaps > 0 else { return }
            try? await Task.sleep(for: .seconds(1.2))
            // A newer tap cancels this task, and its own timer takes over.
            if !Task.isCancelled { didCopy = false }
        }
    }
}
