import SwiftUI

/// Shown above the playback bar for a few seconds after you jump to another
/// place, in case it was a slip: goes back to where you were.
struct WayBackButton: View {
    let time: Double
    let action: () -> Void

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.uturn.backward").font(.system(size: 12, weight: .semibold))
                Text("Back to \(ChaptersSheet.clock(time))")
                    .font(.system(size: 13, weight: .semibold)).monospacedDigit().lineLimit(1)
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(.regularMaterial, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel("Back to \(ChaptersSheet.clock(time)), where you were")
        .padding(8)
    }
}
