#if DEBUG
import AppKit
import AutomateCore

extension SelfTest {
    /// `--calchattest`: the Calendar tab's chat with a stand-in claude. Two messages make two threads; both read the
    /// shared memory (the second sees the first's handoff); handoffs land in memory (written by the thread, or by
    /// Automate when it didn't); work a thread launches reports back to that thread only; a "cal …" text starts its own
    /// thread and a swipe-reply continues it while plain texts still go to the Inbox; the memory folds past the limit.
    static func calendarChat(_ model: AppModel) async {
        let fm = FileManager.default
        try? Snapshots.sampleTracks().write(to: model.store.tracksFile, atomically: true, encoding: .utf8)
        model.reloadTracks(force: true)
        let dir = model.store.root.appendingPathComponent("selftest-calchat")
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fake = dir.appendingPathComponent("fake-claude.py")
        try? #"""
        #!/usr/bin/python3 -I
        import sys, json, os, re, time
        D = \#(String(reflecting: dir.path))
        args = sys.argv[1:]
        streamed = "--input-format" in args
        prompt = sys.stdin.readline() if streamed else sys.stdin.read()
        if streamed:
            try:
                c = json.loads(prompt)["message"]["content"]
                prompt = c if isinstance(c, str) else c[0]["text"]
            except Exception: pass
        sysp = args[args.index("--append-system-prompt") + 1] if "--append-system-prompt" in args else ""
        n = "%.6f" % time.time()
        open(os.path.join(D, "sys-" + n + ".txt"), "w").write(sysp)
        open(os.path.join(D, "prompt-" + n + ".txt"), "w").write(prompt)
        def out(o): print(json.dumps(o)); sys.stdout.flush()
        out({"type": "system", "subtype": "init", "session_id": "fake-" + n, "cwd": "/tmp"})
        reply = "→ answer: ok"
        if "Fold these older entries" in prompt:
            reply = "- (stand-in summary) earlier: PS9 moved, applications on hold"
        elif "Report from" in prompt:
            reply = "→ prep ready: lesson.md"
        elif "Prep the Spanish verbs drill" in prompt:
            reply = "Drill saved to verbs.md"
        elif "move PS9" in prompt:
            m = re.search(r"Shared calendar-chat memory \(([^;]+);", sysp)
            path = m.group(1)
            text = open(path).read()
            line = '- 2026-11-19 16:00 · "move PS9 to sunday": PS9 block moved to Sun 2–5 PM; Spanish drill handed to a thread.\n'
            text = text.replace("## Earlier (summary)", line + "\n## Earlier (summary)", 1)
            open(path, "w").write(text)
            ob = re.search(r"write a JSON file to (\S+)/<short-name>", sysp)
            os.makedirs(ob.group(1), exist_ok=True)
            json.dump({"title": "Spanish verbs drill", "message": "Prep the Spanish verbs drill for Monday."}, open(os.path.join(ob.group(1), "drill.json"), "w"))
            reply = "→ calendar: PS9 moved to Sun 2–5 PM\n→ thread: \"Spanish verbs drill\" started"
        elif "hold applications" in prompt:
            reply = "→ memory: applications on hold until Dec 5\n→ tracks: career paused"
        out({"type": "assistant", "message": {"content": [{"type": "text", "text": reply}]}})
        out({"type": "result", "subtype": "success", "is_error": False, "result": reply, "session_id": "fake-" + n, "duration_ms": 5})
        """#.write(to: fake, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        func idle() async { _ = await waitUntil(40) { model.runningThreadIds.isEmpty && model.queuedMessages.values.allSatisfy(\.isEmpty) && !model.calendarMemoryFolding } }
        func sysFor(_ promptPart: String) -> String {
            let files = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("prompt-") }.sorted()
            for f in files.reversed() {
                guard let p = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8), p.contains(promptPart) else { continue }
                return (try? String(contentsOf: dir.appendingPathComponent("sys-" + f.dropFirst("prompt-".count)), encoding: .utf8)) ?? ""
            }
            return ""
        }
        func memory() -> String { model.store.loadCalendarMemory() }
        let inboxBefore = model.captureThreadId
        let capturesBefore = model.captures.count

        // 1. Two messages from the Calendar tab's box → two threads.
        let a = model.startCalendarThread("move PS9 to sunday")
        await idle()
        let b = model.startCalendarThread("hold applications until Dec 5, I'm swamped")
        await idle()
        let ta = model.threads.first { $0.id == a }, tb = model.threads.first { $0.id == b }
        check(a != nil && b != nil && a != b, "two messages make two threads")
        check(ta?.calendarChat == true && ta?.isCoordinator == true && tb?.calendarChat == true && tb?.isCoordinator == true,
              "both are coordinator Calendar threads")
        check(ta?.title == "move PS9 to sunday" && tb?.title == "hold applications until Dec 5, I'm swamped", "titled from the message")
        check(model.calendarThreads.map(\.id) == [b!, a!], "the Calendar tab lists them newest first")
        check(model.captureThreadId == inboxBefore && model.captures.count == capturesBefore, "the Inbox isn't used")

        // 2. Both see the shared memory; the second sees the first's handoff.
        let sysA = sysFor("move PS9"), sysB = sysFor("hold applications")
        check(sysA.contains("<calendar-memory>") && sysA.contains("No work blocks past midnight") && sysA.contains(model.store.prioritiesFile.path),
              "thread 1's prompt has the shared memory and links priorities.md")
        check(sysB.contains("<calendar-memory>") && sysB.contains("PS9 block moved to Sun 2–5 PM"), "thread 2 sees thread 1's handoff")
        check(sysA.contains("You are one Calendar thread") && !sysA.contains("You are the Automate Inbox") && sysA.contains("coordinator"),
              "calendar threads get the calendar + coordinator instructions, not the Inbox's")

        // 3. Handoffs land in memory: thread 1 wrote its own (no duplicate); thread 2 got Automate's.
        let recent = CalendarChat.lines(of: .recent, in: memory())
        check(recent.filter { $0.contains("\"move PS9 to sunday\"") }.count == 1, "a thread's own handoff isn't doubled (\(recent))")
        check(recent.contains { $0.contains("\"hold applications until Dec 5") && $0.contains("applications on hold until Dec 5") && $0.contains("(by Automate)") },
              "a thread that wrote none gets a 1–2 line handoff from its answer")

        // 4. Work thread 1 launched reports to thread 1, not thread 2.
        let child = model.threads.first { $0.title == "Spanish verbs drill" }
        check(child?.reportsTo == a, "the launched session's parent is the thread that launched it")
        let reportsA = model.threads.first { $0.id == a }?.items.filter { $0.kind == .user && Dispatch.isReport($0.text) }.count ?? 0
        let reportsB = model.threads.first { $0.id == b }?.items.filter { $0.kind == .user && Dispatch.isReport($0.text) }.count ?? 0
        check(reportsA == 1 && reportsB == 0, "its report came back to that thread only (\(reportsA), \(reportsB))")
        check(CalendarChat.lines(of: .recent, in: memory()).count == recent.count, "a report turn adds no extra handoff of its own")

        // 5. Replying inside a thread continues it.
        model.send("and make it 3–6 instead", in: a!)
        await idle()
        check(model.threads.first { $0.id == a }?.items.filter { $0.kind == .user }.count ?? 0 >= 3 && model.calendarThreads.count == 2,
              "a follow-up in the thread continues it (no new thread)")

        // 6. Phone: "cal …" starts its own thread; a swipe-reply continues it; plain texts still go to the Inbox.
        model.settings.messaging.allowRemoteChat = true
        model.settings.messaging.captureTexts = true
        let remoteBefore = model.remoteThreadId
        let ack = model.handleChat("cal: what's on friday", from: .photon) ?? ""
        let phone = model.calendarThreads.first
        check(ack.hasPrefix("🗓 New calendar thread") && phone?.title == "what's on friday" && model.calendarThreads.count == 3,
              "a \"cal:\" text starts a new calendar thread (\(ack))")
        check(model.remoteThreadId == remoteBefore, "…without taking over where plain texts go")
        await idle()
        if let p = phone {
            _ = model.replyInThread(p.id, message: "and saturday?", from: .photon)
            await idle()
            check(model.threads.first { $0.id == p.id }?.items.filter { $0.kind == .user }.count == 2 && model.calendarThreads.count == 3,
                  "a swipe-reply to its text continues that thread")
        }
        let plain = model.handleChat("dentist tmrw at 4", from: .photon)
        await idle()
        check(plain == "📥 Got it, on it…" && model.captures.count == capturesBefore + 1 && model.calendarThreads.count == 3,
              "a plain text still goes to the Automate Inbox")

        // 7. Past ~1,500 words, older handoffs fold into the summary (stand-in haiku), the newest stay.
        var big = memory()
        let filler = Array(repeating: "detail", count: 80).joined(separator: " ")
        for i in 0..<25 { big = CalendarChat.appendingHandoff("old entry \(i) " + filler, title: "Old \(i)", to: big) }
        model.store.saveCalendarMemory(big)
        model.foldCalendarMemoryIfNeeded()
        await idle()
        let folded = memory()
        check(CalendarChat.words(folded) <= CalendarChat.wordLimit, "folded under the limit (\(CalendarChat.words(folded)) words)")
        check(CalendarChat.lines(of: .earlier, in: folded).contains { $0.contains("stand-in summary") }
              && CalendarChat.lines(of: .recent, in: folded).last?.contains("Old 24") == true
              && CalendarChat.lines(of: .standing, in: folded).contains { $0.contains("midnight") },
              "old entries became the summary; the newest and the standing preferences stay")
    }
}
#endif
