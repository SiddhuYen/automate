import Foundation

// Tracks as the app's spine (BRAINSTORM-tracks-as-center.md, phase 1): every node has a stable address that threads,
// loops (and later calendar events, reminders, emails) carry; each node has an append-only notes log; threads started
// from a node get its context, and leave a handoff behind.

/// A node's stable address: the track id plus the id path below it, written "career/summer/offer-from-apps".
/// Ids are kebab-case, so "/" never appears inside one.
public struct NodeAddress: Hashable, Sendable, CustomStringConvertible, Comparable {
    public var track: String
    /// [] = the track itself.
    public var path: [String]

    public init(track: String, path: [String] = []) {
        self.track = track
        self.path = path
    }

    /// "career/summer/offer" (also tolerates surrounding spaces, a leading/trailing "/", and " › " separators).
    public init?(_ text: String) {
        let parts = text.replacingOccurrences(of: "›", with: "/")
            .split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "`")) }
            .filter { !$0.isEmpty }
        guard let first = parts.first else { return nil }
        self.init(track: first, path: Array(parts.dropFirst()))
    }

    public var description: String { ([track] + path).joined(separator: "/") }
    public var parent: NodeAddress? { path.isEmpty ? nil : NodeAddress(track: track, path: Array(path.dropLast())) }
    /// This node and every node above it, from the track down.
    public var chain: [NodeAddress] { (0...path.count).map { NodeAddress(track: track, path: Array(path.prefix($0))) } }

    /// Whether `other` is this node or below it.
    public func contains(_ other: NodeAddress) -> Bool {
        other.track == track && other.path.count >= path.count && Array(other.path.prefix(path.count)) == path
    }

    public static func < (a: NodeAddress, b: NodeAddress) -> Bool { a.description < b.description }
}

extension Track {
    public func node(at address: NodeAddress) -> TrackNode? { address.track == id ? node(at: address.path) : nil }
}

extension Array where Element == Track {
    public func node(at address: NodeAddress) -> TrackNode? { first { $0.id == address.track }?.node(at: address.path) }
    public func track(for address: NodeAddress) -> Track? { first { $0.id == address.track } }
}

// MARK: - Notes

/// One node's notes log: `tracks/notes/<track>/<id>/<id>.md` (the track's own log is `<track>/_track.md`).
/// Append-only, newest last; each entry starts with "## YYYY-MM-DD HH:MM · <kind>".
public enum NodeNotes {
    public enum Kind: String, Sendable, CaseIterable {
        case note, fact, decision, handoff, link, capture, loop
    }

    public struct Entry: Equatable, Sendable {
        public var date: Date?
        /// "handoff", "note", …
        public var kind: String
        /// The rest of the heading after the kind ("thread "Fix crashes"").
        public var source: String
        public var body: String
        /// Which node's file it came from.
        public var address: NodeAddress?
    }

    public static func file(for a: NodeAddress, in notesDir: URL) -> URL {
        let dir = notesDir.appendingPathComponent(a.track, isDirectory: true)
        guard let last = a.path.last else { return dir.appendingPathComponent("_track.md") }
        return a.path.dropLast().reduce(dir) { $0.appendingPathComponent($1, isDirectory: true) }
            .appendingPathComponent(last + ".md")
    }

