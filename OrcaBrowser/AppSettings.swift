import Foundation

/// The user's preferences, saved between launches.
///
/// Shared, because tabs read `hideShorts` and `opensShortsAsVideos` when they create a web view and the
/// settings page writes it.
@Observable
final class AppSettings {
    static let shared = {
        FirstRun.prepare(.standard)
        return AppSettings()
    }()
    @ObservationIgnored private let defaults: UserDefaults
    private static let voiceQueryOptionsKey = "voiceQueryOptions"

    /// The voice layout, as the sites that use voice. Changes go back into
    /// the shared list of sites.
    var voiceQueryOptions: VoiceQueryOptions {
        get { searchSites.voiceOptions }
        set { searchSites.apply(newValue) }
    }

    private static let openAIDictationKey = "openAIDictation"
    private static let textDictationKey = "openAITextDictation"
    private static let showsDictationMicKey = "showsDictationMic"

    /// Shows the mic that dictates into any text field. On by default.
    var showsDictationMic: Bool {
        didSet { defaults.set(showsDictationMic, forKey: Self.showsDictationMicKey) }
    }

    /// What to try with OpenAI dictation: standard or live, and the prompt,
    /// keywords and delay that go with it.
    var openAIDictation: OpenAIDictationOptions {
        didSet {
            if let data = try? JSONEncoder().encode(openAIDictation) {
                defaults.set(data, forKey: Self.openAIDictationKey)
            }
        }
    }

    var textDictation: OpenAIDictationOptions {
        didSet {
            if let data = try? JSONEncoder().encode(textDictation) {
                defaults.set(data, forKey: Self.textDictationKey)
            }
        }
    }

    private static let hideShortsKey = "hideShorts"
    static let opensShortsAsVideosKey = "opensShortsAsVideos"
    private static let showsPlaybackBarKey = "showsPlaybackBar"
    private static let showsSiteVideoBarKey = "showsSiteVideoBar"
    static let showsAddToPlayKey = "showsAddToPlay"
    private static let playTagsKey = "playTags"
    private static let hasFetchedPlayTagsKey = "hasFetchedPlayTags"
    private static let hidesOpenAppKey = "hidesOpenApp"
    private static let showsSponsorSkipKey = "showsSponsorSkip"
    private static let showsHeaderToolsKey = "showsHeaderTools"
    static let slowsDownYouTubeKey = "slowsDownYouTube"
    private static let speedBumpsKey = "speedBumps.v1"
    static let limitsReelsKey = "limitsReels"
    private static let reelLimitKey = "reelLimit"
    static let instagramFollowingOnlyKey = "instagramFollowingOnly"
    static let limitsXPostsKey = "limitsXPosts"
    private static let xPostLimitKey = "xPostLimit"
    private static let blockAdsKey = "blockAds"
    private static let blockTrackersKey = "blockTrackers"
    private static let blockCookieBannersKey = "blockCookieBanners"
    static let googleInEnglishKey = "googleInEnglish"
    private static let rejectConsentKey = "rejectConsent"
    private static let blockRedditPromptKey = "blockRedditPrompt"
    private static let keepsXInBrowserKey = "keepsXInBrowser"
    private static let voiceSearchProviderKey = "voiceSearchProvider"
    static let textDictationProviderKey = "textDictationProvider"
    private static let allowsPageDialogsKey = "allowsPageDialogs"
    private static let showDebugStatsKey = "showDebugStats"
    private static let autoArchiveTabsKey = "autoArchiveTabs"
    private static let autoArchiveDaysKey = "autoArchiveDays"
    private static let searchSuggestionsKey = "searchSuggestions"

    var searchSuggestions: Bool {
        didSet { defaults.set(searchSuggestions, forKey: Self.searchSuggestionsKey) }
    }

    private static let suggestionLookKey = "suggestionLook"

    /// Which layout the search screen uses: One panel or Floating.
    var suggestionLook: SuggestionLook {
        didSet { defaults.set(suggestionLook.rawValue, forKey: Self.suggestionLookKey) }
    }

    private static let savesClipboardHistoryKey = "savesClipboardHistory"
    private static let showsArchiveButtonKey = "showsArchiveButton"

    /// Shows the archive.ph button on pages that look like articles. On by
    /// default; the site menu offers archive.ph on every page either way.
    var showsArchiveButton: Bool {
        didSet { defaults.set(showsArchiveButton, forKey: Self.showsArchiveButtonKey) }
    }

    /// Remembers everything copied in the app and whatever is on the
    /// clipboard when it opens. On by default.
    var savesClipboardHistory: Bool {
        didSet {
            defaults.set(savesClipboardHistory, forKey: Self.savesClipboardHistoryKey)
            clipboardHistorySwitched.mark()
        }
    }

