import Foundation

// MARK: - Track chat

/// One change a track chat made to its track through `Automate --track-edit` (one call = one change: every op in it
/// is applied, linted and undone together). Kept in `<data>/track-changes/<id>.json`; the track as it was before and
/// after is in `<id>.snap.json`, and the whole tracks.json as it was before in `files/<id>.json` (a backstop).
public struct TrackChange: Codable, Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case applied
        /// It would have added lint errors: nothing was written.
        case rolledBack
        case undone
    }

    /// A node that moved to another goal (its address changed): threads filed under it and its notes follow it.
    public struct Move: Codable, Equatable, Sendable {
        public var from: String
        public var to: String
        public init(from: String, to: String) { self.from = from; self.to = to }
    }

    public var id: UUID
    public var threadId: UUID?
    public var trackId: String
    public var date: Date
    /// What it did, one line per op ("Dropped “Directories”").
    public var lines: [String]
    /// Drop, delete, move, reorder or add: shown as a card (small edits as a compact row).
    public var structural: Bool
    public var status: Status
    /// The lint errors that rolled it back.
    public var problems: [String]?
    public var moves: [Move]?
    public var undoneAt: Date?
    /// "you", "the chat", or "with change <id8>" (undoing an earlier change undoes the later ones too).
    public var undoneBy: String?

    public var shortId: String { String(id.uuidString.prefix(8)) }
}

public enum TrackChat {
    /// Keys `set` may change on a node; the rest are the tree's shape (or written by Automate).
    public static let settable: Set<String> = ["title", "due", "after", "status", "estimate", "workType", "plannedEvent",
                                               "owner", "prompt", "why", "remind", "rule", "weight", "evidence",
                                               "outcome"]
    /// Keys `set` may change on the track itself (node "").
    public static let rootSettable: Set<String> = ["name", "title", "vision", "standing", "goalDate", "group", "revisit", "rule"]
    /// Whole-file backups kept.
    public static let keepFileSnapshots = 40

    public struct Refusal: Error, Equatable, CustomStringConvertible {
        public var description: String
        public init(_ d: String) { description = d }
    }

    private struct RolledBack: Error {
        var lines: [String]
        var structural: Bool
        var errors: [String]
    }

    private struct Snapshot: Codable {
        var before: String
        var after: String
    }

    public struct Result: Sendable {
        public var output: String
        /// 0 = applied (or undone), 1 = refused or rolled back, 2 = bad input.
        public var code: Int32
        public var change: TrackChange?
    }

    // MARK: Editing

