import XCTest
@testable import TMacs

final class AppTests: XCTestCase {
    func testAppBundleLoads() {
        XCTAssertNotNil(Bundle(for: AppTests.self))
    }
}
