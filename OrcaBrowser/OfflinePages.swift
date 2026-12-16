import CryptoKit
import WebKit

/// Copies of pages kept on the phone, so a page you had open still shows when
/// there's no connection.
///
/// Each page is kept twice, each kind with its own space limit, the oldest
/// dropped first:
///
///     OfflinePages/<key>.webarchive  the whole page as it was showing
///                                    (HTML, images, styles, scripts)
///     OfflinePages/<key>.json        just its title and text: a small backup
///                                    that outlives the full copy
///
/// `<key>` is a hash of the address without its #fragment. The folder is in
/// Caches: it isn't backed up, and iOS may empty it when the phone is nearly
/// full. Incognito pages are never saved.
///
/// A tab with Save Offline on also keeps its pages among its own files (see
/// `TabPersistence.keptOfflineFile`), outside the space limit, until it's closed.
@MainActor
final class OfflinePages {
    static let shared = OfflinePages(directory: URL.cachesDirectory.appending(path: "OfflinePages", directoryHint: .isDirectory))

    /// Full copies take up to this much in total.
    nonisolated static let archiveBudget = 200 * 1_000_000
    /// Text-only copies take up to this much in total.
    nonisolated static let textBudget = 20 * 1_000_000
    /// A page bigger than this isn't kept whole, only as text.
    nonisolated static let largestArchive = 30 * 1_000_000
    /// Longer text is cut off here.
    nonisolated static let longestText = 300_000
    /// A page is saved again at most this often (scrolling brings in more
    /// pictures, so a later copy is often better).
    static let resaveInterval: TimeInterval = 30

    nonisolated let directory: URL
    private let queue = DispatchQueue(label: "OfflinePages", qos: .utility)
    private var lastSaved: [String: Date] = [:]
    /// Bumped by every deletion, so a save that started before one doesn't
    /// write its page back afterwards.
    private var generation = 0

    init(directory: URL) {
        self.directory = directory
    }

    /// What's showing when a tab falls back to a saved copy.
    struct Copy: Equatable {
        let savedAt: Date
        let isTextOnly: Bool
    }

    enum Content {
        case archive(Data)
        case text(title: String, text: String)
    }

    /// The text kept alongside a full copy, for when the full copy shows
    /// much less of it (a page its scripts fill in, which are off in a copy).
    struct Backup {
        let title: String
        let text: String
        let savedAt: Date
    }

    nonisolated private struct SavedText: Codable {
        var url: URL
        var title: String
        var text: String
    }

    // MARK: - Saving

    /// Keeps a copy of the page showing in `view`, and with `keepingFor`, a
    /// second one among that tab's files. Does nothing for pages that aren't
    /// on the web, or (unless `force`) that were saved a moment ago.
    /// `forbidsStorage` (the page said `Cache-Control: no-store`) leaves out
    /// the automatic copy; Save Offline, which you ask for, keeps it anyway.
    func save(from view: WKWebView, isIncognito: Bool, forbidsStorage: Bool = false, keepingFor tabID: UUID? = nil, force: Bool = false) async {
        let savesCopy = AppSettings.shared.savesOfflinePages && !forbidsStorage
        let started = generation
        guard !isIncognito, savesCopy || tabID != nil,
              let url = view.url, Self.isSaveable(url), !view.isLoading else { return }
        let key = Self.key(for: url)
        // Per destination: another tab saving this page a moment ago doesn't
        // keep it among this tab's files.
        let throttleKey = tabID.map { "\($0.uuidString) \(key)" } ?? key
        if !force, let last = lastSaved[throttleKey], Date.now.timeIntervalSince(last) < Self.resaveInterval { return }
        lastSaved[throttleKey] = .now

        let archive = await withCheckedContinuation { continuation in
            view.createWebArchiveData { continuation.resume(returning: try? $0.get()) }
        }.flatMap { $0.count <= Self.largestArchive || tabID != nil ? $0 : nil }
        let page = (try? await view.evaluateJavaScript(Self.textScript)) as? [String]
        // The tab may have moved on to another page meanwhile, or the copies
        // been deleted. (Deletions run on `queue` after this write.)
        guard view.url == url, generation == started else { return }
        var text: SavedText?
        if let page, page.count == 2 {
            let body = String(page[1].prefix(Self.longestText))
            if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                text = SavedText(url: url, title: page[0], text: body)
            }
        }

