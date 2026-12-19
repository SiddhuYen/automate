import AppKit
import SwiftUI
import AutomateCore

/// The Calendar page (was Today): capture box, the review card, Now/Next, the day or week grid with his events, the
/// planned and proposed blocks, the sleep spine and meals; then today's blocks to cross off, due, Looks done, waiting.
struct CalendarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView { CalendarContent() }
            .navigationTitle("Calendar")
            .navigationSubtitle(Date().formatted(.dateTime.weekday(.wide).month(.wide).day()))
            .toolbar {
                Button { model.refreshCalendarIfDue(force: true); model.runEvidenceChecksIfDue(force: true) } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Read the calendar and check evidence now")
                Button { model.architectDraft = ArchitectDraft() } label: { Label("New Track…", systemImage: "plus") }
                    .help("Have Claude build a new track with you")
            }
            .sheet(item: Binding(get: { model.architectDraft }, set: { model.architectDraft = $0 })) { NewTrackSheet(draft: $0) }
            .sheet(item: Binding(get: { model.missedMoment }, set: { model.missedMoment = $0 })) { MissedMomentSheet(item: $0) }
            .sheet(isPresented: Binding(get: { model.prioritiesOpen }, set: { model.prioritiesOpen = $0 })) { PrioritiesSheet() }
    }
}

enum CalendarMode: String { case day, week }

struct CalendarContent: View {
    @Environment(AppModel.self) private var model
    @AppStorage("calendarViewMode") private var mode = CalendarMode.day.rawValue
    @State private var dayOffset = 0
    var forceMode: CalendarMode?
    var forceDay: Date?
    var now = Date()

