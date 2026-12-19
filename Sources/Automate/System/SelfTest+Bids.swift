#if DEBUG
import AppKit
import AutomateCore

extension SelfTest {
    /// `--bidstest`: the bottom-up day plan through the app with a stand-in claude (real `claude -p` plumbing, a
    /// python script answering): bids roll up level by level, unchanged subtrees are cached, the planner stays out of
    /// fixed events, meals and sleep, the re-plan hook (`requestReplan` / `--replan` file) works, auto mode writes the
    /// blocks, and the Calendar tab's check-off still checks tasks off.
    static func bids(_ model: AppModel) async {
        let fm = FileManager.default
        let dir = model.store.root.appendingPathComponent("selftest-bids")
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
        func at(_ day: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(byAdding: .day, value: day, to: today)!.addingTimeInterval(Double(h * 3600 + m * 60)) }
        func day(_ n: Int) -> String { DayLog.dayKey(cal.date(byAdding: .day, value: n, to: today)!) }
        let calendarFile = dir.appendingPathComponent("calendar.json")
        try? "[]".write(to: calendarFile, atomically: true, encoding: .utf8)

        let fake = dir.appendingPathComponent("fake-claude.py")
        try? #"""
        #!/usr/bin/python3 -I
        import sys, json, os, re
        D = \#(String(reflecting: dir.path))
        args = sys.argv[1:]
        prompt = sys.stdin.read()
        with open(os.path.join(D, "calls.jsonl"), "a") as f: f.write(json.dumps({"args": args, "prompt": prompt}) + "\n")
        def out(o): print(json.dumps(o)); sys.stdout.flush()
        out({"type": "system", "subtype": "init", "session_id": "fake-bids", "cwd": "/tmp"})
        reply = "ok"
        if "Day planning for Automate" in prompt:
            bids = {}
            for sec in prompt.split("\n### `")[1:]:
                addr = sec.split("`")[0]
                own, parts, inpart = [], [], None
                for line in sec.split("\n"):
                    if line.startswith("Part `"):
                        p = line[6:].split("`")[0]
                        inpart = p
                        if "(your list for it, above)" in line and bids.get(p): parts.append(bids[p][0]["task"])
                    elif line.startswith("- `"):
                        own.append(line[3:].split("`")[0]); inpart = None
                    elif inpart and line.startswith("  1. `"):
                        parts.append(line[6:].split("`")[0]); inpart = None
                bids[addr] = [{"task": t, "minutes": 60, "reason": "own: " + t.split("/")[-1]} for t in own] + \
                             [{"task": t, "minutes": 45, "reason": "best of its part"} for t in parts]
            reply = json.dumps({"bids": bids})
        elif "Calendar planning for Automate" in prompt:
            sec = prompt.split("What each track wants:")[-1]
            tasks = re.findall(r"^\d+\. `([^`]+)`", sec, re.M)
            starts = ["11:00", "13:30", "16:30", "01:00", "20:00", "22:00"]
            blocks = [{"task": t, "start": starts[i], "minutes": 60, "why": "slot %d" % i} for i, t in enumerate(tasks[:len(starts)])]
            reply = json.dumps({"blocks": blocks, "left_out": [], "note": "stand-in day"})
        elif "Calendar replacement for Automate" in prompt:
            eid = re.search(r'eventId "([^"]+)"', prompt).group(1)
            it = json.loads([l for l in prompt.splitlines() if l.startswith("{") and '"key"' in l][0])
            out({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "d1", "name": "mcp__claude_ai_Google_Calendar__delete_event", "input": {"eventId": eid}}]}})
            out({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "d1", "content": [{"type": "text", "text": json.dumps({"id": eid, "status": "cancelled"})}]}]}})
            with open(os.path.join(D, "deleted.txt"), "a") as f: f.write(eid + "\n")
            reply = json.dumps({"deleted": True, "created": [{"key": it["key"], "id": "repl-1"}]})
        elif "Calendar write for Automate" in prompt:
            cal = os.path.join(D, "calendar.json")
            events = json.load(open(cal)); made = []
            for line in prompt.splitlines():
                if line.startswith("{") and '"key"' in line:
                    it = json.loads(line); eid = "auto-%d" % (len(events) + 1)
                    events.append({"id": eid}); made.append({"key": it["key"], "id": eid})
            json.dump(events, open(cal, "w"))
            reply = json.dumps(made)
        out({"type": "assistant", "message": {"content": [{"type": "text", "text": reply}]}})
        out({"type": "result", "subtype": "success", "is_error": False, "result": reply, "session_id": "fake-bids", "duration_ms": 5, "total_cost_usd": 0.004})
        """#.write(to: fake, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        func calls() -> [[String: Any]] {
            ((try? String(contentsOf: dir.appendingPathComponent("calls.jsonl"), encoding: .utf8)) ?? "")
                .split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }
        func modelOf(_ c: [String: Any]) -> String {
            let a = c["args"] as? [String] ?? []
            return a.firstIndex(of: "--model").map { a[$0 + 1] } ?? ""
        }
        func prompt(of c: [String: Any]) -> String { c["prompt"] as? String ?? "" }

        check(model.selection == .calendar, "Calendar is where the app opens (Today is retired)")

        let now = Date()
        let tracksJSON = """
        {"version": 2, "tracks": [
         {"id": "school", "kind": "goal", "title": "School", "rule": "all", "group": "school", "vision": "Do well", "standing": "s", "children": [
          {"id": "exam", "kind": "goal", "title": "Ace the exam", "rule": "all", "due": "\(day(6))", "children": [
            {"id": "practice", "kind": "goal", "title": "Practice", "rule": "all", "children": [
              {"id": "p1", "kind": "task", "title": "Write practice set 1", "owner": "me", "done": false, "due": "\(day(2))", "estimate": 90, "workType": "deep"},
              {"id": "p2", "kind": "task", "title": "Write practice set 2", "owner": "me", "done": false, "estimate": 60, "workType": "deep"},
              {"id": "p3", "kind": "task", "title": "Email the TA", "owner": "me", "done": false, "estimate": 20, "workType": "admin"}]},
            {"id": "reading", "kind": "goal", "title": "Reading", "rule": "all", "children": [
              {"id": "r1", "kind": "task", "title": "Read chapter 4", "owner": "me", "done": false, "estimate": 60, "workType": "deep"},
              {"id": "r2", "kind": "task", "title": "Read chapter 5", "owner": "me", "done": false, "estimate": 60, "workType": "deep"}]}]},
          {"id": "hw", "kind": "task", "title": "Finish the homework", "owner": "me", "done": false, "estimate": 60, "workType": "deep"}]},
         {"id": "side", "kind": "goal", "title": "Side project", "rule": "all", "group": "active", "vision": "Ship it", "standing": "s", "children": [
          {"id": "s1", "kind": "task", "title": "Build the demo", "owner": "me", "done": false, "estimate": 120, "workType": "deep"},
          {"id": "s2", "kind": "task", "title": "Fix the login bug", "owner": "me", "done": false, "estimate": 60, "workType": "deep"}]}
        ]}
        """
        try? ((try? OrderedJSON.parse(tracksJSON).serialized(.init(indent: "  "))) ?? "").write(to: model.store.tracksFile, atomically: true, encoding: .utf8)
        // Today: the homework's block going on now (planned, on the calendar) and a class with no task.
        let hwBlock = PlannedEvent(id: "hwblk", start: now.addingTimeInterval(-1800), end: now.addingTimeInterval(1800))
        try? Tracks.update(model.store.tracksFile) {
            try Tracks.setFields([("plannedEvent", hwBlock.json)], track: "school", path: ["hw"], in: &$0)
        }
        model.settings.effortEstimates = true
        model.settings.bidPlanning = true
        model.settings.calendarMode = .suggest
        model.calendarSnapshot = CalendarSnapshot(events: [
            CalendarEvent(id: "hwblk", title: "Finish the homework", start: hwBlock.start, end: hwBlock.end, description: "automate://track/school/hw #tracks"),
            CalendarEvent(id: "gym", title: "Gym", start: now.addingTimeInterval(3600), end: now.addingTimeInterval(5400)),
            CalendarEvent(id: "cls", title: "Class", start: at(1, 11, 30), end: at(1, 13)),
            CalendarEvent(id: "lab", title: "Lab", start: at(1, 16), end: at(1, 18)),
        ], fetchedAt: now, from: today, to: at(14, 0))
        model.reloadTracks(force: true)
        model.bidCache = BidCache()

        // 1. Bids roll up level by level.
        let plan = await model.replanDay(day: tomorrow, reason: "test")
        check(plan != nil && model.replanError == nil, "a re-plan ran (\(model.replanError ?? "ok"))")
        let first = calls()
        let practice = model.bidCache.bids["school/exam/practice"]?.items.map(\.task) ?? []
        check(practice == ["school/exam/practice/p1", "school/exam/practice/p2", "school/exam/practice/p3"],
              "the lowest goal lists its own tasks (\(practice))")
        let reading = model.bidCache.bids["school/exam/reading"]?.items.map(\.task) ?? []
        let exam = model.bidCache.bids["school/exam"]?.items ?? []
        check(!exam.isEmpty && exam.allSatisfy { practice.contains($0.task) || reading.contains($0.task) }
              && exam.allSatisfy { $0.chain.count == 1 },
              "the goal above picks only from its parts' lists, each with its part's reason (\(exam.map(\.task)))")
        let school = model.bidCache.bids["school"]?.items ?? []
        check(school.contains { $0.task == "school/exam/practice/p1" && $0.chain.map(\.address) == ["school/exam/practice", "school/exam"] },
              "the track's list carries the reasons from every level below")
        check(!school.contains { $0.task == "school/hw" }, "a task already on the calendar isn't bid for again")
        let lowCalls = first.filter { prompt(of: $0).contains("track \"School\"") }
        check(lowCalls.count == 1 && modelOf(lowCalls[0]) == "haiku", "one haiku run for everything below the School track")
        check(first.filter { prompt(of: $0).contains("track level") }.map(modelOf) == ["sonnet"], "one sonnet run for both tracks")
        check(first.filter { prompt(of: $0).contains("Calendar planning") }.map(modelOf) == ["sonnet"], "a sonnet run plans the calendar")
        check(first.allSatisfy { c in let a = c["args"] as? [String] ?? []; return a.firstIndex(of: "--tools").map { a[$0 + 1] == "" } ?? false },
              "plan runs have no tools")
        check(first.count == 3, "three runs in all (\(first.count))")

        // 2. The planner stays out of fixed events, meals and sleep.
        let blocks = plan?.blocks ?? []
        let spine = Bids.spine(tomorrow, rules: model.schedulerRules)
        let events = model.calendarSnapshot!.events
        let buffer = TimeInterval(model.schedulerRules.buffer * 60)
        check(!blocks.isEmpty, "the day got blocks (\(blocks.count))")
        check(blocks.allSatisfy { b in b.start >= spine.wake && b.end <= spine.windDown }, "every block is between waking and the wind-down")
        check(blocks.allSatisfy { b in events.allSatisfy { e in b.end.addingTimeInterval(buffer) <= e.start || b.start >= e.end.addingTimeInterval(buffer) } },
              "no block touches a fixed event or its buffer (asked 11:00 over the class, 16:30 in the lab)")
        check(blocks.allSatisfy { b in spine.meals.allSatisfy { b.end <= $0.0 || b.start >= $0.1 } }, "no block over a meal")
        check(!blocks.contains { cal.component(.hour, from: $0.start) == 1 }, "the 1 AM ask was moved out of sleep")
        check(blocks.allSatisfy { $0.chain.last?.address == "calendar" && $0.chain.count >= 2 }, "every block keeps its why-chain up to the calendar")

        // 3. Proposed blocks show on the Calendar tab, with the chain.
        let items = model.calendarItems(on: tomorrow)
        check(items.filter { $0.kind == .proposed }.count == blocks.count && items.contains { $0.id == "cls" },
              "tomorrow's grid has the class, the lab and every proposed block")
        check(model.planSuggestions.count == blocks.count && model.planSuggestions.allSatisfy { $0.chain != nil }, "proposed blocks are the scheduler's suggestions")
        check(model.bid(at: "school") != nil, "the Tracks page can show each track's whole-day list")

        // 4. Caching: nothing changed → no runs; one task changed → only its goals.
        let n0 = calls().count
        _ = await model.replanDay(day: tomorrow, reason: "again")
        check(calls().count == n0 && model.bidCache.plan?.stats.plannerReused == true, "re-planning an unchanged tree costs no runs")
        try? Tracks.update(model.store.tracksFile) {
            try Tracks.setFields([("estimate", .number("75"))], track: "school", path: ["exam", "reading", "r2"], in: &$0)
        }
        model.reloadTracks(force: true)
        _ = await model.replanDay(day: tomorrow, reason: "changed")
        let after = Array(calls()[n0...])
        let low = after.filter { prompt(of: $0).contains("track \"School\"") }.map(prompt(of:))
        check(low.count == 1 && low[0].contains("### `school/exam/reading`") && low[0].contains("### `school/exam` ")
              && !low[0].contains("### `school/exam/practice`"),
              "a changed task re-asks its goal and the goals above, not the unchanged sibling")
        let top = after.filter { prompt(of: $0).contains("track level") }.map(prompt(of:))
        check(top.count == 1 && !top[0].contains("### `side`"), "…and only its own track at the top")

        // 5. The hook a track chat calls: `Automate --replan school` drops a file; Automate re-plans.
        let before = model.bidCache.plan?.madeAt
        model.store.saveReplanRequest(ReplanRequest(tracks: ["school"], reason: "chat reorganized school"))
        model.importReplanRequest()
        check(!fm.fileExists(atPath: model.store.replanRequestFile.path), "the request file is picked up")
        let replanned = await waitUntil(30) { model.bidCache.plan?.madeAt != before && !model.replanRunning }
        check(replanned, "requestReplan re-plans soon after")

        // 6. Auto mode writes the plan's blocks (create only) and links them to their tasks.
        model.settings.calendarMode = .auto
        _ = await model.replanDay(day: tomorrow, reason: "auto")
        let wrote = await waitUntil(30) { !model.calendarWriteRunning && model.tracks.node(at: NodeAddress("school/exam/practice/p1")!)?.plannedEvent != nil }
        check(wrote, "in auto mode the planned blocks go on the calendar and onto their tasks")
        model.settings.calendarMode = .suggest

        // 7. The Calendar tab's check-off is Today's: the block going on now checks its task off; a class is remembered.
        model.saveDayLog(DayLog(day: ""))
        let todayItems = model.calendarItems(on: today, now: now)
        if let hw = todayItems.first(where: { $0.id == "hwblk" }), let b = hw.block {
            check(hw.kind == .planned && hw.state == .now, "the homework block is Now on the grid")
            model.setBlockDone(b, true, now: now)
            check(model.tracks.node(at: NodeAddress("school/hw")!)?.done == true, "checking it off on the Calendar tab checks the task off")
            check(model.calendarItems(on: today, now: now).first { $0.id == "hwblk" }?.state == .done, "…and the grid shows it done")
        } else { check(false, "the homework block is on today's grid") }
        if let gym = todayItems.first(where: { $0.id == "gym" })?.block {
            model.setBlockSkipped(gym, true, now: now)
            check(model.store.loadDayLog()?.marks["gym"] == .skipped, "skipping a task-less block is remembered for today")
        }

        // 8. Priorities: made from the template, read by every level.
        let pri = model.store.loadPriorities()
        check(pri.hasPrefix("# Priorities"), "priorities.md is created from the template")
        model.savePriorities(pri + "\n- focus Side project this week\n", replan: false)
        let n1 = calls().count
        _ = await model.replanDay(day: tomorrow, reason: "priorities")
        let pcalls = Array(calls()[n1...]).map(prompt(of:))
        check(pcalls.contains { $0.contains("track level") && $0.contains("focus Side project") }
              && pcalls.contains { $0.contains("Calendar planning") && $0.contains("focus Side project") },
              "an edited priorities file re-asks the tracks and the planner, with the new text")

        // 9. Replacing one of his blocks: a one-off block listed in calendar-roles.json may be proposed away, never in
        // auto mode, only by its own approval, deleting exactly that one event.
        let small = """
        {"version": 2, "tracks": [
         {"id": "cs", "kind": "goal", "title": "CS", "rule": "all", "group": "school", "vision": "v", "standing": "s", "children": [
          {"id": "a", "kind": "task", "title": "Write proof A", "owner": "me", "done": false, "due": "\(day(1))", "estimate": 60, "workType": "deep"},
          {"id": "b", "kind": "task", "title": "Write proof B", "owner": "me", "done": false, "due": "\(day(2))", "estimate": 60, "workType": "deep"}]}
        ]}
        """
        try? ((try? OrderedJSON.parse(small).serialized(.init(indent: "  "))) ?? "").write(to: model.store.tracksFile, atomically: true, encoding: .utf8)
        model.calendarSnapshot = CalendarSnapshot(events: [
            CalendarEvent(id: "cls", title: "Class", start: at(1, 11, 30), end: at(1, 13)),
            CalendarEvent(id: "study", title: "PS study (old plan)", start: at(1, 13, 30), end: at(1, 15), description: "#lifeplan #school"),
            CalendarEvent(id: "lab", title: "Lab", start: at(1, 16), end: at(1, 18)),
            CalendarEvent(id: "gym", title: "Gym", start: at(1, 19, 30), end: at(1, 20, 30), description: "#lifeplan"),
        ], fetchedAt: Date(), from: today, to: at(14, 0))
        model.store.saveCalendarRoles(CalendarRoles(replaceable: ["study": "cs/a"]))
        model.reloadTracks(force: true)
        model.settings.calendarMode = .auto
        try? fm.removeItem(at: dir.appendingPathComponent("deleted.txt"))
        _ = await model.replanDay(day: tomorrow, reason: "roles")
        let repl = model.planSuggestions.filter { $0.replacesEvent != nil }
        check(repl.count == 1 && repl[0].replacesEvent == "study", "one proposed block replaces the one-off study block (\(model.planSuggestions.map { "\($0.title) \($0.replacesEvent ?? "-")" }))")
        check(!model.planSuggestions.contains { s in ["cls", "lab", "gym"].contains { id in
            let e = model.calendarSnapshot!.events.first { $0.id == id }!; return s.start < e.end && s.end > e.start } },
              "nothing is proposed over the class, the lab or the gym")
        _ = await waitUntil(20) { !model.calendarWriteRunning }
        check(model.calendarSnapshot?.events.contains { $0.id == "study" } == true && !fm.fileExists(atPath: dir.appendingPathComponent("deleted.txt").path),
              "auto mode writes the plain blocks but never replaces one of his")
        model.settings.calendarMode = .suggest
        if let r = model.planSuggestions.first(where: { $0.replacesEvent != nil }) {
            model.approvePlan([r])
            _ = await waitUntil(30) { !model.calendarWriteRunning && model.tracks.node(at: NodeAddress(r.address)!)?.plannedEvent?.id == "repl-1" }
            let deleted = ((try? String(contentsOf: dir.appendingPathComponent("deleted.txt"), encoding: .utf8)) ?? "").split(separator: "\n")
            check(deleted == ["study"], "approving it deletes exactly that one event (\(deleted))")
            check(model.calendarSnapshot?.events.contains { $0.id == "study" } == false
                  && model.tracks.node(at: NodeAddress(r.address)!)?.plannedEvent?.id == "repl-1",
                  "…and the new block is on the calendar and on its task")
            let replCall = calls().last { prompt(of: $0).contains("Calendar replacement") }.map { c in c["args"] as? [String] ?? [] } ?? []
            let tools = replCall.firstIndex(of: "--allowed-tools").map { replCall[$0 + 1] } ?? ""
            check(tools.contains("delete_event") && tools.contains("create_event") && !tools.contains("update_event"),
                  "the replacement run may only delete and create")
        } else { check(false, "a replacement to approve") }
    }
}
#endif
