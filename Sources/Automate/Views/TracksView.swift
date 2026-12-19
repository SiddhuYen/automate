import AppKit
import SwiftUI
import AutomateCore

/// Every goal you're working toward (from `tracks/tracks.json`): big goals broken into smaller ones down to tasks,
/// how far along each is, what's due today, and a button to hand a task to Claude in a new thread.
struct TracksView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let chat = model.trackChatId {
            // Both minimums must fit, or the split view comes out wider than the window and is centered, which
            // cut off the page's left side and the chat's right side. Too narrow → the chat gets the whole width.
            GeometryReader { geo in
                if geo.size.width >= Self.pageMinWidth + Self.chatMinWidth + 1 {
                    HSplitView {
                        page.frame(minWidth: Self.pageMinWidth, maxWidth: .infinity, maxHeight: .infinity)
                        TrackChatPane(threadId: chat)
                            .id(chat)
                            .frame(minWidth: Self.chatMinWidth, idealWidth: 410, maxWidth: 700, maxHeight: .infinity)
                    }
                } else {
                    TrackChatPane(threadId: chat)
                        .id(chat)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else {
            page
        }
    }

    static let pageMinWidth: CGFloat = 460
    static let chatMinWidth: CGFloat = 300

    private var page: some View {
        Group {
            if let id = model.openTrackId, let track = model.track(id) {
                ScrollViewReader { proxy in
                    ScrollView {
                        TrackLevelView(track: track, path: track.node(at: model.openTrackPath) == nil ? [] : model.openTrackPath)
                            .id(track.id + "/" + model.openTrackPath.joined(separator: "/"))
                    }
                    .onAppear { scroll(proxy) }
                    .onChange(of: model.highlightTrackPath) { scroll(proxy) }
                }
            } else if !model.tracksFileExists && model.trackProposals.isEmpty {
                ContentUnavailableView {
                    Label("No tracks yet", systemImage: "flag.checkered")
                } description: {
                    Text("A track is a big goal broken into smaller goals, down to tasks. Claude builds one with you, and you accept it in Inbox.")
                } actions: {
                    Button("New Track…") { model.architectDraft = ArchitectDraft() }
                }
            } else {
                ScrollView { TracksOverview() }
            }
        }
        .background {
            // Esc / ⌘[: up one level.
            if model.openTrackId != nil {
                Button("Up One Level") { model.tracksGoUp() }
                    .keyboardShortcut(.escape, modifiers: [])
                    .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
                Button("Up One Level") { model.tracksGoUp() }
                    .keyboardShortcut("[", modifiers: .command)
                    .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
            }
        }
        .navigationTitle(model.openTrackId.flatMap { model.track($0)?.name } ?? "Tracks")
        .navigationSubtitle(subtitle)
        .toolbar {
            if !model.trackProposals.isEmpty {
                Button { model.selection = .inbox } label: {
                    Label("Proposed (\(model.trackProposals.count))", systemImage: "tray.and.arrow.down")
                        .labelStyle(.titleAndIcon)
                }
                .help("Proposed tracks wait in Inbox (and on Today) for you to accept")
            }
            Button { model.runEvidenceChecksIfDue(force: true) } label: {
                Label("Check Evidence Now", systemImage: model.evidenceRunning || model.evidenceBatchRunning ? "hourglass" : "checkmark.seal")
            }
            .help("Check every evidence rule now (Canvas, git, files, numbers; email and calendar in one quick Claude run)")
            .disabled(model.evidenceRunning)
            Button { model.architectDraft = ArchitectDraft() } label: {
                Label("New Track…", systemImage: "plus")
            }
            .help("Have Claude build a new track with you")
        }
        .sheet(item: Binding(get: { model.architectDraft }, set: { model.architectDraft = $0 })) { draft in
            NewTrackSheet(draft: draft)
        }
        .sheet(item: Binding(get: { model.waitingDraft }, set: { model.waitingDraft = $0 })) { draft in
            WaitingSheet(draft: draft)
        }
        .sheet(item: Binding(get: { model.estimateDraft }, set: { model.estimateDraft = $0 })) { draft in
            EstimateSheet(draft: draft)
        }
        .trackEditSheets(model)
        .sheet(item: Binding(get: { model.missedMoment }, set: { model.missedMoment = $0 })) { item in
            MissedMomentSheet(item: item)
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let p = model.highlightTrackPath else { return }
        DispatchQueue.main.async { withAnimation { proxy.scrollTo(p.joined(separator: "/"), anchor: .center) } }
    }

    private var subtitle: String {
        let live = model.tracks.filter { $0.group != "parked" }.count
        var parts = ["\(live) track\(live == 1 ? "" : "s")"]
        if let s = model.tracksUpdated, let d = ISO8601DateFormatter().date(from: s) {
            parts.append("updated " + d.formatted(.relative(presentation: .named)))
        }
        return parts.joined(separator: " · ")
    }
}

/// The overview: only the tracks, as cards (School, Active, then Parked folded away). Click one to open it.
struct TracksOverview: View {
    @Environment(AppModel.self) private var model
    @State private var showParked = false
    @AppStorage("tracksOverviewMode") private var mode = TracksMode.tree.rawValue
    var forceMode: TracksMode? = nil

    var body: some View {
        let groups = Self.groups(model.tracks)
        let parked = model.tracks.filter { $0.group == "parked" }
        let timeline = (forceMode?.rawValue ?? mode) == TracksMode.timeline.rawValue
        VStack(alignment: .leading, spacing: 28) {
            if !model.tracks.isEmpty {
                HStack {
                    if timeline { Text("Every open task across your tracks, in calendar order").font(.callout).foregroundStyle(.secondary) }
                    Spacer()
                    TracksModePicker(mode: Binding(get: { forceMode?.rawValue ?? mode }, set: { mode = $0 }), showTree: false)
                }
            }
            if let error = model.tracksError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
            if timeline {
                TimelineList(tracks: model.tracks.filter { $0.group != "parked" }, showTrackName: true) { trackId, path in
                    mode = TracksMode.tree.rawValue
                    model.openNode(NodeAddress(track: trackId, path: path).description)
                }
            } else {
                ForEach(groups, id: \.0) { name, tracks in
                    VStack(alignment: .leading, spacing: 12) {
                        Text(name).font(.title3.weight(.semibold))
                        TrackGrid(tracks: tracks)
                    }
                }
                if !parked.isEmpty {
                    DisclosureGroup(isExpanded: $showParked) {
                        TrackGrid(tracks: parked).padding(.top, 10)
                    } label: {
                        Text("Parked (\(parked.count))").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// School first, then Active, then any other group the file uses; Parked is shown separately.
    static func groups(_ tracks: [Track]) -> [(String, [Track])] {
        var order = ["school", "active"]
        for t in tracks where !order.contains(t.group) && t.group != "parked" { order.append(t.group) }
        return order.compactMap { g in
            let ts = tracks.filter { $0.group == g }
            return ts.isEmpty ? nil : (g.prefix(1).uppercased() + g.dropFirst(), ts)
        }
    }
}

private struct TrackGrid: View {
    let tracks: [Track]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 460), spacing: 16, alignment: .top)],
                  alignment: .leading, spacing: 16) {
            ForEach(tracks) { TrackCard(track: $0) }
        }
    }
}

// MARK: - Card

/// A track on the overview: name, goal date, % ring, and its one next task. The standing shows on hover.
struct TrackCard: View {
    @Environment(AppModel.self) private var model
    let track: Track
    @State private var hovering = false

    var body: some View {
        let tint = model.trackTint(track)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(track.name).font(.headline).lineLimit(2)
                    GoalDateLine(track: track).font(.caption)
                }
                Spacer(minLength: 0)
                ProgressRing(value: Tracks.progress(track), size: 48, lineWidth: 5, tint: tint)
            }
            Spacer(minLength: 0)
            NextLine(track: track, path: [])
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 116, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.secondary.opacity(hovering ? 0.10 : 0.06), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(hovering ? 0.5 : 0), lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onHover { hovering = $0 }
        .onTapGesture { model.openTrackLevel(track.id, []) }
        .help(track.standing.isEmpty ? (track.vision.isEmpty ? "Open \(track.name)" : track.vision) : track.standing)
        .contextMenu {
            Button("Open") { model.openTrackLevel(track.id, []) }
            Button("New Thread on This Track") { model.startNodeThread(track: track, path: []) }
            Button("Re-plan…") { model.replan(track) }
        }
    }
}