    var body: some View {
        let cal = Calendar.current
        let day = forceDay ?? cal.date(byAdding: .day, value: dayOffset, to: cal.startOfDay(for: now))!
        let m = forceMode ?? CalendarMode(rawValue: mode) ?? .day
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                CaptureBox(calendar: true, placeholder: "Ask about your calendar… each message starts its own thread, e.g. \"move PS9 to Sunday\"")
                CalendarThreadsList()
            }
            if !model.tracksFileExists || model.tracks.isEmpty {
                TodayEmptyCard()
                CapturedList(limit: 5)
            } else {
                if let r = model.visibleReview { ReviewCard(review: r) }
                ProposedTracksSection()
                NowNextCard(now: now)
                CalendarHeader(day: day, mode: m, dayOffset: $dayOffset, setMode: { mode = $0.rawValue })
                if m == .day {
                    CalendarGrid(days: [day], now: now)
                } else {
                    // Seven days from the one shown (the calendar is read from today on, so past days would be empty).
                    CalendarGrid(days: (0..<7).map { cal.date(byAdding: .day, value: $0, to: day)! }, now: now, compact: true)
                }
                if model.settings.effortEstimates { PlannedThisWeekPanel() }
                TodaySection("Today's blocks", icon: "checklist") { BlocksList(now: now) }
                DueList()
                EvidenceQueueSection(showDone: true, showNew: false)
                WaitingList()
                if model.settings.effortEstimates { CapacityWarningsView() }
                StaleList()
                StartableList()
            }
        }
        .padding(20)
        .frame(maxWidth: 1100, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Day | Week, ◀ Today ▶, the plan's age, Re-plan, Edit Priorities.
struct CalendarHeader: View {
    @Environment(AppModel.self) private var model
    let day: Date
    let mode: CalendarMode
    @Binding var dayOffset: Int
    let setMode: (CalendarMode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Picker("", selection: Binding(get: { mode }, set: setMode)) {
                    Text("Day").tag(CalendarMode.day)
                    Text("Week").tag(CalendarMode.week)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 120)
                HStack(spacing: 2) {
                    Button { dayOffset -= mode == .day ? 1 : 7 } label: { Image(systemName: "chevron.left") }
                    Button("Today") { dayOffset = 0 }.disabled(dayOffset == 0)
                    Button { dayOffset += mode == .day ? 1 : 7 } label: { Image(systemName: "chevron.right") }
                }
                .buttonStyle(.borderless)
                Text(mode == .day ? day.formatted(.dateTime.weekday(.wide).month(.wide).day())
                     : day.formatted(.dateTime.month(.abbreviated).day()) + " – " + Calendar.current.date(byAdding: .day, value: 6, to: day)!.formatted(.dateTime.month(.abbreviated).day()))
                    .font(.headline)
                Spacer()
                if model.bidsOn {
                    if model.replanRunning {
                        ProgressView().controlSize(.small)
                        Text(model.replanStatus ?? "Planning…").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(model.planAgeText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Menu {
                        Button("Re-plan Now") { Task { await model.replanDay(reason: "you asked") } }
                        Button("Plan Tomorrow") {
                            Task { await model.replanDay(day: Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date())), reason: "you asked") }
                        }
                        Button("Re-plan from Scratch") {
                            model.bidCache.bids = [:]
                            Task { await model.replanDay(reason: "from scratch") }
                        }
                    } label: { Label("Re-plan", systemImage: "wand.and.stars") } primaryAction: {
                        Task { await model.replanDay(reason: "you asked") }
                    }
                    .fixedSize()
                    .disabled(model.replanRunning || model.calendarSnapshot == nil)
                    .help("Every goal and track says what it wants today; the planner fits that into your free time. Only goals that changed are asked again.")
                    Button("Edit Priorities") { model.prioritiesOpen = true }
                        .help("What matters most right now, in your words. Every level of the plan reads it.")
                }
            }
            if let e = model.replanError {
                Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            if let p = model.currentBidPlan {
                HStack(spacing: 6) {
                    if let note = p.note { Text(note).font(.callout) }
                    Spacer()
                    Text(p.stats.summary).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            CalendarLegend()
        }
    }
}

struct CalendarLegend: View {
    var body: some View {
        HStack(spacing: 14) {
            swatch(Color.secondary.opacity(0.25), "Event")
            swatch(Color.blue.opacity(0.25), "Your work block")
            swatch(Color.purple.opacity(0.45), "Planned task")
            swatch(Color.secondary.opacity(0.08), "Parked track")
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 3).strokeBorder(Color.purple, style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                    .frame(width: 14, height: 10)
                Text("Proposed")
            }
            swatch(Color.indigo.opacity(0.12), "Sleep / wind-down")
            swatch(Color.orange.opacity(0.12), "Meals")
        }
        .font(.caption2).foregroundStyle(.secondary)
    }

    private func swatch(_ c: Color, _ s: String) -> some View {
        HStack(spacing: 4) { RoundedRectangle(cornerRadius: 3).fill(c).frame(width: 14, height: 10); Text(s) }
    }
}

/// A time grid for one day (with room for titles) or seven (compact).
struct CalendarGrid: View {
    @Environment(AppModel.self) private var model
    let days: [Date]
    var now = Date()
    var compact = false
    /// 8:00 to 3:00 the next morning.
    static let firstHour = 8
    static let lastHour = 27

    var hourHeight: CGFloat { compact ? 30 : 46 }

    var body: some View {
        let height = CGFloat(Self.lastHour - Self.firstHour) * hourHeight
        VStack(alignment: .leading, spacing: 4) {
            if days.count > 1 {
                HStack(spacing: 0) {
                    Color.clear.frame(width: 44, height: 1)
                    ForEach(days, id: \.self) { d in
                        Text(d.formatted(.dateTime.weekday(.abbreviated).day()))
                            .font(.caption.weight(Calendar.current.isDate(d, inSameDayAs: now) ? .bold : .regular))
                            .foregroundStyle(Calendar.current.isDate(d, inSameDayAs: now) ? Color.accentColor : Color.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .trailing, spacing: 0) {
                    ForEach(Self.firstHour..<Self.lastHour, id: \.self) { h in
                        Text(Self.hourLabel(h)).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 38, height: hourHeight, alignment: .topTrailing)
                    }
                }
                .padding(.trailing, 6)
                ForEach(days, id: \.self) { d in
                    DayColumn(day: d, now: now, hourHeight: hourHeight, compact: compact)
                        .frame(maxWidth: .infinity)
                        .frame(height: height)
                }
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }

    static func hourLabel(_ h: Int) -> String {
        let hh = h % 24
        return hh == 0 ? "12 AM" : hh < 12 ? "\(hh) AM" : hh == 12 ? "12 PM" : "\(hh - 12) PM"
    }
}

struct DayColumn: View {
    @Environment(AppModel.self) private var model
    let day: Date
    let now: Date
    let hourHeight: CGFloat
    let compact: Bool

    var body: some View {
        let cal = Calendar.current
        let origin = cal.startOfDay(for: day).addingTimeInterval(TimeInterval(CalendarGrid.firstHour * 3600))
        let end = cal.startOfDay(for: day).addingTimeInterval(TimeInterval(CalendarGrid.lastHour * 3600))
        let spine = Bids.spine(day, rules: model.schedulerRules)
        let items = model.calendarItems(on: day, now: now).filter { $0.end > origin && $0.start < end }
        let lanes = Self.lanes(items)
        GeometryReader { geo in
            let w = geo.size.width
            let span = end.timeIntervalSince(origin)
            let y: (Date) -> CGFloat = { d in CGFloat(max(0, min(d.timeIntervalSince(origin), span)) / 3600) * hourHeight }
            ZStack(alignment: .topLeading) {
                // Hour lines.
                ForEach(0..<(CalendarGrid.lastHour - CalendarGrid.firstHour), id: \.self) { i in
                    Rectangle().fill(Color.secondary.opacity(0.12)).frame(width: w, height: 0.5).offset(y: CGFloat(i) * hourHeight)
                }
                // Sleep before waking and after bed (with the wind-down), meals.
                band(y(origin), y(spine.wake), w, Color.indigo.opacity(0.10), compact ? nil : "sleep")
                band(y(spine.windDown), y(spine.sleep), w, Color.indigo.opacity(0.07), compact ? nil : "wind-down")
                band(y(spine.sleep), y(end), w, Color.indigo.opacity(0.12), compact ? nil : "sleep")
                ForEach(Array(spine.meals.enumerated()), id: \.offset) { _, m in
                    band(y(m.0), y(m.1), w, Color.orange.opacity(0.10), compact ? nil : "meal")
                }
                ForEach(items) { item in
                    let (lane, count) = lanes[item.id] ?? (0, 1)
                    let lw = (w - 4) / CGFloat(count)
                    CalBlockView(item: item, compact: compact, now: now)
                        .frame(width: max(10, lw - 2), height: max(compact ? 10 : 16, y(item.end) - y(item.start) - 1))
                        .offset(x: 2 + CGFloat(lane) * lw, y: y(item.start))
                }
                if cal.isDate(day, inSameDayAs: now), now > origin, now < end {
                    Rectangle().fill(Color.red).frame(width: w, height: 1.2).offset(y: y(now))
                }
            }
        }
        .overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.15)).frame(width: 0.5) }
    }

    @ViewBuilder private func band(_ y0: CGFloat, _ y1: CGFloat, _ w: CGFloat, _ c: Color, _ label: String?) -> some View {
        if y1 > y0 {
            ZStack(alignment: .topTrailing) {
                Rectangle().fill(c)
                if let label, y1 - y0 > 14 { Text(label).font(.caption2).foregroundStyle(.secondary).padding(.trailing, 4).padding(.top, 1) }
            }
            .frame(width: w, height: y1 - y0)
            .offset(y: y0)
            .allowsHitTesting(false)
        }
    }

    /// Side-by-side lanes for overlapping items: (lane, lanes in its cluster).
    static func lanes(_ items: [CalItem]) -> [String: (Int, Int)] {
        var out: [String: (Int, Int)] = [:]
        var cluster: [CalItem] = []
        var laneEnds: [Date] = []
        var clusterEnd = Date.distantPast
        func flush() {
            for c in cluster { out[c.id] = (out[c.id]?.0 ?? 0, laneEnds.count) }
            cluster = []; laneEnds = []
        }
        for it in items.sorted(by: { ($0.start, $0.end) < ($1.start, $1.end) }) {
            if it.start >= clusterEnd { flush() }
            let lane = laneEnds.firstIndex { $0 <= it.start } ?? laneEnds.count
            if lane == laneEnds.count { laneEnds.append(it.end) } else { laneEnds[lane] = it.end }
            out[it.id] = (lane, 1)
            cluster.append(it)
            clusterEnd = max(clusterEnd, it.end)
        }
        flush()
        return out
    }
}

/// One block on the grid; tap for its why-chain and actions.
struct CalBlockView: View {
    @Environment(AppModel.self) private var model
    let item: CalItem
    let compact: Bool
    let now: Date
    @State private var open = false

    var body: some View {
        let tint = item.trackId.flatMap { model.track($0) }.map { model.trackTint($0) } ?? Color.blue
        let crossed = item.state == .done || item.state == .skipped || (item.block?.taskDone ?? false)
        Button { open.toggle() } label: {
            ZStack(alignment: .topLeading) {
                switch item.kind {
                case .event: RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.22))
                case .work: RoundedRectangle(cornerRadius: 4).fill(Color.blue.opacity(0.20))
                case .planned: RoundedRectangle(cornerRadius: 4).fill(tint.opacity(0.42))
                case .proposed:
                    RoundedRectangle(cornerRadius: 4).fill(tint.opacity(0.10))
                    RoundedRectangle(cornerRadius: 4).strokeBorder(tint, style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                }
                if item.state == .missed { RoundedRectangle(cornerRadius: 4).strokeBorder(Color.orange, lineWidth: 1.5) }
                if item.willBeReplaced {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(Color.orange, style: StrokeStyle(lineWidth: 1.2, dash: [3, 2]))
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text((crossed ? "✓ " : "") + item.title)
                        .font(compact ? .system(size: 9) : .caption.weight(.medium))
                        .strikethrough(crossed, color: .secondary)
                        .lineLimit(compact ? 2 : 2)
                    if !compact {
                        Text(timeText + (item.parked ? " · parked track" : item.suggestion?.replacesEvent != nil ? " · replaces yours" : item.suggestion?.inside != nil ? " · in your slot"
                                         : item.kind == .proposed ? " · proposed" : item.willBeReplaced ? " · may be replaced" : item.state == .missed ? " · missed" : ""))
                            .font(.caption2).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .padding(.horizontal, 4).padding(.vertical, 2)
                .foregroundStyle(crossed ? Color.secondary : Color.primary)
            }
            .contentShape(Rectangle())
            .opacity(item.parked ? 0.35 : crossed ? 0.6 : 1)
        }
        .buttonStyle(.plain)
        .help(item.title + " · " + timeText)
        .popover(isPresented: $open, arrowEdge: .trailing) { CalBlockDetail(item: item, now: now) { open = false } }
    }

    private var timeText: String {
        item.start.formatted(date: .omitted, time: .shortened) + "–" + item.end.formatted(date: .omitted, time: .shortened)
    }
}

/// The popover: what it is, why it's there (task → goal → track → calendar), and what you can do with it.
struct CalBlockDetail: View {
    @Environment(AppModel.self) private var model
    let item: CalItem
    let now: Date
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(AppModel.blockTime(item.start, item.end) + kindText).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            if let task = item.task { NodeChip(address: task) }
            if item.parked, let t = item.trackId.flatMap({ model.track($0) }) {
                Label("For \(t.name), which is parked on the Tracks page. The planner treats this time as free; the event stays on your calendar until you delete it.",
                      systemImage: "pause.circle").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let r = item.suggestion?.replacesTitle {
                Label("Replaces your block \"\(r)\". Approving deletes that one event (never a series); its task goes back to be planned.",
                      systemImage: "arrow.triangle.swap").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else if let slot = item.suggestion?.inside {
                Label("Inside your \(slot) slot (the slot stays).", systemImage: "square.dashed.inset.filled").font(.caption)
                    .foregroundStyle(.secondary)
            }
            if item.willBeReplaced {
                Label("The plan proposes using this time for something else.", systemImage: "arrow.triangle.swap")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let chain = item.chain, !chain.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Why it's here").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(Array(chain.enumerated()), id: \.offset) { i, r in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: r.address == "calendar" ? "calendar" : i == 0 ? "checkmark.circle" : "arrow.up")
                                .font(.caption).foregroundStyle(.secondary).frame(width: 14)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(r.title).font(.caption.weight(.medium))
                                Text(r.reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            actions
        }
        .padding(14)
        .frame(width: 400, alignment: .leading)
    }

    private var kindText: String {
        switch item.kind {
        case .event: return ""
        case .work: return " · your work block"
        case .planned: return " · planned"
        case .proposed: return model.settings.calendarMode == .auto ? " · being added" : " · proposed"
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            if let s = item.suggestion {
                if s.replacesEvent != nil {
                    Button("Replace") { model.approvePlan([s]); close() }
                        .buttonStyle(.borderedProminent).controlSize(.small).disabled(model.calendarWriteRunning)
                } else if model.settings.calendarMode == .suggest {
                    Button("Add to Calendar") { model.approvePlan([s]); close() }
                        .buttonStyle(.borderedProminent).controlSize(.small).disabled(model.calendarWriteRunning)
                }
                Button("Not Today") { model.skipSuggestion(s); close() }.controlSize(.small)
                Button("Done") {
                    if let a = NodeAddress(s.address) { model.setDone(true, track: a.track, path: a.path) }
                    close()
                }
                .controlSize(.small)
            } else if let b = item.block, Calendar.current.isDate(b.start, inSameDayAs: now) || Calendar.current.isDate(b.end, inSameDayAs: now) {
                let done = item.state == .done || b.taskDone
                Button(done ? "Not Done" : "Done") { model.setBlockDone(b, !done, now: now); close() }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                if item.state == .skipped { Button("Not Skipped") { model.setBlockSkipped(b, false, now: now); close() }.controlSize(.small) }
                else if !done { Button("Skip") { model.setBlockSkipped(b, true, now: now); close() }.controlSize(.small) }
                if b.task != nil, !done, item.state == .missed || item.state == .upcoming || item.state == .now {
                    Button("Reschedule") { model.rescheduleMissed(b, now: now); close() }.controlSize(.small)
                }
            }
            Spacer()
            if let task = item.task, let t = NodeAddress(task).flatMap({ model.tracks.track(for: $0) }) {
                Button("Show in Tracks") { model.openNode(task); close() }.controlSize(.small).help("Open it in \(t.name)")
            }
        }
    }
}

/// Edit tracks/priorities.md.
struct PrioritiesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Priorities").font(.title3.weight(.semibold))
            Text("What matters most right now, in your own words. Every goal, every track and the calendar planner read this. Threads add lines when you say things like \"focus garden this week\".")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text).font(.body.monospaced()).frame(minHeight: 320)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            HStack {
                Text(model.store.prioritiesFile.path).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") { model.savePriorities(text, replan: false); dismiss() }
                Button("Save and Re-plan") { model.savePriorities(text, replan: true); dismiss() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 640)
        .onAppear { text = model.store.loadPriorities() }
    }
}

/// On a track or goal level (Tracks page): what it wanted for the day, and what the calendar picked. Collapsed.
struct NodeBidList: View {
    @Environment(AppModel.self) private var model
    let address: String
    @State private var open = false

    var body: some View {
        if let bid = model.bid(at: address), !bid.items.isEmpty {
            DisclosureGroup(isExpanded: $open) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(bid.items.enumerated()), id: \.offset) { i, it in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(i + 1).").monospacedDigit().foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 6) {
                                    Text(it.title).lineLimit(1)
                                    Text(Scheduler.hours(it.minutes)).font(.caption).foregroundStyle(.secondary)
                                    picked(it)
                                }
                                Text(it.reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    }
                    Text(footer(bid)).font(.caption2).foregroundStyle(.tertiary)
                }
                .padding(.top, 6)
            } label: {
                Text("If it had the whole day: \(bid.items.count) item\(bid.items.count == 1 ? "" : "s"), \(Scheduler.hours(bid.minutes))"
                     + pickedSummary(bid))
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func picked(_ it: BidItem) -> some View {
        if let b = model.plannedBlock(for: it.task) {
            Text("✓ " + b.start.formatted(date: .omitted, time: .shortened))
                .font(.caption2.weight(.semibold)).foregroundStyle(.green)
                .padding(.horizontal, 5).background(Color.green.opacity(0.12), in: Capsule())
                .help(b.calendarReason ?? "On the day's plan")
        } else if let l = model.currentBidPlan?.leftOut.first(where: { $0.task == it.task }) {
            Text("not today").font(.caption2).foregroundStyle(.secondary).help(l.reason)
        }
    }

    private func pickedSummary(_ bid: NodeBid) -> String {
        guard model.currentBidPlan != nil else { return "" }
        let n = bid.items.filter { model.plannedBlock(for: $0.task) != nil }.count
        return " · the calendar picked \(n)"
    }

    private func footer(_ bid: NodeBid) -> String {
        let src = ["haiku": "haiku", "sonnet": "sonnet", "rule": "no run needed", "fallback": "rule-based (the run failed)"][bid.source] ?? bid.source
        return "Made \(bid.madeAt.formatted(.relative(presentation: .named))) · \(src)"
    }
}
