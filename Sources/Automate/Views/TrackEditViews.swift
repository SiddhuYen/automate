import SwiftUI
import AutomateCore

/// Add a task or goal, or edit one (or the track itself). Only the fields you change are written.
struct NodeEditSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: NodeEditDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(heading).font(.title3.weight(.semibold))
                if let place { Text(place).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
            }
            Form {
                if draft.mode == .track {
                    TextField("Name", text: $draft.fields.name, prompt: Text("Short, for lists"))
                    TextField("Goal", text: $draft.fields.title)
                    TextField("Vision", text: $draft.fields.vision, axis: .vertical).lineLimit(1...3)
                    Picker("Group", selection: $draft.fields.group) {
                        Text("Active").tag("active")
                        Text("School").tag("school")
                        Text("Parked").tag("parked")
                    }
                } else {
                    TextField("Title", text: $draft.fields.title,
                              prompt: Text(draft.isGoal ? "e.g. Problem sets strong" : "e.g. Draft the intro"))
                }
                if draft.isGoal, draft.isAdd {
                    TextField("First task", text: $draft.fields.firstTask, prompt: Text("A goal needs at least one task"))
                }
                if !draft.isGoal {
                    Picker("Who does it", selection: $draft.fields.owner) {
                        Text("Me").tag("me")
                        Text("Claude").tag("claude")
                        Text("Claude drafts, I finish").tag("draft")
                    }
                }
                Toggle(draft.mode == .track ? "Goal date" : "Due", isOn: $draft.fields.hasDue)
                if draft.fields.hasDue {
                    HStack {
                        DatePicker("", selection: $draft.fields.due,
                                   displayedComponents: draft.fields.dueHasTime && draft.mode != .track ? [.date, .hourAndMinute] : [.date])
                            .labelsHidden()
                        if draft.mode != .track { Toggle("At a time", isOn: $draft.fields.dueHasTime) }
                    }
                }
                if draft.isGoal {
                    Picker("Done when", selection: $draft.fields.rule) {
                        Text("All parts are done").tag("all")
                        Text("Any one part is done").tag("any")
                        if !draft.isAdd { Text("Some of the parts are done").tag("atLeast") }
                    }
                    if draft.fields.rule == "atLeast" {
                        Stepper("At least \(draft.fields.atLeast) of \(parts)", value: $draft.fields.atLeast, in: 1...max(1, parts))
                    }
                }
                if draft.mode == .track {
                    TextField("Standing", text: $draft.fields.standing, prompt: Text("Where it stands now"), axis: .vertical)
                        .lineLimit(2...5)
                } else {
                    TextField("Why", text: $draft.fields.why, prompt: Text("Optional: why it serves the goal above"), axis: .vertical)
                        .lineLimit(1...3)
                }
                if !draft.isGoal, draft.fields.owner != "me" || !draft.fields.prompt.isEmpty {
                    TextField("Prompt", text: $draft.fields.prompt, prompt: Text("Optional: what to ask Claude in its thread"),
                              axis: .vertical)
                        .lineLimit(2...6)
                }
            }
            .formStyle(.columns)
            HStack {
                Text("Undo is in the banner right after, and in the ⋯ menu.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(draft.isAdd ? "Add" : "Save") {
                    if model.saveNodeEdit(draft) { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private var heading: String {
        switch draft.mode {
        case .add: return draft.isGoal ? "New goal" : "New task"
        case .edit: return draft.isGoal ? "Edit goal" : "Edit task"
        case .track: return "Edit track"
        }
    }

    /// "In Algorithms › Problem sets".
    private var place: String? {
        guard let t = model.track(draft.track) else { return nil }
        let path: [String]
        switch draft.mode {
        case .add(let p): path = p
        case .edit(let p): path = Array(p.dropLast())
        case .track: return nil
        }
        let crumbs = TrackNav.crumbs(t, path: path).map(\.title).dropFirst()
        return "In " + crumbs.joined(separator: " › ")
    }

    private var parts: Int {
        if case .edit(let p) = draft.mode { return model.track(draft.track)?.node(at: p)?.children.count ?? 1 }
        if draft.mode == .track { return model.track(draft.track)?.root.children.count ?? 1 }
        return 1
    }

    private var canSave: Bool {
        let f = draft.fields
        if draft.mode == .track { return !f.name.trimmingCharacters(in: .whitespaces).isEmpty }
        if f.title.trimmingCharacters(in: .whitespaces).isEmpty { return false }
        if draft.isGoal, draft.isAdd, f.firstTask.trimmingCharacters(in: .whitespaces).isEmpty { return false }
        return true
    }
}

/// Edit, add under, reorder, move and delete: for any node's context menu (and the ⋯ menu of a level).
struct NodeEditMenuItems: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]
    let node: TrackNode

    var body: some View {
        Button(path.isEmpty ? "Edit Track…" : node.isTask ? "Edit Task…" : "Edit Goal…") {
            model.editNodeDraft(track: track, path: path)
        }
        if !node.isTask {
            Button("Add Task Here…") { model.addNodeDraft(track: track.id, parent: path, goal: false) }
            Button("Add Goal Here…") { model.addNodeDraft(track: track.id, parent: path, goal: true) }
        }
        if !path.isEmpty {
            let siblings = track.node(at: Array(path.dropLast()))?.children ?? []
            let i = siblings.firstIndex { $0.id == node.id }
            Button("Move Up") { model.moveNode(track: track.id, path: path, by: -1) }
                .disabled(i == nil || i == 0)
            Button("Move Down") { model.moveNode(track: track.id, path: path, by: 1) }
                .disabled(i == nil || i == siblings.count - 1)
            Menu("Move To") {
                ForEach(destinations, id: \.0) { p, n, depth in
                    Button(String(repeating: "   ", count: depth) + (p.isEmpty ? track.name + " (top level)" : n.title)) {
                        model.moveNode(track: track.id, path: path, toParent: p)
                    }
                }
            }
            Button(node.isTask || node.children.isEmpty ? "Delete" : "Delete…", role: .destructive) {
                model.requestDelete(track: track, path: path)
            }
        }
    }

    /// Goals it could go under: not where it is, not inside itself.
    private var destinations: [([String], TrackNode, Int)] {
        var out: [([String], TrackNode, Int)] = [([], track.root, 0)]
        func walk(_ n: TrackNode, _ p: [String], _ depth: Int) {
            for c in n.children where !c.isTask {
                let cp = p + [c.id]
                if cp == path { continue }
                out.append((cp, c, depth))
                walk(c, cp, depth + 1)
            }
        }
        walk(track.root, [], 1)
        let parent = Array(path.dropLast())
        return out.filter { $0.0 != parent }
    }
}

