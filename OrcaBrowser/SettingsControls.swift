import SwiftUI

extension EnvironmentValues {
    /// Rows show a line about what they do.
    @Entry var showsSettingsHelp = false
    /// What a group of rows sits on.
    @Entry var settingsGroupFill = AnyShapeStyle(.thinMaterial)
}

/// Rows in a rounded card, with a line between them.
struct SettingsGroup<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.settingsGroupFill) private var fill

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id { Divider().padding(.leading, 14) }
                    row
                }
            }
        }
        .background(fill)
        .clipShape(.rect(cornerRadius: 14, style: .continuous))
    }
}

/// A row: its title, what it does when that's asked for, and a control.
struct SettingsRow<Control: View>: View {
    let title: String
    var help: String?
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 10) {
            SettingsRowTitle(title: title, help: help)
            Spacer(minLength: 0)
            control
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 46)
        .contentShape(.rect)
    }
}

private struct SettingsRowTitle: View {
    let title: String
    let help: String?
    @Environment(\.showsSettingsHelp) private var showsHelp

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if showsHelp, let help {
                Text(help)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .layoutPriority(-1)
    }
}

/// A darker row while it's touched.
struct SettingsRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.08 : 0))
    }
}

/// A switch you can tap anywhere along its row.
struct SettingsToggle: View {
    let title: String
    @Binding var isOn: Bool
    var help: String?

    init(_ title: String, isOn: Binding<Bool>, help: String? = nil) {
        self.title = title
        _isOn = isOn
        self.help = help
    }

    var body: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.snappy(duration: 0.2)) { isOn.toggle() }
        } label: {
            SettingsRow(title: title, help: help) {
                Toggle(title, isOn: $isOn)
                    .labelsHidden()
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(SettingsRowStyle())
        .accessibilityRepresentation { Toggle(title, isOn: $isOn) }
    }
}

/// A few choices side by side.
struct SettingsChoices<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    /// Share the whole width instead of hugging the titles.
    var fills = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let isSelected = option.value == selection
                Button {
                    guard !isSelected else { return }
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.snappy(duration: 0.2)) { selection = option.value }
                } label: {
                    Text(option.title)
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .lineLimit(1)
                        .padding(.horizontal, 11)
                        .frame(maxWidth: fills ? .infinity : nil, minHeight: 32)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(SettingsColors.selectedChoice)
                                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(SettingsColors.well, in: .rect(cornerRadius: 10, style: .continuous))
        .fixedSize(horizontal: !fills, vertical: true)
    }
}

/// A row with a few choices side by side.
struct SettingsChoice<Value: Hashable>: View {
    let title: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var help: String?

    var body: some View {
        SettingsRow(title: title, help: help) {
            SettingsChoices(options: options, selection: $selection)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// A value with − and + beside it. Holding either one keeps going.
struct SettingsStepper: View {
    let title: String
    let value: String
    var help: String?
    var canDecrease = true
    var canIncrease = true
    let onStep: (Int) -> Void

    var body: some View {
        SettingsRow(title: title, help: help) {
            HStack(spacing: 0) {
                button("minus", -1, isEnabled: canDecrease)
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(minWidth: 52)
                button("plus", 1, isEnabled: canIncrease)
            }
            .background(SettingsColors.well, in: .rect(cornerRadius: 10, style: .continuous))
            .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if canIncrease { onStep(1) }
            case .decrement: if canDecrease { onStep(-1) }
            @unknown default: break
            }
        }
    }

    private func button(_ symbol: String, _ step: Int, isEnabled: Bool) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            onStep(step)
        } label: {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .frame(width: 40, height: 34)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.3)
    }
}

extension SettingsStepper {
    /// Counts in `step`s within `range`.
    init(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1, unit: String = "", help: String? = nil) {
        self.init(
            title: title,
            value: "\(value.wrappedValue)\(unit)",
            help: help,
            canDecrease: value.wrappedValue > range.lowerBound,
            canIncrease: value.wrappedValue < range.upperBound,
            onStep: { value.wrappedValue = min(max(value.wrappedValue + $0 * step, range.lowerBound), range.upperBound) }
        )
    }
}

/// Opens another page of the panel.
struct SettingsLink<Value: View>: View {
    let title: String
    var help: String?
    let action: () -> Void
    @ViewBuilder let value: Value

    var body: some View {
        Button(action: action) {
            SettingsRow(title: title, help: help) {
                value
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(SettingsRowStyle())
    }
}

/// Something to read, not change.
struct SettingsValue: View {
    let title: String
    let value: String

    init(_ title: String, _ value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        SettingsRow(title: title) {
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Clears something. The first tap only swaps the row for its choices, so
/// nothing is lost by accident.
struct SettingsClearRow: View {
    let title: String
    let options: [(title: String, action: () -> Void)]
    @State private var isAsking = false

    var body: some View {
        if isAsking {
            HStack(spacing: 4) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { isAsking = false }
                } label: {
                    Text("Cancel")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                        .contentShape(.rect)
                }
                ForEach(options, id: \.title) { option in
                    Button {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        option.action()
                        withAnimation(.snappy(duration: 0.2)) { isAsking = false }
                    } label: {
                        Text(option.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                            .lineLimit(1)
                            .padding(.horizontal, 11)
                            .frame(minHeight: 34)
                            .background(Color.red.opacity(0.12), in: .rect(cornerRadius: 10, style: .continuous))
                            .contentShape(.rect)
                    }
                    .fixedSize()
                }
            }
            .buttonStyle(.plain)
            .padding(.leading, 14)
            .padding(.trailing, 8)
        } else {
            Button {
                withAnimation(.snappy(duration: 0.2)) { isAsking = true }
            } label: {
                SettingsRow(title: title + "…") {}
                    .foregroundStyle(.red)
            }
            .buttonStyle(SettingsRowStyle())
        }
    }
}

/// A labelled place to type.
struct SettingsField<Field: View>: View {
    let title: String
    var help: String?
    @ViewBuilder let field: Field
    @Environment(\.showsSettingsHelp) private var showsHelp

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            field
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(SettingsColors.well, in: .rect(cornerRadius: 10, style: .continuous))
            if showsHelp, let help {
                Text(help)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

/// A note under a group.
struct SettingsNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
    }
}

enum SettingsColors {
    /// The cards on the panel.
    static let group = dynamic(light: UIColor(white: 1, alpha: 0.8), dark: UIColor(white: 1, alpha: 0.09))
    /// Behind choices, steppers and text fields.
    static let well = dynamic(light: UIColor(white: 0, alpha: 0.07), dark: UIColor(white: 1, alpha: 0.1))
    static let selectedChoice = dynamic(light: .white, dark: UIColor(white: 1, alpha: 0.28))

    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}
