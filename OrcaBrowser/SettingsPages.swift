import SwiftUI

// The pages of the settings panel. Each is a few cards of rows; the panel
// stacks them, scrolls them and gives them their background.

struct SearchSettingsPage: View {
    @Bindable var settings: AppSettings
    let model: SettingsPanelModel

    var body: some View {
        SettingsGroup {
            SettingsLink(title: "Search sites", help: "Sites you search directly by typing a shortcut, or by voice.",
                         action: { model.push(.searchSites) }) {
                SiteIconStack(sites: Array(settings.searchSites.sites.prefix(5)))
            }
        }
        SettingsGroup {
            SettingsToggle("Suggestions", isOn: $settings.searchSuggestions,
                           help: "Sends what you type to Google, or to the site whose chip is showing if it has a suggestions URL. Always off in Incognito.")
            SettingsChoice(title: "Layout", options: [(.panel, "Panel"), (.floating, "Floating")],
                           selection: $settings.suggestionLook,
                           help: "Suggestions in one panel with the field, or straight on the blur.")
        }
        SettingsGroup {
            SettingsToggle("Google in English", isOn: $settings.googleInEnglish,
                           help: "For Google Search and its home page. Helps when you're abroad or in an incognito tab.")
        }
    }
}

/// A few site icons, overlapping.
private struct SiteIconStack: View {
    let sites: [SearchSite]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(sites) { site in
                SiteIconView(icon: site.typingIcon, siteID: site.id, host: site.host,
                             tint: SiteAppearance.color(siteID: site.id, host: site.host, setting: site.typingColor))
                    .frame(width: 20, height: 20)
            }
        }
        .accessibilityHidden(true)
        .onAppear { SiteIconStore.shared.prefetch(hosts: sites.map(\.host)) }
    }
}

struct VoiceSettingsPage: View {
    @Bindable var settings: AppSettings
    let model: SettingsPanelModel

    private static let providers: [(value: VoiceSearchProvider, title: String)] = [(.apple, "iPhone"), (.openAI, "OpenAI")]

    var body: some View {
        SettingsGroup {
            SettingsToggle("Mic on the keyboard", isOn: $settings.showsDictationMic,
                           help: "Types what you say into any text field or web page. Hold it and let go to finish, or tap to start and tap to stop. Slide onto the \u{2715} to cancel. Never shown for passwords.")
        }
        SettingsGroup {
            SettingsChoice(title: "Voice search", options: Self.providers, selection: $settings.voiceSearchProvider,
                           help: "Swipe up from +, speak, then let go. iPhone keeps speech on this device and may download a model first.")
            SettingsChoice(title: "Text fields", options: Self.providers, selection: $settings.textDictationProvider,
                           help: "What the keyboard mic uses. Incognito always stays on this iPhone, for both.")
        }
        SettingsGroup {
            SettingsLink(title: "OpenAI options", help: "API key, mode, languages, prompt and keywords.",
                         action: { model.push(.openAI) }) {
                Text(openAISummary)
            }
            SettingsLink(title: "Request history", help: "What each OpenAI request heard, and its estimated cost.",
                         action: { model.push(.requests) }) {
                Text(OpenAIRequestLog.shared.totalCost.formattedAsDictationCost)
            }
        }
    }

    private var openAISummary: String {
        if settings.textDictationProvider == .openAI, settings.voiceSearchProvider == .openAI,
           settings.textDictation.mode != settings.openAIDictation.mode {
            return "Standard, Live"
        }
        if settings.voiceSearchProvider == .openAI { return settings.openAIDictation.mode.title }
        if settings.textDictationProvider == .openAI { return settings.textDictation.mode.title }
        return "Not in use"
    }
}

struct BlockingSettingsPage: View {
    @Bindable var settings: AppSettings

