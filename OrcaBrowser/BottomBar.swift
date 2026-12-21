import SwiftUI

/// The floating bar at the bottom of the screen.
///
///     [ tabs ]  [      +      ]  [ back ]
///     [ site name .......... settings reload ]
///
/// Everything is within thumb reach on purpose.
struct BottomBar: View {
    let tab: Tab
    let tabCount: Int
    let plusButtonWidth: CGFloat
    let onNewTab: () -> Void
    let voiceQuery: VoiceQuery
    let onEditAddress: () -> Void
    /// Called when the site settings caret in the address bar is tapped.
    let onSiteMenu: () -> Void
    let onShowTabs: () -> Void
    /// What holding the tabs button offers.
    let tabsMenu: () -> [HoldMenuItem]
    /// Called when the build stamp is pressed and held.
    let onShowBuildNotes: () -> Void
    /// Called when the badge for a Wi-Fi network that wants a sign-in is tapped.
    let onNetworkSignIn: () -> Void
    /// Called with the selected destination address for a finished voice search.
    let onVoiceSearch: (URL) -> Void

    @State private var plusButtonFrame = CGRect.zero
    @State private var backButtonFrame = CGRect.zero
    @State private var showHistory = false
    @State private var isHoldingTabs = false

    var body: some View {
        VStack(spacing: 0) {
            ProgressLine(tab: tab)

            VStack(spacing: 2) {
                HStack(spacing: 12) {
                    TabSwitcherButton(count: tabCount, isHolding: $isHoldingTabs, menu: tabsMenu, action: onShowTabs)

                    NetworkBadge(maxWidth: networkBadgeRoom, onSignIn: onNetworkSignIn)

                    #if DEBUG
                    // The network badge takes this spot while it shows.
                    if AppSettings.shared.showDebugStats, NetworkStatus.shared.state == .online {
                        DebugStatsAnchor()
                    }
                    #endif

                    Spacer()

                    if let stamp = BuildStamp.current, showsBuildStamp || stamp.isMain {
                        BuildStampLabel(stamp: stamp, onOpen: onShowBuildNotes)
                    }

                    HistoryBackButton(tab: tab, showHistory: $showHistory)
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .named("browserToolbar"))
                        } action: { backButtonFrame = $0 }
                }
                // Centered on the bar, whatever sits on either side of it.
                .overlay {
                    VoiceNewTabButton(width: plusButtonWidth, query: voiceQuery, onTap: onNewTab, onSearch: onVoiceSearch)
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .named("browserToolbar"))
                        } action: { plusButtonFrame = $0 }
                }

                siteCapsule
                    // Clear the screen's rounded bottom corners.
                    .padding(.horizontal, 24)
            }
            .padding(.horizontal, 20)
            .padding(.top, 2)
            .padding(.bottom, 0)
        }
        // The blurred strip extends down under the home indicator.
        .background(.bar)
        // No `.contentShape(.rect)` here: it would limit touches to the bar's
        // own rectangle, and the history list floats above it.
        .coordinateSpace(name: "browserToolbar")
        // Off while a held button's list is open, so the swipe can't compete
        // with (or cancel) the touches that pick an entry from it.
        .simultaneousGesture(
            DragGesture(minimumDistance: 20, coordinateSpace: .named("browserToolbar"))
                .onEnded { value in
                    // Drags starting on + belong to voice search; Back owns
                    // its history menu, even when the finger moves outside.
                    guard !plusButtonFrame.insetBy(dx: -8, dy: -8).contains(value.startLocation),
                          !backButtonFrame.insetBy(dx: -8, dy: -8).contains(value.startLocation),
                          value.translation.height < -30,
                          -value.translation.height > abs(value.translation.width) else { return }
                    onShowTabs()
                },
            including: showHistory || isHoldingTabs ? .subviews : .all
        )
    }

    /// Room between the tabs button and the + button, so the badge never
    /// reaches under +, which owns touches in its capsule.
    private var networkBadgeRoom: CGFloat? {
        guard plusButtonFrame != .zero else { return nil }
        // The row's side padding, the tabs button, and the row's spacing.
        return max(0, plusButtonFrame.minX - 20 - 44 - 12 - 8)
    }

    /// Follows the debug settings switch. Release builds have no switch, so a
    /// stamped one always shows it.
    private var showsBuildStamp: Bool {
        #if DEBUG
        AppSettings.shared.showDebugStats
        #else
        true
        #endif
    }

    private var siteCapsule: some View {
        ZStack {
            // Tapping the capsule edits the address.
            Button(action: onEditAddress) {
                Color.clear.contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit Address")

            // On plain-http pages, "Not Secure" goes first; where it would
            // squeeze the name, only its icon stays.
            ViewThatFits(in: .horizontal) {
                siteName(warning: tab.isNotSecure ? "Not Secure" : nil)
                    .fixedSize()
                // Long names are cut short here.
                siteName(warning: tab.isNotSecure ? "" : nil)
            }
            .allowsHitTesting(false)
            .font(.caption.weight(.medium))
            .accessibilityElement(children: .combine)
            // Keeps the name clear of the buttons on either side.
            .padding(.horizontal, 72)

            HStack(spacing: 0) {
                if let url = tab.url {
                    CopyURLButton(url: url, isPrivate: tab.isIncognito)
                    if tab.isYouTube, AppSettings.shared.showsAddToPlay {
                        AddToPlayButton(url: url, isPrivate: tab.isIncognito)
                    }
                }
                Spacer()
                // Only web pages have a site to configure.
                if ContentBlocker.site(for: tab.url) != nil {
                    siteSettingsButton
                }
                reloadButton
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 24)
        .background(.thinMaterial, in: .capsule)
    }

    /// The site name, after a warning icon and `warning` when there is one.
    private func siteName(warning: String?) -> some View {
        HStack(spacing: 4) {
            if let warning {
                Text("\(Image(systemName: "exclamationmark.triangle.fill")) \(warning)")
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityLabel("Not Secure")
            }
            Text(tab.displayName)
        }
        .lineLimit(1)
    }

    private var siteSettingsButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.5)
            onSiteMenu()
        } label: {
            CapsuleIcon(systemName: "chevron.up")
        }
        .accessibilityLabel("Site Settings")
    }

    private var reloadButton: some View {
        Group {
            Button {
                tab.isLoading ? tab.stopLoading() : tab.reload()
            } label: {
                Image(systemName: tab.isLoading ? "xmark" : "arrow.clockwise")
                    .font(.footnote.weight(.semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(.rect)
            }
            .disabled(tab.isBlank)
            .accessibilityLabel(tab.isLoading ? "Stop" : "Reload")
        }
    }
}

/// Says so while the internet can't be reached; hidden otherwise. On a
/// Wi-Fi network that wants a sign-in, tapping it opens the sign-in page;
/// with no internet, it checks again.
private struct NetworkBadge: View {
    /// With large text the words don't fit, and only the icon shows.
    let maxWidth: CGFloat?
    let onSignIn: () -> Void
    private let network = NetworkStatus.shared

    var body: some View {
        Group {
            switch network.state {
            case .online:
                EmptyView()
            case .offline:
                label("Offline", systemName: "wifi.slash")
                    .accessibilityElement(children: .combine)
            case .noInternet:
                Button(action: network.recheck) {
                    label("No Internet", systemName: "wifi.exclamationmark")
                }
                .accessibilityHint("Checks the connection again")
            case .needsSignIn:
                Button(action: onSignIn) {
                    label("Sign In", systemName: "person.badge.key")
                }
                .accessibilityLabel("Sign in to Wi-Fi")
            }
        }
        .buttonStyle(.plain)
        .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .leading)))
        .animation(.snappy(duration: 0.2), value: network.state)
    }

    private func label(_ text: String, systemName: String) -> some View {
        ViewThatFits(in: .horizontal) {
            capsule {
                HStack(spacing: 4) {
                    Image(systemName: systemName)
                    Text(text)
                }
            }
            capsule { Image(systemName: systemName) }
        }
        .frame(maxWidth: maxWidth, alignment: .leading)
        .accessibilityLabel(text)
    }

    private func capsule(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .font(.caption2.weight(.semibold))
            // Past this the icon outgrows the pill's fixed height.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(.thinMaterial, in: .capsule)
            .fixedSize()
    }
}

