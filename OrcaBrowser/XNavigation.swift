import Foundation

/// X redirects embedded iPhone browsers to x-safari-https://redirect.x.com.
/// Identifying as Safari on X keeps its public web pages in this browser.
enum XNavigation {
    private static let hosts: Set<String> = [
        "x.com", "www.x.com", "m.x.com", "mobile.x.com", "redirect.x.com",
        "twitter.com", "www.twitter.com", "m.twitter.com", "mobile.twitter.com",
    ]

    static func isWebURL(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
            && hosts.contains(url.host()?.lowercased() ?? "")
    }

    /// Only the observed Safari handoff format, on known X hosts. Preserve the
    /// post path and query; redirect.x.com itself just redirects back to X.
    static func webURL(forSafariURL url: URL) -> URL? {
        guard url.scheme?.lowercased() == "x-safari-https",
              hosts.contains(url.host()?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.port == nil,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = "https"
        if parts.host?.lowercased() == "redirect.x.com" { parts.host = "x.com" }
        return parts.url
    }

    /// Public pages link posts through m.x.com with an App Store launch flag.
    /// Use the same post on the web, including media paths and reply anchors.
    static func webURL(forPromotedLink url: URL) -> URL? {
        guard isWebURL(url), url.user == nil, url.password == nil, url.port == nil,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if ["m.x.com", "mobile.x.com", "redirect.x.com", "m.twitter.com", "mobile.twitter.com"]
            .contains(parts.host?.lowercased() ?? "") {
            parts.host = "x.com"
            parts.scheme = "https"
        }
        if let query = parts.percentEncodedQuery {
            let items = query.components(separatedBy: "&")
            let remaining = items.filter {
                $0.components(separatedBy: "=").first?.removingPercentEncoding != "launch_app_store"
            }
            if remaining.count != items.count {
                parts.percentEncodedQuery = remaining.isEmpty ? nil : remaining.joined(separator: "&")
            }
        }
        guard let web = parts.url, web != url else { return nil }
        return web
    }

    /// Whether an app link X asked for should go nowhere. X pushes its own app
    /// in many ways (twitter:, Safari handoffs, its App Store page), so on X
    /// only links someone else could have posted leave the browser: another
    /// app's App Store page, an email address or a phone number.
    static func blocksAppLink(_ url: URL, onPage page: URL?) -> Bool {
        guard let page, isWebURL(page) else { return false }
        switch url.scheme?.lowercased() ?? "" {
        case "mailto", "tel", "sms": return false
        case "itms-appss", "itms-apps": return url.pathComponents.contains("id333903271")
        default: return true
        }
    }

    static func safariUserAgent(from webKitAgent: String) -> String {
        if webKitAgent.contains(" Safari/") { return webKitAgent }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return webKitAgent + " Version/\(version.majorVersion).\(version.minorVersion) Safari/604.1"
    }

    static func retryURL(failed: URL?, requested: URL?) -> URL? {
        if let failed, let web = webURL(forSafariURL: failed) { return web }
        if let failed, ["http", "https"].contains(failed.scheme?.lowercased() ?? "") {
            return webURL(forPromotedLink: failed) ?? failed
        }
        // An app redirect while opening X retries the X page. The browser's
        // own addresses (blob:, data:) aren't app redirects; they retry themselves.
        let isAppRedirect = failed.map { !browserSchemes.contains($0.scheme?.lowercased() ?? "") } ?? false
        if let requested, failed == nil || (isAppRedirect && isWebURL(requested)),
           ["http", "https"].contains(requested.scheme?.lowercased() ?? "") {
            return requested
        }
        return failed
    }

    private static let browserSchemes: Set<String> = ["blob", "data", "about", "file", "javascript"]

    private static let trackingParameters: Set<String> = ["ct", "s", "t", "src"]

    /// Identifies a destination for the handoff loop guard: X adds tracking
    /// parameters, so they're ignored, but a different search is a different page.
    static func destinationKey(_ url: URL) -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let kept = items
            .filter { !trackingParameters.contains($0.name.lowercased()) && !$0.name.lowercased().hasPrefix("utm_")
                && !$0.name.lowercased().hasPrefix("ref_") }
            .map { "\($0.name)=\($0.value ?? "")" }
            .sorted()
        return url.path() + "?" + kept.joined(separator: "&")
    }
}
