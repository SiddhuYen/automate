import XCTest
@testable import AutomateCore

final class TracksTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    func at(_ d: Int, _ h: Int, _ m: Int = 0, month: Int = 11) -> Date {
        cal.date(from: DateComponents(year: 2026, month: month, day: d, hour: h, minute: m))!
    }

    // Laid out the way Python's json.dump(indent=1, ensure_ascii=False) writes it, with a key Automate doesn't know.
    let sample = """
    {
     "version": 1,
     "updated": "2026-11-16T00:15:00-08:00",
     "source": "test · fixture",
     "tracks": [
      {
       "id": "cs",
       "name": "CS 1",
       "group": "school",
       "project": "school",
       "goal": "A",
       "goalDate": "2026-12-09",
       "standing": "Midterm 90.5/90 — fine",
       "color": "blue",
       "milestones": [
        {
         "id": "ps0",
         "title": "PS0",
         "weight": 3,
         "done": true,
         "tasks": []
        },
        {
         "id": "ps8",
         "title": "PS8",
         "weight": 2,
         "done": false,
         "due": "2026-11-20T13:00",
         "tasks": [
          {
           "id": "q1",
           "title": "Q1",
           "due": "2026-11-15T23:15",
           "owner": "me",
           "done": false
          },
          {
           "id": "q2",
           "title": "Q2 \\"fixed\\" point",
           "due": "2026-11-16",
           "owner": "claude",
           "done": true,
           "prompt": "Do Q2"
          }
         ]
        },
        {
         "id": "final",
         "title": "Final",
         "weight": 5,
         "done": false,
         "due": "2026-12-09T15:30",
         "tasks": []
        }
       ]
      }
     ]
    }

    """

    func testRoundTripIsByteIdentical() throws {
        let file = try TracksFile(text: sample)
        XCTAssertEqual(file.format.indent, " ")
        XCTAssertFalse(file.format.asciiOnly)
        XCTAssertEqual(file.text, sample)
    }

    func testRoundTripAsciiEscapesAndCompact() throws {
        let ascii = "{\n  \"a\": \"caf\\u00e9 \\ud83d\\ude00\",\n  \"n\": -1.5e3,\n  \"x\": [],\n  \"o\": {},\n  \"tracks\": []\n}"
        let file = try TracksFile(text: ascii)
        XCTAssertEqual(file.root["a"]?.string, "café 😀")
        XCTAssertEqual(file.text, ascii)
        let compact = try OrderedJSON.parse("{\"b\": 1, \"a\": [true, null]}")
        XCTAssertEqual(compact.serialized(.init(indent: nil, trailingNewline: false)), "{\"b\": 1, \"a\": [true, null]}")
    }

    func testParseErrors() {
        XCTAssertThrowsError(try OrderedJSON.parse("{\"a\": }"))
        XCTAssertThrowsError(try OrderedJSON.parse("{\"a\": 1} x"))
        XCTAssertThrowsError(try OrderedJSON.parse("\"open"))
        XCTAssertThrowsError(try TracksFile(text: "{\"version\": 1}"))
    }

    // MARK: Version 1 (milestones and tasks), read as a tree

    func v1Track() throws -> Track { try XCTUnwrap(TracksFile(text: sample).tracks.first) }

    func testV1Decode() throws {
        let file = try TracksFile(text: sample)
        XCTAssertEqual(file.version, 1)
        let t = try v1Track()
        XCTAssertEqual(t.name, "CS 1")
        XCTAssertEqual(t.vision, "A")
        XCTAssertEqual(t.version, 1)
        XCTAssertEqual(t.project, "school")
        XCTAssertEqual(t.root.rule, .all)
        XCTAssertEqual(t.root.children.map(\.id), ["ps0", "ps8", "final"])
        XCTAssertEqual(t.root.children[1].weight, 2)
        let q2 = try XCTUnwrap(t.node(at: ["ps8", "q2"]))
        XCTAssertEqual(q2.title, "Q2 \"fixed\" point")
        XCTAssertEqual(q2.prompt, "Do Q2")
        XCTAssertTrue(q2.isForClaude && q2.isTask)
        XCTAssertTrue(t.node(at: ["final"])!.isCheckable, "a milestone without tasks is checked directly")
    }

    func testV1ProgressMatchesBefore() throws {
        let t = try v1Track()
        XCTAssertEqual(Tracks.progress(t.root.children[0]), 1)
        XCTAssertEqual(Tracks.progress(t.root.children[1]), 0.5)
        XCTAssertEqual(Tracks.progress(t.root.children[2]), 0)
        // (3×1 + 2×0.5 + 5×0) / 10
        XCTAssertEqual(Tracks.progress(t), 0.4, accuracy: 1e-9)
        // A milestone marked done counts as done whatever its tasks say.
        XCTAssertEqual(Tracks.progress(.goal("m", "m", done: true, [.task("a", "a")])), 1)
    }

    func testV1Items() throws {
        let t = try v1Track()
        let open = Tracks.openItems(t, calendar: cal)
        XCTAssertEqual(open.map(\.title), ["Q1", "Final"])
        XCTAssertEqual(open[0].path, ["ps8", "q1"])
        XCTAssertEqual(open[0].parentTitle, "PS8")
        XCTAssertEqual(open[1].path, ["final"])
        XCTAssertEqual(Tracks.nextItems(t, limit: 1, calendar: cal).map(\.title), ["Q1"])
        XCTAssertEqual(Tracks.todayItems(t, now: at(16, 12), calendar: cal).map(\.title), ["Q1"])
        XCTAssertEqual(Tracks.todayItems(t, now: at(9, 8, month: 12), calendar: cal).map(\.title), ["Q1", "Final"])
    }

    func testV1CheckingTasksSyncsMilestoneAndKeepsTheRest() throws {
        var file = try TracksFile(text: sample)
        try Tracks.setDone(true, track: "cs", path: ["ps8", "q1"], in: &file.root)
        var t = Tracks.decode(file.root)[0]
        XCTAssertTrue(t.node(at: ["ps8", "q1"])!.done)
        XCTAssertTrue(t.node(at: ["ps8"])!.done, "all tasks done → milestone done (v1 keeps that field in sync)")
        let expected = sample
            .replacingOccurrences(of: "\"due\": \"2026-11-15T23:15\",\n       \"owner\": \"me\",\n       \"done\": false",
                                  with: "\"due\": \"2026-11-15T23:15\",\n       \"owner\": \"me\",\n       \"done\": true")
            .replacingOccurrences(of: "\"weight\": 2,\n     \"done\": false", with: "\"weight\": 2,\n     \"done\": true")
        XCTAssertNotEqual(expected, sample)
        XCTAssertEqual(file.text, expected)
        XCTAssertTrue(file.text.contains("\"color\": \"blue\""))

        try Tracks.setDone(false, track: "cs", path: ["ps8", "q2"], in: &file.root)
        t = Tracks.decode(file.root)[0]
        XCTAssertFalse(t.node(at: ["ps8"])!.done, "unchecking a task reopens its milestone")
    }

    func testV1MilestoneToggleAndThreadId() throws {
        var file = try TracksFile(text: sample)
        try Tracks.setDone(true, track: "cs", path: ["final"], in: &file.root)
        XCTAssertTrue(Tracks.decode(file.root)[0].node(at: ["final"])!.done)
        XCTAssertThrowsError(try Tracks.setDone(true, track: "cs", path: ["ps8"], in: &file.root)) {
            XCTAssertEqual($0 as? Tracks.EditError, .hasParts)
        }
        XCTAssertThrowsError(try Tracks.setDone(true, track: "cs", path: ["ps8", "nope"], in: &file.root))
        XCTAssertThrowsError(try Tracks.setDone(true, track: "zz", path: ["ps8", "q1"], in: &file.root))

        let id = UUID()
        try Tracks.setThread(id, track: "cs", path: ["ps8", "q2"], in: &file.root)
        XCTAssertEqual(Tracks.decode(file.root)[0].node(at: ["ps8", "q2"])?.threadId, id)
        XCTAssertTrue(file.text.contains("\"prompt\": \"Do Q2\",\n       \"threadId\": \"\(id.uuidString)\"\n"))
    }

    // MARK: Version 2 (goal trees)

    func testRuleMath() {
        let a = TrackNode.task("a", "a", done: true), b = TrackNode.task("b", "b")
        let c = TrackNode.task("c", "c"), d = TrackNode.task("d", "d", done: true)
        XCTAssertEqual(Tracks.progress(.goal("g", "g", rule: .all, [a, b, c, d])), 0.5)
        XCTAssertEqual(Tracks.progress(.goal("g", "g", rule: .any, [b, a, c])), 1)
        XCTAssertEqual(Tracks.progress(.goal("g", "g", rule: .any, [b, c])), 0)
        XCTAssertEqual(Tracks.progress(.goal("g", "g", rule: .atLeast(2), [a, b, c])), 0.5)
        XCTAssertEqual(Tracks.progress(.goal("g", "g", rule: .atLeast(2), [a, b, d])), 1)
        XCTAssertEqual(Tracks.progress(.goal("g", "g", rule: .atLeast(5), [a, d])), 0.4, accuracy: 1e-9,
                       "more than it has: can't be met, still counts what's there")
        XCTAssertEqual(Tracks.progress(.goal("g", "g", rule: .all, [])), 0, "a goal with no parts")
        XCTAssertEqual(Tracks.progress(.goal("g", "g", done: true, [b])), 1, "marked done by hand")
        // Weights count among siblings under "all".
        let heavy = TrackNode.task("h", "h", done: true, weight: 3)
        XCTAssertEqual(Tracks.progress(.goal("g", "g", rule: .all, [heavy, b])), 0.75)
        // …and not under "any" / atLeast (best parts, unweighted).
        XCTAssertEqual(Tracks.progress(.goal("g", "g", rule: .any, [TrackNode.task("x", "x", weight: 9), heavy])), 1)
        // Labels.
        XCTAssertEqual(GoalRule.all.label(parts: 4), "all 4")
        XCTAssertEqual(GoalRule.any.label(parts: 6), "any 1 of 6")
        XCTAssertEqual(GoalRule.atLeast(2).label(parts: 4), "2 of 4")
    }

    func testNestedMath() {
        // any( all(1 of 2 done), atLeast 2 of 3 (1 done, 1 half-way goal) )
        let left = TrackNode.goal("l", "l", [.task("a", "a", done: true), .task("b", "b")])               // 0.5
        let half = TrackNode.goal("h", "h", rule: .any, [.goal("x", "x", [.task("x1", "x1", done: true), .task("x2", "x2")])]) // 0.5
        let right = TrackNode.goal("r", "r", rule: .atLeast(2), [.task("c", "c", done: true), half, .task("d", "d")]) // (1+0.5)/2
        let root = TrackNode.goal("root", "root", rule: .any, [left, right])
        XCTAssertEqual(Tracks.progress(right), 0.75)
        XCTAssertEqual(Tracks.progress(root), 0.75)
        XCTAssertFalse(Tracks.isComplete(root))
        // all(weight 2 → 0.75, weight 1 → 0) = 0.5
        XCTAssertEqual(Tracks.progress(.goal("t", "t", [{ var r = right; r.weight = 2; return r }(), .task("z", "z")])), 0.5)
    }

    let v2 = """
    {
      "version": 2,
      "updated": "2026-11-16T13:00:00-08:00",
      "source": "test",
      "tracks": [
        {
          "id": "lab",
          "kind": "goal",
          "title": "Research at a lab",
          "rule": "all",
          "group": "active",
          "project": null,
          "vision": "Do real research this year",
          "goalDate": "2027-02-14",
          "standing": "6 plans written · nothing sent",
          "extra": {
            "keep": [
              1,
              2.50,
              "x"
            ]
          },
          "children": [
            {
              "id": "join",
              "kind": "goal",
              "title": "Join one lab",
              "rule": "any",
              "weight": 3,
              "why": "One yes is enough",
              "children": [
                {
                  "id": "smith",
                  "kind": "goal",
                  "title": "Smith lab",
                  "rule": "all",
                  "children": [
                    {
                      "id": "email",
                      "kind": "task",
                      "title": "Email Smith",
                      "owner": "draft",
                      "due": "2026-11-16T18:00",
                      "done": false,
                      "prompt": "Draft the email."
                    },
                    {
                      "id": "meet",
                      "kind": "task",
                      "title": "Meet Smith",
                      "owner": "me",
                      "due": "2026-11-20",
                      "done": false
                    }
                  ]
                },
                {
                  "id": "jones",
                  "kind": "task",
                  "title": "Jones says yes",
                  "owner": "me",
                  "due": "2026-11-15",
                  "done": false
                }
              ]
            },
            {
              "id": "programs",
              "kind": "goal",
              "title": "Two paid programs",
              "rule": {
                "atLeast": 2
              },
              "children": [
                {
                  "id": "p1",
                  "kind": "task",
                  "title": "Program 1",
                  "owner": "me",
                  "done": true
                },
                {
                  "id": "p2",
                  "kind": "task",
                  "title": "Program 2",
                  "owner": "claude",
                  "done": false,
                  "prompt": "Find program 2."
                },
                {
                  "id": "p3",
                  "kind": "task",
                  "title": "Program 3",
                  "owner": "me",
                  "done": false
                }
              ]
            }
          ]
        }
      ]
    }
    """

    func testV2DecodeAndRoundTrip() throws {
        let file = try TracksFile(text: v2)
        XCTAssertEqual(file.text, v2, "byte for byte")
        XCTAssertEqual(file.version, 2)
        let t = try XCTUnwrap(file.tracks.first)
        XCTAssertEqual(t.id, "lab")
        XCTAssertEqual(t.name, "Research at a lab")
        XCTAssertEqual(t.vision, "Do real research this year")
        XCTAssertNil(t.project)
        XCTAssertEqual(t.version, 2)
        XCTAssertEqual(t.node(at: ["join"])?.rule, .any)
        XCTAssertEqual(t.node(at: ["join"])?.why, "One yes is enough")
        XCTAssertEqual(t.node(at: ["join"])?.weight, 3)
        XCTAssertEqual(t.node(at: ["programs"])?.rule, .atLeast(2))
        XCTAssertEqual(t.node(at: ["join", "smith", "email"])?.owner, "draft")
        XCTAssertNil(t.node(at: ["join", "nope"]))
        // join: any(smith 0, jones 0) = 0; programs: (1 + 0) / 2 = 0.5 → (3×0 + 1×0.5) / 4
        XCTAssertEqual(Tracks.progress(t), 0.125, accuracy: 1e-9)
    }

    func testV2ItemsAndPruningOfMetAnyGoal() throws {
        var t = try XCTUnwrap(TracksFile(text: v2).tracks.first)
        let now = at(16, 12)
        XCTAssertEqual(Tracks.openItems(t, calendar: cal).map(\.title),
                       ["Email Smith", "Meet Smith", "Jones says yes", "Program 2", "Program 3"])
        XCTAssertEqual(Tracks.openItems(t, calendar: cal)[0].path, ["join", "smith", "email"])
        XCTAssertEqual(Tracks.openItems(t, calendar: cal)[0].parentTitle, "Smith lab")
        XCTAssertEqual(Tracks.todayItems(t, now: now, calendar: cal).map(\.title), ["Jones says yes", "Email Smith"])
        XCTAssertEqual(Tracks.startableItems(t, calendar: cal).map(\.title), ["Email Smith", "Program 2"])

        // Jones says yes: "Join one lab" is met, so the Smith branch stops producing tasks.
        t.root.children[0].children[1].done = true
        XCTAssertTrue(Tracks.isComplete(t.root.children[0]))
        XCTAssertEqual(Tracks.openItems(t, calendar: cal).map(\.title), ["Program 2", "Program 3"])
        XCTAssertEqual(Tracks.nextItems(t, calendar: cal).map(\.title), ["Program 2", "Program 3"])
        XCTAssertTrue(Tracks.todayItems(t, now: now, calendar: cal).isEmpty, "the met branch's task due today is gone")
        XCTAssertEqual(Tracks.startableItems(t, calendar: cal).map(\.title), ["Program 2"])
        // atLeast 2 met too: nothing left in it.
        t.root.children[1].children[2].done = true
        XCTAssertTrue(Tracks.openItems(t, calendar: cal).isEmpty)
        XCTAssertEqual(Tracks.progress(t), 1)
        XCTAssertNil(Tracks.morningText([t], now: now, calendar: cal))
    }

    func testV2EditsOnlyThatNode() throws {
        var file = try TracksFile(text: v2)
        try Tracks.setDone(true, track: "lab", path: ["join", "smith", "email"], in: &file.root)
        let ind = String(repeating: " ", count: 18)
        XCTAssertEqual(file.text, v2.replacingOccurrences(
            of: "\"due\": \"2026-11-16T18:00\",\n\(ind)\"done\": false", with: "\"due\": \"2026-11-16T18:00\",\n\(ind)\"done\": true"))
        // Its goals get no `done` written: their progress is computed.
        try Tracks.setDone(true, track: "lab", path: ["join", "smith", "meet"], in: &file.root)
        XCTAssertTrue(Tracks.isComplete(Tracks.decode(file.root)[0].node(at: ["join"])!))
        XCTAssertEqual(file.text.components(separatedBy: "\"done\": true").count - 1, 3)
        XCTAssertThrowsError(try Tracks.setDone(true, track: "lab", path: ["join"], in: &file.root)) {
            XCTAssertEqual($0 as? Tracks.EditError, .hasParts)
        }
        XCTAssertThrowsError(try Tracks.setDone(true, track: "lab", path: [], in: &file.root))

        let id = UUID()
        var fresh = try TracksFile(text: v2)
        try Tracks.setThread(id, track: "lab", path: ["programs", "p2"], in: &fresh.root)
        let k = String(repeating: " ", count: 14)
        XCTAssertEqual(fresh.text, v2.replacingOccurrences(of: "\"prompt\": \"Find program 2.\"\n",
                                                           with: "\"prompt\": \"Find program 2.\",\n\(k)\"threadId\": \"\(id.uuidString)\"\n"))
        XCTAssertEqual(Tracks.decode(fresh.root)[0].node(at: ["programs", "p2"])?.threadId, id)
    }

    func testV2RuleParsingFallbacks() throws {
        let text = """
        {"version": 2, "tracks": [{"id": "t", "title": "T", "rule": {"atLeast": 0}, "children": [
          {"id": "g", "title": "G", "children": [{"id": "x", "title": "X"}]},
          {"id": "h", "kind": "goal", "title": "H", "rule": "ANY", "children": []}]}]}
        """
        let t = try XCTUnwrap(TracksFile(text: text).tracks.first)
        XCTAssertEqual(t.root.rule, .atLeast(1), "N below 1 counts as 1")
        XCTAssertEqual(t.node(at: ["g"])?.kind, .goal, "children without `kind` make a goal")
        XCTAssertEqual(t.node(at: ["g", "x"])?.kind, .task, "no children, no kind → task")
        XCTAssertEqual(t.node(at: ["h"])?.rule, .any)
        XCTAssertTrue(t.node(at: ["h"])!.isCheckable)
        XCTAssertEqual(t.group, "active")
    }

    func testDueDates() {
        XCTAssertEqual(Tracks.dueDate("2026-11-16T19:00", calendar: cal), at(16, 19))
        // A date alone is due until the end of that day.
        XCTAssertEqual(Tracks.dueDate("2026-11-16", calendar: cal), at(17, 0).addingTimeInterval(-1))
        XCTAssertEqual(Tracks.dueDate("2026-11-16T19:00:00Z", calendar: cal), at(16, 11))
        XCTAssertNil(Tracks.dueDate("soon", calendar: cal))
        XCTAssertNil(Tracks.dueDate(nil, calendar: cal))

        let now = at(16, 12)
        XCTAssertTrue(Tracks.isOverdue(due: "2026-11-15T23:15", done: false, now: now, calendar: cal))
        XCTAssertFalse(Tracks.isOverdue(due: "2026-11-15T23:15", done: true, now: now, calendar: cal))
        XCTAssertFalse(Tracks.isOverdue(due: "2026-11-16", done: false, now: now, calendar: cal))
        XCTAssertTrue(Tracks.isOverdue(due: "2026-11-15", done: false, now: now, calendar: cal))
        XCTAssertTrue(Tracks.isDueToday(due: "2026-11-16", done: false, now: now, calendar: cal))
        XCTAssertTrue(Tracks.isDueToday(due: "2026-11-16T19:00", done: false, now: now, calendar: cal))
        XCTAssertFalse(Tracks.isDueToday(due: "2026-11-16T09:00", done: false, now: now, calendar: cal)) // overdue instead
        XCTAssertFalse(Tracks.isDueToday(due: "2026-11-17T09:00", done: false, now: now, calendar: cal))
        XCTAssertEqual(Tracks.daysLeft(Track(goalDate: "2026-12-09", root: .goal("x", "x", [])), now: now, calendar: cal), 23)
    }

    func testUpdateReadsFreshFileAndWritesAtomically() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tracks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("tracks.json")
        try sample.write(to: url, atomically: true, encoding: .utf8)
        _ = try Tracks.load(url) // what the app had in memory
        // Another thread edits the file meanwhile.
        try sample.replacingOccurrences(of: "fine", with: "great").write(to: url, atomically: true, encoding: .utf8)
        let after = try Tracks.update(url) { try Tracks.setDone(true, track: "cs", path: ["ps8", "q1"], in: &$0) }
        XCTAssertEqual(after.tracks[0].standing, "Midterm 90.5/90 — great", "the other edit survives")
        XCTAssertTrue(after.tracks[0].node(at: ["ps8", "q1"])?.done == true)
        // A no-op change doesn't touch the file.
        let mtime = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        Thread.sleep(forTimeInterval: 0.02)
        try Tracks.update(url) { try Tracks.setDone(true, track: "cs", path: ["ps8", "q1"], in: &$0) }
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, mtime)
    }

    /// `TRACKS_FILE=<path> swift test --filter TracksTests`: a real tracks file reads and writes back byte for byte.
    func testRealFileRoundTrips() throws {
        guard let path = ProcessInfo.processInfo.environment["TRACKS_FILE"] else { throw XCTSkip("set TRACKS_FILE") }
        let text = try String(contentsOfFile: path, encoding: .utf8)
        let file = try TracksFile(text: text)
        XCTAssertEqual(file.text, text)
        XCTAssertFalse(file.tracks.isEmpty)
        // What the morning text would say at 9:45 tomorrow.
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!
        print(Tracks.morningText(file.tracks, now: tomorrow.addingTimeInterval(9 * 3600 + 45 * 60)) ?? "(no text)")
        for t in file.tracks { print("\(t.name): \(Int((Tracks.progress(t) * 100).rounded()))%") }
    }

    // MARK: Morning text

    func testMorningIsDue() {
        let at945 = 9 * 60 + 45
        XCTAssertFalse(Tracks.morningIsDue(now: at(16, 9, 44), minute: at945, lastSent: nil, calendar: cal))
        XCTAssertTrue(Tracks.morningIsDue(now: at(16, 9, 45), minute: at945, lastSent: nil, calendar: cal))
        // Asleep at 9:45: the first tick later that morning sends it…
        XCTAssertTrue(Tracks.morningIsDue(now: at(16, 13, 10), minute: at945, lastSent: at(15, 9, 45), calendar: cal))
        // …but not from 3 PM on.
        XCTAssertFalse(Tracks.morningIsDue(now: at(16, 15, 0), minute: at945, lastSent: nil, calendar: cal))
        // Once a day.
        XCTAssertFalse(Tracks.morningIsDue(now: at(16, 10), minute: at945, lastSent: at(16, 9, 46), calendar: cal))
        XCTAssertTrue(Tracks.morningIsDue(now: at(17, 9, 50), minute: at945, lastSent: at(16, 9, 46), calendar: cal))
    }

    func testMorningText() throws {
        var t = try v1Track()
        // At 9:45 on the 16th: Q1 (due the 15th, 23:15) is overdue; Final has no tasks and isn't due yet.
        t.root.children[1].children.append(.task("q3", "Q3", due: "2026-11-16T19:00"))
        t.root.children[1].children.append(.task("q4", "Q4", due: "2026-11-16"))
        t.root.children[2].children = [.task("r", "Review sheet", owner: "claude", prompt: "Make one"),
                                       .task("s", "Started", owner: "claude", prompt: "x", threadId: UUID()),
                                       .task("n", "No prompt", owner: "draft")]
        let text = try XCTUnwrap(Tracks.morningText([t], now: at(16, 9, 45), calendar: cal))
        let lines = text.components(separatedBy: "\n")
        XCTAssertTrue(lines[0].hasPrefix("Tracks · "))
        XCTAssertEqual(lines[1], "⚠️ 1 overdue:")
        XCTAssertEqual(lines[2], "1. Q1 (CS 1)")
        XCTAssertEqual(lines[3], "📅 Due today:")
        XCTAssertTrue(lines[4].hasSuffix("Q3 (CS 1)") && lines[4].contains("7:00"), lines[4])
        XCTAssertEqual(lines[5], "3. Q4 (CS 1)", "a date-only due has no time")
        XCTAssertEqual(lines[6], "✨ Claude can start: Review sheet", "not ones with a thread or without a prompt")
        XCTAssertEqual(lines[7], "One click each on the Tracks page.")
        XCTAssertEqual(lines.count, 9)
        XCTAssertEqual(lines[8], "Reply: done 1 · snooze 1 thu · ? for more")

        var parked = t
        parked.group = "parked"
        XCTAssertNil(Tracks.morningText([parked], now: at(16, 9, 45), calendar: cal))
        XCTAssertNil(Tracks.morningText([Track(root: .goal("x", "x", [.task("m", "m", done: true)]))],
                                        now: at(16, 9, 45), calendar: cal))
    }

    func testMorningTextCapsLongLists() {
        let tasks = (1...6).map { TrackNode.task("o\($0)", "Old \($0)", due: "2026-11-1\($0)T08:00") }
            + (1...5).map { TrackNode.task("t\($0)", "Today \($0)", due: "2026-11-16T1\($0):00") }
            + (1...4).map { TrackNode.task("c\($0)", "C\($0)", owner: "claude", prompt: "p") }
        let t = Track(name: "X", root: .goal("x", "X", tasks))
        let text = Tracks.morningText([t], now: at(16, 9, 45), calendar: cal) ?? ""
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 12)
        XCTAssertEqual(lines[1], "⚠️ 6 overdue:")
        XCTAssertEqual(lines[2], "1. Old 1 (X)", "most overdue first")
        XCTAssertTrue(lines[4].hasSuffix("(+3 more)"))
        XCTAssertTrue(lines[8].hasSuffix("(+2 more)"))
        XCTAssertEqual(lines[9], "✨ Claude can start: C1; C2; C3 (+1 more)")
    }

    func testPrompts() throws {
        let url = URL(fileURLWithPath: "/data/tracks/tracks.json")
        for version in [1, 2] {
            let p = Tracks.threadPrompt(file: url, version: version)
            XCTAssertTrue(p.contains(url.path) && p.contains("done: true") && p.contains("Tracks: checked off"))
            XCTAssertFalse(p.contains("update tracks"), "no longer waits to be asked")
            XCTAssertLessThan(p.count, 1500, "it's in every system prompt")
            XCTAssertTrue(Tracks.loopPrompt(file: url, version: version).contains(LoopMarkers.nothingToDo))
        }
        let p2 = Tracks.threadPrompt(file: url, version: 2)
        XCTAssertTrue(p2.contains("id path") && p2.contains("children") && p2.contains("atLeast"))
        XCTAssertTrue(Tracks.threadPrompt(file: url, version: 1).contains("milestone"))
        let t = try XCTUnwrap(TracksFile(text: v2).tracks.first)
        let ref = Tracks.taskReference(track: t, path: ["join", "smith", "email"])
        XCTAssertTrue(ref.contains("`lab` › `join` › `smith` › `email`"), ref)
    }
}
