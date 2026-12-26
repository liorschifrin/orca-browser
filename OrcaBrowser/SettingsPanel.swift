import SwiftUI

/// Settings, floating above the switcher's bar the way a link peek floats over
/// a page. Its pages sit along the bottom, under your thumb; it's as tall as
/// the page it shows. It closes with the gear, the X or a tap outside, and
/// never by swiping.
struct SettingsPanel: View {
    let model: SettingsPanelModel
    let settings: AppSettings
    /// Height of the bar it sits above.
    let bottomInset: CGFloat

    @State private var keyboardHeight: CGFloat = 0

    private static let margin: CGFloat = 8
    /// The clipboard and dictation buttons sit this far above the keyboard.
    private static let keyboardButtons: CGFloat = 56

    static func motion(opening: Bool) -> Animation {
        opening ? .spring(response: 0.3, dampingFraction: 0.82) : .easeOut(duration: 0.16)
    }

    var body: some View {
        // Read here, not in the geometry reader: its content can miss a change
        // made while it is being laid out, leaving the panel closed.
        let isOpen = model.isOpen
        let isTyping = keyboardHeight > 0

        GeometryReader { geometry in
            let lift = isTyping
                ? max(0, keyboardHeight - geometry.safeAreaInsets.bottom) + Self.keyboardButtons
                : bottomInset + Self.margin

            ZStack(alignment: .bottomTrailing) {
                if isOpen {
                    Color.black.opacity(0.35)
                        .contentShape(.rect)
                        .ignoresSafeArea(edges: .top)
                        .padding(.bottom, bottomInset)
                        // A tap, so a stray swipe does nothing. Not while a
                        // site is being edited: that ends with Save or Cancel.
                        .onTapGesture { if !model.isEditingSite { close() } }
                        .accessibilityLabel("Close settings")
                        .accessibilityAddTraits(.isButton)
                        .transition(.opacity)

                    SettingsPanelCard(
                        model: model,
                        settings: settings,
                        maxHeight: geometry.size.height - lift - Self.margin,
                        isTyping: isTyping,
                        onClose: close
                    )
                    .frame(maxWidth: 420)
                    .padding(.horizontal, Self.margin)
                    .padding(.bottom, lift)
                    .transition(.scale(scale: 0.9, anchor: UnitPoint(x: 0.9, y: 0.95)).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
        // Follows the keyboard itself, to stay clear of the buttons above it.
        .ignoresSafeArea(.keyboard)
        .allowsHitTesting(isOpen)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
            let height = model.isOpen ? max(0, UIScreen.main.bounds.height - frame.minY) : 0
            guard height != keyboardHeight else { return }
            let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
            withAnimation(.easeOut(duration: max(0.15, duration))) { keyboardHeight = height }
        }
        .onChange(of: isOpen) { if !isOpen { SettingsPanelCard.endTyping() } }
    }

    private func close() {
        withAnimation(Self.motion(opening: false)) { model.close() }
    }
}

/// The panel itself: a title, the page, and the pages to switch between.
private struct SettingsPanelCard: View {
    let model: SettingsPanelModel
    @Bindable var settings: AppSettings
    let maxHeight: CGFloat
    let isTyping: Bool
    let onClose: () -> Void

    @State private var contentHeight: CGFloat = 0

    private static let headerHeight: CGFloat = 46
    private static let stripHeight: CGFloat = 62
    private static let errorHeight: CGFloat = 44

    static func endTyping() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var siteError: String? { model.isEditingSite ? model.siteDraft?.error : nil }

    private var showsFooter: Bool { model.isEditingSite || !isTyping }

    var body: some View {
        let footer = (showsFooter ? Self.stripHeight : 0) + (siteError == nil ? 0 : Self.errorHeight)
        VStack(spacing: 0) {
            header
            content(maxHeight: max(80, maxHeight - Self.headerHeight - footer))
            if model.isEditingSite {
                if let siteError {
                    Text(siteError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 18)
                        .frame(maxWidth: .infinity, maxHeight: Self.errorHeight, alignment: .leading)
                        .frame(height: Self.errorHeight)
                        .accessibilityLabel("Cannot save: \(siteError)")
                }
                editorButtons
            } else if !isTyping {
                SettingsPageStrip(model: model)
                    .frame(height: Self.stripHeight)
            }
        }
        .environment(\.showsSettingsHelp, model.showsHelp)
        .environment(\.settingsGroupFill, AnyShapeStyle(SettingsColors.group))
        .background(.regularMaterial)
        .clipShape(.rect(cornerRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 20)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var header: some View {
        HStack(spacing: 0) {
            if model.path.isEmpty || model.isEditingSite {
                Text(model.title)
                    .padding(.leading, 18)
                    .accessibilityAddTraits(.isHeader)
            } else {
                Button { model.back() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .foregroundStyle(.tint)
                        Text(model.title)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: Self.headerHeight)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back from \(model.title)")
            }
            Spacer(minLength: 4)
            headerButton(model.showsHelp ? "questionmark.circle.fill" : "questionmark.circle",
                         label: "Explain these settings", isOn: model.showsHelp) {
                withAnimation(.snappy(duration: 0.25)) { model.showsHelp.toggle() }
            }
            if isTyping {
                Button("Done") { Self.endTyping() }
                    .padding(.trailing, 16)
                    .padding(.leading, 8)
                    .frame(height: Self.headerHeight)
            } else {
                headerButton("xmark", label: "Close settings", action: onClose)
                    .padding(.trailing, 4)
            }
        }
        .font(.headline)
        .lineLimit(1)
        .frame(height: Self.headerHeight)
    }

    private func headerButton(_ symbol: String, label: String, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 44, height: Self.headerHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// In place of the pages, so a half-edited site isn't left by a stray tap.
    private var editorButtons: some View {
        HStack(spacing: 10) {
            Button { model.back() } label: {
                Text("Cancel")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(SettingsColors.well, in: .rect(cornerRadius: 14, style: .continuous))
                    .contentShape(.rect)
            }
            Button(action: saveSite) {
                Text("Save")
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(.tint, in: .rect(cornerRadius: 14, style: .continuous))
                    .contentShape(.rect)
            }
        }
        .buttonStyle(.plain)
        .font(.body.weight(.semibold))
        .padding(.horizontal, 12)
        .frame(height: Self.stripHeight)
    }

    private func saveSite() {
        guard let draft = model.siteDraft else { return }
        var site = draft.site
        site.shortcuts = draft.shortcuts.components(separatedBy: ",")
        if let message = settings.searchSites.save(site) {
            draft.error = message
            // Room for the error and the field it's about.
            Self.endTyping()
        } else {
            SiteIconStore.shared.prefetch(hosts: [site.host])
            model.back()
        }
    }

    // MARK: - Pages

    @ViewBuilder
    private func content(maxHeight: CGFloat) -> some View {
        switch model.path.last {
        // Lists scroll by themselves: rows can be dragged and swiped away.
        case .searchSites:
            SearchSitesSettings(settings: settings, model: model)
                .frame(height: min(maxHeight, 560))
        case .requests where !OpenAIRequestLog.shared.requests.isEmpty:
            OpenAIRequestHistoryView(onOpen: { model.push(.request($0)) })
                .frame(height: min(maxHeight, 560))
        default:
            ScrollView {
                VStack(spacing: 10) { pageContent }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        withAnimation(contentHeight == 0 ? nil : .snappy(duration: 0.22)) { contentHeight = height }
                    }
            }
            // A new page starts at its top.
            .id(PageID(page: model.page, subpage: model.path.last))
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .frame(height: min(contentHeight, maxHeight))
        }
    }

    private struct PageID: Hashable {
        let page: SettingsPage
        let subpage: String

        init(page: SettingsPage, subpage: SettingsSubpage?) {
            self.page = page
            self.subpage = subpage.map { "\($0)" } ?? ""
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch model.path.last {
        case nil:
            switch model.page {
            case .search: SearchSettingsPage(settings: settings, model: model)
            case .voice: VoiceSettingsPage(settings: settings, model: model)
            case .blocking: BlockingSettingsPage(settings: settings)
            case .youtube: YouTubeSettingsRows(settings: settings, onCountdowns: { model.push(.countdowns) })
            case .instagram: InstagramSettingsPage(settings: settings)
            case .x: XSettingsPage(settings: settings)
            case .data: DataSettingsPage(settings: settings, model: model)
            }
        case .siteEditor:
            if let draft = model.siteDraft {
                SearchSiteEditor(settings: settings, draft: draft, onRemoved: { model.back() })
            }
        case .countdowns: CountdownSettingsRows(settings: settings)
        case .openAI: OpenAISettingsPage(settings: settings, model: model)
        case .languages(let textFields):
            OpenAILanguageRows(languages: textFields ? $settings.textDictation.languages : $settings.openAIDictation.languages)
        case .request(let id):
            if let request = OpenAIRequestLog.shared.requests.first(where: { $0.id == id }) {
                OpenAIRequestDetail(request: request)
            } else {
                // The log keeps the latest 500, so a new request can push this one out.
                SettingsNote("This request is no longer in the history.")
                    .padding(.vertical, 12)
            }
        case .debug:
            #if DEBUG
            DebugSettingsPage(settings: settings)
            #else
            EmptyView()
            #endif
        case .searchSites: EmptyView()
        case .requests:
            SettingsNote("No requests yet. Dictate with OpenAI and each request shows up here.")
                .padding(.vertical, 12)
        }
    }
}

/// The pages, along the bottom of the panel. Tap one, or slide along them.
private struct SettingsPageStrip: View {
    let model: SettingsPanelModel
    private static let inset: CGFloat = 8

    var body: some View {
        let selected = SettingsPage.allCases.firstIndex(of: model.page) ?? 0
        GeometryReader { geometry in
            let width = max(0, geometry.size.width - 2 * Self.inset)
            let itemWidth = width / CGFloat(SettingsPage.allCases.count)

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.accentColor.opacity(0.15))
                    .frame(width: itemWidth, height: 50)
                    .offset(x: CGFloat(selected) * itemWidth)
                    .animation(.snappy(duration: 0.2), value: selected)

                HStack(spacing: 0) {
                    ForEach(SettingsPage.allCases) { page in
                        item(page, isSelected: page == SettingsPage.allCases[selected], width: itemWidth)
                    }
                }
            }
            .padding(.horizontal, Self.inset)
            .padding(.top, 5)
            .overlay {
                TouchSurface(
                    onBegan: { show(.at(x: $0.x - Self.inset, width: width), isNewTouch: true) },
                    onMoved: { show(.at(x: $0.x - Self.inset, width: width), isNewTouch: false) },
                    onEnded: { _ in },
                    onCancelled: {}
                )
            }
        }
        .overlay(alignment: .top) { Divider() }
    }

    private func item(_ page: SettingsPage, isSelected: Bool, width: CGFloat) -> some View {
        VStack(spacing: 3) {
            Image(systemName: page.symbol)
                .font(.system(size: 18, weight: .medium))
                .frame(height: 22)
            Text(page.shortTitle)
                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        .frame(width: width, height: 50)
        .accessibilityElement()
        .accessibilityLabel(page.title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.show(page) }
    }

    private func show(_ page: SettingsPage, isNewTouch: Bool) {
        // Touching the page you're on goes back to its top level.
        guard page != model.page || (isNewTouch && !model.path.isEmpty) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        model.show(page)
    }
}
