import AppKit
import AutomateCore

/// What the tracks file looked like when last read, to tell whether someone changed it since.
struct TracksStamp: Equatable {
    var modified: Date?
    var size: Int?
}

/// The Tracks page's data: `tracks/tracks.json`, which threads and loops also edit. Automate re-reads it whenever it
/// changes on disk, and every change made on the page is applied to a fresh read of the file (never to the copy in
/// memory), so an edit made elsewhere in the meantime is never overwritten.
extension AppModel {
    private func currentTracksStamp() -> TracksStamp? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: store.tracksFile.path) else { return nil }
        return TracksStamp(modified: a[.modificationDate] as? Date, size: (a[.size] as? NSNumber)?.intValue)
    }

    /// Re-read the file if it changed (or always, with `force`).
    func reloadTracks(force: Bool = false) {
        reloadProposals(force: force)
        let stamp = currentTracksStamp()
        guard force || stamp != tracksStamp else { return }
        tracksStamp = stamp
        guard stamp != nil else {
            if tracksFileExists || !tracks.isEmpty { tracks = []; tracksFileExists = false; tracksError = nil }
            return
        }
        tracksFileExists = true
        do {
            show(try Tracks.load(store.tracksFile))
            refileTrackThreads()
        } catch {
            tracksError = Self.describe(error)
        }
        watchTracksFile()
    }

    private func show(_ file: TracksFile) {
        let shown = Evidence.applyReadings(file.tracks, evidence.readings)
        if tracks != shown { tracks = shown }
        if tracksUpdated != file.updated { tracksUpdated = file.updated }
        if tracksVersion != file.version { tracksVersion = file.version }
        let hasV1 = file.tracks.contains { $0.version == 1 }
        if tracksHaveV1 != hasV1 { tracksHaveV1 = hasV1 }
        // Lint what's in use (version 2 tracks), shown quietly on each track's page.
        var lint: [String: TrackLint.Report] = [:]
        for raw in file.root["tracks"]?.array ?? [] where raw["children"] != nil {
            if let id = raw["id"]?.string {
                var r = TrackLint.lint(track: raw, creating: false)
                r.track = nil
                lint[id] = r
            }
        }
        if trackLint != lint { trackLint = lint }
        reloadTrackChanges()
        backfillThreadNodes()
        tracksError = nil
        if let id = openTrackId, !tracks.contains(where: { $0.id == id }) { openTrackId = nil; openTrackPath = [] }
        if let t = openTrackId.flatMap(track), t.node(at: openTrackPath) == nil { openTrackPath = [] }
        updateLoopTrackPauses()
        recomputePlan()
    }

    private static func describe(_ error: Error) -> String {
        if let e = error as? OrderedJSON.ParseError { return "tracks.json isn't valid JSON (\(e.message), at byte \(e.offset))." }
        if let e = error as? Tracks.EditError {
            switch e {
            case .notFound(let what): return "Couldn't find \(what) in tracks.json (it may have just been edited elsewhere)."
            case .hasParts: return "That goal follows its parts: check them off instead."
            }
        }
        return error.localizedDescription
    }

    /// Watch the folder (atomic writes replace the file) and the file itself (in-place writes). The 30 s tick
    /// re-checks too, in case an event is missed.
    func watchTracks() {
        if tracksWatchers["dir"] == nil { tracksWatchers["dir"] = watcher(for: store.tracksDir) }
        if tracksWatchers["staging"] == nil { tracksWatchers["staging"] = watcher(for: store.tracksStagingDir) }
        watchTracksFile()
    }

    /// (Re)watch the file itself: after an atomic write the old watcher points at the replaced file.
    private func watchTracksFile() {
        tracksWatchers.removeValue(forKey: "file")?.cancel()
        tracksWatchers["file"] = watcher(for: store.tracksFile)
    }

    private func watcher(for url: URL) -> DispatchSourceFileSystemObject? {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            // Let a burst of writes settle first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                MainActor.assumeIsolated { self?.reloadTracks() }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    /// Apply a change to the file as it is on disk now, then show the result.
    func editTracks(_ change: (inout OrderedJSON) throws -> Void) {
        do {
            let file = try Tracks.update(store.tracksFile, change)
            tracksStamp = currentTracksStamp()
            watchTracksFile()
            show(file)
        } catch {
            banner = Self.describe(error)
            reloadTracks(force: true)
        }
    }

    // MARK: - Proposed tracks

    /// Re-read tracks/staging/ if anything in it changed.
    func reloadProposals(force: Bool = false) {
        let fp = TrackStaging.fingerprint(store.tracksStagingDir)
        guard force || fp != stagingFingerprint else { return }
        stagingFingerprint = fp
        let list = TrackStaging.proposals(in: store.tracksStagingDir)
        if list != trackProposals { trackProposals = list }
    }

    /// Put a proposed track into tracks.json (replacing the track with the same id, or added at the end). Blocked
    /// while the linter reports errors.
    func acceptProposal(_ p: TrackProposal) {
        do {
            if !FileManager.default.fileExists(atPath: store.tracksFile.path) {
                let empty = "{\n  \"version\": 2,\n  \"updated\": \"\(Date().formatted(.iso8601))\",\n  \"source\": \"Automate\",\n  \"tracks\": []\n}\n"
                try Data(empty.utf8).write(to: store.tracksFile, options: .atomic)
            }
            let replaced = p.track.flatMap { t in tracks.first { $0.id == t.id } }
            let file = try TrackStaging.accept(p.url, into: store.tracksFile)
            tracksFileExists = true
            tracksStamp = nil
            reloadTracks(force: true)
            _ = file
            if let t = p.track {
                banner = replaced == nil ? "Added the track \"\(t.name)\"." : "Replaced the track \"\(replaced!.name)\" with the new plan."
            }
        } catch TrackStaging.AcceptError.hasErrors(let n) {
            banner = "\(p.track?.name ?? p.id) has \(n) lint error\(n == 1 ? "" : "s"): fix them before accepting."
        } catch {
            banner = "Couldn't accept \(p.id): \(Self.describe(error))"
        }
        reloadProposals(force: true)
    }

    /// Move a proposal to tracks/staging/discarded/ (kept, not deleted).
    func discardProposal(_ p: TrackProposal) {
        do { try TrackStaging.discard(p.url) } catch { banner = "Couldn't discard \(p.id): \(error.localizedDescription)" }
        reloadProposals(force: true)
    }

    /// Automate's own binary (threads run it with --lint-track / --track-pattern).
    static var automateBinary: String {
        Bundle.main.executablePath ?? "/Applications/Automate.app/Contents/MacOS/Automate"
    }

    /// Start a track-architect thread: New track, or Re-plan of an existing one.
    @discardableResult
    func startArchitect(_ d: ArchitectDraft) -> UUID? {
        let goal = d.goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { return nil }
        let project = d.projectId.flatMap { id in projects.first { $0.id == id } }
        let request = TrackArchitect.Request(goal: goal, group: d.group, project: project?.name, notes: d.notes,
                                             mode: d.replanTrackId.map { .replan(trackId: $0) } ?? .new)
        let context = TrackArchitect.Context(tracksFile: store.tracksFile, stagingDir: store.tracksStagingDir,
                                             lintCommand: "'\(Self.automateBinary)' --lint-track",
                                             memoryFile: project.map { store.memoryFile(for: $0) },
                                             projectFolder: project?.url)
        let id = createThread(projectId: project?.id, select: true)
        let short = goal.count > 50 ? String(goal.prefix(49)) + "…" : goal
        updateThread(id) { $0.title = d.replanTrackId.flatMap { tid in self.track(tid)?.name }.map { "Re-plan track: \($0)" }
            ?? "New track: \(short)" }
        send(TrackArchitect.prompt(request, context: context), in: id)
        architectDraft = nil
        showMainWindow()
        return id
    }

    // MARK: - Actions

    func track(_ id: String) -> Track? { tracks.first { $0.id == id } }

    /// Check or uncheck a task (or a goal with no parts) at this id path in the track.
    func setDone(_ done: Bool, track: String, path: [String]) {
        // Unchecking something evidence checked off: from now on its evidence only asks (Looks done?).
        let address = NodeAddress(track: track, path: path).description
        if !done, self.track(track)?.node(at: path)?.doneBy == "verified", !evidence.askOnly.contains(address) {
            evidence.askOnly.append(address)
            store.saveEvidence(evidence)
        }
        editTracks { try Tracks.setDone(done, track: track, path: path, in: &$0) }
    }

    func setItemDone(_ done: Bool, _ item: TrackItem) {
        setDone(done, track: item.trackId, path: item.path)
    }

    /// The thread started for this task, if it's still around.
    func trackThread(_ task: TrackNode) -> ChatThread? {
        task.threadId.flatMap { id in threads.first { $0.id == id } }
    }

    /// The Automate project a track's threads go in (nil = research thread, or the project isn't in Automate).
    func trackProject(_ track: Track) -> Project? {
        track.project.flatMap { project(named: $0) }
    }

    /// Open the task's thread, or start one: in the track's project, titled after the task, with the task's
    /// prompt sent as the first message (without a prompt it's left in the composer to finish), plus the task's
    /// id path so the thread checks it off when it's done. The new thread's id is saved in the task, so the button
    /// opens it from then on.
    func startTrackThread(track: Track, path: [String]) {
        guard let task = track.node(at: path), !path.isEmpty else { return }
        if let existing = trackThread(task) {
            selection = .thread(existing.id)
            return
        }
        let project = trackProject(track)
        if let name = track.project, project == nil {
            banner = "There's no \"\(name)\" project in Automate, so this task's thread is a research thread."
        }
        let id = createThread(projectId: project?.id, select: true)
        let address = NodeAddress(track: track.id, path: path)
        let folder = nodeFolder(address)
        updateThread(id) {
            $0.title = task.title
            $0.trackNode = address.description
            if let folder { $0.workingDirectory = folder.path; $0.useWorktree = nil }
        }
        editTracks { try Tracks.setThread(id, track: track.id, path: path, in: &$0) }
        // Why it matters, how its siblings stand, its notes and earlier handoffs on this branch, then the id path.
        let reference = (nodeBrief(address).map { "---\n" + $0 + "\n\n" } ?? "") + Tracks.taskReference(track: track, path: path)
        if let prompt = task.prompt {
            send(prompt + "\n\n" + reference, in: id)
        } else {
            // The goals it serves, from the track down.
            let chain = (1..<path.count).compactMap { track.node(at: Array(path.prefix($0)))?.title }
            var context = ([track.name] + chain).joined(separator: " → ")
            if let due = task.due { context += ", due \(due)" }
            drafts[id] = "\(task.title)\n\n(Part of my \(context). Goal: \(track.vision).)\n\n" + reference
        }
        showMainWindow()
    }

    // MARK: - Morning text

    /// Once a day at the set time (or on the first tick after it, until 3 PM): text what's overdue, due today, and
    /// what Claude could start. Built from the file, no Claude run. Sent like reminders (every phone channel, not
    /// held for quiet hours, since you chose the time); a Mac notification if no phone channel is on.
    func sendTracksMorningIfDue(now: Date = Date()) {
        guard settings.tracksMorningText, tracksFileExists else { return }
        let last = AppDefaults.shared.object(forKey: "lastTracksMorning") as? Date
        guard Tracks.morningIsDue(now: now, minute: settings.tracksMorningMinute, lastSent: last) else { return }
        AppDefaults.shared.set(now, forKey: "lastTracksMorning") // once a day, even when there's nothing to say
        // First launch with this feature, already past the time: start tomorrow rather than texting out of the blue.
        guard last != nil else { return }
        reloadTracks(force: true)
        let stale = staleThreads.map(\.title)
        recomputePlan(now: now)
        askPassedMoments(now: now)
        guard let (text, items) = Tracks.morning(tracks, now: now, stale: stale, looksDone: looksDoneTextLines,
                                                 capacity: settings.effortEstimates ? capacityLines : []) else { return }
        recordSentText(kind: "morning", items: items, now: now)
        #if DEBUG
        sentMorningTexts.append(text)
        #endif
        if messaging.isAnyChannelOn {
            messaging.send(OutgoingMessage(text: text))
        } else {
            Notifier.shared.post(title: "Tracks today", body: text, targetId: "", needsApproval: false)
        }
    }

    /// Open items due today or overdue, across every track that isn't parked.
    var tracksDueCount: Int {
        tracks.filter { $0.group != "parked" }.reduce(0) { $0 + Tracks.todayItems($1, in: tracks).count } + evidence.looksDone.count
    }
}

/// What the New track / Re-plan sheet collects.
struct ArchitectDraft: Identifiable, Equatable {
    let id = UUID()
    var goal = ""
    var group = "active"
    var projectId: UUID?
    var notes = ""
    /// Set for Re-plan: the track being replaced.
    var replanTrackId: String?
}