struct RuleBadge: View {
    let rule: GoalRule
    let parts: Int
    var small = false

    var body: some View {
        let color: Color = rule == .any ? .orange : rule == .all ? .secondary : .blue
        Text(rule.label(parts: parts))
            .font((small ? Font.caption2 : Font.caption).weight(.medium))
            .padding(.horizontal, small ? 4 : 6)
            .padding(.vertical, small ? 0 : 1)
            .foregroundStyle(color)
            .background(color.opacity(0.13), in: Capsule())
            .fixedSize()
            .help(rule == .all ? "Needs all of its parts" : rule == .any ? "Any one of its parts is enough"
                  : "Needs \(rule.label(parts: parts)) of its parts")
    }
}

struct MiniBar: View {
    let value: Double
    var tint: Color = .accentColor
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.18))
                Capsule().fill(tint).frame(width: geo.size.width * max(0, min(1, value)))
            }
        }
        .frame(height: height)
    }
}

struct GoalDateLine: View {
    let track: Track

    var body: some View {
        if let date = Tracks.dueDate(track.goalDate), let days = Tracks.daysLeft(track) {
            HStack(spacing: 4) {
                Image(systemName: "flag")
                Text(date.formatted(.dateTime.month(.abbreviated).day()))
                Text("·")
                Text(days > 1 ? "\(days) days left" : days == 1 ? "1 day left" : days == 0 ? "today" : "\(-days) days ago")
                    .foregroundStyle(days < 0 ? Color.red : days <= 7 ? Color.orange : Color.secondary)
            }
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
    }
}

struct ProgressRing: View {
    let value: Double
    var size: CGFloat = 54
    var lineWidth: CGFloat = 6
    var tint: Color = .accentColor

    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.18), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0, min(1, value)))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(Int((value * 100).rounded()))%")
                .font(.system(size: size * 0.25, weight: .semibold))
                .monospacedDigit()
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel("\(Int((value * 100).rounded())) percent done")
    }
}