    /// Apply `input` (one op object or a list of them) to track `trackId` in `file`, as one change.
    /// `source` is who notes are signed by ("track chat", or "you" for edits made on the Tracks page).
    public static func edit(_ input: String, trackId: String, threadId: UUID?, file: URL, notesDir: URL,
                            changesDir: URL, source: String = "track chat", now: Date = Date()) -> Result {
        let json: OrderedJSON
        do { json = try OrderedJSON.parse(input) } catch {
            return Result(output: "REFUSED (nothing changed): that isn't valid JSON (\(error)).", code: 2)
        }
        let ops = json.array ?? [json]
        guard !ops.isEmpty else { return Result(output: "REFUSED: no ops.", code: 2) }
        if let undo = ops.first(where: { $0["op"]?.string == "undo" }) {
            guard ops.count == 1 else { return Result(output: "REFUSED: send an undo on its own.", code: 2) }
            guard let ref = undo["change"]?.string else { return Result(output: "REFUSED: undo needs \"change\": \"<id>\".", code: 2) }
            do {
                let (c, also) = try self.undo(ref, file: file, changesDir: changesDir, by: "the chat", now: now)
                guard c.trackId == trackId else { return Result(output: "REFUSED: that change is in another track.", code: 1) }
                var out = "UNDONE · change \(c.id.uuidString)\n" + c.lines.map { "- " + $0 }.joined(separator: "\n")
                if !also.isEmpty { out += "\nAlso undone (they came after it): " + also.map(\.shortId).joined(separator: ", ") }
                return Result(output: out, code: 0, change: c)
            } catch {
                return Result(output: "REFUSED: \(error)", code: 1)
            }
        }

        let fullBefore = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        var lines: [String] = []
        var structural = false
        var moves: [TrackChange.Move] = []
        var notes: [(NodeAddress, NodeNotes.Kind, String, String)] = []
        var snap = Snapshot(before: "", after: "")
        let id = UUID()
        do {
            try Tracks.update(file) { root in
                guard var tracks = root["tracks"]?.array,
                      let ti = tracks.firstIndex(where: { $0["id"]?.string == trackId }) else {
                    throw Refusal("there's no track \"\(trackId)\" in tracks.json")
                }
                guard tracks[ti]["children"]?.array != nil else {
                    throw Refusal("track \(trackId) still uses the old milestones format: re-plan it first")
                }
                let before = tracks[ti]
                var t = before
                for (n, op) in ops.enumerated() {
                    do {
                        let r = try apply(op, to: &t, trackId: trackId)
                        lines.append(r.line)
                        if r.structural { structural = true }
                        if let m = r.move { moves.append(m) }
                        if let note = r.note { notes.append(note) }
                    } catch let e as Refusal {
                        throw Refusal(ops.count > 1 ? "op \(n + 1) (\(op["op"]?.string ?? "?")): \(e.description)" : e.description)
                    }
                }
                guard t != before else { return }
                let errorsBefore = Set(TrackLint.lint(track: before, creating: false, now: now).errors)
                var added = TrackLint.lint(track: t, creating: false, now: now).errors.filter { !errorsBefore.contains($0) }
                added += brokenRefs(before: before, after: t, trackId: trackId)
                if !added.isEmpty { throw RolledBack(lines: lines, structural: structural, errors: added) }
                let compact = OrderedJSON.Format(indent: nil, trailingNewline: false)
                snap = Snapshot(before: before.serialized(compact), after: t.serialized(compact))
                tracks[ti] = t
                root.set("tracks", .array(tracks))
                if root["updated"] != nil { root.set("updated", .string(isoNow(now))) }
            }
        } catch let e as Refusal {
            return Result(output: "REFUSED (nothing changed): \(e.description)", code: 1)
        } catch let e as RolledBack {
            let change = TrackChange(id: id, threadId: threadId, trackId: trackId, date: now, lines: e.lines,
                                     structural: e.structural, status: .rolledBack, problems: e.errors)
            save(change, in: changesDir)
            let out = "ROLLED BACK (nothing changed) · change \(id.uuidString)\nIt would add lint errors:\n"
                + e.errors.map { "- " + $0 }.joined(separator: "\n")
                + "\nFix the edit (all of it goes in one call) and send it again."
            return Result(output: out, code: 1, change: change)
        } catch {
            return Result(output: "REFUSED (nothing changed): \(error)", code: 1)
        }

        // Notes go in after the tracks change is safely written (they're append-only, so Undo doesn't remove them).
        for (a, kind, text, title) in notes {
            _ = try? NodeNotes.append(kind: kind, source: source, body: text, at: a, in: notesDir, title: title)
        }
        guard !snap.before.isEmpty else {
            return Result(output: notes.isEmpty ? "OK: nothing to change (it's already like that)." : "OK: noted.\n"
                          + lines.map { "- " + $0 }.joined(separator: "\n"), code: 0)
        }
        // Notes and threads follow a moved node to its new address.
        for m in moves { moveNotes(from: m.from, to: m.to, notesDir: notesDir) }
        let change = TrackChange(id: id, threadId: threadId, trackId: trackId, date: now, lines: lines,
                                 structural: structural, status: .applied, moves: moves.isEmpty ? nil : moves)
        save(change, in: changesDir)
        write(snap, to: changesDir.appendingPathComponent("\(id.uuidString).snap.json"))
        saveFileSnapshot(fullBefore, id: id, in: changesDir)
        let out = "OK · change \(id.uuidString)\n" + lines.map { "- " + $0 }.joined(separator: "\n")
            + "\n(He sees it as a card with Undo. To undo it yourself: {\"op\":\"undo\",\"change\":\"\(change.shortId)\"})"
        return Result(output: out, code: 0, change: change)
    }

    private struct OpResult {
        var line: String
        var structural = false
        var move: TrackChange.Move?
        var note: (NodeAddress, NodeNotes.Kind, String, String)?
    }

