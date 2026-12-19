import Foundation

// Today's schedule that re-flows as you cross things off, in any order: done blocks drop to "Done today", a block
// finished early frees its time, Now/Next always point at what's still unfinished, and passed work blocks are
// "missed". Task-less blocks (class, gym, meals) have their done/skipped state in an app-side day log only.

/// What you crossed off today that tracks.json can't hold (task-less blocks, skips), and the task you pulled forward.
public struct DayLog: Codable, Equatable, Sendable {
    public enum Mark: String, Codable, Sendable { case done, skipped }
    /// "yyyy-MM-dd": a log from another day is empty.
    public var day: String
    /// Calendar event id → done / skipped.
    public var marks: [String: Mark]
    /// "Do this now": the task you pulled forward into Now.
    public var pulled: String?

    public init(day: String, marks: [String: Mark] = [:], pulled: String? = nil) {
        self.day = day; self.marks = marks; self.pulled = pulled
    }

    public static func dayKey(_ d: Date, calendar cal: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = cal.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    /// Today's log: this one if it's for today, else a fresh one.
    public func forToday(_ now: Date, calendar cal: Calendar = .current) -> DayLog {
        let key = Self.dayKey(now, calendar: cal)
        return day == key ? self : DayLog(day: key)
    }
}

/// One block on today's calendar (an event, a planned block, or both).
public struct DayBlock: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    /// The task it's for (a scheduler block or a linked #lifeplan block), and whether that task is done.
    public var task: String?
    public var taskDone: Bool
    public var trackId: String?
    /// Counts as work time (linked to a task, or tagged #school / #tracks / made by Automate).
    public var isWork: Bool
    /// Created by Automate's scheduler (the only kind it may ever change on the calendar).
    public var byAutomate: Bool
    /// For a parked track (an old plan's block): drawn faded, never Now/Next, missed or to cross off.
    public var parked: Bool

    public init(id: String, title: String, start: Date, end: Date, task: String? = nil, taskDone: Bool = false,
                trackId: String? = nil, isWork: Bool = false, byAutomate: Bool = false, parked: Bool = false) {
        self.id = id; self.title = title; self.start = start; self.end = end; self.task = task; self.taskDone = taskDone
        self.trackId = trackId; self.isWork = isWork; self.byAutomate = byAutomate; self.parked = parked
    }
}

public struct FlowBlock: Identifiable, Equatable, Sendable {
    public enum State: String, Sendable { case upcoming, now, missed, earlier, done, skipped }
    public var block: DayBlock
    public var state: State
    public init(block: DayBlock, state: State) { self.block = block; self.state = state }
    public var id: String { block.id }
}

/// Time a finished block left free ("freed 7:15–8:15").
public struct FreedSlot: Identifiable, Equatable, Sendable {
    public var blockId: String
    public var title: String
    public var start: Date
    public var end: Date
    /// The block is Automate's own, so "Free this slot on my calendar" may change it.
    public var byAutomate: Bool
    public init(blockId: String, title: String, start: Date, end: Date, byAutomate: Bool) {
        self.blockId = blockId; self.title = title; self.start = start; self.end = end; self.byAutomate = byAutomate
    }
    public var id: String { "freed-" + blockId }
    public var minutes: Int { Int(end.timeIntervalSince(start) / 60) }
}

public struct DayFlow: Equatable, Sendable {
    /// What's left, in time order: upcoming, the current one, and passed unfinished work ("missed").
    public var remaining: [FlowBlock]
    /// Freed time from blocks finished ahead of their slot (still ahead of now).
    public var freed: [FreedSlot]
    /// Crossed off (done or skipped), in time order.
    public var done: [FlowBlock]
    /// Passed blocks that aren't work and weren't crossed off (a class, a meal): kept out of the way.
    public var earlier: [FlowBlock]
    /// The unfinished block going on now.
    public var now: FlowBlock?
    /// The next unfinished block that hasn't started.
    public var next: FlowBlock?
    /// Nothing unfinished going on: free until here (nil = the rest of the day).
    public var freeUntil: Date?
    public var isFree: Bool { now == nil }

