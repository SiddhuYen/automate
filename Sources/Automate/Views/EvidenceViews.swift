import AppKit
import SwiftUI
import AutomateCore

/// The Waiting On… sheet's draft.
struct WaitingDraft: Identifiable, Equatable {
    let id = UUID()
    var track: String
    var path: [String]
    var who = ""
    var until = Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date()
    var hasDate = true
}

/// A checkbox that shows how a node was checked off: verified by evidence (seal), confirmed by you (blue), or by hand.
struct DoneCheck: View {
    let node: TrackNode
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .accessibilityLabel(node.done ? "Done" : "Not done")
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .help(help)
    }

    private var icon: String {
        guard node.done else { return "circle" }
        return node.doneBy == "verified" ? "checkmark.seal.fill" : "checkmark.circle.fill"
    }

    private var color: Color {
        guard node.done else { return .secondary }
        return node.doneBy == "confirmed" ? .blue : .green
    }

    private var help: String {
        guard node.done else { return enabled ? "Mark done" : "Done when its parts are" }
        switch node.doneBy {
        case "verified": return "Verified: \(node.proof ?? "evidence")\nClick to mark not done (it then only asks)."
        case "confirmed": return "You confirmed: \(node.proof ?? "")\nClick to mark not done."
        default: return "Checked off by hand (self-reported). Click to mark not done."
        }
    }
}

/// The evidence rule on a node and its latest reading ("0/40", "Canvas: not submitted yet").
struct EvidenceBadge: View {
    @Environment(AppModel.self) private var model
    let rule: EvidenceRule
    let address: NodeAddress
    var done = false

    var body: some View {
        let reading = model.evidence.readings[address.description]
        HStack(spacing: 3) {
            Image(systemName: reading?.failed == true ? "exclamationmark.triangle" : rule.icon)
            if !done, let r = reading, let v = r.value {
                Text(r.target.map { "\(Evidence.number(v))/\(Evidence.number($0))" } ?? Evidence.number(v)).monospacedDigit()
            }
        }
        .font(.caption2)
        .foregroundStyle(reading?.failed == true ? Color.orange : Color.secondary)
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(Color.secondary.opacity(0.1), in: Capsule())
        .help(helpText(reading))
    }

    private func helpText(_ r: EvidenceState.Reading?) -> String {
        var s = "Automate checks: \(rule.summary)" + (rule.isInferred ? " (asks you to confirm)" : "")
        if let r { s += "\nLast check \(r.checkedAt.formatted(.relative(presentation: .named))): \(r.note)" }
        else if !done { s += "\nNot checked yet." }
        return s
    }
}

/// "in progress", "waiting on Sam until Nov 25", "dropped", or what a blocked node waits on.
struct StatusBadge: View {
    let status: NodeStatus
    let hold: Hold?

    var body: some View {
        if let text = hold?.label ?? status.label {
            let color: Color = status == .inProgress ? .blue : status == .dropped ? .secondary : hold == nil ? .secondary : .orange
            Label(text, systemImage: icon)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .foregroundStyle(color)
                .background(color.opacity(0.12), in: Capsule())
                .help(text)
        }
    }

    private var icon: String {
        if case .blocked? = hold { return "lock" }
        switch status {
        case .inProgress: return "play.circle"
        case .waiting: return "hourglass"
        case .blocked: return "lock"
        case .dropped: return "xmark.circle"
        case .open: return "circle"
        }
    }
}

/// Status, blocked-by and recurring commands for any node.
struct NodeMenuItems: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]
    let node: TrackNode

    var body: some View {
        Menu("Status") {
            Button("Open") { model.setStatus(.open, track: track.id, path: path) }.disabled(node.status == .open)
            Button("In Progress") { model.setStatus(.inProgress, track: track.id, path: path) }
            Button("Waiting On…") { model.waitingDraft = WaitingDraft(track: track.id, path: path) }
            Menu("Blocked By") {
                ForEach(FileUnderMenu.flatten(track.root, path: []).filter { $0.0 != path }, id: \.0) { p, n, depth in
                    Button(String(repeating: "   ", count: depth) + (n.isTask ? "• " : "") + n.title) {
                        model.setStatus(.blocked(by: NodeAddress(track: track.id, path: p).description), track: track.id, path: path)
                    }
                }
            }
            Divider()
            Button("Dropped") { model.setStatus(.dropped, track: track.id, path: path) }
        }
        Button("Make This Recurring…") { model.makeRecurring(track: track, path: path) }
            .help("A loop for this node, switched off, opened for you to review")
        if node.isTask, node.owner == "draft", !node.done {
            let a = NodeAddress(track: track.id, path: path).description
            Button(model.draftRunning.contains(a) ? "Writing the Gmail Draft…" : node.draft == nil ? "Create Gmail Draft" : "Create Another Gmail Draft") {
                model.createGmailDraft(track: track, path: path)
            }
            .disabled(model.draftRunning.contains(a))
            .help("Claude writes it as a draft in your Gmail (never sends). Once it's in your Sent folder the task checks off and a \(model.settings.followUpDays)-day reply clock starts.")
        }
        if node.isTask, node.owner == "me" {
            Button("Estimate…") {
                let e = Scheduler.effort(node)
                model.estimateDraft = EstimateDraft(track: track.id, path: path, minutes: e.minutes, workType: e.kind.rawValue)
            }
        }
        if !node.isTask {
            let n = model.claudeTasks(under: track, path: path).count
            Button(n > 0 ? "Work on This Goal (\(n) Claude task\(n == 1 ? "" : "s"))" : "Work on This Goal") {
                model.workOnGoal(track: track, path: path)
            }
            .help("A coordinator thread that hands out this goal's open Claude tasks and reports at the goal level")
        }
    }
}

