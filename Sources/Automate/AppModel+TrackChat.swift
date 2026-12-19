import AppKit
import AutomateCore

/// Track chats: a coordinator thread filed under a track or goal, docked beside it on the Tracks page. One per node
/// ("Work on This Goal" uses the same one). It changes its track only through `Automate --track-edit`, which lints
/// every change, rolls back ones that would add errors, and logs each with a snapshot so it can be undone.
extension AppModel {
    /// A coordinator filed under a node (and not one handed out by another coordinator, nor the Inbox).
    func isTrackChat(_ t: ChatThread) -> Bool {
        t.isCoordinator == true && t.trackNode != nil && t.reportsTo == nil && t.id != captureThreadId
    }

    /// The node's chat, if it has one (the most recently used, if older "Work on" threads left several).
    func trackChat(for a: NodeAddress) -> ChatThread? {
        threads.filter { !$0.archived && isTrackChat($0) && $0.trackNode == a.description }
            .max { $0.updatedAt < $1.updatedAt }
    }

    /// The node's chat, made if it has none yet.
    @discardableResult
    func ensureTrackChat(_ a: NodeAddress) -> UUID? {
        if let t = trackChat(for: a) {
            moveTrackChatToFolder(t)
            return t.id
        }
        guard let track = tracks.track(for: a), let node = track.node(at: a.path) else { return nil }
        let id = createThread(projectId: trackProject(track)?.id, select: false)
        let folder = nodeFolder(a)
        updateThread(id) {
            $0.title = "Chat: " + (a.path.isEmpty ? track.name : node.title)
            $0.isCoordinator = true
            $0.trackNode = a.description
            $0.useWorktree = nil // it plans; the threads it hands work to get their own worktrees
            if let folder { $0.workingDirectory = folder.path }
        }
        return id
    }

    // MARK: Folders

