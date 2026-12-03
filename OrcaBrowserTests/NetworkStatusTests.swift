import XCTest
@testable import OrcaBrowser

final class NetworkStatusTests: XCTestCase {
    func testSpeedTestPhrasesMatch() {
        for phrase in ["speed test", "Speedtest", "  wifi speed ", "internet speed check", "Wi‑Fi test",
                       "check wifi", "wifi", "WiFi", "Wi‑Fi", "my internet speed", "net speed", "run speed test"] {
            XCTAssertTrue(SpeedTest.matches(phrase), phrase)
        }
    }

    func testOtherSearchesDoNotMatch() {
        for phrase in ["", "speed", "internet", "speed of light", "test", "need for speed",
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

    func testOnlyApplesSuccessPageCountsAsOnline() {
        let apple = "<HTML><HEAD><TITLE>Success</TITLE></HEAD><BODY>Success</BODY></HTML>\n"
        XCTAssertTrue(NetworkStatus.isAppleSuccessPage(Data(apple.utf8)))
        let portal = "<html><body>Success! You're connected. Sign in to continue.</body></html>"
        XCTAssertFalse(NetworkStatus.isAppleSuccessPage(Data(portal.utf8)))
    }
}
