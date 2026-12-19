import AppKit
import SwiftUI
import AutomateCore

/// Cards | Tree | Timeline, remembered for every track (and separately for the Tracks overview). `tree` is Cards (the
/// raw value predates the Tree view, and stored settings use it); the Tree view is `branches`.
enum TracksMode: String { case tree, branches, timeline }

struct TracksModePicker: View {
    @Binding var mode: String
    /// Offer the Tree view (a track's levels; not the overview of all tracks).
    var showTree = true

    var body: some View {
        Picker("View", selection: $mode) {
            Label("Cards", systemImage: "square.grid.2x2").tag(TracksMode.tree.rawValue)
            if showTree {
                Label("Tree", systemImage: "point.3.connected.trianglepath.dotted").tag(TracksMode.branches.rawValue)
            }
            Label("Timeline", systemImage: "calendar.day.timeline.left").tag(TracksMode.timeline.rawValue)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help("Cards: by goal, one level at a time. "
              + (showTree ? "Tree: this level's goals and tasks branching out by date, with what waits on what. " : "")
              + "Timeline: every task here in calendar order.")
    }
}

/// Every task in calendar order: Overdue, Today, Tomorrow, each day for 2 weeks, then by week, then No date.
struct TimelineList: View {
    @Environment(AppModel.self) private var model
    let tracks: [Track]
    var under: [String] = []
    /// Label rows with the track's name too (the overview across tracks).
    var showTrackName = false
    /// Jump to a node in Tree view.
    let jump: (String, [String]) -> Void
    @AppStorage("timelineShowDone") private var showDone = false
    @AppStorage("timelineShowMoot") private var showMoot = false

    var body: some View {
        let entries = TrackTimeline.entries(tracks, all: model.tracks, under: under, includeDone: showDone, includeMoot: showMoot,
                                            events: model.calendarSnapshot?.events ?? [])
        let groups = TrackTimeline.groups(entries)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Text("\(entries.filter { !$0.done }.count) open" + (showDone ? " · \(entries.filter(\.done).count) done" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Toggle("Show done", isOn: $showDone).toggleStyle(.checkbox).controlSize(.small)
                Toggle("Include not-needed paths", isOn: $showMoot).toggleStyle(.checkbox).controlSize(.small)
                    .help("Tasks under a goal that's already met (an \"any\" goal with its one): left out like in next steps")
            }
            if groups.isEmpty {
                Text(showDone ? "No tasks." : "Nothing open. Turn on Show done to see finished tasks.")
                    .foregroundStyle(.secondary)
            }
            ForEach(groups) { g in
                VStack(alignment: .leading, spacing: 2) {
                    Text(g.title + "  \(g.entries.count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(g.kind == .overdue ? Color.red : g.title == "Today" ? Color.orange : Color.primary)
                        .padding(.top, 4)
                    ForEach(g.entries) { e in
                        if let t = tracks.first(where: { $0.id == e.trackId }) {
                            TimelineRow(entry: e, track: t, showTrackName: showTrackName, jump: jump)
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct TimelineRow: View {
    @Environment(AppModel.self) private var model
    let entry: TimelineEntry
    let track: Track
    var showTrackName = false
    let jump: (String, [String]) -> Void

    static let subColors: [Color] = [.blue, .purple, .teal, .orange, .pink, .green, .indigo, .mint, .brown, .cyan]

    var body: some View {
        let e = entry, n = entry.node
        let dim = e.hold != nil || e.moot
        let today = !e.done && !dim && Tracks.isDueToday(due: n.due, done: false)
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            DoneCheck(node: n) { model.setDone(!n.done, track: track.id, path: e.path) }
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if e.moment { Image(systemName: "clock").font(.caption).foregroundStyle(.secondary).help("A moment at a set time") }
                    Text(n.title)
                        .strikethrough(e.done, color: .secondary)
                        .foregroundStyle(e.done ? Color.secondary : Color.primary)
                        .lineLimit(2)
                    if n.isTask { OwnerBadge(owner: n.owner) }
                    if n.isTask, n.owner == "me", !e.done, !e.moment, model.settings.effortEstimates {
                        let eff = Scheduler.effort(n, events: model.calendarSnapshot?.events ?? [])
                        if eff.minutes >= 30 || !eff.guessed { EffortBadge(effort: eff) }
                    }
                    StatusBadge(status: n.status, hold: e.hold)
                    if let rule = n.evidence { EvidenceBadge(rule: rule, address: NodeAddress(track: track.id, path: e.path), done: e.done) }
                }
                label
            }
            Spacer(minLength: 6)
            if n.isTask, !dim || n.threadId != nil { TaskThreadButton(track: track, path: e.path, task: n, small: true) }
            VStack(alignment: .trailing, spacing: 1) {
                if e.moment, let d = e.due, Tracks.hasTime(n.due) {
                    Label(d.formatted(date: .omitted, time: .shortened), systemImage: "clock").font(.caption).monospacedDigit()
                        .foregroundStyle(e.done || dim ? Color.secondary : Tracks.isOverdue(due: n.due, done: false) ? Color.red : Color.primary)
                } else if let both = TrackTimeline.plannedAndDue(e) {
                    Text(both).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                } else {
                    DueLabel(due: n.due, done: e.done || dim)
                }
            }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(today ? Color.orange.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        .opacity(dim ? 0.5 : 1)
        .help(e.moot ? "Not needed: the goal above is already met" : e.hold?.label ?? "")
        .contextMenu {
            if n.isTask { TaskMenuItems(track: track, path: e.path, task: n) }
            Button("New Thread on This") { model.startNodeThread(track: track, path: e.path) }
            Button("Show in Tree") { jump(track.id, Array(e.path.dropLast())) }
            Divider()
            NodeMenuItems(track: track, path: e.path, node: n)
            Divider()
            NodeEditMenuItems(track: track, path: e.path, node: n)
        }
    }

    /// "● Final 90%+ › Reviews" in small grey; click → that goal in Tree view.
    @ViewBuilder private var label: some View {
        let e = entry
        let parts = (showTrackName ? [e.trackName] : []) + [e.subTrack, e.parent].compactMap { $0 }
        if !parts.isEmpty {
            Button { jump(track.id, Array(e.path.dropLast())) } label: {
                HStack(spacing: 4) {
                    Circle().fill(e.subTrackIndex.map { Self.subColors[$0 % Self.subColors.count] } ?? model.trackTint(track))
                        .frame(width: 6, height: 6)
                    Text(parts.joined(separator: " › ")).lineLimit(1)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show it in the tree")
        }
    }
}
