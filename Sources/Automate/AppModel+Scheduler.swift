import AppKit
import AutomateCore

/// The Estimate… sheet's draft.
struct EstimateDraft: Identifiable, Equatable {
    let id = UUID()
    var track: String
    var path: [String]
    var minutes: Int
    var workType: String
}

/// Tracks phase 4: the calendar scheduler. One read-only run reads the next 14 days (list_events, parsed straight from
/// its tool results); planning, capacity and sync are deterministic (AutomateCore/Scheduler.swift); approved blocks
/// are written by one batched run. Events the scheduler didn't create are never changed.
extension AppModel {
    var schedulerRules: SchedulerRules {
        var r = SchedulerRules()
        r.dayStart = settings.scheduleDayStart
        r.dayEnd = settings.scheduleDayEnd
        r.weekendDays = settings.weekendDays
        r.weekendStart = settings.scheduleWeekendStart
        r.weekendEnd = settings.scheduleWeekendEnd
        return r
    }

    /// Re-plan from the cached calendar (cheap; on every tracks reload and calendar refresh).
    func recomputePlan(now: Date = Date()) {
        guard settings.effortEstimates, let snap = calendarSnapshot, !tracks.isEmpty else {
            if !planSuggestions.isEmpty { planSuggestions = [] }
            if !capacityWarnings.isEmpty { capacityWarnings = [] }
            return
        }
        let skip = Set(schedule.skipped.filter { $0.value > now }.keys)
        var (plan, unplaced) = Scheduler.plan(tracks: tracks, events: snap.events, rules: schedulerRules, now: now, skip: skip)
        if bidsOn {
            // The bottom-up day plan replaces the rule-based one (nothing proposed until it has run today).
            let bp = currentBidPlan
            plan = bp.map { Bids.suggestions(Bids.live($0, tracks: tracks, events: snap.events, now: now, skip: skip, roles: calendarRoles), tracks: tracks) } ?? []
            unplaced = (bp?.leftOut ?? []).filter { $0.reason != "not picked today" }.map { Unplaced(address: $0.task, title: $0.title, reason: $0.reason) }
        }
        let warnings = Scheduler.capacity(tracks: tracks, events: snap.events, rules: schedulerRules, now: now)
        if plan != planSuggestions { planSuggestions = plan }
        if unplaced != planUnplaced { planUnplaced = unplaced }
        if warnings != capacityWarnings { capacityWarnings = warnings }
    }

    // MARK: - Reading the calendar

    /// Read the next 14 days every 3 hours (or now, with `force`). Held while loops are held.
    func refreshCalendarIfDue(force: Bool = false, now: Date = Date()) {
        guard settings.effortEstimates, tracksFileExists, !calendarFetchRunning, !calendarWriteRunning,
              let location = claude, loopsHeldReason == nil else { return }
        if !force, let last = calendarSnapshot?.fetchedAt, now.timeIntervalSince(last) < 3 * 3600 { return }
        let from = Calendar.current.startOfDay(for: now)
        let days = 14
        var request = ClaudeRequest(prompt: Scheduler.fetchPrompt(from: from, days: days), cwd: store.scratchDir)
        request.model = "haiku"
        request.effort = "low"
        request.permissionMode = PermissionMode.dontAsk
        request.allowedTools = ["mcp__claude_ai_Google_Calendar__list_events"]
        request.sessionName = "Automate: read calendar"
        guard let session = try? ClaudeSession.start(request, location: location, timeout: 600) else { return }
        calendarFetchRunning = true
        Task { @MainActor in
            var results: [String] = []
            var outcome = TranscriptReducer.Outcome()
            var items: [TranscriptItem] = []
            for await event in session.events {
                if case let .toolResult(_, text, isError) = event, !isError { results.append(text) }
                if case let .usage(windows) = event { self.noteUsage(windows, from: session) }
                TranscriptReducer.apply(event, to: &items, outcome: &outcome)
            }
            self.calendarFetchRunning = false
            self.finishCalendarRead(toolResults: results, from: from, days: days, failed: outcome.isError,
                                    message: outcome.finalText)
        }
    }

    // MARK: - Calendar changes made in threads and loops

    /// A thread or loop created, updated or deleted an event: fix the cached calendar now (Today, the plan and the
    /// sync follow). Returns true when the result couldn't be applied and the calendar should be read again.
    /// Nothing cached yet = nothing to correct (the next read gets it).
    @discardableResult
    func applyCalendarChange(_ change: CalendarWrites.Change, now: Date = Date()) -> Bool {
        guard var snap = calendarSnapshot else { return false }
        if case .needsRead = change { return true }
        guard snap.apply(change) else { return false }
        calendarSnapshot = snap
        store.saveCalendar(snap)
        applyCalendarSync(now: now)
        return false
    }

