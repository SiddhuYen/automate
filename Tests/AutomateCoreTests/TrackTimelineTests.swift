import XCTest
@testable import AutomateCore

final class TrackTimelineTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    /// Tue Nov 17 2026, 9:00.
    lazy var now = at(17, 9)
    func at(_ d: Int, _ h: Int, _ m: Int = 0, month: Int = 11) -> Date {
        cal.date(from: DateComponents(year: 2026, month: month, day: d, hour: h, minute: m))!
    }

    func track() -> Track {
        var planned = TrackNode.task("planned", "Write the essay", due: "2026-11-20")
        planned.plannedEvent = PlannedEvent(id: "b", start: at(19, 19, 15), end: at(19, 20, 15))
        var plannedLate = TrackNode.task("late-block", "Proofread", due: "2026-11-18T12:00")
        plannedLate.plannedEvent = PlannedEvent(id: "c", start: at(18, 20), end: at(18, 21)) // after its due: due wins
        var passedBlock = TrackNode.task("passed", "Revise", due: "2026-11-21")
        passedBlock.plannedEvent = PlannedEvent(id: "d", start: at(16, 14), end: at(16, 15)) // block passed: due wins
        var waiting = TrackNode.task("wait", "Hear back", due: "2026-11-18")
        waiting.status = .waiting(who: "Jon", until: "2026-11-30")
        var dropped = TrackNode.task("dropped", "Old idea", due: "2026-11-18")
        dropped.status = .dropped
        return Track(name: "Algorithms", root: .goal("cs", "Algorithms", [
            .goal("ps", "Problem sets", [
                .goal("ps8", "PS8 submitted", [.task("q1", "Q1", due: "2026-11-15T23:15"),
                                               .task("q4", "Q4", due: "2026-11-17T13:00"),
                                               .task("q2", "Q2", due: "2026-11-17"),
                                               .task("q3", "Q3", due: "2026-11-17T10:00", done: true)]),
                planned, plannedLate, passedBlock]),
            .goal("labs", "A lab", rule: .any, [.task("yes", "Lab says yes", done: true), .task("other", "Ask the other lab", due: "2026-11-19T15:00")]),
            .task("final", "Take the final", due: "2026-12-09T15:30"),
            .task("ask", "Ask the TA in section", due: "2026-11-18T15:30"),
            .task("someday", "Read the textbook"),
            waiting, dropped,
        ]))
    }

    func testEntriesLabelsAndFilters() {
        let e = TrackTimeline.entries([track()], now: now, calendar: cal)
        let ids = Set(e.map { $0.path.last! })
        XCTAssertFalse(ids.contains("q3"), "done: off by default")
        XCTAssertFalse(ids.contains("other"), "under a met any goal: off by default")
        XCTAssertFalse(ids.contains("dropped"), "dropped: never")
        XCTAssertTrue(ids.contains("wait"), "waiting stays, greyed")
        XCTAssertEqual(e.first { $0.path.last == "wait" }?.hold, .waiting(who: "Jon", until: "2026-11-30"))
        let q1 = e.first { $0.path.last == "q1" }!
        XCTAssertEqual(q1.subTrack, "Problem sets")
        XCTAssertEqual(q1.parent, "PS8 submitted")
        XCTAssertEqual(q1.subTrackIndex, 0)
        let essay = e.first { $0.path.last == "planned" }!
        XCTAssertEqual(essay.parent, nil, "the parent is the sub-goal itself: shown once")
        XCTAssertNil(e.first { $0.path.last == "final" }?.subTrack, "directly under the track: no label")
        XCTAssertTrue(e.first { $0.path.last == "ask" }!.moment)

        let all = TrackTimeline.entries([track()], includeDone: true, includeMoot: true, now: now, calendar: cal)
        XCTAssertTrue(all.contains { $0.path.last == "q3" } && all.contains { $0.path.last == "other" && $0.moot })
        XCTAssertTrue(all.contains { $0.path.last == "yes" && $0.done })
        let ps8 = TrackTimeline.entries([track()], under: ["ps", "ps8"], now: now, calendar: cal)
        XCTAssertEqual(ps8.map { $0.path.last! }, ["q1", "q4", "q2"], "a focused goal shows only its tasks")
    }

    func testPlannedVersusDue() {
        let e = TrackTimeline.entries([track()], now: now, calendar: cal)
        let essay = e.first { $0.path.last == "planned" }!
        XCTAssertTrue(essay.usesPlanned)
        XCTAssertEqual(essay.date, at(19, 19, 15))
        XCTAssertEqual(TrackTimeline.plannedAndDue(essay, now: now, calendar: cal)?.replacingOccurrences(of: "\u{202F}", with: " "), "planned Thu 7:15 PM · due Fri")
        XCTAssertFalse(e.first { $0.path.last == "late-block" }!.usesPlanned, "a block after the due doesn't move it")
        XCTAssertFalse(e.first { $0.path.last == "passed" }!.usesPlanned, "a block that already passed doesn't either")
    }

    func testGroupsAndOrder() {
        let groups = TrackTimeline.groups(TrackTimeline.entries([track()], now: now, calendar: cal), now: now, calendar: cal)
        XCTAssertEqual(groups.map(\.title), ["Overdue", "Today", "Tomorrow", "Thu, Nov 19", "Sat, Nov 21", "Week of Dec 6", "No date"])
        XCTAssertEqual(groups[0].entries.map { $0.path.last! }, ["q1"])
        XCTAssertEqual(groups[1].entries.map { $0.path.last! }, ["q4", "q2"], "timed first, then date-only")
        XCTAssertEqual(groups[2].entries.map { $0.path.last! }, ["late-block", "ask", "wait"], "12:00, 15:30, then the date-only one")
        XCTAssertEqual(groups[3].entries.map { $0.path.last! }, ["planned"], "sorted on its planned Thursday block")
        XCTAssertEqual(groups.last?.entries.map { $0.path.last! }, ["someday"])
        // Day 13 (Mon Nov 30) and day 14 (Tue Dec 1) share a calendar week: the day comes first, the week after.
        let t = Track(name: "X", root: .goal("x", "X", [.task("a", "A", due: "2026-12-01"), .task("b", "B", due: "2026-11-30")]))
        let g = TrackTimeline.groups(TrackTimeline.entries([t], now: now, calendar: cal), now: now, calendar: cal)
        XCTAssertEqual(g.map(\.title), ["Mon, Nov 30", "Week of Dec 1"])
        // Done tasks sit in their own day, even a past one.
        let withDone = TrackTimeline.groups(TrackTimeline.entries([track()], includeDone: true, now: now, calendar: cal), now: now, calendar: cal)
        XCTAssertTrue(withDone.first { $0.title == "Today" }!.entries.contains { $0.path.last == "q3" })
        XCTAssertFalse(withDone.first { $0.title == "Overdue" }!.entries.contains { $0.done })
    }
}