/// "+ Add Task   + Add Goal" under a level's parts.
struct LevelAddButtons: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]

    var body: some View {
        HStack(spacing: 14) {
            Button { model.addNodeDraft(track: track.id, parent: path, goal: false) } label: {
                Label("Add Task", systemImage: "plus")
            }
            Button { model.addNodeDraft(track: track.id, parent: path, goal: true) } label: {
                Label("Add Goal", systemImage: "plus.square.on.square")
            }
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

/// "Undo: Added task “…”" for the track's latest change, in the ⋯ menu.
struct UndoTrackChangeItem: View {
    @Environment(AppModel.self) private var model
    let track: Track

    var body: some View {
        if let c = model.lastUndoableChange(track: track.id) {
            let line = c.lines.first ?? "last change"
            Button("Undo: " + (line.count > 50 ? String(line.prefix(49)) + "…" : line)) { model.undoTrackChange(c) }
        }
    }
}

extension View {
    /// The Add / Edit sheet and the Delete confirmation, wherever tracks are shown.
    func trackEditSheets(_ model: AppModel) -> some View {
        self
            .sheet(item: Binding(get: { model.nodeEditDraft }, set: { model.nodeEditDraft = $0 })) { draft in
                NodeEditSheet(draft: draft)
            }
            .alert(model.nodeDeleteRequest.map { "Delete “\($0.title)”?" } ?? "",
                   isPresented: Binding(get: { model.nodeDeleteRequest != nil }, set: { if !$0 { model.nodeDeleteRequest = nil } }),
                   presenting: model.nodeDeleteRequest) { r in
                Button("Delete", role: .destructive) { model.deleteNode(track: r.track, path: r.path) }
                Button("Cancel", role: .cancel) {}
            } message: { r in
                Text((r.openTasks > 0 ? "It has \(r.openTasks) open task\(r.openTasks == 1 ? "" : "s"), deleted with it. " : "")
                     + "Dropping it instead keeps the history. You can undo right after.")
            }
    }
}
