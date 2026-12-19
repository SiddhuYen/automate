import AppKit
import SwiftUI
import AutomateCore

// The Today page's parts, now used by the Calendar page (CalendarView.swift).

/// A titled section that hides itself when empty is the caller's job.
struct TodaySection<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var content: Content
    init(_ title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.title = title; self.icon = icon; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.headline)
            content
        }
    }
}

/// The unfinished block going on now and the next one. When nothing unfinished is going on (or you finished early):
/// "Free until …" and the best open task to pull forward.
struct NowNextCard: View {
    @Environment(AppModel.self) private var model
    var now = Date()

    var body: some View {
        let flow = model.dayFlow(now: now)
        HStack(alignment: .top, spacing: 14) {
            nowSlot(flow)
            card("Next", accent: false) {
                if let b = flow.next?.block { blockBody(b) }
                else {
                    Text(model.calendarSnapshot == nil ? "Read your calendar (Planned this week) to see blocks here." : "Nothing else today.")
                        .foregroundStyle(.secondary).font(.callout)
                }
            }
        }
    }

    @ViewBuilder private func nowSlot(_ flow: DayFlow) -> some View {
        card("Now", accent: true) {
            if let b = flow.now?.block {
                blockBody(b)
            } else if let (item, t) = model.pulledTask {
                Text(item.title).font(.title3.weight(.semibold)).lineLimit(2)
                Text("Pulled forward" + (flow.freeUntil.map { " · free until " + $0.formatted(date: .omitted, time: .shortened) } ?? ""))
                    .font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    NodeChip(address: item.id)
                    TaskThreadButton(track: t, path: item.path, task: item.node)
                    CheckButton(done: false) { model.setItemDone(true, item); model.clearPulled() }
                    Button("Not now") { model.clearPulled() }.controlSize(.small)
                }
            } else {
                Text(flow.freeUntil.map { "Free until " + $0.formatted(date: .omitted, time: .shortened) } ?? "Free for the rest of the day")
                    .font(.title3.weight(.semibold))
                if let (item, t) = model.pullForwardSuggestion(flow, now: now) {
                    Text("Pull forward: " + item.title).font(.callout).lineLimit(2)
                    HStack(spacing: 8) {
                        NodeChip(address: item.id)
                        Button("Do This Now") { model.pullForward(item, now: now) }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                            .help("Marks it in progress and shows it here (nothing changes on your calendar)")
                        TaskThreadButton(track: t, path: item.path, task: item.node, small: true)
                    }
                } else {
                    Text("Nothing open fits right now.").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func blockBody(_ b: DayBlock) -> some View {
        Text(b.title).font(.title3.weight(.semibold)).lineLimit(2)
        Text(AppModel.blockTime(b.start, b.end)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
        HStack(spacing: 8) {
            if let (item, t) = model.item(b.task) {
                NodeChip(address: item.id)
                if item.node.isTask { TaskThreadButton(track: t, path: item.path, task: item.node) }
            }
            CheckButton(done: false) { model.setBlockDone(b, true, now: now) }
        }
    }

    private func card<C: View>(_ label: String, accent: Bool, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label.uppercased()).font(.caption.weight(.bold)).foregroundStyle(accent ? Color.accentColor : Color.secondary)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .background((accent ? Color.accentColor : Color.secondary).opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Today's blocks, re-flowed: what's left in time order (missed ones marked), freed time from blocks finished ahead,
/// then "Done today" and earlier events folded away. ↑/↓ move, space crosses off.
struct BlocksList: View {
    @Environment(AppModel.self) private var model
    var now = Date()
    @State private var selected: String?
    @State private var showDone = false
    @State private var showEarlier = false
    @FocusState private var focused: Bool

    private enum Row: Identifiable {
        case block(FlowBlock), freed(FreedSlot)
        var id: String { switch self { case .block(let f): return f.id; case .freed(let s): return s.id } }
        var start: Date { switch self { case .block(let f): return f.block.start; case .freed(let s): return s.start } }
    }

    var body: some View {
        let flow = model.dayFlow(now: now)
        let rows = (flow.remaining.map(Row.block) + flow.freed.map(Row.freed)).sorted { $0.start < $1.start }
        let keyRows = rows.compactMap { r -> FlowBlock? in if case .block(let f) = r { return f }; return nil }
            + (showDone ? flow.done : []) + (showEarlier ? flow.earlier : [])
        VStack(alignment: .leading, spacing: 2) {
            if rows.isEmpty && flow.done.isEmpty && flow.earlier.isEmpty {
                Text(model.calendarSnapshot == nil ? "Calendar not read yet." : "Nothing on the calendar today.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if rows.isEmpty {
                Text("Nothing left on today's schedule.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(rows) { r in
                switch r {
                case .block(let f): BlockRow(flow: f, selected: selected == f.id, now: now)
                case .freed(let slot): FreedRow(slot: slot, flow: flow, now: now)
                }
            }
            if !flow.done.isEmpty {
                DisclosureGroup(isExpanded: $showDone) {
                    ForEach(flow.done) { BlockRow(flow: $0, selected: selected == $0.id, now: now) }
                } label: {
                    Text("Done today (\(flow.done.count))").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            }
            if !flow.earlier.isEmpty {
                DisclosureGroup(isExpanded: $showEarlier) {
                    ForEach(flow.earlier) { BlockRow(flow: $0, selected: selected == $0.id, now: now) }
                } label: {
                    Text("Earlier, not checked (\(flow.earlier.count))").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
            }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { move(1, keyRows); return .handled }
        .onKeyPress(.upArrow) { move(-1, keyRows); return .handled }
        .onKeyPress(.space) {
            guard let id = selected, let f = keyRows.first(where: { $0.id == id }) else { return .ignored }
            model.setBlockDone(f.block, !(f.state == .done), now: now)
            return .handled
        }
        .onTapGesture { focused = true }
    }

    private func move(_ d: Int, _ rows: [FlowBlock]) {
        guard !rows.isEmpty else { return }
        let i = selected.flatMap { s in rows.firstIndex { $0.id == s } } ?? (d > 0 ? -1 : rows.count)
        selected = rows[max(0, min(rows.count - 1, i + d))].id
    }
}

struct BlockRow: View {
    @Environment(AppModel.self) private var model
    let flow: FlowBlock
    var selected = false
    var now = Date()

    var body: some View {
        let b = flow.block
        let crossed = flow.state == .done || flow.state == .skipped
        HStack(spacing: 10) {
            CheckButton(done: flow.state == .done) { model.setBlockDone(b, flow.state != .done, now: now) }
            Text(b.start.formatted(date: .omitted, time: .shortened) + "–" + b.end.formatted(date: .omitted, time: .shortened))
                .monospacedDigit().font(.callout).foregroundStyle(crossed || flow.state == .earlier ? Color.secondary : Color.primary)
                .frame(width: 150, alignment: .leading)
            Circle().fill(b.isWork ? Color.blue : Color.secondary.opacity(0.4)).frame(width: 7, height: 7)
            Text(b.title).lineLimit(1)
                .strikethrough(crossed, color: .secondary)
                .foregroundStyle(crossed || flow.state == .earlier ? Color.secondary : Color.primary)
            switch flow.state {
            case .now: tag("now", .accentColor)
            case .missed: tag("missed", .orange)
            case .skipped: tag("skipped", .secondary)
            default: EmptyView()
            }
            Spacer()
            if flow.state == .missed {
                if b.task != nil, !isMoment { Button("Reschedule") { model.rescheduleMissed(b, now: now) }.controlSize(.small) }
                Button("Skip") { model.setBlockSkipped(b, true, now: now) }.controlSize(.small)
            }
            if let (item, t) = model.item(b.task) {
                NodeChip(address: item.id)
                if item.node.isTask, !crossed { TaskThreadButton(track: t, path: item.path, task: item.node, small: true) }
            }
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 4)
        .background(selected ? Color.accentColor.opacity(0.12) : flow.state == .now ? Color.accentColor.opacity(0.06) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5))
        .contextMenu {
            if flow.state == .done { Button("Not Done") { model.setBlockDone(b, false, now: now) } }
            else { Button("Done") { model.setBlockDone(b, true, now: now) } }
            if flow.state == .skipped { Button("Not Skipped") { model.setBlockSkipped(b, false, now: now) } }
            else if flow.state != .done { Button("Skipped") { model.setBlockSkipped(b, true, now: now) } }
            if b.task != nil, !isMoment, flow.state == .missed || flow.state == .upcoming {
                Button("Reschedule") { model.rescheduleMissed(b, now: now) }
            }
            if let (item, t) = model.item(b.task) {
                Divider()
                if item.node.isTask { TaskMenuItems(track: t, path: item.path, task: item.node) }
                Button("Show in \(t.name)") { model.openNode(item.id) }
            }
        }
    }

    /// A set-time task (quiz, class, call) is never moved: no Reschedule, "Did it happen?" asks instead.
    private var isMoment: Bool {
        guard let (item, _) = model.item(flow.block.task) else { return false }
        return Scheduler.effort(item.node, events: model.calendarSnapshot?.events ?? []).kind == .moment
    }

    private func tag(_ s: String, _ c: Color) -> some View {
        Text(s).font(.caption2.weight(.medium)).foregroundStyle(c)
            .padding(.horizontal, 5).background(c.opacity(0.12), in: Capsule())
    }
}

/// "freed 7:15–8:15": time a block finished ahead of its slot left open, with what to pull into it.
struct FreedRow: View {
    @Environment(AppModel.self) private var model
    let slot: FreedSlot
    let flow: DayFlow
    var now = Date()

    var body: some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: 18, height: 1)
            Text("freed " + slot.start.formatted(date: .omitted, time: .shortened) + "–" + slot.end.formatted(date: .omitted, time: .shortened))
                .font(.caption).monospacedDigit().foregroundStyle(.green)
                .frame(width: 150, alignment: .leading)
            Text("\(slot.title) is done").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if model.settings.offerFreeSlot, slot.byAutomate {
                Button("Free This Slot on My Calendar") { model.freeCalendarSlots([slot], now: now) }
                    .controlSize(.small).disabled(model.calendarWriteRunning)
                    .help("Deletes (or shortens, if it's under way) this block Automate made. Nothing else on your calendar changes.")
            }
            if let item = DayFlow.suggest(tracks: model.tracks, events: model.calendarSnapshot?.events ?? [], minutes: slot.minutes,
                                          exclude: Set(flow.remaining.compactMap(\.block.task)), now: now) {
                Button("Pull in: \(item.title)") { model.pullForward(item, now: now) }
                    .controlSize(.small).lineLimit(1)
                    .help("Marks it in progress and shows it in Now")
            }
        }
        .padding(.vertical, 1)
    }
}

struct DueList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = model.dueAndOverdue()
        if !items.isEmpty {
            TodaySection("Due today and overdue (\(items.count))", icon: "exclamationmark.circle") {
                ForEach(items, id: \.0.id) { item, track, n in
                    HStack(spacing: 6) {
                        Text(n.map { "\($0)." } ?? "").font(.callout.weight(.semibold)).monospacedDigit()
                            .frame(width: 24, alignment: .trailing).foregroundStyle(.secondary)
                            .help(n.map { "Number \($0) in this morning's text (reply \"done \($0)\")" } ?? "")
                        TrackItemRow(item: item, track: track)
                        Button { model.openNode(item.id) } label: { Image(systemName: "arrow.right.circle") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).help("Show it in \(track.name)")
                    }
                }
            }
        }
    }
}

struct WaitingList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let list = model.waitingOn
        if !list.isEmpty {
            TodaySection("Waiting on", icon: "hourglass") {
                ForEach(list) { w in
                    Button { model.openNode(w.address) } label: {
                        HStack(spacing: 8) {
                            Text(w.who.isEmpty ? "someone" : w.who).fontWeight(.medium)
                            Text(w.title).lineLimit(1)
                            Text(w.trackName).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text([w.since.map { "since " + $0.formatted(.dateTime.month(.abbreviated).day()) },
                                  w.until.map { "follow up " + $0 }].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct StaleList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let stale = model.staleThreads
        if !stale.isEmpty {
            TodaySection("Threads idle 3+ days", icon: "zzz") {
                ForEach(stale) { t in
                    HStack {
                        Button(t.title) { model.selection = .thread(t.id) }.buttonStyle(.link)
                        if let n = t.trackNode { NodeChip(address: n) }
                        Spacer()
                        Text(t.updatedAt.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct StartableList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = model.startableEverywhere
        if !items.isEmpty {
            TodaySection("Claude can start", icon: "sparkles") {
                ForEach(items.prefix(8), id: \.0.id) { item, track in
                    HStack {
                        Text(item.title).lineLimit(1)
                        Text(track.name).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button { model.openNode(item.id) } label: { Image(systemName: "arrow.right.circle") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary)
                        TaskThreadButton(track: track, path: item.path, task: item.node)
                    }
                }
                if items.count > 8 { Text("+\(items.count - 8) more on the Tracks page").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

struct ReviewCard: View {
    @Environment(AppModel.self) private var model
    let review: WeeklyReview

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Weekly review", systemImage: "checklist").font(.headline)
                Spacer()
                Button("Dismiss") { model.dismissReview() }.controlSize(.small)
            }
            Text(review.text.split(separator: "\n").dropFirst().joined(separator: "\n"))
                .font(.callout).textSelection(.enabled)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.purple.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Threads and loops filed at a node, as a count with a popover (in the tree).
struct LinksBadge: View {
    @Environment(AppModel.self) private var model
    let address: String
    @State private var open = false

    var body: some View {
        let (threads, loops) = model.links(at: address)
        if !threads.isEmpty || !loops.isEmpty {
            Button { open.toggle() } label: {
                HStack(spacing: 3) {
                    if !threads.isEmpty { Image(systemName: "bubble.left"); Text("\(threads.count)") }
                    if !loops.isEmpty { Image(systemName: "arrow.triangle.2.circlepath"); Text("\(loops.count)") }
                }
                .font(.caption2).foregroundStyle(.secondary)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(Color.secondary.opacity(0.1), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Threads and loops filed here")
            .popover(isPresented: $open) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(threads) { t in
                        Button { open = false; model.selection = .thread(t.id) } label: { Label(t.title, systemImage: "bubble.left") }
                            .buttonStyle(.link)
                    }
                    ForEach(loops) { l in
                        Button { open = false; model.selection = .loop(l.id) } label: {
                            Label(l.name + (model.loopState.trackPaused?[l.id] != nil ? " (paused)" : ""), systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(.link)
                    }
                }
                .padding(12)
                .frame(minWidth: 240, alignment: .leading)
            }
        }
    }
}

/// Today without tracks: what a track is, and the New Track button.
struct TodayEmptyCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No tracks yet").font(.title3.weight(.semibold))
            Text("A track is a big goal broken into smaller goals, down to tasks. Claude builds one with you; then this page shows what to do now, your calendar blocks and what's due. Meanwhile, type anything above: the Automate Inbox puts it on your calendar, sets reminders, or starts a thread.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("New Track…") { model.architectDraft = ArchitectDraft() }.buttonStyle(.borderedProminent)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
}
