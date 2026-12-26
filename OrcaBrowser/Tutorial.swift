import Foundation

/// Gives someone new a plain browser. Some switches start on because their
/// owner wants them (waits on YouTube, reel and post limits); on a new install they
/// start off and the setup screen offers them. An install that was already in
/// use keeps everything as it was.
enum FirstRun {
    static let needsSetupKey = "needsSetup"

    /// Runs before the settings are first read. Only the first launch of a
    /// build that has this decides; later ones leave the answer alone.
    static func prepare(_ defaults: UserDefaults, languages: [String] = Locale.preferredLanguages) {
        guard defaults.object(forKey: needsSetupKey) == nil else { return }
        // Every launch saves this one, so without it the app has never run.
        let isNew = defaults.object(forKey: AppSettings.textDictationProviderKey) == nil
        defaults.set(isNew, forKey: needsSetupKey)
        guard isNew else { return }
        defaults.set(false, forKey: AppSettings.slowsDownYouTubeKey)
        defaults.set(false, forKey: AppSettings.limitsReelsKey)
        defaults.set(false, forKey: AppSettings.instagramFollowingOnlyKey)
        defaults.set(false, forKey: AppSettings.limitsXPostsKey)
        defaults.set(false, forKey: AppSettings.showsAddToPlayKey)
        // Left unset, it would follow Hide Shorts on the next launch.
        defaults.set(false, forKey: AppSettings.opensShortsAsVideosKey)
        defaults.set(languages.first?.hasPrefix("en") ?? true, forKey: AppSettings.googleInEnglishKey)
    }
}

/// The setup screen, then a few things to try on the real app. A step ends
/// when it has been done, so every place that does one reports it here with
/// `did(_:)`; reports for any other step are ignored.
@MainActor
@Observable
final class Tutorial {
    static let shared = Tutorial()

    enum Step: CaseIterable {
        case search, quickSearch, links, tabs, voice
    }

    enum Stage: Equatable {
        case setup
        case step(Step)
        /// The list of things that don't need practice.
        case more
    }

    /// What the quick search step offers to copy.
    static let example = "how do orcas sleep"

    private(set) var stage: Stage?
    /// The example was copied, so the quick search step moves on to using it.
    private(set) var hasCopiedExample = false
    /// Off where this device or language can't turn speech into text.
    @ObservationIgnored private var canUseVoice = true
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var steps: [Step] { Step.allCases.filter { $0 != .voice || canUseVoice } }

    var step: Step? {
        if case .step(let step) = stage { step } else { nil }
    }

    /// Shows the setup screen on a new install, until it has been answered.
    func startIfNeeded() {
        guard stage == nil, defaults.bool(forKey: FirstRun.needsSetupKey) else { return }
        start()
    }

    func start() {
        hasCopiedExample = false
        stage = .setup
        Task { setCanUseVoice(await VoiceSearch.isSupported()) }
    }

    func setCanUseVoice(_ value: Bool) {
        canUseVoice = value
        if !value, step == .voice { stage = .more }
    }

    /// Leaves the setup screen. It doesn't come back by itself from here on,
    /// even if the app is closed halfway through the steps.
    func finishSetup(showingSteps: Bool) {
        defaults.set(false, forKey: FirstRun.needsSetupKey)
        stage = showingSteps ? .step(steps[0]) : nil
    }

    func did(_ step: Step) {
        guard stage == .step(step) else { return }
        next()
    }

    /// On to the next step, whether or not this one was done.
    func next() {
        guard let step, let index = steps.firstIndex(of: step) else { return }
        stage = index + 1 < steps.count ? .step(steps[index + 1]) : .more
    }

    func end() { stage = nil }

    func copyExample() {
        ClipboardCache.shared.copy(text: Self.example)
        hasCopiedExample = true
        // For search that is already open. It's our own copy, so reading it
        // doesn't ask, and the clipboard's count may only go up after this.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { ClipboardCache.shared.refresh(userInitiated: true) }
        }
    }

    #if DEBUG
    /// Simulator screenshots: `-debugTutorial links` (or `setup`, `more`,
    /// `switcher`) opens the app there.
    func jumpForDebugging() {
        guard let name = defaults.string(forKey: "debugTutorial") else { return }
        switch name {
        case "setup": stage = .setup
        case "more": stage = .more
        case "switcher": stage = .step(.tabs)
        default: if let step = Step.allCases.first(where: { "\($0)" == name }) { stage = .step(step) }
        }
    }
    #endif
}
