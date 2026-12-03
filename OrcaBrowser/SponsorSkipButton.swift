import SwiftUI

/// "Skip sponsored segment (+25s)", shown while a sponsored segment plays.
/// It raises the bar under it on the right only: a tab of the same
/// background grows up from the bar's top edge, with a rounded step where it
/// meets the bar.
struct SponsorSkipButton: View {
    /// How far the skip jumps; counts down as the segment plays.
    let seconds: Int
    let action: () -> Void

    private static let radius: CGFloat = 14

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            InsideCorner()
                .fill(.bar)
                .frame(width: Self.radius, height: Self.radius)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                action()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Skip sponsored segment (+\(seconds)s)")
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.default, value: seconds)
                        .lineLimit(1)
                }
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(.thinMaterial, in: .rect(cornerRadius: 8, style: .continuous))
                .contentShape(.rect)
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("Skip sponsored segment, \(seconds) seconds")
            .padding(.leading, 8)
            .padding(.trailing, 6)
            .padding(.top, 6)
            .padding(.bottom, 4)
            .background(.bar, in: UnevenRoundedRectangle(topLeadingRadius: Self.radius, style: .continuous))
        }
    }
}

/// The square left of the tab's foot with a quarter circle cut out, so the
/// bar's top edge curves up into the tab.
private struct InsideCorner: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addArc(center: CGPoint(x: rect.minX, y: rect.minY), radius: rect.width,
                    startAngle: .degrees(90), endAngle: .degrees(0), clockwise: true)
        path.closeSubpath()
        return path
    }
}