    public static func make(_ blocks: [DayBlock], log: DayLog, now: Date) -> DayFlow {
        var remaining: [FlowBlock] = [], done: [FlowBlock] = [], earlier: [FlowBlock] = [], freed: [FreedSlot] = []
        for b in blocks.sorted(by: { ($0.start, $0.end, $0.id) < ($1.start, $1.end, $1.id) }) where !b.parked {
            let mark = log.marks[b.id]
            if b.taskDone || mark == .done {
                done.append(FlowBlock(block: b, state: .done))
                if b.end > now, b.isWork { freed.append(FreedSlot(blockId: b.id, title: b.title, start: max(b.start, now), end: b.end, byAutomate: b.byAutomate)) }
            } else if mark == .skipped {
                done.append(FlowBlock(block: b, state: .skipped))
            } else if b.end <= now {
                if b.isWork { remaining.append(FlowBlock(block: b, state: .missed)) }
                else { earlier.append(FlowBlock(block: b, state: .earlier)) }
            } else if b.start <= now {
                remaining.append(FlowBlock(block: b, state: .now))
            } else {
                remaining.append(FlowBlock(block: b, state: .upcoming))
            }
        }
        // Several things at once: a work block wins Now, then the one ending first.
        let current = remaining.filter { $0.state == .now }
            .sorted { ($0.block.isWork ? 0 : 1, $0.block.end) < ($1.block.isWork ? 0 : 1, $1.block.end) }.first
        let next = remaining.first { $0.state == .upcoming }
        return DayFlow(remaining: remaining, freed: freed, done: done, earlier: earlier, now: current, next: next,
                       freeUntil: current == nil ? next?.block.start : nil)
    }

    /// The best open task to pull into free time: unblocked `me` work (not moments), that fits in `minutes` (nil =
    /// any), overdue first (most overdue), then due soonest, then undated in file order. `exclude`: tasks already on
    /// today's remaining blocks.
    public static func suggest(tracks: [Track], events: [CalendarEvent], minutes: Int?, exclude: Set<String>,
                               now: Date, calendar cal: Calendar = .current) -> TrackItem? {
        var candidates: [(TrackItem, Date?, Int)] = []
        for t in tracks where t.group != "parked" {
            for item in Tracks.openItems(t, in: tracks, includeHeld: false, now: now, calendar: cal) {
                let n = item.node
                guard n.isTask, n.owner == "me", !exclude.contains(item.id) else { continue }
                let e = Scheduler.effort(n, events: events)
                guard e.kind != .moment else { continue }
                if let minutes, e.minutes > minutes, e.kind != .deep || minutes < 30 { continue }
                candidates.append((item, item.due, candidates.count))
            }
        }
        return candidates.sorted { a, b in
            switch (a.1, b.1) {
            case let (x?, y?): return x != y ? x < y : a.2 < b.2
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.2 < b.2
            }
        }.first?.0
    }
}

extension Scheduler {
    /// "Free this slot on my calendar": one run that may only delete or shorten these events (all made by Automate).
    /// - shortenTo: end the event here instead of deleting it (it's already under way).
    public static func freePrompt(_ items: [(eventId: String, title: String, shortenTo: Date?)], calendar cal: Calendar = .current) -> String {
        let lines = items.map { i -> String in
            if let t = i.shortenTo {
                return "- update_event eventId \"\(i.eventId)\" (\"\(i.title)\"): endTime \(localTime(t, calendar: cal)), notificationLevel \"NONE\""
            }
            return "- delete_event eventId \"\(i.eventId)\" (\"\(i.title)\"), notificationLevel \"NONE\""
        }
        return """
        Calendar change for Automate (approved by the user): these blocks were made by Automate and their task is done \
        early. Do exactly these calls on the primary calendar and nothing else (never touch any other event). \(Bids.deleteRule)
        \(lines.joined(separator: "\n"))
        Reply with ONLY a JSON array: [{"eventId": "...", "ok": true}]
        """
    }

    public static let freeTools = ["mcp__claude_ai_Google_Calendar__delete_event", "mcp__claude_ai_Google_Calendar__update_event"]
}
