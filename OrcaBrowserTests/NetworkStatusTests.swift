import XCTest
@testable import OrcaBrowser

final class NetworkStatusTests: XCTestCase {
    func testSpeedTestPhrasesMatch() {
        for phrase in ["speed test", "Speedtest", "  wifi speed ", "internet speed check", "Wi‑Fi test",
                       "check wifi", "my internet speed", "net speed", "run speed test"] {
            XCTAssertTrue(SpeedTest.matches(phrase), phrase)
        }
    }

    func testOtherSearchesDoNotMatch() {
        for phrase in ["", "speed", "wifi", "speed of light", "test", "need for speed",
                       "wifi password", "speed test results from last year"] {
            XCTAssertFalse(SpeedTest.matches(phrase), phrase)
        }
    }

    func testConnectionProblemsAreToldApartFromSiteProblems() {
        XCTAssertTrue(URLError.Code.notConnectedToInternet.isConnectionProblem)
        XCTAssertTrue(URLError.Code.timedOut.isConnectionProblem)
        XCTAssertTrue(URLError.Code.networkConnectionLost.isConnectionProblem)
        XCTAssertFalse(URLError.Code.badURL.isConnectionProblem)
        XCTAssertFalse(URLError.Code.fileDoesNotExist.isConnectionProblem)
        XCTAssertFalse(URLError.Code.cancelled.isConnectionProblem)
    }
}
