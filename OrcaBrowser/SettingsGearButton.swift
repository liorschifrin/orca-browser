import SwiftUI

/// Tap to open Settings where you left it. While Settings is open the button
/// closes it.
struct SettingsGearButton: View {
    let model: SettingsPanelModel

    private static let size: CGFloat = 44

    var body: some View {
        Button(action: toggle) {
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
                .contentShape(.circle.inset(by: -16))
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(model.isOpen ? "Close settings" : "Settings")
    }

    private func toggle() {
        withAnimation(SettingsPanel.motion(opening: !model.isOpen)) {
            model.isOpen ? model.close() : model.open()
        }
    }
}

private struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}
