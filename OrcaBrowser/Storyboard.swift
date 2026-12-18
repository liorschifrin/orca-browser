import ImageIO
import SwiftUI

/// The small preview pictures YouTube makes of a video, one every few
/// seconds, which its own player shows while you drag.
///
/// They come as sheets: one JPEG holding a grid of pictures, left to right
/// and top to bottom. YouTube describes them in a line of text the page's
/// player has ("spec"), with several sizes of the same pictures ("levels"):
///
///     https://i.ytimg.com/sb/ID/storyboard3_L$L/$N.jpg?sqp=…|48#27#100#10#10#0#default#KEY|160#90#128#5#5#5000#M$M#KEY|…
///
/// The address, with the level's number for `$L` and its file name for `$N`,
/// then for each level: width, height, how many pictures, columns, rows,
/// milliseconds between pictures, file name (`$M` is the sheet's number) and
/// the key the address has to carry. The first level is always a single
/// sheet of 100 pictures spread evenly over the video, whatever its length,
/// which it marks with 0 milliseconds.
struct Storyboard: Equatable {
    struct Level: Equatable {
        let width, height, count, columns, rows: Int
        /// Seconds between pictures; nil when they're spread evenly.
        let interval: Double?
        fileprivate let number: Int
        fileprivate let name, key: String

        var sheetCount: Int { (count + columns * rows - 1) / (columns * rows) }

        /// Which picture shows `time`, and where it is.
        func place(at time: Double, duration: Double) -> (sheet: Int, rect: CGRect) {
            // With an interval, picture 3 of one every 5 seconds is the frame
            // at 15 seconds, so the nearest is at most half an interval off.
            let exact = interval.map { (time / $0).rounded() }
                ?? (duration > 0 ? (time / duration * Double(count)).rounded(.down) : 0)
            let index = Int(min(max(exact, 0), Double(count - 1)))
            let inSheet = index % (columns * rows)
            return (index / (columns * rows),
                    CGRect(x: inSheet % columns * width, y: inSheet / columns * height, width: width, height: height))
        }
    }

    private let address: String
    /// Smallest pictures first.
    let levels: [Level]

    init?(spec: String) {
        let parts = spec.components(separatedBy: "|")
        guard parts[0].hasPrefix("https://i.ytimg.com/") else { return nil }
        address = parts[0]
        levels = parts.dropFirst().enumerated().compactMap { number, text in
            let fields = text.components(separatedBy: "#")
            guard fields.count >= 8 else { return nil }
            let numbers = fields[0..<6].compactMap { Int($0) }
            // Sizes far past YouTube's own can only be a mistake.
            guard numbers.count == 6, numbers[0..<5].allSatisfy({ (1...100_000).contains($0) }), numbers[5] >= 0,
                  numbers[3] <= 100, numbers[4] <= 100 else { return nil }
            return Level(width: numbers[0], height: numbers[1], count: numbers[2], columns: numbers[3], rows: numbers[4],
                         interval: numbers[5] == 0 ? nil : Double(numbers[5]) / 1000,
                         number: number, name: fields[6], key: fields[7])
        }
        if levels.isEmpty { return nil }
    }

    func url(_ level: Level, sheet: Int) -> URL? {
        let name = level.name.replacingOccurrences(of: "$M", with: "\(sheet)")
        let path = address.replacingOccurrences(of: "$L", with: "\(level.number)").replacingOccurrences(of: "$N", with: name)
        return URL(string: path + "&sigh=" + level.key)
    }
}

/// Fetches a video's storyboard ahead of time, so dragging never waits.
///
/// The single sheet of tiny pictures comes first: it covers the whole video
/// and stands in wherever the sharp ones haven't arrived. Then the sharpest
/// level, nearest the playhead first. Very long videos have too many sheets
/// to fetch them all, so those load around your finger as you drag. So does
/// everything sharp on cellular or in Low Data Mode.
@Observable
final class StoryboardImages {
    private static let maxAtOnce = 4
    /// Sharp sheets fetched before you touch the scrubber (about 2 MB).
    private static let maxAhead = 30
    /// While dragging through a longer video, sheets either side of your finger.
    private static let reach = 4

