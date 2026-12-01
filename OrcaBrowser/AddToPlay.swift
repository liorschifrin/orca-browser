import SwiftUI
import UIKit

/// Adds a YouTube video to Play. Orca asks which tags to use, then runs the
/// "Add Video to Play" shortcut with the address and tags. iOS briefly
/// switches to the Shortcuts app to run it, then Shortcuts hands control back
/// through the app's orcabrowser:// address.
///
/// The shortcut receives text holding a dictionary:
/// `{"url": "https://…", "tags": ["Cooking", "Later"]}`. It reads it with
/// "Get Dictionary from Input", then passes `url` and `tags` to Play.
enum AddToPlay {
    /// Must match the shortcut's name in the Shortcuts app exactly.
    static let shortcutName = "Add Video to Play"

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

        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "x-callback-url"
        components.path = "/run-shortcut"
        components.queryItems = [
            URLQueryItem(name: "name", value: shortcutName),
            URLQueryItem(name: "input", value: "text"),
            URLQueryItem(name: "text", value: input(url: url, tags: tags)),
            // Shortcuts returns here when done (or cancelled).
            URLQueryItem(name: "x-success", value: "orcabrowser://"),
            URLQueryItem(name: "x-cancel", value: "orcabrowser://"),
            URLQueryItem(name: "x-error", value: "orcabrowser://"),
        ]
        if let shortcutURL = components.url {
            UIApplication.shared.open(shortcutURL)
        }
    }

    /// Adds `name` to `tags` unless it's blank or already there (ignoring
    /// case). Returns the tag as stored, for selecting it.
    static func adding(_ name: String, to tags: inout [String]) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let existing = tags.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return existing
        }
        tags.append(trimmed)
        tags.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return trimmed
    }
}

/// Pick any number of tags, or none, then Add. New tags are typed at the
/// bottom and kept for next time; swipe one away to forget it.
private struct PlayTagSheet: View {
    @Bindable var settings: AppSettings
    let onAdd: ([String]) -> Void
    let onCancel: () -> Void

    @State private var selected: Set<String> = []
    @State private var newTag = ""
    @FocusState private var isTyping: Bool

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
                                Text(tag).foregroundStyle(.primary)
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
                    .onDelete { offsets in
                        for index in offsets { selected.remove(settings.playTags[index]) }
                        settings.playTags.remove(atOffsets: offsets)
                    }

                    HStack {
                        Image(systemName: "plus.circle.fill").foregroundStyle(.tint).font(.title3)
                        TextField("New Tag", text: $newTag)
                            .focused($isTyping)
                            .submitLabel(.done)
                            .onSubmit(addNewTag)
                    }
                } footer: {
                    if settings.playTags.isEmpty {
                        Text("Add the tags you use in Play. They're kept for next time.")
                    }
                }
            }
            .navigationTitle("Add to Play")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        addNewTag()
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        // In the list's order, not the order they were tapped.
                        onAdd(settings.playTags.filter(selected.contains))
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    /// A typed tag is added and selected, so typing one and tapping Add works.
    private func addNewTag() {
        if let tag = AddToPlay.adding(newTag, to: &settings.playTags) {
            selected.insert(tag)
        }
        newTag = ""
    }
}
