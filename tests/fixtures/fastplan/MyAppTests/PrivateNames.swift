import XCTest

// Private names belong to their file. Both names below stand in other files too, where they
// are private window helpers: "sharedWindow" in WindowValues.swift, "pinned" in
// PrivateWindows.swift. Here they are an integer and a function on integers, so the tests
// that use them are logic tests.
private let sharedWindow = 3

extension XCTestCase {
    fileprivate func pinned(_ count: Int) -> Int { count }
}

final class PrivateCountTests: XCTestCase {
    func testCount() { XCTAssertEqual(sharedWindow, 3) }
}

final class PrivatePinnedTests: XCTestCase {
    func testPinned() { XCTAssertEqual(pinned(2), 2) }
}
