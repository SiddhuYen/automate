import XCTest
@testable import AutomateCore

final class TrackNodesTests: XCTestCase {
    var dir: URL!
    var notes: URL { dir.appendingPathComponent("notes") }
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    lazy var now = cal.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 9))!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("nodes-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    let track = Track(name: "Career", vision: "A locked-in early career", goalDate: "2026-12-18", standing: "40 apps out",
                      root: .goal("career", "A locked-in early career", [
                        .goal("summer", "Summer offer", rule: .any, [
                            .goal("apps", "Offer from applications", [
                                .task("batch-1", "Submit batch 1", done: true),
                                .task("northwind", "Submit Northwind", due: "2026-11-18T21:00"),
                                .task("research", "Research Globex", owner: "claude", prompt: "Research Globex.")]),
                            .task("referral", "Get a referral offer")]),
                        .task("resume", "Resume final", done: true)]))

    func testAddress() {
        let a = NodeAddress("career/summer/apps/northwind")!
        XCTAssertEqual(a.track, "career")
        XCTAssertEqual(a.path, ["summer", "apps", "northwind"])
        XCTAssertEqual(a.description, "career/summer/apps/northwind")
        XCTAssertEqual(NodeAddress(" `career` › summer / ")?.description, "career/summer")
        XCTAssertNil(NodeAddress(" / "))
        XCTAssertEqual(a.parent?.description, "career/summer/apps")
        XCTAssertEqual(a.chain.map(\.description), ["career", "career/summer", "career/summer/apps", "career/summer/apps/northwind"])
        XCTAssertTrue(NodeAddress("career/summer")!.contains(a))
        XCTAssertTrue(a.contains(a))
        XCTAssertFalse(a.contains(NodeAddress("career/summer")!))
        XCTAssertFalse(NodeAddress("car")!.contains(a))
        XCTAssertEqual(track.node(at: a)?.title, "Submit Northwind")
        XCTAssertEqual([track].node(at: NodeAddress("career/resume")!)?.title, "Resume final")
        XCTAssertNil([track].node(at: NodeAddress("jobs/resume")!))
    }

    func testNotesFilesAppendAndParse() throws {
        let a = NodeAddress("career/summer/apps")!
        XCTAssertEqual(NodeNotes.file(for: a, in: notes).path, notes.path + "/career/summer/apps.md")
        XCTAssertEqual(NodeNotes.file(for: NodeAddress("career")!, in: notes).path, notes.path + "/career/_track.md")
        XCTAssertEqual(NodeNotes.size(at: a, in: notes), 0)
        try NodeNotes.append(kind: .fact, source: "inbox", body: "Globex closes 11/25", at: a, in: notes, title: "Offer from applications",
                             date: now)
        try NodeNotes.append(kind: .handoff, source: "thread \"Apps\"", body: "- Done: sent 3\n- Next: Globex", at: a, in: notes,
                             date: now.addingTimeInterval(60))
        let text = try String(contentsOf: NodeNotes.file(for: a, in: notes), encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("# Notes: Offer from applications (career/summer/apps)\n\n## 2026-11-17 09:00 · fact · inbox\nGlobex closes 11/25\n\n## 2026-11-17 09:01 · handoff"))
        let entries = NodeNotes.entries(at: a, in: notes)
        XCTAssertEqual(entries.map(\.kind), ["fact", "handoff"])
        XCTAssertEqual(entries[1].source, "thread \"Apps\"")
        XCTAssertEqual(entries[1].body, "- Done: sent 3\n- Next: Globex")
        XCTAssertEqual(entries[0].date, now)
        XCTAssertGreaterThan(NodeNotes.size(at: a, in: notes), 0)
        // Appending never rewrites: the old text is still the prefix.
        try NodeNotes.append(kind: .note, body: "x", at: a, in: notes)
        XCTAssertTrue(try String(contentsOf: NodeNotes.file(for: a, in: notes), encoding: .utf8).hasPrefix(text))
    }

    func testBranchHandoffsAndBrief() throws {
        try NodeNotes.append(kind: .handoff, source: "thread A", body: "- Done: track-level plan", at: NodeAddress("career")!, in: notes,
                             date: now.addingTimeInterval(-300))
        try NodeNotes.append(kind: .handoff, source: "thread B", body: "- Done: drafted Northwind answers",
                             at: NodeAddress("career/summer/apps/northwind")!, in: notes, date: now.addingTimeInterval(-200))
        try NodeNotes.append(kind: .handoff, source: "thread C", body: "- Done: other branch", at: NodeAddress("career/resume")!,
                             in: notes, date: now.addingTimeInterval(-100))
        try NodeNotes.append(kind: .fact, source: "inbox", body: "Recruiter is Dana", at: NodeAddress("career/summer/apps")!,
                             in: notes, date: now)
        let apps = NodeAddress("career/summer/apps")!
        let handoffs = NodeNotes.branchHandoffs(for: apps, in: notes)
        XCTAssertEqual(handoffs.map(\.source), ["thread A", "thread B"], "above and below it, not other branches")
        XCTAssertEqual(handoffs[1].address?.description, "career/summer/apps/northwind")

        let brief = TrackContext.brief(track: track, address: apps, notesDir: notes, now: now, calendar: cal)
        XCTAssertTrue(brief.contains("Track Career: A locked-in early career (by 2026-12-18)"), brief)
        XCTAssertTrue(brief.contains("→ Summer offer [needs any 1 of 2"), brief)
        XCTAssertTrue(brief.contains("→ Offer from applications [needs all 3, 33% done]"), brief)
        XCTAssertTrue(brief.contains("Its parts:\n- [x] Submit batch 1\n- [ ] Submit Northwind due 2026-11-18T21:00\n- [ ] Research Globex (claude)"), brief)
        XCTAssertTrue(brief.contains("Notes on it:") && brief.contains("Recruiter is Dana"))
        XCTAssertTrue(brief.contains("Earlier threads on this branch left:") && brief.contains("drafted Northwind answers"))
        XCTAssertFalse(brief.contains("other branch"))

        // A task: its siblings.
        let task = TrackContext.brief(track: track, address: NodeAddress("career/summer/apps/northwind")!, notesDir: notes, now: now, calendar: cal)
        XCTAssertTrue(task.contains("Next to it under \"Offer from applications\":\n- [x] Submit batch 1\n- [ ] Research Globex (claude)"), task)
        let sibling = TrackContext.brief(track: track, address: NodeAddress("career/summer/apps/research")!, notesDir: notes, now: now, calendar: cal)
        XCTAssertTrue(sibling.contains("drafted Northwind answers"), "a sibling task's handoff is on the same branch")
        XCTAssertEqual(TrackContext.brief(track: track, address: NodeAddress("career/nope")!, notesDir: notes), "")
    }

    func testNodePromptAndHandoffFallback() {
        let a = NodeAddress("career/summer")!
        let p = TrackContext.nodePrompt(address: a, title: "Summer offer", notesFile: URL(fileURLWithPath: "/n/career/summer.md"))
        XCTAssertTrue(p.contains("`career/summer`") && p.contains("/n/career/summer.md") && p.contains("- Done:") && p.contains("handoff"))
        XCTAssertTrue(TrackContext.nodePrompt(address: a, title: "x", notesFile: URL(fileURLWithPath: "/n"), isLoop: true)
            .contains("This loop serves"))

        let items = [TranscriptItem(kind: .toolUse, text: "/repo/a.swift", toolName: "Edit", toolUseId: "1"),
                     TranscriptItem(kind: .toolUse, text: "ls", toolName: "Bash", toolUseId: "2"),
                     TranscriptItem(kind: .toolUse, text: "/repo/b.md", toolName: "Write", toolUseId: "3"),
                     TranscriptItem(kind: .toolUse, text: "/repo/a.swift", toolName: "Edit", toolUseId: "4")]
        XCTAssertEqual(NodeHandoff.filesTouched(items), ["/repo/a.swift", "/repo/b.md"])
        let h = NodeHandoff.fallback(answer: "Fixed it.\nAll good.", files: ["/repo/a.swift"], failed: false)
        XCTAssertEqual(h, "- Done: Fixed it. All good.\n- Files: /repo/a.swift\n- Next: (not stated; written by Automate from the thread's answer)")
        XCTAssertTrue(NodeHandoff.fallback(answer: String(repeating: "x", count: 900), files: [], failed: true).contains("(the turn failed)"))
    }

    func testStaleThreads() {
        var idle = ChatThread(title: "Northwind", projectId: nil, model: "opus", effort: "high", permissionMode: .auto)
        idle.trackNode = "career/summer/apps/northwind"
        idle.updatedAt = now.addingTimeInterval(-4 * 86400)
        var fresh = idle; fresh.id = UUID(); fresh.updatedAt = now.addingTimeInterval(-86400)
        var doneTask = idle; doneTask.id = UUID(); doneTask.trackNode = "career/resume"
        var goal = idle; goal.id = UUID(); goal.trackNode = "career/summer"
        var unfiled = idle; unfiled.id = UUID(); unfiled.trackNode = nil
        let all = [idle, fresh, doneTask, goal, unfiled]
        XCTAssertEqual(StaleThreads.find(threads: all, tracks: [track], running: [], now: now).map(\.id), [idle.id])
        XCTAssertTrue(StaleThreads.find(threads: all, tracks: [track], running: [idle.id], now: now).isEmpty)
    }

    func testLoopAndDispatchCarryANode() throws {
        let loop = LoopDefinition.parse(text: "---\nname: Scout\ntrack: career / summer\n---\nFind jobs.",
                                        fileURL: URL(fileURLWithPath: "/tmp/scout.md"))
        XCTAssertEqual(loop.track, "career/summer")
        XCTAssertNil(LoopDefinition.parse(text: "---\nname: X\n---\nx", fileURL: URL(fileURLWithPath: "/tmp/x.md")).track)
        let tasks = try Dispatch.parse(Data(#"{"project": "school", "message": "Prep", "track": "tutoring/sat"}"#.utf8))
        XCTAssertEqual(tasks.first?.track, "tutoring/sat")
        XCTAssertNil(try Dispatch.parse(Data(#"{"message": "x"}"#.utf8)).first?.track)
    }

    func testMorningTextListsStaleThreads() {
        let t = Track(root: .goal("x", "X", [.task("a", "A", done: true)]))
        XCTAssertNil(Tracks.morningText([t], now: now, calendar: cal))
        let text = Tracks.morningText([t], now: now, calendar: cal, stale: ["Northwind", "Globex", "Lab study"]) ?? ""
        XCTAssertTrue(text.hasSuffix("💤 Idle 3+ days: Northwind; Globex (+1 more)"), text)
    }

    func testThreadNoteMentionsNodeNotes() {
        let p = Tracks.threadPrompt(file: URL(fileURLWithPath: "/d/tracks/tracks.json"), version: 2, app: "/A/Automate")
        XCTAssertTrue(p.contains("/d/tracks/notes/<track>/<id path>.md") && p.contains("handoff"))
    }

    // MARK: Captures

    func testCaptureMessageIdAndOutcome() {
        var c = Capture(text: "sat english class tmrw at 3", source: "photon", receivedAt: now)
        let m = Captures.message(c)
        XCTAssertTrue(m.hasPrefix("[Capture \(c.shortId) · texted from his phone · Tue 2026-11-17 "), m)
        XCTAssertTrue(m.hasSuffix("]\nsat english class tmrw at 3"))
        XCTAssertEqual(Captures.shortId(inMessage: m), c.shortId)
        XCTAssertNil(Captures.shortId(inMessage: "hi"))
        XCTAssertNil(Captures.shortId(inMessage: "[Capture zz]"))
        c.source = "app"
        XCTAssertTrue(Captures.message(c).contains("typed in Automate"))

        let reply = """
        Done.
        → calendar: SAT English class, Wed Nov 18 3:00–4:00 PM
        - → tracks: tutoring › added "Prep lesson"
        -> thread: "Prep SAT English" started
        ✗ calendar: no calendar tools
        """
        XCTAssertEqual(Captures.outcome(fromReply: reply), ["→ calendar: SAT English class, Wed Nov 18 3:00–4:00 PM",
                                                            "→ tracks: tutoring › added \"Prep lesson\"",
                                                            "→ thread: \"Prep SAT English\" started",
                                                            "✗ calendar: no calendar tools"])
        XCTAssertEqual(Captures.outcome(fromReply: "Sure.\n\nIt's 4 PM there.\nMore."), ["Sure.", "It's 4 PM there."])
    }

    func testCapturePruning() {
        var old = Capture(text: "a", source: "app", receivedAt: now.addingTimeInterval(-40 * 86400)); old.status = .done
        var oldWaiting = Capture(text: "b", source: "app", receivedAt: now.addingTimeInterval(-40 * 86400)); oldWaiting.status = .waiting
        let recent = Capture(text: "c", source: "app", receivedAt: now)
        XCTAssertEqual(Captures.pruned([old, oldWaiting, recent], now: now).map(\.text), ["b", "c"])
    }

    func testCaptureSystemPrompt() {
        let ctx = Captures.Context(tracksFile: URL(fileURLWithPath: "/d/tracks/tracks.json"), notesDir: URL(fileURLWithPath: "/d/tracks/notes"),
                                   stagingDir: URL(fileURLWithPath: "/d/tracks/staging"), app: "/A/Automate",
                                   memoryFiles: [("tutoring", "/d/memory/tutoring-1a2b3c4d.md")], calendarMode: .suggest, now: now)
        let p = Captures.systemPrompt(ctx)
        for s in ["Google Calendar", "/d/tracks/tracks.json", "/d/tracks/notes", "--track-pattern", "tutoring: /d/memory/tutoring-1a2b3c4d.md",
                  "Never send emails", "→ calendar:", "DON'T create them", "\"track\"", "Tuesday 2026-11-17 09:00"] {
            XCTAssertTrue(p.contains(s), s)
        }
        var auto = ctx; auto.calendarMode = .auto
        XCTAssertTrue(Captures.systemPrompt(auto).contains("create them too"))
    }
}
