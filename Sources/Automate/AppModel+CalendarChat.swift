import AppKit
import AutomateCore

/// The Calendar tab's chat (AutomateCore/CalendarChat.swift): one coordinator thread per message, sharing one memory
/// file. The Inbox (plain texts, the Inbox page's box, Quick Ask) is unchanged.
extension AppModel {
    /// Start a calendar thread for this message. From the phone (`replyVia`), its answer is texted back and a
    /// swipe-reply to that text continues the thread.
    @discardableResult
    func startCalendarThread(_ text: String, replyVia: MessageChannel? = nil, anchor: String? = nil) -> UUID? {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        guard claude != nil else {
            banner = "The claude command wasn't found, so the message wasn't sent. Check Settings."
            return nil
        }
        _ = store.loadCalendarMemory()
        let id = createThread(projectId: nil, select: false)
        updateThread(id) {
            $0.title = CalendarChat.title(from: body)
            $0.isCoordinator = true
            $0.calendarChat = true
        }
        let textsGoTo = remoteThreadId
        send(body, in: id, replyVia: replyVia, anchor: anchor)
        if replyVia != nil { remoteThreadId = textsGoTo } // a new calendar thread doesn't take over plain texts
        return id
    }

    /// Calendar threads, newest first.
    var calendarThreads: [ChatThread] {
        threads.filter { $0.calendarChat == true && !$0.archived }.sorted { $0.createdAt > $1.createdAt }
    }

    func calendarChatSystemPrompt() -> String {
        CalendarChat.systemPrompt(.init(tracksFile: store.tracksFile, notesDir: store.tracksNotesDir,
                                        stagingDir: store.tracksStagingDir, app: Self.automateBinary,
                                        memoryFiles: memoryFileList, calendarMode: settings.calendarMode),
                                  memoryFile: store.calendarMemoryFile, memory: store.loadCalendarMemory(),
                                  prioritiesFile: store.prioritiesFile)
    }

    /// After a calendar thread's turn: if it didn't add to the memory, Automate writes its handoff; then fold old
    /// entries when the file is past the limit. Reports from threads it launched don't get a handoff of their own
    /// (the thread may still write one).
    func finishCalendarTurn(threadId: UUID, message: String, memoryBefore: String, answer: String, failed: Bool) {
        let now = store.loadCalendarMemory()
        if now == memoryBefore, !message.hasPrefix("[Automate]"), !Dispatch.isReport(message) {
            let handoff = CalendarChat.fallbackHandoff(answer: answer, failed: failed)
            if !handoff.isEmpty {
                let title = threads.first { $0.id == threadId }?.title ?? "Calendar"
                store.saveCalendarMemory(CalendarChat.appendingHandoff(handoff + " (by Automate)", title: title, to: now))
            }
        }
        foldCalendarMemoryIfNeeded()
    }

    /// Past ~1,500 words: fold the oldest handoffs into the summary (one haiku run, no tools; a plain cut if it fails).
    func foldCalendarMemoryIfNeeded() {
        guard !calendarMemoryFolding else { return }
        let text = store.loadCalendarMemory()
        guard let plan = CalendarChat.foldPlan(text) else { return }
        let earlier = CalendarChat.lines(of: .earlier, in: text)
        calendarMemoryFolding = true
        let location = claude
        let cwd = store.scratchDir
        Task { @MainActor in
            var summary: String?
            if let location {
                var request = ClaudeRequest(prompt: CalendarChat.foldPrompt(earlier: earlier, old: plan.old), cwd: cwd)
                request.model = "haiku"
                request.effort = "low"
                request.permissionMode = PermissionMode.dontAsk
                request.tools = []
                request.sessionName = "Automate: fold calendar memory"
                if let session = try? ClaudeSession.start(request, location: location, timeout: 300) {
                    for await event in session.events {
                        if case let .result(t, isError, _, _, _) = event, !isError { summary = t }
                    }
                }
            }
            // The file may have grown meanwhile: fold against what's there now, keeping anything new.
            let current = self.store.loadCalendarMemory()
            let recent = CalendarChat.lines(of: .recent, in: current)
            let old = recent.filter { plan.old.contains($0) }
            let keep = recent.filter { !plan.old.contains($0) }
            self.store.saveCalendarMemory(CalendarChat.folded(current, old: old, keep: keep, summary: summary))
            self.calendarMemoryFolding = false
        }
    }

    /// A thread's state for lists (Calendar threads, Threads → Recent): running, waiting on something it launched, failed, or done.
    func threadStatus(_ t: ChatThread) -> (label: String, icon: String) {
        if runningThreadIds.contains(t.id) {
            return isWaitingOnBackground(t.id) ? ("waiting on background work", "hourglass") : ("working…", "circle.dotted")
        }
        if !(queuedMessages[t.id] ?? []).isEmpty { return ("queued", "clock") }
        let children = threads.filter { $0.reportsTo == t.id }
        if children.contains(where: { runningThreadIds.contains($0.id) }) { return ("\(children.count) thread\(children.count == 1 ? "" : "s") working", "arrow.triangle.branch") }
        if t.items.last(where: { $0.kind == .assistant || $0.kind == .error })?.kind == .error { return ("failed", "exclamationmark.triangle") }
        if unreadThreadIds.contains(t.id) { return ("new reply", "circlebadge.fill") }
        return ("done", "checkmark.circle")
    }
}
