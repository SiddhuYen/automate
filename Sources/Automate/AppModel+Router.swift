import AppKit
import AutomateCore

/// Tracks phases 5–6: the email router (structured events from the morning-inbox loop), Gmail drafts, reply clocks and
/// follow-ups, `remind: true` nudges, numbered texts with reply commands, and the evening check-in.
extension AppModel {
    // MARK: - Email router

    /// Take the router's <router-events> out of its reply and (unless `apply` is false) apply them. Returns the report.
    func routeEmail(_ text: String, apply: Bool, now: Date = Date()) -> String {
        let (report, events) = Router.extract(text)
        guard apply, let events, !events.isEmpty, tracksFileExists, tracksError == nil else { return report }
        var seen = schedule.routerSeen ?? []
        let fresh = events.filter { !seen.contains($0.key) }
        seen += fresh.map(\.key)
        schedule.routerSeen = Array(seen.suffix(300))
        store.saveSchedule(schedule)
        applyRouterActions(Router.actions(for: fresh, tracks: tracks, now: now), now: now)
        return report
    }

    func applyRouterActions(_ actions: [Router.Action], now: Date = Date()) {
        var edits: [(inout OrderedJSON) throws -> Void] = []
        var notes: [(NodeAddress, NodeNotes.Kind, String)] = []
        var checkOffs: [(NodeAddress, String)] = []
        for action in actions {
            switch action {
            case let .drop(address, proof):
                guard let a = NodeAddress(address) else { continue }
                edits.append { try Tracks.setStatus(.dropped, track: a.track, path: a.path, in: &$0) }
                notes.append((a, .fact, "Dropped (rejection): \(proof)"))
            case let .addTask(parent, id, title, due, moment, proof):
                guard let p = NodeAddress(parent) else { continue }
                var fields: [(String, OrderedJSON)] = [("id", .string(id)), ("kind", .string("task")), ("title", .string(title)),
                                                       ("owner", .string("me"))]
                if let due { fields.append(("due", .string(due))) }
                fields.append(("done", .bool(false)))
                if moment { fields.append(("workType", .string("moment"))) }
                edits.append { try Tracks.addChild(.object(fields), track: p.track, path: p.path, in: &$0) }
                notes.append((p, .fact, "New from email: \"\(title)\"\(due.map { " (due \($0))" } ?? ""). \(proof)"))
            case let .clearWaiting(address, proof):
                guard let a = NodeAddress(address) else { continue }
                edits.append { try Tracks.setStatus(.open, track: a.track, path: a.path, in: &$0) }
                notes.append((a, .fact, "Reply came: \(proof)"))
            case let .checkOff(address, proof):
                guard let a = NodeAddress(address) else { continue }
                checkOffs.append((a, proof))
            case let .note(address, text):
                guard let a = NodeAddress(address) else { continue }
                notes.append((a, .fact, text))
            case let .file(text, suggest):
                var c = Capture(text: text, source: "email", receivedAt: now)
                c.status = .toFile
                c.suggest = suggest.flatMap(NodeAddress.init).flatMap { tracks.node(at: $0) != nil ? $0.description : nil }
                captures.append(c)
            }
        }
        if !edits.isEmpty {
            editTracks { root in for e in edits { try? e(&root) } }
        }
        for (a, kind, text) in notes {
            try? NodeNotes.append(kind: kind, source: "email router", body: text, at: a, in: store.tracksNotesDir,
                                  title: tracks.node(at: a)?.title)
        }
        for (a, proof) in checkOffs {
            if settings.evidenceAutoVerify && !evidence.askOnly.contains(a.description) {
                markDoneWithProof(a, by: "verified", proof: "Email: " + proof)
            } else {
                _ = evidence.ask(address: a.description, title: tracks.node(at: a)?.title ?? a.description, proof: "Email: " + proof,
                                 verified: true, now: now)
            }
        }
        saveEvidence()
        saveCaptures()
        recomputePlan(now: now)
    }

    /// A filing suggestion from the router: process it in the Automate Inbox thread.
    func sendFilingToInbox(_ c: Capture) {
        removeCapture(c.id)
        capture(c.text + (c.suggest.map { " (router's guess: \($0))" } ?? ""))
    }

    /// Keep a filing suggestion as a note on the node the router guessed.
    func fileAsNote(_ c: Capture) {
        guard let a = c.suggest.flatMap(NodeAddress.init) else { return }
        try? NodeNotes.append(kind: .fact, source: "email", body: c.text, at: a, in: store.tracksNotesDir, title: tracks.node(at: a)?.title)
        removeCapture(c.id)
    }

