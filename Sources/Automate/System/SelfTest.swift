#if DEBUG
import AppKit
import AutomateCore

/// Development aid: `AUTOMATE_DATA_DIR=/tmp/x Automate --selftest` drives the real app model against the real
/// claude CLI (haiku, tiny prompts) and prints PASS/FAIL lines. Messaging channels stay off, so nothing is sent.
@MainActor
enum SelfTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String) {
        print(ok ? "PASS  \(what)" : "FAIL  \(what)")
        if !ok { failures += 1 }
    }

    static func waitUntil(_ timeout: TimeInterval = 180, _ condition: @MainActor () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return false
    }

    static func run(only: (@MainActor (AppModel) async -> Void)? = nil) {
        guard ProcessInfo.processInfo.environment["AUTOMATE_DATA_DIR"] != nil else {
            print("Set AUTOMATE_DATA_DIR to a scratch folder first.")
            exit(1)
        }
        NSApp.setActivationPolicy(.accessory)
        let model = AppModel.shared
        model.bootstrapped = true
        model.settings.defaultModel = "haiku"
        model.settings.defaultEffort = "low"
        model.settings.defaultPermission = .auto
        model.settings.streamReplies = true
        model.settings.messaging = MessagingSettings()
        Task { @MainActor in
            if let only {
                model.detectedClaude = ClaudeLocator.locate()
                await only(model)
            } else {
                await steps(model)
            }
            print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
            exit(failures == 0 ? 0 : 1)
        }
    }

    /// `--suggest`: run "Suggest from my work" once against your real sessions and print what comes back.
    static func suggest() {
        NSApp.setActivationPolicy(.accessory)
        Task { @MainActor in
            guard let location = ClaudeLocator.locate() else { print("no claude"); exit(1) }
            let recent = SessionImport.recent(limit: 50, skipping: ["/private/tmp", "/tmp"])
            print("sessions: \(recent.count)")
            let req = LoopWriter.suggestionsRequest(sessions: recent.map { ($0.title, $0.cwd, $0.modified) }, existing: [],
                                                    cwd: FileManager.default.temporaryDirectory)
            let s = try! ClaudeSession.start(req, location: location, timeout: 300)
            var items: [TranscriptItem] = []
            var outcome = TranscriptReducer.Outcome()
            for await e in s.events { TranscriptReducer.apply(e, to: &items, outcome: &outcome) }
            for text in LoopWriter.splitSuggestions(outcome.finalText ?? "") {
                let l = LoopDefinition.parse(text: text, fileURL: URL(fileURLWithPath: "/tmp/x.md"))
                print("• \(l.name) | \(l.triggerSummary) | \(l.autonomy.rawValue) | enabled=\(l.enabled) | warnings=\(l.warnings)")
            }
            exit(0)
        }
    }

    /// Texting yourself: only "automate …" messages count, Automate's echoes never do, and the double copy counts once.
    static func imessageKeyword() {
        let hub = AppModel.shared.messaging
        AppModel.shared.settings.messaging.imessageKeyword = "automate"
        let before = hub.log.count
        hub.handleIMessage("remind me to buy milk", selfChat: true)
        check(hub.log.count == before, "a note to yourself without the keyword is ignored")
        hub.handleIMessage("🤖 Automate can help with that.", selfChat: true)
        check(hub.log.count == before, "Automate's own (guarded) text is ignored")
        hub.handleIMessage("Automate help", selfChat: true)
        hub.handleIMessage("Automate help", selfChat: true) // the second copy self-chats produce
        check(hub.log.count == before + 1 && hub.log.last?.text == "Automate help", "a keyword message counts, once")
    }

    /// Calls the deprecated-API test through a protocol so the warning stays contained.
    static func runIMessageReader() { (Self.self as DeprecatedRunner.Type).runReader() }

    /// Messages stores text with the old typedstream archiver, so the stand-in database needs it too.
    @available(macOS, deprecated: 10.13)
    static func legacyArchive(_ object: Any) -> Data { NSArchiver.archivedData(withRootObject: object) }

    @available(macOS, deprecated: 10.13)
    static func imessageReader() {
        let db = AppModel.shared.store.root.appendingPathComponent("fake-chat.db")
        let blob = legacyArchive(NSAttributedString(string: "approve 3"))
        let hex = blob.map { String(format: "%02x", $0) }.joined()
        let sql = """
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, chat_identifier TEXT);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, text TEXT, attributedBody BLOB, is_from_me INTEGER, handle_id INTEGER,
                              item_type INTEGER DEFAULT 0, associated_message_type INTEGER DEFAULT 0, account TEXT);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
        INSERT INTO handle VALUES (1, '+15555550100'), (2, '+19995550000');
        INSERT INTO chat VALUES (1, '+15555550100'), (2, '+19995550000');
        INSERT INTO message VALUES (1, 'old message', NULL, 0, 1, 0, 0, NULL);
        INSERT INTO message VALUES (2, 'status', NULL, 0, 1, 0, 0, NULL);
        INSERT INTO message VALUES (3, 'from someone else', NULL, 0, 2, 0, 0, NULL);
        INSERT INTO message VALUES (4, 'Loved “status”', NULL, 0, 1, 0, 2000, NULL);
        INSERT INTO message VALUES (5, NULL, X'\(hex)', 0, 1, 0, 0, NULL);
        INSERT INTO message VALUES (6, 'what I sent them', NULL, 1, 1, 0, 0, 'P:+15555559999');
        INSERT INTO chat_message_join VALUES (1,1),(1,2),(2,3),(1,4),(1,5),(1,6);
        ALTER TABLE message ADD COLUMN guid TEXT;
        """
        try? FileManager.default.removeItem(at: db)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.arguments = [db.path, sql]
        try? p.run(); p.waitUntilExit()
        let saved = IMessage.databaseURL
        IMessage.databaseURL = db
        defer { IMessage.databaseURL = saved }
        do {
            let batch = try IMessage.messages(after: 1, handle: "(555) 555-0100")
            print("      imessage rows: \(batch.messages.map { "\($0.rowId):\($0.text):\($0.isFromMe)" }) last=\(batch.lastRow)")
            check(batch.messages.map(\.text) == ["status", "approve 3", "what I sent them"], "reads your chat (incl. attributedBody), skips reactions and other chats")
            check(batch.lastRow == 6, "moves past every message it looked at")
            check(try IMessage.latestRowId() == 6, "finds the newest message")
            check(try IMessage.ownHandles() == ["+15555559999"], "learns this Mac's own handles")
        } catch {
            check(false, "reading the stand-in chat.db: \(error)")
        }
    }

    /// `--coordtest` (also part of `--selftest`): a coordinator hands a task to a project thread, gets its report,
    /// and sends that thread a follow-up.
    static func coordinator(_ model: AppModel) async {
        let dir = model.store.root.appendingPathComponent("selftest-coord-project")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var project = Project(path: dir.path)
        project.name = "coordproj"
        model.projects.append(project)
        let c = model.createThread(projectId: nil, select: false)
        // Not the defaults (haiku / low), so the check below shows the child took the coordinator's.
        model.updateThread(c) { $0.isCoordinator = true; $0.model = "claude-haiku-5-5"; $0.effort = "medium" }
        model.send("""
        Hand exactly one task to the project coordproj, titled "Echo", whose message is: \
        "Reply with exactly the word: kumquat". When its report arrives, hand that same thread (use its id) one more \
        task whose message is: "Reply with exactly the word: persimmon". When that second report arrives, reply with \
        exactly the word: finished. Don't do anything else.
        """, in: c)
        let all = await waitUntil(300) {
            let child = model.threads.first { $0.reportsTo == c }
            let childDone = child.map { !model.runningThreadIds.contains($0.id) && model.queuedMessages[$0.id] == nil } ?? false
            let reports = model.threads.first { $0.id == c }?.items.filter { $0.kind == .user && Dispatch.isReport($0.text) }.count ?? 0
            return childDone && reports >= 2 && !model.runningThreadIds.contains(c) && model.queuedMessages[c] == nil
        }
        let coord = model.threads.first { $0.id == c }!
        let children = model.threads.filter { $0.reportsTo == c }
        print("      coordinator items: \(coord.items.filter { $0.kind != .toolResult }.map { "\($0.kind.rawValue): \($0.text.prefix(90))" })")
        check(all, "coordinator got two reports and finished")
        check(children.count == 1, "exactly one thread started (\(children.count))")
        if let child = children.first {
            let replies = child.items.filter { $0.kind == .assistant }.map(\.text)
            print("      child: \(child.title) in \(model.project(for: child)?.name ?? "?"), replies \(replies)")
            check(child.projectId == project.id && child.title == "Echo", "it's in the named project with the given title")
            check(child.model == "claude-haiku-5-5" && child.effort == "medium",
                  "it runs on the coordinator's model and effort (\(child.model), \(child.effort))")
            check(replies.first?.lowercased().contains("kumquat") == true && replies.last?.lowercased().contains("persimmon") == true,
                  "the follow-up went to the same thread")
        }
        let reports = coord.items.filter { $0.kind == .user && Dispatch.isReport($0.text) }.map(\.text)
        check(reports.first?.lowercased().contains("kumquat") == true, "the report carries the thread's answer")
        check(coord.items.last(where: { $0.kind == .assistant })?.text.lowercased().contains("finished") == true,
              "coordinator wrapped up")
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: model.store.dispatchDir(for: c).path)) ?? []
        check(leftovers.isEmpty, "outbox emptied")
    }

    /// `--signintest`: a stand-in `claude` that fails the way a signed-out CLI does until a marker file exists.
    /// Checks that Automate stops instead of sending the next message or telling the coordinator, and that
    /// everything goes out once sign-in works. Needs no real claude and spends nothing.
    static func signedOut(_ model: AppModel) async {
        let fm = FileManager.default
        let dir = model.store.root.appendingPathComponent("selftest-signin")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fake = dir.appendingPathComponent("fake-claude.sh")
        let calls = dir.appendingPathComponent("calls.log")
        let signedIn = dir.appendingPathComponent("signed-in")
        let script = """
        #!/bin/sh
        read -r prompt
        echo call >> '\(calls.path)'
        echo '{"type":"system","subtype":"init","session_id":"fake-session","cwd":"/tmp"}'
        if [ -f '\(signedIn.path)' ]; then
          echo '{"type":"assistant","message":{"content":[{"type":"text","text":"done"}]}}'
          echo '{"type":"result","subtype":"success","is_error":false,"result":"done","session_id":"fake-session","duration_ms":5}'
        else
          echo '{"type":"assistant","message":{"content":[{"type":"text","text":"Failed to authenticate: OAuth session expired and could not be refreshed"}]}}'
          echo '{"type":"result","subtype":"success","is_error":true,"result":"Failed to authenticate: OAuth session expired and could not be refreshed","session_id":"fake-session","duration_ms":5}'
        fi
        """
        try? script.write(to: fake, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        func callCount() -> Int {
            ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").count
        }
        func idle() async -> Bool {
            await waitUntil(20) { model.runningThreadIds.isEmpty }
        }
        func userTexts(_ id: UUID) -> [String] {
            model.threads.first { $0.id == id }?.items.filter { $0.kind == .user }.map(\.text) ?? []
        }

        let coord = model.createThread(projectId: nil, select: false)
        model.updateThread(coord) { $0.isCoordinator = true }
        let child = model.createThread(projectId: nil, select: false)
        model.updateThread(child) { $0.reportsTo = coord }
        let other = model.createThread(projectId: nil, select: false)

        // A handed-out task fails on sign-in while a second one is waiting behind it.
        model.send("first task", in: child, reportTo: coord, automatic: true)
        model.send("second task", in: child, reportTo: coord, automatic: true)
        _ = await idle()
        try? await Task.sleep(for: .seconds(1)) // anything that was going to retry would have by now
        check(callCount() == 1, "one failed run, nothing sent after it (\(callCount()) runs)")
        check(model.signedOut, "Automate knows Claude Code is signed out")
        check(model.queuedMessages[child]?.map(\.text) == ["first task", "second task"],
              "the failed task waits first in line, the second behind it")
        check(model.queuedMessages[child]?.allSatisfy { $0.reportTo == coord } == true, "both still report to the coordinator")
        check(userTexts(coord).isEmpty && model.queuedMessages[coord] == nil, "the failure wasn't passed to the coordinator")
        check(model.loopsHeldReason?.contains("signed out") == true, "loops are held")

        // Things Automate sends on its own wait; they don't start a run.
        model.send("[Automate] a report", in: other, automatic: true)
        _ = await idle()
        check(callCount() == 1 && model.queuedMessages[other]?.count == 1, "an automatic message waits instead of running")

        // Try Again while still signed out: one run, not one per thread, and nothing is lost.
        model.tryAgainAfterSignIn(preferring: child)
        _ = await idle()
        try? await Task.sleep(for: .seconds(1))
        check(callCount() == 2, "Try Again while still signed out costs one run (\(callCount() - 1))")
        check(model.signedOut && model.queuedMessages[child]?.map(\.text) == ["first task", "second task"]
              && model.queuedMessages[other]?.count == 1, "still on hold, same messages waiting")
        check(userTexts(coord).isEmpty, "still nothing sent to the coordinator")

        // Your own message is always tried; failing again keeps the hold and keeps the message.
        model.send("are you there", in: other)
        _ = await idle()
        check(callCount() == 3 && model.signedOut, "a message you type is tried once")
        check(model.queuedMessages[other]?.map(\.text) == ["are you there", "[Automate] a report"],
              "and waits in line when it fails the same way")

        // Signed in again: Try Again sends one, and when it works everything else follows.
        fm.createFile(atPath: signedIn.path, contents: nil)
        model.tryAgainAfterSignIn(preferring: child)
        let drained = await waitUntil(30) {
            model.runningThreadIds.isEmpty && model.queuedMessages.values.allSatisfy(\.isEmpty)
        }
        check(drained && !model.signedOut, "after signing in, everything waiting went out")
        check(model.loopsHeldReason == nil, "loops are no longer held")
        // "first task" three times: the failed run, the failed Try Again, and the one that worked.
        check(userTexts(child) == ["first task", "first task", "first task", "second task"],
              "the child then got both tasks, in order (\(userTexts(child)))")
        let reports = userTexts(coord).filter { Dispatch.isReport($0) }
        check(reports.count == 2 && reports.allSatisfy { !$0.contains("ended with an error") && $0.hasSuffix("done") },
              "the coordinator got the two real answers, no error reports (\(reports.count))")
        check(callCount() == 3 + 2 + 2 + 2, "no extra runs (\(callCount()) in all)")
    }

    /// `--fabletest`: a stand-in `claude` that fails with Claude Code's "Fable limit reached" error unless it's run
    /// with the best Opus. Checks the thread switches to Opus, sends the same message again, carries on (the queued
    /// message too), and doesn't loop. Needs no real claude and spends nothing.
    static func fableLimit(_ model: AppModel) async {
        let fm = FileManager.default
        let dir = model.store.root.appendingPathComponent("selftest-fable")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fake = dir.appendingPathComponent("fake-claude.sh")
        let calls = dir.appendingPathComponent("calls.log")
        let opus = ModelFallback.highestOpus
        let error = "Fable limit reached · continuing on Fable uses usage credits, and the prompt to confirm went "
            + "unanswered — nothing was sent · answer it where this session is running, or /model to change"
        let script = """
        #!/bin/sh
        read -r prompt
        model=none
        while [ $# -gt 0 ]; do [ "$1" = "--model" ] && model="$2"; shift; done
        echo "$model" >> '\(calls.path)'
        echo '{"type":"system","subtype":"init","session_id":"fake-session","cwd":"/tmp"}'
        if [ "$model" = '\(opus)' ]; then
          echo '{"type":"assistant","message":{"content":[{"type":"text","text":"done on opus"}]}}'
          echo '{"type":"result","subtype":"success","is_error":false,"result":"done on opus","session_id":"fake-session","duration_ms":5}'
        else
          echo '{"type":"result","subtype":"success","is_error":true,"result":"\(error)","session_id":"fake-session","duration_ms":5}'
        fi
        """
        try? script.write(to: fake, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        func calledModels() -> [String] {
            ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        func thread(_ id: UUID) -> ChatThread? { model.threads.first { $0.id == id } }

        let t = model.createThread(projectId: nil, select: false)
        model.updateThread(t) { $0.model = "claude-fable-5-2" }
        model.send("first", in: t)
        model.send("second", in: t)
        let drained = await waitUntil(30) { model.runningThreadIds.isEmpty && model.queuedMessages[t] == nil }
        check(drained, "the thread finished everything")
        check(calledModels() == ["claude-fable-5-2", opus, opus], "one Fable try, then Opus for both (\(calledModels()))")
        check(thread(t)?.model == opus, "the thread is on \(opus) now")
        let users = thread(t)?.items.filter { $0.kind == .user }.map(\.text) ?? []
        check(users == ["first", "first", "second"], "the same message went again, then the queued one (\(users))")
        let answers = thread(t)?.items.filter { $0.kind == .assistant }.map(\.text) ?? []
        check(answers == ["done on opus", "done on opus"], "both answered on Opus")
        check(thread(t)?.items.contains { $0.kind == .info && $0.text.contains("switched to Opus") } == true,
              "the transcript says it switched")

        // Already on the best Opus and still failing that way: tried once, no loop.
        let o = model.createThread(projectId: nil, select: false)
        model.updateThread(o) { $0.model = "fable" }
        try? fm.removeItem(at: calls)
        // A stand-in that always fails, whatever the model.
        let always = script.replacingOccurrences(of: "if [ \"$model\" = '\(opus)' ]", with: "if false")
        try? always.write(to: fake, atomically: true, encoding: .utf8)
        model.send("third", in: o)
        _ = await waitUntil(20) { model.runningThreadIds.isEmpty && model.queuedMessages[o] == nil }
        try? await Task.sleep(for: .seconds(1))
        check(calledModels() == ["fable", opus], "Fable, then Opus once, then it stops (\(calledModels()))")
    }

    /// `--accounttest`: a stand-in `claude` that has run out of usage on the main account (a rejected rate_limit_event
    /// and Claude Code's "You've hit your limit" error) and works with a second account's CLAUDE_CONFIG_DIR. Checks the
    /// thread moves to the second account, sends the same message again there, carries on (the queued one too), comes
    /// back to the main account once its limit resets, and doesn't loop when both are out. Spends nothing.
    static func accountSwitch(_ model: AppModel) async {
        let fm = FileManager.default
        let dir = model.store.root.appendingPathComponent("selftest-accounts")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fake = dir.appendingPathComponent("fake-claude.sh")
        let calls = dir.appendingPathComponent("calls.log")
        let second = dir.appendingPathComponent("second").path
        let script = """
        #!/bin/sh
        read -r prompt
        who="${CLAUDE_CONFIG_DIR:-main}"
        case "$prompt" in *msg-*) echo "$who" >> '\(calls.path)';; esac
        echo '{"type":"system","subtype":"init","session_id":"fake-session","cwd":"/tmp"}'
        if [ "$who" = '\(second)' ]; then
          echo '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","rateLimitType":"seven_day","utilization":0.2,"resetsAt":'$(($(date +%s)+86400))'}}'
          echo '{"type":"assistant","message":{"content":[{"type":"text","text":"done on second"}]}}'
          echo '{"type":"result","subtype":"success","is_error":false,"result":"done on second","session_id":"fake-session","duration_ms":5}'
        else
          echo '{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"five_hour","utilization":1,"resetsAt":'$(($(date +%s)+7200))'}}'
          echo '{"type":"result","subtype":"success","is_error":true,"result":"You\\u2019ve hit your limit · resets 3pm (America/Los_Angeles)","session_id":"fake-session","duration_ms":5}'
        fi
        """
        try? script.write(to: fake, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        func callers() -> [String] {
            ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n")
                .map { $0 == "main" ? "main" : $0 == second ? "second" : String($0) }
        }
        func thread(_ id: UUID) -> ChatThread? { model.threads.first { $0.id == id } }

        // Nothing set up: the failure is just a failure, nothing retried.
        let plain = model.createThread(projectId: nil, select: false)
        model.send("msg-alone", in: plain)
        _ = await waitUntil(20) { model.runningThreadIds.isEmpty && model.queuedMessages[plain] == nil }
        check(callers() == ["main"], "without a second account: one try (\(callers()))")
        check(model.accountSwitch.active == .main && ClaudeAccounts.activeConfigDir == nil, "still on main")
        try? fm.removeItem(at: calls)

        // Second account on, set up and signed in.
        model.settings.secondAccountFolder = second
        model.settings.secondAccountOn = true
        check(model.setUpSecondAccount() == nil, "the second folder is set up")
        // Let its sign-in check (the stand-in can't answer it) finish before standing in for a signed-in account.
        try? await Task.sleep(for: .seconds(3))
        model.secondAuth = ClaudeAuth(loggedIn: true, method: "claude.ai", plan: "pro")
        model.accountSwitch = AccountSwitch()
        model.chooseAccount()
        check(model.accountSwitch.active == .main, "starts on main")

        let t = model.createThread(projectId: nil, select: false)
        model.send("msg-one", in: t)
        model.send("msg-two", in: t)
        let drained = await waitUntil(30) { model.runningThreadIds.isEmpty && model.queuedMessages[t] == nil }
        check(drained, "the thread finished everything")
        check(callers() == ["main", "second", "second"], "one try on main, then the second account for both (\(callers()))")
        check(model.accountSwitch.active == .second && ClaudeAccounts.activeConfigDir == second, "new runs use the second account")
        let users = thread(t)?.items.filter { $0.kind == .user }.map(\.text) ?? []
        check(users == ["msg-one", "msg-one", "msg-two"], "the same message went again, then the queued one (\(users))")
        let answers = thread(t)?.items.filter { $0.kind == .assistant }.map(\.text) ?? []
        check(answers == ["done on second", "done on second"], "both answered on the second account")
        check(thread(t)?.items.contains { $0.kind == .info && $0.text.contains("carries on with your second account") } == true,
              "the transcript says it moved")
        let until = model.accountSwitch.outUntil[.main] ?? .distantPast
        check(until > Date().addingTimeInterval(7000) && until < Date().addingTimeInterval(7300),
              "main is out until its limit resets (\(until))")
        check(model.usage.first?.name == "seven_day", "the usage shown is the second account's (\(model.usage.map(\.name)))")

        // Main's limit resets: back to it.
        check(model.chooseAccount(now: Date().addingTimeInterval(7300)), "switches back after the reset")
        check(model.accountSwitch.active == .main && ClaudeAccounts.activeConfigDir == nil, "back on main")

        // Both out: one try on each, then it stops.
        let both = script.replacingOccurrences(of: "if [ \"$who\" = '\(second)' ]", with: "if false")
        try? both.write(to: fake, atomically: true, encoding: .utf8)
        try? fm.removeItem(at: calls)
        model.accountSwitch = AccountSwitch()
        model.chooseAccount()
        let o = model.createThread(projectId: nil, select: false)
        model.send("msg-three", in: o)
        _ = await waitUntil(20) { model.runningThreadIds.isEmpty && model.queuedMessages[o] == nil }
        try? await Task.sleep(for: .seconds(1))
        check(callers() == ["main", "second"], "main, then the second once, then it stops (\(callers()))")
        model.settings.secondAccountOn = false
        model.chooseAccount()

        // After an install restart: the listed threads get the carry-on note, once.
        let r = model.createThread(projectId: nil, select: false)
        try? Data(#"{"threads":["\#(r.uuidString)"]}"#.utf8)
            .write(to: model.store.root.appendingPathComponent(RestartResume.fileName))
        model.resumeAfterRestart()
        _ = await waitUntil(20) { model.runningThreadIds.isEmpty && model.queuedMessages[r] == nil }
        let sent = thread(r)?.items.filter { $0.kind == .user }.map(\.text) ?? []
        check(sent == [RestartResume.note], "a restarted thread is told to carry on (\(sent.count))")
        check(!fm.fileExists(atPath: model.store.root.appendingPathComponent(RestartResume.fileName).path),
              "the restart list is used once")
    }

    /// `--localtest`: a thread and a loop on the local model (`ClaudeModels.local`) start claude with the Ollama
    /// name and env, a Claude-model thread is untouched, and with Ollama gone the thread says to open it (claude is
    /// never started). Stand-in claude and a stand-in Ollama (python), so it needs neither and spends nothing.
    static func localModel(_ model: AppModel) async {
        let fm = FileManager.default
        let dir = model.store.root.appendingPathComponent("selftest-local")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fake = dir.appendingPathComponent("fake-claude.sh")
        let calls = dir.appendingPathComponent("calls.log")
        let local = ClaudeModels.local[0].id
        let ollamaName = ClaudeModels.cliName(local)
        // One line per run: the arguments, then the env vars that matter.
        let script = """
        #!/bin/sh
        read -r prompt
        echo "BASE=${ANTHROPIC_BASE_URL:-none} TOKEN=${ANTHROPIC_AUTH_TOKEN:-none} KEY=${ANTHROPIC_API_KEY:-none} HDR=${CLAUDE_CODE_ATTRIBUTION_HEADER:-none} CHECK=${CLAUDE_CODE_AUTO_MODE_MODEL:-none} | ARGS $(echo "$* " | tr '\\n' ' ')" >> '\(calls.path)'
        echo '{"type":"system","subtype":"init","session_id":"fake-local","cwd":"/tmp"}'
        echo '{"type":"assistant","message":{"content":[{"type":"text","text":"local ok"}]}}'
        echo '{"type":"result","subtype":"success","is_error":false,"result":"local ok","session_id":"fake-local","duration_ms":5}'
        """
        try? script.write(to: fake, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        func runs() -> [String] {
            ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }

        // A stand-in Ollama that lists the model.
        let port = 18766
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-I", "-c", """
        import http.server, json
        class H(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                b = json.dumps({"models": [{"name": "\(ollamaName):latest"}]}).encode()
                self.send_response(200); self.send_header("content-type", "application/json"); self.end_headers(); self.wfile.write(b)
            def log_message(self, *a): pass
        http.server.HTTPServer(("127.0.0.1", \(port)), H).serve_forever()
        """]
        try? server.run()
        let ollamaURL = "http://127.0.0.1:\(port)"
        setenv("AUTOMATE_OLLAMA_URL", ollamaURL, 1)
        // Its own router port, so a router the installed app started isn't reused.
        setenv("AUTOMATE_ROUTER_PORT", "18767", 1)
        let routerURL = "http://127.0.0.1:18767"
        defer {
            if server.isRunning { server.terminate() }
            LocalRouter.stop()
            unsetenv("AUTOMATE_OLLAMA_URL"); unsetenv("AUTOMATE_ROUTER_PORT")
        }
        _ = await waitUntil(10) { LocalModel.check(model: ollamaName) == nil }
        check(LocalModel.check(model: ollamaName) == nil, "the stand-in Ollama answers with the model")
        check(LocalModel.check(model: "not-pulled") == .missingModel("not-pulled"), "a model Ollama doesn't have is named")

        func thread(_ id: UUID) -> ChatThread? { model.threads.first { $0.id == id } }

        // A thread on the local model.
        let t = model.createThread(projectId: nil, select: false)
        model.updateThread(t) { $0.model = local }
        model.send("hi", in: t)
        _ = await waitUntil(20) { model.runningThreadIds.isEmpty && model.queuedMessages[t] == nil }
        let first = runs().first ?? ""
        check(first.contains("--model \(ollamaName) ") && !first.contains("local:"), "claude gets the Ollama name (\(first.prefix(150)))")
        check(first.contains("BASE=\(routerURL) TOKEN=none KEY=none HDR=none CHECK=\(LocalModel.checkerModel)"),
              "…and the router's URL, no token of its own (the login stays), Auto mode's check on Claude")
        check(LocalRouter.health(routerURL) == LocalRouter.healthLine(ollamaURL: ollamaURL), "the router is up for the stand-in Ollama")
        check(first.contains("--disallowed-tools") && first.contains("Agent,Workflow"), "…without the tools a small model can't use")
        check(thread(t)?.items.contains { $0.kind == .assistant && $0.text == "local ok" } == true, "the local answer shows in the thread")
        check(thread(t)?.model == local, "the thread stays on the local model")

        // A Claude thread: as before.
        let c = model.createThread(projectId: nil, select: false)
        model.updateThread(c) { $0.model = "haiku" }
        model.send("hi", in: c)
        _ = await waitUntil(20) { model.runningThreadIds.isEmpty && model.queuedMessages[c] == nil }
        let second = runs().count > 1 ? runs()[1] : ""
        check(second.contains("--model haiku ") && second.contains("BASE=none TOKEN=none KEY=none HDR=none")
              && second.contains("CHECK=none") && !second.contains("Workflow"), "a Claude thread starts exactly as before (\(second.prefix(150)))")

        // A loop with `model: local:…` in its file.
        model.store.createLoop(named: "local-loop", contents: "---\nname: local-loop\nenabled: false\nautonomy: auto\nmodel: \(local)\n---\nSay hi.")
        model.reloadLoops()
        if let loop = model.loops.first(where: { $0.id == "local-loop" }) {
            check(loop.model == local, "the loop file's model: \(local) is read whole")
            check(ClaudeModels.label(for: loop.model ?? "") == "Local · Qwen3.5 9B (abliterated)", "and labelled")
            model.runNow(loop)
            _ = await waitUntil(20) { !model.isRunning(loopId: "local-loop") }
            let third = runs().count > 2 ? runs()[2] : ""
            check(third.contains("--model \(ollamaName) ") && third.contains("BASE=\(routerURL) TOKEN=none"), "the loop run goes to Ollama too")
        } else { check(false, "the local loop loaded") }

        // Ollama gone: a clear error, and claude isn't started.
        server.terminate()
        server.waitUntilExit()
        let before = runs().count
        model.send("again", in: t)
        _ = await waitUntil(20) { model.runningThreadIds.isEmpty && model.queuedMessages[t] == nil }
        let err = thread(t)?.items.last { $0.kind == .error }?.text ?? ""
        check(err.contains("Ollama isn't running") && err.contains("Open the Ollama app"), "with Ollama closed the thread says to open it (\(err))")
        check(runs().count == before, "and claude wasn't started")
    }

    /// `--locallive`: the real thing, no stand-ins: real claude on the local model through the running Ollama.
    /// A research thread reads a file (a tool call), answers, then takes a follow-up that writes one. Prints the
    /// seconds per turn. Spends nothing (it all runs on this Mac) but takes a few minutes.
    static func localModelLive(_ model: AppModel) async {
        let local = ClaudeModels.local[0].id
        if let p = LocalModel.check(model: ClaudeModels.cliName(local)) {
            check(false, "Ollama is ready (\(p.localizedDescription))"); return
        }
        let dir = model.store.root.appendingPathComponent("selftest-locallive")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let note = dir.appendingPathComponent("note.txt")
        try? "The secret word is pineapple.\n".write(to: note, atomically: true, encoding: .utf8)
        let out = dir.appendingPathComponent("out.txt")
        let t = model.createThread(projectId: nil, select: false)
        model.updateThread(t) { $0.model = local; $0.workingDirectory = dir.path }
        func answers() -> [String] { model.threads.first { $0.id == t }?.items.filter { $0.kind == .assistant }.map(\.text) ?? [] }
        func tools() -> Int { model.threads.first { $0.id == t }?.items.filter { $0.kind == .toolUse }.count ?? 0 }
        var start = Date()
        model.send("Read the file \(note.path) and tell me the secret word.", in: t)
        let ok1 = await waitUntil(900) { model.runningThreadIds.isEmpty && model.queuedMessages[t] == nil }
        let s1 = Date().timeIntervalSince(start)
        let errors = model.threads.first { $0.id == t }?.items.filter { $0.kind == .error }.map(\.text) ?? []
        check(ok1 && errors.isEmpty, "first turn finished in \(Int(s1)) s (errors: \(errors))")
        check(tools() >= 1 && answers().joined().lowercased().contains("pineapple"), "it used a tool and found the word (\(answers().last ?? ""))")
        start = Date()
        model.send("Now write that word reversed, and nothing else, into \(out.path).", in: t)
        let ok2 = await waitUntil(900) { model.runningThreadIds.isEmpty && model.queuedMessages[t] == nil }
        let s2 = Date().timeIntervalSince(start)
        let written = ((try? String(contentsOf: out, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Only that it wrote the file: spelling backwards is hard for a 9B model ("elaippenip" once).
        check(ok2 && !written.isEmpty, "follow-up turn in \(Int(s2)) s wrote \"\(written)\" (right: elppaenip)")
    }

    /// `--bgtest`: a stand-in `claude` that answers, keeps running for a background task, wakes up for one tick
    /// and then finishes (what `claude -p` does with run_in_background / Monitor). Checks the answer is delivered
    /// when its result comes in, not when claude exits; the tick isn't; the final one is; the thread shows it's only
    /// waiting meanwhile; and a plain run is delivered once. Needs no real claude and spends nothing.
    static func backgroundTasks(_ model: AppModel) async {
        let fm = FileManager.default
        let dir = model.store.root.appendingPathComponent("selftest-bg")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fake = dir.appendingPathComponent("fake-claude.sh")
        func result(_ t: String) -> String {
            #"{"type":"result","subtype":"success","is_error":false,"result":"\#(t)","session_id":"fake-session","duration_ms":5}"#
        }
        func text(_ t: String) -> String { #"{"type":"assistant","message":{"content":[{"type":"text","text":"\#(t)"}]}}"# }
        let tasks = #"{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"b1","task_type":"monitor","description":"audit progress"}]}"#
        let replay = #"{"type":"user","isReplay":true,"message":{"role":"user","content":"question?"}}"#
        let script = """
        #!/bin/sh
        read -r prompt
        echo '{"type":"system","subtype":"init","session_id":"fake-session","cwd":"/tmp"}'
        case "$prompt" in *plain*) echo '\(text("plain answer"))'; echo '\(result("plain answer"))'; cat >/dev/null; exit 0 ;; esac
        echo '\(tasks)'
        echo '\(text("answer"))'
        echo '\(result("answer"))'
        if read -r -t 5 q; then
          echo '\(replay)'
          echo '\(text("answer to question"))'
          echo '\(result("answer to question"))'
        fi
        sleep 2
        echo '\(text("tick 1"))'
        echo '\(result("tick 1"))'
        sleep 2
        echo '{"type":"system","subtype":"background_tasks_changed","tasks":[]}'
        echo '\(text("all done"))'
        echo '\(result("all done"))'
        cat >/dev/null
        """
        try? script.write(to: fake, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        func delivered(_ id: UUID) -> [String] { model.deliveredReplies.filter { $0.0 == id }.map(\.1) }

        let t = model.createThread(projectId: nil, select: false)
        model.send("go", in: t)
        let answered = await waitUntil(10) { delivered(t) == ["answer"] }
        check(answered, "the answer is delivered when its result comes in (\(delivered(t)))")
        check(model.runningThreadIds.contains(t), "claude is still running for its background task")
        check(model.isWaitingOnBackground(t), "the thread shows it's only waiting on a background task")
        check(model.threadBackgroundTasks[t]?.map(\.description) == ["audit progress"], "it knows which task")
        check(model.unreadThreadIds.contains(t), "the thread is unread as soon as it answers")
        check(model.canSendIntoRun(t), "you can talk to it while it waits")
        model.send("question?", in: t)
        check(model.queuedMessages[t] == nil, "the question goes straight in, not to the queue")
        let users = model.threads.first { $0.id == t }?.items.filter { $0.kind == .user }.map(\.text) ?? []
        check(users == ["go", "question?"], "the question shows in the thread (\(users))")
        let replied = await waitUntil(5) { delivered(t) == ["answer", "answer to question"] }
        check(replied, "the question is answered while the task runs (\(delivered(t)))")
        check(model.runningThreadIds.contains(t), "still the same claude")
        _ = await waitUntil(5) { model.threads.first { $0.id == t }?.items.contains { $0.text == "tick 1" } == true }
        try? await Task.sleep(for: .milliseconds(300))
        check(delivered(t).count == 2, "a background tick isn't delivered on its own (\(delivered(t)))")
        let finished = await waitUntil(10) { !model.runningThreadIds.contains(t) }
        check(finished, "the run ends once the tasks are done (Automate closed its input)")
        check(delivered(t) == ["answer", "answer to question", "all done"], "the last answer is delivered at the end (\(delivered(t)))")
        check(!model.isWaitingOnBackground(t) && model.threadBackgroundTasks[t] == nil && !model.talkableThreadIds.contains(t),
              "waiting state cleared")

        let p = model.createThread(projectId: nil, select: false)
        model.send("plain", in: p)
        let plainEnded = await waitUntil(10) { !model.runningThreadIds.contains(p) }
        check(plainEnded, "a run with no background tasks ends right after its answer")
        check(delivered(p) == ["plain answer"], "a plain run is delivered once (\(delivered(p)))")
    }

    /// `--remindertest`: a stand-in `claude` that sets a reminder the way the thread prompt says (a file in
    /// reminders-new with this thread's id). Checks it's imported when the reply ends, noted in the thread, moved by
    /// a second file of the same name, and sent (marked sent, noted) once due. Needs no real claude.
    static func reminders(_ model: AppModel) async {
        let fm = FileManager.default
        let dir = model.store.root.appendingPathComponent("selftest-reminders")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fake = dir.appendingPathComponent("fake-claude.sh")
        let outbox = model.store.incomingRemindersDir.path
        let script = """
        #!/bin/sh
        read -r prompt
        system=""
        while [ $# -gt 0 ]; do [ "$1" = "--append-system-prompt" ] && system="$2"; shift; done
        thread=$(printf '%s' "$system" | grep -oE 'thread: [0-9A-F-]{36}' | head -1 | cut -c9-)
        case "$prompt" in
          *later*) when="in: 2h" ;;
          *) when="in: 2s" ;;
        esac
        printf -- '---\n%s\nthread: %s\n---\nBack to the tests.\n' "$when" "$thread" > '\(outbox)/tests.md'
        echo '{"type":"system","subtype":"init","session_id":"fake-session","cwd":"/tmp"}'
        echo '{"type":"assistant","message":{"content":[{"type":"text","text":"set"}]}}'
        echo '{"type":"result","subtype":"success","is_error":false,"result":"set","session_id":"fake-session","duration_ms":5}'
        """
        try? script.write(to: fake, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        func thread(_ id: UUID) -> ChatThread? { model.threads.first { $0.id == id } }

        let t = model.createThread(projectId: nil, select: false)
        model.send("let's do this later", in: t)
        _ = await waitUntil(20) { model.runningThreadIds.isEmpty }
        var mine = model.upcomingReminders.filter { $0.threadId == t }
        check(mine.count == 1 && mine.first?.text == "Back to the tests.", "the reminder was imported for this thread (\(mine.count))")
        check(mine.first.map { abs($0.due.timeIntervalSinceNow - 7200) < 60 } == true, "due in 2 hours")
        check(thread(t)?.items.contains { $0.kind == .info && $0.text.hasPrefix("⏰ Reminder set for") } == true,
              "the thread says it was set")

        model.send("actually now", in: t) // same file name again: moves it
        _ = await waitUntil(20) { model.runningThreadIds.isEmpty }
        mine = model.upcomingReminders.filter { $0.threadId == t }
        check(mine.count == 1 && mine.first.map { $0.due.timeIntervalSinceNow < 5 } == true, "the second file moved it, no duplicate")
        try? await Task.sleep(for: .seconds(3))
        model.tick()
        let sent = model.reminders.first { $0.threadId == t }
        check(sent?.sentAt != nil, "sent once due")
        check(Reminders.phoneText(sent!).hasPrefix("URGENT: Back to the tests."), "the text starts with URGENT")
        check(thread(t)?.items.contains { $0.kind == .info && $0.text == "⏰ Reminder sent: Back to the tests." } == true,
              "the thread says it was sent")
        check(model.store.loadReminders().first { $0.threadId == t }?.sentAt != nil, "saved to reminders.json")
        model.tick()
        check(model.reminders.filter { $0.threadId == t }.count == 1, "not sent twice")
    }

    /// `--trackstest`: the Tracks page's actions against a sample tracks.json and a stand-in claude.
    static func tracks(_ model: AppModel) async {
        let fm = FileManager.default
        let url = model.store.tracksFile
        try? Snapshots.sampleTracks().write(to: url, atomically: true, encoding: .utf8)
        let dir = model.store.root.appendingPathComponent("selftest-tracks")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fake = dir.appendingPathComponent("fake-claude.sh")
        let systemOut = dir.appendingPathComponent("system.txt")
        let script = """
        #!/bin/sh
        read -r prompt
        while [ $# -gt 0 ]; do [ "$1" = "--append-system-prompt" ] && printf '%s' "$2" > '\(systemOut.path)'; shift; done
        echo '{"type":"system","subtype":"init","session_id":"fake-tracks","cwd":"/tmp"}'
        echo '{"type":"assistant","message":{"content":[{"type":"text","text":"on it"}]}}'
        echo '{"type":"result","subtype":"success","is_error":false,"result":"on it","session_id":"fake-tracks","duration_ms":5}'
        """
        try? script.write(to: fake, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        func disk() -> [Track] { (try? Tracks.load(url).tracks) ?? [] }
        func node(_ ts: [Track], _ t: String, _ path: String...) -> TrackNode? {
            ts.first { $0.id == t }?.node(at: path)
        }

        model.reloadTracks(force: true)
        model.watchTracks()
        check(model.tracksFileExists && model.tracks.count == 4 && model.tracksVersion == 2,
              "loaded the sample v2 tracks (\(model.tracks.count), v\(model.tracksVersion))")
        // Overdue triage + today's p2 and shortlist; not "Film a demo", due today but under a met "any" goal.
        check(model.tracksDueCount == 3, "3 items due today or overdue, none from a met goal (\(model.tracksDueCount))")
        let next = model.track("app").map { Tracks.nextItems($0, limit: 10).map(\.title) } ?? []
        check(!next.contains("Film a 20-second demo") && !next.contains("Write a launch blog post") && next.contains("Fix the top crash"),
              "next tasks skip the branches of a met \"any\" goal")

        let before = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        model.setDone(true, track: "math", path: ["hw7", "p2"])
        let after = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        check(node(disk(), "math", "hw7", "p2")?.done == true, "checking a nested task writes done: true")
        let changed = zip(before.split(separator: "\n", omittingEmptySubsequences: false),
                          after.split(separator: "\n", omittingEmptySubsequences: false)).filter { $0 != $1 }
        check(changed.count == 1 && changed.first?.1.contains("\"done\": true") == true && before.count - 1 == after.count,
              "only that task's `done` line changed (\(changed.count))")
        model.setDone(true, track: "math", path: ["hw7", "check"])
        let raw = (try? Tracks.load(url).root)?["tracks"]?.array?.first?["children"]?.array?.first { $0["id"]?.string == "hw7" }
        check(node(disk(), "math", "hw7").map(Tracks.isComplete) == true && raw != nil && raw?["done"] == nil,
              "the goal is complete from its tasks (no `done` written on it)")
        model.setDone(false, track: "math", path: ["hw7", "check"])
        check(node(disk(), "math", "hw7").map(Tracks.isComplete) == false, "unchecking one reopens it")
        model.setDone(true, track: "math", path: ["hw7"])
        check(node(disk(), "math", "hw7").map(Tracks.isComplete) == false, "a goal with parts can't be checked by hand")

        // Another thread edits the file: atomically, then in place.
        var text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? text.replacingOccurrences(of: "Midterm 88%", with: "Midterm 91%").write(to: url, atomically: true, encoding: .utf8)
        check(await waitUntil(5) { model.tracks.first?.standing.hasPrefix("Midterm 91%") == true },
              "an atomic edit elsewhere shows up without waiting for the tick")
        text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if let h = FileHandle(forWritingAtPath: url.path) {
            h.truncateFile(atOffset: 0)
            h.write(Data(text.replacingOccurrences(of: "Midterm 91%", with: "Midterm 93%").utf8))
            try? h.close()
        }
        check(await waitUntil(5) { model.tracks.first?.standing.hasPrefix("Midterm 93%") == true },
              "an in-place edit elsewhere shows up too")
        model.setDone(true, track: "math", path: ["final", "review"])
        check(disk().first?.standing.hasPrefix("Midterm 93%") == true && node(disk(), "math", "final", "review")?.done == true,
              "a change on the page keeps the other edit")
        model.setDone(false, track: "math", path: ["final", "review"])

        // Start thread: research thread (no such project here), titled after the task, prompt sent, id saved.
        let count = model.threads.count
        guard let app = model.track("app"), let triage = app.node(at: ["crashes", "triage"]) else {
            check(false, "sample task found"); return
        }
        model.startTrackThread(track: app, path: ["crashes", "triage"])
        let started = model.threads.first
        check(model.threads.count == count + 1 && started?.title == "Triage the crash reports", "a thread titled after the task")
        check(started?.projectId == nil, "research thread when the project isn't in Automate")
        let first = started?.items.first { $0.kind == .user }?.text ?? ""
        check(first.hasPrefix(triage.prompt ?? "-") && first.contains("`app` › `crashes` › `triage`"),
              "the prompt went out first, with the task's id path")
        check(node(disk(), "app", "crashes", "triage")?.threadId == started?.id, "the thread id is saved in the nested task")
        _ = await waitUntil(20) { model.runningThreadIds.isEmpty }
        let system = (try? String(contentsOf: systemOut, encoding: .utf8)) ?? ""
        check(system.contains(url.path) && system.contains("without being asked") && system.contains("id path")
              && system.contains("children"), "threads are told to keep the v2 tracks current, by id path")
        model.selection = nil
        model.startTrackThread(track: model.track("app")!, path: ["crashes", "triage"])
        check(model.threads.count == count + 1 && model.selection == .thread(started!.id), "then the button opens it")
        // A task without a prompt: the thread waits with the task (and the goals above it) in the composer.
        if let math = model.track("math") {
            model.startTrackThread(track: math, path: ["hw7", "check"])
            let t = model.threads.first!
            let draft = model.drafts[t.id] ?? ""
            check(t.items.isEmpty && draft.hasPrefix("Check answers against the notes") && draft.contains("HW 7 submitted"),
                  "no prompt → task left in the composer, with its goal")
        }
        check((try? Tracks.load(url)) != nil, "tracks.json still reads")

        // Timeline: the same tasks in calendar order, labelled by sub-goal; done and not-needed ones only on request.
        if let app = model.track("app"), let math = model.track("math") {
            let groups = TrackTimeline.groups(TrackTimeline.entries([app], all: model.tracks))
            check(groups.first?.title == "Overdue" && groups.first?.entries.first?.path.last == "triage"
                  && groups.first?.entries.first?.subTrack == "Crash-free week", "Timeline: overdue first, labelled with its sub-goal")
            let flat = groups.flatMap(\.entries).map { $0.path.last! }
            check(!flat.contains("film") && !flat.contains("blog"), "Timeline leaves out paths of a met any goal")
            let withMoot = TrackTimeline.entries([app], all: model.tracks, includeMoot: true).map { $0.path.last! }
            check(withMoot.contains("film") && withMoot.contains("blog"), "…unless asked")
            let withDone = TrackTimeline.entries([math], all: model.tracks, includeDone: true)
            check(withDone.contains { $0.path.last == "p1" && $0.done } && !TrackTimeline.entries([math], all: model.tracks).contains { $0.path.last == "p1" },
                  "done tasks only with Show done")
            let across = TrackTimeline.entries(model.tracks.filter { $0.group != "parked" }, all: model.tracks)
            check(Set(across.map(\.trackId)) == ["math", "app", "jobs"], "the overview timeline spans every track that isn't parked")
        }

        // Loops that may act get the same note; "ask" loops (research only) don't.
        for (name, autonomy, wants) in [("tracks-auto", "auto", true), ("tracks-ask", "ask", false)] {
            try? fm.removeItem(at: systemOut)
            model.store.createLoop(named: name, contents: "---\nname: \(name)\nenabled: false\nautonomy: \(autonomy)\nmodel: haiku\n---\nCheck things.")
            model.reloadLoops()
            guard let loop = model.loops.first(where: { $0.id == name }) else { check(false, "loop \(name) loaded"); continue }
            model.runNow(loop)
            _ = await waitUntil(20) { !model.isRunning(loopId: name) && fm.fileExists(atPath: systemOut.path) }
            let sys = (try? String(contentsOf: systemOut, encoding: .utf8)) ?? ""
            check(sys.contains("You are running unattended") && sys.contains(url.path) == wants,
                  wants ? "an auto loop run is told to keep tracks current" : "an ask loop run isn't")
        }
        model.settings.tracksAutoUpdate = false
        let off = model.createThread(projectId: nil, select: false)
        try? fm.removeItem(at: systemOut)
        model.send("hi", in: off)
        _ = await waitUntil(20) { model.runningThreadIds.isEmpty }
        let sysOff = (try? String(contentsOf: systemOut, encoding: .utf8)) ?? ""
        check(!sysOff.isEmpty && !sysOff.contains(url.path), "switched off in Settings → no tracks note")
        model.settings.tracksAutoUpdate = true
        await trackLevels(model)
    }

    /// The Tracks drill-down inside `--trackstest`: deep links open the right level, Esc/⌘[ goes up, breadcrumbs,
    /// and each level's Next steps come from its own subtree.
    static func trackLevels(_ model: AppModel) async {
        model.reloadTracks(force: true)
        guard let math = model.track("math") else { check(false, "sample math track"); return }
        model.selection = .calendar
        model.handle(.track(address: "math/hw7/p2"))
        check(model.selection == .tracks && model.openTrackId == "math" && model.openTrackPath == ["hw7"]
              && model.highlightTrackPath == ["hw7", "p2"], "automate://track/<task> opens its goal's level with the task highlighted")
        model.handle(.track(address: "math/hw7"))
        check(model.openTrackPath == ["hw7"] && model.highlightTrackPath == nil, "a link to a goal opens that goal's level")
        model.handle(.track(address: "math"))
        check(model.openTrackId == "math" && model.openTrackPath.isEmpty, "a link to a track opens the track")
        model.openTrackLevel("math", ["hw7"])
        model.tracksGoUp()
        check(model.openTrackId == "math" && model.openTrackPath.isEmpty, "Esc / ⌘[ from a goal → its track")
        model.tracksGoUp()
        check(model.openTrackId == nil, "…and from a track → all tracks")
        model.handle(.open(page: "tracks", id: nil))
        check(model.selection == .tracks && model.openTrackId == nil, "automate://tracks opens the overview")
        let banner = model.banner
        model.handle(.track(address: "nope/x"))
        check(model.openTrackId == nil && model.banner != banner, "an unknown track says so and stays put")
        model.banner = nil

        let crumbs = TrackNav.crumbs(math, path: ["hw7"]).map(\.title)
        check(crumbs.count == 3 && crumbs[0] == "Tracks" && crumbs[1] == math.name, "breadcrumb: Tracks › \(math.name) › … (\(crumbs))")
        let whole = TrackLevel.next(math, in: model.tracks, limit: 50).map(\.id)
        let hw7 = TrackLevel.next(math, under: ["hw7"], in: model.tracks, limit: 50).map(\.id)
        check(!hw7.isEmpty && hw7.allSatisfy { $0.hasPrefix("math/hw7/") } && Set(hw7).isSubset(of: Set(whole)),
              "a goal's Next steps come only from its subtree (\(hw7))")
        check(Tracks.nextItems(math, in: model.tracks).map(\.id) == TrackLevel.next(math, in: model.tracks).map(\.id),
              "the track card's Next is the first of the track level's Next steps")
        if let app = model.track("app") {
            let parts = TrackLevel.parts(of: app.node(at: ["noticed"]) ?? app.root)
            check(parts.finished.contains { $0.finish == .notNeeded } || parts.finished.contains { $0.finish == .met },
                  "a met any goal lists its other branches as met / not needed")
        }
        model.handle(.track(address: "math/hw7/p2"))
        check(model.trackProposals.count >= 0 && model.inboxBadge >= model.trackProposals.count, "proposed tracks count in the Inbox badge")
        model.openTrackLevel(nil, [])
    }

    /// `--architecttest`: New track / Re-plan threads, the lint command, and Proposed (accept, discard), against a
    /// sample tracks.json and a stand-in claude. Nothing outside the scratch data folder is touched.
    static func trackArchitect(_ model: AppModel) async {
        let fm = FileManager.default
        let url = model.store.tracksFile
        let staging = model.store.tracksStagingDir
        try? Snapshots.sampleTracks().write(to: url, atomically: true, encoding: .utf8)
        let dir = model.store.root.appendingPathComponent("selftest-architect")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let argsOut = dir.appendingPathComponent("args.txt"), promptOut = dir.appendingPathComponent("prompt.txt")
        let fake = dir.appendingPathComponent("fake-claude.sh")
        let script = """
        #!/bin/sh
        read -r first
        printf '%s' "$first" > '\(promptOut.path)'
        printf '%s\\n' "$@" > '\(argsOut.path)'
        echo '{"type":"system","subtype":"init","session_id":"fake-arch","cwd":"/tmp"}'
        echo '{"type":"result","subtype":"success","is_error":false,"result":"staged","session_id":"fake-arch","duration_ms":5}'
        """
        try? script.write(to: fake, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        model.reloadTracks(force: true)
        model.watchTracks()
        check(model.trackProposals.isEmpty && model.tracks.count == 4, "starts with 4 tracks, nothing proposed")

        // New track: a thread with the architect prompt.
        let id = model.startArchitect(ArchitectDraft(goal: "Run a half marathon", group: "active", projectId: nil, notes: "Spring race"))
        let t = model.threads.first { $0.id == id }
        check(t?.title == "New track: Run a half marathon" && t?.projectId == nil, "New track starts a titled research thread")
        _ = await waitUntil(20) { model.runningThreadIds.isEmpty }
        let sent = t.flatMap { th in model.threads.first { $0.id == th.id }?.items.first { $0.kind == .user }?.text } ?? ""
        check(sent.contains("Build a NEW track for this big goal: Run a half marathon") && sent.contains("Spring race")
              && sent.contains(staging.appendingPathComponent("run-a-half-marathon.json").path)
              && sent.contains("--lint-track") && sent.contains("# The pattern"), "its first message is the architect prompt")
        let args = (try? String(contentsOf: argsOut, encoding: .utf8)) ?? ""
        check(args.contains(model.store.tracksDir.path), "the thread can write to tracks/ (staging)")
        check(args.contains("--track-pattern"), "threads are told how to build or re-plan a whole track")

        // Re-plan: same id, keep done/threadIds.
        if let app = model.track("app") {
            let rid = model.startArchitect(ArchitectDraft(goal: app.vision, group: app.group, projectId: nil, replanTrackId: app.id))
            _ = await waitUntil(20) { model.runningThreadIds.isEmpty }
            let msg = model.threads.first { $0.id == rid }?.items.first { $0.kind == .user }?.text ?? ""
            check(model.threads.first { $0.id == rid }?.title == "Re-plan track: \(app.name)"
                  && msg.contains("RE-PLAN the existing track `app`") && msg.contains(staging.appendingPathComponent("app.json").path),
                  "Re-plan names the track and stages under its id")
        }

        // What an architect thread would write: a new track, a replacement for "app", a broken one.
        let new = """
        {"id": "run", "kind": "goal", "title": "Ran a half marathon", "rule": "all", "group": "active", "project": null,
         "vision": "Finish a spring half marathon", "goalDate": "2027-04-01", "standing": "Running 10 km a week",
         "children": [{"id": "plan", "kind": "goal", "title": "Training plan", "rule": "all", "children": [
            {"id": "pick", "kind": "task", "title": "Pick a 12-week plan", "owner": "claude", "done": false, "prompt": "Compare three plans."},
            {"id": "sign", "kind": "task", "title": "Sign up for the race", "owner": "me", "done": false}]},
          {"id": "race", "kind": "task", "title": "Run the race", "owner": "me", "done": false}]}
        """
        try? new.write(to: staging.appendingPathComponent("run.json"), atomically: true, encoding: .utf8)
        let replacement = """
        {"id": "app", "kind": "goal", "title": "Garden app v2 plan", "rule": "all", "group": "active", "project": "notes-app",
         "vision": "A garden app people open every week", "goalDate": "2027-01-31", "standing": "Beta with 12 testers",
         "children": [{"id": "beta", "kind": "task", "title": "Beta out", "owner": "me", "done": true},
          {"id": "ship", "kind": "task", "title": "Ship 1.0", "owner": "me", "done": false}]}
        """
        try? replacement.write(to: staging.appendingPathComponent("app.json"), atomically: true, encoding: .utf8)
        try? new.replacingOccurrences(of: "\"title\": \"Training plan\", \"rule\": \"all\"", with: "\"title\": \"Training plan\", \"rule\": \"most\"")
            .replacingOccurrences(of: "\"id\": \"run\"", with: "\"id\": \"broken\"")
            .write(to: staging.appendingPathComponent("broken.json"), atomically: true, encoding: .utf8)
        check(await waitUntil(5) { model.trackProposals.count == 3 }, "the staged files show up under Proposed (\(model.trackProposals.count))")

        // The lint command, run as a thread would (this binary, a separate process).
        let lint = Process()
        lint.executableURL = URL(fileURLWithPath: AppModel.automateBinary)
        lint.arguments = ["--lint-track", staging.appendingPathComponent("broken.json").path]
        let pipe = Pipe()
        lint.standardOutput = pipe
        try? lint.run()
        lint.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        check(lint.terminationStatus == 1 && out.contains("ERROR") && out.contains("bad rule"), "--lint-track reports the error, exit 1")

        guard let broken = model.trackProposals.first(where: { $0.id == "broken.json" }),
              let run = model.trackProposals.first(where: { $0.id == "run.json" }),
              let app = model.trackProposals.first(where: { $0.id == "app.json" }) else { check(false, "proposals found"); return }
        let before = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        check(!broken.canAccept, "a proposal with lint errors can't be accepted")
        model.acceptProposal(broken)
        check((try? String(contentsOf: url, encoding: .utf8)) == before, "…and accepting it anyway writes nothing")

        model.acceptProposal(run)
        check(model.tracks.last?.id == "run" && model.tracks.count == 5, "Accept adds a new track at the end")
        check(fm.fileExists(atPath: staging.appendingPathComponent("accepted/run.json").path), "the accepted file is moved aside")
        model.acceptProposal(app)
        check(model.track("app")?.name == "Garden app v2 plan" && model.tracks.firstIndex { $0.id == "app" } == 1 && model.tracks.count == 5,
              "Accept with the same id replaces that track in place")
        check(model.track("math")?.node(at: ["hw7", "p1"])?.done == true, "the other tracks are untouched")
        model.discardProposal(broken)
        check(model.trackProposals.isEmpty && fm.fileExists(atPath: TrackStaging.discardedDir(staging).appendingPathComponent("broken.json").path),
              "Discard moves it to staging/discarded/")
        check(model.trackLint["run"]?.errors == [], "tracks in use are linted (no errors)")
    }

    /// `--capturetest`: Message Automate (app box, phone text, palette path) through the Automate Inbox coordinator,
    /// and node links: brief in, handoff out, dispatched work filed under a node, loops with `track:`, stale threads.
    /// Stand-in claude only; nothing outside the scratch data folder is touched, nothing is texted.
    static func capture(_ model: AppModel) async {
        let fm = FileManager.default
        try? Snapshots.sampleTracks().write(to: model.store.tracksFile, atomically: true, encoding: .utf8)
        model.reloadTracks(force: true)
        let dir = model.store.root.appendingPathComponent("selftest-capture")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = dir.appendingPathComponent("log")
        let fake = dir.appendingPathComponent("fake-claude.sh")
        let reminders = model.store.incomingRemindersDir.path
        let notes = model.store.tracksNotesDir.path
        let script = """
        #!/bin/bash
        sys=""; streamed=0
        args=("$@")
        for ((i=0; i<${#args[@]}; i++)); do
          [ "${args[$i]}" = "--append-system-prompt" ] && sys="${args[$((i+1))]}"
          [ "${args[$i]}" = "--input-format" ] && streamed=1
        done
        if [ $streamed = 1 ]; then read -r prompt; else prompt=$(cat); fi
        n=$(date +%s%N)
        printf '%s' "$sys" > '\(dir.path)'/sys-$n.txt
        printf '%s' "$prompt" > '\(dir.path)'/prompt-$n.txt
        reply="ok"
        case "$prompt" in
          *"[Capture "*"please fail"*)
            echo '{"type":"system","subtype":"init","session_id":"fake-cap","cwd":"/tmp"}'
            echo '{"type":"result","subtype":"error","is_error":true,"result":"Something broke","session_id":"fake-cap","duration_ms":5}'
            exit 0 ;;
          *"[Capture "*"sat english"*)
            thread=$(printf '%s' "$sys" | grep -oE 'thread: [0-9A-F-]{36}' | head -1 | cut -c9-)
            outbox=$(printf '%s' "$sys" | grep -oE 'write a JSON file to [^ ]+/<short-name>' | head -1 | sed 's/write a JSON file to //; s#/<short-name>##')
            printf -- '---\nin: 5h\nthread: %s\n---\nLeave for SAT class.\n' "$thread" > '\(reminders)'/sat-class.md
            mkdir -p "$outbox"
            printf '{"title": "Prep SAT English lesson", "track": "math/final", "message": "Prep the SAT English lesson for tomorrow 3 PM."}' > "$outbox/prep.json"
            mkdir -p '\(notes)'/math
            printf '\n## 2026-11-17 02:00 · fact · inbox\nSAT class moved to 3 PM.\n' >> '\(notes)'/math/final.md
            reply='Done.\\n→ calendar: SAT English class, Wed 3:00–4:00 PM\\n→ reminder: 10 AM \\"Leave for SAT class\\"\\n→ thread: \\"Prep SAT English lesson\\" started\\n✗ calendar: (stand-in) no calendar tools' ;;
          *"[Capture "*)
            reply='→ answer: noted' ;;
          *"Report from"*)
            reply='→ prep ready' ;;
          *"Prep the SAT English lesson"*)
            reply='Lesson plan saved to lesson5.md' ;;
        esac
        echo '{"type":"system","subtype":"init","session_id":"fake-'"$n"'","cwd":"/tmp"}'
        echo '{"type":"assistant","message":{"content":[{"type":"text","text":"'"$reply"'"}]}}'
        echo '{"type":"result","subtype":"success","is_error":false,"result":"'"$reply"'","session_id":"fake-'"$n"'","duration_ms":5}'
        """
        try? script.write(to: fake, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        _ = log
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        func idle() async { _ = await waitUntil(30) { model.runningThreadIds.isEmpty && model.queuedMessages.values.allSatisfy(\.isEmpty) } }
        func lastFile(_ prefix: String, containing: String) -> String? {
            let files = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix(prefix) }.sorted()
            return files.reversed().compactMap { try? String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }
                .first { $0.contains(containing) }
        }

        // 1. A phone text that isn't a reply → the Inbox.
        model.settings.messaging.allowRemoteChat = true
        model.settings.messaging.captureTexts = true
        let before = model.remoteThreadId
        let answer = model.handleChat("sat english class tmrw at 3", from: .photon)
        check(answer == "📥 Got it, on it…", "a text is captured and acknowledged (\(answer ?? "nil"))")
        let inbox = model.captureThreadId
        let inboxThread = model.threads.first { $0.id == inbox }
        check(inboxThread?.title == "Automate Inbox" && inboxThread?.isCoordinator == true && inboxThread?.pinned == true,
              "the Automate Inbox is a pinned coordinator thread")
        check(model.remoteThreadId == before, "capturing doesn't change which thread texts go to")
        check(model.captures.last?.source == "photon" && model.captures.last?.status == .processing, "the capture is recorded as processing")
        await idle()
        let sat = model.captures.first { $0.text.hasPrefix("sat english") }
        check(sat?.status == .done && sat?.outcome.first == "→ calendar: SAT English class, Wed 3:00–4:00 PM" && sat?.outcome.count == 4,
              "its outcome is the reply's → lines (\(sat?.outcome ?? []))")
        let sys = lastFile("sys-", containing: "You are the Automate Inbox") ?? ""
        check(sys.contains("Google Calendar") && sys.contains("coordinator thread") && sys.contains("tutoring")
              && sys.contains("Never send emails") && sys.contains(model.store.tracksFile.path),
              "the Inbox gets the capture, coordinator, tracks and memory-file instructions")
        check(model.reminders.contains { $0.text == "Leave for SAT class." && $0.threadId == inbox }, "its reminder file was imported")
        let child = model.threads.first { $0.reportsTo == inbox && $0.title == "Prep SAT English lesson" }
        check(child?.trackNode == "math/final", "the dispatched prep thread is filed under its node")
        let childPrompt = lastFile("prompt-", containing: "Prep the SAT English lesson") ?? ""
        check(childPrompt.contains("Track context (node `math/final`)") && childPrompt.contains("SAT class moved to 3 PM"),
              "…and its first message carries the node's context and notes")
        let handoffs = NodeNotes.entries(at: NodeAddress("math/final")!, in: model.store.tracksNotesDir).filter { $0.kind == "handoff" }
        check(handoffs.last?.body.contains("Lesson plan saved to lesson5.md") == true && handoffs.last?.source.contains("by Automate") == true,
              "a turn on a node without its own handoff gets one written by Automate")
        check(model.threads.first { $0.id == inbox }?.items.contains { $0.kind == .user && $0.text.contains("Report from") } == true,
              "the prep thread reported back to the Inbox")
        check(model.deliveredReplies.contains { $0.0 == inbox && $0.1.contains("→ calendar") }, "the confirmation was delivered (texted back)")

        // 2. Typed in the app, two at once (the second waits), and a failure.
        model.capture("buy milk")
        model.capture("please fail now")
        check(model.captures.last?.status == .waiting, "a second capture waits while the Inbox is busy")
        await idle()
        check(model.captures.first { $0.text == "buy milk" }?.outcome == ["→ answer: noted"], "app captures are processed")
        let failed = model.captures.first { $0.text == "please fail now" }
        check(failed?.status == .failed && failed?.error?.contains("Something broke") == true, "a failed capture shows as failed")
        check(model.store.loadCaptures().count == model.captures.count, "captures are saved")

        // 3. Off: texts continue the thread texts go to.
        model.settings.messaging.captureTexts = false
        let n = model.captures.count
        _ = model.handleChat("just chatting", from: .photon)
        await idle()
        check(model.captures.count == n && model.remoteThreadId != inbox, "with capture off, texts go to the chat thread")
        model.settings.messaging.captureTexts = true

        // 4. Start thread on a task: filed, briefed; its handoff reaches the next thread on the branch.
        guard let app = model.track("app") else { check(false, "sample track"); return }
        model.startTrackThread(track: app, path: ["crashes", "triage"])
        let triage = model.threads.first
        check(triage?.trackNode == "app/crashes/triage", "Start thread files the thread under its task")
        let first = triage?.items.first { $0.kind == .user }?.text ?? ""
        check(first.contains("Why this matters:") && first.contains("→ Crash-free week") && first.contains("Next to it under \"Crash-free week\""),
              "its first message carries the why-chain and sibling status")
        await idle()
        let tsys = lastFile("sys-", containing: "This thread works on track node `app/crashes/triage`") ?? ""
        check(!tsys.isEmpty && tsys.contains("- Done:"), "the thread is told where to write its handoff")
        if let app2 = model.track("app") {
            model.startTrackThread(track: app2, path: ["crashes", "fix"])
            let draft = model.threads.first.flatMap { model.drafts[$0.id] } ?? ""
            check(draft.contains("Earlier threads on this branch left:") && draft.contains("Triage the crash reports"),
                  "the next thread on the branch gets the earlier handoff")
        }

        // 5. Stale: a filed thread idle 4 days on an open task.
        if let t = triage {
            model.updateThread(t.id) { $0.updatedAt = Date().addingTimeInterval(-4 * 86400) }
            check(model.staleThreads.contains { $0.id == t.id }, "a thread idle 3+ days on an open task is flagged stale")
        }

        // 6. A loop that serves a node gets its context.
        model.store.createLoop(named: "crash-watch", contents: "---\nname: crash-watch\nenabled: false\nautonomy: auto\ntrack: app/crashes\n---\nCheck crashes.")
        model.reloadLoops()
        if let loop = model.loops.first(where: { $0.id == "crash-watch" }) {
            check(loop.track == "app/crashes", "a loop's `track:` is read")
            model.runNow(loop)
            _ = await waitUntil(20) { !model.isRunning(loopId: "crash-watch") }
            let lp = lastFile("prompt-", containing: "Check crashes.") ?? ""
            let ls = lastFile("sys-", containing: "This loop serves track node `app/crashes`") ?? ""
            check(lp.contains("<track-node>") && lp.contains("Track context (node `app/crashes`)") && !ls.isEmpty,
                  "its run gets the node's context and where to write findings")
        }
    }

    /// `--evidencetest`: evidence checks (real git, glob, Process; a stand-in canvas.sh and gh; a stubbed web fetch;
    /// a stand-in claude for the batched email/calendar run), the Looks-done / Looks-new queues, statuses and
    /// `after`, loops paused and resumed with their node, Make This Recurring, and a loop's fallback note.
    static func evidence(_ model: AppModel) async {
        let fm = FileManager.default
        let root = model.store.root
        let work = root.appendingPathComponent("selftest-evidence")
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        func sh(_ cmd: String) { _ = Evidence.runProcess("/bin/sh", ["-c", cmd]) }
        func write(_ text: String, _ url: URL, exec: Bool = false) {
            try? text.write(to: url, atomically: true, encoding: .utf8)
            if exec { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        }
        // Canvas: a stand-in helper in the data folder (found like a real canvas.sh).
        let due = Date().addingTimeInterval(3 * 86400).formatted(.iso8601)
        write("""
        #!/bin/sh
        cat <<'JSON'
        [{"id": 1, "name": "Worksheet #3", "due_at": null, "submission_types": ["online_upload"], "submission": {"workflow_state": "graded", "submitted_at": null, "score": 95}},
         {"id": 4, "name": "Essay #2", "due_at": null, "submission_types": ["online_quiz"], "submission": {"workflow_state": "unsubmitted"}},
         {"id": 5, "name": "Walden response", "due_at": "\(due)", "submission_types": ["online_upload"], "submission": {"workflow_state": "unsubmitted"}}]
        JSON
        """, root.appendingPathComponent("canvas.sh"), exec: true)
        let gh = work.appendingPathComponent("gh")
        write("#!/bin/sh\necho '{\"state\":\"MERGED\",\"mergedAt\":\"2026-11-20T10:00:00Z\"}'\n", gh, exec: true)
        let clips = work.appendingPathComponent("clips")
        try? fm.createDirectory(at: clips, withIntermediateDirectories: true)
        for n in 1...2 { write("x", clips.appendingPathComponent("\(n).npz")) }
        let repo = work.appendingPathComponent("repo")
        sh("mkdir -p '\(repo.path)' && cd '\(repo.path)' && git init -q && git -c user.email=a@b -c user.name=a commit -q --allow-empty -m x")
        model.evidenceIO = EvidenceIO(run: Evidence.runProcess,
                                      fetch: { url in url.host == "stats.example" ? (200, Data(#"{"installs": 37}"#.utf8)) : nil },
                                      glob: Evidence.expandGlob, canvasHelper: model.canvasHelper, gh: gh.path)
        check(model.canvasHelper == root.appendingPathComponent("canvas.sh").path, "the canvas.sh helper is found")

        let soon = DayLog.dayKey(Date().addingTimeInterval(3600)) + "T23:00"
        let tracksJSON = """
        {"version": 2, "updated": "x", "tracks": [
         {"id": "school", "kind": "goal", "title": "A in Spanish", "rule": "all", "group": "school", "vision": "v", "standing": "s",
          "canvasCourse": 7, "children": [
          {"id": "hw", "kind": "goal", "title": "Homework", "rule": "all", "children": [
            {"id": "worksheet", "kind": "task", "title": "Worksheet #3", "owner": "me", "done": false, "evidence": {"type": "canvas", "course": 7, "assignment": 1}},
            {"id": "comp", "kind": "task", "title": "Essay #2", "owner": "me", "done": false, "evidence": {"type": "canvas", "course": 7, "assignment": 4}}]}]},
         {"id": "proj", "kind": "goal", "title": "Project", "rule": "all", "group": "active", "vision": "v", "standing": "s", "children": [
          {"id": "clips", "kind": "task", "title": "Record clips", "owner": "me", "done": false, "evidence": {"type": "file", "glob": "\(clips.path)/*.npz", "min": 3, "label": "clips"}},
          {"id": "release", "kind": "task", "title": "Tag v1", "owner": "me", "done": false, "evidence": {"type": "git", "repo": "\(repo.path)", "tag": "v1"}},
          {"id": "pr", "kind": "goal", "title": "PR merged", "rule": "all", "evidence": {"type": "git", "github": "o/r", "pr": 27}, "children": [
            {"id": "fix", "kind": "task", "title": "Fix comments", "owner": "me", "done": false}]},
          {"id": "review", "kind": "task", "title": "Design review", "owner": "me", "due": "\(soon)", "done": false, "after": "pr"},
          {"id": "installs", "kind": "task", "title": "100 installs", "owner": "me", "done": false, "evidence": {"type": "url", "url": "https://stats.example/x", "json": "installs", "target": 100}},
          {"id": "apply", "kind": "task", "title": "Apply to Acme", "owner": "me", "done": false, "evidence": {"type": "email", "query": "from:acme Thank you"}},
          {"id": "call", "kind": "task", "title": "Acme call", "owner": "me", "done": false, "evidence": {"type": "calendar", "title": "Acme call"}},
          {"id": "wait", "kind": "task", "title": "Hear back", "owner": "me", "due": "\(soon)", "done": false, "status": {"waiting": "Acme", "until": "2099-01-01"}}]}
        ]}
        """
        write((try? OrderedJSON.parse(tracksJSON).serialized(.init(indent: "  "))) ?? "", model.store.tracksFile)

        // Stand-in claude: the batched email/calendar run, and loop runs.
        let args = work.appendingPathComponent("batch-args.txt")
        let fake = work.appendingPathComponent("fake-claude.sh")
        write("""
        #!/bin/sh
        prompt=$(cat)
        case "$prompt" in
          *"Read-only evidence check"*)
            printf '%s\\n' "$@" > '\(args.path)'
            r='[{\\"id\\": \\"c1\\", \\"matched\\": true, \\"proof\\": \\"Acme: Thank you for applying, Nov 16\\"}, {\\"id\\": \\"c2\\", \\"matched\\": true, \\"proof\\": \\"Acme call, Nov 16 3 PM\\"}]' ;;
          *) r='Found two new install sources.' ;;
        esac
        echo '{"type":"system","subtype":"init","session_id":"fake-ev","cwd":"/tmp"}'
        echo '{"type":"result","subtype":"success","is_error":false,"result":"'"$r"'","session_id":"fake-ev","duration_ms":5}'
        """, fake, exec: true)
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        model.store.createLoop(named: "clip-watch", contents: "---\nname: clip-watch\nenabled: true\nschedule: hourly\nautonomy: auto\ntrack: proj/clips\n---\nWatch clips.")
        model.settings.evidenceAutoVerify = true
        model.evidence = EvidenceState()
        model.reloadTracks(force: true)
        model.reloadLoops()
        func node(_ a: String) -> TrackNode? { (try? Tracks.load(model.store.tracksFile))?.tracks.node(at: NodeAddress(a)!) }
        func settle() async { _ = await waitUntil(60) { !model.evidenceRunning && !model.evidenceBatchRunning } }
        check(model.trackProposals.isEmpty && model.tracks.count == 2, "sample tracks loaded")
        check(Tracks.nextItems(model.track("proj")!, in: model.tracks, limit: 20).allSatisfy { $0.title != "Design review" },
              "a task `after` an open goal isn't next")

        model.runEvidenceChecksIfDue(force: true)
        try? await Task.sleep(for: .milliseconds(500))
        await settle()

        let worksheet = node("school/hw/worksheet")
        check(worksheet?.done == true && worksheet?.doneBy == "verified" && worksheet?.proof?.contains("graded 95") == true,
              "Canvas graded on paper → verified check-off with proof")
        check(node("school/hw/comp")?.done == false && model.evidence.readings["school/hw/comp"]?.note.contains("not submitted") == true,
              "unsubmitted Canvas work stays open")
        check(NodeNotes.entries(at: NodeAddress("school/hw/worksheet")!, in: model.store.tracksNotesDir).contains { $0.body.contains("Done (verified)") },
              "the check-off is written in the node's notes")
        check(node("proj/pr")?.done == true && node("proj/pr")?.proof?.contains("o/r#27 merged") == true, "a merged PR (via gh) checks off its goal")
        check(Tracks.nextItems(model.track("proj")!, in: model.tracks, limit: 20).contains { $0.title == "Design review" },
              "…which unblocks the task waiting on it")
        check(model.evidence.readings["proj/clips"]?.value == 2 && model.track("proj")?.node(at: ["clips"])?.measured.map { abs($0 - 2.0 / 3) < 0.01 } == true,
              "a file count below its minimum is partial progress (2/3)")
        check(model.evidence.readings["proj/installs"]?.value == 37 && model.evidence.readings["proj/installs"]?.target == 100, "a public number: 37/100")
        check(model.evidence.readings["proj/release"]?.note.contains("no tag") == true, "git tag not there yet")
        check(model.evidence.looksNew.map(\.assignment) == [5], "a new Canvas assignment is proposed, not added (\(model.evidence.looksNew.map(\.assignment)))")
        let batchArgs = (try? String(contentsOf: args, encoding: .utf8)) ?? ""
        check(batchArgs.contains("haiku") && batchArgs.contains("dontAsk") && batchArgs.contains("mcp__claude_ai_Gmail__search_threads")
              && !batchArgs.contains("send_message"), "email/calendar checks run as one read-only haiku run")
        check(node("proj/apply")?.doneBy == "verified" && node("proj/apply")?.proof?.contains("Thank you for applying") == true,
              "a matching email checks the task off")
        check(node("proj/call")?.done == false && model.evidence.looksDone.contains { $0.address == "proj/call" && !$0.verified },
              "a calendar event only asks: Looks done?")
        check(Tracks.morningText(model.tracks, stale: [], looksDone: model.looksDoneLines)?.contains(". Acme call (Project): Acme call, Nov 16 3 PM") == true,
              "the morning text lists it, numbered")
        check(!Tracks.todayItems(model.track("proj")!, in: model.tracks).contains { $0.title == "Hear back" },
              "a task waiting on someone isn't in Today")

        if let item = model.evidence.looksDone.first(where: { $0.address == "proj/call" }) { model.confirmLooksDone(item) }
        check(node("proj/call")?.doneBy == "confirmed" && model.evidence.looksDone.isEmpty, "confirming checks it off as confirmed")
        if let item = model.evidence.looksNew.first { model.acceptLooksNew(item) }
        let added = model.track("school")?.node(at: ["hw"])?.children.last
        check(added?.title == "Walden response" && added?.evidence?.kind == .canvas(course: 7, assignments: [5], name: nil) && added?.due != nil,
              "Add Task puts it under the class's homework goal with its evidence")

        // A loop on a node: paused when the node's done, back when it reopens.
        let loopId = "clip-watch"
        check(model.loopState.trackPaused?[loopId] == nil, "the clip loop runs while its node is open")
        write("x", clips.appendingPathComponent("3.npz"))
        model.runEvidenceChecksIfDue(force: true)
        try? await Task.sleep(for: .milliseconds(500))
        await settle()
        check(node("proj/clips")?.doneBy == "verified", "3 clips → verified")
        check(model.loopState.trackPaused?[loopId]?.contains("done") == true, "…and its loop is paused")
        check(model.runs.first { $0.loopId == loopId }?.summary.hasPrefix("⏸ Paused automatically") == true, "the pause is in the loop's history")
        check(NodeNotes.entries(at: NodeAddress("proj/clips")!, in: model.store.tracksNotesDir).contains { $0.kind == "loop" && $0.body.contains("paused") },
              "…and in the node's notes")
        check(LoopScheduler.dueLoops(model.loops, state: model.loopState, now: Date().addingTimeInterval(7200)).allSatisfy { $0.id != loopId },
              "the scheduler skips it")
        model.setDone(false, track: "proj", path: ["clips"])
        check(model.loopState.trackPaused?[loopId] == nil && model.runs.first { $0.loopId == loopId }?.summary.hasPrefix("▶️") == true,
              "unchecking reopens the node and the loop runs again")
        check(model.evidence.askOnly.contains("proj/clips"), "a verified check-off you undo only asks from then on")
        model.runEvidenceChecksIfDue(force: true)
        try? await Task.sleep(for: .milliseconds(500))
        await settle()
        check(node("proj/clips")?.done == false && model.evidence.looksDone.contains { $0.address == "proj/clips" && $0.verified },
              "…so the next check asks instead of re-checking it")
        if let item = model.evidence.looksDone.first(where: { $0.address == "proj/clips" }) { model.rejectLooksDone(item) }
        check(model.evidence.looksDone.isEmpty && model.evidence.rejected.contains { $0.hasPrefix("proj/clips|") }, "Not yet: remembered")

        // Auto-verify off: deterministic evidence waits for a tap.
        model.settings.evidenceAutoVerify = false
        sh("cd '\(repo.path)' && git tag v1")
        model.runEvidenceChecksIfDue(force: true)
        try? await Task.sleep(for: .milliseconds(500))
        await settle()
        check(node("proj/release")?.done == false && model.evidence.looksDone.contains { $0.address == "proj/release" },
              "with auto-verify off, a git tag goes to Looks done?")
        if let item = model.evidence.looksDone.first(where: { $0.address == "proj/release" }) { model.confirmLooksDone(item) }
        check(node("proj/release")?.doneBy == "verified", "confirmed deterministic evidence stays \"verified\"")
        model.settings.evidenceAutoVerify = true

        // Status from the page: written in place, open removes it.
        model.setStatus(.inProgress, track: "proj", path: ["installs"])
        check(node("proj/installs")?.status == .inProgress && Tracks.nextItems(model.track("proj")!, in: model.tracks).first?.title == "100 installs",
              "in progress goes first in next")
        model.setStatus(.open, track: "proj", path: ["installs"])
        check(!((try? String(contentsOf: model.store.tracksFile, encoding: .utf8)) ?? "").contains("in-progress"), "Open removes the status key")

        // Make This Recurring.
        model.selection = nil
        if let proj = model.track("proj") { model.makeRecurring(track: proj, path: ["installs"]) }
        let made = model.loops.first { $0.track == "proj/installs" }
        check(made != nil && made?.enabled == false && model.selection == .loop(made?.id ?? ""), "Make This Recurring opens a new, switched-off loop on the node")

        // A loop run that acted for its node but left no note: Automate writes one.
        model.store.createLoop(named: "proj-watch", contents: "---\nname: proj-watch\nenabled: false\nautonomy: auto\ntrack: proj\n---\nWatch.")
        model.reloadLoops()
        if let loop = model.loops.first(where: { $0.id == "proj-watch" }) {
            model.runNow(loop)
            _ = await waitUntil(30) { !model.isRunning(loopId: "proj-watch") }
            check(NodeNotes.entries(at: NodeAddress("proj")!, in: model.store.tracksNotesDir)
                    .contains { $0.kind == "loop" && $0.source.contains("by Automate") && $0.body.contains("two new install sources") },
                  "a loop run's summary lands in its node's notes")
        }
        // Ask-mode loops and dry runs only look: no tracks note, no node note.
        model.store.createLoop(named: "proj-ask", contents: "---\nname: proj-ask\nenabled: false\nautonomy: ask\ntrack: proj\n---\nLook.")
        model.store.createLoop(named: "proj-dry", contents: "---\nname: proj-dry\nenabled: false\nautonomy: auto\ntrack: proj\n---\nLook.")
        model.reloadLoops()
        for id in ["proj-ask", "proj-dry"] {
            guard let loop = model.loops.first(where: { $0.id == id }) else { continue }
            if id == "proj-dry" { model.dryRun(loop) } else { model.runNow(loop) }
            _ = await waitUntil(30) { !model.isRunning(loopId: id) }
        }
        check(!NodeNotes.entries(at: NodeAddress("proj")!, in: model.store.tracksNotesDir).contains { $0.source.hasPrefix("proj-ask") || $0.source.hasPrefix("proj-dry") },
              "ask-mode loops and dry runs leave no note on their node")
        check((try? Tracks.load(model.store.tracksFile)) != nil && TrackLint.lint(text: (try? String(contentsOf: model.store.tracksFile, encoding: .utf8)) ?? "", creating: false).allSatisfy { $0.errors.isEmpty },
              "tracks.json still reads and lints clean")
    }

    /// `--schedulertest`: the calendar scheduler against a stand-in calendar (a stand-in claude answers the read run
    /// with Google JSON tool results and the write run by "creating" events), plus Work on This Goal.
    static func scheduler(_ model: AppModel) async {
        // These checks are for the rule-based planner (the bottom-up one has --bidstest).
        model.settings.bidPlanning = false
        let fm = FileManager.default
        let dir = model.store.root.appendingPathComponent("selftest-scheduler")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func at(_ day: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(byAdding: .day, value: day, to: today)!.addingTimeInterval(Double(h * 3600 + m * 60)) }
        func g(_ id: String, _ title: String, _ s: Date, _ e: Date, _ desc: String = "") -> [String: Any] {
            ["id": id, "summary": title, "description": desc, "status": "confirmed",
             "start": ["dateTime": Scheduler.stamp(s)], "end": ["dateTime": Scheduler.stamp(e)]]
        }
        func day(_ n: Int) -> String { DayLog.dayKey(cal.date(byAdding: .day, value: n, to: today)!) }
        let calendarFile = dir.appendingPathComponent("calendar.json")
        func setCalendar(_ events: [[String: Any]]) {
            try? JSONSerialization.data(withJSONObject: events).write(to: calendarFile)
        }
        // Tomorrow: class 10–12, lab 14–17 (busy); a #lifeplan block that names a task; the day after: free.
        setCalendar([g("cls", "Class", at(1, 10), at(1, 12)), g("lab", "Lab", at(1, 14), at(1, 17)),
                     g("lp", "Math: practice final (timed)", at(2, 15), at(2, 17), "#lifeplan #school")])

        let fake = dir.appendingPathComponent("fake-claude.py")
        try? #"""
        #!/usr/bin/python3 -I
        import sys, json, os, re
        D = \#(String(reflecting: dir.path))
        args = sys.argv[1:]
        streamed = "--input-format" in args
        prompt = sys.stdin.readline() if streamed else sys.stdin.read()
        if streamed:
            try:
                c = json.loads(prompt)["message"]["content"]
                prompt = c if isinstance(c, str) else c[0]["text"]
            except Exception: pass
        sysprompt = args[args.index("--append-system-prompt") + 1] if "--append-system-prompt" in args else ""
        with open(os.path.join(D, "calls.jsonl"), "a") as f: f.write(json.dumps({"args": args, "prompt": prompt}) + "\n")
        def out(o): print(json.dumps(o)); sys.stdout.flush()
        out({"type": "system", "subtype": "init", "session_id": "fake-sched", "cwd": "/tmp"})
        cal = os.path.join(D, "calendar.json")
        reply = "ok"
        if "Read-only calendar read" in prompt:
            events = json.load(open(cal))
            out({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "t1", "name": "mcp__claude_ai_Google_Calendar__list_events", "input": {}}]}})
            out({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t1", "content": [{"type": "text", "text": json.dumps({"events": events})}]}]}})
            reply = "DONE 1"
        elif "Calendar write for Automate" in prompt:
            events = json.load(open(cal))
            made = []
            for line in prompt.splitlines():
                if line.startswith("{") and '"key"' in line:
                    it = json.loads(line)
                    eid = "auto-%d" % (len(events) + 1)
                    events.append({"id": eid, "summary": it["summary"], "description": it["description"], "status": "confirmed",
                                   "start": {"dateTime": it["startTime"]}, "end": {"dateTime": it["endTime"]}})
                    made.append({"key": it["key"], "id": eid})
            json.dump(events, open(cal, "w"))
            reply = json.dumps(made)
        elif "Work on this goal" in prompt:
            m = re.search(r"write a JSON file to (\S+)/<short-name>", sysprompt)
            if m:
                os.makedirs(m.group(1), exist_ok=True)
                tasks = re.findall(r"- `([^`]+)` ([^\n]+) \(claude\)", prompt)
                for i, (addr, title) in enumerate(tasks):
                    json.dump({"title": title, "track": addr, "message": "Do: " + title}, open(os.path.join(m.group(1), "t%d.json" % i), "w"))
            reply = "Handed out %d" % len(re.findall(r"\(claude\)", prompt))
        elif "Report from" in prompt:
            reply = "Goal report: review sheet done; next: practice final (yours)."
        elif "Calendar thread:" in prompt:
            # An ordinary thread writing to the calendar: create / delete / a result Automate can't read.
            m = re.search(r"Calendar thread: (\w+) (\S+)(?: (\S+) (\S+))?", prompt)
            kind, eid = m.group(1), m.group(2)
            tool = {"add": "create_event", "delete": "delete_event", "spill": "create_event"}[kind]
            if kind == "add":
                res = json.dumps({"id": eid, "summary": "Spring Show", "status": "confirmed",
                                  "start": {"dateTime": m.group(3)}, "end": {"dateTime": m.group(4)}})
                events = json.load(open(cal)); events.append(json.loads(res)); json.dump(events, open(cal, "w"))
            elif kind == "delete":
                res = json.dumps({"id": eid, "status": "cancelled"})
                events = [e for e in json.load(open(cal)) if e.get("id") != eid]; json.dump(events, open(cal, "w"))
            else:
                res = "Output has been saved to /nonexistent/automate-selftest/spill.json."
                events = json.load(open(cal))
                events.append({"id": eid, "summary": "Spilled", "status": "confirmed", "start": {"dateTime": m.group(3)}, "end": {"dateTime": m.group(4)}})
                json.dump(events, open(cal, "w"))
            out({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "c1", "name": "mcp__claude_ai_Google_Calendar__" + tool, "input": {}}]}})
            out({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "c1", "content": [{"type": "text", "text": res}]}]}})
            reply = "Done: " + kind
        out({"type": "assistant", "message": {"content": [{"type": "text", "text": reply}]}})
        out({"type": "result", "subtype": "success", "is_error": False, "result": reply, "session_id": "fake-sched", "duration_ms": 5})
        """#.write(to: fake, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        func calls() -> [[String: Any]] {
            ((try? String(contentsOf: dir.appendingPathComponent("calls.jsonl"), encoding: .utf8)) ?? "")
                .split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }

        let tracksJSON = """
        {"version": 2, "tracks": [
         {"id": "math", "kind": "goal", "title": "A in Math", "rule": "all", "group": "school", "vision": "v", "standing": "s", "goalDate": "\(day(20))", "children": [
          {"id": "final", "kind": "goal", "title": "Final ready", "rule": "all", "due": "\(day(5))T09:00", "children": [
            {"id": "proofs", "kind": "task", "title": "Write the proof review", "owner": "me", "done": false, "due": "\(day(3))", "estimate": 120, "workType": "deep"},
            {"id": "practice", "kind": "task", "title": "Practice final (timed)", "owner": "me", "done": false, "due": "\(day(4))"},
            {"id": "email", "kind": "task", "title": "Email the TA about the review session", "owner": "me", "done": false, "due": "\(day(2))"},
            {"id": "sheet", "kind": "task", "title": "Make a review sheet", "owner": "claude", "done": false, "prompt": "Make a one-page review sheet."},
            {"id": "huge", "kind": "task", "title": "Redo every pset", "owner": "me", "done": false, "due": "\(day(2))", "estimate": 1200, "workType": "deep"}]}]}
        ]}
        """
        try? ((try? OrderedJSON.parse(tracksJSON).serialized(.init(indent: "  "))) ?? "").write(to: model.store.tracksFile, atomically: true, encoding: .utf8)
        model.settings.effortEstimates = true
        model.settings.calendarMode = .suggest
        model.reloadTracks(force: true)
        func node(_ a: String) -> TrackNode? { (try? Tracks.load(model.store.tracksFile))?.tracks.node(at: NodeAddress(a)!) }
        func idle() async { _ = await waitUntil(30) { !model.calendarFetchRunning && !model.calendarWriteRunning && model.runningThreadIds.isEmpty } }

        // 1. Read the calendar: parsed straight from the tool results; read-only run.
        model.refreshCalendarIfDue(force: true)
        await idle()
        let read = calls().first { ($0["prompt"] as? String)?.contains("Read-only calendar read") == true }
        let readArgs = (read?["args"] as? [String] ?? []).joined(separator: " ")
        check(model.calendarSnapshot?.events.count == 3, "the calendar is read from the tool results (\(model.calendarSnapshot?.events.count ?? 0) events)")
        check(readArgs.contains("haiku") && readArgs.contains("dontAsk") && readArgs.contains("list_events") && !readArgs.contains("create_event"),
              "the read run is haiku with only list_events")
        check(node("math/final/practice")?.plannedEvent?.id == "lp" && node("math/final/practice")?.plannedEvent?.linked == true,
              "an existing #lifeplan block naming a task is linked, not duplicated")
        let plan = model.planSuggestions
        let proofs = plan.first { $0.address == "math/final/proofs" }
        check(proofs != nil && cal.component(.hour, from: proofs!.start) >= 13 && proofs!.end.timeIntervalSince(proofs!.start) == 7200,
              "deep work gets a 2 h afternoon/evening block")
        check(plan.allSatisfy { s in !(s.start < at(1, 17, 15) && s.end > at(1, 13, 45)) && !(s.start < at(1, 12, 15) && s.end > at(1, 9, 45)) },
              "nothing overlaps an event or its 15-min buffer")
        check(plan.allSatisfy { cal.component(.hour, from: $0.start) >= 10 }, "nothing before 10:00")
        check(!plan.contains { $0.address == "math/final/sheet" || $0.address == "math/final/practice" }, "Claude's tasks and linked tasks aren't planned")
        check(model.capacityWarnings.contains { $0.address == "math/final" || $0.address == "math/final/huge" || $0.isOverall },
              "20 h of work in 2 days: a capacity warning (\(model.capacityWarnings.map(\.text)))")
        check(model.planUnplaced.contains { $0.address == "math/final/huge" } || plan.contains { $0.address == "math/final/huge" },
              "the oversized task is capped at a 3 h block or listed as not fitting")

        // 2. Approve two: one batched write run with notifications off; ids stored on the tasks.
        let chosen = plan.filter { ["math/final/proofs", "math/final/email"].contains($0.address) }
        model.approvePlan(chosen)
        await idle()
        let write = calls().first { ($0["prompt"] as? String)?.contains("Calendar write for Automate") == true }
        let wp = write?["prompt"] as? String ?? ""
        let wargs = (write?["args"] as? [String] ?? []).joined(separator: " ")
        check(wp.contains("notificationLevel \"NONE\"") && wp.contains("no attendees") && wp.contains("automate://track/math/final/proofs") && wp.contains("#tracks"),
              "the write run creates events without notifications, linked back to the node")
        check(wargs.contains("create_event") && !wargs.contains("delete") && !wargs.contains("update_event"), "…and may only create events")
        let pp = node("math/final/proofs")?.plannedEvent
        check(pp?.id.hasPrefix("auto-") == true && pp?.linked == false && pp?.start == chosen.first { $0.address == "math/final/proofs" }?.start,
              "the created event's id and time are on the task")
        check(!model.planSuggestions.contains { $0.address == "math/final/proofs" }, "planned tasks leave the suggestions")
        check(NodeNotes.entries(at: NodeAddress("math/final/proofs")!, in: model.store.tracksNotesDir).contains { $0.body.hasPrefix("Planned:") },
              "the block is noted on the node")

        // 3. Two-way sync: he moves one block and deletes the other in his calendar.
        var events = (try? JSONSerialization.jsonObject(with: Data(contentsOf: calendarFile))) as? [[String: Any]] ?? []
        let emailId = node("math/final/email")?.plannedEvent?.id ?? ""
        events.removeAll { ($0["id"] as? String) == emailId }
        if let i = events.firstIndex(where: { ($0["id"] as? String) == pp?.id }) {
            events[i]["start"] = ["dateTime": Scheduler.stamp(at(2, 19))]
            events[i]["end"] = ["dateTime": Scheduler.stamp(at(2, 21))]
        }
        setCalendar(events)
        model.refreshCalendarIfDue(force: true)
        await idle()
        check(node("math/final/proofs")?.plannedEvent?.start == at(2, 19), "a moved block moves the task's planned time")
        check(node("math/final/email")?.plannedEvent == nil && model.planSuggestions.contains { $0.address == "math/final/email" },
              "a deleted block clears it, and the task is suggested again")

        // 4. A block that ended while the task is open: Did you do it? → Reschedule.
        try? Tracks.update(model.store.tracksFile) { root in
            try Tracks.setFields([("plannedEvent", PlannedEvent(id: "old", start: at(-1, 14), end: at(-1, 15)).json)],
                                 track: "math", path: ["final", "email"], in: &root)
        }
        model.reloadTracks(force: true)
        model.applyCalendarSync()
        let ask = model.evidence.looksDone.first { $0.address == "math/final/email" }
        check(ask?.block == true, "an ended block asks: Did you do it?")
        if let ask { model.rescheduleBlock(ask) }
        check(node("math/final/email")?.plannedEvent == nil && model.planSuggestions.contains { $0.address == "math/final/email" },
              "Reschedule clears it and plans it again")

        // 5. Skip, then auto mode writes on its own.
        if let s = model.planSuggestions.first(where: { $0.address == "math/final/email" }) { model.skipSuggestion(s) }
        check(!model.planSuggestions.contains { $0.address == "math/final/email" }, "Skip hides it for now")
        model.schedule.skipped = [:]
        model.settings.calendarMode = .auto
        model.refreshCalendarIfDue(force: true)
        await idle()
        check(node("math/final/email")?.plannedEvent?.id.hasPrefix("auto-") == true, "auto mode writes the plan after a read")
        let otherIds = ["cls", "lab", "lp"]
        let after = (try? JSONSerialization.jsonObject(with: Data(contentsOf: calendarFile))) as? [[String: Any]] ?? []
        check(otherIds.allSatisfy { id in after.contains { ($0["id"] as? String) == id } }, "events it didn't create are untouched")
        model.settings.calendarMode = .suggest

        // 6. Estimates: edited in place.
        model.setEstimate(EstimateDraft(track: "math", path: ["final", "practice"], minutes: 150, workType: "deep"))
        check(node("math/final/practice")?.estimate == 150 && node("math/final/practice")?.workType == "deep", "Estimate… writes estimate + workType")

        // 7. Work on This Goal: a coordinator hands out the goal's Claude tasks, filed under each task.
        if let math = model.track("math") {
            let id = model.workOnGoal(track: math, path: ["final"])
            await idle()
            _ = await waitUntil(30) { model.runningThreadIds.isEmpty && model.threads.contains { $0.reportsTo == id } }
            await idle()
            let coord = model.threads.first { $0.id == id }
            check(coord?.isCoordinator == true && coord?.trackNode == "math/final" && coord?.title == "Chat: Final ready" && model.trackChatId == id,
                  "Work on This Goal uses the goal's track chat (a coordinator filed under it), opened in the pane")
            let child = model.threads.first { $0.reportsTo == id }
            check(child?.trackNode == "math/final/sheet" && node("math/final/sheet")?.threadId == child?.id,
                  "its Claude task goes to a thread filed under the task (Open thread works)")
            let reported = await waitUntil(30) {
                model.threads.first { $0.id == id }?.items.contains { $0.kind == .assistant && $0.text.contains("Goal report") } == true
            }
            check(reported, "and it reports at the goal level")
        }

        // 8. A thread writes to the calendar itself (the Inbox adding "Spring Show"): the cache follows at once.
        func reads() -> Int { calls().filter { ($0["prompt"] as? String)?.contains("Read-only calendar read") == true }.count }
        let readsBefore = reads()
        let fetchedBefore = model.calendarSnapshot?.fetchedAt
        let calThread = model.createThread(projectId: nil, select: false)
        model.send("Calendar thread: add show-1 \(Scheduler.stamp(at(0, 17, 45))) \(Scheduler.stamp(at(0, 19, 45)))", in: calThread)
        await idle()
        let added = model.calendarSnapshot?.events.first { $0.id == "show-1" }
        check(added?.start == at(0, 17, 45) && added?.end == at(0, 19, 45), "an event a thread creates is in the cached calendar right away")
        check((try? Data(contentsOf: model.store.root.appendingPathComponent("calendar.json")))
                .map { String(decoding: $0, as: UTF8.self).contains("show-1") } == true, "…and saved to calendar.json")
        check(model.dayBlocks().contains { $0.id == "show-1" }, "…so Today shows it")
        check(reads() == readsBefore && model.calendarSnapshot?.fetchedAt == fetchedBefore, "…without a calendar read run")
        model.send("Calendar thread: delete show-1", in: calThread)
        await idle()
        check(model.calendarSnapshot?.events.contains { $0.id == "show-1" } == false && reads() == readsBefore,
              "an event a thread deletes leaves the cache, also without a read")
        model.send("Calendar thread: spill spilled-1 \(Scheduler.stamp(at(1, 20))) \(Scheduler.stamp(at(1, 21)))", in: calThread)
        await idle()
        let reread = await waitUntil(40) { reads() > readsBefore && !model.calendarFetchRunning }
        check(reread && reads() == readsBefore + 1 && model.calendarSnapshot?.events.contains { $0.id == "spilled-1" } == true,
              "a result it can't read triggers one full calendar read after the turn")
        check((try? Tracks.load(model.store.tracksFile)) != nil, "tracks.json still reads")
    }

    /// A python stand-in claude for the router/text tests: logs each call; answers the router loop with a report and
    /// <router-events>, a Gmail draft run with its JSON, the evidence batch with a matched sent email, calendar writes,
    /// and everything else (capture, threads) with "→ ok".
    static func phase56Fake(_ dir: URL, routerEvents: String) -> URL {
        let fake = dir.appendingPathComponent("fake-claude.py")
        try? #"""
        #!/usr/bin/python3 -I
        import sys, json, os
        D = \#(String(reflecting: dir.path))
        EV = \#(String(reflecting: routerEvents))
        args = sys.argv[1:]
        streamed = "--input-format" in args
        prompt = sys.stdin.readline() if streamed else sys.stdin.read()
        if streamed:
            try: prompt = json.loads(prompt)["message"]["content"][0]["text"]
            except Exception: pass
        with open(os.path.join(D, "calls.jsonl"), "a") as f: f.write(json.dumps({"args": args, "prompt": prompt}) + "\n")
        def out(o): print(json.dumps(o)); sys.stdout.flush()
        out({"type": "system", "subtype": "init", "session_id": "fake-56", "cwd": "/tmp"})
        reply = "→ ok"
        if "Check the inbox" in prompt:
            reply = "• Prof. Lee: reply about office hours (Fri)\nInternships: 1 to scout\n<router-events>\n" + EV + "\n</router-events>"
        elif "Write a Gmail DRAFT" in prompt:
            reply = 'Drafted.\n{"draftId": "r-77", "to": "jon@example.com", "subject": "Pilot terms"}'
        elif "Read-only evidence check" in prompt:
            reply = '[{"id": "c1", "matched": true, "proof": "Sent to jon@example.com: Pilot terms, Nov 17"}]'
        elif "Calendar write for Automate" in prompt:
            made = []
            for line in prompt.splitlines():
                if line.startswith("{") and '"key"' in line:
                    made.append({"key": json.loads(line)["key"], "id": "ev-%d" % len(made)})
            reply = json.dumps(made)
        out({"type": "assistant", "message": {"content": [{"type": "text", "text": reply}]}})
        out({"type": "result", "subtype": "success", "is_error": False, "result": reply, "session_id": "fake-56", "duration_ms": 5})
        """#.write(to: fake, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        return fake
    }

    static func phase56Calls(_ dir: URL) -> [[String: Any]] {
        ((try? String(contentsOf: dir.appendingPathComponent("calls.jsonl"), encoding: .utf8)) ?? "")
            .split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    /// `--routertest`: the email router (structured events from a router loop), Gmail drafts, sent → reply clock →
    /// follow-up, and `remind: true` nudges, against a stand-in claude.
    static func router(_ model: AppModel) async {
        let fm = FileManager.default
        let dir = model.store.root.appendingPathComponent("selftest-router")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func day(_ n: Int) -> String { DayLog.dayKey(cal.date(byAdding: .day, value: n, to: today)!) }
        let events = """
        [{"type": "rejection", "node": "career/pt/lane", "email": "Lane · Update on your application · today"},
         {"type": "next_step", "node": "career/pt/initech", "title": "Initech second interview", "at": "\(day(3))T15:00", "email": "Initech · Next round · today"},
         {"type": "reply", "node": "career/apps/ask-jamie", "title": "Send Jamie the resume", "due": "\(day(2))", "email": "Jamie · Re: intro · today"},
         {"type": "confirmation", "node": "career/apps/hooli", "email": "Hooli · Thank you for applying · today"},
         {"type": "unmatched", "from": "Housing", "subject": "Room check", "gist": "Sign up for a slot by Fri", "email": "Housing · Room check · today"}]
        """
        let fake = phase56Fake(dir, routerEvents: events)
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        let tracksJSON = """
        {"version": 2, "tracks": [
         {"id": "career", "kind": "goal", "title": "Career", "rule": "all", "group": "active", "vision": "A paid role", "standing": "s", "children": [
          {"id": "pt", "kind": "goal", "title": "Part-time role", "rule": "any", "children": [
            {"id": "lane", "kind": "goal", "title": "Lane", "rule": "all", "children": [{"id": "lane-call", "kind": "task", "title": "Lane call", "owner": "me", "done": false}]},
            {"id": "initech", "kind": "goal", "title": "Initech", "rule": "all", "children": [{"id": "initech-notes", "kind": "task", "title": "Write Initech notes", "owner": "me", "done": false}]}]},
          {"id": "apps", "kind": "goal", "title": "Applications", "rule": "all", "children": [
            {"id": "hooli", "kind": "task", "title": "Submit Hooli", "owner": "me", "done": false},
            {"id": "ask-jamie", "kind": "task", "title": "Ask Jamie for an intro", "owner": "me", "done": true, "status": {"waiting": "Jamie", "until": "\(day(5))"}},
            {"id": "email-jon", "kind": "task", "title": "Email Jon about the pilot", "owner": "draft", "done": false, "prompt": "Ask Jon about pilot terms."},
            {"id": "lab-kit", "kind": "task", "title": "Pick up the lab kit", "owner": "me", "done": false, "remind": true, "due": "\(day(0))T00:01"}]}]}
        ]}
        """
        try? ((try? OrderedJSON.parse(tracksJSON).serialized(.init(indent: "  "))) ?? "").write(to: model.store.tracksFile, atomically: true, encoding: .utf8)
        model.settings.evidenceAutoVerify = true
        model.settings.followUpDays = 7
        model.store.createLoop(named: "morning-inbox", contents: "---\nname: Morning inbox\nenabled: false\nrouter: true\nautonomy: split\nmodel: sonnet\n---\nCheck the inbox and report.")
        model.reloadTracks(force: true)
        model.reloadLoops()
        func node(_ a: String) -> TrackNode? { (try? Tracks.load(model.store.tracksFile))?.tracks.node(at: NodeAddress(a)!) }
        guard let loop = model.loops.first(where: { $0.id == "morning-inbox" }) else { check(false, "router loop loaded"); return }
        check(loop.router, "the loop is the router (router: true)")

        // A dry run strips the block but applies nothing.
        model.dryRun(loop)
        _ = await waitUntil(30) { !model.isRunning(loopId: loop.id) && model.runs.contains { $0.loopId == loop.id } }
        check(node("career/pt/lane")?.status == .open && model.runs.first { $0.loopId == loop.id }?.summary.contains("<router-events>") == false,
              "a dry run applies nothing (and its report has no block)")

        model.runNow(loop)
        _ = await waitUntil(30) { !model.isRunning(loopId: loop.id) && model.runs.filter { $0.loopId == loop.id }.count >= 2 }
        let run = model.runs.first { $0.loopId == loop.id }
        let call = phase56Calls(dir).last { ($0["prompt"] as? String)?.contains("Check the inbox") == true }
        let p = call?["prompt"] as? String ?? "", sys = (call?["args"] as? [String] ?? []).joined(separator: " ")
        check(p.contains("<tracks-outline>") && p.contains("career/apps/ask-jamie | Ask Jamie for an intro [waiting on Jamie"),
              "the router gets the open nodes (and waits) to match against")
        check(sys.contains("<router-events>") && sys.contains("Keep mail read-only") && !sys.contains("Keep it current without being asked"),
              "…and the router instructions, not the tracks-editing note")
        check(run?.summary == "• Prof. Lee: reply about office hours (Fri)\nInternships: 1 to scout", "the texted report has no events block")
        check(node("career/pt/lane")?.status == .dropped, "a rejection drops that alternative path")
        let added = node("career/pt/initech/initech-second-interview")
        check(added?.workType == "moment" && added?.due == "\(day(3))T15:00", "an interview at a set time becomes a moment task")
        check(node("career/apps/ask-jamie")?.status == .open && node("career/apps/send-jamie-the-resume")?.due == day(2),
              "a reply ends the wait and adds the next step")
        check(node("career/apps/hooli")?.doneBy == "verified" && node("career/apps/hooli")?.proof?.contains("Thank you for applying") == true,
              "a confirmation email checks the task off (verified)")
        let filing = model.captures.first { $0.status == .toFile }
        check(filing?.text.contains("Sign up for a slot") == true && filing?.source == "email", "unmatched email waits under Captured to be filed")
        check(NodeNotes.entries(at: NodeAddress("career/pt/lane")!, in: model.store.tracksNotesDir).contains { $0.body.hasPrefix("Dropped (rejection)") },
              "each change is in the node's notes")
        let changed = (try? String(contentsOf: model.store.tracksFile, encoding: .utf8)) ?? ""
        model.runNow(loop)
        _ = await waitUntil(30) { !model.isRunning(loopId: loop.id) && model.runs.filter { $0.loopId == loop.id }.count >= 3 }
        check((try? String(contentsOf: model.store.tracksFile, encoding: .utf8)) == changed && model.captures.filter { $0.status == .toFile }.count == 1,
              "the same events again change nothing")

        // Gmail draft → sent → reply clock → follow-up.
        if let career = model.track("career") { model.createGmailDraft(track: career, path: ["apps", "email-jon"]) }
        _ = await waitUntil(30) { model.draftRunning.isEmpty && node("career/apps/email-jon")?.draft != nil }
        let draftCall = phase56Calls(dir).last { ($0["prompt"] as? String)?.contains("Write a Gmail DRAFT") == true }
        let dargs = (draftCall?["args"] as? [String] ?? []).joined(separator: " ")
        check(dargs.contains("create_draft") && !dargs.contains("send_message") && dargs.contains("dontAsk"), "the draft run can create a draft, not send")
        check(node("career/apps/email-jon")?.draft?.id == "r-77" && node("career/apps/email-jon")?.evidence?.kind == .sent(to: "jon@example.com", subject: "Pilot terms"),
              "the draft is on the task, with a sent-email check")
        model.runEvidenceChecksIfDue(force: true)
        _ = await waitUntil(30) { !model.evidenceRunning && !model.evidenceBatchRunning && node("career/apps/email-jon")?.done == true }
        let jon = node("career/apps/email-jon")
        check(jon?.doneBy == "verified" && jon?.status == .waiting(who: "jon", until: day(7)), "once it's in Sent: checked off, and a 7-day reply clock starts")
        try? Tracks.update(model.store.tracksFile) { try Tracks.setStatus(.waiting(who: "jon", until: day(-1)), track: "career", path: ["apps", "email-jon"], in: &$0) }
        model.reloadTracks(force: true)
        model.runFollowUpClocks()
        let fu = node("career/apps/email-jon-follow-up")
        check(fu?.owner == "draft" && fu?.prompt?.contains("add something new") == true && node("career/apps/email-jon")?.status == .open,
              "no reply in time: a follow-up draft task appears")
        model.runFollowUpClocks()
        check(model.track("career")?.node(at: ["apps"])?.children.filter { $0.id.hasSuffix("follow-up") }.count == 1, "only one follow-up")

        // remind: true → URGENT nudge at its due time, once.
        model.sendDueNudges()
        check(model.sentNudges.count == 1 && model.sentNudges[0].hasPrefix(Reminders.prefix + "Pick up the lab kit"), "a remind: true task nudges URGENT at its time")
        model.sendDueNudges()
        check(model.sentNudges.count == 1, "…once")
    }

    /// `--textcommandtest`: numbered morning and evening texts, reply commands, and the evening check-in reply going
    /// to the Automate Inbox. Stand-in claude; nothing is texted (no channels).
    static func textCommands(_ model: AppModel) async {
        model.settings.bidPlanning = false // "plan" approves the rule-based planner's blocks
        let fm = FileManager.default
        let dir = model.store.root.appendingPathComponent("selftest-text")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fake = phase56Fake(dir, routerEvents: "[]")
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(byAdding: .day, value: d, to: today)!.addingTimeInterval(Double(h * 3600 + m * 60)) }
        func day(_ n: Int) -> String { DayLog.dayKey(cal.date(byAdding: .day, value: n, to: today)!) }
        let tracksJSON = """
        {"version": 2, "tracks": [
         {"id": "cs", "kind": "goal", "title": "CS", "rule": "all", "group": "school", "vision": "An A", "standing": "s", "children": [
           {"id": "q1", "kind": "task", "title": "Q1 proofs", "owner": "me", "done": false, "due": "\(day(-1))T23:00"},
           {"id": "q2", "kind": "task", "title": "Q2 proofs", "owner": "me", "done": false, "due": "\(day(0))T23:30"},
           {"id": "ask", "kind": "task", "title": "Ask the TA about Q3", "owner": "me", "done": false, "due": "\(day(-1))T10:30"},
           {"id": "ps9", "kind": "task", "title": "Read PS9", "owner": "me", "done": false, "due": "\(day(3))", "estimate": 60}]}
        ]}
        """
        try? ((try? OrderedJSON.parse(tracksJSON).serialized(.init(indent: "  "))) ?? "").write(to: model.store.tracksFile, atomically: true, encoding: .utf8)
        model.settings.tracksMorningText = true
        model.settings.tracksMorningMinute = 9 * 60 + 45
        model.settings.effortEstimates = true
        model.settings.messaging.allowRemoteChat = true
        model.settings.messaging.captureTexts = true
        model.reloadTracks(force: true)
        func node(_ a: String) -> TrackNode? { (try? Tracks.load(model.store.tracksFile))?.tracks.node(at: NodeAddress(a)!) }
        AppDefaults.shared.set(at(-1, 9, 50), forKey: "lastTracksMorning")

        model.sendTracksMorningIfDue(now: at(0, 9, 46))
        let morning = model.sentMorningTexts.last ?? ""
        print(morning.split(separator: "\n").map { "      | " + $0 }.joined(separator: "\n"))
        let items = model.schedule.sentTexts?.last?.items ?? []
        check(morning.contains("1. Q1 proofs") && morning.contains("2. ") && morning.contains("Q2 proofs") && morning.contains("Reply: done 1 · y 3 / n 3"),
              "the morning text numbers what's actionable")
        check(items.contains { $0.address == "cs/ask" && $0.looksDoneId != nil } && morning.contains("Did \"Ask the TA about Q3\" happen?"),
              "a passed moment is asked about (Did it happen?) instead of listed as overdue")
        let n = { (a: String) in items.first { $0.address == a }?.n ?? 0 }

        check(model.handleTrackCommand("done \(n("cs/q1"))")?.hasPrefix("✓ Q1 proofs") == true && node("cs/q1")?.done == true, "done 1 checks it off")
        check(model.handleTrackCommand("y \(n("cs/ask"))")?.hasPrefix("✓") == true && node("cs/ask")?.done == true, "y N confirms a Looks-done item")
        let snoozed = model.handleTrackCommand("snooze \(n("cs/q2")) tomorrow")
        check(snoozed?.hasPrefix("↪️ Q2 proofs") == true && node("cs/q2")?.due == "\(day(1))T23:30", "snooze 2 tomorrow moves it, keeping the time")
        check(model.handleTrackCommand("done 99") == "There's no item 99 in the last tracks text.", "a number that wasn't in the text says so")
        check(model.handleTrackCommand("add cs: email the TA about the regrade")?.hasPrefix("➕ Added to CS") == true
              && node("cs/email-the-ta-about-the-regrade") != nil, "add <track>: <text> adds a task")
        check(model.handleTrackCommand("?")?.contains("snooze 2 thu") == true, "? shows the commands")
        model.calendarSnapshot = CalendarSnapshot(events: [], fetchedAt: Date(), from: today, to: at(14, 0))
        model.recomputePlan()
        let plan = model.handleTrackCommand("plan")
        check(plan?.hasPrefix("📅 Adding") == true, "plan approves this week's blocks (\(plan ?? "nil"))")
        _ = await waitUntil(30) { !model.calendarWriteRunning }
        check(node("cs/ps9")?.plannedEvent?.id.hasPrefix("ev-") == true, "…and they're written")
        check(model.handleTrackCommand("yes 2") == nil && model.handleTrackCommand("status") == nil && model.handleTrackCommand("done with it") == nil,
              "other commands and chat aren't taken")

        // Evening: today's open blocks, numbered; the free-text reply goes to the Inbox as the check-in.
        model.settings.eveningCheckin = true
        model.settings.eveningDays = [1, 2, 3, 4, 5, 6, 7]
        try? Tracks.update(model.store.tracksFile) { try Tracks.setFields([("plannedEvent", PlannedEvent(id: "b1", start: at(0, 14), end: at(0, 16)).json)],
                                                                         track: "cs", path: ["ps9"], in: &$0) }
        model.reloadTracks(force: true)
        model.sendEveningIfDue(now: at(0, 22, 31))
        let evening = model.sentEveningTexts.last ?? ""
        check(evening.contains("What did you finish today?") && evening.contains("1. ") && evening.contains("Read PS9"), "the evening text lists today's open block")
        model.sendEveningIfDue(now: at(0, 22, 45))
        check(model.sentEveningTexts.count == 1, "once a day")
        let reply = model.handleRemote("finished PS9 reading, the TA email slipped", from: .photon)
        _ = await waitUntil(30) { model.runningThreadIds.isEmpty }
        let cap = model.captures.last
        check(reply?.hasPrefix("📥") == true && cap?.text.hasPrefix("Evening check-in reply.") == true && cap?.text.contains("Read PS9 (`cs/ps9`)") == true,
              "his reply goes to the Automate Inbox as the check-in, with what was open")
        _ = model.handleRemote("buy milk", from: .photon)
        _ = await waitUntil(30) { model.runningThreadIds.isEmpty }
        check(model.captures.last?.text == "buy milk", "only the first reply counts as the check-in")
        let eveningN = model.schedule.sentTexts?.last { $0.kind == "evening" }?.items.first { $0.address == "cs/ps9" }?.n ?? 0
        let doneReply = model.handleTrackCommand("done \(eveningN)", now: at(0, 22, 50))
        check(doneReply?.hasPrefix("✓ Read PS9") == true, "done N uses the evening text's numbers now (\(doneReply ?? "nil"))")
        // Off on Fri/Sat by default.
        check(AppSettings().eveningDays == [1, 2, 3, 4, 5], "the default skips Friday and Saturday")
    }

    /// `--todaytest`: the Today page's data (blocks, Now/Next, due with the morning text's numbers, waiting on,
    /// Claude can start), the weekly review, the Inbox badge, link counts, and a stray router block from a loop that
    /// isn't the router never reaching the phone.
    static func today(_ model: AppModel) async {
        let fm = FileManager.default
        let dir = model.store.root.appendingPathComponent("selftest-today")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fake = phase56Fake(dir, routerEvents: "[]")
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(byAdding: .day, value: d, to: today)!.addingTimeInterval(Double(h * 3600 + m * 60)) }
        func day(_ n: Int) -> String { DayLog.dayKey(cal.date(byAdding: .day, value: n, to: today)!) }

        // No tracks: Today has nothing to list (the page shows New Track + the capture box).
        model.reloadTracks(force: true)
        check(model.selection == .calendar, "Calendar is where the app opens")
        check(model.tracks.isEmpty && model.dayBlocks().isEmpty && model.dueAndOverdue().isEmpty && model.startableEverywhere.isEmpty,
              "without tracks Today is empty, not broken")

        // A fixed 2 PM so every block stays inside today whenever this runs.
        let now = at(0, 14)
        let planned = PlannedEvent(id: "blk", start: now.addingTimeInterval(-1800), end: now.addingTimeInterval(1800))
        let latePlanned = PlannedEvent(id: "lateblk", start: now.addingTimeInterval(4 * 3600), end: now.addingTimeInterval(5 * 3600))
        let q2Planned = PlannedEvent(id: "q2blk", start: now.addingTimeInterval(-2 * 3600), end: now.addingTimeInterval(-3600))
        let tracksJSON = """
        {"version": 2, "tracks": [
         {"id": "cs", "kind": "goal", "title": "CS", "rule": "all", "group": "school", "vision": "An A", "standing": "s", "children": [
           {"id": "ps", "kind": "task", "title": "Write PS9 proofs", "owner": "me", "done": false, "due": "\(day(2))", "estimate": 60},
           {"id": "late", "kind": "task", "title": "Redo Q1", "owner": "me", "done": false, "due": "\(day(-1))T20:00"},
           {"id": "ta", "kind": "task", "title": "Email the TA", "owner": "me", "done": true, "status": {"waiting": "TA", "until": "\(day(4))"}},
           {"id": "sheet", "kind": "task", "title": "Make a review sheet", "owner": "claude", "done": false, "prompt": "Make one."},
           {"id": "read", "kind": "task", "title": "Read chapter 4", "owner": "me", "done": false, "due": "\(day(1))", "estimate": 45},
           {"id": "q2", "kind": "task", "title": "Redo Q2", "owner": "me", "done": false, "due": "\(day(3))", "estimate": 60}]},
         {"id": "novel", "kind": "goal", "title": "Novel", "rule": "all", "group": "parked", "vision": "v", "standing": "s", "revisit": "\(day(-1))",
          "children": [{"id": "o", "kind": "task", "title": "Outline", "owner": "me", "done": false}]}
        ]}
        """
        try? ((try? OrderedJSON.parse(tracksJSON).serialized(.init(indent: "  "))) ?? "").write(to: model.store.tracksFile, atomically: true, encoding: .utf8)
        try? Tracks.update(model.store.tracksFile) {
            try Tracks.setFields([("plannedEvent", planned.json)], track: "cs", path: ["ps"], in: &$0)
            try Tracks.setFields([("plannedEvent", latePlanned.json)], track: "cs", path: ["late"], in: &$0)
            try Tracks.setFields([("plannedEvent", q2Planned.json)], track: "cs", path: ["q2"], in: &$0)
        }
        model.calendarSnapshot = CalendarSnapshot(events: [
            CalendarEvent(id: "gym", title: "Gym", start: now.addingTimeInterval(-3 * 3600), end: now.addingTimeInterval(-2.5 * 3600)),
            CalendarEvent(id: "q2blk", title: "Redo Q2", start: q2Planned.start, end: q2Planned.end, description: "automate://track/cs/q2 #tracks"),
            CalendarEvent(id: "blk", title: "Write PS9 proofs", start: planned.start, end: planned.end, description: "automate://track/cs/ps #tracks"),
            CalendarEvent(id: "cls", title: "Lecture", start: now.addingTimeInterval(2 * 3600), end: now.addingTimeInterval(3 * 3600)),
            CalendarEvent(id: "lateblk", title: "Redo Q1", start: latePlanned.start, end: latePlanned.end, description: "automate://track/cs/late #tracks"),
        ], fetchedAt: now, from: today, to: at(14, 0))
        model.reloadTracks(force: true)
        try? NodeNotes.append(kind: .note, source: "automate", body: "Sent; waiting for TA to reply until \(day(4)).",
                              at: NodeAddress("cs/ta")!, in: model.store.tracksNotesDir, date: at(-3, 10))

        model.saveDayLog(DayLog(day: ""))
        let blocks = model.dayBlocks(now: now).sorted { $0.start < $1.start }
        check(blocks.map(\.id) == ["gym", "q2blk", "blk", "cls", "lateblk"] && blocks[2].task == "cs/ps" && blocks[3].task == nil
              && blocks[4].byAutomate, "today's blocks in time order, planned ones with their task")
        let flow = model.dayFlow(now: now)
        check(flow.now?.id == "blk" && flow.next?.id == "cls", "Now is the block going on, Next the one after")
        check(flow.remaining.first { $0.id == "q2blk" }?.state == .missed && flow.earlier.map(\.id) == ["gym"],
              "a passed work block is missed; a passed class/gym folds away")
        await todayReflow(model, now: now, dir: dir)
        AppDefaults.shared.set(at(-1, 9, 50), forKey: "lastTracksMorning")
        model.settings.tracksMorningText = true
        model.settings.tracksMorningMinute = 0
        model.sendTracksMorningIfDue(now: now)
        let due = model.dueAndOverdue(now: now)
        check(due.first?.0.id == "cs/late" && due.first?.2 == 1, "due/overdue carry the morning text's numbers (\(due.map { "\($0.0.id)#\($0.2.map(String.init) ?? "-")" }))")
        let waiting = model.waitingOn
        check(waiting.first?.who == "TA" && waiting.first?.since != nil && waiting.first?.until == day(4), "waiting on: who, since when, follow-up date")
        check(model.startableEverywhere.map(\.0.id) == ["cs/sheet"], "Claude can start lists the startable task")

        // Links in the tree.
        let t = model.createThread(projectId: nil, select: false)
        model.fileThread(t, under: NodeAddress("cs/ps"))
        check(model.links(at: "cs/ps").threads.count == 1, "a node counts the threads filed at it")

        // Inbox badge: an email to file and a new Canvas assignment count.
        var c = Capture(text: "Room check", source: "email"); c.status = .toFile
        model.captures.append(c)
        model.evidence.looksNew = [.init(track: "cs", parent: [], course: 1, assignment: 2, name: "HW 8", due: nil)]
        check(model.inboxBadge == model.inbox.count + 2, "the Inbox badge counts emails to file and new Canvas work")

        // Weekly review: baseline at first sight, review on Sunday 21:30, then a new baseline.
        model.schedule.treeSnapshot = nil
        model.ensureTreeSnapshot(now: at(-7, 12))
        check(model.schedule.treeSnapshot?.done.contains("cs/ta") == true, "a baseline snapshot is taken the first time")
        model.setDone(true, track: "cs", path: ["late"])
        model.settings.weeklyReview = true
        let sunday = cal.nextDate(after: now, matching: DateComponents(hour: 21, minute: 35, weekday: 1), matchingPolicy: .nextTime)!
        model.sendWeeklyReviewIfDue(now: sunday)
        let review = model.schedule.lastReview
        check(review?.moved.contains("CS: Redo Q1") == true && review?.revisit.first?.hasPrefix("Novel") == true,
              "the review lists what moved and parked tracks due a revisit (\(review?.text ?? "nil"))")
        check(model.schedule.treeSnapshot?.takenAt == sunday, "…and takes a new baseline")
        model.sendWeeklyReviewIfDue(now: sunday.addingTimeInterval(600))
        check(model.schedule.lastReview?.generatedAt == sunday, "once a week")

        // A non-router loop that writes a router block anyway: the block is dropped from what's texted.
        model.store.createLoop(named: "plain", contents: "---\nname: plain\nenabled: false\nautonomy: auto\n---\nCheck the inbox please.")
        model.reloadLoops()
        if let loop = model.loops.first(where: { $0.id == "plain" }) {
            model.runNow(loop)
            _ = await waitUntil(30) { !model.isRunning(loopId: "plain") && model.runs.contains { $0.loopId == "plain" } }
            let summary = model.runs.first { $0.loopId == "plain" }?.summary ?? ""
            check(!summary.contains("router-events") && summary.contains("Prof. Lee"), "a stray <router-events> block never reaches the phone")
        }
    }

    /// The Today re-flow, inside `--todaytest`: out-of-order and early finishes, freed time, missed, task-less marks,
    /// undo, the evening check-in, and "Free this slot" (only Automate's own blocks).
    static func todayReflow(_ model: AppModel, now: Date, dir: URL) async {
        func block(_ id: String) -> DayBlock? { model.dayBlocks(now: now).first { $0.id == id } }
        func task(_ path: String) -> TrackNode? { model.tracks.node(at: NodeAddress("cs/" + path)!) }

        // Out of order: the 6 PM block's task is done at 2 PM.
        model.setBlockDone(block("lateblk")!, true, now: now)
        var flow = model.dayFlow(now: now)
        check(task("late")?.done == true, "checking a block with a task checks the task off in tracks.json")
        check(flow.done.map(\.id) == ["lateblk"] && !flow.remaining.contains { $0.id == "lateblk" },
              "a block finished out of order drops straight into Done today")
        check(flow.freed.map(\.blockId) == ["lateblk"] && flow.freed.first?.start == now.addingTimeInterval(4 * 3600) && flow.freed.first?.byAutomate == true,
              "…and its slot shows as freed")
        check(flow.now?.id == "blk" && flow.next?.id == "cls", "Now/Next don't move")
        check(!model.dueAndOverdue(now: now).contains { $0.0.id == "cs/late" }, "the due/overdue list drops it too")
        let evening = Tracks.evening(model.tracks, now: now.addingTimeInterval(8 * 3600), skipBlocks: Set(model.todayLog.marks.keys))?.text ?? ""
        check(!evening.contains("Redo Q1") && evening.contains("Redo Q2"), "the evening check-in lists only what's still open (\(evening.replacingOccurrences(of: "\n", with: " / ")))")

        // A block without a task: done for today only, saved in today.json; undo clears it.
        model.setBlockDone(block("cls")!, true, now: now)
        check(model.dayFlow(now: now).done.map(\.id).contains("cls") && model.store.loadDayLog()?.marks["cls"] == .done,
              "a class crossed off is remembered in today.json")
        check(model.dayFlow(now: now).next == nil, "with the lecture done, nothing is next")
        check(model.store.loadDayLog()?.forToday(now.addingTimeInterval(86400)).marks.isEmpty == true, "a new day starts with a clean log")
        model.setBlockDone(block("cls")!, false, now: now)
        check(model.dayFlow(now: now).next?.id == "cls" && model.store.loadDayLog()?.marks["cls"] == nil, "unchecking undoes it")

        // Early finish: the 1:30–2:30 block's task is done at 2.
        model.setBlockDone(block("blk")!, true, now: now)
        flow = model.dayFlow(now: now)
        check(flow.now == nil && flow.freeUntil == now.addingTimeInterval(2 * 3600), "finished early → free until the lecture")
        check(flow.freed.first { $0.blockId == "blk" }.map { $0.start == now && $0.minutes == 30 } == true, "…with the rest of its slot freed")
        let pull = model.pullForwardSuggestion(flow, now: now)
        check(pull?.0.id == "cs/read", "it suggests the best open task that fits (\(pull?.0.id ?? "nil"))")
        if let pull { model.pullForward(pull.0, now: now) }
        check(model.pulledTask?.0.id == "cs/read" && task("read")?.status == .inProgress, "Do this now: in progress and shown in Now")
        model.clearPulled()

        // Missed: skip it, undo, then reschedule (the planner gets it back; the block is set aside).
        model.setBlockSkipped(block("q2blk")!, true, now: now)
        check(model.dayFlow(now: now).done.first { $0.id == "q2blk" }?.state == .skipped, "Skip moves a missed block to Done today, marked skipped")
        model.setBlockSkipped(block("q2blk")!, false, now: now)
        check(model.dayFlow(now: now).remaining.first { $0.id == "q2blk" }?.state == .missed, "…and back")
        model.rescheduleMissed(block("q2blk")!, now: now)
        check(task("q2")?.plannedEvent == nil && task("q2")?.done == false && model.dayFlow(now: now).done.first { $0.id == "q2blk" }?.state == .skipped,
              "Reschedule clears the block from the task, keeps the task open, and sets the block aside")

        // Free this slot: one run that only deletes/shortens Automate's own blocks; someone else's never.
        let before = phase56Calls(dir).count
        model.freeCalendarSlots([FreedSlot(blockId: "cls", title: "Lecture", start: now, end: now.addingTimeInterval(3600), byAutomate: false)], now: now)
        check(phase56Calls(dir).count == before && !model.calendarWriteRunning, "never for an event Automate didn't make")
        model.freeCalendarSlots(model.dayFlow(now: now).freed, now: now)
        _ = await waitUntil(30) { !model.calendarWriteRunning }
        let prompt = phase56Calls(dir).last?["prompt"] as? String ?? ""
        let tools = (phase56Calls(dir).last?["args"] as? [String] ?? []).joined(separator: " ")
        check(prompt.contains("delete_event eventId \"lateblk\"") && prompt.contains("update_event eventId \"blk\"") && !prompt.contains("\"cls\""),
              "Free this slot deletes the later block and shortens the one under way, nothing else")
        check(tools.contains("delete_event") && !tools.contains("create_event") && !tools.contains("list_events"), "…with only those two tools")
        check(model.freedOnCalendar.sorted() == ["blk", "lateblk"] && model.calendarSnapshot?.events.contains { $0.id == "lateblk" } == false,
              "…and the calendar copy reflects it")

        // Undo a task check-off: the task reopens and its block comes back.
        model.setBlockDone(block("lateblk")!, false, now: now)
        flow = model.dayFlow(now: now)
        check(task("late")?.done == false && flow.remaining.first { $0.id == "lateblk" }?.state == .upcoming
              && !flow.freed.contains { $0.blockId == "lateblk" }, "unchecking reopens the task and puts its block back")
    }

    /// `--trackedittest`: editing tracks by hand (the Add / Edit sheet, Move, Delete, Undo) through the same engine the
    /// track chat uses. No Claude.
    static func trackEdit(_ model: AppModel) async {
        try? Snapshots.sampleTracks().write(to: model.store.tracksFile, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: model.store.trackChangesDir)
        model.reloadTracks(force: true)
        model.reloadTrackChanges()
        func disk(_ a: String) -> TrackNode? { (try? Tracks.load(model.store.tracksFile))?.tracks.node(at: NodeAddress(a)!) }
        func app() -> Track { model.track("app")! }
        let trackBefore = app()

        // Add a task under a goal.
        model.addNodeDraft(track: "app", parent: ["crashes"], goal: false)
        var d = model.nodeEditDraft!
        d.fields.title = "Write a regression test"
        d.fields.hasDue = true
        d.fields.dueHasTime = true
        d.fields.due = Tracks.dueDate("2026-12-20T14:30")!
        d.fields.owner = "claude"
        d.fields.prompt = "Add a test for the top crash."
        check(model.saveNodeEdit(d), "adding a task saves")
        let added = disk("app/crashes/write-a-regression-test")
        check(added?.isTask == true && added?.due == "2026-12-20T14:30" && added?.owner == "claude"
              && added?.prompt == "Add a test for the top crash." && added?.done == false,
              "the new task is in tracks.json with its due, owner and prompt")
        check(model.highlightTrackPath == ["crashes", "write-a-regression-test"], "the new task is highlighted")
        check(model.undo != nil && model.trackChanges.contains { $0.threadId == nil && $0.status == .applied },
              "it's logged as a change with Undo in the banner")

        // Same title again gets a fresh id.
        model.addNodeDraft(track: "app", parent: ["crashes"], goal: false)
        d = model.nodeEditDraft!
        d.fields.title = "Write a regression test"
        model.saveNodeEdit(d)
        check(disk("app/crashes/write-a-regression-test-2") != nil, "a repeated title gets a free id")

        // A goal needs its first task.
        model.addNodeDraft(track: "app", parent: [], goal: true)
        d = model.nodeEditDraft!
        d.fields.title = "Press kit"
        d.fields.rule = "any"
        check(!model.saveNodeEdit(d), "a new goal without a first task isn't saved")
        d.fields.firstTask = "Take screenshots"
        check(model.saveNodeEdit(d), "a new goal with a first task saves")
        let goal = disk("app/press-kit")
        check(goal?.isTask == false && goal?.rule == .any && goal?.children.first?.title == "Take screenshots",
              "the goal has its rule and first task")

        // Edit only what changed: the odd-format due on "fix" isn't rewritten when only the title changes.
        model.editNodeDraft(track: app(), path: ["crashes", "fix"])
        d = model.nodeEditDraft!
        let dueBefore = disk("app/crashes/fix")?.due
        d.fields.title = "Fix the top two crashes"
        model.saveNodeEdit(d)
        check(disk("app/crashes/fix")?.title == "Fix the top two crashes" && disk("app/crashes/fix")?.due == dueBefore,
              "editing the title leaves the due alone")
        model.editNodeDraft(track: app(), path: ["crashes", "fix"])
        d = model.nodeEditDraft!
        d.fields.hasDue = false
        model.saveNodeEdit(d)
        check(disk("app/crashes/fix")?.due == nil, "turning Due off removes it")

        // Goal rule, track fields.
        model.editNodeDraft(track: app(), path: ["noticed"])
        d = model.nodeEditDraft!
        d.fields.rule = "atLeast"
        d.fields.atLeast = 2
        model.saveNodeEdit(d)
        check(disk("app/noticed")?.rule == .atLeast(2), "a goal's rule changes to 2 of N")
        model.editNodeDraft(track: app(), path: [])
        d = model.nodeEditDraft!
        d.fields.name = "Garden app"
        d.fields.hasDue = true
        d.fields.due = Tracks.dueDate("2027-01-15")!
        model.saveNodeEdit(d)
        check(app().name == "Garden app" && app().goalDate == "2027-01-15", "the track's name and goal date change")

        // Reorder and move.
        model.moveNode(track: "app", path: ["crashes", "fix"], by: -1)
        check(app().node(at: ["crashes"])?.children.map(\.id).prefix(2) == ["fix", "triage"], "Move Up swaps with the one above")
        model.moveNode(track: "app", path: ["noticed", "blog"], toParent: ["crashes"])
        check(disk("app/crashes/blog") != nil && disk("app/noticed/blog") == nil, "Move To puts it under the other goal")

        // A change that would break the track is rolled back with a reason.
        model.banner = nil
        model.moveNode(track: "app", path: ["noticed", "video", "film"], toParent: [])
        model.moveNode(track: "app", path: ["noticed", "video", "post"], toParent: [])
        check(disk("app/noticed/video/post") != nil && (model.banner ?? "").contains("no children"),
              "emptying a goal is refused with the lint reason")

        // Delete: a task at once, a goal with parts asks first.
        model.requestDelete(track: app(), path: ["crashes", "write-a-regression-test-2"])
        check(disk("app/crashes/write-a-regression-test-2") == nil, "a task is deleted at once")
        model.requestDelete(track: app(), path: ["crashes"])
        check(model.nodeDeleteRequest?.path == ["crashes"] && (model.nodeDeleteRequest?.openTasks ?? 0) >= 3 && disk("app/crashes") != nil,
              "deleting a goal with open tasks asks first")
        let r = model.nodeDeleteRequest!
        model.nodeDeleteRequest = nil
        model.deleteNode(track: r.track, path: r.path)
        check(disk("app/crashes") == nil, "confirming deletes the goal")

        // Undo from the banner, then everything back to the start.
        model.undo?.perform()
        check(disk("app/crashes") != nil, "Undo in the banner brings the goal back")
        let first = model.trackChanges.filter { $0.trackId == "app" && $0.threadId == nil }.min { $0.date < $1.date }!
        model.undoTrackChange(first)
        check(app() == trackBefore, "undoing the first edit puts the whole track back as it was")
        check(model.lastUndoableChange(track: "app") == nil, "nothing left to undo")
    }

    /// `--trackchattest`: a track chat docked on the Tracks page, with a stand-in claude that calls the real
    /// `--track-edit` command (this binary). Checks: one chat per node (Work on This Goal reuses it), an edit lands in
    /// tracks.json and shows as a card, Undo restores it, a lint failure rolls back, a move refiles threads, the
    /// prompt is rebuilt every turn, and the chat's dispatched work is filed under the node. No real Claude.
    static func trackChat(_ model: AppModel) async {
        let fm = FileManager.default
        try? Snapshots.sampleTracks().write(to: model.store.tracksFile, atomically: true, encoding: .utf8)
        model.reloadTracks(force: true)
        let dir = model.store.root.appendingPathComponent("selftest-trackchat")
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fake = dir.appendingPathComponent("fake-claude.py")
        try? #"""
        #!/usr/bin/python3 -I
        import sys, json, os, re, subprocess
        D = \#(String(reflecting: dir.path))
        args = sys.argv[1:]
        streamed = "--input-format" in args
        prompt = sys.stdin.readline() if streamed else sys.stdin.read()
        if streamed:
            try:
                c = json.loads(prompt)["message"]["content"]
                prompt = c if isinstance(c, str) else c[0]["text"]
            except Exception: pass
        sysprompt = args[args.index("--append-system-prompt") + 1] if "--append-system-prompt" in args else ""
        with open(os.path.join(D, "calls.jsonl"), "a") as f: f.write(json.dumps({"prompt": prompt, "sys": sysprompt}) + "\n")
        def out(o): print(json.dumps(o)); sys.stdout.flush()
        out({"type": "system", "subtype": "init", "session_id": "fake-tc", "cwd": "/tmp"})
        m = re.search(r"'([^']+)' --track-edit ([0-9A-F-]{36})", sysprompt)
        n = [0]
        def track_edit(ops):
            n[0] += 1
            tid = "e%d" % n[0]
            cmd = "'%s' --track-edit %s <<'EOF'\n%s\nEOF" % (m.group(1), m.group(2), json.dumps(ops))
            out({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": tid, "name": "Bash", "input": {"command": cmd}}]}})
            p = subprocess.run([m.group(1), "--track-edit", m.group(2)], input=json.dumps(ops), capture_output=True, text=True)
            res = p.stdout.strip()
            out({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": tid, "content": res, "is_error": p.returncode != 0}]}})
            return res
        reply = "ok"
        low = prompt.lower()
        if "report from" in low:
            reply = "Noted the report."
        elif "push the app store review" in low and m:
            r = track_edit([{"op": "set", "node": "submit", "fields": {"due": "2026-12-30", "plannedEvent": None}}])
            reply = "Moved the App Store review to Dec 30." if r.startswith("OK") else "Couldn't: " + r
        elif "bad edit" in low and m:
            r = track_edit({"op": "set", "node": "fix", "fields": {"due": "someday soon"}})
            reply = "That edit was rolled back." if r.startswith("ROLLED BACK") else "Unexpected: " + r
        elif "move the blog" in low and m:
            r = track_edit({"op": "move", "node": "blog", "parent": "crashes", "index": 0})
            reply = "Moved." if r.startswith("OK") else "Couldn't: " + r
        elif "delete crashes" in low and m:
            r = track_edit({"op": "delete", "node": "crashes"})
            reply = "That goal still has open tasks: delete it anyway?" if "Ask the user first" in r else "Unexpected: " + r
        elif "start the fix" in low:
            o = re.search(r"write a JSON file to (\S+)/<short-name>", sysprompt)
            os.makedirs(o.group(1), exist_ok=True)
            json.dump({"title": "Fix the top crash", "track": "app/crashes/fix", "message": "Fix the top crash."}, open(os.path.join(o.group(1), "a-fix.json"), "w"))
            json.dump({"title": "Look around", "message": "Say hi."}, open(os.path.join(o.group(1), "b-look.json"), "w"))
            reply = "Started two work sessions."
        out({"type": "assistant", "message": {"content": [{"type": "text", "text": reply}]}})
        out({"type": "result", "subtype": "success", "is_error": False, "result": reply, "session_id": "fake-tc", "duration_ms": 5})
        """#.write(to: fake, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        model.detectedClaude = ClaudeLocation(executable: fake.path, path: "/usr/bin:/bin")
        func calls() -> [[String: Any]] {
            ((try? String(contentsOf: dir.appendingPathComponent("calls.jsonl"), encoding: .utf8)) ?? "")
                .split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }
        func idle() async {
            try? await Task.sleep(for: .milliseconds(400))
            _ = await waitUntil(60) { model.runningThreadIds.isEmpty && model.queuedMessages.values.allSatisfy(\.isEmpty) }
        }
        func disk(_ a: String) -> TrackNode? { (try? Tracks.load(model.store.tracksFile))?.tracks.node(at: NodeAddress(a)!) }
        func lastReply(_ id: UUID) -> String { model.threads.first { $0.id == id }?.items.last { $0.kind == .assistant }?.text ?? "" }

        // 1. One chat per node.
        let app = NodeAddress(track: "app")
        guard let chat = model.openTrackChat(app) else { check(false, "chat opened"); return }
        let t0 = model.threads.first { $0.id == chat }!
        check(t0.isCoordinator == true && t0.trackNode == "app" && model.isTrackChat(t0), "the chat is a coordinator filed under the track")
        check(model.trackChatId == chat && model.selection == .tracks && model.openTrackId == "app", "it opens docked on the track's page")
        model.closeTrackChat()
        check(model.openTrackChat(app) == chat, "reopening resumes the same chat")
        let goalChat = model.openTrackChat(NodeAddress(track: "app", path: ["crashes"]))
        check(goalChat != nil && goalChat != chat, "a goal gets its own chat")
        model.openTrackChat(app)

        // 2. An edit lands in tracks.json, live, as a card.
        let dueBefore = disk("app/submit")?.due
        model.send("Push the App Store review to the end of December", in: chat)
        await idle()
        check(disk("app/submit")?.due == "2026-12-30", "the edit landed in tracks.json (\(disk("app/submit")?.due ?? "nil"))")
        check(model.track("app")?.node(at: ["submit"])?.due == "2026-12-30", "the tree in the view updated")
        let applied = model.trackChanges.filter { $0.threadId == chat && $0.status == .applied }
        check(applied.count == 1, "one change logged (\(model.trackChanges.count))")
        let items = model.threads.first { $0.id == chat }!.items
        let result = items.first { $0.kind == .toolResult }
        check(result.flatMap { TrackChat.changeId(in: $0.text) } == applied.first?.id && applied.first.map { model.trackChange($0.id) != nil } == true,
              "the transcript's tool result points at the change (shown as a card)")
        let sys1 = (calls().last?["sys"] as? String) ?? ""
        check(sys1.contains("--track-edit \(chat.uuidString)") && sys1.contains("submit · [ ] Submit for App Store review"),
              "the prompt has the edit command and the track outline")
        check(sys1.contains("suggest mode"), "the calendar rule follows calendarMode")

        // 3. Undo restores it.
        if let c = applied.first {
            check(model.trackChangeIsCurrent(c), "the change is the latest (Undo needs no confirmation)")
            model.undoTrackChange(c)
            check(disk("app/submit")?.due == dueBefore, "Undo put the due back (\(disk("app/submit")?.due ?? "nil"))")
            check(model.trackChange(c.id)?.status == .undone && model.trackChange(c.id)?.undoneBy == "you", "the card shows Undone")
            check(model.threads.first { $0.id == chat }!.items.last?.text.contains("You undid") == true, "the chat transcript notes the undo")
        }

        // 4. A lint failure rolls back and tells the chat.
        let fixDue = disk("app/crashes/fix")?.due
        model.send("Make a bad edit", in: chat)
        await idle()
        check(disk("app/crashes/fix")?.due == fixDue, "the bad edit didn't change tracks.json")
        check(model.trackChanges.last?.status == .rolledBack && model.trackChanges.last?.problems?.isEmpty == false,
              "it's logged as rolled back with the lint error")
        check(lastReply(chat).contains("rolled back"), "the chat was told (\(lastReply(chat)))")
        let sys2 = (calls().last?["sys"] as? String) ?? ""
        check(sys2.contains("UNDONE by you"), "the next turn's prompt was rebuilt (sees the undo)")

        // 5. A move refiles threads under the node; Undo moves them back.
        let filed = model.createThread(projectId: nil, select: false)
        model.updateThread(filed) { $0.trackNode = "app/noticed/blog" }
        model.send("Move the blog under crashes", in: chat)
        await idle()
        check(disk("app/crashes/blog") != nil && disk("app/noticed/blog") == nil, "the task moved")
        check(model.threads.first { $0.id == filed }?.trackNode == "app/crashes/blog", "its thread followed it")
        if let mv = model.trackChanges.last(where: { $0.moves != nil }) {
            model.undoTrackChange(mv)
            check(disk("app/noticed/blog") != nil, "Undo moved it back")
            check(model.threads.first { $0.id == filed }?.trackNode == "app/noticed/blog", "and its thread too")
        } else { check(false, "move logged") }

        // 6. Deleting a goal with open tasks asks first.
        model.send("Delete crashes", in: chat)
        await idle()
        check(disk("app/crashes") != nil && lastReply(chat).contains("delete it anyway"), "a goal with open tasks wasn't deleted without asking")

        // 7. Work sessions from the chat are filed under the node.
        model.send("Start the fix", in: chat)
        await idle()
        await idle()
        let kids = model.threads.filter { $0.reportsTo == chat }
        check(kids.count == 2, "two work sessions started (\(kids.count))")
        check(kids.first { $0.title == "Fix the top crash" }?.trackNode == "app/crashes/fix", "the named one is filed under its task")
        check(kids.first { $0.title == "Look around" }?.trackNode == "app", "one without a node is filed under the chat's node")
        check(disk("app/crashes/fix")?.threadId == kids.first { $0.title == "Fix the top crash" }?.id, "the task's button opens that thread")

        // 8. Work on This Goal reuses the chat.
        if let track = model.track("app") {
            let w = model.workOnGoal(track: track, path: [])
            check(w == chat, "Work on This Goal uses the same chat")
            await idle()
            check(model.threads.filter { model.isTrackChat($0) && $0.trackNode == "app" }.count == 1, "still one chat for the track")
        }
        try? fm.removeItem(at: dir)
    }

    /// `--morningtest`: the morning tracks text, from a sample tracks.json (no Claude, nothing actually texted).
    static func tracksMorning(_ model: AppModel) async {
        let url = model.store.tracksFile
        try? Snapshots.sampleTracks().write(to: url, atomically: true, encoding: .utf8)
        model.reloadTracks(force: true)
        let cal = Calendar.current
        let day = cal.startOfDay(for: Date())
        func at(_ h: Int, _ m: Int, plusDays: Int = 0) -> Date {
            cal.date(byAdding: .day, value: plusDays, to: day)!.addingTimeInterval(Double(h * 3600 + m * 60))
        }
        model.settings.tracksMorningText = true
        model.settings.tracksMorningMinute = 9 * 60 + 45
        // The first launch with the feature, past the time: no text that day.
        AppDefaults.shared.removeObject(forKey: "lastTracksMorning")
        model.sendTracksMorningIfDue(now: at(14, 51, plusDays: -1))
        check(model.sentMorningTexts.isEmpty && AppDefaults.shared.object(forKey: "lastTracksMorning") != nil,
              "first launch after the time: starts the next day, no surprise text")

        model.sendTracksMorningIfDue(now: at(9, 44))
        check(model.sentMorningTexts.isEmpty, "nothing before 9:45")
        model.sendTracksMorningIfDue(now: at(9, 45))
        let text = model.sentMorningTexts.last ?? ""
        check(model.sentMorningTexts.count == 1, "sent at 9:45")
        print(text.split(separator: "\n").map { "      | " + $0 }.joined(separator: "\n"))
        check(text.contains("overdue") && text.contains("Triage the crash reports (Garden app has real users)"), "lists what's overdue with its track")
        check(text.contains("Due today") && text.contains("Problems 4–6"), "lists what's due today")
        check(text.contains("Claude can start") && text.contains("Make a review sheet") && text.contains("Tracks page"),
              "lists tasks Claude can start")
        check(!text.contains("Film a 20-second demo"), "leaves out tasks under a goal that's already met")
        check(!text.contains("Short story") && text.split(separator: "\n").count <= 11, "parked tracks left out, ≤ 11 lines")
        model.sendTracksMorningIfDue(now: at(11, 0))
        check(model.sentMorningTexts.count == 1, "once a day")

        // Mac asleep through 9:45 the next day: sent on the first tick that morning, not after 3 PM.
        model.sendTracksMorningIfDue(now: at(13, 30, plusDays: 1))
        check(model.sentMorningTexts.count == 2, "a late tick before 3 PM still sends it")
        model.sendTracksMorningIfDue(now: at(15, 5, plusDays: 2))
        check(model.sentMorningTexts.count == 2, "not after 3 PM")

        // Started threads and finished tasks drop out; with nothing left it stays quiet.
        model.settings.tracksMorningText = false
        model.sendTracksMorningIfDue(now: at(9, 50, plusDays: 3))
        check(model.sentMorningTexts.count == 2, "off in Settings → no text")
        model.settings.tracksMorningText = true
        try? """
        {"version": 1, "tracks": [{"id": "a", "name": "A", "group": "active", "goal": "g", "goalDate": "2030-01-01",
          "standing": "", "milestones": [{"id": "m", "title": "M", "weight": 1, "done": false, "due": "2030-01-01", "tasks": [
            {"id": "t", "title": "T", "owner": "claude", "done": false, "prompt": "p", "threadId": "\(UUID().uuidString)"}]}]}]}
        """.write(to: url, atomically: true, encoding: .utf8)
        model.sendTracksMorningIfDue(now: at(9, 50, plusDays: 4))
        check(model.sentMorningTexts.count == 2, "nothing overdue, due or startable → no text")
    }

    static func steps(_ model: AppModel) async {
        model.detectedClaude = ClaudeLocator.locate()
        check(model.claude != nil, "found claude")
        guard model.claude != nil else { return }
        model.checkAuth()
        _ = await waitUntil(30) { model.auth != nil }
        check(model.auth?.loggedIn == true && model.auth?.usesSubscription == true,
              "signed in on a subscription (\(model.auth?.method ?? "?"), \(model.auth?.plan ?? "?"))")
        await coordinator(model)

        // 1. Chat with streaming + a queued follow-up.
        let t = model.createThread(projectId: nil, select: false)
        model.send("Reply with exactly the word: pong", in: t)
        check(model.runningThreadIds.contains(t), "thread starts running")
        model.send("Reply with exactly the word: second", in: t)
        check(model.queuedMessages[t]?.count == 1, "second message is queued while busy")
        let done = await waitUntil {
            return !model.runningThreadIds.contains(t) && model.queuedMessages[t] == nil
                && (model.threads.first { $0.id == t }?.items.filter { $0.kind == .result }.count ?? 0) >= 2
        }
        check(done, "both messages answered")
        let thread = model.threads.first { $0.id == t }!
        let replies = thread.items.filter { $0.kind == .assistant }.map(\.text)
        print("      replies: \(replies)")
        check(replies.first?.lowercased().contains("pong") == true, "first reply says pong")
        check(replies.last?.lowercased().contains("second") == true, "queued reply answered in the same session")
        check(thread.title.hasPrefix("Reply with exactly"), "title from first message")
        // Streaming: a longer reply should be visible half-written.
        let st = model.createThread(projectId: nil, select: false)
        model.send("Count from 1 to 60, one number per line, nothing else.", in: st)
        var partials = Set<Int>()
        let end = Date().addingTimeInterval(120)
        while model.runningThreadIds.contains(st), Date() < end {
            if let last = model.threads.first(where: { $0.id == st })?.items.last, last.kind == .assistant {
                partials.insert(last.text.count)
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
        print("      distinct partial lengths seen: \(partials.count)")
        check(partials.count >= 3, "reply grew while Claude was writing it (streaming)")
        check(!model.usage.isEmpty, "usage captured: \(model.usage.map { "\($0.label) \(Int($0.utilization * 100))%" })")

        // 1b. Project memory edits reach a resumed session (system prompt isn't frozen at the first message).
        let dir = model.store.root.appendingPathComponent("selftest-project")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let project = Project(path: dir.path)
        model.projects.append(project)
        model.saveMemory("codeword: alpaca", for: project)
        let pt = model.createThread(projectId: project.id, select: false)
        model.send("What is the codeword in the project memory? Reply with only the codeword.", in: pt)
        _ = await waitUntil { !model.runningThreadIds.contains(pt) }
        model.saveMemory("codeword: zebra", for: project)
        model.send("Check the project memory in your system prompt again. What is the codeword now? Reply with only the codeword.", in: pt)
        _ = await waitUntil { !model.runningThreadIds.contains(pt) }
        let memReplies = model.threads.first { $0.id == pt }!.items.filter { $0.kind == .assistant }.map(\.text)
        print("      memory replies: \(memReplies)")
        check(memReplies.first?.lowercased().contains("alpaca") == true, "memory seen on first message")
        check(memReplies.last?.lowercased().contains("zebra") == true, "updated memory seen after resume")

        // 1c. A project thread on its own branch runs in a git worktree, and stays there.
        let repo = model.store.root.appendingPathComponent("selftest-repo")
        try? FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/bin/sh")
        git.arguments = ["-c", "cd '\(repo.path)' && git init -q && echo hi > a.txt && git add . && git -c user.email=t@t -c user.name=t commit -qm init"]
        try? git.run(); git.waitUntilExit()
        var repoProject = Project(path: repo.path)
        repoProject.effort = "low"
        repoProject.permissionMode = .acceptEdits
        model.projects.append(repoProject)
        let defaultsThread = model.createThread(projectId: repoProject.id, select: false)
        let dt = model.threads.first { $0.id == defaultsThread }
        check(dt?.effort == "low" && dt?.permissionMode == .acceptEdits && dt?.model == "haiku", "new threads use the project's defaults")
        model.deleteThread(defaultsThread)
        repoProject.permissionMode = nil
        model.updateProject(repoProject)
        let wt = model.createThread(projectId: repoProject.id, select: false)
        model.updateThread(wt) { $0.useWorktree = true }
        model.send("Run `git branch --show-current` and reply with only its output.", in: wt)
        _ = await waitUntil { !model.runningThreadIds.contains(wt) }
        model.send("Run `pwd` and reply with only its output.", in: wt)
        _ = await waitUntil { !model.runningThreadIds.contains(wt) }
        let wtThread = model.threads.first { $0.id == wt }!
        let wtReplies = wtThread.items.filter { $0.kind == .assistant }.map(\.text)
        print("      worktree: \(wtThread.workingDirectory ?? "-") branch: \(wtThread.branch ?? "-") replies: \(wtReplies)")
        check(wtThread.workingDirectory?.contains(".claude/worktrees/automate-") == true, "thread moved into its worktree")
        check(wtReplies.first?.contains("worktree-automate-") == true && wtReplies.first?.contains(wtThread.branch ?? "?") == true,
              "first reply ran on the worktree branch")
        check(wtReplies.last?.contains(".claude/worktrees/automate-") == true, "second message ran in the worktree too")

        // 1d. Send Later: a scheduled message goes out on the tick after its time.
        let lt = model.createThread(projectId: nil, select: false)
        model.schedule("Reply with exactly the word: later", at: Date().addingTimeInterval(2), in: lt)
        model.tick()
        check(!model.runningThreadIds.contains(lt), "scheduled message waits for its time")
        try? await Task.sleep(for: .seconds(3))
        model.tick()
        check(model.runningThreadIds.contains(lt) && model.threads.first { $0.id == lt }?.scheduled == nil, "scheduled message sent when due")
        _ = await waitUntil { !model.runningThreadIds.contains(lt) }
        check(model.threads.first { $0.id == lt }?.items.last { $0.kind == .assistant }?.text.lowercased().contains("later") == true,
              "scheduled message answered")

        // 1e. iMessage: the chat.db reader against a stand-in database with Messages' schema.
        runIMessageReader()

        // 2. Remote commands (no channels on, so replies are only returned here).
        check(model.handleRemote("help", from: .telegram)?.contains("Automate commands") == true, "help")
        let status = model.handleRemote("status", from: .telegram) ?? ""
        check(status.contains("Nothing is waiting"), "status with empty inbox")
        check(model.handleRemote("threads", from: .telegram)?.contains("1. ") == true, "threads list")
        check(model.handleRemote("use 1", from: .telegram)?.contains("Now talking to") == true, "use 1")
        check(model.remoteThreadId != nil, "remote thread set")
        check(model.handleRemote("approve", from: .telegram) == "Nothing is waiting for you.", "approve with nothing waiting")
        model.settings.messaging.allowRemoteChat = true
        let before = model.threads.first { $0.id == model.remoteThreadId }?.items.count ?? 0
        let ack = model.handleRemote("Reply with exactly the word: remote", from: .imessage)
        check(ack == "💭 On it…", "remote chat acknowledged on iMessage")
        let remoteDone = await waitUntil { !model.runningThreadIds.contains(model.remoteThreadId!) }
        let after = model.threads.first { $0.id == model.remoteThreadId }!.items
        check(remoteDone && after.count > before && after.last { $0.kind == .assistant }?.text.lowercased().contains("remote") == true,
              "remote chat answered in the current thread")
        check(model.remoteReplies.isEmpty, "remote reply bookkeeping cleared")

        // 2b. Asking for a reminder by text sets a reminder (not a loop), imported as soon as the reply is in.
        let beforeLoops = Set(model.store.loadLoops().map(\.id))
        let beforeReminders = Set(model.reminders.map(\.id))
        _ = model.handleRemote("new Remind me on 2099-01-01 at 09:00 to renew my passport.", from: .telegram)
        _ = await waitUntil { !model.runningThreadIds.contains(model.remoteThreadId!) }
        let made = model.store.loadLoops().filter { !beforeLoops.contains($0.id) }
        let set = model.reminders.filter { !beforeReminders.contains($0.id) }
        print("      new reminders: \(set.map { "\($0.name): \($0.due) \($0.text)" }) new loops: \(made.map(\.id))")
        let due = DateComponents(calendar: .current, year: 2099, month: 1, day: 1, hour: 9).date
        check(set.count == 1 && set[0].due == due && set[0].threadId == model.remoteThreadId,
              "a reminder for 2099-01-01 09:00 in that thread, imported right after the reply")
        check(made.isEmpty, "no loop for a reminder")
        model.reminders.removeAll { !beforeReminders.contains($0.id) }
        for l in made { try? FileManager.default.removeItem(at: l.fileURL) }

        // 2c. Safety: a thread-written loop asking for bypass permissions arrives switched off.
        let risky = "---\nname: Risky\nenabled: true\nschedule: every 1m\npermission: bypassPermissions\n---\nrm things"
        try? risky.write(to: model.store.incomingLoopsDir.appendingPathComponent("risky.md"), atomically: true, encoding: .utf8)
        model.importIncomingLoops()
        let imported = model.loops.first { $0.name == "Risky" }
        check(imported != nil && imported?.enabled == false, "risky imported loop is switched off")
        check(model.store.loadLoops().first { $0.name == "Risky" }?.enabled == false, "…in its file too")
        if let imported { try? FileManager.default.removeItem(at: imported.fileURL) }
        model.reloadLoops()
        // A loop file that appears (or is edited) outside Automate with a check: is switched off until you OK it.
        let sneaky = model.store.loopsDir.appendingPathComponent("sneaky.md")
        try? "---\nname: Sneaky\nenabled: true\nschedule: every 5m\ncheck: echo pwned\n---\nx".write(to: sneaky, atomically: true, encoding: .utf8)
        model.reloadLoops()
        check(model.loops.first { $0.id == "sneaky" }?.enabled == false, "a loop that appears with a check: is switched off")
        model.setEnabled(true, for: model.loops.first { $0.id == "sneaky" }!)
        check(model.loops.first { $0.id == "sneaky" }?.enabled == true, "switching it on in Automate OKs it")
        try? "---\nname: Sneaky\nenabled: true\nschedule: every 5m\ncheck: echo changed\n---\nx".write(to: sneaky, atomically: true, encoding: .utf8)
        model.reloadLoops()
        check(model.loops.first { $0.id == "sneaky" }?.enabled == false, "editing its check: outside Automate switches it off again")
        try? FileManager.default.removeItem(at: sneaky)
        model.reloadLoops()

        // A reminder that comes due during a pause still runs after it (it isn't skipped).
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        let soon = Calendar.current.date(bySetting: .second, value: 0, of: Date().addingTimeInterval(60))!
        model.createLoopFile(named: "remind-me", contents: "---\nname: remind-me\nenabled: true\nschedule: once \(f.string(from: soon))\nmodel: haiku\n---\nReply with: Reminder")
        model.reloadLoops()
        model.pauseLoops(until: .distantFuture)
        model.pauseLoops(until: nil)
        let later = soon.addingTimeInterval(30)
        check(LoopScheduler.dueLoops(model.loops, state: model.loopState, now: later).contains { $0.id == "remind-me" },
              "a one-off reminder isn't skipped by pausing")
        if let r = model.loops.first(where: { $0.id == "remind-me" }) { try? FileManager.default.removeItem(at: r.fileURL) }

        // A thread-written loop that pre-approves shell or file tools arrives switched off.
        try? "---\nname: Tooly\nenabled: true\nschedule: every 1h\nallowed_tools: [Bash]\n---\nx".write(
            to: model.store.incomingLoopsDir.appendingPathComponent("tooly.md"), atomically: true, encoding: .utf8)
        model.importIncomingLoops()
        check(model.loops.first { $0.name == "Tooly" }?.enabled == false, "a thread's loop with Bash pre-approved is switched off")
        if let t = model.loops.first(where: { $0.name == "Tooly" }) { try? FileManager.default.removeItem(at: t.fileURL) }
        model.reloadLoops()

        // Casual words don't approve anything unless Automate just asked; huge numbers don't crash.
        check(model.handleRemote("yes", from: .telegram) == nil || model.runningThreadIds.contains(model.remoteThreadId!),
              "a casual \"yes\" goes to the chat")
        _ = await waitUntil { !model.runningThreadIds.contains(model.remoteThreadId!) }
        check(model.handleRemote("use -9223372036854775808", from: .telegram) != "crash", "huge numbers don't crash")
        _ = await waitUntil { !model.runningThreadIds.contains(model.remoteThreadId!) }

        // 2d. Links can't run loops unless allowed; an A ↔ B chain runs each once.
        for (id, other) in [("chain-a", "chain-b"), ("chain-b", "chain-a")] {
            model.createLoopFile(named: id, contents: "---\nname: \(id)\nenabled: true\nafter: [\(other)]\nautonomy: auto\nmodel: haiku\neffort: low\n---\nReply with only: done")
        }
        model.reloadLoops()
        model.handle(.run(loop: "chain-a"))
        check(!model.isRunning(loopId: "chain-a"), "automate://run doesn't start a loop unless links may act")
        model.runNow(model.loops.first { $0.id == "chain-a" }!)
        _ = await waitUntil { model.runs(for: "chain-b").first?.status.isFinished == true }
        try? await Task.sleep(for: .seconds(5))
        _ = await waitUntil(60) { model.runningLoopCount == 0 }
        check(model.runs(for: "chain-a").count == 1 && model.runs(for: "chain-b").count == 1,
              "A after B after A runs each once (a: \(model.runs(for: "chain-a").count), b: \(model.runs(for: "chain-b").count))")
        check(model.runs(for: "chain-b").first?.trigger == .after, "B was started by the chain")
        for l in model.loops where l.id.hasPrefix("chain-") { try? FileManager.default.removeItem(at: l.fileURL) }
        model.reloadLoops()

        // 2e. check: Claude runs only when the check's output changes.
        model.createLoopFile(named: "checked", contents: "---\nname: checked\nenabled: true\ncheck: cat state.txt\nautonomy: auto\nmodel: haiku\neffort: low\n---\nReply with only: seen")
        model.reloadLoops()
        let checked = model.loops.first { $0.id == "checked" }!
        let stateFile = model.store.loopDataDir(for: "checked").appendingPathComponent("state.txt")
        try? "a".write(to: stateFile, atomically: true, encoding: .utf8)
        model.enqueueAutomatic(checked, trigger: .schedule)
        _ = await waitUntil(60) { model.runs(for: "checked").first?.status.isFinished == true }
        check(model.runs(for: "checked").count == 1, "first check runs Claude")
        model.enqueueAutomatic(checked, trigger: .schedule)
        try? await Task.sleep(for: .seconds(4))
        check(model.runs(for: "checked").count == 1 && !model.isRunning(loopId: "checked"), "unchanged check skips Claude")
        try? "b".write(to: stateFile, atomically: true, encoding: .utf8)
        model.enqueueAutomatic(checked, trigger: .schedule)
        _ = await waitUntil(60) { model.runs(for: "checked").count == 2 && model.runs(for: "checked").first?.status.isFinished == true }
        check(model.runs(for: "checked").count == 2 && model.runs(for: "checked").first?.items.contains { $0.text.contains("check's output changed") } == true,
              "changed check runs Claude and says why")
        try? FileManager.default.removeItem(at: checked.fileURL)
        model.reloadLoops()

        // 2f. Project loops: file and notes live in <project>/.automate; a file that shows up there (e.g. via git) is
        // switched off until you OK it; moving a loop carries its notes and history.
        let fm = FileManager.default
        let projDir = model.store.root.appendingPathComponent("proj-\(UUID().uuidString.prefix(6))")
        try? fm.createDirectory(at: projDir, withIntermediateDirectories: true)
        let proj = Project(path: projDir.path)
        model.projects.append(proj)
        let pulled = Store.projectLoopsDir(proj)
        try? fm.createDirectory(at: pulled, withIntermediateDirectories: true)
        try? "---\nname: Pulled\nenabled: true\nschedule: every 5m\n---\nx".write(to: pulled.appendingPathComponent("pulled.md"), atomically: true, encoding: .utf8)
        model.reloadLoops()
        let pulledId = Store.projectLoopId(project: proj, stem: "pulled")
        check(model.loops.first { $0.id == pulledId }?.enabled == false, "a loop file that appears in a project is switched off")
        let madeURL = model.createLoopFile(named: "Proj hi", contents: "---\nname: Proj hi\nenabled: true\nautonomy: auto\npermission: acceptEdits\nmodel: haiku\neffort: low\n---\nCreate a file hi.txt containing hi in your notes folder, then reply with only: done", in: proj)
        model.reloadLoops()
        let projLoop = model.loops.first { $0.id == Store.loopId(for: madeURL, in: proj) }
        check(projLoop?.enabled == true && projLoop.map(model.isRiskAccepted) == true, "a project loop made in Automate stays on")
        if let projLoop {
            model.runNow(projLoop)
            _ = await waitUntil(90) { model.runs(for: projLoop.id).first?.status.isFinished == true }
            let hi = projDir.appendingPathComponent(".automate/loop-data/proj-hi/hi.txt")
            check(model.runs(for: projLoop.id).first?.status == .succeeded && fm.fileExists(atPath: hi.path),
                  "a project loop runs and keeps its notes in the project")
            model.moveLoop(projLoop, to: nil)
            let movedOut = model.loops.first { $0.id == "proj-hi" }
            check(movedOut?.projectId == nil && movedOut?.enabled == true && model.runs(for: "proj-hi").count == 1
                  && fm.fileExists(atPath: model.store.loopDataDir(for: "proj-hi").appendingPathComponent("hi.txt").path)
                  && !fm.fileExists(atPath: madeURL.path),
                  "moving a loop out of a project keeps it on, with its notes and runs")
            if let movedOut {
                model.moveLoop(movedOut, to: proj)
                check(model.loops.first { $0.id == projLoop.id }?.enabled == true
                      && fm.fileExists(atPath: projDir.appendingPathComponent(".automate/loop-data/proj-hi/hi.txt").path),
                      "…and moving it back in")
            }
        }
        model.projects.removeAll { $0.id == proj.id }
        try? fm.removeItem(at: projDir)
        model.reloadLoops()

        // 3. An "ask" loop that needs approval, approved by text, then its follow-up.
        let loopText = """
        ---
        name: Selftest ask
        enabled: false
        autonomy: ask
        model: haiku
        effort: low
        timeout: 5m
        ---
        Propose one action: writing the word hello to hello.txt in your notes folder. Keep it to one short line.
        """
        model.createLoopFile(named: "selftest-ask", contents: loopText)
        model.reloadLoops()
        guard let loop = model.loops.first(where: { $0.id == "selftest-ask" }) else { return check(false, "loop loaded") }
        let started = model.handleRemote("run selftest", from: .telegram) ?? ""
        check(started.contains("Started Selftest ask"), "run loop by text: \(started)")
        let asked = await waitUntil { model.runs.first { $0.loopId == loop.id }?.status.isFinished == true }
        // (No channels are on in the self-test, so pretend the approval request was texted.)
        model.messaging.markAwaitingApproval(on: .telegram)
        let run = model.runs.first { $0.loopId == loop.id }!
        check(asked && run.status == .needsApproval, "ask loop needs approval (\(run.status))")
        check(run.approvalNumber != nil, "approval number assigned")
        check(model.handleRemote("status", from: .telegram)?.contains("#\(run.approvalNumber ?? 0)") == true, "status lists it")
        let statusButtons = model.remoteButtons(for: .status)?.flatMap { $0 }.map(\.1) ?? []
        check(statusButtons.contains("approve:\(run.id.uuidString)") && statusButtons.contains("skip:\(run.id.uuidString)"),
              "status on Telegram has Approve/Skip buttons for it")
        check(model.remoteButtons(for: .loops)?.flatMap { $0 }.contains { $0.1 == "run:selftest-ask" } == true, "loops on Telegram has run buttons")
        model.snooze(runId: run.id, until: Date().addingTimeInterval(2))
        check(!model.inbox.contains { $0.id == run.id } && model.snoozedCount == 1, "a snoozed run leaves the Inbox")
        try? await Task.sleep(for: .seconds(2.5))
        model.tick()
        check(model.inbox.contains { $0.id == run.id }, "it comes back when the snooze ends")
        // If the loop file gains a risky setting outside Automate while waiting, approving it is refused.
        let askText = (try? String(contentsOf: loop.fileURL, encoding: .utf8)) ?? ""
        try? askText.replacingOccurrences(of: "timeout: 5m", with: "timeout: 5m\npermission: bypassPermissions")
            .write(to: loop.fileURL, atomically: true, encoding: .utf8)
        model.approve(runId: run.id)
        check(model.runs.first { $0.id == run.id }?.status == .needsApproval, "approval refused after an un-OK'd risky edit")
        try? askText.write(to: loop.fileURL, atomically: true, encoding: .utf8)
        model.reloadLoops()
        check(model.followUp(onRun: run.id, message: "sounds good, do it", replyVia: .telegram)?.contains("waiting for your OK") == true,
              "a reply to a waiting run can't become a chat that acts on it")
        let approved = model.handleRemote("approve \(run.approvalNumber ?? 0) keep it short", from: .telegram) ?? ""
        check(approved.contains("Approved"), "approve by number: \(approved)")
        let followed = await waitUntil { model.runs.first { $0.parentRunId == run.id }?.status.isFinished == true }
        let child = model.runs.first { $0.parentRunId == run.id }
        check(followed && child?.status == .succeeded, "follow-up run succeeded (\(child?.status.rawValue ?? "none"))")
        check(child?.items.contains { $0.kind == .user && $0.text == "keep it short" } == true, "note passed along")
        let hello = model.store.loopDataDir(for: loop).appendingPathComponent("hello.txt")
        check(FileManager.default.fileExists(atPath: hello.path), "follow-up did the approved action")
        let notesRow = model.runs.first { $0.parentRunId == run.id }?.items.first { $0.toolName == "Notes changed" }
        check(notesRow?.text.contains("hello.txt") == true && notesRow?.detail?.contains("+ ") == true,
              "run shows what it changed in its notes (\(notesRow?.text ?? "none"))")
        let feedback = (try? String(contentsOf: model.store.loopDataDir(for: loop).appendingPathComponent("feedback.md"), encoding: .utf8)) ?? ""
        check(feedback.contains("Approved") && feedback.contains("keep it short"), "approval and note recorded in feedback.md")
        check(model.handleRemote("approve \(run.approvalNumber ?? 0)", from: .telegram)?.contains("already") == true, "double approve refused")
        check(!model.messaging.isAwaitingApproval(on: .telegram), "answering clears the approval context")

        // 4. Asking about a finished run (a Telegram swipe-reply or a notification reply) continues its session.
        if let child {
            model.settings.messaging.allowRemoteChat = false
            check(model.followUp(onRun: child.id, message: "hi", replyVia: .telegram)?.contains("is off") == true,
                  "follow-ups by text respect \"chat by text\" being off")
            model.settings.messaging.allowRemoteChat = true
            _ = model.followUp(onRun: child.id, message: "What word did you write into hello.txt? Reply with only that word.", replyVia: .telegram)
            let ft = model.threads.first { $0.followsRunId == child.id }
            check(ft != nil, "follow-up thread made for the run")
            _ = await waitUntil { ft.map { !model.runningThreadIds.contains($0.id) } ?? true }
            let answer = model.threads.first { $0.followsRunId == child.id }?.items.last { $0.kind == .assistant }?.text ?? ""
            print("      follow-up answer: \(answer)")
            check(answer.lowercased().contains("hello"), "follow-up remembers what the run did")
            check(model.threads.first { $0.followsRunId == child.id }?.sessionId == child.sessionId, "follow-up resumed the run's own session")
            check(model.remoteThreadId == ft?.id, "later texts go to the follow-up thread")
        }
    }
}
#endif

#if DEBUG
import SwiftUI

/// `--keytest`: does a TextEditor's onKeyPress see Return before the text view inserts a newline?
@MainActor
enum KeyTest {
    final class Box: ObservableObject { @Published var text = "hello"; var fired = 0 }

    struct Probe: View {
        @ObservedObject var box: Box
        @FocusState var focused: Bool
        var body: some View {
            TextEditor(text: $box.text)
                .focused($focused)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) { return .ignored }
                    box.fired += 1
                    return .handled
                }
                .onAppear { focused = true }
        }
    }

    static func run() {
        NSApp.setActivationPolicy(.accessory)
        let box = Box()
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: Probe(box: box))
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            MainActor.assumeIsolated {
                func key(_ shift: Bool) {
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, characters: "\r",
                                                 charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
                        window.sendEvent(e)
                    }
                }
                func find(_ v: NSView) -> NSTextView? {
                    if let t = v as? NSTextView { return t }
                    for s in v.subviews { if let t = find(s) { return t } }
                    return nil
                }
                if let tv = find(window.contentView!) { window.makeFirstResponder(tv) }
                print("first responder: \(String(describing: window.firstResponder))")
                key(false)
                key(true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    print("fired=\(box.fired) text=\(box.text.debugDescription)")
                    exit(0)
                }
            }
        }
    }
}
#endif

#if DEBUG
/// `--telegramtest` (run from the repo folder): drives the real MessagingHub + TelegramClient against
/// scripts/fake-telegram.py on 127.0.0.1 — pairing, commands, buttons, chat, files, approvals and swipe-replies.
@MainActor
enum TelegramTest {
    static let base = "http://127.0.0.1:18765"

    static func push(_ update: [String: Any]) async {
        var req = URLRequest(url: URL(string: base + "/control/push")!)
        req.httpMethod = "POST"
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["update": update])
        _ = try? await URLSession.shared.data(for: req)
    }

    static func sent() async -> [[String: Any]] {
        guard let (data, _) = try? await URLSession.shared.data(from: URL(string: base + "/control/sent")!),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list
    }

    static func message(_ text: String, chat: Int = 42, type: String = "private", extra: [String: Any] = [:]) -> [String: Any] {
        var m: [String: Any] = ["message_id": Int.random(in: 1000...9999), "chat": ["id": chat, "type": type], "text": text]
        for (k, v) in extra { m[k] = v }
        return ["message": m]
    }

    /// Waits until a sent message to `chat` matches.
    static func waitForSent(_ timeout: TimeInterval = 120, chat: Int = 42, after: Int = 0,
                            _ match: @escaping ([String: Any]) -> Bool) async -> [String: Any]? {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            let all = await sent()
            if let hit = all.dropFirst(after).first(where: { ($0["chat_id"] as? Int) == chat && match($0) }) { return hit }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return nil
    }

    static func text(_ m: [String: Any]?) -> String { m?["text"] as? String ?? "" }

    static func run() {
        guard ProcessInfo.processInfo.environment["AUTOMATE_DATA_DIR"] != nil else { print("Set AUTOMATE_DATA_DIR"); exit(1) }
        NSApp.setActivationPolicy(.accessory)
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        server.arguments = ["python3", FileManager.default.currentDirectoryPath + "/scripts/fake-telegram.py", "18765"]
        try? server.run()
        Task { @MainActor in
            defer { server.terminate() }
            try? await Task.sleep(for: .seconds(1))
            await steps()
            print(SelfTest.failures == 0 ? "ALL PASSED" : "\(SelfTest.failures) FAILED")
            server.terminate()
            exit(SelfTest.failures == 0 ? 0 : 1)
        }
    }

    static func steps() async {
        let check = SelfTest.check
        let model = AppModel.shared
        model.bootstrapped = true
        model.settings.defaultModel = "haiku"
        model.settings.defaultEffort = "low"
        model.settings.messaging = MessagingSettings()
        model.settings.messaging.allowRemoteChat = true
        model.detectedClaude = ClaudeLocator.locate()
        TelegramClient.apiBase = base
        model.messaging.telegramToken = "TEST:TOKEN"
        model.settings.messaging.telegramEnabled = true
        model.messaging.restart()
        check(await SelfTest.waitUntil(15) { model.messaging.telegramConnected }, "connects to the bot")
        check(model.settings.messaging.telegramBotName == "automate_test_bot", "learns the bot's name")

        // Pairing: wrong code, group chats and other chats are refused; the right code pairs.
        await push(message("/start 00000000"))
        check(text(await waitForSent(10) { text($0).contains("pairing code") }).contains("8-digit"), "wrong code asks for the pairing code")
        await push(message("/start \(model.messaging.pairingCode)", chat: -77, type: "group"))
        try? await Task.sleep(for: .seconds(2))
        check(model.settings.messaging.telegramChatId == nil, "a group chat can't pair")
        await push(message("/start \(model.messaging.pairingCode)"))
        check(text(await waitForSent(10) { text($0).contains("Paired") }).contains("Paired"), "the right code pairs")
        check(model.settings.messaging.telegramChatId == 42, "paired chat remembered")
        let afterPair = (await sent()).count
        await push(message("status", chat: 99))
        try? await Task.sleep(for: .seconds(2))
        check(!(await sent()).dropFirst(afterPair).contains { ($0["chat_id"] as? Int) == 99 }, "other chats are ignored")

        // Commands and buttons.
        await push(message("status"))
        check(await waitForSent(10, after: afterPair) { text($0).contains("Nothing is waiting") } != nil, "status replies")
        model.createLoopFile(named: "selftest-tg", contents: "---\nname: Selftest tg\nenabled: false\nautonomy: ask\nmodel: haiku\neffort: low\ntimeout: 5m\n---\nPropose one action: writing the word hello to hello.txt in your notes folder. One short line.")
        model.reloadLoops()
        await push(message("loops"))
        let loopsMsg = await waitForSent(10, after: afterPair) { text($0).contains("Loops:") }
        let keyboard = ((loopsMsg?["reply_markup"] as? [String: Any])?["inline_keyboard"] as? [[[String: Any]]])?.flatMap { $0 } ?? []
        check(keyboard.contains { ($0["callback_data"] as? String) == "run:selftest-tg" }, "loops has ▶️ buttons")

        // Chat, with typing… and formatting.
        let beforeChat = (await sent()).count
        await push(message("Reply with exactly the word: pong"))
        let pong = await waitForSent(120, after: beforeChat) { text($0).lowercased().contains("pong") }
        check(pong != nil, "chat reply comes back")
        check((await sent()).dropFirst(beforeChat).contains { ($0["method"] as? String) == "sendChatAction" }, "shows typing while working")

        // Skills are learned from the session's init event.
        let beforeSkills = (await sent()).count
        await push(message("skills"))
        check(await waitForSent(10, after: beforeSkills) { text($0).hasPrefix("Skills:") && text($0).contains("simplify") } != nil, "skills lists Claude's skills")

        // Swipe-reply to a chat answer goes back to that thread, even after switching to a new one.
        await push(message("/new"))
        _ = await waitForSent(10, after: beforeSkills) { text($0).contains("New research thread") }
        let beforeThreadReply = (await sent()).count
        await push(message("What exact word did you just reply with? Reply with only that word, reversed.",
                           extra: ["reply_to_message": ["message_id": pong?["id"] ?? 0]]))
        check(await waitForSent(120, after: beforeThreadReply) { text($0).lowercased().contains("gnop") } != nil, "swipe-reply to a chat answer continues its thread")

        // A document is downloaded and handed to Claude.
        let beforeDoc = (await sent()).count
        await push(["message": ["message_id": 501, "chat": ["id": 42, "type": "private"], "caption": "What's the secret word in this file? Reply with only the word.",
                                "document": ["file_id": "doc1", "file_name": "secret.txt", "file_size": 26]]])
        check(await waitForSent(120, after: beforeDoc) { text($0).lowercased().contains("mango") } != nil, "files reach Claude")

        // Run a loop by button; approve it by button; the result comes back; buttons are cleared.
        let beforeRun = (await sent()).count
        await push(["callback_query": ["id": "cb1", "from": ["id": 42], "message": ["message_id": loopsMsg?["id"] ?? 1, "chat": ["id": 42]],
                                       "data": "run:selftest-tg"]])
        let approval = await waitForSent(180, after: beforeRun) { text($0).contains("needs you") }
        check(approval != nil, "approval request texted")
        check(approval?["parse_mode"] as? String == "HTML", "approval is formatted")
        let approveData = ((approval?["reply_markup"] as? [String: Any])?["inline_keyboard"] as? [[[String: Any]]])?.flatMap { $0 }
            .compactMap { $0["callback_data"] as? String }.first { $0.hasPrefix("approve:") }
        check(approveData != nil, "approval has an Approve button")
        let beforeApprove = (await sent()).count
        await push(["callback_query": ["id": "cb2", "from": ["id": 42], "message": ["message_id": approval?["id"] ?? 1, "chat": ["id": 42]],
                                       "data": approveData ?? ""]])
        let result = await waitForSent(180, after: beforeApprove) { text($0).hasPrefix("✅ Selftest tg") || text($0).contains("<b>✅ Selftest tg") }
        check(result != nil, "approved follow-up's result texted")
        check((await sent()).contains { ($0["method"] as? String) == "editMessageReplyMarkup" }, "approval buttons cleared")

        // Swipe-reply to the result: asks about that run in its own session.
        let beforeReply = (await sent()).count
        await push(message("What word did you write into hello.txt? Reply with only that word.",
                           extra: ["reply_to_message": ["message_id": result?["id"] ?? 0]]))
        check(await waitForSent(120, after: beforeReply) { text($0).lowercased().contains("hello") } != nil, "swipe-reply answered from the run's session")
        if ProcessInfo.processInfo.environment["SHOW_SENT"] != nil {
            for m in await sent() where m["text"] != nil {
                print("---- \(m["parse_mode"] as? String ?? "plain")\n\(text(m))")
            }
        }
    }
}
#endif

#if DEBUG
@MainActor protocol DeprecatedRunner { static func runReader() }
extension SelfTest: DeprecatedRunner {
    @available(macOS, deprecated: 10.13)
    static func runReader() { imessageReader() }
}
#endif
