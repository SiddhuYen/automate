import AppKit
import SwiftUI
import AutomateCore

/// One level of a track: the track itself or any goal in it. A header (breadcrumb, %, rule, standing), "Next steps"
/// for the whole subtree, then its goal parts as cards and its tasks as a list (or the Timeline), and everything else
/// folded into Details.
struct TrackLevelView: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]
    /// Cards | Tree | Timeline, the same for every level.
    @AppStorage("trackDetailMode") private var mode = TracksMode.tree.rawValue
    var forceMode: TracksMode? = nil
    var detailsOpen = false
    @State private var showDetails: Bool? = nil

    var body: some View {
        let node = track.node(at: path) ?? track.root
        let moot = TrackLevel.isMoot(track, path: path)
        let timeline = (forceMode?.rawValue ?? mode) == TracksMode.timeline.rawValue
        let branches = (forceMode?.rawValue ?? mode) == TracksMode.branches.rawValue
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 10) {
                LevelBreadcrumb(track: track, path: path)
                Spacer()
                TracksModePicker(mode: Binding(get: { forceMode?.rawValue ?? mode }, set: { mode = $0 }))
                TrackChatButton(address: NodeAddress(track: track.id, path: path))
                LevelMenu(track: track, path: path, node: node)
            }
            if let error = model.tracksError {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            LevelHeader(track: track, path: path, node: node, moot: moot)
            if !timeline && !branches { NextStepsStrip(track: track, path: path) }
            if !timeline && !branches { NodeBidList(address: NodeAddress(track: track.id, path: path).description) }
            if timeline {
                TimelineList(tracks: [track], under: path) { trackId, p in
                    mode = TracksMode.tree.rawValue
                    model.openNode(NodeAddress(track: trackId, path: p).description)
                }
            } else if branches {
                TrackTreeView(track: track, path: path) { p in
                    mode = TracksMode.tree.rawValue
                    model.openNode(NodeAddress(track: track.id, path: p).description)
                }
            } else {
                LevelParts(track: track, path: path, node: node, moot: moot)
            }
            DisclosureGroup(isExpanded: Binding(get: { showDetails ?? detailsOpen }, set: { showDetails = $0 })) {
                LevelDetails(track: track, path: path, node: node).padding(.top, 10)
            } label: {
                Text("Details").font(.callout.weight(.medium)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .frame(maxWidth: branches ? .infinity : 1100, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Tracks › Algorithms › Problem sets › PS8 submitted (each crumb opens its level).
struct LevelBreadcrumb: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]

    var body: some View {
        let crumbs = TrackNav.crumbs(track, path: path)
        HStack(spacing: 5) {
            ForEach(Array(crumbs.enumerated()), id: \.offset) { i, c in
                if i > 0 { Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary) }
                if i == crumbs.count - 1 {
                    Text(c.title).fontWeight(.semibold).lineLimit(1)
                } else {
                    Button(c.title) { model.openTrackLevel(c.track, c.path) }
                        .buttonStyle(.link)
                        .lineLimit(1)
                }
            }
        }
        .help("Esc or ⌘[ goes up one level")
    }
}

/// ⋯ in the level's header: the commands that used to sit on the page.
struct LevelMenu: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]
    let node: TrackNode

    var body: some View {
        Menu {
            if path.isEmpty {
                Button("Re-plan This Track…") { model.replan(track) }
            }
            Button("Chat About This \(path.isEmpty ? "Track" : "Goal")") { model.openTrackChat(NodeAddress(track: track.id, path: path)) }
            Button("New Thread on This Goal") { model.startNodeThread(track: track, path: path) }
            if path.isEmpty {
                Button("Work on This Goal") { model.workOnGoal(track: track, path: path) }
                Button("Make This Recurring…") { model.makeRecurring(track: track, path: path) }
            } else {
                NodeMenuItems(track: track, path: path, node: node)
            }
            Divider()
            NodeEditMenuItems(track: track, path: path, node: node)
            UndoTrackChangeItem(track: track)
            Divider()
            Button("Show tracks.json in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.store.tracksFile]) }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More for this level")
    }
}

