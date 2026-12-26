import OSLog
import SwiftUI

/// The single source of truth for "what tabs exist and which one is showing".
///
/// There are two spaces of tabs: the normal ones (saved to disk, per-tab
/// incognito tabs included) and the incognito window, which exists only in
/// memory. `tabs` and `selectedTabID` are those of the space being shown, so
/// everything that opens, selects or closes a tab works in either one. What
/// is only for normal tabs (saving, archiving, restoring) says so.
@Observable
final class BrowserStore {
    enum Space { case normal, incognito }
    private(set) var space = Space.normal

    private var normalTabs: [Tab]
    private var normalSelectedID: Tab.ID
    private var normalSplits: [TabSplit] = []
    /// Created when first entered, and gone when it is closed.
    private(set) var incognitoWindow: IncognitoWindow?

    var tabs: [Tab] {
        get { space == .normal ? normalTabs : incognitoWindow?.tabs ?? [] }
        set {
            if space == .normal { normalTabs = newValue } else { incognitoWindow?.tabs = newValue }
        }
    }
    var selectedTabID: Tab.ID {
        get { space == .normal ? normalSelectedID : incognitoWindow?.selectedTabID ?? normalSelectedID }
        set {
            if space == .normal { normalSelectedID = newValue } else { incognitoWindow?.selectedTabID = newValue }
        }
    }
    /// Pairs of tabs shown together. One whose tab was closed stays listed but
    /// doesn't count (see `split(of:)`), so Undo brings the pair back too.
    private var splits: [TabSplit] {
        get { space == .normal ? normalSplits : incognitoWindow?.splits ?? [] }
        set {
            if space == .normal { normalSplits = newValue } else { incognitoWindow?.splits = newValue }
        }
    }
    /// Every tab in both spaces, for settings that reach all live pages.
    private var allTabs: [Tab] { normalTabs + (incognitoWindow?.tabs ?? []) }
    /// Every tab with a live page, previews of held links included.
    private var liveTabs: [Tab] {
        allTabs.flatMap { [$0] + ($0.peek.map { [$0.tab] } ?? []) }.filter(\.isLoaded)
    }

    /// A switch that slides the new tab in from the right, like moving to
    /// the next app. The old tab stays on screen until the slide ends.
    struct Slide: Equatable {
        let incoming: Tab.ID
        let outgoing: Tab.ID
    }
    var slide: Slide?
    private(set) var archivedTabs: [ArchivedTab] = []
    /// Tabs closed lately, newest last, which the switcher's Undo button
    /// brings back. Forgotten `undoWindow` after the latest close.
    private(set) var recentlyClosed: [ArchivedTab.ID] = []
    @ObservationIgnored private var undoExpiry: Task<Void, Never>?
    /// The picture revision each just-closed tab had. Undo carries it on, so
    /// the card reuses the thumbnail it showed and never an older one.
    @ObservationIgnored private var closedPictureRevisions: [ArchivedTab.ID: Int] = [:]
    static let undoWindow = Duration.seconds(10)
    /// Counts tabs put back because archiving them failed, so the switcher
    /// can show them again.
    private(set) var reopenedCount = 0

    /// Counts up every time a tab becomes the current one. Each tab remembers
    /// the value it got, which gives us "most recently used" ordering.
    private var recencyClock = 0

    var selectedTab: Tab? {
        tabs.first { $0.id == selectedTabID }
    }

    /// Oldest-used first, current tab last. This is the switcher's order:
    /// the current tab is always rightmost, and the tab you were on before it
    /// sits immediately to its left.
    var tabsByRecency: [Tab] {
        tabs.sorted { $0.recency < $1.recency }
    }

    /// The switcher's cards, in the same order: one for each tab, except that
    /// a split has a single card, in the place of its last used tab.
    var cardTabs: [Tab] {
        let ordered = tabsByRecency
        var covered = Set<Tab.ID>()
        return ordered.reversed().filter { tab in
            if let split = split(of: tab.id) { covered.insert(split.other(than: tab.id)) }
            return !covered.contains(tab.id)
        }.reversed()
    }

    /// Only this many tabs (the selected one and the most recent others)
    /// keep a live web view; the rest are unloaded to save memory.
    static let liveTabLimit = 3
    /// A tab you haven't looked at for this long is unloaded, even within the limit.
    static let idleLimit: TimeInterval = 5 * 60

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var restoreObserver: NSObjectProtocol?
    @ObservationIgnored private var retryObservers: [NSObjectProtocol] = []
    /// The blank tab the app started with, which restored tabs replace.
    @ObservationIgnored private var initialTabID: Tab.ID?
    /// Saved tabs that couldn't be read at launch, to be read again.
    @ObservationIgnored private var storageNeedsRetry = false
    @ObservationIgnored private var isRetryingStorage = false
    private(set) var isRestoringSession = true
    @ObservationIgnored private var hasStartedRestoring = false
    /// Tabs closed before the archive was loaded. They are filed in it once
    /// it is, and until then only unloaded, so nothing they'd save is lost.
    @ObservationIgnored private var closedWhileRestoring: [Tab] = []
    /// Undo taps made before then, which run once it is.
    @ObservationIgnored private var undosWhileRestoring: [() -> Void] = []