    private static func apply(_ op: OrderedJSON, to t: inout OrderedJSON, trackId: String) throws -> OpResult {
        guard case .object = op else { throw Refusal("each op must be a JSON object") }
        let name = op["op"]?.string ?? ""
        func target(_ key: String = "node") throws -> [String] {
            guard let ref = op[key]?.string else { throw Refusal("\"\(name)\" needs \"\(key)\"") }
            return try resolve(ref, trackId: trackId, in: t)
        }
        func title(_ path: [String]) -> String {
            let n = find(t, path[...])
            return "“" + (n?["title"]?.string ?? n?["name"]?.string ?? path.last ?? trackId) + "”"
        }
        func address(_ path: [String]) -> NodeAddress { NodeAddress(track: trackId, path: path) }

        switch name {
        case "set":
            let path = try target()
            guard case let .object(fields)? = op["fields"], !fields.isEmpty else { throw Refusal("\"set\" needs \"fields\": {…}") }
            let allowed = path.isEmpty ? rootSettable : settable
            for (k, _) in fields where !allowed.contains(k) {
                if k == "done" { throw Refusal("use {\"op\":\"done\"} to check a task off") }
                throw Refusal("\(k) can't be set\(path.isEmpty ? " on the track" : "") (settable: \(allowed.sorted().joined(separator: ", ")))")
            }
            let isGoal = find(t, path[...])?["kind"]?.string == "goal"
            if isGoal, fields.contains(where: { $0.0 == "owner" || $0.0 == "prompt" }) {
                throw Refusal("owner and prompt are for tasks")
            }
            let label = title(path)
            var parts: [String] = []
            var structural = false
            try modify(&t, path[...]) { n in
                for (k, v) in fields {
                    let old = n[k]
                    if v == .null { n.remove(k) } else { n.set(k, v) }
                    if k == "status", v.string?.lowercased() == "dropped" {
                        structural = true
                        parts.append("dropped")
                    } else if k == "status", v == .null {
                        parts.append("reopened")
                    } else if k == "plannedEvent", v == .null {
                        parts.append("cleared its planned block (the planner places it again)")
                    } else if v == .null {
                        parts.append("removed \(k)")
                    } else {
                        parts.append("\(k) \(render(v))" + (old.map { " (was \(render($0)))" } ?? ""))
                    }
                }
            }
            return OpResult(line: "\(label): " + parts.joined(separator: ", "), structural: structural)

        case "done":
            let path = try target()
            guard !path.isEmpty, let n = find(t, path[...]) else { throw Refusal("that's the track itself") }
            guard n["kind"]?.string == "task" else { throw Refusal("\(title(path)) is a goal: a goal's done is computed from its parts") }
            let done = op["done"]?.bool ?? true
            try modify(&t, path[...]) { n in
                n.set("done", .bool(done))
                if !done { n.remove("doneBy"); n.remove("proof") }
            }
            return OpResult(line: (done ? "Checked off " : "Unchecked ") + title(path))

        case "drop", "reopen":
            let path = try target()
            guard !path.isEmpty else { throw Refusal("drop or reopen a node, not the track (park a track instead)") }
            let label = title(path)
            try modify(&t, path[...]) { n in
                if name == "drop" { n.set("status", .string("dropped")) } else { n.remove("status") }
            }
            return OpResult(line: (name == "drop" ? "Dropped " : "Reopened ") + label, structural: name == "drop")

        case "add":
            let parent = try target("parent")
            guard find(t, parent[...])?["kind"]?.string == "goal" else { throw Refusal("the parent must be a goal") }
            guard case let .object(given)? = op["node"] else { throw Refusal("\"add\" needs \"node\": {…}") }
            var node = OrderedJSON.object(given)
            guard let nodeTitle = node["title"]?.string, !nodeTitle.isEmpty else { throw Refusal("the new node needs a \"title\"") }
            let id = node["id"]?.string ?? slug(nodeTitle)
            let taken = Set(allPaths(t).compactMap(\.last))
            guard !taken.contains(id), id != trackId else { throw Refusal("the id \"\(id)\" is taken in this track: pick another") }
            let kind = node["kind"]?.string ?? (node["children"] != nil ? "goal" : "task")
            // id, kind, title first (the file's usual order), then the rest as given.
            var pairs: [(String, OrderedJSON)] = [("id", .string(id)), ("kind", .string(kind)), ("title", .string(nodeTitle))]
            pairs += given.filter { !["id", "kind", "title"].contains($0.0) }
            node = .object(pairs)
            if kind == "task" {
                if node["owner"] == nil { node.set("owner", .string("me")) }
                if node["done"] == nil { node.set("done", .bool(false)) }
            } else if node["rule"] == nil {
                node.set("rule", .string("all"))
            }
            let parentLabel = title(parent)
            try modify(&t, parent[...]) { p in
                var kids = p["children"]?.array ?? []
                let at = try position(op, in: kids) ?? kids.count
                kids.insert(node, at: at)
                p.set("children", .array(kids))
            }
            return OpResult(line: "Added \(kind) “\(nodeTitle)” under \(parentLabel)", structural: true)

        case "move":
            let path = try target()
            guard !path.isEmpty, let node = find(t, path[...]) else { throw Refusal("the track itself can't move") }
            let oldParent = Array(path.dropLast())
            let newParent = op["parent"] == nil ? oldParent : try target("parent")
            guard find(t, newParent[...])?["kind"]?.string == "goal" else { throw Refusal("the new parent must be a goal") }
            if newParent.starts(with: path) { throw Refusal("a node can't move inside itself") }
            if newParent == oldParent, op["before"] == nil, op["after"] == nil, op["index"] == nil {
                throw Refusal("say where: \"before\"/\"after\" a sibling id, \"index\", or a new \"parent\"")
            }
            let label = title(path)
            try modify(&t, oldParent[...]) { p in
                var kids = p["children"]?.array ?? []
                kids.removeAll { $0["id"]?.string == path.last }
                p.set("children", .array(kids))
            }
            var placed = ""
            try modify(&t, newParent[...]) { p in
                var kids = p["children"]?.array ?? []
                let at = try position(op, in: kids) ?? kids.count
                kids.insert(node, at: at)
                p.set("children", .array(kids))
                if let b = op["before"]?.string { placed = " before " + titleOf(kids, b) }
                else if let a = op["after"]?.string { placed = " after " + titleOf(kids, a) }
                else if at == 0 { placed = " to the top" }
                else if at == kids.count - 1 { placed = " to the end" }
            }
            if newParent == oldParent {
                return OpResult(line: "Moved \(label)\(placed)", structural: true)
            }
            let moved = TrackChange.Move(from: address(path).description, to: address(newParent + [path.last!]).description)
            return OpResult(line: "Moved \(label) from \(title(oldParent)) to \(title(newParent))\(placed)", structural: true,
                            move: moved)

        case "delete":
            let path = try target()
            guard !path.isEmpty, let node = find(t, path[...]) else { throw Refusal("the track itself can't be deleted here") }
            let open = openTasks(node)
            let label = title(path)
            if node["kind"]?.string == "goal", open > 0, op["confirmed"]?.bool != true {
                throw Refusal("\(label) has \(open) open task\(open == 1 ? "" : "s"). Ask \(UserName.name) first (or offer to drop it instead); if he says yes, send the same edit again with \"confirmed\": true")
            }
            try modify(&t, path.dropLast()) { p in
                var kids = p["children"]?.array ?? []
                kids.removeAll { $0["id"]?.string == path.last }
                p.set("children", .array(kids))
            }
            let what = node["kind"]?.string == "goal" ? "goal" : "task"
            return OpResult(line: "Deleted \(what) \(label)" + (what == "goal" && open > 0 ? " (\(open) open task\(open == 1 ? "" : "s"))" : ""),
                            structural: true)

        case "note":
            let path = try target()
            guard let text = op["text"]?.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Refusal("\"note\" needs \"text\"")
            }
            let kind = NodeNotes.Kind(rawValue: op["kind"]?.string ?? "note") ?? .note
            let label = title(path)
            return OpResult(line: "Note (\(kind.rawValue)) on \(label)", note: (address(path), kind, text, label))

        case "":
            throw Refusal("each op needs \"op\" (set, done, drop, reopen, add, move, delete, note, undo)")
        default:
            throw Refusal("unknown op \"\(name)\" (set, done, drop, reopen, add, move, delete, note, undo)")
        }
    }

    // MARK: Undo

    /// Put the track back as it was before change `ref` (an id or its first characters). Changes to the same track
    /// made after it are undone too (the whole track goes back), and returned.
    @discardableResult
    public static func undo(_ ref: String, file: URL, changesDir: URL, by: String, now: Date = Date()) throws
        -> (TrackChange, [TrackChange]) {
        let all = changes(in: changesDir)
        let key = ref.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let matches = all.filter { $0.id.uuidString.hasPrefix(key) }
        guard !key.isEmpty, matches.count == 1, var change = matches.first else {
            throw Refusal(matches.isEmpty ? "no change \(ref)" : "\(ref) matches several changes: give more of the id")
        }
        guard change.status == .applied else { throw Refusal("change \(change.shortId) is \(change.status == .undone ? "already undone" : "not applied (it was rolled back)")") }
        guard let snap: Snapshot = read(changesDir.appendingPathComponent("\(change.id.uuidString).snap.json")),
              let before = try? OrderedJSON.parse(snap.before) else { throw Refusal("the snapshot for \(change.shortId) is missing") }
        try Tracks.update(file) { root in
            guard var tracks = root["tracks"]?.array,
                  let ti = tracks.firstIndex(where: { $0["id"]?.string == change.trackId }) else {
                throw Refusal("track \(change.trackId) isn't in tracks.json any more")
            }
            tracks[ti] = before
            root.set("tracks", .array(tracks))
            if root["updated"] != nil { root.set("updated", .string(isoNow(now))) }
        }
        var later: [TrackChange] = []
        for var c in all where c.trackId == change.trackId && c.status == .applied && c.date > change.date && c.id != change.id {
            c.status = .undone
            c.undoneAt = now
            c.undoneBy = "with change \(change.shortId)"
            save(c, in: changesDir)
            later.append(c)
        }
        change.status = .undone
        change.undoneAt = now
        change.undoneBy = by
        save(change, in: changesDir)
        // Moved nodes' notes go back (latest first).
        let notesDir = file.deletingLastPathComponent().appendingPathComponent("notes")
        for c in ([change] + later).sorted(by: { $0.date > $1.date }) {
            for m in (c.moves ?? []).reversed() { moveNotes(from: m.to, to: m.from, notesDir: notesDir) }
        }
        return (change, later)
    }

    /// Whether the track is still exactly as this change left it (else Undo also rolls back what came after).
    public static func isCurrent(_ change: TrackChange, file: URL, changesDir: URL) -> Bool {
        guard let snap: Snapshot = read(changesDir.appendingPathComponent("\(change.id.uuidString).snap.json")),
              let after = try? OrderedJSON.parse(snap.after),
              let root = try? Tracks.load(file).root,
              let now = root["tracks"]?.array?.first(where: { $0["id"]?.string == change.trackId }) else { return false }
        return now == after
    }

    // MARK: The change log

    public static func changes(in dir: URL) -> [TrackChange] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".snap.json") }
            .compactMap { read($0) as TrackChange? }
            .sorted { $0.date < $1.date }
    }

    public static func save(_ change: TrackChange, in dir: URL) {
        write(change, to: dir.appendingPathComponent("\(change.id.uuidString).json"))
    }

    /// The track change id in a `--track-edit` result ("OK · change <id>"), for the card in the transcript.
    public static func changeId(in output: String) -> UUID? {
        guard let r = output.range(of: #"· change [0-9A-Fa-f-]{36}"#, options: .regularExpression) else { return nil }
        return UUID(uuidString: String(output[r].suffix(36)))
    }

    private static func saveFileSnapshot(_ text: String, id: UUID, in dir: URL) {
        guard !text.isEmpty else { return }
        let files = dir.appendingPathComponent("files", isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(at: files, withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: files.appendingPathComponent("\(id.uuidString).json"), options: .atomic)
        let all = ((try? fm.contentsOfDirectory(at: files, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        for (url, _) in all.dropFirst(keepFileSnapshots) { try? fm.removeItem(at: url) }
    }

    private static func moveNotes(from: String, to: String, notesDir: URL) {
        guard let a = NodeAddress(from), let b = NodeAddress(to) else { return }
        let fm = FileManager.default
        let src = NodeNotes.file(for: a, in: notesDir)
        let dst = NodeNotes.file(for: b, in: notesDir)
        guard fm.fileExists(atPath: src.path), !fm.fileExists(atPath: dst.path) else { return }
        try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.moveItem(at: src, to: dst)
        // A goal's own folder (its parts' notes) goes with it.
        let srcDir = src.deletingPathExtension()
        let dstDir = dst.deletingPathExtension()
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: srcDir.path, isDirectory: &isDir), isDir.boolValue, !fm.fileExists(atPath: dstDir.path) {
            try? fm.moveItem(at: srcDir, to: dstDir)
        }
    }

    // MARK: JSON tree helpers (version 2: `children`)

    static func find(_ n: OrderedJSON, _ path: ArraySlice<String>) -> OrderedJSON? {
        guard let id = path.first else { return n }
        guard let kid = n["children"]?.array?.first(where: { $0["id"]?.string == id }) else { return nil }
        return find(kid, path.dropFirst())
    }

    static func modify(_ n: inout OrderedJSON, _ path: ArraySlice<String>, _ change: (inout OrderedJSON) throws -> Void) throws {
        guard let id = path.first else { try change(&n); return }
        guard var kids = n["children"]?.array, let i = kids.firstIndex(where: { $0["id"]?.string == id }) else {
            throw Refusal("no node \(id)")
        }
        try modify(&kids[i], path.dropFirst(), change)
        n.set("children", .array(kids))
    }

    static func allPaths(_ n: OrderedJSON, _ prefix: [String] = []) -> [[String]] {
        (n["children"]?.array ?? []).flatMap { k -> [[String]] in
            guard let id = k["id"]?.string else { return [] }
            return [prefix + [id]] + allPaths(k, prefix + [id])
        }
    }

    /// "ps/ps9", "<track>/ps/ps9", or a unique id ("ps9") or path ending ("ps/ps9") → the id path below the track.
    static func resolve(_ ref: String, trackId: String, in t: OrderedJSON) throws -> [String] {
        var parts = ref.replacingOccurrences(of: "›", with: "/").split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "`")) }
            .filter { !$0.isEmpty }
        if parts.first == trackId, find(t, parts[...]) == nil || parts.count == 1 { parts.removeFirst() }
        if parts.isEmpty { return [] }
        if find(t, parts[...]) != nil { return parts }
        let ends = allPaths(t).filter { $0.count >= parts.count && Array($0.suffix(parts.count)) == parts }
        if ends.count == 1 { return ends[0] }
        if ends.count > 1 {
            throw Refusal("\"\(ref)\" is ambiguous: " + ends.map { $0.joined(separator: "/") }.joined(separator: " or "))
        }
        throw Refusal("there's no node \"\(ref)\" in track \(trackId)")
    }

    private static func position(_ op: OrderedJSON, in kids: [OrderedJSON]) throws -> Int? {
        if let b = op["before"]?.string {
            guard let i = kids.firstIndex(where: { $0["id"]?.string == lastId(b) }) else { throw Refusal("no sibling \"\(b)\" there") }
            return i
        }
        if let a = op["after"]?.string {
            guard let i = kids.firstIndex(where: { $0["id"]?.string == lastId(a) }) else { throw Refusal("no sibling \"\(a)\" there") }
            return i + 1
        }
        if let i = op["index"]?.int { return max(0, min(i, kids.count)) }
        return nil
    }

    private static func lastId(_ ref: String) -> String {
        String(ref.split(separator: "/").last ?? Substring(ref)).trimmingCharacters(in: .whitespaces)
    }

    private static func titleOf(_ kids: [OrderedJSON], _ ref: String) -> String {
        "“" + (kids.first { $0["id"]?.string == lastId(ref) }?["title"]?.string ?? ref) + "”"
    }

    /// `after` / blocked-by entries that pointed at a node in this track before the change and point at nothing now
    /// (it was deleted or moved). The linter can't tell those from addresses in other tracks.
    static func brokenRefs(before: OrderedJSON, after: OrderedJSON, trackId: String) -> [String] {
        func refs(_ n: OrderedJSON, _ path: [String]) -> [(String, String)] {
            var out: [(String, String)] = []
            let here = path.isEmpty ? trackId : path.joined(separator: "/")
            switch n["after"] {
            case .string(let s)?: out.append((here, s))
            case .array(let a)?: out += a.compactMap(\.string).map { (here, $0) }
            default: break
            }
            if let b = n["status"]?["blocked"]?.string ?? n["status"]?["blockedBy"]?.string { out.append((here, b)) }
            for k in n["children"]?.array ?? [] { if let id = k["id"]?.string { out += refs(k, path + [id]) } }
            return out
        }
        func exists(_ ref: String, in t: OrderedJSON) -> Bool {
            var parts = ref.split(separator: "/").map(String.init)
            if parts.first == trackId { parts.removeFirst() }
            return find(t, parts[...]) != nil
        }
        return refs(after, []).filter { exists($0.1, in: before) && !exists($0.1, in: after) }.map {
            "\($0.0): \"\($0.1)\" in after/blocked points at a node this change removed or moved (update or remove it in the same change)."
        }
    }

    static func openTasks(_ n: OrderedJSON) -> Int {
        if n["kind"]?.string == "task" {
            return n["done"]?.bool == true || n["status"]?.string?.lowercased() == "dropped" ? 0 : 1
        }
        if n["status"]?.string?.lowercased() == "dropped" { return 0 }
        return (n["children"]?.array ?? []).reduce(0) { $0 + openTasks($1) }
    }

    public static func slug(_ title: String) -> String {
        let s = title.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let joined = String(s).split(separator: "-").joined(separator: "-")
        return String(joined.prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "-")).isEmpty ? "task" : String(joined.prefix(40))
    }

    private static func render(_ v: OrderedJSON) -> String {
        if let s = v.string { return s }
        return v.serialized(.init(indent: nil, trailingNewline: false))
    }

    private static func isoNow(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f.string(from: d)
    }

    private static func read<T: Decodable>(_ url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let d = JSONDecoder() // dates as numbers: change order needs sub-second precision
        return try? d.decode(T.self, from: data)
    }

    private static func write<T: Encodable>(_ value: T, to url: URL) {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? e.encode(value) { try? data.write(to: url, options: .atomic) }
    }

    // MARK: Command line

    /// `Automate --track-edit <chat thread id> [<json>]` (JSON from stdin when it's left out): the track chat's one
    /// way to change its track. The track comes from the thread's own file, so a chat can only edit its own track.
    public static func commandLine(_ args: [String], store: Store, stdin: () -> String?) -> (output: String, code: Int32)? {
        guard let i = args.firstIndex(of: "--track-edit") else { return nil }
        let usage = "Usage: Automate --track-edit <chat thread id> <<'EOF'\n[{\"op\": \"set\", \"node\": \"…\", \"fields\": {…}}]\nEOF"
        guard i + 1 < args.count, let threadId = UUID(uuidString: args[i + 1]) else { return (usage, 2) }
        guard let thread = store.loadThread(id: threadId) else { return ("REFUSED: no thread \(threadId.uuidString)", 1) }
        guard let a = thread.trackNode.flatMap(NodeAddress.init) else {
            return ("REFUSED: that thread isn't filed under a track, so it has no track to edit", 1)
        }
        let input = i + 2 < args.count && args[i + 2] != "-" ? args[i + 2] : (stdin() ?? "")
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (usage, 2) }
        let r = edit(input, trackId: a.track, threadId: threadId, file: store.tracksFile, notesDir: store.tracksNotesDir,
                     changesDir: store.trackChangesDir)
        return (r.output, r.code)
    }
}