    // MARK: - Gmail drafts

    /// Write a real Gmail draft for a `draft` task (create_draft only; never sent). Its id goes on the task, plus a
    /// `sent` evidence rule so the task checks off when it goes out.
    func createGmailDraft(track: Track, path: [String]) {
        let a = NodeAddress(track: track.id, path: path)
        guard let node = track.node(at: path), !draftRunning.contains(a.description), let location = claude else { return }
        let project = trackProject(track)
        var request = ClaudeRequest(prompt: Router.draftPrompt(title: node.title, prompt: node.prompt, brief: nodeBrief(a) ?? ""),
                                    cwd: project?.url ?? store.scratchDir)
        request.model = "sonnet"
        request.effort = "medium"
        request.permissionMode = PermissionMode.dontAsk
        request.allowedTools = Router.draftTools
        request.addDirs = [store.tracksDir]
        request.sessionName = "Automate: draft \(node.title)"
        guard let session = try? ClaudeSession.start(request, location: location, timeout: 600) else { return }
        draftRunning.insert(a.description)
        Task { @MainActor in
            var results: [String] = []
            var outcome = TranscriptReducer.Outcome()
            var items: [TranscriptItem] = []
            for await event in session.events {
                if case let .toolResult(_, text, isError) = event, !isError { results.append(text) }
                TranscriptReducer.apply(event, to: &items, outcome: &outcome)
            }
            self.draftRunning.remove(a.description)
            guard let draft = Router.parseDraft(reply: outcome.finalText ?? "", toolResults: results) else {
                self.banner = "No Gmail draft was made for \"\(node.title)\": \(String((outcome.finalText ?? "no answer").prefix(200)))"
                return
            }
            self.storeDraft(draft, at: a)
        }
    }

    func storeDraft(_ draft: EmailDraft, at a: NodeAddress) {
        let hasEvidence = tracks.node(at: a)?.evidence != nil
        editTracks { root in
            try Tracks.setFields([("draft", draft.json)], track: a.track, path: a.path, in: &root)
            if !hasEvidence, !draft.to.isEmpty {
                var rule: [(String, OrderedJSON)] = [("type", .string("sent")), ("to", .string(draft.to))]
                if !draft.subject.isEmpty { rule.append(("subject", .string(draft.subject))) }
                try Tracks.setFields([("evidence", .object(rule))], track: a.track, path: a.path, in: &root)
            }
        }
        try? NodeNotes.append(kind: .note, source: "gmail", body: "Draft ready in Gmail: to \(draft.to), \"\(draft.subject)\". Send it yourself; Automate checks it off once it's in Sent.",
                              at: a, in: store.tracksNotesDir, title: tracks.node(at: a)?.title)
    }

    // MARK: - Reply clocks and follow-ups

    /// It was sent: wait `followUpDays` for a reply (status waiting on the node).
    func startReplyClock(_ a: NodeAddress, who: String, now: Date = Date()) {
        let until = DayLog.dayKey(Calendar.current.date(byAdding: .day, value: settings.followUpDays, to: now)!)
        let name = who.split(separator: "@").first.map(String.init) ?? who
        editTracks { try Tracks.setStatus(.waiting(who: name, until: until), track: a.track, path: a.path, in: &$0) }
        try? NodeNotes.append(kind: .note, source: "automate", body: "Sent; waiting for \(name) to reply until \(until).",
                              at: a, in: store.tracksNotesDir, title: tracks.node(at: a)?.title)
    }

    /// Waits that ran out with no reply: a follow-up task (once), shown in Today and the morning text.
    func runFollowUpClocks(now: Date = Date()) {
        guard tracksFileExists, tracksError == nil else { return }
        let due = Router.dueFollowUps(tracks, now: now)
        guard !due.isEmpty else { return }
        let tomorrow = DayLog.dayKey(Calendar.current.date(byAdding: .day, value: 1, to: now)!)
        editTracks { root in
            for f in due {
                guard let a = NodeAddress(f.address), let p = NodeAddress(f.parent) else { continue }
                if !f.second { try? Tracks.addChild(Router.followUpTask(f, due: tomorrow), track: p.track, path: p.path, in: &root) }
                try? Tracks.setStatus(.open, track: a.track, path: a.path, in: &root)
            }
        }
        for f in due {
            guard let a = NodeAddress(f.address) else { continue }
            let text = f.second ? "No reply from \(f.who) after the follow-up either; stopped waiting."
                : "No reply from \(f.who) in time: follow-up task added."
            try? NodeNotes.append(kind: .note, source: "automate", body: text, at: a, in: store.tracksNotesDir, title: f.title)
        }
    }

