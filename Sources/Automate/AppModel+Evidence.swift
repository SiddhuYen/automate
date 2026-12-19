import AppKit
import AutomateCore

/// Tracks phases 2–3: evidence checks (read-only, on the tick), the Looks-done / Looks-new queues, statuses, and loops
/// tied to the node they serve (paused when it's done, dropped, not needed or parked).
extension AppModel {
    // MARK: - Evidence checks

    /// A canvas.sh helper (read-only Canvas GETs) in Automate's data folder or at the top of one of your projects.
    var canvasHelper: String? {
        let candidates = [store.root.appendingPathComponent("canvas.sh")] + projects.map { $0.url.appendingPathComponent("canvas.sh") }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }?.path
    }

    /// Run the deterministic checks that are due (each rule has its own interval), and the batched email/calendar
    /// run every 4 hours. Called on the tick; `force` checks everything now (the Check Now button).
    func runEvidenceChecksIfDue(force: Bool = false, now: Date = Date()) {
        guard tracksFileExists, tracksError == nil, !evidenceRunning else { return }
        let all = Evidence.rules(in: tracks)
        let due = all.filter { addr, _, rule in
            !rule.needsClaude && (force || now.timeIntervalSince(evidence.lastChecked[addr.description] ?? .distantPast) >= rule.interval)
        }
        let scanCanvas = force || now.timeIntervalSince(evidence.lastCanvasScan ?? .distantPast) >= 6 * 3600
        let courses = canvasCoursesTracked()
        if !due.isEmpty || (scanCanvas && !courses.isEmpty) {
            evidenceRunning = true
            let io = evidenceIO ?? EvidenceIO.live(canvasHelper: canvasHelper, canvasSite: connections.canvasSite)
            let jobs = due.map { ($0.0, $0.2) }
            let courseList = scanCanvas ? courses : []
            Task.detached(priority: .utility) {
                var cache: [Int: Result<[CanvasAssignment], Evidence.CanvasError>] = [:]
                let results = jobs.map { addr, rule in (addr, Evidence.check(rule, io: io, canvas: &cache, now: now)) }
                for (course, _, _) in courseList where cache[course] == nil {
                    cache[course] = Evidence.canvasAssignments(course: course, io: io)
                }
                let canvas = cache
                await MainActor.run {
                    self.applyEvidence(results, now: now)
                    if !courseList.isEmpty { self.scanCanvas(courseList, cache: canvas, now: now) }
                    self.evidenceRunning = false
                }
            }
        }
        runEvidenceBatchIfDue(force: force, now: now)
    }

    /// Courses to watch for new assignments: each track's `canvasCourse`, plus courses its canvas rules use, with the
    /// goal new tasks go under (where that course's rules already sit, else the track's root).
    func canvasCoursesTracked() -> [(Int, String, [String])] {
        var out: [(Int, String, [String])] = []
        for t in tracks where t.group != "parked" {
            var parents: [Int: [String]] = [:]
            func walk(_ n: TrackNode, _ path: [String]) {
                if case let .canvas(course, _, _)? = n.evidence?.kind, parents[course] == nil { parents[course] = Array(path.dropLast()) }
                for c in n.children { walk(c, path + [c.id]) }
            }
            walk(t.root, [])
            for c in Set(t.canvasCourses + parents.keys).sorted() { out.append((c, t.id, parents[c] ?? [])) }
        }
        return out
    }

    /// Apply check results: verified check-offs (or Looks done? when auto-verify is off), readings, failures.
    func applyEvidence(_ results: [(NodeAddress, EvidenceOutcome)], now: Date = Date()) {
        var checkOffs: [(NodeAddress, String)] = []
        for (a, outcome) in results {
            let key = a.description
            evidence.lastChecked[key] = now
            let title = tracks.node(at: a)?.title ?? key
            switch outcome {
            case .done(let proof):
                if settings.evidenceAutoVerify && !evidence.askOnly.contains(key) {
                    checkOffs.append((a, proof))
                } else {
                    _ = evidence.ask(address: key, title: title, proof: proof, verified: true, now: now)
                }
                evidence.readings[key] = nil
            case .looksDone(let proof):
                _ = evidence.ask(address: key, title: title, proof: proof, verified: false, now: now)
            case let .progress(value, target, proof):
                evidence.readings[key] = .init(value: value, target: target, note: proof, checkedAt: now, failed: false)
            case .notYet(let note):
                evidence.readings[key] = .init(value: nil, target: nil, note: note, checkedAt: now, failed: false)
            case .failed(let message):
                evidence.readings[key] = .init(value: nil, target: nil, note: message, checkedAt: now, failed: true)
            }
        }
        for (a, proof) in checkOffs {
            let rule = tracks.node(at: a)?.evidence
            markDoneWithProof(a, by: "verified", proof: proof)
            // A sent email: wait for the reply (a follow-up appears if none comes).
            if case let .sent(to, _)? = rule?.kind { startReplyClock(a, who: to ?? "them") }
        }
        saveEvidence()
        reloadTracks(force: true) // readings → partial progress
    }

    /// Check a node off from evidence (or your confirm), with a dated note in its notes.
    func markDoneWithProof(_ a: NodeAddress, by: String, proof: String) {
        let title = tracks.node(at: a)?.title
        editTracks { try Tracks.setDoneWithProof(by: by, proof: proof, track: a.track, path: a.path, in: &$0) }
        try? NodeNotes.append(kind: .fact, source: by == "verified" ? "evidence" : "you confirmed",
                              body: "Done (\(by)): \(proof)", at: a, in: store.tracksNotesDir, title: title)
        evidence.looksDone.removeAll { $0.address == a.description }
    }

    func confirmLooksDone(_ item: EvidenceState.LooksDone) {
        guard let a = NodeAddress(item.address) else { return }
        markDoneWithProof(a, by: item.verified ? "verified" : "confirmed", proof: item.proof)
        saveEvidence()
    }

    func rejectLooksDone(_ item: EvidenceState.LooksDone) {
        evidence.looksDone.removeAll { $0.id == item.id }
        evidence.rejected.append(item.address + "|" + item.proof)
        if let a = NodeAddress(item.address) {
            try? NodeNotes.append(kind: .note, source: "you", body: "Not done yet, though: \(item.proof)", at: a,
                                  in: store.tracksNotesDir, title: tracks.node(at: a)?.title)
        }
        saveEvidence()
    }

    /// New Canvas assignments → Looks new (never added on their own).
    func scanCanvas(_ courses: [(Int, String, [String])], cache: [Int: Result<[CanvasAssignment], Evidence.CanvasError>], now: Date) {
        evidence.lastCanvasScan = now
        for (course, trackId, parent) in courses {
            guard case .success(let all)? = cache[course], let track = track(trackId) else { continue }
            var ids = Set<Int>()
            var titles: [String] = []
            func walk(_ n: TrackNode) {
                titles.append(n.title)
                if case let .canvas(c, a, _)? = n.evidence?.kind, c == course { ids.formUnion(a) }
                n.children.forEach(walk)
            }
            walk(track.root)
            let dismissed = Set(evidence.rejected)
            for a in Evidence.newAssignments(all, known: ids, knownTitles: titles, dismissed: dismissed, course: course, now: now)
            where !evidence.looksNew.contains(where: { $0.course == course && $0.assignment == a.id }) {
                evidence.looksNew.append(.init(track: trackId, parent: parent, course: course, assignment: a.id, name: a.name, due: a.dueAt))
            }
        }
        saveEvidence()
    }

    /// Add a proposed Canvas assignment as a task (with its evidence rule) under its class's goal.
    func acceptLooksNew(_ item: EvidenceState.LooksNew) {
        guard let track = track(item.track) else { return }
        let parentNode = track.node(at: item.parent) ?? track.root
        let taken = Set(parentNode.children.map(\.id))
        var id = TrackArchitect.suggestedId(for: item.name)
        var n = 2
        while taken.contains(id) { id = TrackArchitect.suggestedId(for: item.name) + "-\(n)"; n += 1 }
        var fields: [(String, OrderedJSON)] = [("id", .string(id)), ("kind", .string("task")),
                                               ("title", .string(String(item.name.prefix(60)))), ("owner", .string("me"))]
        if let due = item.due {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd'T'HH:mm"
            fields.append(("due", .string(f.string(from: due))))
        }
        fields.append(("done", .bool(false)))
        fields.append(("evidence", .object([("type", .string("canvas")), ("course", .number(String(item.course))),
                                           ("assignment", .number(String(item.assignment)))])))
        editTracks { try Tracks.addChild(.object(fields), track: item.track, path: item.parent, in: &$0) }
        evidence.looksNew.removeAll { $0.id == item.id }
        saveEvidence()
    }

    func dismissLooksNew(_ item: EvidenceState.LooksNew) {
        evidence.looksNew.removeAll { $0.id == item.id }
        evidence.rejected.append(item.id)
        saveEvidence()
    }

    func saveEvidence() {
        // Queue items whose node is gone or already done drop out.
        evidence.looksDone.removeAll { item in
            guard let a = NodeAddress(item.address), let n = tracks.node(at: a) else { return !tracks.isEmpty }
            return Tracks.isComplete(n)
        }
        if evidence.rejected.count > 500 { evidence.rejected.removeFirst(evidence.rejected.count - 500) }
        store.saveEvidence(evidence)
    }

    /// Email / sent / calendar rules: one cheap read-only Claude run (haiku, Gmail + Calendar tools only), at most
    /// every 4 hours, never per task. Held while loops are held (signed out, paused, usage).
    func runEvidenceBatchIfDue(force: Bool, now: Date) {
        guard !evidenceBatchRunning, let location = claude, loopsHeldReason == nil else { return }
        guard force || now.timeIntervalSince(evidence.lastBatch ?? .distantPast) >= 4 * 3600 else { return }
        let checks = Evidence.rules(in: tracks).filter { $0.2.needsClaude }
        guard !checks.isEmpty else { return }
        evidence.lastBatch = now
        saveEvidence()
        var ids: [String: (NodeAddress, TrackNode, EvidenceRule)] = [:]
        var batch: [Evidence.BatchCheck] = []
        for (n, check) in checks.enumerated() {
            let id = "c\(n + 1)"
            ids[id] = check
            batch.append(Evidence.BatchCheck(id: id, rule: check.2, title: check.1.title))
        }
        var request = ClaudeRequest(prompt: Evidence.batchPrompt(batch, now: now), cwd: store.scratchDir)
        request.model = "haiku"
        request.effort = "low"
        request.permissionMode = PermissionMode.dontAsk
        request.allowedTools = Evidence.batchTools
        request.sessionName = "Automate: evidence check"
        guard let session = try? ClaudeSession.start(request, location: location, timeout: 600) else { return }
        evidenceBatchRunning = true
        Task { @MainActor in
            var outcome = TranscriptReducer.Outcome()
            var items: [TranscriptItem] = []
            for await event in session.events {
                if case let .usage(windows) = event { self.noteUsage(windows, from: session) }
                TranscriptReducer.apply(event, to: &items, outcome: &outcome)
            }
            self.evidenceBatchRunning = false
            guard !outcome.isError else { return }
            let results = Evidence.parseBatch(outcome.finalText ?? "").compactMap { r -> (NodeAddress, EvidenceOutcome)? in
                guard let (addr, _, rule) = ids[r.id] else { return nil }
                if r.matched { return (addr, rule.isInferred ? .looksDone(proof: r.proof) : .done(proof: r.proof)) }
                return (addr, .notYet(note: r.proof.isEmpty ? "no match yet" : r.proof))
            }
            if !results.isEmpty { self.applyEvidence(results, now: Date()) }
        }
    }

    /// What the morning text lists under "Looks done?".
    var looksDoneLines: [String] {
        evidence.looksDone.map { item in
            let track = NodeAddress(item.address).flatMap { tracks.track(for: $0)?.name } ?? ""
            return "\(item.title) (\(track)): \(item.proof)"
        }
    }

    // MARK: - Statuses

    func setStatus(_ status: NodeStatus, track: String, path: [String]) {
        editTracks { try Tracks.setStatus(status, track: track, path: path, in: &$0) }
        if let label = status.label ?? (status == .open ? "open again" : nil) {
            try? NodeNotes.append(kind: .note, source: "you", body: "Status: \(label)", at: NodeAddress(track: track, path: path),
                                  in: store.tracksNotesDir, title: self.track(track)?.node(at: path)?.title)
        }
    }

    // MARK: - Loops on nodes

    /// Pause loops whose node is done, dropped, no longer needed or parked; start them again when it reopens.
    /// Each change goes in the loop's history and the node's notes. Only with a readable tracks file.
    func updateLoopTrackPauses() {
        guard tracksFileExists, tracksError == nil, !tracks.isEmpty, !loops.isEmpty else { return }
        var paused = loopState.trackPaused ?? [:]
        var changed = false
        for loop in loops {
            let reason = LoopNodes.pauseReason(loop.track, in: tracks)
            let was = paused[loop.id]
            guard reason != was else { continue }
            changed = true
            paused[loop.id] = reason
            let text = reason.map { "⏸ Paused automatically: \($0). It starts again on its own if the node reopens." }
                ?? "▶️ Running again: its node is open again (was paused because \(was ?? "of its node"))."
            var run = LoopRun(loopId: loop.id, loopName: loop.name, trigger: .manual)
            run.status = .skipped
            run.endedAt = Date()
            run.summary = text
            run.items = [TranscriptItem(kind: .info, text: text)]
            runs.insert(run, at: 0)
            store.save(run)
            if let a = loop.track.flatMap(NodeAddress.init) {
                try? NodeNotes.append(kind: .loop, source: loop.name, body: reason.map { "Loop paused: \($0)." } ?? "Loop running again.",
                                      at: a, in: store.tracksNotesDir, title: tracks.node(at: a)?.title)
            }
        }
        for id in paused.keys where !loops.contains(where: { $0.id == id }) {
            paused[id] = nil
            changed = true
        }
        if changed {
            loopState.trackPaused = paused.isEmpty ? nil : paused
            store.saveState(loopState)
        }
    }

    /// Loops attached to this node or anything under it.
    func loops(under a: NodeAddress) -> [LoopDefinition] {
        loops.filter { $0.track.flatMap(NodeAddress.init).map { a.contains($0) } == true }
    }

    /// "Make this recurring": a new loop file attached to the node, briefed, switched off, opened for review.
    func makeRecurring(track: Track, path: [String]) {
        let project = trackProject(track)
        let text = LoopNodes.recurringLoop(track: track, path: path, project: project?.name)
        let title = track.node(at: path)?.title ?? track.name
        let url = createLoopFile(named: "keep-" + TrackArchitect.suggestedId(for: title), contents: text, in: project)
        reloadLoops()
        if let loop = loops.first(where: { $0.fileURL.standardizedFileURL == url.standardizedFileURL }) {
            selection = .loop(loop.id)
        }
    }
}
