import AppKit
import AutomateCore

/// Someone a node is waiting on.
struct WaitingItem: Identifiable, Equatable {
    var id: String { address }
    var address: String
    var title: String
    var trackName: String
    var who: String
    var since: Date?
    var until: String?
}

/// Tracks phase 7: what the Today page shows, the weekly review, and links from anywhere into the tree.
extension AppModel {
    /// Open a node on the Tracks page (a task opens its goal, so it's visible in the tree).
    func openNode(_ address: String) {
        guard let a = NodeAddress(address), let level = TrackNav.level(for: a, in: tracks) else {
            banner = "No track node \"\(address)\"."
            return
        }
        openTrackId = level.track
        openTrackPath = level.path
        highlightTrackPath = level.highlight
        selection = .tracks
    }

    /// Esc / ⌘[ on the Tracks page: one level up (a goal → its parent, a track → all tracks).
    func tracksGoUp() {
        let up = TrackNav.up(track: openTrackId, path: openTrackPath)
        highlightTrackPath = nil
        if up.track == nil { openTrackId = nil } else { openTrackPath = up.path }
    }

    /// Open a level (from a card or a breadcrumb).
    func openTrackLevel(_ track: String?, _ path: [String]) {
        highlightTrackPath = nil
        openTrackId = track
        openTrackPath = path
    }

