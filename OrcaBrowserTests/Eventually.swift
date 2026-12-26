import Foundation

/// Checks `condition` until it holds, and says whether it did. For anything that
/// happens in another process (a page loading, a cookie being stored), which a
/// busy Mac can hold up for a long time.
///
/// It gives up after a number of checks, a tenth of a second or more apart, and
/// not at a set time: the tests share one main thread, so on a busy Mac half a
/// minute can go by with only a few checks made. Only a failing test makes them all.
@MainActor
func eventually(checks: Int = 300, _ condition: () async throws -> Bool) async throws -> Bool {
    for _ in 0..<checks {
        if try await condition() { return true }
        try await Task.sleep(for: .milliseconds(100))
    }
    return try await condition()
}
