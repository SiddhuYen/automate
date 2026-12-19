import AppKit
import SwiftUI
import AutomateCore

/// Tracks a track-architect thread proposed (files in tracks/staging/): preview, lint result, Accept or Discard.
struct ProposedTracksSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.trackProposals.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Proposed").font(.title3.weight(.semibold))
                    Text("\(model.trackProposals.count) waiting · accept to add or replace a track")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Button("Show Folder") { NSWorkspace.shared.open(model.store.tracksStagingDir) }
                        .buttonStyle(.link)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320, maximum: 540), spacing: 14, alignment: .top)],
                          alignment: .leading, spacing: 14) {
                    ForEach(model.trackProposals) { ProposalCard(proposal: $0) }
                }
            }
        }
    }
}

struct ProposalCard: View {
    @Environment(AppModel.self) private var model
    let proposal: TrackProposal
    @State private var expanded = false
    @State private var confirmDiscard = false

    var body: some View {
        let p = proposal
        let existing = p.track.flatMap { t in model.tracks.first { $0.id == t.id } }
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(p.track?.name ?? p.id).font(.headline)
                        Text(existing == nil ? "new" : "replaces")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5)
                            .foregroundStyle(existing == nil ? Color.green : Color.blue)
                            .background((existing == nil ? Color.green : Color.blue).opacity(0.13), in: Capsule())
                            .help(existing.map { "Accepting replaces the current \"\($0.name)\" track" } ?? "Accepting adds a new track")
                    }
                    if let t = p.track {
                        if !t.vision.isEmpty { Text(t.vision).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                        Text("\(t.group.capitalized) · \(t.project ?? "research threads") · \(p.report.taskCount) tasks"
                             + (existing.map { " · now \(Int((Tracks.progress($0) * 100).rounded()))%" } ?? ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(p.url.lastPathComponent + " · " + p.modified.formatted(.relative(presentation: .named)))
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                if let t = p.track { ProgressRing(value: Tracks.progress(t), size: 46, lineWidth: 5, tint: .indigo) }
            }
            if let t = p.track {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(t.root.children) { OutlineRow(node: $0, depth: 0, expanded: expanded) }
                }
                Button(expanded ? "Show less" : "Show every goal and task") { expanded.toggle() }
                    .buttonStyle(.link).font(.caption)
            }
            LintSummary(report: p.report)
            HStack {
                Button("Discard", role: .destructive) { confirmDiscard = true }
                Spacer()
                Button(existing == nil ? "Accept" : "Accept & Replace") { model.acceptProposal(p) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!p.canAccept)
                    .help(p.canAccept ? "Put it in tracks.json" : "Fix the lint errors first (ask the thread that made it)")
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.indigo.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.indigo.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .confirmationDialog("Discard \(p.track?.name ?? p.id)?", isPresented: $confirmDiscard) {
            Button("Discard", role: .destructive) { model.discardProposal(p) }
        } message: {
            Text("It's moved to tracks/staging/discarded/, not deleted.")
        }
    }
}

/// One goal (rule, %) or task in a proposal's preview. Collapsed: only the top level.
struct OutlineRow: View {
    let node: TrackNode
    let depth: Int
    let expanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if node.isTask {
                    Image(systemName: node.done ? "checkmark.circle.fill" : "circle")
                        .font(.caption).foregroundStyle(node.done ? Color.green : Color.secondary)
                }
                Text(node.title).font(.caption).lineLimit(1)
                if node.isTask {
                    if node.owner != "me" { OwnerBadge(owner: node.owner) }
                } else {
                    RuleBadge(rule: node.rule, parts: node.children.count, small: true)
                }
                Spacer(minLength: 4)
                if !node.isTask {
                    MiniBar(value: Tracks.progress(node), tint: .indigo).frame(width: 54)
                    Text("\(Int((Tracks.progress(node) * 100).rounded()))%")
                        .font(.caption2).monospacedDigit().foregroundStyle(.secondary).frame(width: 30, alignment: .trailing)
                } else if let due = node.due {
                    DueLabel(due: due, done: node.done)
                }
            }
            .padding(.leading, CGFloat(depth) * 14)
            if expanded {
                ForEach(node.children) { OutlineRow(node: $0, depth: depth + 1, expanded: true) }
            }
        }
    }
}

/// "✓ Lint clean" / "2 errors · 3 warnings" with the list.
struct LintSummary: View {
    let report: TrackLint.Report
    @State private var open = false

    var body: some View {
        if report.isClean {
            Label("Lint: no problems", systemImage: "checkmark.seal").font(.caption).foregroundStyle(.green)
        } else {
            DisclosureGroup(isExpanded: $open) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(report.errors.enumerated()), id: \.offset) { _, e in
                        Label(e, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                    }
                    ForEach(Array(report.warnings.enumerated()), id: \.offset) { _, w in
                        Label(w, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .textSelection(.enabled)
                .padding(.top, 4)
            } label: {
                Text(summary).font(.caption.weight(.medium))
                    .foregroundStyle(report.errors.isEmpty ? Color.orange : Color.red)
            }
        }
    }

    private var summary: String {
        var parts: [String] = []
        if !report.errors.isEmpty { parts.append("\(report.errors.count) error\(report.errors.count == 1 ? "" : "s") (blocks Accept)") }
        if !report.warnings.isEmpty { parts.append("\(report.warnings.count) warning\(report.warnings.count == 1 ? "" : "s")") }
        return "Lint: " + parts.joined(separator: " · ")
    }
}

/// Lint notes at the bottom of a track in use: quiet unless you open them.
struct LintNotes: View {
    let report: TrackLint.Report

    var body: some View {
        LintSummary(report: report)
            .padding(.horizontal, 10)
            .opacity(report.errors.isEmpty ? 0.8 : 1)
    }
}

/// New track / Re-plan: the big goal, group, project and notes; starts a track-architect thread.
struct NewTrackSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: ArchitectDraft

    var body: some View {
        let replanning = draft.replanTrackId.flatMap { model.track($0) }
        VStack(alignment: .leading, spacing: 14) {
            Text(replanning.map { "Re-plan \($0.name)" } ?? "New Track").font(.title2.weight(.semibold))
            Text(replanning == nil
                 ? "Claude builds the goal tree with you: pillars, alternatives, dated next steps. It reads the project's memory and your calendar, then proposes the track here for you to accept."
                 : "Claude rebuilds this track's plan, keeping what's done and the threads already started. The new version shows under Proposed; the current one stays until you accept.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Big goal", text: $draft.goal, prompt: Text("One sentence, e.g. \"Get research at a university lab\""), axis: .vertical)
                    .lineLimit(1...3)
                Picker("Group", selection: $draft.group) {
                    Text("School").tag("school")
                    Text("Active").tag("active")
                    Text("Parked").tag("parked")
                }
                .pickerStyle(.segmented)
                Picker("Project", selection: $draft.projectId) {
                    Text("None (research threads)").tag(UUID?.none)
                    ForEach(model.projects) { p in Text(p.name).tag(UUID?.some(p.id)) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Notes (optional)").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $draft.notes)
                        .font(.body)
                        .frame(minHeight: 70, maxHeight: 120)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.25)))
                }
            }
            .formStyle(.columns)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(replanning == nil ? "Start Planning Thread" : "Start Re-plan Thread") {
                    model.startArchitect(draft)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(draft.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
