import SwiftUI

/// A tab kept in sight in a small window over whichever tab is open.
nonisolated struct TabFloat: Codable, Equatable, Sendable {
    var id: UUID
    var place = Place()

    /// The corner it sits in. Tucked, only its edge shows at that side.
    struct Place: Codable, Equatable, Sendable {
        var isLeading = false
        var isTop = false
        var isTucked = false
    }
}

/// Where the floating window goes, and how far its page is scaled down. The
/// page keeps the full width of the screen, so its layout doesn't change.
struct FloatingLayout {
    static let headerHeight: CGFloat = 32
    static let cornerRadius: CGFloat = 14
    static let margin: CGFloat = 10
    /// What's left on screen of a tucked window.
    static let tuckedWidth: CGFloat = 30

    /// The room for pages.
    let area: CGSize
    /// How much of the bottom the keyboard covers.
    var covered: CGFloat = 0

    var width: CGFloat { min(area.width * 0.45, 260) }
    var scale: CGFloat { area.width > 0 ? width / area.width : 1 }
    private var shownPageHeight: CGFloat { max(40, min(width * 1.16, area.height * 0.5 - Self.headerHeight)) }
    var size: CGSize { CGSize(width: width, height: shownPageHeight + Self.headerHeight) }
    /// The page's own size, before it's scaled down.
    var pageSize: CGSize { CGSize(width: area.width, height: scale > 0 ? shownPageHeight / scale : 0) }

    func frame(at place: TabFloat.Place) -> CGRect {
        let x = switch (place.isLeading, place.isTucked) {
        case (true, false): Self.margin
        case (true, true): Self.tuckedWidth - size.width
        case (false, false): area.width - size.width - Self.margin
        case (false, true): area.width - Self.tuckedWidth
        }
        // While typing it keeps to the top: what's being typed is just above
        // the keyboard, where a window in a lower corner would cover it.
        let isTop = place.isTop || covered > 0
        let y = isTop ? Self.margin : max(Self.margin, area.height - size.height - Self.margin)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// The page's part of the window.
    func pageFrame(in window: CGRect) -> CGRect {
        CGRect(x: window.minX, y: window.minY + Self.headerHeight, width: window.width, height: window.height - Self.headerHeight)
    }

    /// Where a window let go of here ends up.
    /// - Parameters:
    ///   - center: where its middle is.
    ///   - predicted: where its momentum would carry that.
    func release(center: CGPoint, predicted: CGPoint) -> TabFloat.Place {
        var place = TabFloat.Place(
            isLeading: predicted.x < area.width / 2,
            isTop: predicted.y < (area.height - covered) / 2
        )
        // Into the side: half of it dragged off the screen, or flicked at the
        // side it's already beyond its corner of.
        let rest = frame(at: place).midX
        let beyond = place.isLeading ? rest - center.x : center.x - rest
        let predictedBeyond = place.isLeading ? rest - predicted.x : predicted.x - rest
        place.isTucked = beyond > size.width * 0.4 || (beyond > 8 && predictedBeyond > size.width * 0.8)
        return place
    }
}

/// Sizes, scales and places a page as one animated value. Animated apart, a
/// page could be at its new place while still its old size, so swapping the
/// floating page with the open one threw the open one off the screen.
struct PagePlacement: ViewModifier, Animatable {
    var size: CGSize
    var scale: CGFloat
    var center: CGPoint

    var animatableData: AnimatablePair<CGSize.AnimatableData, AnimatablePair<CGFloat, CGPoint.AnimatableData>> {
        get { AnimatablePair(size.animatableData, AnimatablePair(scale, center.animatableData)) }
        set {
            size.animatableData = newValue.first
            scale = newValue.second.first
            center.animatableData = newValue.second.second
        }
    }

    func body(content: Content) -> some View {
        content
            .frame(width: max(0, size.width), height: max(0, size.height))
            .scaleEffect(scale)
            .position(center)
    }
}

/// What's around a floating page: its name, a close button, and the touches.
/// The page itself is drawn underneath by `BrowserView`, which never takes a
/// tab's web view out of its place, and takes no touches while it's this small.
struct FloatingTabChrome: View {
    let tab: Tab
    let place: TabFloat.Place
    let onTap: () -> Void
    let onClose: () -> Void
    let menuItems: () -> [HoldMenuItem]
    let onDrag: (DragGesture.Value) -> Void
    let onDragEnd: (DragGesture.Value) -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Color.clear
                .overlay(alignment: .top) { ProgressLine(tab: tab) }
        }
        .overlay { if place.isTucked { handle } }
        .clipShape(.rect(cornerRadius: FloatingLayout.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: FloatingLayout.cornerRadius, style: .continuous)
                .strokeBorder(.quaternary, lineWidth: 1)
        }
        .contentShape(.rect)
        .onTapGesture(perform: onTap)
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named("splitPages"))
                .onChanged(onDrag)
                .onEnded(onDragEnd)
        )
        .holdMenu(menuItems)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Floating tab, \(tab.displayName)")
        .accessibilityAction(named: "Switch to this tab", onTap)
    }

    private var header: some View {
        HStack(spacing: 6) {
            if let icon = tab.favicon {
                Image(uiImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 14, height: 14)
                    .clipShape(.rect(cornerRadius: 3, style: .continuous))
            }
            // Titles often say how far along something is.
            Text(tab.title?.isEmpty == false ? tab.title! : tab.displayName)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: FloatingLayout.headerHeight)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop Floating")
        }
        .padding(.leading, 10)
        .frame(height: FloatingLayout.headerHeight)
        .background(Color(.secondarySystemBackground))
    }

    /// Covers a tucked window. The strip still on screen points the way out.
    private var handle: some View {
        Rectangle()
            .fill(.regularMaterial)
            .overlay(alignment: place.isLeading ? .trailing : .leading) {
                Image(systemName: place.isLeading ? "chevron.right" : "chevron.left")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: FloatingLayout.tuckedWidth)
            }
            .accessibilityLabel("Bring back floating tab")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, onTap)
    }
}
