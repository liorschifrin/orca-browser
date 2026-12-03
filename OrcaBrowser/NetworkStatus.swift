import Foundation
import Network

/// Whether the phone can reach the internet, for the offline badge and the
/// error page.
///
/// Watching the network says at once when Wi-Fi and cellular are both gone.
/// Being connected isn't the same as reaching the internet (a hotel Wi-Fi
/// waiting for its sign-in page, a router with no internet), so when a page
/// fails on a connection that looks fine, a tiny request to Apple's
/// captive-portal check tells the cases apart, and keeps checking until the
/// internet is back. Nothing is requested while pages load normally.
@Observable
final class NetworkStatus {
    static let shared = NetworkStatus()

    enum State: Equatable {
        case online
        /// No Wi-Fi or cellular at all, or Airplane Mode.
        case offline
        /// Connected to a network that doesn't reach the internet.
        case noInternet
        /// A Wi-Fi network that shows a sign-in page first.
        case needsSignIn
    }

    enum Connection {
        case wifi, cellular, wired, other, unavailable

        var name: String? {
            switch self {
            case .wifi: "Wi‑Fi"
            case .cellular: "cellular"
            case .wired: "Ethernet"
            case .other, .unavailable: nil
            }
        }
    }

    private(set) var state = State.online
    private(set) var connection = Connection.other

    /// Called when the internet comes back after being unreachable.
    @ObservationIgnored var onReconnect: (() -> Void)?

    /// Apple's captive-portal page: it answers "Success" when the internet is
    /// reachable, and sign-in networks replace it with their own page.
    /// Opening it in a tab brings up that sign-in page.
    static let signInURL = URL(string: "http://captive.apple.com/hotspot-detect.html")!
    /// The same check over https, for networks that block the plain one.
    private static let secureCheckURL = URL(string: "https://www.apple.com/library/test/success.html")!

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    /// A check's request is out; asking for another waits for its answer.
    @ObservationIgnored private var isProbing = false
    /// When the internet last came back.
    @ObservationIgnored private var reconnectedAt: Date?
    @ObservationIgnored private var lateRetryTask: Task<Void, Never>?
    @ObservationIgnored private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 6
        // The request timeout only covers silence; this ends a page that
        // keeps trickling in.
        configuration.timeoutIntervalForResource = 8
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    private static let recheckInterval: Duration = .seconds(8)

    private init() {
        // Runs on the monitor's queue, not the main actor.
        monitor.pathUpdateHandler = { @Sendable path in
            let isSatisfied = path.status == .satisfied
            let connection: Connection =
                if !isSatisfied { .unavailable }
                else if path.usesInterfaceType(.wifi) { .wifi }
                else if path.usesInterfaceType(.cellular) { .cellular }
                else if path.usesInterfaceType(.wiredEthernet) { .wired }
                else { .other }
            Task { @MainActor in
                NetworkStatus.shared.pathChanged(isSatisfied: isSatisfied, connection: connection)
            }
        }
        monitor.start(queue: DispatchQueue(label: "NetworkStatus"))
    }

    /// A page failed for a connection reason. If the network looks fine, find
    /// out whether the internet is actually reachable.
    func pageFailedToConnect() {
        guard state == .online, connection != .unavailable else { return }
        // Pages that were already failing when the network came back report
        // it a moment later, after the reconnect retry ran. Retry them too,
        // in one pass for failures that arrive together. The window ends the
        // retries, so a page that keeps failing isn't retried forever.
        // The failure may also be new (a sign-in network), so check as well.
        if let reconnectedAt, Date.now.timeIntervalSince(reconnectedAt) < Self.lateFailureWindow,
           lateRetryTask == nil {
            lateRetryTask = Task {
                try? await Task.sleep(for: .seconds(1))
                lateRetryTask = nil
                guard !Task.isCancelled, state == .online else { return }
                onReconnect?()
            }
        }
        guard checkTask == nil else { return }
        startChecking()
    }

    private static let lateFailureWindow: TimeInterval = 10

    /// A page finished loading, so the internet may be back: check now rather
    /// than at the next scheduled check.
    func pageDidLoad() {
        recheck()
    }

    /// Checks again now, instead of at the next scheduled check.
    func recheck() {
        // Restarting a check that's waiting for its answer would throw the
        // answer away; pages that keep loading could put it off forever.
        guard state == .noInternet || state == .needsSignIn, !isProbing else { return }
        startChecking()
    }

