import AVFoundation
import SwiftUI

/// The first thing on a new install: what to turn on, then the tutorial.
struct SetupScreen: View {
    @Bindable var settings: AppSettings
    let onFinish: (_ showingSteps: Bool) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(spacing: 6) {
                    Text("Welcome to Orca")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Turn on what you want. You can change these later in Settings.")
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .padding(.top, 36)
                .padding(.bottom, 14)

                section("YouTube") {
                    SettingsToggle("Hide Shorts", isOn: $settings.hideShorts,
                                   help: "Removes Shorts shelves and cards.")
                    SettingsToggle("Open Shorts as regular videos", isOn: $settings.opensShortsAsVideos,
                                   help: "Plays a Short in the normal player.")
                    SettingsToggle("Slow down YouTube", isOn: $settings.slowsDownYouTube,
                                   help: "A 10-second wait before recommendations and videos.")
                }
                section("Instagram") {
                    SettingsToggle("Daily reel limit", isOn: $settings.limitsReels,
                                   help: "\(settings.reelLimit) reels a day.")
                }
                section("X") {
                    SettingsToggle("Daily post limit", isOn: $settings.limitsXPosts,
                                   help: "\(settings.xPostLimit) posts a day on the home page.")
                }
                section("Clipboard") {
                    SettingsToggle("Save clipboard history", isOn: $settings.savesClipboardHistory,
                                   help: "Keeps what you copy on this iPhone, so you can use it again. Skips Incognito and passwords.")
                }
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .environment(\.showsSettingsHelp, true)
        .environment(\.settingsGroupFill, AnyShapeStyle(Color(.secondarySystemGroupedBackground)))
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 4) {
                Button { onFinish(true) } label: {
                    Text("Show me around")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(.tint, in: .capsule)
                }
                .buttonStyle(PressableButtonStyle())
                Button { onFinish(false) } label: {
                    Text("Skip the tutorial")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .frame(maxWidth: .infinity)
            .background(Color(.systemGroupedBackground))
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .accessibilityAddTraits(.isModal)
    }

    private func section(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 14)
                .accessibilityAddTraits(.isHeader)
            SettingsGroup(content: rows)
        }
    }
}

/// The tutorial's card for what's on screen now. `BrowserView` leaves it out
/// while something it would cover is open.
struct TutorialCard: View {
    /// What the app is showing, which decides what the card says.
    enum Place { case page, search, switcher }

    let tutorial: Tutorial
    let place: Place
    /// The current tab has no page yet.
    let isBlank: Bool

    @State private var microphone = AVAudioApplication.shared.recordPermission
    @Environment(\.scenePhase) private var scenePhase

    /// Whether the current step has something to say in this place.
    static func shows(_ stage: Tutorial.Stage?, in place: Place) -> Bool {
        switch stage {
        case nil, .setup: false
        case .more: place == .page
        case .step(let step):
            switch place {
            case .page: true
            case .search: step == .search || step == .quickSearch
            case .switcher: step == .tabs
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let step = tutorial.step {
                stepContent(step)
            } else {
                moreContent
            }
        }
        .padding([.horizontal, .top], 16)
        .padding(.bottom, place == .switcher ? 14 : 8)
        .frame(maxWidth: 420, alignment: .leading)
        .padding(.bottom, pointsAtPlus ? TutorialCardShape.tailHeight : 0)
        .background(.regularMaterial, in: TutorialCardShape(hasTail: pointsAtPlus))
        .shadow(color: .black.opacity(0.2), radius: 14, y: 4)
        .padding(.horizontal, 12)
        .accessibilityElement(children: .contain)
        .onChange(of: scenePhase) {
            // Back from Settings, where it can be changed.
            if scenePhase == .active { microphone = AVAudioApplication.shared.recordPermission }
        }
    }

    private var pointsAtPlus: Bool {
        guard place == .page, let step = tutorial.step else { return false }
        return switch step {
        case .search: true
        case .quickSearch: tutorial.hasCopiedExample
        case .voice: microphone == .granted
        case .links, .tabs: false
        }
    }

    // MARK: - Steps

    @ViewBuilder
    private func stepContent(_ step: Tutorial.Step) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol(step))
                .font(.headline)
                .foregroundStyle(.tint)
                .frame(width: 26)
                .accessibilityHidden(true)
            Text(title(step))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            if let index = tutorial.steps.firstIndex(of: step) {
                Text("\(index + 1) of \(tutorial.steps.count)")
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        Text(detail(step))
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
        // Tapping a tab moves on from the switcher, and a short card hides less of it.
        if place != .switcher {
            HStack(spacing: 8) {
                switch step {
                // In search too: skipping the step before can leave it open.
                case .quickSearch where !tutorial.hasCopiedExample:
                    actionButton("Copy “\(Tutorial.example)”") {
                        withAnimation(.snappy(duration: 0.2)) { tutorial.copyExample() }
                    }
                case .voice where microphone == .undetermined:
                    actionButton("Allow microphone", action: allowMicrophone)
                default: EmptyView()
                }
                Spacer(minLength: 0)
                quietButton("End") { tutorial.end() }
                quietButton("Skip") { tutorial.next() }
                    .accessibilityLabel("Skip this step")
            }
        }
    }

