import XCTest

// Logic tests. The name "host" here is a local, a member of another value, an argument
// label, a parameter and a closure parameter: none of them is the window helper host(_:)
// of UITests.swift. Only SelfHostTests calls that helper.
final class URLTests: XCTestCase {
    func testHost() {
        let url = URL(string: "https://example.com/a")!
        let host = url.host
        XCTAssertEqual(host, "example.com")
    }
}

final class URLMemberTests: XCTestCase {
    func testMember() {
        var parts = URLComponents()
        parts.host = "example.com"
        XCTAssertEqual(parts.url?.host, "example.com")
        XCTAssertEqual(parts.url?.host(percentEncoded: false), "example.com")
        XCTAssertNotNil(makeURL(host: "example.com"))
    }

    private func makeURL(host: String) -> URL? {
        URL(string: "https://\(host)")
    }
}

final class ClosureHostTests: XCTestCase {
    func testNames() {
        let names = ["a", "b"].map { host in host.uppercased() }
        XCTAssertEqual(names, ["A", "B"])
    }
}

final class SelfHostTests: XCTestCase {
    func testShown() {
        self.host(UIView())
    }
}
