import XCTest
@testable import AutomateCore

final class SessionMoveTests: XCTestCase {
    func testFolderNameMatchesClaudeCode() {
        XCTAssertEqual(SessionMove.folderName(for: "/Users/me/code/automate"), "-Users-me-code-automate")
        XCTAssertEqual(SessionMove.folderName(for: "/Users/me/Notes etc."), "-Users-me-Notes-etc-")
        XCTAssertEqual(SessionMove.folderName(for: "/Users/a/Library/Application Support/Automate/scratch"),
                       "-Users-a-Library-Application-Support-Automate-scratch")
        XCTAssertEqual(SessionMove.folderName(for: "/a/é_b"), "-a---b")
    }

    func testCopiesSessionAndItsFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sessionmove-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appendingPathComponent("-old-project")
        try FileManager.default.createDirectory(at: old.appendingPathComponent("abc/subagents"), withIntermediateDirectories: true)
        try Data("{\"a\":1}\n".utf8).write(to: old.appendingPathComponent("abc.jsonl"))
        try Data("x".utf8).write(to: old.appendingPathComponent("abc/subagents/s.jsonl"))

        let dest = try SessionMove.copy(sessionId: "abc", toWorkingDirectory: "/new/Pro ject", root: root)
        XCTAssertEqual(dest.path, root.appendingPathComponent("-new-Pro-ject/abc.jsonl").path)
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "{\"a\":1}\n")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("-new-Pro-ject/abc/subagents/s.jsonl").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.appendingPathComponent("abc.jsonl").path), "original kept")

        XCTAssertThrowsError(try SessionMove.copy(sessionId: "missing", toWorkingDirectory: "/x", root: root)) {
            XCTAssertEqual($0 as? SessionMove.Failure, .notFound)
        }
    }
}