    private func symbol(_ step: Tutorial.Step) -> String {
        switch step {
        case .search: "magnifyingglass"
        case .quickSearch: "doc.on.clipboard"
        case .links: "hand.tap"
        case .tabs: "square.on.square"
        case .voice: "mic"
        }
    }

    private func title(_ step: Tutorial.Step) -> String {
        switch step {
        case .search: "Search"
        case .quickSearch: "Quick search"
        case .links: "Peek at a link"
        case .tabs: place == .switcher ? "Your tabs" : "See your tabs"
        case .voice: "Search by voice"
        }
    }

    private func detail(_ step: Tutorial.Step) -> String {
        switch step {
        case .search:
            return place == .search
                ? "Type anything, or a web address, then tap Go."
                : "Tap + and look something up."
        case .quickSearch:
            guard tutorial.hasCopiedExample else {
                return "Search for anything you've copied in one tap. Copy this to try it."
            }
            return place == .search
                ? "What you copied is just above the keyboard. Tap it to search."
                : "Copied. Now tap +, then tap what you copied."
        case .links:
            return isBlank
                ? "Open a page first. Then hold a link on it to see where it goes."
                : "Hold any link on this page. You can open it in a new tab from there, or tap outside to close it."
        case .tabs:
            return place == .switcher
                ? "Swipe sideways to browse and up to close one. Settings is the gear. Tap a tab to go on."
                : "Swipe up on the bar at the bottom, or tap the button on its left."
        case .voice:
            return switch microphone {
            case .undetermined: "Orca needs the microphone for this."
            case .denied: "The microphone is off for Orca. You can turn it on in the iPhone's Settings app."
            default: "Swipe up from + and keep holding. Speak, slide to where you want to search, then let go."
            }
        }
    }

    private func allowMicrophone() {
        Task {
            let isGranted = await AVAudioApplication.requestRecordPermission()
            withAnimation(.snappy(duration: 0.2)) { microphone = isGranted ? .granted : .denied }
            // So the first try isn't spent waiting for the speech model.
            if isGranted { try? await OnDeviceTranscription.downloadModel() }
        }
    }

    // MARK: - The last card

    @ViewBuilder
    private var moreContent: some View {
        Text("A few more things")
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
        VStack(alignment: .leading, spacing: 10) {
            tip("chevron.left", "Hold the back button for every page this tab has been to.")
            tip("chevron.up", "Tap this beside a site's name for its ad blocking and other settings.")
            tip("character.cursor.ibeam", "Type yt and a space to search YouTube. Other sites have shortcuts too.")
        }
        .font(.subheadline)
        HStack {
            Text("Replay this from Settings, under Data.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            actionButton("Done") { tutorial.end() }
        }
    }

    private func tip(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .fontWeight(.semibold)
                .foregroundStyle(.tint)
                .frame(width: 26)
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Buttons

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(minHeight: 40)
                .background(.tint, in: .capsule)
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func quietButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .frame(minHeight: 40)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// A rounded card, with a tail in the middle of its bottom edge when it points
/// at the + button below it.
private struct TutorialCardShape: Shape {
    let hasTail: Bool
    static let tailHeight: CGFloat = 12
    private static let tailWidth: CGFloat = 28

    func path(in rect: CGRect) -> Path {
        var card = rect
        if hasTail { card.size.height -= Self.tailHeight }
        let body = Path(roundedRect: card, cornerRadius: 24, style: .continuous)
        guard hasTail else { return body }
        var tail = Path()
        tail.move(to: CGPoint(x: card.midX - Self.tailWidth / 2, y: card.maxY - 1))
        tail.addLine(to: CGPoint(x: card.midX, y: rect.maxY))
        tail.addLine(to: CGPoint(x: card.midX + Self.tailWidth / 2, y: card.maxY - 1))
        tail.closeSubpath()
        return body.union(tail)
    }
}
