import XCTest
@testable import AutomateCore

final class DayFlowTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    func at(_ h: Int, _ m: Int = 0, day: Int = 17) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))!
    }

    /// Gym 8–9, a missed work block 10–11, a work block 13:30–14:30 (task a), lecture 15–16, a block 18–19 (task b).
    func blocks(aDone: Bool = false, bDone: Bool = false) -> [DayBlock] {
        [
            DayBlock(id: "b18", title: "Essay", start: at(18), end: at(19), task: "t/b", taskDone: bDone, isWork: true, byAutomate: true),
            DayBlock(id: "gym", title: "Gym", start: at(8), end: at(9)),
            DayBlock(id: "miss", title: "Review", start: at(10), end: at(11), isWork: true),
            DayBlock(id: "a", title: "Proofs", start: at(13, 30), end: at(14, 30), task: "t/a", taskDone: aDone, isWork: true, byAutomate: true),
            DayBlock(id: "lec", title: "Lecture", start: at(15), end: at(16)),
        ]
    }

    func testInTimeOrderWithNowNextMissedAndEarlier() {
        let f = DayFlow.make(blocks(), log: DayLog(day: "2026-11-17"), now: at(14))
        XCTAssertEqual(f.remaining.map(\.id), ["miss", "a", "lec", "b18"])
        XCTAssertEqual(f.remaining.map(\.state), [.missed, .now, .upcoming, .upcoming])
        XCTAssertEqual(f.earlier.map(\.id), ["gym"], "a passed class/gym isn't 'missed', it folds away")
        XCTAssertEqual(f.now?.id, "a")
        XCTAssertEqual(f.next?.id, "lec")
        XCTAssertNil(f.freeUntil)
        XCTAssertTrue(f.done.isEmpty && f.freed.isEmpty)
    }

    func testOutOfOrderCompletionDropsTheLaterBlockAndFreesIt() {
        let f = DayFlow.make(blocks(bDone: true), log: DayLog(day: "2026-11-17"), now: at(14))
        XCTAssertEqual(f.done.map(\.id), ["b18"])
        XCTAssertFalse(f.remaining.contains { $0.id == "b18" })
        XCTAssertEqual(f.freed, [FreedSlot(blockId: "b18", title: "Essay", start: at(18), end: at(19), byAutomate: true)])
        XCTAssertEqual(f.freed.first?.minutes, 60)
        XCTAssertEqual(f.now?.id, "a", "Now doesn't move")
        XCTAssertEqual(f.next?.id, "lec")
    }

    func testEarlyFinishIsFreeUntilTheNextUnfinishedBlock() {
        let f = DayFlow.make(blocks(aDone: true), log: DayLog(day: "2026-11-17"), now: at(14))
        XCTAssertNil(f.now)
        XCTAssertTrue(f.isFree)
        XCTAssertEqual(f.freeUntil, at(15))
        XCTAssertEqual(f.freed.first, FreedSlot(blockId: "a", title: "Proofs", start: at(14), end: at(14, 30), byAutomate: true),
                       "only the part still ahead is freed")
        // Lecture crossed off too: next is the 6 PM block.
        var log = DayLog(day: "2026-11-17")
        log.marks["lec"] = .done
        let g = DayFlow.make(blocks(aDone: true), log: log, now: at(14))
        XCTAssertEqual(g.next?.id, "b18")
        XCTAssertEqual(g.freeUntil, at(18))
        XCTAssertTrue(g.freed.allSatisfy { $0.blockId != "lec" }, "a class isn't work time: nothing freed")
        // All done: free for the rest of the day.
        log.marks["b18"] = .done
        let h = DayFlow.make(blocks(aDone: true), log: log, now: at(14))
        XCTAssertNil(h.next)
        XCTAssertNil(h.freeUntil)
    }

    func testTasklessMarksSkipsAndUndo() {
        var log = DayLog(day: "2026-11-17")
        log.marks["gym"] = .done
        log.marks["miss"] = .skipped
        let f = DayFlow.make(blocks(), log: log, now: at(14))
        XCTAssertEqual(f.done.map(\.id), ["gym", "miss"])
        XCTAssertEqual(f.done.map(\.state), [.done, .skipped])
        XCTAssertTrue(f.earlier.isEmpty)
        XCTAssertTrue(f.freed.isEmpty, "past blocks free nothing")
        log.marks["miss"] = nil
        XCTAssertEqual(DayFlow.make(blocks(), log: log, now: at(14)).remaining.first?.state, .missed, "undo puts it back")
    }

    func testTwoAtOnceWorkWinsNow() {
        let bs = [DayBlock(id: "lunch", title: "Lunch", start: at(12), end: at(13)),
                  DayBlock(id: "w", title: "Proofs", start: at(12, 30), end: at(14), task: "t/a", isWork: true)]
        XCTAssertEqual(DayFlow.make(bs, log: DayLog(day: ""), now: at(12, 45)).now?.id, "w")
    }

    func testDayLogIsPerDay() throws {
        var log = DayLog(day: DayLog.dayKey(at(9), calendar: cal), marks: ["x": .done], pulled: "t/a")
        XCTAssertEqual(log.day, "2026-11-17")
        XCTAssertEqual(log.forToday(at(23, 59), calendar: cal), log)
        XCTAssertEqual(log.forToday(at(0, 5, day: 18), calendar: cal), DayLog(day: "2026-11-18"))
        log.marks["y"] = .skipped
        let back = try JSONDecoder().decode(DayLog.self, from: JSONEncoder().encode(log))
        XCTAssertEqual(back, log)
    }

    func testSuggestPicksOverdueThenDueSoonestThatFits() {
        var moment = TrackNode.task("quiz", "Take the quiz", due: "2026-11-17T16:00")
        moment.estimate = 30
        var long = TrackNode.task("long", "Write the paper", due: "2026-11-16")
        long.estimate = 180
        long.workType = "deep"
        var short = TrackNode.task("short", "Email the TA", due: "2026-11-19")
        short.estimate = 15
        var soon = TrackNode.task("soon", "Read chapter 4", due: "2026-11-18")
        soon.estimate = 45
        var blocked = TrackNode.task("blk", "Revise", due: "2026-11-10")
        blocked.status = .blocked(by: "t/soon")
        let t = Track(name: "T", root: .goal("t", "T", [moment, long, short, soon, blocked,
                                                         .task("claude", "Summarize", owner: "claude", due: "2026-11-01"),
                                                         .task("old", "Old", due: "2026-11-01", done: true)]))
        func pick(_ m: Int?, exclude: Set<String> = []) -> String? {
            DayFlow.suggest(tracks: [t], events: [], minutes: m, exclude: exclude, now: at(14), calendar: cal)?.path.last
        }
        XCTAssertEqual(pick(nil), "long", "overdue first (blocked, claude-owned and done tasks never)")
        XCTAssertEqual(pick(60), "long", "deep work can start in an hour even if it won't finish")
        XCTAssertEqual(pick(20), "short", "under 30 minutes only what fits")
        XCTAssertEqual(pick(60, exclude: ["t/long"]), "soon", "then due soonest; tasks already on today's blocks are left out")
        XCTAssertNotEqual(pick(nil, exclude: ["t/long", "t/soon", "t/short"]), "quiz", "moments are never pulled forward")
    }

    func testFreePromptOnlyNamesTheseEvents() {
        let p = Scheduler.freePrompt([(eventId: "e1", title: "Essay", shortenTo: nil),
                                      (eventId: "e2", title: "Proofs", shortenTo: at(14, 15))], calendar: cal)
        XCTAssertTrue(p.contains("delete_event eventId \"e1\""))
        XCTAssertTrue(p.contains("update_event eventId \"e2\""))
        XCTAssertTrue(p.contains("never touch any other event"))
        XCTAssertTrue(p.contains("notificationLevel \"NONE\""))
        XCTAssertEqual(Set(Scheduler.freeTools), ["mcp__claude_ai_Google_Calendar__delete_event", "mcp__claude_ai_Google_Calendar__update_event"])
    }

    func testEveningSkipsCrossedBlocks() {
        var a = TrackNode.task("a", "Proofs", due: "2026-11-20")
        a.plannedEvent = PlannedEvent(id: "blk-a", start: at(13), end: at(14))
        var b = TrackNode.task("b", "Essay", due: "2026-11-20")
        b.plannedEvent = PlannedEvent(id: "blk-b", start: at(18), end: at(19))
        let t = Track(name: "T", root: .goal("t", "T", [a, b]))
        let all = Tracks.evening([t], now: at(22, 30), calendar: cal)?.text ?? ""
        XCTAssertTrue(all.contains("Proofs") && all.contains("Essay"))
        let left = Tracks.evening([t], now: at(22, 30), calendar: cal, skipBlocks: ["blk-a"])?.text ?? ""
        XCTAssertFalse(left.contains("Proofs"))
        XCTAssertTrue(left.contains("Essay"))
    }
}
