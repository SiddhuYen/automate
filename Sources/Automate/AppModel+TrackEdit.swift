import Foundation
import AutomateCore

/// The Add / Edit sheet's draft (a task, a goal, or the track itself).
struct NodeEditDraft: Identifiable, Equatable {
    enum Mode: Equatable {
        case add(parent: [String])
        case edit(path: [String])
        case track
    }

    struct Fields: Equatable {
        var title = ""
        var hasDue = false
        var due = Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: Date()) ?? Date()
        var dueHasTime = false
        var owner = "me"
        var prompt = ""
        var why = ""
        /// "all", "any" or "atLeast".
        var rule = "all"
        var atLeast = 2
        /// A new goal's first task (a goal can't be empty).
        var firstTask = ""
        // The track only.
        var name = ""
        var vision = ""
        var standing = ""
        var group = "active"
    }

    let id = UUID()
    var track: String
    var mode: Mode
    var isGoal: Bool
    var fields: Fields
    /// As the sheet opened: only what you changed is written (so a due the sheet can't show exactly is kept).
    let initial: Fields

    init(track: String, mode: Mode, isGoal: Bool, fields: Fields = Fields()) {
        self.track = track; self.mode = mode; self.isGoal = isGoal; self.fields = fields; initial = fields
    }

    var isAdd: Bool { if case .add = mode { return true }; return false }
}

/// A node waiting for "Delete" in the confirmation alert (goals with parts).
struct NodeDeleteRequest: Identifiable, Equatable {
    let id = UUID()
    var track: String
    var path: [String]
    var title: String
    var openTasks: Int
}

/// Editing tracks by hand on the Tracks page. Every edit goes through the same engine as the track chat
/// (`TrackChat.edit`): one change at a time, linted (rolled back if it would add errors), logged with a snapshot,
/// and undoable from the banner right after or from the ⋯ menu.
extension AppModel {
    // MARK: Opening the sheet

    func addNodeDraft(track: String, parent: [String], goal: Bool) {
        nodeEditDraft = NodeEditDraft(track: track, mode: .add(parent: parent), isGoal: goal)
    }

    func editNodeDraft(track: Track, path: [String]) {
        if path.isEmpty {
            var f = NodeEditDraft.Fields()
            f.name = track.name
            f.title = track.root.title
            f.vision = track.vision
            f.standing = track.standing
            f.group = track.group
            Self.fill(&f, due: track.goalDate)
            Self.fill(&f, rule: track.root.rule, parts: track.root.children.count)
            nodeEditDraft = NodeEditDraft(track: track.id, mode: .track, isGoal: true, fields: f)
            return
        }
        guard let n = track.node(at: path) else { return }
        var f = NodeEditDraft.Fields()
        f.title = n.title
        f.owner = n.owner
        f.prompt = n.prompt ?? ""
        f.why = n.why ?? ""
        Self.fill(&f, due: n.due)
        Self.fill(&f, rule: n.rule, parts: n.children.count)
        nodeEditDraft = NodeEditDraft(track: track.id, mode: .edit(path: path), isGoal: !n.isTask, fields: f)
    }

    private static func fill(_ f: inout NodeEditDraft.Fields, due: String?) {
        guard let due, let d = Tracks.dueDate(due) else { return }
        f.hasDue = true
        f.dueHasTime = due.contains("T")
        f.due = d
    }

    private static func fill(_ f: inout NodeEditDraft.Fields, rule: GoalRule, parts: Int) {
        switch rule {
        case .all: f.rule = "all"
        case .any: f.rule = "any"
        case .atLeast(let k): f.rule = "atLeast"; f.atLeast = k
        }
        if f.rule != "atLeast" { f.atLeast = max(1, min(2, parts)) }
    }

    // MARK: Saving

