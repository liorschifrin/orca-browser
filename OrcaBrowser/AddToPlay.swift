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

    /// The return address for "Get Play Tags"; Shortcuts adds the outcome.
    static let tagsCallbackHost = "play-tags"

    /// This app's scheme: its lowercased bundle ID (see AppInfo.plist). Test
    /// slots have their own bundle IDs, so Shortcuts returns to the app that
    /// ran it; without one, fall back to the regular app.
    static let scheme = (Bundle.main.bundleIdentifier ?? "com.liorschifrin.OrcaBrowser").lowercased()
    static let returnAddress = "\(scheme)://"

    /// Asks for tags over whatever is showing (a sheet included), then runs
    /// the shortcut. Cancelling adds nothing.
    @MainActor
    static func chooseTags(for url: URL) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var top = scene.windows.first(where: \.isKeyWindow)?.rootViewController
        else { return }
        while let presented = top.presentedViewController { top = presented }

        weak var controller: UIViewController?
        let host = UIHostingController(rootView: PlayTagSheet(
            settings: AppSettings.shared,
            sync: PlayTagSync.shared,
            onAdd: { tags in
                controller?.dismiss(animated: true) { run(with: url, tags: tags) }
            },
            onCancel: { controller?.dismiss(animated: true) }
        ))
        controller = host
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        top.present(host, animated: true)
    }

    /// The text handed to the shortcut.
    static func input(url: URL, tags: [String]) -> String {
        let payload: [String: Any] = ["url": url.absoluteString, "tags": tags]
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    @MainActor
    static func run(with url: URL, tags: [String]) {
        ClipboardCache.shared.copy(url)
        open(shortcut: shortcutName, text: input(url: url, tags: tags), returningTo: returnAddress)
    }

    /// Runs `name` through Shortcuts' x-callback-url, which comes back to
    /// `base` (plus /success, /cancel or /error when it has a path to add to).
    @MainActor
    static func open(shortcut name: String, text: String? = nil, returningTo base: String, withOutcome: Bool = false) {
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
        if let shortcutURL = components.url {
            UIApplication.shared.open(shortcutURL)
        }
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

    private init() {}

    func fetch() {
        isFetching = true
        problem = nil
        AddToPlay.open(
            shortcut: AddToPlay.tagsShortcutName,
            returningTo: AddToPlay.returnAddress + AddToPlay.tagsCallbackHost,
            withOutcome: true
        )
    }

    /// Handles <scheme>://play-tags/…; returns false for other addresses.
    @discardableResult
    func handle(_ url: URL, settings: AppSettings = .shared) -> Bool {
        guard url.scheme == AddToPlay.scheme, url.host == AddToPlay.tagsCallbackHost else { return false }
        isFetching = false
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        switch url.lastPathComponent {
        case "success":
            let tags = AddToPlay.tags(fromShortcutOutput: query.first { $0.name == "result" }?.value ?? "")
            if tags.isEmpty {
                problem = "\"\(AddToPlay.tagsShortcutName)\" didn't return any tags."
            } else {
                settings.playTags = tags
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

/// Pick any number of tags, or none, then Add. The list is Play's, fetched
/// the first time and refreshed with the button at the top.
private struct PlayTagSheet: View {
    @Bindable var settings: AppSettings
    let sync: PlayTagSync
    let onAdd: ([String]) -> Void
    let onCancel: () -> Void

    @State private var selected: Set<String> = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(settings.playTags, id: \.self) { tag in
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            if selected.contains(tag) { selected.remove(tag) } else { selected.insert(tag) }
                        } label: {
                            HStack {
                                Text(tag)
                                Spacer()
                                Image(systemName: selected.contains(tag) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(tag) ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                                    .font(.title3)
                            }
                            .contentShape(.rect)
                        }
                        // Keeps the names in the text color, not the tint.
                        .buttonStyle(.plain)
                    }
                } footer: {
                    footer
                }
            }
            .overlay {
                if settings.playTags.isEmpty && sync.isFetching {
                    ProgressView("Getting tags from Play…")
                }
            }
            .navigationTitle("Add to Play")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 6) {
                        Text("Add to Play").font(.headline)
                        Button(action: sync.fetch) {
                            Image(systemName: "arrow.clockwise")
                                .font(.subheadline.weight(.semibold))
                        }
                        .disabled(sync.isFetching)
                        .accessibilityLabel("Refresh Tags from Play")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        // In the list's order, not the order they were tapped.
                        onAdd(settings.playTags.filter(selected.contains))
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        // The first time, there's nothing to choose from yet.
        .onAppear { if settings.playTags.isEmpty && !sync.isFetching { sync.fetch() } }
        // A refreshed list may have dropped a selected tag.
        .onChange(of: settings.playTags) { selected.formIntersection(settings.playTags) }
    }

    @ViewBuilder private var footer: some View {
        if let problem = sync.problem {
            Text(problem).foregroundStyle(.red)
        } else if settings.playTags.isEmpty && !sync.isFetching {
            Text("Tap \(Image(systemName: "arrow.clockwise")) to get your tags from Play.")
        }
    }
}
