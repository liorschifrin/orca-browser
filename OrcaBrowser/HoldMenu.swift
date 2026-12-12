import SwiftUI

/// One choice in a `HoldMenu`.
struct HoldMenuItem {
    let title: String
    let icon: String
    var isDestructive = false
    let action: () -> Void
}

/// The short list that opens when something is held. It replaces the system's
/// context menu, which is slow to open and turns its order around depending on
/// where it is on screen. This one opens as quickly as a held link's preview,
/// and always lists its choices in the order given.
///
/// Slide to a choice and let go to pick it. Letting go elsewhere leaves the
/// list open for another touch. There is one for the whole app, drawn by
/// `HoldMenuOverlay` above everything else.
@Observable
final class HoldMenu {
    static let shared = HoldMenu()

    /// The same as holding a link (see `LinkPress`).
    static let holdDuration = 0.25
    static let width: CGFloat = 250
    static let rowHeight: CGFloat = 46
    /// Between the list and what it's about.
    static let gap: CGFloat = 8
    static let margin: CGFloat = 12

    private(set) var items: [HoldMenuItem] = []
    /// What the list is about, in screen coordinates.
    private(set) var anchor = CGRect.zero
    private(set) var isOpen = false
    private(set) var highlighted: Int?
    /// The finger that opened the list is still down. It only picks from the
    /// list now: a view's own taps and drags must leave it alone.
    @ObservationIgnored private(set) var ownsTouch = false
    /// The room for the list, in screen coordinates.
    @ObservationIgnored var bounds = CGRect.zero

    var frame: CGRect { Self.frame(rows: items.count, anchor: anchor, in: bounds) }

    func open(_ items: [HoldMenuItem], from anchor: CGRect) {
        guard !items.isEmpty else { return }
        InteractionBudget.shared.interacted()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        self.items = items
        self.anchor = anchor
        highlighted = nil
        withAnimation(.easeOut(duration: 0.12)) { isOpen = true }
    }

    func close() {
        highlighted = nil
        withAnimation(.easeOut(duration: 0.12)) { isOpen = false }
    }

    /// The app is leaving the screen. At once, so the list, which may name a
    /// private site, isn't in the picture iOS takes or there on coming back.
    func dismiss() {
        highlighted = nil
        isOpen = false
        items = []
    }

    /// The finger is here, in screen coordinates.
    func moved(to point: CGPoint) {
        guard isOpen else { return }
        let row = Self.row(at: point, in: frame, rows: items.count)
        guard row != highlighted else { return }
        highlighted = row
        if row != nil { UISelectionFeedbackGenerator().selectionChanged() }
    }

    /// Let go: picks the choice there, if any. Returns false if there is none.
    @discardableResult
    func released(at point: CGPoint) -> Bool {
        guard isOpen else { return false }
        guard let row = Self.row(at: point, in: frame, rows: items.count) else {
            highlighted = nil
            return false
        }
        let action = items[row].action
        close()
        action()
        return true
    }

    fileprivate func touchBegan() { ownsTouch = true }

    fileprivate func touchEnded() {
        // Later, as other gestures hear about the same touch ending after this.
        DispatchQueue.main.async { self.ownsTouch = false }
    }

    /// Above what it's about, or below if there's no room there, and lined up
    /// with the nearer side of the screen.
    static func frame(rows: Int, anchor: CGRect, in bounds: CGRect) -> CGRect {
        let size = CGSize(width: width, height: CGFloat(rows) * rowHeight)
        let x = anchor.midX < bounds.midX - 1 ? anchor.minX
            : anchor.midX > bounds.midX + 1 ? anchor.maxX - size.width
            : anchor.midX - size.width / 2
        var y = anchor.minY - gap - size.height
        if y < bounds.minY + margin { y = anchor.maxY + gap }
        return CGRect(
            x: max(bounds.minX + margin, min(x, bounds.maxX - margin - size.width)),
            y: max(bounds.minY + margin, min(y, bounds.maxY - margin - size.height)),
            width: size.width, height: size.height
        )
    }