    let storyboard: Storyboard
    private let tiny, sharp: Storyboard.Level
    /// Sheets by level and number, still as JPEGs: decoded, a long video's
    /// would fill the memory.
    private var sheets: [Sheet: Data] = [:]
    @ObservationIgnored private var decoded: [(sheet: Sheet, image: CGImage)] = []
    @ObservationIgnored private var loading: Set<Sheet> = []
    @ObservationIgnored private var failed: Set<Sheet> = []
    @ObservationIgnored private var isDragging = false
    @ObservationIgnored private var focus = 0

    private struct Sheet: Hashable {
        let isSharp: Bool
        let number: Int
    }

    private static let session = URLSession(configuration: .ephemeral)

    init?(spec: String) {
        guard let storyboard = Storyboard(spec: spec), let tiny = storyboard.levels.first,
              let sharp = storyboard.levels.max(by: { $0.width < $1.width }) else { return nil }
        self.storyboard = storyboard
        self.tiny = tiny
        self.sharp = sharp
    }

    /// The pictures' shape, width over height.
    var aspect: CGFloat { CGFloat(sharp.width) / CGFloat(sharp.height) }

    /// Starts fetching, sheets near `time` first.
    func prepare(at time: Double, duration: Double) {
        focus = sharp.place(at: time, duration: duration).sheet
        loadMore()
    }

    func drag(to time: Double, duration: Double) {
        if !isDragging {
            isDragging = true
            failed.removeAll()
        }
        prepare(at: time, duration: duration)
    }

    func endDrag() { isDragging = false }

    /// The best picture there is for `time` so far.
    func picture(at time: Double, duration: Double) -> CGImage? {
        for (level, isSharp) in [(sharp, true), (tiny, false)] {
            let place = level.place(at: time, duration: duration)
            if let image = image(Sheet(isSharp: isSharp, number: place.sheet))?.cropping(to: place.rect) { return image }
        }
        return nil
    }

    private func image(_ sheet: Sheet) -> CGImage? {
        guard let data = sheets[sheet] else { return nil }
        if let found = decoded.first(where: { $0.sheet == sheet }) { return found.image }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else { return nil }
        if decoded.count >= 6 { decoded.removeFirst() }
        decoded.append((sheet, image))
        return image
    }

    private var next: Sheet? {
        func isMissing(_ sheet: Sheet) -> Bool { sheets[sheet] == nil && !loading.contains(sheet) && !failed.contains(sheet) }
        let first = Sheet(isSharp: false, number: tiny.sheetCount == 1 ? 0 : focus * tiny.sheetCount / sharp.sheetCount)
        if isMissing(first) { return first }
        let total = sharp.sheetCount
        let isShort = total <= Self.maxAhead
        guard isShort || isDragging else { return nil }
        let range = isShort ? 0..<total : max(0, focus - Self.reach)..<min(total, focus + Self.reach + 1)
        return range.map { Sheet(isSharp: true, number: $0) }.filter(isMissing)
            .min { abs($0.number - focus) < abs($1.number - focus) }
    }

    private func loadMore() {
        while loading.count < Self.maxAtOnce, let sheet = next {
            loading.insert(sheet)
            Task {
                let data = await fetch(sheet)
                loading.remove(sheet)
                if let data { sheets[sheet] = data } else { failed.insert(sheet) }
                loadMore()
            }
        }
    }

    private func fetch(_ sheet: Sheet) async -> Data? {
        guard let url = storyboard.url(sheet.isSharp ? sharp : tiny, sheet: sheet.number) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        let mayCost = isDragging || !sheet.isSharp
        request.allowsExpensiveNetworkAccess = mayCost
        request.allowsConstrainedNetworkAccess = mayCost
        guard let (data, response) = try? await Self.session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
