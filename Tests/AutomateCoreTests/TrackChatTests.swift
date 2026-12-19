import XCTest
@testable import AutomateCore

final class TrackChatTests: XCTestCase {
    var dir: URL!
    var file: URL { dir.appendingPathComponent("tracks/tracks.json") }
    var notes: URL { dir.appendingPathComponent("tracks/notes") }
    var changes: URL { dir.appendingPathComponent("track-changes") }

    static let sample = """
    {
      "version": 2,
      "updated": "2026-11-18T10:00:00-08:00",
      "tracks": [
        {
          "id": "cs",
          "kind": "goal",
          "title": "A in Data Structures",
          "rule": "all",
          "group": "school",
          "vision": "An A",
          "standing": "B+ so far",
          "goalDate": "2026-12-12",
          "children": [
            {
              "id": "psets",
              "kind": "goal",
              "title": "Problem sets",
              "rule": "all",
              "children": [
                {"id": "a7", "kind": "task", "title": "A7", "owner": "me", "due": "2026-11-25", "done": false},
                {"id": "ps9", "kind": "task", "title": "PS9", "owner": "me", "due": "2026-11-26", "done": false}
              ]
            },
            {
              "id": "extras",
              "kind": "goal",
              "title": "Extras",
              "rule": "any",
              "children": [
                {"id": "dirs", "kind": "task", "title": "Directories", "owner": "me", "done": false},
                {"id": "demo", "kind": "task", "title": "Demo", "owner": "me", "due": "2026-11-20", "done": false}
              ]
            }
          ]
        },
        {
          "id": "other",
          "kind": "goal",
          "title": "Other",
          "rule": "all",
          "group": "active",
          "vision": "v",
          "standing": "s",
          "children": [
            {"id": "x", "kind": "task", "title": "X", "owner": "me", "done": false},
            {"id": "y", "kind": "task", "title": "Y", "owner": "me", "done": false}
          ]
        }
      ]
    }

    """

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("trackchat-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Self.sample.write(to: file, atomically: true, encoding: .utf8)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func edit(_ json: String, track: String = "cs") -> TrackChat.Result {
        TrackChat.edit(json, trackId: track, threadId: UUID(), file: file, notesDir: notes, changesDir: changes)
    }

    func node(_ track: String, _ path: String...) -> TrackNode? { try? Tracks.load(file).tracks.node(at: NodeAddress(track: track, path: path)) }
    func ids(_ track: String, _ path: String...) -> [String] {
        ((try? Tracks.load(file).tracks.node(at: NodeAddress(track: track, path: path)))?.children ?? []).map(\.id)
    }
    func text() -> String { try! String(contentsOf: file, encoding: .utf8) }