    static func row(at point: CGPoint, in frame: CGRect, rows: Int) -> Int? {
        guard frame.contains(point) else { return nil }
        return min(rows - 1, Int((point.y - frame.minY) / rowHeight))
    }
}

/// Draws the open `HoldMenu`. Goes above everything that can be held.
struct HoldMenuOverlay: View {
    private let menu = HoldMenu.shared

    var body: some View {
        GeometryReader { geometry in
            let bounds = geometry.frame(in: .global)
            ZStack(alignment: .topLeading) {
                if menu.isOpen {
                    let frame = menu.frame
                    // Takes every touch while open: slide or tap to pick, and
                    // anywhere else closes the list.
                    Color.black.opacity(0.12)
                        // Before it's extended, or the address bar, low on the
                        // screen, would still get touches.
                        .contentShape(.rect)
                        .ignoresSafeArea()
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                                .onChanged { menu.moved(to: $0.location) }
                                .onEnded { if !menu.released(at: $0.location) { menu.close() } }
                        )
                        .accessibilityLabel("Close menu")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { menu.close() }
                    list
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX - bounds.minX, y: frame.minY - bounds.minY)
                        .transition(.opacity)
                }
            }
            .onChange(of: bounds, initial: true) { menu.bounds = bounds }
        }
        .ignoresSafeArea(.keyboard)
    }

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(Array(menu.items.enumerated()), id: \.offset) { index, item in
                HStack {
                    Text(item.title).lineLimit(1)
                    Spacer(minLength: 8)
                    Image(systemName: item.icon)
                }
                .font(.body)
                .foregroundStyle(item.isDestructive ? Color.red : Color.primary)
                .padding(.horizontal, 16)
                .frame(height: HoldMenu.rowHeight)
                .background(index == menu.highlighted ? Color.accentColor.opacity(0.3) : .clear)
                .overlay(alignment: .top) { if index > 0 { Divider() } }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    menu.close()
                    item.action()
                }
            }
        }
        .background(.regularMaterial)
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 16, y: 4)
        // The layer behind reads the touches, so sliding on and off works.
        .allowsHitTesting(false)
    }
}

/// Reports a finger held still, then where it goes until it lifts, in screen
/// coordinates. SwiftUI's own gestures keep following the finger meanwhile;
/// they check `HoldMenu.ownsTouch`.
struct HoldGesture: UIGestureRecognizerRepresentable {
    let onHold: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = HoldMenu.holdDuration
        // Moving this far starts a drag instead.
        recognizer.allowableMovement = 8
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        let point = context.converter.location(in: .global)
        switch recognizer.state {
        case .began:
            HoldMenu.shared.touchBegan()
            onHold(point)
        case .changed: HoldMenu.shared.moved(to: point)
        case .ended:
            HoldMenu.shared.released(at: point)
            HoldMenu.shared.touchEnded()
        case .cancelled, .failed: HoldMenu.shared.touchEnded()
        default: break
        }
    }
}

extension View {
    /// Holding this opens a `HoldMenu`.
    /// - Parameter anchorsToTouch: opens the list by the finger, for something
    ///   large, rather than by the whole view.
    func holdMenu(anchorsToTouch: Bool = false, _ items: @escaping () -> [HoldMenuItem]) -> some View {
        modifier(HoldMenuModifier(anchorsToTouch: anchorsToTouch, items: items))
    }
}

private struct HoldMenuModifier: ViewModifier {
    let anchorsToTouch: Bool
    let items: () -> [HoldMenuItem]
    @State private var frame = FrameBox()

    /// Not observed: a card moves on every frame of the deck's animations.
    private final class FrameBox { var value = CGRect.zero }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame.value = $0 }
            .gesture(HoldGesture { point in
                HoldMenu.shared.open(items(), from: anchorsToTouch ? CGRect(origin: point, size: .zero).insetBy(dx: 0, dy: -12) : frame.value)
            })
            .accessibilityActions {
                ForEach(Array(items().enumerated()), id: \.offset) { _, item in
                    Button(item.title, action: item.action)
                }
            }
    }
}