    /// Write the sheet. Returns false (and says why in the banner) if nothing was written.
    @discardableResult
    func saveNodeEdit(_ d: NodeEditDraft) -> Bool {
        let f = d.fields, was = d.initial
        let title = f.title.trimmingCharacters(in: .whitespacesAndNewlines)
        switch d.mode {
        case .add(let parent):
            guard !title.isEmpty, let track = track(d.track) else { return false }
            let first = f.firstTask.trimmed
            if d.isGoal, first.isEmpty { banner = "A new goal needs its first task."; return false }
            var node: [(String, OrderedJSON)] = [("id", .string(freeId(for: title, in: track))),
                                                 ("kind", .string(d.isGoal ? "goal" : "task")),
                                                 ("title", .string(title))]
            if d.isGoal {
                node.append(("rule", ruleJSON(f)))
                let taskId = freeId(for: first, in: track, also: [freeId(for: title, in: track)])
                node.append(("children", .array([.object([("id", .string(taskId)), ("kind", .string("task")),
                                                          ("title", .string(first)), ("owner", .string("me")),
                                                          ("done", .bool(false))])])))
            } else {
                node.append(("owner", .string(f.owner)))
                node.append(("done", .bool(false)))
            }
            if f.hasDue { node.append(("due", .string(dueString(f)))) }
            if !f.why.trimmed.isEmpty { node.append(("why", .string(f.why.trimmed))) }
            if !d.isGoal, !f.prompt.trimmed.isEmpty { node.append(("prompt", .string(f.prompt.trimmed))) }
            let op = OrderedJSON.object([("op", .string("add")), ("parent", .string(ref(d.track, parent))),
                                         ("node", .object(node))])
            guard let change = applyTrackEdit(d.track, [op]) else { return false }
            if change.status == .applied, let id = node.first?.1.string {
                highlightTrackPath = parent + [id]
            }
            return true

        case .edit(let path):
            var fields: [(String, OrderedJSON)] = []
            if !title.isEmpty, title != was.title { fields.append(("title", .string(title))) }
            dueFields(f, was, key: "due", into: &fields)
            if f.why.trimmed != was.why.trimmed { fields.append(("why", f.why.trimmed.isEmpty ? .null : .string(f.why.trimmed))) }
            if d.isGoal {
                if f.rule != was.rule || (f.rule == "atLeast" && f.atLeast != was.atLeast) { fields.append(("rule", ruleJSON(f))) }
            } else {
                if f.owner != was.owner { fields.append(("owner", .string(f.owner))) }
                if f.prompt.trimmed != was.prompt.trimmed {
                    fields.append(("prompt", f.prompt.trimmed.isEmpty ? .null : .string(f.prompt.trimmed)))
                }
            }
            guard !fields.isEmpty else { return true }
            return applyTrackEdit(d.track, [setOp(ref(d.track, path), fields)]) != nil

        case .track:
            var fields: [(String, OrderedJSON)] = []
            let name = f.name.trimmed
            if !name.isEmpty, name != was.name.trimmed { fields.append(("name", .string(name))) }
            if !title.isEmpty, title != was.title { fields.append(("title", .string(title))) }
            if f.vision.trimmed != was.vision.trimmed { fields.append(("vision", .string(f.vision.trimmed))) }
            if f.standing.trimmed != was.standing.trimmed { fields.append(("standing", .string(f.standing.trimmed))) }
            if f.group != was.group { fields.append(("group", .string(f.group))) }
            dueFields(f, was, key: "goalDate", dateOnly: true, into: &fields)
            if f.rule != was.rule || (f.rule == "atLeast" && f.atLeast != was.atLeast) { fields.append(("rule", ruleJSON(f))) }
            guard !fields.isEmpty else { return true }
            return applyTrackEdit(d.track, [setOp(d.track, fields)]) != nil
        }
    }

    private func dueFields(_ f: NodeEditDraft.Fields, _ was: NodeEditDraft.Fields, key: String, dateOnly: Bool = false,
                           into fields: inout [(String, OrderedJSON)]) {
        if !f.hasDue {
            if was.hasDue { fields.append((key, .null)) }
            return
        }
        let s = dueString(f, dateOnly: dateOnly)
        if !was.hasDue || s != dueString(was, dateOnly: dateOnly) { fields.append((key, .string(s))) }
    }