// MARK: - The chat's instructions

extension TrackChat {
    public struct Context: Sendable {
        public struct ThreadLine: Sendable {
            public var id: UUID, title: String, node: String, running: Bool, updated: Date
            public init(id: UUID, title: String, node: String, running: Bool, updated: Date) {
                self.id = id; self.title = title; self.node = node; self.running = running; self.updated = updated
            }
        }
        public struct Block: Sendable {
            public var address: String, title: String, start: Date, end: Date
            /// Already on the calendar (else the planner only suggests it).
            public var onCalendar: Bool
            public init(address: String, title: String, start: Date, end: Date, onCalendar: Bool) {
                self.address = address; self.title = title; self.start = start; self.end = end; self.onCalendar = onCalendar
            }
        }
        public var track: Track
        public var path: [String]
        public var threadId: UUID
        public var app: String
        public var notesDir: URL
        public var project: String?
        /// The folder this chat runs in (its node's folder, see `TrackFolders`) and the track's own folder.
        public var folder: String?
        public var trackFolder: String?
        public var threads: [ThreadLine] = []
        public var blocks: [Block] = []
        public var calendarMode: Captures.CalendarMode = .suggest
        public var changes: [TrackChange] = []
        public var now = Date()

        public init(track: Track, path: [String], threadId: UUID, app: String, notesDir: URL, project: String?) {
            self.track = track; self.path = path; self.threadId = threadId; self.app = app; self.notesDir = notesDir
            self.project = project
        }
    }

