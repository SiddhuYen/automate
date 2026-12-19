import XCTest
@testable import AutomateCore

final class ThreadSearchTests: XCTestCase {
    func testEmptyQueryMatchesEverything() {
        XCTAssertTrue(ThreadSearch.matches("  ", ["anything"]))
    }

    func testEveryWordMustAppearInSomeField() {
        let fields = ["Fix login crash", "garden", "App › Crashes › Triage"]
        XCTAssertTrue(ThreadSearch.matches("login GARDEN", fields))
        XCTAssertTrue(ThreadSearch.matches("triage crash", fields))
        XCTAssertFalse(ThreadSearch.matches("login spanish", fields))
    }

    func testAccentInsensitive() {
        XCTAssertTrue(ThreadSearch.matches("espanol", ["Español cuaderno"]))
    }
}