/// Copies the page address to the clipboard, with a brief checkmark.
private struct CopyURLButton: View {
    let url: URL
    let isPrivate: Bool
    @State private var didCopy = false

    var body: some View {
        Button {
            ClipboardCache.shared.copy(url, fromPrivateTab: isPrivate)
            flash($didCopy)
        } label: {
            CapsuleIcon(systemName: didCopy ? "checkmark" : "doc.on.doc")
        }
        .accessibilityLabel("Copy Link")
    }
}

/// Asks for tags, then adds the video to Play. Only shown on YouTube.
private struct AddToPlayButton: View {
    let url: URL
    let isPrivate: Bool

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.5)
            AddToPlay.chooseTags(for: url, isPrivate: isPrivate)
        } label: {
            CapsuleIcon(systemName: "text.badge.plus")
        }
        .accessibilityLabel("Add Video to Play")
    }
}

private struct CapsuleIcon: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.footnote.weight(.semibold))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 24, height: 24)
            .contentShape(.rect)
    }
}

/// Confirms a tap: a small haptic, and `flag` is true for a second.
@MainActor
private func flash(_ flag: Binding<Bool>) {
    UINotificationFeedbackGenerator().notificationOccurred(.success)
    withAnimation { flag.wrappedValue = true }
    Task {
        try? await Task.sleep(for: .seconds(1))
        withAnimation { flag.wrappedValue = false }
    }
}

