import XCTest
@testable import AutomateCore

final class EvidenceTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    lazy var now = cal.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 12))!

    func rule(_ json: String) -> EvidenceRule? { EvidenceRule(try! OrderedJSON.parse(json)) }

    /// An outside world that answers from tables.
    func io(run: [String: (Int32, String)] = [:], fetch: [String: (Int, String)] = [:], glob: [String: [String]] = [:],
            canvas: Bool = true, gh: Bool = true) -> EvidenceIO {
        EvidenceIO(run: { exe, args in run[([exe] + args).joined(separator: " ")] ?? (1, "") },
                   fetch: { url in fetch[url.absoluteString].map { ($0.0, Data($0.1.utf8)) } },
                   glob: { glob[$0] ?? [] }, canvasHelper: canvas ? "/h/canvas.sh" : nil, gh: gh ? "/gh" : nil)
    }

    let canvasJSON = """
    [{"id": 1, "name": "Worksheet #3 ", "due_at": null, "submission_types": ["online_upload"],
      "submission": {"workflow_state": "graded", "submitted_at": null, "score": 95}},
     {"id": 2, "name": "Journal: My routine", "due_at": "2026-11-16T07:59:59Z", "submission_types": ["online_upload"],
      "submission": {"workflow_state": "graded", "submitted_at": "2026-11-16T07:54:42Z", "score": 98}},
     {"id": 3, "name": "Worksheet #1", "due_at": null, "submission_types": ["online_upload"],
      "submission": {"workflow_state": "graded", "submitted_at": null, "score": 0}},
     {"id": 4, "name": "Essay #2 (timed)", "due_at": "2026-11-18T07:59:59Z", "submission_types": ["online_quiz"],
      "submission": {"workflow_state": "unsubmitted", "submitted_at": null}},
     {"id": 5, "name": "Essay on Walden", "due_at": "2026-11-20T07:59:59Z", "submission_types": ["online_upload"],
      "submission": {"workflow_state": "unsubmitted"}},
     {"id": 6, "name": "Final reflection", "due_at": "2027-03-01T07:59:59Z", "submission_types": ["online_text_entry"],
      "submission": {"workflow_state": "unsubmitted"}}]
    """

    func canvasIO() -> EvidenceIO {
        io(run: ["/h/canvas.sh /api/v1/courses/7/assignments?per_page=100&include[]=submission": (0, canvasJSON)])
    }

    func check(_ r: EvidenceRule, _ io: EvidenceIO) -> EvidenceOutcome {
        var cache: [Int: Result<[CanvasAssignment], Evidence.CanvasError>] = [:]
        return Evidence.check(r, io: io, canvas: &cache, now: now)
    }

    // MARK: Rules

    func testParseRules() {
        XCTAssertEqual(rule(#"{"type": "canvas", "course": 7, "assignment": 1}"#)?.kind, .canvas(course: 7, assignments: [1], name: nil))
        XCTAssertEqual(rule(#"{"type": "canvas", "course": "7", "assignment": [1, "2"]}"#)?.kind, .canvas(course: 7, assignments: [1, 2], name: nil))
        XCTAssertEqual(rule(#"{"type": "canvas", "course": 7, "assignment": "Worksheet #3"}"#)?.kind, .canvas(course: 7, assignments: [], name: "Worksheet #3"))
        XCTAssertEqual(rule(#"{"type": "email", "query": "from:x"}"#)?.kind, .email(query: "from:x"))
        XCTAssertEqual(rule(#"{"type": "sent", "to": "a@b.c"}"#)?.kind, .sent(to: "a@b.c", subject: nil))
        XCTAssertEqual(rule(#"{"type": "git", "repo": "~/r", "tag": "v1"}"#)?.kind, .gitTag(repo: "~/r", tag: "v1"))
        XCTAssertEqual(rule(#"{"type": "git", "repo": "~/r", "branch": "f"}"#)?.kind, .gitMerged(repo: "~/r", branch: "f", into: "main"))
        XCTAssertEqual(rule(#"{"type": "git", "github": "o/r", "pr": 27}"#)?.kind, .pullRequest(github: "o/r", number: 27))
        XCTAssertEqual(rule(#"{"type": "file", "glob": "~/d/*.npz", "min": 40}"#)?.kind, .file(glob: "~/d/*.npz", min: 40))
        let url = rule(#"{"type": "url", "url": "https://x", "json": "a.b", "target": 100, "label": "installs"}"#)
        XCTAssertEqual(url?.kind, .url(url: "https://x", json: "a.b", regex: nil))
        XCTAssertEqual(url?.target, 100)
        XCTAssertEqual(url?.label, "installs")
        XCTAssertEqual(rule(#"{"type": "calendar", "title": "Initech call"}"#)?.isInferred, true)
        for bad in [#"{"type": "canvas"}"#, #"{"type": "email"}"#, #"{"type": "url", "url": "x"}"#, #"{"type": "nope"}"#, #"{"x": 1}"#,
                    #"{"type": "git", "repo": "~/r"}"#, #"{"type": "sent"}"#] {
            XCTAssertNil(rule(bad), bad)
        }
        XCTAssertTrue(rule(#"{"type": "email", "query": "q"}"#)!.needsClaude)
        XCTAssertFalse(rule(#"{"type": "file", "glob": "/x/*", "min": 1}"#)!.needsClaude)
    }

    // MARK: Checks

    func testCanvas() {
        let io = canvasIO()
        XCTAssertEqual(check(rule(#"{"type": "canvas", "course": 7, "assignment": 1}"#)!, io),
                       .done(proof: "Canvas: \"Worksheet #3\" graded 95"), "graded above 0 on paper counts")
        XCTAssertEqual(check(rule(#"{"type": "canvas", "course": 7, "assignment": 2}"#)!, io),
                       .done(proof: "Canvas: \"Journal: My routine\" submitted Nov 15"))
        guard case .notYet(let note) = check(rule(#"{"type": "canvas", "course": 7, "assignment": 3}"#)!, io) else {
            return XCTFail("a graded 0 with no submission is missing, not done")
        }
        XCTAssertTrue(note.contains("missing"))
        XCTAssertEqual(check(rule(#"{"type": "canvas", "course": 7, "assignment": [1, 4]}"#)!, io),
                       .progress(value: 1, target: 2, proof: "Canvas: 1 of 2 submitted"))
        XCTAssertEqual(check(rule(#"{"type": "canvas", "course": 7, "name": "worksheet #3"}"#)!, io),
                       .done(proof: "Canvas: \"Worksheet #3\" graded 95"), "by name, case and spacing ignored")
        guard case .failed = check(rule(#"{"type": "canvas", "course": 7, "assignment": 99}"#)!, io) else { return XCTFail() }
        guard case .failed(let m) = check(rule(#"{"type": "canvas", "course": 7, "assignment": 1}"#)!, self.io(canvas: false)) else { return XCTFail() }
        XCTAssertTrue(m.contains("canvas.sh"))
        // One GET per course per round.
        var calls = 0
        let counting = EvidenceIO(run: { _, _ in calls += 1; return (0, self.canvasJSON) }, fetch: { _ in nil }, glob: { _ in [] },
                                  canvasHelper: "/h", gh: nil)
        var cache: [Int: Result<[CanvasAssignment], Evidence.CanvasError>] = [:]
        _ = Evidence.check(rule(#"{"type": "canvas", "course": 7, "assignment": 1}"#)!, io: counting, canvas: &cache)
        _ = Evidence.check(rule(#"{"type": "canvas", "course": 7, "assignment": 2}"#)!, io: counting, canvas: &cache)
        XCTAssertEqual(calls, 1)
    }

    func testNewCanvasAssignments() {
        let all = Evidence.parseCanvas(canvasJSON)!
        let new = Evidence.newAssignments(all, known: [4], knownTitles: ["Walden response + print"], dismissed: [], course: 7, now: now)
        XCTAssertEqual(new.map(\.id), [5], "due soon, not done, no task: Walden (Composition is covered by id; 6 is too far off)")
        XCTAssertTrue(Evidence.newAssignments(all, known: [4], knownTitles: ["Essay on Walden"], dismissed: [], course: 7, now: now).isEmpty,
                      "a task with the same title covers it")
        XCTAssertTrue(Evidence.newAssignments(all, known: [4], knownTitles: [], dismissed: ["canvas:7:5"], course: 7, now: now).isEmpty)
    }

    func testGitAndPR() {
        let home = NSHomeDirectory()
        let io = self.io(run: ["/usr/bin/git -C \(home)/r tag -l v1": (0, "v1\n"),
                               "/usr/bin/git -C \(home)/r tag -l v2": (0, ""),
                               "/usr/bin/git -C \(home)/r merge-base --is-ancestor f main": (0, ""),
                               "/usr/bin/git -C \(home)/r merge-base --is-ancestor g main": (1, ""),
                               "/gh pr view 27 -R o/r --json state,mergedAt": (0, #"{"state":"MERGED","mergedAt":"2026-11-20T10:00:00Z"}"#),
                               "/gh pr view 28 -R o/r --json state,mergedAt": (0, #"{"state":"OPEN","mergedAt":null}"#)])
        XCTAssertEqual(check(rule(#"{"type": "git", "repo": "~/r", "tag": "v1"}"#)!, io), .done(proof: "git: tag v1 exists in r"))
        XCTAssertEqual(check(rule(#"{"type": "git", "repo": "~/r", "tag": "v2"}"#)!, io), .notYet(note: "no tag v2 yet"))
        XCTAssertEqual(check(rule(#"{"type": "git", "repo": "~/r", "branch": "f"}"#)!, io), .done(proof: "git: f is merged into main"))
        XCTAssertEqual(check(rule(#"{"type": "git", "repo": "~/r", "branch": "g"}"#)!, io), .notYet(note: "g isn't merged into main yet"))
        XCTAssertEqual(check(rule(#"{"type": "git", "github": "o/r", "pr": 27}"#)!, io), .done(proof: "GitHub: o/r#27 merged Nov 20"))
        XCTAssertEqual(check(rule(#"{"type": "git", "github": "o/r", "pr": 28}"#)!, io), .notYet(note: "o/r#28 is still open"))
        // Without gh: the public API.
        let api = self.io(fetch: ["https://api.github.com/repos/o/r/pulls/27": (200, #"{"state":"closed","merged_at":"2026-11-20T10:00:00Z"}"#)], gh: false)
        XCTAssertEqual(check(rule(#"{"type": "git", "github": "o/r", "pr": 27}"#)!, api), .done(proof: "GitHub: o/r#27 merged Nov 20"))
    }

    func testFileAndURL() {
        let home = NSHomeDirectory()
        let files = (1...37).map { "\(home)/d/\($0).npz" }
        let io = self.io(fetch: ["https://s/stats": (200, #"{"data": {"installs": 37}, "levels": [{"n": 2}, {"n": 3}]}"#),
                                 "https://s/page": (200, "We have 1,250 users today"),
                                 "https://s/down": (503, "")],
                         glob: ["\(home)/d/*.npz": files])
        XCTAssertEqual(check(rule(#"{"type": "file", "glob": "~/d/*.npz", "min": 40, "label": "clips"}"#)!, io),
                       .progress(value: 37, target: 40, proof: "37 of 40 clips"))
        XCTAssertEqual(check(rule(#"{"type": "file", "glob": "~/d/*.npz", "min": 30}"#)!, io), .done(proof: "37 files (needed 30)"))
        XCTAssertEqual(check(rule(#"{"type": "url", "url": "https://s/stats", "json": "data.installs", "target": 100, "label": "installs"}"#)!, io),
                       .progress(value: 37, target: 100, proof: "37 of 100 installs"))
        XCTAssertEqual(check(rule(#"{"type": "url", "url": "https://s/stats", "json": "levels.*.n"}"#)!, io),
                       .progress(value: 5, target: nil, proof: "5"), "* sums over a list")
        XCTAssertEqual(check(rule(#"{"type": "url", "url": "https://s/page", "regex": "([0-9,]+) users", "target": 1000}"#)!, io),
                       .done(proof: "1250 (target 1000)"))
        guard case .failed = check(rule(#"{"type": "url", "url": "https://s/down", "json": "a"}"#)!, io) else { return XCTFail() }
        guard case .failed = check(rule(#"{"type": "url", "url": "https://s/stats", "json": "data.nope"}"#)!, io) else { return XCTFail() }
    }

    func testBatchPromptAndParse() {
        let checks = [Evidence.BatchCheck(id: "c1", rule: rule(#"{"type": "email", "query": "from:greenhouse \"Thank you\""}"#)!, title: "Apply"),
                      Evidence.BatchCheck(id: "c2", rule: rule(#"{"type": "sent", "to": "jon@x.com", "subject": "pilot"}"#)!, title: "Email Jon"),
                      Evidence.BatchCheck(id: "c3", rule: rule(#"{"type": "calendar", "title": "Initech call"}"#)!, title: "Call")]
        let p = Evidence.batchPrompt(checks, now: now)
        XCTAssertTrue(p.contains(#""gmail_query": "from:greenhouse \"Thank you\"""#), p)
        XCTAssertTrue(p.contains(#""gmail_query": "in:sent to:jon@x.com subject:(pilot)""#))
        XCTAssertTrue(p.contains(#""event_title": "Initech call""#) && p.contains("never send"))
        let r = Evidence.parseBatch("Here you go:\n[{\"id\": \"c1\", \"matched\": true, \"proof\": \"Greenhouse, Nov 16\"}, {\"id\": \"c2\", \"matched\": \"false\"}]\nDone.")
        XCTAssertEqual(r, [.init(id: "c1", matched: true, proof: "Greenhouse, Nov 16"), .init(id: "c2", matched: false, proof: "")])
        XCTAssertEqual(Evidence.parseBatch("no json"), [])
    }

    // MARK: Tree: status, after, progress, readings

    let tree = """
    {"version": 2, "tracks": [
     {"id": "docs", "kind": "goal", "title": "Docs site", "rule": "all", "group": "active", "vision": "v", "standing": "s", "children": [
      {"id": "pr", "kind": "goal", "title": "PR merged", "rule": "all", "evidence": {"type": "git", "github": "o/r", "pr": 27}, "children": [
        {"id": "fix", "kind": "task", "title": "Fix comments", "owner": "me", "due": "2026-11-17T10:00", "done": false},
        {"id": "ask", "kind": "task", "title": "Ask Sam", "owner": "me", "due": "2026-11-17T09:00", "done": false, "status": {"waiting": "Sam", "until": "2026-11-25"}}]},
      {"id": "review", "kind": "task", "title": "Design review", "owner": "me", "due": "2026-11-17T11:00", "done": false, "after": "pr"},
      {"id": "bench", "kind": "goal", "title": "Bench test", "rule": "all", "status": {"blocked": "docs/pr"}, "children": [
        {"id": "wire", "kind": "task", "title": "Get wire", "owner": "me", "done": false}]},
      {"id": "old", "kind": "task", "title": "Old idea", "owner": "me", "done": false, "status": "dropped"},
      {"id": "slides", "kind": "task", "title": "Slides", "owner": "claude", "done": false, "prompt": "p", "status": "in-progress", "after": ["garden/launch"]},
      {"id": "clips", "kind": "task", "title": "Record clips", "owner": "me", "done": false, "evidence": {"type": "file", "glob": "~/d/*.npz", "min": 40}}]},
     {"id": "garden", "kind": "goal", "title": "garden", "rule": "all", "group": "active", "vision": "v", "standing": "s", "children": [
      {"id": "launch", "kind": "task", "title": "Launch", "owner": "me", "done": true}]}
    ]}
    """

    func testStatusParsingAndJSON() {
        XCTAssertEqual(NodeStatus(.string("in-progress")), .inProgress)
        XCTAssertEqual(NodeStatus(.string("In Progress")), .inProgress)
        XCTAssertEqual(NodeStatus(.string("dropped")), .dropped)
        XCTAssertEqual(NodeStatus(nil), .open)
        XCTAssertEqual(NodeStatus(try! OrderedJSON.parse(#"{"waiting": "Sam", "until": "2026-11-25"}"#)), .waiting(who: "Sam", until: "2026-11-25"))
        XCTAssertEqual(NodeStatus(try! OrderedJSON.parse(#"{"blocked": "docs/pr"}"#)), .blocked(by: "docs/pr"))
        XCTAssertNil(NodeStatus.open.json)
        XCTAssertEqual(NodeStatus.waiting(who: "R", until: nil).json, .object([("waiting", .string("R"))]))
        XCTAssertEqual(NodeStatus.waiting(who: "Sam", until: "2026-11-25").label, "waiting on Sam until 2026-11-25")
    }

    func testHoldsNextItemsAndProgress() throws {
        let tracks = try TracksFile(text: tree).tracks
        let docs = tracks[0]
        XCTAssertEqual(docs.node(at: ["review"])?.after, ["pr"])
        XCTAssertEqual(docs.node(at: ["pr"])?.evidence?.kind, .pullRequest(github: "o/r", number: 27))
        // Holds: waiting until a future date, after an open node (relative path), blocked goal → its task too.
        XCTAssertEqual(Tracks.hold(docs.node(at: ["pr", "ask"])!, trackId: "docs", in: tracks, now: now, calendar: cal),
                       .waiting(who: "Sam", until: "2026-11-25"))
        XCTAssertEqual(Tracks.hold(docs.node(at: ["review"])!, trackId: "docs", in: tracks, now: now, calendar: cal), .blocked(by: ["PR merged"]))
        XCTAssertNil(Tracks.hold(docs.node(at: ["slides"])!, trackId: "docs", in: tracks, now: now, calendar: cal),
                     "after a node in another track that's done")
        let later = cal.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 9))!
        XCTAssertNil(Tracks.hold(docs.node(at: ["pr", "ask"])!, trackId: "docs", in: tracks, now: later, calendar: cal), "the wait is over")
        let holds = Tracks.holds(docs, in: tracks, now: now, calendar: cal)
        XCTAssertEqual(holds[["bench", "wire"]], .blocked(by: ["PR merged"]), "inherited from its blocked goal")

        let all = Tracks.openItems(docs, in: tracks, now: now, calendar: cal).map(\.title)
        XCTAssertEqual(all, ["Fix comments", "Ask Sam", "Design review", "Get wire", "Slides", "Record clips"], "dropped is gone")
        XCTAssertEqual(Tracks.nextItems(docs, in: tracks, limit: 10, now: now, calendar: cal).map(\.title),
                       ["Slides", "Fix comments", "Record clips"], "in progress first; held ones aren't next")
        XCTAssertEqual(Tracks.todayItems(docs, in: tracks, now: now, calendar: cal).map(\.title), ["Fix comments"])
        XCTAssertEqual(Tracks.startableItems(docs, in: tracks, now: now, calendar: cal).map(\.title), ["Slides"])
        // Without the other track the `after` can't resolve: ignored, not blocking.
        XCTAssertTrue(Tracks.nextItems(docs, limit: 10, now: now, calendar: cal).map(\.title).contains("Slides"))

        // Progress: dropped left out (5 live parts), partial evidence counts.
        XCTAssertEqual(Tracks.progress(docs), 0, accuracy: 1e-9)
        let measured = Evidence.applyReadings(tracks, ["docs/clips": .init(value: 20, target: 40, note: "", checkedAt: now, failed: false)])
        XCTAssertEqual(measured[0].node(at: ["clips"])?.measured, 0.5)
        XCTAssertEqual(Tracks.progress(measured[0]), 0.1, accuracy: 1e-9, "0.5 of one part in five")
        var allDropped = TrackNode.goal("g", "g", [.task("a", "a")])
        allDropped.children[0].status = .dropped
        XCTAssertFalse(Tracks.isComplete(allDropped))
        XCTAssertEqual(Evidence.rules(in: tracks).map(\.0.description), ["docs/pr", "docs/clips"])
    }

    func testWriters() throws {
        var file = try TracksFile(text: tree)
        let before = file.text
        try Tracks.setStatus(.inProgress, track: "docs", path: ["review"], in: &file.root)
        XCTAssertEqual(Tracks.decode(file.root)[0].node(at: ["review"])?.status, .inProgress)
        try Tracks.setStatus(.open, track: "docs", path: ["review"], in: &file.root)
        XCTAssertEqual(file.text, before, "open removes the key again")
        try Tracks.setDoneWithProof(by: "verified", proof: "GitHub: o/r#27 merged", track: "docs", path: ["pr"], in: &file.root)
        let pr = Tracks.decode(file.root)[0].node(at: ["pr"])!
        XCTAssertTrue(pr.done && Tracks.isComplete(pr))
        XCTAssertEqual(pr.doneBy, "verified")
        XCTAssertEqual(pr.proof, "GitHub: o/r#27 merged")
        try Tracks.setDoneWithProof(by: "verified", proof: "x", track: "docs", path: ["clips"], in: &file.root)
        try Tracks.setDone(false, track: "docs", path: ["clips"], in: &file.root)
        let clips = Tracks.decode(file.root)[0].node(at: ["clips"])!
        XCTAssertFalse(clips.done)
        XCTAssertNil(clips.doneBy, "unchecking drops the proof")
        try Tracks.addChild(.object([("id", .string("new")), ("kind", .string("task")), ("title", .string("N"))]),
                            track: "docs", path: ["bench"], in: &file.root)
        XCTAssertEqual(Tracks.decode(file.root)[0].node(at: ["bench", "new"])?.title, "N")
        XCTAssertThrowsError(try Tracks.addChild(.object([("id", .string("new"))]), track: "docs", path: ["bench"], in: &file.root))
        try Tracks.setFields([("evidence", nil)], track: "docs", path: ["clips"], in: &file.root)
        XCTAssertNil(Tracks.decode(file.root)[0].node(at: ["clips"])?.evidence)
    }

    func testTrackSetCommand() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("set-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("tracks.json")
        try OrderedJSON.parse(tree).serialized(.init(indent: " ")).write(to: url, atomically: true, encoding: .utf8)
        let before = try String(contentsOf: url, encoding: .utf8)
        XCTAssertNil(TrackSetCommand.commandLine(["A"], file: url))
        let ok = TrackSetCommand.commandLine(["A", "--track-set", "docs/review", "evidence", #"{"type": "calendar", "title": "Review"}"#], file: url)
        XCTAssertEqual(ok?.code, 0, ok?.output ?? "")
        XCTAssertEqual(try Tracks.load(url).tracks.node(at: NodeAddress("docs/review")!)?.evidence?.kind, .calendar(title: "Review"))
        let after = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(after.count - before.count, after.components(separatedBy: "\n").count > before.components(separatedBy: "\n").count ? after.count - before.count : 0)
        XCTAssertEqual(TrackSetCommand.commandLine(["A", "--track-set", "docs/review", "children", "[]"], file: url)?.code, 1)
        XCTAssertEqual(TrackSetCommand.commandLine(["A", "--track-set", "docs/review", "evidence", #"{"type": "nope"}"#], file: url)?.code, 1)
        XCTAssertEqual(TrackSetCommand.commandLine(["A", "--track-set", "docs/review", "due", "not json"], file: url)?.code, 2)
        XCTAssertEqual(TrackSetCommand.commandLine(["A", "--track-set", "docs/nope", "due", #""2026-12-01""#], file: url)?.code, 1)
        XCTAssertEqual(TrackSetCommand.commandLine(["A", "--track-set", "docs/review", "evidence", "null"], file: url)?.code, 0)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), before, "null removed it: back to the original bytes")
    }

    func testLint() {
        func lint(_ extra: String, in node: String = "review") -> TrackLint.Report {
            let docs = try! OrderedJSON.parse(tree)["tracks"]!.array![0].serialized(.init(indent: nil, trailingNewline: false))
            let edited = docs.replacingOccurrences(of: "\"id\": \"\(node)\",", with: "\"id\": \"\(node)\", \(extra),")
            return TrackLint.lint(text: edited, creating: false, now: now, calendar: cal)[0]
        }
        XCTAssertEqual(lint("\"x\": 1").errors, [], "the sample is clean (its other-track after is a warning)")
        XCTAssertTrue(lint("\"x\": 1").warnings.contains { $0.contains("garden/launch") && $0.contains("another track") })
        XCTAssertTrue(lint(#""status": "paused""#).errors.contains { $0.contains("bad status") })
        XCTAssertTrue(lint(#""status": {"waiting": "R", "until": "soon"}"#).errors.contains { $0.contains("waiting-until") })
        XCTAssertTrue(lint(#""after": "nope""#, in: "old").warnings.contains { $0.contains("another track") })
        XCTAssertTrue(lint(#""after": "docs/nope""#, in: "old").errors.contains { $0.contains("isn't a node in this track") })
        XCTAssertTrue(lint(#""after": 3"#, in: "old").errors.contains { $0.contains("\"after\" must be") })
        XCTAssertTrue(lint(#""evidence": {"type": "fax"}"#, in: "old").errors.contains { $0.contains("bad evidence rule") })
        XCTAssertTrue(lint(#""evidence": {"type": "url", "url": "https://x", "json": "a"}"#, in: "old").warnings.contains { $0.contains("without a \"target\"") })
    }

    // MARK: Queue state

    func testLooksDoneQueue() {
        var s = EvidenceState()
        XCTAssertTrue(s.ask(address: "a/b", title: "B", proof: "p", verified: false, now: now))
        XCTAssertFalse(s.ask(address: "a/b", title: "B", proof: "p2", verified: false, now: now), "one per node")
        s.looksDone = []
        s.rejected = ["a/b|p"]
        XCTAssertFalse(s.ask(address: "a/b", title: "B", proof: "p", verified: false, now: now), "you said no to this proof")
        XCTAssertTrue(s.ask(address: "a/b", title: "B", proof: "new event Nov 20", verified: false, now: now), "new proof asks again")
        let data = try! JSONEncoder().encode(s)
        XCTAssertEqual(try! JSONDecoder().decode(EvidenceState.self, from: data), s)
    }

    func testMorningTextLooksDone() {
        let t = Track(root: .goal("x", "X", [.task("a", "A", done: true)]))
        let text = Tracks.morningText([t], now: now, calendar: cal, looksDone: ["Call (Jobs): Initech call Nov 16", "B (X): p", "C (X): q", "D (X): r"]) ?? ""
        XCTAssertTrue(text.contains("✅ Looks done?\n1. Call (Jobs): Initech call Nov 16\n2. B (X): p\n3. C (X): q (+1 more)"), text)
    }

    // MARK: Loops on nodes

    func testLoopPauseReasons() throws {
        var tracks = try TracksFile(text: tree).tracks
        XCTAssertNil(LoopNodes.pauseReason("docs/pr", in: tracks))
        XCTAssertNil(LoopNodes.pauseReason(nil, in: tracks))
        XCTAssertNil(LoopNodes.pauseReason("docs/typo", in: tracks), "an address that doesn't resolve never pauses")
        XCTAssertEqual(LoopNodes.pauseReason("garden/launch", in: tracks), "its node \"Launch\" is done")
        XCTAssertEqual(LoopNodes.pauseReason("docs/old", in: tracks), "\"Old idea\" was dropped")
        tracks[0].root.children[2].status = .dropped // bench
        XCTAssertEqual(LoopNodes.pauseReason("docs/bench/wire", in: tracks), "\"Bench test\" was dropped")
        tracks[0].root.children[0].done = true // pr goal met
        tracks[0].root.children[0].children[1].done = false
        XCTAssertEqual(LoopNodes.pauseReason("docs/pr/ask", in: tracks), "not needed any more: \"PR merged\" is met")
        tracks[1].group = "parked"
        XCTAssertEqual(LoopNodes.pauseReason("garden", in: tracks), "its track \"garden\" is parked")

        // The scheduler leaves paused loops alone.
        let loop = LoopDefinition.parse(text: "---\nname: L\nschedule: hourly\ntrack: docs/pr\n---\nx", fileURL: URL(fileURLWithPath: "/tmp/l.md"))
        var state = Store.LoopState()
        state.firstSeen[loop.id] = now.addingTimeInterval(-7200)
        XCTAssertEqual(LoopScheduler.dueLoops([loop], state: state, now: now).count, 1)
        state.trackPaused = [loop.id: "done"]
        XCTAssertTrue(LoopScheduler.dueLoops([loop], state: state, now: now).isEmpty)
    }

    func testRecurringLoopFile() throws {
        let tracks = try TracksFile(text: tree).tracks
        let text = LoopNodes.recurringLoop(track: tracks[0], path: ["pr"], project: "Docs Site")
        let loop = LoopDefinition.parse(text: text, fileURL: URL(fileURLWithPath: "/tmp/keep.md"))
        XCTAssertFalse(loop.enabled)
        XCTAssertEqual(loop.track, "docs/pr")
        XCTAssertEqual(loop.autonomy, .split)
        XCTAssertTrue(loop.warnings.isEmpty, "\(loop.warnings)")
        XCTAssertTrue(loop.instructions.contains("Why it matters: Docs site → PR merged") && loop.instructions.contains("NOTHING_TO_DO"))
    }

    func testPatternTeachesEvidence() {
        XCTAssertTrue(TrackArchitect.pattern.contains("## 10. Let it check itself"))
        XCTAssertTrue(TrackArchitect.schema.contains("\"evidence\"") && TrackArchitect.schema.contains("\"after\""))
        let note = Tracks.threadPrompt(file: URL(fileURLWithPath: "/d/tracks/tracks.json"), version: 2, app: "/A")
        XCTAssertTrue(note.contains("`evidence` rule") && note.contains("--track-set"))
    }

    /// `EVIDENCE_LIVE=<tracks.json> CANVAS_HELPER=<canvas.sh> swift test --filter testLiveDryRun`: run every
    /// deterministic rule in a real tracks file against the real world and print what would happen. Writes nothing.
    func testLiveDryRun() throws {
        guard let path = ProcessInfo.processInfo.environment["EVIDENCE_LIVE"] else { throw XCTSkip("set EVIDENCE_LIVE") }
        let tracks = try Tracks.load(URL(fileURLWithPath: path)).tracks
        let io = EvidenceIO.live(canvasHelper: ProcessInfo.processInfo.environment["CANVAS_HELPER"])
        var cache: [Int: Result<[CanvasAssignment], Evidence.CanvasError>] = [:]
        for (a, _, rule) in Evidence.rules(in: tracks) {
            print("EVIDENCE \(a.description): " + (rule.needsClaude ? "(batched run)" : "\(Evidence.check(rule, io: io, canvas: &cache))"))
        }
        for t in tracks {
            for c in t.canvasCourses {
                if case .success(let all)? = cache[c] ?? Evidence.canvasAssignments(course: c, io: io) as Result? {
                    var ids = Set<Int>(); var titles: [String] = []
                    func walk(_ n: TrackNode) { titles.append(n.title); if case let .canvas(_, x, _)? = n.evidence?.kind { ids.formUnion(x) }; n.children.forEach(walk) }
                    walk(t.root)
                    print("LOOKSNEW \(t.id): " + Evidence.newAssignments(all, known: ids, knownTitles: titles, dismissed: [], course: c).map(\.name).joined(separator: " | "))
                }
            }
        }
    }
}
