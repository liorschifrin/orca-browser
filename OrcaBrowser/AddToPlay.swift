import SwiftUI
import UIKit

/// Adds a YouTube video to Play. Orca asks which tags to use, then runs the
/// "Add Video from Dictionary" shortcut with the address and tags. iOS briefly
/// switches to the Shortcuts app to run it, then Shortcuts hands control back
/// through the app's own URL scheme.
///
/// The tags come from Play through a second shortcut, "Get Play Tags", which
/// outputs the tag names (a list, or one per line). Orca keeps the last list
/// and fetches it again on request.
///
/// "Add Video from Dictionary" receives text holding a dictionary:
/// `{"url": "https://…", "tags": ["Cooking", "Later"]}`. It reads it with
/// "Get Dictionary from Input", then passes `url` and `tags` to Play.
enum AddToPlay {
    /// Must match the shortcuts' names in the Shortcuts app exactly.
    static let shortcutName = "Add Video from Dictionary"
    static let tagsShortcutName = "Get Play Tags"

    /// The return addresses for the two shortcuts; Shortcuts adds the outcome.
    static let tagsCallbackHost = "play-tags"
    static let addCallbackHost = "play-add"

    /// This app's scheme: its lowercased bundle ID (see AppInfo.plist). Test
    /// slots have their own bundle IDs, so Shortcuts returns to the app that
    /// ran it; without one, fall back to the regular app.
    static let scheme = (Bundle.main.bundleIdentifier ?? "com.liorschifrin.OrcaBrowser").lowercased()
    static let returnAddress = "\(scheme)://"

