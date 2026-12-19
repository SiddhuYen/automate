import XCTest
@testable import AutomateCore

final class MailBoardTests: XCTestCase {
    var dir: URL!
    var file: URL { dir.appendingPathComponent("mail.json") }

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mail-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    let sample = """
    {
      "updated": "2026-12-05T00:00:00-08:00",
      "covered_since": "2026-12-01",
      "custom_threads": {"x/admin": "School admin"},
      "rules": [{"match": "a@b.c", "tag": "x/admin"}],
      "threads": [
        {"id": "m01", "acct": "school", "subject": "Wait", "with": "A", "last": "2026-12-03", "lastFrom": "me", "tag": "career/summer", "state": "waiting", "next": ""},
        {"id": "m02", "subject": "Reply me", "last": "2026-12-04", "lastFrom": "them", "tag": "career/summer/apps/northwind", "state": "reply", "next": "Answer", "link": "https://example.com/x"},
        {"id": "m03", "subject": "Form", "last": "2026-12-05", "tag": "x/admin", "state": "todo"},
        {"id": "m04", "subject": "Who?", "last": "2026-12-02", "tag": null, "state": "fyi"},
        {"id": "m05", "subject": "Odd", "last": "2026-12-01", "tag": "nope/here", "state": "fyi"},
        {"id": "m06", "subject": "Draft", "last": "2026-12-05", "tag": "career", "state": "draft"}
      ]
    }
    """

    let tracks = [Track(name: "Career", root: .goal("career", "Career", [
        .goal("summer", "Summer offer", [
            .goal("apps", "Offer from applications", [.task("northwind", "Submit Northwind")]),
        ]),
    ]))]

    func testParse() throws {
        let f = try MailBoard.parse(sample)
        XCTAssertEqual(f.threads.count, 6)
        XCTAssertEqual(f.coveredSince, "2026-12-01")
        XCTAssertEqual(f.title(forCustom: "x/admin"), "School admin")
        let m02 = f.threads[1]
        XCTAssertEqual(m02.state, .reply)
        XCTAssertEqual(m02.account, "")
        XCTAssertEqual(f.primaryAccount, "school")
        XCTAssertFalse(m02.lastFromMe)
        XCTAssertEqual(m02.link?.host, "example.com")
        XCTAssertNil(f.threads[3].tag)
        XCTAssertTrue(f.threads[0].lastFromMe)
    }

    func testNeedsYouOrder() throws {
        let f = try MailBoard.parse(sample)
        // reply, then todo and draft (to do ranks before draft), newest first within a state.
        XCTAssertEqual(f.needsYou.map(\.id), ["m02", "m03", "m06"])
    }

    func testSections() throws {
        let f = try MailBoard.parse(sample)
        let s = MailBoard.sections(f, tracks: tracks)
        XCTAssertEqual(s.map(\.id), ["career", "x", "?", ""])
        // Nodes in tree order: the track itself, then summer, then the task.
        XCTAssertEqual(s[0].groups.map(\.address), ["career", "career/summer", "career/summer/apps/northwind"])
        XCTAssertEqual(s[0].groups[0].title, "")
        XCTAssertEqual(s[0].groups[2].title, "Summer offer › Offer from applications › Submit Northwind")
        XCTAssertEqual(s[0].needsYouCount, 2)
        XCTAssertEqual(s[2].groups.map(\.address), ["nope/here"])
        XCTAssertEqual(s[3].groups[0].threads.map(\.id), ["m04"])
    }

    func testUpdateKeepsOtherKeys() throws {
        try sample.write(to: file, atomically: true, encoding: .utf8)
        let f = try MailBoard.update(file, id: "m04", .init(tag: .some("x/admin"), state: .todo))
        XCTAssertEqual(f.threads.first { $0.id == "m04" }?.tag, "x/admin")
        XCTAssertEqual(f.threads.first { $0.id == "m04" }?.state, .todo)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("\"rules\""))
        XCTAssertTrue(text.contains("\"match\": \"a@b.c\""))
        XCTAssertNotEqual(f.updated, "2026-12-05T00:00:00-08:00")

        let back = try MailBoard.update(file, id: "m04", .init(tag: .some(nil)))
        XCTAssertNil(back.threads.first { $0.id == "m04" }?.tag)
        XCTAssertEqual(back.threads.first { $0.id == "m04" }?.state, .todo)
    }

    func testUpdateMissing() throws {
        try sample.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try MailBoard.update(file, id: "m99", .init(state: .done))) {
            XCTAssertEqual($0 as? MailBoard.EditError, .notFound("m99"))
        }
    }

    func testBadJSON() {
        XCTAssertThrowsError(try MailBoard.parse("{ nope")) { XCTAssertTrue($0 is MailBoard.ParseError) }
    }

    func testTagTargets() {
        let t = MailBoard.tagTargets(tracks: tracks)
        XCTAssertEqual(t[0].nodes.map(\.address), ["career/summer", "career/summer/apps", "career/summer/apps/northwind"])
        XCTAssertEqual(t[0].nodes.map(\.depth), [0, 1, 2])
    }
}
