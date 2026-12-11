import SwiftUI

/// Two tabs shown together, one above the other. The pair stays together
/// while another tab is on screen, and comes back when either is opened.
nonisolated struct TabSplit: Codable, Equatable, Sendable {
    var top: UUID
    var bottom: UUID
    /// The top page's share of the height the two pages divide.
    var topShare = 0.5

    func contains(_ id: UUID) -> Bool { id == top || id == bottom }

    func other(than id: UUID) -> UUID { id == top ? bottom : top }

    /// Each page keeps its height as they trade places.
    mutating func swap() {
        (top, bottom) = (bottom, top)
        topShare = 1 - topShare
    }
}

/// Where the two pages of a split and the divider go.
struct SplitLayout {
    static let dividerHeight: CGFloat = 14
    /// A page is never laid out shorter than this: dragged further, it slides
    /// out of view instead.
    static let minimumPage: CGFloat = 110
    /// Letting go of the divider with less than this left closes that side.
    static let closingHeight: CGFloat = 80
    /// What's left of the top page while typing in the bottom one.
    static let topWhileTyping: CGFloat = 110

    /// All the height there is, divider included.
    let height: CGFloat
    let topHeight: CGFloat

    /// The height the two pages divide.
    static func sharedHeight(of height: CGFloat) -> CGFloat { max(0, height - dividerHeight) }

    /// - Parameter covered: how much of the bottom the keyboard covers while
    ///   typing in the bottom page. That page moves above it, and the top one
    ///   gives up the room.
    init(height: CGFloat, topShare: Double, covered: CGFloat = 0) {
        let shared = Self.sharedHeight(of: height)
        let limit = min(Self.minimumPage, shared / 2)
        let top = min(max(shared * topShare, limit), shared - limit)
        self.height = max(0, height - covered)
        topHeight = covered > 0 ? min(top, Self.topWhileTyping, self.height / 2) : top
    }

    /// While the divider is being dragged.
    init(height: CGFloat, draggedTo topHeight: CGFloat) {
        self.height = height
        self.topHeight = min(max(0, topHeight), Self.sharedHeight(of: height))
    }

    var bottomHeight: CGFloat { max(0, height - topHeight - Self.dividerHeight) }
    var dividerCenter: CGFloat { topHeight + Self.dividerHeight / 2 }

    /// The top page's frame: its lower edge stays on the divider.
    var top: (y: CGFloat, height: CGFloat) {
        let full = max(topHeight, Self.minimumPage)
        return (topHeight - full, full)
    }
    /// The bottom page's frame: its upper edge stays on the divider.
    var bottom: (y: CGFloat, height: CGFloat) {
        (topHeight + Self.dividerHeight, max(bottomHeight, Self.minimumPage))
    }

    enum Release: Equatable {
        case closeTop, closeBottom
        case resize(topShare: Double)

        enum Kind { case closes, halves, resizes }
        var kind: Kind {
            switch self {
            case .closeTop, .closeBottom: .closes
            case .resize(let share): share == 0.5 ? .halves : .resizes
            }
        }
    }

    /// What letting go of the divider here does. Near the middle it snaps to
    /// equal halves.
    static func release(topHeight: CGFloat, in height: CGFloat) -> Release {
        let shared = sharedHeight(of: height)
        guard shared > 0 else { return .resize(topShare: 0.5) }
        if topHeight < closingHeight { return .closeTop }
        if shared - topHeight < closingHeight { return .closeBottom }
        let share = min(max(topHeight, minimumPage), shared - minimumPage) / shared
        return .resize(topShare: abs(share - 0.5) < 0.04 ? 0.5 : share)
    }
}

/// The strip between the two pages. Drag it to resize them, tap or hold it for
/// what else can be done.
struct SplitDivider: View {
    let isDragging: Bool
    let menuItems: () -> [HoldMenuItem]
    /// Where the finger is, in the pages' own space.
    let onDrag: (DragGesture.Value) -> Void
    let onDragEnd: (DragGesture.Value) -> Void
    /// The system took the touch away, so the drag never ends.
    let onDragCancel: () -> Void
    @GestureState private var isTouched = false
    @State private var frame = CGRect.zero

    var body: some View {
        Capsule()
            .fill(isDragging ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .frame(width: 44, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: SplitLayout.dividerHeight)
            .background(Color(.secondarySystemBackground))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            // Easier to hit than it looks.
            .contentShape(Rectangle().inset(by: -10))
            .accessibilityElement()
            .onTapGesture { if !HoldMenu.shared.ownsTouch { HoldMenu.shared.open(menuItems(), from: frame) } }
            .holdMenu(menuItems)
            .highPriorityGesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named("splitPages"))
                    .updating($isTouched) { _, isTouched, _ in isTouched = true }
                    .onChanged(onDrag)
                    .onEnded(onDragEnd)
            )
            // Later, so a drag that did end has been dealt with.
            .onChange(of: isTouched) { if !isTouched { DispatchQueue.main.async(execute: onDragCancel) } }
            .accessibilityLabel("Split divider")
    }
}