    /// Every node under `path` with what a re-plan needs: id path, done, owner, due, estimate, after, status, block.
    public static func outline(_ track: Track, under path: [String], limit: Int = 260) -> [String] {
        guard let top = track.node(at: path) else { return [] }
        var lines: [String] = []
        func walk(_ n: TrackNode, _ p: [String], depth: Int) {
            let pad = String(repeating: "  ", count: depth)
            let id = p.isEmpty ? "(track \(track.id))" : p.joined(separator: "/")
            var line = pad + id + " · "
            if n.isTask {
                line += (n.done ? "[x] " : "[ ] ") + n.title + " · " + n.owner
            } else {
                line += "\(n.title) [goal, \(n.rule.label(parts: n.children.count)), \(Int((Tracks.progress(n) * 100).rounded()))%"
                    + (Tracks.isPrepared(n) ? ", prepared: only Claude's prep is done" : "") + "]"
            }
            if let due = n.due { line += " · due \(due)" }
            if let e = n.estimate { line += " · est \(e)m" }
            if !n.after.isEmpty { line += " · after \(n.after.joined(separator: ", "))" }
            if let s = n.status.label { line += " · \(s)" }
            if let pe = n.plannedEvent { line += " · block \(blockText(pe.start, pe.end))" + (pe.linked ? " (his)" : "") }
            if n.threadId != nil { line += " · has a thread" }
            lines.append(line)
            for c in n.children { walk(c, p + [c.id], depth: depth + 1) }
        }
        walk(top, path, depth: 0)
        if lines.count > limit { return Array(lines.prefix(limit)) + ["… (\(lines.count - limit) more)"] }
        return lines
    }

