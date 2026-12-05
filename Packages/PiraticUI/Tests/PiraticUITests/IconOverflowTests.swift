import XCTest
@testable import PiraticUI

final class IconOverflowTests: XCTestCase {
  func testNeverFoldsASingleIcon() {
    XCTAssertEqual(IconOverflow.shownCount(total: 3, limit: 4), 3)
    XCTAssertEqual(IconOverflow.shownCount(total: 4, limit: 4), 4)
    XCTAssertEqual(IconOverflow.shownCount(total: 5, limit: 4), 5)
  }

  func testFoldsTwoOrMore() {
    XCTAssertEqual(IconOverflow.shownCount(total: 6, limit: 4), 4)
    XCTAssertEqual(IconOverflow.shownCount(total: 9, limit: 4), 4)
  }
}
