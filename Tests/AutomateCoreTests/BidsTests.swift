import XCTest
@testable import AutomateCore

/// A stand-in for the model runs: it answers the prompts the way a model would, but predictably. Goals list their own
/// tasks in REVERSE file order (so the test can tell the model's order from the rule-based one) and then the first
/// item of each part; it also tries to sneak in a task that isn't the goal's. The planner asks for blocks at fixed
/// times, some of them over an event or in the sleep window, so the checks have something to correct.
final class StandIn: @unchecked Sendable {
    let lock = NSLock()
    var runs: [BidRun] = []
    var plannerStarts = ["11:00", "13:30", "16:00", "00:45", "20:00", "21:30", "22:45"]

    func run(_ r: BidRun) -> BidRunResult {
        lock.lock(); runs.append(r); lock.unlock()
        switch r.kind {
        case .low, .top: return BidRunResult(text: bids(r.prompt), costUSD: 0.01)
        case .planner: return BidRunResult(text: planner(r.prompt), costUSD: 0.02)
        }
    }

    func bids(_ prompt: String) -> String {
        var out: [String: [[String: Any]]] = [:]
        for section in prompt.components(separatedBy: "\n### `").dropFirst() {
            let addr = String(section.prefix { $0 != "`" })
            var own: [String] = []
            var parts: [String] = []
            var inPart: String?
            for line in section.split(separator: "\n").map(String.init) {
                if line.hasPrefix("Part `") {
                    let p = String(line.dropFirst(6).prefix { $0 != "`" })
                    inPart = p
                    if line.contains("(your list for it, above)"), let first = out[p]?.first?["task"] as? String { parts.append(first) }
                } else if line.hasPrefix("- `") {
                    inPart = nil
                    own.append(String(line.dropFirst(3).prefix { $0 != "`" }))
                } else if inPart != nil, line.hasPrefix("  1. `") {
                    parts.append(String(line.dropFirst(6).prefix { $0 != "`" }))
                    inPart = nil
                }
            }
            var items = own.reversed().map { ["task": $0, "minutes": 60, "reason": "own task \($0)"] as [String: Any] }
            items += parts.map { ["task": $0, "minutes": 45, "reason": "best of its part"] as [String: Any] }
            items.append(["task": "zzz/not-mine", "minutes": 30, "reason": "sneaky"])
            out[addr] = items
        }
        let data = try! JSONSerialization.data(withJSONObject: ["bids": out])
        return "Here you go:\n" + String(decoding: data, as: UTF8.self)
    }

    func planner(_ prompt: String) -> String {
        let section = prompt.components(separatedBy: "What each track wants:").last ?? ""
        let tasks = section.split(separator: "\n").compactMap { line -> String? in
            guard let r = line.range(of: ". `") else { return nil }
            return String(line[r.upperBound...].prefix { $0 != "`" })
        }
        var blocks: [[String: Any]] = []
        for (i, t) in tasks.enumerated() where i < plannerStarts.count {
            blocks.append(["task": t, "start": plannerStarts[i], "minutes": 90, "why": "slot \(i)"])
        }
        let data = try! JSONSerialization.data(withJSONObject: ["blocks": blocks, "left_out": [], "note": "a test day"])
        return String(decoding: data, as: UTF8.self)
    }
}

