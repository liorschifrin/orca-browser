import SwiftUI

/// Shown instead of a blank page when a load fails.
struct ErrorView: View {
    let error: Tab.LoadError
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)

            Text("Can’t Open Page")
                .font(.title3.weight(.semibold))

            Text(error.message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button("Try Again", action: retry)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}

/// Says the page showing is a copy saved earlier, because the real one
/// couldn't be reached, with a button to try the real one again.
struct OfflineCopyBadge: View {
    let copy: OfflinePages.Copy
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: copy.isTextOnly ? "doc.plaintext" : "arrow.down.circle")
                .foregroundStyle(.secondary)
            Text("\(copy.isTextOnly ? "Saved text" : "Saved copy") · \(copy.savedAt.formatted(.relative(presentation: .named)))")
                .font(.footnote.weight(.medium))
                .lineLimit(1)
            Button("Reload", action: retry)
                .font(.footnote.weight(.semibold))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
    }
}

/// Over a page that stayed because a link or reload couldn't load.
struct NoConnectionNotice: View {
    var body: some View {
        Label("No connection · Still showing this page", systemImage: "wifi.slash")
            .font(.footnote.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
            .accessibilityAddTraits(.isStaticText)
    }
}
