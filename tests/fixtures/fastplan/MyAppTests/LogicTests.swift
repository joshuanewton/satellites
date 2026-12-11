import XCTest
@testable import MyApp

final class PriceMathTests: XCTestCase {
    func testRounding() {
        XCTAssertEqual(1 + 1, 2) // a comment that names UIWindow is ignored
    }
}

final @MainActor class ModifierFirstTests: XCTestCase {
    func testA() { XCTAssertTrue(true) }
}

package class PackageTests: XCTestCase {
    func testB() { let s = "UIWindow in a string is ignored"; XCTAssertFalse(s.isEmpty) }
}

final class GoldenMasterTests: XCTestCase {
    func testOutput() { XCTAssertTrue(true) }
}

class HostedTestCase: XCTestCase {
    var window: UIWindow?
}

final class ProfileScreenTests: HostedTestCase {
    func testShows() { XCTAssertNil(window) }
}

final class LayoutMathTests: XCTestCase {
    func testWidth() {
        let window = 320 // the window helper in UITests.swift has a local of this name
        XCTAssertEqual(window, 320)
    }
}
