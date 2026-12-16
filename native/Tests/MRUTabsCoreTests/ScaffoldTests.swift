import XCTest
@testable import MRUTabsCore

final class MRUTabsCoreScaffoldTests: XCTestCase {
    func testIndexModulo() {
        XCTAssertEqual(MRUIndex.resolve(presses: 1, count: 3), 1)
        XCTAssertEqual(MRUIndex.resolve(presses: -1, count: 3), 2)
        XCTAssertNil(MRUIndex.resolve(presses: 0, count: 0))
    }
}
