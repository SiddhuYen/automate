#if DEBUG
import AppKit
import SwiftUI
import AutomateCore

/// Development aid: `AUTOMATE_DATA_DIR=/tmp/x Automate --snapshot /tmp/shots` renders the main screens with sample
/// data into PNGs and quits. Nothing runs (no loops, no Claude, no messaging), and your real data isn't touched.
@MainActor
enum Snapshots {
    static func run(into dir: URL) {
        guard ProcessInfo.processInfo.environment["AUTOMATE_DATA_DIR"] != nil else {
            print("Set AUTOMATE_DATA_DIR to a scratch folder first.")
            exit(1)
        }
        NSApp.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = AppModel.shared
        model.bootstrapped = true // don't start timers, loops or messaging
        seed(model)
        model.unreadThreadIds = Set(model.threads.filter { !$0.archived }.prefix(2).map(\.id))

        var shots: [(String, SidebarItem?, AnyView, CGSize)] = []
        let size = CGSize(width: 1180, height: 760)
        shots.append(("inbox-card", nil, AnyView(InboxView()), CGSize(width: 760, height: 720)))
        shots.append(("unread", nil, AnyView(UnreadView()), CGSize(width: 760, height: 360)))
        shots.append(("usage", nil, AnyView(UsageView()), CGSize(width: 380, height: 360)))
        shots.append(("signed-out-bar", nil, AnyView(BannerView(text: AppModel.signedOutText, actionTitle: "Try Again",
                                                                 action: {}, dismiss: nil)), CGSize(width: 900, height: 70)))
        shots.append(("unread-list", nil, AnyView(UnreadThreadList(threads: model.unreadThreads).padding()), CGSize(width: 760, height: 260)))
        if let run = model.runs.first {
            shots.append(("card-only", nil, AnyView(ApprovalCard(run: run, showOpen: true).padding()), CGSize(width: 760, height: 420)))
            shots.append(("md-only", nil, AnyView(MarkdownText(run.summary).padding()), CGSize(width: 760, height: 300)))
        }
        shots.append(("unavailable", nil, AnyView(ContentUnavailableView("Nothing", systemImage: "tray")), CGSize(width: 500, height: 300)))
        if let t = model.threads.first(where: { $0.title.hasPrefix("Compare") }) {
            shots.append(("thread", .thread(t.id), AnyView(ContentView()), size))
        }
        if let l = model.loops.first { shots.append(("loop", .loop(l.id), AnyView(ContentView()), size)) }
        if let p = model.threads.first(where: { $0.title.hasPrefix("Fix flaky") }) {
            shots.append(("project-thread", .thread(p.id), AnyView(ContentView()), size))
        }
        shots.append(("settings-messaging", nil, AnyView(ScrollView { MessagingSettingsView().environment(\.plainForms, true).padding() }), CGSize(width: 640, height: 1300)))
        shots.append(("settings-access", nil, AnyView(ScrollView { AccessSettingsView(tab: .constant(.access)).environment(\.plainForms, true).padding() }), CGSize(width: 640, height: 1800)))
        shots.append(("settings-connections", nil, AnyView(ScrollView { ConnectionsSettingsView().environment(\.plainForms, true).padding() }), CGSize(width: 640, height: 1100)))
        shots.append(("privacy-rows", nil, AnyView(PrivacyRowsPreview()), CGSize(width: 640, height: 760)))
        shots.append(("settings-general", nil, AnyView(ScrollView { GeneralSettingsView().environment(\.plainForms, true).padding() }), CGSize(width: 640, height: 1300)))
        if let l = model.loops.first {
            let dir = model.store.loopDataDir(for: l.id)
            try? "date,ticker,close,change %\n2026-10-29,NVDA,212.40,+3.1\n2026-10-30,NVDA,209.95,-1.2\n2026-10-30,\"AAPL, Inc\",271.10,+0.4\n"
                .write(to: dir.appendingPathComponent("history.csv"), atomically: true, encoding: .utf8)
            try? "{\"seen\":[{\"company\":\"Acme\",\"fit\":9}]}".write(to: dir.appendingPathComponent("seen.json"), atomically: true, encoding: .utf8)
            shots.append(("notes", nil, AnyView(NotesBrowser(folder: dir)), CGSize(width: 420, height: 360)))
        }
        shots.append(("diff", nil, AnyView(DiffView(diff: "- db = connect(\"pg://localhost\")\n+ db = lancedb.connect(\"./data\")\n+ table = db.open_table(\"docs\")\n@@\n- old_line()").padding()), CGSize(width: 560, height: 160)))
        shots.append(("loops-today", nil, AnyView(TodayOverview().padding()), CGSize(width: 620, height: 320)))
        shots.append(("getting-started", nil, AnyView(GettingStarted().padding()), CGSize(width: 560, height: 380)))
        shots.append(("sessions", nil, AnyView(SessionImportSheet()), CGSize(width: 640, height: 480)))
        shots.append(("messages", nil, AnyView(MessagesView()), CGSize(width: 760, height: 520)))
        if let t = model.threads.first(where: { $0.title.hasPrefix("Compare") }) {
            shots.append(("quick-ask", nil, AnyView(QuickAskView(threadId: t.id)), CGSize(width: 620, height: 440)))
        }
        shots.append(("whats-new", nil, AnyView(WhatsNewView()), CGSize(width: 560, height: 560)))
        shots.append(("help", nil, AnyView(HelpView()), CGSize(width: 720, height: 520)))
        shots.append(("palette", nil, AnyView(CommandPalette()), CGSize(width: 560, height: 420)))
        if let repo = model.projects.last {
            let reports = repo.url.appendingPathComponent("reports")
            try? FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
            let md = reports.appendingPathComponent("2026-11-06-plan.md")
            try? "# Plan\n\nSee `reports/notes.md` and `\(md.path)`, not `missing.md`.\n\n| Offer | Price |\n|---|---|\n| Part | $79 |\n"
                .write(to: md, atomically: true, encoding: .utf8)
            try? "notes".write(to: reports.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
            shots.append(("file-md", nil, AnyView(FileView(url: md)), CGSize(width: 760, height: 420)))
            shots.append(("files-page", .files(repo.id), AnyView(ContentView()), size))
            shots.append(("md-links", nil, AnyView(MarkdownText("Wrote `reports/notes.md` and `nope.md`.")
                .environment(\.markdownBaseFolder, repo.url).padding()), CGSize(width: 560, height: 80)))
        }
        shots.append(("wizard", nil, AnyView(LoopWizard()), CGSize(width: 640, height: 560)))
        // Tracks: the real layout with sample tracks (or whatever tracks.json the scratch folder already has).
        // Proposed tracks: a clean new one, a re-plan of "app", one with lint errors (scratch folder only).
        let staging = model.store.tracksStagingDir
        if (try? FileManager.default.contentsOfDirectory(atPath: staging.path))?.contains(where: { $0.hasSuffix(".json") }) != true {
            try? sampleProposals().forEach { name, text in
                try text.write(to: staging.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
        }
        model.reloadTracks(force: true)
        // Capture inbox + node links (sample data in the scratch folder only).
        if model.captures.isEmpty {
            var c1 = Capture(text: "sat english class tmrw at 3", source: "photon", receivedAt: Date().addingTimeInterval(-900))
            c1.status = .done
            c1.outcome = ["→ calendar: SAT English class, Wed Nov 18 3:00–4:00 PM",
                          "→ tracks: tutoring › added \"Prep SAT English lesson 5\", due Wed 1 PM",
                          "→ thread: \"Prep SAT English lesson 5\" started (research)",
                          "→ suggested block: Wed 12:00–1:00 PM prep"]
            var c2 = Capture(text: "remind me to email Prof. Lee friday morning", source: "app", receivedAt: Date().addingTimeInterval(-300))
            c2.status = .done
            c2.outcome = ["→ reminder: Fri 9:00 AM \"Email Prof. Lee\"", "✗ calendar: no calendar tools in this thread"]
            var c3 = Capture(text: "what's due this week in math?", source: "telegram", receivedAt: Date().addingTimeInterval(-30))
            c3.status = .processing
            var c4 = Capture(text: "Room check sign-up · Sign up for a slot by Fri · Housing · Room check · Nov 17", source: "email",
                             receivedAt: Date().addingTimeInterval(-60))
            c4.status = .toFile
            c4.suggest = "app/crashes"
            model.captures = [c1, c2, c3, c4]
        }
        let notesAt = NodeAddress(track: "app", path: ["crashes"])
        if NodeNotes.entries(at: notesAt, in: model.store.tracksNotesDir).isEmpty {
            try? NodeNotes.append(kind: .fact, source: "inbox", body: "Testers on iOS 17 hit the login crash most.", at: notesAt,
                                  in: model.store.tracksNotesDir, date: Date().addingTimeInterval(-7200))
            try? NodeNotes.append(kind: .handoff, source: "thread \"Triage the crash reports\"",
                                  body: "- Done: ranked 3 crashes (login 7 testers, sync 3, photo 1)\n- Files: reports/crashes.md\n- Next: fix login crash\n- Open questions: drop iOS 16?",
                                  at: notesAt, in: model.store.tracksNotesDir, date: Date().addingTimeInterval(-3600))
        }
        if let t = model.threads.first {
            model.updateThread(t.id) { $0.trackNode = "app/crashes/triage" }
        }
        shots.append(("capture-inbox", nil, AnyView(VStack(alignment: .leading, spacing: 14) { CaptureBox(); CapturedList() }
            .padding(16).frame(maxHeight: .infinity, alignment: .top)), CGSize(width: 760, height: 560)))
        shots.append(("node-notes", nil, AnyView(NodeNotesPanel(address: notesAt).padding(16).frame(maxHeight: .infinity, alignment: .top)),
                      CGSize(width: 760, height: 420)))
        if let t = model.threads.first {
            shots.append(("thread-node-chip", nil, AnyView(ThreadHeader(thread: model.threads.first { $0.id == t.id }!).padding()),
                          CGSize(width: 900, height: 90)))
        }
        model.selection = .trackThreads
        shots.append(("threads-by-track", .trackThreads, AnyView(ContentView()), CGSize(width: 1180, height: 760)))
        // List renders blank offscreen, so the Recent rows go in a plain VStack.
        let recent = model.threads.filter { !$0.archived }.sorted { $0.updatedAt > $1.updatedAt }.prefix(12)
        shots.append(("threads-recent", nil, AnyView(VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(recent)) { RecentThreadRow(thread: $0); Divider() }
        }.padding(16).frame(maxHeight: .infinity, alignment: .top)), CGSize(width: 900, height: 620)))
        // Evidence, statuses, loops on nodes (scratch data only).
        try? Tracks.update(model.store.tracksFile) { root in
            try Tracks.setStatus(.waiting(who: "Dana", until: DayLog.dayKey(Date().addingTimeInterval(5 * 86400))),
                                 track: "app", path: ["crashes", "fix"], in: &root)
            try Tracks.setFields([("after", .string("app/crashes"))], track: "app", path: ["submit"], in: &root)
            try Tracks.setDoneWithProof(by: "verified", proof: "Canvas: \"HW 7 Problems 1–3\" submitted Nov 16", track: "math",
                                        path: ["hw7", "p1"], in: &root)
            try Tracks.setFields([("evidence", .object([("type", .string("file")), ("glob", .string("~/notes/math/practice-*.pdf")),
                                                       ("min", .number("5")), ("label", .string("practice finals"))]))],
                                 track: "math", path: ["final", "practice"], in: &root)
            try Tracks.setFields([("evidence", .object([("type", .string("canvas")), ("course", .number("1234")), ("assignment", .number("88"))]))],
                                 track: "math", path: ["hw7", "p2"], in: &root)
            try Tracks.setStatus(.inProgress, track: "math", path: ["final", "review"], in: &root)
        }
        model.evidence.readings["math/final/practice"] = .init(value: 2, target: 5, note: "2 of 5 practice finals", checkedAt: Date().addingTimeInterval(-600), failed: false)
        model.evidence.readings["math/hw7/p2"] = .init(value: nil, target: nil, note: "Canvas: not submitted yet", checkedAt: Date().addingTimeInterval(-900), failed: false)
        if model.evidence.looksDone.isEmpty {
            _ = model.evidence.ask(address: "jobs/bigco/apply", title: "Apply to the shortlist", proof: "Email from Acme: \"Thank you for applying\", Nov 16", verified: true)
            _ = model.evidence.ask(address: "app/noticed/video/film", title: "Film a 20-second demo", proof: "Calendar: \"Film demo\" happened Nov 16, 4 PM", verified: false)
            if model.evidence.ask(address: "jobs/bigco/list", title: "Ask the TA about the regrade", proof: "Was at Mon, Nov 16 3:00 PM", verified: false) {
                model.evidence.looksDone[model.evidence.looksDone.count - 1].moment = true
            }
            model.evidence.looksNew = [.init(track: "math", parent: ["hw7"], course: 1234, assignment: 91, name: "HW 8: Eigenvalues",
                                             due: Date().addingTimeInterval(4 * 86400))]
        }
        model.store.createLoop(named: "crash-watch", contents: "---\nname: Crash watch\nenabled: true\nschedule: daily 09:00\nautonomy: split\ntrack: app/crashes/triage\n---\nCheck the crash reports.")
        model.reloadTracks(force: true)
        model.reloadLoops()
        if let t = model.track("app") {
            model.loopState.trackPaused = ["crash-watch": "its node \"Triage the crash reports\" is done"]
            shots.append(("evidence-queue", nil, AnyView(EvidenceQueueSection().padding(16).frame(maxHeight: .infinity, alignment: .top)),
                          CGSize(width: 820, height: 330)))
            shots.append(("track-app-status", nil, AnyView(TrackLevelView(track: t, path: ["noticed"])), CGSize(width: 920, height: 1250)))
        }
        if let m = model.track("math") {
            shots.append(("track-math-evidence", nil, AnyView(TrackLevelView(track: m, path: [])), CGSize(width: 920, height: 900)))
        }
        if model.loops.contains(where: { $0.id == "crash-watch" }) {
            shots.append(("loop-node", .loop("crash-watch"), AnyView(ContentView()), CGSize(width: 1180, height: 500)))
        }
        // Calendar scheduler (sample calendar, scratch folder only).
        do {
            let cal = Calendar.current
            let d0 = cal.startOfDay(for: Date())
            func t(_ day: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(byAdding: .day, value: day, to: d0)!.addingTimeInterval(Double(h * 3600 + m * 60)) }
            model.settings.effortEstimates = true
            model.calendarSnapshot = CalendarSnapshot(events: [
                CalendarEvent(id: "c1", title: "Calculus lecture", start: t(1, 10, 30), end: t(1, 11, 50)),
                CalendarEvent(id: "c2", title: "Lab", start: t(1, 14), end: t(1, 17)),
                CalendarEvent(id: "c3", title: "Team meeting", start: t(2, 19), end: t(2, 21)),
                CalendarEvent(id: "lp", title: "Math: practice final (timed)", start: t(3, 15), end: t(3, 17), description: "#lifeplan #school"),
            ], fetchedAt: Date().addingTimeInterval(-3600 * 2), from: d0, to: t(14, 0))
            try? Tracks.update(model.store.tracksFile) { root in
                try Tracks.setFields([("estimate", .number("150")), ("workType", .string("deep"))], track: "math", path: ["final", "practice"], in: &root)
                try Tracks.setFields([("plannedEvent", PlannedEvent(id: "lp", start: t(3, 15), end: t(3, 17), linked: true).json)],
                                     track: "math", path: ["final", "practice"], in: &root)
                try Tracks.setFields([("due", .string(DayLog.dayKey(cal.date(byAdding: .day, value: 2, to: d0)!)))],
                                     track: "app", path: ["crashes", "fix"], in: &root)
            }
            model.reloadTracks(force: true)
            model.settings.bidPlanning = false // the rule-based panel shots; the Calendar shots below get a day plan
            _ = model.evidence.ask(address: "math/hw7/p2", title: "Problems 4–6", proof: "Planned block ended \(AppModel.blockTime(t(0, -2), nil))", verified: false)
            if let i = model.evidence.looksDone.firstIndex(where: { $0.address == "math/hw7/p2" }) { model.evidence.looksDone[i].block = true }
            model.recomputePlan()
            shots.append(("planned-this-week", nil, AnyView(VStack(alignment: .leading, spacing: 14) { CapacityWarningsView(); PlannedThisWeekPanel() }
                .padding(16).frame(maxHeight: .infinity, alignment: .top)), CGSize(width: 900, height: 620)))
            shots.append(("estimate-sheet", nil, AnyView(EstimateSheet(draft: EstimateDraft(track: "math", path: ["final", "practice"], minutes: 150, workType: "deep"))),
                          CGSize(width: 420, height: 300)))
            if let a = model.track("app") {
                model.addNodeDraft(track: "app", parent: ["crashes"], goal: false)
                if var d = model.nodeEditDraft {
                    d.fields.title = "Write a regression test"; d.fields.owner = "claude"; d.fields.hasDue = true; d.fields.dueHasTime = true
                    shots.append(("node-add-sheet", nil, AnyView(NodeEditSheet(draft: d)), CGSize(width: 480, height: 420)))
                }
                model.addNodeDraft(track: "app", parent: [], goal: true)
                if let d = model.nodeEditDraft { shots.append(("node-add-goal-sheet", nil, AnyView(NodeEditSheet(draft: d)), CGSize(width: 480, height: 360))) }
                model.editNodeDraft(track: a, path: ["noticed"])
                if let d = model.nodeEditDraft { shots.append(("node-edit-goal-sheet", nil, AnyView(NodeEditSheet(draft: d)), CGSize(width: 480, height: 380))) }
                model.editNodeDraft(track: a, path: [])
                if let d = model.nodeEditDraft { shots.append(("node-edit-track-sheet", nil, AnyView(NodeEditSheet(draft: d)), CGSize(width: 480, height: 460))) }
                model.nodeEditDraft = nil
            }
            if let m = model.track("math") {
                shots.append(("track-math-planned", nil, AnyView(TrackLevelView(track: m, path: [])), CGSize(width: 920, height: 950)))
            }
        }
        // Today (sample data): a block going on now, a review, waiting on.
        do {
            let now = Date()
            try? Tracks.update(model.store.tracksFile) { root in
                try Tracks.setFields([("plannedEvent", PlannedEvent(id: "now1", start: now.addingTimeInterval(-1200), end: now.addingTimeInterval(2400)).json)],
                                     track: "math", path: ["hw7", "p2"], in: &root)
                try Tracks.setStatus(.waiting(who: "Prof. Lee", until: DayLog.dayKey(Calendar.current.date(byAdding: .day, value: 4, to: now)!)),
                                     track: "jobs", path: ["bigco", "apply"], in: &root)
            }
            if var snap = model.calendarSnapshot {
                snap.events += [CalendarEvent(id: "now1", title: "Problems 4–6", start: now.addingTimeInterval(-1200), end: now.addingTimeInterval(2400), description: "#tracks"),
                                CalendarEvent(id: "lec", title: "Calculus lecture", start: now.addingTimeInterval(3 * 3600), end: now.addingTimeInterval(4 * 3600 + 1200))]
                model.calendarSnapshot = snap
            }
            model.reloadTracks(force: true)
            model.schedule.lastReview = WeeklyReview(generatedAt: now.addingTimeInterval(-3600), since: now.addingTimeInterval(-7 * 86400),
                                                     moved: ["Calculus: HW 1–6", "Garden app: Beta out"], stalled: ["Summer role: Offer from a big company (0%)"],
                                                     atRisk: ["Calculus 'Final ready' needs ~6 h, 3 h free before Dec 10"], revisit: [], stalledAny: [])
            model.schedule.reviewDismissed = false
            // A day plan made from the rule-based suggestions (no Claude here), so the grid shows proposed blocks.
            model.recomputePlan()
            let cal = Calendar.current
            let sug = model.planSuggestions.filter { cal.isDateInToday($0.start) || cal.isDateInTomorrow($0.start) }
            let planDay = sug.first.map { cal.startOfDay(for: $0.start) } ?? cal.startOfDay(for: now)
            let blocks = sug.filter { cal.isDate($0.start, inSameDayAs: planDay) }.map { s in
                PlanBlock(task: s.address, title: s.title, trackId: s.trackId, start: s.start, end: s.end, kind: s.effort.kind.rawValue,
                          chain: [BidReason(address: s.address, title: s.why.components(separatedBy: " › ").dropLast().last ?? s.trackName, reason: "due soonest of its goal's tasks"),
                                  BidReason(address: s.trackId, title: s.trackName, reason: "the part that moves \(s.trackName) furthest today"),
                                  BidReason(address: "calendar", title: "Calendar", reason: "the longest free stretch after class")])
            }
            var cache = BidCache()
            for t in model.tracks {
                let mine = sug.filter { $0.trackId == t.id }
                cache.bids[t.id] = NodeBid(address: t.id, title: t.name, key: "", items: mine.map {
                    BidItem(task: $0.address, title: $0.title, minutes: $0.effort.minutes, reason: "due soonest; unblocks the rest")
                }, depth: 0, source: "sonnet", madeAt: now.addingTimeInterval(-5400))
            }
            cache.plan = BidPlan(day: DayLog.dayKey(planDay), madeAt: now.addingTimeInterval(-5400), blocks: blocks, leftOut: [],
                                 note: "Math first: the final is in 10 days; the app gets the evening.", stats: ReplanStats(), key: "", source: "sonnet")
            model.bidCache = cache
            model.settings.bidPlanning = true
            model.recomputePlan()
            for (title, ago) in [("hold applications until Dec 5", 7200.0), ("move PS9 to sunday", 600.0)] {
                let id = model.createThread(projectId: nil, select: false)
                model.updateThread(id) { $0.title = title; $0.calendarChat = true; $0.isCoordinator = true
                    $0.createdAt = now.addingTimeInterval(-ago)
                    $0.items.append(TranscriptItem(kind: .assistant, text: "→ done")) }
            }
            shots.append(("calendar-week", .calendar, AnyView(CalendarContent(forceMode: .week, forceDay: planDay).frame(maxHeight: .infinity, alignment: .top)), CGSize(width: 1100, height: 2600)))
            if let b = blocks.first {
                let item = CalItem(id: "x", title: b.title, start: b.start, end: b.end, kind: .proposed, trackId: b.trackId, task: b.task,
                                   chain: b.chain, block: nil, suggestion: model.planSuggestions.first, state: nil)
                shots.append(("calendar-block-detail", nil, AnyView(CalBlockDetail(item: item, now: now) {}), CGSize(width: 400, height: 300)))
            }
            if let m = model.tracks.first(where: { !(cache.bids[$0.id]?.items.isEmpty ?? true) }) {
                shots.append(("track-bids", nil, AnyView(NodeBidList(address: m.id).padding(16).frame(maxHeight: .infinity, alignment: .top)), CGSize(width: 700, height: 80)))
            }
            shots.append(("today", .calendar, AnyView(CalendarContent(forceMode: .day, forceDay: planDay).frame(maxHeight: .infinity, alignment: .top)), CGSize(width: 1100, height: 2600)))
        }
        shots.append(("today-empty", nil, AnyView(VStack(spacing: 18) { CaptureBox(); TodayEmptyCard() }.padding(20).frame(maxHeight: .infinity, alignment: .top)), CGSize(width: 900, height: 360)))
        for id in ["algorithms", "career", "math", "app"] {
            if let t = model.track(id) {
                shots.append(("timeline-\(id)", nil, AnyView(TrackLevelView(track: t, path: [], forceMode: .timeline).frame(maxHeight: .infinity, alignment: .top)),
                              CGSize(width: 920, height: 2400)))
            }
        }
        shots.append(("timeline-overview", nil, AnyView(TracksOverview(forceMode: .timeline).frame(maxHeight: .infinity, alignment: .top)),
                      CGSize(width: 1000, height: 2000)))
        shots.append(("tracks-proposed", nil, AnyView(ProposedTracksSection().padding(20).frame(maxHeight: .infinity, alignment: .top)), CGSize(width: 1100, height: 760)))
        shots.append(("new-track-sheet", nil, AnyView(NewTrackSheet(draft: ArchitectDraft(goal: "Run a half marathon in the spring",
            group: "active", notes: "Paid races only. Mornings before class work best."))), CGSize(width: 520, height: 470)))
        shots.append(("tracks", nil, AnyView(TracksOverview()), CGSize(width: 1100, height: 2200)))
        for t in model.tracks.filter({ $0.group != "parked" }).prefix(3) {
            shots.append(("track-\(t.id)", nil, AnyView(TrackLevelView(track: t, path: [])), CGSize(width: 920, height: 1100)))
        }
        if let app = model.track("app"), app.node(at: ["noticed"]) != nil {
            // The met "any" goal opened: its other branches are dimmed.
            shots.append(("track-app-open", nil, AnyView(TrackLevelView(track: app, path: ["noticed", "video"], detailsOpen: true)),
                          CGSize(width: 920, height: 700)))
        }

        // The track chat docked beside a track, with real --track-edit changes (applied, small, rolled back, undone).
        if let chat = model.ensureTrackChat(NodeAddress(track: "app")) {
            let empty = model.ensureTrackChat(NodeAddress(track: "app", path: ["crashes"]))
            func run(_ ops: String) -> TrackChat.Result {
                TrackChat.edit(ops, trackId: "app", threadId: chat, file: model.store.tracksFile,
                               notesDir: model.store.tracksNotesDir, changesDir: model.store.trackChangesDir)
            }
            let r1 = run(#"[{"op":"drop","node":"blog"},{"op":"move","node":"fix","before":"triage"}]"#)
            let r2 = run(#"{"op":"set","node":"submit","fields":{"due":"2026-12-30","plannedEvent":null}}"#)
            let r3 = run(#"{"op":"set","node":"post","fields":{"due":"whenever"}}"#)
            let r4 = run(#"{"op":"done","node":"triage"}"#)
            if let c = r4.change { _ = try? TrackChat.undo(c.id.uuidString, file: model.store.tracksFile, changesDir: model.store.trackChangesDir, by: "you") }
            model.reloadTracks(force: true)
            model.reloadTrackChanges()
            func tool(_ id: String, _ r: TrackChat.Result) -> [TranscriptItem] {
                [TranscriptItem(kind: .toolUse, text: "Automate --track-edit", toolName: "Bash", toolUseId: id),
                 TranscriptItem(kind: .toolResult, text: r.output, toolUseId: id, isError: r.code != 0)]
            }
            var items: [TranscriptItem] = [TranscriptItem(kind: .user, text: "I don't want to write the blog post, drop it. And fix the crash before triaging, I already know which one it is.")]
            items += tool("a", r1)
            items += tool("b", r2)
            items.append(TranscriptItem(kind: .assistant, text: "Dropped **Write a launch blog post** and moved **Fix the top crash** first. Also pushed App Store review to Dec 30 since the fix comes first.\n\n→ suggested block: Fix the top crash, Thu 3:00–5:00 PM"))
            items.append(TranscriptItem(kind: .user, text: "push the video post to whenever"))
            items += tool("c", r3)
            items += tool("d", r4)
            items.append(TranscriptItem(kind: .assistant, text: "A due has to be a date, so I didn't change it. Want it next Friday?"))
            model.updateThread(chat) { $0.items = items }
            model.trackChatId = chat
            if let app = model.track("app") {
                let transcript = VStack(alignment: .leading, spacing: 10) {
                    ForEach(items.filter { $0.kind != .toolResult }) { item in
                        TranscriptRow(item: item, result: items.first { $0.kind == .toolResult && $0.toolUseId == item.toolUseId && item.toolUseId != nil })
                    }
                }.padding(16).frame(width: 410, alignment: .top).frame(maxHeight: .infinity, alignment: .top)
                shots.append(("track-chat-transcript", nil, AnyView(transcript), CGSize(width: 410, height: 900)))
                shots.append(("track-chat", .tracks, AnyView(HStack(spacing: 0) {
                    TrackLevelView(track: app, path: []).frame(maxHeight: .infinity, alignment: .top)
                    Divider()
                    TrackChatPane(threadId: chat).frame(width: 410)
                }), CGSize(width: 1340, height: 1000)))
                if let empty {
                    shots.append(("track-chat-empty", nil, AnyView(TrackChatPane(threadId: empty)), CGSize(width: 410, height: 600)))
                }
            }
        }

        var i = 0
        func next() {
            guard i < shots.count else { exit(0) }
            let (name, selection, view, size) = shots[i]
            i += 1
            if let selection { model.selection = selection }
            render(view.environment(model), size: size, to: dir.appendingPathComponent("\(name).png")) { next() }
        }
        next()
    }

    /// `AUTOMATE_DATA_DIR=<a copy of real data> Automate --today-shots <dir> [--complete <task address>]`: the Today page
    /// as it is (today-before.png), then after crossing off that task's block out of order (today-after.png). Only the
    /// copy changes; no Claude, no calendar.
    static func todayReal(into dir: URL, complete: String?) {
        guard ProcessInfo.processInfo.environment["AUTOMATE_DATA_DIR"] != nil else {
            print("Set AUTOMATE_DATA_DIR to a scratch copy first.")
            exit(1)
        }
        NSApp.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = AppModel.shared
        model.bootstrapped = true // no timers, loops or messaging
        model.evidence = model.store.loadEvidence()
        model.calendarSnapshot = model.store.loadCalendar()
        model.dayLog = model.store.loadDayLog() ?? DayLog(day: "")
        model.schedule = model.store.loadSchedule()
        model.captures = model.store.loadCaptures()
        model.settings.effortEstimates = true
        model.reloadTracks(force: true)
        model.selection = .calendar
        let size = CGSize(width: 1000, height: Double(ProcessInfo.processInfo.environment["TODAY_SHOT_HEIGHT"] ?? "") ?? 1500)
        func page() -> some View { CalendarContent().fixedSize(horizontal: false, vertical: true).frame(height: size.height, alignment: .top).clipped().environment(model) }
        render(page(), size: size, to: dir.appendingPathComponent("today-before.png")) {
            guard let complete, let b = model.dayBlocks().first(where: { $0.task == complete }) else {
                print("No block today for \(complete ?? "nil")"); exit(complete == nil ? 0 : 1)
            }
            model.setBlockDone(b, true)
            print("Crossed off \(b.title) (\(AppModel.blockTime(b.start, b.end)))")
            render(page(), size: size, to: dir.appendingPathComponent("today-after.png")) { exit(0) }
        }
    }

    /// `AUTOMATE_DATA_DIR=<a copy of real data> Automate --tracks-shots <dir> [address …]`: the Tracks overview
    /// (tracks-overview.png) and each level as the page shows it (level-<address>.png). Nothing runs, nothing changes.
    static func tracksReal(into dir: URL, addresses: [String]) {
        guard ProcessInfo.processInfo.environment["AUTOMATE_DATA_DIR"] != nil else {
            print("Set AUTOMATE_DATA_DIR to a scratch copy first.")
            exit(1)
        }
        NSApp.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = AppModel.shared
        model.bootstrapped = true
        model.evidence = model.store.loadEvidence()
        model.calendarSnapshot = model.store.loadCalendar()
        model.schedule = model.store.loadSchedule()
        model.reloadTracks(force: true)
        model.selection = .tracks
        let height = Double(ProcessInfo.processInfo.environment["TRACKS_SHOT_HEIGHT"] ?? "") ?? 1300
        let size = CGSize(width: 1180, height: height)
        func top(_ v: some View) -> AnyView {
            AnyView(v.fixedSize(horizontal: false, vertical: true).frame(height: size.height, alignment: .top).clipped().environment(model))
        }
        var shots: [(String, AnyView)] = [("tracks-overview", top(TracksOverview(forceMode: .tree)))]
        for a in addresses {
            guard let addr = NodeAddress(a), let level = TrackNav.level(for: addr, in: model.tracks), let t = model.track(level.track) else {
                print("No node \(a)"); continue
            }
            // TRACKS_SHOT_MODE=branches|timeline shows the levels in Tree or Timeline view (default Cards).
            let mode = TracksMode(rawValue: ProcessInfo.processInfo.environment["TRACKS_SHOT_MODE"] ?? "") ?? .tree
            shots.append(("level-" + a.replacingOccurrences(of: "/", with: "_"), top(TrackLevelView(track: t, path: level.path, forceMode: mode))))
        }
        var i = 0
        func next() {
            guard i < shots.count else { exit(0) }
            let (name, view) = shots[i]
            i += 1
            render(view, size: size, to: dir.appendingPathComponent(name + ".png")) { next() }
        }
        next()
    }

    static func render(_ view: some View, size: CGSize, to url: URL, done: @escaping @MainActor () -> Void) {
        // SwiftUI opens the app's own main window at launch; keep it (and everything else) off the user's screen.
        for w in NSApp.windows { w.orderOut(nil) }
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: size),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        // AppKit moves titled windows back onto a screen anyway; invisible + click-through keeps them out of the way.
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)))
        if ProcessInfo.processInfo.environment["SNAPSHOT_DARK"] != nil {
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = .windowBackgroundColor
        }
        window.contentView = host
        window.orderFrontRegardless()
        // Let SwiftUI lay out and lists load before capturing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            MainActor.assumeIsolated {
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: url)
                    print("wrote \(url.path)")
                }
                window.orderOut(nil)
                done()
            }
        }
    }

    static func seed(_ model: AppModel) {
        let store = model.store
        if !FileManager.default.fileExists(atPath: store.tracksFile.path) {
            try? sampleTracks().write(to: store.tracksFile, atomically: true, encoding: .utf8)
        }
        if store.loadLoops().isEmpty {
            // Sample loops for the screenshots only; Automate itself ships none.
            store.createLoop(named: "price-watch", contents: "---\nname: Price watch\nenabled: false\nschedule: daily 09:00\nautonomy: split\nmodel: sonnet\n---\nWatch the prices of the items in wishlist.md and draft a note when one drops.")
            store.createLoop(named: "news-digest", contents: "---\nname: News digest\nenabled: false\nschedule: weekdays 07:30\nautonomy: auto\nmodel: sonnet\n---\nFind the five most important tech stories since yesterday, one line each with a link.")
        }
        model.reloadLoops()
        let project = Project(path: "/Users/me/code/notes-app")
        model.projects = [project]

        var t = ChatThread(title: "Compare vector databases for the RAG prototype", projectId: nil,
                           model: "opus", effort: "high", permissionMode: .auto)
        t.items = [
            TranscriptItem(kind: .user, text: "Compare pgvector, Qdrant and LanceDB for a small RAG prototype."),
            TranscriptItem(kind: .toolUse, text: "pgvector vs qdrant vs lancedb benchmarks 2026", toolName: "WebSearch", toolUseId: "a"),
            TranscriptItem(kind: .toolResult, text: "12 results", toolUseId: "a"),
            { var e = TranscriptItem(kind: .toolUse, text: "/Users/me/code/rag/store.py", toolName: "Edit", toolUseId: "b")
              e.detail = "- db = connect(\"pg://localhost\")\n+ db = lancedb.connect(\"./data\")\n+ table = db.open_table(\"docs\")"
              return e }(),
            TranscriptItem(kind: .assistant, text: """
            ## Short answer
            Use **pgvector** if you already run Postgres; otherwise **LanceDB** is the least work.

            | Option | Setup | Best for |
            |---|---|---|
            | pgvector | Postgres extension | One database for everything |
            | Qdrant | Separate server | Filtering at scale |
            | LanceDB | Embedded, files on disk | Prototypes, notebooks |

            Steps to try it:
            1. `pip install lancedb`
            2. Load your chunks and embed them
               - keep chunks under 512 tokens
            3. Query with `table.search(vec).limit(5)`

            ```python
            import lancedb
            db = lancedb.connect("./data")
            tbl = db.create_table("docs", data)
            ```
            > Benchmarks vary a lot with dataset size; test with your own data.
            """),
            TranscriptItem(kind: .result, text: "Done in 48s"),
        ]
        // A real repo so the git badge has something to show.
        let repoDir = store.root.appendingPathComponent("notes-app")
        try? FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/bin/sh")
        git.arguments = ["-c", "cd '\(repoDir.path)' && git init -q -b main && echo a > a.swift && echo b > b.swift"]
        try? git.run(); git.waitUntilExit()
        let repoProject = Project(path: repoDir.path)
        model.projects = [project, repoProject]
        var pt = ChatThread(title: "Fix flaky login test", projectId: repoProject.id, model: "opus", effort: "high", permissionMode: .auto)
        pt.items = [TranscriptItem(kind: .user, text: "The login test fails about 1 in 5 runs. Find out why.")]
        model.threads = [t, pt]
        model.queuedMessages[t.id] = [AppModel.QueuedMessage(text: "Also check what Turso offers", replyVia: .telegram)]
        model.drafts[t.id] = "Which one handles 10M vectors best?"

        var run = LoopRun(loopId: model.loops.first?.id ?? "x", loopName: "Price watch", trigger: .schedule)
        run.status = .needsApproval
        run.approvalNumber = 14
        run.summary = """
        **2 prices dropped** (wishlist.md updated). Headphones are down 25% to $149, the lowest in 90 days.

        ## Needs approval
        - Draft a note asking the shop to match the lower price
        - Add the desk lamp to wishlist.md
        """
        var done = LoopRun(loopId: "news-digest", loopName: "News digest", trigger: .schedule)
        done.status = .succeeded
        done.summary = "1. **A new open-weights model** tops the coding benchmarks (link)\n2. A browser engine ships a big speed-up (link)"
        model.runs = [run, done]
        for id in ["news-digest"] {
            if let l = model.loops.first(where: { $0.id == id }) { try? LoopFileEditor.setEnabled(true, in: l.fileURL) }
        }
        model.reloadLoops()
        model.usage = [UsageWindow(name: "five_hour", utilization: 0.22, resetsAt: Date().addingTimeInterval(7200), status: "allowed"),
                       UsageWindow(name: "seven_day", utilization: 0.81, resetsAt: Date().addingTimeInterval(86400 * 3), status: "allowed", updatedAt: Date()),
                       UsageWindow(name: "seven_day_cowork", utilization: 0.12, resetsAt: Date().addingTimeInterval(86400 * 3), status: "allowed",
                                   updatedAt: Date().addingTimeInterval(-3600))]
        model.messaging.debugRecord(.telegram, incoming: false, "🔔 Price watch needs you (#14)\n\n2 prices dropped.\n\nNeeds approval:\n1. Draft a note asking the shop to match the lower price\n2. Add the desk lamp to wishlist.md")
        model.messaging.debugRecord(.telegram, incoming: true, "approve 14 1")
        model.messaging.debugRecord(.telegram, incoming: false, "✅ Approved Price watch. I'll text you when it's done.")
        model.messaging.debugRecord(.imessage, incoming: true, "what's the weather this weekend?")
        model.messaging.debugRecord(.imessage, incoming: false, "💭 On it…")
        model.settings.messaging.telegramEnabled = true
        model.settings.messaging.imessageEnabled = true
        model.settings.messaging.imessageHandle = "+1 555 555 0100"
    }
}
extension Snapshots {
    static func sampleProposals() -> [(String, String)] {
        [("run.json", """
        {"id": "run", "kind": "goal", "title": "Ran a half marathon", "rule": "all", "group": "active", "project": null,
         "vision": "Finish a spring half marathon feeling strong", "goalDate": "2027-04-12", "standing": "Running 10 km a week, longest run 8 km",
         "children": [
          {"id": "base", "kind": "goal", "title": "Base built (30 km weeks)", "rule": "all", "weight": 2, "children": [
            {"id": "pick", "kind": "task", "title": "Pick a 12-week plan", "owner": "claude", "done": false, "prompt": "Compare three beginner half-marathon plans for 4 runs a week; recommend one."},
            {"id": "shoes", "kind": "task", "title": "Get fitted for shoes", "owner": "me", "done": true},
            {"id": "long", "kind": "task", "title": "First 12 km long run", "owner": "me", "due": "2026-11-29", "done": false}]},
          {"id": "race", "kind": "goal", "title": "Race picked and entered", "rule": "any", "children": [
            {"id": "sf", "kind": "goal", "title": "SF Half (Apr 5)", "rule": "all", "children": [
              {"id": "sf-sign", "kind": "task", "title": "Sign up for the SF Half", "owner": "me", "done": false}]},
            {"id": "oak", "kind": "task", "title": "Sign up for the City Half", "owner": "me", "done": false}]},
          {"id": "run-it", "kind": "task", "title": "Run the race", "owner": "me", "done": false, "weight": 3}]}
        """), ("app.json", """
        {"id": "app", "kind": "goal", "title": "Garden app has real users", "rule": "all", "group": "active", "project": "notes-app",
         "vision": "A garden app people open every week", "goalDate": "2027-01-31", "standing": "Beta with 12 testers · 3 open crash reports",
         "children": [
          {"id": "beta", "kind": "task", "title": "Beta out", "owner": "me", "done": true, "weight": 2},
          {"id": "ship", "kind": "goal", "title": "1.0 in the App Store", "rule": "all", "weight": 3, "children": [
            {"id": "crashes", "kind": "task", "title": "Fix the top 3 crashes", "owner": "me", "due": "2026-11-25", "done": false},
            {"id": "submit", "kind": "task", "title": "Submit for App Store review", "owner": "me", "due": "2026-12-10", "done": false}]},
          {"id": "growth", "kind": "goal", "title": "100 weekly users", "rule": {"atLeast": 2}, "children": [
            {"id": "blog", "kind": "task", "title": "Write a launch blog post", "owner": "draft", "done": false, "prompt": "Draft a 400-word launch post from CHANGELOG.md. Don't publish."},
            {"id": "reddit", "kind": "task", "title": "Post in r/gardening", "owner": "me", "done": false},
            {"id": "news", "kind": "task", "title": "Pitch two newsletters", "owner": "draft", "done": false, "prompt": "Draft pitches to two gardening newsletters."}]}]}
        """), ("garden-club.json", """
        {"id": "garden-club", "kind": "goal", "title": "Start a garden club", "rule": "all", "group": "parked",
         "vision": "A weekly club", "standing": "",
         "children": [{"id": "x", "kind": "goal", "title": "Find members", "rule": {"atLeast": 3}, "children": [
           {"id": "ask", "kind": "task", "title": "Ask five friends", "owner": "me", "due": "someday", "done": false}]}]}
        """)]
    }