    var body: some View {
        SettingsGroup {
            SettingsToggle("Block ads", isOn: $settings.blockAds,
                           help: "Uses AdGuard's filters, applied by the system. Blocking changes apply to pages you open next.")
            SettingsToggle("Block trackers", isOn: $settings.blockTrackers)
            SettingsToggle("Hide cookie banners", isOn: $settings.blockCookieBanners)
            SettingsToggle("Reject cookie consent", isOn: $settings.rejectConsent,
                           help: "Clicks \"reject\" for you on banners that offer it.")
        }
        SettingsGroup {
            SettingsToggle("Block Reddit app pop-up", isOn: $settings.blockRedditPrompt,
                           help: "The \"Get the best of Reddit in the app\" one that blocks the page.")
            SettingsToggle("Keep X in Orca", isOn: $settings.keepsXInBrowser,
                           help: "Stops x.com from sending you to the X app or Safari, and closes its \"Get the full app experience\" pop-up. To do this, Orca tells X it's Safari. Turn off to let X links open the X app.")
            SettingsToggle("Allow page dialogs", isOn: $settings.allowsPageDialogs,
                           help: "Alerts and questions from pages. When off, pages carry on as if you'd tapped Cancel. Single sites can be turned off in the site menu.")
            SettingsToggle("Archive button on articles", isOn: $settings.showsArchiveButton,
                           help: "Opens the article in archive.ph, often without the paywall. The site menu offers it on every page.")
        }
        SettingsGroup {
            SettingsToggle("Video and audio controls on other sites", isOn: $settings.showsSiteVideoBar,
                           help: "Play, skip, speed, picture in picture and fullscreen above the bottom bar once a video plays with sound or you tap it. X and Reddit also get a scrubber, sound and repeat, and audio players and SoundCloud a scrubber. Videos with subtitles get a captions button. Switching tabs or leaving the app pauses videos, unless they're in picture in picture. Audio keeps playing.")
        }
    }
}

/// Every YouTube setting. Also in the site menu on YouTube, so both change the
/// same settings.
struct YouTubeSettingsRows: View {
    @Bindable var settings: AppSettings
    let onCountdowns: () -> Void

    var body: some View {
        SettingsGroup {
            SettingsToggle("Slow down YouTube", isOn: $settings.slowsDownYouTube,
                           help: "Hides the home page's recommendations, each video and the videos under it until you tap a button and wait. Search, descriptions and comments stay open.")
            SettingsLink(title: "Countdowns", help: "How long each wait is, day and night.", action: onCountdowns) {
                Text("\(settings.speedBumps.day.video) s to watch")
            }
            .disabled(!settings.slowsDownYouTube)
            .opacity(settings.slowsDownYouTube ? 1 : 0.4)
        }
        SettingsGroup {
            SettingsToggle("Hide Shorts", isOn: $settings.hideShorts, help: "Removes Shorts shelves and cards.")
            SettingsToggle("Open Shorts as regular videos", isOn: $settings.opensShortsAsVideos,
                           help: "Plays a Short in the normal player.")
        }
        SettingsGroup {
            SettingsToggle("Playback controls", isOn: $settings.showsPlaybackBar,
                           help: "A bar with speed, quality, captions, skip and picture in picture, also for YouTube videos on other sites. Its scrubber previews the video.")
            SettingsToggle("Skip sponsors button", isOn: $settings.showsSponsorSkip,
                           help: "Offers to jump past sponsored segments, using SponsorBlock's list.")
            SettingsToggle("Time and chapters in top bar", isOn: $settings.showsHeaderTools)
            SettingsToggle("Hide Open App button", isOn: $settings.hidesOpenApp, help: "YouTube's button for its own app.")
            SettingsToggle("Add to Play button", isOn: $settings.showsAddToPlay,
                           help: "Saves videos to the Play app. Needs the shortcuts \"\(AddToPlay.shortcutName)\" and \"\(AddToPlay.tagsShortcutName)\".")
        }
    }
}

/// How long each YouTube countdown is (`YouTubeSpeedBumps`), with longer
/// ones for the night hours if you want them.
struct CountdownSettingsRows: View {
    @Bindable var settings: AppSettings

    var body: some View {
        times($settings.speedBumps.day)
        SettingsGroup {
            SettingsToggle("Different times at night", isOn: $settings.speedBumps.hasNightTimes)
            if settings.speedBumps.hasNightTimes {
                clock("From", $settings.speedBumps.nightStart)
                clock("Until", $settings.speedBumps.nightEnd)
            }
        }
        if settings.speedBumps.hasNightTimes {
            SettingsNote("At night")
            times($settings.speedBumps.night)
        }
    }

    private func times(_ times: Binding<YouTubeSpeedBumps.Times>) -> some View {
        SettingsGroup {
            seconds("Home page", times.home, help: "0 seconds opens at once.")
            seconds("Watch video", times.video)
            seconds("Listen only", times.audio, help: "Plays with the picture covered, for music and podcasts.")
            seconds("More videos", times.moreVideos)
        }
    }

    private func seconds(_ title: String, _ value: Binding<Int>, help: String? = nil) -> some View {
        SettingsStepper(title, value: value, in: 0...600, step: 5, unit: " s", help: help)
    }