struct LevelHeader: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]
    let node: TrackNode
    let moot: Bool

    var body: some View {
        let tint = model.trackTint(track)
        let hold = Tracks.holds(track, in: model.tracks)[path]
        HStack(alignment: .top, spacing: 20) {
            ProgressRing(value: Tracks.progress(node), size: 76, lineWidth: 8, tint: tint)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(path.isEmpty ? track.name : node.title)
                        .font(.title.weight(.semibold))
                        .textSelection(.enabled)
                    if !node.children.isEmpty { RuleBadge(rule: node.rule, parts: node.children.count) }
                    if !Tracks.isComplete(node) { StatusBadge(status: node.status, hold: hold) }
                    if Tracks.isPrepared(node) { PreparedTag() }
                    if moot { FinishTag(finish: .notNeeded) }
                }
                if path.isEmpty {
                    if !track.vision.isEmpty, track.vision != track.name {
                        Text(track.vision).font(.title3).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    GoalDateLine(track: track).font(.subheadline)
                    if !track.standing.isEmpty {
                        Text(track.standing).foregroundStyle(.secondary).lineLimit(4).textSelection(.enabled)
                            .help(track.standing)
                    }
                    if model.settings.effortEstimates { CapacityWarningsView(trackId: track.id, compact: true) }
                } else {
                    if let due = node.due {
                        HStack(spacing: 4) {
                            Image(systemName: "flag").foregroundStyle(.secondary)
                            DueLabel(due: due, done: Tracks.isComplete(node))
                        }
                        .font(.subheadline)
                    }
                    if let why = node.why {
                        Text(why).foregroundStyle(.secondary).lineLimit(4).textSelection(.enabled)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// The next 3 open tasks anywhere under this level, soonest first, each with the sub-track it sits in.
struct NextStepsStrip: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]

    var body: some View {
        let items = TrackLevel.next(track, under: path, in: model.tracks, limit: 3)
        let tint = model.trackTint(track)
        VStack(alignment: .leading, spacing: 8) {
            Text("NEXT STEPS").font(.caption.weight(.bold)).foregroundStyle(tint)
            if items.isEmpty {
                NextLine(track: track, path: path, plain: true)
            }
            ForEach(items) { item in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    CheckButton(done: false) { model.setItemDone(true, item) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).lineLimit(1)
                        if let label = TrackLevel.label(item, from: path, in: track) {
                            Button(label) { model.openNode(NodeAddress(track: track.id, path: item.path).description) }
                                .buttonStyle(.plain)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .help("Open the level it's in")
                        }
                    }
                    if item.node.status == .inProgress { StatusBadge(status: .inProgress, hold: nil) }
                    if item.node.isTask, item.node.owner != "me" { OwnerBadge(owner: item.node.owner) }
                    Spacer(minLength: 8)
                    if item.node.isTask { TaskThreadButton(track: track, path: item.path, task: item.node, small: true) }
                    DueLabel(due: item.dueText, done: false)
                }
                .contextMenu {
                    if item.node.isTask { TaskMenuItems(track: track, path: item.path, task: item.node) }
                    Button("Show in Its Goal") { model.openNode(NodeAddress(track: track.id, path: item.path).description) }
                    Button("Edit…") { model.editNodeDraft(track: track, path: item.path) }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// "Next: Q4 Programming Search   Today 1:00 PM", or why nothing is next (met, waiting, blocked).
struct NextLine: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]
    /// Only the reason, without "Next:" (inside the Next steps strip).
    var plain = false

    var body: some View {
        let node = track.node(at: path) ?? track.root
        let next = plain ? nil : TrackLevel.next(track, under: path, in: model.tracks, limit: 1).first
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let next {
                Text("Next:").foregroundStyle(.secondary)
                Text(next.title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 6)
                DueLabel(due: next.dueText, done: false)
            } else if Tracks.isComplete(node) {
                Label("Goal met", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            } else if TrackLevel.isMoot(track, path: path) {
                Text("Not needed: the goal above is met").foregroundStyle(.secondary)
            } else if let hold = TrackLevel.heldReason(track, under: path, in: model.tracks) {
                Label(hold.label.prefix(1).uppercased() + hold.label.dropFirst(), systemImage: "hourglass")
                    .foregroundStyle(.orange).lineLimit(1)
            } else {
                Text("No open tasks").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }
}

/// A level's parts: goal cards, then its tasks as a list, then met / not needed / dropped goals, dimmed.
struct LevelParts: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]
    let node: TrackNode
    let moot: Bool

    var body: some View {
        let parts = TrackLevel.parts(of: node, moot: moot)
        let holds = Tracks.holds(track, in: model.tracks)
        let levelMet = moot || Tracks.isComplete(node)
        VStack(alignment: .leading, spacing: 22) {
            if node.children.isEmpty {
                Text(node.isTask ? "This is a task." : "Nothing here yet.").foregroundStyle(.secondary)
            }
            if !parts.goals.isEmpty {
                CardGrid {
                    ForEach(parts.goals) { g in
                        NodeCard(track: track, path: path + [g.id], node: g, finish: nil, hold: holds[path + [g.id]])
                    }
                }
            }
            if !parts.tasks.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if !parts.goals.isEmpty || !parts.finished.isEmpty {
                        Text("Tasks").font(.headline).foregroundStyle(.secondary)
                    }
                    VStack(spacing: 0) {
                        ForEach(Array(parts.tasks.enumerated()), id: \.element.id) { i, t in
                            if i > 0 { Divider().padding(.leading, 40) }
                            TaskListRow(track: track, path: path + [t.id], node: t, hold: holds[path + [t.id]],
                                        moot: levelMet && !Tracks.isComplete(t))
                        }
                    }
                    .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            if !parts.finished.isEmpty {
                CardGrid {
                    ForEach(parts.finished, id: \.node.id) { g, finish in
                        NodeCard(track: track, path: path + [g.id], node: g, finish: finish, hold: nil)
                    }
                }
            }
            if !node.isTask { LevelAddButtons(track: track, path: path) }
        }
    }
}

struct CardGrid<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 280, maximum: 460), spacing: 16, alignment: .top)],
                  alignment: .leading, spacing: 16) {
            content
        }
    }
}

