import AppKit
import AutomateCore

/// One thing on the Calendar page's grid: an event, a planned block, or a proposed one.
struct CalItem: Identifiable, Equatable {
    enum Kind: Equatable { case event, work, planned, proposed }
    var id: String
    var title: String
    var start: Date
    var end: Date
    var kind: Kind
    var trackId: String?
    var task: String?
    /// Why each level picked it, when the day plan did.
    var chain: [BidReason]?
    /// Today's block (check off, skip, reschedule).
    var block: DayBlock?
    var suggestion: PlanSuggestion?
    var state: FlowBlock.State?
    /// A proposed block would take this event's place.
    var willBeReplaced = false
    /// It belongs to a parked track: drawn faded.
    var parked = false
}

/// Bottom-up day planning (AutomateCore/Bids.swift): every goal and track bids for the day, the planner fits the bids
/// into the calendar. Once a day, on Re-plan, and when something asks for it (`requestReplan`, `Automate --replan`).
extension AppModel {
    var bidsOn: Bool { settings.effortEstimates && settings.bidPlanning }

    /// The current plan (today's or tomorrow's; an older one is ignored).
    var currentBidPlan: BidPlan? {
        guard bidsOn, let p = bidCache.plan, p.day >= DayLog.dayKey(Date()) else { return nil }
        return p
    }