    private func pathChanged(isSatisfied: Bool, connection: Connection) {
        self.connection = connection
        if !isSatisfied {
            checkTask?.cancel()
            checkTask = nil
            isProbing = false
            lateRetryTask?.cancel()
            lateRetryTask = nil
            reconnectedAt = nil
            state = .offline
        } else if state == .online {
            return
        } else if state == .offline {
            // Usually the internet came back with the network. If not, the
            // next failed page finds out.
            set(.online)
        } else {
            // Moved to another network while the old one wasn't working.
            startChecking()
        }
    }

    /// Checks until the internet answers, or the network goes away.
    private func startChecking() {
        checkTask?.cancel()
        isProbing = false
        checkTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                self.isProbing = true
                let result = await self.check()
                guard !Task.isCancelled else { return }
                self.isProbing = false
                guard self.state != .offline else { return }
                self.set(result)
                if result == .online {
                    self.checkTask = nil
                    return
                }
                try? await Task.sleep(for: Self.recheckInterval)
            }
        }
    }

    private func check() async -> State {
        // A sign-in network often answers with a redirect to its own http
        // page, which the app's security settings wouldn't let this request
        // follow. The redirect itself is the answer.
        if let (data, response) = try? await session.data(from: Self.signInURL, delegate: NoRedirects()),
           let status = (response as? HTTPURLResponse)?.statusCode {
            if status == 200, Self.isAppleSuccessPage(data) { return .online }
            // Anything else in place of Apple's page is a sign-in page, or a
            // network that blocks plain http (a work proxy) while the rest
            // of the internet works. A sign-in network blocks https too.
            if status == 200 || (300..<400).contains(status) {
                return await reachesSecurely() ? .online : .needsSignIn
            }
        }
        // No answer, or an error status.
        return await reachesSecurely() ? .online : .noInternet
    }

    /// Apple's page exactly, not a sign-in page that happens to say "Success".
    static func isAppleSuccessPage(_ data: Data) -> Bool {
        let page = String(decoding: data, as: UTF8.self)
            .filter { !$0.isWhitespace }
            .lowercased()
        return page == "<html><head><title>success</title></head><body>success</body></html>"
    }

    private func reachesSecurely() async -> Bool {
        var request = URLRequest(url: Self.secureCheckURL)
        request.httpMethod = "HEAD"
        guard let (_, response) = try? await session.data(for: request) else { return false }
        return response is HTTPURLResponse
    }

    private func set(_ newState: State) {
        let wasUnreachable = state != .online
        state = newState
        if wasUnreachable, newState == .online {
            reconnectedAt = .now
            onReconnect?()
        }
    }
}

/// Stops the connectivity check at the first redirect, so the redirect
/// response comes back instead of being followed.
private nonisolated final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension URLError.Code {
    /// Failures that come from the connection rather than the site, so the
    /// page is worth loading again once the internet is back.
    var isConnectionProblem: Bool {
        switch self {
        case .notConnectedToInternet, .networkConnectionLost, .timedOut,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .internationalRoamingOff, .dataNotAllowed, .callIsActive,
             .secureConnectionFailed:
            true
        default:
            false
        }
    }
}

/// Opens a speed test, from the search field and the error page.
enum SpeedTest {
    /// Starts measuring as soon as it opens: latency, jitter, download, upload.
    static let url = URL(string: "https://speed.cloudflare.com")!

    private static let words: Set<String> = [
        "speed", "speedtest", "test", "check", "checker", "internet", "wifi", "wi-fi",
        "network", "connection", "my", "run", "net",
    ]

    /// "wifi", "speed test", "wifi speed", "speedtest", "internet speed check",
    /// ... Only short phrases made of these words, so a real search about
    /// speed ("speed of light") is left alone.
    static func matches(_ text: String) -> Bool {
        let query = text.lowercased().replacingOccurrences(of: "‑", with: "-")
        let parts = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !parts.isEmpty, parts.count <= 4, parts.allSatisfy(words.contains) else { return false }
        let set = Set(parts)
        if set.contains("speedtest") { return true }
        if parts == ["wifi"] || parts == ["wi-fi"] { return true }
        if set.contains("speed") { return parts.count > 1 }
        let isAboutWiFi = set.contains("wifi") || set.contains("wi-fi") || set.contains("internet")
        return isAboutWiFi && (set.contains("test") || set.contains("check") || set.contains("checker"))
    }
}