    /// Today's calendar events and planned blocks, each with its task (done ones too) when there is one.
    func dayBlocks(now: Date = Date()) -> [DayBlock] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: now), end = cal.date(byAdding: .day, value: 1, to: start)!
        var byEvent: [String: (address: String, done: Bool, title: String, trackId: String, planned: PlannedEvent)] = [:]
        let roles = calendarRoles
        let parked = Set(tracks.filter { $0.group == "parked" }.map(\.id))
        for t in tracks {
            func walk(_ n: TrackNode, _ path: [String]) {
                if let p = n.plannedEvent, !path.isEmpty, !n.isDropped {
                    byEvent[p.id] = (([t.id] + path).joined(separator: "/"), Tracks.isComplete(n), n.title, t.id, p)
                }
                for c in n.children { walk(c, path + [c.id]) }
            }
            walk(t.root, [])
        }
        var out: [DayBlock] = []
        var seen = Set<String>()
        for e in calendarSnapshot?.events ?? [] where !e.allDay && !e.declined && e.start < end && e.end > start {
            let l = byEvent[e.id]
            let trackId = l?.trackId ?? roles.track(of: e)
            out.append(DayBlock(id: e.id, title: e.title, start: e.start, end: e.end, task: l?.address, taskDone: l?.done ?? false,
                                trackId: trackId, isWork: l != nil || Scheduler.isWorkBlock(e),
                                byAutomate: e.trackAddress != nil || (l.map { !$0.planned.linked } ?? false),
                                parked: trackId.map(parked.contains) ?? false))
            seen.insert(e.id)
        }
        for (id, l) in byEvent where !seen.contains(id) && l.planned.start < end && l.planned.end > start {
            out.append(DayBlock(id: id, title: l.title, start: l.planned.start, end: l.planned.end, task: l.address, taskDone: l.done,
                                trackId: l.trackId, isWork: true, byAutomate: !l.planned.linked, parked: parked.contains(l.trackId)))
        }
        return out
    }

    /// tracks/calendar-roles.json, re-read only when the file changes (the grid asks for it on every draw).
    var calendarRoles: CalendarRoles {
        let url = store.calendarRolesFile
        let stamp = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if let c = Self.rolesCache, c.stamp == stamp { return c.roles }
        let roles = store.loadCalendarRoles()
        Self.rolesCache = (stamp, roles)
        return roles
    }
    private static var rolesCache: (stamp: Date?, roles: CalendarRoles)?

    /// Today's day log (a fresh one once the day changes).
    var todayLog: DayLog { dayLog.forToday(Date()) }

    func dayFlow(now: Date = Date()) -> DayFlow { DayFlow.make(dayBlocks(now: now), log: dayLog.forToday(now), now: now) }

    func saveDayLog(_ log: DayLog) {
        dayLog = log
        store.saveDayLog(log)
    }

    /// The open item for a block's task.
    func item(_ address: String?) -> (TrackItem, Track)? {
        guard let a = address.flatMap(NodeAddress.init), let t = tracks.track(for: a), let n = t.node(at: a.path) else { return nil }
        return (TrackItem(trackId: t.id, path: a.path, node: n, parentTitle: nil, due: Tracks.dueDate(n.due)), t)
    }

    /// Cross a block off (or undo it). A block with a task checks the task off in tracks.json; one without is
    /// remembered for today only.
    func setBlockDone(_ b: DayBlock, _ done: Bool, now: Date = Date()) {
        var log = dayLog.forToday(now)
        if let a = b.task.flatMap(NodeAddress.init) {
            if tracks.node(at: a)?.done != done { setDone(done, track: a.track, path: a.path) }
            if log.pulled == b.task, done { log.pulled = nil }
            log.marks[b.id] = nil
        } else {
            log.marks[b.id] = done ? .done : nil
        }
        saveDayLog(log)
    }

    /// Skip a block today (its task, if any, stays open). Undo with `false`.
    func setBlockSkipped(_ b: DayBlock, _ skipped: Bool, now: Date = Date()) {
        var log = dayLog.forToday(now)
        log.marks[b.id] = skipped ? .skipped : nil
        saveDayLog(log)
    }

    /// A missed block with a task: forget the block (it's skipped here) and let the planner find a new slot.
    func rescheduleMissed(_ b: DayBlock, now: Date = Date()) {
        guard let a = b.task.flatMap(NodeAddress.init) else { setBlockSkipped(b, true, now: now); return }
        editTracks { try Tracks.setFields([("plannedEvent", nil)], track: a.track, path: a.path, in: &$0) }
        try? NodeNotes.append(kind: .note, source: "you", body: "Missed its block (\(AppModel.blockTime(b.start, b.end))): rescheduling.",
                              at: a, in: store.tracksNotesDir, title: b.title)
        evidence.looksDone.removeAll { $0.address == a.description && $0.block == true }
        saveEvidence()
        var log = dayLog.forToday(now)
        log.marks[b.id] = .skipped
        saveDayLog(log)
        schedule.skipped[a.description] = nil
        store.saveSchedule(schedule)
        recomputePlan(now: now)
    }

    /// The task to pull into free time now (nil when there's nothing that fits).
    func pullForwardSuggestion(_ flow: DayFlow, now: Date = Date()) -> (TrackItem, Track)? {
        guard flow.isFree else { return nil }
        let minutes = flow.freeUntil.map { Int($0.timeIntervalSince(now) / 60) }
        if let m = minutes, m < 15 { return nil }
        let onToday = Set(flow.remaining.compactMap(\.block.task)).union(dayLog.forToday(now).pulled.map { [$0] } ?? [])
        guard let item = DayFlow.suggest(tracks: tracks, events: calendarSnapshot?.events ?? [], minutes: minutes,
                                         exclude: onToday, now: now),
              let t = track(item.trackId) else { return nil }
        return (item, t)
    }

    /// "Do this now": mark it in progress and show it in Now (no calendar change).
    func pullForward(_ item: TrackItem, now: Date = Date()) {
        if item.node.status != .inProgress { setStatus(.inProgress, track: item.trackId, path: item.path) }
        var log = dayLog.forToday(now)
        log.pulled = item.id
        saveDayLog(log)
    }

    /// The task you pulled forward, while it's still open.
    var pulledTask: (TrackItem, Track)? {
        guard let a = todayLog.pulled, let (item, t) = item(a), !Tracks.isComplete(item.node) else { return nil }
        return (item, t)
    }

    func clearPulled() {
        var log = todayLog
        log.pulled = nil
        saveDayLog(log)
    }

    /// "Free this slot on my calendar": delete (or, if it's under way, shorten) blocks Automate made. Only ever for
    /// Automate's own blocks, and only when you click it.
    func freeCalendarSlots(_ slots: [FreedSlot], now: Date = Date()) {
        let mine = slots.filter(\.byAutomate)
        guard !mine.isEmpty, !calendarWriteRunning, let location = claude else { return }
        let started = Dictionary(dayBlocks(now: now).map { ($0.id, $0.start <= now) }, uniquingKeysWith: { a, _ in a })
        let items = mine.map { (eventId: $0.blockId, title: $0.title, shortenTo: started[$0.blockId] == true ? Scheduler.roundUp(now) : nil) }
        var request = ClaudeRequest(prompt: Scheduler.freePrompt(items), cwd: store.scratchDir)
        request.model = "haiku"
        request.effort = "low"
        request.permissionMode = PermissionMode.dontAsk
        request.allowedTools = Scheduler.freeTools
        request.sessionName = "Automate: free calendar slots"
        guard let session = try? ClaudeSession.start(request, location: location, timeout: 600) else { return }
        calendarWriteRunning = true
        Task { @MainActor in
            var outcome = TranscriptReducer.Outcome()
            var trail: [TranscriptItem] = []
            for await event in session.events { TranscriptReducer.apply(event, to: &trail, outcome: &outcome) }
            self.calendarWriteRunning = false
            guard !outcome.isError else {
                self.banner = "Couldn't free the calendar slot: \(String((outcome.finalText ?? "").prefix(160)))"
                return
            }
            // Reflect it right away: shortened blocks end now, deleted ones are gone.
            if var snap = self.calendarSnapshot {
                for i in items {
                    if let t = i.shortenTo, let k = snap.events.firstIndex(where: { $0.id == i.eventId }) { snap.events[k].end = t }
                    else if i.shortenTo == nil { snap.events.removeAll { $0.id == i.eventId } }
                }
                self.calendarSnapshot = snap
                self.store.saveCalendar(snap)
            }
            #if DEBUG
            self.freedOnCalendar += items.map(\.eventId)
            #endif
            self.recomputePlan()
        }
    }

    /// Overdue and due today (unblocked), soonest first, with the number each has in this morning's text.
    func dueAndOverdue(now: Date = Date()) -> [(TrackItem, Track, Int?)] {
        let morning = (schedule.sentTexts ?? []).last { $0.kind == "morning" && Calendar.current.isDate($0.sentAt, inSameDayAs: now) }
        let asked = Set(evidence.looksDone.map(\.address))
        return tracks.filter { $0.group != "parked" }.flatMap { t in
            Tracks.todayItems(t, in: tracks, now: now).filter { !asked.contains($0.id) }.map { item in
                (item, t, morning?.items.first { $0.address == item.id }?.n)
            }
        }.sorted { ($0.0.due ?? .distantFuture) < ($1.0.due ?? .distantFuture) }
    }

    /// Everything waiting on someone: who, since when (the note that started it), until when.
    var waitingOn: [WaitingItem] {
        var out: [WaitingItem] = []
        for t in tracks where t.group != "parked" {
            func walk(_ n: TrackNode, _ path: [String]) {
                if case let .waiting(who, until) = n.status, !n.isDropped {
                    let a = NodeAddress(track: t.id, path: path)
                    let since = NodeNotes.entries(at: a, in: store.tracksNotesDir)
                        .last { $0.body.lowercased().contains("waiting") }?.date
                    out.append(WaitingItem(address: a.description, title: n.title, trackName: t.name, who: who, since: since, until: until))
                }
                for c in n.children { walk(c, path + [c.id]) }
            }
            walk(t.root, [])
        }
        return out.sorted { ($0.until ?? "~") < ($1.until ?? "~") }
    }

    /// Claude/draft tasks with a prompt that a thread can start on now.
    var startableEverywhere: [(TrackItem, Track)] {
        tracks.filter { $0.group != "parked" }.flatMap { t in Tracks.startableItems(t, in: tracks).map { ($0, t) } }
    }

    // MARK: - Weekly review

    /// Take a baseline the first time (so the first review has something to compare with).
    func ensureTreeSnapshot(now: Date = Date()) {
        guard schedule.treeSnapshot == nil, tracksFileExists, tracksError == nil, !tracks.isEmpty else { return }
        schedule.treeSnapshot = TreeSnapshot.of(tracks, at: now)
        store.saveSchedule(schedule)
    }

    func makeWeeklyReview(now: Date = Date()) -> WeeklyReview {
        WeeklyReview.make(tracks: tracks, previous: schedule.treeSnapshot,
                          activity: NodeNotes.lastActivity(in: store.tracksNotesDir),
                          atRisk: settings.effortEstimates ? capacityWarnings.map(\.text) : [], now: now)
    }

    /// Sundays at 21:30 (once): the review goes on Today, and by text when a channel is on. Then a new baseline.
    func sendWeeklyReviewIfDue(now: Date = Date()) {
        guard settings.weeklyReview, tracksFileExists, tracksError == nil,
              WeeklyReview.isDue(now: now, minute: settings.weeklyReviewMinute, lastSent: schedule.lastReview?.generatedAt) else { return }
        recomputePlan(now: now)
        let review = makeWeeklyReview(now: now)
        schedule.lastReview = review
        schedule.reviewDismissed = false
        schedule.treeSnapshot = TreeSnapshot.of(tracks, at: now)
        store.saveSchedule(schedule)
        guard !review.isEmpty || review.since == nil else { return }
        if messaging.isAnyChannelOn { messaging.send(OutgoingMessage(text: review.text)) }
        else { Notifier.shared.post(title: "Weekly review", body: review.text, targetId: "", needsApproval: false) }
    }

    /// The review shown on Today: from the last 3 days, until dismissed.
    var visibleReview: WeeklyReview? {
        guard let r = schedule.lastReview, schedule.reviewDismissed != true,
              Date().timeIntervalSince(r.generatedAt) < 3 * 86400 else { return nil }
        return r
    }

    func dismissReview() {
        schedule.reviewDismissed = true
        store.saveSchedule(schedule)
    }

    /// Threads and loops filed exactly at a node (for the counts in the tree).
    func links(at address: String) -> (threads: [ChatThread], loops: [LoopDefinition]) {
        (threads.filter { !$0.archived && $0.trackNode == address }, loops.filter { $0.track == address })
    }

    /// The sidebar Inbox count: loop approvals, emails to file, new Canvas assignments, captures that failed.
    var inboxBadge: Int {
        inbox.count + captures.filter { $0.status == .toFile }.count + evidence.looksNew.count + trackProposals.count
    }
}