    func testSetDueAppliesAndUndoRestores() throws {
        let before = text()
        let r = edit(#"{"op":"set","node":"demo","fields":{"due":"2026-11-27","plannedEvent":null}}"#)
        XCTAssertEqual(r.code, 0, r.output)
        XCTAssertEqual(node("cs", "extras", "demo")?.due, "2026-11-27")
        let c = try XCTUnwrap(r.change)
        XCTAssertFalse(c.structural)
        XCTAssertEqual(TrackChat.changeId(in: r.output), c.id)
        XCTAssertTrue(c.lines[0].contains("due 2026-11-27 (was 2026-11-20)"), c.lines[0])
        XCTAssertTrue(TrackChat.isCurrent(c, file: file, changesDir: changes))
        // The other track and the rest of the file are untouched.
        let was = try OrderedJSON.parse(before), now = try OrderedJSON.parse(text())
        XCTAssertEqual(was["tracks"]?.array?[1], now["tracks"]?.array?[1])
        XCTAssertEqual(was["version"], now["version"])
        XCTAssertNotEqual(was["updated"], now["updated"])
        let (undone, later) = try TrackChat.undo(c.shortId, file: file, changesDir: changes, by: "you")
        XCTAssertEqual(undone.status, .undone)
        XCTAssertTrue(later.isEmpty)
        XCTAssertEqual(node("cs", "extras", "demo")?.due, "2026-11-20")
        XCTAssertEqual(TrackChat.changes(in: changes).first?.status, .undone)
        XCTAssertThrowsError(try TrackChat.undo(c.shortId, file: file, changesDir: changes, by: "you"))
        // Full-file backstop written.
        XCTAssertTrue(FileManager.default.fileExists(atPath: changes.appendingPathComponent("files/\(c.id.uuidString).json").path))
    }

    func testLintErrorRollsBack() throws {
        let before = text()
        let r = edit(#"[{"op":"drop","node":"dirs"},{"op":"set","node":"demo","fields":{"due":"next tuesday"}}]"#)
        XCTAssertEqual(r.code, 1)
        XCTAssertTrue(r.output.hasPrefix("ROLLED BACK"), r.output)
        XCTAssertTrue(r.output.contains("can't read due"), r.output)
        XCTAssertEqual(text(), before, "nothing written")
        XCTAssertEqual(r.change?.status, .rolledBack)
        XCTAssertEqual(TrackChat.changes(in: changes).count, 1)
        XCTAssertTrue(r.change?.structural == true)
    }

    func testDeletingAGoalWithOpenTasksNeedsConfirmation() {
        let r = edit(#"{"op":"delete","node":"extras"}"#)
        XCTAssertEqual(r.code, 1)
        XCTAssertTrue(r.output.contains("Ask the user first"), r.output)
        XCTAssertEqual(ids("cs"), ["psets", "extras"])
        let ok = edit(#"{"op":"delete","node":"extras","confirmed":true}"#)
        XCTAssertEqual(ok.code, 0, ok.output)
        XCTAssertEqual(ids("cs"), ["psets"])
        XCTAssertEqual(ok.change?.structural, true)
        // A task goes without asking.
        XCTAssertEqual(edit(#"{"op":"delete","node":"a7"}"#).code, 0)
    }

    func testReorderAndMove() throws {
        let r = edit(#"[{"op":"move","node":"ps9","before":"a7"},{"op":"set","node":"a7","fields":{"after":["psets/ps9"]}}]"#)
        XCTAssertEqual(r.code, 0, r.output)
        XCTAssertEqual(ids("cs", "psets"), ["ps9", "a7"])
        XCTAssertEqual(node("cs", "psets", "a7")?.after, ["psets/ps9"])
        XCTAssertEqual(r.change?.lines.first, "Moved “PS9” before “A7”")
        XCTAssertNil(r.change?.moves)

        // To another goal: the address changes; notes follow.
        _ = try NodeNotes.append(kind: .fact, body: "demo notes", at: NodeAddress("cs/extras/demo")!, in: notes)
        let m = edit(#"{"op":"move","node":"demo","parent":"psets","index":0}"#)
        XCTAssertEqual(m.code, 0, m.output)
        XCTAssertEqual(ids("cs", "psets"), ["demo", "ps9", "a7"])
        XCTAssertEqual(m.change?.moves, [TrackChange.Move(from: "cs/extras/demo", to: "cs/psets/demo")])
        XCTAssertFalse(NodeNotes.entries(at: NodeAddress("cs/psets/demo")!, in: notes).isEmpty)
        // Undoing the first change also undoes the later one and moves the notes back.
        let first = try XCTUnwrap(r.change)
        XCTAssertFalse(TrackChat.isCurrent(first, file: file, changesDir: changes))
        let (_, later) = try TrackChat.undo(first.id.uuidString, file: file, changesDir: changes, by: "you")
        XCTAssertEqual(later.map(\.id), [m.change!.id])
        XCTAssertEqual(ids("cs", "psets"), ["a7", "ps9"])
        XCTAssertEqual(ids("cs", "extras"), ["dirs", "demo"])
        XCTAssertFalse(NodeNotes.entries(at: NodeAddress("cs/extras/demo")!, in: notes).isEmpty)
    }

    func testDanglingAfterRollsBack() {
        _ = edit(#"{"op":"set","node":"a7","fields":{"after":["extras/demo"]}}"#)
        let r = edit(#"{"op":"delete","node":"demo"}"#)
        XCTAssertEqual(r.code, 1, r.output)
        XCTAssertTrue(r.output.contains("points at a node this change removed"), r.output)
        XCTAssertNotNil(node("cs", "extras", "demo"))
    }

    func testAddWithDefaultsAndPosition() {
        let r = edit(#"{"op":"add","parent":"psets","node":{"title":"PS10","due":"2026-12-03"},"after":"a7"}"#)
        XCTAssertEqual(r.code, 0, r.output)
        XCTAssertEqual(ids("cs", "psets"), ["a7", "ps10", "ps9"])
        let n = node("cs", "psets", "ps10")
        XCTAssertEqual(n?.owner, "me")
        XCTAssertEqual(n?.kind, .task)
        XCTAssertTrue(text().contains(#""id": "ps10","#))
        XCTAssertEqual(edit(#"{"op":"add","parent":"psets","node":{"id":"a7","title":"Again"}}"#).code, 1)
        XCTAssertEqual(edit(#"{"op":"add","parent":"a7","node":{"title":"Under a task"}}"#).code, 1)
        // A claude task without a prompt is a lint error → rolled back.
        XCTAssertTrue(edit(#"{"op":"add","parent":"","node":{"title":"Ask Claude","owner":"claude"}}"#).output.hasPrefix("ROLLED BACK"))
    }

    func testDoneOnlyOnTasksAndOnlyItsOwnTrack() {
        XCTAssertEqual(edit(#"{"op":"done","node":"a7"}"#).code, 0)
        XCTAssertEqual(node("cs", "psets", "a7")?.done, true)
        let g = edit(#"{"op":"done","node":"psets"}"#)
        XCTAssertEqual(g.code, 1)
        XCTAssertTrue(g.output.contains("goal"))
        XCTAssertEqual(edit(#"{"op":"set","node":"psets","fields":{"done":true}}"#).code, 1)
        // Another track's node isn't reachable from this chat.
        XCTAssertEqual(edit(#"{"op":"drop","node":"other/x"}"#).code, 1)
        XCTAssertEqual(edit(#"{"op":"set","node":"x","fields":{"due":"2026-11-30"}}"#).code, 1)
        XCTAssertNil(node("other", "x")?.due)
        XCTAssertEqual(edit(#"{"op":"set","node":"psets","fields":{"children":[]}}"#).code, 1)
    }

    func testFullAddressAndNotes() {
        let r = edit(#"[{"op":"drop","node":"cs/extras/dirs"},{"op":"note","node":"extras","kind":"decision","text":"Skipping directories."}]"#)
        XCTAssertEqual(r.code, 0, r.output)
        XCTAssertEqual(node("cs", "extras", "dirs")?.status, .dropped)
        XCTAssertEqual(r.change?.structural, true)
        let e = NodeNotes.entries(at: NodeAddress("cs/extras")!, in: notes)
        XCTAssertEqual(e.last?.kind, "decision")
        XCTAssertTrue(e.last?.body.contains("Skipping directories.") == true)
        // Notes only: nothing to undo, no change record.
        let n = edit(#"{"op":"note","node":"a7","text":"started"}"#)
        XCTAssertEqual(n.code, 0)
        XCTAssertNil(n.change)
    }

    func testUndoOpFromTheChat() throws {
        let r = edit(#"{"op":"drop","node":"dirs"}"#)
        let id = try XCTUnwrap(r.change).shortId
        let u = edit(#"{"op":"undo","change":"\#(id)"}"#)
        XCTAssertEqual(u.code, 0, u.output)
        XCTAssertEqual(node("cs", "extras", "dirs")?.status, .open)
        XCTAssertEqual(TrackChat.changes(in: changes).first?.undoneBy, "the chat")
    }

    func testCommandLineScopesToTheThreadsTrack() throws {
        let store = Store(root: dir)
        var t = ChatThread(title: "Chat", projectId: nil, model: "haiku", effort: "low", permissionMode: .auto)
        t.isCoordinator = true
        t.trackNode = "cs/extras"
        store.save(t)
        let ok = TrackChat.commandLine(["Automate", "--track-edit", t.id.uuidString], store: store,
                                       stdin: { #"{"op":"set","node":"demo","fields":{"due":"2026-11-28"}}"# })
        XCTAssertEqual(ok?.code, 0, ok?.output ?? "")
        XCTAssertEqual(node("cs", "extras", "demo")?.due, "2026-11-28")
        XCTAssertEqual(TrackChat.changes(in: store.trackChangesDir).first?.threadId, t.id)
        var u = t
        u.id = UUID()
        u.trackNode = nil
        store.save(u)
        XCTAssertEqual(TrackChat.commandLine(["A", "--track-edit", u.id.uuidString, "{}"], store: store, stdin: { nil })?.code, 1)
        XCTAssertEqual(TrackChat.commandLine(["A", "--track-edit", "nope"], store: store, stdin: { nil })?.code, 2)
        XCTAssertNil(TrackChat.commandLine(["A", "--lint-track", "x"], store: store, stdin: { nil }))
    }

    func testSystemPrompt() throws {
        let track = try XCTUnwrap(Tracks.load(file).tracks.first)
        let id = UUID()
        var c = TrackChat.Context(track: track, path: ["psets"], threadId: id, app: "/A/Automate", notesDir: notes, project: "datastructures")
        c.changes = [TrackChange(id: UUID(), threadId: id, trackId: "cs", date: Date(), lines: ["Dropped “Directories”"],
                                 structural: true, status: .undone, undoneBy: "you")]
        let p = TrackChat.systemPrompt(c)
        XCTAssertTrue(p.contains("'/A/Automate' --track-edit \(id.uuidString)"))
        XCTAssertTrue(p.contains("psets/ps9 · [ ] PS9 · me · due 2026-11-26"), p)
        XCTAssertTrue(p.contains("UNDONE by you"))
        XCTAssertTrue(p.contains("\"datastructures\""))
        XCTAssertTrue(p.contains("suggest mode"))
        XCTAssertFalse(p.contains("other ·"))
    }
}
