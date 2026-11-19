import SwiftUI

/// The Instagram settings (`InstagramLimits`), with today's reel count and
/// a way to start it over.
struct InstagramSettings: View {
    @Bindable var settings: AppSettings
    var budget = ReelBudget.shared

    var body: some View {
        Toggle("Only people you follow", isOn: $settings.instagramFollowingOnly)
        Toggle("Daily reel limit", isOn: $settings.limitsReels)
        if settings.limitsReels {
            Stepper(value: $settings.reelLimit, in: 1...200) {
                HStack {
                    Text("Reels a day")
                    Spacer()
                    Text("\(settings.reelLimit)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            HStack {
                Text("Watched today")
                Spacer()
                Text("\(budget.seen().count) of \(settings.reelLimit)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Button("Reset today's count") { budget.reset() }
                .disabled(budget.seen().isEmpty)
        }
    }

    static let footnote = "Only people you follow opens the home page on the accounts you follow and hides ads and suggested posts. The reel limit counts every reel you swipe to, and a video in the feed once it plays for 20 seconds. Reels opened from your messages are free. The count starts over at 6 AM."
}
