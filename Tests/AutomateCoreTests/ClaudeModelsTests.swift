import XCTest
@testable import AutomateCore

final class ClaudeModelsTests: XCTestCase {
    func testLabels() {
        XCTAssertEqual(ClaudeModels.label(for: "fable"), "Fable")
        XCTAssertEqual(ClaudeModels.label(for: "claude-fable-5-1"), "Fable 5.1")
        XCTAssertEqual(ClaudeModels.label(for: "claude-opus-5"), "Opus 5")
        // Versions not in the list yet still read nicely.
        XCTAssertEqual(ClaudeModels.label(for: "claude-fable-5-3"), "Fable 5.3")
        XCTAssertEqual(ClaudeModels.label(for: "claude-opus-4-20250514"), "claude-opus-4-20250514")
        XCTAssertEqual(ClaudeModels.label(for: "opusplan"), "Opusplan")
    }

    func testIdsAreUniqueAndAliasesFirst() {
        XCTAssertEqual(Set(ClaudeModels.ids).count, ClaudeModels.ids.count)
        XCTAssertEqual(Array(ClaudeModels.ids.prefix(4)), ["opus", "sonnet", "haiku", "fable"])
        XCTAssertTrue(ClaudeModels.versions.allSatisfy { $0.id.hasPrefix("claude-") })
    }
}