    /// Generic sample tracks (format v2: goal trees), dated around today so the Today strip and overdue colors show.
    /// "Garden app → Get noticed" needs any one channel and the newsletter already landed, so its other branches
    /// (including a task due today) are moot.
    static func sampleTracks() -> String {
        let cal = Calendar.current
        func day(_ n: Int) -> String {
            let d = cal.date(byAdding: .day, value: n, to: Date())!
            return DayLog.dayKey(d)
        }
        func at(_ n: Int, _ time: String) -> String { day(n) + "T" + time }
        func task(_ id: String, _ title: String, _ due: String? = nil, owner: String = "me", done: Bool = false,
                  weight: Int? = nil, prompt: String? = nil) -> String {
            var f = ["\"id\": \"\(id)\"", "\"kind\": \"task\"", "\"title\": \"\(title)\"", "\"owner\": \"\(owner)\""]
            if let due { f.append("\"due\": \"\(due)\"") }
            f.append("\"done\": \(done)")
            if let weight { f.append("\"weight\": \(weight)") }
            if let prompt { f.append("\"prompt\": \"\(prompt)\"") }
            return "{" + f.joined(separator: ", ") + "}"
        }
        func goal(_ id: String, _ title: String, rule: String = "\"all\"", due: String? = nil, weight: Int? = nil,
                  why: String? = nil, _ kids: [String]) -> String {
            var f = ["\"id\": \"\(id)\"", "\"kind\": \"goal\"", "\"title\": \"\(title)\"", "\"rule\": \(rule)"]
            if let why { f.append("\"why\": \"\(why)\"") }
            if let due { f.append("\"due\": \"\(due)\"") }
            if let weight { f.append("\"weight\": \(weight)") }
            f.append("\"children\": [\n" + kids.joined(separator: ",\n") + "]")
            return "{" + f.joined(separator: ", ") + "}"
        }
        func track(_ id: String, _ title: String, group: String, project: String?, vision: String, goalDate: Int,
                   standing: String, rule: String = "\"all\"", _ kids: [String]) -> String {
            let g = goal(id, title, rule: rule, kids)
            return String(g.dropLast()) + ", \"group\": \"\(group)\", \"project\": \(project.map { "\"\($0)\"" } ?? "null"), "
                + "\"vision\": \"\(vision)\", \"goalDate\": \"\(day(goalDate))\", \"standing\": \"\(standing)\"}"
        }
        let tracks = [
            track("math", "A in Calculus", group: "school", project: nil, vision: "An A in Calculus", goalDate: 24,
                  standing: "Midterm 88% · homework 95%", [
                    task("hw1-6", "HW 1–6", done: true, weight: 3),
                    goal("hw7", "HW 7 submitted", due: at(2, "17:00"), weight: 2, [
                        task("p1", "Problems 1–3", at(-1, "22:00"), done: true),
                        task("p2", "Problems 4–6", at(0, "21:00")),
                        task("check", "Check answers against the notes", day(1), owner: "draft")]),
                    task("midterm", "Midterm", day(-10), done: true, weight: 3),
                    goal("final", "Final 90%+", due: at(24, "08:30"), weight: 4, [
                        task("review", "Make a review sheet", day(14), owner: "claude",
                             prompt: "Make a one-page review sheet for the Calculus final from my notes folder."),
                        task("practice", "Practice final (timed)", day(21))])]),
            track("app", "Garden app has real users", group: "active", project: "notes-app",
                  vision: "A garden app people open every week", goalDate: 30,
                  standing: "Beta with 12 testers · 3 open crash reports", [
                    task("beta", "Beta out", done: true, weight: 2),
                    goal("crashes", "Crash-free week", due: day(7), weight: 3, [
                        task("triage", "Triage the crash reports", day(-1), owner: "claude",
                             prompt: "Read the open crash reports and rank them by how many testers they hit."),
                        task("fix", "Fix the top crash", day(3))]),
                    goal("noticed", "Get noticed", rule: "\"any\"", weight: 2, why: "One channel that lands is enough", [
                        goal("video", "Short video", [task("film", "Film a 20-second demo", day(0)), task("post", "Post it", day(2))]),
                        task("blog", "Write a launch blog post", day(4)),
                        task("newsletter", "Featured in a gardening newsletter", done: true)]),
                    task("submit", "Submit for App Store review", day(28))]),
            track("jobs", "Summer role", group: "active", project: nil, vision: "A paid summer role I want",
                  goalDate: 60, standing: "4 applications out, 1 interview", rule: "\"any\"", [
                    goal("bigco", "Offer from a big company", [
                        task("list", "Shortlist 6 more companies", day(0), owner: "claude",
                             prompt: "Find six companies hiring summer interns in my field and list why each fits."),
                        task("apply", "Apply to the shortlist", day(5))]),
                    goal("programs", "Into 2 paid programs", rule: "{\"atLeast\": 2}", [
                        task("a", "Program A", done: true), task("b", "Program B", day(9)),
                        task("c", "Program C", day(12)), task("d", "Program D", day(15))]),
                    task("lab", "Lab assistant spot", day(20))]),
            track("novel", "First draft of a short story", group: "parked", project: nil, vision: "Finish a first draft",
                  goalDate: 120, standing: "Paused until the term ends", [task("outline", "Outline", done: true)]),
        ]
        let text = "{\n  \"version\": 2,\n  \"updated\": \"\(Date().formatted(.iso8601))\",\n  \"source\": \"Snapshot sample\",\n"
            + "  \"tracks\": [\n" + tracks.joined(separator: ",\n") + "\n  ]\n}\n"
        // Laid out the way a script would write it (json.dump with indent=2), so edits change only their own line.
        return (try? OrderedJSON.parse(text).serialized(.init(indent: "  "))) ?? text
    }
}
#endif