    /// Marks each switch, so a clipboard read that began before can't save
    /// what was already on the clipboard then.
    @ObservationIgnored private(set) var clipboardHistorySwitched = ClipboardHistoryReset()

    var autoArchiveTabs: Bool {
        didSet { defaults.set(autoArchiveTabs, forKey: Self.autoArchiveTabsKey) }
    }

    var autoArchiveDays: Int {
        didSet { defaults.set(autoArchiveDays, forKey: Self.autoArchiveDaysKey) }
    }

    // The older separate lists stay where they are, so an older build still finds them.
    private static let legacySearchProvidersKey = "searchProviders.v1"
    private static let searchSitesKey = "searchSites.v1"

    /// Every place a search can go, for typing and for voice.
    var searchSites: SearchSitePreferences {
        didSet {
            if let data = try? JSONEncoder().encode(searchSites) {
                defaults.set(data, forKey: Self.searchSitesKey)
            }
        }
    }

    /// The sites with shortcuts, in typing form. Sites not used for typing are
    /// included but switched off, so their shortcuts stay reserved.
    var searchProviders: [SearchProvider] {
        searchSites.sites.filter { !$0.shortcuts.isEmpty }.map(\.provider)
    }

    var voiceSearchProvider: VoiceSearchProvider {
        didSet { defaults.set(voiceSearchProvider.rawValue, forKey: Self.voiceSearchProviderKey) }
    }

    /// The speech recognition for the mic that types into text fields, chosen
    /// apart from voice search. Starts out as voice search's choice.
    var textDictationProvider: VoiceSearchProvider {
        didSet { defaults.set(textDictationProvider.rawValue, forKey: Self.textDictationProviderKey) }
    }

    /// Shows the FPS and memory indicator in the bottom bar. On by default.
    var showDebugStats: Bool {
        didSet { defaults.set(showDebugStats, forKey: Self.showDebugStatsKey) }
    }

    /// Hides YouTube Shorts in every tab. Off by default.
    var hideShorts: Bool {
        didSet { defaults.set(hideShorts, forKey: Self.hideShortsKey) }
    }

    /// Opens Shorts links as regular videos. Off by default.
    var opensShortsAsVideos: Bool {
        didSet { defaults.set(opensShortsAsVideos, forKey: Self.opensShortsAsVideosKey) }
    }

    /// Shows the playback controls above the bottom bar on YouTube watch
    /// pages and pages with a YouTube player in them. On by default.
    var showsPlaybackBar: Bool {
        didSet { defaults.set(showsPlaybackBar, forKey: Self.showsPlaybackBarKey) }
    }

    /// Shows the playback controls for videos on sites other than YouTube.
    /// On by default.
    var showsSiteVideoBar: Bool {
        didSet { defaults.set(showsSiteVideoBar, forKey: Self.showsSiteVideoBarKey) }
    }

    func showsBar(for state: PlaybackControl.State) -> Bool {
        state.isAvailable && (state.isSite ? showsSiteVideoBar : showsPlaybackBar)
    }

    /// Offers to skip a video's sponsored segment while it plays, from
    /// SponsorBlock's list. On by default.
    var showsSponsorSkip: Bool {
        didSet { defaults.set(showsSponsorSkip, forKey: Self.showsSponsorSkipKey) }
    }

    /// Offers to add YouTube videos to Play. Needs that app and two shortcuts
    /// (`AddToPlay`), so it starts off on a new install (`FirstRun`).
    var showsAddToPlay: Bool {
        didSet { defaults.set(showsAddToPlay, forKey: Self.showsAddToPlayKey) }
    }

    /// The tags offered when adding a video to Play: the last list fetched
    /// from Play by the "Get Play Tags" shortcut.
    var playTags: [String] {
        didSet { defaults.set(playTags, forKey: Self.playTagsKey) }
    }

    /// Play has answered at least once, even with no tags, so opening the
    /// picker doesn't fetch again; the refresh arrow still does.
    var hasFetchedPlayTags: Bool {
        didSet { defaults.set(hasFetchedPlayTags, forKey: Self.hasFetchedPlayTagsKey) }
    }

    /// Hides the "Open App" button in YouTube's top bar. On by default.
    var hidesOpenApp: Bool {
        didSet { defaults.set(hidesOpenApp, forKey: Self.hidesOpenAppKey) }
    }

    /// Shows the time and the chapters button in YouTube's top bar. On by default.
    var showsHeaderTools: Bool {
        didSet { defaults.set(showsHeaderTools, forKey: Self.showsHeaderToolsKey) }
    }