final class BidsTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Los_Angeles")!; return c }()
    /// Monday 2026-11-23 08:00 local (a weekday: window 10:00–00:30).
    var now: Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 8))! }
    func at(_ h: Int, _ m: Int = 0, day: Int = 0) -> Date {
        cal.date(byAdding: .minute, value: (day * 24 + h - 8) * 60 + m, to: now)!
    }
    func dayText(_ n: Int) -> String { DayLog.dayKey(cal.date(byAdding: .day, value: n, to: now)!, calendar: cal) }

    /// school → (exam → (practice: p1 p2 p3), (reading: r1 r2)), (essay: e1); side → (s1); held goal; done stuff.
    func tracks(estimateP2: Int = 60) -> [Track] {
        let json = """
        {"version": 2, "tracks": [
         {"id": "school", "kind": "goal", "title": "School", "rule": "all", "vision": "Do well", "standing": "ok", "children": [
          {"id": "exam", "kind": "goal", "title": "Ace the exam", "rule": "all", "due": "\(dayText(5))", "children": [
            {"id": "practice", "kind": "goal", "title": "Practice", "rule": "all", "children": [
              {"id": "p1", "kind": "task", "title": "Write practice set 1", "owner": "me", "done": false, "due": "\(dayText(1))", "estimate": 90, "workType": "deep"},
              {"id": "p2", "kind": "task", "title": "Write practice set 2", "owner": "me", "done": false, "estimate": \(estimateP2), "workType": "deep", "after": ["exam/practice/p1"]},
              {"id": "p3", "kind": "task", "title": "Email the TA", "owner": "me", "done": false, "estimate": 20, "workType": "admin"},
              {"id": "pc", "kind": "task", "title": "Make flashcards", "owner": "claude", "done": false, "prompt": "x"},
              {"id": "pd", "kind": "task", "title": "Old set", "owner": "me", "done": true}]},
            {"id": "reading", "kind": "goal", "title": "Reading", "rule": "all", "children": [
              {"id": "r1", "kind": "task", "title": "Read chapter 4", "owner": "me", "done": false, "estimate": 60, "workType": "deep"},
              {"id": "r2", "kind": "task", "title": "Read chapter 5", "owner": "me", "done": false, "estimate": 60, "workType": "deep"}]}]},
          {"id": "essay", "kind": "goal", "title": "Essay", "rule": "all", "children": [
            {"id": "e1", "kind": "task", "title": "Draft the essay", "owner": "me", "done": false, "estimate": 120, "workType": "deep"}]},
          {"id": "later", "kind": "goal", "title": "Later", "rule": "all", "status": {"waiting": "Prof", "until": "\(dayText(9))"}, "children": [
            {"id": "w1", "kind": "task", "title": "Write the follow-up", "owner": "me", "done": false}]}]},
         {"id": "side", "kind": "goal", "title": "Side project", "rule": "all", "vision": "Ship it", "standing": "s", "children": [
          {"id": "s1", "kind": "task", "title": "Build the demo", "owner": "me", "done": false, "estimate": 120, "workType": "deep"},
          {"id": "s2", "kind": "task", "title": "Fix the login bug", "owner": "me", "done": false, "estimate": 60, "workType": "deep"}]},
         {"id": "parked", "kind": "goal", "title": "Parked", "rule": "all", "group": "parked", "vision": "v", "standing": "s", "children": [
          {"id": "x", "kind": "task", "title": "Write a novel", "owner": "me", "done": false}]}
        ]}
        """
        return try! TracksFile(text: json).tracks
    }

    /// Class 11:30–13:00 and a lab 16:00–18:00 on the plan day.
    var events: [CalendarEvent] {
        [CalendarEvent(id: "cls", title: "Class", start: at(11, 30), end: at(13)),
         CalendarEvent(id: "lab", title: "Lab", start: at(16), end: at(18))]
    }

    func input(_ t: [Track], priorities: String = "School first.") -> Bids.Input {
        Bids.Input(tracks: t, events: events, rules: SchedulerRules(), now: now, day: now, priorities: priorities,
                   notesDir: nil, calendar: cal)
    }

    func replan(_ i: Bids.Input, _ cache: BidCache, _ s: StandIn) async -> BidCache {
        await Bids.replan(i, cache: cache, runner: { s.run($0) })
    }

    func testBidsRollUpLevelByLevel() async {
        let s = StandIn()
        let c = await replan(input(tracks()), BidCache(), s)
        // Lowest level: only its own tasks, in the model's order; held p2 comes after p1; the sneaky task is gone.
        let practice = c.bids["school/exam/practice"]!
        XCTAssertEqual(practice.items.map(\.task), ["school/exam/practice/p3", "school/exam/practice/p1", "school/exam/practice/p2"],
                       "model order kept, but p2 (after p1) moved after p1")
        XCTAssertTrue(practice.items.allSatisfy { $0.chain.isEmpty })
        XCTAssertFalse(c.bids.values.contains { $0.items.contains { $0.task == "zzz/not-mine" } }, "a goal can't pick tasks that aren't its")
        XCTAssertNil(c.bids["school/later"], "a goal waiting on someone gets no list")
        XCTAssertNil(c.bids["parked"], "parked tracks don't bid")
        // Mid level: picks from its parts' lists, each item carrying the part's reason.
        let exam = c.bids["school/exam"]!
        let fromParts = Set(practice.items.map(\.task) + c.bids["school/exam/reading"]!.items.map(\.task))
        XCTAssertFalse(exam.items.isEmpty)
        XCTAssertTrue(exam.items.allSatisfy { fromParts.contains($0.task) })
        XCTAssertEqual(exam.items.first?.chain.map(\.address), ["school/exam/practice"])
        // Top: from its goals' lists; the chain grows a link per level.
        let school = c.bids["school"]!
        XCTAssertEqual(school.depth, 0)
        let deep = school.items.first { $0.task.hasPrefix("school/exam/practice/") }
        XCTAssertEqual(deep?.chain.map(\.address), ["school/exam/practice", "school/exam"])
        // Runs: one haiku per track with goals below it, sonnet for the tracks, sonnet for the planner.
        XCTAssertEqual(s.runs.filter { $0.kind == .low }.map(\.model), ["haiku"], "side has no goals below it: no low run")
        XCTAssertEqual(s.runs.filter { $0.kind == .top }.count, 1, "both tracks in one sonnet run")
        XCTAssertEqual(s.runs.filter { $0.kind == .planner }.map(\.model), ["sonnet"])
        let low = s.runs.first { $0.kind == .low }!.prompt
        XCTAssertTrue(low.range(of: "### `school/exam/practice`")!.lowerBound < low.range(of: "### `school/exam` ")!.lowerBound,
                      "children come before parents in the prompt")
        XCTAssertTrue(low.contains("School first."), "every level reads the priorities")
        // The plan's blocks keep the whole chain: goal → … → track → calendar.
        let block = c.plan!.blocks.first { $0.task.hasPrefix("school/exam/practice/") }!
        XCTAssertEqual(block.chain.map(\.address), ["school/exam/practice", "school/exam", "school", "calendar"])
    }

    func testCachingSkipsUnchangedSubtrees() async {
        let s = StandIn()
        let first = await replan(input(tracks()), BidCache(), s)
        let n = s.runs.count
        // Nothing changed: no runs at all (the planner too).
        let again = await replan(input(tracks()), first, s)
        XCTAssertEqual(s.runs.count, n, "an unchanged tree costs nothing")
        XCTAssertTrue(again.plan!.stats.plannerReused)
        XCTAssertEqual(again.plan!.stats.cached, first.plan!.stats.nodes)
        // One task's estimate changes: its goal and the goals above it are asked again, nothing else.
        let changed = await replan(input(tracks(estimateP2: 75)), again, s)
        let new = Array(s.runs[n...])
        let low = new.filter { $0.kind == .low }
        XCTAssertEqual(low.count, 1)
        XCTAssertTrue(low[0].prompt.contains("### `school/exam/practice`") && low[0].prompt.contains("### `school/exam` "))
        XCTAssertFalse(low[0].prompt.contains("### `school/exam/reading`"), "the unchanged sibling is cached")
        XCTAssertFalse(low[0].prompt.contains("### `school/essay`"))
        XCTAssertTrue(low[0].prompt.contains("Part `school/exam/reading` \"Reading\" wants:"), "…and its cached list is shown to the parent")
        let tops = new.filter { $0.kind == .top }
        XCTAssertEqual(tops.count, 1)
        XCTAssertTrue(tops[0].prompt.contains("`school`") && !tops[0].prompt.contains("### `side`"), "only the changed track is asked")
        XCTAssertEqual(changed.bids["school/exam/reading"]?.madeAt, first.bids["school/exam/reading"]?.madeAt)
        // Priorities count from the second level up, not for the lowest goals.
        let s2 = StandIn()
        _ = await replan(input(tracks(estimateP2: 75), priorities: "Side project first."), changed, s2)
        XCTAssertFalse(s2.runs.contains { $0.kind == .low && $0.prompt.contains("### `school/exam/practice`") })
        XCTAssertTrue(s2.runs.contains { $0.kind == .low && $0.prompt.contains("### `school/exam` ") })
    }

    func testPlannerRespectsFixedEventsSleepAndRules() async {
        let s = StandIn()
        let c = await replan(input(tracks()), BidCache(), s)
        let plan = c.plan!
        XCTAssertFalse(plan.blocks.isEmpty)
        let r = SchedulerRules()
        let spine = Bids.spine(now, rules: r, calendar: cal)
        for b in plan.blocks {
            XCTAssertGreaterThanOrEqual(b.start, spine.wake, "\(b.title) starts after waking")
            XCTAssertLessThanOrEqual(b.end, spine.windDown, "\(b.title) ends before the wind-down")
            for e in events {
                XCTAssertTrue(b.end.addingTimeInterval(TimeInterval(r.buffer * 60)) <= e.start || b.start >= e.end.addingTimeInterval(TimeInterval(r.buffer * 60)),
                              "\(b.title) \(b.start)–\(b.end) keeps clear of \(e.title)")
            }
            for m in spine.meals { XCTAssertTrue(b.end <= m.0 || b.start >= m.1, "\(b.title) not over a meal") }
            if b.kind == "deep" { XCTAssertGreaterThanOrEqual(b.start, at(13), "deep work from 13:00") }
        }
        for (i, a) in plan.blocks.enumerated() {
            for b in plan.blocks[(i + 1)...] { XCTAssertTrue(a.end <= b.start || b.end <= a.start, "blocks don't overlap") }
        }
        // p2 is after p1: never earlier.
        if let p1 = plan.blocks.first(where: { $0.task.hasSuffix("/p1") }), let p2 = plan.blocks.first(where: { $0.task.hasSuffix("/p2") }) {
            XCTAssertGreaterThanOrEqual(p2.start, p1.end)
        }
        XCTAssertLessThanOrEqual(plan.blocks.reduce(0) { $0 + $1.minutes }, r.productivePerDay)
        XCTAssertEqual(plan.source, "sonnet")
    }

    func testFailedRunsFallBackToRules() async {
        let c = await Bids.replan(input(tracks()), cache: BidCache(), runner: { _ in BidRunResult(text: nil, error: "Not logged in") })
        XCTAssertEqual(c.bids["school/exam/practice"]?.source, "fallback")
        XCTAssertEqual(c.bids["school/exam/practice"]?.items.first?.task, "school/exam/practice/p1", "due tomorrow comes first by the rules")
        XCTAssertEqual(c.plan?.source, "rule")
        XCTAssertFalse(c.plan!.blocks.isEmpty, "the day still gets a plan")
        XCTAssertTrue(c.plan!.stats.runs.allSatisfy { !$0.ok })
    }

    func testLiveDropsDoneAndClashingBlocks() async {
        let s = StandIn()
        let c = await replan(input(tracks()), BidCache(), s)
        let plan = c.plan!
        let first = plan.blocks[0]
        var ev = events
        ev.append(CalendarEvent(id: "new", title: "New meeting", start: first.start, end: first.end))
        let live = Bids.live(plan, tracks: tracks(), events: ev, now: now, skip: [])
        XCTAssertFalse(live.contains { $0.id == first.id }, "a block an event now overlaps is dropped")
        XCTAssertEqual(Bids.live(plan, tracks: tracks(), events: events, now: now, skip: [plan.blocks[1].task]).count, plan.blocks.count - 1)
        let sug = Bids.suggestions(plan.blocks, tracks: tracks())
        XCTAssertEqual(sug.count, plan.blocks.count)
        XCTAssertEqual(sug.first?.chain?.last?.address, "calendar")
    }

    func testPlanDayAndRequestArgs() {
        XCTAssertTrue(cal.isDate(Bids.planDay(now: now, events: [], rules: SchedulerRules(), calendar: cal), inSameDayAs: now))
        let late = at(23, 30)
        XCTAssertTrue(cal.isDate(Bids.planDay(now: late, events: [], rules: SchedulerRules(), calendar: cal), inSameDayAs: at(12, day: 1)))
        let r = ReplanRequest.fromArguments(["garden", "--reason", "chat reorganized garden"])
        XCTAssertEqual(r.tracks, ["garden"])
        XCTAssertEqual(r.reason, "chat reorganized garden")
        XCTAssertTrue(Scheduler.freePrompt([(eventId: "e1", title: "T", shortenTo: nil)]).contains("never the whole series"))
    }

    // MARK: Replaceable blocks, his slots, school nights

    func rolesSetup(day: Int) -> (Bids.Input, [CalendarEvent]) {
        var r = SchedulerRules()
        r.dayEnd = 90 // up until 01:30 every night, so only the school-night rule stops blocks at midnight
        let ev = events.map { e -> CalendarEvent in
            var e = e; e.start = cal.date(byAdding: .day, value: day, to: e.start)!; e.end = cal.date(byAdding: .day, value: day, to: e.end)!; return e
        } + [
            CalendarEvent(id: "lp1", title: "Study block", start: at(13, 30, day: day), end: at(15, 30, day: day), description: "#lifeplan #school"),
            CalendarEvent(id: "gym", title: "Gym", start: at(17, 0, day: day), end: at(18, 0, day: day), description: "#lifeplan"),
            CalendarEvent(id: "auto1", title: "Old block", start: at(21, 30, day: day), end: at(22, 30, day: day),
                          description: "x\nautomate://track/school/essay/e1\n#tracks (planned by Automate)"),
            CalendarEvent(id: "slot_20261123T190000Z", title: "Side project", start: at(19, 0, day: day), end: at(21, 0, day: day), description: "#lifeplan"),
        ]
        let roles = CalendarRoles(replaceable: ["lp1": "school/exam/reading/r1"], containers: [.init(title: "Side project", track: "side")])
        let i = Bids.Input(tracks: tracks(), events: ev, rules: r, now: now, day: at(12, day: day), priorities: "",
                           notesDir: nil, calendar: cal, roles: roles)
        return (i, ev)
    }

    func rolesRunner(_ starts: [String: String]) -> BidRunner {
        let s = StandIn()
        return { run in
            if run.kind != .planner { return s.run(run) }
            let blocks = starts.map { ["task": $0.key, "start": $0.value, "minutes": 120, "why": "test"] as [String: Any] }
            let data = try! JSONSerialization.data(withJSONObject: ["blocks": blocks, "left_out": [], "note": "n"])
            return BidRunResult(text: String(decoding: data, as: UTF8.self))
        }
    }

    func testRolesOfEvents() {
        let (i, ev) = rolesSetup(day: 0)
        let role = { (id: String) in i.roles.role(of: ev.first { $0.id == id }!, tracks: i.tracks) }
        XCTAssertEqual(role("lp1"), .replaceable, "a one-off block listed in calendar-roles.json")
        XCTAssertEqual(role("auto1"), .replaceable, "a block Automate made")
        XCTAssertEqual(role("gym"), .fixed, "a routine #lifeplan block stays")
        XCTAssertEqual(role("cls"), .fixed)
        XCTAssertEqual(role("slot_20261123T190000Z"), .container(track: "side"), "a listed slot")
        XCTAssertEqual(i.roles.role(of: CalendarEvent(id: "x_20261123T200000Z", title: "School", start: now, end: now), tracks: i.tracks), .fixed,
                       "a class named like its track is not a slot")
        XCTAssertEqual(CalendarRoles(containers: [.init(title: "Applications", track: "career")])
            .role(of: CalendarEvent(id: "a_20261123", title: "applications", start: now, end: now), tracks: []), .container(track: "career"))
    }

    func testReplaceSlotsAndSchoolNight() async {
        let (input, ev) = rolesSetup(day: 0) // Monday: a school night
        let starts = ["school/exam/practice/p3": "14:30", "school/essay/e1": "15:00", "side/s1": "19:15", "side/s2": "23:30"]
        let c = await Bids.replan(input, cache: BidCache(), runner: rolesRunner(starts))
        let blocks = c.plan!.blocks
        func b(_ t: String) -> PlanBlock? { blocks.first { $0.task == t } }
        XCTAssertEqual(b("school/exam/practice/p3")?.replaces, "lp1", "a block over a replaceable event replaces it")
        let e1 = b("school/essay/e1")
        XCTAssertNotNil(e1)
        XCTAssertFalse(e1!.start < at(15, 30) && e1!.end > at(13, 30), "an event is replaced by one block at most")
        XCTAssertEqual(b("side/s1")?.insideId, "slot_20261123T190000Z", "a side task asked for in the side slot goes inside it")
        XCTAssertEqual(b("side/s1")?.inside, "Side project")
        let midnight = at(0, day: 1)
        XCTAssertTrue(blocks.allSatisfy { $0.end <= midnight }, "nothing past midnight on a school night")
        XCTAssertTrue(b("side/s2").map { $0.end <= midnight } ?? c.plan!.leftOut.contains { $0.task == "side/s2" },
                      "the 23:30 ask is moved before midnight or left out, never placed across it")
        for blk in blocks {
            for e in ev where e.id != blk.replaces && e.id != blk.insideId && (e.id == "cls" || e.id == "lab" || e.id == "gym") {
                XCTAssertFalse(blk.start < e.end && blk.end > e.start, "\(blk.title) stays off \(e.title)")
            }
            if blk.insideId == nil { XCTAssertFalse(blk.start < at(21) && blk.end > at(19), "only slot fills go inside his slot") }
        }
        XCTAssertEqual(blocks.filter { $0.replaces != nil }.count, Set(blocks.compactMap(\.replaces)).count)
        // Live: a replacing block isn't dropped for overlapping the event it replaces; it is once that event is gone.
        XCTAssertTrue(Bids.live(c.plan!, tracks: input.tracks, events: ev, now: now, skip: []).contains { $0.replaces == "lp1" })
        XCTAssertFalse(Bids.live(c.plan!, tracks: input.tracks, events: ev.filter { $0.id != "lp1" }, now: now, skip: []).contains { $0.replaces == "lp1" })
        let sug = Bids.suggestions(blocks, tracks: input.tracks)
        XCTAssertEqual(sug.first { $0.address == "school/exam/practice/p3" }?.replacesTitle, "Study block")
        XCTAssertEqual(sug.first { $0.address == "side/s1" }?.inside, "Side project")
        // The prompt tells the planner which is which.
        let p = Bids.plannerPrompt(Bids.PlannerInput(input: input, trackBids: []))
        XCTAssertTrue(p.contains("Study block") && p.contains("school night") && p.contains("Side project: only `side` tasks"))
    }

    func testFridayRunsLaterAndRulesNeverReplace() async {
        let (fri, _) = rolesSetup(day: 4)
        let pf = Bids.PlannerInput(input: fri, trackBids: [])
        XCTAssertTrue(pf.isWeekendNight)
        XCTAssertEqual(pf.dayLimit, at(1, day: 5), "Friday: until the wind-down at 01:00")
        let (mon, _) = rolesSetup(day: 0)
        XCTAssertEqual(Bids.PlannerInput(input: mon, trackBids: []).dayLimit, at(0, day: 1))
        let c = await Bids.replan(mon, cache: BidCache(), runner: { _ in BidRunResult(text: nil, error: "offline") })
        XCTAssertFalse(c.plan!.blocks.isEmpty)
        XCTAssertTrue(c.plan!.blocks.allSatisfy { $0.replaces == nil }, "the rule-based fallback never replaces his blocks")
        XCTAssertTrue(c.plan!.blocks.allSatisfy { !($0.start < at(15, 30) && $0.end > at(13, 30)) })
    }

    func testNothingPlannedAfterItsDeadline() async {
        // The exam goal is due day 5 (end of day): its tasks can't go on day 6; p1 (due day 1) must end by then on day 1.
        let s = StandIn()
        var i = input(tracks()); i.day = at(12, day: 6)
        let c = await replan(i, BidCache(), s)
        XCTAssertFalse(c.plan!.blocks.contains { $0.task.hasPrefix("school/exam/") }, "\(c.plan!.blocks.map(\.task))")
        XCTAssertTrue(c.plan!.leftOut.contains { $0.task.hasPrefix("school/exam/") && $0.reason.contains("deadline") })
        XCTAssertTrue(s.runs.last!.prompt.contains("is before this day: don't plan it"), "the planner is told")
        var j = input(tracks()); j.day = at(12, day: 1)
        let d = await replan(j, BidCache(), StandIn())
        let due1 = Tracks.dueDate(dayText(1), calendar: cal)!
        XCTAssertTrue(d.plan!.blocks.filter { $0.task.hasSuffix("/p1") }.allSatisfy { $0.end <= due1 })
    }
}