/// An outcome goal only Claude's prep has moved (Tracks.isPrepared): ready, not won.
struct PreparedTag: View {
    var body: some View {
        Text("prepared")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .foregroundStyle(Color.orange)
            .background(Color.orange.opacity(0.13), in: Capsule())
            .fixedSize()
            .help("Claude's prep is done, but the outcome isn't in yet: it counts at most \(Int(Tracks.preparedCap * 100))% until one of your steps (or its evidence) closes it")
    }
}

struct FinishTag: View {
    let finish: TrackLevel.Finish

    var body: some View {
        let text = finish == .met ? "met" : finish == .notNeeded ? "not needed" : "dropped"
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .foregroundStyle(finish == .met ? Color.green : Color.secondary)
            .background((finish == .met ? Color.green : Color.secondary).opacity(0.13), in: Capsule())
            .fixedSize()
    }
}

/// A goal inside a level, as a card: name, rule, due, % ring, and its single next task. Click to open it.
struct NodeCard: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]
    let node: TrackNode
    let finish: TrackLevel.Finish?
    let hold: Hold?
    @State private var hovering = false

    var body: some View {
        let tint = model.trackTint(track)
        let complete = Tracks.isComplete(node)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(node.title).font(.headline).lineLimit(2)
                        .strikethrough(node.isDropped, color: .secondary)
                    HStack(spacing: 6) {
                        RuleBadge(rule: node.rule, parts: node.children.count, small: true)
                        if let finish { FinishTag(finish: finish) }
                        else if !complete, node.status != .open || hold != nil { StatusBadge(status: node.status, hold: hold) }
                        if finish == nil, Tracks.isPrepared(node) { PreparedTag() }
                        if let rule = node.evidence {
                            EvidenceBadge(rule: rule, address: NodeAddress(track: track.id, path: path), done: complete)
                        }
                        if let due = node.due {
                            DueLabel(due: due, done: complete || finish != nil)
                        }
                    }
                }
                Spacer(minLength: 0)
                ProgressRing(value: Tracks.progress(node), size: 44, lineWidth: 5, tint: tint)
            }
            Spacer(minLength: 0)
            if finish == nil { NextLine(track: track, path: path) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 112, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.secondary.opacity(hovering ? 0.10 : 0.06), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(hovering ? 0.5 : 0), lineWidth: 1))
        .opacity(finish == nil ? 1 : 0.5)
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onHover { hovering = $0 }
        .onTapGesture { model.openTrackLevel(track.id, path) }
        .help(node.why ?? "Open \(node.title)")
        .contextMenu {
            Button("Open") { model.openTrackLevel(track.id, path) }
            Button("Chat About This Goal") { model.openTrackChat(NodeAddress(track: track.id, path: path)) }
            Button("New Thread on This Goal") { model.startNodeThread(track: track, path: path) }
            Divider()
            NodeMenuItems(track: track, path: path, node: node)
            Divider()
            NodeEditMenuItems(track: track, path: path, node: node)
        }
    }
}