// MARK: - Rows

/// One open task (or goal without parts): a checkbox, its due time, and Claude's thread button.
struct TrackItemRow: View {
    @Environment(AppModel.self) private var model
    let item: TrackItem
    let track: Track
    var compact = false

    var body: some View {
        let today = Tracks.isDueToday(due: item.dueText, done: false)
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            CheckButton(done: false) { model.setItemDone(true, item) }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(compact ? 1 : 2)
                if !compact, let parent = item.parentTitle {
                    Text(parent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .help(item.parentTitle.map { "\(item.title)\nPart of: \($0)" } ?? item.title)
            if let rule = item.node.evidence {
                EvidenceBadge(rule: rule, address: NodeAddress(track: track.id, path: item.path))
            }
            if item.node.status == .inProgress { StatusBadge(status: .inProgress, hold: nil) }
            Spacer(minLength: 4)
            if item.node.isTask { TaskThreadButton(track: track, path: item.path, task: item.node, small: true) }
            DueLabel(due: item.dueText, done: false)
        }
        .font(compact ? .callout : .body)
        .padding(.vertical, 2)
        .padding(.horizontal, 5)
        .background(today ? Color.orange.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        .padding(.horizontal, -5)
        .contextMenu {
            if item.node.isTask { TaskMenuItems(track: track, path: item.path, task: item.node) }
            Button("Show in \(track.name)") { model.openNode(item.id) }
        }
    }
}

struct CheckButton: View {
    let done: Bool
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? Color.green : Color.secondary)
                .accessibilityLabel(done ? "Done" : "Not done")
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .help(enabled ? (done ? "Mark not done" : "Mark done") : "Done when its parts are")
    }
}

