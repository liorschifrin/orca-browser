import SwiftUI

/// A small settings page, shown as a sheet from the switcher's gear button.
struct SettingsView: View {
    @Bindable var settings: AppSettings
    let onDone: () -> Void
    @State private var apiKey = ""
    @State private var hasAPIKey = VoiceSearchCredentials.apiKey != nil
    @State private var credentialError: String?
    @State private var isConfirmingClearHistory = false
    @State private var isConfirmingClearClipboard = false
    @State private var editsTextDictation = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        SearchSitesSettings(settings: settings)
                    } label: {
                        HStack {
                            Text("Search sites")
                            Spacer()
                            Text("\(settings.searchSites.sites.count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Search")
                } footer: {
                    Text("Sites you can search directly by typing a shortcut, or by voice.")
                }
                Section {
                    Toggle("Search suggestions", isOn: $settings.searchSuggestions)
                    Picker("Look", selection: $settings.suggestionLook) {
                        ForEach(SuggestionLook.allCases) { look in
                            Text(look.title).tag(look)
                        }
                    }
                } footer: {
                    Text("Sends what you type to Google for suggestions, or to the site whose chip is showing if it has a suggestions URL. Suggestions are off in Incognito.")
                }
                Section {
                    Toggle("Auto-archive tabs", isOn: $settings.autoArchiveTabs)
                    Stepper(value: $settings.autoArchiveDays, in: 1...365) {
                        Text("After \(settings.autoArchiveDays) days")
                    }
                } header: {
                    Text("Tabs")
                } footer: {
                    Text("Archives tabs you haven’t opened for the selected number of days. Your current tab stays open. Find and reopen auto-archived tabs using the Archive button in the tab switcher.")
                }
                Section {
                    Toggle("Block ads", isOn: $settings.blockAds)
                    Toggle("Block trackers", isOn: $settings.blockTrackers)
                    Toggle("Hide cookie banners", isOn: $settings.blockCookieBanners)
                    Toggle("Reject cookie consent", isOn: $settings.rejectConsent)
                } header: {
                    Text("Blocking")
                } footer: {
                    Text("Ads, trackers and banners use AdGuard's filters, applied by the system rather than by scripts in the page. The lists update in the background every few days. Rejecting consent clicks \"reject\" for you on banners that offer one; it runs only on pages that show such a banner. Changes apply to pages you open next.")
                }
                Section {
                    Toggle("Google in English", isOn: $settings.googleInEnglish)
                } footer: {
                    Text("Opens Google Search and Google's home page in English, which helps when you're abroad or in an incognito tab. Searches you type here and ones you start from Google's own page both get it.")
                }
                Section {
                    Toggle("Archive button on articles", isOn: $settings.showsArchiveButton)
                } footer: {
                    Text("Shows a button on news and blog articles that opens the page in archive.ph, which often has a copy without the paywall. Every page can also be opened there from the site menu.")
                }
                Section {
                    Toggle("Block Reddit app pop-up", isOn: $settings.blockRedditPrompt)
                } footer: {
                    Text("Removes the \"Get the best of Reddit in the app\" pop-up that blocks the page on reddit.com.")
                }
                Section {
                    Toggle("Allow page dialogs", isOn: $settings.allowsPageDialogs)
                } footer: {
                    Text("Alerts, confirmations and prompts that pages show. When off, pages carry on as if you'd tapped Cancel. You can also switch them off for one site from its site menu.")
                }
                Section {
                    YouTubeToggles(settings: settings)
                } header: {
                    Text("YouTube")
                } footer: {
                    Text(YouTubeToggles.footnote)
                }
                Section {
                    InstagramSettings(settings: settings)
                } header: {
                    Text("Instagram")
                } footer: {
                    Text(InstagramSettings.footnote)
                }
                #if DEBUG
                Section("Debug") {
                    Toggle("Show FPS, memory and build", isOn: $settings.showDebugStats)
                    ClipboardTypesReadout()
                }
                BlockingListsSection()
                #endif
                Section {
                    Toggle("Save clipboard history", isOn: $settings.savesClipboardHistory)
                    Button("Clear Clipboard History…", role: .destructive) { isConfirmingClearClipboard = true }
                        .confirmationDialog("Clear clipboard history", isPresented: $isConfirmingClearClipboard, titleVisibility: .visible) {
                            Button("Clear All", role: .destructive) { ClipboardHistory.shared.clear() }
                        }
                } header: {
                    Text("Clipboard")
                } footer: {
                    Text("Keeps text and images you copy, and what is on the clipboard each time you open Orca, with no expiry. Tap the clipboard button above the keyboard to use them. Nothing new is saved while an Incognito tab or search is showing, and items from password managers are skipped.")
                }
                OfflinePagesSection(settings: settings)
                Section {
                    Button("Clear History…", role: .destructive) { isConfirmingClearHistory = true }
                } header: {
                    Text("History")
                }
                Section {
                    Picker("Speech recognition", selection: $settings.voiceSearchProvider) {
                        ForEach(VoiceSearchProvider.allCases) { provider in
                            Text(provider.title).tag(provider)
                        }
                    }
                } header: {
                    Text("Voice search")
                } footer: {
                    Text(settings.voiceSearchProvider == .apple
                         ? "Swipe up from +, speak, then release to use your selected destination. Apple shows a live preview and finishes recognition before searching. Speech stays on device in your preferred iPhone language. A speech model may download on first use."
                         : "Swipe up from +, speak, then release to use your selected destination. OpenAI uses your own API billing; its options are below. In incognito, on-device dictation is always used and nothing is sent to OpenAI.")
                }
                Section {
                    Toggle("Mic on the keyboard", isOn: $settings.showsDictationMic)
                    Picker("Speech recognition", selection: $settings.textDictationProvider) {
                        ForEach(VoiceSearchProvider.allCases) { provider in
                            Text(provider.title).tag(provider)
                        }
                    }
                } header: {
                    Text("Dictation into text fields")
                } footer: {
                    Text("Adds a mic above the keyboard, and in the search field, that types what you say into any text field or web page. Hold it and let go to finish, or tap once to start and tap again to stop. To cancel, slide onto the \u{2715} that appears and let go, or tap the \u{2715} at the top. It never appears for password fields, and in incognito always stays on your device. Its speech recognition is chosen here, apart from voice search.")
                }
                if usesOpenAI {
                    openAIDictationSection
                }
            }
            .confirmationDialog("Clear history", isPresented: $isConfirmingClearHistory, titleVisibility: .visible) {
                ClearHistoryButtons()
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                }
            }
            .alert("API key", isPresented: Binding(
                get: { credentialError != nil },
                set: { if !$0 { credentialError = nil } }
            )) {
                Button("OK", role: .cancel) { credentialError = nil }
            } message: {
                Text(credentialError ?? "")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var usesOpenAI: Bool {
        settings.voiceSearchProvider == .openAI || settings.textDictationProvider == .openAI
    }

    /// Whether the dictation type being edited is set to OpenAI.
    private var selectedTypeUsesOpenAI: Bool {
        (editsTextDictation ? settings.textDictationProvider : settings.voiceSearchProvider) == .openAI
    }

    @ViewBuilder
    private var apiKeyRows: some View {
        SecureField(hasAPIKey ? "Replace API key" : "OpenAI API key", text: $apiKey)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit(saveAPIKey)
        Button("Save API key", action: saveAPIKey)
            .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if hasAPIKey {
            Label("API key saved in Keychain", systemImage: "checkmark.shield")
            Button("Remove API key", role: .destructive) {
                do {
                    try VoiceSearchCredentials.remove()
                    hasAPIKey = false
                    apiKey = ""
                } catch {
                    credentialError = error.localizedDescription
                }
            }
        }
    }

    private var dictationOptions: Binding<OpenAIDictationOptions> {
        editsTextDictation ? $settings.textDictation : $settings.openAIDictation
    }

    @ViewBuilder
    private var openAIDictationSection: some View {
        Section {
            apiKeyRows
            Picker("Dictation type", selection: $editsTextDictation) {
                Text("Voice search").tag(false)
                Text("Text fields").tag(true)
            }
            .pickerStyle(.segmented)
            Group {
            Picker("Mode", selection: dictationOptions.mode) {
                ForEach(OpenAIDictationMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            LabeledContent("Model", value: dictationOptions.wrappedValue.mode.model)
            NavigationLink {
                OpenAILanguagesView(languages: dictationOptions.languages)
            } label: {
                HStack {
                    Text("Languages")
                    Spacer()
                    Text(OpenAIDictationLanguage.summary(of: dictationOptions.wrappedValue.languages))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if dictationOptions.wrappedValue.mode == .live {
                Picker("Delay", selection: dictationOptions.delay) {
                    Text("Model default").tag(OpenAIDictationDelay?.none)
                    ForEach(OpenAIDictationDelay.allCases) { delay in
                        Text(delay.title).tag(OpenAIDictationDelay?.some(delay))
                    }
                }
            }
            Toggle("On-device fallback", isOn: dictationOptions.fallsBackToOnDevice)
            TextField("Prompt", text: dictationOptions.prompt, axis: .vertical)
                .lineLimit(2...6)
            TextField("Keywords", text: dictationOptions.keywordsText, axis: .vertical)
                .lineLimit(2...6)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
            .disabled(!selectedTypeUsesOpenAI)
            NavigationLink {
                OpenAIRequestHistoryView()
            } label: {
                HStack {
                    Text("Request history")
                    Spacer()
                    Text(OpenAIRequestLog.shared.totalCost.formattedAsDictationCost)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("OpenAI dictation")
        } footer: {
            Text(dictationFooter)
        }
    }

    private var dictationFooter: String {
        let fallback = dictationOptions.wrappedValue.fallsBackToOnDevice
            ? "On-device fallback: if OpenAI fails or is slow to answer, the recording is transcribed on this iPhone instead, and the request history says so. Live dictation keeps a temporary copy of the audio on the phone for this, deleted afterward. "
            : "On-device fallback is off, so an OpenAI failure shows an error and nothing is typed. "
        let off = selectedTypeUsesOpenAI ? "" : "\(editsTextDictation ? "Dictation into text fields" : "Voice search") is set to on-device speech, so these options aren't used; choose OpenAI for it above. "
        let account = "OpenAI uses your own API billing. Your key stays in this device's Keychain, and local recordings are deleted after transcription or cancellation. "
        let context = off + account + "Voice search and text-field dictation have independent settings. " + fallback + "Languages are what you might speak, sent as a hint; choose none to let the model decide. The prompt describes what you'll talk about. Keywords are exact words or names to listen for, separated by commas or new lines."
        switch dictationOptions.wrappedValue.mode {
        case .standard:
            return "Standard records while you hold and uploads the recording when you release it (gpt-transcribe, about $0.0045 a minute). \(context)"
        case .live:
            return "Live streams audio to OpenAI while you hold, so text appears as you speak (gpt-live-transcribe, about $0.017 a minute). Delay is how long it waits before showing text: a longer delay can be more accurate. If OpenAI rejects a delay, choose Model default. \(context)"
        }
    }

    private func saveAPIKey() {
        do {
            try VoiceSearchCredentials.save(apiKey)
            hasAPIKey = true
            apiKey = ""
        } catch {
            credentialError = error.localizedDescription
        }
    }
}

/// The switch for saving pages, how much space they take, and a way to delete them.
private struct OfflinePagesSection: View {
    @Bindable var settings: AppSettings
    @State private var spaceUsed: Int?
    @State private var isConfirmingDelete = false

    var body: some View {
        Section {
            Toggle("Save pages for offline", isOn: $settings.savesOfflinePages)
            LabeledContent("Space used") {
                Text(spaceUsed.map { $0.formatted(.byteCount(style: .file)) } ?? "…")
            }
            Button("Delete Saved Pages…", role: .destructive) { isConfirmingDelete = true }
                .disabled(spaceUsed == 0)
                .confirmationDialog("Delete saved pages", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                    Button("Delete All", role: .destructive) {
                        OfflinePages.shared.removeAll()
                        Task { spaceUsed = await OfflinePages.shared.spaceUsed() }
                    }
                }
        } header: {
            Text("Offline pages")
        } footer: {
            Text("Keeps a copy of each page you open, shown when it can’t load because you have no connection. Full pages use up to \(OfflinePages.archiveBudget.formatted(.byteCount(style: .file))), plus a text-only copy of each in up to \(OfflinePages.textBudget.formatted(.byteCount(style: .file))) more; the oldest go first. Incognito pages are never saved, and clearing history deletes the copies of those pages (but not pages a tab keeps with Save Offline). Pages kept with Save Offline count toward the space used, and are deleted here too; those tabs keep saving the pages they show next.")
        }
        .task { spaceUsed = await OfflinePages.shared.spaceUsed() }
    }
}

/// Tick every language you might speak. Picking none lets OpenAI detect it.
private struct OpenAILanguagesView: View {
    @Binding var languages: [OpenAIDictationLanguage]

    var body: some View {
        List {
            Section {
                ForEach(OpenAIDictationLanguage.allCases) { language in
                    Button {
                        toggle(language)
                    } label: {
                        HStack {
                            Text(language.title).foregroundStyle(.primary)
                            Spacer()
                            if languages.contains(language) {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                    }
                }
            } footer: {
                Text("OpenAI treats these as the languages to expect, which helps with short phrases. With none ticked it detects the language itself.")
            }
        }
        .navigationTitle("Languages")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toggle(_ language: OpenAIDictationLanguage) {
        let chosen = languages.contains(language)
            ? languages.filter { $0 != language }
            : languages + [language]
        // Keep the list's own order, so the same choices always save the same way.
        languages = OpenAIDictationLanguage.allCases.filter { chosen.contains($0) }
    }
}

#if DEBUG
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
    }
}
#endif

#if DEBUG
/// What the blocking lists are doing, with a button to fetch them now instead
/// of waiting for the quiet moment the app normally picks.
private struct BlockingListsSection: View {
    private let status = ContentBlocker.shared.status

    var body: some View {
        Section {
            ForEach(status.entries) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                    Text(detail(entry))
                        .font(.footnote)
                        .foregroundStyle(isFailed(entry) ? .red : .secondary)
                }
            }
            Button(status.isUpdating ? "Downloading…" : "Download lists now") {
                ContentBlocker.shared.updateNow()
            }
            .disabled(status.isUpdating)
        } header: {
            Text("Blocking lists")
        } footer: {
            if let checked = status.lastCheck {
                Text("Last full check \(checked.formatted(.relative(presentation: .named))).")
            } else {
                Text("Not checked yet. Lists download in the background once the app is quiet.")
            }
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
#else
private struct BlockingListsSection: View {
    var body: some View { EmptyView() }
}
#endif
