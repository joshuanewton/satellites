import Testing
@testable import MyApp

@Suite struct MathSuite {
    @Test func adds() {
        #expect(1 + 1 == 2)
    }
}
