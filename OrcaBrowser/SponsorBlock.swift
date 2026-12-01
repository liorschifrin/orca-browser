import CryptoKit
import Foundation

/// Sponsored segments of YouTube videos, from SponsorBlock
/// (sponsor.ajay.app), a list people keep of where sponsors start and end.
///
/// Asks by the first characters of the video ID's hash, so SponsorBlock
/// never learns which video is playing: it answers with every video in that
/// group, and the rest are dropped here. The page's script compares the
/// segments to the video's time; the app only fetches them.
enum SponsorBlock {
    struct Segment: Equatable {
        let start: Double
        let end: Double
    }

    /// What the page script is given.
    static func setScript(videoID: String, segments: [Segment]) -> String {
        let list = segments.map { "[\($0.start),\($0.end)]" }.joined(separator: ",")
        let id = videoID.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return "window.__orcaPlayback?.setSponsorSegments('\(id)', [\(list)])"
    }

    /// The first four hex characters of the video ID's SHA-256.
    static func hashPrefix(_ videoID: String) -> String {
        SHA256.hash(data: Data(videoID.utf8))
            .prefix(2)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func url(for videoID: String) -> URL? {
        var components = URLComponents(string: "https://sponsor.ajay.app/api/skipSegments/\(hashPrefix(videoID))")
        components?.queryItems = [URLQueryItem(name: "categories", value: "[\"sponsor\"]")]
        return components?.url
    }

    /// The skippable sponsor segments for `videoID` in SponsorBlock's answer,
    /// in order. Other videos sharing the hash prefix are ignored.
    static func segments(in data: Data, for videoID: String) -> [Segment] {
        struct Video: Decodable {
            struct Entry: Decodable {
                let category: String?
                let actionType: String?
                let segment: [Double]
            }
            let videoID: String
            let segments: [Entry]
        }
        guard let videos = try? JSONDecoder().decode([Video].self, from: data),
              let video = videos.first(where: { $0.videoID == videoID }) else { return [] }
        return video.segments
            .filter { ($0.category ?? "sponsor") == "sponsor" && ($0.actionType ?? "skip") == "skip" }
            .compactMap { entry in
                guard entry.segment.count == 2, entry.segment[1] > entry.segment[0] else { return nil }
                return Segment(start: entry.segment[0], end: entry.segment[1])
            }
            .sorted { $0.start < $1.start }
    }

    // MARK: - Fetching

    @MainActor private static var cache: [String: [Segment]] = [:]

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        return URLSession(configuration: configuration)
    }()

    /// The video's segments; none when SponsorBlock has none or can't be
    /// reached. Answers are kept for the app's run (failures aren't, so a
    /// later look tries again).
    @MainActor
    static func segments(for videoID: String) async -> [Segment] {
        if let cached = cache[videoID] { return cached }
        guard let url = url(for: videoID) else { return [] }
        do {
            let (data, response) = try await session.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // 404 means no video in the group has any segments.
            guard status == 200 || status == 404 else { return [] }
            let segments = status == 200 ? self.segments(in: data, for: videoID) : []
            cache[videoID] = segments
            return segments
        } catch {
            return []
        }
    }
}
