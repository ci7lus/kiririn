import XCTest

final class KiririnUITests: XCTestCase {
    @MainActor
    func testLaunchShowsMainWindow() {
        let app = XCUIApplication()
        app.launchEnvironment["KIRIRIN_TEST_MODE"] = "1"
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
    }
}