    /// The folder a thread filed under this node runs in, made if missing: `<project>/<track folder>/<goal folder>`
    /// (see `TrackFolders`). nil = the project folder itself (a track without its own folder: its root, or a task
    /// right under it) or no project, so the thread just runs in its project as before (worktrees still work).
    func nodeFolder(_ a: NodeAddress) -> URL? {
        guard let track = tracks.track(for: a), let project = trackProject(track) else { return nil }
        let sub = TrackFolders.subpath(track: track, path: a.path)
        guard !sub.isEmpty else { return nil }
        let url = TrackFolders.folder(projectFolder: project.url, track: track, path: a.path)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            banner = "Couldn't make the folder \(url.path): \(error.localizedDescription)"
            return nil
        }
        return url
    }

    /// A chat opened from the Tracks page: put it in its node's folder first (see `refileToFolder`).
    func moveTrackChatToFolder(_ t: ChatThread) { refileToFolder(t, fromAnyProject: true) }

    /// Every thread filed under a track node runs in that node's folder and the track's project. Threads made
    /// before folders, moved between projects, or filed under a goal that later got a folder are moved there,
    /// conversation included (the session is copied to where `--resume` looks for the new folder; the original
    /// stays). Runs whenever the tracks file is re-read; a running thread is left for the next pass.
    func refileTrackThreads() {
        for t in threads where !t.archived && t.trackNode != nil { refileToFolder(t) }
    }

    /// Move one filed thread to its node's folder, unless it's running, works on a worktree branch, continues a
    /// loop run, is a calendar chat, or runs in a folder of its own outside every project (an imported session).
    /// A thread in some other track's project (the track moved to its own project, say) moves with it; one in a
    /// project no track uses (work handed to a code repo) stays there unless `fromAnyProject` (the track's own chat,
    /// which belongs with its track).
    func refileToFolder(_ t: ChatThread, fromAnyProject: Bool = false) {
        guard let a = t.trackNode.flatMap(NodeAddress.init), !runningThreadIds.contains(t.id),
              t.branch == nil, t.followsRunId == nil, t.calendarChat != true,
              let track = tracks.track(for: a), let project = trackProject(track) else { return }
        guard fromAnyProject || isTrackChat(t) || t.projectId == nil || t.projectId == project.id
                || isTrackProject(t.projectId) else { return }
        let current = workingDirectory(for: t).standardizedFileURL.path
        if let w = t.workingDirectory, !w.isEmpty, !projects.contains(where: { Self.isInside(current, $0.url.standardizedFileURL.path) }) {
            return
        }
        let want = nodeFolder(a)?.path
        let target = (want.map { URL(fileURLWithPath: $0) } ?? project.url).standardizedFileURL.path
        guard current != target || t.projectId != project.id else { return }
        if let session = t.sessionId, current != target {
            do { try SessionMove.copy(sessionId: session, toWorkingDirectory: target) } catch { return }
        }
        updateThread(t.id) {
            $0.projectId = project.id
            $0.workingDirectory = want
            if want != nil { $0.useWorktree = nil }
            $0.items.append(TranscriptItem(kind: .info, text: "Moved to \(target) (its track's folder)"))
        }
    }

    /// A project some track keeps its work in (not, say, a code repo a task was handed to).
    func isTrackProject(_ id: UUID?) -> Bool {
        guard let id else { return false }
        return tracks.contains { trackProject($0)?.id == id }
    }

    static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// Open the node's chat in the pane beside the Tracks page (going there if you're elsewhere).
    @discardableResult
    func openTrackChat(_ a: NodeAddress) -> UUID? {
        guard let id = ensureTrackChat(a) else { return nil }
        if selection != .tracks || openTrackId != a.track {
            openTrackId = a.track
            openTrackPath = tracks.track(for: a)?.node(at: a.path)?.isTask == false ? a.path : Array(a.path.dropLast())
            highlightTrackPath = nil
            selection = .tracks
        }
        trackChatId = id
        showMainWindow()
        return id
    }

    func closeTrackChat() { trackChatId = nil }

    // MARK: The chat's prompt

    /// Rebuilt for every turn, from the file as it is now.
    func trackChatSystemPrompt(_ thread: ChatThread) -> String? {
        guard let a = thread.trackNode.flatMap(NodeAddress.init), let track = tracks.track(for: a) else { return nil }
        let path = track.node(at: a.path) == nil ? [] : a.path
        let here = NodeAddress(track: track.id, path: path)
        var c = TrackChat.Context(track: track, path: path, threadId: thread.id, app: Self.automateBinary,
                                  notesDir: store.tracksNotesDir, project: trackProject(track)?.name ?? track.project)
        c.folder = workingDirectory(for: thread).path
        c.trackFolder = trackProject(track).map { TrackFolders.folder(projectFolder: $0.url, track: track, path: []).path }
        c.threads = threads.filter { t in
            !t.archived && t.id != thread.id && t.trackNode.flatMap(NodeAddress.init).map { here.contains($0) } == true
        }
        .sorted { $0.updatedAt > $1.updatedAt }
        .map { .init(id: $0.id, title: $0.title, node: $0.trackNode ?? "", running: runningThreadIds.contains($0.id), updated: $0.updatedAt) }
        let now = Date()
        var blocks: [TrackChat.Context.Block] = []
        for item in Tracks.openItems(track, in: tracks, includeHeld: true) where here.contains(NodeAddress(track: track.id, path: item.path)) {
            if let p = item.node.plannedEvent, p.end > now {
                blocks.append(.init(address: NodeAddress(track: track.id, path: item.path).description, title: item.title,
                                    start: p.start, end: p.end, onCalendar: true))
            }
        }
        for s in planSuggestions where NodeAddress(s.address).map(here.contains) == true {
            blocks.append(.init(address: s.address, title: s.title, start: s.start, end: s.end, onCalendar: false))
        }
        c.blocks = blocks.sorted { $0.start < $1.start }
        c.calendarMode = settings.calendarMode
        c.changes = trackChanges.filter { $0.threadId == thread.id }
        c.now = now
        return TrackChat.systemPrompt(c)
    }

    // MARK: Changes and Undo

    /// Re-read the change log. A change that moved a node (or the undo of one) carries the threads filed there along.
    func reloadTrackChanges() {
        let list = TrackChat.changes(in: store.trackChangesDir)
        let firstLoad = !trackChangesLoaded
        trackChangesLoaded = true
        var changedTracks: [String] = []
        for c in list {
            let seen = seenTrackChangeStatus[c.id]
            seenTrackChangeStatus[c.id] = c.status
            if !firstLoad, seen != c.status, c.status != .rolledBack, !changedTracks.contains(c.trackId) { changedTracks.append(c.trackId) }
            guard !firstLoad, let moves = c.moves, seen != c.status else { continue }
            if c.status == .applied, seen == nil {
                for m in moves { refileThreads(from: m.from, to: m.to) }
            } else if c.status == .undone, seen == .applied {
                for m in moves.reversed() { refileThreads(from: m.to, to: m.from) }
            }
        }
        if list != trackChanges { trackChanges = list }
        // The day plan follows a reorganized track (debounced; only goals whose subtree changed are asked again).
        if !changedTracks.isEmpty { requestReplan(tracks: changedTracks, reason: "track chat changed it") }
    }

    private func refileThreads(from: String, to: String) {
        guard let a = NodeAddress(from), let b = NodeAddress(to) else { return }
        for t in threads {
            guard let n = t.trackNode.flatMap(NodeAddress.init), a.contains(n) else { continue }
            let moved = NodeAddress(track: b.track, path: b.path + n.path.dropFirst(a.path.count))
            updateThread(t.id) { $0.trackNode = moved.description }
        }
    }

    func trackChange(_ id: UUID) -> TrackChange? { trackChanges.first { $0.id == id } }

    /// Whether the track is still as this change left it (else Undo rolls back what came after it too).
    func trackChangeIsCurrent(_ c: TrackChange) -> Bool {
        TrackChat.isCurrent(c, file: store.tracksFile, changesDir: store.trackChangesDir)
    }

    /// Put the track back as it was before this change (from its card's Undo button).
    func undoTrackChange(_ c: TrackChange) {
        do {
            let (change, later) = try TrackChat.undo(c.id.uuidString, file: store.tracksFile, changesDir: store.trackChangesDir, by: "you")
            reloadTracks(force: true)
            reloadTrackChanges()
            if let tid = change.threadId, !runningThreadIds.contains(tid) {
                let also = later.isEmpty ? "" : " (and \(later.count) later change\(later.count == 1 ? "" : "s"))"
                updateThread(tid) {
                    $0.items.append(TranscriptItem(kind: .info, text: "↩︎ You undid change \(change.shortId)\(also): " + change.lines.joined(separator: "; ")))
                }
            }
        } catch {
            banner = "Couldn't undo: \(error)"
        }
    }
}
