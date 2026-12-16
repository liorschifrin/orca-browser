import SwiftUI

/// Shown instead of a blank page when a load fails. Says when the phone is
/// the problem rather than the site; such pages load again by themselves
/// once the internet is back.
struct ErrorView: View {
    let error: Tab.LoadError
    let retry: () -> Void
    /// Opens a URL in a new tab: the Wi-Fi sign-in page or the speed test.
    let open: (URL) -> Void
    private let network = NetworkStatus.shared

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 44))
                .foregroundStyle(.secondary)

            Text(title)
                .font(.title3.weight(.semibold))

            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if isWaitingForSignIn {
                Button("Sign In") { open(NetworkStatus.signInURL) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                Button("Try Again", action: retry)
            } else {
                Button("Try Again", action: retry)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                if showsSpeedTest {
                    Button("Test Connection Speed") { open(SpeedTest.url) }
                }
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }

    /// Only a page that failed on the connection is blamed on it.
    private var state: NetworkStatus.State {
        error.connectionProblem == nil ? .online : network.state
    }

    private var isWaitingForSignIn: Bool { state == .needsSignIn }

    /// A slow or dropped connection that still reaches the internet.
    private var showsSpeedTest: Bool {
        guard state == .online, let code = error.connectionProblem else { return false }
        return code == .timedOut || code == .networkConnectionLost
    }

    private var icon: String {
        switch state {
        case .offline: "wifi.slash"
        case .noInternet, .needsSignIn: "wifi.exclamationmark"
        case .online: error.symbol
        }
    }

    private var title: String {
        switch state {
        case .offline: "You’re Offline"
        case .noInternet: "No Internet"
        case .needsSignIn: "Sign In to Wi‑Fi"
        case .online: "Can’t Open Page"
        }
    }

    private var message: String {
        // A form that failed on the connection may or may not have arrived,
        // whatever the connection is doing now.
        let formFailed = error.connectionProblem != nil && !error.retriesSafely
        let formWarning = "The form may not have been sent; check before sending it again."
        switch state {
        case .offline:
            return formFailed ? "You’re offline. \(formWarning)" : "This page will load when you’re back online."
        case .noInternet:
            return "Connected to \(network.connection.name ?? "a network"), but it isn’t reaching the internet. "
                + (formFailed ? formWarning : "This page will load when it does.")
        case .needsSignIn:
            let signIn = "This Wi‑Fi network wants you to sign in before it reaches the internet."
            return formFailed ? "\(signIn) \(formWarning)" : signIn
        case .online:
            return formFailed ? "\(error.message) \(formWarning)" : error.message
        }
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
