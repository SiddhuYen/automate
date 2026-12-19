import AppKit
import AutomateCore

/// "Message Automate": the capture inbox, and the node links (addresses, notes, handoffs) it and every thread use.
extension AppModel {
    // MARK: - Capture

    /// The Automate Inbox thread, created the first time it's needed: a research coordinator, pinned.
    @discardableResult
    func inboxThread() -> UUID {
        if let id = captureThreadId, threads.contains(where: { $0.id == id }) {
            updateThread(id) { if $0.archived { $0.archived = false } }
            return id
        }
        let id = createThread(projectId: nil, select: false)
        updateThread(id) {
            $0.title = Captures.threadTitle
            $0.isCoordinator = true
            $0.pinned = true
            $0.items.append(TranscriptItem(kind: .info, text: "Everything you text Automate (not as a reply) or type in a capture box comes here. It puts events on your calendar, tasks in your tracks, sets reminders, and hands prep work to other threads."))
        }
        captureThreadId = id
        return id
    }

    /// Send something to the Automate Inbox. `replyVia`: it came by text, so the confirmation is texted back.
    /// Returns the immediate answer for a text (nil on Telegram, which shows "typing…").
    @discardableResult
    func capture(_ text: String, source: String = "app", replyVia: MessageChannel? = nil, anchor: String? = nil) -> String? {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        guard claude != nil else {
            banner = "The claude command wasn't found, so the capture wasn't processed. Check Settings."
            return "⚠️ The claude command wasn't found on the Mac, so I couldn't process that."
        }
        let c = Capture(text: body, source: source)
        captures.append(c)
        saveCaptures()
        let id = inboxThread()
        let busy = runningThreadIds.contains(id) || !(queuedMessages[id] ?? []).isEmpty
        let textsGoTo = remoteThreadId // a texted capture shouldn't make the Inbox "the thread texts go to"
        send(Captures.message(c), in: id, replyVia: replyVia, anchor: anchor)
        remoteThreadId = textsGoTo
        if replyVia == nil { return nil }
        if busy { return "📥 Got it. I'll get to it after the one I'm on." }
        return replyVia == .telegram ? nil : "📥 Got it, on it…"
    }

    func saveCaptures() {
        captures = Captures.pruned(captures)
        store.saveCaptures(captures)
    }

    /// A capture's message just went into the Inbox thread.
    func captureStarted(_ message: String) {
        guard let short = Captures.shortId(inMessage: message),
              let i = captures.firstIndex(where: { $0.shortId == short }) else { return }
        captures[i].status = .processing
        saveCaptures()
    }

    /// The Inbox thread answered a capture: keep what it did.
    func captureFinished(_ message: String, reply: String, failed: Bool, stopped: Bool) {
        guard let short = Captures.shortId(inMessage: message),
              let i = captures.firstIndex(where: { $0.shortId == short }) else { return }
        captures[i].finishedAt = Date()
        if failed || stopped {
            captures[i].status = .failed
            captures[i].error = stopped ? "Stopped." : String(reply.prefix(300))
        } else {
            captures[i].status = .done
            captures[i].outcome = Captures.outcome(fromReply: reply)
        }
        saveCaptures()
    }

    func removeCapture(_ id: UUID) {
        captures.removeAll { $0.id == id }
        saveCaptures()
    }

    /// Memory files of every project and life area, for the Inbox to read (e.g. a student's notes in tutoring).
    var memoryFileList: [(name: String, path: String)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: store.memoryDir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "md" }.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { url in
            let stem = url.deletingPathExtension().lastPathComponent
            // "<name-slug>-<8 hex>": show the project's own name when it's one of yours.
            let slug = stem.split(separator: "-").dropLast().joined(separator: "-")
            let name = projects.first { store.memoryFile(for: $0).lastPathComponent == url.lastPathComponent }?.name ?? slug
            return (name.isEmpty ? stem : name, url.path)
        }
    }

    func captureSystemPrompt() -> String {
        Captures.systemPrompt(.init(tracksFile: store.tracksFile, notesDir: store.tracksNotesDir,
                                    stagingDir: store.tracksStagingDir, app: Self.automateBinary,
                                    memoryFiles: memoryFileList, calendarMode: settings.calendarMode))
    }

    // MARK: - Node links

    /// The context a thread started on this node gets (why, siblings, notes, handoffs).
    func nodeBrief(_ a: NodeAddress) -> String? {
        guard let track = tracks.track(for: a), track.node(at: a.path) != nil else { return nil }
        let brief = TrackContext.brief(track: track, address: a, notesDir: store.tracksNotesDir)
        return "Track context (node `\(a.description)`):\n\n" + brief
    }

    /// File a thread under a node (nil = back to unfiled).
    func fileThread(_ id: UUID, under a: NodeAddress?) {
        updateThread(id) { $0.trackNode = a?.description }
    }

    /// "Track › Goal › Task" for a node address (falls back to the raw address if the node is gone).
    func nodeLabel(_ address: String?, short: Bool = false) -> String? {
        guard let address, let a = NodeAddress(address) else { return nil }
        guard let track = tracks.track(for: a) else { return a.description }
        let titles = [track.name] + (1...max(a.path.count, 1)).compactMap { n in
            n <= a.path.count ? track.node(at: Array(a.path.prefix(n)))?.title : nil
        }
        if short, titles.count > 2 { return titles[0] + " › … › " + titles.last! }
        return titles.joined(separator: " › ")
    }

    /// Threads idle 3+ days on a task that's still open.
    var staleThreads: [ChatThread] {
        StaleThreads.find(threads: threads, tracks: tracks, running: runningThreadIds)
    }

    /// Threads started from a task before threads carried their node: file them under it.
    func backfillThreadNodes() {
        var byThread: [UUID: String] = [:]
        func walk(_ n: TrackNode, _ a: NodeAddress) {
            if let t = n.threadId { byThread[t] = a.description }
            for c in n.children { walk(c, NodeAddress(track: a.track, path: a.path + [c.id])) }
        }
        for t in tracks { walk(t.root, NodeAddress(track: t.id)) }
        for (id, address) in byThread {
            if let t = threads.first(where: { $0.id == id }), t.trackNode == nil { updateThread(id) { $0.trackNode = address } }
        }
    }

    /// Start a thread on any node (a goal too): filed there, with the node's context in the composer to finish.
    func startNodeThread(track: Track, path: [String]) {
        guard let node = track.node(at: path) else { return }
        let a = NodeAddress(track: track.id, path: path)
        let id = createThread(projectId: trackProject(track)?.id, select: true)
        updateThread(id) {
            $0.title = node.title
            $0.trackNode = a.description
        }
        drafts[id] = "\n\n---\n" + (nodeBrief(a) ?? "")
        showMainWindow()
    }

    /// At the end of a turn in a thread filed under a node: if the thread didn't write its own handoff to the
    /// node's notes, Automate writes a short one from its answer and the files it changed.
    func writeFallbackHandoff(threadId: UUID, address: NodeAddress, notesSizeBefore: Int, newItems: [TranscriptItem],
                              answer: String, failed: Bool) {
        guard NodeNotes.size(at: address, in: store.tracksNotesDir) == notesSizeBefore else { return } // it wrote one
        let title = threads.first { $0.id == threadId }?.title ?? "thread"
        let node = tracks.node(at: address)
        try? NodeNotes.append(kind: .handoff, source: "thread \"\(title)\" (by Automate)",
                              body: NodeHandoff.fallback(answer: answer, files: NodeHandoff.filesTouched(newItems), failed: failed),
                              at: address, in: store.tracksNotesDir, title: node?.title)
    }
}