struct WaitingSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: WaitingDraft

    var body: some View {
        let title = model.track(draft.track)?.node(at: draft.path)?.title ?? "this"
        VStack(alignment: .leading, spacing: 12) {
            Text("Waiting on someone").font(.title3.weight(.semibold))
            Text("\"\(title)\" leaves your next steps until the date, then shows up again.")
                .font(.callout).foregroundStyle(.secondary)
            Form {
                TextField("Who", text: $draft.who, prompt: Text("e.g. Sam"))
                Toggle("Until a date", isOn: $draft.hasDate)
                if draft.hasDate { DatePicker("Until", selection: $draft.until, displayedComponents: .date) }
            }
            .formStyle(.columns)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Set Waiting") {
                    let until = draft.hasDate ? DayLog.dayKey(draft.until) : nil
                    model.setStatus(.waiting(who: draft.who.trimmingCharacters(in: .whitespaces), until: until),
                                    track: draft.track, path: draft.path)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

/// Looks done? (one tap) and Looks new (Canvas assignments no task covers yet).
struct EvidenceQueueSection: View {
    @Environment(AppModel.self) private var model
    var showDone = true
    var showNew = true

    var body: some View {
        let done = showDone ? model.evidence.looksDone : []
        let new = showNew ? model.evidence.looksNew : []
        if !done.isEmpty || !new.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if !done.isEmpty {
                    Label("Looks done?", systemImage: "checkmark.seal").font(.headline)
                    ForEach(done) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.block == true ? "Did you do \"\(item.title)\"?"
                                     : item.moment == true ? "Did \"\(item.title)\" happen?" : item.title)
                                Text((model.nodeLabel(item.address, short: true) ?? item.address) + " · " + item.proof)
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                            }
                            Spacer()
                            if item.moment == true {
                                Button("Missed…") { model.missedMoment = item }.controlSize(.small)
                                    .help("It didn't happen: pick a new time")
                                Button("Done") { model.blockDone(item) }.buttonStyle(.borderedProminent).controlSize(.small)
                            } else if item.block == true {
                                Button("Reschedule") { model.rescheduleBlock(item) }.controlSize(.small)
                                Button("Done") { model.blockDone(item) }.buttonStyle(.borderedProminent).controlSize(.small)
                            } else {
                                Button("Not yet") { model.rejectLooksDone(item) }.controlSize(.small)
                                Button("Done") { model.confirmLooksDone(item) }.buttonStyle(.borderedProminent).controlSize(.small)
                            }
                        }
                        .padding(8)
                        .background(Color.green.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                if !new.isEmpty {
                    Label("New on Canvas", systemImage: "graduationcap").font(.headline).padding(.top, done.isEmpty ? 0 : 6)
                    ForEach(new) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                Text((model.track(item.track)?.name ?? item.track)
                                     + (item.due.map { " · due " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Dismiss") { model.dismissLooksNew(item) }.controlSize(.small)
                            Button("Add Task") { model.acceptLooksNew(item) }.buttonStyle(.borderedProminent).controlSize(.small)
                        }
                        .padding(8)
                        .background(Color.blue.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }
}

/// Loops serving this node (or anything under it), with their state, and Make This Recurring.
struct LoopsHereList: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]

    var body: some View {
        let a = NodeAddress(track: track.id, path: path)
        let loops = model.loops(under: a)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Loops here").font(.headline)
                Spacer()
                Button("Make This Recurring…") { model.makeRecurring(track: track, path: path) }.buttonStyle(.link)
            }
            if loops.isEmpty {
                Text("None. A loop with `track: \(a.description)` in its file serves this node.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(loops) { loop in
                Button { model.selection = .loop(loop.id) } label: {
                    HStack {
                        Image(systemName: "arrow.triangle.2.circlepath")
                        Text(loop.name).lineLimit(1)
                        Spacer()
                        if let why = model.loopState.trackPaused?[loop.id] {
                            Label("paused", systemImage: "pause.circle").font(.caption).foregroundStyle(.orange).help(why)
                        } else {
                            Text(loop.enabled ? loop.triggerSummary : "off").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Missed a moment: when is it now?
struct MissedMomentSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: EvidenceState.LooksDone
    @State private var when = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("When is it now?").font(.title3.weight(.semibold))
            Text("\"\(item.title)\" didn't happen (\(item.proof.lowercased())).").foregroundStyle(.secondary)
            DatePicker("New time", selection: $when)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Set") { model.missedMoment(item, newDue: when); dismiss() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