    // MARK: - Nudges (remind: true)

    /// URGENT text at a `remind: true` node's due time (like reminders; not held for quiet hours).
    func sendDueNudges(now: Date = Date()) {
        guard tracksFileExists, tracksError == nil else { return }
        let due = Router.dueNudges(tracks, sent: schedule.nudged ?? [:], now: now)
        guard !due.isEmpty else { return }
        var sent = schedule.nudged ?? [:]
        for n in due {
            sent[n.address] = n.due
            let late = now.timeIntervalSince(n.at) > 15 * 60 ? " (was due \(AppModel.reminderTime(n.at)))" : ""
            let text = Reminders.prefix + n.title + late
            #if DEBUG
            sentNudges.append(text)
            #endif
            messaging.send(OutgoingMessage(text: text))
            Notifier.shared.post(title: "URGENT", body: n.title, targetId: "", needsApproval: false)
        }
        schedule.nudged = sent.filter { a, _ in tracks.node(at: NodeAddress(a) ?? NodeAddress(track: "")) != nil }
        store.saveSchedule(schedule)
    }

    // MARK: - Numbered texts

    /// Remember what each number meant in a text that went out (the last 6 texts).
    func recordSentText(kind: String, items: [NumberedItem], now: Date = Date()) {
        guard !items.isEmpty else { return }
        schedule.sentTexts = Array(((schedule.sentTexts ?? []) + [SentTracksText(kind: kind, sentAt: now, items: items)]).suffix(6))
        store.saveSchedule(schedule)
    }

    /// The Looks-done queue as numbered lines for a text.
    var looksDoneTextLines: [TextLine] {
        evidence.looksDone.map { item in
            let track = NodeAddress(item.address).flatMap { tracks.track(for: $0)?.name } ?? ""
            let ask = item.moment == true ? "Did \"\(item.title)\" happen?" : item.block == true ? "Did you do \"\(item.title)\"?" : item.title
            return TextLine(text: "\(ask) (\(track)): \(item.proof)", address: item.address, looksDoneId: item.id)
        }
    }

    /// Evening check-in, once a day at the set time on the set weekdays, only when something was planned or due.
    func sendEveningIfDue(now: Date = Date()) {
        guard settings.eveningCheckin, tracksFileExists,
              TextCommands.eveningIsDue(now: now, minute: settings.eveningMinute, weekdays: settings.eveningDays,
                                        lastSent: schedule.lastEvening) else { return }
        schedule.lastEvening = now
        schedule.eveningAnswered = false
        store.saveSchedule(schedule)
        let crossed = Set(dayLog.forToday(now).marks.keys)
        guard let (text, items) = Tracks.evening(tracks, now: now, skipBlocks: crossed) else { return }
        recordSentText(kind: "evening", items: items, now: now)
        #if DEBUG
        sentEveningTexts.append(text)
        #endif
        if messaging.isAnyChannelOn { messaging.send(OutgoingMessage(text: text)) }
        else { Notifier.shared.post(title: "Evening check-in", body: text, targetId: "", needsApproval: false) }
    }

    /// The first free-text reply within 3 hours of the evening check-in goes to the Inbox as the check-in answer.
    func checkinContext(_ message: String, now: Date = Date()) -> String {
        guard let sent = schedule.lastEvening, now.timeIntervalSince(sent) < 3 * 3600, schedule.eveningAnswered != true,
              let list = schedule.sentTexts?.last(where: { $0.kind == "evening" && abs($0.sentAt.timeIntervalSince(sent)) < 60 }) else {
            return message
        }
        schedule.eveningAnswered = true
        store.saveSchedule(schedule)
        let open = list.items.map { "\($0.n). \($0.title) (`\($0.address)`)" }.joined(separator: "\n")
        return "Evening check-in reply. Open today were:\n\(open)\n\nHis reply: \(message)"
    }

    // MARK: - Reply commands