    /// "YYYY-MM-DD" (due at the end of the day) or "YYYY-MM-DDTHH:MM" (local time).
    private func dueString(_ f: NodeEditDraft.Fields, dateOnly: Bool = false) -> String {
        let day = DayLog.dayKey(f.due)
        guard f.dueHasTime, !dateOnly else { return day }
        let c = Calendar.current.dateComponents([.hour, .minute], from: f.due)
        return day + String(format: "T%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    private func ruleJSON(_ f: NodeEditDraft.Fields) -> OrderedJSON {
        switch f.rule {
        case "any": return .string("any")
        case "atLeast": return .object([("atLeast", .number(String(max(1, f.atLeast))))])
        default: return .string("all")
        }
    }

    // MARK: Move, delete

    func moveNode(track: String, path: [String], toParent parent: [String]) {
        applyTrackEdit(track, [.object([("op", .string("move")), ("node", .string(ref(track, path))),
                                        ("parent", .string(ref(track, parent)))])])
    }

    /// Up (-1) or down (+1) among its siblings.
    func moveNode(track: String, path: [String], by step: Int) {
        guard let t = self.track(track), let id = path.last,
              let siblings = t.node(at: Array(path.dropLast()))?.children,
              let i = siblings.firstIndex(where: { $0.id == id }) else { return }
        let j = i + step
        guard siblings.indices.contains(j) else { return }
        applyTrackEdit(track, [.object([("op", .string("move")), ("node", .string(ref(track, path))),
                                        (step < 0 ? "before" : "after", .string(siblings[j].id))])])
    }

    /// Goals with parts ask first (in the Tracks page's alert); a task or an empty goal goes at once, with Undo.
    func requestDelete(track: Track, path: [String]) {
        guard let n = track.node(at: path), !path.isEmpty else { return }
        if n.children.isEmpty {
            deleteNode(track: track.id, path: path)
        } else {
            nodeDeleteRequest = NodeDeleteRequest(track: track.id, path: path, title: n.title,
                                                  openTasks: Self.openTaskCount(n))
        }
    }

    func deleteNode(track: String, path: [String]) {
        applyTrackEdit(track, [.object([("op", .string("delete")), ("node", .string(ref(track, path))),
                                        ("confirmed", .bool(true))])])
    }

    // MARK: The engine

    /// Apply ops to one track as one change. On success: reload, offer Undo. Otherwise the banner says why.
    @discardableResult
    func applyTrackEdit(_ trackId: String, _ ops: [OrderedJSON]) -> TrackChange? {
        let input = OrderedJSON.array(ops).serialized(.init(indent: nil, trailingNewline: false))
        let r = TrackChat.edit(input, trackId: trackId, threadId: nil, file: store.tracksFile, notesDir: store.tracksNotesDir,
                               changesDir: store.trackChangesDir, source: "you")
        reloadTracks(force: true)
        reloadTrackChanges()
        guard r.code == 0 else {
            if let c = r.change, c.status == .rolledBack {
                banner = "Didn't save: it would break the track (" + (c.problems ?? []).joined(separator: "; ") + ")."
            } else {
                let text = r.output.replacingOccurrences(of: "REFUSED (nothing changed): ", with: "")
                    .replacingOccurrences(of: "REFUSED: ", with: "")
                banner = "Didn't save: " + text
            }
            return r.change
        }
        if let change = r.change, change.status == .applied {
            undo = UndoAction(text: change.lines.joined(separator: "; ")) { [weak self] in
                self?.undoTrackChange(change)
            }
        }
        return r.change
    }

    /// The last change to this track that's still applied (for "Undo …" in the ⋯ menu).
    func lastUndoableChange(track: String) -> TrackChange? {
        trackChanges.filter { $0.trackId == track && $0.status == .applied }.max { $0.date < $1.date }
    }

    /// An id from the title that no node in the track uses yet ("read-ch-3", "read-ch-3-2", …).
    func freeId(for title: String, in track: Track, also: Set<String> = []) -> String {
        var taken: Set<String> = also.union([track.id])
        func walk(_ n: TrackNode) { for c in n.children { taken.insert(c.id); walk(c) } }
        walk(track.root)
        let base = TrackChat.slug(title)
        var id = base, n = 2
        while taken.contains(id) { id = "\(base)-\(n)"; n += 1 }
        return id
    }

    static func openTaskCount(_ n: TrackNode) -> Int {
        if n.isDropped { return 0 }
        if n.isTask { return n.done ? 0 : 1 }
        return n.children.reduce(0) { $0 + openTaskCount($1) }
    }

    private func ref(_ track: String, _ path: [String]) -> String { ([track] + path).joined(separator: "/") }

    private func setOp(_ node: String, _ fields: [(String, OrderedJSON)]) -> OrderedJSON {
        .object([("op", .string("set")), ("node", .string(node)), ("fields", .object(fields))])
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