/// "Today 7:00 PM", "Tomorrow", "Wed 1:00 PM", "Nov 20": red once overdue, orange when due today.
struct DueLabel: View {
    let due: String?
    let done: Bool

    var body: some View {
        if let text = Self.text(due) {
            Text(text)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(done ? Color.secondary
                                 : Tracks.isOverdue(due: due, done: false) ? Color.red
                                 : Tracks.isDueToday(due: due, done: false) ? Color.orange : Color.secondary)
                .fixedSize()
        }
    }

    static func text(_ raw: String?, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let d = Tracks.dueDate(raw, calendar: calendar) else { return nil }
        let time = Tracks.hasTime(raw) ? " " + d.formatted(date: .omitted, time: .shortened) : ""
        if calendar.isDate(d, inSameDayAs: now) { return "Today" + time }
        if calendar.isDateInTomorrow(d) { return "Tomorrow" + time }
        if calendar.isDateInYesterday(d) { return "Yesterday" + time }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: d)).day ?? 0
        if days > 0 && days < 7 { return d.formatted(.dateTime.weekday(.abbreviated)) + time }
        return d.formatted(.dateTime.month(.abbreviated).day()) + time
    }
}

/// "Start thread" for a task Claude can do (its prompt goes out as the first message), "Open thread" once it has one.
struct TaskThreadButton: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]
    let task: TrackNode
    var small = false

    var body: some View {
        if let thread = model.trackThread(task) {
            Button { model.selection = .thread(thread.id) } label: {
                HStack(spacing: 4) {
                    if model.runningThreadIds.contains(thread.id) {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "bubble.left.and.text.bubble.right")
                    }
                    if !small { Text("Open thread") }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Open \"\(thread.title)\"")
        } else if task.isForClaude, !task.done {
            Button { model.startTrackThread(track: track, path: path) } label: {
                HStack(spacing: 4) {
                    Image(systemName: task.prompt == nil ? "plus.bubble" : "sparkles")
                    if !small || task.prompt != nil { Text(task.prompt == nil ? "New thread" : "Start thread") }
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(task.prompt == nil ? Color.secondary : model.trackTint(track))
            .controlSize(.small)
            .help(task.prompt.map { "Start a thread in \(projectName) that asks:\n\n\($0)" }
                  ?? "Start a thread in \(projectName) with this task in the composer")
        }
    }

    private var projectName: String { model.trackProject(track)?.name ?? "research" }
}

struct TaskMenuItems: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]
    let task: TrackNode

    var body: some View {
        if let thread = model.trackThread(task) {
            Button("Open Thread") { model.selection = .thread(thread.id) }
        } else {
            Button(task.prompt == nil ? "Start Thread for This Task" : "Start Thread with Its Prompt") {
                model.startTrackThread(track: track, path: path)
            }
        }
        if let prompt = task.prompt {
            Button("Copy Prompt") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(prompt, forType: .string)
            }
        }
        Button(task.done ? "Mark Not Done" : "Mark Done") {
            model.setDone(!task.done, track: track.id, path: path)
        }
    }
}

struct OwnerBadge: View {
    let owner: String

    var body: some View {
        let color: Color = owner == "claude" ? .purple : owner == "draft" ? .teal : .gray
        Text(owner)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
            .help(owner == "claude" ? "Claude can do this" : owner == "draft" ? "Claude drafts it, you finish it" : "Yours to do")
    }
}

extension AppModel {
    /// Each track's color, by its place in the file (no red: red means overdue here).
    func trackTint(_ track: Track) -> Color {
        let palette: [Color] = [.blue, .purple, .teal, .orange, .pink, .green, .indigo, .mint, .cyan, .brown, .yellow]
        return palette[(tracks.firstIndex { $0.id == track.id } ?? 0) % palette.count]
    }
}