/// A task (or a goal with no parts) at this level: checkbox, title, the few badges that matter, thread button, due.
/// Estimate, planned block and why it's held show on hover.
struct TaskListRow: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]
    let node: TrackNode
    let hold: Hold?
    /// The goal above is already met.
    let moot: Bool

    var body: some View {
        let complete = Tracks.isComplete(node)
        let held = complete || node.isDropped ? nil : hold
        let dim = moot || node.isDropped || held != nil
        let highlighted = model.highlightTrackPath == path
        let today = !dim && Tracks.isDueToday(due: node.due, done: complete)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            DoneCheck(node: node) { model.setDone(!node.done, track: track.id, path: path) }
            Text(node.title)
                .lineLimit(2)
                .strikethrough(node.done || node.isDropped, color: .secondary)
                .foregroundStyle(node.done || node.isDropped ? Color.secondary : Color.primary)
            if node.isTask, node.owner != "me" { OwnerBadge(owner: node.owner) }
            if !complete, node.status != .open || held != nil { StatusBadge(status: node.status, hold: held) }
            if let rule = node.evidence {
                EvidenceBadge(rule: rule, address: NodeAddress(track: track.id, path: path), done: complete)
            }
            Spacer(minLength: 8)
            if node.isTask, !dim || node.threadId != nil { TaskThreadButton(track: track, path: path, task: node) }
            DueLabel(due: node.due, done: complete || dim)
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
        .background(highlighted ? Color.accentColor.opacity(0.14) : today ? Color.orange.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8))
        .opacity(dim ? 0.45 : 1)
        .contentShape(Rectangle())
        .help(hoverText(moot: moot, held: held))
        .id(path.joined(separator: "/"))
        .contextMenu {
            if node.isTask { TaskMenuItems(track: track, path: path, task: node) }
            Button("New Thread on This") { model.startNodeThread(track: track, path: path) }
            Divider()
            NodeMenuItems(track: track, path: path, node: node)
            Divider()
            NodeEditMenuItems(track: track, path: path, node: node)
        }
    }

    private func hoverText(moot: Bool, held: Hold?) -> String {
        var lines = [node.title]
        if node.isTask, node.owner == "me", !node.done {
            let e = Scheduler.effort(node, events: model.calendarSnapshot?.events ?? [])
            lines.append(e.kind == .moment ? "At a set time (a moment)"
                         : "~\(e.minutes) min \(e.kind.rawValue)" + (e.guessed ? " (a guess)" : ""))
        }
        if let p = node.plannedEvent, !node.done { lines.append("Planned " + AppModel.blockTime(p.start, p.end)) }
        if let held { lines.append(held.label) }
        if moot { lines.append("Not needed: the goal above is already met") }
        return lines.joined(separator: "\n")
    }
}

/// Folded away at the bottom of a level: commands, notes, threads and loops here, lint.
struct LevelDetails: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]
    let node: TrackNode

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                if path.isEmpty {
                    Button("Re-plan…") { model.replan(track) }
                        .help("Have Claude rebuild this track's plan; you accept the new version in Inbox")
                }
                let n = model.claudeTasks(under: track, path: path).count
                Button(n > 0 ? "Work on This Goal (\(n))" : "Work on This Goal") { model.workOnGoal(track: track, path: path) }
                    .help("A coordinator thread that hands out this goal's open Claude tasks and reports at the goal level")
                Button("New Thread on This Goal") { model.startNodeThread(track: track, path: path) }
                Spacer()
                Text(threadsGo).font(.caption).foregroundStyle(.secondary)
            }
            .controlSize(.small)
            LoopsHereList(track: track, path: path)
            NodeNotesPanel(address: NodeAddress(track: track.id, path: path))
            if path.isEmpty, let lint = model.trackLint[track.id], !lint.isClean { LintNotes(report: lint) }
        }
    }

    private var threadsGo: String {
        if let p = model.trackProject(track) { return "Threads for its tasks go in \(p.name)." }
        if let name = track.project { return "No \"\(name)\" project in Automate: threads for its tasks are research threads." }
        return "Threads for its tasks are research threads."
    }
}

extension AppModel {
    /// Have Claude rebuild a track's plan (the new version shows up under Proposed).
    func replan(_ track: Track) {
        architectDraft = ArchitectDraft(goal: track.vision.isEmpty ? track.root.title : track.vision, group: track.group,
                                        projectId: trackProject(track)?.id, replanTrackId: track.id)
    }
}