    /// A tracks command reply, or nil when the text isn't one.
    func handleTrackCommand(_ text: String, now: Date = Date()) -> String? {
        guard let cmd = TextCommands.parse(text) else { return nil }
        let texts = schedule.sentTexts ?? []
        func item(_ n: Int) -> NumberedItem? { TextCommands.item(n, in: texts, now: now) }
        func missing(_ n: Int) -> String { "There's no item \(n) in the last tracks text." }
        switch cmd {
        case .help:
            return TextCommands.help + "\n\n" + RemoteCommand.helpText
        case .plan:
            guard settings.effortEstimates else { return "Planning is off (Settings → General → Tracks)." }
            // Replacing one of his blocks needs its own approval (on the Calendar page), never a batch.
            let s = planSuggestions.filter { $0.replacesEvent == nil }
            let replacing = planSuggestions.count - s.count
            guard !s.isEmpty else { return replacing > 0 ? "\(replacing) proposed block\(replacing == 1 ? "" : "s") would replace one of yours: approve each on the Calendar page." : "Nothing new to plan this week." }
            approvePlan(s)
            return "📅 Adding \(s.count) block\(s.count == 1 ? "" : "s") to your calendar: "
                + s.prefix(4).map { "\($0.title) \(AppModel.blockTime($0.start, nil))" }.joined(separator: "; ") + (s.count > 4 ? "…" : "")
        case let .add(trackName, what):
            let key = trackName.lowercased()
            guard let t = tracks.first(where: { $0.id.lowercased() == key || $0.name.lowercased() == key })
                    ?? tracks.first(where: { $0.id.lowercased().hasPrefix(key) || $0.name.lowercased().hasPrefix(key) }) else {
                return "No track \"\(trackName)\". Tracks: " + tracks.map(\.id).joined(separator: ", ")
            }
            var id = TrackArchitect.suggestedId(for: what)
            var n = 2
            while t.root.children.contains(where: { $0.id == id }) { id = TrackArchitect.suggestedId(for: what) + "-\(n)"; n += 1 }
            let task: OrderedJSON = .object([("id", .string(id)), ("kind", .string("task")), ("title", .string(String(what.prefix(60)))),
                                             ("owner", .string("me")), ("done", .bool(false))])
            editTracks { try Tracks.addChild(task, track: t.id, path: [], in: &$0) }
            try? NodeNotes.append(kind: .note, source: "text", body: "Added by text: \(what)", at: NodeAddress(track: t.id, path: [id]),
                                  in: store.tracksNotesDir, title: what)
            return "➕ Added to \(t.name): \(what)"
        case let .done(nums), let .yes(nums):
            var out: [String] = []
            for n in nums {
                guard let it = item(n) else { out.append(missing(n)); continue }
                if let id = it.looksDoneId, let q = evidence.looksDone.first(where: { $0.id == id }) {
                    if q.block == true || q.moment == true { blockDone(q) } else { confirmLooksDone(q) }
                } else if let a = NodeAddress(it.address), let node = tracks.node(at: a), node.isCheckable {
                    if !node.done { setDone(true, track: a.track, path: a.path) }
                } else { out.append("\(n): couldn't find \"\(it.title)\" any more."); continue }
                out.append("✓ \(it.title)")
            }
            return out.joined(separator: "\n")
        case let .no(nums):
            var out: [String] = []
            for n in nums {
                guard let it = item(n) else { out.append(missing(n)); continue }
                if let id = it.looksDoneId, let q = evidence.looksDone.first(where: { $0.id == id }) {
                    rejectLooksDone(q)
                    out.append(q.moment == true || q.block == true
                               ? "OK, \"\(it.title)\" didn't happen. Reply \"snooze \(n) <day>\" to set a new day."
                               : "OK, \"\(it.title)\" stays open.")
                } else {
                    out.append("\(n) isn't a Looks-done item; nothing changed.")
                }
            }
            return out.joined(separator: "\n")
        case let .snooze(n, dayText):
            guard let it = item(n) else { return missing(n) }
            guard let day = TextCommands.day(dayText, now: now) else { return "Which day? Try tomorrow, thu, or 11/25." }
            guard let a = NodeAddress(it.address), let node = tracks.node(at: a) else { return "Couldn't find \"\(it.title)\" any more." }
            let due = TextCommands.snoozedDue(node.due, to: day)
            editTracks { try Tracks.setFields([("due", .string(due)), ("plannedEvent", nil)], track: a.track, path: a.path, in: &$0) }
            evidence.looksDone.removeAll { $0.address == a.description }
            saveEvidence()
            try? NodeNotes.append(kind: .note, source: "text", body: "Moved to \(due).", at: a, in: store.tracksNotesDir, title: node.title)
            recomputePlan(now: now)
            return "↪️ \(it.title): now due \(day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))"
        }
    }
}
