import Foundation

/// Checks `condition` until it holds, and says whether it did. For anything that
/// happens in another process (a page loading, a cookie being stored), which a
/// busy Mac can hold up for many seconds. The limit is long because only a
/// failing test waits for all of it.
@MainActor
func eventually(within limit: Duration = .seconds(30), _ condition: () async throws -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + limit
    while true {
        if try await condition() { return true }
        guard ContinuousClock.now < deadline else { return false }
        try await Task.sleep(for: .milliseconds(100))
    }
}