    static let stampFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    /// The text of one entry (heading + body), ready to append.
    public static func format(kind: Kind, source: String? = nil, body: String, date: Date = Date()) -> String {
        var head = "## \(stampFormat.string(from: date)) · \(kind.rawValue)"
        if let source, !source.isEmpty { head += " · " + source.replacingOccurrences(of: "\n", with: " ") }
        return head + "\n" + body.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    /// Append an entry (creates the file, with a title line, if it's new). Never rewrites what's there.
    @discardableResult
    public static func append(kind: Kind, source: String? = nil, body: String, at a: NodeAddress, in notesDir: URL,
                              title: String? = nil, date: Date = Date()) throws -> URL {
        let url = file(for: a, in: notesDir)
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var text = format(kind: kind, source: source, body: body, date: date)
        if !fm.fileExists(atPath: url.path) {
            text = "# Notes: \(title ?? a.description) (\(a.description))\n\n" + text
            try Data(text.utf8).write(to: url, options: .atomic)
            return url
        }
        let h = try FileHandle(forUpdating: url)
        defer { try? h.close() }
        let end = try h.seekToEnd()
        // Keep one blank line between entries.
        if end > 0 {
            try h.seek(toOffset: end - 1)
            let last = try h.read(upToCount: 1)
            try h.seekToEnd()
            if last != Data("\n".utf8) { text = "\n" + text }
            text = "\n" + text
        }
        try h.write(contentsOf: Data(text.utf8))
        return url
    }

    /// The entries in a notes file, oldest first.
    public static func parse(_ text: String, address: NodeAddress? = nil) -> [Entry] {
        var out: [Entry] = []
        var current: Entry?
        var body: [String] = []
        func flush() {
            if var c = current {
                c.body = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                out.append(c)
            }
            body = []
        }
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                flush()
                let parts = line.dropFirst(3).components(separatedBy: " · ")
                current = Entry(date: stampFormat.date(from: parts[0].trimmingCharacters(in: .whitespaces)),
                                kind: parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "note",
                                source: parts.count > 2 ? parts[2...].joined(separator: " · ") : "",
                                body: "", address: address)
            } else if current != nil {
                body.append(line)
            }
        }
        flush()
        return out
    }

    public static func entries(at a: NodeAddress, in notesDir: URL) -> [Entry] {
        guard let text = try? String(contentsOf: file(for: a, in: notesDir), encoding: .utf8) else { return [] }
        return parse(text, address: a)
    }

    /// Size of a node's notes file (to tell whether a turn added to it).
    public static func size(at a: NodeAddress, in notesDir: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: file(for: a, in: notesDir).path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// Handoffs left by earlier threads on this branch: this node, the goals above it and everything below it.
    public static func branchHandoffs(for a: NodeAddress, in notesDir: URL, limit: Int = 5) -> [Entry] {
        var found: [Entry] = []
        for up in a.chain { found += entries(at: up, in: notesDir).filter { $0.kind == "handoff" } }
        // Below it: walk its folder.
        let base = NodeNotes.file(for: a, in: notesDir)
        let below = a.path.isEmpty ? base.deletingLastPathComponent() : base.deletingPathExtension()
        if let walker = FileManager.default.enumerator(at: below, includingPropertiesForKeys: nil) {
            let root = notesDir.resolvingSymlinksInPath().path
            for case let url as URL in walker where url.pathExtension == "md" && url.resolvingSymlinksInPath() != base.resolvingSymlinksInPath() {
                let full = url.resolvingSymlinksInPath().path
                guard full.hasPrefix(root + "/") else { continue }
                let rel = full.dropFirst(root.count + 1).replacingOccurrences(of: ".md", with: "")
                    .replacingOccurrences(of: "/_track", with: "")
                guard let addr = NodeAddress(String(rel)),
                      let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                found += parse(text, address: addr).filter { $0.kind == "handoff" }
            }
        }
        var seen = Set<String>()
        return Array(found.filter { seen.insert(($0.address?.description ?? "") + $0.body).inserted }
            .sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
            .suffix(limit))
    }
}

// MARK: - Handoffs

