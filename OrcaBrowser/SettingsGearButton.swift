import SwiftUI

/// Tap to open Settings where you left it. Press and hold (or drag up) to
/// list its pages above the button, like Back's history: slide to one and let
/// go to land on it, or let go elsewhere and tap one. While Settings is open
/// the button closes it.
struct SettingsGearButton: View {
    let model: SettingsPanelModel

    @State private var isPressed = false
    @State private var isListOpen = false
    @State private var isPinned = false
    @State private var highlighted: SettingsPage?
    @State private var holdTask: Task<Void, Never>?
    @State private var ignoreTouch = false
    @State private var listFrame = CGRect.zero
    @State private var feedback = UIImpactFeedbackGenerator(style: .medium)

    private static let size: CGFloat = 44
    private static let rowHeight: CGFloat = 46
    private static let listWidth: CGFloat = 200
    /// Space between the top of the button and the bottom of the list.
    private static let gap: CGFloat = 10
    private static var listHeight: CGFloat { CGFloat(SettingsPage.allCases.count) * rowHeight }

    var body: some View {
        Image(systemName: model.isOpen ? "xmark" : "gearshape")
            .font(.body.weight(.semibold))
            .contentTransition(.symbolEffect(.replace))
            .foregroundStyle(model.isOpen ? Color.white : Color.primary)
            .frame(width: Self.size, height: Self.size)
            .background {
                if model.isOpen {
                    Circle().fill(.tint)
                } else {
                    Circle().fill(.thinMaterial)
                }
            }
            .scaleEffect(isPressed ? 0.94 : 1)
            .animation(.spring(duration: 0.2), value: isPressed)
            .overlay(alignment: .bottomTrailing) {
                if isListOpen {
                    list
                        .offset(y: -(Self.size + Self.gap))
                        .transition(.opacity)
                        .allowsHitTesting(isPinned)
                }
            }
            .background {
                OutsideTouchCloser(isActive: isPinned, insideFrame: listFrame) { closeList() }
            }
            .overlay {
                TouchSurface(
                    onBegan: { _ in touchBegan() },
                    onMoved: { touchMoved(to: $0) },
                    onEnded: { touchEnded(at: $0) },
                    onCancelled: cancelTouch
                )
            }
            .accessibilityElement()
            .accessibilityLabel(model.isOpen ? "Close settings" : "Settings")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { toggle() }
            .onDisappear { holdTask?.cancel() }
    }

    private func toggle() {
        withAnimation(SettingsPanel.motion(opening: !model.isOpen)) {
            model.isOpen ? model.close() : model.open()
        }
    }

    // MARK: - Touches

    private func touchBegan() {
        // Touching the button while the list is pinned just closes it.
        if isPinned {
            closeList()
            ignoreTouch = true
            return
        }
        ignoreTouch = false
        isPressed = true
        guard !model.isOpen else { return }
        feedback.prepare()
        holdTask = Task {
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            openList()
        }
    }

    private func touchMoved(to point: CGPoint) {
        if ignoreTouch || model.isOpen { return }
        // Dragging off the button opens it without waiting.
        if !isListOpen, hypot(point.x - Self.size / 2, point.y - Self.size / 2) > 18 {
            holdTask?.cancel()
            openList()
        }
        if isListOpen { highlight(page(at: point)) }
    }

    private func touchEnded(at point: CGPoint) {
        if ignoreTouch { return }
        holdTask?.cancel()
        isPressed = false
        if isListOpen {
            if let page = page(at: point) {
                choose(page)
            } else {
                highlighted = nil
                isPinned = true
            }
        } else if CGRect(x: 0, y: 0, width: Self.size, height: Self.size).insetBy(dx: -16, dy: -16).contains(point) {
            toggle()
        }
    }

    private func cancelTouch() {
        holdTask?.cancel()
        isPressed = false
        closeList()
    }

    // MARK: - List

    private func openList() {
        guard !isListOpen else { return }
        feedback.impactOccurred()
        highlighted = nil
        withAnimation(.easeOut(duration: 0.12)) { isListOpen = true }
    }

    private func closeList() {
        isPinned = false
        highlighted = nil
        withAnimation(.easeOut(duration: 0.12)) { isListOpen = false }
    }

    private func choose(_ page: SettingsPage) {
        // One animation for both. Closing the list in one of its own first made
        // SwiftUI miss the panel opening right after it.
        withAnimation(SettingsPanel.motion(opening: true)) {
            isPinned = false
            highlighted = nil
            isListOpen = false
            model.open(page)
        }
    }

    private func highlight(_ page: SettingsPage?) {
        guard page != highlighted else { return }
        highlighted = page
        if page != nil { UISelectionFeedbackGenerator().selectionChanged() }
    }

    /// The row under a point relative to the button, or nil.
    private func page(at point: CGPoint) -> SettingsPage? {
        guard point.x > Self.size - Self.listWidth - 20, point.x < Self.size + 24 else { return nil }
        return pinnedPage(at: CGPoint(x: 0, y: point.y + Self.gap + Self.listHeight))
    }

    /// The row under a point relative to the list, or nil.
    private func pinnedPage(at point: CGPoint) -> SettingsPage? {
        guard point.x >= 0, point.x <= Self.listWidth, point.y >= 0, point.y < Self.listHeight else { return nil }
        return SettingsPage.allCases[Int(point.y / Self.rowHeight)]
    }

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(SettingsPage.allCases) { page in
                HStack(spacing: 12) {
                    Image(systemName: page.symbol)
                        .frame(width: 24)
                    Text(page.title)
                    Spacer(minLength: 0)
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14)
                .frame(width: Self.listWidth, height: Self.rowHeight)
                .background(Color.accentColor.opacity(page == highlighted ? 0.35 : 0))
            }
        }
        .background(.regularMaterial)
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { listFrame = $0 }
        // Once pinned open: slide to highlight, let go to choose, or just tap.
        .overlay {
            if isPinned {
                TouchSurface(
                    onBegan: { highlight(pinnedPage(at: $0)) },
                    onMoved: { highlight(pinnedPage(at: $0)) },
                    onEnded: { point in
                        if let page = pinnedPage(at: point) { choose(page) } else { highlighted = nil }
                    },
                    onCancelled: { highlighted = nil }
                )
            }
        }
    }
}