    /// Read the calendar again soon (a few seconds' debounce, so several writes cost one read), waiting for a read
    /// or write already under way. Same holds as any read (loops held, scheduler off).
    func requestCalendarRead(after delay: Duration = .seconds(5)) {
        calendarReadRequest?.cancel()
        calendarReadRequest = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            for _ in 0..<20 {
                guard let self, !Task.isCancelled else { return }
                if !self.calendarFetchRunning && !self.calendarWriteRunning { break }
                try? await Task.sleep(for: .seconds(30))
            }
            guard let self, !Task.isCancelled else { return }
            self.calendarReadRequest = nil
            self.refreshCalendarIfDue(force: true)
        }
    }

    /// Turn the fetch run's tool results into the cached calendar, then sync, link and re-plan.
    func finishCalendarRead(toolResults: [String], from: Date, days: Int, failed: Bool, message: String?, now: Date = Date()) {
        var byId: [String: CalendarEvent] = [:]
        var parsed = 0
        for text in toolResults {
            guard let events = Scheduler.eventsFromToolResult(text) else { continue }
            parsed += 1
            for e in events { byId[e.id] = e }
        }
        guard parsed > 0 else {
            schedule.lastFetchError = failed ? "Reading the calendar failed: \(String((message ?? "").prefix(200)))"
                : "No calendar results came back (are the Google Calendar tools connected for Claude Code?)"
            store.saveSchedule(schedule)
            return
        }
        schedule.lastFetchError = parsed < days ? "Read \(parsed) of \(days) days" : nil
        store.saveSchedule(schedule)
        calendarSnapshot = CalendarSnapshot(events: byId.values.sorted { $0.start < $1.start }, fetchedAt: now, from: from,
                                            to: Calendar.current.date(byAdding: .day, value: days, to: from)!)
        store.saveCalendar(calendarSnapshot!)
        applyCalendarSync(now: now)
    }

    /// Moved blocks update their task, deleted ones clear it, ended ones ask "Did you do it?"; existing #lifeplan
    /// blocks that name an open task are linked to it. Then re-plan (and in auto mode, write the plan).
    func applyCalendarSync(now: Date = Date()) {
        guard let snap = calendarSnapshot, tracksFileExists, tracksError == nil else { return }
        var edits: [(NodeAddress, OrderedJSON?)] = []
        var notes: [(NodeAddress, String)] = []
        for change in Scheduler.sync(tracks: tracks, snapshot: snap, now: now) {
            switch change {
            case let .moved(address, start, end):
                guard let a = NodeAddress(address), let p = tracks.node(at: a)?.plannedEvent else { continue }
                edits.append((a, PlannedEvent(id: p.id, start: start, end: end, linked: p.linked).json))
                notes.append((a, "Calendar block moved to \(Self.blockTime(start, end))."))
            case let .deleted(address):
                guard let a = NodeAddress(address) else { continue }
                edits.append((a, nil))
                notes.append((a, "Calendar block was deleted: back to unplanned."))
            case let .passed(address, title, end):
                if evidence.ask(address: address, title: title, proof: "Planned block ended \(Self.blockTime(end, nil))",
                                verified: false, now: now) {
                    evidence.looksDone[evidence.looksDone.count - 1].block = true
                }
            }
        }
        let planned = Scheduler.applying(Dictionary(edits.compactMap { a, j in j.flatMap { PlannedEvent($0) }.map { (a.description, $0) } },
                                                    uniquingKeysWith: { a, _ in a }), to: tracks)
        for link in Scheduler.lifeplanLinks(tracks: planned, events: snap.events, now: now)
        where !edits.contains(where: { $0.0.description == link.address }) {
            guard let a = NodeAddress(link.address) else { continue }
            edits.append((a, PlannedEvent(id: link.event.id, start: link.event.start, end: link.event.end, linked: true).json))
            notes.append((a, "Linked to your calendar block \"\(link.event.title)\", \(Self.blockTime(link.event.start, link.event.end))."))
        }
        if !edits.isEmpty {
            editTracks { root in
                for (a, j) in edits { try? Tracks.setFields([("plannedEvent", j)], track: a.track, path: a.path, in: &root) }
            }
            for (a, text) in notes {
                try? NodeNotes.append(kind: .note, source: "calendar", body: text, at: a, in: store.tracksNotesDir,
                                      title: tracks.node(at: a)?.title)
            }
        }
        saveEvidence()
        recomputePlan(now: now)
        if settings.calendarMode == .auto, loopsHeldReason == nil {
            let plain = planSuggestions.filter { $0.replacesEvent == nil } // replacing one of his blocks always asks him
            if !plain.isEmpty { writeBlocks(plain) }
        }
    }

    static func blockTime(_ start: Date, _ end: Date?) -> String {
        let day = start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        let s = start.formatted(date: .omitted, time: .shortened)
        return end.map { "\(day) \(s)–\($0.formatted(date: .omitted, time: .shortened))" } ?? "\(day) \(s)"
    }

    // MARK: - Writing approved blocks

    /// Create these blocks with one batched run (create_event only, notificationLevel NONE, no attendees) and store
    /// each created event's id on its task.
    func writeBlocks(_ suggestions: [PlanSuggestion]) {
        guard !suggestions.isEmpty, !calendarWriteRunning, let location = claude else { return }
        let items = suggestions.map { s in
            Scheduler.WriteItem(key: s.id, title: s.title, start: s.start, end: s.end,
                                description: Self.blockDescription(s),
                                colorId: tracks.firstIndex { $0.id == s.trackId }.map(Scheduler.colorId(trackIndex:)))
        }
        var request = ClaudeRequest(prompt: Scheduler.writePrompt(items), cwd: store.scratchDir)
        request.model = "haiku"
        request.effort = "low"
        request.permissionMode = PermissionMode.dontAsk
        request.allowedTools = ["mcp__claude_ai_Google_Calendar__create_event"]
        request.sessionName = "Automate: add planned blocks"
        guard let session = try? ClaudeSession.start(request, location: location, timeout: 900) else { return }
        calendarWriteRunning = true
        let bySuggestion = Dictionary(suggestions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        Task { @MainActor in
            var results: [String] = []
            var outcome = TranscriptReducer.Outcome()
            var trail: [TranscriptItem] = []
            for await event in session.events {
                if case let .toolResult(_, text, isError) = event, !isError { results.append(text) }
                TranscriptReducer.apply(event, to: &trail, outcome: &outcome)
            }
            self.calendarWriteRunning = false
            let ids = Scheduler.parseWritten(reply: outcome.finalText ?? "", toolResults: results, items: items)
            self.storeWritten(ids, suggestions: bySuggestion, items: items)
            if ids.count < items.count {
                self.schedule.lastWriteError = "\(items.count - ids.count) of \(items.count) blocks weren't confirmed"
                    + (outcome.isError ? ": \(String((outcome.finalText ?? "").prefix(160)))" : "")
            } else {
                self.schedule.lastWriteError = nil
            }
            self.schedule.lastWriteAt = Date()
            self.store.saveSchedule(self.schedule)
        }
    }

    func storeWritten(_ ids: [String: String], suggestions: [String: PlanSuggestion], items: [Scheduler.WriteItem]) {
        guard !ids.isEmpty else { return }
        var created: [CalendarEvent] = []
        editTracks { root in
            for (key, id) in ids {
                guard let s = suggestions[key], let a = NodeAddress(s.address) else { continue }
                try? Tracks.setFields([("plannedEvent", PlannedEvent(id: id, start: s.start, end: s.end).json)],
                                      track: a.track, path: a.path, in: &root)
            }
        }
        for (key, id) in ids {
            guard let s = suggestions[key], let a = NodeAddress(s.address), let item = items.first(where: { $0.key == key }) else { continue }
            created.append(CalendarEvent(id: id, title: s.title, start: s.start, end: s.end, description: item.description))
            try? NodeNotes.append(kind: .note, source: "calendar", body: "Planned: \(Self.blockTime(s.start, s.end)) (added to your calendar).",
                                  at: a, in: store.tracksNotesDir, title: s.title)
        }
        // Busy right away, before the next read.
        if var snap = calendarSnapshot {
            snap.events = (snap.events + created).sorted { $0.start < $1.start }
            calendarSnapshot = snap
            store.saveCalendar(snap)
        }
        recomputePlan()
    }

    // MARK: - Actions

    /// Add these blocks. A block that replaces one of his events is only ever written on its own (one event per
    /// approval); in a batch those are left out.
    func approvePlan(_ suggestions: [PlanSuggestion]) {
        if suggestions.count == 1, suggestions[0].replacesEvent != nil { writeReplacement(suggestions[0]); return }
        writeBlocks(suggestions.filter { $0.replacesEvent == nil })
    }

    static func blockDescription(_ s: PlanSuggestion) -> String {
        var why = s.chain.map { s.why + "\n" + Bids.chainText($0) } ?? s.why
        if let slot = s.inside { why += "\nIn your \(slot) slot." }
        if let r = s.replacesTitle { why += "\nReplaced your block \"\(r)\"." }
        return Scheduler.eventDescription(why: why, address: s.address)
    }

    /// Approved replacement: delete that one event (a single event or one instance, never a series), then create the
    /// new block. The deleted block's task loses its slot (the calendar sync notes it) and is planned again later.
    func writeReplacement(_ s: PlanSuggestion) {
        guard let old = s.replacesEvent, !calendarWriteRunning, let location = claude else {
            if calendarWriteRunning { banner = "A calendar change is already running; try again in a moment." }
            return
        }
        let item = Scheduler.WriteItem(key: s.id, title: s.title, start: s.start, end: s.end, description: Self.blockDescription(s),
                                       colorId: tracks.firstIndex { $0.id == s.trackId }.map(Scheduler.colorId(trackIndex:)))
        var request = ClaudeRequest(prompt: Scheduler.replacePrompt(deleteId: old, deleteTitle: s.replacesTitle ?? "", item: item), cwd: store.scratchDir)
        request.model = "haiku"
        request.effort = "low"
        request.permissionMode = PermissionMode.dontAsk
        request.allowedTools = ["mcp__claude_ai_Google_Calendar__delete_event", "mcp__claude_ai_Google_Calendar__create_event"]
        request.sessionName = "Automate: replace a calendar block"
        guard let session = try? ClaudeSession.start(request, location: location, timeout: 600) else { return }
        calendarWriteRunning = true
        Task { @MainActor in
            var results: [String] = []
            var outcome = TranscriptReducer.Outcome()
            var trail: [TranscriptItem] = []
            for await event in session.events {
                if case let .toolResult(_, text, isError) = event, !isError { results.append(text) }
                TranscriptReducer.apply(event, to: &trail, outcome: &outcome)
            }
            self.calendarWriteRunning = false
            let reply = outcome.finalText ?? ""
            let deleted = Scheduler.replacementDeleted(reply: reply, toolResults: results, eventId: old)
            if deleted, var snap = self.calendarSnapshot {
                snap.events.removeAll { $0.id == old }
                self.calendarSnapshot = snap
                self.store.saveCalendar(snap)
            }
            let ids = Scheduler.parseWritten(reply: reply, toolResults: results, items: [item])
            self.storeWritten(ids, suggestions: [s.id: s], items: [item])
            self.schedule.lastWriteError = ids.isEmpty || !deleted
                ? "Replacing \"\(s.replacesTitle ?? "the block")\" wasn't confirmed" + (outcome.isError ? ": \(String(reply.prefix(160)))" : "")
                : nil
            self.schedule.lastWriteAt = Date()
            self.store.saveSchedule(self.schedule)
            self.applyCalendarSync()
        }
    }

    /// Not this week: the task isn't suggested again for 3 days.
    func skipSuggestion(_ s: PlanSuggestion) {
        schedule.skipped[s.address] = Date().addingTimeInterval(3 * 86400)
        schedule.skipped = schedule.skipped.filter { $0.value > Date() }
        store.saveSchedule(schedule)
        recomputePlan()
    }

    /// "Did you do it?" → Done.
    func blockDone(_ item: EvidenceState.LooksDone) {
        guard let a = NodeAddress(item.address) else { return }
        setDone(true, track: a.track, path: a.path)
        try? NodeNotes.append(kind: .note, source: "you", body: "Done in its planned block (\(item.proof.lowercased())).", at: a,
                              in: store.tracksNotesDir, title: item.title)
        evidence.looksDone.removeAll { $0.id == item.id }
        saveEvidence()
    }

    /// "Did you do it?" → Reschedule: forget the old block; the planner suggests a new one.
    func rescheduleBlock(_ item: EvidenceState.LooksDone) {
        guard let a = NodeAddress(item.address) else { return }
        editTracks { try Tracks.setFields([("plannedEvent", nil)], track: a.track, path: a.path, in: &$0) }
        try? NodeNotes.append(kind: .note, source: "you", body: "Not done in its block: rescheduling.", at: a,
                              in: store.tracksNotesDir, title: item.title)
        evidence.looksDone.removeAll { $0.id == item.id }
        schedule.skipped[item.address] = nil
        store.saveSchedule(schedule)
        saveEvidence()
        recomputePlan()
    }

    /// Set a task's estimate (minutes) and work type in the file.
    func setEstimate(_ d: EstimateDraft) {
        editTracks { try Tracks.setFields([("estimate", .number(String(d.minutes))), ("workType", .string(d.workType))],
                                          track: d.track, path: d.path, in: &$0) }
    }

    /// Blocks planned for the next 7 days (created or linked), soonest first.
    var plannedThisWeek: [(TrackItem, PlannedEvent, Track)] {
        let end = Date().addingTimeInterval(7 * 86400)
        return tracks.flatMap { t in
            Tracks.openItems(t, in: tracks, includeHeld: true).compactMap { item -> (TrackItem, PlannedEvent, Track)? in
                guard let p = item.node.plannedEvent, p.end > Date(), p.start < end else { return nil }
                return (item, p, t)
            }
        }.sorted { $0.1.start < $1.1.start }
    }

    /// Capacity lines for the morning text (the overall one first).
    var capacityLines: [String] { capacityWarnings.prefix(2).map(\.text) }

    // MARK: - Work on this goal

    /// Open claude/draft tasks under a goal that a thread can start on (unblocked, with a prompt).
    func claudeTasks(under track: Track, path: [String]) -> [TrackItem] {
        let a = NodeAddress(track: track.id, path: path)
        return Tracks.startableItems(track, in: tracks).filter { a.contains(NodeAddress(track: track.id, path: $0.path)) }
    }

    /// The goal's track chat (a coordinator filed under it, made if it has none) hands out the goal's open
    /// claude/draft tasks (each to a thread filed under its task) and reports at the goal level. It opens in the pane
    /// beside the Tracks page.
    @discardableResult
    func workOnGoal(track: Track, path: [String]) -> UUID? {
        guard let goal = track.node(at: path) else { return nil }
        let a = NodeAddress(track: track.id, path: path)
        let tasks = claudeTasks(under: track, path: path)
        guard let id = ensureTrackChat(a) else { return nil }
        let list = tasks.isEmpty ? "(none open right now: look at the goal's other open parts and say what's next)"
            : tasks.map { item in
                "- `\(([track.id] + item.path).joined(separator: "/"))` \(item.title) (\(item.node.owner))\n  prompt: \(item.node.prompt ?? "")"
            }.joined(separator: "\n")
        let project = trackProject(track).map { "project \"\($0.name)\"" } ?? "no project (research threads)"
        let message = """
        Work on this goal: "\(goal.title)" (`\(a.description)`).

        Hand each open Claude task below to its own thread with a dispatch task file: "project" = \(project), \
        "title" = the task's title, "track" = its address, "message" = its prompt plus anything from the context below \
        that it needs. "draft" tasks are prepared only, never sent. Don't hand out tasks that are blocked or done.
        When their reports come back, check off the tasks that are really done (with the track edit command), and reply \
        at the goal level: what got done, what's next, and what needs \(UserName.name) (with their tasks under this goal and their dues).

        Open Claude tasks under it:
        \(list)

        ---
        \(nodeBrief(a) ?? "")
        """
        send(message, in: id)
        openTrackChat(a)
        return id
    }

    // MARK: - Moments

    /// Moments whose time passed while still open: "Did it happen?" (once per due time).
    func askPassedMoments(now: Date = Date()) {
        guard settings.effortEstimates, tracksFileExists else { return }
        var changed = false
        for m in Scheduler.passedMoments(tracks: tracks, events: calendarSnapshot?.events ?? [], now: now) {
            let when = AppModel.blockTime(m.at, nil)
            if evidence.ask(address: m.address, title: m.title, proof: "Was at \(when)", verified: false, now: now) {
                evidence.looksDone[evidence.looksDone.count - 1].moment = true
                changed = true
            }
        }
        if changed { saveEvidence() }
    }

    /// "Did it happen?" → Missed: give it a new date and time (it stays a moment).
    func missedMoment(_ item: EvidenceState.LooksDone, newDue: Date) {
        guard let a = NodeAddress(item.address) else { return }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        let due = f.string(from: newDue)
        editTracks { try Tracks.setFields([("due", .string(due)), ("plannedEvent", nil)], track: a.track, path: a.path, in: &$0) }
        try? NodeNotes.append(kind: .note, source: "you", body: "Didn't happen (\(item.proof.lowercased())); new time \(AppModel.blockTime(newDue, nil)).",
                              at: a, in: store.tracksNotesDir, title: item.title)
        evidence.looksDone.removeAll { $0.id == item.id }
        saveEvidence()
        recomputePlan()
    }
}
