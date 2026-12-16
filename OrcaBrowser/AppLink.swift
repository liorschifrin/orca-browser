import Foundation

/// Links a web view can't load, which belong to another app instead: phone
/// numbers, email, Messages, FaceTime, the App Store and so on. Safari hands
/// these to iOS; a web view would fail with an error.
enum AppLink {
    /// Address schemes the web view loads itself.
    private static let webSchemes: Set<String> = ["http", "https", "about", "data", "blob", "file", "javascript"]
    private static let storeHosts: Set<String> = ["apps.apple.com", "itunes.apple.com"]

    /// The address for iOS to open, or nil when `url` is an ordinary web page
    /// and the tab should load it as usual.
    static func appURL(for url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased() else { return nil }
        if !webSchemes.contains(scheme) { return url }
        // On an iPhone, apps.apple.com answers with a redirect to an
        // `itms-appss:` address. Go straight there.
        guard scheme == "https" || scheme == "http",
              let host = components.host?.lowercased(), storeHosts.contains(host) else { return nil }
        // itunes.apple.com also answers web requests (lookup, search) that
        // aren't App Store pages; only its app pages go to the App Store.
        if host == "itunes.apple.com", !url.pathComponents.contains("app") { return nil }
        components.scheme = "itms-appss"
        return components.url
    }
}

/// A recent tap in the page, which lets what it started switch to another app
/// without asking. A tap leads to an app link through a redirect or the page's
/// own script, so it counts for a few seconds, until the next page arrives or
/// the load it started fails.
struct LinkTap {
    static let lifetime: TimeInterval = 5
    private var time: Date?

    /// A tap in a frame (an ad) doesn't count, and takes back an earlier tap
    /// in the page.
    mutating func record(fromPage: Bool, at now: Date = .now) { time = fromPage ? now : nil }

    mutating func clear() { time = nil }

    /// A load that failed for good ended what the tap started, so the page
    /// can't use the tap for something else. A load replaced by a newer one
    /// (a redirect the browser rewrote, or the page's own script) passes the
    /// tap on to it.
    mutating func loadFailed(_ error: Error) {
        if !Self.wasReplaced(error) { time = nil }
    }

    /// Whether a tap is still fresh enough to open an app; uses it up if so.
    mutating func use(at now: Date = .now) -> Bool {
        guard let time, now.timeIntervalSince(time) < Self.lifetime else { return false }
        self.time = nil
        return true
    }

    /// A cancelled or interrupted load was replaced by a newer one.
    static func wasReplaced(_ error: Error) -> Bool {
        let error = error as NSError
        return (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled)
            || (error.domain == "WebKitErrorDomain" && error.code == 102)
    }
}
