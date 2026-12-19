import XCTest
@testable import AutomateCore

final class RouterTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    lazy var now = at(17, 9)
    func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))! }

    lazy var tracks: [Track] = {
        var waiting = TrackNode.task("email-jon", "Email Jon about the pilot", owner: "draft", done: true)
        waiting.status = .waiting(who: "Jon", until: "2026-11-16")
        var lane = TrackNode.goal("lane", "Lane", [.task("lane-apply", "Apply to Lane", done: true), .task("lane-call", "Lane call")])
        lane.status = .open
        return [Track(name: "Career", vision: "v", root: .goal("career", "Career", [
            .goal("pt", "Part-time role", rule: .any, [lane, .goal("initech", "Initech", [.task("call", "Initech call")])]),
            .goal("apps", "Applications", [.task("hooli", "Submit Hooli"), waiting]),
        ]))]
    }()

    func testExtractStripsTheBlock() {
        let text = """
        • Prof. Lee: reply about office hours (Fri)
        Internships: 2 to scout
        <router-events>
        [{"type": "rejection", "node": "career/pt/lane", "email": "Lane · Update on your application · Nov 16"},
         {"type": "bogus"}, {"type": "unmatched", "from": "Housing", "subject": "Room check", "gist": "Sign up by Fri"}]
        </router-events>
        """
        let (report, events) = Router.extract(text)
        XCTAssertEqual(report, "• Prof. Lee: reply about office hours (Fri)\nInternships: 2 to scout")
        XCTAssertEqual(events?.map(\.kind), [.rejection, .unmatched], "unknown types are skipped")
        XCTAssertNil(Router.extract("NOTHING_TO_DO").events)
        XCTAssertEqual(Router.extract("NOTHING_TO_DO\n<router-events>[]</router-events>").report, "NOTHING_TO_DO")
        XCTAssertEqual(Router.extract("x <router-events>not json</router-events>").events, nil)
    }

    func testActions() {
        func ev(_ k: Router.Event.Kind, _ node: String?, title: String? = nil, due: String? = nil, at: String? = nil) -> Router.Event {
            Router.Event(kind: k, node: node, title: title, due: due, at: at, from: nil, subject: nil, gist: nil, email: "x · y · Nov 16")
        }
        let a = Router.actions(for: [
            ev(.rejection, "career/pt/lane"),
            ev(.rejection, "career/apps/hooli"),
            ev(.nextStep, "career/pt/initech/call", title: "Initech second interview", at: "2026-11-20T15:00:00-08:00"),
            ev(.nextStep, "career/apps", title: "Do the Hooli OA", due: "2026-11-24"),
            ev(.reply, "career/apps/email-jon", title: "Send Jon the pilot terms", due: "2026-11-20"),
            ev(.confirmation, "career/apps/hooli"),
            ev(.nextStep, "career/nope", title: "x"),
        ], tracks: tracks, now: now)
        XCTAssertEqual(a[0], .drop(address: "career/pt/lane", proof: "x · y · Nov 16"), "an alternative of an any goal")
        XCTAssertEqual(a[1], .note(address: "career/apps/hooli", text: "Rejection: x · y · Nov 16"))
        guard case .file(let t, _) = a[2] else { return XCTFail("\(a[2])") }
        XCTAssertTrue(t.contains("not an alternative path"))
        XCTAssertEqual(a[3], .addTask(parent: "career/pt/initech", id: "initech-second-interview", title: "Initech second interview",
                                      due: "2026-11-20T15:00", moment: true, proof: "x · y · Nov 16"), "under the task's goal, a moment")
        XCTAssertEqual(a[4], .addTask(parent: "career/apps", id: "do-the-hooli-oa", title: "Do the Hooli OA", due: "2026-11-24",
                                      moment: false, proof: "x · y · Nov 16"))
        XCTAssertEqual(a[5], .clearWaiting(address: "career/apps/email-jon", proof: "x · y · Nov 16"))
        XCTAssertEqual(a[6], .addTask(parent: "career/apps", id: "send-jon-the-pilot-terms", title: "Send Jon the pilot terms",
                                      due: "2026-11-20", moment: false, proof: "x · y · Nov 16"))
        XCTAssertEqual(a[7], .checkOff(address: "career/apps/hooli", proof: "x · y · Nov 16"))
        guard case .file(_, let s) = a[8] else { return XCTFail() }
        XCTAssertEqual(s, "career/nope", "a node that doesn't resolve becomes a filing suggestion")
        XCTAssertEqual(a.count, 9)
    }

    func testOutlineAndPrompt() {
        let o = Router.outline(tracks)
        XCTAssertTrue(o.contains("career/pt | Part-time role [any 1 of 2]"))
        XCTAssertTrue(o.contains("career/apps/email-jon | Email Jon about the pilot [waiting on Jon until 2026-11-16]"), o)
        XCTAssertFalse(o.contains("lane-apply"), "done tasks without a wait are left out")
        let p = Router.systemPrompt()
        XCTAssertTrue(p.contains(Router.open) && p.contains("\"rejection\"") && p.contains("read-only") && p.contains("<tracks-outline>"))
    }

    func testFollowUpsAndDrafts() {
        let f = Router.dueFollowUps(tracks, now: now)
        XCTAssertEqual(f, [Router.FollowUp(address: "career/apps/email-jon", who: "Jon", title: "Email Jon about the pilot",
                                           parent: "career/apps", id: "email-jon-follow-up", second: false)])
        let task = Router.followUpTask(f[0], due: "2026-11-18")
        XCTAssertEqual(task["owner"]?.string, "draft")
        XCTAssertTrue(task["prompt"]?.string?.contains("add something new") == true)
        // Not before the wait is over; not twice.
        XCTAssertTrue(Router.dueFollowUps(tracks, now: at(16, 12)).isEmpty)
        var t2 = tracks
        t2[0].root.children[1].children.append(.task("email-jon-follow-up", "Follow up with Jon", owner: "draft"))
        XCTAssertTrue(Router.dueFollowUps(t2, now: now).isEmpty)
        // A follow-up's own wait running out: marked "second" (just cleared).
        t2[0].root.children[1].children[2].status = .waiting(who: "Jon", until: "2026-11-15")
        XCTAssertEqual(Router.dueFollowUps(t2, now: now).first?.second, true)

        XCTAssertEqual(Router.parseDraft(reply: "Done.\n{\"draftId\": \"r-123\", \"to\": \"jon@x.com\", \"subject\": \"Pilot\"}", toolResults: [])?.id, "r-123")
        XCTAssertEqual(Router.parseDraft(reply: "ok", toolResults: [#"{"id": "r-9", "message": {}}"#])?.id, "r-9")
        XCTAssertNil(Router.parseDraft(reply: "No address found.", toolResults: []))
        let d = EmailDraft(id: "r-1", to: "a@b.c", subject: "Hi", createdAt: at(17, 9))
        XCTAssertEqual(EmailDraft(d.json), d)
        XCTAssertTrue(Router.draftPrompt(title: "Email Jon", prompt: "Ask about terms", brief: "ctx").contains("never send"))
    }

    func testNudges() {
        var n = TrackNode.task("lab", "Pick up the lab kit", due: "2026-11-17T08:30")
        n.remind = true
        var d = TrackNode.task("form", "Turn in the form", due: "2026-11-17")
        d.remind = true
        let t = [Track(root: .goal("x", "X", [n, d, .task("plain", "No remind", due: "2026-11-17T08:00")]))]
        XCTAssertEqual(Router.dueNudges(t, sent: [:], now: at(17, 8, 29), calendar: cal).count, 0)
        XCTAssertEqual(Router.dueNudges(t, sent: [:], now: at(17, 8, 31), calendar: cal).map(\.address), ["x/lab"])
        XCTAssertEqual(Router.dueNudges(t, sent: [:], now: at(17, 9, 1), calendar: cal).map(\.address), ["x/lab", "x/form"], "date-only at 9:00")
        XCTAssertEqual(Router.dueNudges(t, sent: ["x/lab": "2026-11-17T08:30"], now: at(17, 9, 1), calendar: cal).map(\.address), ["x/form"])
        XCTAssertTrue(Router.dueNudges(t, sent: [:], now: at(19, 9), calendar: cal).isEmpty, "not days late")
    }

    // MARK: Text commands

    func testParse() {
        XCTAssertEqual(TextCommands.parse("done 2"), .done([2]))
        XCTAssertEqual(TextCommands.parse("Done 1, 3"), .done([1, 3]))
        XCTAssertEqual(TextCommands.parse("y 4"), .yes([4]))
        XCTAssertEqual(TextCommands.parse("n 4"), .no([4]))
        XCTAssertEqual(TextCommands.parse("snooze 3 thu"), .snooze(3, "thu"))
        XCTAssertEqual(TextCommands.parse("snooze 3"), .snooze(3, "tomorrow"))
        XCTAssertEqual(TextCommands.parse("add career: email Sam re the internship"), .add(track: "career", text: "email Sam re the internship"))
        XCTAssertEqual(TextCommands.parse("plan"), .plan)
        XCTAssertEqual(TextCommands.parse("?"), .help)
        for chat in ["done with the pset finally", "yes 2", "y", "sat english class tmrw at 3", "add milk", "snooze"] {
            XCTAssertNil(TextCommands.parse(chat), chat)
        }
    }

    func testDays() {
        // Tue Nov 17.
        XCTAssertEqual(TextCommands.day("tomorrow", now: now, calendar: cal), at(18, 0))
        XCTAssertEqual(TextCommands.day("thu", now: now, calendar: cal), at(19, 0))
        XCTAssertEqual(TextCommands.day("Tuesday", now: now, calendar: cal), at(24, 0), "today's weekday means next week")
        XCTAssertEqual(TextCommands.day("11/25", now: now, calendar: cal), at(25, 0))
        XCTAssertEqual(TextCommands.day("2026-11-30", now: now, calendar: cal), at(30, 0))
        XCTAssertNil(TextCommands.day("someday", now: now, calendar: cal))
        XCTAssertEqual(TextCommands.snoozedDue("2026-11-16T10:30", to: at(19, 0), calendar: cal), "2026-11-19T10:30")
        XCTAssertEqual(TextCommands.snoozedDue("2026-11-16", to: at(19, 0), calendar: cal), "2026-11-19")
    }

    func testNumberingMatchesTheTextHeSaw() {
        let old = SentTracksText(kind: "morning", sentAt: at(16, 9, 45), items: [NumberedItem(n: 1, address: "a/old", title: "Old", looksDoneId: nil)])
        let new = SentTracksText(kind: "morning", sentAt: at(17, 9, 45), items: [NumberedItem(n: 1, address: "a/new", title: "New", looksDoneId: nil),
                                                                                 NumberedItem(n: 2, address: "a/two", title: "Two", looksDoneId: nil)])
        XCTAssertEqual(TextCommands.item(1, in: [old, new], now: at(17, 10))?.address, "a/new", "the latest text wins")
        XCTAssertEqual(TextCommands.item(2, in: [old, new], now: at(17, 10))?.address, "a/two")
        XCTAssertNil(TextCommands.item(1, in: [old], now: at(18, 23)), "not after 36 hours")

        // The morning text numbers overdue, today and Looks-done lines in one sequence.
        let id = UUID()
        let t = Track(name: "CS", root: .goal("cs", "CS", [.task("q1", "Q1", due: "2026-11-16T23:00"), .task("q2", "Q2", due: "2026-11-17T19:00")]))
        let (text, items) = Tracks.morning([t], now: at(17, 9, 45), calendar: cal,
                                           looksDone: [TextLine(text: "Did \"Call\" happen? (CS): Was at Mon 3 PM", address: "cs/call", looksDoneId: id)])!
        XCTAssertEqual(items.map(\.n), [1, 2, 3])
        XCTAssertEqual(items.map(\.address), ["cs/q1", "cs/q2", "cs/call"])
        XCTAssertEqual(items[2].looksDoneId, id)
        XCTAssertTrue(text.contains("1. Q1 (CS)") && text.contains("3. Did \"Call\" happen?") && text.hasSuffix("Reply: done 1 · y 3 / n 3 · snooze 1 thu · ? for more"), text)
    }

    func testEveningText() {
        var a = TrackNode.task("ps", "PS9 problems", due: "2026-11-20")
        a.plannedEvent = PlannedEvent(id: "e", start: at(17, 14), end: at(17, 16))
        let b = TrackNode.task("form", "Week 9 form", due: "2026-11-17T23:59")
        var done = TrackNode.task("x", "Done one", due: "2026-11-17", done: true)
        done.plannedEvent = PlannedEvent(id: "f", start: at(17, 10), end: at(17, 11))
        let t = Track(name: "CS", root: .goal("cs", "CS", [a, b, done, .task("later", "Later", due: "2026-11-25")]))
        let (text, items) = Tracks.evening([t], now: at(17, 22, 30), calendar: cal)!
        XCTAssertEqual(items.map(\.title), ["PS9 problems", "Week 9 form"])
        XCTAssertTrue(text.contains("What did you finish today?") && text.contains("1. ") && text.contains("PS9 problems (CS)") && text.contains("2. Week 9 form (CS)"), text)
        XCTAssertNil(Tracks.evening([Track(root: .goal("x", "X", [.task("later", "Later", due: "2026-11-25")]))], now: at(17, 22, 30), calendar: cal),
                     "nothing planned today: no text")
        // Sun–Thu at 22:30, once, within 2 hours.
        let days: Set<Int> = [1, 2, 3, 4, 5]
        XCTAssertTrue(TextCommands.eveningIsDue(now: at(17, 22, 31), minute: 1350, weekdays: days, lastSent: nil, calendar: cal))
        XCTAssertFalse(TextCommands.eveningIsDue(now: at(17, 22, 0), minute: 1350, weekdays: days, lastSent: nil, calendar: cal))
        XCTAssertFalse(TextCommands.eveningIsDue(now: at(20, 22, 31), minute: 1350, weekdays: days, lastSent: nil, calendar: cal), "Friday off")
        XCTAssertFalse(TextCommands.eveningIsDue(now: at(17, 23, 0), minute: 1350, weekdays: days, lastSent: at(17, 22, 31), calendar: cal))
    }

    func testLintNewFields() {
        let ok = """
        {"id": "x", "kind": "goal", "title": "X", "rule": "all", "group": "active", "vision": "v", "standing": "s", "children": [
          {"id": "a", "kind": "task", "title": "A", "owner": "me", "due": "2026-11-20", "remind": true, "done": false},
          {"id": "b", "kind": "task", "title": "B", "owner": "draft", "done": false, "prompt": "p", "draft": {"id": "r-1", "to": "a@b.c", "subject": "s"}}]}
        """
        XCTAssertEqual(TrackLint.lint(text: ok, creating: false)[0].errors, [])
        let bad = ok.replacingOccurrences(of: "\"remind\": true", with: "\"remind\": \"yes\"").replacingOccurrences(of: "\"draft\": {\"id\": \"r-1\"", with: "\"draft\": {\"x\": \"r-1\"")
        XCTAssertEqual(TrackLint.lint(text: bad, creating: false)[0].errors.count, 2)
        XCTAssertTrue(LoopDefinition.parse(text: "---\nname: M\nrouter: true\n---\nx", fileURL: URL(fileURLWithPath: "/tmp/m.md")).router)
    }
}

/// `ROUTER_LIVE=<tracks.json> swift test --filter RouterLiveTests`: the outline the router would get. Read-only.
final class RouterLiveTests: XCTestCase {
    func testLiveOutline() throws {
        guard let path = ProcessInfo.processInfo.environment["ROUTER_LIVE"] else { throw XCTSkip("set ROUTER_LIVE") }
        let o = Router.outline(try Tracks.load(URL(fileURLWithPath: path)).tracks)
        print("OUTLINE lines=\(o.split(separator: "\n").count) chars=\(o.count)")
        print(o.split(separator: "\n").prefix(6).map { "OUTLINE " + $0 }.joined(separator: "\n"))
        print(o.split(separator: "\n").filter { $0.contains("[waiting") }.map { "WAITING " + $0 }.joined(separator: "\n"))
    }
}