    init() {
        // No disk reads or WebKit construction before the first frame.
        let first = Tab()
        normalTabs = [first]
        normalSelectedID = first.id
        watch([first])
        markUsed(first)
        restoreObserver = NotificationCenter.default.addObserver(
            forName: PictureInPictureRestoreHook.didTapRestore, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pictureInPictureRestoreTapped() }
        }
        // Saved tabs unreadable at launch (before the first unlock, say)
        // are read again once they may be.
        retryObservers = [UIApplication.protectedDataDidBecomeAvailableNotification, UIApplication.didBecomeActiveNotification]
            .map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.storageNeedsRetry else { return }
                        Task { await self.retryUnreadableStorage() }
                    }
                }
            }
        NetworkStatus.shared.onReconnect = { [weak self] in self?.retryConnectionFailures() }
    }

    /// The internet is back: pages that failed for lack of it load again.
    /// Only tabs (and held-link previews) with a live page, so unloaded tabs
    /// stay unloaded, and only plain page loads: a form that was sending
    /// data waits for Try Again.
    /// A tab already loading something else (going back) is left to it.
    private func retryConnectionFailures() {
        for tab in liveTabs where !tab.isLoading {
            guard let error = tab.loadError, error.connectionProblem != nil, error.retriesSafely else { continue }
            tab.retryFailedLoad()
        }
    }

    func restoreSession() async {
        guard !hasStartedRestoring else { return }
        hasStartedRestoring = true
        let interval = PerformanceTrace.signposter.beginInterval("Session restoration")
        defer { PerformanceTrace.signposter.endInterval("Session restoration", interval) }
        let initialID = normalSelectedID
        initialTabID = initialID
        let saved = await TabPersistence.loadStartup()
        storageNeedsRetry = saved.retryNeeded
        var restored: [Tab] = []
        for record in saved.tabs {
            restored.append(TabPersistence.restoreRecord(record, files: saved.files))
            if restored.count.isMultiple(of: 20) { await Task.yield() }
        }
        applyRestoredTabs(restored, selectedID: saved.selectedID, initialID: initialID)
        // Pages put together while the disk was being read stay that way.
        normalSplits += saved.splits.filter { split in
            !normalSplits.contains { $0.contains(split.top) || $0.contains(split.bottom) }
        }
        archivedTabs = saved.archived
        isRestoringSession = false
        fileClosedWhileRestoring()
        // An unlock or activation during restore was ignored above; if the
        // saved tabs may be readable now, don't wait for the next one.
        if storageNeedsRetry, UIApplication.shared.isProtectedDataAvailable {
            Task { await retryUnreadableStorage() }
        }
        // An early background transition must flush the merged session too;
        // waiting for foreground idle here could otherwise lose the user's tab.
        guard InteractionBudget.shared.isForeground else {
            save()
            return
        }
        scheduleSave()
        // The shell and metadata get a turn to render before WebKit starts.
        await Task.yield()
        if space == .normal, let current = selectedTab, !current.isBlank {
            current.activate()
            current.peek?.tab.activate()
            splitPartner?.activate()
        }
    }

    /// Reads again saved tabs and archive that couldn't be read at launch.
    /// Saved tabs join the tabs opened since, behind them, as at launch, and
    /// archived ones the archive; only then is each saved again.
    func retryUnreadableStorage() async {
        guard storageNeedsRetry, !isRestoringSession, !isRetryingStorage else { return }
        isRetryingStorage = true
        defer { isRetryingStorage = false }
        let recovery = await TabPersistence.retryUnreadable()
        storageNeedsRetry = recovery.stillUnreadable
        if let recovered = recovery.archived {
            // Tabs closed since couldn't be archived, so they stayed open.
            // A tab open now (left over from an interrupted archiving) stays
            // open rather than vanishing from under the user.
            let open = Set(normalTabs.map(\.id))
            let current = Set(archivedTabs.map(\.id))
            archivedTabs = recovered.filter { !open.contains($0.id) && !current.contains($0.id) } + archivedTabs
            TabPersistence.resumeArchiveSaving(archivedTabs, dropping: recovered.map(\.id).filter(open.contains))
        }
        guard let session = recovery.session else { return }
        let known = Set(archivedTabs.map(\.id) + normalTabs.map(\.id))
        let restored = session.tabs.filter { !known.contains($0.id) }
            .map { TabPersistence.restoreRecord($0, files: session.files) }
        applyRestoredTabs(restored, selectedID: session.selectedID, initialID: initialTabID ?? normalSelectedID)
        normalSplits += session.splits.filter { split in
            !normalSplits.contains { $0.contains(split.top) || $0.contains(split.bottom) }
        }
        TabPersistence.resumeSessionSaving()
        save()
        if space == .normal, InteractionBudget.shared.isForeground, let current = selectedTab, !current.isBlank {
            current.activate()
            current.peek?.tab.activate()
            splitPartner?.activate()
        }
    }

    /// A user who navigated while disk work ran keeps their page and selection.
    /// The saved tabs join behind it rather than replacing it.
    func applyRestoredTabs(_ restored: [Tab], selectedID: UUID?, initialID: UUID) {
        guard !restored.isEmpty else { return }
        let untouched = normalTabs.count == 1 && normalTabs[0].id == initialID && normalTabs[0].isBlank
        let kept = untouched ? [] : normalTabs
        watch(restored)
        recencyClock = max(recencyClock, restored.map(\.recency).max() ?? 0)
        for tab in kept.sorted(by: { $0.recency < $1.recency }) { markUsed(tab) }
        normalTabs = restored + kept
        if untouched {
            let current = restored.first { $0.id == selectedID }
                ?? restored.max { $0.recency < $1.recency }!
            normalSelectedID = current.id
            current.lastOpenedAt = .now
        }
    }

    /// Switches to the tab whose video you came back to, sliding it in.
    private func returnToVideo(in tab: Tab) {
        guard !visibleTabs.contains(where: { $0.id == tab.id }) else { return }
        slide = Slide(incoming: tab.id, outgoing: selectedTabID)
        // The picture in picture window is already on its way back.
        select(tab, exitingPictureInPicture: false)
    }

    /// You tapped "return to app" in the picture in picture window.
    private func pictureInPictureRestoreTapped() {
        guard let tab = tabs.first(where: \.isInPictureInPicture) else { return }
        tab.pictureInPictureRestoreTapped()
        returnToVideo(in: tab)
    }

    private func watch(_ newTabs: [Tab]) {
        for tab in newTabs {
            tab.onChange = { [weak self] in self?.scheduleSave() }
            tab.onPictureInPictureReturn = { [weak self, weak tab] in
                guard let self, let tab else { return }
                returnToVideo(in: tab)
            }
        }
    }

    // MARK: - Saving and memory

    /// Saves soon, but not on every little change.
    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            try? await InteractionBudget.shared.waitForIdle()
            guard !Task.isCancelled else { return }
            save()
        }
    }

    func save() {
        saveTask?.cancel()
        guard !isRestoringSession else { return }
        TabPersistence.save(tabs: normalTabs, selectedID: normalSelectedID, splits: normalSplits)
    }

    /// Unloads tabs beyond the most recent few, and ones left alone too long.
    /// The tabs on screen are never unloaded. A held link's page has a web view
    /// of its own, so it takes a place too, and goes before its tab does.
    func enforceMemoryPolicy() {
        let now = Date.now
        guard let selected = selectedTab else { return }
        let visible = visibleTabs
        for tab in visible { tab.lastViewed = now }
        let visibleIDs = Set(visible.map(\.id))

        var places = visible.count + (selected.peek?.tab.isLoaded == true ? 1 : 0)
        // The other page's held link isn't showing: only this one's is.
        if let hidden = splitPartner?.peek?.tab, hidden.isLoaded {
            if places >= Self.liveTabLimit { hidden.unload() } else { places += 1 }
        }
        let others = tabs
            .filter { $0.isLoaded && !$0.isBlank && !visibleIDs.contains($0.id) }
            .sorted { $0.recency > $1.recency }
        for tab in others {
            if places >= Self.liveTabLimit || now.timeIntervalSince(tab.lastViewed) > Self.idleLimit {
                tab.unload()
                continue
            }
            places += 1
            if let peekTab = tab.peek?.tab, peekTab.isLoaded {
                if places >= Self.liveTabLimit { peekTab.unload() } else { places += 1 }
            }
        }
    }

    /// iOS says memory is short: keep only what's being looked at.
    func unloadBackgroundTabs() {
        let visibleIDs = Set(visibleTabs.map(\.id))
        for tab in allTabs where !visibleIDs.contains(tab.id) {
            tab.unload()
        }
        splitPartner?.peek?.tab.unload()
        CardThumbnails.shared.removeAll()
        // Saving also lets go of the unloaded tabs' pictures.
        save()
    }

    private func markUsed(_ tab: Tab) {
        recencyClock += 1
        tab.recency = recencyClock
    }

    func archiveInactiveTabs(now: Date = .now) {
        let settings = AppSettings.shared
        guard !isRestoringSession, settings.autoArchiveTabs else { return }
        // The other page of a split on screen is in use as well.
        let partnerID = normalSplits.first { $0.contains(normalSelectedID) }?.other(than: normalSelectedID)
        let closing = normalTabs.filter {
            $0.id != partnerID && Self.shouldAutoArchive($0, selectedID: normalSelectedID, days: settings.autoArchiveDays, now: now)
        }
        guard !closing.isEmpty else { return }
        let ids = Set(closing.map(\.id))
        let entries = archivedTabs.filter { !ids.contains($0.id) }
            + closing.map { TabPersistence.archivedEntry(for: $0, at: now, reason: .inactive) }
        guard (try? TabPersistence.archive(closing, among: normalTabs, selectedID: normalSelectedID, splits: normalSplits, list: entries)) != nil
        else { return }

        normalTabs.removeAll { ids.contains($0.id) }
        for tab in closing { tab.teardown() }
        archivedTabs = entries
        save()
    }

    func restoreArchived(_ entry: ArchivedTab, inBackground: Bool) throws {
        guard space == .normal else { return }
        if let existing = tabs.first(where: { $0.id == entry.id }) {
            if !inBackground { select(existing) }
        } else {
            let tab = try TabPersistence.restoreArchived(entry)
            // Picked from the archive it comes back on its own; only Undo
            // brings back the split it was closed with.
            splits.removeAll { $0.contains(tab.id) }
            tab.lastOpenedAt = .now
            watch([tab])
            tabs.append(tab)
            markUsed(tab)
            if inBackground {
                if let current = selectedTab { markUsed(current) }
            } else {
                select(tab)
            }
        }
        save()
        try forgetArchived(entry, reopened: true)
    }

    func deleteArchived(_ entry: ArchivedTab) throws {
        try forgetArchived(entry)
    }

    private func forgetArchived(_ entry: ArchivedTab, reopened: Bool = false) throws {
        let remaining = archivedTabs.filter { $0.id != entry.id }
        try TabPersistence.removeArchived(entry, list: remaining, reopened: reopened)
        archivedTabs = remaining
        recentlyClosed.removeAll { $0 == entry.id }
    }

    /// Brings back the tab closed last. With only a blank tab open it takes
    /// the blank one's place and becomes current; otherwise it returns in
    /// the background, like "Open in Background" in the archive.
    /// Undo works from disk in the background; `finish` runs once the tab
    /// is back (or couldn't be). Each tap takes the next tab at once, so
    /// quick taps never bring back the same one twice.
    /// Two pages closed together as a split come back together.
    func undoClose(then finish: @escaping @MainActor () -> Void = {}) {
        guard space == .normal else { return finish() }
        let count = lastTwoClosedAreASplit ? 2 : 1
        if isRestoringSession {
            // The archive isn't loaded yet. The tabs this tap brings back
            // are taken now, so later closes and the offer running out
            // can't change them, and come back once it is.
            let taken = recentlyClosed.suffix(count).reversed().map {
                (id: $0, revision: closedPictureRevisions.removeValue(forKey: $0))
            }
            guard !taken.isEmpty else { return finish() }
            recentlyClosed.removeLast(taken.count)
            if recentlyClosed.isEmpty { undoExpiry?.cancel() }
            undosWhileRestoring.append { [weak self] in
                guard let self else { return finish() }
                for (index, closed) in taken.enumerated() {
                    let done = index == taken.count - 1 ? finish : {}
                    if !bringBackClosed(closed.id, snapshotRevision: closed.revision, then: done) { done() }
                }
            }
            return
        }
        if count == 2 { undoLastClose {} }
        undoLastClose(then: finish)
    }

    /// Two pages closed together as a split, closed last.
    private var lastTwoClosedAreASplit: Bool {
        guard recentlyClosed.count > 1, let last = recentlyClosed.last else { return false }
        let before = recentlyClosed[recentlyClosed.count - 2]
        return splits.contains { $0.contains(last) && $0.contains(before) }
    }

    private func undoLastClose(then finish: @escaping @MainActor () -> Void) {
        while let id = recentlyClosed.popLast() {
            guard archivedTabs.contains(where: { $0.id == id }) else { continue }
            let revision = closedPictureRevisions.removeValue(forKey: id)
            if recentlyClosed.isEmpty { undoExpiry?.cancel() }
            bringBackClosed(id, snapshotRevision: revision, then: finish)
            return
        }
        undoExpiry?.cancel()
        finish()
    }

    /// Brings a closed tab back from the archive; false if it isn't there.
    @discardableResult
    private func bringBackClosed(
        _ id: ArchivedTab.ID, snapshotRevision revision: Int?, then finish: @escaping @MainActor () -> Void
    ) -> Bool {
        guard let entry = archivedTabs.first(where: { $0.id == id }) else { return false }
        TabPersistence.restoreArchivedInBackground(entry, snapshotRevision: revision) { [weak self] tab in
            if let self {
                if let tab {
                    self.bringBack(tab, from: entry)
                } else if self.archivedTabs.contains(where: { $0.id == id }) {
                    // Its files couldn't be copied back: offer Undo again.
                    self.closedForUndo(id)
                    if let revision { self.closedPictureRevisions[id] = revision }
                }
            }
            finish()
        }
        return true
    }

    /// Puts an undone tab back, unless the archive let go of it meanwhile.
    private func bringBack(_ tab: Tab, from entry: ArchivedTab) {
        // The very entry Undo started from: not one from a later close.
        guard archivedTabs.contains(where: { $0.id == entry.id && $0.archivedAt == entry.archivedAt }),
              !normalTabs.contains(where: { $0.id == tab.id }) else {
            TabPersistence.releaseFiles(of: tab.id)
            return
        }
        let remaining = archivedTabs.filter { $0.id != entry.id }
        archivedTabs = remaining
        tab.lastOpenedAt = .now
        // The session is saved with the tab before the archive lets go of
        // it, so it is never in neither.
        rejoin(tab)
        TabPersistence.removeArchivedInBackground(entry, list: remaining)
    }

    /// A tab coming back to the normal tabs. With only blank tabs there it
    /// takes their place and becomes current; otherwise it returns in the
    /// background, like "Open in Background" in the archive.
    private func rejoin(_ tab: Tab) {
        let blanks = normalTabs.filter(\.isBlank)
        let replacingBlank = blanks.count == normalTabs.count
        watch([tab])
        normalTabs.append(tab)
        markUsed(tab)
        if replacingBlank {
            normalSelectedID = tab.id
            normalTabs.removeAll { $0.isBlank }
            for blank in blanks { blank.teardown() }
            // It is the page on screen now (unless the incognito window is).
            if space == .normal {
                tab.activate()
                tab.peek?.tab.activate()
            }
        } else if let current = normalTabs.first(where: { $0.id == normalSelectedID }) {
            markUsed(current)
        }
        // It may complete the split on screen.
        if space == .normal { splitPartner?.activate() }
        save()
    }

    private func closedForUndo(_ id: ArchivedTab.ID) {
        recentlyClosed.removeAll { $0 == id }
        recentlyClosed.append(id)
        undoExpiry?.cancel()
        undoExpiry = Task { [weak self] in
            try? await Task.sleep(for: Self.undoWindow)
            guard !Task.isCancelled else { return }
            self?.recentlyClosed = []
            self?.closedPictureRevisions = [:]
        }
    }

    static func shouldAutoArchive(_ tab: Tab, selectedID: Tab.ID, days: Int, now: Date) -> Bool {
        days > 0 && !tab.isBlank && !tab.isIncognito && tab.id != selectedID
            && now.timeIntervalSince(tab.lastOpenedAt) >= Double(days) * 24 * 60 * 60
    }

    /// Opens whatever the user typed (a URL or a search) in a new tab.
    /// Reuses a blank tab only when its privacy matches the requested mode.
    /// Without an explicit mode, new tabs inherit the current tab's privacy.
    func open(_ input: String, isIncognito: Bool? = nil) {
        open(SearchSubmission(text: input), isIncognito: isIncognito)
    }

    /// Opens a resolved submission in a compatible blank tab or a new tab, retaining its search provider.
    func open(_ submission: SearchSubmission, isIncognito: Bool? = nil) {
        let interval = PerformanceTrace.signposter.beginInterval("New tab submission")
        defer { PerformanceTrace.signposter.endInterval("New tab submission", interval) }
        InteractionBudget.shared.interacted()
        guard let url = submission.resolvedURL else { return }
        // Everything opened inside the incognito window is private.
        let privateMode = space == .incognito || (isIncognito ?? selectedTab?.isIncognito ?? false)

        if let current = selectedTab, current.isBlank, current.isIncognito == privateMode {
            current.lastOpenedAt = .now
            current.load(url, input: submission.text, providerID: submission.providerID)
        } else {
            // Navigation never waits for a picture. Cards use a cached image
            // or a placeholder until a later idle capture.
            let tab = makeTab(url: url, input: submission.text, providerID: submission.providerID, isIncognito: privateMode)
            watch([tab])
            selectedTab?.lastViewed = .now
            selectedTab?.lastOpenedAt = .now
            tabs.append(tab)
            // The new page takes the whole screen, or this one's half of it.
            if let partner = splitPartner { leaveScreen(partner) }
            selectedTabID = tab.id
            markUsed(tab)
            enforceMemoryPolicy()
        }
        scheduleSave()
    }

    /// Starts a private search without copying the previous tab's address.
    func newIncognitoTab() {
        let tab = makeTab(isIncognito: true)
        watch([tab])
        tabs.append(tab)
        select(tab)
    }

    /// A new tab for the space being shown: in the incognito window it joins
    /// the window's session.
    private func makeTab(url: URL? = nil, input: String? = nil, providerID: String? = nil, isIncognito: Bool) -> Tab {
        Tab(url: url, input: input, providerID: providerID, isIncognito: isIncognito, session: space == .incognito ? incognitoWindow?.session : nil)
    }

    /// Opens `url` in a new tab behind the current one, which stays showing.
    func openInBackground(_ url: URL) {
        let tab = makeTab(url: url, isIncognito: selectedTab?.isIncognito ?? false)
        watch([tab])
        tabs.append(tab)
        markUsed(tab)
        if let current = selectedTab { markUsed(current) }
        enforceMemoryPolicy()
        scheduleSave()
    }

    /// Adopt the preview's actual tab and web view, preserving page state.
    func adoptPreview(_ tab: Tab, inBackground: Bool) {
        guard !tabs.contains(where: { $0.id == tab.id }) else { return }
        tab.lastOpenedAt = .now
        watch([tab])
        tabs.append(tab)
        markUsed(tab)
        if inBackground {
            // Keep the visible page last in the switcher's recency order.
            if let current = selectedTab { markUsed(current) }
            // It was showing as a preview; now it's behind the current tab.
            tab.setOnScreen(false)
        } else {
            selectedTab?.lastViewed = .now
            selectedTab?.lastOpenedAt = .now
            // The new page takes the whole screen, or this one's half of it.
            if let partner = splitPartner { leaveScreen(partner) }
            selectedTabID = tab.id
        }
        enforceMemoryPolicy()
        scheduleSave()
    }

    /// Applies the Shorts hiding setting to every tab that has a live web view.
    /// Tabs that load later pick it up when their web view is created.
    func applyShortsSetting(_ enabled: Bool) {
        for tab in liveTabs {
            tab.setHidesShorts(enabled)
        }
    }

    /// Applies the "open Shorts as videos" setting the same way.
    func applyOpensShortsAsVideosSetting(_ enabled: Bool) {
        for tab in liveTabs {
            tab.setOpensShortsAsVideos(enabled)
        }
    }

    /// Tells every tab whether its page is on screen: the app is open, search
    /// isn't covering the pages, and it's the current tab, the one sharing a
    /// split with it, or the current tab's held-link preview.
    func updatePagesOnScreen(pagesAreShowing: Bool) {
        let showing = Set(visibleTabs.map(\.id) + [selectedTab?.peek?.tab.id].compactMap { $0 })
        // Every tab, loaded or not: a tab remembers it, and tells its page
        // once one loads.
        for tab in allTabs.flatMap({ [$0] + ($0.peek.map { [$0.tab] } ?? []) }) {
            tab.setOnScreen(pagesAreShowing && showing.contains(tab.id))
        }
    }

    /// Applies the YouTube countdown settings the same way.
    func applySpeedBumpSettings(_ settings: YouTubeSpeedBumps.Settings?) {
        for tab in liveTabs {
            tab.setSpeedBumps(settings)
        }
    }

    /// Applies the Instagram settings and reel count the same way. Only
    /// Incognito tabs learn which reels were counted in Incognito.
    func applyInstagramSettings(_ settings: AppSettings) {
        for tab in liveTabs {
            tab.setInstagram(InstagramLimits.pageSettings(settings, budget: DailyBudget.reels, isPrivate: tab.isIncognito))
        }
    }

    /// Applies the X post limit and count the same way.
    func applyXPostLimit(_ settings: AppSettings) {
        for tab in liveTabs {
            tab.setXPostLimit(XPostLimit.pageSettings(settings, budget: DailyBudget.xPosts, isPrivate: tab.isIncognito))
        }
    }

    /// Applies the Reddit pop-up setting to every tab that has a live web view.
    func applyRedditPromptSetting(_ enabled: Bool) {
        for tab in liveTabs {
            tab.setBlocksRedditPrompt(enabled)
        }
    }

    func applyKeepsXInBrowserSetting(_ enabled: Bool) {
        for tab in liveTabs {
            tab.setKeepsXInBrowser(enabled)
        }
    }

    /// Applies the YouTube top bar settings to every tab with a live page.
    func applyYouTubeSettings(_ settings: AppSettings) {
        for tab in liveTabs {
            tab.applyYouTubeSettings(settings)
        }
    }

    /// The skip sponsors switch changed.
    func applySponsorSetting() {
        for tab in liveTabs {
            tab.sponsorSettingChanged()
        }
    }

    /// Makes `tab` the current tab. If its video is in picture in picture, the
    /// video comes back into the page, unless the caller says it's already
    /// doing that.
    func select(_ tab: Tab, exitingPictureInPicture: Bool = true) {
        // Moving between the two pages of a split leaves both as they are.
        let wasVisible = visibleTabs
        for leaving in wasVisible where !sharesScreen(leaving.id, with: tab.id) { leaveScreen(leaving) }
        if tab.id != selectedTabID { selectedTab?.peek?.tab.answerDialog(.cancel) }
        for tab in wasVisible {
            tab.lastViewed = .now
            tab.lastOpenedAt = .now
        }
        // Bring the page back if it had been unloaded.
        tab.activate()
        tab.peek?.tab.activate()
        selectedTabID = tab.id
        splitPartner?.activate()
        for arriving in visibleTabs {
            arriving.lastOpenedAt = .now
            if exitingPictureInPicture, !wasVisible.contains(where: { $0.id == arriving.id }) {
                arriving.exitPictureInPicture()
            }
        }
        markUsed(tab)
        enforceMemoryPolicy()
        scheduleSave()
    }

    /// A page left behind goes quiet, and can't wait on a dialog nobody can see.
    private func leaveScreen(_ tab: Tab) {
        tab.lastViewed = .now
        tab.pauseVideos()
        tab.answerDialog(.cancel)
    }

    // MARK: - Split screen

    /// The split a tab is part of, whether it's on screen or not.
    func split(of id: Tab.ID) -> TabSplit? {
        guard let split = splits.first(where: { $0.contains(id) }),
              tabs.contains(where: { $0.id == split.top }),
              tabs.contains(where: { $0.id == split.bottom }) else { return nil }
        return split
    }

    /// The split on screen, if the current tab is in one.
    var visibleSplit: TabSplit? { split(of: selectedTabID) }

    /// The page sharing the screen with the current tab.
    var splitPartner: Tab? {
        guard let id = visibleSplit?.other(than: selectedTabID) else { return nil }
        return tabs.first { $0.id == id }
    }

    /// What's on screen: the current tab, then the one sharing it, if any.
    var visibleTabs: [Tab] { [selectedTab, splitPartner].compactMap { $0 } }

    /// The tab and the one it shares the screen with.
    func sharesScreen(_ id: Tab.ID, with other: Tab.ID) -> Bool {
        id == other || split(of: other)?.contains(id) == true
    }

    /// Both need a page, and a private page never sits beside a normal one. An
    /// open menu can outlive the tab it's about, so that may be gone.
    func canSplit(with tab: Tab) -> Bool {
        guard let current = selectedTab, current.id != tab.id,
              tabs.contains(where: { $0.id == tab.id }) else { return false }
        return !current.isBlank && !tab.isBlank && current.isIncognito == tab.isIncognito
            && split(of: current.id)?.contains(tab.id) != true
    }

    /// The last used tab that could join the current one. Not one from another
    /// split, which would break that one up.
    var splitCandidate: Tab? {
        tabsByRecency.last { split(of: $0.id) == nil && canSplit(with: $0) }
    }

    /// Puts `tab` below the current one and makes it current. If the screen is
    /// split already, it replaces the other page.
    func openSplit(with tab: Tab) {
        guard canSplit(with: tab), let current = selectedTab else { return }
        join(tab, to: current)
        select(tab)
        tab.exitPictureInPicture()
    }

    /// The current tab's held link becomes the page below it.
    func adoptPreviewInSplit(_ page: Tab) {
        guard let current = selectedTab else { return }
        adoptPreview(page, inBackground: false)
        pairWithCurrent(current)
    }

    /// Puts a page that has just become current below the one before it.
    func pairWithCurrent(_ previous: Tab) {
        guard let current = selectedTab, canSplit(with: previous) else { return }
        join(current, to: previous)
        previous.activate()
        enforceMemoryPolicy()
        scheduleSave()
    }

    private func join(_ new: Tab, to current: Tab) {
        var joined = TabSplit(top: current.id, bottom: new.id)
        if let old = split(of: current.id) {
            joined = old
            if old.top == current.id { joined.bottom = new.id } else { joined.top = new.id }
            if let replaced = tabs.first(where: { $0.id == old.other(than: current.id) }) { leaveScreen(replaced) }
        }
        splits.removeAll { $0.contains(current.id) || $0.contains(new.id) }
        splits.append(joined)
    }

    /// The other page of the split was touched: the bar is now about it.
    func focusSplitPage(_ tab: Tab) {
        guard tab.id == splitPartner?.id else { return }
        // The keyboard belongs to the page it was typing in.
        selectedTab?.webView?.endEditing(true)
        select(tab)
    }

    func swapSplit() {
        guard let split = visibleSplit, let index = splits.firstIndex(of: split) else { return }
        splits[index].swap()
        scheduleSave()
    }

    func resizeSplit(topShare: Double) {
        guard let split = visibleSplit, let index = splits.firstIndex(of: split) else { return }
        splits[index].topShare = topShare
        scheduleSave()
    }

    /// Ends the split `tab` is in; both stay open as tabs. If it's the one on
    /// screen, `tab` stays there.
    func endSplit(keeping tab: Tab) {
        guard let split = split(of: tab.id) else { return }
        let partner = split == visibleSplit ? tabs.first { $0.id == split.other(than: tab.id) } : nil
        splits.removeAll { $0 == split }
        if let partner {
            leaveScreen(partner)
            if selectedTabID != tab.id { select(tab) }
        }
        enforceMemoryPolicy()
        scheduleSave()
    }

    // MARK: - Closing

    /// Closes a tab. Returns true if that was the last one and a fresh blank
    /// tab had to take its place (the app is never left without a tab).
    @discardableResult
    func close(_ tab: Tab) -> Bool {
        guard tabs.contains(where: { $0.id == tab.id }) else { return false }
        archiveClosed([tab])
        return remove(tab)
    }

    /// The rest of closing a tab, once the archive has it.
    private func remove(_ tab: Tab) -> Bool {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return false }
        let wasSelected = tab.id == selectedTabID
        let partner = split(of: tab.id).flatMap { split in tabs.first { $0.id == split.other(than: tab.id) } }

        tabs.remove(at: index)
        if closedWhileRestoring.contains(where: { $0 === tab }) { tab.unload() } else { tab.teardown() }

        if tabs.isEmpty {
            // The last incognito tab closing closes the window itself.
            if space == .incognito {
                closeIncognito()
                return false
            }
            replaceWithBlankTab()
            scheduleSave()
            return true
        }
        if wasSelected, let previous = partner ?? tabs.max(by: { $0.recency < $1.recency }) {
            // Fall back to the page beside it, or the tab you were on before.
            previous.activate()
            previous.lastOpenedAt = .now
            selectedTabID = previous.id
            splitPartner?.activate()
            enforceMemoryPolicy()
        }
        scheduleSave()
        return false
    }

    /// Closes what a switcher card stands for: the tab, and the one sharing a
    /// split with it. Returns the same as `close`.
    @discardableResult
    func closeCard(of tab: Tab) -> Bool {
        guard let split = split(of: tab.id),
              let partner = tabs.first(where: { $0.id == split.other(than: tab.id) }) else { return close(tab) }
        archiveClosed([partner, tab])
        _ = remove(partner)
        return remove(tab)
    }

    /// Tabs you close are kept in the archive. Blank tabs have nothing to
    /// keep and incognito tabs are never written to disk. Tabs closed together
    /// are filed together: the archive gets all of them, or none.
    private func archiveClosed(_ closing: [Tab]) {
        guard space == .normal else { return }
        let closing = closing.filter { !$0.isBlank && !$0.isIncognito }
        guard !closing.isEmpty else { return }
        if isRestoringSession {
            // The archive isn't loaded yet; they're filed once it is.
            closedWhileRestoring += closing
        } else {
            fileClosed(closing, among: normalTabs)
        }
        for tab in closing {
            closedPictureRevisions[tab.id] = tab.snapshotRevision
            closedForUndo(tab.id)
        }
    }

    /// Files closed tabs in the archive. `tabs` are the tabs to save with
    /// them, the closed ones included, so their files are current.
    private func fileClosed(_ closing: [Tab], among tabs: [Tab]) {
        let closed = closing.map {
            (entry: TabPersistence.archivedEntry(for: $0, at: .now, reason: .closed), revision: $0.snapshotRevision)
        }
        let ids = Set(closing.map(\.id))
        archivedTabs = archivedTabs.filter { !ids.contains($0.id) } + closed.map(\.entry)
        TabPersistence.archiveInBackground(closing, among: tabs, selectedID: normalSelectedID, splits: normalSplits, list: archivedTabs) { [weak self] in
            for (entry, revision) in closed { self?.archiveFailed(entry, snapshotRevision: revision) }
        }
    }

    /// The archive is loaded: tabs closed meanwhile go in it, and Undo taps
    /// made meanwhile run.
    private func fileClosedWhileRestoring() {
        let closing = closedWhileRestoring
        closedWhileRestoring = []
        if !closing.isEmpty {
            fileClosed(closing, among: normalTabs + closing)
            for tab in closing { tab.teardown() }
        }
        let undos = undosWhileRestoring
        undosWhileRestoring = []
        for undo in undos { undo() }
    }

    /// The archive couldn't be written, so the tab wasn't really kept:
    /// it's put back among the open tabs from its own files.
    private func archiveFailed(_ entry: ArchivedTab, snapshotRevision: Int) {
        archivedTabs.removeAll { $0.id == entry.id }
        // A later close may have written a list that still names it.
        TabPersistence.saveArchiveListInBackground(archivedTabs)
        recentlyClosed.removeAll { $0 == entry.id }
        closedPictureRevisions[entry.id] = nil
        guard !normalTabs.contains(where: { $0.id == entry.id }) else { return }
        rejoin(TabPersistence.reopen(entry.tab, snapshotRevision: snapshotRevision))
        reopenedCount += 1
    }

    private func replaceWithBlankTab() {
        let blank = Tab()
        watch([blank])
        tabs = [blank]
        selectedTabID = blank.id
        markUsed(blank)
    }

    // MARK: - The incognito window

    enum IncognitoEntry: Equatable {
        /// You are in the window.
        case entered
        /// Tabs are waiting in the locked window: ask whether to continue
        /// them (`continueIncognito`, which needs Face ID) or start over
        /// (`startFreshIncognito`, which needs nothing, as it destroys them).
        case needsChoice
    }

    /// Goes into the incognito window, unless it has tabs in it: those are
    /// locked, and the choice is up to the caller.
    func enterIncognito() -> IncognitoEntry {
        guard space == .normal else { return .entered }
        if incognitoWindow?.hasContent == true { return .needsChoice }
        if incognitoWindow == nil { incognitoWindow = IncognitoWindow() }
        switchSpace(to: .incognito)
        return .entered
    }

    enum IncognitoUnlock: Equatable {
        case entered
        /// You are still outside. A message says why, or none if you cancelled.
        case denied(String?)
    }

    /// Opens the locked window's tabs, once the person holding the phone has
    /// proved who they are.
    func continueIncognito(using authenticator: some IncognitoAuthenticating) async -> IncognitoUnlock {
        guard space == .normal, incognitoWindow != nil else { return .entered }
        if let failure = await authenticator.authenticate() {
            return .denied(failure.isEmpty ? nil : failure)
        }
        // The window may have been closed while the prompt was up.
        guard space == .normal, incognitoWindow != nil else { return .entered }
        switchSpace(to: .incognito)
        return .entered
    }

    func startFreshIncognito() {
        guard let window = incognitoWindow else { return }
        window.reset()
        switchSpace(to: .incognito)
    }

    /// Back to the normal tabs. The window stays, locked, unless nothing was
    /// opened in it.
    func leaveIncognito() {
        guard space == .incognito else { return }
        switchSpace(to: .normal)
        if incognitoWindow?.hasContent == false { closeIncognito() }
    }

    /// Closes every incognito tab and forgets what they stored.
    func closeIncognito() {
        if space == .incognito { switchSpace(to: .normal) }
        incognitoWindow?.close()
        incognitoWindow = nil
    }

    private func switchSpace(to newSpace: Space) {
        guard newSpace != space else { return }
        for leaving in visibleTabs { leaveScreen(leaving) }
        selectedTab?.peek?.tab.answerDialog(.cancel)
        slide = nil
        if space == .incognito {
            // Nothing of a locked window stays on screen or playing.
            for tab in tabs { tab.unload() }
            incognitoWindow?.didLeave()
        }
        space = newSpace
        if newSpace == .incognito { incognitoWindow?.didEnter() }
        if let entering = selectedTab {
            entering.activate()
            entering.peek?.tab.activate()
            entering.lastOpenedAt = .now
            splitPartner?.activate()
        }
        enforceMemoryPolicy()
    }
}
