import XCTest
@testable import AutomateCore

final class SchedulerTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    /// Tue Nov 17 2026, 9:00.
    lazy var now = at(17, 9)

    func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))! }
    func ev(_ id: String, _ title: String, _ s: Date, _ e: Date, desc: String = "", allDay: Bool = false, declined: Bool = false) -> CalendarEvent {
        CalendarEvent(id: id, title: title, start: s, end: e, allDay: allDay, description: desc, declined: declined)
    }
    func fmt(_ intervals: [(Date, Date)]) -> [String] {
        let f = DateFormatter(); f.timeZone = cal.timeZone; f.dateFormat = "d HH:mm"
        let t = DateFormatter(); t.timeZone = cal.timeZone; t.dateFormat = "HH:mm"
        return intervals.map { f.string(from: $0.0) + "-" + t.string(from: $0.1) }
    }
    var rules: SchedulerRules { SchedulerRules() }

    // MARK: Effort

    func testEffortGuesses() {
        func e(_ t: String, est: Int? = nil, type: String? = nil) -> Effort {
            var n = TrackNode.task("x", t); n.estimate = est; n.workType = type
            return Scheduler.effort(n)
        }
        XCTAssertEqual(e("Redo PS6 written from solutions"), Effort(minutes: 90, kind: .deep, guessed: true, kindGuessed: true))
        XCTAssertEqual(e("Email Kim your topic").kind, .admin)
        XCTAssertEqual(e("Email Kim your topic").minutes, 30)
        XCTAssertEqual(e("Take the final").kind, .moment)
        XCTAssertEqual(e("Email the TA about the review session").kind, .admin, "the leading verb decides")
        XCTAssertEqual(e("Call Aunt Mary").kind, .moment)
        XCTAssertEqual(e("Tutoring session with Alex").kind, .moment)
        XCTAssertEqual(e("Final prep").kind, .deep, "prep is work, not the event")
        XCTAssertEqual(e("Buy the external SSD").kind, .errand)
        XCTAssertEqual(e("Lab says yes").minutes, 60, "unknown words: deep, 60")
        XCTAssertEqual(e("Lab says yes", est: 120, type: "admin"), Effort(minutes: 120, kind: .admin, guessed: false, kindGuessed: false))
        XCTAssertNil(Scheduler.guessKind("Lab says yes"))
    }

    // MARK: Free time

    func testFreeIntervalsWindowBufferMealsAndPast() {
        let events = [ev("a", "Class", at(18, 14), at(18, 15))]
        XCTAssertEqual(fmt(Scheduler.freeIntervals(day: at(18, 0), events: events, rules: rules, now: now, calendar: cal)),
                       ["18 10:00-12:00", "18 12:45-13:45", "18 15:15-18:30", "18 19:15-00:30"],
                       "10:00 to 00:30, minus lunch, the class ± 15 min, dinner")
        XCTAssertEqual(fmt(Scheduler.freeIntervals(day: at(17, 0), events: [], rules: rules, now: at(17, 16, 5), calendar: cal)),
                       ["17 16:15-18:30", "17 19:15-00:30"], "the past is gone (rounded up to the quarter hour)")
        let dayOff = ev("t", "Thanksgiving: family day, no work", at(18, 0), at(19, 0), allDay: true)
        XCTAssertTrue(Scheduler.freeIntervals(day: at(18, 0), events: [dayOff], rules: rules, now: now, calendar: cal).isEmpty)
        let marker = ev("m", "DEADLINE: Acme closes", at(18, 0), at(19, 0), allDay: true)
        let declined = ev("d", "Meeting", at(18, 10), at(18, 11), declined: true)
        XCTAssertEqual(Scheduler.freeIntervals(day: at(18, 0), events: [marker, declined], rules: rules, now: now, calendar: cal).count, 3,
                       "all-day markers and declined events don't take time")
        var early = rules; early.dayStart = 9 * 60; early.dayEnd = 23 * 60
        XCTAssertEqual(fmt(Scheduler.freeIntervals(day: at(18, 0), events: [], rules: early, now: now, calendar: cal)).last, "18 19:15-23:00",
                       "an end after the start is the same day")
    }

    // MARK: Planning

    func track(_ kids: [TrackNode], due: String? = nil) -> Track {
        Track(name: "CS", vision: "v", goalDate: "2026-12-09", root: .goal("cs", "CS", due: due, kids))
    }

    func testPlanPlacesDeepAdminAndOverdue() {
        var proof = TrackNode.task("ps", "Write PS9 proofs", due: "2026-11-22T13:00")
        proof.estimate = 120
        let email = TrackNode.task("email", "Email Kim your topic", due: "2026-11-20")
        let late = TrackNode.task("q1", "Q1 Designing CFGs", due: "2026-11-15T23:15")
        let tr = track([.goal("ps8", "PS8 submitted", due: "2026-11-20T13:00", [late]), proof, email])
        let events = [ev("c", "Class", at(17, 10), at(17, 12))]
        let (plan, unplaced) = Scheduler.plan(tracks: [tr], events: events, rules: rules, now: now, calendar: cal)
        XCTAssertTrue(unplaced.isEmpty)
        let q1 = plan.first { $0.address == "cs/ps8/q1" }!
        XCTAssertTrue(q1.overdue)
        XCTAssertEqual(q1.start, at(17, 12, 45), "overdue: the earliest slot (after class + buffer and lunch), morning allowed")
        XCTAssertEqual(q1.deadline, at(20, 13), "…but before the goal it's part of is due")
        let ps = plan.first { $0.address == "cs/ps" }!
        XCTAssertGreaterThanOrEqual(cal.component(.hour, from: ps.start), 13, "deep work in the afternoon/evening")
        XCTAssertEqual(ps.end.timeIntervalSince(ps.start), 120 * 60)
        XCTAssertLessThanOrEqual(ps.end, at(21, 13), "a day before its due")
        let em = plan.first { $0.address == "cs/email" }!
        XCTAssertEqual(em.end.timeIntervalSince(em.start), 30 * 60)
        XCTAssertEqual(em.effort.kind, .admin)
        // Nothing overlaps (with buffers).
        let sorted = plan.sorted { $0.start < $1.start }
        for (a, b) in zip(sorted, sorted.dropFirst()) { XCTAssertLessThanOrEqual(a.end.addingTimeInterval(15 * 60), b.start) }
    }

    func testPlanSkipsWhatItShould() {
        var waiting = TrackNode.task("w", "Write reply after Sam answers", due: "2026-11-20")
        waiting.status = .waiting(who: "Sam", until: "2026-11-30")
        var planned = TrackNode.task("p", "Write the essay", due: "2026-11-20")
        planned.plannedEvent = PlannedEvent(id: "e1", start: at(18, 14), end: at(18, 15))
        let blocked = { var n = TrackNode.task("b", "Draft slides", due: "2026-11-20"); n.after = ["cs/p"]; return n }()
        var short = TrackNode.task("s", "Email Jon", due: "2026-11-20"); short.estimate = 15
        let claude = TrackNode.task("c", "Research labs", owner: "claude", due: "2026-11-20")
        let exam = TrackNode.task("x", "Take the final", due: "2026-11-20T15:00")
        let far = TrackNode.task("f", "Write the term paper", due: "2026-12-20")
        let skipped = TrackNode.task("k", "Study vocab", due: "2026-11-20")
        let tr = track([waiting, planned, blocked, short, claude, exam, far, skipped])
        let (plan, _) = Scheduler.plan(tracks: [tr], events: [], rules: rules, now: now, skip: ["cs/k"], calendar: cal)
        XCTAssertEqual(plan.map(\.address), ["cs/x"], "waiting, already planned, blocked, under 30 min, Claude's, too far off, skipped: none")
        XCTAssertEqual(plan.first?.moment, true, "a moment isn't planned as work: its own time is suggested as an event")
        XCTAssertEqual(plan.first?.start, at(20, 15))
    }

    func testPlanDailyCapAndDueDayFallback() {
        // Five 3-hour tasks due Thu: at most 3 blocks / 300 min a day, so they spread out.
        let tasks = (1...5).map { i -> TrackNode in var n = TrackNode.task("t\(i)", "Write part \(i)", due: "2026-11-24"); n.estimate = 180; return n }
        let (plan, _) = Scheduler.plan(tracks: [track(tasks)], events: [], rules: rules, now: now, calendar: cal)
        let perDay = Dictionary(grouping: plan) { cal.startOfDay(for: $0.start) }
        XCTAssertTrue(perDay.values.allSatisfy { $0.reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) } <= 300 || $0.count == 1 })
        XCTAssertEqual(plan.count, 5)
        // Due tomorrow at 13:00 with today full: no room a day early → on the due day, marked.
        var t = TrackNode.task("d", "Write the memo", due: "2026-11-18T23:00"); t.estimate = 60
        let full = [ev("all", "Busy", at(17, 9), at(18, 1))]
        let (p2, _) = Scheduler.plan(tracks: [track([t])], events: full, rules: rules, now: now, calendar: cal)
        XCTAssertEqual(p2.first?.onDueDay, true)
        XCTAssertEqual(cal.component(.day, from: p2.first!.start), 18)
        // And with no room at all: unplaced, with the reason.
        let fuller = [ev("all", "Busy", at(17, 9), at(19, 1))]
        let (p3, u3) = Scheduler.plan(tracks: [track([t])], events: fuller, rules: rules, now: now, calendar: cal)
        XCTAssertTrue(p3.isEmpty)
        XCTAssertTrue(u3.first?.reason.hasPrefix("no free 1 h slot before") == true, u3.first?.reason ?? "")
    }

    func testMoments() {
        func kind(_ t: String) -> Effort.Kind? { Scheduler.guessKind(t) }
        for t in ["Ask Kim which zeros can be made up", "Get the date from Kim", "Reading quiz + show-and-tell",
                  "Ask Prof. Lee what can be made up", "Attend the career fair", "Interview with Stripe", "Present",
                  "Tutoring session with Alex", "Take the final"] {
            XCTAssertEqual(kind(t), .moment, t)
        }
        XCTAssertEqual(kind("Final prep"), .deep)
        XCTAssertEqual(kind("Email the TA about the review session"), .admin)
        XCTAssertEqual(kind("Review for the exam"), .deep)
        XCTAssertEqual(Effort.Kind(workType: "event"), .moment, "the old name")
        // A due time at a real event's start makes it a moment; one at his own work block doesn't.
        let n = TrackNode.task("g", "Get the date", due: "2026-11-18T15:00")
        XCTAssertEqual(Scheduler.effort(n, events: [ev("c", "HIST 101", at(18, 15), at(18, 16, 20))]).kind, .moment)
        XCTAssertEqual(Scheduler.effort(n, events: [ev("w", "Work", at(18, 15), at(18, 16), desc: "#lifeplan #school")]).kind, .admin)
        XCTAssertEqual(Scheduler.effort(n, events: [ev("c", "HIST 101", at(25, 15), at(25, 16, 20))]).kind, .moment,
                       "the same weekday and time a week later (a weekly class)")
        XCTAssertEqual(Scheduler.effort(TrackNode.task("c", "Worksheet #3", due: "2026-11-18T15:00"),
                                        events: [ev("c", "HIST 101", at(18, 15), at(18, 16, 20))]).kind, .deep,
                       "work handed in at class time is still work")
        // Never planned; once passed: Did it happen?
        let ask = TrackNode.task("ask", "Ask Kim which zeros can be made up", due: "2026-11-16T10:30")
        let (plan, _) = Scheduler.plan(tracks: [track([ask])], events: [], rules: rules, now: now, calendar: cal)
        XCTAssertTrue(plan.isEmpty, "an overdue moment isn't rescheduled")
        XCTAssertEqual(Scheduler.passedMoments(tracks: [track([ask])], events: [], now: now, calendar: cal).map(\.address), ["cs/ask"])
        // A moment already on the calendar isn't suggested again.
        let tut = TrackNode.task("tut", "Tutoring session with Alex", due: "2026-11-19T16:00")
        XCTAssertTrue(Scheduler.plan(tracks: [track([tut])], events: [ev("e", "Spanish tutoring", at(19, 16), at(19, 16, 30))], rules: rules, now: now, calendar: cal).0.isEmpty)
    }

    func testAdminNotAfterMidnight() {
        var t = TrackNode.task("e", "Email the TA", due: "2026-11-18T12:00"); t.estimate = 30
        let busy = [ev("b", "Busy", at(17, 9), at(17, 23, 45))]
        let (plan, _) = Scheduler.plan(tracks: [track([t])], events: busy, rules: rules, now: now, calendar: cal)
        XCTAssertNotEqual(plan.first?.start, at(18, 0), "not 00:00–00:30")
        XCTAssertEqual(plan.first?.start, at(18, 10))
    }

    // MARK: Capacity

    func testCapacity() {
        // 10 h of PS work due Thu 1 PM; Tue and Wed mostly busy with non-work events.
        let tasks = (1...5).map { i -> TrackNode in var n = TrackNode.task("q\(i)", "Write Q\(i)"); n.estimate = 120; return n }
        let tr = track([.goal("ps", "PS8 submitted", due: "2026-11-19T13:00", tasks)])
        let busy = [ev("a", "Flight", at(17, 10), at(17, 22)), ev("b", "Retreat", at(18, 10), at(18, 23, 30))]
        let w = Scheduler.capacity(tracks: [tr], events: busy, rules: rules, now: now, calendar: cal)
        let ps = w.first { $0.address == "cs/ps" }
        XCTAssertNotNil(ps)
        XCTAssertEqual(ps?.neededMinutes, 600)
        XCTAssertTrue(ps!.freeMinutes < 600)
        XCTAssertTrue(ps!.text.hasPrefix("CS 'PS8 submitted' needs ~10 h, "), ps!.text)
        XCTAssertTrue(ps!.suggestion.contains("Write Q") || ps!.suggestion.contains("due date"))
        XCTAssertTrue(w.contains { $0.isOverall }, "and the overall line")
        // The same day blocks tagged #school are time for the work: it fits.
        let work = busy.map { var e = $0; e.description = "#lifeplan #school"; return e }
        XCTAssertTrue(Scheduler.capacity(tracks: [tr], events: work, rules: rules, now: now, calendar: cal).isEmpty)
        // Time already planned for a task counts as done.
        var planned = tr
        for i in 0..<5 { planned.root.children[0].children[i].plannedEvent = PlannedEvent(id: "e\(i)", start: at(18, 10 + i * 2), end: at(18, 12 + i * 2)) }
        XCTAssertTrue(Scheduler.capacity(tracks: [planned], events: busy, rules: rules, now: now, calendar: cal).isEmpty)
    }

    func testCapacityTextAndOverdue() {
        let late = (1...6).map { i -> TrackNode in var n = TrackNode.task("l\(i)", "Write L\(i)", due: "2026-11-16"); n.estimate = 180; return n }
        let next = { var n = TrackNode.task("n", "Write N", due: "2026-11-18T12:00"); n.estimate = 60; return n }()
        let w = Scheduler.capacity(tracks: [track(late + [next])], events: [], rules: rules, now: now, calendar: cal)
        let overall = w.first!
        XCTAssertTrue(overall.isOverall)
        XCTAssertTrue(overall.suggestion.hasPrefix("6 overdue tasks (~18 h) count as due now"), overall.suggestion)
        XCTAssertTrue(overall.text.hasPrefix("~19 h of work is due by Wed, Nov 18"), overall.text)
    }

    // MARK: Sync

    func testSync() {
        var a = TrackNode.task("a", "Moved", due: "2026-11-30"); a.plannedEvent = PlannedEvent(id: "e1", start: at(18, 14), end: at(18, 15))
        var b = TrackNode.task("b", "Deleted"); b.plannedEvent = PlannedEvent(id: "e2", start: at(19, 14), end: at(19, 15))
        var c = TrackNode.task("c", "Ended"); c.plannedEvent = PlannedEvent(id: "e3", start: at(16, 14), end: at(16, 15))
        var d = TrackNode.task("d", "Out of range"); d.plannedEvent = PlannedEvent(id: "e4", start: at(30, 14), end: at(30, 15))
        var e = TrackNode.task("e", "Done already", done: true); e.plannedEvent = PlannedEvent(id: "e5", start: at(16, 10), end: at(16, 11))
        var f = TrackNode.task("f", "Same"); f.plannedEvent = PlannedEvent(id: "e6", start: at(20, 14), end: at(20, 15))
        let snap = CalendarSnapshot(events: [ev("e1", "Moved", at(18, 16), at(18, 17)), ev("e3", "Ended", at(16, 14), at(16, 15)),
                                             ev("e6", "Same", at(20, 14), at(20, 15))],
                                    fetchedAt: now, from: at(16, 0), to: at(30, 0))
        let changes = Scheduler.sync(tracks: [track([a, b, c, d, e, f])], snapshot: snap, now: now)
        XCTAssertEqual(changes, [.moved(address: "cs/a", start: at(18, 16), end: at(18, 17)),
                                 .deleted(address: "cs/b"),
                                 .passed(address: "cs/c", title: "Ended", end: at(16, 15))],
                       "outside the range read nothing is concluded; done tasks are left alone")
    }

    // MARK: Linking existing blocks

    func testLifeplanLinks() {
        let tasks: [TrackNode] = [.task("q4", "Q4 Programming Search", due: "2026-11-17T13:00"),
                                  .task("q5", "Q5 Executable flow", due: "2026-11-17T22:30"),
                                  .task("w13", "Weeks 1–3 entries", due: "2026-11-17T20:00"),
                                  .task("w45", "Weeks 4–5 entries", due: "2026-11-21T10:30"),
                                  .task("prob", "Problems", due: "2026-11-23"),
                                  .task("late", "Journal corrections", due: "2026-11-18")]
        let events = [ev("1", "Algorithms PS8: Q4 Programming Graph Search (autograded)", at(17, 13), at(17, 16), desc: "#lifeplan #school"),
                      ev("2", "Algorithms PS8: Q5 Executable Flow Networks", at(17, 22, 30), at(18, 0), desc: "#lifeplan"),
                      ev("3", "HIST: Reading log catch-up, Weeks 1-3", at(17, 20), at(17, 22, 30), desc: "#lifeplan #school"),
                      ev("4", "HIST: Reading log catch-up, Weeks 1-5", at(21, 10, 30), at(21, 12), desc: "#lifeplan #school"),
                      ev("5", "Algorithms PS9: problems", at(23, 11), at(23, 13), desc: "#lifeplan #school"),
                      ev("6", "Spanish: Journal corrections", at(19, 20), at(19, 21), desc: "#lifeplan"),
                      ev("7", "Q4 Programming Search again", at(16, 13), at(16, 14), desc: "#lifeplan"),
                      ev("8", "Q5 Executable flow", at(17, 23), at(18, 0), desc: "automate://track/cs/q5 #tracks")]
        let links = Scheduler.lifeplanLinks(tracks: [track(tasks)], events: events, now: now)
        XCTAssertEqual(links.map { "\($0.address)←\($0.event.id)" }, ["cs/q4←1", "cs/w13←3", "cs/q5←2"],
                       "2+ words and 2/3 of them; numbers count; one-word titles, blocks after the due, past blocks and Automate's own aren't linked")
    }

    func testLifeplanLinksBestMatchAndTies() {
        let tasks: [TrackNode] = [.task("comp", "Essay #2 (timed)", due: "2026-11-17T17:30"),
                                  .task("submit", "Submit Acme AI (after the founder DM)", due: "2026-11-20"),
                                  .task("dm", "DM the founder (Acme AI) before submitting Acme", owner: "draft", due: "2026-11-20"),
                                  .task("prep", "Final prep", due: "2026-11-30"),
                                  .task("vocab", "Vocab units 5–7", due: "2026-11-30")]
        let events = [ev("s", "Spanish: study for Essay #2", at(17, 16, 30), at(17, 17, 30), desc: "#lifeplan #school"),
                      ev("c", "Spanish: Essay #2 (timed, on Canvas, due tonight)", at(17, 17, 30), at(17, 18), desc: "#lifeplan #school"),
                      ev("d", "To-do: DM the founder (Acme AI) before submitting Acme", at(17, 20), at(17, 20, 15), desc: "#lifeplan"),
                      ev("v1", "Spanish final prep: verbs", at(23, 13, 30), at(23, 14, 30), desc: "#lifeplan #school"),
                      ev("v2", "Spanish final prep: vocab units 5-7", at(24, 13, 30), at(24, 14, 30), desc: "#lifeplan #school"),
                      ev("v3", "Spanish final prep: grammar", at(25, 13, 30), at(25, 14, 30), desc: "#lifeplan #school")]
        let links = Scheduler.lifeplanLinks(tracks: [track(tasks)], events: events, now: now)
        XCTAssertEqual(Set(links.map { "\($0.address)←\($0.event.id)" }), ["cs/comp←c", "cs/dm←d", "cs/vocab←v2"],
                       "the closest block wins; a block goes to the task it names; tied candidates link nothing")
    }

    // MARK: Google JSON, prompts, results

    func testParseGoogleEvents() throws {
        let json = """
        {"events": [
          {"id": "a", "summary": "Class", "start": {"dateTime": "2026-11-18T10:30:00-08:00"}, "end": {"dateTime": "2026-11-18T11:20:00-08:00"}},
          {"id": "b", "summary": "Thanksgiving: family day, no work", "start": {"date": "2026-11-26"}, "end": {"date": "2026-11-27"}, "description": "#lifeplan"},
          {"id": "c", "summary": "Party", "start": {"dateTime": "2026-11-18T20:00:00-08:00"}, "end": {"dateTime": "2026-11-18T22:00:00-08:00"},
           "attendees": [{"email": "x@y", "self": true, "responseStatus": "declined"}]},
          {"id": "d", "status": "cancelled", "summary": "Gone", "start": {"dateTime": "2026-11-18T10:00:00-08:00"}, "end": {"dateTime": "2026-11-18T11:00:00-08:00"}}
        ]}
        """
        let events = try XCTUnwrap(Scheduler.parseGoogleEvents(Data(json.utf8), calendar: cal))
        XCTAssertEqual(events.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(events[0].start, at(18, 10, 30))
        XCTAssertTrue(events[1].allDay && events[1].isDayOff && events[1].isBusy && events[1].isLifeplan)
        XCTAssertEqual(events[1].start, at(26, 0))
        XCTAssertTrue(events[2].declined && !events[2].isBusy)
        XCTAssertNil(Scheduler.parseGoogleEvents(Data("{}".utf8)))
        // A big result the CLI saved to a file.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cal-\(UUID().uuidString).txt")
        try json.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(Scheduler.eventsFromToolResult("Error: result exceeds maximum allowed tokens. Output has been saved to \(file.path).\nFormat: JSON")?.count, 3)
        XCTAssertNil(Scheduler.eventsFromToolResult("Error: no calendar access"))
    }

    func testPromptsAndWrittenIds() throws {
        let fetch = Scheduler.fetchPrompt(from: at(17, 0), days: 3, calendar: cal)
        XCTAssertTrue(fetch.contains("- startTime 2026-11-17T00:00:00, endTime 2026-11-18T00:00:00"))
        XCTAssertTrue(fetch.contains("never create, change or") && fetch.components(separatedBy: "- startTime").count == 4)
        let item = Scheduler.WriteItem(key: "k1", title: "Write PS9 proofs", start: at(18, 14), end: at(18, 16),
                                       description: Scheduler.eventDescription(why: "CS › PS9 › Write PS9 proofs", address: "cs/ps9/proofs"),
                                       colorId: "3")
        let p = Scheduler.writePrompt([item], calendar: cal)
        XCTAssertTrue(p.contains("notificationLevel \"NONE\"") && p.contains("no attendees") && p.contains("never change or delete"))
        XCTAssertTrue(p.contains("\"startTime\":\"2026-11-18T14:00:00\"") && p.contains("automate://track/cs/ps9/proofs") && p.contains("#tracks"), p)
        XCTAssertEqual(Scheduler.parseWritten(reply: "Done: [{\"key\": \"k1\", \"id\": \"ev123\"}]", toolResults: [], items: [item]), ["k1": "ev123"])
        let tool = #"{"id": "ev999", "summary": "Write PS9 proofs", "start": {"dateTime": "2026-11-18T14:00:00-08:00"}}"#
        XCTAssertEqual(Scheduler.parseWritten(reply: "ok", toolResults: [tool], items: [item]), ["k1": "ev999"], "from the create_event result")
        XCTAssertEqual(CalendarEvent(id: "x", title: "t", start: now, end: now, description: item.description).trackAddress, "cs/ps9/proofs")
    }

    func testPlannedEventInTheFile() throws {
        let p = PlannedEvent(id: "ev1", start: at(18, 14), end: at(18, 15, 30), linked: true)
        XCTAssertEqual(PlannedEvent(p.json), p)
        let text = """
        {"version": 2, "tracks": [{"id": "cs", "kind": "goal", "title": "CS", "rule": "all", "group": "school", "vision": "v", "standing": "s",
          "children": [{"id": "a", "kind": "task", "title": "Write it", "owner": "me", "done": false, "estimate": 90, "workType": "deep"}]}]}
        """
        var file = try TracksFile(text: text)
        XCTAssertEqual(file.tracks[0].node(at: ["a"])?.estimate, 90)
        XCTAssertEqual(file.tracks[0].node(at: ["a"])?.workType, "deep")
        try Tracks.setFields([("plannedEvent", p.json)], track: "cs", path: ["a"], in: &file.root)
        XCTAssertEqual(Tracks.decode(file.root)[0].node(at: ["a"])?.plannedEvent, p)
        XCTAssertEqual(TrackLint.lint(text: file.text, creating: false)[0].errors, [])
        let bad = text.replacingOccurrences(of: "\"estimate\": 90, \"workType\": \"deep\"", with: "\"estimate\": -5, \"workType\": \"thinking\", \"plannedEvent\": {\"id\": 3}")
        let errors = TrackLint.lint(text: bad, creating: false)[0].errors
        XCTAssertEqual(errors.count, 3, "\(errors)")
    }

    func testMorningTextCapacityLine() {
        let t = Track(root: .goal("x", "X", [.task("a", "A", done: true)]))
        let text = Tracks.morningText([t], now: now, calendar: cal, capacity: ["Algorithms 'Final 90%+' needs ~11 h, 9 h free before Dec 9"]) ?? ""
        XCTAssertTrue(text.contains("⏳ Doesn't fit: Algorithms 'Final 90%+' needs ~11 h, 9 h free before Dec 9"), text)
    }

    func testPatternTeachesEstimates() {
        XCTAssertTrue(TrackArchitect.pattern.contains("## 11. Say how long his tasks take"))
        XCTAssertTrue(TrackArchitect.schema.contains("\"estimate\"") && TrackArchitect.schema.contains("workType"))
    }
}