    /// Asks for tags over whatever is showing (a sheet included), then runs
    /// the shortcut. Cancelling adds nothing. A private tab's picker closes
    /// when Orca leaves the screen, as the incognito window locks then.
    @MainActor
    static func chooseTags(for url: URL, isPrivate: Bool) {
        guard let top = topViewController() else { return }

        weak var controller: UIViewController?
        // The sheet is as tall as its tags (up to the full screen), so the
        // list shows in full without scrolling.
        let fit = UISheetPresentationController.Detent.Identifier("fit")
        var contentHeight: CGFloat = 320
        let host = UIHostingController(rootView: PlayTagSheet(
            settings: AppSettings.shared,
            sync: PlayTagSync.shared,
            isPrivate: isPrivate,
            onAdd: { tags in
                controller?.dismiss(animated: true) { run(with: url, tags: tags, isPrivate: isPrivate) }
            },
            onCancel: { controller?.dismiss(animated: true) },
            onHeightChange: { height in
                contentHeight = height
                guard let sheet = controller?.sheetPresentationController else { return }
                sheet.animateChanges { sheet.invalidateDetents() }
            }
        ))
        controller = host
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.custom(identifier: fit) { context in
                min(contentHeight, context.maximumDetentValue)
            }]
            sheet.preferredCornerRadius = 24
        }
        top.present(host, animated: true)

        if isPrivate {
            Task { @MainActor [weak host] in
                for await _ in NotificationCenter.default.notifications(named: UIApplication.didEnterBackgroundNotification) {
                    host?.dismiss(animated: false)
                    break
                }
            }
        }
    }

    /// The text handed to the shortcut.
    static func input(url: URL, tags: [String]) -> String {
        let payload: [String: Any] = ["url": url.absoluteString, "tags": tags]
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// The view controller on top of everything, a sheet included.
    @MainActor
    private static func topViewController() -> UIViewController? {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var top = scene.windows.first(where: \.isKeyWindow)?.rootViewController
        else { return nil }
        while let presented = top.presentedViewController { top = presented }
        return top
    }

    /// A private tab's address isn't copied: the clipboard and Orca's record
    /// of it would outlive the incognito window. The shortcut gets it anyway.
    @MainActor
    static func run(with url: URL, tags: [String], isPrivate: Bool) {
        if !isPrivate { ClipboardCache.shared.copy(url, fromPrivateTab: false) }
        open(
            shortcut: shortcutName,
            text: input(url: url, tags: tags),
            returningTo: returnAddress + addCallbackHost,
            withOutcome: true
        ) { opened in
            if !opened { showAddProblem("Couldn't open Shortcuts.") }
        }
    }

    /// Handles the shortcuts' return addresses; false for any other address.
    @MainActor
    @discardableResult
    static func handleCallback(_ url: URL) -> Bool {
        if PlayTagSync.shared.handle(url) { return true }
        guard url.scheme == scheme, url.host == addCallbackHost else { return false }
        if let problem = addProblem(from: url) { showAddProblem(problem) }
        return true
    }

    /// What went wrong adding the video, if anything (success and cancel are
    /// silent).
    static func addProblem(from url: URL) -> String? {
        guard url.lastPathComponent == "error" else { return nil }
        let message = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "errorMessage" }?.value
        return message ?? "\"\(shortcutName)\" didn't run. Check it exists in Shortcuts."
    }

    @MainActor
    private static func showAddProblem(_ message: String) {
        let alert = UIAlertController(title: "Couldn't Add to Play", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        topViewController()?.present(alert, animated: true)
    }

    /// Runs `name` through Shortcuts' x-callback-url, which comes back to
    /// `base` (plus /success, /cancel or /error when it has a path to add to).
    @MainActor
    static func open(shortcut name: String, text: String? = nil, returningTo base: String, withOutcome: Bool = false,
                     completion: ((Bool) -> Void)? = nil) {
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "x-callback-url"
        components.path = "/run-shortcut"
        var items = [URLQueryItem(name: "name", value: name)]
        if let text {
            items += [URLQueryItem(name: "input", value: "text"), URLQueryItem(name: "text", value: text)]
        }
        for outcome in ["success", "cancel", "error"] {
            items.append(URLQueryItem(name: "x-\(outcome)", value: withOutcome ? "\(base)/\(outcome)" : base))
        }
        components.queryItems = items
        guard let shortcutURL = components.url else {
            completion?(false)
            return
        }
        UIApplication.shared.open(shortcutURL, completionHandler: completion)
    }

    /// The tag names in a shortcut's text output: one per line, trimmed,
    /// without blanks or repeats (ignoring case), in Play's order.
    static func tags(fromShortcutOutput output: String) -> [String] {
        var seen = Set<String>()
        return output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}

/// Fetches Play's tags by running "Get Play Tags" and reading its result
/// from the address Shortcuts returns to.
@MainActor
@Observable
final class PlayTagSync {
    static let shared = PlayTagSync()

    var isFetching = false
    var problem: String?

    /// Gives up on a fetch that never called back.
    @ObservationIgnored private var watchdog: Task<Void, Never>?

    private init() {}

    func fetch() {
        isFetching = true
        problem = nil
        AddToPlay.open(
            shortcut: AddToPlay.tagsShortcutName,
            returningTo: AddToPlay.returnAddress + AddToPlay.tagsCallbackHost,
            withOutcome: true
        ) { [weak self] opened in
            guard let self, !opened else { return }
            self.finish(problem: "Couldn't open Shortcuts.")
        }
        // Coming back without an answer (switched back by hand, or Shortcuts
        // never replied) shouldn't leave refresh stuck. The answer arrives as
        // Orca becomes active, so allow it a moment.
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {
                break
            }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.isFetching else { return }
            self.finish(problem: nil)
        }
    }

    private func finish(problem: String?) {
        watchdog?.cancel()
        watchdog = nil
        isFetching = false
        self.problem = problem
    }

    /// Handles <scheme>://play-tags/…; returns false for other addresses.
    @discardableResult
    func handle(_ url: URL, settings: AppSettings = .shared) -> Bool {
        guard url.scheme == AddToPlay.scheme, url.host == AddToPlay.tagsCallbackHost else { return false }
        finish(problem: nil)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        switch url.lastPathComponent {
        case "success":
            // Play's list replaces the old one, even when it's now empty.
            let tags = AddToPlay.tags(fromShortcutOutput: query.first { $0.name == "result" }?.value ?? "")
            settings.playTags = tags
            settings.hasFetchedPlayTags = true
            if tags.isEmpty {
                problem = "\"\(AddToPlay.tagsShortcutName)\" didn't return any tags."
            }
        case "error":
            problem = query.first { $0.name == "errorMessage" }?.value
                ?? "\"\(AddToPlay.tagsShortcutName)\" didn't run. Check it exists in Shortcuts."
        default:
            break // Cancelled: keep the list as it was.
        }
        return true
    }
}