    private func clock(_ title: String, _ minutes: Binding<Int>) -> some View {
        SettingsStepper(title: title, value: Self.time(minutes.wrappedValue)) { step in
            minutes.wrappedValue = Self.stepped(minutes.wrappedValue, by: step)
        }
    }

    /// Quarter hours, carrying on past midnight either way.
    static func stepped(_ minutes: Int, by step: Int) -> Int {
        let day = 24 * 60
        let quarter = Double(minutes) / 15
        let next = step > 0 ? Int(quarter.rounded(.down)) + step : Int(quarter.rounded(.up)) + step
        return ((next * 15) % day + day) % day
    }

    private static func time(_ minutes: Int) -> String {
        let date = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }
}

/// The Instagram settings (`InstagramLimits`), with today's reel count and
/// a way to start it over.
struct InstagramSettingsPage: View {
    @Bindable var settings: AppSettings

    var body: some View {
        SettingsGroup {
            SettingsToggle("Only people you follow", isOn: $settings.instagramFollowingOnly,
                           help: "Hides ads and suggested posts in the home feed.")
        }
        SettingsGroup {
            SettingsToggle("Daily reel limit", isOn: $settings.limitsReels,
                           help: "Counts every reel you swipe to, and a video in the feed once it plays for 20 seconds. Reels from your messages are free.")
            if settings.limitsReels {
                SettingsStepper("Reels a day", value: $settings.reelLimit, in: 1...200)
                TodayCountRow(title: "Watched today", limit: settings.reelLimit, budget: DailyBudget.reels)
            }
        }
    }
}

/// The X settings (`XPostLimit`), with today's post count and a way to start
/// it over. Keep X in Orca is with the other pop-up blocking.
struct XSettingsPage: View {
    @Bindable var settings: AppSettings

    var body: some View {
        SettingsGroup {
            SettingsToggle("Daily post limit", isOn: $settings.limitsXPosts,
                           help: "Ends the home page after this many posts, across For You, Following and your lists. Profiles, search and posts you open don't count.")
            if settings.limitsXPosts {
                SettingsStepper("Posts a day", value: $settings.xPostLimit, in: 5...500, step: 5)
                TodayCountRow(title: "Seen today", limit: settings.xPostLimit, budget: DailyBudget.xPosts)
            }
        }
    }
}

/// How much of a daily limit is used up, with a button to start it over.
private struct TodayCountRow: View {
    let title: String
    let limit: Int
    let budget: DailyBudget

    var body: some View {
        SettingsRow(title: title, help: "Starts over at 6 AM.") {
            Text("\(budget.seen().count) of \(limit)")
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if !budget.seen().isEmpty {
                Button("Reset") {
                    UISelectionFeedbackGenerator().selectionChanged()
                    budget.reset()
                }
                .buttonStyle(SettingsSmallButtonStyle())
                .accessibilityLabel("Reset today's count")
            }
        }
    }
}

struct DataSettingsPage: View {
    @Bindable var settings: AppSettings
    let model: SettingsPanelModel

    var body: some View {
        SettingsGroup {
            SettingsToggle("Auto-archive tabs", isOn: $settings.autoArchiveTabs,
                           help: "Moves tabs you haven't opened for a while to the Archive, where you can reopen them. Your current tab stays.")
            // Shown while off too, so the wait can be set before archiving starts.
            SettingsStepper("After", value: $settings.autoArchiveDays, in: 1...365,
                            unit: settings.autoArchiveDays == 1 ? " day" : " days")
        }
        SettingsGroup {
            SettingsToggle("Save clipboard history", isOn: $settings.savesClipboardHistory,
                           help: "Keeps text and images you copy, and what's on the clipboard when you open Orca, with no expiry. Skips Incognito and password managers.")
            SettingsClearRow(title: "Clear clipboard history", options: [("Clear all", { ClipboardHistory.shared.clear() })])
        }
        SettingsGroup {
            SettingsClearRow(title: "Clear browsing history", options: [
                ("Last hour", { HistoryStore.shared.clear(since: .now.addingTimeInterval(-3600)) }),
                ("Today", { HistoryStore.shared.clear(since: Calendar.current.startOfDay(for: .now)) }),
                ("All", { HistoryStore.shared.clear(since: nil) }),
            ])
        }
        SettingsGroup {
            SettingsLink(title: "Show tutorial", help: "The setup screen and the steps for new users.",
                         action: Tutorial.shared.start) {}
        }
        #if DEBUG
        SettingsGroup {
            SettingsLink(title: "Debug", action: { model.push(.debug) }) {}
        }
        #endif
    }
}

