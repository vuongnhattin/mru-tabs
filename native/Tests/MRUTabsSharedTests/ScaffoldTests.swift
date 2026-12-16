import XCTest
@testable import MRUTabsShared

final class MRUTabsSharedScaffoldTests: XCTestCase {
    func testConstants() {
        XCTAssertEqual(MRUTabsConstants.protocolVersion, 1)
    }
}