/// Pick any number of tags, or none, then Add. Styled like the playback
/// bar's speed list: plain rows on a material card, chosen rows filled. The
/// list is Play's, fetched the first time and refreshed with the arrow.
private struct PlayTagSheet: View {
    @Bindable var settings: AppSettings
    let sync: PlayTagSync
    /// From a private tab: fetching would leave Orca and lock incognito, so
    /// it uses the tags already fetched and never fetches itself.
    let isPrivate: Bool
    let onAdd: ([String]) -> Void
    let onCancel: () -> Void
    let onHeightChange: (CGFloat) -> Void

    @State private var selected: Set<String> = []

    private static let rowHeight: CGFloat = 44

    var body: some View {
        VStack(spacing: 14) {
            header
            // Scrolls only when there are more tags than fit on screen.
            ViewThatFits(in: .vertical) {
                tagCard
                ScrollView { tagCard }.scrollBounceBehavior(.basedOnSize)
            }
            footer
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 8)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(alignment: .top) {
            // The natural height, before the sheet's own height is applied.
            VStack(spacing: 14) {
                header
                tagCard
                footer
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 8)
            .fixedSize(horizontal: false, vertical: true)
            .hidden()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange($0) }
        }
        // The first time, there's nothing to choose from yet.
        .onAppear { if !settings.hasFetchedPlayTags && !sync.isFetching && !isPrivate { sync.fetch() } }
        // A refreshed list may have dropped a selected tag.
        .onChange(of: settings.playTags) { selected.formIntersection(settings.playTags) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button("Cancel", action: onCancel)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(.thinMaterial, in: .rect(cornerRadius: 8, style: .continuous))
                .buttonStyle(.plain)

            Spacer(minLength: 0)
            Text("Add to Play").font(.headline)
            if !isPrivate { refreshButton }
            Spacer(minLength: 0)

            Button {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                // In the list's order, not the order they were tapped.
                onAdd(settings.playTags.filter(selected.contains))
            } label: {
                Text(selected.isEmpty ? "Add" : "Add \(selected.count)")
                    .font(.system(size: 15, weight: .semibold))
                    .contentTransition(.numericText())
                    .foregroundStyle(Color(.systemBackground))
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Color(.label), in: .rect(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(selected.isEmpty ? "Add" : "Add with \(selected.count) tags")
        }
    }

    private var refreshButton: some View {
        Button(action: sync.fetch) {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(.thinMaterial, in: .rect(cornerRadius: 8, style: .continuous))
                .rotationEffect(.degrees(sync.isFetching ? 360 : 0))
                .animation(sync.isFetching ? .linear(duration: 1).repeatForever(autoreverses: false) : .default,
                           value: sync.isFetching)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .disabled(sync.isFetching)
        .accessibilityLabel("Refresh Tags from Play")
    }

    @ViewBuilder private var tagCard: some View {
        if settings.playTags.isEmpty {
            Group {
                if sync.isFetching {
                    ProgressView("Getting tags from Play…")
                } else {
                    Text("No tags yet")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, minHeight: Self.rowHeight * 2)
            .background(.regularMaterial, in: .rect(cornerRadius: 16, style: .continuous))
        } else {
            VStack(spacing: 0) {
                ForEach(settings.playTags, id: \.self) { tag in
                    row(tag)
                }
            }
            .background(.regularMaterial)
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
        }
    }

    private func row(_ tag: String) -> some View {
        let isOn = selected.contains(tag)
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.easeOut(duration: 0.12)) {
                if isOn { selected.remove(tag) } else { selected.insert(tag) }
            }
        } label: {
            HStack {
                Text(tag)
                    .font(.subheadline.weight(isOn ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if isOn {
                    Image(systemName: "checkmark").font(.footnote.weight(.bold))
                }
            }
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .padding(.horizontal, 16)
            .frame(height: Self.rowHeight)
            .background { if isOn { Color.black.opacity(0.75) } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder private var footer: some View {
        if let problem = sync.problem {
            Text(problem).font(.footnote).foregroundStyle(.red)
        } else if settings.playTags.isEmpty && isPrivate {
            Text("Get your tags from Play in a regular tab first. You can still add without tags.")
                .font(.footnote).foregroundStyle(.secondary)
        } else if settings.playTags.isEmpty && !sync.isFetching {
            Text("Tap \(Image(systemName: "arrow.clockwise")) to get your tags from Play.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
