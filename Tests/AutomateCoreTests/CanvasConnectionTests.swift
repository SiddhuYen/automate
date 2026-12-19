import XCTest
@testable import AutomateCore

final class CanvasConnectionTests: XCTestCase {
    func testNormalizedSite() {
        XCTAssertEqual(CanvasConnection.normalizedSite("canvas.example.edu"), "https://canvas.example.edu")
        XCTAssertEqual(CanvasConnection.normalizedSite(" https://canvas.example.edu/courses/12/ "), "https://canvas.example.edu")
        XCTAssertEqual(CanvasConnection.normalizedSite("https://school.instructure.com/api/v1/"), "https://school.instructure.com")
        XCTAssertNil(CanvasConnection.normalizedSite(""))
        XCTAssertNil(CanvasConnection.normalizedSite("canvas"))
        XCTAssertNil(CanvasConnection.normalizedSite("ftp://canvas.school.edu"))
    }

    func testSiteFromHelper() {
        let script = #"code=$(curl -sS -H "Authorization: Bearer $(<"$TOKEN_FILE")" "https://canvas.example.edu$p")"#
        XCTAssertEqual(CanvasConnection.siteFromHelper(script), "https://canvas.example.edu")
        XCTAssertNil(CanvasConnection.siteFromHelper("echo hi"))
    }

    func testTokenFileIsOwnerOnlyAndReplaced() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("canvas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("sub/canvas-token")
        XCTAssertNil(CanvasConnection.tokenSaved(file))
        try CanvasConnection.saveToken("  first-token-long \n", file: file)
        XCTAssertEqual(CanvasConnection.readToken(file), "first-token-long")
        let perms = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600)
        try CanvasConnection.saveToken("2nd", file: file)
        XCTAssertEqual(CanvasConnection.readToken(file), "2nd")
        XCTAssertNotNil(CanvasConnection.tokenSaved(file))
        try CanvasConnection.saveToken("", file: file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testGetExitCodesMatchHelper() {
        var sent: URLRequest?
        let ok = CanvasConnection.get(site: "https://c.school.edu", path: "/api/v1/users/self", token: "tok") { r in
            sent = r; return (200, Data(#"{"name":"Pat"}"#.utf8))
        }
        XCTAssertEqual(ok.0, 0)
        XCTAssertEqual(sent?.url?.absoluteString, "https://c.school.edu/api/v1/users/self")
        XCTAssertEqual(sent?.httpMethod, "GET")
        XCTAssertEqual(sent?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(CanvasConnection.testSummary(status: ok.0, body: ok.1), "Works: signed in as Pat.")

        XCTAssertEqual(CanvasConnection.get(site: "https://c.school.edu", path: "/api/v1/x", token: "t") { _ in (401, Data()) }.0, 3)
        XCTAssertEqual(CanvasConnection.get(site: "https://c.school.edu", path: "/api/v1/x", token: "") { _ in (200, Data()) }.0, 2)
        XCTAssertEqual(CanvasConnection.get(site: "https://c.school.edu", path: "/courses", token: "t") { _ in (200, Data()) }.0, 1)
        XCTAssertEqual(CanvasConnection.get(site: "https://c.school.edu", path: "/api/v1/x", token: "t") { _ in nil }.0, 4)
    }

    func testEvidenceUsesSettingsCanvasBeforeHelper() {
        let json = #"[{"id": 5, "name": "Essay", "submission": {"workflow_state": "submitted", "submitted_at": "2026-11-01T10:00:00Z"}}]"#
        let io = EvidenceIO(run: { _, _ in XCTFail("helper should not run"); return (1, "") }, fetch: { _ in nil },
                            glob: { _ in [] }, canvasHelper: "/x/canvas.sh", gh: nil,
                            canvasGet: { path in
                                XCTAssertTrue(path.hasPrefix("/api/v1/courses/42/assignments"))
                                return (0, json)
                            })
        guard case .success(let list) = Evidence.canvasAssignments(course: 42, io: io) else { return XCTFail() }
        XCTAssertEqual(list.map(\.id), [5])

        let expired = EvidenceIO(run: { _, _ in (0, "") }, fetch: { _ in nil }, glob: { _ in [] }, canvasHelper: nil, gh: nil,
                                 canvasGet: { _ in (3, "") })
        guard case .failure(let e) = Evidence.canvasAssignments(course: 42, io: expired) else { return XCTFail() }
        XCTAssertTrue(e.message.contains("expired"))

        let none = EvidenceIO(run: { _, _ in (0, "") }, fetch: { _ in nil }, glob: { _ in [] }, canvasHelper: nil, gh: nil)
        guard case .failure(let n) = Evidence.canvasAssignments(course: 42, io: none) else { return XCTFail() }
        XCTAssertTrue(n.message.contains("Settings"))
    }

    func testThreadAPIEntryIsReadOnlyCanvas() {
        let a = CanvasConnection.api(site: "https://c.school.edu")
        XCTAssertEqual(a.keyVariable, "AUTOMATE_API_CANVAS_KEY")
        let env = APIConnections.environment([a], keys: [a.id: "tok"])
        XCTAssertEqual(env["AUTOMATE_API_CANVAS_URL"], "https://c.school.edu/api/v1")
        XCTAssertEqual(env["AUTOMATE_API_CANVAS_KEY"], "tok")
        XCTAssertTrue(APIConnections.systemPrompt([a], keys: [a.id: "tok"])!.contains("READ ONLY"))
    }
}
