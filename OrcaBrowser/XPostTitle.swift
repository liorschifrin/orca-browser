import Foundation

/// X's full-screen photo and video viewer (`/name/status/123/video/1`) keeps
/// the title of the page it opened over, such as "Home / X" or "Videos / X".
/// History names it after its post instead, from X's public embed lookup.
enum XPostTitle {
    /// The post a media viewer address belongs to, or nil for any other page.
    static func post(forMediaViewer url: URL) -> URL? {
        guard XNavigation.isWebURL(url) else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 5, parts[1] == "status",
              !parts[2].isEmpty, parts[2].allSatisfy(\.isASCII), parts[2].allSatisfy(\.isNumber),
              ["photo", "video"].contains(parts[3]),
              var post = URLComponents(string: "https://x.com") else { return nil }
        post.path = "/\(parts[0])/status/\(parts[2])"
        return post.url
    }

    /// Whether a viewer's page title is still the one showing when it opened
    /// (the page underneath), give or take X's "(3) " unread count.
    static func isLeftOver(_ title: String, from openingTitle: String?) -> Bool {
        guard let openingTitle else { return false }
        func bare(_ text: String) -> String {
            var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let count = name.firstMatch(of: /^\(\d+\+?\)\s*/) { name.removeSubrange(count.range) }
            return name
        }
        return bare(title) == bare(openingTitle)
    }

    private struct Embed: Decodable {
        let author_name: String
        let html: String
    }

    @MainActor private static var cache: [URL: String] = [:]

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        return URLSession(configuration: configuration)
    }()

    /// The post's title the way X writes it, or nil when X can't be reached
    /// or won't show the post (deleted, or from a private account).
    @MainActor
    static func lookUp(_ post: URL) async -> String? {
        if let cached = cache[post] { return cached }
        guard var request = URLComponents(string: "https://publish.x.com/oembed") else { return nil }
        request.queryItems = [
            URLQueryItem(name: "url", value: post.absoluteString),
            URLQueryItem(name: "omit_script", value: "true"),
            URLQueryItem(name: "dnt", value: "true"),
        ]
        guard let url = request.url,
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let embed = try? JSONDecoder().decode(Embed.self, from: data),
              let title = title(author: embed.author_name, html: embed.html)
        else { return nil }
        cache[post] = title
        return title
    }

    /// Longest post text kept in a title, like X's own titles.
    static let textLimit = 200

    /// `Name on X: "text" / X`, from the embed's author and quoted post.
    static func title(author: String, html: String) -> String? {
        let name = decodeEntities(author).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var text = html.firstMatch(of: /(?s)<p[^>]*>(.*?)<\/p>/).map { String($0.1) } ?? ""
        // The picture link X adds after the text isn't part of what was written.
        text.replace(/(?s)<a[^>]*>\s*pic\.(twitter|x)\.com\/[^<]*<\/a>/, with: "")
        text.replace(/<br\s*\/?>/, with: " ")
        text.replace(/<[^>]+>/, with: "")
        text = decodeEntities(text)
        text.replace(/\s+/, with: " ")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "\(name) on X" }
        if text.count > textLimit {
            text = String(text.prefix(textLimit)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return "\(name) on X: \"\(text)\" / X"
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": " ", "mdash": "—", "ndash": "–", "hellip": "…",
    ]

    static func decodeEntities(_ text: String) -> String {
        text.replacing(/&(#[xX][0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);/) { match in
            let body = String(match.1)
            if let named = namedEntities[body] { return named }
            let number: UInt32? = if body.hasPrefix("#x") || body.hasPrefix("#X") {
                UInt32(body.dropFirst(2), radix: 16)
            } else if body.hasPrefix("#") {
                UInt32(body.dropFirst())
            } else { nil }
            guard let number, let scalar = Unicode.Scalar(number) else { return String(match.0) }
            return String(Character(scalar))
        }
    }
}
