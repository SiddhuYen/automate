#if DEBUG
import AppKit
import SwiftUI
import AutomateCore

/// `AUTOMATE_DATA_DIR=<a copy of real data> Automate --bids-dryrun <dir> [--day today|tomorrow] [--twice]`: the whole
/// bottom-up plan with the real claude (haiku/sonnet, no tools) on the copy's tracks and cached calendar. Nothing is
/// written to the calendar (suggest mode) or to tracks.json; bids.json and priorities.md land in the copy. Prints the
/// day, every track's list, the runs' time and cost, and renders the Calendar page (day + week) to PNGs.
@MainActor
enum BidsDryRun {
    static func run(into dir: URL) {
        guard ProcessInfo.processInfo.environment["AUTOMATE_DATA_DIR"] != nil else {
            print("Set AUTOMATE_DATA_DIR to a scratch copy first.")
            exit(1)
        }
        NSApp.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let args = CommandLine.arguments
        let model = AppModel.shared
        model.bootstrapped = true // no timers, loops or messaging
        model.calendarSnapshot = model.store.loadCalendar()
        model.schedule = model.store.loadSchedule()
        model.evidence = model.store.loadEvidence()
        model.dayLog = model.store.loadDayLog() ?? DayLog(day: "")
        model.settings.effortEstimates = true
        model.settings.bidPlanning = true
        model.settings.calendarMode = .suggest
        model.bidCache = model.store.loadBids()
        model.reloadTracks(force: true)
        model.detectedClaude = ClaudeLocator.locate()
        // `--open-lifeplan`: what the planner would do if his Claude-made #lifeplan work blocks were free time
        // (classes, meetings, gym, wind-down, family stay fixed). Memory only; the copy's calendar.json is untouched.
        if args.contains("--open-lifeplan"), var snap = model.calendarSnapshot {
            let keep = ["gym", "run", "wind down", "lesson", "family", "flight", "dinner", "lunch", "meeting", "tutoring", "class", "lecture", "section"]
            let before = snap.events.count
            snap.events.removeAll { e in e.isLifeplan && !keep.contains { e.title.lowercased().contains($0) } }
            print("Opened \(before - snap.events.count) #lifeplan work blocks (in memory only)")
            model.calendarSnapshot = snap
        }
        // What the app does after every calendar read: link his blocks to their tasks (in the copy only).
        model.applyCalendarSync()
        if args.contains("--fresh-plan") { model.bidCache.plan = nil } // re-run the planner, keep the cached lists
        let cal = Calendar.current
        let dayArg = args.firstIndex(of: "--day").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "tomorrow"
        let day = dayArg == "today" ? cal.startOfDay(for: Date())
            : Tracks.dueDate(dayArg).map { cal.startOfDay(for: $0) } ?? cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date()))!
        Task { @MainActor in
            print("Tracks: \(model.tracks.count), calendar read \(model.calendarSnapshot?.fetchedAt.formatted() ?? "never"), claude: \(model.claude?.executable ?? "none")")
            let t0 = Date()
            guard let plan = await model.replanDay(day: day, reason: "dry run") else {
                print("No plan: \(model.replanError ?? "?")")
                exit(1)
            }
            print(report(plan, model: model, day: day, seconds: Date().timeIntervalSince(t0)))
            if args.contains("--twice") {
                let t1 = Date()
                let again = await model.replanDay(day: day, reason: "dry run again")
                print("\nSecond re-plan right after (nothing changed): \(again?.stats.summary ?? "none") in \(String(format: "%.1f", Date().timeIntervalSince(t1))) s")
            }
            var text = report(plan, model: model, day: day, seconds: plan.stats.seconds)
            text += "\n\nPrompts are rebuilt from the copy; bids.json: \(model.store.bidsFile.path)\n"
            try? text.write(to: dir.appendingPathComponent("plan.txt"), atomically: true, encoding: .utf8)
            let height = 2600.0
            func page(_ m: CalendarMode) -> some View {
                CalendarContent(forceMode: m, forceDay: day).fixedSize(horizontal: false, vertical: true)
                    .frame(width: 1100, height: height, alignment: .top).clipped().environment(model)
            }
            Snapshots.render(page(.day), size: CGSize(width: 1100, height: height), to: dir.appendingPathComponent("calendar-day.png")) {
                Snapshots.render(page(.week), size: CGSize(width: 1100, height: height), to: dir.appendingPathComponent("calendar-week.png")) {
                    exit(0)
                }
            }
        }
    }

    static func report(_ plan: BidPlan, model: AppModel, day: Date, seconds: Double) -> String {
        let t: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }
        var lines = ["", "=== \(day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())) (planner: \(plan.source)) ==="]
        if let n = plan.note { lines.append("Note: " + n) }
        let items = model.calendarItems(on: day).filter { $0.kind != .proposed }
        let replaced = Set(plan.blocks.compactMap(\.replaces))
        let roles = model.store.loadCalendarRoles()
        let blocks = plan.blocks.map { b in
            (start: b.start, line: "\(t(b.start))–\(t(b.end))  ▶ \(b.title) [\(model.track(b.trackId)?.name ?? b.trackId)]"
                + (b.replacesTitle.map { " REPLACES \"\($0)\"" } ?? "") + (b.inside.map { " IN \"\($0)\" slot" } ?? "")
                + " — \(b.calendarReason ?? "")")
        }
        let fixed = items.map { i -> (start: Date, line: String) in
            let ev = model.calendarSnapshot?.events.first { $0.id == i.id }
            let role = ev.map { roles.role(of: $0, tracks: model.tracks) }
            let tag = replaced.contains(i.id) ? "  ✗ " : role == .replaceable ? "  r " : { if case .container = role { return "  □ " }; return "    " }()
            return (start: i.start, line: "\(t(i.start))–\(t(i.end))\(tag)\(i.title)")
        }
        for x in (blocks + fixed).sorted(by: { $0.start < $1.start }) { lines.append(x.line) }
        lines.append("(▶ proposed · ✗ would be replaced · r replaceable, kept · □ his slot)")
        lines.append("\nWhy-chains:")
        for b in plan.blocks {
            lines.append("- \(b.title): " + b.chain.map { "\($0.title): \($0.reason)" }.joined(separator: " ← "))
        }
        lines.append("\nLeft out (\(plan.leftOut.count)):")
        for l in plan.leftOut.prefix(25) { lines.append("- \(l.title): \(l.reason)") }
        lines.append("\nEach track's whole-day list:")
        for tr in model.tracks where tr.group != "parked" {
            guard let b = model.bidCache.bids[tr.id] else { continue }
            lines.append("## \(tr.name) (\(b.source), \(Scheduler.hours(b.minutes)))")
            for (i, it) in b.items.enumerated() {
                let picked = plan.blocks.contains { $0.task == it.task } ? " ✓" : ""
                lines.append("  \(i + 1). \(it.title) \(it.minutes) min — \(it.reason)\(picked)")
            }
        }
        let s = plan.stats
        lines.append("\nRuns (\(s.summary); wall \(String(format: "%.0f", seconds)) s, API-equivalent cost $\(String(format: "%.2f", s.costUSD))):")
        for r in s.runs { lines.append("- \(r.model) \(String(format: "%.0f", r.seconds)) s $\(String(format: "%.3f", r.costUSD ?? 0)) \(r.ok ? "" : "FAILED ")\(r.label)\(r.error.map { ": " + $0 } ?? "")") }
        return lines.joined(separator: "\n")
    }
}
#endif
