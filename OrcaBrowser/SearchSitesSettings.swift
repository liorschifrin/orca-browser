import SwiftUI

/// One place to manage every site you can search: which are typed with a
/// shortcut, which are on the voice layout, and how each looks in each place.
struct SearchSitesSettings: View {
    @Bindable var settings: AppSettings
    let model: SettingsPanelModel
    @State private var filter = Filter.all
    @State private var message: String?
    @Environment(\.showsSettingsHelp) private var showsHelp

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", typing = "Typing", voice = "Voice"
        var id: Self { self }
    }

    private var sites: [SearchSite] {
        switch filter {
        case .all: settings.searchSites.sites
        case .typing: settings.searchSites.sites.filter(\.usesTyping)
        case .voice: settings.searchSites.voiceSites
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            SettingsChoices(options: Filter.allCases.map { ($0, $0.rawValue) }, selection: $filter, fills: true)
                .padding(.horizontal, 12)
            if let message {
                SettingsNote(message)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
            } else if showsHelp || filter == .voice {
                SettingsNote(footer)
                    .padding(.horizontal, 12)
            }
            list
        }
        .onChange(of: filter) { message = nil }
        .onAppear { SiteIconStore.shared.prefetch(hosts: settings.searchSites.sites.map(\.host)) }
    }

    private var list: some View {
        List {
            if filter == .voice {
                VoiceLayoutPreview(destinations: settings.searchSites.voiceSites.map(\.voiceDestination))
                    .frame(height: settings.searchSites.voiceCount < 7 ? 220 : 320)
                    .listRowBackground(SettingsColors.group)
                    .listRowInsets(EdgeInsets())
                    .moveDisabled(true)
                    .deleteDisabled(true)
            }
            Section {
                ForEach(sites) { site in
                    row(site)
                        .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 10))
                }
                .onMove(perform: filter == .voice ? { source, target in
                    settings.searchSites.moveVoice(from: source, to: target)
                } : nil)
                .onDelete(perform: filter == .voice ? nil : { offsets in
                    for id in offsets.map({ sites[$0].id }) { message = settings.searchSites.remove(id) ?? message }
                })
            }
            .listRowBackground(SettingsColors.group)
            Section {
                Button("Add site", systemImage: "plus") {
                    model.edit(SearchSite(name: "", template: "https://example.com/search?q=%s"), isNew: true)
                }
            }
            .listRowBackground(SettingsColors.group)
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(10)
        .scrollContentBackground(.hidden)
        .contentMargins(.horizontal, 12, for: .scrollContent)
        .contentMargins(.vertical, 2, for: .scrollContent)
        .environment(\.editMode, .constant(filter == .voice ? .active : .inactive))
    }

    private var footer: String {
        switch filter {
        case .all:
            "Type a shortcut and a space to search a site, or choose it from the voice layout. Tap a site to edit it; the keyboard and microphone buttons turn each use on or off."
        case .typing:
            "Type a shortcut and a space, or tap a suggestion. Press delete once to turn the chip back into text, or tap × to clear everything."
        case .voice:
            "\(settings.searchSites.voiceCount) of \(SearchSitePreferences.maxVoiceSites) on. The first is the center and default; the rest start at the left and go clockwise. Drag to reorder."
        }
    }

    /// Shows a site with independent controls for typing and voice use.
    private func row(_ site: SearchSite) -> some View {
        HStack(spacing: 12) {
            Button { model.edit(site, isNew: false) } label: {
                HStack(spacing: 12) {
                    SiteIconView(icon: site.typingIcon, siteID: site.id, host: site.host,
                                 tint: SiteAppearance.color(siteID: site.id, host: site.host, setting: site.typingColor))
                        .frame(width: 24, height: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(site.name).foregroundStyle(.primary)
                        Text(subtitle(site)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            useButton("keyboard", isOn: site.usesTyping, label: "Typing", site: site.name) {
                message = settings.searchSites.setUse(site.id, typing: !site.usesTyping)
            }
            useButton("mic", isOn: site.usesVoice, label: "Voice", site: site.name) {
                message = settings.searchSites.setUse(site.id, voice: !site.usesVoice)
            }
        }
    }

    /// Describes voice position in the voice filter and shortcuts in the other filters.
    private func subtitle(_ site: SearchSite) -> String {
        if filter == .voice, let index = settings.searchSites.voiceSites.firstIndex(where: { $0.id == site.id }) {
            return index == 0 ? "Center · default" : index == 1 ? "1 · Left" : "\(index) · Clockwise"
        }
        return site.shortcuts.isEmpty ? "No shortcut" : site.shortcuts.joined(separator: ", ")
    }

    /// Creates an accessible use toggle named for both its purpose and site.
    private func useButton(_ symbol: String, isOn: Bool, label: String, site: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(isOn ? Color.accentColor : Color.secondary.opacity(0.5))
                .frame(width: 34, height: 34)
                .background(isOn ? Color.accentColor.opacity(0.14) : Color.clear, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label) search for \(site)")
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

private struct VoiceLayoutPreview: View {
    let destinations: [VoiceQueryDestination]

    var body: some View {
        GeometryReader { geometry in
            let layout = VoiceQueryLayout(count: destinations.count, availableWidth: geometry.size.width)
            ZStack {
                ForEach(Array(destinations.enumerated()), id: \.element) { index, destination in
                    let size = index == 0 ? layout.centerSize : layout.outerSize
                    let offset = layout.offset(at: index)
                    VStack(spacing: 4) {
                        VoiceDestinationIcon(destination: destination, tint: destination.selectionColor)
                        Text(index == 0 ? destination.rawValue : "\(index). \(destination.rawValue)")
                            .font(.caption2)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(width: size, height: size)
                    .background(destination.selectionColor.opacity(index == 0 ? 0.22 : 0.1), in: .rect(cornerRadius: layout.isCircular ? size / 2 : 24))
                    .position(x: geometry.size.width / 2 + offset.x, y: geometry.size.height / 2 + offset.y)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(destinations.count) destinations" + (destinations.first.map { ", with \($0.rawValue) in the center" } ?? ""))
    }
}

private enum SiteSymbols {
    static let all = [
        "magnifyingglass", "sparkles", "play.rectangle", "bubble.left.and.bubble.right", "cart", "map",
        "text.bubble", "book", "magnifyingglass.circle", "globe", "star", "music.note", "photo", "film",
        "newspaper", "bag", "house", "character.bubble", "person.2", "bolt",
    ]
}

/// The fields of one site. The panel around it has Save and Cancel.
struct SearchSiteEditor: View {
    @Bindable var settings: AppSettings
    @Bindable var draft: SearchSiteDraft
    let onRemoved: () -> Void

    private var site: SearchSite { draft.site }

    var body: some View {
        SettingsGroup {
            SettingsField(title: "Name") {
                TextField("Name", text: $draft.site.name)
            }
            SettingsField(title: "Search URL", help: "HTTPS, with exactly one %s where the query belongs. Edit the domain or its parameters to change region or language.") {
                urlField("https://example.com/search?q=%s", text: $draft.site.template)
            }
            SettingsField(title: "Suggestions URL", help: "Optional. While this site's chip is showing, what you type is sent here for suggestions instead of to Google. Most sites' OpenSearch suggestion URLs work, with one %s.") {
                urlField("None", text: $draft.site.suggestionTemplate)
            }
        }
        SettingsGroup {
            SettingsToggle("Search by typing", isOn: $draft.site.usesTyping)
            SettingsField(title: "Shortcuts", help: "Separated by commas. Type one and a space to search this site.") {
                TextField("None", text: $draft.shortcuts)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            IconChoice(selection: $draft.site.typingIcon, tint: resolved(site.typingColor)) {
                SearchProviderChip(provider: previewProvider, showsClose: true)
            }
            ColorChoice(selection: $draft.site.typingColor, resolved: resolved(site.typingColor))
        }
        SettingsGroup {
            SettingsToggle("Search by voice", isOn: $draft.site.usesVoice,
                           help: site.opensChatGPTApp ? "Voice opens this in the ChatGPT app." : nil)
            IconChoice(selection: $draft.site.voiceIcon, tint: resolved(site.voiceColor)) {
                VStack(spacing: 4) {
                    VoiceDestinationIcon(destination: site.voiceDestination, tint: resolved(site.voiceColor))
                    Text(site.name.isEmpty ? "Name" : site.name).font(.caption2).lineLimit(1)
                }
                .frame(width: 80, height: 60)
                .background(resolved(site.voiceColor).opacity(0.18), in: .rect(cornerRadius: 18))
            }
            ColorChoice(selection: $draft.site.voiceColor, resolved: resolved(site.voiceColor))
        }
        SettingsGroup {
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                SiteIconStore.shared.refresh(host: site.host)
            } label: {
                SettingsRow(title: "Refresh site icon", help: "Fetched from the site itself and kept on this phone.") {
                    Image(systemName: "arrow.clockwise").foregroundStyle(.secondary)
                }
            }
            .buttonStyle(SettingsRowStyle())
            .disabled(site.host.isEmpty)
            if !draft.isNew {
                SettingsClearRow(title: "Remove site", options: [("Remove", remove)])
            }
        }
        .onAppear { SiteIconStore.shared.prefetch(hosts: [draft.startHost]) }
    }

    private func urlField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text, axis: .vertical)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
    }

    private var previewProvider: SearchProvider {
        var candidate = site
        candidate.name = site.name.isEmpty ? "Name" : site.name
        return candidate.provider
    }

    /// Resolves a stored color choice for the site preview.
    private func resolved(_ color: SiteColor) -> Color {
        SiteAppearance.color(siteID: site.id, host: site.host, setting: color)
    }

    private func remove() {
        if let message = settings.searchSites.remove(site.id) { draft.error = message } else { onRemoved() }
    }
}

/// Every icon a site can have, with how the chosen one looks in use.
private struct IconChoice<Preview: View>: View {
    @Binding var selection: SiteIconChoice
    let tint: Color
    @ViewBuilder let preview: Preview

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Icon")
                Spacer()
                preview
            }
            .frame(minHeight: 34)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 38), spacing: 4)], spacing: 4) {
                choice(.site, symbol: "photo.on.rectangle", label: "Site icon")
                ForEach(SiteSymbols.all, id: \.self) { choice(.symbol($0), symbol: $0, label: $0) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func choice(_ icon: SiteIconChoice, symbol: String, label: String) -> some View {
        let isSelected = icon == selection
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            selection = icon
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 16))
                .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(isSelected ? AnyShapeStyle(tint) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 10, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct ColorChoice: View {
    @Binding var selection: SiteColor
    let resolved: Color

    var body: some View {
        SettingsToggle("Use the site’s colour", isOn: Binding(
            get: { selection == .site },
            set: { selection = $0 ? .site : .custom(SiteColors.hex(of: resolved)) }
        ))
        if selection != .site {
            SettingsRow(title: "Colour") {
                ColorPicker("Colour", selection: Binding(
                    get: { resolved },
                    set: { selection = .custom(SiteColors.hex(of: $0)) }
                ), supportsOpacity: false)
                .labelsHidden()
            }
        }
    }
}
