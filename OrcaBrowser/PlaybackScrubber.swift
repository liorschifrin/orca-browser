import SwiftUI

/// Where the video is, kept apart from the rest of its state because it
/// changes several times a second and only the scrubber cares.
@Observable
final class PlaybackClock {
    struct Reading: Equatable {
        var time = 0.0
        /// Nil for a live stream, during an ad, or before a video loads.
        var duration: Double?
    }
    var reading = Reading()
}

/// The line above the playback buttons. Drag anywhere along it: the video
/// jumps when you let go, and meanwhile a preview follows your finger, with
/// YouTube's own preview pictures. Elsewhere there are none, but clips are
/// short, so the video itself follows your finger. Sound would only stutter.
struct PlaybackScrubber: View {
    static let height: CGFloat = 30
    private static let previewHeight: CGFloat = 148
    private static let maxPreviewWidth: CGFloat = 264

    let tab: Tab
    @State private var images: StoryboardImages?
    /// Where your finger is, in seconds.
    @State private var dragTime: Double?
    /// Where you let go, shown until the video gets there.
    @State private var target: Double?
    @State private var lastLiveSeek = Date.distantPast
    /// Whether a finger is on the line. Unlike the drag's end, this also goes
    /// back when the system cancels the drag.
    @GestureState private var isTouching = false

    private var clock: PlaybackClock.Reading { tab.clock.reading }
    private var time: Double { dragTime ?? target ?? clock.time }

    var body: some View {
        let duration = clock.duration
        HStack(spacing: 10) {
            label(duration == nil ? "–:––" : Self.text(time))
            GeometryReader { space in
                line(width: space.size.width, duration: duration)
                    .contentShape(.rect)
                    .gesture(drag(width: space.size.width))
                    .overlay(alignment: .topLeading) {
                        if let dragTime, let duration {
                            preview(at: dragTime, duration: duration, lineFrame: space.frame(in: .global))
                        }
                    }
            }
            label(duration.map { Self.text($0) } ?? "–:––")
        }
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .opacity(duration == nil ? 0.4 : 1)
        .allowsHitTesting(duration != nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position in video")
        .accessibilityValue(duration.map { "\(Self.text(time)) of \(Self.text($0))" } ?? "Not available")
        .accessibilityAdjustableAction { direction in
            tab.send(.seek(seconds: direction == .increment ? 10 : -10))
        }
        .onChange(of: tab.playback.storyboard, initial: true) { _, spec in
            images = spec.flatMap { StoryboardImages(spec: $0) }
            prepareImages()
        }
        // The previews are placed by the length, which can come later.
        .onChange(of: clock.duration) { prepareImages() }
        .onChange(of: clock.time) { _, now in
            if let target, abs(now - target) < 3 { self.target = nil }
        }
        .onChange(of: isTouching) { _, touching in
            if !touching { letGo() }
        }
        .task(id: target) {
            // The video never got there; show where it really is.
            guard target != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { target = nil }
        }
    }

    private func prepareImages() {
        if let duration = clock.duration { images?.prepare(at: clock.time, duration: duration) }
    }

    // MARK: - Line

    private func line(width: CGFloat, duration: Double?) -> some View {
        let isDragging = dragTime != nil
        let filled = width * CGFloat(duration.map { min(max(time / $0, 0), 1) } ?? 0)
        return ZStack(alignment: .leading) {
            Capsule().fill(Color.primary.opacity(0.18))
                .frame(height: isDragging ? 8 : 4)
            Capsule().fill(Color.primary)
                .frame(width: filled, height: isDragging ? 8 : 4)
            ForEach(tab.playback.chapters.dropFirst()) { chapter in
                if let duration, chapter.start < duration {
                    Rectangle().fill(Color(.systemBackground))
                        .frame(width: 2, height: isDragging ? 8 : 4)
                        .offset(x: width * chapter.start / duration - 1)
                }
            }
            Circle().fill(Color.primary)
                .frame(width: 12, height: 12)
                .scaleEffect(isDragging ? 1.5 : 1)
                .offset(x: filled - 6)
        }
        .frame(maxHeight: .infinity)
        .animation(.easeOut(duration: 0.15), value: isDragging)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium)).monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1).fixedSize()
    }

    // MARK: - Dragging

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { value in
                guard let duration = clock.duration, width > 0 else { return }
                if dragTime == nil { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                let time = duration * min(max(value.location.x / width, 0), 1)
                dragTime = time
                images?.drag(to: time, duration: duration)
                if tab.playback.isSite, !tab.playback.isAudio, Date.now.timeIntervalSince(lastLiveSeek) > 0.15 {
                    lastLiveSeek = .now
                    tab.send(.seekTo(time))
                }
            }
            .onEnded { value in
                // From where you let go, in case the drag's state went first.
                if let duration = clock.duration, width > 0 {
                    let time = duration * min(max(value.location.x / width, 0), 1)
                    target = time
                    tab.scrubbed(from: clock.time, to: time)
                    tab.send(.seekTo(time))
                }
                letGo()
            }
    }

    private func letGo() {
        guard dragTime != nil else { return }
        dragTime = nil
        images?.endDrag()
    }

    // MARK: - Preview

    /// Above the line, centered over your finger but kept inside the screen.
    private func preview(at time: Double, duration: Double, lineFrame: CGRect) -> some View {
        let picture = images?.picture(at: time, duration: duration)
        let aspect = images?.aspect ?? 1
        let width = picture == nil ? 72 : min(Self.maxPreviewWidth, Self.previewHeight * aspect)
        let height = picture == nil ? 32 : width / aspect
        let finger = lineFrame.minX + lineFrame.width * time / duration
        let left = min(max(8, finger - width / 2), UIScreen.main.bounds.width - width - 8)
        let chapter = ChaptersSheet.currentIndex(in: tab.playback.chapters, at: time)
            .map { tab.playback.chapters[$0].title }
        return ZStack(alignment: .bottom) {
            if let picture {
                Image(decorative: picture, scale: 1).resizable().interpolation(.high)
            }
            VStack(spacing: 1) {
                if picture != nil, let chapter { Text(chapter).font(.system(size: 11)).lineLimit(1) }
                Text(Self.text(time)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(.black.opacity(picture == nil ? 0 : 0.7), in: .rect(cornerRadius: 8))
            .padding(6)
        }
        .frame(width: width, height: height)
        .background(.black.opacity(0.85))
        .clipShape(.rect(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
        .offset(x: left - lineFrame.minX, y: -(height + 6))
        .allowsHitTesting(false)
    }

    private static func text(_ seconds: Double) -> String { ChaptersSheet.clock(seconds) }
}