struct SettingsSmallButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.tint)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(SettingsColors.well, in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

// MARK: - OpenAI

struct OpenAISettingsPage: View {
    @Bindable var settings: AppSettings
    let model: SettingsPanelModel
    @State private var apiKey = ""
    @State private var hasAPIKey = VoiceSearchCredentials.apiKey != nil
    @State private var credentialError: String?

    /// Voice search and the keyboard mic each have their own options. Starts on
    /// the one that uses OpenAI; kept by the panel, for coming back from Languages.
    private var editsTextFields: Bool {
        model.editsTextFieldDictation
            ?? (settings.voiceSearchProvider != .openAI && settings.textDictationProvider == .openAI)
    }

    private var options: Binding<OpenAIDictationOptions> {
        editsTextFields ? $settings.textDictation : $settings.openAIDictation
    }

    private var isInUse: Bool {
        (editsTextFields ? settings.textDictationProvider : settings.voiceSearchProvider) == .openAI
    }

    var body: some View {
        keyGroup
        SettingsChoices(options: [(false, "Voice search"), (true, "Text fields")], selection: Binding(
            get: { editsTextFields },
            set: { model.editsTextFieldDictation = $0 }
        ), fills: true)
        if !isInUse {
            SettingsNote("\(editsTextFields ? "Text fields are" : "Voice search is") set to iPhone, so these aren't used. Choose OpenAI on the Voice page to use them.")
        }
        Group {
            SettingsGroup {
                SettingsChoice(title: "Mode", options: OpenAIDictationMode.allCases.map { ($0, $0.title) },
                               selection: options.mode,
                               help: "Standard uploads the recording when you let go, about $0.0045 a minute. Live shows text as you speak, about $0.017 a minute.")
                if options.wrappedValue.mode == .live { delayRow }
                SettingsLink(title: "Languages", help: "What you might speak, as a hint. None lets the model decide.",
                             action: { model.push(.languages(textFields: editsTextFields)) }) {
                    Text(OpenAIDictationLanguage.summary(of: options.wrappedValue.languages))
                }
                SettingsToggle("On-device fallback", isOn: options.fallsBackToOnDevice,
                               help: "If OpenAI fails or is slow, this iPhone transcribes the recording instead, and the request history says so. Off shows an error and types nothing.")
            }
            SettingsGroup {
                SettingsField(title: "Prompt", help: "Describes what you'll talk about.") {
                    TextField("What you'll talk about", text: options.prompt, axis: .vertical)
                        .lineLimit(1...5)
                }
                SettingsField(title: "Keywords", help: "Exact words or names to listen for, separated by commas or new lines.") {
                    TextField("Names and words to listen for", text: options.keywordsText, axis: .vertical)
                        .lineLimit(1...5)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
        }
        .disabled(!isInUse)
        .opacity(isInUse ? 1 : 0.4)
    }

    /// Six choices don't fit side by side, so it steps through them.
    private var delayRow: some View {
        let choices: [OpenAIDictationDelay?] = [nil] + OpenAIDictationDelay.allCases
        let index = choices.firstIndex(of: options.wrappedValue.delay) ?? 0
        return SettingsStepper(
            title: "Delay",
            value: options.wrappedValue.delay?.title ?? "Default",
            help: "How long it waits before showing text. Longer can be more accurate. If OpenAI rejects one, use Default.",
            canDecrease: index > 0,
            canIncrease: index < choices.count - 1,
            onStep: { options.wrappedValue.delay = choices[min(max(index + $0, 0), choices.count - 1)] }
        )
    }

    private var keyGroup: some View {
        SettingsGroup {
            // A saved key is replaced by saving a new one, so it keeps
            // working until the new one is in.
            SettingsField(title: hasAPIKey ? "API key · Saved" : "API key",
                          help: "Kept in this iPhone's Keychain. OpenAI bills your own account.") {
                HStack(spacing: 8) {
                    SecureField(hasAPIKey ? "Paste a new key to replace it" : "OpenAI API key", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(saveAPIKey)
                    if !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("Save", action: saveAPIKey)
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(.plain)
                            .foregroundStyle(.tint)
                    }
                }
            }
            if hasAPIKey {
                SettingsClearRow(title: "Remove API key", options: [("Remove", removeAPIKey)])
            }
            if let credentialError {
                Text(credentialError)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
        }
    }

    private func saveAPIKey() {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try VoiceSearchCredentials.save(apiKey)
            hasAPIKey = true
            apiKey = ""
            credentialError = nil
        } catch {
            credentialError = error.localizedDescription
        }
    }

    private func removeAPIKey() {
        do {
            try VoiceSearchCredentials.remove()
            hasAPIKey = false
            apiKey = ""
            credentialError = nil
        } catch {
            credentialError = error.localizedDescription
        }
    }
}

/// Tick every language you might speak. Picking none lets OpenAI detect it.
struct OpenAILanguageRows: View {
    @Binding var languages: [OpenAIDictationLanguage]

    var body: some View {
        SettingsNote("Tick what you might speak. With none ticked, OpenAI detects the language itself.")
        SettingsGroup {
            ForEach(OpenAIDictationLanguage.allCases) { language in
                let isChosen = languages.contains(language)
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    toggle(language)
                } label: {
                    SettingsRow(title: language.title) {
                        Image(systemName: "checkmark")
                            .fontWeight(.semibold)
                            .foregroundStyle(.tint)
                            .opacity(isChosen ? 1 : 0)
                    }
                }
                .buttonStyle(SettingsRowStyle())
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
    }

    private func toggle(_ language: OpenAIDictationLanguage) {
        let chosen = languages.contains(language)
            ? languages.filter { $0 != language }
            : languages + [language]
        // Keep the list's own order, so the same choices always save the same way.
        languages = OpenAIDictationLanguage.allCases.filter { chosen.contains($0) }
    }
}

// MARK: - Debug

#if DEBUG
struct DebugSettingsPage: View {
    @Bindable var settings: AppSettings

    var body: some View {
        SettingsGroup {
            SettingsToggle("Show FPS, memory and build", isOn: $settings.showDebugStats)
            ClipboardTypesReadout()
        }
        BlockingListsGroup()
    }
}

/// What the clipboard held when Orca last read it, to find out how a source
/// app marks its copies (for example a password it wants kept out of the history).
private struct ClipboardTypesReadout: View {
    private let cache = ClipboardCache.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Clipboard types")
            Text(cache.lastWasConcealed ? "Marked concealed: skipped" : "Not marked concealed: saved")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if cache.lastTypes.isEmpty {
                Text("Nothing read yet")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(cache.lastTypes.enumerated()), id: \.offset) { index, types in
                Text("Item \(index + 1): " + types.joined(separator: ", "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// What the blocking lists are doing, with a button to fetch them now instead
/// of waiting for the quiet moment the app normally picks.
private struct BlockingListsGroup: View {
    private let status = ContentBlocker.shared.status

    var body: some View {
        SettingsGroup {
            ForEach(status.entries) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                    Text(detail(entry))
                        .font(.footnote)
                        .foregroundStyle(isFailed(entry) ? .red : .secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            Button {
                ContentBlocker.shared.updateNow()
            } label: {
                SettingsRow(title: status.isUpdating ? "Downloading…" : "Download lists now") {}
                    .foregroundStyle(.tint)
            }
            .buttonStyle(SettingsRowStyle())
            .disabled(status.isUpdating)
        }
        if let checked = status.lastCheck {
            SettingsNote("Last full check \(checked.formatted(.relative(presentation: .named))).")
        } else {
            SettingsNote("Not checked yet. Lists download in the background once the app is quiet.")
        }
    }

    private func isFailed(_ entry: ContentBlocker.Status.Entry) -> Bool {
        if case .failed = entry.phase { true } else { false }
    }

    private func detail(_ entry: ContentBlocker.Status.Entry) -> String {
        switch entry.phase {
        case .waiting: return "Waiting for a quiet moment…"
        case .downloading: return "Downloading…"
        case .converting: return "Converting…"
        case .compiling: return "Compiling…"
        case .failed(let reason): return "Failed: \(reason)"
        case .idle: break
        }
        guard entry.isLoaded else {
            return entry.updated == nil ? "Not downloaded" : "Downloaded, not loaded yet"
        }
        var parts = ["Active"]
        if let rules = entry.rules { parts.append("\(rules.formatted()) rules") }
        if let bytes = entry.bytes { parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) }
        if let updated = entry.updated { parts.append(updated.formatted(.relative(presentation: .named))) }
        return parts.joined(separator: " · ")
    }
}
#endif
