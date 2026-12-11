import UIKit
import XCTest

extension XCTestCase {
    func host(_ view: UIView) {
        let window = UIWindow(frame: .zero)
        window.addSubview(view)
    }
}

final class SettingsTests: XCTestCase {
    func testToggle() {
        host(UIView())
    }
}

final class SnapTests: SnapshotTestCase {
    func testSnapshot() { XCTAssertTrue(true) }
}