/// What a thread turn that worked on a node leaves behind for the next thread on that branch.
public enum NodeHandoff {
    /// The file paths a turn's Edit/Write tool calls touched.
    public static func filesTouched(_ items: [TranscriptItem]) -> [String] {
        var seen = Set<String>()
        return items.filter { $0.kind == .toolUse && ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains($0.toolName ?? "") }
            .map { $0.text.components(separatedBy: "\n")[0].trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The handoff Automate writes when the thread didn't write its own: the start of its answer and the files.
    public static func fallback(answer: String, files: [String], failed: Bool) -> String {
        let plain = answer.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let done = plain.count > 400 ? String(plain.prefix(399)) + "…" : plain
        var lines = ["- Done: " + (failed ? "(the turn failed) " : "") + (done.isEmpty ? "(no answer)" : done)]
        if !files.isEmpty { lines.append("- Files: " + files.prefix(12).joined(separator: ", ")) }
        lines.append("- Next: (not stated; written by Automate from the thread's answer)")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Context for a thread or loop on a node

public enum TrackContext {
    /// The first message's context for a thread started on a node: why it matters (the chain from the track down),
    /// how its siblings stand, its notes, and earlier handoffs on this branch. Kept to a few thousand characters.
    public static func brief(track: Track, address a: NodeAddress, notesDir: URL, now: Date = Date(),
                             calendar: Calendar = .current, maxNotes: Int = 6) -> String {
        guard let node = track.node(at: a.path) else { return "" }
        var out: [String] = []
        // Why: track → … → this node.
        var why: [String] = ["Track \(track.name): \(track.vision.isEmpty ? track.root.title : track.vision)"
                             + (track.goalDate.map { " (by \($0))" } ?? "")]
        if !track.standing.isEmpty { why.append("  Standing: \(track.standing)") }
        for (depth, up) in a.chain.dropFirst().enumerated() {
            guard let n = track.node(at: up.path) else { continue }
            let pad = String(repeating: "  ", count: depth + 1)
            var line = pad + "→ " + n.title
            if !n.isTask {
                line += " [needs \(n.rule.label(parts: n.children.count)), \(Int((Tracks.progress(n) * 100).rounded()))% done]"
            }
            if let due = n.due { line += " due \(due)" }
            why.append(line)
            if let w = n.why { why.append(pad + "  why: " + w) }
        }
        out.append("Why this matters:\n" + why.joined(separator: "\n"))

        // Siblings (or, for a goal, its parts).
        let parent = a.parent.flatMap { track.node(at: $0.path) }
        let others = node.isTask ? (parent?.children ?? []).filter { $0.id != node.id } : node.children
        if !others.isEmpty {
            let label = node.isTask ? "Next to it under \"\(parent?.title ?? track.name)\"" : "Its parts"
            out.append(label + ":\n" + others.prefix(12).map { status($0, now: now, calendar: calendar) }.joined(separator: "\n"))
        }

        let notes = NodeNotes.entries(at: a, in: notesDir).filter { $0.kind != "handoff" }.suffix(maxNotes)
        if !notes.isEmpty { out.append("Notes on it:\n" + notes.map(render).joined(separator: "\n")) }
        // A task's branch is the goal it's part of (its siblings' threads count); a goal's branch is itself.
        let handoffs = NodeNotes.branchHandoffs(for: node.isTask ? (a.parent ?? a) : a, in: notesDir)
        if !handoffs.isEmpty {
            out.append("Earlier threads on this branch left:\n" + handoffs.map(render).joined(separator: "\n"))
        }
        var text = out.joined(separator: "\n\n")
        if text.count > 6000 { text = String(text.prefix(5999)) + "…" }
        return text
    }

    static func status(_ n: TrackNode, now: Date, calendar: Calendar) -> String {
        let mark = Tracks.isComplete(n) ? "[x]" : n.isTask ? "[ ]" : "[\(Int((Tracks.progress(n) * 100).rounded()))%]"
        var line = "- \(mark) \(n.title)"
        if n.isTask, n.owner != "me" { line += " (\(n.owner))" }
        if let due = n.due, !Tracks.isComplete(n) {
            line += Tracks.isOverdue(due: due, done: false, now: now, calendar: calendar) ? " OVERDUE \(due)" : " due \(due)"
        }
        if n.threadId != nil { line += " (has a thread)" }
        if let label = n.status.label, !Tracks.isComplete(n) { line += " [\(label)]" }
        if !n.after.isEmpty, !Tracks.isComplete(n) { line += " (after: \(n.after.joined(separator: ", ")))" }
        if n.doneBy == "verified", let p = n.proof { line += " (verified: \(p))" }
        return line
    }

    static func render(_ e: NodeNotes.Entry) -> String {
        let when = e.date.map { NodeNotes.stampFormat.string(from: $0) } ?? "?"
        let at = e.address.map { " @\($0.description)" } ?? ""
        let body = e.body.count > 700 ? String(e.body.prefix(699)) + "…" : e.body
        return "• \(when) \(e.kind)\(at)\(e.source.isEmpty ? "" : " (\(e.source))"):\n" + body.split(separator: "\n").map { "  " + $0 }.joined(separator: "\n")
    }

    /// Added to the system prompt of a thread (or loop run) filed under a node: where to write the handoff.
    public static func nodePrompt(address a: NodeAddress, title: String, notesFile: URL, isLoop: Bool = false) -> String {
        let who = isLoop ? "This loop serves" : "This thread works on"
        let end = isLoop
            ? "When a run finds or does something for it, append one dated entry (`## YYYY-MM-DD HH:MM · loop · <loop name>` "
                + "then 1-4 lines) to \(notesFile.path)."
            : "At the end of every turn where you worked on it, append a handoff to \(notesFile.path) (create it if "
                + "missing; never rewrite earlier entries): `## YYYY-MM-DD HH:MM · handoff · thread \"<title>\"` then "
                + "`- Done:`, `- Files:`, `- Next:`, `- Open questions:` lines (short)."
        return "\(who) track node `\(a.description)` (\(title)). \(end) Facts and decisions about it go there too, "
            + "as `· fact` / `· decision` entries."
    }
}

// MARK: - Stale threads

public enum StaleThreads {
    public static let idleDays: Double = 3

    /// Threads filed under an open task that haven't moved in 3+ days (and aren't running).
    public static func find(threads: [ChatThread], tracks: [Track], running: Set<UUID>, now: Date = Date()) -> [ChatThread] {
        threads.filter { t in
            guard !t.archived, !running.contains(t.id), let a = t.trackNode.flatMap(NodeAddress.init),
                  let node = tracks.node(at: a), node.isTask, !Tracks.isComplete(node) else { return false }
            return now.timeIntervalSince(t.updatedAt) >= idleDays * 86400
        }
    }
}

// MARK: - Loops on nodes

public enum LoopNodes {
    /// Why a loop serving this node should be paused (nil = keep running): the node is done, dropped (or under a
    /// dropped goal), no longer needed (a goal above it is met), or its track is parked. An address that doesn't
    /// resolve never pauses anything (it may be a typo; the loop page says so).
    public static func pauseReason(_ address: String?, in tracks: [Track]) -> String? {
        guard let address, let a = NodeAddress(address), let track = tracks.track(for: a),
              let node = track.node(at: a.path) else { return nil }
        if track.group == "parked" { return "its track \"\(track.name)\" is parked" }
        if Tracks.isComplete(node) { return "its node \"\(node.title)\" is done" }
        for up in a.chain {
            if let n = track.node(at: up.path), n.isDropped { return "\"\(n.title)\" was dropped" }
        }
        for up in a.chain.dropLast() {
            if let n = track.node(at: up.path), Tracks.isComplete(n) { return "not needed any more: \"\(n.title)\" is met" }
        }
        return nil
    }

    /// The loop file text for "Make this recurring" on a node: switched off, attached to it, briefed.
    public static func recurringLoop(track: Track, path: [String], project: String?) -> String {
        let a = NodeAddress(track: track.id, path: path)
        let node = track.node(at: path) ?? track.root
        let chain = (0...path.count).compactMap { track.node(at: Array(path.prefix($0)))?.title }
        let name = String(("Keep \(node.title) moving").prefix(60)).replacingOccurrences(of: "\"", with: "'")
        return """
        ---
        name: \(name)
        enabled: false
        schedule: daily 09:00
        autonomy: split
        permission: auto
        model: sonnet
        effort: medium
        notify: changes
        catch_up: true
        timeout: 20m
        track: \(a.description)
        ---
        You keep "\(node.title)" moving for \(UserName.name). Each run you get this node's context (why it matters, how
        its parts stand, its notes and earlier handoffs) in a <track-node> block.

        Why it matters: \(chain.joined(separator: " → "))\(project.map { "\nProject: \($0)" } ?? "")

        Each run:
        1. Read the node's notes and check what changed since the last run (keep notes.md in your notes folder).
        2. Find the next concrete step toward "\(node.title)" and do the parts that are safe (research, drafts,
           checking status). <- edit this: say exactly what to check and where.
        3. Check off tasks under this node that are clearly done, and add new tasks you find (with due dates).
        4. Append a short note to the node's notes with what you found.
        If nothing changed, reply with only NOTHING_TO_DO.

        Safe to do automatically: reading, research, drafts, updating this node in tracks.json and its notes.
        Needs approval: sending, submitting, posting, buying, pushing code.
        """
    }
}