        let directory = directory
        let shared = savesCopy ? (file(key, "webarchive"), file(key, "json")) : nil
        let kept = tabID.map {
            (TabPersistence.keptOfflineFile(for: $0, "\(key).webarchive"), TabPersistence.keptOfflineFile(for: $0, "\(key).json"))
        }
        queue.async {
            let textData = text.flatMap { try? JSONEncoder().encode($0) }
            if let (archiveFile, textFile) = shared {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                Self.write(archive: archive.flatMap { $0.count <= Self.largestArchive ? $0 : nil },
                           text: text, textData: textData, to: archiveFile, textFile)
                Self.prune(directory)
            }
            if let (archiveFile, textFile) = kept {
                Self.write(archive: archive, text: text, textData: textData, to: archiveFile, textFile)
            }
        }
    }

    /// Writes a page's copies, unless the page now has far less text than the
    /// copy already kept: then it's most likely a check or error page in its
    /// place (an anti-bot "verifying device" screen), and the good copy stays.
    nonisolated private static func write(archive: Data?, text: SavedText?, textData: Data?, to archiveFile: URL, _ textFile: URL) {
        if let old = (try? Data(contentsOf: textFile)).flatMap({ try? JSONDecoder().decode(SavedText.self, from: $0) }),
           isLikelyReplacement(old: old.text.count, new: text?.text.count ?? 0) {
            return
        }
        if let archive {
            try? archive.write(to: archiveFile, options: .atomic)
        }
        if let textData, (try? textData.write(to: textFile, options: .atomic)) != nil, archive == nil {
            // An older full copy would show instead of this newer text.
            try? FileManager.default.removeItem(at: archiveFile)
        }
    }

    /// True when a page with `new` characters of text shouldn't replace a
    /// copy with `old`: a real article doesn't lose most of its text.
    nonisolated static func isLikelyReplacement(old: Int, new: Int) -> Bool {
        old >= 1_000 && new * 5 < old
    }

    /// Finds the page's text: the article if it marks one, else everything.
    static let textScript = """
    (function () {
      var root = document.querySelector('article') || document.querySelector('main, [role="main"]') || document.body;
      if (!root) { return null; }
      return [document.title || '', (root.innerText || '').slice(0, 300000)];
    })()
    """

    nonisolated static func isSaveable(_ url: URL) -> Bool {
        url.scheme == "https" || url.scheme == "http"
    }

    // MARK: - Reading

    /// Where copies of the page may be, best first: the tab's own (with Save
    /// Offline on), then the shared ones.
    private func candidates(_ url: URL, keptFor tabID: UUID?) -> [URL] {
        let key = Self.key(for: url)
        let kept = tabID.map {
            [TabPersistence.keptOfflineFile(for: $0, "\(key).webarchive"), TabPersistence.keptOfflineFile(for: $0, "\(key).json")]
        } ?? []
        return kept + [file(key, "webarchive"), file(key, "json")]
    }

    /// True if a copy of the page is kept (a quick check of the folders).
    func hasCopy(of url: URL, keptFor tabID: UUID? = nil) -> Bool {
        candidates(url, keptFor: tabID).contains {
            FileManager.default.fileExists(atPath: $0.path(percentEncoded: false))
        }
    }

    /// The best copy kept of the page: the whole page if it's still there,
    /// else its text.
    /// With a full copy comes the text saved with it, if there is any.
    /// `file` is the one read, to discard if it turns out not to load.
    func read(_ url: URL, keptFor tabID: UUID? = nil) async -> (content: Content, copy: Copy, backup: Backup?, file: URL)? {
        let files = candidates(url, keptFor: tabID)
        return await Task.detached(priority: .userInitiated) { () -> (content: Content, copy: Copy, backup: Backup?, file: URL)? in
            func text(_ file: URL) -> Backup? {
                guard let data = try? Data(contentsOf: file),
                      let saved = try? JSONDecoder().decode(SavedText.self, from: data) else { return nil }
                return Backup(title: saved.title, text: saved.text, savedAt: Self.modified(file))
            }
            for file in files where file.pathExtension == "webarchive" {
                if let data = try? Data(contentsOf: file) {
                    let backup = text(file.deletingPathExtension().appendingPathExtension("json"))
                    return (.archive(data), Copy(savedAt: Self.modified(file), isTextOnly: false), backup, file)
                }
            }
            for file in files where file.pathExtension == "json" {
                if let saved = text(file) {
                    return (.text(title: saved.title, text: saved.text), Copy(savedAt: saved.savedAt, isTextOnly: true), nil, file)
                }
            }
            return nil
        }.value
    }

    /// Deletes the pages a tab kept with Save Offline.
    func removeKept(for tabID: UUID) {
        generation += 1
        queue.async {
            for file in TabPersistence.keptOfflineFiles(for: tabID) { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Keeps the copy of `url` that's showing among a tab's files, for Save
    /// Offline turned on while it shows. Its saved time stays as it was.
    func keep(_ url: URL, for tabID: UUID) {
        let key = Self.key(for: url)
        let copies = [(file(key, "webarchive"), "\(key).webarchive"), (file(key, "json"), "\(key).json")]
        queue.async {
            for (source, name) in copies where FileManager.default.fileExists(atPath: source.path(percentEncoded: false)) {
                let destination = TabPersistence.keptOfflineFile(for: tabID, name)
                guard !FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) else { continue }
                try? FileManager.default.copyItem(at: source, to: destination)
            }
        }
    }

    /// Throws away a copy that turned out not to load, leaving any others.
    func discard(_ file: URL) {
        queue.async { try? FileManager.default.removeItem(at: file) }
    }

    func remove(_ url: URL) {
        lastSaved[Self.key(for: url)] = nil
        generation += 1
        let files = candidates(url, keptFor: nil)
        queue.async { for file in files { try? FileManager.default.removeItem(at: file) } }
    }

    // MARK: - Clearing

    /// Removes the copies of these pages. Used when they're deleted from history.
    func remove(_ urls: [URL]) {
        for url in urls { remove(url) }
    }

    /// Removes copies saved at or after `date`; nil removes all of them.
    func remove(savedSince date: Date?) {
        lastSaved = [:]
        generation += 1
        let directory = directory
        queue.async {
            for stored in Self.storedFiles(in: directory) where date.map({ stored.date >= $0 }) ?? true {
                try? FileManager.default.removeItem(at: directory.appending(path: stored.name))
            }
        }
    }

    /// Removes every copy, including the pages tabs keep with Save Offline.
    /// Those tabs go on keeping the pages they show next.
    func removeAll() {
        remove(savedSince: nil)
        queue.async {
            for file in TabPersistence.allKeptOfflineFiles() { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// How much space the copies take, in bytes, including the pages tabs
    /// keep with Save Offline.
    func spaceUsed() async -> Int {
        let directory = directory
        return await withCheckedContinuation { continuation in
            queue.async {
                let shared = Self.storedFiles(in: directory).reduce(0) { $0 + $1.size }
                let kept = TabPersistence.allKeptOfflineFiles().reduce(0) {
                    $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                }
                continuation.resume(returning: shared + kept)
            }
        }
    }

    // MARK: - Files

    private func file(_ key: String, _ ext: String) -> URL {
        directory.appending(path: "\(key).\(ext)")
    }

    /// The file name for a page: the same for every #fragment of it.
    nonisolated static func key(for url: URL) -> String {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.fragment = nil
        let address = parts?.string ?? url.absoluteString
        return SHA256.hash(data: Data(address.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated struct StoredFile: Equatable {
        let name: String
        let size: Int
        let date: Date
    }

    nonisolated private static func storedFiles(in directory: URL) -> [StoredFile] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return StoredFile(name: url.lastPathComponent, size: values.fileSize ?? 0, date: values.contentModificationDate ?? .distantPast)
        }
    }

    nonisolated private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .now
    }

    /// Keeps each kind of copy within its space limit.
    nonisolated private static func prune(_ directory: URL) {
        let files = storedFiles(in: directory)
        let archives = files.filter { $0.name.hasSuffix(".webarchive") }
        let texts = files.filter { $0.name.hasSuffix(".json") }
        for name in filesToRemove(archives, budget: archiveBudget) + filesToRemove(texts, budget: textBudget) {
            try? FileManager.default.removeItem(at: directory.appending(path: name))
        }
    }

    /// The oldest files, beyond what fits in `budget` bytes once the newest
    /// are kept.
    nonisolated static func filesToRemove(_ files: [StoredFile], budget: Int) -> [String] {
        var total = 0
        var removing: [String] = []
        for file in files.sorted(by: { $0.date > $1.date }) {
            total += file.size
            if total > budget { removing.append(file.name) }
        }
        return removing
    }

    // MARK: - Showing a text-only copy

    /// A plain page for a text-only copy: the title and the text, one
    /// paragraph per line.
    nonisolated static func textPage(title: String, text: String) -> String {
        func escaped(_ string: String) -> String {
            string.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        let paragraphs = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { "<p>\(escaped($0))</p>" }
            .joined(separator: "\n")
        return """
        <!DOCTYPE html>
        <html><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escaped(title))</title>
        <style>
        :root { color-scheme: light dark; }
        body { font: -apple-system-body; line-height: 1.5; margin: 0 auto; max-width: 40em; padding: 16px 20px 48px; }
        h1 { font-size: 1.5em; line-height: 1.25; }
        </style>
        </head><body>
        <h1>\(escaped(title))</h1>
        \(paragraphs)
        </body></html>
        """
    }

    /// Failures that mean the page can't be reached right now (no connection,
    /// or the site's server isn't answering), so a saved copy is worth showing.
    nonisolated static func isUnreachable(_ error: NSError) -> Bool {
        guard error.domain == NSURLErrorDomain else { return false }
        return [
            NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
            NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed,
            NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff,
        ].contains(error.code)
    }

    /// Failures that mean the phone has no working connection, rather than
    /// that one site is down or the address is wrong. A page already showing
    /// then stays, instead of being covered by an error.
    nonisolated static func isOffline(_ error: NSError) -> Bool {
        guard error.domain == NSURLErrorDomain else { return false }
        return [
            NSURLErrorNotConnectedToInternet,
            NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff,
        ].contains(error.code)
    }

    /// Puts a text-only copy in place of the page showing, without a new
    /// entry in the tab's history. Takes `html` as its argument.
    static let replaceDocumentScript = """
    var page = new DOMParser().parseFromString(html, 'text/html');
    document.replaceChild(document.adoptNode(page.documentElement), document.documentElement);
    return true;
    """
}
