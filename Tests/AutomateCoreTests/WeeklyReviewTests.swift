import XCTest
@testable import AutomateCore

final class WeeklyReviewTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))! }

    func testWeekendWindow() {
        let r = SchedulerRules()
        func fmt(_ x: [(Date, Date)]) -> String {
            let f = DateFormatter(); f.timeZone = cal.timeZone; f.dateFormat = "HH:mm"
            return x.map { f.string(from: $0.0) + "-" + f.string(from: $0.1) }.joined(separator: " ")
        }
        // Fri Nov 20: 11:00–01:30; Sun Nov 22: back to 10:00–00:30.
        XCTAssertEqual(fmt(Scheduler.freeIntervals(day: at(20, 0), events: [], rules: r, now: at(17, 9), calendar: cal)),
                       "11:00-12:00 12:45-18:30 19:15-01:30")
        XCTAssertEqual(fmt(Scheduler.freeIntervals(day: at(22, 0), events: [], rules: r, now: at(17, 9), calendar: cal)),
                       "10:00-12:00 12:45-18:30 19:15-00:30")
    }

    func tracks(doneQ1: Bool, lab: Double = 0) -> [Track] {
        var parked = Track(name: "Novel", group: "parked", root: .goal("novel", "Novel", [.task("o", "Outline")]))
        parked.revisit = "2026-11-22"
        return [Track(name: "CS", root: .goal("cs", "CS", [
                    .goal("ps8", "PS8", [.task("q1", "Q1", done: doneQ1), .task("q2", "Q2")]),
                    .goal("final", "Final", [.task("rev", "Review")]),
                    .goal("labs", "A lab", rule: .any, [.goal("smith", "Smith", [.task("e", "Email Smith", done: lab > 0)]),
                                                         .task("jones", "Jones says yes")])])),
                parked]
    }

    func testReview() {
        let before = TreeSnapshot.of(tracks(doneQ1: false), at: at(15, 21, 30))
        let now = at(22, 21, 30)
        let r = WeeklyReview.make(tracks: tracks(doneQ1: true), previous: before, activity: ["cs/final/rev": at(21, 10)],
                                  atRisk: ["CS 'Final' needs ~6 h, 2 h free before Dec 9"], now: now, calendar: cal)
        XCTAssertEqual(r.moved, ["CS: Q1"])
        XCTAssertEqual(r.stalled, [], "PS8 moved; Final has notes this week")
        XCTAssertEqual(r.stalledAny, ["CS: A lab (all 2 paths)"])
        XCTAssertEqual(r.revisit, ["Novel (revisit 2026-11-22)"])
        XCTAssertEqual(r.atRisk.count, 1)
        XCTAssertTrue(r.text.contains("✅ Moved (1 done):\n• CS: Q1") && r.text.contains("🔁 Every path stalled:") && r.text.contains("📌 Parked"), r.text)
        // A whole goal finishing lists once (the goal), not each task again under it.
        let r2 = WeeklyReview.make(tracks: { var t = tracks(doneQ1: true); t[0].root.children[0].children[1].done = true; return t }(),
                                   previous: before, activity: [:], atRisk: [], now: now, calendar: cal)
        XCTAssertEqual(r2.moved, ["CS: PS8"])
        XCTAssertEqual(r2.stalled, ["CS: Final (0%)"], "no progress and no notes for 7 days")
        // First review: no baseline.
        let first = WeeklyReview.make(tracks: tracks(doneQ1: true), previous: nil, activity: [:], atRisk: [], now: now, calendar: cal)
        XCTAssertNil(first.since)
        XCTAssertTrue(first.text.contains("First review"))
        XCTAssertTrue(WeeklyReview.isDue(now: at(22, 21, 31), minute: 1290, lastSent: nil, calendar: cal))
        XCTAssertFalse(WeeklyReview.isDue(now: at(21, 21, 31), minute: 1290, lastSent: nil, calendar: cal), "Saturday")
        XCTAssertFalse(WeeklyReview.isDue(now: at(22, 22, 0), minute: 1290, lastSent: at(22, 21, 31), calendar: cal))
    }

    func testLastActivity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("act-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try NodeNotes.append(kind: .note, body: "x", at: NodeAddress("cs/final/rev")!, in: dir, date: at(21, 10))
        try NodeNotes.append(kind: .note, body: "y", at: NodeAddress("cs")!, in: dir, date: at(20, 9))
        let a = NodeNotes.lastActivity(in: dir)
        XCTAssertEqual(a["cs/final/rev"], at(21, 10))
        XCTAssertEqual(a["cs"], at(20, 9))
    }
}
