import UIKit
import XCTest

// File-level variables that hold a window. A class that uses one is a hosted UI test.
private let sharedWindow = UIWindow()

private var keyWindow: UIWindow { UIWindow() }

nonisolated(unsafe) var w = UIWindow(frame: .zero)

let timeout = 5.0

// Follows the window lines above, and uses none of them.
final class TimeoutTests: XCTestCase {
    func testTimeout() { XCTAssertEqual(timeout, 5.0) }
}

final class LeakWindowTests: XCTestCase {
    func testShows() {
        sharedWindow.makeKeyAndVisible()
    }
}

final class ComputedWindowTests: XCTestCase {
    func testKey() { XCTAssertNotNil(keyWindow.rootViewController) }
}

final class ShortNameTests: XCTestCase {
    func testHidden() { w.isHidden = true }
}

// A local named like the file-level window "w".
final class WidthTests: XCTestCase {
    func testWidth() {
        let w = 320
        XCTAssertEqual(w, 320)
    }
}