    /// Locks YouTube's home recommendations, each video and the videos under
    /// it behind a countdown (`YouTubeSpeedBumps`). On by default.
    var slowsDownYouTube: Bool {
        didSet { defaults.set(slowsDownYouTube, forKey: Self.slowsDownYouTubeKey) }
    }

    /// How long each YouTube countdown is, by day and at night.
    var speedBumps: YouTubeSpeedBumps.Settings {
        didSet {
            if let data = try? JSONEncoder().encode(speedBumps) {
                defaults.set(data, forKey: Self.speedBumpsKey)
            }
        }
    }

    /// What YouTube pages are given: the countdowns, or nil when switched off.
    var speedBumpsInPage: YouTubeSpeedBumps.Settings? {
        slowsDownYouTube ? speedBumps : nil
    }

    /// Limits how many Instagram reels you can watch a day
    /// (`InstagramLimits`). On by default.
    var limitsReels: Bool {
        didSet { defaults.set(limitsReels, forKey: Self.limitsReelsKey) }
    }

    /// How many reels a day. 20 by default.
    var reelLimit: Int {
        didSet { defaults.set(reelLimit, forKey: Self.reelLimitKey) }
    }

    /// Hides ads and posts from accounts you don't follow in Instagram's
    /// home feed. On by default.
    var instagramFollowingOnly: Bool {
        didSet { defaults.set(instagramFollowingOnly, forKey: Self.instagramFollowingOnlyKey) }
    }

    /// Limits how many posts you can see a day on X's home page
    /// (`XPostLimit`). On by default.
    var limitsXPosts: Bool {
        didSet { defaults.set(limitsXPosts, forKey: Self.limitsXPostsKey) }
    }

    /// How many posts a day. 50 by default.
    var xPostLimit: Int {
        didSet { defaults.set(xPostLimit, forKey: Self.xPostLimitKey) }
    }

    /// Blocks ads in every tab. On by default.
    var blockAds: Bool {
        didSet { defaults.set(blockAds, forKey: Self.blockAdsKey) }
    }

    /// Blocks trackers in every tab. On by default.
    var blockTrackers: Bool {
        didSet { defaults.set(blockTrackers, forKey: Self.blockTrackersKey) }
    }

    /// Hides cookie consent banners in every tab. On by default.
    var blockCookieBanners: Bool {
        didSet { defaults.set(blockCookieBanners, forKey: Self.blockCookieBannersKey) }
    }

    /// Opens Google Search and its home page in English (`GoogleLanguage`). On
    /// by default.
    var googleInEnglish: Bool {
        didSet { defaults.set(googleInEnglish, forKey: Self.googleInEnglishKey) }
    }

    /// Says no to cookie consent where a banner offers a plain reject. On by
    /// default; the site's own cookie banner switch also applies.
    var rejectConsent: Bool {
        didSet { defaults.set(rejectConsent, forKey: Self.rejectConsentKey) }
    }

    /// Removes Reddit's "get the app" pop-up. On by default.
    var blockRedditPrompt: Bool {
        didSet { defaults.set(blockRedditPrompt, forKey: Self.blockRedditPromptKey) }
    }

    /// Keeps x.com in the browser: X can't send you to its app or Safari, and
    /// its "full app experience" pop-up is closed. On by default.
    var keepsXInBrowser: Bool {
        didSet { defaults.set(keepsXInBrowser, forKey: Self.keepsXInBrowserKey) }
    }

    /// Lets pages show alerts, confirmations and prompts. On by default; a
    /// site can also be switched off on its own (`PageDialogPermissions`).
    var allowsPageDialogs: Bool {
        didSet { defaults.set(allowsPageDialogs, forKey: Self.allowsPageDialogsKey) }
    }

