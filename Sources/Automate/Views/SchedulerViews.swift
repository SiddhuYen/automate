import AppKit
import SwiftUI
import AutomateCore

/// Suggested calendar blocks for the next 7 days (Approve all / Approve / Skip), what's already planned, and the
/// calendar's read status.
struct PlannedThisWeekPanel: View {
    @Environment(AppModel.self) private var model
    @State private var showPlanned = false
    @State private var showUnplaced = false

    var body: some View {
        if model.settings.effortEstimates {
            let suggestions = model.planSuggestions
            let planned = model.plannedThisWeek
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label("Planned this week", systemImage: "calendar.badge.clock").font(.headline)
                    Text(status).font(.caption).foregroundStyle(model.schedule.lastFetchError == nil ? Color.secondary : Color.orange)
                        .lineLimit(1)
                    Spacer()
                    if model.calendarFetchRunning || model.calendarWriteRunning { ProgressView().controlSize(.small) }
                    Button("Read Calendar") { model.refreshCalendarIfDue(force: true) }
                        .controlSize(.small)
                        .disabled(model.calendarFetchRunning || model.calendarWriteRunning)
                        .help("Read the next 14 days of your Google Calendar (read-only, one quick Claude run)")
                    let plain = suggestions.filter { $0.replacesEvent == nil }
                    if model.settings.calendarMode == .suggest, !plain.isEmpty {
                        Button("Approve All (\(plain.count))") { model.approvePlan(plain) }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                            .disabled(model.calendarWriteRunning)
                            .help("Add every suggested block to your calendar (no notifications, no guests). Blocks that would replace one of yours are approved one at a time.")
                    }
                }
                if model.calendarSnapshot == nil {
                    Text("Read your calendar to plan open tasks into free time (it reads the next 14 days; nothing is written until you approve).")
                        .font(.callout).foregroundStyle(.secondary)
                } else if suggestions.isEmpty {
                    Text(model.settings.calendarMode == .auto ? "Everything that fits is on your calendar." : "Nothing new to plan.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    let days = Dictionary(grouping: suggestions) { Calendar.current.startOfDay(for: $0.start) }
                    ForEach(days.keys.sorted(), id: \.self) { day in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            ForEach(days[day]!) { SuggestionRow(suggestion: $0) }
                        }
                    }
                }
                if let err = model.schedule.lastWriteError {
                    Label(err, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                if !planned.isEmpty {
                    DisclosureGroup(isExpanded: $showPlanned) {
                        ForEach(planned, id: \.0.id) { item, p, track in
                            HStack(spacing: 8) {
                                Image(systemName: p.linked ? "link" : "calendar").foregroundStyle(.secondary)
                                    .help(p.linked ? "Your own calendar block, linked to this task" : "Added by Automate")
                                Text(AppModel.blockTime(p.start, p.end)).monospacedDigit().font(.caption).foregroundStyle(.secondary)
                                    .frame(width: 170, alignment: .leading)
                                Text(item.title).lineLimit(1)
                                Text(track.name).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } label: {
                        Text("On your calendar (\(planned.count))").font(.caption.weight(.medium))
                    }
                }
                if !model.planUnplaced.isEmpty {
                    DisclosureGroup(isExpanded: $showUnplaced) {
                        ForEach(model.planUnplaced, id: \.address) { u in
                            Text("\(u.title): \(u.reason)").font(.caption).foregroundStyle(.secondary)
                        }
                    } label: {
                        Text("Didn't fit (\(model.planUnplaced.count))").font(.caption.weight(.medium)).foregroundStyle(.orange)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.blue.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var status: String {
        guard let snap = model.calendarSnapshot else { return model.schedule.lastFetchError ?? "Calendar not read yet" }
        var s = "read \(snap.fetchedAt.formatted(.relative(presentation: .named))) · \(snap.events.count) events"
        if let e = model.schedule.lastFetchError { s += " · " + e }
        return s + (model.settings.calendarMode == .auto ? " · adds blocks on its own" : " · you approve each block")
    }
}

struct SuggestionRow: View {
    @Environment(AppModel.self) private var model
    let suggestion: PlanSuggestion

    var body: some View {
        let s = suggestion
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(s.start.formatted(date: .omitted, time: .shortened) + "–" + s.end.formatted(date: .omitted, time: .shortened))
                .monospacedDigit().font(.callout).frame(width: 140, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.title).lineLimit(1)
                Text(s.why).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let r = s.replacesTitle {
                    Text("replaces your block \"\(r)\"").font(.caption).foregroundStyle(.orange).lineLimit(1)
                } else if let slot = s.inside {
                    Text("in your \(slot) slot").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            EffortBadge(effort: s.effort)
            if s.moment { Text("at its time").font(.caption2.weight(.medium)).foregroundStyle(.blue)
                .help("A set time (in class, a call, a meeting) that isn't on your calendar yet") }
            if s.overdue { Text("overdue").font(.caption2.weight(.medium)).foregroundStyle(.red) }
            if s.onDueDay { Text("on the due day").font(.caption2.weight(.medium)).foregroundStyle(.orange)
                .help("No room a day early") }
            Spacer()
            if s.replacesEvent != nil {
                Button("Skip") { model.skipSuggestion(s) }.controlSize(.small)
                    .help("Not now: not suggested again for 3 days")
                Button("Replace") { model.approvePlan([s]) }.controlSize(.small).disabled(model.calendarWriteRunning)
                    .help("Deletes that one event of yours (never a series) and adds this block. Its task goes back to be planned.")
            } else if model.settings.calendarMode == .suggest {
                Button("Skip") { model.skipSuggestion(s) }.controlSize(.small)
                    .help("Not now: not suggested again for 3 days")
                Button("Add") { model.approvePlan([s]) }.controlSize(.small).disabled(model.calendarWriteRunning)
            }
        }
        .padding(.vertical, 2)
    }
}

/// "~90m deep" (with "?" when guessed from the title).
struct EffortBadge: View {
    let effort: Effort

    var body: some View {
        Text("~\(Scheduler.hours(effort.minutes)) \(effort.kind.rawValue)\(effort.guessed ? "?" : "")")
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .foregroundStyle(.secondary)
            .background(Color.secondary.opacity(0.1), in: Capsule())
            .help(effort.guessed ? "Guessed from the title. Right-click → Estimate… to set it." : "Estimate from the track")
    }
}

/// The planned block on a task row.
struct PlannedBadge: View {
    let planned: PlannedEvent

    var body: some View {
        Label(planned.start.formatted(.dateTime.weekday(.abbreviated).hour().minute()), systemImage: planned.linked ? "link" : "calendar")
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .foregroundStyle(planned.end < Date() ? Color.secondary : Color.blue)
            .background(Color.blue.opacity(0.1), in: Capsule())
            .help((planned.linked ? "Your calendar block (linked): " : "Planned: ") + AppModel.blockTime(planned.start, planned.end))
    }
}

/// Goals whose work doesn't fit before their due, with what to cut.
struct CapacityWarningsView: View {
    @Environment(AppModel.self) private var model
    var trackId: String?
    var compact = false

    var body: some View {
        let list = model.capacityWarnings.filter { trackId == nil || $0.trackId == trackId }
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(list.prefix(compact ? 1 : 6)) { w in
                    VStack(alignment: .leading, spacing: 1) {
                        Label(w.text, systemImage: "hourglass.bottomhalf.filled")
                            .font(compact ? .caption : .callout).foregroundStyle(.orange)
                        if !compact {
                            Text(w.suggestion).font(.caption).foregroundStyle(.secondary).padding(.leading, 22)
                        }
                    }
                    .help("Needs ~\(Scheduler.hours(w.neededMinutes)); \(Scheduler.hours(w.freeMinutes)) productive free time before then, "
                          + "\(Scheduler.hours(w.otherMinutes)) of other work due first. \(w.suggestion)")
                }
            }
        }
    }
}

struct EstimateSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: EstimateDraft

    var body: some View {
        let title = model.track(draft.track)?.node(at: draft.path)?.title ?? ""
        VStack(alignment: .leading, spacing: 12) {
            Text("How long does it take?").font(.title3.weight(.semibold))
            Text(title).foregroundStyle(.secondary)
            Form {
                Stepper(value: $draft.minutes, in: 15...600, step: 15) {
                    Text("\(Scheduler.hours(draft.minutes))").monospacedDigit()
                }
                Picker("Kind of work", selection: $draft.workType) {
                    Text("Deep work (60–180 min blocks, afternoons)").tag("deep")
                    Text("Admin (15–45 min)").tag("admin")
                    Text("Errand").tag("errand")
                    Text("Social").tag("social")
                    Text("A moment at a set time (class, call, ask in person; never planned)").tag("moment")
                }
            }
            .formStyle(.columns)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { model.setEstimate(draft); dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// A task that happens at a set time (never planned).
struct MomentBadge: View {
    var body: some View {
        Label("moment", systemImage: "clock.badge")
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .foregroundStyle(.secondary)
            .background(Color.secondary.opacity(0.1), in: Capsule())
            .help("Happens at a set time (in class, a call, ask in person). Never planned or moved; once its time passes Automate asks if it happened.")
    }
}
