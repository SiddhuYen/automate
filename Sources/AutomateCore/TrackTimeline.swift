import Foundation

/// A track's tasks as one flat list in calendar order (the Tracks page's Timeline view), each labelled with the
/// sub-goal it belongs to.
public struct TimelineEntry: Identifiable, Equatable, Sendable {
    public var trackId: String
    public var trackName: String
    public var path: [String]
    public var node: TrackNode
    /// Where it sorts: its planned block when that comes before the due (and hasn't passed), else its due.
    public var date: Date?
    /// `date` has a time of day (a planned block, or a due with a time).
    public var timed: Bool
    public var due: Date?
    /// The planned block is what `date` is (shown as "planned … · due …").
    public var usesPlanned: Bool
    /// The top-level sub-goal and the immediate parent goal (if it's a different one), titles.
    public var subTrack: String?
    public var parent: String?
    /// Index of the top-level sub-goal among the track's parts (for its colour); nil = directly under the track.
    public var subTrackIndex: Int?
    public var hold: Hold?
    /// Under a goal that's already met (an `any` with its one).
    public var moot: Bool
    public var moment: Bool

    public var id: String { ([trackId] + path).joined(separator: "/") }
    public var done: Bool { Tracks.isComplete(node) }
}

public struct TimelineGroup: Identifiable, Equatable, Sendable {
    public enum Kind: Hashable, Sendable { case overdue, day(Date), week(Date), noDate }
    public var kind: Kind
    public var title: String
    public var entries: [TimelineEntry]
    public var id: String { title }
}

public enum TrackTimeline {
    /// Every task (and goal without parts) under `under` in these tracks. Dropped ones never; done ones and those
    /// under an already-met goal only when asked. Blocked/waiting ones are included with their reason.
    public static func entries(_ tracks: [Track], all: [Track] = [], under: [String] = [], includeDone: Bool = false,
                               includeMoot: Bool = false, events: [CalendarEvent] = [], now: Date = Date(),
                               calendar cal: Calendar = .current) -> [TimelineEntry] {
        let world = all.isEmpty ? tracks : all
        var out: [TimelineEntry] = []
        for t in tracks {
            let holds = Tracks.holds(t, in: world, now: now, calendar: cal)
            func walk(_ n: TrackNode, _ path: [String], moot: Bool) {
                guard !n.isDropped else { return }
                let complete = Tracks.isComplete(n)
                if n.isCheckable, !path.isEmpty {
                    guard (!complete || includeDone), (!moot || includeMoot || complete),
                          path.starts(with: under) else { return }
                    let due = Tracks.dueDate(n.due, calendar: cal)
                    var date = due, timed = Tracks.hasTime(n.due), usesPlanned = false
                    if let p = n.plannedEvent, due.map({ p.start < $0 }) ?? true, p.end > now || complete {
                        date = p.start; timed = true; usesPlanned = true
                    }
                    let top = path.count > 1 ? t.node(at: [path[0]]) : nil
                    let parent = path.count > 2 ? t.node(at: Array(path.dropLast()))?.title : nil
                    out.append(TimelineEntry(trackId: t.id, trackName: t.name, path: path, node: n, date: date, timed: timed,
                                             due: due, usesPlanned: usesPlanned, subTrack: top?.title,
                                             parent: parent == top?.title ? nil : parent,
                                             subTrackIndex: path.count > 1 ? t.root.children.firstIndex { $0.id == path[0] } : nil,
                                             hold: complete ? nil : holds[path], moot: moot && !complete,
                                             moment: n.isTask && Scheduler.effort(n, events: events).kind == .moment))
                    return
                }
                for c in n.children { walk(c, path + [c.id], moot: moot || (complete && !Tracks.isComplete(c))) }
            }
            walk(t.root, [], moot: false)
        }
        return out
    }

    /// Overdue · Today · Tomorrow · each day of the next 2 weeks · then by week · No date. A day's timed entries come
    /// first, in time order, then date-only ones. Done entries sit in their own day (past days included).
    public static func groups(_ entries: [TimelineEntry], now: Date = Date(), calendar cal: Calendar = .current) -> [TimelineGroup] {
        let today = cal.startOfDay(for: now)
        var buckets: [TimelineGroup.Kind: [TimelineEntry]] = [:]
        var order: [TimelineGroup.Kind] = []
        func add(_ k: TimelineGroup.Kind, _ e: TimelineEntry) {
            if buckets[k] == nil { order.append(k) }
            buckets[k, default: []].append(e)
        }
        for e in entries {
            guard let d = e.date else { add(.noDate, e); continue }
            if !e.done, d < now, (e.due ?? d) < now { add(.overdue, e); continue }
            let day = cal.startOfDay(for: d)
            let offset = cal.dateComponents([.day], from: today, to: day).day ?? 0
            if offset < 14 { add(.day(day), e) } else {
                // A week starts where the day-by-day part ends at the earliest (so it never sorts above its own days).
                let horizon = cal.date(byAdding: .day, value: 14, to: today)!
                add(.week(max(cal.dateInterval(of: .weekOfYear, for: day)?.start ?? day, horizon)), e)
            }
        }
        func rank(_ k: TimelineGroup.Kind) -> (Int, Date) {
            switch k {
            case .overdue: return (0, .distantPast)
            case .day(let d), .week(let d): return (1, d)
            case .noDate: return (2, .distantFuture)
            }
        }
        let fileOrder = Dictionary(entries.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        return order.sorted { rank($0) < rank($1) }.map { k in
            var list = buckets[k]!
            if k != .noDate {
                list.sort { a, b in
                    let da = a.date!, db = b.date!
                    // Within a day: timed first in time order, then date-only; across days (week/overdue): by date.
                    if case .day = k, a.timed != b.timed { return a.timed }
                    if da != db { return da < db }
                    return fileOrder[a.id]! < fileOrder[b.id]!
                }
            }
            return TimelineGroup(kind: k, title: title(k, today: today, calendar: cal), entries: list)
        }
    }

    static func title(_ k: TimelineGroup.Kind, today: Date, calendar cal: Calendar) -> String {
        switch k {
        case .overdue: return "Overdue"
        case .noDate: return "No date"
        case .week(let d): return "Week of " + d.formatted(.dateTime.month(.abbreviated).day())
        case .day(let d):
            let offset = cal.dateComponents([.day], from: today, to: d).day ?? 0
            if offset == 0 { return "Today" }
            if offset == 1 { return "Tomorrow" }
            if offset == -1 { return "Yesterday" }
            return d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        }
    }

    /// "planned Thu 7:15 PM · due Fri" when both matter; else nil (the due label alone says it).
    public static func plannedAndDue(_ e: TimelineEntry, now: Date = Date(), calendar cal: Calendar = .current) -> String? {
        guard e.usesPlanned, let p = e.node.plannedEvent else { return nil }
        func day(_ d: Date) -> String {
            if cal.isDate(d, inSameDayAs: now) { return "today" }
            if let t = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(d, inSameDayAs: t) { return "tomorrow" }
            return d.formatted(.dateTime.weekday(.abbreviated))
        }
        var s = "planned \(day(p.start)) " + p.start.formatted(date: .omitted, time: .shortened)
        if let due = e.due {
            s += " · due " + day(due) + (Tracks.hasTime(e.node.due) ? " " + due.formatted(date: .omitted, time: .shortened) : "")
        }
        return s
    }
}