/// The big center pill. Also used on the tab switcher screen.
struct NewTabButton: View {
    var width: CGFloat = 160
    var height: CGFloat = 48
    let action: () -> Void

    var body: some View {
        Button {
            // .soft is a gentler, rounder tap than .light; intensity is 0...1.
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.5)
            action()
        } label: {
            Image(systemName: "plus")
                .font(.title2.weight(.semibold))
                .frame(width: width, height: height)
                .background(.thinMaterial, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel("New Tab")
    }
}

/// Bottom-left button: a rounded square showing how many tabs are open. Tap it
/// for the tab switcher, hold it for a menu.
struct TabSwitcherButton: View {
    let count: Int
    /// True while the finger that opened the menu is still down. The bar turns
    /// its own swipe off meanwhile.
    @Binding var isHolding: Bool
    let menu: () -> [HoldMenuItem]
    let action: () -> Void

    @State private var isPressed = false
    @State private var holdTask: Task<Void, Never>?
    @State private var frame = CGRect.zero

    var body: some View {
        Text("\(count)")
            .font(.subheadline.weight(.bold))
            .monospacedDigit()
            .contentTransition(.numericText())
            .frame(width: 44, height: 44)
            .background(.thinMaterial, in: .rect(cornerRadius: 14, style: .continuous))
            .scaleEffect(isPressed ? 0.94 : 1)
            .animation(.spring(duration: 0.2), value: isPressed)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            // Raw touches, like the back button's: a SwiftUI button takes a
            // hold for a slow tap.
            .overlay {
                TouchSurface(onBegan: touchBegan, onMoved: touchMoved, onEnded: touchEnded, onCancelled: endTouch)
            }
            .accessibilityElement()
            .accessibilityLabel("Tabs, \(count) open")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
            .accessibilityActions {
                ForEach(Array(menu().enumerated()), id: \.offset) { _, item in
                    Button(item.title, action: item.action)
                }
            }
    }

    private func touchBegan(_ point: CGPoint) {
        isPressed = true
        holdTask?.cancel()
        holdTask = Task {
            try? await Task.sleep(for: .seconds(HoldMenu.holdDuration))
            guard !Task.isCancelled else { return }
            let items = menu()
            guard !items.isEmpty else { return }
            isHolding = true
            HoldMenu.shared.open(items, from: frame)
        }
    }

    private func touchMoved(_ point: CGPoint) {
        if isHolding {
            HoldMenu.shared.moved(to: onScreen(point))
        } else if isPressed, !CGRect(x: 0, y: 0, width: 44, height: 44).insetBy(dx: -10, dy: -10).contains(point) {
            // Off the button: a swipe up the bar, or a change of mind.
            endTouch()
        }
    }

    private func touchEnded(_ point: CGPoint) {
        if isHolding {
            HoldMenu.shared.released(at: onScreen(point))
        } else if isPressed {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.5)
            action()
        }
        endTouch()
    }

    private func endTouch() {
        holdTask?.cancel()
        isPressed = false
        isHolding = false
    }

    private func onScreen(_ point: CGPoint) -> CGPoint {
        CGPoint(x: frame.minX + point.x, y: frame.minY + point.y)
    }
}

/// A round 44pt button (44pt is Apple's minimum comfortable tap size).
struct BarButton: View {
    let systemName: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(.thinMaterial, in: .circle)
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(label)
    }
}

/// Shrinks slightly while pressed, so taps feel physical.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}

/// A thin bar along the top edge of the toolbar that fills as the page loads.
///
/// Reads the tab itself, so progress updates redraw only this line rather
/// than the whole bar. Grows by scaling, which (unlike changing its width)
/// doesn't re-run layout on every animation frame.
struct ProgressLine: View {
    let tab: Tab

    var body: some View {
        Rectangle()
            .fill(.tint)
            .scaleEffect(x: tab.progress, anchor: .leading)
            .animation(.easeOut(duration: 0.2), value: tab.progress)
            .frame(height: 2)
            .opacity(tab.isLoading ? 1 : 0)
            .animation(.easeOut(duration: 0.3), value: tab.isLoading)
    }
}