    /// The hook for anything that reorganizes tracks (the track chat, a thread): re-plan soon. Several calls in a row
    /// cost one re-plan, and only goals whose subtree changed are asked again.
    func requestReplan(tracks: [String] = [], reason: String, after delay: Duration = .seconds(8)) {
        guard bidsOn else { return }
        replanRequest?.cancel()
        replanRequest = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            for _ in 0..<40 where self.replanRunning || self.calendarFetchRunning {
                try? await Task.sleep(for: .seconds(15))
            }
            guard !Task.isCancelled else { return }
            self.replanRequest = nil
            await self.replanDay(reason: reason + (tracks.isEmpty ? "" : " (\(tracks.joined(separator: ", ")))"))
        }
    }

    /// `Automate --replan` dropped a request file: pick it up.
    func importReplanRequest() {
        guard let r = store.loadReplanRequest() else { return }
        try? FileManager.default.removeItem(at: store.replanRequestFile)
        requestReplan(tracks: r.tracks, reason: r.reason, after: .seconds(2))
    }

    /// Once a day at the chosen time (after a fresh calendar read).
    func replanDailyIfDue(now: Date = Date()) {
        guard bidsOn, tracksFileExists, !replanRunning, !calendarFetchRunning, claude != nil || bidRunnerOverride != nil,
              loopsHeldReason == nil, let snap = calendarSnapshot else { return }
        let key = DayLog.dayKey(now)
        let cal = Calendar.current
        guard bidCache.lastDaily != key,
              cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now) >= settings.replanMinute else { return }
        if now.timeIntervalSince(snap.fetchedAt) > 3 * 3600 { refreshCalendarIfDue(force: true); return }
        bidCache.lastDaily = key
        store.saveBids(bidCache)
        Task { await replanDay(reason: "daily") }
    }

    /// Bid (changed goals only) and plan the day. `day` nil = today while a useful stretch is left, else tomorrow.
    @discardableResult
    func replanDay(day: Date? = nil, reason: String, now: Date = Date()) async -> BidPlan? {
        guard !replanRunning else { return nil }
        guard settings.effortEstimates else { replanError = "Turn on \"Plan my tasks into free calendar time\" in Settings first."; return nil }
        guard tracksFileExists, tracksError == nil, !tracks.isEmpty else { replanError = "No tracks to plan."; return nil }
        guard let snap = calendarSnapshot else {
            replanError = "Read your calendar first."
            refreshCalendarIfDue(force: true)
            return nil
        }
        let runner: BidRunner
        if let r = bidRunnerOverride { runner = r }
        else if let location = claude, !signedOut { runner = Self.bidRunner(location: location, cwd: store.scratchDir) }
        else { replanError = signedOut ? "Claude is signed out." : "Claude Code wasn't found."; return nil }
        replanRunning = true
        replanError = nil
        replanStatus = "Starting…"
        let rules = schedulerRules
        let planDay = day ?? Bids.planDay(now: now, events: snap.events, rules: rules)
        let onCalendar = Set(snap.events.map(\.id))
        var plannedBusy: [(Date, Date)] = []
        for t in tracks {
            func walk(_ n: TrackNode) {
                if let p = n.plannedEvent, !onCalendar.contains(p.id), p.end > now, !Tracks.isComplete(n) { plannedBusy.append((p.start, p.end)) }
                n.children.forEach(walk)
            }
            walk(t.root)
        }
        let input = Bids.Input(tracks: tracks, events: snap.events, rules: rules, now: now, day: planDay,
                               priorities: store.loadPriorities(), notesDir: store.tracksNotesDir,
                               skip: Set(schedule.skipped.filter { $0.value > now }.keys), plannedBusy: plannedBusy,
                               roles: store.loadCalendarRoles())
        let next = await Bids.replan(input, cache: bidCache, runner: runner) { status in
            Task { @MainActor in AppModel.shared.replanStatus = status }
        }
        bidCache = next
        store.saveBids(next)
        replanRunning = false
        replanStatus = nil
        if let p = next.plan, p.stats.runs.contains(where: { !$0.ok }) {
            replanError = "Some runs failed (" + p.stats.runs.filter { !$0.ok }.compactMap(\.error).prefix(1).joined() + "): rule-based lists were used there."
        }
        recomputePlan(now: Date())
        if settings.calendarMode == .auto, loopsHeldReason == nil {
            let plain = planSuggestions.filter { $0.replacesEvent == nil } // replacing one of his blocks always asks him
            if !plain.isEmpty { writeBlocks(plain) }
        }
        return next.plan
    }

    /// A real model run: claude -p, no tools, just the reply.
    nonisolated static func bidRunner(location: ClaudeLocation, cwd: URL) -> BidRunner {
        return { run in
            var request = ClaudeRequest(prompt: run.prompt, cwd: cwd)
            request.model = run.model
            request.effort = "low"
            request.permissionMode = PermissionMode.dontAsk
            request.tools = []
            request.appendSystemPrompt = run.system
            request.sessionName = "Automate: plan (\(run.label))"
            guard let session = try? ClaudeSession.start(request, location: location, timeout: 420) else {
                return BidRunResult(text: nil, error: "couldn't start claude")
            }
            var text: String?, cost: Double?, error: String?
            for await event in session.events {
                if case let .result(t, isError, c, _, _) = event {
                    if isError { error = String(t.prefix(200)) } else { text = t }
                    cost = c
                }
            }
            if text == nil && error == nil { error = "no reply" }
            return BidRunResult(text: text, costUSD: cost, error: error)
        }
    }

    // MARK: - What the pages show

    /// A goal's (or track's) list from the last plan.
    func bid(at address: String) -> NodeBid? { bidsOn ? bidCache.bids[address] : nil }

    /// Where the calendar put a task in the current plan.
    func plannedBlock(for task: String) -> PlanBlock? { currentBidPlan?.blocks.first { $0.task == task } }

    /// The why-chain for a task on the calendar (from the plan, or from its written block).
    func chain(for task: String?) -> [BidReason]? {
        guard let task else { return nil }
        return bidCache.plan?.blocks.first { $0.task == task }?.chain
    }

    /// Today's (or any day's) events and planned blocks, each with its task when there is one.
    func dayBlocks(on day: Date, now: Date = Date()) -> [DayBlock] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        // dayBlocks(now:) covers midnight to midnight of `now`'s day.
        return dayBlocks(now: start.addingTimeInterval(12 * 3600))
    }

    /// Everything on a day's grid: events (work blocks tinted by track), planned blocks, proposed blocks.
    func calendarItems(on day: Date, now: Date = Date()) -> [CalItem] {
        let cal = Calendar.current
        let isToday = cal.isDate(day, inSameDayAs: now)
        let blocks = dayBlocks(on: day, now: now)
        var states: [String: FlowBlock.State] = [:]
        if isToday {
            let flow = dayFlow(now: now)
            for f in flow.remaining + flow.done + flow.earlier { states[f.id] = f.state }
        }
        let replaced = Set(planSuggestions.compactMap(\.replacesEvent))
        var out = blocks.map { b in
            CalItem(id: b.id, title: b.title, start: b.start, end: b.end,
                    kind: b.task != nil ? .planned : (b.isWork ? .work : .event), trackId: b.trackId, task: b.task,
                    chain: chain(for: b.task), block: b, suggestion: nil, state: states[b.id], willBeReplaced: replaced.contains(b.id),
                    parked: b.parked)
        }
        let dayStart = cal.startOfDay(for: day), dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart)!
        for s in planSuggestions where s.start < dayEnd && s.end > dayStart {
            out.append(CalItem(id: "proposed-" + s.id, title: s.title, start: s.start, end: s.end, kind: .proposed, trackId: s.trackId,
                               task: s.address, chain: s.chain, block: nil, suggestion: s, state: nil))
        }
        return out.sorted { $0.start < $1.start }
    }

    /// "Plan: 2 h ago · 6 blocks · 3 runs, 94 s".
    var planAgeText: String {
        guard let p = bidCache.plan else { return "No day plan yet" }
        let day = Tracks.dueDate(p.day).map { Calendar.current.isDateInToday($0) ? "today" : Calendar.current.isDateInTomorrow($0) ? "tomorrow" : $0.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) } ?? p.day
        return "Plan for \(day), made \(p.madeAt.formatted(.relative(presentation: .named))) · \(p.blocks.count) blocks"
    }

    func savePriorities(_ text: String, replan: Bool) {
        store.savePriorities(text)
        if replan { requestReplan(reason: "priorities edited", after: .seconds(1)) }
    }
}
