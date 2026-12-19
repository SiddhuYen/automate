import XCTest
@testable import AutomateCore

final class SessionEngineTests: XCTestCase {
    func testEngineFollowsModel() {
        XCTAssertEqual(SessionEngine.of(model: "agy:gemini-4-neon"), .agy)
        XCTAssertEqual(SessionEngine.of(model: "opus"), .claude)
        XCTAssertEqual(SessionEngine.of(model: "local:qwen3.5-9b-abliterated-32k"), .claude)
        XCTAssertEqual(SessionEngine.of(model: nil), .claude)
    }

    func testOwnerFromSavedThenFiles() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("engine-\(UUID().uuidString)")
        let claude = tmp.appendingPathComponent("claude"), agy = tmp.appendingPathComponent("agy")
        let proj = claude.appendingPathComponent("-Users-x-proj")
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: agy, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data().write(to: proj.appendingPathComponent("c-1.jsonl"))
        try Data().write(to: agy.appendingPathComponent("a-1.db"))

        XCTAssertEqual(SessionEngine.owner(of: "c-1", saved: nil, claudeRoot: claude, agyRoot: agy), .claude)
        XCTAssertEqual(SessionEngine.owner(of: "a-1", saved: nil, claudeRoot: claude, agyRoot: agy), .agy)
        XCTAssertNil(SessionEngine.owner(of: "zzz", saved: nil, claudeRoot: claude, agyRoot: agy))
        XCTAssertEqual(SessionEngine.owner(of: "c-1", saved: .agy, claudeRoot: claude, agyRoot: agy), .agy)
    }

    func testHandoffCarriesConversationNotTools() {
        let items = [
            TranscriptItem(kind: .user, text: "what is a bio foundation model"),
            TranscriptItem(kind: .toolUse, text: "ls"),
            TranscriptItem(kind: .assistant, text: "Nobody has one yet."),
        ]
        let h = SessionEngine.handoff(items: items, from: .claude, to: .agy)
        XCTAssertTrue(h.hasPrefix("<earlier-conversation>"))
        XCTAssertTrue(h.contains("what is a bio foundation model"))
        XCTAssertTrue(h.contains("Nobody has one yet."))
        XCTAssertFalse(h.contains("🔧"))
        XCTAssertTrue(h.hasSuffix("</earlier-conversation>\n\n"))

        let long = [TranscriptItem(kind: .assistant, text: String(repeating: "x", count: 50_000) + "TAIL")]
        let cut = SessionEngine.handoff(items: long, from: .agy, to: .claude, limit: 1_000)
        XCTAssertLessThan(cut.count, 1_500)
        XCTAssertTrue(cut.contains("TAIL"))
    }
}