    /// Loads persisted preferences, migrating the separate typing and voice lists when needed.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.searchSitesKey),
           let saved = try? JSONDecoder().decode(SearchSitePreferences.self, from: data) {
            searchSites = saved
        } else {
            searchSites = SearchSitePreferences.migrated(
                typing: defaults.data(forKey: Self.legacySearchProvidersKey),
                voice: defaults.data(forKey: Self.voiceQueryOptionsKey)
            )
        }
        searchSuggestions = defaults.object(forKey: Self.searchSuggestionsKey) as? Bool ?? true
        suggestionLook = SuggestionLook(rawValue: defaults.string(forKey: Self.suggestionLookKey) ?? "") ?? .panel
        savesClipboardHistory = defaults.object(forKey: Self.savesClipboardHistoryKey) as? Bool ?? true
        showsDictationMic = defaults.object(forKey: Self.showsDictationMicKey) as? Bool ?? true
        let savedDictation = defaults.data(forKey: Self.openAIDictationKey)
            .flatMap { try? JSONDecoder().decode(OpenAIDictationOptions.self, from: $0) } ?? OpenAIDictationOptions()
        openAIDictation = savedDictation
        let savedTextDictation = defaults.data(forKey: Self.textDictationKey)
            .flatMap { try? JSONDecoder().decode(OpenAIDictationOptions.self, from: $0) } ?? savedDictation
        textDictation = savedTextDictation
        if let data = try? JSONEncoder().encode(savedTextDictation) {
            defaults.set(data, forKey: Self.textDictationKey)
        }
        autoArchiveTabs = defaults.bool(forKey: Self.autoArchiveTabsKey)
        autoArchiveDays = max(1, defaults.object(forKey: Self.autoArchiveDaysKey) as? Int ?? 30)
        let hidesShorts = defaults.bool(forKey: Self.hideShortsKey)
        hideShorts = hidesShorts
        // Hiding Shorts used to open them as videos too, so keep that for
        // anyone who already had it on.
        opensShortsAsVideos = defaults.object(forKey: Self.opensShortsAsVideosKey) as? Bool ?? hidesShorts
        showsPlaybackBar = defaults.object(forKey: Self.showsPlaybackBarKey) as? Bool ?? true
        showsSiteVideoBar = defaults.object(forKey: Self.showsSiteVideoBarKey) as? Bool ?? true
        showsAddToPlay = defaults.object(forKey: Self.showsAddToPlayKey) as? Bool ?? true
        let playTags = defaults.stringArray(forKey: Self.playTagsKey) ?? []
        self.playTags = playTags
        hasFetchedPlayTags = defaults.bool(forKey: Self.hasFetchedPlayTagsKey) || !playTags.isEmpty
        hidesOpenApp = defaults.object(forKey: Self.hidesOpenAppKey) as? Bool ?? true
        showsSponsorSkip = defaults.object(forKey: Self.showsSponsorSkipKey) as? Bool ?? true
        showsHeaderTools = defaults.object(forKey: Self.showsHeaderToolsKey) as? Bool ?? true
        slowsDownYouTube = defaults.object(forKey: Self.slowsDownYouTubeKey) as? Bool ?? true
        speedBumps = defaults.data(forKey: Self.speedBumpsKey)
            .flatMap { try? JSONDecoder().decode(YouTubeSpeedBumps.Settings.self, from: $0) }
            ?? YouTubeSpeedBumps.Settings()
        limitsReels = defaults.object(forKey: Self.limitsReelsKey) as? Bool ?? true
        reelLimit = max(1, defaults.object(forKey: Self.reelLimitKey) as? Int ?? 20)
        instagramFollowingOnly = defaults.object(forKey: Self.instagramFollowingOnlyKey) as? Bool ?? true
        limitsXPosts = defaults.object(forKey: Self.limitsXPostsKey) as? Bool ?? true
        xPostLimit = max(1, defaults.object(forKey: Self.xPostLimitKey) as? Int ?? 50)
        blockAds = defaults.object(forKey: Self.blockAdsKey) as? Bool ?? true
        blockTrackers = defaults.object(forKey: Self.blockTrackersKey) as? Bool ?? true
        blockCookieBanners = defaults.object(forKey: Self.blockCookieBannersKey) as? Bool ?? true
        googleInEnglish = defaults.object(forKey: Self.googleInEnglishKey) as? Bool ?? true
        rejectConsent = defaults.object(forKey: Self.rejectConsentKey) as? Bool ?? true
        blockRedditPrompt = defaults.object(forKey: Self.blockRedditPromptKey) as? Bool ?? true
        keepsXInBrowser = defaults.object(forKey: Self.keepsXInBrowserKey) as? Bool ?? true
        allowsPageDialogs = defaults.object(forKey: Self.allowsPageDialogsKey) as? Bool ?? true
        let voiceProvider = VoiceSearchProvider(
            rawValue: defaults.string(forKey: Self.voiceSearchProviderKey) ?? ""
        ) ?? .apple
        voiceSearchProvider = voiceProvider
        let textProvider = VoiceSearchProvider(
            rawValue: defaults.string(forKey: Self.textDictationProviderKey) ?? ""
        ) ?? voiceProvider
        textDictationProvider = textProvider
        // Written once, so changing voice search later doesn't change it too.
        defaults.set(textProvider.rawValue, forKey: Self.textDictationProviderKey)
        showDebugStats = defaults.object(forKey: Self.showDebugStatsKey) as? Bool ?? true
        showsArchiveButton = defaults.object(forKey: Self.showsArchiveButtonKey) as? Bool ?? true
    }
}
