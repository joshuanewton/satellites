import UIKit
import XCTest

// A private member of an extension that puts a view in a window: a window helper, in this
// file only. PrivateNames.swift has a private member of the same name that is none.
extension XCTestCase {
    fileprivate func pinned(_ view: UIView) { UIWindow().addSubview(view) }
}

final class PinnedScreenTests: XCTestCase {
    func testPinned() { pinned(UIView()) }
}