    static func blockText(_ s: Date, _ e: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE MMM d HH:mm"
        let g = DateFormatter()
        g.locale = Locale(identifier: "en_US_POSIX")
        g.dateFormat = "HH:mm"
        return f.string(from: s) + "–" + g.string(from: e)
    }

    /// The track chat's system prompt, rebuilt every turn (so it sees edits made elsewhere).
    /// Where this chat works: its folder, and the subfolder each top-level goal of the track has.
    static func folderLines(_ c: Context) -> String {
        guard let folder = c.folder else { return "" }
        var out = "\nYour folder (the current directory): \(folder). You're the main thread for it: files for "
            + (c.path.isEmpty ? "the track" : "this goal") + " go here."
        if let root = c.trackFolder {
            let subs = TrackFolders.subfolders(of: c.track).map { "\($0.id) → \($0.folder)/" }
            out += " The track's folder is \(root)" + (subs.isEmpty ? "." : "; each top-level goal has its own subfolder there: "
                + subs.joined(separator: ", ") + ".")
            out += " A thread you hand a task to runs in the folder of the goal it's under."
        }
        return out + "\n"
    }

    public static func systemPrompt(_ c: Context) -> String {
        let t = c.track
        let a = NodeAddress(track: t.id, path: c.path)
        let focus = t.node(at: c.path)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEEE yyyy-MM-dd HH:mm zzz"
        let cmd = "'\(c.app)' --track-edit \(c.threadId.uuidString)"
        let whereLine = c.path.isEmpty
            ? "the track \(t.name) (`\(t.id)`)"
            : "the goal “\(focus?.title ?? a.description)” (`\(a.description)`) in the track \(t.name) (`\(t.id)`)"
        let calendar = c.calendarMode == .auto
            ? "Calendar (auto mode): you may put work blocks for tasks you re-plan on his calendar yourself."
            : "Calendar (suggest mode): don't put blocks on his calendar yourself. When a re-plan needs time, propose " +
              "blocks in your reply (\"→ suggested block: PS9, Thu 3:00–5:00 PM\") and create them only after he says yes."
        var out = """
        You're the track chat for \(whereLine), docked in Automate's Tracks page. \(UserName.Name) talks to you to re-plan \
        and reorganize it ("push the demo to next week", "I don't want to do the directories, drop them", "do PS9 \
        before A7", "start the SCC002 fix"). Now: \(f.string(from: c.now)).
        \(folderLines(c))
        Every change to this track goes through Automate's edit command. Don't edit tracks.json for it yourself and \
        don't use --track-set (those skip the checks and the Undo):
          \(cmd) <<'EOF'
          [ {"op": "…", …}, … ]
          EOF
        One call = one change: its ops are applied, linted and undone together. "node" = the id path below the track \
        as in the outline (e.g. "problem-sets/ps9"; a unique id alone works too; "" = the track itself). Ops:
        - {"op":"set","node":N,"fields":{"due":"YYYY-MM-DD[THH:MM]","after":["<path>"],"status":"in-progress" | \
        {"waiting":"who","until":"YYYY-MM-DD"} | null,"estimate":<minutes>,"workType":"deep|admin|errand|social|moment",\
        "plannedEvent":null,"title":…,"owner":"me|claude|draft","prompt":…,"why":…}}. null removes a key; \
        plannedEvent null frees the task's block so Automate's planner places it again (do that when you move a due).
        - {"op":"done","node":N} (or "done":false): a task he says he did. Never a goal: a goal's done is computed.
        - {"op":"drop","node":N} / {"op":"reopen","node":N}: not doing it (kept, greyed) / back on.
        - {"op":"add","parent":G,"node":{"id":"kebab-id","kind":"task","title":…,"owner":"me","due":…},"before":"<sibling id>"} \
        ("after" or "index" also work; goals: "kind":"goal","rule":"all|any","children":[…]).
        - {"op":"move","node":N,"parent":G,"after":"<sibling id>"}: reorder (leave out "parent") or move under another goal.
        - {"op":"delete","node":N}: only when he says delete/remove (drop keeps the history). A goal with open tasks is \
        refused until he says yes here; then send it again with "confirmed": true.
        - {"op":"note","node":N,"kind":"handoff|fact|decision|note","text":"…"}: append to that node's notes.
        - {"op":"undo","change":"<id>"}: put the track back as it was before that change (and after it, if later ones).
        Automate lints the track after each call: if the change would add a lint error, nothing is written and you get \
        the errors; fix it (e.g. also update `after` entries that pointed at a node you moved or deleted) and send the \
        whole change again. He sees every change as a card with an Undo button.

        Rules: edit only this track (`\(t.id)`): never another track's nodes (pointing at them in `after` is fine). \
        Small things he states (a new due, "I did X", an estimate) just do. Reorder, move, drop, add or delete only \
        when he asks for it. Ids: short kebab-case, unique in the track; claude/draft tasks need a "prompt" (under 60 \
        words). If he's vague, make the obvious change and say what you did rather than asking.
        Work sessions: to start work ("start the SCC002 fix"), hand it out with a dispatch file (see the coordinator \
        note) with "track" = the task's full address (`\(t.id)/<path>`) and "project" = \(c.project.map { "\"\($0)\"" } ?? "none (a research thread)") \
        unless the task says otherwise; the thread is filed under that node. Mark the task "in-progress".
        \(calendar) To create a block: Google Calendar create_event, title = the task's title, no attendees, \
        description = "<track › goal › task>\\nautomate://track/<address>\\n#tracks (planned by Automate)"; then record \
        it: set plannedEvent {"id":"<event id>","start":"YYYY-MM-DDTHH:MM","end":"…"} on the task.
        Reply short (he may read it on his phone): what you changed, one line each, then anything you need from him.
        """

        out += "\n\nThe track now (re-read every turn; edits made elsewhere show here):\n"
            + outline(t, under: c.path).joined(separator: "\n")
        if !c.path.isEmpty {
            out += "\n\nThe rest of the track, for context:\n" + TrackLint.outline(t, levels: 2).joined(separator: "\n")
        }
        let brief = TrackContext.brief(track: t, address: a, notesDir: c.notesDir, now: c.now)
        if !brief.isEmpty { out += "\n\n" + brief }
        if !c.threads.isEmpty {
            out += "\n\nThreads filed under it:\n" + c.threads.prefix(20).map {
                "- \($0.id.uuidString) · \($0.title) · \($0.node) · \($0.running ? "working" : "idle")"
            }.joined(separator: "\n")
        }
        if !c.blocks.isEmpty {
            out += "\n\nUpcoming blocks for its tasks:\n" + c.blocks.prefix(20).map {
                "- \(blockText($0.start, $0.end)) · \($0.title) (\($0.address))" + ($0.onCalendar ? "" : " · suggested by the planner, not on the calendar")
            }.joined(separator: "\n")
        }
        let recent = c.changes.suffix(8)
        if !recent.isEmpty {
            out += "\n\nYour recent changes (newest last):\n" + recent.map { ch in
                let state = ch.status == .applied ? "applied" : ch.status == .undone ? "UNDONE by \(ch.undoneBy ?? "him")" : "rolled back"
                return "- \(ch.shortId) · \(state): " + ch.lines.joined(separator: "; ")
            }.joined(separator: "\n")
        }
        return out
    }
}
